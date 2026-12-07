# Yingxia 音乐全量移植路线图（Aloha Music）

> 研究对象：Yingxia（https://github.com/jo32/tvbox-silicon ，GPL-3.0）
> 目标：把 Yingxia 的音乐功能**整个**搬出来，做成我们的 Gnoix 插件（Aloha Music，
> 原 YouTube 歌单插件），再把我们原有的 YouTube 歌单直读直播功能作为一条音源
> 加进去——不是替换，是并列。
>
> **许可证与复用规则（2026-12-07 更新）：Yingxia 是 GPL-3.0，本插件是 AGPL-3.0。**
> GPL 代码可以复用进插件，合起来按 AGPL-3.0 走，来源必须注明（见 VERIFICATION.md
> 与相关代码注释）。做法是“能抄就抄、改着用”：映匣已有现成实现的部分（LX 引擎、
> 前置代码、源处理、六通道等）直接拿它的代码，按 Gnoix 插件模块与本插件现有协议
> （MusicCatalogs / ChannelProviders / SourceResolver）改写适配。整段粘贴仍然编不
> 过——映匣是完整 App，它的代码绑着自己的 App 壳、模型和导航，粘进来缺类型缺接口；
> 所以复用是逐段拿、逐段改，不是整文件原样粘。文档中出现的 Yingxia 文件名是来源
> 标注。行数以 2026-12-07 克隆为准。
>
> 状态：路线图 + 1.0.5（Phase 1）与 1.0.6（Phase 2）实施记录。1.0.5 实施见 §6；
> 1.0.6（Phase 2，LX 引擎 + 源管理 UI）已在本地实施完成，见 §6 末尾；Phase 3–4
> 尚未开始。

---

## 0. 总览：两条线并成一个插件

```
Aloha Music（Gnoix 插件，AGPL-3.0）
├── 原有：YouTube 歌单（直读公开列表 → InnerTube 直播音频，HLS 优先）
│         + Spotify 列表（YouTube 匹配播）
├── 新增：音源（Yingxia 音乐系统，全量移植，见下）
│         找歌 Catalog → 解析 Provider → 播放器（共用队列/Now Playing/锁屏）
└── 共用：迷你播放器条、Now Playing、视频（仅 YouTube 曲目）、收藏歌单架、
          设置页、锁屏/耳机/控制中心
```

移植顺序按依赖排：先让“搜得到、放得出”的最小闭环跑起来（Phase 1），再补
引擎与广度（Phase 2–3），最后补体验（Phase 4）。每个 Phase 各一个版本，
编过 + 真机验过才算完。

---

## 1. Yingxia 音乐模块全清单（文件 + 作用 + 去向）

### 1.1 TVCore：纯逻辑层（`Sources/TVCore/Music*.swift`，共 26 文件）

