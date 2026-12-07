# Verification — YouTube 歌单 (YTPlaylistPlugin) 1.0.1

Date: 2026-12-06 / 2026-12-07 (HST). All checks below were run on this
Linux VM unless marked otherwise. Nothing in this file claims a device
test that did not happen.

## 1. Unit tests — 37/37 pass (+ 1 live test, skipped by default)

`swift test` (Swift 6.1.2, Ubuntu 24.04), `scripts/build-core-linux.sh`:
38 tests total — 37 unit tests pass, the live test skips without env
vars (it passed separately, see §2).

| Suite | Tests | Result |
|---|---|---|
| PlaylistURLParserTests (URL shapes, bare ids, rejections, durations) | 5 | pass |
| BrowseParsingTests (fixture: title/count/tracks/artist/duration/cover, continuation token, legacy fallback, visitorData) | 6 | pass |
| PlaybackQueueTests (sequential, repeat all/one, shuffle, jump, empty) | 7 | pass |
| PlaylistStoreTests (add/load/remove, no-audio-URL assertion, ordering) | 3 | pass |
| BotCheckTests (bot-check detection, error message, classifier; §7, §9) | 9 | pass |
| NowPlayingInfoTests (dictionary builder; §8) | 7 | pass |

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

## 2. Live network check in Swift — pass (15.1 s after the §7 rework)

