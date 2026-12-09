# Yingxia 音源（Music Sources）移植计划

> 研究对象：Yingxia（https://github.com/jo32/tvbox-silicon ，GPL-3.0）
> 目标：把 Yingxia 的音源能力搬进 YTPlaylistPlugin（AGPL-3.0），让插件除了 YouTube 直播歌单、
> Spotify 匹配播之外，也能搜 QQ / 网易云 / 酷我 / 咪咕的歌，并通过用户导入的 LX Music
> 源脚本（.js）解析出音频地址直接播放。
>
> **许可证与复用规则（2026-12-07 更新）：Yingxia 是 GPL-3.0，本插件是 AGPL-3.0。**
> GPL 代码可以复用进插件，合起来按 AGPL-3.0 走，来源必须注明（见 VERIFICATION.md
> 与相关代码注释）。做法是“能抄就抄、改着用”：映匣的 `lx.js` / `prelude.js` 等
> 脚本与 Swift 实现可以直接拿来，按 Gnoix 插件模块与本插件现有协议改写适配，不必
> 从零重写；但整段粘贴仍然编不过——映匣是完整 App，它的代码绑着自己的 App 壳、
> 模型和导航，复用是逐段拿、逐段改。文档中出现的 Yingxia 文件名是来源标注。
> 本计划的 §3 契约仍是行为级描述，可作改写的对照（另见公开的 LX Music 用户 API
> 文档 lyswhut/lx-music-desktop，§3.3）。
>
> 状态：研究文档，不含代码改动。本地验证记录见 §7。

---

## 1. 结论先行：能搬什么，不能搬什么

### 1.1 两层架构（Yingxia 的核心设计）

```
找歌（Catalog，搜出歌曲 ID）            解析（Provider，ID → 音频地址）
─────────────────────────────            ─────────────────────────────
QQMusicCatalog        ─┐
NeteaseMusicCatalog    │   MusicTrack { ids: [platform: songID] }
MiguMusicCatalog       ├─→ MusicMatching.merge() 合并同一录音 ─→ MusicResolver.select()
KuwoMusicCatalog       │        （标题/歌手/版本/时长比对）        │
MusicExtensionCatalog ─┘                                        │
                                                        ┌─────────┴──────────┐
                                          CloudMusicProvider（订阅脚本）   LXMusicProvider（.js 源）
                                          MusicExtensionProvider（.js）    ↓
                                                        MusicProber（验货：Range 读头 + 解码器）
                                                        ↓
                                              MusicPlaybackSelection → AVPlayer
```

关键洞察：**搜索和播放是两条链路**。搜得到 ≠ 放得了。Catalog 只负责“找到歌”，
Provider 只负责“把 ID 变成能播的地址”，Resolver 在中间按音质偏好、完整度、
健康度挑一条，并用 Prober 验货（防 30 秒试听、防错版、防死链）。

### 1.2 可移植的部分

| 部分 | 说明 |
|---|---|
| LX Music 源引擎（Phase 1） | 社区 .js 脚本 + `lx` 宿主 API。Yingxia 自带 0 个源，用户自己导入；与 MusicPlugin「导入在线音源」是同一格式。完全可移植。 |
| 内置搜索 Catalog（Phase 2/3） | QQ / 网易云 / 酷我 / 咪咕的匿名搜索接口，请求形状见 §3.2。NetEase / Kuwo / Migu 已在本机 VM 上匿名验通（§7）；QQ 见 1.3 的风险。 |
| Resolver / Prober / Health / Matching（Phase 0–2） | 纯逻辑，可按设计重写；大部分可在 Linux 上单测。 |
| 音乐扩展（Phase 4，可选） | Listenify / XPTV 格式 .js（`getSongInfo` 等），见 §3.4。 |
| 搜索/收藏/歌单 UI 模式 | 搜索框 + 合并排名 + 直接命中（directHit）+ 收藏进歌单。 |

### 1.3 不可移植的部分（范围意外，重点）

1. **CloudMusic 订阅频道（`yingxiaMusic`）——不能搬。** Yingxia 的推荐源订阅
   （`CloudSources`）在 `yingxiaMusic` 键下列出若干频道，每个频道由订阅托管的一段
   脚本解析（`play(flag, id)` → `{url, header?, claimed?, upstream?}`）。
   频道列表、顺序、预算、脚本地址全在 Yingxia 自己的订阅里，没有订阅就没有频道。
   我们的插件没有这个订阅，也拿不到这些脚本。**因此 Resolver 的 routes 只有 LX
   一路（+ 后期的扩展一路），没有订阅频道。**
   后果：冷启动时，一首歌只有 LX 源能解析；没装源就放不了——和 LX Music 本体一样，
   属于设计如此，需在 UI 文案里说清楚（Yingxia 的 `noChannels` 错误就是干这个的）。
2. **AppleMusicCatalog ——不能搬。** 它走 Yingxia 自己的 Cloudflare Worker
   （`yingxia-music.getmegaportal.com`），Worker 里持有 Yingxia 的 MusicKit key。
   只用于元数据 enrichment（艺人图、专辑注释、ISRC、源文件识歌），**不参与播放**。
   没有自己的 MusicKit key / Worker 就不要做，排期外。
3. **QQ 搜索匿名调用在本机 VM 上返回 code 2001（见 §7）。** Yingxia 源码注释
   也写明：桌面端方法在测试中对匿名调用者返回 2001，移动端方法当时能返回结果。
   从本机数据中心 IP 看，移动端方法现在也返回 2001、0 首歌。Jack 手机是住宅 IP，
   可能正常，但**必须在真机上验证**；Phase 2 须把 QQ 失败当作“一个源挂了”处理，
   不能让整个搜索失败（Yingxia 的 `failures[platform]` 就是这个语义）。

### 1.4 与现有插件的关系（什么保持不变）

- YouTube 歌单直读直播、Spotify 匹配播、HLS 音频、自动同步、锁屏 Now Playing、
  视频（HLS master 全屏播放）全部保持不变；音源是**新增**的一条播放链路，
  不是替换。
- 我们的 `PlaylistTrack` 今天是“一个 YouTube 视频”；音源曲目是“一个跨平台录音”，
  用 `ids: [平台: 歌曲 ID]` 承载（见 §4.1）。两者共用队列与播放器。
- 不做下载、不做歌词（Yingxia 的歌词子系统 `MusicLyrics` / TTML 很大，排期外）。

---

## 2. Yingxia 音源系统详解（设计出处）

源文件路径均为 Yingxia 仓库内的相对路径，仅作设计引用。

### 2.1 模型（`Sources/TVCore/MusicModels.swift`）

- `MusicPlatform`：`qq / netease / migu / kuwo / ext`。合并顺序固定为 QQ → 网易云
  → Migu → Kuwo（QQ 的条目自带时长与封面，其它平台往上合并）。
