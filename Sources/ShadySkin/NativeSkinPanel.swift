import SwiftUI
import AppKit
import Combine
import Foundation
import UniformTypeIdentifiers
import ShadyCore

/// Native assets are a separate operation from the independent theme studio.
/// No code in this panel bootstraps or patches a Serato installation.
struct NativeSkinReport: Decodable, Sendable {
    let ok: Bool
    let message: String
    let prepared: Bool?
    let pending: Bool?
    let hasBackup: Bool?
    let background: Bool?
    let platter: Bool?
    let version: String?
    let versionVerified: Bool?
    let width: Int?
    let height: Int?
    let factoryStockBackup: Bool?
    let nativeThemeColor: Bool?
    let independentPlatters: Bool?
    let backgroundRegionsBaked: Bool?
    let backupComplete: Bool?
    let backupScope: String?
    let platterWidth: Int?
    let platterHeight: Int?
    let diagnosisCode: String?
    let repairAvailable: Bool?
    let repairAction: String?
    let stockInitializationSupported: Bool?
    let nativePlatterTextColor: Bool?
    let nativePlatterPointerColor: Bool?
    let cacheCount: Int?
    let referenceCacheCount: Int?
    let orphanImageCount: Int?
    let stockInitializationReason: String?
    let profileStockSaved: Bool?
    let profilePreparedSaved: Bool?
    let profileState: String?
    let profileTargetCount: Int?
    let profileCanCaptureStock: Bool?
    let profileCanCapturePrepared: Bool?
    let profileCanActivate: Bool?
    let profileCanRestore: Bool?
    let profilePending: Bool?
    let profileStockVerified: Bool?
    let profileCanFinalizeStock: Bool?
    let profileMessage: String?

    enum CodingKeys: String, CodingKey {
        case ok, message, prepared, pending, background, platter, version
        case hasBackup = "has_backup", versionVerified = "version_verified"
        case width = "background_width", height = "background_height"
        case factoryStockBackup = "factory_stock_backup", nativeThemeColor = "native_theme_color"
        case independentPlatters = "independent_platters", backgroundRegionsBaked = "background_regions_baked"
        case backupComplete = "backup_complete", backupScope = "backup_scope"
        case platterWidth = "platter_width", platterHeight = "platter_height"
        case diagnosisCode = "diagnosis_code", repairAvailable = "repair_available", repairAction = "repair_action"
        case stockInitializationSupported = "stock_initialization_supported"
        case nativePlatterTextColor = "native_platter_text_color", nativePlatterPointerColor = "native_platter_pointer_color"
        case cacheCount = "cache_count", referenceCacheCount = "reference_cache_count", orphanImageCount = "orphan_image_count"
        case stockInitializationReason = "stock_initialization_reason"
        case profileStockSaved="profile_stock_saved",profilePreparedSaved="profile_prepared_saved",profileState="profile_state"
        case profileTargetCount="profile_target_count",profileCanCaptureStock="profile_can_capture_stock"
        case profileCanCapturePrepared="profile_can_capture_prepared",profileCanActivate="profile_can_activate"
        case profileCanRestore="profile_can_restore",profilePending="profile_pending",profileMessage="profile_message"
        case profileStockVerified="profile_stock_verified",profileCanFinalizeStock="profile_can_finalize_stock"
    }
}

enum NativeSkinAction: Sendable {
    case inspect
    case apply(background: Data?, upper: Double, lower: Double, width: Int?, height: Int?, platter: PlatterAsset?)
    case restore
    case repair
    case profileCaptureStock
    case profileCapturePrepared
    case profileActivate
    case profileRestore
    case profileRecover
    case profileFinalizeStock

    var writesAssets: Bool {
        if case .inspect = self { return false }
        return true
    }
    var changesDisplay:Bool {
        switch self {
        case .inspect,.profileCaptureStock,.profileCapturePrepared,.profileFinalizeStock:return false
        default:return true
        }
    }
}

/// Adapter to the already bundled helper. Asset data remains in local temporary
/// PNG files; no user artwork is uploaded, copied into app bundles or published.
private enum NativeSkinCLI {
    static func execute(_ action: NativeSkinAction) throws -> NativeSkinReport {
        var arguments = ["--native-skin"]
        var tempDirectory: URL?
        defer { if let tempDirectory { try? FileManager.default.removeItem(at: tempDirectory) } }

        switch action {
        case .inspect:
            arguments.append("inspect")
        case .restore:
            arguments.append("restore")
        case .repair:
            arguments.append("repair")
        case .profileCaptureStock: arguments += ["profile-capture-stock","--confirmed"]
        case .profileCapturePrepared: arguments += ["profile-capture-prepared","--confirmed"]
        case .profileActivate: arguments += ["profile-activate","--confirmed"]
        case .profileRestore: arguments += ["profile-restore","--confirmed"]
        case .profileRecover: arguments += ["profile-recover","--confirmed"]
        case .profileFinalizeStock: arguments += ["profile-finalize-stock","--confirmed"]
        case let .apply(background, upper, lower, width, height, platter):
            guard background != nil || platter != nil else { throw NativeSkinCLIError.invalidReport }
            let directory = FileManager.default.temporaryDirectory
                .appendingPathComponent("DJ-NB-native-\(UUID().uuidString)", isDirectory: true)
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false,
                                                    attributes: [.posixPermissions: 0o700])
            tempDirectory = directory
            arguments.append("apply-theme")
            if let background {
                let output = directory.appendingPathComponent("background.png")
                let baked = try ImageAssets.bakedWallpaper(background, upper: upper, lower: lower,
                                                            targetWidth: width, targetHeight: height)
                try baked.write(to: output, options: .atomic)
                arguments += ["--background", output.resolvingSymlinksInPath().path]
            }
            if let platter {
                let output = directory.appendingPathComponent("platter.png")
                try ImageAssets.bakedPlatter(platter).write(to: output, options: .atomic)
                arguments += ["--platter", output.resolvingSymlinksInPath().path]
            }
        }

