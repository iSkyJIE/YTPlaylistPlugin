# 主页玻璃（1.0.12）—— 实施计划

Jack 2026-12-07 15:26–15:28 HST 明确：玻璃是指**主页**（按钮、框体），不是播放器。映匣的玻璃在主页上是它自己的 GlassKit 组件；iPhone 上行是素行，玻璃只在按钮 / chips / 卡片上。

来源：`jo32/tvbox-silicon`（GPL-3.0）`App/GlassKit.swift`、`App/MusicView.swift`，2026-12-07 重新拉取核实；规格见 `docs/YINGXIA-UI-SPEC.md` §1。

## 映匣规则（已核实）

- `GlassStyle`：`tint` / `isInteractive` / `isVisible`；`.regular`、`.identity`、`.tint(_:)`、`.interactive()`；iOS 26+ 时 `.glass` 返回 `Glass.regular`（+ tint / interactive）。
- `glassSurface(_:in:)`：iOS 26+ 且有 Liquid Glass 支持 → `.glassEffect(style.glass, in: shape)`；否则可见时 `shape.fill(.ultraThinMaterial)` + tint 覆盖；不可见时原样。
- `frostedSurface(in:)`：分片绘制的表面用 `.ultraThinMaterial`（真玻璃会照亮每一片的边缘）。
- `GlassGroup`：iOS 26+ 时 `GlassEffectContainer` 让相邻玻璃融合；之前是普通 group。
- `contentPanel(cornerRadius:)` = `glassSurface(.regular, in: RoundedRectangle(cornerRadius: max(cornerRadius, 14), style: .continuous))`。继续播放卡片用 `contentPanel(cornerRadius: 20)`。
- `glassRow()`：iPhone 上就是 `buttonStyle(.plain)`——**行是素行**，玻璃行只在 tvOS。`glassRowInsets()` 在 iPhone 上也是空操作。
- `FilterChipStyle`（iOS chips）：`.subheadline.weight(.semibold)`，横 12 / 纵 8，minHeight 44，`glassSurface(selected ? .regular.tint(Brand.accent).interactive() : .regular.interactive(), in: Capsule())`，选中时白字、平时主色字，按压 0.8。
- `ChromeButtonStyle`（iOS 44pt 玻璃圆钮）：`.font(.headline)`，44×44，`playerSurface(.regular.interactive(), in: Circle())`。播放器里字是白色；主页工具栏按钮在页面上，前景用 `.primary`（深浅都可读）。
- `ContentControlStyle`（iOS 胶囊操作钮）：`.subheadline.weight(.semibold)`，横 14 / 纵 10，minHeight 44，iOS 26+ 时玻璃（醒目：accent tint；普通：regular），之前是平色填充（醒目：accent 实色；普通：`Color.primary.opacity(0.08)`）。
- 种类 chips 行包 `GlassGroup(spacing: 8)`；筛选菜单的叉号重置钮是 38×38 `.glassSurface(.regular, in: Circle())`。
- 工具栏本身（调色板 + 设置）映匣没加玻璃修饰——iOS 26 上系统工具栏自带玻璃；本插件宿主工具栏没给玻璃，所以这里按 `ChromeButtonStyle` 显式加 44pt 玻璃圆。

## 已完成：Sources/YTPlaylistPlugin/GlassKit.swift（新建）

按上述规则移植，适配 iOS 16 目标（所有 iOS 26 API 都在 `#available(iOS 26, *)` 后；无 `LiquidGlassSupport.current` 开关，iOS 26 上玻璃恒开）。含：

- `GlassStyle`（regular / identity / tint / interactive / iOS 26 `glass`）
- `GlassGroup`（iOS 26+ `GlassEffectContainer`，否则普通 group）
- `View.glassSurface(_:in:)`、`frostedSurface(in:)`、`contentPanel(cornerRadius:)`、`glassRow()`（即 `.plain`，只记录“素行就是映匣行为”）、`glassCircleButton()`（44pt 玻璃圆，`.primary` 前景）
- `GlassChipStyle(selected:tint:)`（FilterChipStyle 移植；tint 默认 `.accentColor`，即现有选中色）
- `GlassButtonStyle(prominent:tint:)`（ContentControlStyle 非 large 版移植；玻璃用 `glassSurface`，iOS 26 以下也是 ultraThinMaterial——按任务规则，不用映匣 `glassOrFill` 的平色兜底）