- `MusicTrack`：`id = "<platform>:<songID>"`；`title`、`artists: [String]`、
  `album`、`duration: Double?`（秒）、`artwork: URL?`、`tags: Set<MusicVersionTag>`、
  `ids: [MusicPlatform: String]`（同一录音在各平台的 ID）、`qqSongID`（QQ 数字 ID，
  与 MID 并存）、`albumIDs`、`year/genre/language`（仅 QQ 条目带）。
- `MusicVersionTag`：`live / instrumental / remix / cover / rerecorded / acoustic /
  demo / alternate`（从标题括号内或破折号后缀提取；见 §2.6）。
- `ResolvedMusicStream`：`url`、`headers`（常带签名，随解析结果走）、
  `claimedQuality`（只作参考，不采信）、`expiresAt`、`upstream`（如 `lx:<源名>`，
  用于“换源时跳过已失败的上游”）。
- `MusicAudioQuality`：`lossless / high(320k) / standard(128k)`；
  `MusicQualityPreference`：`losslessPreferred / losslessOnly / high / standard`，
  `requested` 映射到要的那档。
- `MusicCandidate`：`platform + songID + provider`，`id = "<provider>|<platform>|<songID>"`。
- `MusicProviderError`：`noMatch / noResource / preview(秒) / differentRecording(秒) /
  rateLimited(until) / upstreamRisk / authRequired / timeout / invalidResponse /
  unsupportedFormat / notLossless / network / cancelled / noChannels`。
  只有 `rateLimited / upstreamRisk / authRequired / timeout / invalidResponse`
  才计入频道健康（`countsAgainstChannel`）。

### 2.2 Catalog（找歌）—— `MusicCatalog.swift`、`MusicMiguKuwo.swift` 等

协议只有一个方法：

```swift
protocol MusicCatalogSource: Sendable {
    var platform: MusicPlatform { get }
    func search(_ query: String, page: Int) async throws -> [MusicTrack] // page 从 1 起
}
```

各平台请求形状（均为匿名，无登录）：

**QQ（`QQMusicCatalog`，`MusicCatalog.swift`）**
- `POST https://u.y.qq.com/cgi-bin/musicu.fcg`，`Referer: https://y.qq.com/`
- Body：`{"comm": {"ct": 11, "cv": "1003006", "uin": "0"}, "req": {"module":
  "music.search.SearchCgiService", "method": "DoSearchForQQMusicMobile", "param":
  {"query": q, "num_per_page": 20, "page_num": p, "search_type": 0,
  "searchid": "<随机 10 位数字>"}}}`（无 searchid 时连续搜索会得 code 2001）。
- 解析：`req.data.body.item_song[]`（或老字段 `song.list`）；单曲字段
  `mid`（播放 ID）、`title`/`name`、`singer[].name`、`album.{mid,name}`、
  `interval`（秒）、`time_public`（取年前 4 位）、`genre`、`language`、`id`
  （数字 songID）。封面：`https://y.gtimg.cn/music/photo_new/T002R300x300M000<albumMid>.jpg`
  （尺寸档位只认 68/90/120/150/180/300/500/800，见 `MusicCovers`）。
- 专辑/歌单搜索与取曲见 `MusicCollectionCatalogs.swift`（同网关换 module：
  专辑 `music.musichallAlbum.AlbumSongList` / `GetAlbumSongList`，
  歌单 `music.srfDissInfo.aiDissInfo` / `uniform_get_Dissinfo`；搜索时
  `search_type` 专辑=2、歌单=3）。

**网易云（`NeteaseMusicCatalog`）**
- 首选自家接口：`GET https://music.163.com/api/cloudsearch/pc?s=<q>&type=1&limit=20&offset=<…>`，
  解析 `result.songs[]`：`id`、`name`、`ar[].name`、`al.{name,picUrl}`、
  `dt`（毫秒→秒）。封面 `picUrl` 的 `http://` 改 `https://` 再加 `?param=300y300`。
- 失败时 fallback 到 GD Studio：`GET https://music-api.gdstudio.xyz/api.php?
  types=search&source=netease&name=<q>&count=20&pages=<p>`，
  再补一次 `GET https://music.163.com/api/song/detail/?ids=[id,…]`（每次 ≤200 个）
  拿时长与封面。GD 预算 50 请求 / 5 分钟（`MusicHealth.budgets`），搜索与解析共用。
- 专辑/歌单见 `MusicNeteaseCollections.swift`：`GET /api/search/get/web?s&type=10|1000`
  （10 专辑 / 1000 歌单）；专辑曲 `GET /api/v1/album/<id>`；歌单
  `GET /api/v6/playlist/detail?id&n=1000`（超长歌单先取 `tracks`，缺的再按
  `trackIds` 分批补 `song/detail`）。

**酷我（`KuwoMusicCatalog`，`MusicMiguKuwo.swift`）**
- `GET https://search.kuwo.cn/r.s?client=kt&all=<q>&pn=<p-1>&rn=20&uid=2574109560
  &ver=kwplayer_ar_8.5.4.2&vipver=1&ft=music&cluster=0&strategy=2012
  &encoding=utf8&rformat=json&vermerge=1&mobi=1`
- 解析 `abslist[]`：`MUSICRID`（去 `MUSIC_` 前缀）、`NAME`、`ARTIST`（`&` 连接多人）、
  `ALBUM`、`DURATION`（秒）、封面 `web_albumpic_short` 拼成
  `https://img4.kuwo.cn/star/albumcover/500<第一个 / 之后的部分>`。

**咪咕（`MiguMusicCatalog`，同文件；出处注为 BakaMusic 插件）**
- `GET https://jadeite.migu.cn/music_search/v3/search/searchAll?isCorrect=0
  &isCopyright=1&searchSwitch={"song":1,…}&pageSize=20&text=<q>&pageNo=<p>&sort=0&sid=USS`
- 签名：`sign = MD5(query + signing + deviceID + timestamp毫秒)`，
  `signing = "6cdc72a439cef99a3418d2a78aa28c73yyapp2d16148780a1dcc7408e06336b98cfd50"`，
  `deviceID = "963B7AA0D21511ED807EE5846EC87D20"`（写死在源码里的 Android 设备常量）。
  请求头：`uiVersion: A_music_3.6.1`、`deviceId`、`timestamp`、`sign`、`channel: 0146921`、
  Android UA。
- 解析：`code == "000000"`，`songResultData.resultList[][]`：`contentId`、
  `copyrightId`、`name`/`songName`、`singerList[].name`、`album`、`duration`、
  `img1/img2/img3`。**歌曲 ID 是 `"contentId_copyrightId"` 拼成的**，播放时要拆开
  （LX 源按 copyrightId 查歌，见 §3.3 的 `musicInfo`）。

**搜索编排（`MusicSearchModel.swift`）**
- 输入防抖 350ms；四个 Catalog 并行搜，结果随到随展示；新查询取消旧查询，
  迟到答案不覆盖新结果；结果缓存 10 分钟。
