import Foundation

// MARK: - Local folders (Yingxia `LocalFolders`, `LocalFolders.swift`, 65b207d)
//
// A folder on this device, picked in the Files app or Finder.
// Its videos — and, for music, its audio files — play where they
// are. The picker's permission ends with the launch, and the
// bookmark carries it on.
//
// Adaptations for Aloha (Wave 1):
// - Yingxia keeps the folder list in a `local-folders.json` file
//   under its cloud-drive folder and inserts its own Documents
//   folder first (`LocalFolders.swift:50,71-85,107-113,116-133`).
//   Aloha has neither: the plugin has no Documents folder of its
//   own (stated gap — no automatic "On This Device" row), and the
//   folder list lives in the `folders` table of
//   `MusicOwnLibraries.database` (Wave 3, `MusicLocalLibrary`).
//   This file is the bookmark *mechanism* only: `LocalFolder`,
//   `bookmarkData` / `resolve`, `url(of:)` with its opened-access
//   cache, `place` / `clean`, and `list` / `stream` / `download`
//   with iCloud placeholder handling. Music reuses
//   `bookmarkData` / `resolve` / `place`.
// - Yingxia's `CloudFile` does not exist in Aloha; `list`
//   returns `LocalFileEntry` (same fields).
// - Yingxia's `stream` refuses formats its video player cannot
//   play (`CloudFile.playsOriginal`); music has no such gate here
//   — the audio formats live in `MusicLocalLibrary` (Wave 3).
// - The opened-access cache uses an `NSLock` instead of Yingxia's
//   `OSAllocatedUnfairLock` (`import os`, Apple-only), so this
//   file builds on Linux too. Security-scoped access and iCloud
//   download are iOS-only branches; on Linux `download` only
//   checks the file exists.
// - The file-access precedent this reuses is the LX import:
//   `.fileImporter` + `startAccessingSecurityScopedResource`
//   (`LXSourcesView.swift:86,208`).

/// A folder on this device (Yingxia `LocalFolder`,
/// `LocalFolders.swift:15-41`, 65b207d).
public struct LocalFolder: Codable, Hashable, Identifiable, Sendable {
    public var id: String
    public var name: String

    /// Where it was when last opened, shown under its name.
    public var path: String

    /// The system's bookmark for what was picked: the picker's permission ends with the launch, and the bookmark
    /// carries it on. Nil for a folder that needs none.
    public var bookmark: Data?

    /// One file opened with the plugin, not a folder.
    public var isFile: Bool

    public init(id: String = UUID().uuidString, name: String, path: String, bookmark: Data?, isFile: Bool = false) {
        self.id = id; self.name = name; self.path = path; self.bookmark = bookmark; self.isFile = isFile
    }
}

/// One entry in a local folder's listing (Yingxia `CloudFile` as
/// `LocalFolders.list` returns it, `LocalFolders.swift:340-399`,
/// 65b207d, minus the video-only fields).
public struct LocalFileEntry: Hashable, Sendable {
    public let id: String
    public let name: String
    public let isFolder: Bool
    public let size: Int64?
    public let modified: Date?

    public init(id: String, name: String, isFolder: Bool, size: Int64? = nil, modified: Date? = nil) {
        self.id = id; self.name = name; self.isFolder = isFolder; self.size = size; self.modified = modified
    }
}

public enum LocalFolders {

    /// Folders and files opened this launch, by id, and whether their access was started. Access lasts until it is
    /// stopped, so it is started once and kept while the folder is in use: the player reads a file long after
    /// its folder was listed. `freshBookmark` is a bookmark renewed from a stale one (see `url(of:)`); the
    /// folder's owner (Wave 3's library) reads it back with `renewedBookmark(for:)` and re-saves the folder row.
    private static let openedLock = NSLock()
    private static var opened: [String: (url: URL, scoped: Bool, freshBookmark: Data?)] = [:]

    /// A bookmark renewed from a stale one when the folder was last opened, or nil when none was renewed.
    /// Wave 3's library calls this after `url(of:)` and persists the fresh bookmark in the `folders` table.
    public static func renewedBookmark(for id: String) -> Data? {
        withOpened { opened[id]?.freshBookmark }
    }

    /// Stops the kept access for a folder (its row was removed).
    public static func release(_ id: String) {
        let open = withOpened { opened.removeValue(forKey: id) }
        #if os(iOS) || os(macOS)
        if let open, open.scoped { open.url.stopAccessingSecurityScopedResource() }
        #endif
    }