另：`scripts/gen-xcodeproj.py` 的 `PLUGIN_FILES` 末尾已加 `"GlassKit.swift"`，`project.pbxproj` 已重新生成（新 id 0x58，无冲突，生成器断言通过）。

本地验证（2026-12-07）：`swift build` 干净；`swift test` 324 测、10 跳过、0 失败；`scripts/check-project.py` 全过；`swiftc -parse GlassKit.swift` 干净（仅缺 iOS 模块的预期噪音）。插件目标只能由 CI 的 `plugin-ios` 编——`GlassEffectContainer` / `glassEffect` / `Glass` 都是 iOS 26 SDK 符号，`#available` 守住了 iOS 16 部署目标，但本地 Linux 验不了。

## 待应用：YTPlaylistHomeView.swift 精确改动（须家长确认后动手）

行号以当前 HEAD（1.0.11，`53100be` + `7d24042` 修复）为准。只改下面列出的位置；其余不动。

### E1 — 工具栏：调色板菜单改 44pt 玻璃圆（L622–641 `styleMenu`）

现状：

```swift
private var styleMenu: some View {
    Menu {
        ForEach(PlayerStyle.allCases, id: \.self) { style in
            ...
        }
    } label: {
        Label(L.string("settings.playerStyle"), systemImage: "paintpalette")
    }
}
```

改成：label 加 `.labelStyle(.iconOnly)` + `.glassCircleButton()`：

```swift
    } label: {
        Label(L.string("settings.playerStyle"), systemImage: "paintpalette")
            .labelStyle(.iconOnly)
            .glassCircleButton()
    }
```

菜单内容不动。`.labelStyle(.iconOnly)` 是保险：工具栏默认就是只显图标，显式声明防标题文字漏出来。

### E2 — 工具栏：设置按钮改 44pt 玻璃圆（L564–573）

现状：

```swift
ToolbarItem(placement: .primaryAction) {
    Button {
        showSettings = true
    } label: {
        Label(L.string("home.musicSettings"), systemImage: "slider.horizontal.3")
    }
    .accessibilityLabel(L.string("home.musicSettings"))
}
```

改成：label 加 `.labelStyle(.iconOnly)` + `.glassCircleButton()`：

```swift
    } label: {
        Label(L.string("home.musicSettings"), systemImage: "slider.horizontal.3")
            .labelStyle(.iconOnly)
            .glassCircleButton()
    }
```

`.accessibilityLabel` 保留。

### E3 — 最近搜索 chips 改玻璃胶囊（L676–690 `recentSearchChips`）

现状：

```swift
Button {
    searchQuery = query
    submitHomeSearch()
} label: {
    Text(query)
        .font(.subheadline)
        .padding(.horizontal, 12)
        .padding(.vertical, 6)
        .background(Color.secondary.opacity(0.15))
        .clipShape(Capsule())
}
.buttonStyle(.plain)
```

改成（字号/边距/玻璃由 `GlassChipStyle` 给，label 只剩文字；行首包 `GlassGroup` 见 E3b）：

```swift
Button {
    searchQuery = query
    submitHomeSearch()
} label: {
    Text(query)
}
.buttonStyle(GlassChipStyle(selected: false))
```

E3b：`recentSearchChips` 里的 `HStack(spacing: 8)` 外包一层 `GlassGroup(spacing: 8)`（映匣种类 chips 行的做法，相邻玻璃在 iOS 26 上融合）：

```swift
ScrollView(.horizontal, showsIndicators: false) {
    GlassGroup(spacing: 8) {
        HStack(spacing: 8) {
            ...
        }
    }
}
```

### E4 — 继续播放卡片改玻璃面板（L890–891 `continueCard`）

现状：

```swift
.padding(14)
.background(Color.secondary.opacity(0.12))
.clipShape(RoundedRectangle(cornerRadius: 20))
```

改成（映匣 `contentPanel(cornerRadius: 20)`；`.buttonStyle(.plain)` 在 L893 保留，即映匣 `panelCardButton` 在 iOS 上的行为）：

```swift
.padding(14)
.contentPanel(cornerRadius: 20)
```

卡片内 67pt 封面、三行文字、紫色 `play.circle.fill`（29pt）全部不动。

### E5 — 空态“音乐设置”按钮改玻璃胶囊（L997–1000 `emptyState`）

现状：