- 合并：`MusicMatching.merge()`（见 §2.6）+ `rank()` 排序；Migu/Kuwo 独有的
  结果去重（`withoutEchoes`：只在 Migu/Kuwo 出现的歌，若标题+歌手已在其它平台
  结果里出现过就只留一条）。
- `directHit`：查询明确指向唯一一首时直接播（见 §2.6 判定规则）。
- 艺人搜索 / 带过滤器搜索时每个 Catalog 再拉第 2 页。

### 2.3 解析链路（`MusicResolution.swift`、`MusicProviders.swift`）

- `MusicStreamProvider` 协议：`resolve(songID, platform, quality) -> ResolvedMusicStream`，
  以及带 `track` 的重载（LX 源需要歌名/歌手）。多源频道另有
  `MusicStreamAlternatives.resolve(..., skipping: Set<String>)`（跳过已失败的上游）。
- `MusicRoutes`：`order: [Route(platform, provider)]` + `primaries`（前 N 个并行跑，
  其余串行）。Yingxia 的 `current` = 订阅 routes + LX 四条
  （`qq/netease/kuwo/migu → lx`）。**我们没有订阅，routes = 仅 LX 四条，
  primaries = 0（即全部串行按序尝试；LX 单源内已是逐个问）。**
- `MusicResolver.select(track, preference, excluding, cache)`（预算 15 秒）：
  1. 按 routes 生成 `candidates`（只取 `track.ids` 里有的平台，且 provider 覆盖该平台）。
  2. 每轮取最多 `parallel = 2` 个“首选”候选并行 resolve + probe；非首选/冷却中的
     串行。冷却中的频道排最后，只在无其它可选时才问。
  3. **先拿到“想要的 kind 且完整”的流立刻获胜**（lossless 偏好下要无损完整；
     否则要非无损完整）。否则等预算耗尽或候选问完，按
     `better()` 排序：完整优先 → 是否符合偏好 kind → 位深/采样率/码率 → 先到者。
  4. 每个候选 resolve 后立刻 `probe`（见 §2.4）；`preview`（明显短于原长）直接
     丢弃并继续问下一个；时长明显长于原长 → `differentRecording` 丢弃。
  5. **Companion 查找**：若本平台的频道全部失败，2.5 秒后（`lookupDelay`）在
     其它 Catalog 里按“标题 + 第一位歌手”搜同一录音（`MusicCompanionFinder`，
     用 `sameRecording` 判定），找到就把新 ID 并入、继续用新平台的频道解析。
     用于“QQ 搜到的歌只有 LX 的网易源能播”这类跨平台补位。
  6. 选中的流进 `MusicStreamCache`（按 `candidate.id + "|" + quality` 缓存，
     已知过期时间提前 30 秒失效）；下一首提前 25 秒（`MusicPreparedSelection.lead`）
     预解析，实现无缝切歌。
  7. 播放中失败 → `MusicRecovery`：同一频道重解析一次（地址可能过期），再换
     未试过的候选，最多 2 次解析，否则停下并给 Retry。
- `MusicHealth`（`MusicSourceHealth.swift`）：按 `provider|platform|operation`
  记账；只有“频道自身原因”的失败才计数；连续 2 次失败起冷却，60 秒起步、每次
  翻倍、上限 30 分钟；`rateLimited` 按 `Retry-After`、风控 10 分钟。
  预算：`gdstudio` 50 / 5 分钟、`lx` 60 / 5 分钟（同一窗口内搜索与解析共用计数，
  先记账再发请求，防突发超量）。持久化到 JSON 文件。

### 2.4 验货：MusicProber（`MusicResolution.swift` 前半）

- 对解析到的地址发 `Range: bytes=0-262143`（最多 256 KiB，3 秒超时），
  403/404/410 → `noResource`；429 → `rateLimited`（读 `Retry-After`）。
- `sniff`：按文件头识别格式与时长，不采信扩展名/Content-Type/提供方说法：
  ID3v2 跳过标签；`fLaC` → 读 STREAMINFO（采样率/位深/总采样数→时长）；
  RIFF/WAVE、Ogg（Opus/Vorbis/FLAC）、MP4（`ftyp`，编解码器与时长交给解码器）、
  MP3/ADTS（帧头 + Xing/Info 或按码率与总长估算时长）。
- 头信息不足时用平台解码器深查（Yingxia 用 `AVURLAsset`：`isPlayable`、
  `duration`、音频轨道 `formatDescriptions` → codec/采样率/位深）。
- `completeness`：探到的时长 vs 歌曲原长，差值在 `max(3 秒, 2%)` 内算完整，
  明显短算试听（preview），两者任一未知算 unknown（不断言）。
- **FLAC 注意**：AVFoundation 对 FLAC 用字节占比 seek，seek 后时钟会跑偏、
  播完不触发结束（Yingxia `#2346/#2605`）。我们的播放器若播 FLAC 须用精确
  seek（`seek(to:toleranceBefore:.zero, toleranceAfter:.zero)`）或以时长兜底
  结束判断（现有 `PlaybackTimeline` 的 trusted-duration 机制可复用）。

### 2.5 音乐扩展（Listenify / XPTV 格式，Phase 4）

- 脚本即一个普通 JS 文件，函数签名（入参与返回值均为 JSON 文本）：
  `getConfig()`、`getSongs(ext)`、`getPlaylists(ext)`、`getAlbums(ext)`、
  `getArtists(ext)`、`search({text, type, page})`、`getSongInfo(ext)`。
  导入时要求至少有 `getSongInfo`，且有 `getConfig` 或 `search` 之一。
- 宿主 API（`prelude.js`，须重写）：`$fetch`（get/post/put/delete，
  返回 `{data, status, statusCode, headers}`）、`$cache`（get/set/del）、
  `$print`、`$utils`（md5 / toast / openSafari 空实现）、`$lx.request`
  （向已导入的 LX 源要 `musicUrl`，见 §3.3 末尾的桥接）、`$config_str`。
  另有 TVBox prelude 提供的 `req` / `local` / `md5X` / 定时器 / console。
- 歌曲归属平台 `.ext`；ID 编码为 `"<extensionID>\n<ext JSON>"`。
  `getSongInfo` 返回里取第一个地址：`urls[0]` 或 `url`（字符串或
  `{url, headers}`），`headers` 数组取第一组。
- 库管理与 LX 源同构：UserDefaults 存元数据列表，脚本按 id 存 `.js` 文件，
  支持开关 / 删除 / 从 origin 重新拉取。

### 2.6 匹配（`MusicMatching.swift`，纯逻辑，Linux 可测）

- `normalize`：兼容映射 + 小写 + 只留字母数字（全角→半角、大小写折叠）。
- `pinyin`：中文名转拼音（`StringTransform.mandarinToLatin` + 去声调），
  供拉丁字母查询匹配艺人。注意：Linux 上该 transform 可能不可用，代码须以
  “transform 返回 nil 则不用拼音”兜底。
