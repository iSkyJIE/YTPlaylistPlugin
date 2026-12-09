# 映匣音乐界面原样规格（1.0.9 重做依据）

来源：2026-12-07 调查代理对照 jo32/tvbox-silicon 源码（GPL-3.0）+ Jack 发来的映匣本体截图逐项核对。截图为准、源码为证。GitHub API 当时限额用完，改走 raw.githubusercontent.com 逐文件拉取，文件与行号已核实。

源码位置：`App/MusicView.swift`（首页/搜索/专辑/艺人/喜欢）、`App/MusicPlayerViews.swift`（播放面板/歌词/渠道/设置页/LX/扩展）、`App/MusicMiniPlayer.swift`（迷你条）、`App/MusicNowPlayingScreen.swift`（正在播放标准页）、`App/MusicNowPlayingPanels.swift`（歌词/待播面板）、`App/MusicPlayerSkins.swift`（4 皮肤 + 玻璃）、`App/MusicStudioSkin.swift`（录音室）、`App/Turntable/MusicTurntableSkin.swift` + `TurntableStage.swift` + `turntable.glb`（黑胶 3D）、`App/MusicMacBrowse.swift`（横架/网格）、`App/MusicOnlineLyricsSettings.swift`（TTML）、`App/MusicPlaylistViews.swift`（我的歌单）。中文文案以 `Sources/TVCore/Resources/zh-Hans.lproj/Localizable.strings`（3311 条）为准。

命名：全用 **Aloha**，中文也不用阿罗哈（Jack 2026-12-07 09:20 定）。manifest name、descriptor title、plist、设置入口标题均为 "Aloha"。导航栏标题仍是 `plugin.title` = "Aloha"。但注意：映匣首页大标题是“音乐”（`.tabTitle("音乐")`），这是映匣自己的标题；我们的首页标题按 Jack 的定名用 Aloha，不要改成“音乐”。

## 1. 音乐首页 — MusicView（L11）、MusicHome（L347）

- 页结构：`ScrollView + LazyVStack`，`.catalogSearchable(text: $query, prompt: "歌曲、歌手、专辑或歌单")`——搜索框是导航栏的 `.searchable`（iOS 26 上是 Liquid Glass 胶囊），不是页面内自绘输入框。工具栏（非 tvOS，L163–172）：两个按钮——`MusicPlayerStyleButton()`（调色板 `paintpalette`，仅当可选样式 >1 个时出现）+ 设置按钮（`slider.horizontal.3`，无障碍标签“音乐设置”，点开 `MusicSettingsView` sheet；iOS 用 sheet，tvOS 用全屏）。截图 1 右侧竖胶囊里的调色板 + 滑块图标就是这两个工具栏按钮；其下另一个胶囊（播放/网格/指南针/音符/…）是映匣本体的标签栏，不是插件内容。
- 首页区块顺序（`MusicHome.body`，无搜索时从上到下）：
  1. **继续播放卡片** `MusicContinueCard`（L399）：仅当有断点（`library.resumePoint` 且当前无歌）时出现。`HStack`：封面 `MusicLayout.art * 1.4`（iOS art=48pt，即 67pt）+ 三行文字（第一行小字“继续播放”，`Brand.accent` 紫色；第二行歌名 `.headline` 单行；第三行 `artistLine · queue.source · 停在 %@`，`.subheadline` 灰色单行）+ 右侧 `play.circle.fill`（约 29pt，`Brand.accent`）。整个卡片 `padding(14)`、`contentPanel(cornerRadius: 20)`。点按 = `store.music.resume()`。
  2. **喜欢的歌曲** `MusicLikedLink`（>0 首才出现）：玫瑰红渐变圆角方块（心形白图标）+ “我喜欢的歌曲” + “N 首歌曲” + 右箭头。
  3. **喜欢的专辑和歌单** `MusicLikedCollectionsLink`：同样式，图标 `square.stack.fill`。
  4. **我的歌单** `MusicPlaylistsLink`（`MusicPlaylistViews.swift:67`）：`music.note.list` 白图标 + `Brand.accent` 紫渐变方块 + “我的歌单” + “N 个歌单” + 右箭头。
  5. **下载入口** `MusicDownloadsLink`（有已下载歌曲才出现）。
  6. **浏览横架** `MusicBrowseShelves`：顺序就是模型给的顺序，截图里是 排行榜 → 推荐歌单 → 新碟上架。
  7. **最近播放**（`library.history` 非空）：标题行“最近播放” + 右侧“清空”按钮；最多列 20 条（`prefix(20)`），超出显示“查看全部”行进独立页；每条可从菜单单独删除。
  8. **空态**（什么都没有）：`EmptyPage`（音符图标）标题“搜索歌曲”，文案“输入歌名，或歌名加歌手。映匣会找到这首歌的录音，并从当前最好的渠道播放，优先无损。”，按钮“音乐设置”。
