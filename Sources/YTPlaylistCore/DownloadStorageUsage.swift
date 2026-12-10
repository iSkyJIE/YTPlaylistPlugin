import Foundation

/// Storage used by the downloads against the rest of the device
/// — the inputs of Yingxia's `StorageCard`
/// (`App/DownloadsView.swift:1249-1373`, 36053c0): `usage.downloads`
/// is the bytes the cache holds, `usage.capacity` the device
/// total and `usage.available` the free space. Both volume figures
/// are nil when the volume cannot be read, and the card then shows
/// no free figure and no bar (`:1277`, `:1293`). Yingxia's own
/// `measure()` internals were not re-read — the card's inputs are
/// the ported contract; the measurement below is Aloha's own,
/// using the standard volume keys and a directory walk.
public struct DownloadStorageUsage: Equatable, Sendable {
    /// Bytes the cache holds on disk.
    public var downloads: Int64
    /// Total device capacity, when the volume reports it.
    public var capacity: Int64?
    /// Free space on the device, when the volume reports it.
    public var available: Int64?

    public init(downloads: Int64, capacity: Int64?, available: Int64?) {
        self.downloads = downloads
        self.capacity = capacity
        self.available = available
    }

    /// Bytes the device holds that are neither the cache nor free
    /// — Yingxia's `other` (`DownloadsView.swift:1265`):
    /// `max(0, capacity - free - downloads)`. 0 with no capacity.
    public var other: Int64 {
        guard let capacity else { return 0 }
        return max(0, capacity - (available ?? 0) - downloads)
    }

    /// Share of the device a byte count takes, for the segmented
    /// bar (`:1299`): `width * bytes / capacity`. 0 with no
    /// capacity.
    public func fraction(of bytes: Int64) -> Double {
        guard let capacity, capacity > 0 else { return 0 }
        return Double(max(0, bytes)) / Double(capacity)
    }

    /// Measure the cache on disk: every regular file under the
    /// downloads directory — audio files, HLS folders (playlist +
    /// parts), lyric sidecars, the queue's `.part` files and the
    /// index / collections / pending bookkeeping files — plus the
    /// shared `Artwork` folder, which lives inside the downloads
    /// directory (`DownloadsStore.artworkDirectoryName`), so the
    /// one walk counts it too. Volume capacity and free space come
    /// from the directory's volume; both nil when unreadable.
    public static func measure(downloadsDirectory: URL) -> DownloadStorageUsage {
        let downloads = directorySize(of: downloadsDirectory)
        let values = try? downloadsDirectory.resourceValues(
            forKeys: [.volumeTotalCapacityKey, .volumeAvailableCapacityKey])
        let capacity = values?.volumeTotalCapacity.map(Int64.init)
        let available = values?.volumeAvailableCapacity.map(Int64.init)
        return DownloadStorageUsage(downloads: downloads, capacity: capacity, available: available)
    }

    /// The bytes in a folder, recursively — a missing folder is 0.
    /// (The store's own folder sizing delegates here.)
    public static func directorySize(of url: URL) -> Int64 {
        guard let enumerator = FileManager.default.enumerator(
            at: url, includingPropertiesForKeys: [.fileSizeKey, .isDirectoryKey]) else { return 0 }
        var total: Int64 = 0
        for case let fileURL as URL in enumerator {
            let values = try? fileURL.resourceValues(forKeys: [.fileSizeKey, .isDirectoryKey])
            guard values?.isDirectory != true else { continue }
            total += Int64(values?.fileSize ?? 0)
        }
        return total
    }
}
