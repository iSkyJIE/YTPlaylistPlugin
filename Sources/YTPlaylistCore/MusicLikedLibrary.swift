import Foundation

// MARK: - Liked artists (1.0.107)
//
// Yingxia `MusicLikedArtist` (`Sources/TVCore/MusicLikedLibrary.swift:4-21`,
// HEAD 1e1ac37): Like on an artist's page keeps them in Liked Artists on
// the home page, newest first. Only the artist record is ported here;
// the rest of that file is Liked Songs ordering (#5536), which is not
// part of this version. Yingxia syncs liked artists over iCloud
// (`App/Store.swift:1187-1192`); this plugin has no iCloud sync — liked
// songs and collections are a local file too — so they stay on the
// device, like the rest of `favorites.json`.

/// An artist the listener liked from their page (#5389): Liked Artists
/// on the home page lists them, newest first.
public struct MusicLikedArtist: Identifiable, Codable, Hashable, Sendable {
    public var name: String
    /// Their picture, from the catalog, once their page found one.
    public var artwork: URL?
    public var liked: Date

    public init(name: String, artwork: URL? = nil, liked: Date = Date()) {
        self.name = name.trimmingCharacters(in: .whitespacesAndNewlines); self.artwork = artwork; self.liked = liked
    }

    /// One artist however the catalogs spell their name's width and case ("Ｊａｙ" and "jay").
    public var id: String { Self.key(name) }

    public static func key(_ name: String) -> String {
        let folded = MusicMatching.normalize(name)
        return folded.isEmpty ? name.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() : folded
    }
}
