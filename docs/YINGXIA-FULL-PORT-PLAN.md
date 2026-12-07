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
> 状态：路线图 + 1.0.5（Phase 1）、1.0.6（Phase 2）与 1.0.7（Phase 3）实施记录。1.0.5 实施见 §6；
> 1.0.6（Phase 2，LX 引擎 + 源管理 UI）见 §7；1.0.7（Phase 3，酷我/咪咕目录 + 收藏/发现 +
> 喜好 + Apple 元数据）已在本地实施完成，见 §8；Phase 4 尚未开始。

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

- 改名 Aloha（导航栏只叫 `Aloha`）；设置页（音质/播放器样式/自动同步/音源开关）；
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

### Phase 3 — 1.0.7：剩余目录 + 收藏/发现 + 喜好（已实施，本地，未推送）

- 酷我/咪咕 Catalog（搜索进四平台并行搜索，固定合并顺序 QQ → 网易 → 咪咕 → 酷我）；
  专辑/歌单集合页（QQ + 网易专辑/歌单搜索与取曲，QQ 排行榜、网易榜单/推荐歌单/
  新专辑）；发现架子（栏目合并，6 小时会话缓存）；艺人页（四平台歌曲过滤 +
  QQ/网易专辑 + 网易艺人记录 + Apple 专辑）；“喜欢的歌曲/专辑/歌单”本地收藏
  （`favorites.json`，与 `PlaylistStore` 同模式）；搜索页加专辑/歌单、艺人、
  Apple Music 元数据三区；Apple Music 只做元数据（公开 iTunes Search API，无
  MusicKit、无映匣 Worker）。
- 本轮没做的 `MusicMatching` 全量、跨平台补位、探头、解析器并行波次、预取、
  健康全量 + 持久化、搜索过滤器、历史/续播点，已由 Phase 4（1.0.8，§9）做完。
  实施记录见 §8、BUILD_LOG.md 1.0.7 节、VERIFICATION.md §15。

### Phase 4 — 1.0.8：歌词 + 扩展 + 皮肤 + 源健康 + 剩余收尾（已实施，本地，未推送）

- 在线歌词（QQ/网易/酷我 LRC，逐行滚动 + 词级高亮 + 点行 seek）+ 歌词镜像编辑器
  （本地保存，镜像优先）+ Now Playing 歌词面板；音乐扩展（.ext 导入/开关/删除/
  置顶/更新 + 示例扩展）；录音室/黑胶皮肤；音源曲目 MV 查找（搜 MV 播 HLS 主清单）；
  源健康探测 + 持久化 + 设置页状态行；搜索过滤器（平台/版本/音质）；`MusicMatching`
  全量（合并/排名/directHit）、跨平台补位、解析器并行波次（前 4 路并行、首个成功即
  返回）、预取下一首、历史/续播点。
- 明确没做的：拼音（需拼音表）、TTML（无端点回 TTML）、咪咕歌词（端点需 App 签名）、
  下载、macOS/tvOS、Siri、AppleMusicCatalog Worker 后端（§3 硬性规则）、音频电平
  可视化、唱臂（转盘已画，唱臂纯装饰未画）。实施记录见 §9、BUILD_LOG.md 1.0.8 节、
  VERIFICATION.md §16。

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

实施完成（2026-12-07，本地，未推送）。版本 1.0.5：改名 Aloha（导航栏 Aloha）、设置页、6 通道音源（原生 Swift）、QQ + 网易云搜索、通道播放。YouTube 歌单功能原样保留为第一等来源。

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
- `manifest.json`、`GnoixPlugin-Info.plist` — 名称“Aloha”、版本 1.0.5、详情重写（YouTube/Spotify + QQ/网易云搜索）。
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

## 8. 1.0.7 实施记录（Phase 3：剩余目录 + 收藏/发现 + 喜好 + Apple 元数据）

实施完成（2026-12-07，本地，未推送）。版本 1.0.7：酷我/咪咕目录 + 专辑/歌单集合页 + 发现架子 + 艺人页 + 喜欢收藏 + Apple Music 元数据。YouTube 歌单、Spotify 匹配、六通道、QQ/网易搜索、LX 引擎原样保留。

### 许可证与复用
- 本插件 AGPL-3.0，映匣 GPL-3.0：复用按“能抄就抄、改着用”，来源注明（VERIFICATION.md §15 与相关代码注释）。本轮改写复用：映匣 `MusicMiguKuwo.swift`（咪咕 MD5 签名搜索、酷我搜索）、`MusicCollectionCatalogs.swift`（QQ 集合）、`MusicNeteaseCollections.swift`（网易集合）、`MusicCollections.swift`（集合模型/排名/专辑查找）、`MusicBrowse.swift`（发现架子/栏目合并）、`MusicSearchModel.swift`（艺人页 = 歌曲搜索按艺人过滤）。逐段按本插件的 `MusicCatalogSource` / `MusicCollectionSource` / `MusicBrowseSource` 协议与 `PlaylistTrack` 模型改写，不是整段粘贴——映匣代码绑着自己的 App 壳与导航。
- Apple Music 元数据走公开 iTunes Search API（匿名、无密钥），不是映匣的 Cloudflare Worker / MusicKit——那个后端搬不了，路线图 §3 的硬性规则仍然有效；元数据只做元数据，绝不接播放。