```swift
Button(L.string("home.musicSettings")) {
    showSettings = true
}
.buttonStyle(.bordered)
```

改成：

```swift
Button(L.string("home.musicSettings")) {
    showSettings = true
}
.buttonStyle(GlassButtonStyle())
```

非醒目（普通玻璃胶囊）。`.bordered` 的系统 tint 胶囊是本页最显眼的自创平色按钮，映匣空态按钮走 `controlButton`。

### E6 — 最近播放“清空”文字钮改玻璃胶囊（L905–910 `recentSection`）

现状：

```swift
Button(L.string("home.clear")) {
    Task { await viewModel.clearHistory() }
}
.font(.subheadline)
```

改成（映匣标题行“清空”用 `.controlButton()`）：

```swift
Button(L.string("home.clear")) {
    Task { await viewModel.clearHistory() }
}
.buttonStyle(GlassButtonStyle())
```

`.font(.subheadline)` 由 style 提供，删掉。

### E7 — TrackListView 工具栏：刷新 + 全部播放改 44pt 玻璃圆（L1269–1285）

现状：两个 `ToolbarItem(placement: .primaryAction)`，label 是裸 `Label(...)`。

改成：每个 label 加 `.labelStyle(.iconOnly)` + `.glassCircleButton()`：

```swift
ToolbarItem(placement: .primaryAction) {
    Button {
        Task { await viewModel.refresh(currentPlaylist) }
    } label: {
        Label(L.string("home.refresh"), systemImage: "arrow.clockwise")
            .labelStyle(.iconOnly)
            .glassCircleButton()
    }
}
ToolbarItem(placement: .primaryAction) {
    Button {
        player.play(playlist: currentPlaylist, at: 0)
    } label: {
        Label(L.string("tracklist.playAll"), systemImage: "play.fill")
            .labelStyle(.iconOnly)
            .glassCircleButton()
    }
}
```

## 待应用：MusicSearchView.swift 精确改动（第二文件，同批）

搜索页的种类 chips / 平台 chips / 筛选菜单是主页玻璃范围的另一半（映匣同款 `FilterChipStyle` + `FilterChipLabel`）。行号以当前 HEAD 为准。

### S1 — 种类 chips 改玻璃胶囊（L360–380 `kindChipsSection`）

现状：label 带 `.font(.subheadline)`、`.padding(.horizontal, 12)`、`.padding(.vertical, 6)`、`.background(selected ? Color.accentColor : Color.secondary.opacity(0.15))`、`.foregroundStyle(...)`、`.clipShape(Capsule())`，外层 `.buttonStyle(.plain)`。

改成：

```swift
ForEach(SearchKind.allCases, id: \.self) { kind in
    Button {
        selectedKind = kind
    } label: {
        Text(kind.title())
    }
    .buttonStyle(GlassChipStyle(selected: selectedKind == kind))
}
```

并在 `HStack(spacing: 8)` 外包 `GlassGroup(spacing: 8)`（同 E3b）。

### S2 — 平台 chips 改玻璃胶囊（L395–410 `filterSection`）

同 S1 的替换，条件换成 `selectedPlatforms.contains(platform)`：

```swift
.buttonStyle(GlassChipStyle(selected: selectedPlatforms.contains(platform)))
```

label 只剩 `Text(L.platformName(platform))`。同样包 `GlassGroup(spacing: 8)`。

### S3 — 筛选菜单 label 改玻璃胶囊（L471–480 `filterMenuLabel`）

现状：

```swift
private func filterMenuLabel(title: String, selected: String?) -> some View {
    Text(selected ?? title)
        .font(.subheadline)
        .padding(.horizontal, 12)
        .padding(.vertical, 6)
        .background(selected == nil ? Color.secondary.opacity(0.15) : Color.accentColor.opacity(0.15))
        .foregroundStyle(selected == nil ? .primary : Color.accentColor)
        .clipShape(Capsule())
}
```

改成（选中时 accent tint 玻璃 + 白字；未选时普通玻璃 + 主色字，与 S1/S2 一致；边距按 chips 规格改为纵 8 并加 minHeight 44）：

```swift
private func filterMenuLabel(title: String, selected: String?) -> some View {
    Text(selected ?? title)
        .font(.subheadline.weight(.semibold))
        .foregroundStyle(selected == nil ? .primary : .white)
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
        .frame(minHeight: 44)
        .glassSurface(selected == nil ? .regular.interactive() : .regular.tint(.accentColor).interactive(), in: Capsule())
}
```

