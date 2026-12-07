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

## 10. 1.0.2 — five items in one round (2026-12-07)

User reports, all in side chat 7f684731: (a) every song shows ~8+ min
total though real songs are shorter (screenshot: "总会有人
(现场大合唱live版)", 4:58 elapsed / 8:37 total; true length 4:19);
(b) the player bar only appears after tapping refresh; (c) tap the
player bar to watch the video; (d) Apple Music style UI redesign
(user picked 2026-12-06 23:53 HST); (e) saved playlists must
dynamically sync with the upstream public list; (f) Spotify
playlist support, played via YouTube matching (user confirmed
2026-12-07 00:00 HST). Version 1.0.2 in manifest.json,
YTPlaylistModule.swift, GnoixPlugin-Info.plist.

### 10a. Duration 2x — root cause confirmed by existing projects

- **Evidence (this VM, 2026-12-06):** true length from player API
  `videoDetails.lengthSeconds` = 259 s (4:19); browse lockup badge
  "4:19" — the parser is correct. itag 140 stream header: mvhd/mdhd
  timescale 44100, duration 11409553 -> 258.72 s; `approxDurationMs`
  258720; `dur` param 258.720. Stream header correct. Displayed
  total 517 s = exactly 2 x 258.7 s; elapsed ran past the true 259 s
  while the same title was still shown.
- **Root cause (FreeTube iOS, chocolatemale/freetube, CLAUDE.md §7,
  verified wording):** "do not play progressive itag 140 DASH m4a
  first. Those files often have an empty stts atom, so AVPlayer
  reports about twice the real duration and plays silence in the
  second half." Independent confirmation: Spotube — "AVPlayer
  misreports the duration of some fragmented MP4 streams (doubling
  it, which leaves the second half silent)" (they switched iOS audio
  to VLCKit; we are NOT switching engines). phonto-native changelog:
  fragmented MP4, AVFoundation reported 10.93 container seconds vs
  5.51 sample seconds; their fix was to compare container vs probed
  duration and, on >0.1 s discrepancy, build a zero-based
  AVMutableComposition trimmed to the true duration.
