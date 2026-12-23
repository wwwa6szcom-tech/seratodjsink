import SwiftUI
import AppKit
import ShadyCore

@main
@MainActor
struct ShadySkinApp: App {
    @StateObject private var model = StudioModel()

    var body: some Scene {
        WindowGroup("DJ NB · 一款牛逼惨的助手") {
            StudioView(model: model)
                .frame(minWidth: 1000, minHeight: 700)
                .preferredColorScheme(.dark)
        }
        .defaultSize(width: 1220, height: 790)
        .windowResizability(.contentMinSize)
        .commands {
            CommandGroup(replacing: .saveItem) {
                Button("保存主题 / Save Theme") { model.save() }.keyboardShortcut("s")
                Button("导出主题 / Export Theme") { model.exportTheme() }.keyboardShortcut("e", modifiers: [.command, .shift])
            }
        }
    }
}

private enum StudioPage: String, CaseIterable {
    case home, nativeSkin, editor, flow, compatibility, history
    var icon: String {
        switch self {
        case .home: return "rectangle.grid.2x2"
        case .nativeSkin: return "paintbrush.pointed"
        case .editor: return "slider.horizontal.3"
        case .history: return "clock.arrow.circlepath"
        case .compatibility: return "checkmark.shield"
        case .flow: return "waveform.path"
        }
    }
}

@MainActor
struct StudioView: View {
    @ObservedObject var model: StudioModel
    @StateObject private var flowLauncher = FlowLauncher()
    @AppStorage("englishLanguage") private var english = false
    @State private var selected: Region = .workspace
    @State private var page: StudioPage = .home

    private let panel = Color(red: 0.085, green: 0.086, blue: 0.102)
    private let canvas = Color(red: 0.046, green: 0.047, blue: 0.058)
    private let red = Color(red: 0.96, green: 0.24, blue: 0.30)
    private let subtleLine = Color.white.opacity(0.10)