- `tags(in:)`：只从标题的括号内片段与破折号后缀提取版本词
  （live/现场、伴奏、remix、翻唱、重录、acoustic、不插电、demo、“xx版”等），
  避免 “Live Forever” 被误判为现场版。
- `sameRecording(a, b)`：base 标题（去版本片段后 normalize）相同 + 版本 tags
  相同 + 至少一位艺人相同 + 时长在 `max(3s, 2%)` 内（无时长时比专辑名）。
- `merge`：按平台顺序合并各 Catalog 结果；同 ID 去重；同录音合并 `ids`、
  补时长/封面/专辑/年份/流派/语言。
- `rank`：按查询打分——标题+艺人全中最高；未要求的版本扣分；多平台有 ID 加分。
- `directHit`：排名第一且版本符合、标题（+艺人）明确指向、无同名竞争、
  同艺人同名组里时长分组占优，才直接播，否则让用户选。

### 2.7 UI 侧（`App/MusicPlayerViews.swift`）

- `MusicLXSourcesSection`（设置页内一个 Section）：源列表每行
  Toggle（开关）+ 名称 + 详情（版本 · 覆盖平台）+ 删除按钮；长按菜单：
  置顶（Move to Top，从下一首起优先问）、更新（有 @updateUrl 或 origin 时）、删除。
  底部：地址输入框 + 添加按钮 + “Add from File…” + “全部更新” + 状态信息；
  footer 文案注明“Yingxia 自带 0 个源，只加你信任的脚本”。
- 搜索页（`MusicSearchModel`）：防抖、随到随展示、各平台失败单独标
  （一个平台挂了 ≠ 搜索失败）、`directHit` 直接播。
- 播放器内的频道信息：`MusicAttempt` 列表（每个候选的尝试结果与耗时）
  供“换源”/诊断；`MusicPlaybackSelection.untried` 供失败恢复。

---

## 3. LX .js 源格式契约（Phase 1 的核心输入）

> 出处：Yingxia `Sources/TVCore/ScriptAssets/lx/lx.js`（行为描述）+
> LX Music 官方文档（lyswhut/lx-music-desktop “Write custom music source scripts”）。
> 以下契约是**行为级**描述：宿主侧 prelude 可以直接拿 Yingxia 的实现按 JSC 桥
> 改写适配，也可以按此契约重写——1.0.6 的实现是按此契约新写的（见
> `Sources/YTPlaylistPlugin/LXHostAPI.swift`），不是复制。

### 3.1 脚本头部注释（导入时解析）

```js
/**
 * @name       源名称（必填，≤24 字；缺省显示 “LX Music Source”）
 * @description 一句话描述（≤36 字）
 * @version    版本（≤36 字）
 * @author     作者（≤56 字）
 * @homepage   主页（≤1024 字）
 * @updateUrl  新版脚本地址（≤1024 字；1.0.63 起解析，更新时优先于导入 origin）
 */
```

头部必须在文件开头（允许 BOM/空白），LX Music 有长度限制；解析规则见
Yingxia `LXSourceInfo(script:)`（只取第一块 `/* … */` 内 `@key value` 行）。

### 3.2 脚本运行时拿到的 `lx` 对象（API version 2.0.0，`env: 'desktop'`）

| 成员 | 行为 |
|---|---|
| `lx.EVENT_NAMES` | `{request: 'request', inited: 'inited', updateAlert: 'updateAlert'}` |
| `lx.on('request', handler)` | 注册唯一处理器；其它事件名直接 reject |
| `lx.send('inited', {...})` | 上报能力声明（只允许一次）；`updateAlert` 直接忽略 |
| `lx.request(url, options, callback)` | needle 风格 HTTP：`callback(err, resp, body)`；`resp = {statusCode, statusMessage, headers, bytes, raw, body}`（body 是 JSON 时已解析）；`options = {method, timeout, headers, body, form, formData}`；超时上限 8000ms；支持 `Uint8Array` 二进制体 |
| `lx.utils.crypto` | `aesEncrypt(buffer, mode, key, iv)`（ECB/CBC，PKCS7）、`rsaEncrypt(buffer, key)`（raw）、`randomBytes(size)`、`md5(value)` |
| `lx.utils.buffer` | `from(...)`、`bufToString(buf, format)`（Node Buffer 语义） |
| `lx.utils.zlib` | `inflate(buf)`（Promise）、`deflate(data)`（Promise，经 pako） |
| `lx.version` / `lx.env` | `'2.0.0'` / `'desktop'` |
| `lx.currentScriptInfo` | `{...头部信息, rawScript}`（脚本原文；有的源会先对原文算 MD5 再放行） |
| `globalThis.console` | 全部静默（脚本的打印含 key，**不得**进应用日志） |

### 3.3 宿主驱动流程（`__lx.load` / `__lx.musicUrl`）

```
宿主: __lx.load()
  → 以 classic script 方式 eval 脚本原文
  → 等脚本 lx.send('inited', {sources: {...}})
  → 取每个源键（kw/kg/tx/wy/mg）：
      entry.type == 'music' 且 actions 含 'musicUrl'
      → 该键支持的音质 = ['128k','320k','flac','flac24bit'] ∩ entry.qualitys
  → 无 request handler → 报错；返回 {sources: {key: [音质...]}}

宿主: __lx.musicUrl({source, quality, musicInfo})
  → 调 requestHandler({source, action: 'musicUrl', info: {type: quality, musicInfo}})
  → 返回值须是字符串、长度 ≤2048、以 http(s): 开头 → {url}
  → 否则 {error}（错误文本截断 300 字；脚本自己的错误信息可能含其 API 地址/key，
    不向用户展示原文，只记“源未给出地址”类通用信息）
```

`musicInfo`（宿主按平台拼，LX 格式，见 Yingxia `LXSourceKey.musicInfo`）：

| 字段 | 内容 |
|---|---|
| `source` | LX 键：`tx`（QQ）/`wy`（网易）/`kw`（酷我）/`mg`（咪咕）；`kg`（酷狗）无 Catalog，忽略 |
| `songmid` | 平台歌曲 ID；咪咕时填 copyrightId，另给 `copyrightId` 与 `contentId` |
| `strMediaMid` | QQ 时 = songmid |
| `rid` | 酷我时 = songmid |
| `name` / `singer` / `albumName` / `img` | 标题 / 艺人（`、` 连接）/ 专辑 / 封面 URL |
| `interval` | 时长 `"MM:SS"`，无时长为空串 |
| `types` / `_types` / `typeUrl` | 空数组/空对象（占位，源脚本可能读） |

