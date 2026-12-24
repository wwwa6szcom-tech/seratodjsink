import SwiftUI
import AppKit
import Combine

@main
@MainActor
struct ShadySkinApp: App {
    @StateObject private var model = StudioModel()

    var body: some Scene {
        WindowGroup("DJ NB — 专业 DJ 工具集") {
            StudioView(model: model)
                .frame(minWidth: 1100, minHeight: 690)
        }
        .defaultSize(width: 1430, height: 840)
        .windowResizability(.contentMinSize)
    }
}

private enum StudioPage: CaseIterable {
    case home, skin, flow, settings
}

@MainActor
struct StudioView: View {
    @ObservedObject var model: StudioModel
    @StateObject private var flowLauncher = FlowLauncher()
    @StateObject private var nativeSkin = NativeSkinController()
    @StateObject private var visualSkin = VisualSkinOverlayController()
    @AppStorage("englishLanguage") private var english = false
    @AppStorage("DJNB.interface.dark") private var darkInterface = false
    @State private var draft = SeratoSkinDraft()
    @State private var page: StudioPage = .home
    @State private var previousFlowPage: StudioPage = .home
    @State private var installedVersion: String?
    private var panel: Color { darkInterface ? Color(themeHex: "#121316") : .white }
    private var canvas: Color { darkInterface ? Color(themeHex: "#090A0C") : Color(themeHex: "#F5F5F7") }
    private let red = Color(themeHex: "#EF1744")
    private var separator: Color { Color.primary.opacity(0.12) }

    private func t(_ zh: String, _ en: String) -> String { english ? en : zh }