        let executable = Bundle.main.bundleURL
            .appendingPathComponent("Contents/Helpers/DJ NB Flow.app/Contents/MacOS/DJ NB Flow")
        let child = Process()
        if FileManager.default.isExecutableFile(atPath: executable.path) {
            child.executableURL = executable
            child.arguments = arguments
            child.currentDirectoryURL = FileManager.default.homeDirectoryForCurrentUser
        } else {
            // Development builds use the same local runtime convention as FlowLauncher.
            let python = FileManager.default.homeDirectoryForCurrentUser
                .appendingPathComponent("Library/Application Support/SHADY DJ/FlowRuntime/bin/python")
            let bundled = Bundle.main.resourceURL?.appendingPathComponent("Flow/main.py")
            let source = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
                .deletingLastPathComponent().deletingLastPathComponent().appendingPathComponent("Flow/main.py")
            let script = bundled.flatMap { FileManager.default.isReadableFile(atPath: $0.path) ? $0 : nil } ?? source
            guard FileManager.default.isExecutableFile(atPath: python.path),
                  FileManager.default.isReadableFile(atPath: script.path) else {
                throw NativeSkinCLIError.helperMissing
            }
            child.executableURL = python
            child.arguments = [script.path] + arguments
            child.currentDirectoryURL = script.deletingLastPathComponent()
        }
        var environment = ProcessInfo.processInfo.environment
        environment["PYTHONDONTWRITEBYTECODE"] = "1"
        child.environment = environment
        let stdout = Pipe()
        child.standardOutput = stdout
        // No unbounded stderr accumulation; failures must report a sanitized JSON message.
        child.standardError = FileHandle.nullDevice
        try child.run()
        try? stdout.fileHandleForWriting.close()
        let bytes = stdout.fileHandleForReading.readDataToEndOfFile()
        child.waitUntilExit()
        if let report = try? JSONDecoder().decode(NativeSkinReport.self, from: bytes) {
            if child.terminationStatus == 0 || !report.ok { return report }
        }
        throw NativeSkinCLIError.invalidReport
    }
}

private enum NativeSkinCLIError: LocalizedError {
    case helperMissing, invalidReport
    var errorDescription: String? {
        switch self {
        case .helperMissing:
            return "缺少原生换肤辅助程序 / Native skin helper missing"
        case .invalidReport:
            return "辅助程序未返回有效结果，请重新检测 / Invalid helper response; inspect again"
        }
    }
}

@MainActor
final class NativeSkinController: ObservableObject {
    @Published private(set) var report: NativeSkinReport?
    @Published private(set) var busy = false
    @Published private(set) var error: String?
    @Published private(set) var result: String?
    @Published private(set) var restartPending = false
    @Published private(set) var runningApps: [String] = []

    var blocked: Bool { !runningApps.isEmpty }
    var prepared: Bool { report?.ok == true && report?.prepared == true && report?.versionVerified == true && report?.profilePending != true && report?.pending != true && report?.profileStockVerified != true }
    var stockVerified: Bool { report?.profileStockVerified == true }
    var skinCompleteAvailable: Bool {
        prepared && report?.background == true && report?.platter == true &&
        report?.nativeThemeColor == true && report?.nativePlatterTextColor == true &&
        report?.nativePlatterPointerColor == true && report?.independentPlatters == true
    }

    func autoInspect() {
        refreshProcesses()
        // Do not compete with a live DJ performance for CPU/disk. The
        // launch/terminate observer retries once the apps are closed.
        guard !busy, !blocked else { return }
        execute(.inspect, automatic: true)
    }

    func applicationChanged(_ note: Notification) {
        guard let app = note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication else { return }
        let identifier = (app.bundleIdentifier ?? "").lowercased()
        let name = ((app.localizedName ?? "") + " " + (app.bundleURL?.lastPathComponent ?? "")).lowercased()
        guard identifier == "com.serato.seratodj" || identifier.contains("seratoskin") || name.contains("sskin") else { return }
        refreshProcesses()
        // Recheck when the relevant process has stopped, not during every
        // application launch or while Serato is performing.
        if note.name == NSWorkspace.didTerminateApplicationNotification && !blocked { autoInspect() }
    }
    var canRestore: Bool { report?.hasBackup == true && report?.backupScope == "prepared_assets" }