| 文件（行数） | 作用 | 去向 |
|---|---|---|
| `MusicModels.swift` (429) | 平台/版本标签/曲目/音频格式/探头结果/提供方 ID/候选/解析流/音质偏好/尝试记录 | Phase 1（平台、音质、解析流、候选；版本标签与合并属 Phase 3） |
| `MusicCatalog.swift` (190) | `MusicCatalogSource` 协议；QQ 搜索、网易搜索（+ GD fallback + song/detail）；封面尺寸规则 | Phase 1（QQ + 网易） |
| `MusicMiguKuwo.swift` (94) | 咪咕搜索（MD5 签名）、酷我搜索 | Phase 3 |
| `MusicCloudChannels.swift` (157) | 订阅频道解析（`yingxiaMusic`）、`MusicRoutes`、脚本解析通道 `CloudMusicProvider` | Phase 1（订阅解析 + 顺序；**脚本执行改为原生 Swift 通道**，见 §4） |
| `MusicProviders.swift` (28) | `MusicStreamProvider` / `MusicStreamAlternatives` 协议 | Phase 1（协议骨架） |
| `MusicResolution.swift` (819) | 探头 `MusicProber`（Range 读头 sniff）、AVFoundation 检查、流缓存、预取、解析器 `MusicResolver`（并行波次、预算、排序）、跨平台补位 `MusicCompanionFinder`、中断与恢复 | Phase 1（解析器简化版：串行链 + 预算；探头/并行/补位/预取/恢复属 Phase 3） |
| `MusicSearchModel.swift` (205) | 搜索编排：防抖 350ms、四平台并行、随到随展示、取消与代际、10 分钟缓存、合并排名、`directHit`、失败隔离 | Phase 1（两平台简化版）；Phase 3（四平台 + 集合 + directHit 全量） |
| `MusicMatching.swift` (252) | normalize / 拼音 / 版本标签 / `sameRecording` / 合并 / 排名 / directHit | Phase 3（Phase 1 只做“标题+歌手”简并去重） |
| `MusicSourceHealth.swift` (131) | 频道健康：冷却（60s 起翻倍、上限 30min）、预算（GD 50/5min、LX 60/5min）、持久化 | Phase 1（预算 + 冷却简化版）；Phase 3（全量 + 持久化） |
| `MusicLXSources.swift` (623) | LX 源：头部解析、`LXSourceKey`（musicInfo/音质）、源模型、运行时、LX 解析通道 | Phase 2 |
| `MusicExtensions.swift` (580) | 音乐扩展（.ext）：模型、条目解析、LX 桥、运行时、Catalog、Provider | Phase 4 |
| `MusicLyrics.swift` (324) | 歌词模型（行/词）、歌词源协议、加载器 | Phase 4 |
| `MusicOnlineTTML.swift` (359) | 在线 TTML 歌词：设置、缓存、源 | Phase 4 |
| `MusicTimedLyrics.swift` (241) | TTML 解析（MusicTTMLReader/Node） | Phase 4 |
| `MusicLyricsChoice.swift` (240) | 歌词候选搜索、偏好、已导入歌词存储 | Phase 4 |
| `MusicNetwork.swift` (126) | `MusicHTTP`（请求构造/JSON）、`MusicTransport`（可注入的网络层） | Phase 1（本插件沿用既有 URLSession 模式，不另建 transport 层） |
| `MusicPlaylists.swift` (126) | 歌单模型（`MusicPlaylist`）与封面 | 已有对等物：本插件的 `SavedPlaylist` + 收藏歌单架；Phase 3 补“喜欢的歌曲”收藏 |
| `MusicQueue.swift` (323) | 队列（`MusicQueue`）、重复模式、结束判定、续播点、历史 | 已有对等物：本插件的 `PlaybackQueue`；Phase 3 补历史/续播点 |
| `MusicBrowse.swift` (223) | 发现页架子（`MusicBrowseSource` + 栏目合并） | Phase 3 |
| `MusicCollections.swift` (144) | 集合模型（专辑/歌单）、`MusicCollectionSource`、集合排名、专辑查找、文本处理 | Phase 3 |
| `MusicCollectionCatalogs.swift` (80) | QQ 专辑/歌单搜索与取曲 | Phase 3 |
| `MusicNeteaseCollections.swift` (67) | 网易专辑/歌单搜索与取曲 | Phase 3 |
| `MusicSourceSong.swift` (69) | 曲目归属猜测（`MusicSourceSong.Guess`，供扩展/识别用） | Phase 4（扩展识别时） |
| `MusicSearchFilter.swift` (134) | 搜索过滤器（年代/流派/语言/版本） | Phase 3（随搜索页补过滤器） |
| `MusicVideos.swift` (121) | `MusicVideo` + `MusicVideoFinder`（找 MV 并播） | 已有对等物：本插件的 HLS master 全屏视频（仅 YouTube 曲目）；音源曲目的 MV 查找属 Phase 4 |
| `MusicDownloads.swift` (394) | 下载（单曲/整辑离线保存） | **不移植**：插件只播流，不下载（见 §5） |
| `AppleMusicCatalog.swift` (~160) | Apple Music 元数据（艺人图/专辑注释/ISRC/识歌） | **不能移植**（见 §5） |

### 1.2 App：界面与会话层（`App/Music*.swift`，共 27 文件）

