import Foundation

// MARK: - Extension host API (`ext` prelude)
//
// The `ext` object an `.ext` extension script sees. The contract
// is deliberately small and synchronous (unlike the LX needle
// style): an extension registers one object with `search` and
// `getUrl` functions plus the platforms it covers, and calls
// `ext.http.get/post` for network. Synchronous HTTP keeps the
// bridge tiny - a script never awaits anything, so the Swift side
// can call a function and read its answer in the same evaluation.
//
//   ext.register({
//     platforms: ['ext'],
//     search: function (keyword) {
//       var res = ext.http.get('https://.../search?q=' + encodeURIComponent(keyword));
//       if (res.status !== 200) { return []; }
//       var data = JSON.parse(res.body);
//       return data.results.map(function (s) {
//         return { id: String(s.id), title: s.title, artist: s.artist,
//                  duration: s.duration || null, cover: s.cover || null, album: s.album || null };
//       });
//     },
//     getUrl: function (id, quality) {
//       var res = ext.http.get('https://.../url?id=' + encodeURIComponent(id));
//       if (res.status !== 200) { return null; }
//       return JSON.parse(res.body).url || null;
//     }
//   });
//
// `search` returns an array of track objects (`id` / `title` /
// `artist` / `duration` in seconds / `cover` / `album`); `getUrl`
// returns an audio URL string or null. `quality` is 'lossless' /
// 'high' / 'standard'. `platforms` is the list of platforms the
// extension claims - extensions always claim 'ext' (their own
// songs); other values are ignored.
//
// Security: extensions are third-party code and only run after
// the user explicitly imports them. `console` is silenced, the
// script gets no file-system access, and all network goes through
// the host's URLSession via `__hostHttpSync` (see ExtRuntime).
// A script's own error text is never logged or shown - it may
// contain its API addresses or keys.

/// The `ext` prelude, evaluated in every extension session before
/// the extension's own script. Written fresh for this plugin; the
/// `ext.register` contract is Yingxia's `MusicExtensions` entry
/// shape, adapted.
let extHostPrelude = """
var __alohaExtDef = null;
var console = { log: function () {}, warn: function () {}, error: function () {}, info: function () {}, debug: function () {} };
var ext = {
  version: '1.0',
  register: function (d) { __alohaExtDef = d; },
  http: {
    get: function (url, headers) {
      var req = JSON.stringify({ method: 'GET', url: url, headers: headers || {}, body: null });
      var res = JSON.parse(__hostHttpSync(req));
      if (res.error) { throw new Error('http failed'); }
      return { status: res.status, body: res.body };
    },
    post: function (url, body, headers) {
      var req = JSON.stringify({ method: 'POST', url: url, headers: headers || {}, body: body || null });
      var res = JSON.parse(__hostHttpSync(req));
      if (res.error) { throw new Error('http failed'); }
      return { status: res.status, body: res.body };
    }
  },
  // Ask an imported LX Music source for an audio address:
  // `ext.lx.request('musicUrl', {type: 'lossless', musicInfo: {...}}, {source: 'qq'})`
  // returns the URL string, or throws when no source can play it
  // (Yingxia `$lx.request`, `MusicExtensions.swift:411-441`).
  // Synchronous, like `ext.http`: the host answers in the same
  // evaluation through `__hostLxSync` (see ExtRuntime).
  lx: {
    request: function (event, data, options) {
      var req = JSON.stringify({ event: event, data: data || {}, options: options || {} });
      var res = JSON.parse(__hostLxSync(req));
      if (res.error) { throw new Error('lx failed'); }
      return res.value;
    }
  },
  _registered: function () { return __alohaExtDef !== null; },
  _platforms: function () {
    if (!__alohaExtDef || !__alohaExtDef.platforms) { return '[]'; }
    return JSON.stringify(__alohaExtDef.platforms);
  },
  _search: function (keyword) {
    if (!__alohaExtDef || typeof __alohaExtDef.search !== 'function') { throw new Error('no search'); }
    var r = __alohaExtDef.search(keyword);
    return JSON.stringify(r || []);
  },
  _getUrl: function (id, quality) {
    if (!__alohaExtDef || typeof __alohaExtDef.getUrl !== 'function') { throw new Error('no getUrl'); }
    var r = __alohaExtDef.getUrl(id, quality);
    return r == null ? 'null' : JSON.stringify(r);
  }
};
"""