- **横架** `MusicBrowseShelves`（`MusicMacBrowse.swift:144`）：每组 = 标题行 `MusicSectionLink`（标题 `.title3.bold` + `chevron.right` 灰色，点开整组网格页 `MusicCollectionsPage`）+ 横向 `ScrollStrip`。iOS 尺寸（`MusicBrowseMetrics`）：封面 **148pt**、卡片间距 14、组间距 28、标题与内容间距 8。卡片 `MusicCollectionTile`：方形封面（圆角 12，阴影黑 0.12/半径 6/y3）+ 标题（`.subheadline.medium` 单行）+ 副标题（`.caption` 灰色单行，`subtitle ?? 平台名`）。长按/右键菜单只有“喜欢”。组标题文案：“Top Charts”=**排行榜**、“Recommended Playlists”=**推荐歌单**、“New Albums”=**新碟上架**、“More Charts”=**更多榜单**。截图里“飙升榜”紫色渐变大字卡就是平台给的榜单封面本身（直接画封面，无特殊渐变代码）。
- **最近搜索**：输入框为空时在横架上方显示历史搜索 chips（`RecentSearches`，20 条，点一下直接搜）。
- **加载**：横架首次显示时才加载（`.task(id: search.query.isEmpty)` → `store.musicBrowse.load()`）；加载失败显示“部分列表未能加载。重试。”按钮。

## 2. 迷你播放条 — MusicMiniPlayer（L27）+ MusicPlayerInset（MusicPlayerViews.swift:9）

- 出现条件与位置：有歌在播时，所有音乐页底部 `.musicPlayerInset()` 用 `.safeAreaInset(edge: .bottom)` 顶出一条。iOS 紧凑宽度：`MusicMiniPlayer().frame(height: 56)`，包在胶囊形 Liquid Glass 面（`.glassSurface(.regular.interactive(), in: Capsule())`），左右留 `Layout.gutter`，底部留 8pt。iOS 26.1+ 改走系统 `tabViewBottomAccessory`（迷你条浮在标签栏上方）；26.1 之前由各页自己顶出。
- 内容（左→右）：封面 **34pt** 方形（圆角 `max(4, 34×0.12)`，切歌时淡入淡出 0.35s）+ 两行文字（歌名 `.subheadline.semibold` 单行；歌手 `.caption` 灰色单行；播放失败时第二行变琥珀色失败文案）+ 右侧三按钮（各 36pt 命中区，`.title3` 字号）：**播放/暂停**（失败时变 `arrow.clockwise` 重试；解析中且未播时变小菊花）、**下一首** `forward.fill`（无下一首时禁用）、**关闭 X** `xmark`（= 停止播放，但“继续播放”会保留这首歌；点按不进正在播放页）。
- 交互：点条身任何处 → 打开正在播放页；**左右滑动切歌**（左滑下一首、右滑上一首，>60pt 且以横向为主才触发；到头/到尾只给 1/4 的跟手位移；封面+标题跟手平移并淡出）；长按菜单只有“停止”；无障碍动作：正在播放 / 停止 / 下一首 / 上一首。没有进度条，没有音量，没有歌词入口。

## 3. 正在播放页 — MusicNowPlayingScreen（L15）