| 文件（行数） | 作用 | 去向 |
|---|---|---|
| `MusicView.swift` (1217) | 音乐主页（搜索入口、架子、过滤器菜单） | Phase 1（搜索入口）；Phase 3（发现架子） |
| `MusicPlaybackSession.swift` (1525) | 播放会话（队列/解析/恢复/歌词面板/后台宽限） | 已有对等物：本插件的 `PlayerViewModel`；Phase 3 补预取/恢复 |
| `MusicPlayerViews.swift` (1137) | Now Playing、歌词视图、频道视图、**设置页 `MusicSettingsView`**、歌词时间轴 | Phase 1（设置页）；1.0.4 已有 Now Playing 对等实现 |
| `MusicPlayerSkins.swift` (1439) | 播放器皮肤：标准/玻璃/录音室/黑胶 + 样式切换 UI | Phase 1（标准/玻璃）；Phase 4（录音室/黑胶） |
| `MusicStudioSkin.swift` (976) | 录音室皮肤（含黑胶转盘） | Phase 4 |
| `MusicMiniPlayer.swift` (162) | 迷你播放器条（封面交叉淡入、滑动切歌、tab 栏配件） | 1.0.4 已实现对等物 |
| `MusicNowPlayingScreen.swift` (650) | Now Playing 全屏（面板/重复选择/音量/路线选择） | 1.0.4 已实现对等物（面板与歌词属 Phase 4） |
| `MusicNowPlayingPanels.swift` (156) | Now Playing 面板（歌词/待播清单） | Phase 4 |
| `MusicVideoViews.swift` (75) | “播放视频”按钮与菜单项 | 1.0.4 已实现对等物（YouTube 曲目） |
| `MusicPlaylistViews.swift` (310) | 歌单列表/详情/菜单 | 已有对等物：收藏歌单架 + TrackListView |
| `MusicOnlineLyricsSettings.swift` (122) | 在线歌词设置区 + 歌词镜像编辑器 | Phase 4 |
| `MusicLyricsPicker.swift` (248) | 歌词选择器 + 时间轴条 | Phase 4 |
| `MusicWordLyrics.swift` (251) | 逐词歌词视图 | Phase 4 |
| `MusicDownloadsView.swift` (530) | 下载管理 UI | 不移植（同下载） |
| `MusicSongInfoView.swift` (214) | 歌曲详情页 | Phase 3（随专辑/艺人页） |
| `MusicAppleViews.swift` (135) | Apple Music 元数据展示（注释/艺人/专辑） | 不能移植（同 AppleMusicCatalog） |
| `MusicArtworkBackdrop.swift` (83) | 封面背景 | 已有对等物（Now Playing 模糊封面） |
| `MusicAudioLevels.swift` (159) | 音频电平（可视化） | Phase 4（可选） |
| `MusicRemoteControl.swift` (183) | 远程控制（锁屏/耳机命令） | 已有对等物（1.0.1 的 MPRemoteCommandCenter） |
| `MusicMacPlayer.swift` (608) / `MusicMacBrowse.swift` (537) / `MusicMacMiniPlayer.swift` (178) | macOS 播放器/发现/迷你条 | 不移植（插件只跑 iOS 宿主） |
| `MusicTVPlayer.swift` (159) / `MusicTVScreen.swift` (263) | tvOS 播放器/页面 | 不移植（插件只跑 iOS 宿主） |
| `MusicIntents.swift` (66) | Siri/快捷指令（播歌/随机喜欢） | 不移植（宿主 App 的能力，插件无入口） |
| `MusicQADemo.swift` (109) | 内部 QA 演示 | 不移植 |

---

## 2. 分阶段计划

### Phase 1 — 1.0.5：改名 + 设置页 + 订阅通道 + QQ/网易搜索（本轮实施）

- 改名阿罗哈音乐（导航栏只叫 `Aloha`）；设置页（音质/播放器样式/自动同步/音源开关）；
  6 个订阅通道原生 Swift 实现（见 §4）；QQ + 网易搜索 Catalog；搜到的歌经通道解析播放。
- 协议骨架先立好（`MusicCatalogSource` / `MusicStreamProvider` / `MusicRoutes`），
  后续 Phase 只加实现、不改接口。
- 不含：LX 引擎、酷我/咪咕搜索、合并/排名全量、歌词、扩展、下载。

### Phase 2 — 1.0.6：LX .js 源引擎（已实施，本地，未推送）

- JavaScriptCore + 新写的 `lx` prelude（`LXHostAPI.swift`，内嵌字符串）+ 源库管理 UI
  （导入/开关/删除/置顶/更新）；一个引擎解锁全部平台（社区脚本），与订阅通道并列
  为解析路由的后备（通道先问，LX 后问）。
- 源脚本只从用户明确导入的地址进；`console` 静默；不暴露文件系统；网络经宿主代理。
- 实施记录见 §6 末尾、BUILD_LOG.md 1.0.6 节、VERIFICATION.md §14。