    var body: some View {
        VStack(spacing: 0) {
            header.layoutPriority(10)
            Divider()
            switch page {
            case .home:
                home
            case .skin:
                NativeSkinPanel(english: english, draft: $draft, controller: nativeSkin, visual:visualSkin)
            case .flow:
                FlowModuleView(launcher: flowLauncher, english: english, onBack: { page = previousFlowPage })
            case .settings:
                settings
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(canvas)
        .tint(red)
        .preferredColorScheme(darkInterface ? .dark : .light)
        .task { refreshInstalledVersion(); nativeSkin.autoInspect(); flowLauncher.live.setLanguage(english); await flowLauncher.bootstrap() }
        .sheet(isPresented:$flowLauncher.librarySheet) { LibraryConsentView(launcher:flowLauncher,english:english) }
        .onChange(of: english) { value in flowLauncher.live.setLanguage(value) }
        .onReceive(NotificationCenter.default.publisher(for:.visualSkinSearchWillBegin)) { _ in
            visualSkin.searchSuspended(true)
        }
        .onReceive(NotificationCenter.default.publisher(for:.visualSkinSearchDidEnd)) { _ in
            visualSkin.searchSuspended(false)
        }
        .onReceive(NSWorkspace.shared.notificationCenter.publisher(for:NSWorkspace.didActivateApplicationNotification)) { _ in
            visualSkin.frontChanged()
        }

        .onReceive(NSWorkspace.shared.notificationCenter.publisher(for: NSWorkspace.didLaunchApplicationNotification)) { note in
            refreshInstalledVersion()
            nativeSkin.applicationChanged(note)
            if let app=note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication {
                flowLauncher.seratoLaunched(app)
            }
        }
        .onReceive(NSWorkspace.shared.notificationCenter.publisher(for: NSWorkspace.didTerminateApplicationNotification)) { note in
            refreshInstalledVersion()
            nativeSkin.applicationChanged(note)
            if let app=note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication {
                flowLauncher.seratoTerminated(app)
            }
        }
        .onReceive(NSWorkspace.shared.notificationCenter.publisher(for: NSWorkspace.didMountNotification)) { _ in
            if !flowLauncher.authorizedRoots.isEmpty {
                flowLauncher.requestSync()
            }
        }
        .onReceive(NSWorkspace.shared.notificationCenter.publisher(for: NSWorkspace.didUnmountNotification)) { _ in
            if !flowLauncher.authorizedRoots.isEmpty { flowLauncher.requestSync() }
        }
    }

    private var header: some View {
        HStack(spacing: 17) {
            HStack(spacing: 8) {
                if let resource = Bundle.main.resourceURL?.appendingPathComponent("AppIcon.png"),
                   let icon = NSImage(contentsOf: resource) {
                    Image(nsImage: icon).resizable().interpolation(.high)
                        .scaledToFit().frame(width: 31, height: 31)
                } else {
                    Image(systemName: "waveform").font(.system(size: 27, weight: .heavy)).foregroundStyle(red)
                }
                Text("DJ NB").font(.system(size: 23, weight: .black)).fixedSize()
            }
            Divider().frame(height: 22)
            navTab(t("首页", "Home"), .home)
            Divider().frame(height: 22)
            navTab(t("换肤", "Skin"), .skin)
            Divider().frame(height: 22)
            navTab(t("AI 推荐", "AI picks"), .flow)
            Spacer(minLength: 2)
            if visualSkin.enabled {
                Button { visualSkin.stop() } label: {
                    Label(t("关闭视觉换肤","Close visual skin"),systemImage:"eye.slash")
                        .font(.caption)
                }.buttonStyle(.bordered)
            }
            Text("by：ACKARY")
                .font(.system(size: 12, weight: .medium))
                .tracking(1)
                .foregroundStyle(.secondary)
                .fixedSize()
                .accessibilityLabel("by ACKARY")
            Spacer(minLength: 2)
            HStack(spacing: 10) {
                Circle().fill(installedVersion == nil ? Color.gray : Color.green).frame(width: 8, height: 8)
                Text(installedVersion.map { "Serato \($0)" } ?? t("未检测 Serato", "Serato not found"))
                    .font(.caption).lineLimit(1)
                Divider().frame(height: 17)
                HomeHeaderLiveStatus(live: flowLauncher.live, english: english) { navigate(to: .flow) }
            }.padding(8)
                .background(canvas, in: RoundedRectangle(cornerRadius: 7))
                .overlay(RoundedRectangle(cornerRadius: 7).strokeBorder(separator))
            Link(destination: URL(string: "https://github.com/wwwa6szcom-tech/seratodjsink")!) {
                Image(systemName: "chevron.left.forwardslash.chevron.right")
                    .font(.system(size: 19, weight: .semibold))
                    .foregroundStyle(.secondary)
            }.help("GitHub")
            Button { darkInterface.toggle() } label: {
                Image(systemName: darkInterface ? "sun.max" : "moon")
                    .font(.system(size: 18, weight: .medium)).foregroundStyle(Color.primary)
            }.buttonStyle(.plain).help(t("切换软件黑白界面", "Toggle app appearance"))
            Button { navigate(to: .settings) } label: {
                Image(systemName: "gearshape").font(.system(size: 20))
                    .foregroundStyle(page == .settings ? red : Color.primary)
            }.buttonStyle(.plain).help(t("设置与兼容检测", "Settings and compatibility"))
        }
        .padding(.horizontal, 21)
        .frame(height: 66)
        .background(panel)
    }

    private func navigate(to target: StudioPage) {
        if page != target {
            if target == .flow { previousFlowPage = page }
            page = target
        }
    }

    private func navTab(_ title: String, _ target: StudioPage) -> some View {
        Button { navigate(to: target) } label: {
            VStack(spacing: 9) {
                Text(title).font(.system(size: 17, weight: page == target ? .semibold : .medium))
                    .foregroundStyle(page == target ? red : Color.primary)
                    .fixedSize()
                Capsule().fill(page == target ? red : .clear).frame(height: 3)
            }.padding(.horizontal, 4).padding(.top, 10)
        }.buttonStyle(.plain)
    }

    private var home: some View {
        ScrollView {
            VStack(spacing: 14) {
                HStack(alignment: .top, spacing: 13) {
                    skinCard
                        .frame(maxWidth: .infinity, alignment: .topLeading)
                    aiCard
                        .frame(width: 365, alignment: .topLeading)
                }
                performanceCard
            }.padding(14).frame(maxWidth: 1540)
                .frame(maxWidth: .infinity)
        }
    }

    private var skinCard: some View {
        VStack(alignment: .leading, spacing: 13) {
            cardTitle(t("换肤工作室", "Skin studio"), icon: "paintbrush.fill",
                      subtitle: t("原始布局预览、全幅壁纸、分区强度与独立主题色。", "Original layout, full wallpaper, region strength and independent theme color."))
            HStack(alignment: .top, spacing: 11) {
                StudioPreview(draft: draft, customized: false, sampleLibrary: false, english: english)
                    .frame(maxWidth: .infinity)
                VStack(alignment: .leading, spacing: 12) {
                    Label(t("全幅壁纸", "Full wallpaper"), systemImage: "photo").font(.caption.weight(.semibold))
                    ZStack {
                        RoundedRectangle(cornerRadius: 5).fill(Color.black.opacity(0.60))
                        if let image = draft.wallpaper.flatMap(ImageAssets.preview) {
                            Image(nsImage: image).resizable().scaledToFill().frame(width: 116, height: 58).clipped()
                        } else {
                            Image(systemName: "photo.on.rectangle").foregroundStyle(.secondary)
                        }
                    }.frame(width: 116, height: 58)
                        .clipShape(RoundedRectangle(cornerRadius: 5))
                    Label(t("分区强度", "Strength"), systemImage: "slider.horizontal.3").font(.caption)
                    strengthSummary(t("演出区", "Performance"), value: draft.performanceStrength)
                    strengthSummary(t("曲库区", "Library"), value: draft.libraryStrength)
                    Text(t("独立主题色", "Theme color")).font(.caption)
                    HStack(spacing: 5) {
                        ForEach(["#007EBC", "#A341FF", "#EF1744", "#FF9C1B", "#25BA56"], id: \.self) { value in
                            RoundedRectangle(cornerRadius: 3).fill(Color(themeHex: value)).frame(width: 19, height: 17)
                                .overlay {
                                    if value == draft.accentHex {
                                        Image(systemName: "checkmark").font(.system(size: 9, weight: .bold)).foregroundStyle(.white)
                                    }
                                }
                        }
                    }
                }.frame(width: 124)
            }
            Text(t("设计预览，不是实时窗口。原生兼容能力以实际检测为准。", "Design preview, not live. Native capabilities depend on inspection."))
                .font(.caption2).foregroundStyle(.secondary)
            Button { navigate(to: .skin) } label: {
                Label(t("开始设计", "Start designing"), systemImage: "paintbrush")
                    .font(.headline).padding(.vertical, 5).padding(.horizontal, 28)
            }.buttonStyle(.borderedProminent).tint(red)
                .frame(maxWidth: .infinity)
        }.padding(15).background(panel, in: RoundedRectangle(cornerRadius: 10))
            .overlay(RoundedRectangle(cornerRadius: 10).strokeBorder(separator))
    }

    private func strengthSummary(_ title: String, value: Double) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack {
                Text(title).font(.caption2)
                Spacer()
                Text("\(Int((value*100).rounded()))%").font(.caption2.monospacedDigit())
            }
            ProgressView(value: value).tint(Color(themeHex: draft.accentHex))
        }
    }

