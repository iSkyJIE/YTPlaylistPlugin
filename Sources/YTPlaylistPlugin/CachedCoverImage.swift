import SwiftUI

// MARK: - Cached cover image (1.0.87)
//
// A cover through the shared `CoverImageCache` — Yingxia
// `PosterImage` (`App/GlassKit.swift:1538` at 903fe33): the
// loader already holds a cover it showed before, so a rebuilt
// row draws it in its first frame instead of the placeholder
// until the load answers (`PosterImage.shown`, `:1558`, seeded
// from the synchronous `PosterLoader.cached`, `:1445`), and a
// cover that failed once is asked again after a moment, once,
// instead of leaving the placeholder until the viewer scrolls
// away and back (`:1572-1586`). Same `(content, placeholder)`
// shape as `AsyncImage` and `SavedCoverImage`, so call sites
// swap one token. Unlike `AsyncImage`, there is no second
// network fetch while the cache is fetching: the cache is the
// only fetcher. (1.0.115: the first-frame seed is real now —
// before, `@State` started nil and the cover always arrived
// asynchronously, so a rebuilt shelf card flashed its
// placeholder; Jack 2026-12-11, home shelves refreshing or
// disappearing when a Recently Played song is tapped.)
//
// (1.0.117) Every home surface routes through this now —
// shelves, Continue card, history rows, liked rows and the
// saved-cover path — as Yingxia draws every cover through
// `MusicArtwork` → `PosterImage` (`App/MusicMiniPlayer.swift:6-40`).

/// Decoded peeks by URL, so `shown` evaluating on every
/// body pass returns the held image instead of decoding
/// the cached bytes again (Yingxia's loader holds decoded
/// bitmaps, `PosterLoader.cached`, `App/GlassKit.swift:1445`).
/// File scope: static stored properties are not
/// supported in generic types (1.0.119).
private let decodedPeeks = NSCache<NSString, UIImage>()

/// A cover image from the cache, else the placeholder. Same
/// `(content, placeholder)` shape as `AsyncImage`, so call sites
/// swap one token.
struct CachedCoverImage<Content: View, Placeholder: View>: View {
    let url: URL?
    let content: (Image) -> Content
    let placeholder: () -> Placeholder
    @State private var image: UIImage?
    /// Which URL `image` belongs to, so a view reused for a
    /// different cover never draws the previous one while the
    /// new load runs.
    @State private var imageURL: URL?

    init(
        url: URL?,
        @ViewBuilder content: @escaping (Image) -> Content,
        @ViewBuilder placeholder: @escaping () -> Placeholder
    ) {
        self.url = url
        self.content = content
        self.placeholder = placeholder
        // Seeded from the cache's synchronous memory read, so a
        // rebuilt card draws its cover in its first frame
        // (Yingxia `PosterImage.shown`, `App/GlassKit.swift:1558`
        // at 903fe33).
        let seeded = Self.peeked(url)
        _image = State(initialValue: seeded)
        _imageURL = State(initialValue: seeded == nil ? nil : url)
    }

    /// The cover the cache already holds in memory for `url`,
    /// decoded, read synchronously (Yingxia
    /// `PosterLoader.cached`, `App/GlassKit.swift:1445`).
    private static func peeked(_ url: URL?) -> UIImage? {
        guard let url, !MusicOwnArtwork.handles(url) else { return nil }
        let key = url.absoluteString as NSString
        if let held = decodedPeeks.object(forKey: key) { return held }
        guard let data = CoverImageCache.shared.peek(for: url),
              let image = UIImage(data: data) else { return nil }
        decodedPeeks.setObject(image, forKey: key)
        return image
    }

    /// The loaded image or, until it arrives, the one the
    /// cache already holds for this address (Yingxia
    /// `PosterImage.shown`, `App/GlassKit.swift:1558`).
    private var shown: UIImage? {
        if imageURL == url, let image { return image }
        return Self.peeked(url)
    }

    var body: some View {
        Group {
            if let shown {
                content(Image(uiImage: shown))
            } else {
                placeholder()
            }
        }
        .task(id: url) {
            guard let url else { return }
            // The cache already holds it, and `shown` drew it in
            // the first frame: nothing to load or to set
            // (Yingxia `PosterImage`, `App/GlassKit.swift:1567-1570`).
            if let peeked = Self.peeked(url) {
                if imageURL != url || image == nil {
                    image = peeked
                    imageURL = url
                }
                return
            }
            // A cover that failed once usually loads on a second
            // try: the CDN hiccuped, or the card came on screen
            // before its source was ready. Ask again after a
            // moment, once, instead of leaving the placeholder
            // until the viewer scrolls away and back (Yingxia
            // `PosterImage`, `App/GlassKit.swift:1572-1586`).
            for attempt in 0...1 {
                if attempt > 0 {
                    try? await Task.sleep(for: .seconds(2))
                    if Task.isCancelled { return }
                }
                // (1.0.93) The listener's own covers live under the
                // plugin's own scheme (`yingxia-music://`, Yingxia
                // `MusicOwnArtwork`, `MusicOwnLibraries.swift:209-277`,
                // 65b207d): a server cover is an authenticated
                // request per load, never a saved URL carrying
                // credentials, and a local cover is the bytes
                // inside the file (or beside it). They route to
                // `MusicOwnArtwork.data(for:)` instead of the
                // network cache — `URLSession` cannot fetch this
                // scheme, and the answer is not cached like a
                // remote cover (the server is asked again per
                // load, as the plan requires).
                let data: Data?
                if MusicOwnArtwork.handles(url) {
                    data = await MusicOwnArtwork.data(for: url)
                } else {
                    data = await CoverImageCache.shared.data(for: url)
                }
                guard let data,
                      let decoded = UIImage(data: data),
                      !Task.isCancelled
                else { continue }
                image = decoded
                imageURL = url
                return
            }
        }
    }
}