### Phase 3 — 1.0.7：搜索全量 + 集合/发现 + 播放链路补齐

- 酷我/咪咕 Catalog；`MusicMatching` 全量（合并/排名/directHit）；跨平台补位
  （Companion 查找）；探头（Range 读头 sniff + 完整度判定）；解析器并行波次、
  预取下一首、失败恢复；健康全量 + 持久化；专辑/歌单集合页；发现架子；
  “喜欢的歌曲”收藏；搜索过滤器；历史/续播点。

### Phase 4 — 1.0.8（可选，视 Jack 决定）：歌词 + 扩展 + 皮肤

- 在线歌词（TTML）+ 逐词显示 + 歌词选择器/镜像编辑器 + Now Playing 歌词面板；
  音乐扩展（.ext）；录音室/黑胶皮肤；音频电平可视化；音源曲目 MV 查找。

---

## 3. 不能搬的部分（硬性）

1. **AppleMusicCatalog（Apple Music 元数据）——不能搬。** 它走 Yingxia 自己的
   Cloudflare Worker（`yingxia-music.getmegaportal.com`），Worker 里持有 Yingxia
   的 MusicKit key；只做元数据 enrichment，不参与播放。没有自己的 MusicKit
   key / Worker 就不要做。**注意：先前任务简述里 Phase 3 的“Apple Music metadata”
   一项是错的，按本条为准——不做。**
2. **下载（MusicDownloads + MusicDownloadsView）——不移植。** 插件只播流，不
   存音频文件；Gnoix 宿主的插件沙盒与后台下载能力也不对口。
3. **macOS / tvOS 界面（MusicMac*、MusicTV*）——不移植。** 插件只跑在 iOS 宿主里。
4. **Siri/快捷指令（MusicIntents）——不移植。** 那是宿主 App 的入口，插件没有。
5. **HYW 通道**可用，但**须用户自己填密钥**（见 §4）；密钥不存在插件里、不写死。
6. **QQ 搜索匿名调用在数据中心 IP 上回 code 2001**（VM 已验证；Yingxia 源码
   注释一致）。实现照做，真机（住宅 IP）验证；失败时只标该平台失败，不拖垮搜索。

---

## 4. 订阅通道（Phase 1 的解析核心）

公开订阅：`https://bright-harbor.pages.dev/v1/tvbox.json`，`yingxiaMusic` 键。
Jack 于 2026-12-07 提供。订阅是公开数据；通道是第三方公开 API，解析逻辑
按公开的 resolver 脚本（`music.*.js`，257 行）的**行为**用 Swift 重写，不复制
其代码。频道列表与顺序以订阅为准，运行时拉取、本地缓存、离线用快照兜底。

| 通道 | 平台 | 解析方式（行为描述） | 备注 |
|---|---|---|---|
| migu | 咪咕 | 咪咕 H5 听歌接口取 128k 地址；再按档位拼高档位地址并 HEAD 验货 | 响应体是 base64 的位移混淆 JSON，须解开；ID 是 `contentId_copyrightId` |
| nianxin | 酷我/网易 | `kw.php` / `wy.php`，按档位 level 逐个试 | lossless→[lossless, exhigh]，high→[exhigh, standard]，standard→[standard] |
| vkeys | QQ | `api.vkeys.cn` 取链，quality 10/8/6 | 风控文案→upstreamRisk；频繁/限流→rateLimited |
| gdstudio | 网易 | `music-api.gdstudio.xyz` 取链，br 999/320/128 | 预算 50 请求/5 分钟，搜索与解析共用 |
| xinghai | 酷我/网易 | `yy.zddyr.top/lx/api/` | 仅其它通道失败时用；预算 30/5 分钟；须注明来源 |
| hyw | QQ | IP 直连接口取链，quality flac/320k/128k | 须用户填密钥；无密钥不启用 |

解析顺序（订阅 `order`）：migu→nianxin(kuwo)→vkeys(qq)→gdstudio(netease)→
xinghai(kuwo)→nianxin(netease)→hyw(qq)→xinghai(netease)；`primaries` 4
（Yingxia 前 4 个并行；本插件 Phase 1 先串行，Phase 3 再补并行波次）。

依赖 honesty：通道依赖第三方服务与 Yingxia 的公开订阅文件持续可用；任一
挂掉时该通道失败、链路自动往下试；订阅文件本身挂掉时用本地快照。