### 新增文件（核心，Sources/YTPlaylistCore/）
- `MD5.swift` — 纯 Swift MD5（RFC 1321；Linux 上没有 CryptoKit，咪咕签名要用）。
- `MusicMiguKuwo.swift` — `MiguMusicCatalog`（`jadeite.migu.cn` 搜索，sign = MD5(查询 + 公开 Android 签名常量 + deviceID + 毫秒时间戳)；歌曲 ID 为 `contentId_copyrightId`）+ `KuwoMusicCatalog`（`search.kuwo.cn/r.s`；去 `MUSIC_` 前缀、`&` 拼接艺人拆开、封面 `web_albumpic_short` 拼出）。
- `MusicCollections.swift` — `MusicCollection`（专辑/歌单，id 为 `平台:种类:集合ID`）、`MusicCollectionSource` 协议、trackLimit 500、简化 `rank`、同名专辑去重、`MusicArtist`（platform nil = Apple Music 元数据）、`MusicAlbumLookup`（known/find/best；QQ + 网易）。
- `MusicBrowse.swift` — `MusicBrowseSection`、`MusicBrowseSource` 协议、`MusicBrowse.merge`（同 id 栏目跨目录交错合并、去重）、栏目 id charts/playlists/albums/moreCharts、shelfSize 30。
- `MusicCollectionCatalogs.swift` — QQ 集合 + 发现 + 排行榜（集合搜索 search_type 2/3；专辑曲目 `musichallAlbum.AlbumSongList`；歌单曲目 `srfDissInfo.aiDissInfo`；排行榜 `musicToplist`，id 带 `toplist:` 前缀；歌单封面；新专辑）。
- `NeteaseCollections.swift` — 网易集合 + 发现 + `searchArtists`（cloudsearch type 100）；专辑曲目 `/api/v1/album/<id>`；歌单曲目 `/api/v6/playlist/detail`（`n=1000`）+ trackIds 每 200 批回填 song/detail；发现 `/api/toplist`、`/api/personalized/playlist`、`/api/album/new`。有意偏离：映匣的集合搜索走 `/api/search/get/web`，该端点对数据中心 IP 回 AES 加密 `{"result": "<hex>"}`（标准 weapi 密钥解不开，2026-12-07 实测），本插件改走 `/api/cloudsearch/pc`（type 10/1000），解析形状相同、已实测明文。
- `AppleMusicCatalog.swift` — 元数据目录（不是 `MusicCatalogSource`，没有任何播放路径）：`AppleMusicMetadata`（歌曲/专辑/艺人、iTunes ID、标题/艺人/专辑、600px 封面、发行年月/流派、曲目数/号、时长、ISRC）；`searchSongs`/`searchAlbums`/`searchArtists`、`albumTracks`/`artistAlbums`（lookup）；店面回退 TW → US（CN 店面搜中文歌常回 0 条）；封面 100px 升 600px。
- `FavoritesStore.swift` — `Favorites`（歌曲 + 集合，新在前）+ `FavoritesStore` actor，`favorites.json` 与 `PlaylistStore` 同模式（原子写、ISO-8601、损坏读作空）；歌曲身份 = 平台 + 歌曲 ID。

### 新增文件（插件，Sources/YTPlaylistPlugin/）
- `MusicBrowseView.swift` — “发现”页：QQ + 网易架子并行取、单目录失败只丢自己的架子、6 小时会话缓存、手动刷新；横向卡片行（与首页收藏架同款）；点卡片进集合页。`CollectionCard`（封面/标题/副标题/种类·曲目数·年份）供发现页与喜欢页共用。
- `MusicCollectionView.swift` — 集合页：封面头（标题/副标题/平台/年份/流派/曲目数）、全部播放、保存进收藏架、喜欢/取消喜欢；曲目行点播 + 长按菜单（喜欢/查看艺人/查看专辑）；专辑无年份时用 Apple 元数据补年份与流派（尽力而为，失败不显示）。
- `MusicArtistView.swift` — 艺人页：头像/专辑数/歌曲数头、四平台歌曲搜索按艺人过滤（映匣的做法：艺人搜索就是歌曲搜索按艺人过滤）、QQ + 网易专辑搜索按艺人过滤、网易艺人记录（照片/计数）、Apple 专辑。入口：曲目行长按“查看艺人”、集合页专辑副标题、搜索页艺人行。
- `AppleMusicAlbumView.swift` — Apple 专辑页（仅元数据）：封面头 + 曲目号/标题/时长列表，无播放入口，页内注明“仅显示曲目信息，不能播放”。
- `FavoritesView.swift` — 喜欢页：喜欢的歌曲列表（点播、左滑取消喜欢、长按菜单）+ 喜欢的专辑/歌单横架；空态提示。
- `MusicSearchView.swift`（改动）— 搜索并行四平台（QQ/网易/咪咕/酷我），合并顺序固定 QQ → 网易 → 咪咕 → 酷我（不再随任务完成顺序变）；新增专辑/歌单区（QQ + 网易，排名后取前 10）、艺人区（网易 + Apple，去重取前 10）、Apple Music 元数据区（歌曲点开专辑页、专辑进 Apple 专辑页，页脚注明仅元数据）；歌曲行长按菜单（喜欢/查看艺人/查看专辑）。

