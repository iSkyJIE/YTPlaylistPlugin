# Aloha — Gnoix 插件

> 粘贴**任意**公开 YouTube 播放列表链接，直接读列表、直接播 YouTube 音频；也可以直接搜 QQ 音乐、网易云音乐、酷我与咪咕，搜索结果通过音源通道播放。YouTube 歌单功能保留：**不匹配其他音源**——YouTube 歌单里的视频就是播放的曲目，Spotify 曲目通过 YouTube 匹配播放。

> Paste **any** public YouTube playlist link to read it and play its YouTube audio directly — or search QQ Music, NetEase Cloud Music, Kuwo and Migu and play results through the source channels. The YouTube playlist feature stays: **no matching to other music sources** for YouTube lists — the videos in the list are the tracks, Spotify tracks play by matching to YouTube.

**状态 / Status：1.0.23，核心已在 Linux 上验证通过；iOS framework 与真机验证待做**（本机无 Xcode，见 [VERIFICATION.md](VERIFICATION.md)）。在真机验证完成前，不要把 1.0.23 当作已验证可用的发布。全量移植全部阶段已完成（Phase 1–4，见 [docs/YINGXIA-FULL-PORT-PLAN.md](docs/YINGXIA-FULL-PORT-PLAN.md) §9），1.0.9 按映匣界面原样重做（见 §10）。

---

## 它是什么 / What it is

- **加歌单**：粘贴链接 → 插件用 InnerTube `/browse` 直接读公开歌单（100 首一页，自动翻页），存进“收藏歌单”。支持 `youtube.com` / `music.youtube.com` 的 playlist 链接、带 `list=` 的 watch 链接、或直接粘贴歌单 ID。
- **播放**：点一首就播，播完自动下一首（顺序/随机/循环，进度条可拖）。音频在播放时现取：InnerTube `/player`（VISIONOS 客户端 + visitorData）拿 itag 140（m4a AAC，AVPlayer 可播）的直链，交给 AVPlayer。直链约 6 小时过期且绑定 IP，所以**从不存进歌单**，每次播放都现取。1.0.1 起，播放时锁屏 / 控制中心 / 灵动岛显示当前曲目（标题、频道、歌单、进度），并支持锁屏和耳机线控的播放/暂停/上下首/快进。
- **搜索（1.0.5，1.0.7 扩到四平台）**：首页搜 QQ 音乐、网易云音乐、酷我与咪咕，点结果通过音源通道播放（vkeys / GD Studio / 念心 / 星海 / HYW / 咪咕，按 Yingxia 公开订阅的顺序解析），可保存为来源歌单进收藏歌单。来源歌单永不同步——没有上游列表可重取。搜索页还给专辑/歌单、艺人、Apple Music 元数据（仅显示曲目信息，不能播放）各一区。
- **发现与收藏（1.0.7）**：发现页（排行榜、推荐歌单、新专辑，QQ + 网易）；专辑页与艺人页（点专辑/艺人行或曲目长按菜单进）；喜欢页（收藏的歌曲与专辑/歌单，存在 `favorites.json`，与歌单文件同目录）。
- **设置（1.0.5，1.0.9 按映匣重做）**：音质四档（无损优先/仅无损/高 320/标准 128）、播放器样式（标准/玻璃/录音室/黑胶唱机，四款全部免费，1.0.10 起不再有试用次数限制）、自动同步间隔、逐通道开关、HYW 密钥、在线 TTML 歌词（AMLL 官方服务或自定义镜像）、洛雪音乐自定义源、音乐扩展管理。设置页在宿主的插件设置里（插件向宿主注册入口），首页工具栏滑块按钮也可打开。
- **LX 源（1.0.6）**：设置页可导入 LX Music 格式的 `.js` 源脚本（URL / 粘贴 / 文件），源列表支持开关、置顶、更新、删除；导入的源作为解析链的后备（六通道先问，LX 后问），搜索结果打不开时自动兜底。仓库不内置任何第三方源脚本，只跑用户明确导入的源。
- **歌词（1.0.8，1.0.9 加 TTML）**：Now Playing 可切歌词面板（QQ/网易/酷我在线歌词，逐行滚动、当前行与词级高亮、点行跳转），也可粘贴/修正歌词存本地镜像（镜像优先于在线歌词）。在线 TTML 歌词走 AMLL TTML DB（官方服务或自定义镜像），逐字歌词，未找到时回落 LRC。
- **下载（1.0.9 基础版）**：曲目行菜单或专辑页可下载直链音频到插件数据目录 Downloads，下载页列出、可删除、可导出、点按播放本地文件；只有 HLS 流的曲目暂不支持下载。
- **音乐扩展（1.0.8）**：设置页可导入 `.ext` 扩展脚本（URL / 粘贴 / 文件），支持开关、置顶、更新、删除，附一个 iTunes 预览示例扩展；扩展是解析链的最后后备（六通道 → LX → 扩展），也可参与搜索。
- **搜索过滤（1.0.8，1.0.9 改）**：搜索页按平台多选、按版本（现场/混音/伴奏/翻唱）过滤；合并结果按 directHit 排名；下一首预取、播放历史与断点续播、首页“最近播放”；音源曲目可在 Now Playing 菜单里“播放 MV”。1.0.9 搜索页改按映匣：种类 chips（歌曲/歌手/专辑/歌单）+ 年代/流派/语言筛选菜单 + 提交时强匹配直接播放 + 最近搜索。
- **只存元数据**：歌单文件里只有 videoId、标题、频道、时长、封面，没有音频链接，没有账号，没有登录。

## 诚实说明 / Honest limits

- **只能读公开歌单**。私密/未列出/已删除的歌单会明确报错，本插件不登录 YouTube，不绕过登录。
- **歌单里已死的视频播不了**：比如原列表标 1,051 首，实际能读到的只有 955 首——剩下的是已删除/私密/地区受限的视频，YouTube 的列表接口本身就不返回它们。播到这类视频会自动跳过（连续 3 首失败后停下并提示）。
- **YouTube 内部接口**：用的是 YouTube 自己的 InnerTube 接口（和 YouTube.js / yt-dlp 用的同一套），不是官方 Data API。YouTube 改结构时可能失效；`docs/INNERTUBE-MAPPING.md` 列了需要跟随上游更新的常量，CI 每次构建都会跑一次真网检查，结构变了会直接报错而不是静默发坏包。
- **音质固定**：只取 itag 140（约 130 kbps AAC）。YouTube 没有无损音频；Opus（itag 251）码率更高但 AVPlayer 播不了，所以不选。
- **音源通道是第三方服务**：搜索结果的音频来自 vkeys / GD Studio / 念心 / 星海 / HYW / 咪咕等公开服务，按 Yingxia 公开订阅的顺序解析。它们可能改接口、限流、下线；订阅文件长期不可达时只剩内置快照。QQ 搜索从数据中心 IP 匿名调用会回 code 2001（手机 residential IP 可用）；HYW 需用户在设置里输入密钥才启用。LX 源是第三方社区脚本，质量参差，仓库不内置任何源脚本，只跑用户明确导入的源。
- **不支持**：登录/收藏同步。拼音查询、咪咕歌词未做。