---

## 5. 与现有插件的关系（什么保持不变）

- YouTube 歌单直读直播、Spotify 匹配播、HLS 音频、自动同步、锁屏 Now Playing、
  视频（HLS master 全屏播放）、收藏歌单架、迷你播放器条全部保持不变；音源是
  **新增**的一条播放链路，不是替换。
- `PlaylistTrack` 加 `catalogIDs`（跨平台 ID 字典）与新 `PlaylistSource` 案
  （qq/netease/kuwo/migu）；`videoId` 对音源曲目存主平台歌曲 ID（与 Spotify
  曲目拿 `videoId` 存 Spotify ID 的做法一致）。
- 音源解析到的地址只在内存里过一遍、不持久化（与现有 YouTube 音频地址规则一致）。
- 音源歌单（搜索结果收藏成的歌单）不走 YouTube/Spotify 的 auto-sync（上游是
  Catalog 搜索结果，无固定列表可同步）；手动刷新对它不做事，UI 有说明。

---

## 6. 1.0.5 实施记录

实施完成（2026-12-07，本地，未推送）。版本 1.0.5：改名阿罗哈音乐（导航栏 Aloha）、设置页、6 通道音源（原生 Swift）、QQ + 网易云搜索、通道播放。YouTube 歌单功能原样保留为第一等来源。

### 新增文件（核心，Sources/YTPlaylistCore/）
- `MusicPlatform.swift` — 平台/音质/播放器样式枚举。
- `MusicSourceErrors.swift` — `SourceError` 错误分类 + JSON 取值 helper + HTML 标签剥离。
- `PluginSettings.swift` — 设置值（Codable、宽容解码）+ `autoSyncInterval` / `qualityTier` / `preferHighQuality` 派生值。**实测修正**：`decodeIfPresent` 对未知枚举 raw 值会抛错而非返回 nil，解码器现先按字符串读再映射，全部字段缺失/错型/未知值都回默认值，永不抛错。
- `MusicCatalogs.swift` — `MusicCatalogSource` 协议；`QQMusicCatalog`（mobile search）、`NeteaseMusicCatalog`（cloudsearch + GD Studio 兜底 + song/detail 补时长/封面）；`SourcedSearch.merge`（平台顺序 + 标题+艺人去重；时长感知去重是 Phase 3）。
- `CloudMusicChannels.swift` — `CloudChannel` / `MusicRoutes` / `CloudMusicListing`（订阅解析 + 内置快照，2026-12-07 抓取）。**实测修正**：订阅 `order` 是 `[平台, 通道]` 字符串对数组、`notes` 是对象数组、`Route` 构造是 `(平台, 通道)` 位置参数；`CloudChannel.detail` 返回非空字符串而非 Optional。
- `ChannelProviders.swift` — `MusicStreamProvider` 协议 + 共享 HTTP；六通道原生实现：vkeys（QQ）、gdstudio（网易云）、nianxin（酷我/网易云）、xinghai（酷我/网易云，兜底）、migu（咪咕，base64 解扰 + 档位重调 + HEAD 校验）、hyw（QQ，需密钥）。`ResolvedSourceStream.headers` 是非空字典（默认 `[:]`），非 Optional。
- `SourceResolver.swift` — 通道链 actor：按订阅顺序走、跳过禁用通道/无 ID 路由、首个成功即返回、全败抛最后一个错误、无路可走抛 `.noChannels`、15 秒总限；`SourceBudget`（GD 50/5min、星海 30/5min，窗口内计数）。**实测修正**：预算拒绝的路由也算“已尝试”，错误应为 rateLimited 而非 noChannels。

### 新增文件（插件，Sources/YTPlaylistPlugin/）
- `PluginSettingsStore.swift` — 设置存取（宿主 preferences，`aloha.*` 键）+ ObservableObject。
- `CloudMusicSubscription.swift` — 订阅运行时拉取 + 缓存（`dataDirectory/tvbox-music.json`）+ 内置快照兜底；`makeResolver(settings:)`。
- `SettingsView.swift` — 设置页：音质/播放器样式/自动同步（15/30/60/手动）/逐通道开关 + HYW 密钥栏 + GD/星海备注 + 订阅刷新。
- `MusicSearchView.swift` — 搜索页：350ms 防抖、QQ + 网易云并行、`SourcedSearch.merge`、逐平台失败行、点播（临时歌单）、保存为来源歌单。

