import Foundation
import XCTest
@testable import AlohaCore

// The LX source library: metadata + script persistence in a
// directory, no JavaScriptCore involved. Uses a fresh temp
// directory per test.
//
// Note: `await` cannot sit inside an XCTAssert autoclosure in
// this Swift version, so every library call is awaited into a
// local first and then asserted on.

final class LXSourceLibraryTests: XCTestCase {

    private func tempDir() -> URL {
        FileManager.default.temporaryDirectory
            .appendingPathComponent("LXLibraryTests-\(UUID().uuidString)")
    }

    private static let script = """
        /**
         * @name Test Source
         * @version 1.0
         */
        lx.send('inited', {});
        """

    func testAddAndLoadRoundTrip() async throws {
        let library = LXSourceLibrary(directory: tempDir())
        let empty = await library.loadAll()
        XCTAssertEqual(empty, [])
        let added = try await library.add(
            script: Self.script,
            sources: ["tx": ["320k"]],
            origin: "https://example.com/source.js")
        XCTAssertEqual(added.info.name, "Test Source")
        XCTAssertEqual(added.info.version, "1.0")
        XCTAssertEqual(added.origin, "https://example.com/source.js")
        XCTAssertTrue(added.enabled)
        XCTAssertEqual(added.sources, ["tx": ["320k"]])
        XCTAssertFalse(added.checksum.isEmpty)

        // A new library instance on the same directory sees it.
        let reopened = LXSourceLibrary(directory: library.directory)
        let all = await reopened.loadAll()
        XCTAssertEqual(all.count, 1)
        XCTAssertEqual(all[0].id, added.id)
        let text = await reopened.scriptText(added.id)
        XCTAssertEqual(text, Self.script)
    }

    func testAddRejectsEmptyAndOversized() async {
        let library = LXSourceLibrary(directory: tempDir())
        do {
            _ = try await library.add(script: "   \n")
            XCTFail("expected an empty-script error")
        } catch {
            XCTAssertEqual(error as? SourceError, .invalidResponse("LX source: empty script"))
        }
        let huge = String(repeating: "x", count: LXSourceLibrary.maxScriptBytes + 1)
        do {
            _ = try await library.add(script: huge)
            XCTFail("expected an oversized-script error")
        } catch {
            XCTAssertEqual(error as? SourceError, .invalidResponse("LX source: script too large"))
        }
        let all = await library.loadAll()
        XCTAssertEqual(all, [])
    }

    func testEnableDisableAndMoveToTop() async throws {
        let library = LXSourceLibrary(directory: tempDir())
        let first = try await library.add(script: Self.script)
        let second = try await library.add(script: Self.script)
        let third = try await library.add(script: Self.script)

        var all = try await library.setEnabled(id: second.id, enabled: false)
        XCTAssertFalse(all.first { $0.id == second.id }!.enabled)
        XCTAssertTrue(all.first { $0.id == first.id }!.enabled)

        all = try await library.moveToTop(id: third.id)
        XCTAssertEqual(all.map(\.id), [third.id, first.id, second.id])

        // Moving the top one is a no-op; unknown ids are no-ops.
        all = try await library.moveToTop(id: third.id)
        XCTAssertEqual(all.map(\.id), [third.id, first.id, second.id])
        all = try await library.setEnabled(id: "missing", enabled: false)
        XCTAssertEqual(all.count, 3)
    }

    func testUpdateRefreshesHeaderAndChecksum() async throws {
        let library = LXSourceLibrary(directory: tempDir())
        let added = try await library.add(script: Self.script)
        let updatedScript = """
            /**
             * @name Renamed Source
             * @version 2.0
             */
            lx.send('inited', {});
            """
        let updated = try await library.update(
            id: added.id, script: updatedScript, sources: ["wy": ["flac"]])
        XCTAssertEqual(updated?.info.name, "Renamed Source")
        XCTAssertEqual(updated?.info.version, "2.0")
        XCTAssertEqual(updated?.sources, ["wy": ["flac"]])
        XCTAssertNotEqual(updated?.checksum, added.checksum)
        let text = await library.scriptText(added.id)
        XCTAssertEqual(text, updatedScript)
        let missing = try await library.update(id: "missing", script: updatedScript, sources: [:])
        XCTAssertNil(missing)
    }

    func testUpdateSourcesOnly() async throws {
        let library = LXSourceLibrary(directory: tempDir())
        let added = try await library.add(script: Self.script)
        let updated = try await library.updateSources(id: added.id, sources: ["tx": ["128k", "flac"]])
        XCTAssertEqual(updated?.sources, ["tx": ["128k", "flac"]])
        XCTAssertEqual(updated?.info.name, "Test Source")
        let text = await library.scriptText(added.id)
        XCTAssertEqual(text, Self.script)
    }

    func testRemoveDeletesMetadataAndScript() async throws {
        let library = LXSourceLibrary(directory: tempDir())
        let added = try await library.add(script: Self.script)
        let remaining = try await library.remove(id: added.id)
        XCTAssertEqual(remaining, [])
        let text = await library.scriptText(added.id)
        XCTAssertNil(text)
        // Removing again is a no-op.
        let again = try await library.remove(id: added.id)
        XCTAssertEqual(again, [])
    }

    func testCorruptMetadataReadsAsEmpty() async throws {
        let dir = tempDir()
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        try Data("not json".utf8).write(to: dir.appendingPathComponent("lx-sources.json"))
        let library = LXSourceLibrary(directory: dir)
        let all = await library.loadAll()
        XCTAssertEqual(all, [])
        // And the library still works after that.
        let added = try await library.add(script: Self.script)
        let reloaded = await library.loadAll()
        XCTAssertEqual(reloaded.count, 1)
        XCTAssertEqual(reloaded[0].id, added.id)
    }

    func testUpdateStampsTimesAndCheckOnlyStampsChecked() async throws {
        let library = LXSourceLibrary(directory: tempDir())
        let added = try await library.add(script: Self.script)
        XCTAssertNil(added.updatedAt)
        XCTAssertNil(added.lastCheckedAt)
        // A check with no script change stamps only lastCheckedAt.
        let checked = try await library.recordUpdateCheck(id: added.id)
        XCTAssertNil(checked?.updatedAt)
        XCTAssertNotNil(checked?.lastCheckedAt)
        // A script replacement stamps both.
        let updatedScript = Self.script.replacingOccurrences(of: "@version 1.0", with: "@version 1.1")
        let updated = try await library.update(id: added.id, script: updatedScript, sources: ["tx": ["320k"]])
        XCTAssertNotNil(updated?.updatedAt)
        XCTAssertNotNil(updated?.lastCheckedAt)
        XCTAssertEqual(updated?.info.version, "1.1")
    }
}