    private var aiCard: some View {
        VStack(alignment: .leading, spacing: 13) {
            cardTitle(t("AI 智能推荐", "AI smart picks"), icon: "sparkles",
                      subtitle: t("本地曲库音频分析 · 实时接歌辅助", "Local audio analysis · live mixing support"))
            HomeLiveSummary(live: flowLauncher.live, english: english)
            Button { navigate(to: .flow) } label: {
                Label(t("进入智能推荐", "Open AI picks"), systemImage: "waveform")
                    .font(.headline).padding(.vertical, 5).frame(maxWidth: .infinity)
            }.buttonStyle(.borderedProminent).tint(red)
        }.padding(15).background(panel, in: RoundedRectangle(cornerRadius: 10))
            .overlay(RoundedRectangle(cornerRadius: 10).strokeBorder(separator))
    }

    private var performanceCard: some View {
        HStack(spacing: 18) {
            cardTitle(t("演出模式", "Performance mode"), icon: "macwindow",
                      subtitle: t("在 Serato 中查看紧凑选曲浮窗，无需在主页面切换。", "View compact suggestions while performing in Serato."))
                .frame(maxWidth: .infinity, alignment: .leading)
            HomePerformanceControls(live: flowLauncher.live, english: english)
        }.padding(18)
            .background(panel, in: RoundedRectangle(cornerRadius: 10))
            .overlay(RoundedRectangle(cornerRadius: 10).strokeBorder(separator))
    }

