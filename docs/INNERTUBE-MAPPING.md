# InnerTube 概念映射 / InnerTube Concept Mapping

本插件直接调用 YouTube 的 InnerTube 接口（YouTube 网页/客户端自己用的
内部接口），不是官方 Data API。参考实现：**yt-dlp 2026.12.06**
（`yt_dlp/extractor/youtube/`，Unlicense）与 **YouTube.js**
（LuanRT/YouTube.js，MIT）。本插件**不包含**它们的源码，只是按同一套
接口重新实现；下表说明每一项的对应关系、实现程度与诚实边界。

Reference implementations: **yt-dlp 2026.12.06** and **YouTube.js**
(LuanRT). This plugin contains no source from either; it re-implements
the same InnerTube calls in Swift. The table below states what is
implemented, where it lives, and what is deliberately not implemented.

## 已实现 / Implemented

| 概念 | 参考位置 | 本插件实现 |
|---|---|---|
| 读公开歌单：`POST youtubei/v1/browse`，`browseId = "VL" + playlistId`，WEB 客户端，免登录免 key | yt-dlp `YoutubePlaylistIE`；YouTube.js `Innertube.getPlaylist(id)` | `Sources/YTPlaylistCore/InnerTubeClient.swift` — `fetchPlaylist(playlistId:sourceInput:)` |
| 歌单翻页：跟随 continuation token，每页 100 首，直到没有 token | yt-dlp 的 continuation 循环 | 同上。**只跟同一列表末尾的 token**；第二个 section 的 token 属于“相关歌单”架子，跟了会返回别的歌单（2026-12-06 实测确认） |
| 曲目解析（当前形状）：`lockupViewModel`，`contentType == LOCKUP_CONTENT_TYPE_VIDEO`，`contentId` 即 videoId，标题/频道/时长/封面 | yt-dlp `_tab.py` `_extract_lockup_view_model` | `InnerTubeClient.parseLockup(_:)`：标题 `metadata.lockupMetadataViewModel.title.content`；频道取带 `browseEndpoint` 的 metadata 行；时长取缩略图角标文字；封面取最大缩略图 |
| 曲目解析（旧形状兜底）：`playlistVideoRenderer` | 旧版 InnerTube 响应 | `InnerTubeClient.parseLegacyRenderer(_:)` |
| 取音频：`POST youtubei/v1/player`，VISIONOS 1.02 客户端 + homepage 现取的 `visitorData`（请求头 `X-Goog-Visitor-Id` + `context.client.visitorData`），免登录免 key | yt-dlp `_base.py` `INNERTUBE_CLIENTS` + `_video.py` 默认客户端；YouTube.js 的 InnerTube session | `InnerTubeClient.resolveAudioURL(videoId:)`。无 visitorData 时一律 `LOGIN_REQUIRED`，有则 `OK`（2026-12-06 实测 3 首 + 第 2 个单子首首） |
| 音频格式选择：itag 140（m4a AAC）优先，139 兜底；绝不选 251（Opus/WebM，AVPlayer 播不了） | yt-dlp 的格式排序（按需取音频） | 同上。带 `signatureCipher` 的格式直接跳过，不解签。**1.0.2 起：先走 HLS**——`streamingData.hlsManifestUrl` 的默认音频媒体列表优先（LC-AAC 234 高于 HE-AAC 233）；itag 140 只作兜底，因为渐进式 itag 140 DASH m4a 常带空 stts atom，AVPlayer 会把时长报成约 2 倍、后半段放静音（FreeTube iOS CLAUDE.md §7；Spotube；phonto-native）。兜底命中时按已知真实时长钳制时间线并合成自然结束（`PlaybackTimeline.reconciledPlayback`） |
| 视频：直接播 `streamingData.hlsManifestUrl` 主清单——内含 H.264 视频变体（144p–1080p）+ AAC 音频，AVPlayer 自适应播放，单 URL、无合成 | 1.0.4 起（2026-12-07 实测：4llGXrICmDY 的主清单含 avc1 144p/240p/360p/480p/720p/1080p + mp4a 音频；1.0.2/1.0.3 的 itag 134 视频 + itag 140 音频 `AVMutableComposition` 合成路已删） | `MediaResolution.ResolvedMedia.hlsMasterURL`（`resolveMediaAttempt` 保留主清单 URL）；`PlayerViewModel.openVideoPlayer()` 播主清单，`closeVideoPlayer()` 切回音频 |
| 搜索匹配：`POST youtubei/v1/search`，WEB 客户端，keyless + visitorData | yt-dlp `YoutubeSearchIE` 的搜索对应物 | `InnerTubeClient.searchVideo(query:)`：取第一个 `videoRenderer` 的 videoId。供 Spotify 曲目匹配到 YouTube 用（1.0.2 起） |
| 直链有时效（约 6 小时）且绑定 IP：播放时现取现用，绝不存盘 | yt-dlp 每次播放都重新解析 | `PlaylistTrack` 模型根本没有音频链接字段；`PlaylistStore` 存盘前还会用测试断言没有 `googlevideo` 字样 |
| 歌单链接解析：playlist/watch/embed/ youtu.be / music.youtube.com / 裸 ID | yt-dlp `YoutubeIE._match_id()` 的 playlist 对应物 | `Sources/YTPlaylistCore/PlaylistURLParser.swift` |
| 队列：顺序 / 随机 / 循环（关/全部/单曲） | 各播放器的队列逻辑 | `Sources/YTPlaylistCore/PlaybackQueue.swift`（纯逻辑，Linux 可测） |
| 播放：AVPlayer，播完自动下一首，播不了自动跳过（连续 3 首失败停下） | iOS AVFoundation | `Sources/YTPlaylistPlugin/PlayerViewModel.swift` |