### 改动文件
- `Models.swift` — `PlaylistSource` 加 qq/netease/kuwo/migu；`PlaylistTrack` 加 `catalogIDs` + `songID(for:)` / `allSongIDs`；`SavedPlaylist.shouldAutoSync(now:interval:)`。
- `MediaResolution.swift` / `InnerTubeClient.swift` — `parseHLSMaster` / `resolveMedia` / `resolveAudioURL` 加 `preferHighQuality`（默认 true，高=LC-AAC 234，标准=HE-AAC 233）。
- `YTPlaylistModule.swift` — 改名 + 版本 1.0.5 + 共享 settings/subscription stores + `makeSettingsView` 返回 SettingsView。
- `YTPlaylistHomeView.swift` — view model 持 stores、设置驱动自动同步间隔、来源歌单不参与同步、`saveSourcedPlaylist`、首页搜索入口、来源徽章、TrackListView 来源提示。
- `PlayerViewModel.swift` — `playCurrent` 分支（YouTube/Spotify 走 InnerTube、来源曲走通道链，AVURLAsset 带 headers、trustedDuration 取列表时长、无视频）；`audioSourceLabel` 显示通道上游；`showsVideoAction`（来源曲无视频）；`playerStyle`；`handleResolveFailure` 抽出共用跳歌逻辑。
- `NowPlayingView.swift` — 玻璃样式（ultraThinMaterial + 浅渐变 + 封面玻璃边）；播放视频按钮/菜单按 `showsVideoAction` 显隐；来源行显示平台名。
- `Localization.swift` — `L.platformName(_:)`（显式分支，字面 key，可供 check-project.py 核对）。
- `Resources/zh-Hans.lproj/Localizable.strings`、`Resources/en.lproj/Localizable.strings` — `plugin.title` = "Aloha"、`home.add` 改为“添加到收藏歌单”；新增 settings.*/search.*/source.error.*/music.platform.*/tracklist.sourceNote（中英双语，另补 `source.error.upstreamRisk`）。
- `manifest.json`、`GnoixPlugin-Info.plist` — 名称“阿罗哈音乐”、版本 1.0.5、详情重写（YouTube/Spotify + QQ/网易云搜索）。
- `scripts/gen-xcodeproj.py` — CORE_FILES +7、PLUGIN_FILES +4；**实测修正**：原 id 分配（core 1..N、plugin 11..）在 core 超过 10 个文件时会撞号，新增文件改走 0x30..（core）/0x40..（plugin），原有文件 id 不变；已重生成 `project.pbxproj`（27 个文件）。
- `.github/workflows/build.yml` — core-linux live 环境加 `YTPLAYLIST_LIVE_SEARCH: 1`。
- `docs/YINGXIA-FULL-PORT-PLAN.md` 本节；`VERIFICATION.md` §13；`BUILD_LOG.md` 1.0.5 节；`README.md` 改名与 1.0.5 说明。

### 测试（Tests/YTPlaylistCoreTests/）
- 新增：`CloudChannelTests`（订阅解析 fixture + 内置快照 sanity）、`ChannelProviderTests`（六通道 parse fixture、Migu 解扰往返、档位重调、ID 拆分）、`SourceResolverTests`（链顺序、禁用跳过、平台跳过、全败、预算）、`CatalogParsingTests`（QQ/网易云/GD/详情 fixture + 合并去重）、`SettingsTests`（默认值、Codable 往返、宽容解码、catalogIDs、同步间隔参数）、`QualityMappingTests`（HLS 高/标准选档）。
- `LiveVerificationTests` 新增 `testLiveNeteaseSearch` 与 `testLiveQQSearch`（`YTPLAYLIST_LIVE_SEARCH=1` 门控；QQ 接受结果或 code 2001，不崩溃）。
- 结果：**133 测 0 失败，4 个 live 跳过**（无环境变量）。带 `YTPLAYLIST_LIVE_SEARCH=1` 实测：网易云搜“周杰伦 晴天”回 20 首，首首“晴天 (原唱 周杰伦)”；QQ 回 code 2001（本机数据中心 IP 的匿名拒绝，符合预期，真机 residential IP 待验）。
- `swift build` 干净；`python3 scripts/check-project.py` 165 PASS 0 FAIL；`swiftc -parse` 9 个改动/新增插件文件无语法错（只剩 Linux 上无 SwiftUI/UIKit/GnoixPluginKit 的意料内报错）。

