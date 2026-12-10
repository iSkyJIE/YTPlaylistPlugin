import SwiftUI

// MARK: - Cached cover image (1.0.87)
//
// A cover through the shared `CoverImageCache` — Yingxia
// `PosterImage` (`App/GlassKit.swift:2862`): the loader already
// holds a cover it showed before, so a rebuilt row draws it in
// its first frame instead of the placeholder until the load
// answers (`PosterImage.shown`, `:2912`), and a cover that failed
// once is asked again after a moment, once, instead of leaving
// the placeholder until the viewer scrolls away and back
// (`:2940-2964`). Same `(content, placeholder)` shape as
// `AsyncImage` and `SavedCoverImage`, so call sites swap one
// token. Unlike `AsyncImage`, there is no second network fetch
// while the cache is fetching: the cache is the only fetcher.
//
// Only the browse shelves, the whole-group grid page and the home
// "我的歌单" shelf use this (all through `CollectionCard` /
// `PlaylistShelfCard`); every other page keeps its own cover
// view in this version.

/// A cover image from the cache, else the placeholder. Same
/// `(content, placeholder)` shape as `AsyncImage`, so call sites
/// swap one token.
struct CachedCoverImage<Content: View, Placeholder: View>: View {
    let url: URL?
    let content: (Image) -> Content
    let placeholder: () -> Placeholder
    @State private var image: UIImage?

    init(
        url: URL?,
        @ViewBuilder content: @escaping (Image) -> Content,
        @ViewBuilder placeholder: @escaping () -> Placeholder
    ) {
        self.url = url
        self.content = content
        self.placeholder = placeholder
    }

    var body: some View {
        Group {
            if let image {
                content(Image(uiImage: image))
            } else {
                placeholder()
            }
        }
        .task(id: url) {
            // Only real changes: each write here evaluates the
            // cover again (Yingxia `PosterImage`, `App/GlassKit.swift:2924-2926`).
            if image != nil { image = nil }
            guard let url else { return }
            // A cover that failed once usually loads on a second
            // try: the CDN hiccuped, or the card came on screen
            // before its source was ready. Ask again after a
            // moment, once, instead of leaving the placeholder
            // until the viewer scrolls away and back (Yingxia
            // `PosterImage`, `App/GlassKit.swift:2940-2964`).
            for attempt in 0...1 {
                if attempt > 0 {
                    try? await Task.sleep(for: .seconds(2))
                    if Task.isCancelled { return }
                }
                guard let data = await CoverImageCache.shared.data(for: url),
                      let decoded = UIImage(data: data),
                      !Task.isCancelled
                else { continue }
                image = decoded
                return
            }
        }
    }
}