### 改动文件
- `Models.swift` — `PlaylistTrack` 加 `album: String? = nil`、`albumIDs: [MusicPlatform: String]? = nil`（带默认值，旧存档仍能解码）。
- `MusicCatalogs.swift` — QQ `search` 改用共用 `call(module:method:param:)` 网关助手（请求形状不变）；QQ/网易 `track()` 补 `album`/`albumIDs`（QQ 歌单条目顶层 `albummid`/`albumname` 也要接——解析时发现的）。
- `YTPlaylistHomeView.swift` — `YTPlaylistViewModel` 持 `FavoritesStore`（与 `PlaylistStore` 同目录）+ `@Published favorites`、`toggleLike(track:/collection:)`、`isLikedSync`（行菜单同步判断）、`openAlbum(for:)`（“查看专辑”）、`playFavorites(from:)`；首页加发现/喜欢入口；`albumDestination` / `artistDestination` 导航目的地挂在根列表上（任何已推页面都能设）；曲目行长按菜单（喜欢/查看艺人/查看专辑）。
- `PlayerViewModel.swift` — 接 `favoritesStore`（可选参数）、`isCurrentTrackLiked`、`toggleLikeCurrentTrack()`、`refreshLikedState()`、`onFavoritesChanged` 回调（Now Playing 里点的喜欢回写首页的已发布列表）。
- `NowPlayingView.swift` — 更多菜单加喜欢/取消喜欢当前曲目。
- `manifest.json`、`GnoixPlugin-Info.plist`、`YTPlaylistModule.swift` — 版本 1.0.7、详情加新功能说明。
- `Resources/zh-Hans.lproj/Localizable.strings`、`Resources/en.lproj/Localizable.strings` — 新增 `browse.*`、`collection.*`、`artist.*`、`favorites.*`、`search.collectionsHeader`、`search.artistsHeader`、`search.appleHeader`、`search.appleMusic`、`apple.metadataOnlyNote`（中英双语，140 键齐全无重复）。
- `scripts/gen-xcodeproj.py` — CORE_FILES +8、PLUGIN_FILES +5，已重生成 `project.pbxproj`（47 个文件）。
- `docs/YINGXIA-FULL-PORT-PLAN.md` 本节 + §2 Phase 3 描述按实做更新；`VERIFICATION.md` §15；`BUILD_LOG.md` 1.0.7 节；`README.md` 状态与新功能。

### 测试（Tests/YTPlaylistCoreTests/）
- 新增：`MiguKuwoParsingTests`（MD5 四向量、固定时间戳签名 `09e49f08…`、咪咕 ID 拆分、咪咕/酷我解析夹具）、`CollectionParsingTests`（QQ/网易专辑与歌单集合、专辑/歌单曲目、排行榜 id/解析、`MusicCollections.rank`、`MusicAlbumLookup.known/best`）、`MusicBrowseParsingTests`（QQ/网易发现解析、空答案、合并交错 + 去重）、`AppleMusicParsingTests`（iTunes 歌曲搜索、专辑 lookup 含 skipFirst、艺人搜索、封面升 600px、坏 JSON 抛错）、`FavoritesStoreTests`（喜欢/取消/切换、平台隔离身份、集合喜欢、跨实例持久化、损坏文件读作空）。
- `LiveVerificationTests` 加 6 个门控 live 测试（`YTPLAYLIST_LIVE_SEARCH=1`）：Kuwo、Migu、网易集合、网易艺人、QQ 集合、Apple Music。
- 结果：**200 测 0 失败，10 个 live 跳过**（无环境变量）。`swift build` 干净；`python3 scripts/check-project.py` 275 PASS 0 FAIL；`swiftc -parse` 9 个新增/改动插件文件无语法错（只剩 Linux 上无 SwiftUI/UIKit/GnoixPluginKit 的意料内报错）。
- Live 实测（2026-12-07，本机数据中心 IP）：Kuwo 20 首（首首 晴天）、Migu 25 首（首首 晴天）、网易艺人 20（首位 周杰伦）、Apple Music 25 首（首首 晴天 — 周杰倫；艺人专辑 49 张）、QQ 集合 20 张专辑（首张 太阳之子——出乎意料，QQ 集合搜索在本机能通，歌曲搜索仍 2001）、网易集合 20 张专辑（首张 Partners 拍档 13 首）+ 20 个歌单（首个 周杰伦-Jay 『网易云精选』143 首）。网易集合 live 测试前两次跑都报 NSURLError -1001（60 秒超时，分别在 67.4s 与 62.1s 失败），第三次 4.0 秒通过——端点本身没问题（curl 与 Swift 探针同参数同代码路径 4 步全程 3 秒内），是数据中心 IP 的间歇性限流/抖动，不是代码缺陷；测试里不重试（真机 residential IP 不受影响）。

### 未验证项（需 CI xcodebuild + Jack 真机）
- 插件目标编译（Linux 无 Xcode/SwiftUI/MediaPlayer/UIKit/GnoixPluginKit）；新视图（发现/集合/艺人/喜欢/Apple 专辑）只在 iOS 工具链下解析。
- 发现/集合/艺人/喜欢页的布局与六形态、长按菜单、“查看专辑/艺人”导航（目的地挂在根列表上，从已推页面触发的跳转）、Now Playing 喜欢按钮与首页列表的同步、收藏持久化跨 Gnoix 重启。
- QQ 搜索在真机 residential IP 上是否正常（本机仍 2001；QQ 集合搜索却能通，两者行为不一致，以真机为准）；酷我/咪咕搜索在真机上；Apple 元数据店面回退（TW → US）在真机上。
- 本轮没做的 `MusicMatching` 全量、跨平台补位、探头、解析器并行波次、预取、健康持久化、搜索过滤器、历史/续播点，已由 Phase 4（1.0.8，§9）做完。

