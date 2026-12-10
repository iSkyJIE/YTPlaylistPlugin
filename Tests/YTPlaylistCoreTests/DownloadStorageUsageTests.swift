import Foundation
import XCTest
@testable import AlohaCore

// The storage card's inputs (1.0.82): the bytes the cache holds
// against the device's capacity and free space — Yingxia
// `StorageCard` (`App/DownloadsView.swift:1249-1373`, 36053c0).
// These tests pin the new contract; they call the new APIs, so
// old code does not compile.

final class DownloadStorageUsageTests: XCTestCase {

    func testOtherSubtractsDownloadsAndFree() {
        let usage = DownloadStorageUsage(downloads: 100, capacity: 1000, available: 600)
        XCTAssertEqual(usage.other, 300)
    }

    func testOtherClampsAtZero() {
        // Cache + free already exceed the device: nothing is
        // "other" — the bar never draws a negative segment.
        let usage = DownloadStorageUsage(downloads: 900, capacity: 1000, available: 600)
        XCTAssertEqual(usage.other, 0)
    }

    func testOtherIsZeroWithoutCapacity() {
        let usage = DownloadStorageUsage(downloads: 100, capacity: nil, available: 600)
        XCTAssertEqual(usage.other, 0)
    }

    func testFractionDividesByCapacity() {
        let usage = DownloadStorageUsage(downloads: 250, capacity: 1000, available: 600)
        XCTAssertEqual(usage.fraction(of: 250), 0.25, accuracy: 0.0001)
        XCTAssertEqual(usage.fraction(of: 1000), 1.0, accuracy: 0.0001)
    }

    func testFractionIsZeroWithoutCapacity() {
        let usage = DownloadStorageUsage(downloads: 250, capacity: nil, available: 600)
        XCTAssertEqual(usage.fraction(of: 250), 0)
        let zero = DownloadStorageUsage(downloads: 250, capacity: 0, available: 0)
        XCTAssertEqual(zero.fraction(of: 250), 0)
    }

    func testMeasureSumsDirectoryTree() throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        // Audio + HLS folder (playlist + parts) + lyric sidecar
        // + shared cover + bookkeeping file: the walk counts
        // every regular file under the downloads directory.
        try Data(count: 100).write(to: root.appendingPathComponent("song.m4a"))
        let folder = root.appendingPathComponent("song-hls", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try Data(count: 50).write(to: folder.appendingPathComponent("index.m3u8"))
        let parts = folder.appendingPathComponent("parts", isDirectory: true)
        try FileManager.default.createDirectory(at: parts, withIntermediateDirectories: true)
        try Data(count: 200).write(to: parts.appendingPathComponent("a.ts"))
        try Data(count: 30).write(to: root.appendingPathComponent("song.lyrics.json"))
        let artwork = root.appendingPathComponent("Artwork", isDirectory: true)
        try FileManager.default.createDirectory(at: artwork, withIntermediateDirectories: true)
        try Data(count: 40).write(to: artwork.appendingPathComponent("abc123"))
        try Data(count: 10).write(to: root.appendingPathComponent("downloads.json"))
        let usage = DownloadStorageUsage.measure(downloadsDirectory: root)
        XCTAssertEqual(usage.downloads, 100 + 50 + 200 + 30 + 40 + 10)
    }

    func testMeasureIgnoresMissingDirectory() {
        let missing = FileManager.default.temporaryDirectory
            .appendingPathComponent(UUID().uuidString, isDirectory: true)
        let usage = DownloadStorageUsage.measure(downloadsDirectory: missing)
        XCTAssertEqual(usage.downloads, 0)
    }

    func testMeasureVolumeValuesAreConsistent() throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let usage = DownloadStorageUsage.measure(downloadsDirectory: root)
        if let capacity = usage.capacity {
            XCTAssertGreaterThan(capacity, 0)
            if let available = usage.available {
                XCTAssertGreaterThanOrEqual(available, 0)
                XCTAssertLessThanOrEqual(available, capacity)
            }
        }
    }

    func testStoreRefreshUpdatesStorageUsage() throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent(UUID().uuidString, isDirectory: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let store = DownloadsStore(directory: root)
        XCTAssertEqual(store.storageUsage.downloads, 0)
        try Data(count: 123).write(to: root.appendingPathComponent("song.m4a"))
        store.refresh()
        // refresh() rewrites the (empty) index, so the walk counts
        // the audio file plus the index bookkeeping file.
        let attributes = try? FileManager.default.attributesOfItem(
            atPath: root.appendingPathComponent("downloads.json").path)
        let indexSize = (attributes?[.size] as? NSNumber)?.int64Value ?? 0
        XCTAssertGreaterThan(indexSize, 0)
        XCTAssertEqual(store.storageUsage.downloads, 123 + indexSize)
    }
}
