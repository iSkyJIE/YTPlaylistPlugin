import Foundation

// MARK: - LX host API (prelude), written fresh for Aloha Music
//
// The `lx` object a community LX source script talks to, as a
// JavaScript text evaluated into the script's `JSContext` before
// the script itself. Written fresh against the public LX Music
// contract (lx-music-desktop "Write custom music source scripts"
// + docs/YINGXIA-SOURCES-PLAN.md §3.2–§3.4). Yingxia is GPL-3.0,
// this plugin is AGPL-3.0: GPL code may be reused into the plugin
// under AGPL with attribution, adapted to the plugin's interfaces
// — this prelude happens to be written fresh, not copied.
//
// What a script gets: `lx` (EVENT_NAMES / on / send / request /
// utils.crypto / utils.buffer / utils.zlib / version / env /
// currentScriptInfo), a silenced `console`, timers, and a minimal
// `Buffer`. What it does NOT get: the network, the file system,
// or any host object. Every HTTP request and every crypto
// operation goes through `__host`, a native bridge implemented in
// `JSCSourceRuntime.swift`; the bridge answers with JSON, and the
// prelude translates that into the needle-style callbacks scripts
// expect.
//
// Notes for the reader (and for the next person debugging a
// script that misbehaves):
// - Bare JavaScriptCore has no `atob`/`btoa`, no `TextDecoder`,
//   no `Buffer`, no `URL`/`URLSearchParams`, and no timers — all
//   are implemented here in plain JS (base64 + UTF-8 + a small
//   URL parser) or bridged to Swift (timers). What is still
//   missing vs Yingxia's TVBox prelude: a full `Buffer` (no
//   `alloc`/`slice` with methods/`write*`), no `pako` global,
//   and `lx.request` returns no cancel function.
// - `lx.send('inited')` may only be sent once; `updateAlert` is
//   ignored. Anything the script prints is dropped.
// - `__lxMusicUrl(payload, cb)` is the host driver for one
//   `musicUrl` lookup: it calls the script's `request` handler
//   with `{source, action: 'musicUrl', info: {type, musicInfo}}`
//   and reports the answer (or the error) through `cb`. The
//   handler may return a value, return a Promise, or use the
//   second-argument callback — all three are honoured.
// - The Swift string below must not contain a backslash-paren
//   sequence, which starts Swift interpolation, or a triple
//   quote; the JS is written to avoid both.