    func refreshProcesses() {
        runningApps = NSWorkspace.shared.runningApplications.filter { app in
            guard !app.isTerminated else { return false }
            let identifier = (app.bundleIdentifier ?? "").lowercased()
            let name = ((app.localizedName ?? "") + " " + (app.bundleURL?.lastPathComponent ?? ""))
                .lowercased().filter { $0.isLetter || $0.isNumber }
            return identifier == "com.serato.seratodj" || name.contains("seratodjpro")
                || name.contains("sskin") || identifier.contains("sskin") || identifier.contains("seratoskin")
        }.map { $0.localizedName ?? $0.bundleIdentifier ?? "Serato / SSkin" }
    }

    func execute(_ action: NativeSkinAction, automatic: Bool = false) {
        guard !busy else { return }
        refreshProcesses()
        if action.writesAssets && blocked {
            error = "请完整退出 Serato 和 SSkin 后再操作 / Quit Serato and SSkin before changing assets."
            return
        }
        let initialRepairAction = report?.repairAction
        busy = true
        result = nil
        error = nil
        Task {
            do {
                let response = try await Task.detached(priority: action.writesAssets ? .userInitiated : .utility) {
                    try NativeSkinCLI.execute(action)
                }.value
                self.report = response
                if action.writesAssets {
                    // Refresh state from a read-only inspection; the write result remains separate.
                    if let refreshed = try? await Task.detached(priority: .utility, operation: {
                        try NativeSkinCLI.execute(.inspect)
                    }).value {
                        self.report = refreshed
                    }
                }
                if response.ok {
                    self.result = response.message
                    if case .repair = action {
                        if initialRepairAction != "snapshot" { self.restartPending = true }
                    } else if action.changesDisplay { self.restartPending = true }
                } else {
                    self.error = response.message
                }
            } catch {
                self.error = error.localizedDescription
            }
            self.busy = false
            self.refreshProcesses()
            // Complete a verified already-restored record only. This never
            // replays skin data, and the helper rechecks the complete inventory.
            if case .inspect = action, automatic, !self.blocked, self.error == nil {
                if self.report?.profileCanFinalizeStock == true {
                    self.execute(.profileFinalizeStock)
                } else if self.report?.repairAvailable == true && self.report?.repairAction == "snapshot" && self.prepared {
                    self.execute(.repair)
                }
            }
        }
    }
}


@MainActor
struct NativeSkinPanel: View {
    let english: Bool
    @Binding var draft: SeratoSkinDraft
    @ObservedObject var controller: NativeSkinController
    @ObservedObject var visual:VisualSkinOverlayController
    @State private var visualThemeEnabled=true
    @State private var pending: NativeSkinAction?
    @State private var confirmation = false
    @State private var detailsExpanded = false
    @State private var customized = false
    @State private var exampleTracks = true
    @State private var sharedPlatter: SharedPlatter = .left
    @State private var importError: String?
    @Environment(\.colorScheme) private var scheme
    private var panel: Color { scheme == .dark ? Color(themeHex: "#111216") : .white }
    private var canvas: Color { scheme == .dark ? Color(themeHex: "#0B0C0E") : Color(themeHex: "#F5F5F7") }
    private let red = Color(themeHex: "#EF1744")
    private let separator = Color.primary.opacity(0.12)

    private enum SharedPlatter: String, CaseIterable {
        case none, left, right
    }

