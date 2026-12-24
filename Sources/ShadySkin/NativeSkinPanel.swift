import SwiftUI
import AppKit
import Combine
import Foundation
import UniformTypeIdentifiers
import ShadyCore

/// Native assets are a separate operation from the independent theme studio.
/// No code in this panel bootstraps or patches a Serato installation.
private struct NativeSkinReport: Decodable, Sendable {
    let ok: Bool
    let message: String
    let prepared: Bool?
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
    let profileMessage: String?

    enum CodingKeys: String, CodingKey {
        case ok, message, prepared, background, platter, version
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
    }
}

private enum NativeSkinAction: Sendable {
    case inspect
    case apply(background: Data?, upper: Double, lower: Double, width: Int?, height: Int?, platter: PlatterAsset?)
    case restore
    case repair
    case profileCaptureStock
    case profileCapturePrepared
    case profileActivate
    case profileRestore
    case profileRecover

    var writesAssets: Bool {
        if case .inspect = self { return false }
        return true
    }
    var changesDisplay:Bool {
        switch self {
        case .inspect,.profileCaptureStock,.profileCapturePrepared:return false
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
private final class NativeSkinController: ObservableObject {
    @Published private(set) var report: NativeSkinReport?
    @Published private(set) var busy = false
    @Published private(set) var error: String?
    @Published private(set) var result: String?
    @Published private(set) var restartPending = false
    @Published private(set) var runningApps: [String] = []

    var blocked: Bool { !runningApps.isEmpty }
    var prepared: Bool { report?.ok == true && report?.prepared == true && report?.versionVerified == true }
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

    func execute(_ action: NativeSkinAction) {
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
                let response = try await Task.detached(priority: .userInitiated) {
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
        }
    }
}


@MainActor
struct NativeSkinPanel: View {
    let english: Bool
    @Binding var draft: SeratoSkinDraft
    @StateObject private var controller = NativeSkinController()
    @State private var pending: NativeSkinAction?
    @State private var confirmation = false
    @State private var repairAfterInspect = false
    @State private var customized = false
    @State private var exampleTracks = true
    @State private var sharedPlatter: SharedPlatter = .none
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
        .task {
            controller.refreshProcesses()
            if controller.report == nil { controller.execute(.inspect) }
        }
        .onReceive(NSWorkspace.shared.notificationCenter.publisher(for: NSWorkspace.didLaunchApplicationNotification)) { _ in
            controller.refreshProcesses()
        }
        .onReceive(NSWorkspace.shared.notificationCenter.publisher(for: NSWorkspace.didTerminateApplicationNotification)) { _ in
            controller.refreshProcesses()
        }
        .onChange(of: controller.busy) { busy in
            if !busy && repairAfterInspect {
                repairAfterInspect = false
                if controller.report?.repairAvailable == true && controller.error == nil {
                    confirm(.repair)
                }
            }
        }
        .alert(t("确认原生图片操作？", "Confirm native image operation?"), isPresented: $confirmation) {
            Button(t("取消", "Cancel"), role: .cancel) { pending = nil }
            Button(t("确认", "Confirm")) {
                if let action = pending { controller.execute(action) }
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
                Text(t("根据真实 Serato 4.0 扩展双唱盘布局绘制；不是实时截图。界面颜色、左右独立唱盘仅为设计预览，是否可应用由下方原生能力检测决定。",
                       "Drawn from the Serato 4.0 extended two-deck layout; not a live screenshot. Native availability of interface colors and independent platters is shown below."))
                    .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                compatibilityPanel
            }.padding(16)
        }.frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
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
            Text(t("同一张图连续铺满，亮度分别调节；原生定位仍需实机检查。",
                   "One continuous image with separate strengths; native positioning needs testing."))
                .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            Divider()
            themeColors
            Divider()
            Text(t("唱盘图案", "Platter artwork")).font(.headline)
            platterPicker(t("左唱盘", "Left platter"), data: draft.leftPlatter,
                          field: \.leftPlatter, transform: $draft.leftTransform)
            Divider()
            platterPicker(t("右唱盘", "Right platter"), data: draft.rightPlatter,
                          field: \.rightPlatter, transform: $draft.rightTransform)
            Text(t("原生共用唱盘（实验）", "Native shared platter (experimental)"))
                .font(.caption.weight(.medium))
            Picker(t("实际应用", "Actual application"), selection: $sharedPlatter) {
                Text(t("不替换", "Do not replace")).tag(SharedPlatter.none)
                Text(t("左右均用左图", "Use left for both")).tag(SharedPlatter.left)
                Text(t("左右均用右图", "Use right for both")).tag(SharedPlatter.right)
            }.labelsHidden()
            .disabled(!canPlatter)
            Text(t("检测到的原生共用布局无法分别写入两张图。所选侧的缩放、移动与圆形裁切将合成为真正的共用 PNG；独立图案仍可预览。",
                   "Prepared native layout uses one image. The chosen side’s zoom, position and circular crop are rendered into its actual shared PNG. Separate images remain previewable."))
                .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            Divider()
            Button(t("重置视觉草稿", "Reset visual draft")) {
                draft = SeratoSkinDraft()
                sharedPlatter = .none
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
            Text(t("主题色预览包含 BPM、经过/剩余时间、变速百分比和播放指针；双层描边保持清晰。歌曲标签、调性和 Cue 颜色不变。原生文字、指针与主题色未验证，仅预览。",
                   "Theme preview includes BPM, elapsed/remaining time, pitch and pointer with contrast outlines. Track tags, key and cue colors stay unchanged. Native text/pointer/accent are unverified and preview-only."))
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
                        if chooseImage(field) { transform.wrappedValue = PlatterTransform() }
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

    private var compatibilityPanel: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Label(controller.prepared ? t("已检测到兼容的准备布局", "Compatible prepared layout detected") :
                        t("原生布局尚未验证", "Native layout not verified"),
                      systemImage: controller.prepared ? "checkmark.shield" : "exclamationmark.triangle")
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(controller.prepared ? Color.green : Color.orange)
                Spacer()
                if let version = controller.report?.version, !version.isEmpty { Text("Serato \(version)").font(.caption.monospaced()) }
                if controller.busy { ProgressView().controlSize(.small) }
                Button(t("重新检测", "Inspect")) { controller.execute(.inspect) }
                    .buttonStyle(.bordered).disabled(controller.busy)
            }
            HStack {
                Button {
                    // Always recheck references and hashes before proposing a write.
                    repairAfterInspect = true
                    controller.execute(.inspect)
                } label: { Label(t("一键检测与修复", "Detect & repair"), systemImage: "wrench.and.screwdriver") }
                    .buttonStyle(.borderedProminent).tint(red)
                    .disabled(controller.busy)
                if let code = controller.report?.diagnosisCode {
                    Text(diagnosisLabel(code)).font(.caption.weight(.medium)).foregroundStyle(.secondary)
                }
            }
            if let total=controller.report?.cacheCount,let referenced=controller.report?.referenceCacheCount {
                Text(t("已检测 \(total) 个界面缓存 · \(referenced) 个包含有效图片引用", "Inspected \(total) UI cache files · \(referenced) contain verified image references"))
                    .font(.caption.monospacedDigit()).foregroundStyle(referenced>0 ? Color.green : Color.orange)
                if let orphan=controller.report?.orphanImageCount,orphan>0 {
                    Text(t("另有 \(orphan) 张残留图片未被当前界面引用，不会替换。","\(orphan) leftover images are not referenced; they will not be replaced."))
                        .font(.caption2).foregroundStyle(.secondary)
                }
            }
            localProfilePanel
            Text(t("仅修复本工具可核验的准备布局图片：未初始化或外部改动的布局不会自动覆盖。",
                   "Repair only verifies prepared image references and trusted DJ NB backups. Stock or foreign changes are never overwritten."))
                .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            Text(t("4.0.0 实机验证基线。后续版本未经验证时不会写入；全新安装不能由本工具自动准备。仅能备份及还原已准备布局的已识别图片，不能恢复官方出厂资源。",
                   "4.0.0 is the hardware-test baseline. Unverified versions cannot be modified. Fresh installations cannot be prepared here; only identified prepared images can be backed up/restored, not factory resources."))
                .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            HStack(spacing: 13) {
                capability(t("背景图片", "Background"), canBackground)
                capability(t("共用唱盘", "Shared platter"), canPlatter)
                capability(t("主题颜色", "Theme color"), false)
                capability(t("唱盘文字/指针", "Platter text/pointer"), false)
            }
            if let result = controller.result {
                Label(result, systemImage: "checkmark.circle").foregroundStyle(.green).font(.caption).textSelection(.enabled)
            } else if let message = controller.report?.message {
                Text(message).font(.caption).foregroundStyle(.secondary).textSelection(.enabled)
            }
            if let error = controller.error {
                Label(error, systemImage: "exclamationmark.circle").foregroundStyle(.orange).font(.caption).textSelection(.enabled)
            }
            if controller.blocked {
                Label(t("退出 Serato 与 SSkin 后才能应用或还原。", "Quit Serato and SSkin before applying or restoring."),
                      systemImage: "exclamationmark.triangle").font(.caption).foregroundStyle(.orange)
            }
            if controller.restartPending {
                Text(t("图片操作已返回成功，请重新打开 Serato 核验。尚未确认实际显示效果。",
                       "Image operation succeeded; reopen Serato and check. Display result is not yet verified."))
                    .font(.caption).foregroundStyle(.orange)
            }
        }.padding(12).background(panel, in: RoundedRectangle(cornerRadius: 8))
    }

    private var localProfilePanel: some View {
        VStack(alignment:.leading,spacing:8) {
            Label(t("一次性本机皮肤配置","One-time local skin profile"),systemImage:"archivebox")
                .font(.subheadline.weight(.semibold))
            Text(t("首次保存官方状态与已生效配置。之后 DJ NB 直接更换图片，已捕获的引用布局可在同一台 Mac、同一版 Serato 上切换，无需每次打开 SSkin。",
                   "Capture the stock and working local states once. Then DJ NB can replace images and switch the captured references on the same Mac and Serato build without reopening SSkin."))
                .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal:false,vertical:true)
            HStack(spacing:12) {
                capability(t("默认引用备份","Stock reference backup"),controller.report?.profileStockSaved==true)
                capability(t("本机配置已保存","Local profile saved"),controller.report?.profilePreparedSaved==true)
                if let count=controller.report?.profileTargetCount,count>0 {
                    Text(t("\(count) 个已验证引用缓存","\(count) verified reference caches")).font(.caption2).foregroundStyle(.secondary)
                }
            }
            HStack {
                Button(t("1. 保存官方状态","1. Capture stock")) { confirm(.profileCaptureStock) }
                    .buttonStyle(.bordered).disabled(controller.busy || controller.blocked || controller.report?.profileCanCaptureStock != true)
                Button(t("2. 保存已生效配置","2. Capture working profile")) { confirm(.profileCapturePrepared) }
                    .buttonStyle(.bordered).disabled(controller.busy || controller.blocked || controller.report?.profileCanCapturePrepared != true)
            }
            HStack {
                Button(t("启用本机配置","Enable local profile")) { confirm(.profileActivate) }
                    .buttonStyle(.borderedProminent).tint(red).disabled(controller.busy || controller.blocked || controller.report?.profileCanActivate != true)
                Button(t("还原原始引用","Restore original references")) { confirm(.profileRestore) }
                    .buttonStyle(.bordered).disabled(controller.busy || controller.blocked || controller.report?.profileCanRestore != true)
                if controller.report?.profilePending==true {
                    Button(t("恢复中断事务","Recover transaction")) { confirm(.profileRecover) }
                        .buttonStyle(.bordered).disabled(controller.busy || controller.blocked)
                }
            }
            if let message=controller.report?.profileMessage,!message.isEmpty {
                Text(message).font(.caption2).foregroundStyle(.secondary).fixedSize(horizontal:false,vertical:true)
            }
            Text(t("只备份本机实际加载的已验证引用缓存，不导入外部缓存、不修改签名应用或绕过 Qt 校验。初次建立原生引用仍需一次准备；其他未验证的主题色等不属于此还原范围。",
                   "Only snapshot locally active verified reference caches. No foreign cache import, app bundle changes or validation bypass. First-time reference preparation is still required; unverified accent and other assets are outside this restore scope."))
                .font(.caption2).foregroundStyle(.secondary).fixedSize(horizontal:false,vertical:true)
        }.padding(10).background(Color.primary.opacity(0.035),in:RoundedRectangle(cornerRadius:7))
    }