音质选择（`LXSourceKey.quality`，按要的档与源声明的档）：
- 要 lossless：声明里按 `flac → flac24bit → 320k → 128k` 取第一个；无声明时默认 `"320k"`。
- 要 high：`320k → 128k`；要 standard：只取 `128k`（无则跳过该源，不发 lossless）。
- 无声明（`declared` 为空）：lossless/high 默认 `"320k"`，standard 默认 `"128k"`。

### 3.4 宿主侧 `__host` 函数（JSC 桥接时要实现的原生操作）

脚本经 prelude 调用的宿主操作（Yingxia 用 QuickJS 的 `__host`；我们在 JSC 上
用等价的原生桥接实现，操作名可沿用）：

| 操作 | 语义 |
|---|---|
| `httpStart(payload)` → id | 异步发 HTTP（url/method/headers/timeout/body 或 bodyBase64/binary）；返回请求 id |
| `httpPoll(id)` → JSON 文本 或 null | 未完成返回 null；完成返回 `{code, headers, base64, failed?}` |
| `httpCancel(id)` | 取消进行中的请求 |
| `crypto({op, ...})` | `aes`（ECB/CBC 加密）、`rsaRaw`、`random`、`hash(md5)`、`inflate`，base64 进出 |
| `md5(string)` → hex | 字符串 MD5 |
| `module('lx://info')` / `module('lx://script')` | 取头部信息 JSON / 脚本原文 |
| `pako.deflate` | 供 `utils.zlib.deflate`（可用 iOS Compression 框架实现；少数脚本才用） |
| `Buffer` | Node Buffer 语义的最小实现（Uint8Array 底座；`from/toString(base64/utf8/hex/binary)`）——JSC 自身不提供，须在 prelude 里补 |
| 定时器 `setTimeout/clearTimeout/setInterval` | JSC 自身不提供，须在运行时里补（派发到 JS 串行队列） |

运行约束（照 Yingxia 的数）：单次 lookup 8 秒（`musicUrl` 调用上限 7.5 秒）；
`__lx.load` 上限 20 秒；同时最多 3 个源会话（LRU 淘汰）；脚本 ≤9,000,000 字节；
同一脚本同一时刻只跑一次查询（`lookups` 计数 + `speculative` 标记）。

### 3.5 扩展（.ext）格式要点（Phase 4 用，见 §2.5）

宿主 API 为 `prelude.js`（`$fetch/$cache/$print/$utils/$lx/$config_str`），
函数表 `getConfig/getSongs/getPlaylists/getAlbums/getArtists/search/getSongInfo`，
`__music.load(config)` 返回声明的函数名，`__music.call(name, argument)` 返回
`{result: JSON文本, lx?: 待答的 LX 请求}`（`$lx.request` 须经宿主答复后重调）。
脚本 ≤5,000,000 字节；`getSongInfo` 答案取第一个可用地址。

---

## 4. 接入我们插件的映射（seams）

### 4.1 数据模型

| Yingxia | 我们插件 | 改动 |
|---|---|---|
| `MusicTrack.ids: [MusicPlatform: String]` | `PlaylistTrack` | 新增 `catalogIDs: [String: String]?`（键为平台 rawValue，`qq/netease/kuwo/migu`；nil 表示老存档/纯 YouTube 曲目）。`videoId` 字段沿用既有约定：对音源曲目存**主平台歌曲 ID**（与 Spotify 曲目拿 `videoId` 存 Spotify ID 的做法一致）。`PlaylistSource` 增加 `qq/netease/kuwo/migu` 四案（`effectiveSource` 逻辑不变，老存档 nil→`.youtube`）。 |
| `MusicPlatform` | 新增 `Sources/YTPlaylistCore/MusicPlatform.swift` | `qq/netease/kuwo/migu/ext`（ext 留给 Phase 4）；`name` 本地化。 |
| `MusicTrack` 跨平台合并 | 新增 `Sources/YTPlaylistCore/MusicMatching.swift` | 按 §2.6 重写：normalize / pinyin（transform 不可用时降级）/ tags / sameRecording / merge / rank / directHit。纯 Swift，Linux 可测。 |
| `ResolvedMusicStream` | `MediaResolution.ResolvedMedia` 旁新增 `Sources/YTPlaylistCore/SourceResolution.swift` | `url/headers/claimedQuality/expiresAt/upstream`；注意：`headers` 须一路带到 `AVURLAssetHTTPHeaderFieldsKey`（见 §4.2）。 |
| `MusicPreferences.quality` | 新增轻量设置（存在 `PlaylistStore` 同目录的 `settings.json`，或沿用宿主 storage） | 默认 `losslessPreferred`；Phase 1 先固定该偏好，设置 UI 后期再加。 |
| 歌单 | `SavedPlaylist` 不变 | 音源搜索结果可直接播（临时队列），也可“收藏”成新 `SavedPlaylist`（tracks 带 `catalogIDs`，`source` 为主平台）；收藏的音源歌单不走 YouTube/Spotify 的 auto-sync（上游是 Catalog 搜索结果，无固定列表可同步——Phase 3 集合页再议）。 |

### 4.2 播放链路（`PlayerViewModel.playCurrent()`，现约 line 280）

现状：`youTubeVideoID(for:)` → `client.resolveMedia(videoId:)` → `AVPlayerItem(url: media.audio.url)`。
新 seam——在 `playCurrent` 内按 `track.effectiveSource` 分流：

```swift
// 伪代码（设计，非最终代码）
switch track.effectiveSource {
case .youtube, .spotify:
    let videoId = try await youTubeVideoID(for: track)   // 现有
    let media = try await client.resolveMedia(videoId: videoId)
    play(item: AVPlayerItem(url: media.audio.url), ...)
case .qq, .netease, .kuwo, .migu:
    let selection = try await sourceResolver.select(track, preference: qualityPreference)
    let asset = AVURLAsset(url: selection.stream.url,
        options: ["AVURLAssetHTTPHeaderFieldsKey": selection.stream.headers])
    play(item: AVPlayerItem(asset: asset), duration: selection.probe.duration ?? track.durationSeconds, ...)
}
```

- `SourceResolver`（新，core 内纯逻辑 + plugin 层 provider）：按 §2.3 的简化版——
  Phase 1 先实现“LX 单通道串行 + probe + 预算 15 秒”；Phase 3 再补并行波次、
  companion 查找、预取（`MusicPreparedSelection`）、恢复（`MusicRecovery`）。
- 失败语义复用现有 `consecutiveFailures < 3 → nextTrack`（`playCurrent` 的 catch
  已有）；音源解析失败映射到 `PlaylistError`（新增 `sourceUnavailable` 等，
  localizationKey 复用 `playlist.error.unplayable`，文案另加 `source.*` 键）。
- FLAC 精确 seek 见 §2.4 末尾；`PlaybackTimeline` 的 trusted-duration 兜底复用。
- 视频：音源曲目无视频，`videoPresented` 保持关闭（`playCurrent` 现有
  `videoOpenGeneration` 逻辑不变）。

