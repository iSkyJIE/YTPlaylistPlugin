import SwiftUI

// MARK: - Saved cover image (1.0.81)
//
// A cover that prefers the saved file over the network — Yingxia
// `PosterLoader` (`App/GlassKit.swift:1471`): "Saved songs keep
// their covers, for listening with no connection." The saved file
// is read as image data (not handed to `AsyncImage` as a file
// URL), so the offline path does not depend on how `AsyncImage`
// treats file URLs; when there is no saved file the view is
// exactly today's `AsyncImage`, and when there is no cover at
// all it is the caller's placeholder. A saved file that fails to
// decode falls back to the network, never to a blank.

/// Decoded saved covers by file stamp (path + size +
/// mtime), so a rebuilt row seeds its saved cover
/// synchronously instead of flashing the placeholder
/// while the file re-reads (1.0.117; Yingxia's loader
/// holds every cover it showed, `PosterLoader.cached`,
/// `App/GlassKit.swift:1445`). NSCache evicts under
/// pressure; a changed file stamps differently and
/// misses. File scope: static stored properties are
/// not supported in generic types (1.0.119).
private let decodedLocals = NSCache<NSString, UIImage>()

/// A cover image: the saved file when `local` is set, else the
/// remote URL through `CachedCoverImage` (1.0.117: the
/// synchronous-seeded cache path, Yingxia `PosterImage`
/// `App/GlassKit.swift:1558` — a rebuilt row draws its cover
/// in the first frame instead of re-fetching through
/// `AsyncImage`). Same `(content, placeholder)` shape as
/// `AsyncImage`, so call sites swap one token.
struct SavedCoverImage<Content: View, Placeholder: View>: View {
    let remote: URL?
    let local: URL?
    let content: (Image) -> Content
    let placeholder: () -> Placeholder
    @State private var localImage: UIImage?

    private static func localKey(_ url: URL) -> String? {
        guard let values = try? url.resourceValues(forKeys: [.fileSizeKey, .contentModificationDateKey]),
              let size = values.fileSize,
              let modified = values.contentModificationDate else { return nil }
        return "\(url.path)|\(size)|\(modified.timeIntervalSince1970)"
    }
    /// The remote cover when it is one of the listener's own
    /// (`yingxia-music://`, 1.0.93 — see `CachedCoverImage`):
    /// `AsyncImage` cannot fetch that scheme, so it is loaded
    /// through `MusicOwnArtwork.data(for:)` instead.
    @State private var ownImage: UIImage?

    init(
        remote: URL?,
        local: URL?,
        @ViewBuilder content: @escaping (Image) -> Content,
        @ViewBuilder placeholder: @escaping () -> Placeholder
    ) {
        self.remote = remote
        self.local = local
        self.content = content
        self.placeholder = placeholder
        if let local, let key = Self.localKey(local) {
            _localImage = State(initialValue: decodedLocals.object(forKey: key as NSString))
        }
    }

    var body: some View {
        Group {
            if let localImage {
                content(Image(uiImage: localImage))
            } else if let ownImage {
                content(Image(uiImage: ownImage))
            } else if let remote, !MusicOwnArtwork.handles(remote) {
                CachedCoverImage(url: remote, content: content, placeholder: placeholder)
            } else {
                placeholder()
            }
        }
        .task(id: local) {
            guard let local else { localImage = nil; return }
            if let key = Self.localKey(local),
               let cached = decodedLocals.object(forKey: key as NSString) {
                localImage = cached
                return
            }
            localImage = nil
            // (1.0.133) File read + decode detached, bounded
            // (see CoverDecode): this ran on the main actor
            // per row while scrolling.
            let image = await Task.detached(priority: .userInitiated) { () -> UIImage? in
                guard let data = try? Data(contentsOf: local) else { return nil }
                return CoverDecode.image(from: data)
            }.value
            guard let image, !Task.isCancelled else { return }
            if let key = Self.localKey(local) {
                decodedLocals.setObject(image, forKey: key as NSString,
                                        cost: CoverDecode.cost(of: image))
            }
            localImage = image
        }
        .task(id: remote) {
            ownImage = nil
            guard let remote, MusicOwnArtwork.handles(remote),
                  let data = await MusicOwnArtwork.data(for: remote),
                  !Task.isCancelled else { return }
            let image = await Task.detached(priority: .userInitiated) {
                CoverDecode.image(from: data)
            }.value
            guard let image, !Task.isCancelled else { return }
            ownImage = image
        }
    }
}