### 未验证项（需 CI xcodebuild + Jack 真机）
- 插件目标编译（Linux 无 Xcode/SwiftUI/MediaPlayer/UIKit/GnoixPluginKit）。
- SwiftUI 布局（设置页、搜索页、玻璃样式）、AVPlayer 通道音频实际出声、HYW 密钥流程、QQ 搜索真机（residential IP）、六形态 Now Playing。
- 通道行为：Migu 解扰/档位重调的真实端点形状、GD/星海预算窗口、HYW 密钥有效性——均待真机实测；Migu 档位重调的 HEAD 校验在真机网络下才有意义。

## 7. 1.0.6 实施记录（Phase 2：LX .js 源引擎 + 源管理 UI）

实施完成（2026-12-07，本地，未推送）。版本 1.0.6：LX 源引擎 + 源库管理 + 解析链后备。YouTube 歌单、Spotify 匹配、六通道、QQ/网易云搜索原样保留。

### 许可证与复用（2026-12-07 更新）
- 本插件 AGPL-3.0，映匣 GPL-3.0：GPL 代码可以复用进插件，合起来按 AGPL-3.0 走，来源必须注明；做法是“能抄就抄、改着用”，逐段拿、逐段改。本版的 LX 引擎与 prelude 是按公开 LX Music 契约（`docs/YINGXIA-SOURCES-PLAN.md` §3）新写的，不是复制——已写的代码按新规则留着，不推倒。来源标注见 VERIFICATION.md §14 与相关代码注释。

### 新增文件（核心，Sources/YTPlaylistCore/）
- `LXSourceInfo.swift` — LX 头部注释解析（`@name` 等，长度截断、缺省回默认值）、LX 平台键（tx/wy/kw/mg，kg 无目录）、音质选择（lossless：flac→flac24bit→320k→128k；high：320k→128k；standard：只 128k；无声明默认 320k/128k）、`musicInfo` 拼装（咪咕拆 contentId/copyrightId，QQ 补 strMediaMid，酷我补 rid，interval 为 `MM:SS`）、`LXSource` 元数据模型 + FNV-1a 校验和。
- `LXSourceLibrary.swift` — 源库持久化（`lx-sources.json` 元数据列表 + `LXSources/<id>.js` 每源一个文件，原子写入；同 `PlaylistStore` 模式）：导入/更新/开关/置顶/删除/取脚本；空脚本与超 9MB 脚本拒绝；损坏的元数据文件读作空库，不崩插件。

### 新增文件（插件，Sources/YTPlaylistPlugin/）
- `LXHostAPI.swift` — 新写的 `lx` prelude（内嵌 Swift 字符串，不走 Resources 打包）：`lx.on/send/request`（needle 回调语义）、`utils.crypto`（aes/rsa/random/md5）、`utils.buffer`（最小 Node Buffer）、`utils.zlib`（inflate/deflate，经 `__host`）、定时器、`console` 静默、`lx.version` 2.0.0 / `env` desktop、`__lxMusicUrl` 驱动（返回值 / Promise / 回调三种 handler 风格都接）。
- `JSCSourceRuntime.swift` — JavaScriptCore 运行时：每源一个 `JSContext` + 串行队列（JSContext 非线程安全；跑飞的脚本只堵自己的队列）、`__host` 桥（httpStart/httpPoll/httpCancel 经 URLSession、crypto 经 CommonCrypto/Security/CryptoKit/Compression、md5、module lx://info 与 lx://script、inited 信号）、最多 3 会话 LRU、load 20 秒 / musicUrl 7.5 秒超时（超时丢会话，下次重建）、prelude 自检（`lx` 不存在立即失败，不等 20 秒）。
- `LXMusicProvider.swift` — 每源一个 provider（id `lx:<源 id>`），平台取自源声明；`resolve(track:)` 按音质映射问 `musicUrl`，上游标签 `lx:<源名>`。
- `LXSourceLibraryStore.swift` — 管理 store（ObservableObject）：URL 导入（下载 ≤9MB、UTF-8）、粘贴导入、文件导入（`.fileImporter`）、导入时先加载验证（加载失败不保存，回滚）、开关/置顶/删除/从 origin 更新（校验和相同为无变化）、`providersAndRoutes()`（启用源的 provider + 路由，QQ/网易云/酷我/咪咕顺序）。
- `LXSourcesView.swift` — 设置页内 LX 区：源列表（开关 + 名称 + 版本·平台 + 长按菜单置顶/更新/删除 + 滑动删除）、URL 添加、粘贴脚本 sheet、文件导入、状态行（中英双语 `lx.*` 键）。