调用处的三个 `Menu`（年代/流派/语言）不动；现状三个 Menu 均无显式 `.buttonStyle` / `.menuStyle`（已核对），保持现状（Menu label 不是 Button，ButtonStyle 不适用）。

### S4 — 清除筛选叉号改 38pt 玻璃圆（L453–462）

现状：

```swift
Button {
    clearFilters()
} label: {
    Image(systemName: "xmark.circle.fill")
        .foregroundStyle(.secondary)
}
.buttonStyle(.plain)
.accessibilityLabel(L.string("search.filter.clearAll"))
```

改成（映匣筛选行叉号：38×38 `.glassSurface(.regular, in: Circle())`）：

```swift
Button {
    clearFilters()
} label: {
    Image(systemName: "xmark")
        .frame(width: 38, height: 38)
        .glassSurface(.regular, in: Circle())
}
.buttonStyle(.plain)
.accessibilityLabel(L.string("search.filter.clearAll"))
```

### S5 — 搜索页最近搜索 chips 改玻璃胶囊（L231–241）

与 E3 同款替换：label 只剩 `Text(recent)`，外层 `.buttonStyle(GlassChipStyle(selected: false))`，`HStack` 外包 `GlassGroup(spacing: 8)`。

## 明确不动（已核对）

- **行全部素行**：`homeLinkRow`（喜欢/收藏/歌单/下载，L766/780/794/808 的 `.buttonStyle(.plain)` 已是映匣行为）、`importRow`（L669 `.plain`，无填充）、`historyRow`、`HistoryAllView` 行、`MyPlaylistsView` 行、`TrackListView` 行、`recentSection` 的“查看全部”行（L937 `.plain`）。这些行本身没有任何平色填充，不加玻璃。
- **封面占位填充**：所有 `Color.secondary.opacity(0.2)` 的 `AsyncImage` placeholder / `music.note` 占位（HomeView L861/868、949/956、1046/1053、1106/1113、1295/1302、1370/1381；MusicSearchView L872/879、917、962、1052、1059、1080 同理）是图片占位，不是按钮/框体填充，不动。
- **迷你条 `PlayerBar`**（L1356 起）：任务明确排除；已有 `.ultraThinMaterial` 胶囊，不动。
- **播放器皮肤**（`MusicPlayerSkins.swift`）与正在播放页（`NowPlayingView.swift`）：任务明确排除，不动。
- **导入 sheet 内的按钮**：Form 里的“粘贴 / 添加”与工具栏 `.cancellationAction`“完成”文字钮（L738）是系统表单样式，不在主页玻璃范围，不动。
- **搜索框**：`.searchable` 是系统导航栏搜索框，iOS 26 上系统自带玻璃胶囊，不自绘。
- **`glassPill()` 未移植**：映匣的 `glassPill` 是 tvOS 专用（`TVChipStyle`）；iOS chips 用 `FilterChipStyle`，已按 `GlassChipStyle` 移植。
- **`glassOrFill` 未移植**：映匣 `ContentControlStyle` 在 iOS 26 以下用平色填充；按任务规则，本移植的胶囊钮在所有版本都用 `glassSurface`（iOS 26 以下 ultraThinMaterial），所以不需要 `glassOrFill`。
- **`LiquidGlassSupport.current` 未移植**：映匣的开关；本插件 iOS 26 上玻璃恒开。

## 家长待办（应用改动时）

1. 按 E1–E7、S1–S5 应用改动（只改这两个文件，不动 GlassKit.swift 之外的文件）。
2. 版本号升 1.0.12（三处：`manifest.json`、`GnoixPlugin-Info.plist`、`YTPlaylistModule.swift` 描述符）+ `README.md` / `BUILD_LOG.md` / `VERIFICATION.md` 记一笔。
3. 本地验证：`swift build`、`swift test`、`python3 scripts/check-project.py`、`swiftc -parse` 改动的两个文件。
4. 按 blob-SHA 差量法上传，跑 CI（`plugin-ios` 为准），验包后发 Jack 验收：工具栏两钮是玻璃圆、chips 是玻璃胶囊、继续卡片是玻璃面板、空态与清空钮是玻璃胶囊、行仍是素行；迷你条与播放器皮肤不在本次验收范围。
