import Foundation

// MARK: - Playlist URL parser
//
// Accepts any public YouTube playlist reference the user pastes and
// extracts the playlist id (the `list=` value). No playlist is hardcoded:
// the id always comes from user input.
//
// Accepted inputs:
//   - https://www.youtube.com/playlist?list=<id>
//   - https://music.youtube.com/playlist?list=<id>
//   - https://m.youtube.com/playlist?list=<id>
//   - https://www.youtube.com/watch?v=<video>&list=<id> (and youtu.be/watch?v=...&list=...)
//   - https://www.youtube.com/embed/<video>?list=<id>
//   - A bare playlist id (<id> on its own)
//
// Anything else returns `nil` and the UI reports "invalid input".
// Private / unlisted lists are NOT rejected here — they parse fine and
// fail later at fetch time with `.notAccessible`, because only the
// network call can tell them apart from a public list.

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