enum LXHostAPI {
    static let prelude = """
        // LX host API for Aloha Music — written fresh (AGPL-3.0).
        // Gives a community LX source script the `lx` object it expects.
        (function () {
          'use strict';

          // ---------- base64 + UTF-8 (pure JS; bare JSC has neither) ----------
          var B64 = 'ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789+/';
          function b64encode(bytes) {
            var out = '';
            var i = 0;
            while (i < bytes.length) {
              var b0 = bytes[i++] || 0;
              var b1 = bytes[i++] || 0;
              var b2 = bytes[i++] || 0;
              var n = (b0 << 16) | (b1 << 8) | b2;
              out += B64[(n >> 18) & 63] + B64[(n >> 12) & 63] + B64[(n >> 6) & 63] + B64[n & 63];
            }
            var rem = bytes.length % 3;
            if (rem === 1) out = out.slice(0, -2) + '==';
            if (rem === 2) out = out.slice(0, -1) + '=';
            return out;
          }
          function b64decode(str) {
            var clean = String(str).replace(/[^A-Za-z0-9+/=]/g, '');
            var bytes = [];
            var i = 0;
            while (i < clean.length) {
              var c0 = B64.indexOf(clean.charAt(i++));
              var c1 = B64.indexOf(clean.charAt(i++));
              var c2 = B64.indexOf(clean.charAt(i++));
              var c3 = B64.indexOf(clean.charAt(i++));
              if (c0 < 0 || c1 < 0) break;
              var n = (c0 << 18) | (c1 << 12) | ((c2 < 0 ? 0 : c2) << 6) | (c3 < 0 ? 0 : c3);
              bytes.push((n >> 16) & 255);
              if (c2 >= 0) bytes.push((n >> 8) & 255);
              if (c3 >= 0) bytes.push(n & 255);
            }
            return bytes;
          }
          function hexEncode(bytes) {
            var out = '';
            for (var i = 0; i < bytes.length; i++) {
              var h = bytes[i].toString(16);
              out += (h.length < 2 ? '0' : '') + h;
            }
            return out;
          }
          function hexDecode(str) {
            var bytes = [];
            var s = String(str);
            for (var i = 0; i + 1 < s.length; i += 2) {
              bytes.push(parseInt(s.substr(i, 2), 16));
            }
            return bytes;
          }
          function utf8Encode(str) {
            var bytes = [];
            var s = String(str);
            for (var i = 0; i < s.length; i++) {
              var c = s.charCodeAt(i);
              if (c < 128) { bytes.push(c); }
              else if (c < 2048) { bytes.push(192 | (c >> 6), 128 | (c & 63)); }
              else if (c >= 55296 && c < 57344) {
                var hi = c;
                var lo = s.charCodeAt(++i);
                var cp = ((hi - 55296) << 10) + (lo - 56320) + 65536;
                bytes.push(240 | (cp >> 18), 128 | ((cp >> 12) & 63), 128 | ((cp >> 6) & 63), 128 | (cp & 63));
              }
              else { bytes.push(224 | (c >> 12), 128 | ((c >> 6) & 63), 128 | (c & 63)); }
            }
            return bytes;
          }
          function utf8Decode(bytes) {
            var parts = [];
            for (var i = 0; i < bytes.length; i++) {
              var h = bytes[i].toString(16);
              parts.push('%' + (h.length < 2 ? '0' : '') + h);
            }
            try { return decodeURIComponent(parts.join('')); }
            catch (e) {
              var s = '';
              for (var j = 0; j < bytes.length; j++) s += String.fromCharCode(bytes[j]);
              return s;
            }
          }
          function toBytes(v) {
            if (typeof v === 'string') return utf8Encode(v);
            if (v instanceof Uint8Array) return Array.prototype.slice.call(v);
            if (Array.isArray(v)) return v.slice();
            return [];
          }

          // ---------- Buffer (minimal Node semantics on Uint8Array) ----------
          function bufferToString(u, enc) {
            if (!enc || enc === 'utf8' || enc === 'utf-8') return utf8Decode(u);
            if (enc === 'base64') return b64encode(u);
            if (enc === 'hex') return hexEncode(u);
            var s = '';
            for (var i = 0; i < u.length; i++) s += String.fromCharCode(u[i]);
            return s;
          }
          var Buffer = {
            from: function (data, encoding) {
              var bytes;
              if (typeof data === 'string') {
                if (encoding === 'base64') bytes = b64decode(data);
                else if (encoding === 'hex') bytes = hexDecode(data);
                else bytes = utf8Encode(data);
              } else if (data instanceof Uint8Array) {
                bytes = Array.prototype.slice.call(data);
              } else if (Array.isArray(data)) {
                bytes = data.slice();
              } else {
                bytes = [];
              }
              var u = new Uint8Array(bytes);
              u.toString = function (enc) { return bufferToString(u, enc); };
              return u;
            },
            isBuffer: function (v) { return v instanceof Uint8Array; },
            byteLength: function (data, encoding) {
              if (typeof data === 'string') return utf8Encode(data).length;
              if (data instanceof Uint8Array) return data.length;
              return 0;
            },
            concat: function (list) {
              var total = 0;
              for (var i = 0; i < list.length; i++) total += list[i].length;
              var out = new Uint8Array(total);
              var at = 0;
              for (var j = 0; j < list.length; j++) {
                out.set(list[j], at);
                at += list[j].length;
              }
              return Buffer.from(out);
            }
          };
          globalThis.Buffer = Buffer;

          // ---------- atob / btoa (Yingxia's TVBox prelude has
          // them; bare JSC does not) ----------
          globalThis.atob = function (s) {
            var bytes = b64decode(String(s));
            var out = '';
            for (var i = 0; i < bytes.length; i++) out += String.fromCharCode(bytes[i]);
            return out;
          };
          globalThis.btoa = function (s) { return b64encode(utf8Encode(String(s))); };

          // ---------- TextEncoder / TextDecoder (UTF-8 only) ----------
          globalThis.TextEncoder = function () {};
          globalThis.TextEncoder.prototype.encode = function (s) { return new Uint8Array(utf8Encode(String(s))); };
          globalThis.TextEncoder.prototype.encodeInto = function (s, dest) {
            var bytes = utf8Encode(String(s));
            var n = Math.min(bytes.length, dest.length);
            for (var i = 0; i < n; i++) dest[i] = bytes[i];
            return { read: n, written: n };
          };
          globalThis.TextDecoder = function (encoding) { this.encoding = encoding || 'utf-8'; };
          globalThis.TextDecoder.prototype.decode = function (input) {
            if (input == null) return '';
            if (typeof input === 'string') return input;
            return utf8Decode(input instanceof Uint8Array ? input : new Uint8Array(input));
          };

          // ---------- URL / URLSearchParams (minimal: parse +
          // query get/set/append/delete/toString) ----------
          globalThis.URLSearchParams = function (init) {
            this._pairs = [];
            var self = this;
            function add(k, v) { self._pairs.push([String(k), String(v)]); }
            if (typeof init === 'string') {
              var q = init.charAt(0) === '?' ? init.slice(1) : init;
              if (q) q.split('&').forEach(function (part) {
                var eq = part.indexOf('=');
                if (eq < 0) add(decodeURIComponent(part.replace(/\\+/g, ' ')), '');
                else add(decodeURIComponent(part.slice(0, eq).replace(/\\+/g, ' ')), decodeURIComponent(part.slice(eq + 1).replace(/\\+/g, ' ')));
              });
            } else if (init && typeof init === 'object') {
              Object.keys(init).forEach(function (k) { add(k, init[k]); });
            }
          };
          globalThis.URLSearchParams.prototype.get = function (k) {
            for (var i = 0; i < this._pairs.length; i++) if (this._pairs[i][0] === String(k)) return this._pairs[i][1];
            return null;
          };
          globalThis.URLSearchParams.prototype.getAll = function (k) {
            return this._pairs.filter(function (p) { return p[0] === String(k); }).map(function (p) { return p[1]; });
          };
          globalThis.URLSearchParams.prototype.has = function (k) { return this.get(k) !== null; };
          globalThis.URLSearchParams.prototype.set = function (k, v) {
            var found = false;
            this._pairs = this._pairs.filter(function (p) {
              if (p[0] === String(k)) { if (!found) { p[1] = String(v); found = true; return true; } return false; }
              return true;
            });
            if (!found) this._pairs.push([String(k), String(v)]);
          };
          globalThis.URLSearchParams.prototype.append = function (k, v) { this._pairs.push([String(k), String(v)]); };
          globalThis.URLSearchParams.prototype.delete = function (k) {
            this._pairs = this._pairs.filter(function (p) { return p[0] !== String(k); });
          };
          globalThis.URLSearchParams.prototype.toString = function () {
            return this._pairs.map(function (p) { return encodeURIComponent(p[0]) + '=' + encodeURIComponent(p[1]); }).join('&');
          };
          globalThis.URL = function (url, base) {
            var raw = String(url);
            if (base != null && !/^[a-zA-Z][a-zA-Z0-9+.-]*:/.test(raw)) {
              var b = String(base).replace(/\\/[^\\/]*$/, '');
              raw = b + (raw.charAt(0) === '/' ? '' : '/') + raw;
            }
            var m = /^([a-zA-Z][a-zA-Z0-9+.-]*):\\/\\/([^/?#]*)([^?#]*)(\\?[^#]*)?(#.*)?$/ .exec(raw);            if (!m) throw new TypeError('Invalid URL');
            this.protocol = m[1] + ':';
            this.host = m[2];
            this.hostname = m[2].split(':')[0];
            this.port = m[2].split(':')[1] || '';
            this.pathname = m[3] || '/';
            this.search = m[4] || '';
            this.hash = m[5] || '';
            this.searchParams = new URLSearchParams(this.search);
            this.href = raw;
          };
          globalThis.URL.prototype.toString = function () { return this.href; };

          // ---------- console: silenced (script output may contain keys) ----------
          globalThis.console = {
            log: function () {}, info: function () {}, warn: function () {},
            error: function () {}, debug: function () {}, trace: function () {}
          };

          // ---------- timers (bridged to Swift; JSC has none) ----------
          globalThis.setTimeout = function (fn, ms) { return __hostTimer(fn, ms || 0, false); };
          globalThis.clearTimeout = function (id) { __hostClearTimer(id); };
          globalThis.setInterval = function (fn, ms) { return __hostTimer(fn, ms || 0, true); };
          globalThis.clearInterval = function (id) { __hostClearTimer(id); };

          // ---------- native bridge ----------
          function callHost(op, payload) {
            var raw = __host(op, JSON.stringify(payload || {}));
            if (raw == null) return null;
            return JSON.parse(raw);
          }

          // ---------- lx ----------
          var requestHandler = null;
          var initedSent = false;
          var lx = {
            EVENT_NAMES: { request: 'request', inited: 'inited', updateAlert: 'updateAlert' },
            version: '2.0.0',
            env: 'desktop',
            currentScriptInfo: { name: 'LX Music Source', version: '', author: '', homepage: '', description: '', rawScript: '' },
            on: function (event, handler) {
              if (event !== 'request') throw new Error('unsupported lx event: ' + event);
              if (typeof handler !== 'function') throw new Error('lx request handler must be a function');
              requestHandler = handler;
            },
            send: function (event, data) {
              if (event === 'updateAlert') return;
              if (event !== 'inited') return;
              if (initedSent) throw new Error('lx inited may only be sent once');
              initedSent = true;
              callHost('inited', data || {});
            },
            request: function (url, options, callback) {
              if (typeof options === 'function') { callback = options; options = {}; }
              options = options || {};
              callback = callback || function () {};
              var method = String(options.method || 'GET').toUpperCase();
              var timeout = options.timeout ? Math.min(options.timeout, 8000) : 8000;
              var headers = options.headers || {};
              var payload = { url: String(url), method: method, headers: headers, timeout: timeout };
              if (options.body != null) {
                payload.body = (typeof options.body === 'string') ? options.body : JSON.stringify(options.body);
              } else if (options.form) {
                var parts = [];
                for (var k in options.form) parts.push(encodeURIComponent(k) + '=' + encodeURIComponent(options.form[k]));
                payload.body = parts.join('&');
                if (!headers['Content-Type'] && !headers['content-type']) headers['Content-Type'] = 'application/x-www-form-urlencoded';
              } else if (options.data) {
                payload.body = options.data;
              }
              var started = callHost('httpStart', payload);
              if (!started || started.error) { callback(new Error('request failed to start')); return; }
              var id = started.id;
              var start = Date.now();
              var finished = false;
              (function poll() {
                if (finished) return;
                var res = callHost('httpPoll', { id: id });
                if (!res) {
                  if (Date.now() - start > timeout + 3000) {
                    finished = true;
                    callHost('httpCancel', { id: id });
                    callback(new Error('request timed out'));
                    return;
                  }
                  setTimeout(poll, 40);
                  return;
                }
                finished = true;
                if (res.failed) { callback(new Error(String(res.failed).slice(0, 200))); return; }
                var bytes = b64decode(res.base64 || '');
                var text = utf8Decode(bytes);
                var body = text;
                try { body = JSON.parse(text); } catch (e) {}
                var resp = { statusCode: res.code, statusMessage: '', headers: res.headers || {}, bytes: bytes.length, raw: res.base64 || '', body: body };
                callback(null, resp, body);
              })();
            },
            utils: {
              crypto: {
                aesEncrypt: function (buffer, mode, key, iv) {
                  var res = callHost('crypto', { op: 'aes', mode: String(mode), key: b64encode(toBytes(key)), iv: iv ? b64encode(toBytes(iv)) : '', data: b64encode(toBytes(buffer)) });
                  if (!res || res.error) throw new Error('aes encrypt failed');
                  return Buffer.from(res.base64, 'base64');
                },
                rsaEncrypt: function (buffer, key) {
                  var res = callHost('crypto', { op: 'rsaRaw', key: String(key), data: b64encode(toBytes(buffer)) });
                  if (!res || res.error) throw new Error('rsa encrypt failed');
                  return Buffer.from(res.base64, 'base64');
                },
                randomBytes: function (size) {
                  var res = callHost('crypto', { op: 'random', size: size });
                  if (!res || res.error) throw new Error('randomBytes failed');
                  return Buffer.from(res.base64, 'base64');
                },
                md5: function (value) {
                  var isText = (typeof value === 'string');
                  var res = callHost('crypto', { op: 'md5', data: isText ? value : b64encode(toBytes(value)), binary: !isText });
                  if (!res || res.error) throw new Error('md5 failed');
                  return res.hex;
                }
              },
              buffer: {
                from: Buffer.from,
                bufToString: function (buf, format) { return bufferToString(buf, format); }
              },
              zlib: {
                inflate: function (buf) {
                  return new Promise(function (resolve, reject) {
                    try {
                      var res = callHost('crypto', { op: 'inflate', data: b64encode(toBytes(buf)) });
                      if (!res || res.error) { reject(new Error('inflate failed')); return; }
                      resolve(Buffer.from(res.base64, 'base64'));
                    } catch (e) { reject(e); }
                  });
                },
                deflate: function (data) {
                  return new Promise(function (resolve, reject) {
                    try {
                      var res = callHost('crypto', { op: 'deflate', data: b64encode(toBytes(data)) });
                      if (!res || res.error) { reject(new Error('deflate failed')); return; }
                      resolve(Buffer.from(res.base64, 'base64'));
                    } catch (e) { reject(e); }
                  });
                }
              }
            }
          };
          globalThis.lx = lx;

          // ---------- host driver: one musicUrl lookup ----------
          // The handler may return a value, return a Promise, or use
          // the second-argument callback — all three are honoured.
          globalThis.__lxMusicUrl = function (payload, cb) {
            if (!requestHandler) { cb('no request handler'); return; }
            var called = false;
            function done(v) { if (!called) { called = true; cb(null, v); } }
            function fail(e) { if (!called) { called = true; cb(e && e.message ? String(e.message) : String(e)); } }
            var req = { source: payload.source, action: 'musicUrl', info: { type: payload.quality, musicInfo: payload.musicInfo } };
            var ret;
            try { ret = requestHandler(req, function (err, val) { if (err) fail(err); else done(val); }); }
            catch (e) { fail(e); return; }
            if (ret && typeof ret.then === 'function') { ret.then(done, fail); }
            else if (ret !== undefined) { done(ret); }
          };
        })();
        """
}