### 改动文件
- `SourceResolver.swift` — `select` 加 `track: PlaylistTrack? = nil` 参数，走 track 版 `resolve`（LX 源要歌名/歌手拼 `musicInfo`；通道 provider 的默认转发不受影响）。
- `CloudMusicSubscription.swift` — `makeResolver` 加 `extraProviders` / `extraOrder`（LX 路由追加在订阅顺序之后）。
- `PlayerViewModel.swift` — 持 `lxSources`，resolver 指纹含 LX 源 id 与路由；`resolveSourced` 传 track。
- `YTPlaylistHomeView.swift` / `YTPlaylistModule.swift` — 共享 LX store（module 建一次，根视图与设置页共用；后台预热会话）；版本 1.0.6。
- `SettingsView.swift` — 嵌入 `LXSourcesSection`。
- `ChannelProviders.swift` — 注释里的 MIT 旧说法改 AGPL-3.0（顺手修）。
- `manifest.json`、`GnoixPlugin-Info.plist` — 版本 1.0.6、详情加 LX 说明。
- `Resources/zh-Hans.lproj/Localizable.strings`、`Resources/en.lproj/Localizable.strings` — 新增 `lx.*` 键（中英双语）。
- `scripts/gen-xcodeproj.py` — CORE_FILES +2、PLUGIN_FILES +5，已重生成 `project.pbxproj`（34 个文件）。
- `docs/YINGXIA-FULL-PORT-PLAN.md` 本节；`VERIFICATION.md` §14；`BUILD_LOG.md` 1.0.6 节；`README.md` 状态与 LX 说明。

### 测试（Tests/YTPlaylistCoreTests/）
- 新增：`LXSourceTests`（头部解析、音质映射表、四平台 musicInfo、咪咕 ID 拆分、校验和）、`LXSourceLibraryTests`（导入/开关/置顶/更新/删除/损坏元数据，临时目录）、`SourceResolverTests.testResolverPassesTrackToProviders`（track 透传到 provider）。
- prelude JS 另在 Node v24 实跑验证（`/tmp/lx-prelude-test/harness.js`，桩 `__host` 按 Swift 桥实现）：20 项全过——`lx` 对象、Buffer 编解码、md5、randomBytes、zlib 往返、aes-128-ecb 往返、非法事件/重复 inited 抛错、inited 载荷、musicUrl 三种 handler 风格（async 返回值 / 同步返回值 / 回调）、handler 抛错、setTimeout。注意：桩的 `__hostTimer` 必须用 Node 原生定时器实现，prelude 会覆盖全局 `setTimeout`（Swift 运行时用 `queue.asyncAfter`，不受影响）。
- 结果：**161 测 0 失败，4 个 live 跳过**（无环境变量）。`swift build` 干净；`python3 scripts/check-project.py` 205 PASS 0 FAIL；`swiftc -parse` 10 个新增/改动插件文件无语法错（只剩 Linux 上无 SwiftUI/UIKit/GnoixPluginKit/JavaScriptCore 等的意料内报错）。

### 未验证项（需 CI xcodebuild + Jack 真机）
- 插件目标编译（Linux 无 Xcode/JavaScriptCore/SwiftUI/MediaPlayer/UIKit/GnoixPluginKit）；`import JavaScriptCore / CommonCrypto / Compression / CryptoKit / Security / UniformTypeIdentifiers` 只在 iOS 工具链下解析。
- JSC 运行时真实行为：真机上导入一个公开社区 LX 源、搜一首 QQ/网易云歌、看通道失败后 LX 是否接上并出声（仓库不内置任何第三方源脚本，须 Jack 提供或用公开社区源）。
- 源管理 UI：设置页 LX 区的布局、文件导入（`.fileImporter` 在宿主内）、置顶/更新/删除、六形态。
- LX 源兼容率：社区源质量参差，混淆脚本可能用到 prelude 未覆盖的 Node 语义——先保最常见路径（`lx.request` + crypto），个案按报错补。