## 9. 1.0.8 实施记录（Phase 4：歌词 + 扩展 + 多皮肤 + 源健康 + 剩余收尾）

实施完成（2026-12-07，本地，未推送）。版本 1.0.8：歌词、音乐扩展（.ext）、studio/turntable 皮肤、源健康/探头、搜索过滤器，以及 §2/§8 的 Phase 3 剩余项收尾（MusicMatching 全量、跨平台补位、解析器并行波次、预取、历史/续播点）。全量移植至此全部阶段完成。YouTube 歌单、Spotify 匹配、六通道、QQ/网易/酷我/咪咕搜索、LX 引擎、发现/收藏/喜好、Apple 元数据原样保留。

### 许可证与复用
- 本插件 AGPL-3.0，映匣 GPL-3.0：复用按“能抄就抄、改着用”，来源注明（VERIFICATION.md §16 与相关代码注释）。本轮改写复用：映匣 `MusicLyricsChoice` / `MusicNowPlayingPanels`（歌词面板 + 镜像编辑器）、映匣扩展机制（.ext 导入/管理 + `ext` prelude）、映匣 `MusicNowPlaying` 的 studio / turntable 皮肤、映匣 `MusicSourceHealth`（探头 + 冷却 + 持久化）、映匣 `MusicMatching`（normalize/版本标签/sameRecording/合并/排名/directHit）、映匣 `MusicVideoViews` 的“播放 MV”。逐段按本插件的协议与模型改写，不是整段粘贴——映匣代码绑着自己的 App 壳与导航。

### 新增文件（核心，Sources/YTPlaylistCore/）
- `MusicMatching.swift` — normalize（全角转半角、去版本标签/括号、只留字母数字）、版本标签提取（Live/Remix/伴奏/原唱/翻唱/DJ/Instrumental/Acoustic/Cover/完整版/高清/无损/KTV/女声版/男声版等；强标签集 `MusicVersionTag.strong`：强标签即使对方无标签也否决同录音，弱标签 原唱/完整版/高清/无损 只做描述）、`sameRecording`（核心标题 + 归一化艺人 + 强标签一致 + 时长差 ≤3 秒）、`rank`（directHit 优先，再标签一致性，再平台顺序 QQ→网易→咪咕→酷我→ext→Spotify→YouTube）、`merge`（同录音合并、catalogIDs 并集）、`union`。拼音未实现（需拼音表；CJK 按字符匹配已够用）。
- `MusicLyrics.swift` — `LyricLine`/`LyricWord`/`Lyrics`（`lineIndex(at:)`）、LRC 解析（含 `[offset:]`、多时间标签、增强 LRC 词级时间）、在线歌词源（QQ、网易、酷我）、`LyricsLoader`（镜像优先，再按平台顺序试各 ID）、`LyricsMirrorStore`（`lyrics-mirror.json`）。咪咕歌词未实现（端点需 App 签名）；TTML 未实现（无端点回 TTML）。
- `MusicProber.swift` — Range 读头 sniff（MP3 ID3/帧同步、FLAC `fLaC`、MP4 `ftyp`、Ogg `OggS`、WAV RIFF/WAVE），只在正证据是垃圾时否决（4xx/5xx 或 200/206 且字节足够但非音频容器），网络失败/超时/字节不足一律放行；`.m3u8` 跳过。
- `MusicSourceHealth.swift` — `SourceHealthRecord`（冷却 60 秒起翻倍、上限 30 分钟）、`SourceHealthStore` actor（`source-health.json` 持久化，损坏读空）、`SourceHealthProbe`（探头查询“周杰伦”；`probeCatalog` 搜到即 ok；`probeChannel` 用直播搜索拿到的真实歌曲 ID 解析，绝不用写死 ID）。
- `MusicExtensions.swift` — `MusicExtension` 模型、`ExtHeader` 解析（`// @name/@version/@description/@author`，200 字符上限）、`ExtLibrary` actor（`extensions.json` + `Extensions/<id>.ext`，9MB 上限，与 LXSourceLibrary 同模式）。
- `PlaybackHistory.swift` — `PlaybackHistoryStore` actor（`playback-history.json`，上限 50 条、最新在前），`resumePosition(for:)`（>10 秒且距结尾 >10 秒才可续播）。

