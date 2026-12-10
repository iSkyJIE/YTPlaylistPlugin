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
enum MusicPlaylistArtwork {
    static func root(directory: URL) -> URL {
        directory.appending(path: "PlaylistArtwork", directoryHint: .isDirectory)
    }

    static func file(id: String, directory: URL) -> URL {
        root(directory: directory).appending(path: id + ".jpg")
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

    static func save(_ jpeg: Data, id: String, directory: URL) throws {
        try FileManager.default.createDirectory(at: root(directory: directory), withIntermediateDirectories: true)
        try jpeg.write(to: file(id: id, directory: directory), options: .atomic)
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

    static func remove(id: String, directory: URL) {
        try? FileManager.default.removeItem(at: file(id: id, directory: directory))
    }
}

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
            custom = await Task.detached(priority: .userInitiated) {
                MusicPlaylistArtwork.load(id: id, directory: directory)
            }.value
        }
    }
}