    private func capability(_ title: String, _ available: Bool) -> some View {
        Label(title, systemImage: available ? "checkmark.circle" : "minus.circle")
            .font(.caption).foregroundStyle(available ? Color.green : Color.secondary)
    }

    private var bottomBar: some View {
        HStack(spacing: 12) {
            Image(systemName: controller.report?.backupComplete == true ? "checkmark.shield.fill" : "shield.lefthalf.filled")
                .foregroundStyle(controller.report?.backupComplete == true ? Color.green : Color.secondary)
            VStack(alignment: .leading, spacing: 3) {
                Text(controller.report?.backupComplete == true ?
                     t("准备布局图片已备份", "Prepared images backed up") :
                     t("首次应用前自动备份准备布局图片", "Backup prepared images before first apply"))
                    .font(.caption.weight(.semibold))
                Text(t("不修改应用本体、曲库或音频。原生主题色、唱盘文字/指针及左右独立图案仅预览。",
                       "App bundle, library and audio unchanged. Accent, platter text/pointer and separate artwork are preview-only."))
                    .font(.caption2).foregroundStyle(.secondary)
            }
            Spacer(minLength: 6)
            Button {
                confirm(.restore)
            } label: { Label(t("还原已备份图片", "Restore backed-up images"), systemImage: "arrow.counterclockwise") }
                .buttonStyle(.bordered)
                .disabled(controller.busy || controller.blocked || !controller.canRestore || !controller.prepared)
            Button {
                confirm(.apply(background: eligibleBackground, upper: draft.performanceStrength, lower: draft.libraryStrength,
                               width: controller.report?.width, height: controller.report?.height, platter: eligiblePlatter))
            } label: { Text(t("应用已支持图片", "Apply supported images")).fontWeight(.semibold).padding(.horizontal, 9) }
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
        default: guard controller.prepared else { return }
        }
        pending = action
        confirmation = true
    }