## 安装 / Install

1. 用下面的构建步骤产出 `Aloha-1.0.23.gnoixplugin.zip`，解压得到 `Aloha.gnoixplugin` 目录。
2. 把该目录放进 Gnoix 的插件目录：**文件 App → Gnoix → Plugins**（或用宿主的插件导入功能导入 zip）。
3. **重启 Gnoix**。宿主启动时扫描 `Documents/Plugins`，用宿主证书递归重签后 `dlopen` 加载；入口类注册成功后模块出现在 Tab 栏。
4. 插件管理页可单独启用 / 禁用本插件（改动需重启生效）。

插件清单 `manifest.json`：id `aloha`，apiVersion `1`，入口类 `YTPlaylistPluginEntry`，版本 `1.0.23`。

> 注意：1.0.8 的 manifest 里**没有 `updateURL`**（也没有对应的 Info.plist 键）。原因是这个插件还没有发布仓库，没有可指向的 Release。发布时再补上指向 Releases 的地址，宿主的 `PluginUpdateService` 才会检查更新。不要填一个不存在的地址。

## 测试方法 / How to test (proves it is generic)

关键点：**不要只测一个单子**。下面两个单子风格、主人完全不同，都直接粘贴链接添加，都应该能读、能播：

**单子 A（第一个测试用例，用户原来的单子）**

https://youtube.com/playlist?list=PLBDG_SqWeA_ukMhs6frqIh-yXMdhlVC3h

- 标题“音乐”，公开。列表标 1,051 首，实际能读到 **955 首**（10 页），第一首是《不能成情人》粤语女声翻唱。
- 测：粘贴 → 显示 955 首 → 点第一首，出声；点“全部播放”，连续播几首不断。

**单子 B（第二个单子，证明不是只认一个单子）**

https://www.youtube.com/playlist?list=PL6NdkXsPL07KN01gH2vucrHCEyyNmVEx4

- Lofi Girl 的“Compilations & Mixes”，公开，78 集，第一首是 christmas lofi（8 小时）。
- 测：粘贴 → 显示 78 首（1 页）→ 点第一首，出声。能读、能播，就说明插件是通用的：任何公开列表都能收。

**再随手测第三个**：任意一个你自己的公开歌单，粘贴就能收——这才是这个插件要的样子。

如果某个单子加不进来：先确认它在浏览器无痕模式下能打开（公开的就能打开）；私密/未列出的打不开，插件也会报“读不了”，这是设计如此，不是 bug。

## 构建 / Build

### 只验证核心（Linux / macOS，无需 Xcode）

纯 Swift 核心 `YTPlaylistCore` 不依赖宿主、不依赖 SwiftUI，可直接跑测试：

```bash
bash scripts/build-core-linux.sh   # swift build + swift test (21 个单元测试 + 1 个真网检查，默认跳过）
python3 scripts/check-project.py   # 工程一致性检查（pbxproj、文案 key、清单、禁入内容、单模块规则）
```

真网检查（需要两个公开歌单 ID，默认跳过；ID 从环境变量来，不写进代码）：

```bash
YTPLAYLIST_LIVE_ID_1=<第一个公开歌单 ID> YTPLAYLIST_LIVE_ID_2=<第二个公开歌单 ID> swift test --filter LiveVerificationTests
```

### 完整插件（需要 macOS + Xcode + Gnoix 仓库）

插件目标链接宿主提供的 `GnoixPluginKit`，**不自带宿主代码**：

```bash
# 1. 检出宿主，编译出 GnoixPluginKit.framework（宿主工程里是 target，没有独立 scheme）
git clone https://github.com/iSkyJIE/Gnoix ~/workspace/Gnoix
xcodebuild -project ~/workspace/Gnoix/Gnoix.xcodeproj -target GnoixPluginKit \
  -configuration Release -destination "generic/platform=iOS" \
  CODE_SIGNING_ALLOWED=NO build

# 2. 把 GNOIX_PATH 指向包含 GnoixPluginKit.framework 的目录，打包插件
GNOIX_PATH=<含 GnoixPluginKit.framework 的目录> bash scripts/package-plugin.sh
# 产物：build/Aloha.gnoixplugin/ 与 build/Aloha-1.0.20.gnoixplugin.zip
```

构建产物**不签名**（`CODE_SIGNING_ALLOWED=NO`）；宿主加载外部插件时会用宿主证书重签，这是宿主 `ModulePluginLoader` 的既有行为。

也可以用 GitHub Actions：`.github/workflows/build.yml` 在 macOS runner 上检出 Gnoix、编译 PluginKit、打包插件并上传 artifact（保留 14 天）；Linux job 跑 `YTPlaylistCore` 测试 + 真网检查。

> 注意：插件须与宿主用相同或兼容的 Swift 工具链编译（Swift 无稳定 ABI）。若宿主升级 Xcode / Swift 版本后加载失败，先用同版本工具链重新打包。

## 语言跟随系统 / Language follows system

界面语言默认**跟随系统 / 宿主设置**，不写死中文：宿主 `LanguageManager` 是语言的唯一来源；文案在插件 framework 自带的 `Resources/zh-Hans.lproj/Localizable.strings` 与 `Resources/en.lproj/Localizable.strings`；所有界面字符串都走 `L.string(_:)`。实现见 `Sources/YTPlaylistPlugin/Localization.swift`。

## 宿主契约 / Host contract

按 Gnoix 宿主源码核实过的 YT-DLP 模板契约（2026-12-03）：

| 契约项 | 本插件 |
|---|---|
| 契约版本 `ModulePluginLoader.apiVersion` | `1`（manifest `apiVersion: 1`，Info.plist `GnoixPluginAPIVersion: 1`） |
| 插件形态 | 目录 `.gnoixplugin`：`manifest.json` + `YTPlaylistPlugin.framework/YTPlaylistPlugin` |
| 入口 | `@objc(YTPlaylistPluginEntry)`，实现 `GnoixPluginEntryPoint`，`register()` 调 `ModuleRegistry.shared.register(...)` |
| 模块 id | `aloha`（须与 manifest id 一致，加载器按此校验） |
| 模块协议 | `GnoixModule`：descriptor（order 10，图标 `music.note.list`）、无大缓存能力 |
| 服务来源 | 只用注入的 `GnoixModuleContext`（preferences / theme / storage / network / logger），不用宿主单例，不 import 其他模块 |
| 播放 | 自带 SwiftUI 播放界面 + `AVPlayer`（音频直播，无需宿主播放器） |
| iOS 要求 | iOS 16+ |

