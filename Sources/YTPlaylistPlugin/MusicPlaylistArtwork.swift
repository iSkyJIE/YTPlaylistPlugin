import SwiftUI

// MARK: - Playlist artwork (1.0.99)
//
// A playlist's own photo (Yingxia #3552): the photo it was given, else the first song's cover.
// Yingxia `MusicPlaylistArtwork` (`Sources/TVCore/MusicPlaylists.swift:9-45`, HEAD 1e1ac37) keeps
// the photo in a file beside the playlists (its root is the app's Application Support); the
// playlists themselves live in user defaults, and a picture does not belong there. Aloha keeps its
// playlists in `playlists.json` under the module's data directory (see `PlaylistStore`), so the
// photos live beside it, in `PlaylistArtwork/`, one `<id>.jpg` per playlist — the same layout,
// rooted at the directory the host hands the module instead of Application Support.
//
// `prepare`/`load` use `UIImage` (Yingxia uses `NovelBackgroundImage.prepare`/`decode`,
// `Sources/TVCore/NovelReaderStyle.swift:44-80`: a JPEG at most 512 pixels on its longer side,
// 0.85 quality, upright). This file is plugin-target only, so UIKit is available; the core
// target stays Linux-clean (no CoreGraphics there).

/// The photo a playlist was given, kept in a file beside the playlists and drawn in place of the
/// first song's cover (Yingxia `MusicPlaylistArtwork`, HEAD 1e1ac37).
///
/// (1.0.112) The same `<id>.jpg` also holds the collage cover Jack asked for on YouTube /
/// Spotify imports — the first four songs' covers composed into one square (`PlaylistCollage`
/// in Core picks the covers and the layout). Two sidecar files tell the three kinds of picture
/// apart, so generation never overwrites a picture a person chose:
/// - `<id>.collage` — the jpg is a generated collage; its contents are the fingerprint of the
///   cover URLs it was made from, so a refresh that changes the first songs re-makes it.
/// - `<id>.noartwork` — the listener removed the picture; no collage is generated again until
///   they choose one (choosing clears it).
/// A jpg with neither sidecar is a chosen photo (or an import's source cover) and is never
/// touched by collage generation. Deleting the playlist removes all three files.
enum MusicPlaylistArtwork {
    static func root(directory: URL) -> URL {
        directory.appending(path: "PlaylistArtwork", directoryHint: .isDirectory)
    }

    static func file(id: String, directory: URL) -> URL {
        root(directory: directory).appending(path: id + ".jpg")
    }

    private static func collageMarker(id: String, directory: URL) -> URL {
        root(directory: directory).appending(path: id + ".collage")
    }

    private static func removedMarker(id: String, directory: URL) -> URL {
        root(directory: directory).appending(path: id + ".noartwork")
    }

    /// The picked picture's data (JPEG, HEIC, PNG…) as a JPEG at most 512 pixels on its longer side;
    /// nil when it isn't an image (Yingxia `prepare`, via `NovelBackgroundImage.prepare(data, maxPixels: 512)`).
    static func prepare(_ data: Data) -> Data? {
        guard let image = UIImage(data: data) else { return nil }
        let longest = max(image.size.width, image.size.height)
        guard longest > 0 else { return nil }
        let scale = min(1, 512 / longest)
        let size = CGSize(width: image.size.width * scale, height: image.size.height * scale)
        // Drawing into a context normalizes the orientation (Yingxia's thumbnail transform does the same).
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        let resized = UIGraphicsImageRenderer(size: size, format: format).image { _ in
            image.draw(in: CGRect(origin: .zero, size: size))
        }
        return resized.jpegData(compressionQuality: 0.85)
    }

    /// Save a picture a person (or an import's source) gave the list. It replaces whatever
    /// was there — collage included — and clears both sidecars: from here the jpg is chosen,
    /// and collage generation leaves it alone.
    static func save(_ jpeg: Data, id: String, directory: URL) throws {
        try FileManager.default.createDirectory(at: root(directory: directory), withIntermediateDirectories: true)
        try jpeg.write(to: file(id: id, directory: directory), options: .atomic)
        try? FileManager.default.removeItem(at: collageMarker(id: id, directory: directory))
        try? FileManager.default.removeItem(at: removedMarker(id: id, directory: directory))
    }

    /// The saved photo, decoded; nil when the playlist has none. Off the main thread by the caller
    /// (Yingxia `load`, via `NovelBackgroundImage.decode(data, maxPixels: 512)`).
    static func load(id: String, directory: URL) -> UIImage? {
        guard let data = try? Data(contentsOf: file(id: id, directory: directory)) else { return nil }
        return UIImage(data: data)
    }