    /// The opened-access cache, under its lock. (`NSLock.withLock`
    /// is not reliably available on Linux, so the lock is taken
    /// explicitly here.)
    private static func withOpened<T>(_ body: () -> T) -> T {
        openedLock.lock()
        defer { openedLock.unlock() }
        return body()
    }

    // MARK: Opening

    /// Where the folder (or file) is now, its access started. A bookmark the system calls stale (the folder was moved
    /// or renamed, or its drive attached again) still opens it, and a fresh bookmark is kept for the folder's owner
    /// to save (see `renewedBookmark(for:)`).
    /// (Yingxia `LocalFolders.url(of:)`, `LocalFolders.swift:236-306`, 65b207d, minus its JSON-store write-back.)
    public static func url(of folder: LocalFolder) throws -> URL {
        if let open = withOpened({ opened[folder.id] }) { return open.url }
        guard let bookmark = folder.bookmark else {
            throw LocalFoldersError.noBookmark(folder.name)
        }
        var stale = false
        let url: URL
        do {
            url = try resolve(bookmark, stale: &stale)
        } catch {
            throw LocalFoldersError.unopenable(folder.name)
        }
        #if os(iOS) || os(macOS)
        let scoped = url.startAccessingSecurityScopedResource()
        #else
        let scoped = false
        #endif
        let freshBookmark = stale ? try? bookmarkData(url) : nil
        // Another call may have opened it meanwhile: one access is kept.
        let kept: URL? = withOpened {
            if let other = opened[folder.id] { return other.url }
            opened[folder.id] = (url, scoped, freshBookmark)
            return nil
        }
        if let kept {
            #if os(iOS) || os(macOS)
            if scoped { url.stopAccessingSecurityScopedResource() }
            #endif
            return kept
        }
        return url
    }

    /// The bookmark for a picked URL. (Yingxia
    /// `LocalFolders.bookmarkData`, `LocalFolders.swift:309-321`,
    /// 65b207d: on macOS a security-scoped bookmark is tried first,
    /// a plain one otherwise; on iOS a plain bookmark. Linux
    /// Foundation has no bookmarks at all.)
    public static func bookmarkData(_ url: URL) throws -> Data {
        #if canImport(Darwin)
        #if os(macOS)
        if let data = try? url.bookmarkData(options: .withSecurityScope, includingResourceValuesForKeys: nil, relativeTo: nil) { return data }
        #endif
        return try url.bookmarkData(options: [], includingResourceValuesForKeys: nil, relativeTo: nil)
        #else
        throw LocalFoldersError.unsupported
        #endif
    }

    /// The URL a bookmark names, and whether the system calls the bookmark stale.
    /// (Yingxia `LocalFolders.resolve`, `LocalFolders.swift:324-334`, 65b207d.)
    public static func resolve(_ bookmark: Data, stale: inout Bool) throws -> URL {
        #if canImport(Darwin)
        #if os(macOS)
        if let url = try? URL(resolvingBookmarkData: bookmark, options: .withSecurityScope, relativeTo: nil, bookmarkDataIsStale: &stale) { return url }
        #endif
        return try URL(resolvingBookmarkData: bookmark, options: [], relativeTo: nil, bookmarkDataIsStale: &stale)
        #else
        throw LocalFoldersError.unsupported
        #endif
    }

    // MARK: Browsing and playing

    /// The files and folders at `path` under `folder`.
    /// (Yingxia `LocalFolders.list`, `LocalFolders.swift:340-360`, 65b207d.)
    public static func list(_ folder: LocalFolder, path: String) async throws -> [LocalFileEntry] {
        let root = try url(of: folder)
        return try await Task.detached {
            if folder.isFile {
                let values = try root.resourceValues(forKeys: [.fileSizeKey, .contentModificationDateKey])
                return [LocalFileEntry(id: "/" + root.lastPathComponent, name: root.lastPathComponent, isFolder: false,
                                       size: values.fileSize.map(Int64.init), modified: values.contentModificationDate)]
            }
            return try list(root, path: path)
        }.value
    }