- 呈现：iPhone iOS 26+ 是**全屏**（`fullScreenCover` + 从迷你条 zoom 过去的 `.navigationTransition(.zoom)`，下滑回迷你条）；其余是 sheet（iPad 用 `.page` 大小）。打开时先只显示呼吸圆点，内容淡入；关闭走 presenting 方，不直接 dismiss。
- 标准布局（竖屏，从上到下，左右边距 28pt）：
  1. 顶部：左上 `chevron.down` 关闭钮（40pt 圆，白 0.14 底；仅全屏形态有）+ 顶部中央小抓手（36×5 胶囊，白 0.35）。
  2. **封面**：正方形撑满宽度（`aspectRatio(1)`），圆角 12，阴影（黑 0.35/半径 16/y14）；**暂停时缩到 0.84 倍**（弹簧动画）；是全页唯一的封面视图，用 `matchedGeometryEffect(id: "cover")` 在两种位置间移动——歌词/待播面板打开时它缩到标题旁 **64pt**（圆角 8）。
  3. **标题行**：歌名 `.title3.bold` 单行 + 歌手 `.title3` 灰色单行；右侧爱心 `FavoriteHeartButton`（22–24pt）+ **“…”菜单钮**（40pt 圆，白 0.16 底）。菜单内容：喜欢、歌曲信息、添加到歌单、查看歌手、查看专辑、播放 MV、选择歌词…、歌词时间…（仅同步歌词时）、简繁转换（仅中文歌词时）、在视频播放器中打开/渠道、跳过片头片尾（仅有声书）、播放速度（仅有声书，0.25–4×）、下载、重复播放选择器、**播放器样式选择器**、定时关闭、停止（红色）。
  4. **细进度条** `MusicScrubber`（MusicPlayerViews.swift:749）：平时 7pt、拖动时 12pt；白色填充（拖动时不透明度 1，平时 0.78），轨道白 0.22；下方左“已播”、右“-剩余”（`.caption2.semibold` 等宽数字）。拖动从起点跟随手指（不跳到落点），轻点才跳到落点；VoiceOver 可调（±10 秒）。
  5. **状态行**（高 26pt 固定）：失败文案（琥珀色）/“正在寻找最佳渠道…”/睡眠定时徽标；右侧**重复按钮**（Off 时是手绘的两个向右小箭头；All/One 时用系统符号），点按 Off→All→One 循环。
  6. **传输行**（高 84pt）：上一首 30pt / 播放-暂停 44pt（72pt 框，命中区内缩 14pt）/ 下一首 30pt；失败时中间变重试，解析中变大菊花。
  7. **音量条** `MusicVolumeSlider`：`speaker.fill` + 细条（7pt/拖动 12pt）+ `speaker.wave.3.fill`，高 40pt；背后藏一个 1×1 的 `MPVolumeView` 真正改系统音量。
  8. **底栏**（高 50pt，三等分）：**歌词** `quote.bubble` / **AirPlay**（`AVRoutePickerView`，白 0.6）/ **待播清单** `list.bullet`；选中态是白 0.9 圆底 + 有色图标。
  9. **背景**：封面模糊放大 + 缓慢呼吸 + 封面平均色线性渐变（上黑混合 0.2 → 下黑混合 0.62），0.6 秒动画；整页强制深色、前景白色。
- **横屏**（`verticalSizeClass == .compact`）：双列——左列封面满高，右列标题+控制；歌词/待播面板占右列。
- **面板**：歌词（`MusicNowPlayingLyrics`，MusicNowPlayingPanels.swift:10）或待播清单（`MusicUpNext`）**取代封面位置**，封面缩到标题旁。歌词面板：28pt 大字、当前行亮白、其余淡化、锚点在面板 30% 高度处、点行跳转、翻译在行下、底部“歌词来自 %@”；无歌词时原地显示空态。待播面板：标题“待播清单”+ 剩余数量 + 随机/重复胶囊开关；每行封面 44pt + 歌名/歌手 + 时长；长按可从队列删除；空态“没有待播歌曲”。
- **歌词页**（独立 sheet，`MusicLyricsView`）：标题=歌名；行 22pt、当前行加粗+逐字高亮（仅逐字歌词）、点行跳转、自动滚动居中、底部有“歌词时间…”调整条（±0.5 秒/复位）与“选择歌词…”按钮。