    static func exists(id: String, directory: URL) -> Bool {
        FileManager.default.fileExists(atPath: file(id: id, directory: directory).path)
    }

    /// The listener removed the picture: the jpg and its collage marker go, and the removal
    /// is remembered so no collage grows back on its own. Choosing a picture clears it.
    static func remove(id: String, directory: URL) {
        try? FileManager.default.removeItem(at: file(id: id, directory: directory))
        try? FileManager.default.removeItem(at: collageMarker(id: id, directory: directory))
        try? FileManager.default.createDirectory(at: root(directory: directory), withIntermediateDirectories: true)
        try? Data().write(to: removedMarker(id: id, directory: directory), options: .atomic)
    }

    /// The playlist itself is gone: every file it had here goes, removal memory included —
    /// importing the same list again starts clean and gets its collage.
    static func removeAll(id: String, directory: URL) {
        try? FileManager.default.removeItem(at: file(id: id, directory: directory))
        try? FileManager.default.removeItem(at: collageMarker(id: id, directory: directory))
        try? FileManager.default.removeItem(at: removedMarker(id: id, directory: directory))
    }

    // MARK: Collage cover (1.0.112)

    /// Lists whose collage is being made right now, so the import path, a refresh and the
    /// backfill cannot compose the same list twice at once.
    private static let generatingLock = NSLock()
    nonisolated(unsafe) private static var generating: Set<String> = []

    /// Make (or re-make) the collage cover for a YouTube / Spotify import, when it needs
    /// one: no picture yet, or the stored collage was made from different first songs.
    /// Never touches a chosen photo or a removed picture. Covers come through the shared
    /// `CoverImageCache`; a cover that cannot be fetched is left out of the composition
    /// (the marker records only the covers actually used, so a later refresh or launch
    /// retries the missing one), and no cover at all saves nothing — the import never
    /// fails over its cover. Returns true when a new collage was written.
    static func ensureCollage(for playlist: SavedPlaylist, directory: URL) async -> Bool {
        guard PlaylistCollage.isCandidate(playlist) else { return false }
        let urls = PlaylistCollage.coverURLs(tracks: playlist.tracks)
        guard !urls.isEmpty else { return false }
        let id = playlist.playlistId
        guard !FileManager.default.fileExists(atPath: removedMarker(id: id, directory: directory).path) else { return false }
        if exists(id: id, directory: directory) {
            // A jpg with no collage marker is a chosen photo (or a source cover): hands off.
            guard let marker = try? String(contentsOf: collageMarker(id: id, directory: directory), encoding: .utf8) else { return false }
            guard marker != PlaylistCollage.fingerprint(urls: urls) else { return false }
        }
        let claimed = generatingLock.withLock { generating.insert(id).inserted }
        guard claimed else { return false }
        defer { generatingLock.withLock { _ = generating.remove(id) } }

        let fetched = await fetchCovers(urls)
        let pairs = zip(urls, fetched).compactMap { url, data in
            data.flatMap { UIImage(data: $0) }.map { (url, $0) }
        }
        guard !pairs.isEmpty, let jpeg = compose(pairs.map(\.1)) else { return false }
        // A photo chosen while the covers were downloading wins over the collage.
        if exists(id: id, directory: directory),
           !FileManager.default.fileExists(atPath: collageMarker(id: id, directory: directory).path) {
            return false
        }
        do {
            try FileManager.default.createDirectory(at: root(directory: directory), withIntermediateDirectories: true)
            try jpeg.write(to: file(id: id, directory: directory), options: .atomic)
            let used = pairs.map(\.0)
            try PlaylistCollage.fingerprint(urls: used)
                .write(to: collageMarker(id: id, directory: directory), atomically: true, encoding: .utf8)
            return true
        } catch {
            return false
        }
    }

    /// The covers, in order, nil where one could not be fetched — bounded at 10 seconds
    /// (the import cover's bound) so a dead cover host cannot hold the import open; the
    /// shared cache keeps whatever did arrive.
    private static func fetchCovers(_ urls: [URL]) async -> [Data?] {
        await withTaskGroup(of: [Data?]?.self) { group in
            group.addTask {
                await withTaskGroup(of: (Int, Data?).self) { inner in
                    for (index, url) in urls.enumerated() {
                        inner.addTask {
                            (index, await CoverImageCache.shared.data(for: url))
                        }
                    }
                    var result = [Data?](repeating: nil, count: urls.count)
                    for await (index, data) in inner { result[index] = data }
                    return result
                }
            }
            group.addTask {
                try? await Task.sleep(nanoseconds: 10_000_000_000)
                return nil
            }
            let first = await group.next() ?? nil
            group.cancelAll()
            return first ?? [Data?](repeating: nil, count: urls.count)
        }
    }