- **Fix (FreeTube's pipeline): HLS-first.** `resolveMedia` reads
  `streamingData.hlsManifestUrl` BEFORE touching adaptive formats
  and hands AVPlayer the default audio media playlist from the HLS
  master (LC-AAC itag 234 preferred over HE-AAC 233; relative URIs
  resolved against the master). Verified live 2026-12-06: the
  VISIONOS player response DOES include `hlsManifestUrl`; the
  master lists two AUDIO renditions (233, 234, both DEFAULT=YES);
  the 234 media playlist fetched fine: 51 segments, sum of
  #EXTINF = 258.72 s, #EXT-X-ENDLIST present, TARGETDURATION 6.
  itag 140 is fallback only; when the fallback wins, the timeline
  is clamped to the known true duration (`videoDetails.lengthSeconds`
  / browse badge) and natural end is synthesized so auto-next fires
  on time instead of waiting out the silent pad
  (`PlaybackTimeline.reconciledPlayback`: agrees within
  max(2 s, 5% of trusted) -> item as-is; item longer than trusted
  -> display clamped to trusted, `hasEnded` when the item clock
  reaches trusted; the item clock is real time — position is
  clamped, NEVER rescaled, so seeking stays 1:1).
- **Evidence:** `MediaResolution.swift` + `PlaybackTimeline.swift`
  (new), 12 + 8 unit tests; live test re-run from this VM
  2026-12-07 10:12 HST: passed in 19.9 s — resolved audio is the
  HLS playlist (`application/vnd.apple.mpegurl`, m3u8 with #EXTM3U
  + #EXTINF), true duration agrees with the listing, progressive
  fallback URL still Range-fetches HTTP 206 audio/mp4. HLS URLs are
  signed/expiring like itag URLs — resolved at play time, never
  persisted.

### 10b. Player bar needs refresh — observation staleness

- **Root cause:** `YTPlaylistHomeView` gated `PlayerBar` on
  `viewModel.player.currentTrack != nil` but only observed
  `viewModel` (@StateObject); `PlayerViewModel`'s @Published
  changes never re-rendered HomeView. Tapping refresh mutated
  `viewModel.playlists` (@Published), which re-rendered and
  revealed the bar. Same staleness in `TrackListView`'s playing
  indicator.
- **Fix:** both views now observe the player directly
  (`@ObservedObject player` taken from `viewModel.player`), so
  currentTrack/isResolving/isPlaying changes re-render them.
  Minimal change, no layout change.
- **Honest limit:** SwiftUI cannot run on this Linux VM — verified
  by code review + `swift build`/`swift test` + `check-project.py`;
  only CI xcodebuild + Jack's device prove the bar appears without
  refresh.

### 10c. Video in the expanded player

- **Evidence (this VM, 2026-12-06):** YouTube returns NO
  progressive formats (`formats` array empty — no itag 18/22).
  Adaptive video-only formats DO have direct URLs: itag 134
  (360p), 135 (480p), 136 (720p), all dur 258720. Audio is itag
  140 as before. No single URL — combine them.
- **Fix:** tapping the mini player opens the full-screen Now
  Playing view (the video lives in its artwork area, see §10d).
  At expand time the player resolves the itag 134 video URL
  (async, loading spinner; failure only shows
  `nowplaying.videoUnavailable` and keeps the audio playing —
  never breaks playback), builds an `AVMutableComposition` with
  the video track from the itag-134 URL and the audio track from
  the already-resolved itag-140 URL (duration = min(video, audio)
  capped at the trusted length, both tracks inserted at zero so
  the composition timeline IS the true timeline), swaps the
  player's item to the composition at the current playback
  position, and shows it with a bare `AVPlayerLayer`
  (`UIViewRepresentable`, no transport controls). On dismiss it
  swaps back to the audio-only item at the current position.
  `PlayerViewModel` stays the single source of truth
  (currentTrack, currentTime, duration, isPlaying, Now Playing,
  remote commands). Background audio keeps working when the
  expanded view is dismissed and when the app backgrounds while
  video is open.
- **Confirmation:** SmartTubeIOS (milika/SmartTubeIOS) does "DASH
  adaptive quality switching via AVMutableComposition" and
  audio-only + mini-player with background audio — the composition
  approach is proven. XCDYouTubeKit's muxed itag 18/22 do NOT exist
  in VISIONOS responses, so composition stays the way.
- **Honest limit:** AVFoundation composition cannot compile or run
  on this Linux VM — verified by code review + unit tests for the
  video-URL selection (134 > 135 > 136, cipher skipped); only CI
  xcodebuild + Jack's device prove the video plays.

### 10d. Apple Music style UI redesign

- **References (verified wording):** Tempo template — "Now Playing
  screen where the background is an animated blurred mesh gradient
  taken from the album art colors... large album art that springs
  when play/pause is tapped, a scrubber... mini-player that sits as
  a Liquid Glass accessory... expands into Now Playing with a
  matched-geometry animation. Native SwiftUI for iOS 26 using the
  Liquid Glass design language." ShoutKit
  (cascadiacollections/shoutkit, open source) — "A Liquid Glass
  mini-player above the tab bar and a full-screen Now Playing".
  Kodeco — recreating the Apple Music Now Playing transition (mini
  player -> full screen).
- **Implementation:** mini player (replaces the old PlayerBar
  styling): `.regularMaterial` Liquid Glass, rounded, cover thumb +
  title/artist + prev/play/next + thin progress line; tap the info
  area to expand. Full-screen Now Playing (`fullScreenCover`):
  background = cover blurred heavily (AsyncImage + .blur, no heavy
  color extraction) + darkening gradient, so white text reads in
  light and dark mode (a media surface, mode-independent by
  design; the mini player and lists stay fully adaptive via system
  materials); large artwork area (video when video is on, cover
  otherwise) that springs on play/pause; big title/artist;
  scrubber with elapsed and -remaining; large playback controls,
  shuffle/repeat, stop, chevron-down close. A matched-geometry
  transition across the fullScreenCover boundary is unreliable, so
  the expansion is a simple transition (recorded decision). All
  sizing is relative (GeometryReader, container proportions) — no
  fixed widths, all six iPhone Duo morphologies. Every existing
  behaviour kept: play/pause/prev/next/seek/shuffle/repeat/stop,
  HLS duration fix, observation fix, Now Playing info, remote
  commands. No layout change to the playlist list beyond the
  source badge / last-sync date in rows.
- **Honest limit:** SwiftUI layout verified by code review only
  (cannot run on Linux); only CI xcodebuild + Jack's device prove
  it looks right.

### 10e. Auto-sync (saved lists track the upstream list)

- `SavedPlaylist.lastSyncAt: Date?` (persisted; old saves default
  to `savedDate`), `autoSyncInterval = 30*60` (named constant),
  `shouldAutoSync(now:)`, `merged(with:now:)` (fresh tracks/title/
  counts replace, original `savedDate` kept, `lastSyncAt` stamped,
  source preserved). When a track list is opened and when the home
  view appears, the list re-fetches in the background if its last
  sync is older than 30 minutes; manual refresh always forces a
  re-fetch. Merge replaces the saved track list with the fresh
  fetch in upstream order; playback is not interrupted — if the
  player is playing from that playlist, its queue updates to the
  fresh track list but keeps the current track (match by videoId);
  if the current track was removed upstream, it finishes, then
  playback continues with the fresh queue (`PlaybackQueue.
  replaceTracks`). The existing `refreshingPlaylistId` ProgressView
  is the syncing indicator; counts/date update after sync. A
  failed background sync fails silently (old list kept, logged) —
  never an error for an automatic sync; only manual refresh shows
  errors as before.
- **Evidence:** 10 unit tests (throttle edges, merge semantics,
  queue replace incl. removed-current and shuffle order); the
  SwiftUI appear-trigger is verified by code review.

### 10f. Spotify playlists (played via YouTube matching)

- **Read path (researched on GitHub, no login / no API key / no
  embedded credentials):** parse the id from
  `open.spotify.com/playlist/<id>`, `spotify:playlist:<id>`, or a
  bare id. Fetch `https://open.spotify.com/embed/playlist/<id>`
  and parse the Next.js `__NEXT_DATA__` JSON: playlist name +
  track list (uri, title, subtitle/artists, duration in ms) are
  already in the page, and the same JSON carries the anonymous
  embed bearer token
  (`props.pageProps.state.settings.session.accessToken`) for
  pagination. The embed list is capped at about 100 tracks
  (downloadify); past the cap the remainder is paged from the Web
  API (`/v1/playlists/<id>/tracks?limit=100&offset=N`, Bearer
  token, 429 waits out Retry-After and retries once). Public
  playlists only; private/liked need OAuth and are out of scope —
  the existing invalid-input error is shown for those.
  Sources: LStanbrook/downloadify (embed page, first ~100 tracks),
  SoujiOkita98/playlist-roast-skill SKILL.md (token method),
  spotifyscraper (same anonymous-token approach).
- **Why embed-first (verified live from this VM 2026-12-07):** the
  Web API rate-limits anonymous tokens hard from datacenter IPs —
  the tracks endpoint answers HTTP 429 with Retry-After ≈ 7 hours
  (25550 s on the first attempt, ~25188 s after 6 minutes of
  waiting; a different playlist 429s the same way), so the API
  cannot be the primary read path. The embed page works from the
  same IP: "Today's Top Hits" (50 tracks) returns name + all 50
  tracks + token; "Top 50 USA" (listed 166 songs) returns 83
  tracks in the embed list. Embed tracks carry no per-track cover
  art (the API remainder does); `duration` is in ms; the entity
  has no total/track-count field, so completeness is decided by
  the ~100-track cap (below it: complete; at it: page the API,
  mark incomplete if the API fails).
- **Playback (matching):** Spotify tracks carry title/artist/
  album/duration_ms/cover but no YouTube videoId. `PlaylistTrack.
  source = .spotify` (vs `.youtube`) marks them; at play time the
  player resolves by InnerTube search
  (`youtubei/v1/search`, WEB client, keyless + visitorData) with
  query `"<title> <artist>"`, takes the first video result, then
  plays it through the existing audio path (HLS-first + clamp).
  Resolved videoIds are cached in memory for the session only. If
  search fails or finds nothing, the track is skipped under the
  existing skip rule (max 3 consecutive, then error). Display
  duration comes from Spotify `duration_ms` until resolved; after
  resolving, the played video's true duration governs.
- **UI + sync:** the add-playlist field accepts Spotify links too
  (hint/placeholder updated in both languages); playlist rows show
  a small source badge (YouTube / Spotify) and the track list notes
  Spotify tracks play via YouTube matching; auto-sync applies to
  Spotify playlists as well (same embed-token path, same
  30-minute throttle, same silent-failure rule).
- **Evidence:** 9 + 3 unit tests (token extraction, API track
  mapping, embed-page parsing, search-result picker, URL parser
  for both sources); live chain run from this VM in Swift
  2026-12-07 10:10 HST — `testLiveSpotifyFetchAndMatch` passed in
  2.7 s: embed read (50 tracks) -> first track ("DtMF", Bad Bunny)
  -> YouTube search matched a video -> `resolveMedia` returned an
  HLS audio URL with a true duration. InnerTube search works
  WITHOUT visitorData from this VM ("Babydoll Jamie Miller" ->
  first videoRenderer); the implemented path still sends
  visitorData for robustness. The tracks API itself could NOT be
  verified live from this VM (7-hour 429, above); it is verified
  at the unit-test layer and by the CI live check when the list
  exceeds the embed cap.

### 10g. Verification summary (this VM, 2026-12-07)

- `swift build` clean (YTPlaylistCore only — the plugin target
  needs Xcode/GnoixPluginKit; see Package.swift).
- `swift test`: 81 tests, 0 failures, 2 skipped (the two live
  tests, no env vars). With env vars: both live tests pass —
  YouTube 19.9 s, Spotify 2.7 s.
- `python3 scripts/check-project.py`: all checks pass (15 files
  in pbxproj, 19 L.string keys in both languages, manifest/plist/
  source agreement, no googlevideo/API key/real playlist id in
  Sources).
- **Honest limits:** SwiftUI layout, AVFoundation composition and
  the AVPlayerItem duration behaviour cannot run on this Linux VM
  — verified by code review + unit tests; only CI xcodebuild +
  Jack's device prove the plugin target compiles and the fixes
  hold on device.

## 11. 1.0.3 — 三处真机修复（Jack 2026-12-07 01:00 HST，四张截图）

### 11a. 迷你播放器切页消失
- 根因（代码核实）：PlayerBar 只渲染在 YTPlaylistHomeView 的 NavigationStack 内 ZStack 底部，push TrackListView 后即被替换，音乐继续播、条没了。
- 修法：新增 `YTPlaylistRootView`（`YTPlaylistHomeView.swift`），持有 `@StateObject YTPlaylistViewModel`，在模块根用 `.safeAreaInset(edge: .bottom)` 把 PlayerBar 钉在 NavigationStack 之上；`YTPlaylistHomeView` 改为接 `viewModel` 参数；`YTPlaylistModule.makeRootView` 返回 RootView。Now Playing 的 fullScreenCover 挂在 PlayerBar 上，随之一同上移，切页也不掉。TrackListView 不动（已接 viewModel）。
- 附带：safeAreaInset 让列表内容不再从播放器条下面滑过。

### 11b. Now Playing 全形态错乱
- 截图证实：外屏/内屏、横屏/竖屏全错——封面被推到右侧裁掉，标题/进度条/按钮跑出右边缘，剩余时间看不见。不只横屏。
- 根因（代码核实）：`NowPlayingView` 按竖屏假设布局——封面尺寸取 `container.width` 配固定 360pt 顶栏常量；内容完全忽略 `safeAreaInsets`。Duo 侧栏（内屏横屏）与 Dynamic Island/状态药丸占掉的空间把整列往右顶出屏。
- 修法：GeometryReader 按宽高比分支。竖屏竖排，封面盒子 `min(宽-边距, 高×0.45)`；横屏 Apple Music 式两列，封面在左、尺寸按高度取（宽×0.44、高×0.82），标题/进度/控制在右列左对齐，顶栏（返回 + 视频开关）横跨整宽。全部内容按 `geo.safeAreaInsets` + 基础边距留白，只有模糊背景 `ignoresSafeArea`。封面一律 `.aspectRatio(1, .fit)` + `.frame(maxWidth:maxHeight:)`，绝不可能溢出盒子。横屏控制组间距收紧、播放键缩小。外观不变（模糊封面底 + 暗渐变、白字、弹簧动画）。无固定宽度、无固定顶栏常量。

### 11c. 视频播不出来
- 两个实锤：(a) `videoEnabled` 默认关，打开 Now Playing 时没有任何地方开它——点播放器只看到静态封面；(b) `PlayerLayerView` 把 AVPlayerLayer 当普通 sublayer，只在 `updateUIView` 里设 frame，SwiftUI 转屏/折叠/容器变化时不保证调它，层长期是旧（常为 0）尺寸，视频看不见——合成其实在播。
- 修法：`openNowPlaying()` 自动开视频（`videoWanted` 标志）；切歌后 `playCurrent()` 在解析完成时为新曲重开；关 Now Playing/手动关/停止时清除标志；解析未完成时不报错（`playCurrent` 随后补开）；合成中途关掉或关页面，合成完成后不偷偷换上视频。`PlayerLayerView` 改成 `layerClass = AVPlayerLayer` 的 backing layer，UIKit 自己跟尺寸；`videoGravity` 改 `.resizeAspect`（方形封面区放 16:9 视频留黑边，不裁切）。合成失败仍只显示“视频暂不可用”，音频继续。`resolveMedia` 不动（`progressiveAudioURL`/`videoURL` 本就随 HLS 一起返回）。
- 无新增本地化字符串（复用 `nowplaying.loadingVideo` / `nowplaying.videoUnavailable` 两个旧 key）。

### 11d. Verification summary (this VM, 2026-12-07)
- `swift build` clean (YTPlaylistCore only — the plugin target needs Xcode/GnoixPluginKit; see Package.swift).
- `swift test`: 81 tests, 0 failures, 2 skipped (the two live tests, no env vars) — same count as 1.0.2; no core code changed, so no new tests.
- `python3 scripts/check-project.py`: all checks pass.
- `swiftc -parse` on the four changed plugin files: no syntax errors (only the expected "no such module" for SwiftUI/UIKit/GnoixPluginKit on Linux).
- Version 1.0.3 consistent in `manifest.json`, `YTPlaylistModule.swift`, `GnoixPlugin-Info.plist`.
- **Honest limits:** SwiftUI layout (portrait/landscape branch, safe-area padding) and AVPlayerLayer backing-layer behaviour cannot run on this Linux VM — verified by code review + build/tests only; only CI xcodebuild + Jack's device prove the plugin target compiles and the fixes hold on device, in all six Duo morphologies.