## 4. 音乐设置页 — MusicSettingsView（MusicPlayerViews.swift:544）+ MusicOnlineLyricsSettings.swift

- 外壳：`MusicSheet`（MusicPlayerViews.swift:656）→ iOS 是 `NavigationStack`，标题“音乐设置”、`.inline`、右上**“完成”**按钮。
- 区段顺序（iOS `Form`）：
  1. **音质** `Picker`：4 档——**无损优先 / 仅无损 / 高（320 kbps）/ 标准（128 kbps）**；脚注全文：“‘无损优先’在没有渠道提供无损音频时，会播放最好的有损版本并加以标注；‘仅无损’则停止播放。‘高’和‘标准’会让所有渠道提供 320 或 128 kbps 的有损音频，流量小得多。”
  2. **播放器样式** `MusicPlayerStyleSection`（MusicPlayerSkins.swift:267）：Picker（标准/玻璃/录音室/黑胶）；选玻璃时多出**浅色/深色玻璃 tint 滑块**（0–100%）；脚注：“正在播放的外观。也可以在歌曲的‘更多’菜单里切换。”+ Pro 提示（见第 6 节）。
  3. **播放渠道**：每个渠道一行 `Toggle`（名 + 副标题说明，如“咪咕 / 咪咕音乐”“念心 / 酷我音乐和网易云音乐”“VKeys / QQ 音乐”“GD音乐台 / 网易云音乐”“星海 / …”），需密钥的渠道在开关下方直接跟一个 `TextField` 填 key；脚注是订阅文件里的 notes（多段）。渠道列表来自订阅，不是写死的。
  4. **TTML 歌词** `MusicOnlineLyricsSection`（MusicOnlineLyricsSettings.swift:5）：开关“在线 TTML 歌词”+ 按钮“AMLL TTML DB 地址”（右侧值显示“AMLL 官方服务”或“自定义镜像”，点开镜像编辑器）+ 链接“AMLL TTML DB”（→ https://github.com/amll-dev/amll-ttml-db）；脚注两段：“自动从 AMLL TTML DB 获取逐字歌词，未找到匹配时使用原有歌词。手动导入和选择的歌词优先。/ 启用后，会向歌词提供方发送歌曲 ID。官方服务还可能接收歌曲标题以查找匹配歌词。”镜像编辑器：`TextField`“镜像地址”（须为含 `%s` 的 HTTPS 地址，`%p` 可选）+“保存”+“使用官方服务”。
  5. **洛雪音乐自定义源** `MusicLXSourcesSection`（MusicPlayerViews.swift:907）：每条 `Toggle`（名 + 副标题“版本 · QQ 音乐, 咪咕音乐, 酷我音乐”）+ 行内红色垃圾桶按钮；长按菜单：置顶 / 更新（仅有来源地址时）/ 删除；底部“音源地址”输入框 +“添加”按钮、“从文件添加…”按钮、状态消息行；脚注：“为洛雪音乐‘自定义源’编写的脚本，上面的通道之后才向它们要歌……映匣不自带任何源：只添加你信任的源。”+ 多于 1 条时补充“按从上到下的顺序询问，长按移到顶部。”
  6. **音乐扩展** `MusicExtensionsSection`：Listenify 格式 `.ext` 脚本，同样的地址/文件添加、开关、删除；脚注说明扩展的榜单和歌单会出现在音乐页、歌曲出现在搜索中。

## 5. 搜索页和歌单/专辑/艺人页

