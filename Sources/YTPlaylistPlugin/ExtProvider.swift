import Foundation

// MARK: - Extension catalog + provider (Yingxia `MusicExtensions`
// Catalog / Provider, adapted)
//
// One catalog and one stream provider per imported extension.
// They answer the core contracts (`MusicCatalogSource` /
// `MusicStreamProvider`) by asking the extension's script through
// `ExtRuntime` - the script does the platform-specific work, the
// provider only translates between the plugin's types and the
// `ext` contract (see ExtHostAPI.swift).
//
// Catalog id / provider id: `"ext:<extension id>"`, so the
// resolver's route order can address each extension separately
// and the list order (with move-to-top) is the ask order. The
// upstream label shown in the player is `"ext:<name>"`.
//
// Extension tracks carry source `.ext` and their extension song
// ID in `catalogIDs[.ext]`; `videoId` is the extension song ID.

struct ExtCatalog: MusicCatalogSource {
    let ext: MusicExtension
    let runtime: ExtRuntime

    var platform: MusicPlatform { .ext }

    init(ext: MusicExtension, runtime: ExtRuntime) {
        self.ext = ext
        self.runtime = runtime
    }

    func search(_ query: String, page: Int) async throws -> [PlaylistTrack] {
        // Extensions search one page only; `page` is accepted for
        // the protocol and ignored.
        try await runtime.search(ext: ext, keyword: query)
    }
}

struct ExtStreamProvider: MusicStreamProvider {
    let ext: MusicExtension
    let runtime: ExtRuntime

    var id: String { "ext:\(ext.id)" }
    var platforms: Set<MusicPlatform> { [.ext] }

    init(ext: MusicExtension, runtime: ExtRuntime) {
        self.ext = ext
        self.runtime = runtime
    }

    func resolve(
        _ songID: String, platform: MusicPlatform,
        quality: MusicAudioQuality, key: String
    ) async throws -> ResolvedSourceStream {
        let urlString = try await runtime.getUrl(ext: ext, id: songID, quality: quality)
        guard let url = playableURL(urlString) else {
            throw SourceError.noResource
        }
        return ResolvedSourceStream(
            url: url,
            claimedQuality: quality.rawValue,
            upstream: "ext:\(ext.name)")
    }
}

// MARK: - Bundled example extension

/// The example extension, shipped as a string so it can be
/// imported with one tap from settings (no download, no file).
/// It searches the public iTunes Search API (anonymous, no key)
/// and plays the 30-second preview URL iTunes returns for each
/// song - a complete, runnable demonstration of what an
/// extension can do (search + resolve + play). The script is
/// ordinary extension code: it only uses the `ext` contract
/// (see ExtHostAPI.swift), so it also serves as the reference
/// for writing one.
enum ExtExample {
    static let itunesPreview = """
// @name iTunes 预览
// @version 1.0.0
// @description 用公开 iTunes Search API 搜歌并播 30 秒预览（示例扩展）
// @author Aloha Music
ext.register({
  platforms: ['ext'],
  search: function (keyword) {
    var res = ext.http.get('https://itunes.apple.com/search?term=' + encodeURIComponent(keyword) + '&media=music&entity=song&limit=20&country=US');
    if (res.status !== 200) { return []; }
    var data = JSON.parse(res.body);
    var out = [];
    var results = data.results || [];
    for (var i = 0; i < results.length; i++) {
      var s = results[i];
      if (!s.trackId || !s.previewUrl) { continue; }
      out.push({
        id: String(s.trackId),
        title: s.trackName,
        artist: s.artistName,
        duration: s.trackTimeMillis ? s.trackTimeMillis / 1000 : null,
        cover: s.artworkUrl100 ? s.artworkUrl100.replace('100x100', '300x300') : null,
        album: s.collectionName || null
      });
    }
    return out;
  },
  getUrl: function (id, quality) {
    var res = ext.http.get('https://itunes.apple.com/lookup?id=' + encodeURIComponent(id) + '&media=music&entity=song&country=US');
    if (res.status !== 200) { return null; }
    var data = JSON.parse(res.body);
    var results = data.results || [];
    if (!results.length || !results[0].previewUrl) { return null; }
    return results[0].previewUrl;
  }
});
"""
}