播放界面由模块自己托管是契约允许的：模块的 root view 就是一个 SwiftUI view（YT-DLP 模板的解析/下载界面也是这么托管的），`AVPlayer` 是普通 iOS 框架，不需要宿主播放器。

## 仓库结构 / Layout

```
YTPlaylist/
├── manifest.json                  # 插件清单（id / apiVersion / entryClass）
├── GnoixPlugin-Info.plist       # framework 内嵌清单模板（GnoixPlugin* 键）
├── Package.swift                  # 仅 YTPlaylistCore + 测试（Linux/macOS 可跑）
├── YTPlaylistPlugin.xcodeproj/    # 完整插件 framework 工程（需 Xcode + GnoixPluginKit）
├── Sources/
│   ├── YTPlaylistCore/            # 纯 Swift 核心，零宿主依赖
│   │   ├── Models.swift           # PlaylistTrack / SavedPlaylist / PlaylistError
│   │   ├── PlaylistURLParser.swift# 任意歌单链接/ID -> playlistId
│   │   ├── InnerTubeClient.swift  # /browse 读列表 + /player 取音频（VISIONOS + visitorData）
│   │   ├── PlaylistStore.swift    # 歌单存盘（只存元数据，绝不存音频链接）
│   │   ├── PlaybackQueue.swift    # 顺序/随机/循环队列逻辑
│   │   ├── URLSession+Compat.swift# Linux 兼容的 URLSession 异步封装
│   │   ├── MediaResolution.swift  # HLS 主清单选档
│   │   ├── PlaybackTimeline.swift # 时长钳制
│   │   ├── SpotifyClient.swift    # Spotify 歌单读取
│   │   ├── MusicPlatform.swift    # 平台/音质/播放器样式枚举
│   │   ├── MusicSourceErrors.swift# SourceError 错误分类
│   │   ├── PluginSettings.swift   # 设置值（宽容解码）
│   │   ├── MusicCatalogs.swift    # QQ/网易云搜索目录
│   │   ├── CloudMusicChannels.swift # 订阅解析 + 内置快照
│   │   ├── ChannelProviders.swift # 六通道原生实现
│   │   └── SourceResolver.swift   # 通道链 + 预算
│   └── YTPlaylistPlugin/          # 宿主插件层（import GnoixPluginKit）
│       ├── YTPlaylistPluginEntry.swift # @objc 入口类
│       ├── YTPlaylistModule.swift      # GnoixModule 实现
│       ├── YTPlaylistHomeView.swift    # 粘贴/收藏歌单/曲目列表/播放条
│       ├── PlayerViewModel.swift       # AVPlayer 接线、自动下一首、失败跳过
│       ├── Localization.swift          # 跟随系统语言
│       ├── NowPlayingView.swift        # 全屏 Now Playing + SeekBar
│       ├── VideoPlayerView.swift       # 全屏 HLS 视频播放器
│       ├── PluginSettingsStore.swift   # 设置存取（宿主 preferences）
│       ├── CloudMusicSubscription.swift# 订阅拉取 + 缓存
│       ├── SettingsView.swift          # 设置页
│       └── MusicSearchView.swift       # 搜索页
├── Resources/
│   ├── zh-Hans.lproj/Localizable.strings
│   └── en.lproj/Localizable.strings
├── Tests/
│   └── YTPlaylistCoreTests/       # XCTest + Fixtures/（已脱敏的真实 browse 响应片段）
├── scripts/
│   ├── build-core-linux.sh        # swift build + swift test
│   ├── package-plugin.sh          # xcodebuild 打包 .gnoixplugin
│   ├── gen-xcodeproj.py           # 生成 project.pbxproj（改文件列表后重跑）
│   └── check-project.py           # 工程一致性检查（无 Xcode 可跑）
├── .github/workflows/build.yml    # macOS 打包 + Linux 核心测试 + 真网检查
├── docs/
│   ├── INNERTUBE-MAPPING.md       # InnerTube 概念映射表（已实现 / 未实现）
│   ├── YINGXIA-SOURCES-PLAN.md    # 映匣音源调研（§1.3 已过时，见正文）
│   └── YINGXIA-FULL-PORT-PLAN.md  # 映匣音乐全量移植路线图（1.0.5 实施记录 §6、1.0.6 实施记录 §7、1.0.7 实施记录 §8）
├── BUILD_LOG.md                   # 构建记录
└── VERIFICATION.md                # 验证记录（已验证什么、还没验证什么）
```

## 验证状态 / Verification status

见 [VERIFICATION.md](VERIFICATION.md)：21 个单元测试全过；真网检查（Swift 代码实测两个真实公开歌单）通过；iOS framework 编译与真机测试待做。

## 许可 / License

本仓库原创 Swift 代码为 **AGPL-3.0**（见 [LICENSE](LICENSE)）。YouTube.js（MIT）与 yt-dlp（Unlicense）是参考实现：本插件不包含它们的源码，只是按同一套 InnerTube 接口重新实现；概念映射见 [docs/INNERTUBE-MAPPING.md](docs/INNERTUBE-MAPPING.md)。映匣（jo32/tvbox-silicon，GPL-3.0）是音乐功能的来源：GPL 代码可以复用进插件，合起来按 AGPL-3.0 走，做法是“能抄就抄、改着用”，逐段拿、逐段改并注明来源；六通道是按公开 HTTP 行为原生 Swift 重写的；移植范围与界限见 [docs/YINGXIA-FULL-PORT-PLAN.md](docs/YINGXIA-FULL-PORT-PLAN.md)。宿主 Gnoix（iSkyJIE/Gnoix，AGPL-3.0）提供插件框架与宿主服务。MusicPlugin 是闭源插件，只对照其二进制行为，不碰源码。

## 1.0.24
Turntable skin fix, from the 1.0.23 diagnostic numbers: the real containers are outer portrait 466x644, outer landscape 678x432, inner 951x635 / 669x835, with side safe areas 0 — the container was never the problem. The turntable sized disc 0.38H + panel 0.26H + ~350pt fixed chrome, 100pt+ too tall in every morphology, so the transport was pushed off-screen. The disc and rack/lyrics now take only the remainder after the fixed chrome (nested GeometryReader); rack sleeves shrink to the panel. The diagnostic readout stays on.