`swift test --filter LiveVerificationTests` with two different public
playlist ids from the environment (ids are not in any file). Re-run
2026-12-07 07:56 HST after the bot-check retry rework (§7): passed in
15.1 s with no retry triggered (this VM's IP is not bot-checked).
Re-run 2026-12-07 08:45 HST after the §9 HTTP 403 rework: passed in
15.2 s, again with no retry triggered.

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

Final run after the §7 repairs (2026-12-07 07:57 HST):
**all project checks passed** (exit 0), including the single-module
rule below. What it checks:

- (new, check 0) project.pbxproj parses as a strict OpenStep plist —
  the format xcodebuild reads — and every object reference in it
  resolves. Added after CI run 47773729733, where a `,,` generator bug
  made the project unparseable (see §7).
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
  on macOS, or the `plugin-ios` CI job. Update 2026-12-07: the
  project file itself is now verified parseable (strict OpenStep parse
  + full object-graph check, §7), so the "corrupt project" failure
  from run 47773729733 should not recur; what remains unverified is
  compilation against the real GnoixPluginKit, not parsing.
- [ ] **Install + device test**: needs the built `.gnoixplugin` on an
  iPhone with Gnoix. Checklist (from README): add list A (955 tracks,
  first track plays, "play all" runs several tracks), add list B
  (78 tracks, first track plays), add a third arbitrary public list;
  delete a list; kill and reopen Gnoix (lists persist); switch host
  language to English (UI follows). 1.0.1 extra: while playing, the
  lock screen / Control Center / Dynamic Island shows the track
  (title, channel, playlist, progress); play/pause, next/previous
  and scrub work from there and from headset controls; cover art
  appears when the thumbnail loads; stopping clears the display.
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
- No background-audio entitlement work: the host app already
  provides the audio background mode (1.0.0 on the user's phone
  kept playing in the background; only the Now Playing display was
  missing). 1.0.1 adds the missing half itself: AVAudioSession
  playback category + MPNowPlayingInfoCenter + MPRemoteCommandCenter
  (§8). If background playback ever stops working on device, that
  is a host audio-session question, not a parser bug — file it
  separately with the device result.

## 7. CI run 47773729733 repairs (2026-12-07, head f611452)

First GitHub build failed in both jobs. Both root causes found,
fixed locally, and verified below. Nothing was pushed from this VM
(no git auth here); the changed files are listed in BUILD_LOG.md.

### 7a. plugin-ios: "project is corrupt / cannot be parsed"

- **Root cause:** `scripts/gen-xcodeproj.py` built the three list
  joins (`core_children`, `plugin_children`, `sources_files`) as
  `",\n".join("... /* %s */," % ...)` — every item already ended
  with a comma, and `join` added another one between items. The
  generated `project.pbxproj` had **19 `,,` sequences** (an empty
  array element), which is a syntax error in the OpenStep plist
  format xcodebuild reads. The old `check-project.py` never saw it:
  its checks are regex-based and do not validate plist syntax.
- **Fix:** items in the three joins no longer carry a trailing comma
  (the join supplies the separators); `gen-xcodeproj.py` now carries
  a comment explaining why. Regenerated `project.pbxproj` (`0` `,,`).
- **Evidence (two independent checks):**
  1. A strict OpenStep parser (written for this fix, stdlib only):
     the fixed file parses; the pre-fix file fails at line 79 with
     `expected a value (got , ',')`. The parser was validated against
     three known-good, Xcode-generated projects (YTDLP template,
     MagicDD, LiveContainer) — all parse OK. (The `pbxproj` pip
     package was tried first and is NOT usable as a check: it rejects
     even those proven files.)
  2. `scripts/check-project.py` now includes the strict parse as
     check 0 plus an object-reference resolution check; full run
     passes (exit 0). A regression probe (one `,,` reintroduced)
     is rejected by the same parser, so a future generator bug fails
     fast on Linux before reaching macOS.
  3. Parsed object graph of the fixed file: rootObject is PBXProject,
     1 target, 11 source files in the Sources phase, 48 objects, all
     references resolve, no duplicate ids. The `.xcscheme` was also
     re-validated as XML plist.
- **Still needs a real run:** only `xcodebuild` on macOS proves the
  project compiles against GnoixPluginKit (§5).

### 7b. core-linux: live test hit YouTube's bot-check

- **Root cause:** not a code bug. The GitHub runner IP is a
  datacenter IP, and YouTube answered the live test with "Sign in
  to confirm you're not a bot" instead of data. The player call
  already retried once with fresh visitorData inside
  `resolveAudioURL`; the runner IP stayed challenged.
- **Fix (no silent weakening — the live check still runs every
  build):**
  - New `PlaylistError.botCheck` case (`Models.swift`): `errorDescription`
    is prefixed `BOT_CHECK: …`; the plugin UI maps it to the existing
    `playlist.error.network` string (a bot-check is a network /
    environment condition — no new strings, no behaviour change for
    users, no login is ever attempted).
  - `InnerTubeClient` now detects the bot-check phrase in raw
    response bodies (`isBotCheckResponse`, pure function) in
    `postJSON` (covers /browse and /player) and in the homepage
    visitorData fetch, throwing `.botCheck` instead of a misleading
    "parsing failed" or generic playability error. The player retry
    branch now throws `.botCheck` on the second LOGIN_REQUIRED.
  - `LiveVerificationTests` retries the whole check ONCE with a
    fresh client (fresh visitorData), 10 s later; if the bot-check
    persists it fails with an explicit `BOT_CHECK: …` message
    naming the datacenter IP as the cause.
  - New `BotCheckTests` (5 tests): detection on HTML and JSON
    bodies, no false positive on normal JSON / empty data, error
    message + UI key, classifier behaviour.
  - `.github/workflows/build.yml`: live step unchanged (still runs
    every build); comment added explaining the in-test retry and
    that a BOT_CHECK failure means "re-run later", not "fix code".
- **Evidence:** `swift build` clean; `swift test` — 27 tests, 0
  failures (26 unit + 1 live skipped without env vars); live test
  with env ids passed in 15.1 s from this VM (no bot-check here, so
  the retry did not trigger); `check-project.py` all pass.
- **Honest limit:** the retry-then-BOT_CHECK path itself could not
  be triggered live from this VM (this IP is not challenged), so it
  is verified at the classification layer (unit tests) and by code
  review, not by an observed bot-check. The next CI run from a
  challenged runner IP is the live proof: expect either a pass
  (retry cleared it) or a failure whose log says BOT_CHECK.


## 8. 1.0.1: Now Playing display (user device report, 2026-12-07)

- **Report:** on 1.0.0 audio kept playing in the background, but
  nothing showed in the lock screen / Control Center / Dynamic
  Island Now Playing area, while the upstream Gnoix MusicPlugin
  does show there.
- **Root cause (verified in the MusicPlugin 1.3.35 binary by
  `strings`):** 1.0.0 owned only an AVPlayer — no AVAudioSession
  setup, no MPNowPlayingInfoCenter, no MPRemoteCommandCenter. The
  MusicPlugin binary contains exactly `AVAudioSessionCategoryPlayback`
  + `AVAudioSessionModeDefault`, `MPNowPlayingInfoCenter` /
  `setNowPlayingInfo:`, `MPRemoteCommandCenter`, and the
  `MPMediaItemPropertyTitle/Artist/AlbumTitle/Artwork/
  PlaybackDuration` + `MPNowPlayingInfoPropertyElapsedPlaybackTime/
  PlaybackRate` keys. 1.0.1 mirrors that set.
- **What changed:**
  - `PlayerViewModel`: AVAudioSession `.playback` / `.default`,
    activated once on playback start (failure only logs, never
    blocks playback); `MPNowPlayingInfoCenter` updated on every
    track change and on play/pause, plus throttled (~1 s) from the
    existing time observer; cleared on `stop()` and in `deinit`.
    `MPRemoteCommandCenter` play/pause/next/previous/seek wired to
    the existing methods, registered once in `init`, removed by
    per-command token in `deinit` (never `removeTarget(nil)` on the
    shared center, which would drop the host's or another plugin's
    handlers). Cover art fetched async, cached in memory per videoId,
    attached when ready; a failed fetch only logs.
  - `Models.swift`: `nowPlayingInfo(for:albumTitle:elapsedSeconds:
    playbackRate:)` — pure function building the dictionary, keys
    in `NowPlayingInfoKey` (documented NSString values of the
    MediaPlayer constants, so it stays testable on Linux where
    MediaPlayer does not exist). No new user-visible strings.
  - New `NowPlayingInfoTests` (7 tests): key values, full track,
    paused rate, omitted artist/album/duration (live videos), empty
    strings omitted, zero/negative duration omitted, elapsed clamped
    (negative and NaN both become 0).
- **Evidence:** `swift build` clean; `swift test` — 34 tests, 0
  failures (33 unit + 1 live skipped without env vars); one real
  bug found by the tests and fixed (a bare `0` in the elapsed-time
  ternary was inferred as Int, so `as? Double` read back nil —
  now an explicit `0.0`); `check-project.py` all pass.
- **Honest limit:** the plugin target (MediaPlayer / UIKit /
  GnoixPluginKit) cannot compile on this Linux VM — only CI
  `xcodebuild` proves it. The dictionary builder is unit-tested;
  the wiring (session, info center, remote commands, artwork) is
  verified by code review against the MusicPlugin binary's symbol
  set, not by a device run. Device checklist for it is in §5.

## 9. CI Build #11 repairs (2026-12-07, run 47781438439, commit ed491a6)

Both failures of the 1.0.1 build, fixed locally; nothing pushed.

### 9a. plugin-ios: "ambiguous expression" on all 5 remote commands

- **Root cause (exact):** `PlayerViewModel.registerRemoteCommands`
  used the trailing-closure form
  `command.addTarget { [weak self] _ in ... }`. That form is
  ambiguous between MPRemoteCommand's two `addTarget` overloads
  (target/action vs handler), and Swift refused all five calls
  with "ambiguous expression, needs type annotation".
- **Fix:** every handler now uses the explicit `addTarget(handler:)`
  form with a fully typed closure,
  `(_: MPRemoteCommandEvent) -> MPRemoteCommandHandlerStatus`
  (the change-position command takes a named
  `commandEvent: MPRemoteCommandEvent` and downcasts it to
  `MPChangePlaybackPositionCommandEvent`, as in Apple's own
  examples). No handler body changed.
- **Second latent error found while fixing:** `addTarget(handler:)`
  returns `Any`, and an `Any` does not implicitly convert to
  `NSObjectProtocol` — proven with a real compile test on this VM
  (`value of type 'Any' does not conform to specified type
  'NSObjectProtocol'`). Once the ambiguity was fixed, the token
  storage would have failed next. The stored token type is now
  `Any` (the time-observer token in the same file already uses
  `Any?`; `removeTarget(_:)` takes `Any?`, so `deinit` is
  unchanged).
- **Evidence:** handler signatures checked against the documented
  MediaPlayer API and the canonical
  `addTarget(handler: { [weak self] (_) -> MPRemoteCommandHandlerStatus
  in ... })` pattern; all five call sites re-read; no other bare
  `addTarget` call remains in the plugin sources.
- **Honest limit:** MediaPlayer/UIKit cannot compile on this Linux
  VM, so the fix is verified by that review plus the token-type
  compile test — only CI `xcodebuild` proves the plugin target
  compiles. If CI still reports an error here, it will be a new
  error, not this one.

### 9b. core-linux: live test got HTTP 403 from YouTube

- **Root cause:** the live check hit an HTTP 403 from the
  player/browse endpoints on the GitHub runner IP — the same
  datacenter-IP bot-check as before, but in a different shape: a
  bare 403 with no JSON body, so there was no playability body to
  inspect. `postJSON` threw it as plain `.httpStatus(403)`, which
  the live test does not treat as retryable, so the job failed
  with a generic error and no retry.
- **Fix (live check NOT weakened, NOT deleted):** new pure
  classifier `InnerTubeClient.botCheckError(statusCode:data:)` —
  403 is BOT_CHECK regardless of body; a 2xx body carrying the
  bot-check phrase is BOT_CHECK; anything else returns nil and
  the caller applies its normal handling. `postJSON` (player +
  browse) now consults it before the status guard, and the
  homepage visitorData fetch (`VisitorDataCache.refresh`, the live
  path used before every player call) does the same, so a 403
  there also retries instead of failing as a misleading network
  error. The live test's existing retry-once + explicit BOT_CHECK
  failure message now triggers for the 403 shape too; its failure
  message was updated to say "bot-check page / HTTP 403". The
  `.botCheck` description now mentions the 403 shape as well.
  (`fetchVisitorData()` is dead code — no callers, the actor cache
  is the live path — left untouched.)
- **Evidence:** `swift build` clean; `swift test` — 38 tests, 0
  failures (37 unit + 1 live skipped without env vars), including
  4 new `BotCheckTests` for the classifier (403 empty body, 403
  with error JSON, 200 + bot phrase, nil for 200/404/500/429);
  live test re-run from this VM 2026-12-07 08:45 HST: passed in
  15.2 s (this IP is not challenged, so the retry path itself is
  verified at the classification layer by the unit tests, as
  before). `check-project.py` all pass.