- **搜索**（`MusicView.content`，L265）：输入即搜（tvOS 除外，需提交）；结果上方先是**种类 chips**（歌曲/歌手/专辑/歌单），再是**筛选菜单行**（年代/流派/语言三选一菜单，仅当该种类可筛选时出现；选中后菜单显示所选值，末尾一个 × 清除全部）。结果：歌曲/歌手 → `MusicTrackRow` 列表；专辑/歌单 → `MusicCollectionRow` 列表。平台失败时顶部出现提示条（“%@ 没响应，因此这些结果来自其他曲库。”）。提交搜索时**直接命中自动播放**（`autoPlayQuery` + `directHit`）。空态/失败态：加载中菊花；失败 `ErrorState`（标题“无法搜索音乐”+ 重试）；筛选后无结果 →“没有匹配的结果”+“清除筛选”；无结果 →“没有匹配的歌曲 / 试试歌的全名，或加上歌手。”
- **歌曲行** `MusicTrackRow`（MusicView.swift:441）：封面 48pt（专辑页内改为序号）+ 歌名（当前播放的歌用 `Brand.accent` 紫色）+ “歌手 · 专辑”副标题 + 版本标签 pills + 当前播放波形标记 + 下载状态 + 已喜欢红心 + 右侧时长（等宽数字）。长按菜单：喜欢、下一首播放、添加到待播清单、添加到歌单、查看歌手、查看专辑、播放 MV、下载、导出、从最近播放/歌单中移除。
- **专辑/歌单页** `MusicCollectionView`（MusicView.swift:870）：头图 **150pt** 大封面 + 种类小字（“专辑”/“歌单”，紫色）+ 标题 `.title2.bold`（最多 2 行）+ 详情行（副标题 · N 首歌曲 · 年份 · 平台）+ 一排按钮：**播放**（醒目）/ **随机播放** / 下载 / 喜欢（仅图标）；曲目用带序号的 `MusicTrackRow`；下方如有 Apple Music 数据则附简介区。
- **艺人页** `MusicArtistView`（MusicView.swift:757）：小字“艺人”（紫色）+ Apple Music 艺人摘要（照片/简介/热门歌曲）+ 播放/随机播放按钮 + 歌曲行（用独立搜索模型搜该艺人名）。
- **我喜欢的歌曲** `MusicLikedView`：顶部搜索框 + 数量 + 播放/随机播放/添加到待播清单 + 歌曲行（行旁另有红心按钮）。
- **我的歌单** `MusicPlaylistsView`（MusicPlaylistViews.swift:94）：顶部“新建歌单”按钮；每行封面（自定义照片，否则第一首歌封面）+ 名 + “N 首歌曲”；歌名在建/改名时才弹框问。
- **下载** `MusicDownloadsView`：已下载歌曲页（可导出、查看缓存），首页有入口时才显示。

## 6. 主题/皮肤机制 — MusicPlayerSkins.swift:14 + MusicSkinAccess（L60）