## 1.0.25
All four skins together, after Jack's screenshots of every skin (2026-12-08 01:51–01:55 HST: "four skins are the same", glass turning into standard in landscape, studio almost invisible in portrait). The player was never in the correct area: each skin laid out in a wider, wrong area (glass card at x≈260 in a 466 container, studio content pushed off the right edge, standard cover on a stale matched-geometry frame). Now every skin is pinned to the player root's measured container (outer 466x644 / 678x432, inner 951x635 / 669x835): the standard cover is drawn inside its own square box with no matched geometry, the glass card height is capped by the space actually available, the studio design is scaled and centred in the correct container, and the turntable is pinned to the correct area too. Glass and studio stay themselves in landscape (Yingxia forces standard sideways except the turntable, but Jack wants the chosen skin to stay itself). The diagnostic readout stays on.

## 1.0.26
Faithful port of Yingxia's Now Playing code, after Jack rejected 1.0.25 on device in all four skins ("none of them is done right", "all drawn by yourself, completely not Yingxia's player interface", "the source repo was given to you, you still can't make it by对照 the source"). This version copies Yingxia's `MusicNowPlayingScreen`, `MusicGlassPhone`, `MusicStudioPhone` and `MusicTurntableNowPlaying` line for line and adapts only type names, unavailable APIs, and Jack's rule that glass/studio stay themselves in landscape. Standard: the cover is an EMPTY placeholder again, the artwork drawn once in a Group-level overlay by matched geometry (1.0.25 put the image inside the box and its 16:9 intrinsic size drove the layout: place 490x274 / 530x297 / 832x465 / 774x433); no root GeometryReader, no container frame, no passed sizes, no horizontal safe-area ignore; sideways from the environment size class. The player is built only once the screen has landed (`PresentationLanded`: transition coordinator / display link / viewDidAppear / 1s fallback) instead of after a fixed 0.25s sleep. Glass: Yingxia's nested readers (full-window canvas) and the un-capped card formula, plus the top fading cover in the scene. Studio: scale from its own reader, backdrop and hidden volume view as backgrounds. Turntable: `wide` from the container's aspect (1.0.25 branched on the middle remainder's aspect, so portrait showed the landscape layout), Yingxia's header (close + lyrics/records toggles + menu) and bottom panel/bar, backdrop, lyrics column/scrim, records/lyrics/deck switch in the header. The diagnostic readout stays on.