### 新增文件（插件，Sources/YTPlaylistPlugin/）
- `ExtHostAPI.swift` — `ext` prelude（`ext.register` / `ext.http.get/post` 经 `__hostHttpSync` / `_platforms` / `_search` / `_getUrl`，console 静默；同步契约——扩展的 search/getUrl 必须直接返回值，不能返回 Promise）。
- `ExtRuntime.swift` — 每扩展一个 JSContext + 串行队列 + `__hostHttpSync` 桥（URLSession 同步等 10 秒，WeakSessionBox 包 weak 引用——#72 教训：@Sendable 闭包不许直接捕获非 Sendable 的 session/class）、3 会话 LRU、load 10 秒 / 调用 7.5 秒超时、`search`/`getUrl`（答案 ≤2048 字符且须是可用 URL）、`parsePlatforms`、`track(from:)`。
- `ExtProvider.swift` — `ExtCatalog`（平台 `.ext`）、`ExtStreamProvider`（id `ext:<id>`，上游标签 `ext:<名>`）、`ExtExample.itunesPreview`（内嵌示例扩展：公开 iTunes Search API 搜歌 + 30 秒预览 URL，可一键导入）。
- `ExtLibraryStore.swift` — ObservableObject（URL/粘贴/文件/示例导入、开关/置顶/删除/从 origin 更新、导入先加载验证失败回滚、`providersAndRoutes()` 与 `catalogs()`，未加载的扩展跳过）。
- `ExtSourcesView.swift` — 设置页扩展区（列表 + URL 添加 + 粘贴 sheet + 文件导入 + 一键示例 + 长按菜单）。
- `LyricsView.swift` — `LyricsStore`（按曲目加载、镜像优先、`lineIndex(at:)`、编辑器文本、`saveMirror`/`removeMirror`）、`LyricsPanelView`（滚动行、当前行高亮、词级高亮、点行 seek、自动滚动、来源脚注、编辑入口）、`LyricsEditorView`（TextEditor + 保存 + 恢复在线歌词）。
- `SourceHealthView.swift` — 设置页健康区（每平台/通道/扩展状态行 + 全部检测；编排 catalog 探头 + 通道探头；HYW 无密钥时跳过并标“需密钥”）。

### 改动文件
- `SourceResolver.swift` — 并行首波（前 4 路并行、首个成功即返回并取消其余，之后串行；全败时按序最后一条路由的错误返回——确定性尾错误）、探头校验（`verifier` 闭包，默认不启用时由调用方传 `MusicProber.verify`）、跨平台补位（全败后按 catalog 搜“标题 艺人”、`sameRecording` 匹配后试其 ID；取消立即抛 `.cancelled` 不落入串行波）、健康记录（只记算数的失败；探头否决记 `.invalidResponse`）。
- `MusicCatalogs.swift` — `SourcedSearch.merge` 改走 `MusicMatching.merge`（保留 `normalize` 供旧调用方）。
- `MusicPlatform.swift` — `PlayerStyle` 加 `.studio`、`.turntable`；`PluginSettings.swift` 加 `lyricsEnabled`（默认 true）、`resumePlayback`（默认 true），宽容解码已补；`Models.swift` 的 `PlaylistSource` 加 `.ext`。
- `CloudMusicSubscription.swift` — `makeResolver` 加 `catalogs` 与 `verifier` 参数（传四平台 catalog + `MusicProber.verify`）与 `health` 参数，供补位与探头用。
- `PlayerViewModel.swift` — 下一首预取（解析下一首并缓存，队列变化时失效）、历史记录（开始播记、切歌/暂停/停止时存位置；`resumePlayback` 开时从保存位置续播）、扩展 provider 进 resolver（指纹含 ext id/路由）、健康记录（解析器内记，见上）、音源曲目 MV（Now Playing 菜单“播放 MV”：InnerTube 搜“标题 艺人 MV”后用现有 `openVideoPlayer` 流程播 HLS 主清单，关闭换回原音频项）。
- `NowPlayingView.swift` — studio 皮肤（控制台布局：大封面 + 传输 + 可点队列）、turntable 皮肤（黑胶转盘随播放旋转 + 唱臂未画）、歌词面板切换（封面/歌词）、MV 菜单项；`playerStyleLabel` 与 `sourceCredit` 等 switch 覆盖新 case（`.ext`、`.studio`、`.turntable`）。
- `MusicSearchView.swift` — 搜索过滤器（平台多选 chips + 版本过滤 + 播放音质段选，绑 settings 音质；搜索只查选中平台；合并调用 `SourcedSearch.merge(..., query:)` 做 directHit 排名；扩展 catalog 搜进同一列表；失败目录记入健康）。
- `SettingsView.swift` — 歌词区（`lyricsEnabled` 开关）、断点续播开关、扩展区（`ExtSourcesSection`）、健康区（`SourceHealthSection`）、播放器样式 picker 现 4 项。
- `YTPlaylistHomeView.swift` — 首页“最近播放”区（`PlaybackHistoryStore` + `@Published recentHistory`，点播走临时歌单）、view model 与 root view 的接线（ext store、health store、history store、lyrics store 传进 player 与设置页）。
- `YTPlaylistModule.swift` — 版本 1.0.8、共享 ext/health/history/lyrics stores（`sharedStores` 元组扩展，`moduleWillUnload` 清空）。
- `Localization.swift` — `L.platformName(.ext)` 改走 `music.platform.ext` 键。
- `Resources/zh-Hans.lproj/Localizable.strings`、`Resources/en.lproj/Localizable.strings` — 各加 `lyrics.*`、`ext.*`、`health.*`、`history.*`、`search.filter.*`、`settings.playerStyle.studio`、`settings.playerStyle.turntable`、`music.platform.ext`（中英双语，60 键）。
- `scripts/gen-xcodeproj.py` — CORE_FILES 加 6 个、PLUGIN_FILES 加 7 个，重生成 `project.pbxproj`（60 个文件；生成器已是主代理修好的 0x60 号段版：core 后加文件号段从 0x30 改成 0x60 起，plugin 保持 0x40 起，全部 id 唯一性断言与 24 位长度断言）。
- `manifest.json`、`GnoixPlugin-Info.plist`、`YTPlaylistModule.swift` — 版本 1.0.8 三处同步；manifest 详情加 Phase 4 说明。