- **4 套皮肤**（`MusicPlayerSkin`，`UserDefaults` 键 `music.playerSkin`）：**标准**（免费）、**玻璃**（Pro）、**录音室**（Pro）、**黑胶唱机**（免费）。切换入口三处：设置页 Picker、首页工具栏调色板菜单、歌曲“更多”菜单里的样式 Picker。
- **Pro 试用**（`MusicSkinAccess`，`freeTries = 3`）：非 Pro 每款 Pro 皮肤各有 **3 次免费试用**（按皮肤分别计数，`music.playerSkin.freeTriesUsed.<skin>`）；每次打开正在播放页用掉一次，同一次打开内切回已用过的样式不重复计；用完后自动回落到标准、选择被重置为标准，并弹出 **拒绝提示条** `MusicSkinRefusalToast`（顶部，锁图标 + 紫圆底，文案“玻璃和录音室样式仅限 Pro 会员使用。”+“你的 %@ 免费试用次数已用完。”，3.5 秒消失）。设置页脚注就是 `note`：“玻璃和录音室样式仅限 Pro 会员使用。\n剩余免费试用次数：玻璃 3\n录音室 3”（每款一行）。插件没有 Pro 会员体系：按映匣做成本地试用计数（无服务器），不要全放开——这是映匣功能的一部分。
- **标准**：见第 3 节（封面大图 + 封面平均色背景 + 细 scrubber + 底栏三钮）。
- **玻璃**（`MusicGlassPhone`，iPhone 竖屏）：封面铺满全屏并高斯模糊，其上浮一块**厚玻璃板**（宽 ≤560、高 420–620、圆角 34、贴近底部）：上半是透明玻璃（“正在播放”小字 + 歌名 26pt 粗体 + 歌手 16pt + 专辑/音质/失败/渠道信息行 + 待播下一首行）；下半是近黑面板（大号红色时间 40pt + 细 scrubber + 传输键 + 音量条 + 歌词 4 行）；顶部左关闭、右 AirPlay。设置里玻璃样式另有浅/深 tint 滑块。
- **录音室**（`MusicStudioPhone`，iPhone）：浅色（底 `#ECECF0`、墨 `#121212`、灰、红 `#EE3333`），**固定 390×812 设计稿等比缩放**。从上到下：顶栏（关闭/歌名+“歌手 — 专辑”/AirPlay/待播/菜单，均为 36pt 旋钮圆钮）→ **转盘**（296pt，封面在唱盘中央，拖动转盘快进）→ 大时间（58pt，分钟黑、秒灰）+ 右侧“Ends in/Next song in”→ **波形 + 歌词**（178pt 高，波形上有当前歌词行）→ 传输胶囊（上一首 56pt / 播放 68pt 黑圆 / 下一首 56pt）→ 随机播放与重复两张小卡片（红色开关 + 下一首歌名/重复模式）。
- **黑胶唱机**（`Turntable/MusicTurntableSkin.swift`，SceneKit + `turntable.glb` 3D 模型，后台线程加载）：3D 唱机 + 队列以**唱片套架子**形式在旁边；点唱片套把它拿到前面，再点一次播放（唱片从套里出来放到转盘上）；点唱盘 = 播放/暂停；下方一块玻璃面板放歌曲/位置/传输；面板三态（唱片架 / 歌词 / 都不显示，可记忆）；滑动会转动唱盘，所以禁止下滑关闭，只能用 chevron 关闭；深色、黑底。插件里 3D GLB 难以复用：先做 2D 唱机近似（转盘+唱片套架子+玻璃面板三态），并在 VERIFICATION 里写明与映匣 3D 版的差距。

## 移植约束（必须遵守）

- 映匣音乐依赖整套应用状态机（`Store` / `musicBrowse` / `musicSearch` / `MusicPlaybackSession` / `CloudMusic` 订阅）且目标 iOS 17+、大量 iOS 26 API（Liquid Glass、`.searchable` 胶囊、`tabViewBottomAccessory`、zoom 转场）。插件部署目标自 1.0.41 起也是 **iOS 17**（Jack 2026-12-08 17:01 HST 定：与映匣同目标；iOS 16 设备装不了插件；此前“不要为此升部署目标”的限制已被这条决定取代）：照搬时 iOS 26 API 仍要降级或替代（`tabViewBottomAccessory` 是 iOS 26，用 `safeAreaInset` 兜底；zoom 转场用 `fullScreenCover` 兜底），但 iOS 17 API 不再需要降级。
- YouTube 歌单直播、Spotify 匹配播放、六通道、LX、.ext、歌词、健康探测、预取、历史断点等已实现的功能全部保留，不得以“像映匣”为名删功能。YouTube 歌单入口保留在首页（映匣首页没有粘贴框：把粘贴入口做成首页顶部一个“导入外部歌单”行/卡片，点开再贴链接，不要占一个大输入框）。
- 先前 1.0.5–1.0.8 的 CI 教训继续有效：Linux 编不过插件目标，`plugin-ios` 才是准绳；自 1.0.41 起部署目标是 iOS 17，`navigationDestination(item:)` 与 `.onChange(of:initial:)` 可直接用；`ForEach` 非 Identifiable 元素要加 `id: \.self`；`await` 不能写在二元运算符后面；三元式里闭包类型推不出来时改 if/else + 显式标注闭包参数。