    /// The files and folders at `path` under `root`. What Files and Finder hide is left out; a file iCloud Drive keeps
    /// only in the cloud (".Film.mkv.icloud") is listed under its own name, and downloads when it plays.
    /// (Yingxia `LocalFolders.list`, `LocalFolders.swift:367-399`, 65b207d.)
    public static func list(_ root: URL, path: String) throws -> [LocalFileEntry] {
        let keys: Set<URLResourceKey> = [.isDirectoryKey, .isPackageKey, .isHiddenKey, .fileSizeKey, .contentModificationDateKey]
        let base = clean(path) == "/" ? "" : clean(path)
        let urls = try FileManager.default.contentsOfDirectory(at: place(path, in: root), includingPropertiesForKeys: Array(keys))
        return urls.compactMap { url in
            var name = url.lastPathComponent
            let values = try? url.resourceValues(forKeys: keys)
            if name.hasPrefix(".") {
                guard name.hasSuffix(".icloud"), name.count > 8 else { return nil }
                name = String(name.dropFirst().dropLast(7))
                return LocalFileEntry(id: base + "/" + name, name: name, isFolder: false, modified: values?.contentModificationDate)
            }
            guard values?.isHidden != true else { return nil }
            return LocalFileEntry(id: base + "/" + name, name: name, isFolder: values?.isDirectory == true && values?.isPackage != true,
                                  size: values?.fileSize.map(Int64.init), modified: values?.contentModificationDate)
        }
    }

    /// A file's address: the player reads it where it is.
    /// (Yingxia `LocalFolders.stream`, `LocalFolders.swift:404-410`, 65b207d, minus its video-format gate.)
    public static func stream(_ folder: LocalFolder, path: String, name: String) async throws -> URL {
        try await file(folder, path: path)
    }

    private static func file(_ folder: LocalFolder, path: String) async throws -> URL {
        let root = try url(of: folder)
        let url = folder.isFile ? root : place(path, in: root)
        try await download(url)
        guard FileManager.default.fileExists(atPath: url.path) else { throw LocalFoldersError.missingFile }
        return url
    }

    /// A file iCloud Drive keeps only in the cloud comes down before it plays. A coordinated read waits for it: read
    /// in place, each range the player asks for would wait instead.
    /// (Yingxia `LocalFolders.download`, `LocalFolders.swift:445-469`, 65b207d.)
    public static func download(_ url: URL) async throws {
        #if os(iOS)
        let values = try? url.resourceValues(forKeys: [.isUbiquitousItemKey, .ubiquitousItemDownloadingStatusKey])
        // Listed as ".Film.mkv.icloud" where the system still shows such files by that name.
        let placeholder = url.deletingLastPathComponent().appending(component: "." + url.lastPathComponent + ".icloud")
        guard values?.isUbiquitousItem == true && values?.ubiquitousItemDownloadingStatus != .current
                || FileManager.default.fileExists(atPath: placeholder.path) else { return }
        try? FileManager.default.startDownloadingUbiquitousItem(at: url)
        try await Task.detached {
            var failure: NSError?
            NSFileCoordinator().coordinate(readingItemAt: url, options: [], error: &failure) { _ in }
            if let failure { throw failure }
        }.value
        #else
        guard FileManager.default.fileExists(atPath: url.path) else { throw LocalFoldersError.missingFile }
        #endif
    }

    /// "/" or "/a/b", with no "." or "..", so a path never leaves its folder.
    /// (Yingxia `LocalFolders.clean`, `LocalFolders.swift:474-478`, 65b207d.)
    public static func clean(_ path: String) -> String {
        "/" + path.split(separator: "/").filter { $0 != "." && $0 != ".." }.joined(separator: "/")
    }

    /// The URL of `path` under `root`; the path can never leave its folder.
    /// (Yingxia `LocalFolders.place`, `LocalFolders.swift:481-485`, 65b207d.)
    public static func place(_ path: String, in root: URL) -> URL {
        clean(path).split(separator: "/").reduce(root) { $0.appending(component: String($1)) }
    }
}

/// Failures opening a local folder. User-facing texts belong to the
/// Wave 3 UI; these carry the folder name for the message.
public enum LocalFoldersError: Error, LocalizedError {
    case noBookmark(String)
    case unopenable(String)
    case missingFile
    case unsupported

    public var errorDescription: String? {
        switch self {
        case .noBookmark(let name): return "\(name) has no saved access. Remove it and add it again."
        case .unopenable(let name): return "\(name) can't be opened any more. Remove it and add it again."
        case .missingFile: return "This file no longer exists."
        case .unsupported: return "Local folders aren't available on this platform."
        }
    }
}