### 测试（Tests/YTPlaylistCoreTests/）
- 新增 6 文件：`MusicMatchingTests`（normalize/版本标签/sameRecording/合并并集/排名/directHit）、`LyricsParsingTests`（LRC 解析：基础/offset/多标签/增强词级/空行；镜像存储往返）、`ExtLibraryTests`（头部解析/导入/开关/删除/损坏元数据）、`HealthTests`（冷却数学/成功失败记录/持久化往返/探头 sniff 纯函数）、`HistoryTests`（记录/续播/排序/上限）、`ProberTests`（sniff 各容器 + HTML/JSON 否决）；`SourceResolverTests` 追加 4 测（并行首波用假 provider 加延迟、补位用假 catalog、verifier 否决用 stub 闭包、verifier 放行）。
- 结果：**255 测 0 失败，10 个 live 跳过**（无环境变量）。`swift build` 干净；`python3 scripts/check-project.py` 347 PASS 0 FAIL；`swiftc -parse` 16 个新增/改动插件文件无语法错。
- 旧测试 5 处按新语义更新（见 VERIFICATION.md §16c）：合并去重改时长感知、探头 due 只看冷却、排名标签一致性、宽容解码未知值、并行波先到先赢。

### 未验证项（需 CI xcodebuild + Jack 真机）
- 插件目标编译（Linux 无 Xcode/SwiftUI/MediaPlayer/UIKit/GnoixPluginKit）；新视图（皮肤/歌词面板/扩展区/健康区/搜索过滤器/最近播放）只在 iOS 工具链下解析。
- 扩展真跑（JS 契约同步 search/getUrl、答案 ≤2048 字符）、示例扩展（iTunes 预览）真点、歌词真显（逐行滚动/词级高亮/点行 seek/自动滚动）、MV 真播与关回原音频项、健康探测真网、预取与断点续播、六形态布局。
- 酷我歌词未在真机验证（本机回 301，失败即跳过是设计）；QQ 搜索在真机 residential IP 上是否正常（本机歌曲搜索仍 2001，集合搜索却能通，以真机为准）。
- 明确未做的项：拼音、TTML、咪咕歌词、下载、macOS/tvOS、Siri、AppleMusicCatalog Worker 后端、音频电平可视化、唱臂。

## 10. 1.0.9 实施记录（映匣界面重做 + TTML + 下载，2026-12-07，本地未推送）

起因：1.0.8 交付后 Jack 真机反馈两点——①设置页没有；②界面完全不是映匣的。并附映匣本体截图（首页、迷你条、正在播放、设置页）为目标。调查代理按截图 + jo32/tvbox-silicon 源码逐项拆解，写成 `docs/YINGXIA-UI-SPEC.md`（截图为准、源码为证）。本轮按该规格重做。

### 10a. 设置页没有的根因（已修）

宿主根本不调用 `makeSettingsView`（Gnoix 全仓库 0 调用点，协议要求 + 默认 nil 而已）；宿主设置页只渲染插件自己向 `ModuleSettingsRegistry.shared.register(...)` 注册的入口。1.0.8 的 `makeSettingsView` 是死代码。修复（主代理，`YTPlaylistModule.swift`）：`makeRootView` 首行调 `registerSettingsEntry()`（一次性守卫，register 无去重），入口标题 "Aloha"。限制：模块懒加载，入口行只在用户第一次打开过 Aloha Tab 之后才出现（Release 包不跑启动自检）。`makeSettingsView` 保留作备用。

### 10b. 界面重做（按 YINGXIA-UI-SPEC.md）