    private func t(_ zh: String, _ en: String) -> String { english ? en : zh }
    private var color: Color { Color(themeHex: draft.accentHex) }
    private var canBackground: Bool { controller.prepared && controller.report?.background == true && controller.report?.backgroundRegionsBaked == true }
    private var canPlatter: Bool { controller.prepared && controller.report?.platter == true }
    private var eligibleBackground: Data? { canBackground ? draft.wallpaper : nil }
    private var eligiblePlatter: PlatterAsset? {
        guard canPlatter else { return nil }
        switch sharedPlatter {
        case .none: return nil
        case .left:
            return draft.leftPlatter.map { PlatterAsset(image: $0, transform: draft.leftTransform,
                       width: controller.report?.platterWidth, height: controller.report?.platterHeight) }
        case .right:
            return draft.rightPlatter.map { PlatterAsset(image: $0, transform: draft.rightTransform,
                       width: controller.report?.platterWidth, height: controller.report?.platterHeight) }
        }
    }
    private var canApply: Bool {
        !controller.busy && !controller.blocked && customized &&
        (eligibleBackground != nil || eligiblePlatter != nil)
    }

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 12) {
                Label(t("换肤工作室", "Skin studio"), systemImage: "paintbrush").font(.system(size: 22, weight: .bold))
                Text(t("Serato DJ Pro 4.x · 布局设计预览", "Serato DJ Pro 4.x · layout design preview"))
                    .font(.caption).foregroundStyle(.secondary)
                Spacer(minLength: 8)
                Picker(t("预览", "Preview"), selection: $customized) {
                    Text(t("原始", "Original")).tag(false)
                    Text(t("自定义", "Custom")).tag(true)
                }
                .pickerStyle(.segmented).labelsHidden().frame(width: 190)
            }.padding(.horizontal, 18).padding(.vertical, 13)
            Divider()
            HStack(alignment: .top, spacing: 0) {
                previewArea
                Divider()
                ScrollView {
                    customization
                        .padding(15)
                }.frame(width: 280).background(panel)
            }
            Divider()
            bottomBar
        }
        .background(canvas)
        .task { controller.autoInspect() }
        .alert(t("确认原生图片操作？", "Confirm native image operation?"), isPresented: $confirmation) {
            Button(t("取消", "Cancel"), role: .cancel) { pending = nil }
            Button(t("确认", "Confirm")) {
                if let action = pending {
                    if action.changesDisplay && visual.enabled { visual.stop() }
                    controller.execute(action)
                }
                pending = nil
            }
        } message: {
            Text(confirmationMessage)
        }
    }

    private var previewArea: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 12) {
                StudioPreview(draft: draft, customized: customized, sampleLibrary: exampleTracks, english: english)
                    .padding(.bottom, 2)
                HStack {
                    Label(customized ? t("自定义效果示意", "Custom design preview") :
                            t("原始扩展布局 · 空唱盘", "Original extended layout · blank decks"),
                          systemImage: "eye").font(.caption.weight(.semibold))
                    Spacer(minLength: 5)
                    if customized {
                        Toggle(t("显示示例歌曲（演示数据）", "Show sample tracks (demo data)"),
                               isOn: $exampleTracks).toggleStyle(.checkbox).font(.caption)
                    }
                }
                visualOverlayPanel
                compatibilityPanel
            }.padding(16)
        }.frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }

    private var visualOverlayPanel: some View {
        VStack(alignment:.leading,spacing:9) {
            HStack(spacing:8) {
                Label(t("视觉换肤 · 测试版","Visual skin · beta"),systemImage:"square.on.square")
                    .font(.headline)
                Spacer()
                Text(visual.enabled ? t("已开启","Enabled") : t("未开启","Off"))
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(visual.enabled ? Color.green:Color.secondary)
            }
            Text(t("独立叠加、鼠标穿透，不改动 Serato 文件。","Independent click-through overlay; no Serato files changed."))
                .font(.caption).foregroundStyle(.secondary)
            Toggle(t("视觉主题调色（保护 Cue / 波形标记）","Visual accent (protect cues and waveform)"),
                   isOn:$visualThemeEnabled).toggleStyle(.checkbox).font(.caption)
            HStack(spacing:8) {
                Button {
                    customized=true
                    visual.apply(draft,theme:visualThemeEnabled)
                } label:{
                    Label(visual.enabled ? t("更新视觉换肤","Update visual skin") : t("应用视觉换肤","Apply visual skin"),
                          systemImage:"paintbrush")
                }.buttonStyle(.borderedProminent).tint(red)
                    .disabled(!draft.hasArtwork && !(visualThemeEnabled && draft.changedAccent))
                Button {
                    visual.stop()
                } label:{
                    Label(t("关闭并还原","Turn off / restore"),systemImage:"arrow.counterclockwise")
                }.buttonStyle(.bordered).disabled(!visual.enabled)
                if !visual.enabled {
                    Button(t("屏幕授权","Screen permission")) { visual.requestPermission() }
                        .buttonStyle(.bordered)
                }
            }
            Text(english ? (visual.status.components(separatedBy:" / ").last ?? visual.status) : (visual.status.components(separatedBy:" / ").first ?? visual.status))
                .font(.caption)
                .foregroundStyle(visual.enabled ? Color.secondary:Color.orange)
        }.padding(12).background(panel,in:RoundedRectangle(cornerRadius:8))
    }

    private var customization: some View {
        VStack(alignment: .leading, spacing: 13) {
            Label(t("自定义", "Customize"), systemImage: "slider.horizontal.3")
                .font(.title3.weight(.semibold))
            Divider()
            Text(t("全幅壁纸", "Full wallpaper")).font(.headline)
            artworkThumbnail(draft.wallpaper, circle: false)
                .frame(height: 88)
            HStack {
                Button {
                    _ = chooseImage(\.wallpaper)
                } label: { Label(t("选择图片", "Choose image"), systemImage: "photo") }
                .buttonStyle(.borderedProminent).tint(red)
                if draft.wallpaper != nil {
                    Button(t("清除", "Clear")) { draft.wallpaper = nil; customized = true }
                        .buttonStyle(.bordered)
                }
            }
            Divider()
            Text(t("分区壁纸强度", "Wallpaper strength")).font(.headline)
            strengthSlider(t("演出区", "Performance"), $draft.performanceStrength)
            strengthSlider(t("曲库区", "Library"), $draft.libraryStrength)
            Divider()
            themeColors
            Divider()
            platterTextColors
            Divider()
            Text(t("唱盘图案", "Platter artwork")).font(.headline)
            platterPicker(t("左唱盘", "Left platter"), data: draft.leftPlatter,
                          field: \.leftPlatter, transform: $draft.leftTransform)
            Divider()
            platterPicker(t("右唱盘", "Right platter"), data: draft.rightPlatter,
                          field: \.rightPlatter, transform: $draft.rightTransform)
            Text(t("实际共用图案", "Shared artwork"))
                .font(.caption.weight(.medium))
            Picker(t("实际应用", "Actual application"), selection: $sharedPlatter) {
                Text(t("不替换", "Do not replace")).tag(SharedPlatter.none)
                Text(t("左右均用左图", "Use left for both")).tag(SharedPlatter.left)
                Text(t("左右均用右图", "Use right for both")).tag(SharedPlatter.right)
            }.labelsHidden()
            .disabled(!canPlatter)
            Text(t("视觉模式可尝试左右独立外圈；原生模式仅共用。", "Visual beta supports separate outer rings; native uses shared art."))
                .font(.caption).foregroundStyle(.secondary)
            Divider()
            Button(t("重置视觉草稿", "Reset visual draft")) {
                draft = SeratoSkinDraft()
                sharedPlatter = .left
                customized = false
                importError = nil
            }.buttonStyle(.bordered)
            if let error = importError {
                Text(error).foregroundStyle(.orange).font(.caption)
            }
        }
        .foregroundStyle(.primary)
    }

    private var themeColors: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(t("独立主题颜色", "Independent theme color")).font(.headline)
            let palette = [SeratoSkinDraft.originalAccent, "#A341FF", "#18BCD3", "#FF408A", "#F31546", "#F67824", "#FACA18", "#25BA56"]
            LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 6), count: 8), spacing: 6) {
                ForEach(palette, id: \.self) { hex in
                    Button {
                        draft.accentHex = hex
                        customized = true
                    } label: {
                        RoundedRectangle(cornerRadius: 5).fill(Color(themeHex: hex))
                            .frame(height: 24)
                            .overlay {
                                if draft.accentHex.caseInsensitiveCompare(hex) == .orderedSame {
                                    Image(systemName: "checkmark").font(.system(size: 11, weight: .bold))
                                        .foregroundStyle(.white)
                                }
                            }
                    }.buttonStyle(.plain)
                }
            }
            HStack(spacing: 9) {
                Text(draft.accentHex).font(.caption.monospaced()).foregroundStyle(.secondary)
                Spacer()
                ColorPicker(t("自定义颜色", "Custom color"), selection: Binding(
                    get: { color },
                    set: { if let hex = $0.themeHex { draft.accentHex = hex; customized = true } }
                ), supportsOpacity: false).labelsHidden()
            }
            HStack(spacing: 8) {
                RoundedRectangle(cornerRadius: 2).strokeBorder(color, lineWidth: 2).frame(width: 29, height: 11)
                Text(t("边框", "Border")).font(.caption2)
                RoundedRectangle(cornerRadius: 2).fill(color).frame(width: 29, height: 11)
                Text(t("按钮、标题、选中条", "Button/title/row")).font(.caption2).lineLimit(1)
            }
            Text(t("视觉模式可尝试调色；原生主题色暂不可用。", "Visual beta accent available; native accent unavailable."))
                .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
        }
    }

    private var platterTextColors: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(t("唱盘中心文字颜色", "Platter center text color")).font(.headline)
            Toggle(t("跟随主题色", "Follow theme color"), isOn: Binding(
                get: { draft.platterTextHex == nil },
                set: { follows in
                    draft.platterTextHex = follows ? nil : draft.accentHex
                    customized = true
                    exampleTracks = true
                }
            )).toggleStyle(.checkbox)
            HStack(spacing: 9) {
                Text(draft.effectivePlatterTextHex).font(.caption.monospaced()).foregroundStyle(.secondary)
                Spacer()
                ColorPicker(t("唱盘文字颜色", "Platter readout color"), selection: Binding(
                    get: { Color(themeHex: draft.effectivePlatterTextHex) },
                    set: { selected in
                        if let hex = selected.themeHex {
                            draft.platterTextHex = hex
                            customized = true
                            exampleTracks = true
                        }
                    }
                ), supportsOpacity: false).labelsHidden()
            }
            Text(t("仅预览：BPM、时间、变速和指针。", "Preview only: BPM, time, pitch and pointer."))
                .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
        }
    }

    private func strengthSlider(_ label: String, _ binding: Binding<Double>) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack {
                Text(label).font(.caption)
                Spacer()
                Text("\(Int((binding.wrappedValue*100).rounded()))%").font(.caption.monospacedDigit())
            }
            Slider(value: Binding(get: { binding.wrappedValue }, set: {
                binding.wrappedValue = $0
                customized = true
            }), in: 0...1).tint(color)
        }
    }

    private func artworkThumbnail(_ data: Data?, circle: Bool) -> some View {
        GeometryReader { geo in
            ZStack {
                Color.black.opacity(0.70)
                if let data, let image = ImageAssets.preview(data) {
                    Image(nsImage: image).resizable().scaledToFill()
                        .frame(width: geo.size.width, height: geo.size.height).clipped()
                } else {
                    Image(systemName: circle ? "opticaldisc" : "photo")
                        .font(.system(size: 26)).foregroundStyle(.secondary)
                }
            }
            .clipShape(RoundedRectangle(cornerRadius: circle ? 40 : 5))
            .overlay(RoundedRectangle(cornerRadius: circle ? 40 : 5).strokeBorder(separator))
        }
    }

    private func platterPicker(_ title: String, data: Data?, field: WritableKeyPath<SeratoSkinDraft, Data?>,
                               transform: Binding<PlatterTransform>) -> some View {
        let editing = Binding<PlatterTransform>(get: { transform.wrappedValue }, set: {
            transform.wrappedValue = $0
            customized = true
        })
        return VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 10) {
                PlatterCropThumbnail(data: data, transform: editing)
                    .frame(width: 96,height: 96)
                VStack(alignment: .leading, spacing: 6) {
                    Text(title).font(.caption.weight(.semibold))
                    Button {
                        if chooseImage(field) {
                            transform.wrappedValue = PlatterTransform()
                            if field == \.leftPlatter { sharedPlatter = .left }
                            else if field == \.rightPlatter { sharedPlatter = .right }
                        }
                    } label: {
                        Label(t("上传", "Upload"), systemImage: "square.and.arrow.up")
                    }.buttonStyle(.bordered)
                    if data != nil {
                        Button(t("清除", "Clear")) {
                            draft[keyPath: field] = nil
                            transform.wrappedValue = PlatterTransform()
                            customized = true
                        }.buttonStyle(.plain).font(.caption2).foregroundStyle(.secondary)
                    }
                }
                Spacer(minLength: 0)
            }
            if data != nil {
                transformSlider(t("大小 / 缩放", "Size / zoom"), binding: editing.zoom, range: 0.5...3, percent: true)
                transformSlider(t("水平移动", "Horizontal"), binding: editing.horizontal, range: -1...1)
                transformSlider(t("垂直移动", "Vertical"), binding: editing.vertical, range: -1...1)
                HStack {
                    Text(t("也可拖动圆形预览内的图片", "Drag the image within the circle"))
                        .font(.caption2).foregroundStyle(.secondary)
                    Spacer()
                    Button(t("复位", "Reset")) { editing.wrappedValue = PlatterTransform() }
                        .buttonStyle(.bordered).font(.caption2)
                }
            }
        }
    }

    private func transformSlider(_ title: String, binding: Binding<Double>, range: ClosedRange<Double>,
                                 percent: Bool = false) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            HStack {
                Text(title).font(.caption)
                Spacer()
                Text(percent ? "\(Int((binding.wrappedValue*100).rounded()))%" : String(format: "%+.2f", binding.wrappedValue))
                    .font(.caption.monospacedDigit()).foregroundStyle(.secondary)
            }
            Slider(value: binding, in: range).tint(color)
        }
    }

    @discardableResult
    private func chooseImage(_ field: WritableKeyPath<SeratoSkinDraft, Data?>) -> Bool {
        let picker = NSOpenPanel()
        picker.canChooseDirectories = false
        picker.canChooseFiles = true
        picker.allowsMultipleSelection = false
        picker.allowedContentTypes = [.image]
        guard picker.runModal() == .OK, let url = picker.url else { return false }
        do {
            draft[keyPath: field] = try ImageAssets.normalized(url)
            customized = true
            importError = nil
            return true
        } catch {
            importError = t("图片无法读取或超过大小限制。", "Cannot read image or exceeds size limit.")
            return false
        }
    }

    private var shortFailureReason: String {
        if controller.blocked {
            return t("请退出 Serato 和其他换肤工具。", "Quit Serato and other skin tools.")
        }
        if controller.stockVerified {
            return t("当前是官方原始皮肤，独立初始化尚不可用。", "Stock skin confirmed; independent setup is unavailable.")
        }
        if controller.report?.profilePending == true || controller.report?.pending == true {
            return t("上次换肤中断，需要恢复。", "Previous operation was interrupted.")
        }
        if let error = controller.error, !error.isEmpty {
            return english ? error.components(separatedBy: " / ").last ?? error : error.components(separatedBy: " / ").first ?? error
        }
        if let code = controller.report?.diagnosisCode, code != "ready" { return diagnosisLabel(code) }
        if controller.prepared {
            return t("原生主题色、唱盘文字和独立图案尚不可用。", "Native accent, platter text and independent artwork unavailable.")
        }
        return t("当前布局未验证。", "Current native layout is unverified.")
    }

    private var compatibilityPanel: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                if controller.busy {
                    ProgressView().controlSize(.small)
                    Text(t("正在检测…", "Checking…")).font(.subheadline.weight(.semibold))
                } else {
                    Label(controller.skinCompleteAvailable && !controller.blocked ? t("可用", "Available") : t("不可用", "Unavailable"),
                          systemImage: controller.skinCompleteAvailable && !controller.blocked ? "checkmark.circle.fill" : "exclamationmark.circle")
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(controller.skinCompleteAvailable && !controller.blocked ? Color.green : Color.orange)
                }
                Spacer()
                if let version = controller.report?.version, !version.isEmpty { Text("Serato \(version)").font(.caption).foregroundStyle(.secondary) }
            }
            if !controller.busy && (!controller.skinCompleteAvailable || controller.blocked) {
                Text(shortFailureReason).font(.caption).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            if controller.prepared {
                HStack(spacing: 14) {
                    capability(t("背景", "Background"), canBackground)
                    capability(t("共用转盘", "Shared platter"), canPlatter)
                }
            }
            if controller.restartPending {
                Text(t("请重新打开 Serato 检查显示。", "Reopen Serato to verify the result."))
                    .font(.caption).foregroundStyle(.orange)
            }
            DisclosureGroup(t("详情", "Details"), isExpanded: $detailsExpanded) {
                VStack(alignment: .leading, spacing: 8) {
                    Button(t("重新检测", "Refresh")) { controller.autoInspect() }
                        .buttonStyle(.bordered).disabled(controller.busy)
                    if controller.report?.repairAvailable == true {
                        Button(t("恢复可修复项目", "Repair verified items")) { confirm(.repair) }
                            .buttonStyle(.bordered).disabled(controller.busy || controller.blocked)
                    }
                    if controller.report?.profilePending == true {
                        Button(t("恢复本机记录", "Recover local record")) {
                            confirm(controller.report?.profileCanFinalizeStock == true ? .profileFinalizeStock : .profileRecover)
                        }.buttonStyle(.bordered).disabled(controller.busy || controller.blocked)
                    }
                    // Existing local profile controls are advanced, not steps
                    // required by the normal editor. They never claim a new
                    // installation is supported.
                    if controller.report?.profileCanCaptureStock == true {
                        Button(t("备份已确认的原始状态", "Back up visually confirmed stock")) { confirm(.profileCaptureStock) }
                            .buttonStyle(.bordered).disabled(controller.busy || controller.blocked)
                    }
                    if controller.report?.profileCanCapturePrepared == true {
                        Button(t("保存已确认的本机图片配置", "Save confirmed local image profile")) { confirm(.profileCapturePrepared) }
                            .buttonStyle(.bordered).disabled(controller.busy || controller.blocked)
                    }
                    if controller.report?.profileCanActivate == true {
                        Button(t("启用已有本机图片配置", "Enable existing local image profile")) { confirm(.profileActivate) }
                            .buttonStyle(.bordered).disabled(controller.busy || controller.blocked)
                    }
                    if let message = controller.error ?? controller.report?.profileMessage, !message.isEmpty {
                        Text(message).font(.caption2).foregroundStyle(.secondary).textSelection(.enabled)
                    }
                }.padding(.top, 4)
            }.font(.caption)
        }.padding(12).background(panel, in: RoundedRectangle(cornerRadius: 8))
    }

    private func capability(_ title: String, _ available: Bool) -> some View {
        Label(title, systemImage: available ? "checkmark.circle" : "minus.circle")
            .font(.caption).foregroundStyle(available ? Color.green : Color.secondary)
    }

    private var bottomBar: some View {
        HStack(spacing: 12) {
            if controller.stockVerified {
                Label(t("原始皮肤", "Stock skin"), systemImage: "checkmark.shield")
                    .font(.caption).foregroundStyle(.secondary)
            } else if controller.report?.backupComplete == true {
                Label(t("图片已备份", "Images backed up"), systemImage: "checkmark.shield")
                    .font(.caption).foregroundStyle(.green)
            }
            Spacer(minLength: 6)
            Button {
                if controller.report?.profileCanRestore == true { confirm(.profileRestore) }
                else { confirm(.restore) }
            } label: { Label(t("还原", "Restore"), systemImage: "arrow.counterclockwise") }
                .buttonStyle(.bordered)
                .disabled(controller.busy || controller.blocked || (!(controller.canRestore && controller.prepared) && controller.report?.profileCanRestore != true))
            Button {
                confirm(.apply(background: eligibleBackground, upper: draft.performanceStrength, lower: draft.libraryStrength,
                               width: controller.report?.width, height: controller.report?.height, platter: eligiblePlatter))
            } label: { Text(controller.skinCompleteAvailable ? t("应用皮肤", "Apply skin") : t("应用可用图片", "Apply available images")).fontWeight(.semibold).padding(.horizontal, 9) }
                .buttonStyle(.borderedProminent).tint(red).disabled(!canApply)
        }.padding(12).background(panel)
    }

    private func confirm(_ action: NativeSkinAction) {
        controller.refreshProcesses()
        guard !controller.busy, !controller.blocked else { return }
        switch action {
        case .repair: guard controller.report?.repairAvailable == true else { return }
        case .profileCaptureStock: guard controller.report?.profileCanCaptureStock == true else { return }
        case .profileCapturePrepared: guard controller.report?.profileCanCapturePrepared == true else { return }
        case .profileActivate: guard controller.report?.profileCanActivate == true else { return }
        case .profileRestore: guard controller.report?.profileCanRestore == true else { return }
        case .profileRecover: guard controller.report?.profilePending == true else { return }
        case .profileFinalizeStock: guard controller.report?.profileCanFinalizeStock == true else { return }
        default: guard controller.prepared else { return }
        }
        pending = action
        confirmation = true
    }

    private func diagnosisLabel(_ code: String) -> String {
        switch code {
        case "ready": return t("检测通过", "Detected")
        case "no_references", "layout_missing", "cache_missing": return t("当前皮肤未初始化，无法应用。", "Skin not initialized; cannot apply.")
        case "asset_missing": return t("引用图片缺失", "Referenced image missing")
        case "reference_changed", "foreign_modification": return t("检测到外部改动", "Foreign change detected")
        case "backup_invalid": return t("备份校验失败", "Backup invalid")
        case "recovery_pending": return t("存在待恢复事务", "Recovery pending")
        case "version_unsupported": return t("该版本未验证", "Version unverified")
        case "app_missing": return t("未检测到 Serato", "Serato not found")
        default: return t("当前布局无法安全写入。", "Current layout cannot be safely changed.")
        }
    }

    private var confirmationMessage: String {
        switch pending {
        case let .some(.apply(background, _, _, _, _, platter)):
            let included = [background != nil ? t("已准备布局整体背景（分区亮度合成）", "Prepared background (baked strengths)") : nil,
                            platter != nil ? t("实验性左右共用唱盘（含圆形裁切、缩放及位置）", "Experimental shared platter (circular crop, zoom and offset)") : nil].compactMap { $0 }.joined(separator: "、")
            return t("本次仅应用：\(included)。自动备份；主题色和唱盘文字仅预览。",
                     "Apply only: \(included). Automatic backup; theme and platter text are preview only.")
        case .some(.restore):
            return t("恢复本工具备份的准备布局图片，不恢复出厂资源，不撤销第三方准备步骤。",
                     "Restore prepared images backed up by this tool; does not restore factory resources or undo third-party preparation.")
        case .some(.profileCaptureStock):
            return t("确认当前 Serato 是官方默认皮肤且已经退出？仅保存本机原始界面缓存，不修改 Serato。",
                     "Confirm stock Serato appearance and that it has quit? Save the local stock cache only; no changes to Serato.")
        case .some(.profileCapturePrepared):
            return t("确认你刚刚亲眼看到本机皮肤背景和唱盘已经正常生效，并退出 Serato 与准备工具？仅保存已生效的本机引用及其图片，用于本机以后独立切换，不会打包或导出第三方缓存。",
                     "Confirm you actually saw the working background/platter on this Mac and quit Serato and the preparation tool? Capture the local verified references and images only, for local switching; no cache distribution.")
        case .some(.profileActivate):
            return t("启用本机之前验证并保存的图片引用缓存。仅在相同安装与已知哈希匹配时恢复精确备份；不改 Serato 应用、不绕过 Qt 的检查。重新打开 Serato 后检查显示。",
                     "Restore the exact locally captured reference cache only on this matching build and known source hashes. No app bundle changes or Qt bypass; reopen Serato and verify.")
        case .some(.profileRestore):
            return t("还原保存的原始引用缓存，仅恢复已核验的图片引用范围，不保证还原其他工具修改的全部主题色。当前图片原文件与备份保留。",
                     "Restore the original verified reference cache scope, not unrelated accent changes. Existing image files and backups are preserved.")
        case .some(.profileRecover):
            return t("安全恢复上次中断的操作？","Recover the interrupted local operation?")
        case .some(.profileFinalizeStock):
            return t("原始皮肤已核验，仅完成本机还原记录。","Stock skin verified; finalize only the local restore record.")
        case .some(.repair):
            switch controller.report?.repairAction {
            case "snapshot":
                return t("确认备份已检测并核验的准备布局原图？不会修改 Serato 图片或应用本体。",
                         "Back up verified prepared originals? Does not alter Serato images or the app.")
            case "recover":
                return t("确认根据本工具验证过的事务记录恢复上次中断操作？不会覆盖外部改动。",
                         "Recover an interrupted DJ NB transaction from its verified journal? No foreign changes are overwritten.")
            case "recreate":
                return t("确认使用本工具哈希校验通过的原备份恢复缺失、且仍被明确引用的图片？不会初始化官方原版。",
                         "Recreate the exact missing, still-referenced image from a hash-verified DJ NB backup? Does not initialize stock layouts.")
            default:
                return t("当前未发现可安全修复的项目。", "No safe repair item detected.")
            }
        default:
            return t("确认继续？", "Continue?")
        }
    }
}