    var body: some View {
        HStack(spacing: 0) {
            sidebar
            VStack(spacing: 0) {
                toolbar
                Divider()
                switch page {
                case .home: home
                case .nativeSkin: NativeSkinPanel(english: english)
                case .editor: editor
                case .history: history
                case .compatibility: compatibility
                case .flow: FlowModuleView(launcher: flowLauncher, english: english)
                }
                Divider()
                statusBar
            }.frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .background(canvas)
        .alert(t("还原默认主题？", "Restore studio defaults?"), isPresented: $model.showingReset) {
            Button(t("取消", "Cancel"), role: .cancel) {}
            Button(t("还原", "Restore"), role: .destructive) { model.reset() }
        } message: {
            Text(t("当前主题（含未保存的编辑）会先备份。此操作仅还原 DJ NB 主题模块，不会修改 Serato。",
                   "The current theme, including unsaved edits, is backed up first. Only the DJ NB theme studio is restored; Serato is unchanged."))
        }
        .alert(t("恢复历史主题？", "Restore this backup?"), isPresented: $model.showingRestore, presenting: model.selectedBackup) { backup in
            Button(t("取消", "Cancel"), role: .cancel) {}
            Button(t("恢复", "Restore")) { model.restore(backup) }
        } message: { _ in
            Text(t("当前主题会先备份，随后载入所选历史版本。", "Your current theme is backed up before the selected version is loaded."))
        }
    }

    private func t(_ zh: String, _ en: String) -> String { english ? en : zh }

    private func regionName(_ region: Region) -> String {
        switch region {
        case .workspace: return t("整体背景", "Workspace")
        case .leftDeck: return t("左 Deck 背景", "Left deck")
        case .waveform: return t("波形背景", "Waveform")
        case .rightDeck: return t("右 Deck 背景", "Right deck")
        case .crates: return t("Crates 背景", "Crates")
        case .library: return t("列表背景", "Track list")
        case .leftVinyl: return t("左唱片", "Left vinyl")
        case .rightVinyl: return t("右唱片", "Right vinyl")
        }
    }

    private func regionIcon(_ region: Region) -> String {
        switch region {
        case .workspace: return "rectangle.inset.filled"
        case .leftDeck, .rightDeck: return "rectangle"
        case .waveform: return "waveform"
        case .crates: return "folder"
        case .library: return "list.bullet"
        case .leftVinyl, .rightVinyl: return "opticaldisc"
        }
    }

    private func pageName(_ p: StudioPage) -> String {
        switch p {
        case .home: return t("工作台", "Workspace")
        case .nativeSkin: return t("SKIN · 原生换肤", "SKIN · Native skin")
        case .editor: return t("独立主题预览", "Independent preview")
        case .history: return t("备份与还原", "Backup & restore")
        case .compatibility: return t("Serato 安装检测", "Serato installation")
        case .flow: return t("FLOW · 智能选曲", "FLOW · Smart mixing")
        }
    }

    private var sidebar: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 10) {
                ZStack {
                    RoundedRectangle(cornerRadius: 11).fill(red)
                    Image(systemName: "waveform").font(.system(size: 22, weight: .bold)).foregroundStyle(.white)
                }.frame(width: 38, height: 38)
                VStack(alignment: .leading, spacing: 2) {
                    Text("DJ NB").font(.system(size: 23, weight: .black, design: .monospaced))
                    Text("SKIN / FLOW").font(.system(size: 9, weight: .bold, design: .monospaced))
                        .tracking(2).foregroundStyle(.secondary)
                }
            }.padding(.bottom, 9)
            Divider()
            Text(t("演出工作台", "PERFORMANCE"))
                .font(.system(size: 10, weight: .heavy, design: .monospaced))
                .foregroundStyle(.secondary).padding(.horizontal, 8)
            ForEach([StudioPage.home, .nativeSkin, .editor, .flow], id: \.self) { p in navItem(p) }
            Divider().padding(.vertical, 3)
            Text(t("系统与安全", "SYSTEM & SAFETY"))
                .font(.system(size: 10, weight: .heavy, design: .monospaced))
                .foregroundStyle(.secondary).padding(.horizontal, 8)
            ForEach([StudioPage.compatibility, .history], id: \.self) { p in navItem(p) }
            Spacer(minLength: 10)
            VStack(alignment: .leading, spacing: 7) {
                HStack(spacing: 6) {
                    Image(systemName: "shield.lefthalf.filled").foregroundStyle(.secondary)
                    Text(t("原生仅已准备布局", "Prepared layouts only"))
                        .font(.caption.weight(.semibold))
                }.foregroundStyle(.orange)
                Text(t("独立预览不修改 Serato", "Studio preview does not modify Serato"))
                    .font(.system(size: 10)).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .padding(10)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(canvas, in: RoundedRectangle(cornerRadius: 7))
            Text(t("语言", "Language")).font(.caption).foregroundStyle(.secondary)
            Picker(t("语言", "Language"), selection: $english) {
                Text("简体中文").tag(false)
                Text("English").tag(true)
            }.labelsHidden()
            Text("v0.2.0-alpha  /  MIT").font(.system(size: 10, design: .monospaced)).foregroundStyle(.secondary)
        }
        .padding(15)
        .frame(width: 202)
        .frame(maxHeight: .infinity, alignment: .topLeading)
        .background(panel)
        .overlay(alignment: .trailing) { Rectangle().fill(subtleLine).frame(width: 1) }
    }

    private func navItem(_ p: StudioPage) -> some View {
        Button { page = p } label: {
            HStack(spacing: 10) {
                Rectangle().fill(page == p ? red : Color.clear).frame(width: 3)
                Image(systemName: p.icon).font(.system(size: 15)).frame(width: 18)
                Text(pageName(p)).font(.system(size: 12, weight: page == p ? .bold : .medium))
                    .lineLimit(1)
                Spacer(minLength: 0)
            }
            .padding(.vertical, 12).padding(.trailing, 7)
            .contentShape(Rectangle())
            .foregroundStyle(page == p ? Color.white : Color.secondary)
            .background(page == p ? red.opacity(0.16) : .clear, in: RoundedRectangle(cornerRadius: 6))
        }.buttonStyle(.plain)
    }

    private var toolbar: some View {
        HStack(spacing: 12) {
            VStack(alignment: .leading, spacing: 4) {
                Text(pageName(page)).font(.system(size: 21, weight: .bold))
                Text(pageSubtitle).font(.caption).foregroundStyle(.secondary)
                    .lineLimit(2)
            }
            Spacer()
            if page == .editor {
                Button(t("导入", "Import")) { model.importTheme() }.buttonStyle(.bordered)
                Button(t("导出", "Export")) { model.exportTheme() }.buttonStyle(.bordered)
                Button { model.save() } label: {
                    Label(t("保存到工作室", "Save to studio"), systemImage: "square.and.arrow.down")
                }.buttonStyle(.borderedProminent).tint(red)
                 .disabled(!model.isDirty)
            } else {
                statusPill(t("本地工具", "LOCAL"), icon: "internaldrive", color: .secondary)
            }
        }
        .padding(.horizontal, 24).padding(.vertical, 15)
        .background(panel)
    }

    private var pageSubtitle: String {
        switch page {
        case .home: return t("原生布局换肤、主题预览与智能选曲", "Native layout skin, theme preview and smart mixing")
        case .nativeSkin: return t("Serato DJ Pro 4.0.0 · 仅已准备布局", "Serato DJ Pro 4.0.0 · prepared layouts only")
        case .editor: return t("独立视觉预览 · 不修改 Serato", "Independent visual preview · Serato unchanged")
        case .flow: return t("本地曲库分析与衔接推荐", "Local library analysis and transition suggestions")
        case .compatibility: return t("Serato DJ Pro 4.x · 只读兼容性诊断", "Serato DJ Pro 4.x · read-only inspection")
        case .history: return t("管理工作室主题历史与还原", "Manage studio theme backups")
        }
    }

    private func statusPill(_ title: String, icon: String, color: Color) -> some View {
        Label(title, systemImage: icon)
            .font(.system(size: 11, weight: .semibold))
            .foregroundStyle(color)
            .padding(.horizontal, 9).padding(.vertical, 6)
            .background(color.opacity(0.10), in: RoundedRectangle(cornerRadius: 5))
    }

    private var home: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                VStack(alignment: .leading, spacing: 8) {
                    Text("DJ NB / CONTROL ROOM")
                        .font(.system(size: 11, weight: .heavy, design: .monospaced))
                        .tracking(2).foregroundStyle(red)
                    Text(t("你的 DJ 工作台", "Your DJ workspace"))
                        .font(.system(size: 32, weight: .black))
                    Text(t("安排主题、准备曲库，找到下一首歌。", "Design themes, prepare your library and find the next track."))
                        .font(.subheadline).foregroundStyle(.secondary)
                }
                .padding(24)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(
                    LinearGradient(colors: [red.opacity(0.14), panel, panel], startPoint: .topLeading, endPoint: .bottomTrailing),
                    in: RoundedRectangle(cornerRadius: 12)
                )
                .overlay(RoundedRectangle(cornerRadius: 12).strokeBorder(subtleLine))

                HStack(alignment: .top, spacing: 13) {
                    moduleCard(
                        code: "01 / SKIN",
                        title: t("原生换肤", "Native skin"),
                        icon: "opticaldisc",
                        description: t("检测已准备的 4.0.0 布局，替换整体背景或实验性共用唱盘并备份。独立主题预览是另一模块。",
                                       "Detect a prepared 4.0.0 layout, replace the whole background or experimental shared platter with backup. Studio preview is separate."),
                        state: t("仅限已准备布局", "Prepared layout only"),
                        stateIcon: "exclamationmark.triangle", stateColor: .orange,
                        action: t("进入原生换肤", "Open native skin"), target: .nativeSkin
                    )
                    moduleCard(
                        code: "02 / FLOW",
                        title: t("智能选曲", "Smart mixing"),
                        icon: "waveform.path",
                        description: t("扫描曲库，启用音频与离线 AI 分析，进入演出推荐窗口或紧凑浮窗。历史监听为实验功能。",
                                       "Scan your library, enable audio and offline AI analysis, and enter the mixing window or compact live popover. History monitoring is experimental."),
                        state: flowLauncher.running ? t("选曲窗口运行中", "Mixing window running") : t("准备启动", "Ready to launch"),
                        stateIcon: flowLauncher.running ? "circle.fill" : "arrow.up.right.square",
                        stateColor: flowLauncher.running ? .green : .secondary,
                        action: t("进入智能选曲", "Open smart mixing"), target: .flow
                    )
                }

                VStack(alignment: .leading, spacing: 12) {
                    Text(t("设备与安全", "Device & safety")).font(.headline)
                    HStack(spacing: 14) {
                        safetyTile(
                            icon: "checkmark.shield",
                            title: t("Serato 安装检测", "Serato installation"),
                            detail: model.inspection.map { "Serato DJ Pro " + $0.version } ?? t("尚未检测安装", "Installation not checked"),
                            action: t("检查", "Inspect")
                        ) { page = .compatibility }
                        safetyTile(
                            icon: "archivebox",
                            title: t("本地主题备份", "Local theme backups"),
                            detail: "\(model.backups.count)" + t(" 个历史版本", " saved versions"),
                            action: t("管理", "Manage")
                        ) { page = .history }
                    }
                    Text(t("重要：原生换肤只修改已准备布局的图片，不准备新安装。独立主题工作室仅预览。原生图片还原和工作室主题还原分别管理。",
                           "Important: native skin replaces images in a prepared layout only, not a fresh installation. The studio is preview-only. Native image restore and studio theme restore are separate."))
                        .font(.caption).foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .padding(17)
                .background(panel, in: RoundedRectangle(cornerRadius: 10))
                .overlay(RoundedRectangle(cornerRadius: 10).strokeBorder(subtleLine))
            }.padding(24).frame(maxWidth: 1100, alignment: .leading)
             .frame(maxWidth: .infinity, alignment: .center)
        }
    }

    private func moduleCard(code: String, title: String, icon: String, description: String,
                            state: String, stateIcon: String, stateColor: Color, action: String,
                            target: StudioPage) -> some View {
        VStack(alignment: .leading, spacing: 13) {
            HStack {
                Text(code).font(.system(size: 11, weight: .bold, design: .monospaced)).tracking(2).foregroundStyle(red)
                Spacer()
                Image(systemName: icon).font(.system(size: 26, weight: .semibold)).foregroundStyle(red)
            }
            Text(title).font(.title2.bold())
            Text(description).font(.subheadline).foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
                .frame(minHeight: 52, alignment: .topLeading)
            statusPill(state, icon: stateIcon, color: stateColor)
            Button { page = target } label: {
                HStack {
                    Text(action).fontWeight(.semibold)
                    Spacer()
                    Image(systemName: "arrow.right")
                }.frame(maxWidth: .infinity).padding(5)
            }.buttonStyle(.borderedProminent).tint(red)
        }
        .padding(18).frame(maxWidth: .infinity, alignment: .topLeading)
        .background(panel, in: RoundedRectangle(cornerRadius: 10))
        .overlay(RoundedRectangle(cornerRadius: 10).strokeBorder(subtleLine))
    }

    private func safetyTile(icon: String, title: String, detail: String, action: String,
                            perform: @escaping () -> Void) -> some View {
        HStack(spacing: 9) {
            Image(systemName: icon).font(.system(size: 17, weight: .semibold)).foregroundStyle(red)
            VStack(alignment: .leading, spacing: 3) {
                Text(title).font(.subheadline.weight(.semibold))
                Text(detail).font(.caption).foregroundStyle(.secondary).lineLimit(2)
            }
            Spacer(minLength: 5)
            Button(action, action: perform).buttonStyle(.bordered)
        }
        .padding(12).frame(maxWidth: .infinity, alignment: .leading)
        .background(canvas, in: RoundedRectangle(cornerRadius: 7))
    }

    private var editor: some View {
        HStack(alignment: .top, spacing: 0) {
            ScrollView {
                VStack(alignment: .leading, spacing: 15) {
                    HStack {
                        Text(t("01 / 视觉模拟", "01 / VISUAL SIMULATION"))
                            .font(.system(size: 11, weight: .heavy, design: .monospaced)).tracking(1)
                        Spacer()
                        statusPill(t("独立预览", "PREVIEW ONLY"), icon: "eye", color: .orange)
                    }
                    StudioPreview(theme: model.theme, english: english)
                    HStack {
                        Image(systemName: "info.circle").foregroundStyle(.orange)
                        Text(t("此处展示独立模拟，不是 Serato 实际界面。保存不会应用原生换肤。",
                               "This is an independent simulation, not the Serato interface. Saving does not apply a native skin."))
                            .fixedSize(horizontal: false, vertical: true)
                        Spacer(minLength: 0)
                    }.font(.caption).foregroundStyle(.secondary)
                        .padding(11).background(panel, in: RoundedRectangle(cornerRadius: 7))
                    Text(t("02 / 背景区域", "02 / BACKGROUND REGIONS"))
                       .font(.system(size: 11, weight: .heavy, design: .monospaced)).tracking(1)
                    LazyVGrid(columns: [GridItem(.adaptive(minimum: 130), spacing: 8)], spacing: 8) {
                        ForEach(Region.allCases.filter { !$0.isVinyl }) { region in regionTile(region) }
                    }
                    Text(t("03 / 双唱盘图片", "03 / DUAL RECORD ARTWORK")).font(.system(size: 11, weight: .heavy, design: .monospaced)).tracking(1)
                    HStack(spacing: 8) { regionTile(.leftVinyl); regionTile(.rightVinyl) }
                    Toggle(t("旋转预览（模拟）", "Animate records (simulation)"), isOn: $model.theme.rotateVinyl)
                        .toggleStyle(.switch).tint(red)
                        .font(.caption)
                }.padding(20)
            }.frame(minWidth: 470)
            Divider()
            ScrollView {
                VStack(alignment: .leading, spacing: 18) {
                    Text(t("主题属性", "Theme properties")).font(.system(size: 16, weight: .bold))
                    Text(t("主题名称", "Theme name")).font(.caption).foregroundStyle(.secondary)
                    TextField(t("输入名称", "Theme name"), text: $model.theme.name)
                    HStack {
                        Text(t("强调色", "Accent"))
                        Spacer()
                        ColorPicker(t("强调色", "Accent"), selection: Binding(
                            get: { Color(themeHex: model.theme.accentHex) },
                            set: { if let hex = $0.themeHex { model.theme.accentHex = hex } }
                        ), supportsOpacity: false).labelsHidden()
                    }
                    Divider()
                    Text(t("当前编辑区域", "SELECTED REGION")).font(.system(size: 10, weight: .heavy, design: .monospaced)).tracking(1).foregroundStyle(.secondary)
                    Label(regionName(selected), systemImage: regionIcon(selected)).font(.headline).foregroundStyle(red)
                    if selected.isVinyl {
                        Text(t("上传整张唱片图，包含中心圆标。", "Upload a full record, including the center label."))
                            .font(.caption).foregroundStyle(.secondary)
                    }
                    GeometryReader { geo in
                        ZStack {
                            RoundedRectangle(cornerRadius: 8).fill(.black.opacity(0.5))
                            if model.theme[selected] != nil {
                                ArtworkLayer(artwork: model.theme[selected])
                                    .clipShape(RoundedRectangle(cornerRadius: 8))
                            } else {
                                Image(systemName: regionIcon(selected)).font(.system(size: 32)).foregroundStyle(.secondary)
                            }
                        }.frame(width: geo.size.width, height: geo.size.height)
                    }.frame(height: 122)
                    Button { model.chooseArtwork(selected) } label: {
                        Label(t("选择图片…", "Choose image…"), systemImage: "photo.badge.plus").frame(maxWidth: .infinity)
                    }.buttonStyle(.borderedProminent).tint(red)
                    if model.theme[selected] != nil {
                        slider(t("透明度", "Opacity"), \.opacity, 0...1, percent: true)
                        slider(t("缩放", "Zoom"), \.zoom, 1...3, percent: true)
                        slider(t("水平位置", "Horizontal"), \.x, -1...1)
                        slider(t("垂直位置", "Vertical"), \.y, -1...1)
                        Button(t("清除此区域图片", "Clear region image"), role: .destructive) { model.theme[selected] = nil }
                    }
                    Text(t("图片将缩小到最长边 1600 像素并转换为 PNG；主题使用本地文件保存。",
                           "Images are resized to a maximum 1600 px edge and converted to PNG; themes are saved locally."))
                        .font(.caption).foregroundStyle(.secondary)
                    Divider()
                    Button { model.showingReset = true } label: {
                        Label(t("一键还原默认主题", "Restore studio defaults"), systemImage: "arrow.counterclockwise").frame(maxWidth: .infinity)
                    }.buttonStyle(.bordered)
                    Text(t("仅恢复 DJ NB 编辑器默认主题，不会改动 Serato。", "Restores this studio only; Serato is never modified.")).font(.caption).foregroundStyle(.secondary)
                }.padding(18)
            }.frame(width: 265).background(panel)
        }
    }

    private func regionTile(_ region: Region) -> some View {
        Button { selected = region } label: {
            VStack(alignment: .leading, spacing: 7) {
                ZStack {
                    RoundedRectangle(cornerRadius: 6).fill(.black.opacity(0.5))
                    if let artwork = model.theme[region] {
                        if region.isVinyl {
                            ArtworkLayer(artwork: artwork).frame(width: 56, height: 56).clipShape(Circle())
                        } else {
                            ArtworkLayer(artwork: artwork).clipShape(RoundedRectangle(cornerRadius: 6))
                        }
                    } else {
                        Image(systemName: regionIcon(region)).font(.system(size: 25)).foregroundStyle(.secondary)
                    }
                }.frame(height: 62)
                HStack(spacing: 5) {
                    Text(regionName(region)).font(.caption.weight(.medium)).lineLimit(1)
                    Spacer(minLength: 0)
                    Image(systemName: model.theme[region] == nil ? "plus.circle" : "checkmark.circle.fill")
                        .foregroundStyle(model.theme[region] == nil ? Color.secondary : red)
                }
            }
            .padding(9).background(panel, in: RoundedRectangle(cornerRadius: 9))
            .overlay(RoundedRectangle(cornerRadius: 9).strokeBorder(selected == region ? red : .white.opacity(0.08), lineWidth: selected == region ? 1.5 : 1))
        }.buttonStyle(.plain)
        .contextMenu {
            Button(t("选择图片…", "Choose image…")) { selected = region; model.chooseArtwork(region) }
            Button(t("清除图片", "Clear image")) { model.theme[region] = nil }.disabled(model.theme[region] == nil)
        }
    }

    private func slider(_ label: String, _ field: WritableKeyPath<Artwork, Double>, _ range: ClosedRange<Double>, percent: Bool = false) -> some View {
        let value = model.theme[selected]?[keyPath: field] ?? range.lowerBound
        return VStack(alignment: .leading, spacing: 4) {
            HStack {
                Text(label).font(.caption)
                Spacer()
                Text(percent ? "\(Int(value * 100))%" : String(format: "%+.2f", value))
                    .font(.caption.monospacedDigit()).foregroundStyle(.secondary)
            }
            Slider(value: Binding(get: { model.theme[selected]?[keyPath: field] ?? range.lowerBound },
                                  set: { model.change(field, region: selected, value: $0) }),
                   in: range).tint(red)
        }
    }

    private var history: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                Label(t("工作室主题还原", "Studio theme restore"), systemImage: "archivebox").font(.title3.bold())
                statusPill(t("只还原本地主题 · 不还原 Serato", "Studio only · not Serato"), icon: "shield.lefthalf.filled", color: .orange)
                Text(t("保存、导入、还原及恢复历史版本时，旧主题会先备份。历史记录保存在本地，仅包含本软件的数据。",
                       "Previous themes are backed up before saving, importing or restoring. History is local and contains only studio data."))
                    .foregroundStyle(.secondary)
                HStack {
                    Button { model.showingReset = true } label: {
                        Label(t("一键还原默认主题", "Restore studio defaults"), systemImage: "arrow.counterclockwise")
                    }.buttonStyle(.borderedProminent).tint(red)
                    Button(t("打开本地保存目录", "Open local storage")) { model.openStorage() }
                }
                Divider()
                Text(t("历史备份", "Backup history")).font(.headline)
                if model.backups.isEmpty {
                    Text(t("还没有备份。修改并保存主题后，这里会出现历史版本。", "No backups yet. Previous versions appear here after saving a change."))
                        .foregroundStyle(.secondary).padding(.vertical, 20)
                }
                ForEach(model.backups) { backup in
                    HStack {
                        Image(systemName: "archivebox").foregroundStyle(red)
                        VStack(alignment: .leading, spacing: 4) {
                            Text(backup.date.formatted(date: .abbreviated, time: .standard)).font(.subheadline.weight(.medium))
                            Text(backup.name).font(.caption.monospaced()).foregroundStyle(.secondary)
                        }
                        Spacer()
                        Button(t("恢复", "Restore")) {
                            model.selectedBackup = backup
                            model.showingRestore = true
                        }
                    }.padding(13).background(panel, in: RoundedRectangle(cornerRadius: 8))
                }
            }.padding(24).frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    private var compatibility: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                Label(t("安装检测 · 只读", "Installation check · read only"), systemImage: "checkmark.shield")
                    .font(.title3.bold()).foregroundStyle(.orange)
                Text(t("安装检测只读取应用信息与候选资源名称。安装检测成功不等于布局已经准备；请进入原生换肤页面检查布局和图片候选。",
                       "Installation inspection reads app metadata and candidate resource names only. Installation detection does not establish that a layout is prepared. Open Native skin to inspect layout and image candidates."))
                    .foregroundStyle(.secondary)
                HStack {
                    Button(t("检测 Serato 安装", "Detect Serato")) { model.detect() }.buttonStyle(.borderedProminent).tint(red)
                    Button(t("手动选择 .app", "Choose .app")) { model.chooseSerato() }
                }
                if let info = model.inspection {
                    VStack(alignment: .leading, spacing: 12) {
                        Label("Serato DJ Pro \(info.version)", systemImage: info.isVersion4 ? "checkmark.circle" : "questionmark.circle")
                            .font(.headline)
                        Text(info.isVersion4 ? t("识别为 4.x；原生换肤需额外检测已准备布局。", "4.x detected; native skin requires a separate prepared-layout inspection.") :
                                t("仅针对 4.x 开发；此版本不在目标范围内。", "Outside the target 4.x scope."))
                            .foregroundStyle(.secondary)
                        Text(info.report).font(.system(size: 11, design: .monospaced)).textSelection(.enabled)
                            .frame(maxWidth: .infinity, alignment: .leading)
                        HStack {
                            Button(t("复制诊断报告", "Copy diagnostic report")) { model.copyReport() }
                            Button(t("检测原生布局", "Inspect native layout")) { page = .nativeSkin }
                        }
                    }.padding(16).background(panel, in: RoundedRectangle(cornerRadius: 10))
                }
                Divider()
                Link(t("Serato 官方显示设置", "Official Serato display settings"), destination: URL(string: "https://support.serato.com/hc/en-us/articles/223364427-Library-Display")!)
                Link(t("Serato 官方显示模式", "Official display modes"), destination: URL(string: "https://support.serato.com/hc/en-us/articles/225122768-Display-Modes")!)
            }.padding(24).frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    private var statusBar: some View {
        HStack(spacing: 8) {
            Image(systemName: model.isError ? "exclamationmark.circle.fill" : "internaldrive")
                .foregroundStyle(model.isError ? Color.orange : Color.secondary)
            Text(model.status.isEmpty ? t("DJ NB · 本地工作台", "DJ NB · Local workspace") : model.status)
                .lineLimit(2)
            Spacer()
            Text(model.isDirty ? t("工作室主题未保存", "Studio theme unsaved") : t("工作室主题已保存", "Studio theme saved"))
                .foregroundStyle(model.isDirty ? Color.orange : .secondary)
        }.font(.caption).padding(.horizontal, 18).padding(.vertical, 10).foregroundStyle(.secondary)
    }
}