    /// The covers composed into one square JPEG: 512 pixels (the size `prepare` caps a
    /// chosen photo at, crisp on the 148pt shelf card), each cover centre-cropped to its
    /// tile — YouTube covers are 16:9, and a quadrant is square.
    private static func compose(_ images: [UIImage]) -> Data? {
        let side: CGFloat = 512
        let tiles = PlaylistCollage.layout(count: images.count)
        guard tiles.count == images.count else { return nil }
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        let collage = UIGraphicsImageRenderer(size: CGSize(width: side, height: side), format: format).image { _ in
            for (image, tile) in zip(images, tiles) {
                let rect = CGRect(x: tile.x * side, y: tile.y * side,
                                  width: tile.width * side, height: tile.height * side)
                // Centre-crop: scale to fill the tile, overflow centred and clipped.
                let scale = max(rect.width / image.size.width, rect.height / image.size.height)
                let drawn = CGSize(width: image.size.width * scale, height: image.size.height * scale)
                let origin = CGPoint(x: rect.midX - drawn.width / 2, y: rect.midY - drawn.height / 2)
                UIGraphicsGetCurrentContext()?.saveGState()
                UIRectClip(rect)
                image.draw(in: CGRect(origin: origin, size: drawn))
                UIGraphicsGetCurrentContext()?.restoreGState()
            }
        }
        return collage.jpegData(compressionQuality: 0.85)
    }
}

/// Decoded playlist pictures by file stamp, so a rebuilt
/// row draws its picture in the first frame instead of
/// the fallback until the file re-reads (1.0.117, Yingxia
/// `PosterImage.shown`, `App/GlassKit.swift:1558`). The
/// stamp (path + size + mtime) makes a replaced picture
/// miss and reload; `revision` still forces the task.
/// File scope: static stored properties are not
/// supported in generic types (1.0.119).
private let decodedPlaylistArtwork = NSCache<NSString, UIImage>()

/// A playlist's cover (Yingxia `PlaylistArtwork`, `App/MusicPlaylistViews.swift:11-33`, HEAD 1e1ac37):
/// the photo it was given, else the caller's fallback (the first song's cover, as every call site
/// draws it today). `revision` redraws it after a new photo is saved or the old one removed.
/// `directory` is the module's data directory (`viewModel.context.storage.dataDirectory`).
struct PlaylistArtwork<Fallback: View>: View {
    let playlistId: String
    let directory: URL
    var size: CGFloat
    var revision = 0
    @ViewBuilder let fallback: () -> Fallback
    @State private var custom: UIImage?

    private static func stamp(id: String, directory: URL) -> String? {
        let file = MusicPlaylistArtwork.file(id: id, directory: directory)
        guard let values = try? file.resourceValues(forKeys: [.fileSizeKey, .contentModificationDateKey]),
              let size = values.fileSize,
              let modified = values.contentModificationDate else { return nil }
        return "\(file.path)|\(size)|\(modified.timeIntervalSince1970)"
    }

    init(playlistId: String, directory: URL, size: CGFloat, revision: Int = 0,
         @ViewBuilder fallback: @escaping () -> Fallback) {
        self.playlistId = playlistId
        self.directory = directory
        self.size = size
        self.revision = revision
        self.fallback = fallback
        if let stamp = Self.stamp(id: playlistId, directory: directory) {
            _custom = State(initialValue: decodedPlaylistArtwork.object(forKey: stamp as NSString))
        }
    }

    var body: some View {
        Group {
            if let custom {
                Image(uiImage: custom)
                    .resizable().aspectRatio(1, contentMode: .fill)
                    .frame(width: size, height: size)
                    .clipShape(RoundedRectangle(cornerRadius: max(4, size * 0.12), style: .continuous))
            } else {
                fallback()
            }
        }
        .task(id: "\(playlistId)#\(revision)") {
            let id = playlistId
            if let stamp = Self.stamp(id: id, directory: directory),
               let held = decodedPlaylistArtwork.object(forKey: stamp as NSString) {
                custom = held
                return
            }
            let loaded = await Task.detached(priority: .userInitiated) {
                MusicPlaylistArtwork.load(id: id, directory: directory)
            }.value
            if let loaded, let stamp = Self.stamp(id: id, directory: directory) {
                decodedPlaylistArtwork.setObject(loaded, forKey: stamp as NSString)
            }
            custom = loaded
        }
    }
}