@MainActor
private struct PlatterCropThumbnail: View {
    let data: Data?
    @Binding var transform: PlatterTransform
    @State private var dragStart: PlatterTransform?
    var body: some View {
        GeometryReader { geo in
            let d = min(geo.size.width, geo.size.height)
            ZStack(alignment: .topLeading) {
                Circle().fill(Color(themeHex:"#151515"))
                if let data, let image = ImageAssets.preview(data),
                   let placement = SkinPreviewLayout.platterPlacement(sourceWidth: Double(image.size.width),
                        sourceHeight: Double(image.size.height), diameter: Double(d), zoom: transform.zoom,
                        horizontal: transform.horizontal, vertical: transform.vertical) {
                    Image(nsImage: image).resizable().frame(width: placement.width,height: placement.height)
                        .position(x: placement.midX,y: placement.midY)
                } else {
                    Image(systemName: "opticaldisc").font(.system(size: 26)).foregroundStyle(.secondary)
                        .frame(width: d,height: d)
                }
            }.frame(width:d,height:d).clipShape(Circle())
            .overlay(Circle().strokeBorder(Color.white.opacity(0.22)))
            .contentShape(Circle())
            .gesture(DragGesture(minimumDistance: 1)
                .onChanged { event in
                    guard data != nil, d > 0 else { return }
                    if dragStart == nil { dragStart = transform }
                    guard let start = dragStart else { return }
                    transform.horizontal = max(-1,min(1,start.horizontal + Double(event.translation.width/d)*2))
                    transform.vertical = max(-1,min(1,start.vertical + Double(event.translation.height/d)*2))
                }.onEnded { _ in dragStart = nil })
        }
    }
}