## 未实现 / Deliberately NOT implemented

| 能力 | 状态 | 原因 / 替代 |
|---|---|---|
| 签名解密（`signatureCipher` / `n` 参数，player JS） | 未实现 | 需要 JS 引擎 / 持续跟进 `base.js`；VISIONOS 客户端目前直接返回明文 URL，遇到只有 cipher 的视频直接报错并跳过，不伪造结果 |
| SABR 流（iOS/Android 客户端只回 `serverAbrStreamingUrl`，无直链） | 未实现 | 需要 SABR 客户端；本插件不用 iOS/Android 客户端取音频 |
| PO token（WEB 客户端现在要求） | 未实现 | 不用 WEB 客户端取音频；VISIONOS + visitorData 目前不需要 |
| 登录 / Cookie / 年龄限制绕过 | 未实现 | 需要用户凭证与持续对抗；需登录的视频/歌单按 `playabilityStatus` 原样报错，私密歌单报“读不了” |
| 官方 Data API key | 不用 | 全部调用都是 keyless（yt-dlp 2026.12.06 默认也是 keyless）；仓库里没有任何 API key |
| 匹配其他音源（网易云/酷我/QQ） | 明确不做 | 用户要求：直接播 YouTube。代码里没有任何匹配逻辑 |
| 搜索、频道、歌词、下载 | 未实现 | 超出 1.0.0 范围；可后续按需加 |
| 断点续播 / 跨设备同步 | 未实现 | 歌单只存本机；播放进度不保存 |

## 需要跟随上游更新的常量 / Constants to bump from upstream

| 常量 | 位置 | 说明 |
|---|---|---|
| WEB 客户端版本（`/browse` 用） | `InnerTubeClient.webClientVersion`（当前 `2.20260708.00.00`） | YouTube 会软禁过期的 WEB 客户端版本；失效时先从 `yt_dlp/extractor/youtube/_base.py` 抄最新版本 |
| VISIONOS 客户端版本 / 设备 / 系统版本（`/player` 用） | `InnerTubeClient.visionOSClientVersion`（`1.02`）、`deviceModel`（`RealityDevice17,1`）、`osVersion`（`26.5.23O471`） | 同上；失效时先看 yt-dlp 的 `INNERTUBE_CLIENTS` 里 visionos 一项 |
| `lockupViewModel` 解析路径 | `InnerTubeClient.parseLockup(_:)` | YouTube 改版时最先变的就是这里；CI 的真网检查（`LiveVerificationTests`）会在每次构建时实测，变了就报错 |
| Safari User-Agent（取 visitorData 用） | `InnerTubeClient.visionOSUserAgent` | 首页反爬升级时可能要换；换之前先确认 yt-dlp 用的 UA |

## 已验证的数字（2026-12-06，见 VERIFICATION.md）

- 例单（标题“音乐”）：列表标 1,051 首，实际可播 **955 首**（10 页，每页 100 首，去重后；90 首已死：50 首标题不可见、40 首“视频不可用”）。
- 第二单（Lofi Girl Compilations & Mixes）：78 集，1 页 76 首（余下 2 首在续页），首首可播。
- 取音频：VISIONOS + visitorData，3 首测试视频 + 第二单首首全部 `playabilityStatus: OK`，itag 140 直链，`expiresInSeconds` 21540（约 6 小时），Range 取回 HTTP 206 `audio/mp4` 1024 字节。
- 1.0.2（2026-12-07）：HLS 优先——VISIONOS 响应含 `hlsManifestUrl`，主列表含两路音频（itag 233 HE-AAC、234 LC-AAC，均 DEFAULT=YES），234 媒体列表 51 段、#EXTINF 合计 258.72 s、#EXT-X-ENDLIST；live 检查解析到 HLS 播放列表 URL（`application/vnd.apple.mpegurl`），真实时长与列表一致，itag 140 兜底仍 Range 取回 HTTP 206 `audio/mp4`。
- Spotify 读单（2026-12-07）：embed 页 `__NEXT_DATA__` 含歌单名 + 曲目列表 + 匿名 token；"Today's Top Hits" 取回 50 首全单；Web API 从数据中心 IP 回 HTTP 429、Retry-After 约 7 小时，故 embed 优先、API 只补超 100 首的余量。
