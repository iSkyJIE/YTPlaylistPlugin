# Verification — YouTube 歌单 (YTPlaylistPlugin) 1.0.0

Date: 2026-12-06 / 2026-12-07 (HST). All checks below were run on this
Linux VM unless marked otherwise. Nothing in this file claims a device
test that did not happen.

## 1. Unit tests — 21/21 pass (+ 1 live test, skipped by default)

`swift test` (Swift 6.1.2, Ubuntu 24.04), `scripts/build-core-linux.sh`:
22 tests total — 21 unit tests pass, the live test skips without env
vars (it passed separately, see §2).

| Suite | Tests | Result |
|---|---|---|
| PlaylistURLParserTests (URL shapes, bare ids, rejections, durations) | 5 | pass |
| BrowseParsingTests (fixture: title/count/tracks/artist/duration/cover, continuation token, legacy fallback, visitorData) | 6 | pass |
| PlaybackQueueTests (sequential, repeat all/one, shuffle, jump, empty) | 7 | pass |
| PlaylistStoreTests (add/load/remove, no-audio-URL assertion, ordering) | 3 | pass |

Two failures found and fixed during the run (both are now passing):
- PlaylistStore decoded nothing after save: the encoder wrote ISO-8601
  dates but the decoder used the default numeric-timestamp strategy.
  Fixed by setting `.iso8601` on the decoder.
- `XCTAssertTrue(await ...)` does not compile (await in an autoclosure);
  fixed by awaiting into a local first.

The browse fixture (`Tests/YTPlaylistCoreTests/Fixtures/browse-page1.json`)
is a trimmed copy of a real page-1 response recorded 2026-12-06:
thumbnail sources reduced to display images, continuation token replaced
with `TEST_CONTINUATION_TOKEN`, all googlevideo URLs stripped. Verified
clean by the fixture generator (asserts no `googlevideo`, no real token).

## 2. Live network check in Swift — pass (11.2 s)

`swift test --filter LiveVerificationTests` with two different public
playlist ids from the environment (ids are not in any file):

- List 1 (the user's original list, title "音乐"): full fetch returned
  **>200 tracks** (asserted), distinct videoIds, every track has a
  non-empty videoId and title — the continuation loop ran in Swift, not
  just in Python.
- List 2 (Lofi Girl Compilations & Mixes, a different owner/genre):
  first track resolved via VISIONOS + visitorData to a fresh https
  audio URL on the media host; Range fetch returned **HTTP 206,
  `audio/mp4`, 1024 bytes**.
- The test never prints the audio URL (it expires in ~6 h and is
  IP-bound); it only asserts scheme/host shape and the 206 response.

## 3. Independent Python cross-checks of the same protocol

Same JSON paths as the Swift code, run separately in Python:

- Browse page 1: 100 videos + trailing continuation; title, count
  ("1,051 videos"), first video, artist, duration badge all parsed.
- Page 2 via the **correct** token (trailing item of the same list):
  100 more videos, no overlap with page 1. The token in the second
  section was also followed once on purpose: it returns a "related
  playlists" shelf, not more tracks — that is why the parser only
  follows the in-list token.
- Full list: **10 pages, 955 distinct playable videos** (declared 1,051;
  90 dead: 50 title-invisible, 40 "video unavailable").
- Second playlist: 78 episodes, page 1 = 76 videos, first video player
  `OK`, itag 140 direct URL present, `expiresInSeconds` 21540 (~6 h),
  Range fetch 206 audio/mp4.
- Negative client checks (from the earlier research this build relies
  on): visionOS without visitorData → `LOGIN_REQUIRED` on all videos;
  WEB client → `UNPLAYABLE` (PO-token-gated); iOS/Android → SABR-only,
  no direct URL. Only VISIONOS + visitorData returns direct audio.

## 4. Project consistency — `python3 scripts/check-project.py`

Final run after the tree was complete (2026-12-07 07:30 HST):
**all project checks passed** (exit 0), including the single-module
rule below. What it checks:

- pbxproj file references == files on disk (11 Swift files); all 11 in
  the Sources build phase.
- Every `L.string("...")` key used in the plugin sources exists in both
  `zh-Hans` and `en` Localizable.strings.
- manifest.json id/entryClass/binaryPath agree with
  GnoixPlugin-Info.plist and the `@objc` entry class in source.
- Forbidden-content scan over all Swift sources + Package.swift: no
  `googlevideo` URL, no `AIzaSy` API-key literal, no real playlist id
  (only synthetic `TEST` ids in tests).
- Single-module rule for the Xcode target (core + plugin compile into
  ONE module): no plugin file imports `YTPlaylistCore`; the host types
  come from `import GnoixPluginKit`. This is the exact bug that broke
  the YT-DLP template's run #35 — it was caught and fixed here before
  finishing (the SwiftPM build cannot catch it, since it does not
  compile the plugin files).

## 5. What is NOT verified yet

- [ ] **iOS framework build** (`xcodebuild` on macOS + GnoixPluginKit):
  not run — no Xcode on this VM. The Xcode project was generated from
  the proven YTDLP template structure and checked for reference
  consistency, but only a real `xcodebuild` proves it compiles against
  GnoixPluginKit (SwiftUI/AVKit imports, `GnoixModuleContext` field
  names, `LanguageManager` API). Run `bash scripts/package-plugin.sh`
  on macOS, or the `plugin-ios` CI job.
- [ ] **Install + device test**: needs the built `.gnoixplugin` on an
  iPhone with Gnoix. Checklist (from README): add list A (955 tracks,
  first track plays, "play all" runs several tracks), add list B
  (78 tracks, first track plays), add a third arbitrary public list;
  delete a list; kill and reopen Gnoix (lists persist); switch host
  language to English (UI follows).
- [ ] **Long-list add time**: fetching 955 tracks is 10 sequential
  browse calls (~11 s for the whole live test including a resolve).
  Acceptable, but on a slow connection the add screen should still
  show progress — the UI shows "正在读取歌单…" without a count in
  1.0.0; a per-page count is a small follow-up.
- [ ] **YouTube response-shape drift**: the parser will break if
  YouTube changes `lockupViewModel` again. Mitigation: the CI live
  check runs on every build and fails loudly.

## 6. Known gaps (by design, not oversights)

- `updateURL` is absent from manifest.json (no release exists yet to
  point at). Add it when the plugin is published, or the host will
  never offer updates for it.
- No settings view (`makeSettingsView` returns nil): nothing to
  configure in 1.0.0.
- No background-audio entitlement work: AVPlayer plays in the
  foreground; lock-screen / background behaviour is whatever the host
  app already provides to its modules. If background playback does not
  work on device, that is a host audio-session question, not a parser
  bug — file it separately with the device result.
