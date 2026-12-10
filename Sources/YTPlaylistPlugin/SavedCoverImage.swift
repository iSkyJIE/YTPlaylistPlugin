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

/// A cover image: the saved file when `local` is set, else the
/// remote URL through `AsyncImage`. Same `(content, placeholder)`
/// shape as `AsyncImage`, so call sites swap one token.
struct SavedCoverImage<Content: View, Placeholder: View>: View {
    let remote: URL?
    let local: URL?
    let content: (Image) -> Content
    let placeholder: () -> Placeholder
    @State private var localImage: UIImage?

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
    }

    var body: some View {
        Group {
            if let localImage {
                content(Image(uiImage: localImage))
            } else if let remote {
                AsyncImage(url: remote, content: content, placeholder: placeholder)
            } else {
                placeholder()
            }
        }
        .task(id: local) {
            localImage = nil
            guard let local,
                  let data = try? Data(contentsOf: local),
                  let image = UIImage(data: data) else { return }
            localImage = image
        }
    }
}