### 4.3 引擎位置（JS 引擎选型——重要决策）

- **用 JavaScriptCore，不用 QuickJS。** Yingxia 自带 QuickJS（`ScriptSession`），
  但我们是 Gnoix 插件：JSC 是 iOS 系统框架，`import JavaScriptCore` 即可，
  无需带二进制；且 MusicPlugin 的源脚本本身就跑在 JSC 上（前期研究结论），
  是宿主内已验证的路线。
- **但 JSC 只在 iOS/macOS 上存在，Linux CI 没有。** 因此代码分层：
  - `Sources/YTPlaylistCore/`（SwiftPM，Linux 可测）：纯逻辑——平台/匹配/健康/
    探头 sniff / LX 头部解析 / `musicInfo` 与音质映射 / 错误类型。**不得 import
    JavaScriptCore。**
  - `Sources/YTPlaylistPlugin/`（Xcode 插件 target）：`JSCSourceRuntime`
    （JSContext 封装）+ LX prelude（重写的 JS 文本，放 `Resources/` 或内嵌字符串）
    + `LXSourceLibrary`（文件存取）+ `LXMusicProvider` + 搜索/管理 UI。
    `JSContext` 非线程安全：所有脚本调用走同一串行队列（actor 或串行 DispatchQueue），
    与 Yingxia 的“运行时单线程”一致。
  - `gen-xcodeproj.py` 会自动收录 `Sources/YTPlaylistPlugin/` 下的新文件；
    JSC 是系统框架，Swift `import JavaScriptCore` 自动链接，无需改 pbxproj
    的 frameworks 段（AVFoundation/MediaPlayer 同理）。
- Linux 单测覆盖：头部解析、`musicInfo`、音质映射、匹配、探头 sniff、
  健康冷却/预算、resolver 的纯逻辑分支。JSC 运行时只能在 macOS/iOS 上验证
  （CI 的 `plugin-ios` 构建 + 真机；另见 §7）。

### 4.4 持久化

- 沿用 `PlaylistStore` 模式（宿主给的 dataDirectory 下的 JSON 文件）：
  - `lx-sources.json`：源元数据列表（id / info / sources / origin / enabled /
    added / checksum），与 Yingxia 的 `LXSourceLibrary` 同构；
  - `LXSources/<id>.js`：脚本原文（每源一个文件，原子写入）；
  - `source-health.json`：健康记录与预算窗口（`MusicHealth` 的持久化形态）。
- 脚本只从两个入口进来：用户粘贴的地址（http/https 下载，上限 9MB）或
  文件导入（Gnoix 宿主内无文件选择器时，先只做地址导入；文件导入待宿主能力确认）。
  **安全红线**：脚本是第三方代码，只在用户明确导入后运行；`console` 静默；
  不向脚本暴露宿主文件系统；`lx.request` 只走宿主的 `URLSession` 代理，
  不给脚本直接网络能力（与 Yingxia 的 `httpStart/httpPoll` 模式一致）。

### 4.5 UI 接入点

- **搜索**：Home 顶部新增“搜歌”区（与现有的“粘贴播放列表链接”区并列）：
  输入框（防抖 350ms）→ 各平台并行搜 → 合并排名展示 → 点一首直接播；
  长按/按钮“收藏”进歌单。失败的平台单独标一行，不阻断其它平台结果。
  （对应 Yingxia `MusicSearchModel` + `directHit`。）
- **音源管理**：新增设置页（`YTPlaylistModule.makeSettingsView` 目前返回 nil，
  改为返回 `SourceSettingsView`），内含 LX 源 Section（照 §2.7 的
  `MusicLXSourcesSection`：开关 / 删除 / 置顶 / 更新 / 地址添加 + 状态文案），
  以及音质偏好选择（losslessPreferred / losslessOnly / high / standard）。
  另在 Home 的搜歌区放一个入口链接到该页。
- **播放器内**：沿用现有 Now Playing；失败时错误文案区分“源无音频”
  与“网络问题”；后期（Phase 3）再加“换源”（`untried` 候选）与频道诊断。
- 字符串：所有新文案进 `Resources/zh-Hans.lproj` 与 `en.lproj` 的
  `Localizable.strings`（`source.*` / `search.*` 键）。

---

## 5. 分阶段计划（按依赖顺序）

### Phase 0 — 核心类型与纯逻辑（无 JS，无网络）
**目标**：把音源的地基铺进 `YTPlaylistCore`，全部 Linux 可测。

| 项 | 内容 |
|---|---|
| 新增文件 | `Sources/YTPlaylistCore/MusicPlatform.swift`（平台枚举）、`MusicMatching.swift`（§2.6）、`MusicSourceErrors.swift`（`SourceError`，映射到 `PlaylistError`）、`MusicHealth.swift`（冷却+预算，简化版）、`MusicProber.swift`（Range 读头 sniff：FLAC/WAV/Ogg/MP4/MP3-ADTS；`completeness` 判定）、`SourceResolution.swift`（`ResolvedSourceStream` / `SourceCandidate` / `SourceSelection`） |
| 改动文件 | `Models.swift`（`PlaylistSource` 加四案；`PlaylistTrack` 加 `catalogIDs`；`SavedPlaylist` 不动）、`PlaylistStore.swift`（不动——新 store 另建） |
| 关键算法 | normalize（兼容映射+小写+滤非字母数字）、pinyin（`mandarinToLatin`，nil 时降级）、tags（括号/破折号提取）、`sameRecording`（标题+艺人+版本+时长 `max(3s,2%)`）、`merge`/`rank`/`directHit`、探头 sniff（见 §2.4 的字节级规则）、健康冷却（60s 起、翻倍、上限 30min）与预算（lx 60/5min、gdstudio 50/5min） |
| 测试 | `MusicMatchingTests`（合并/排名/直接命中/版本标签/pinyin 降级）、`MusicProberTests`（用最小合成字节：FLAC STREAMINFO / MP3 Xing / WAV / Ogg Opus）、`MusicHealthTests`（冷却翻倍、预算窗口）、`LXHeaderParsingTests`（见 Phase 1 的解析函数放 core 内） |
| 本机验证 | `swift build` + `swift test` 全过；`python3 scripts/check-project.py` |

### Phase 1 — LX .js 源引擎（一个引擎解锁全部平台）
**目标**：用户导入一个社区 LX 源脚本后，QQ/网易/酷我/咪咕的歌能解析出音频地址并播放。
**这是解锁键**：没有它，Phase 2/3 搜到的歌都放不了（除非走订阅频道——我们没有）。