- 首页（`YTPlaylistHomeView.swift` 重写）：`ScrollView + LazyVStack`、导航栏 `.searchable`（prompt“歌曲、歌手、专辑或歌单”）、工具栏调色板（样式菜单）+ 滑块（音乐设置 sheet）；区块按 `MusicHomeSections.sections(...)` 顺序：继续播放卡片（67pt 封面、三行文字、紫色播放钮）→ 喜欢的歌曲/专辑歌单入口 → 我的歌单入口 → 下载入口（仅有已下载时）→ 浏览横架（148pt 封面卡片，排行榜→推荐歌单→新碟上架）→ 最近播放（20 条 + 清空 + 查看全部 + 单条删除）→ 空态页。YouTube 粘贴入口改为顶部“导入外部歌单”行，点开 sheet 再贴链接，不再占大输入框；最近搜索 chips（`RecentSearches.swift`，UserDefaults `aloha.recentSearches`，上限 20）。
- 迷你条（根视图 `safeAreaInset` 顶出，iOS 26 的 `tabViewBottomAccessory` 不可用）：56pt 胶囊（iOS 16 用 ultraThinMaterial 兜底）、34pt 封面、歌名/歌手两行、播放暂停/下一首/关闭 X 三钮、左右滑动切歌（>60pt 横向为主，到头/到尾 1/4 跟手位移）、点按进正在播放、长按菜单只有“停止”。
- 正在播放标准页（`NowPlayingView.swift` 重做）：`fullScreenCover` 呈现、28pt 边距、chevron 关闭 + 中央抓手、封面撑满暂停缩 0.84（弹簧动画）、`matchedGeometryEffect` 到标题旁 64pt、标题行（爱心 + “…”菜单：喜欢/歌曲信息/添加到歌单/查看歌手/查看专辑/播放 MV/选择歌词…/歌词时间…/简繁转换/在视频播放器中打开/下载/重复选择器/样式选择器/定时关闭/停止）、细进度条（7pt/拖动 12pt，拖动跟随手指、轻点跳转）、26pt 状态行（失败琥珀色/寻找渠道/睡眠徽标 + 重复手绘 Off 图标）、84pt 传输行、40pt 音量条（背后藏 1×1 `MPVolumeView`）、50pt 底栏三等分（歌词/AirPlay/待播清单）、封面模糊 + 呼吸 + 平均色渐变（上黑混 0.2 → 下黑混 0.62）、强制深色；歌词/待播面板取代封面位置；横屏双列。
- 皮肤（`MusicPlayerSkins.swift` 新建）：玻璃（全屏模糊封面 + 厚玻璃板宽 ≤560、高 420–620、圆角 34 贴底，上半透明玻璃 + 下半近黑面板，大号红色时间 40pt；涟漪简化为轻点弹簧动画）、录音室（浅色 #ECECF0/#121212/#EE3333，390×812 设计稿等比缩放，296pt 转盘拖动快进、58pt 大时间、178pt 波形 + 歌词、传输胶囊、随机/重复小卡片）、黑胶（2D 近似：转盘 + 唱片套架子 + 玻璃面板三态，见 §17 差距）。Pro 试用按映匣做成本地计数（`MusicSkinAccess`：玻璃/录音室各 3 次，`music.playerSkin.freeTriesUsed.<skin>` 存 `PluginSettings.skinFreeTriesUsed`，用完回落标准 + 拒绝提示条 3.5 秒，设置页脚注显示剩余次数；计数持久化在 `PluginSettingsStore` 的 `aloha.*` 键）。
- 设置页（`SettingsView.swift` 重做）：`NavigationStack`、标题“音乐设置”、右上“完成”；顺序：音质（无损优先/仅无损/高 320/标准 128 + 映匣脚注全文）→ 播放器样式（四款 + 玻璃 tint 滑块 0–100% + Pro 脚注）→ 播放渠道（6 通道开关，需密钥的跟 TextField，订阅 notes 脚注，底部“刷新订阅”行）→ TTML 歌词（在线 TTML 开关 + AMLL 地址按钮 + AMLL TTML DB 链接 + 镜像编辑器）→ 洛雪音乐自定义源（改名，置顶/更新/删除长按菜单，地址添加 + 从文件添加）→ 音乐扩展。删掉本地多余的“源健康”区与 `SourceHealthView.swift`（健康探测后台记录保留）。
- 音质四档（`AudioQualityPreference`：`losslessFirst`（默认）/`losslessOnly`/`high`/`standard`；`auto` 只剩静态兼容属性；`requiresLossless` 透传；`SourceResolver.select(requiresLossless:)`：有损答案视为该渠道失败继续下一家，全失败报 `.noResource`；`isLossless` 严格判定——未知质量在仅无损下不许播）。
- TTML 歌词（`MusicLyrics.swift`：`LyricParser.parseTTML` 手写扫描器 + `TTMLLyricsSource` + `LyricsLoader(ttml:)`）：官方服务 `https://api.amll.dev/v1/lyrics`（ID 查询 `/get?ncmMusicId=`/`?qqMusicId=`，标题搜索 `/search?musicName=` 仅官方），镜像模板 `%s` = 歌曲 ID（单 URL 组件编码）、`%p` = `ncm-lyrics`/`qq-lyrics`，校验规则照搬映匣（空 = 官方；非空须含 `%s`、≤2048 字节、HTTPS、无 user/password/fragment）；顺序 QQ 优先当曲目本平台是 QQ，否则网易优先；接受门：每行都有时间且至少一行有逐字时间，否则算无匹配；任何失败静默回落 LRC。两处有意偏离：标题搜索不强制专辑匹配（本插件曲目常无专辑）、未复现内存缓存与 QQ MID→数字 ID 解析。
- 搜索页（`MusicSearchView.swift` 重写）：种类 chips（歌曲/歌手/专辑/歌单）+ 年代/流派/语言筛选菜单（本地过滤，× 清除全部）+ 提交时强匹配（标题 + 歌手）直接播放 + 最近搜索 + 平台失败提示条；歌曲行按 §5（48pt 封面、版本标签、当前播放紫色 + 波形、等宽时长；长按菜单：喜欢/下一首播放/添加到待播清单/添加到歌单/查看歌手/查看专辑/播放 MV/下载）。1.0.8 的版本/音质段选已拿掉（音质归设置页管）。
- 专辑/歌单/艺人页：150pt 大封面头 + 紫色种类小字 + 标题 `.title2.bold`（≤2 行）+ 详情行 + 播放/随机播放/下载/喜欢一排按钮 + 带序号曲目行 + Apple 简介区；艺人页 Apple 摘要（照片 + 专辑/歌曲数 + 热门歌曲，无 bio 字段，不编造简介）。
- 下载（基础版）：`DownloadsStore.swift`（`Downloads/` 目录 + `downloads.json` 索引，孤儿文件列出，缺失文件清索引）、`MusicDownloadsView.swift`（列表/左滑删除/导出/点按播放本地文件 `playLocalFile`）；`PlayerViewModel.download(track:)` 只下直链（YouTube/Spotify 优先 progressive 音频，音源取解析直链 + 渠道请求头），只有 HLS 时不下载（置 `download.hlsUnsupported`）；睡眠定时 `setSleepTimer`（到时 `stop()`）；队列插入 `playNext`/`enqueue`（供搜索菜单用）。
- 命名：全用 Aloha，中文也不用阿罗哈（Jack 2026-12-07 09:20 定）。manifest name、descriptor title、设置入口标题、plist 均为 "Aloha"。docs/README 里的“阿罗哈音乐”说法统一成 Aloha（BUILD_LOG 历史条目不动；UI-SPEC 第 7 行是定名规则本身的说明，保留原文）。

