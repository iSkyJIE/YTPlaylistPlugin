import XCTest
@testable import YTPlaylistCore

// Music extensions (Phase 4): header parsing + library CRUD.
// Local files only — no network, no JavaScript.

final class ExtLibraryTests: XCTestCase {

    private func tempDir() -> URL {
        FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    }

    private let sampleScript = """
    // @name Sample Ext
    // @version 1.2.3
    // @description A sample extension.
    // @author Tester
    ext.register({ name: "sample" });
    """

    func testHeaderParse() {
        let header = ExtHeader.parse(sampleScript)
        XCTAssertEqual(header.name, "Sample Ext")
        XCTAssertEqual(header.version, "1.2.3")
        XCTAssertEqual(header.description, "A sample extension.")
        XCTAssertEqual(header.author, "Tester")
    }

    func testHeaderParseDefaults() {
        let header = ExtHeader.parse("ext.register({});")
        XCTAssertEqual(header.name, "Extension")
        XCTAssertEqual(header.version, "")
    }

    func testHeaderLongValuesTruncated() {
        let longName = String(repeating: "x", count: 300)
        let header = ExtHeader.parse("// @name \(longName)\n")
        XCTAssertLessThanOrEqual(header.name.count, 200)
    }

    func testAddAndLoadRoundTrip() async throws {
        let library = ExtLibrary(directory: tempDir())
        let ext = try await library.add(script: sampleScript, platforms: [.qq])
        let all = await library.loadAll()
        XCTAssertEqual(all.count, 1)
        XCTAssertEqual(all[0].id, ext.id)
        XCTAssertEqual(all[0].name, "Sample Ext")
        XCTAssertEqual(all[0].platforms, [.qq])
        XCTAssertTrue(all[0].enabled)
        let script = await library.scriptText(ext.id)
        XCTAssertEqual(script, sampleScript)
    }

    func testAddEmptyScriptThrows() async {
        let library = ExtLibrary(directory: tempDir())
        do {
            _ = try await library.add(script: "   ")
            XCTFail("empty script must throw")
        } catch let error as SourceError {
            XCTAssertEqual(error, .invalidResponse("Extension: empty script"))
        } catch {
            XCTFail("wrong error type: \(error)")
        }
    }

    func testSetEnabled() async throws {
        let library = ExtLibrary(directory: tempDir())
        let ext = try await library.add(script: sampleScript)
        try await library.setEnabled(ext.id, enabled: false)
        let disabled = await library.loadAll()
        XCTAssertFalse(disabled[0].enabled)
        try await library.setEnabled(ext.id, enabled: true)
        let enabled = await library.loadAll()
        XCTAssertTrue(enabled[0].enabled)
    }

    func testMoveToTop() async throws {
        let library = ExtLibrary(directory: tempDir())
        let first = try await library.add(script: sampleScript)
        let secondScript = sampleScript.replacingOccurrences(of: "Sample Ext", with: "Second Ext")
        let second = try await library.add(script: secondScript)
        let before = await library.loadAll()
        XCTAssertEqual(before.map(\.id), [first.id, second.id])
        try await library.moveToTop(second.id)
        let after = await library.loadAll()
        XCTAssertEqual(after.map(\.id), [second.id, first.id])
    }

    func testRemoveDeletesMetadataAndScript() async throws {
        let library = ExtLibrary(directory: tempDir())
        let ext = try await library.add(script: sampleScript)
        try await library.remove(ext.id)
        let remaining = await library.loadAll()
        XCTAssertTrue(remaining.isEmpty)
        let script = await library.scriptText(ext.id)
        XCTAssertNil(script)
    }

    func testCorruptMetadataReadsEmpty() async throws {
        let dir = tempDir()
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        try "not json".write(to: dir.appendingPathComponent("extensions.json"), atomically: true, encoding: .utf8)
        let library = ExtLibrary(directory: dir)
        let loaded = await library.loadAll()
        XCTAssertTrue(loaded.isEmpty)
    }

    func testUpdateReparsesHeader() async throws {
        let library = ExtLibrary(directory: tempDir())
        let ext = try await library.add(script: sampleScript, platforms: [.qq])
        let updated = try await library.update(
            ext, script: sampleScript.replacingOccurrences(of: "1.2.3", with: "2.0.0"),
            platforms: [.netease])
        XCTAssertEqual(updated.version, "2.0.0")
        XCTAssertEqual(updated.platforms, [.netease])
        let loaded = await library.loadAll()
        XCTAssertEqual(loaded[0].version, "2.0.0")
    }
}