| 项 | 内容 |
|---|---|
| 新增文件（plugin target） | `Sources/YTPlaylistPlugin/JSCSourceRuntime.swift`（JSContext 封装：串行队列、超时、异常转错误）、`Sources/YTPlaylistPlugin/LXHostAPI.js`（重写的 `lx` prelude 文本资源；或内嵌字符串——放 Resources 更干净）、`Sources/YTPlaylistPlugin/LXSourceLibrary.swift`（导入/开关/删除/置顶/更新/文件存取）、`Sources/YTPlaylistPlugin/LXMusicProvider.swift`（逐源问 `musicUrl`，`skipping` 跳过已失败上游）、`Sources/YTPlaylistPlugin/SourceSettingsView.swift`（管理 UI，§4.5） |
| 新增文件（core） | `Sources/YTPlaylistCore/LXSourceInfo.swift`（头部注释解析 + `musicInfo` 拼装 + 音质映射——纯逻辑，Linux 可测；`LXSource`/`LXSourceInfo` 模型放 core，`LXSourceLibrary` 的文件 IO 放 plugin 层） |
| 关键实现 | ① JSC 桥：`__host` 操作（§3.4 表）——`httpStart/httpPoll/httpCancel`（URLSession 任务字典）、`crypto`（CryptoKit AES/MD5/随机数；RSA raw 用 Security；inflate 用 Compression）、`md5`、`module`（lx://info、lx://script）；② prelude 重写：`lx.on/send/request`（needle 回调语义）、`utils.crypto/buffer/zlib`、`__lx.load/__lx.musicUrl`（§3.3）、`Buffer` 最小实现、定时器、`console` 静默；③ 运行时约束：单源 7.5s、load 20s、最多 3 会话 LRU、脚本 ≤9MB、单脚本串行查询 |
| 播放接线 | `PlayerViewModel.playCurrent` 按 §4.2 分流；`SourceResolver.select` 的 Phase 1 简化版：候选 = 该曲目 `catalogIDs` 对应平台的 LX 路由，按源列表顺序逐个 resolve，首个 probe 完整者获胜；预算 15s；失败沿用现有 skip 规则 |
| 测试 | core：头部解析（@name 缺省、字段截断、非源脚本拒收）、`musicInfo`（四平台字段，含咪咕 contentId/copyrightId 拆分）、音质映射表；plugin 层（macOS/iOS 构建验证）：用一段**手写最小测试源**（本地字符串：声明 `tx: ['320k']`，`musicUrl` 返回固定地址）跑通 load→musicUrl 全链路；探头对测试源地址的 Range 读头 |
| 本机验证 | `swift build/test` + `check-project.py`；JSC 部分无法在 Linux 跑——须 CI `plugin-ios` 编译通过；用测试源在真机上验证一次真实解析（任选一首 QQ 歌，看能否出声；源脚本本身由 Jack 提供或用公开社区源——**不**在仓库里内置任何第三方源脚本） |
| 风险 | ① LX 脚本常是混淆代码，依赖 Node 语义细节（`Buffer`、`process`、正则特性）——prelude 覆盖面决定兼容率，先保最常见的 `lx.request` + `crypto` 路径；② 有的源在 `currentScriptInfo.rawScript` 上做 MD5 校验——须原样传脚本原文；③ JSC 与 QuickJS 的语义差异（如 `Proxy`、BigInt、正则）——遇个案再补 |

### Phase 2 — QQ 搜索 Catalog + 搜索 UI + 解析器成型
**目标**：搜歌、播歌的完整闭环（先 QQ 一家）。

| 项 | 内容 |
|---|---|
| 新增文件 | `Sources/YTPlaylistCore/QQMusicCatalog.swift`（搜索请求+解析，§3.2；`MusicCatalogSource` 协议放 `SourceCatalog.swift`）、`Sources/YTPlaylistPlugin/MusicSearchView.swift`（搜歌区 UI：防抖输入、结果列表、收藏、平台失败行） |
| 改动文件 | `YTPlaylistHomeView.swift`（加搜歌区 + 设置入口）、`YTPlaylistModule.swift`（`makeSettingsView` 返回 `SourceSettingsView`）、`PlayerViewModel.swift`（`SourceResolver` 正式版：候选排序、冷却、预算、probe、companion 查找的开关——companion 在 Phase 3 才有多个 Catalog 可查，Phase 2 先留接口） |
| 关键实现 | QQ 搜索请求形状（§3.2，`searchid` 随机 10 位）；解析 `item_song`（mid/title/singer/album/interval/cover）；`MusicTrack` 的 `catalogIDs` 写入；搜索编排（防抖 350ms、四平台并行框架先只挂 QQ、失败单独标、`directHit`） |
| 测试 | `QQParsingTests`（用录制的真实响应 fixture 测解析——fixture 脱敏，只留结构与一首示例曲目）、`MusicSearchRankingTests`（merge/rank/directHit 在单平台下的行为） |
| 本机验证 | `swift build/test` + `check-project.py`；**QQ 搜索在 VM 上返回 code 2001（§7）**，故本机 live 测预期失败——以 fixture 解析测试为准；真机（住宅 IP）验证为必须项，列入交付清单 |
| 风险 | QQ 2001 可能是 IP/风控问题；若真机也 2001，Phase 2 的搜索入口退化为“网易/酷我/咪咕先行”，QQ 排后（见 Phase 3 顺序调整） |

### Phase 3 — 网易云 / 酷我 / 咪咕 Catalog + 跨平台补位 + 集合页
**目标**：四平台搜索全通；一首歌在一个平台没源时能跨平台补位；专辑/歌单可导入。

| 项 | 内容 |
|---|---|
| 新增文件 | `Sources/YTPlaylistCore/NeteaseMusicCatalog.swift`（cloudsearch + song/detail + GD fallback）、`KuwoMusicCatalog.swift`、`MiguMusicCatalog.swift`（MD5 签名）、`MusicCollectionCatalogs.swift`（专辑/歌单搜索与取曲：QQ + 网易）、`MusicCompanionFinder.swift`（跨平台 `sameRecording` 查找） |
| 改动文件 | `MusicSearchView.swift`（四平台并行 + `withoutEchoes` 去重）、`PlayerViewModel.swift` / resolver（companion 查找接入：2.5s 延迟触发；预取下一首 `lead 25s`；恢复 `MusicRecovery`：重解析→换候选→给 Retry）、`PlaylistStore`（音源歌单收藏；集合导入的歌单 `trackLimit = 500`） |
| 关键实现 | 各平台请求形状（§3.2；咪咕签名常量照抄 Yingxia 源码中的公开常量——那是 Android 客户端的设备常量，非密钥）；GD fallback 与预算共用（`gdstudio` 50/5min）；`merge` 的平台顺序（QQ→网易→Migu→Kuwo）；`MusicRoutes`（仅 LX 四条，primaries 0） |
| 测试 | 各平台解析 fixture 测试；`CompanionFinderTests`（同录音跨平台合并）；`ResolverTests`（候选排序、冷却跳过、预算耗尽、preview 丢弃、恢复步骤） |
| 本机验证 | **网易云 / 酷我 / 咪咕 / GD 四路已在 VM 上匿名验通（§7）**，可进 CI live 检查（像现有 InnerTube live 检查一样，失败时标环境原因）；QQ 仍待真机 |
| 风险 | 各平台接口随时变（Yingxia 自己也常因接口变化修 Catalog）；搜索失败必须隔离到单个平台 |