### 10c. 新增/改动文件

- 新增核心（3）：`DownloadsStore.swift`、`MusicSkinAccess.swift`、`MusicHomeSections.swift`。
- 新增插件（3）：`RecentSearches.swift`、`MusicDownloadsView.swift`、`MusicPlayerSkins.swift`。
- 删除插件（1）：`SourceHealthView.swift`。
- 改动核心：`MusicPlatform.swift`（四档音质）、`PluginSettings.swift`（默认无损优先 + `glassTint`/`onlineTTMLLyrics`/`ttmlMirrorURL`/`skinFreeTriesUsed` + `requiresLossless` 透传）、`MusicLyrics.swift`（TTML 解析 + 获取 + loader 接入）、`SourceResolver.swift`（`select` 加 `requiresLossless` + `isLossless`）。
- 改动插件：`YTPlaylistHomeView.swift`（首页重写 + 迷你条 + 下载库接线 + “更多”菜单回调接线）、`MusicBrowseView.swift`（148pt 横架）、`MusicSearchView.swift`（种类 chips + 筛选 + 直接命中 + 播放下一首/待播菜单）、`MusicCollectionView.swift`/`MusicArtistView.swift`/`AppleMusicAlbumView.swift`/`FavoritesView.swift`（§5 对齐）、`NowPlayingView.swift`（标准页重做）、`LyricsView.swift`（TTML 走模型层 loader，删掉镜像-only 的 `loadTTML`）、`SettingsView.swift`（§4 重做）、`LXSourcesView.swift`（改名 + 长按菜单）、`ExtSourcesView.swift`（脚注 + 垃圾桶）、`PlayerViewModel.swift`（试用计数/下载/本地播放/睡眠定时/队列插入/`select` 传 `requiresLossless`）、`CloudMusicSubscription.swift`（删掉误传进 init 的 `requiresLossless` 参数——`SourceResolver` 没这个 init 参数，它是 `select` 的参数）、`PluginSettingsStore.swift`（新字段持久化：`aloha.glassTint`/`aloha.onlineTTMLLyrics`/`aloha.ttmlMirrorURL`/`aloha.skinFreeTriesUsed`，否则重启丢试用计数）、`YTPlaylistModule.swift`（版本 1.0.9）。
- 字符串：中英各 330 键（195 − 死键 2 + 新增 137；`settings.audioQuality.auto`、`settings.audioQualityNote` 已删，无引用）。
- `scripts/gen-xcodeproj.py` — CORE +3、PLUGIN +3 −1（删 SourceHealthView），重生成 pbxproj（65 文件）。

### 10d. 测试（Tests/YTPlaylistCoreTests/）

- 更新 `QualityMappingTests`（四档映射 + `isLossless` 全 claim 表 + resolver 三测：跳过有损取无损、全有损报 `.noResource`、默认仍接受有损回落）、`SettingsTests`（新默认值、四档、`glassTint` clamp、空镜像归 nil、round-trip 含新字段、旧 `"auto"` 解码）。
- 新增 4 文件：`SkinTrialTests`（试用计数/余量/用完）、`TTMLParsingTests`（17 测：解析/模板/信封/搜索匹配 + `enabled:false` 不触网）、`DownloadsStoreTests`、`HomeSectionsTests`。
- 结果：**304 测 0 失败，10 个 live 跳过**。`swift build` 干净；`python3 scripts/check-project.py` 全过；`swiftc -parse` 17 个插件文件无语法错。

### 10e. 未验证项（需 CI xcodebuild + Jack 真机）

- 插件目标编译（Linux 无 Xcode/SwiftUI/MediaPlayer/UIKit/GnoixPluginKit）；全部新视图与六形态只在 iOS 工具链下解析。
- 映匣界面还原度（首页/迷你条/正在播放四皮肤/设置页）只在真机能验；玻璃涟漪、黑胶 3D 的差距见 VERIFICATION.md §17。
- TTML 真网（官方服务 + 镜像）、下载真下（直链/HLS 拒绝）、Pro 试用真计数（重启不丢）、仅无损真生效（有损渠道跳过）、QQ 搜索 residential IP、酷我歌词 301。
- 明确未做的项：拼音、咪咕歌词、macOS/tvOS、Siri、AppleMusicCatalog Worker 后端、音频电平可视化、唱臂、跳过片头片尾/播放速度（仅有声书，插件无此类型）、歌词翻译行（`LyricLine` 无翻译字段）、“选择歌词…”多候选选择器（接的是镜像编辑器）。