    private func diagnosisLabel(_ code: String) -> String {
        switch code {
        case "ready": return t("检测通过", "Detected")
        case "no_references", "layout_missing", "cache_missing": return t("未准备／无受支持引用", "No supported prepared references")
        case "asset_missing": return t("引用图片缺失", "Referenced image missing")
        case "reference_changed", "foreign_modification": return t("检测到外部改动", "Foreign change detected")
        case "backup_invalid": return t("备份校验失败", "Backup invalid")
        case "recovery_pending": return t("存在待恢复事务", "Recovery pending")
        case "version_unsupported": return t("该版本未验证", "Version unverified")
        case "app_missing": return t("未检测到 Serato", "Serato not found")
        default: return t("详见检测报告", "See diagnostic report")
        }
    }

    private var confirmationMessage: String {
        switch pending {
        case let .some(.apply(background, _, _, _, _, platter)):
            let included = [background != nil ? t("已准备布局整体背景（分区亮度合成）", "Prepared background (baked strengths)") : nil,
                            platter != nil ? t("实验性左右共用唱盘（含圆形裁切、缩放及位置）", "Experimental shared platter (circular crop, zoom and offset)") : nil].compactMap { $0 }.joined(separator: "、")
            return t("本次仅应用：\(included)。先备份检测到的原图。原生主题色和左右独立唱盘不应用。重新打开 Serato 后检查实际显示。",
                     "Apply only: \(included). Back up detected originals first. Accent and independent platters are not applied. Check display after reopening Serato.")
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
            return t("确认使用本机事务记录安全恢复中断的引用配置切换？不会覆盖未知外部修改。","Recover a locally recorded interrupted profile switch? Unknown foreign changes are not overwritten.")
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
