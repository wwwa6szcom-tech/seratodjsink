import SwiftUI
import AppKit
import Combine
import Foundation
import UniformTypeIdentifiers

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

    enum CodingKeys: String, CodingKey {
        case ok, message, prepared, background, platter, version
        case hasBackup = "has_backup", versionVerified = "version_verified"
        case width = "background_width", height = "background_height"
        case factoryStockBackup = "factory_stock_backup", nativeThemeColor = "native_theme_color"
        case independentPlatters = "independent_platters", backgroundRegionsBaked = "background_regions_baked"
        case backupComplete = "backup_complete", backupScope = "backup_scope"
    }
}

private enum NativeSkinAction: Sendable {
    case inspect
    case apply(background: Data?, upper: Double, lower: Double, width: Int?, height: Int?, platter: Data?)
    case restore

    var writesAssets: Bool {
        if case .inspect = self { return false }
        return true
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
                try platter.write(to: output, options: .atomic)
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
                    if action.writesAssets { self.restartPending = true }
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
    @State private var customized = false
    @State private var exampleTracks = true
    @State private var sharedPlatter: SharedPlatter = .none
    @State private var importError: String?
    private let panel = Color(themeHex: "#111216")
    private let canvas = Color(themeHex: "#0B0C0E")
    private let red = Color(themeHex: "#EF1744")
    private let separator = Color.white.opacity(0.12)

    private enum SharedPlatter: String, CaseIterable {
        case none, left, right
    }

    private func t(_ zh: String, _ en: String) -> String { english ? en : zh }
    private var color: Color { Color(themeHex: draft.accentHex) }
    private var canBackground: Bool { controller.prepared && controller.report?.background == true && controller.report?.backgroundRegionsBaked == true }
    private var canPlatter: Bool { controller.prepared && controller.report?.platter == true }
    private var eligibleBackground: Data? { canBackground ? draft.wallpaper : nil }
    private var eligiblePlatter: Data? {
        guard canPlatter else { return nil }
        switch sharedPlatter {
        case .none: return nil
        case .left: return draft.leftPlatter
        case .right: return draft.rightPlatter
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
                    chooseImage(\.wallpaper)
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
            HStack(alignment: .top, spacing: 8) {
                platterPicker(t("左唱盘", "Left"), data: draft.leftPlatter, field: \.leftPlatter)
                platterPicker(t("右唱盘", "Right"), data: draft.rightPlatter, field: \.rightPlatter)
            }
            Text(t("原生共用唱盘（实验）", "Native shared platter (experimental)"))
                .font(.caption.weight(.medium))
            Picker(t("实际应用", "Actual application"), selection: $sharedPlatter) {
                Text(t("不替换", "Do not replace")).tag(SharedPlatter.none)
                Text(t("左右均用左图", "Use left for both")).tag(SharedPlatter.left)
                Text(t("左右均用右图", "Use right for both")).tag(SharedPlatter.right)
            }.labelsHidden()
            .disabled(!canPlatter)
            Text(t("检测到的原生共用布局无法分别写入两张图。选择一张明确用于左右两边；独立图案仍可预览。",
                   "Prepared native layout uses shared artwork. Explicitly choose one image for both; individual images remain previewable."))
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
            Text(t("歌曲自设颜色、调性编码不随主题改变。原生主题色当前仅预览，不写入 Serato。",
                   "Track tags and harmonic keys remain unchanged. Native accent is preview-only; never written to Serato."))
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

    private func platterPicker(_ title: String, data: Data?, field: WritableKeyPath<SeratoSkinDraft, Data?>) -> some View {
        VStack(spacing: 6) {
            artworkThumbnail(data, circle: true).frame(width: 76, height: 76)
            Text(title).font(.caption)
            Button { chooseImage(field) } label: { Label(t("上传", "Upload"), systemImage: "square.and.arrow.up") }
                .buttonStyle(.bordered)
            if data != nil {
                Button(t("清除", "Clear")) {
                    draft[keyPath: field] = nil
                    customized = true
                }.buttonStyle(.plain).font(.caption2).foregroundStyle(.secondary)
            }
        }.frame(maxWidth: .infinity)
    }

    private func chooseImage(_ field: WritableKeyPath<SeratoSkinDraft, Data?>) {
        let picker = NSOpenPanel()
        picker.canChooseDirectories = false
        picker.canChooseFiles = true
        picker.allowsMultipleSelection = false
        picker.allowedContentTypes = [.image]
        guard picker.runModal() == .OK, let url = picker.url else { return }
        do {
            draft[keyPath: field] = try ImageAssets.normalized(url)
            customized = true
            importError = nil
        } catch {
            importError = t("图片无法读取或超过大小限制。", "Cannot read image or exceeds size limit.")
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
            Text(t("4.0.0 实机验证基线。后续版本未经验证时不会写入；全新安装不能由本工具自动准备。仅能备份及还原已准备布局的已识别图片，不能恢复官方出厂资源。",
                   "4.0.0 is the hardware-test baseline. Unverified versions cannot be modified. Fresh installations cannot be prepared here; only identified prepared images can be backed up/restored, not factory resources."))
                .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            HStack(spacing: 13) {
                capability(t("背景图片", "Background"), canBackground)
                capability(t("共用唱盘", "Shared platter"), canPlatter)
                capability(t("主题颜色", "Theme color"), false)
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
                Text(t("不修改应用本体、曲库或音频。主题色及左右独立唱盘仅预览。",
                       "App bundle, library and audio unchanged. Accent and separate platters are preview-only."))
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
        guard !controller.busy, !controller.blocked, controller.prepared else { return }
        pending = action
        confirmation = true
    }

    private var confirmationMessage: String {
        switch pending {
        case let .some(.apply(background, _, _, _, _, platter)):
            let included = [background != nil ? t("已准备布局整体背景（分区亮度合成）", "Prepared background (baked strengths)") : nil,
                            platter != nil ? t("实验性左右共用唱盘", "Experimental shared platter") : nil].compactMap { $0 }.joined(separator: "、")
            return t("本次仅应用：\(included)。先备份检测到的原图。原生主题色和左右独立唱盘不应用。重新打开 Serato 后检查实际显示。",
                     "Apply only: \(included). Back up detected originals first. Accent and independent platters are not applied. Check display after reopening Serato.")
        case .some(.restore):
            return t("恢复本工具备份的准备布局图片，不恢复出厂资源，不撤销第三方准备步骤。",
                     "Restore prepared images backed up by this tool; does not restore factory resources or undo third-party preparation.")
        default:
            return t("确认继续？", "Continue?")
        }
    }
}