    private func cardTitle(_ title: String, icon: String, subtitle: String) -> some View {
        HStack(alignment: .top, spacing: 10) {
            Image(systemName: icon).font(.system(size: 24, weight: .semibold)).foregroundStyle(red)
            VStack(alignment: .leading, spacing: 4) {
                Text(title).font(.system(size: 21, weight: .bold))
                Text(subtitle).font(.caption).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    private var settings: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                Label(t("设置与兼容性", "Settings and compatibility"), systemImage: "gearshape")
                    .font(.title2.bold())
                VStack(alignment: .leading, spacing: 10) {
                    Text(t("语言", "Language")).font(.headline)
                    Picker(t("语言", "Language"), selection: $english) {
                        Text("简体中文").tag(false)
                        Text("English").tag(true)
                    }.pickerStyle(.segmented).frame(maxWidth: 250)
                }.padding(13).background(panel, in: RoundedRectangle(cornerRadius: 8))
                VStack(alignment: .leading, spacing: 10) {
                    Text(t("显示外观", "Appearance")).font(.headline)
                    Picker(t("主界面", "Main window"), selection: $darkInterface) {
                        Text(t("浅色", "Light")).tag(false)
                        Text(t("深色", "Dark")).tag(true)
                    }.pickerStyle(.segmented).frame(maxWidth: 340)
                    OverlayAppearanceSetting(live: flowLauncher.live, english: english)
                    Text(t("主界面和浮窗独立保存，不改变 Serato 皮肤。", "App and overlay appearance are saved separately and never change the Serato skin."))
                        .font(.caption).foregroundStyle(.secondary)
                }.padding(13).background(panel, in: RoundedRectangle(cornerRadius: 8))
                VStack(alignment: .leading, spacing: 11) {
                    Text(t("Serato 安装检测（只读）", "Serato installation inspection (read-only)")).font(.headline)
                    Text(t("4.0.0 是实机验证基线。安装检测不代表换肤或实时识别兼容，后续版本必须独立验证。",
                           "4.0.0 is the live-validation baseline. Installation is not proof of skin or live-reading compatibility; later versions require independent validation."))
                        .font(.caption).foregroundStyle(.secondary)
                    HStack {
                        Button(t("检测安装", "Detect")) { model.detect(); refreshInstalledVersion() }
                            .buttonStyle(.borderedProminent).tint(red)
                        Button(t("手动选择 .app", "Select .app")) { model.chooseSerato(); refreshInstalledVersion() }
                    }
                    if let info = model.inspection {
                        Text(info.report).font(.system(size: 11, design: .monospaced)).textSelection(.enabled)
                        Button(t("复制报告", "Copy report")) { model.copyReport() }
                    }
                    if !model.status.isEmpty { Text(model.status).font(.caption).foregroundStyle(.secondary) }
                }.padding(13).frame(maxWidth: .infinity, alignment: .leading)
                    .background(panel, in: RoundedRectangle(cornerRadius: 8))
                Text(t("本测试版不含激活系统。", "This test build does not include activation."))
                    .font(.caption).foregroundStyle(.secondary)
                Spacer()
            }.padding(20).frame(maxWidth: 1000, alignment: .leading)
                .frame(maxWidth: .infinity)
        }
    }

    private func refreshInstalledVersion() {
        let locations = [URL(fileURLWithPath: "/Applications/Serato DJ Pro.app"),
                         FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Applications/Serato DJ Pro.app")]
        installedVersion = locations.compactMap { Bundle(url: $0)?.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String }.first
            ?? model.inspection?.version
    }
}


// Home reflects the same observable live session as AI and the floating panel.
// Never show invented tracks or match scores if Serato cannot be recognized.
@MainActor
private struct HomeLiveSummary: View {
    @ObservedObject var live: LiveSessionModel
    let english: Bool
    private let red = Color(themeHex: "#EF1744")
    @Environment(\.colorScheme) private var scheme
    private var canvas: Color { scheme == .dark ? Color(themeHex: "#0B0C0E") : Color(themeHex: "#F5F5F7") }
    private func t(_ zh: String, _ en: String) -> String { english ? en : zh }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 10) {
                ZStack {
                    RoundedRectangle(cornerRadius: 7).fill(red.opacity(0.16))
                    Image(systemName: "opticaldisc").font(.system(size: 36)).foregroundStyle(red)
                }.frame(width: 60, height: 60)
                VStack(alignment: .leading, spacing: 4) {
                    if let deck = live.referenceDeck {
                        Text("Deck \(deck.number) · " + (english ? (live.referenceLabel.components(separatedBy:" / ").last ?? live.referenceLabel) : (live.referenceLabel.components(separatedBy:" / ").first ?? live.referenceLabel)))
                            .font(.caption.weight(.semibold)).foregroundStyle(red)
                        Text(deck.title).font(.headline).lineLimit(1)
                        Text(deck.artist).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                        if let style=live.referenceGenre {
                            SongGenreBadge(value:style.label(english),source:style.genreSource)
                        }
                    } else {
                        Text(t("等待识别演出唱盘", "Waiting for playing deck")).font(.subheadline.weight(.semibold))
                        Text(t("进入 AI 推荐查看实时识别状态", "Open AI picks to view live discovery status"))
                            .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                    }
                }
                Spacer(minLength: 0)
            }.padding(10).frame(maxWidth: .infinity, alignment: .leading)
                .background(canvas, in: RoundedRectangle(cornerRadius: 8))
                .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(Color.primary.opacity(0.12)))
            Text(t("下一首 · 智能接歌", "Next track · intelligent mixing")).font(.headline)
            if live.matches.isEmpty {
                VStack(alignment: .leading, spacing: 10) {
                    Label(t("自动识别正在播放的唱盘", "Automatically identify the playing deck"), systemImage: "waveform")
                    Label(t("本地曲库音频特征匹配", "Match local audio characteristics"), systemImage: "music.note.list")
                    Label(t("只搜索，不控制播放", "Search, never control playback"), systemImage: "magnifyingglass")
                }.font(.caption).foregroundStyle(.secondary)
                    .padding(.vertical, 12)
            } else {
                ForEach(Array(live.matches.prefix(3)), id: \.id) { match in
                    HStack(spacing: 8) {
                        Image(systemName: "music.note").font(.caption.monospacedDigit()).foregroundStyle(.secondary)
                        VStack(alignment: .leading, spacing: 2) {
                            Text(match.title).font(.subheadline.weight(.semibold)).lineLimit(1)
                            Text(match.artist).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                            SongGenreBadge(value:match.styleLabel(english),source:match.genreSource)
                        }
                        Spacer(minLength: 4)
                        Text(match.bpm.map { String(format: "%.0f BPM", $0) } ?? "—")
                            .font(.caption2.monospacedDigit()).foregroundStyle(.secondary)
                        Button { live.copyAndSearch(match, fromOverlay: false) } label: {
                            Image(systemName: "magnifyingglass")
                        }.buttonStyle(.bordered).help(t("复制并搜索", "Copy and search"))
                    }.padding(7).background(canvas, in: RoundedRectangle(cornerRadius: 5))
                }
            }
            Text(live.status).font(.caption2).foregroundStyle(.secondary).lineLimit(2)
        }
    }
}