### Phase 4 — 音乐扩展（.ext）+ 体验收尾（可选，视 Jack 决定）
**目标**：Listenify / XPTV 格式扩展（自带歌单/榜单/搜索 + `getSongInfo`），以及播放体验补齐。

| 项 | 内容 |
|---|---|
| 新增文件 | `Sources/YTPlaylistPlugin/MusicExtensionRuntime.swift`（`__music.load/call/answer`，§3.5）、`Sources/YTPlaylistCore/MusicExtensionItems.swift`（`getConfig` 分组 / `track` / `collection` / `stream` 解析）、`MusicExtensionProvider.swift`、`MusicExtensionCatalog.swift` |
| 改动文件 | `SourceSettingsView.swift`（扩展 Section，与 LX 源并列）、搜索（`.ext` 平台加入并行搜索与合并）、`MusicRoutes`（加 `ext → extension` 末位路由） |
| 关键实现 | prelude.js 重写（`$fetch/$cache/$print/$utils/$lx/$config_str`，§3.5）；`$lx.request` 桥接已导入的 LX 源（`MusicExtensionLX` 模式：只支持 `musicUrl` 事件）；ID 编码 `"<extensionID>\n<ext JSON>"`；脚本 ≤5MB；`getSongs` 分页（每页约 20 首，最多 5 页） |
| 测试 | 扩展解析 fixture 测试（`track`/`collection`/`stream` 的字段容错）；`$lx` 桥接测试（用 Phase 1 的测试源） |
| 不做 | Apple Music enrichment（无自有 Worker/key，见 §1.3）；歌词；下载 |

---

## 6. 文件清单（Phase 1 的完整列表，实施时对照）

**新增（core，Linux 可测）**：`MusicPlatform.swift`、`MusicMatching.swift`、
`MusicSourceErrors.swift`、`MusicHealth.swift`、`MusicProber.swift`、
`SourceResolution.swift`、`LXSourceInfo.swift`（含 `LXSource` 模型与头部解析）。

**新增（plugin，iOS only）**：`JSCSourceRuntime.swift`、`LXHostAPI.js`
（Resources 内重写的 prelude 文本）、`LXSourceLibrary.swift`、
`LXMusicProvider.swift`、`SourceSettingsView.swift`。

**改动**：`Models.swift`（`PlaylistSource` + `catalogIDs`）、
`PlayerViewModel.swift`（`playCurrent` 分流 + resolver 接线）、
`YTPlaylistHomeView.swift`（Phase 2 搜歌区；Phase 1 不动）、
`YTPlaylistModule.swift`（Phase 2 设置页；Phase 1 不动）、
`Resources/*/Localizable.strings`（`source.*` 键，中英双语）、
`BUILD_LOG.md` / `VERIFICATION.md`（每阶段记录）。

**不碰**：`InnerTubeClient.swift`、`SpotifyClient.swift`、`PlaylistURLParser.swift`、
`PlaylistStore.swift`（除非 Phase 3 集合导入需要）、`manifest.json`（除版本号）、
`GnoixPlugin-Info.plist`（除版本号）、`.github/workflows/build.yml`（除新增 live 检查）。

---

## 7. 本机验证记录（2026-12-07，VM 数据中心 IP）

| 检查 | 结果 |
|---|---|
| 网易云 `music.163.com/api/cloudsearch/pc`（“周杰伦 晴天”） | ✅ HTTP 200，code 200，5 首，首首 “晴天 (原唱 周杰伦)” |
| 酷我 `search.kuwo.cn/r.s` | ✅ HTTP 200，5 首，首首 “晴天” |
| 咪咕 `jadeite.migu.cn/.../searchAll`（MD5 签名） | ✅ HTTP 200，code `000000`，7 首 |
| GD Studio `music-api.gdstudio.xyz/api.php`（网易搜索 fallback） | ✅ HTTP 200，5 条 |
| QQ `u.y.qq.com/cgi-bin/musicu.fcg` 移动端搜索 | ❌ 首次 10 秒超时；重试 HTTP 200 但 **code 2001，0 首歌**（与 Yingxia 注释一致：匿名调用者被回 2001）。**须真机（住宅 IP）验证** |
| LX 官方文档对照 | ✅ lyswhut/lx-music-desktop 文档确认 `lx` 事件 API 与源键/音质档（`kw/kg/tx/wy/mg`；`128k/320k/flac/flac24bit`） |
| HLS master 含视频（1.0.4 背景） | ✅ 先前验证：master 含 144p–1080p H.264 + AAC（与本计划无关，备查） |

**未验证、须 CI/真机验证**：JSC 运行时行为（Linux 无 JSC）、QQ 搜索（真机 IP）、
LX 源脚本真实解析（需 Jack 提供或公开社区源脚本——仓库不内置第三方源）、
`mandarinToLatin` 拼音 transform 在 Linux CI 下的表现（代码须 nil 降级）。

---

## 8. 风险与未决问题

1. **QQ 2001**：若真机也 2001，QQ 搜索不可用；届时 Phase 2/3 顺序调整为
   网易/酷我/咪咕先行，QQ 只作“有则用”的补充。另可考虑 QQ 桌面端方法
   （Yingxia 注释称其对匿名调用者也回 2001）或其它匿名网关——须另行验证。
2. **LX 源兼容率**：社区源质量参差；混淆脚本可能用到 prelude 未覆盖的 Node
   语义。策略：先保最常见路径，个案按报错补；源列表 UI 须显示每个源的覆盖平台
   与健康状态，让用户自己判断。
3. **脚本安全**：第三方脚本在插件进程内跑 JSC。红线：只跑用户明确导入的脚本；
   `console` 静默；不暴露文件系统；网络全部经宿主 `URLSession` 代理；
   脚本 ≤9MB；超时硬切。LX 源更新从脚本自己的 @updateUrl 拉取（没有时
   用导入 origin；两个都没有的源不能更新）。更新判定是“新 @version 或
   同版本不同字节”。
4. **咪咕签名常量**：`signing` / `deviceID` 是 Yingxia 源码中公开的 Android
   客户端常量（非我方密钥），照抄属于复用公开的客户端指纹；若咪咕轮换常量，
   搜索即失效，需跟进。
5. **版权/合规**：本插件不内置任何源脚本、不托管音频地址；解析到的地址只在
   内存里过一遍、不持久化（与现有 YouTube 音频地址规则一致）。
6. **工作量提示**：Phase 1 是最重的一块（JSC 桥 + prelude 重写 + 运行时约束），
   建议单独一个版本（1.1.0）；Phase 2/3 各一个版本；Phase 4 视 Jack 决定做不做。
