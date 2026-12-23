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
    case editor, history, compatibility, flow
    var icon: String {
        switch self {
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
    @State private var page: StudioPage = .editor

    private let panel = Color(red: 0.115, green: 0.116, blue: 0.14)
    private let canvas = Color(red: 0.076, green: 0.079, blue: 0.10)
    private let red = Color(red: 0.89, green: 0.19, blue: 0.25)

    var body: some View {
        HStack(spacing: 0) {
            sidebar
            VStack(spacing: 0) {
                toolbar
                Divider()
                switch page {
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
        case .editor: return t("主题编辑器", "Theme editor")
        case .history: return t("备份与还原", "Restore & backups")
        case .compatibility: return t("Serato 检测", "Serato check")
        case .flow: return t("智能选曲 / 演出", "Smart mixing / live")
        }
    }

    private var sidebar: some View {
        VStack(alignment: .leading, spacing: 18) {
            HStack(spacing: 10) {
                ZStack {
                    RoundedRectangle(cornerRadius: 10).fill(red)
                    Image(systemName: "opticaldisc").font(.system(size: 22, weight: .bold)).foregroundStyle(.white)
                }.frame(width: 40, height: 40)
                VStack(alignment: .leading, spacing: 3) {
                    Text("DJ NB").font(.system(size: 19, weight: .black, design: .monospaced))
                    Text(t("一款牛逼惨的助手", "SKIN + FLOW")).font(.system(size: 10)).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                }
            }
            Divider()
            ForEach(StudioPage.allCases, id: \.self) { p in
                Button { page = p } label: {
                    HStack(spacing: 9) {
                        Image(systemName: p.icon).frame(width: 18)
                        Text(pageName(p)).font(.system(size: 12, weight: .medium))
                        Spacer(minLength: 0)
                    }
                    .padding(10)
                    .foregroundStyle(page == p ? Color.white : Color.secondary)
                    .background(page == p ? red.opacity(0.24) : .clear, in: RoundedRectangle(cornerRadius: 8))
                }.buttonStyle(.plain)
            }
            Spacer()
            VStack(alignment: .leading, spacing: 9) {
                Text(t("语言", "Language")).font(.caption).foregroundStyle(.secondary)
                Picker(t("语言", "Language"), selection: $english) {
                    Text("简体中文").tag(false)
                    Text("English").tag(true)
                }.labelsHidden()
                Divider()
                Text("v0.2.0-alpha  •  MIT").font(.system(size: 11, design: .monospaced)).foregroundStyle(.secondary)
            }
        }
        .padding(17)
        .frame(width: 200)
        .frame(maxHeight: .infinity, alignment: .topLeading)
        .background(panel)
    }

    private var toolbar: some View {
        HStack(spacing: 12) {
            VStack(alignment: .leading, spacing: 4) {
                Text(pageName(page)).font(.title2.bold())
                Text(page == .flow ? t("音乐分析与推荐", "Music analysis and suggestions") : t("Serato DJ Pro 4.x 专题设计", "For Serato DJ Pro 4.x visuals")).font(.caption).foregroundStyle(.secondary)
            }
            Spacer()
            if page != .flow {
            Button(t("导入", "Import")) { model.importTheme() }
            Button(t("导出", "Export")) { model.exportTheme() }
            Button { model.save() } label: { Label(t("保存主题", "Save theme"), systemImage: "square.and.arrow.down") }
                .buttonStyle(.borderedProminent).tint(red)
                .disabled(!model.isDirty)
            }
        }.padding(.horizontal, 22).padding(.vertical, 15)
    }

    private var editor: some View {
        HStack(alignment: .top, spacing: 0) {
            ScrollView {
                VStack(alignment: .leading, spacing: 15) {
                    HStack {
                        Text(t("外观预览", "Visual preview")).font(.headline)
                        Spacer()
                        Label(t("非原生", "Not native"), systemImage: "eye").font(.caption).foregroundStyle(.secondary)
                    }
                    StudioPreview(theme: model.theme, english: english)
                    Text(t("背景区域", "Background regions")).font(.headline)
                    LazyVGrid(columns: [GridItem(.adaptive(minimum: 130), spacing: 8)], spacing: 8) {
                        ForEach(Region.allCases.filter { !$0.isVinyl }) { region in regionTile(region) }
                    }
                    Text(t("完整唱片图", "Full record artwork")).font(.headline)
                    HStack(spacing: 8) { regionTile(.leftVinyl); regionTile(.rightVinyl) }
                    Toggle(t("旋转预览（模拟）", "Animate records (simulation)"), isOn: $model.theme.rotateVinyl)
                        .toggleStyle(.switch).tint(red)
                        .font(.caption)
                }.padding(20)
            }.frame(minWidth: 470)
            Divider()
            ScrollView {
                VStack(alignment: .leading, spacing: 18) {
                    Text(t("主题属性", "Theme properties")).font(.headline)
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
                    Label(regionName(selected), systemImage: regionIcon(selected)).font(.headline)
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
                Text(t("恢复前自动备份", "Backup before restore")).font(.title3.bold())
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
                Label(t("原生换肤：未支持", "Native skinning: unavailable"), systemImage: "exclamationmark.triangle.fill")
                    .font(.title3.bold()).foregroundStyle(.orange)
                Text(t("本版本是独立的主题编辑器。它不替换 Serato 的壁纸、唱盘或界面资源；安装检测只读取应用信息与候选资源名称。",
                       "This release is a standalone editor. It does not replace wallpaper, records or UI in Serato; inspection reads app metadata and candidate resource names only."))
                    .foregroundStyle(.secondary)
                HStack {
                    Button(t("检测 Serato 安装", "Detect Serato")) { model.detect() }.buttonStyle(.borderedProminent).tint(red)
                    Button(t("手动选择 .app", "Choose .app")) { model.chooseSerato() }
                }
                if let info = model.inspection {
                    VStack(alignment: .leading, spacing: 12) {
                        Label("Serato DJ Pro \(info.version)", systemImage: info.isVersion4 ? "checkmark.circle" : "questionmark.circle")
                            .font(.headline)
                        Text(info.isVersion4 ? t("识别为 4.x；这不代表可原生换肤。", "4.x detected; native skinning is not verified.") :
                                t("仅针对 4.x 开发；此版本不在目标范围内。", "Outside the target 4.x scope."))
                            .foregroundStyle(.secondary)
                        Text(info.report).font(.system(size: 11, design: .monospaced)).textSelection(.enabled)
                            .frame(maxWidth: .infinity, alignment: .leading)
                        Button(t("复制诊断报告", "Copy diagnostic report")) { model.copyReport() }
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
            Image(systemName: model.isError ? "exclamationmark.circle.fill" : "checkmark.shield")
                .foregroundStyle(model.isError ? Color.orange : Color.green)
            Text(model.status.isEmpty ? t("仅本地编辑 · 不修改 Serato", "Local editing only · Serato unchanged") : model.status)
                .lineLimit(2)
            Spacer()
            Text(model.isDirty ? t("未保存", "Unsaved") : t("已保存", "Saved"))
                .foregroundStyle(model.isDirty ? Color.orange : .secondary)
        }.font(.caption).padding(.horizontal, 18).padding(.vertical, 10).foregroundStyle(.secondary)
    }
}