## 1.0.27
Fixes the studio-skin switch crash (Jack 2026-12-08 03:56 HST: switching to studio flashes back) and finishes the verbatim port Jack demanded ("原样移植，不是自己创作乱画，一切以源码对照"). Studio crash: the cause was never proven from code alone — no force unwrap, no index trap, no bad format string in the studio path — but the prime suspect by elimination was 1.0.26's local `VolumeBridge` (a host UIView wrapping MPVolumeView, looking its slider up in `layoutSubviews`), the one mechanism in the studio path that was a local reconstruction rather than Yingxia's code. It is replaced with Yingxia's `MusicVolumeSlider` verbatim (`SystemSlider` + `HiddenVolumeView`, including the iOS 26 Liquid Glass thumb fix) in the standard page's `VolumeBar`, the studio skin, and the glass skin's volume row — same plumbing everywhere, as in Yingxia. No device crash log exists yet (the parent should ask Jack for the latest Gnoix-*.ips if 1.0.27 still crashes). Studio turntable: the Figma layers are now Yingxia's rendered PNGs (VinylBase/Arm/Overlay/Spindle/Noise, bundled as loose framework resources) drawn by Yingxia's `layer()` at the exact design coordinates, the arm swings by Yingxia's `turn(reaching:)` triangle instead of a drawn capsule, the volume knob has no reconstructed cap (the cap is the VinylBase layer), the wave's noise is Yingxia's `HeroNoise.fbm` verbatim, and the queue popover gets Yingxia's `.presentationBackground` + `.presentationCompactAdaptation(.popover)` (iOS 16.4+ gated). Turntable: Yingxia's 3D stage ported verbatim — `TurntableStage` (1,319 lines) + `GLBModel` (339 lines) + `turntable.glb` (1,015,828 bytes, bundled as a loose framework resource, loaded via the framework bundle), wired full-screen under the chrome with the panel → browsing/aside mapping; the 2D disc/rack/caption stand-ins are deleted. If the .glb fails to load the stage renders nothing — never a substitute disc. The diagnostic readout stays on. Gaps stated, not hidden: the 3D caption under the front sleeve is not wired yet (the director is internal to `TurntableStageView`); the Metal `heroDots` shader is not ported (iOS 17+ `Shader`, deployment target is iOS 16 — the dots stay Canvas with Yingxia's wave math); no `MusicAudioLevels` tap (an HLS stream reads nothing through Yingxia's tap either, so the wave's middling motion matches); covers in the stage are listing thumbnails (~336px) instead of Yingxia's upscaled 400px; no turntable dot grid.

## 1.0.28
Fixes the crash Jack reported 2026-12-08 08:05 HST with the backtrace (signal 6, SIGABRT): the `PresentationLanded` display link kept firing after the opening view was dismantled, and its stored `landed` closure wrote to the dead view's @State (`swift_unownedRetainStrong` inside `follow()`). The representable had no dismantle hook, so the link was never stopped on teardown — `viewWillDisappear` does not cover every dismantle path in the host. Fix: `dismantleUIViewController` stops the link, plus `deinit`/`viewDidDisappear` stops, a window guard in `land()`, and the fade Task is cancelled in `onDisappear` (it wrote `phase = .open` 0.25s later — the same latent pattern). Checked against Yingxia's source after re-cloning: the original `PresentationLanded` has the same Controller shape (no deinit/dismantle) — in its app the dismissal path always delivers `viewWillDisappear`; in the plugin/host environment teardown can bypass it, so only the lifecycle is hardened for the host, the ported structure is unchanged. The diagnostic readout stays on.

## 1.0.29
Fixes the same crash again (Jack 2026-12-08 08:28 HST, still on the turntable player — same signal 6 backtrace through `PresentationLanded.Controller.follow()`). The 1.0.28 dismantle hook and window guard were not enough: the stored `landed` closure still wrote to @State, and any teardown path that bypasses them still crashes. The fix removes the unsafe write itself: the opening phase and the fade clock now live in a retained `PhaseStore` object (`@StateObject`, `@Published phase`) instead of @State, so the closure and the fade Task write to an object that outlives the view (with no observers left the @Published send is a no-op). The 1.0.28 lifecycle guards (dismantle/viewDidDisappear/deinit stops, `land()` window guard, onDisappear cancel) stay as defence in depth. Yingxia keeps phase in @State because in its app teardown always delivers viewWillDisappear; in the plugin/host environment it can bypass it, so the state ownership is the adaptation. The diagnostic readout stays on.

## 1.0.30
Removes the PresentationLanded display link entirely. Switching player style crashed again (Jack 2026-12-08 09:34 HST, full backtrace, same signal 6, same follow() +384 offset as 1.0.27/1.0.28/1.0.29) — and the backtrace never reaches the landed closure, so the 1.0.29 PhaseStore fix addressed the wrong write. The crash is inside follow() itself: it walked the whole window layer tree calling presentation() on layers being torn down (opening animation, skin switch), and presentation() on such a layer loads an unowned Swift object through AnimationKit and aborts. Landing is still gated — transition-coordinator completion, viewDidAppear, and the 1-second fallback — the three detectors Yingxia itself lists; only the early-landing link is gone, so the player may take up to a second to appear instead of a few frames. The fade clock is also made robust: a re-land while fading, or an appear after onDisappear cancelled the clock, restarts it, so the wait spinner cannot stay stuck under the player (Jack 09:25 screenshot: turntable visible, spinner stuck in the middle, showing through the stage's clear area). The diagnostic readout stays on.

## 1.0.31
Ports Yingxia's colour themes (Settings › Color Theme) into Aloha's settings. All 20 themes with Yingxia's exact palettes: Classic, Violet, Ocean, Lagoon, Forest, Amber, Sunset, Rose, Crimson, Orchid, Graphite, the eight mixed editor-style themes (Sunshine Beach, Watermelon, Tropical, Sunset Sky, Mint Lemonade, Peach Soda, Neon Night, Aurora) and Custom with per-element colour pickers. The theme sets the plugin's accent tint, page canvas and panels on home and settings (Classic keeps the system's look, as in Yingxia); the Now Playing skins keep their own fixed looks. Theme choice and Custom colours persist in the host preferences (aloha.colorTheme / aloha.colorThemeCustom) like every other setting.

## 1.0.32
Renames the plugin completely from YTPlaylistPlugin to AlohaPlugin (Jack 2026-12-08 09:54 HST: the loading name was still ytplaylistplugin). The framework is now AlohaPlugin.framework with binary AlohaPlugin, the entry class is AlohaPluginEntry, manifest binaryPath is AlohaPlugin.framework/AlohaPlugin, the Xcode scheme/target/product is AlohaPlugin and the entry/module/home files are AlohaPluginEntry.swift, AlohaModule.swift and AlohaHomeView.swift, the module/view-model/home classes become AlohaModule/AlohaViewModel/AlohaHomeView/AlohaRootView, and the log tags say AlohaPlugin — so the loading name, the host logs and the crash-log module names all read AlohaPlugin now. The source directories keep their legacy names (Sources/YTPlaylistPlugin, Sources/YTPlaylistCore, Tests/YTPlaylistCoreTests, YTPlaylistPlugin.xcodeproj): the full directory move was dropped because deleting 100+ files through the GitHub web UI is not feasible, and the load-visible identity is fully AlohaPlugin. The generator (gen-xcodeproj.py) now also owns the loose Resources (Vinyl PNGs + turntable.glb) and the two files it never listed (TurntableStage, ColorThemes); regenerating used to silently drop them from the framework. The legacy on-device data directory keeps its old name (ytplaylist) so the 1.0.13 migration still finds it; the GitHub repository name is unchanged. Also fixes the silent playback failure Jack reported 2026-12-08 10:11 HST (tapped search song shows the mini bar, never plays, bar disappears): after two consecutive resolution failures the player used to clear the track, hiding the error and the retry; now the failed track stays on screen with its specific error and the transport retry can try it again. Also fixes the 1.0.31 build failure (Build #235, plugin-ios red on one error in ColorThemes.swift: two Section footers passed a Text value where SwiftUI wants a footer closure — both Sections now use the trailing-closure form). 1.0.31 never shipped because its build went red; this version carries the colour themes too.

## 1.0.33
Aligns the turntable presentation with Yingxia's structure — the best lead for the device bug Jack reported 2026-12-08 10:32–10:40 HST, where ONLY the turntable goes fully black (no diagnostic readout, no taps respond, the song keeps playing, and lock-then-unlock freezes the app and stops playback) while the other three skins are fine. The upstream check found nothing missing (turntable.glb byte-identical, all stage symbols present), so the difference is structural: the skin now owns the TurntableStageDirector (@StateObject, as Yingxia's MusicTurntableNowPlaying holds it in @State), the 3D view mounts only once the stage is built (while it loads nothing takes its place; if the model can't be read, one line of text says so — never a substitute disc), the stage loads from `.task { await director.load() }` on the skin instead of `startLoading()` from the representable's update path (deleted), and the director is fed from an Equatable `TurntableSync` (queue ids, index, playing, quantized progress, whole-screen size, top/bottom insets, browsing/lyrics, stage-readiness) via `.onChange` on the skin instead of `sync()` from `updateUIView`; scene/pointOfView/delegate move into `configure()` (set once, as in Yingxia). Two adaptations, stated plainly: `.onChange(of:initial:)` is iOS 17 and the deployment target is iOS 16, so the first sync runs from `.onAppear` and the `ready` flip re-syncs the moment the stage lands; the 3D caption under the front sleeve is still not wired. The 1.0.30 landing gate (coordinator/viewDidAppear/1-second fallback), the removed display link, the fade clock, the diagnostic readout, the 1.0.32 AlohaPlugin rename, the colour themes and the playback-failure fix are all untouched. 1.0.33 把黑胶唱机的挂载方式对齐映匣的结构——这是 Jack 2026-12-08 10:32–10:40 HST 报的“只有黑胶全黑（无诊断字、点按无反应、歌还在播、锁屏解锁后卡死停播），其他三套正常”最有希望的方向。查上游没少东西（turntable.glb 逐字节一致、舞台符号全在），差别在结构：皮肤现在持有 TurntableStageDirector（@StateObject，映匣 MusicTurntableNowPlaying 就是用 @State 持有）、3D 视图只在舞台建好后才挂（加载时什么也不占位、模型读不到就显示一行字，绝不用替代唱盘）、舞台改由皮肤上的 `.task { await director.load() }` 加载、不再从 representable 的 update 里调 startLoading()（已删），director 改由可比较的 `TurntableSync`（歌单 id、当前序号、播放状态、量化进度、整屏尺寸、上下留白、唱片架/歌词、舞台就绪）经皮肤上的 `.onChange` 驱动、不再从 `updateUIView` 里调 `sync()`；scene/pointOfView/delegate 改到 `configure()` 里只设一次（与映匣一致）。两处适配说清楚：`.onChange(of:initial:)` 是 iOS 17，部署目标是 iOS 16，所以首次同步改由 `.onAppear` 做、舞台落定时 `ready` 翻转再同步一次；前排唱片套下面的 3D 标题仍未接线。1.0.30 的落定三道关（协调器完成/viewDidAppear/1 秒兜底）、已删的 display link、淡出时钟、诊断数字、1.0.32 的 AlohaPlugin 改名、配色主题与播放失败修复一概不动。另修 1.0.32 构建红的问题（Build #237：xcodebuild 找不到名叫 AlohaPlugin 的 scheme，因为共享 scheme 文件还叫 YTPlaylistPlugin.xcscheme——.xcscheme 文件里没有名字字段，xcodebuild 按文件名认 scheme；已把文件改名成 AlohaPlugin.xcscheme，内容不变）。

## 1.0.34
1.0.34 fixes tapping Settings › Color Theme crashing: the picker renders a tile for every theme including Custom, but Custom had no entry in the theme table, so `ColorTheme.palette` force-unwrapped nil — Custom's palette now falls back to the uncustomised colours, and the Custom tile shows the live custom palette from settings. The picker is Yingxia's selection page (grid of tiles with dark/light previews, Custom section with Start From a Theme and per-element colour pickers); the default theme is Classic. It also gives all four player skins the same full "..." menu: Yingxia builds one `moreMenu` and passes it to the glass, studio and turntable skins (and uses it inline in standard) — the three skins used to carry short menus of their own (glass 4 items, studio like/stop only, turntable 4 items), so options were missing there. Each skin keeps only its own "..." button look (glass 17pt in 34pt, studio 15pt in 36pt knob, turntable 17pt in 40pt, standard 40pt circle). No Channels item: the plugin has no channels UI, so there is nothing to open — a remaining gap, not a substitute. 1.0.34 修复点设置 › 配色主题闪退：选择页给每个主题都画一张卡片，包括自定，但自定在主题表里没有条目，取颜色时强制解包空值闪退——自定调色板现在兜底用未自定的颜色，自定卡片显示设置里的实时自定调色板。选择页就是映匣的选页（深浅预览卡片网格、自定区有从主题开始与逐项选色）；默认主题是经典。还让四套播放器皮肤共用同一份完整“...”菜单：映匣只做一份 moreMenu，传给玻璃、录音室、黑胶三套皮肤，标准页直接用——三套皮肤以前各有一份短菜单（玻璃 4 项、录音室只有喜欢/停止、黑胶 4 项），选项不全。每套皮肤只保留自己的“...”按钮样子（玻璃 17pt/34pt、录音室 15pt/36pt 旋钮、黑胶 17pt/40pt、标准 40pt 圆）。没有频道项：插件没有频道界面，没东西可打开——是留下的缺口，不是替代品。经典另修（同版本，合入后补）：经典的高亮色照抄了映匣的数字，是灰的，整版变黑白；映匣原来就是灰的，但我们的经典该是 iOS 原来的配色——经典时高亮改回系统强调色，什么也不变；经典卡片预览仍按映匣的数字画。设置里的开关也变黑了，是同一个毛病：表单整页上了主题 tint，开关的开启色跟着变灰——经典时表单不再上 tint，开关恢复 iOS 原来的绿色，其他主题仍按主题色。

## 1.0.35
1.0.35 finishes the colour-theme port: picking a theme changed nothing on the home page because the views never observed the theme change (the theme lives in the settings store, the home observes the view model — now the view models forward the store's changes) and because the home canvas was painted behind the NavigationStack, where the stack hides it (now every page paints Yingxia's `screenBackdrop` canvas behind its own content). The theme now takes effect on home, search, collection/album/artist, liked, Discover, downloads, my playlists, history, settings and its sub-pages; the standard page's seek fill is the theme accent and failure text is the theme amber; settings pages take the system accent with iOS-green switches and theme row fills. The glass / turntable skins keep their fixed looks, as in Yingxia. 1.0.35 把配色主题移植做完：选主题后首页没变化，是因为视图根本没跟着主题变（主题在设置库里，首页盯的是视图模型——现在视图模型会转发设置库的变化），还因为首页底色画在了导航栈外面、被导航栈盖住了（现在每页都在自己内容后面画映匣的 screenBackdrop 底色）。主题在首页、搜索、歌单/专辑/艺人、喜欢、发现、下载、我的歌单、历史、设置及子页全部生效；标准页进度条用主题色、失败文字用主题琥珀色；设置页用系统强调色、开关是 iOS 绿、行底是主题色。玻璃/黑胶皮肤保持固定外观，与映匣一致。

## 1.0.36
1.0.36 fixes the continue-card play button staying purple under every theme: Yingxia's continue card colours both its "Continue Playing" caption and its play mark with the theme accent (`Brand.accent`), but ours hardcoded `.purple` for both — now both take `themeAccent`, so the button follows the theme (amber under Amber, violet under Violet, and so on). The same hardcoded purple is removed everywhere Yingxia uses the accent: the current track's title and playing waveform in track rows (`MusicTrackRow`, as Yingxia's `MusicActivityMark`), the Album / Playlist / Artist kind captions on collection and artist pages, and the prominent Play buttons on collection, artist and liked pages (Yingxia's `.controlButton(prominent:)` tints with `Brand.accent`). It also adds the missing search-history title row: the home page showed the recent-search chips bare, but Yingxia's `RecentSearches` puts a bold "Recent Searches" title on the left and a grey "Clear" button on the right above the chips — the title row is now there, and Clear empties the stored recent searches. The home page keeps its unified theme canvas from 1.0.35 (no opaque background was found breaking it; the only `Color.secondary` fills are the missing-artwork placeholders). 1.0.36 修复继续播放卡片的播放键在任何主题下都是紫色：映匣的继续卡片里“继续播放”小字与播放标记都用主题强调色（Brand.accent），我们两处都写死了紫色——现在都改成跟主题强调色走（琥珀主题下是琥珀色，紫罗兰下是紫色，以此类推）。同样写死的紫色也按映匣改掉：歌曲行里当前歌的标题与播放中波形（映匣的 MusicActivityMark）、歌单/专辑/艺人页顶部的种类小字、歌单/艺人/喜欢页的大播放键（映匣的 controlButton(prominent:) 用主题强调色着色）。还补上漏掉的搜索历史标题行：首页以前只有搜索芯片、上面是空的，映匣的 RecentSearches 在芯片上方放粗体“搜索历史”标题、右边放灰色“清空”——标题行已补上，点清空会清掉存的搜索记录。还修了继续播放卡片播放时不隐藏：映匣只在没有当前歌曲时才显示它（store.music.track 为空时才取 resumePoint），我们的 resumeEntry 本来就有这道关，但首页只盯着视图模型、播放器换歌时首页不重画，卡片就一直留着——现在视图模型只把当前歌曲的变化转发出来，点播后卡片消失，关掉迷你条后卡片回来；进度跳动不转发，不会让首页跟着重画。首页仍用 1.0.35 的统一主题底色（没发现不透明底破坏它；仅有的 Color.secondary 填充是缺封面时的占位）。

## 1.0.38
1.0.38 fixes the three Discover-page visual gaps Jack reported 2026-12-08 15:29 HST with side-by-side screenshots (ours 3:26, Yingxia's 3:27), each ported from its exact Yingxia source — and it corrects the 1.0.37 finding that said there was no shadow to port: that round looked in MusicView, MusicPlayerViews and GlassKit and missed MusicMacBrowse.swift, where the tile shadow lives. Shelf covers lift off the canvas: Yingxia's `MusicCollectionTile` (App/MusicMacBrowse.swift, non-tvOS branch) draws `.shadow(color: .black.opacity(0.12), radius: 6, y: 3)` on the artwork; the same shadow is now on our `CollectionCard`, `PlaylistShelfCard` and `AppleAlbumCard` covers (both the artwork and the placeholder branches — Yingxia's shadow sits on `MusicArtwork`, which covers both cases). The shelf metrics already matched Yingxia's `MusicBrowseMetrics` iOS values exactly (cover 148, tile spacing 14, section spacing 28, header spacing 8), so no sizes changed. The tile's hover overlay (black 0.12 while hovering) is not ported: it is pointer-hover only and always transparent on iPhone. Every horizontal strip now fades at its ends: Yingxia's `ScrollStrip` (App/DiscoveryView.swift) masks the strip with a 20pt leading gradient (clear once scrolled right) and a 28pt trailing gradient (clear while more content waits), driven by edge state from the scroll geometry (`onScrollGeometryChange` on iOS 18+, the `onGeometryChange` content measurement before that); the ported `ScrollStrip` in our GlassKit keeps the mask, the edge state and the tracking, with the iOS 17 gate added for the fallback (Yingxia's floor is iOS 17; on iOS 16 the content is unmeasured and the fade stays off). All nine horizontal strips use it now — the Discover shelves, the home my-playlists shelf, the home and search recent-search chips, the search kind and platform chips, the favorites collections, and the artist albums and Apple albums — so cards dissolve into the theme canvas at both ends instead of being cut hard at the screen edge. The Mac-only parts are omitted with reason: drag-to-scroll gesture, overlay/side arrow buttons, `ScrollPosition`, the `scrollTo` parameter (our strips never scroll a chip into view), and the `stripDrag` environment (Mac drags only). The home search field floats: Yingxia's `catalogSearchable` (App/GlassKit.swift) uses `.searchable(text: placement: .navigationBarDrawer(displayMode: .always), prompt:)` on iOS, which pins the field as a glass capsule under the navigation bar while the page scrolls; our home `.searchable` had the default placement, so the field scrolled away — it now carries the same placement (available since iOS 16, so no gating). The pushed search page's own `.searchable` is left as-is: Yingxia's pushed pages use a pinned glass search field instead of a second `.searchable` drawer (App/MusicView.swift, #2443 — a second drawer hides both capsules during the transition), which is a separate pattern to port, not part of this item. 1.0.38 让歌单架封面浮出底色、每条横带两端渐隐、首页搜索框悬浮（Jack 2026-12-08 15:29 HST 两张对照截图）：先纠正 1.0.37 的结论——那轮说没有阴影可搬是找错了地方（只查了 MusicView、MusicPlayerViews、GlassKit），阴影其实在 MusicMacBrowse.swift 的 MusicCollectionTile 上：封面带 .shadow(color: .black.opacity(0.12), radius: 6, y: 3)；我们的 CollectionCard、PlaylistShelfCard、AppleAlbumCard 封面（有图和占位两支）都加上同一道阴影。架子的尺寸本来就和映匣 MusicBrowseMetrics 的 iOS 数值完全一致（封面 148、间距 14、段间距 28、标题间距 8），尺寸没动。卡片的悬停遮罩没搬：那是指针悬停才有的，iPhone 上恒透明。每条横向条带两端都渐隐：映匣 ScrollStrip（App/DiscoveryView.swift）给条带加遮罩，左端 20pt、右端 28pt 渐变（滚开后左端渐隐、右边还有内容时右端渐隐），由滚动几何驱动（iOS 18+ 用 onScrollGeometryChange，之前用 onGeometryChange 量内容）；我们 GlassKit 里的 ScrollStrip 移植了遮罩、边缘状态与跟踪，另加 iOS 17 的门（映匣最低 iOS 17；iOS 16 上量不到、渐隐就不出现）。九条横带全换上了——发现页架子、首页我的歌单架、首页与搜索页的搜索历史芯片、搜索种类与平台芯片、喜欢的歌单、艺人专辑与 Apple 专辑——卡片在两端溶进主题底色，不再被屏幕边缘硬切。Mac 专属部分有理由地省了：拖动滚动、手势箭头、ScrollPosition、scrollTo 参数（我们的条带从不把芯片滚进视野）、stripDrag 环境（只用于 Mac 拖动）。首页搜索框悬浮：映匣 catalogSearchable（App/GlassKit.swift）在 iOS 上用 .searchable(text: placement: .navigationBarDrawer(displayMode: .always), prompt:)，搜索框滚动时固定成导航栏下的玻璃胶囊；我们的首页 .searchable 用的是默认位置，滚着滚着就没了，现已改成同一位置（iOS 16 起就有，不用加门）。被推入的搜索页自己的 .searchable 没动：映匣被推入的页面不用第二个 .searchable 抽屉，改用固定的玻璃搜索框（App/MusicView.swift，#2443——第二个抽屉会在转场时把两个胶囊都藏起来），那是另一套做法，不属这一项。

## 1.0.37
1.0.37 makes the theme take effect on every other page, as agreed (home first, then the rest — Jack 2026-12-08 15:17 HST): 1.0.35 painted a canvas behind every page in code, but on device only the home page showed it. The cause is the pushed pages' container: they used the default grouped List, whose opaque section cards cover the theme canvas (`.scrollContentBackground(.hidden)` hides only the table's own background, not the cells) — only the home ScrollView, which has no opaque background, showed the theme. Search, liked, downloads, my playlists, history and the choose-playlist sheet now use a plain transparent List (`.listStyle(.plain)` + `.listRowBackground(Color.clear)`); collection, album and artist already had that, and now size their canvas with Yingxia's `screenBackdrop` frame (`.frame(maxWidth: .infinity, maxHeight: .infinity)` before `.background`, the half of Yingxia's modifier the 1.0.35 port dropped); the Discover page gets the same frame, and its grid page — which had no canvas at all — gets a canvas. Yingxia's music pages are ScrollViews, never Lists; this port keeps List (for swipe-to-delete and sections) with plain transparent styling, so the visible result — content straight on the canvas — is the same. Settings pages take no theme colours at all now (Jack 2026-12-08 15:07 HST): the settings Form, the TTML mirror editor and the import sheet go back to the plain iOS system look (no theme canvas, no theme row fill), with the system accent tint and iOS-green switches kept; the Color Theme picker page is untouched — its tiles exist to show the theme colours. Home card shadows were investigated, not changed: Yingxia puts no explicit `.shadow` on its home cards — the depth is Liquid Glass rendering over the coloured canvas — and our glass modifiers are structurally identical to Yingxia's (same `glassSurface`/`contentPanel`/chip styles, same `GlassGroup` wrapping), with `glassEffect` confirmed present in the built binary, so there is no shadow to port; it needs a device re-check on this build with a non-Classic theme. The right-edge frosted glass is not portable: Yingxia's `ThemedSidebarFill` is Mac-only and iOS uses the system sidebar, so the frosted right edge in Yingxia's screenshot is the OS system sidebar's material over the theme canvas — in the plugin that bar is the host Gnoix's Duo navigation, which the plugin cannot restyle. 1.0.37 让主题在其他页面也生效（说好的先主页、再其他页——Jack 2026-12-08 15:17 HST）：1.0.35 代码里每页都画了底色，但真机上只有首页显示。原因是被推入页面的容器：它们用的是默认分组列表，不透明的分段卡片盖住了主题底色（scrollContentBackground(.hidden) 只藏列表自己的底，不藏单元格）——只有没有不透明底的首页 ScrollView 能显示。搜索、喜欢、下载、我的歌单、历史和选歌单页现在改成透明的 plain 列表（listStyle(.plain) + listRowBackground(Color.clear)）；歌单/专辑/艺人本来就是 plain，加上了映匣 screenBackdrop 的 frame（.background 前加 .frame(maxWidth: .infinity, maxHeight: .infinity)，这是 1.0.35 移植时漏掉的一半）；发现页同样加 frame，它的网格页以前根本没有底色，也补上了。映匣的音乐页全是 ScrollView、不用列表；这里保留列表（要左滑删除和分段），用透明 plain 样式，视觉结果一样——内容直接排在底色上。设置页现在完全不用主题配色（Jack 2026-12-08 15:07 HST）：设置表单、TTML 镜像编辑器、导入歌单表单都恢复 iOS 系统原样（无主题底色、无主题行底），系统强调色与 iOS 绿开关保留；配色主题选页不动——它的卡片就是用来看主题颜色的。首页卡片阴影查过、没改：映匣首页卡片上没有任何显式阴影，深度就是 Liquid Glass 在彩色底色上的渲染——我们的玻璃修饰符与映匣结构完全一致（同样的 glassSurface/contentPanel/芯片样式、同样的 GlassGroup 包裹），构建出的包里也确认有 glassEffect，等这版在真机上用非经典主题再验。右侧过渡毛玻璃搬不过来：映匣的 ThemedSidebarFill 只在 Mac 上，iOS 用的是系统侧边栏，所以映匣截图右侧的毛玻璃是系统侧边栏在主题底色上的材质——插件里那条栏是宿主 Gnoix 的 Duo 导航栏，插件改不了。

## 1.0.39
1.0.39 fixes every page still drawing white lined boxes (Jack 2026-12-08 15:39 HST, four screenshots: liked, my playlists, the saved YouTube playlist, the chart collection): the 1.0.37 round put `.listRowBackground(Color.clear)` on the List itself, which never reaches the rows — the modifier must be applied inside the List, to the row (here each Section/ForEach), not to the List — so on device every section still rendered as a white box with hairline separators, while the canvas showed only in the gaps (section headers, empty areas). Every Section and top-level ForEach on all nine List pages (liked, collection, album, artist, search + choose-playlist sheet, downloads, my playlists, history) now clears its rows and hides their separators, so the rows sit directly on the theme canvas. Yingxia has no such boxes: its liked, collection, artist, search and history pages are ScrollViews + LazyVStacks on the canvas (`MusicLikedView` MusicView.swift:1021, `MusicCollectionView` :854, `MusicArtistView` :768, `MusicView` :50, `MusicRecentlyPlayedView` :1188) with no separators. The saved YouTube playlist track list (`TrackListView`) had no canvas at all — a bare List drawing the grey grouped background with the tracks in a white inset card — and now gets the plain transparent List with the theme canvas like the other pages (Yingxia's equivalent is its collection page, `MusicCollectionView`, MusicView.swift:854). 1.0.39 修复每页仍然画着带线白框（Jack 2026-12-08 15:39 HST，四张截图：喜欢、我的歌单、收藏的 YouTube 歌单、榜单歌单）：1.0.37 把 `.listRowBackground(Color.clear)` 加在列表自己身上，根本到不了行——这个修饰得加在列表里面、每段/每行上，所以真机上每段还是白底框加细线，底色只在段与段之间的空隙里露出来；现在九个列表页（喜欢、歌单、专辑、艺人、搜索与选歌单页、下载、我的歌单、历史）的每段/每组都清掉行底、藏掉分隔线，行直接落在主题底色上。映匣本来就没有这种白框：它的喜欢、歌单、艺人、搜索、历史页全是 ScrollView + LazyVStack 直接排在底色上（MusicLikedView MusicView.swift:1021、MusicCollectionView :854、MusicArtistView :768、MusicView :50、MusicRecentlyPlayedView :1188），行与行之间没有分隔线。收藏的 YouTube 歌单曲目页（TrackListView）以前完全没有底色——光秃秃的列表画着灰色分组底、歌曲装在白色内嵌卡里，现在也改成和其他页面一样的透明 plain 列表加主题底色（映匣对应的就是它的歌单页，MusicCollectionView，MusicView.swift:854）。
