import Foundation

// MARK: - Playlist URL parser
//
// Accepts any public YouTube or Spotify playlist reference the user
// pastes and extracts (source, id). No playlist is hardcoded: the id
// always comes from user input.
//
// Accepted inputs:
//   - YouTube: https://www.youtube.com/playlist?list=<id>,
//     music.youtube.com / m.youtube.com variants, watch / embed links
//     with a `list=` parameter, or a bare playlist id.
//   - Spotify: https://open.spotify.com/playlist/<id>,
//     spotify:playlist:<id>, or a bare 22-character Spotify id.
//     Spotify lists play by matching each track to YouTube (the user
//     chose this route — Spotify's own audio needs login + Premium).
//     A bare 22-character base62 id with no YouTube prefix is a
//     Spotify id; a bare YouTube id keeps its PL/UU/... prefix check.
//
// Anything else returns `nil` and the UI reports "invalid input".
// Private / unlisted lists are NOT rejected here — they parse fine and
// fail later at fetch time, because only the network call can tell
// them apart from a public list.

public enum PlaylistURLParser {

    private static let hosts: Set<String> = [
        "youtube.com", "www.youtube.com", "m.youtube.com",
        "music.youtube.com", "youtube-nocookie.com", "www.youtube-nocookie.com",
        "youtu.be",
    ]

    /// Known playlist-id prefixes. `PL` is the common user-playlist
    /// prefix; the others are YouTube's generated lists (uploads `UU`,
    /// liked `LL`, mixes `RD`, etc.). A bare id must start with one of
    /// these — a bare 11-character video id must NOT be accepted as a
    /// playlist.
    private static let bareIDPrefixes = ["PL", "UU", "OLAK", "RD", "LL", "FL", "PU", "OL"]

    /// A Spotify playlist id: exactly 22 base62 characters.
    private static func isSpotifyID(_ text: String) -> Bool {
        text.count == 22
            && text.allSatisfy({ $0.isLetter || $0.isNumber })
    }

    /// Extract (source, id) from pasted text, or `nil`.
    public static func parse(input: String) -> (source: PlaylistSource, id: String)? {
        let text = input.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return nil }

        // spotify:playlist:<id> URI.
        if text.hasPrefix("spotify:playlist:") {
            let id = String(text.dropFirst("spotify:playlist:".count))
            guard isSpotifyID(id) else { return nil }
            return (.spotify, id)
        }

        // Bare id: no scheme, no slash, no query.
        if !text.contains("://") && !text.contains("/") && !text.contains("?") {
            if let youtube = barePlaylistID(text) {
                return (.youtube, youtube)
            }
            if isSpotifyID(text) {
                return (.spotify, text)
            }
            return nil
        }

        guard let url = URL(string: text),
              let host = url.host?.lowercased() else {
            return nil
        }
        // Spotify web link: /playlist/<id> (query string ignored).
        if host == "open.spotify.com" {
            let parts = url.pathComponents.filter { $0 != "/" }
            guard parts.count >= 2, parts[0] == "playlist",
                  isSpotifyID(parts[1]) else {
                return nil
            }
            return (.spotify, parts[1])
        }
        guard hosts.contains(host) else { return nil }
        // `list=` query item wins for every YouTube URL shape (playlist
        // page, watch page with a list, embed with a list).
        if let list = URLComponents(url: url, resolvingAgainstBaseURL: false)?
            .queryItems?.first(where: { $0.name == "list" })?.value,
           !list.isEmpty {
            return (.youtube, list)
        }
        return nil
    }

    /// Extract the playlist id from pasted text, or `nil`.
    public static func playlistID(from input: String) -> String? {
        let text = input.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return nil }

        // Bare id: no scheme, no slash, no query.
        if !text.contains("://") && !text.contains("/") && !text.contains("?") {
            return barePlaylistID(text)
        }

        guard let url = URL(string: text),
              let host = url.host?.lowercased(),
              hosts.contains(host) else {
            return nil
        }
        // `list=` query item wins for every URL shape (playlist page,
        // watch page with a list, embed with a list).
        if let list = URLComponents(url: url, resolvingAgainstBaseURL: false)?
            .queryItems?.first(where: { $0.name == "list" })?.value,
           !list.isEmpty {
            return list
        }
        return nil
    }

    /// Validate a bare playlist id (no URL around it).
    public static func barePlaylistID(_ text: String) -> String? {
        guard text.count >= 10,
              text.allSatisfy({ $0.isLetter || $0.isNumber || $0 == "-" || $0 == "_" }),
              bareIDPrefixes.contains(where: { text.hasPrefix($0) }) else {
            return nil
        }
        return text
    }

    /// Canonical watch URL for a track (used for "open in YouTube" only;
    /// playback never goes through this URL).
    public static func watchURL(for track: PlaylistTrack) -> URL? {
        URL(string: "https://www.youtube.com/watch?v=\(track.videoId)")
    }
}