@MainActor
private struct HomeHeaderLiveStatus: View {
    @ObservedObject var live: LiveSessionModel
    let english: Bool
    let openFlow: () -> Void
    private func t(_ zh: String, _ en: String) -> String { english ? en : zh }
    var body: some View {
        HStack(spacing: 8) {
            Label(t("本地曲库", "Library") + " \(live.libraryCount)", systemImage: "music.note.list")
                .font(.caption).fixedSize()
            Divider().frame(height: 17)
            Button {
                openFlow()
                live.setOverlay(true)
            } label: {
                Label(live.overlayVisible ? t("浮窗已开", "Overlay on") : t("演出浮窗", "Performance"), systemImage: "macwindow")
                    .font(.caption).fixedSize()
            }.buttonStyle(.plain)
        }
    }
}

@MainActor
private struct HomePerformanceControls: View {
    @ObservedObject var live: LiveSessionModel
    let english: Bool
    private let red = Color(themeHex: "#EF1744")
    private func t(_ zh: String, _ en: String) -> String { english ? en : zh }
    var body: some View {
        HStack(spacing: 13) {
            VStack(alignment: .leading, spacing: 5) {
                HStack {
                    Text(t("透明度", "Opacity")).font(.caption)
                    Spacer()
                    Text("\(Int((live.opacity*100).rounded()))%").font(.caption.monospacedDigit()).foregroundStyle(red)
                }
                Slider(value: $live.opacity, in: 0.30...1).tint(red)
            }.frame(width: 118)
            Divider().frame(height: 44)
            Toggle(t("置顶", "Pin"), isOn: $live.pinned)
                .toggleStyle(.checkbox).font(.caption)
            Button { live.collapsed.toggle() } label: {
                Label(t("圆球", "Ball"), systemImage: live.collapsed ? "circle.inset.filled" : "circle")
                    .font(.caption)
            }.buttonStyle(.bordered)
            Divider().frame(height: 44)
            Button {
                live.setLanguage(english)
                live.setOverlay(!live.overlayVisible)
            } label: {
                Label(live.overlayVisible ? t("结束演出", "Close overlay") : t("开始演出", "Start performance"),
                      systemImage: live.overlayVisible ? "stop.circle.fill" : "play.circle.fill")
                    .font(.headline).padding(6)
            }.buttonStyle(.borderedProminent).tint(red).disabled(live.preparationRunning && !live.overlayVisible)
        }
    }
}

@MainActor
private struct OverlayAppearanceSetting: View {
    @ObservedObject var live: LiveSessionModel
    let english: Bool
    var body: some View {
        Picker(english ? "Floating overlay" : "演出浮窗", selection: $live.overlayDark) {
            Text(english ? "Light" : "浅色").tag(false)
            Text(english ? "Dark" : "深色").tag(true)
        }.pickerStyle(.segmented).frame(maxWidth: 340)
    }
}
