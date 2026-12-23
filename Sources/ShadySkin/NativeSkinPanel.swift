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

    enum CodingKeys: String, CodingKey {
        case ok, message, prepared, background, platter
        case hasBackup = "has_backup"
    }
}

private enum NativeSkinAction: Sendable {
    case inspect
    case background(URL)
    case platter(URL)
    case restore

    var writesAssets: Bool {
        if case .inspect = self { return false }
        return true
    }

}

/// Small CLI adapter. The same frozen helper bundled for FLOW exposes --native-skin.
/// stdout must contain one JSON report; nothing writes into a Serato app bundle.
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
        case .background(let source), .platter(let source):
            let png = try ImageAssets.normalized(source)
            let directory = FileManager.default.temporaryDirectory
                .appendingPathComponent("DJ-NB-native-\(UUID().uuidString)", isDirectory: true)
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false,
                                                    attributes: [.posixPermissions: 0o700])
            tempDirectory = directory
            let output = directory.appendingPathComponent("artwork.png")
            try png.write(to: output, options: .atomic)
            arguments.append("apply")
            switch action {
            case .background: arguments.append("--background")
            case .platter: arguments.append("--platter")
            default: break
            }
            // Resolve macOS /var -> /private/var for the strict no-symlink CLI.
            arguments.append(output.resolvingSymlinksInPath().path)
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
    var prepared: Bool { report?.ok == true && report?.prepared == true }
    var canRestore: Bool { report?.hasBackup == true }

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
    @StateObject private var controller = NativeSkinController()
    @State private var pending: NativeSkinAction?
    @State private var showingConfirmation = false
    @State private var inspected = false
    private let panel = Color(red: 0.085, green: 0.086, blue: 0.102)
    private let canvas = Color(red: 0.046, green: 0.047, blue: 0.058)
    private let red = Color(red: 0.96, green: 0.24, blue: 0.30)
    private func t(_ zh: String, _ en: String) -> String { english ? en : zh }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 15) {
                VStack(alignment: .leading, spacing: 8) {
                    Text("SKIN / PREPARED LAYOUT")
                        .font(.system(size: 11, weight: .heavy, design: .monospaced))
                        .tracking(2).foregroundStyle(red)
                    Text(t("原生换肤 · 已准备布局", "Native skin · prepared layout"))
                        .font(.system(size: 28, weight: .black))
                    Text(t("仅支持已准备好的 Serato DJ Pro 4.0.0 布局。不配置全新安装、不修改应用本体，也不改音乐库。",
                           "Only supports an already prepared Serato DJ Pro 4.0.0 layout. Does not prepare fresh installations, modify the app bundle, or change your library."))
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                    HStack {
                        if controller.busy {
                            ProgressView().controlSize(.small)
                            Text(t("正在处理…", "Working…")).font(.caption)
                        } else {
                            statusLabel
                        }
                        Spacer(minLength: 6)
                        Button(t("重新检测布局", "Inspect layout")) { controller.execute(.inspect) }
                            .buttonStyle(.borderedProminent).tint(red)
                            .disabled(controller.busy)
                    }
                }
                .padding(19).frame(maxWidth: .infinity, alignment: .leading)
                .background(panel, in: RoundedRectangle(cornerRadius: 10))

                if controller.blocked {
                    Label(t("检测到 Serato 或 SSkin 正在运行。请完整退出这些应用再应用或还原。",
                            "Serato or SSkin is running. Quit these applications before applying or restoring."),
                          systemImage: "exclamationmark.triangle.fill")
                        .foregroundStyle(.orange)
                        .padding(12).frame(maxWidth: .infinity, alignment: .leading)
                        .background(panel, in: RoundedRectangle(cornerRadius: 7))
                    Text(controller.runningApps.joined(separator: " · ")).font(.caption).foregroundStyle(.secondary)
                }

                HStack(alignment: .top, spacing: 12) {
                    targetCard(
                        code: "01 / BACKGROUND", icon: "rectangle.inset.filled",
                        title: t("整体背景", "Whole background"),
                        detail: t("替换已准备布局中的原生整体背景图片。独立工作室的分区配置不会自动应用。",
                                  "Replace the actual whole-background image used by the prepared layout. Per-region studio settings are not applied."),
                        available: controller.prepared && controller.report?.background == true,
                        actionLabel: t("选择背景图片…", "Choose background…"),
                        action: { chooseImage(platter: false) }
                    )
                    targetCard(
                        code: "02 / PLATTER", icon: "opticaldisc",
                        title: t("共用唱盘 · 实验", "Shared platter · experimental"),
                        detail: t("现有布局引用同一唱盘图；左右唱盘不能分别原生替换。该功能仍需实机验证。",
                                  "The layout references a shared platter image; independent left/right native artwork is unavailable. Hardware verification is still required."),
                        available: controller.prepared && controller.report?.platter == true,
                        actionLabel: t("选择唱盘图片…", "Choose platter…"),
                        action: { chooseImage(platter: true) }
                    )
                }

                VStack(alignment: .leading, spacing: 8) {
                    Label(t("安全备份与还原", "Safety backup & restore"), systemImage: "archivebox")
                        .font(.headline)
                    Text(controller.canRestore ? t("检测到本工具创建的原生图片备份。", "A native image backup from this tool was detected.") :
                            t("尚未检测到本工具的原生备份。应用前需成功建立备份。", "No native backup detected. A backup must be created successfully before applying."))
                        .font(.caption).foregroundStyle(.secondary)
                    Button { confirm(.restore) } label: {
                        Label(t("还原已备份的原生图片", "Restore backed-up native images"), systemImage: "arrow.counterclockwise")
                    }.buttonStyle(.bordered)
                     .disabled(controller.busy || controller.blocked || !controller.canRestore || !controller.prepared)
                    Text(t("此还原仅针对本工具备份的布局图片，不撤销第三方布局准备。", "Restore covers only layout images backed up by this tool; it does not undo third-party layout preparation."))
                        .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                }.padding(15).frame(maxWidth: .infinity, alignment: .leading)
                 .background(panel, in: RoundedRectangle(cornerRadius: 8))

                if let result = controller.result {
                    Label(result, systemImage: "checkmark.circle")
                        .foregroundStyle(.green).textSelection(.enabled)
                        .padding(12).frame(maxWidth: .infinity, alignment: .leading)
                        .background(panel, in: RoundedRectangle(cornerRadius: 8))
                }
                if let error = controller.error {
                    Label(error, systemImage: "exclamationmark.circle")
                        .foregroundStyle(.orange).textSelection(.enabled)
                        .padding(12).frame(maxWidth: .infinity, alignment: .leading)
                        .background(panel, in: RoundedRectangle(cornerRadius: 8))
                }
                if controller.restartPending {
                    Text(t("图片操作已返回成功。请重新打开 Serato，确认实际显示效果；此处不代表已实机验证本次换肤。",
                           "The image operation reported success. Reopen Serato and visually check the result; this is not proof that this skin is displayed."))
                        .font(.callout).foregroundStyle(.orange)
                        .padding(12).frame(maxWidth: .infinity, alignment: .leading)
                        .background(panel, in: RoundedRectangle(cornerRadius: 8))
                }
            }.padding(22).frame(maxWidth: 1020, alignment: .leading)
             .frame(maxWidth: .infinity)
        }
        .task {
            controller.refreshProcesses()
            if !inspected {
                inspected = true
                controller.execute(.inspect)
            }
        }
        .onReceive(NSWorkspace.shared.notificationCenter.publisher(for: NSWorkspace.didLaunchApplicationNotification)) { _ in
            controller.refreshProcesses()
        }
        .onReceive(NSWorkspace.shared.notificationCenter.publisher(for: NSWorkspace.didTerminateApplicationNotification)) { _ in
            controller.refreshProcesses()
        }
        .alert(t("确认原生图片操作？", "Confirm native image operation?"), isPresented: $showingConfirmation) {
            Button(t("取消", "Cancel"), role: .cancel) { pending = nil }
            Button(t("确认", "Confirm")) {
                if let action = pending { controller.execute(action) }
                pending = nil
            }
        } message: {
            Text(confirmationMessage)
        }
    }

    private var statusLabel: some View {
        let available = controller.prepared
        let checked = controller.report != nil
        return Label(available ? t("兼容已准备布局", "Prepared layout detected") :
                        checked ? t("未满足准备条件", "Prepared layout unavailable") : t("尚未检测", "Not inspected"),
                     systemImage: available ? "checkmark.shield" : "exclamationmark.triangle")
            .font(.subheadline.weight(.semibold))
            .foregroundStyle(available ? Color.green : Color.orange)
    }

    private var confirmationMessage: String {
        switch pending {
        case .some(.background(let url)):
            return t("选择了 \(url.lastPathComponent)。仅替换已准备布局的整体背景。原图必须先安全备份，完成后需重新打开 Serato 检查。",
                     "Selected \(url.lastPathComponent). Replace only the prepared layout's whole background. A safe original backup is required first; reopen Serato to check.")
        case .some(.platter(let url)):
            return t("选择了 \(url.lastPathComponent)。实验性替换共用唱盘（左右共用），并备份原图。完成后需要重新打开 Serato 检查。",
                     "Selected \(url.lastPathComponent). Experimental replacement of the shared platter with an original backup. Reopen Serato and check.")
        case .some(.restore):
            return t("恢复本工具保存的原生布局图片备份。当前自定义图片将被替换；不会重置 Serato 曲库或撤销布局准备。",
                     "Restore native layout image backups saved by this tool. Current custom images will be replaced. This does not reset the Serato library or undo preparation.")
        case .none, .some(.inspect):
            return t("确认继续？", "Continue?")
        }
    }

    private func targetCard(code: String, icon: String, title: String, detail: String, available: Bool,
                            actionLabel: String, action: @escaping () -> Void) -> some View {
        VStack(alignment: .leading, spacing: 11) {
            HStack {
                Text(code).font(.system(size: 10, weight: .heavy, design: .monospaced)).tracking(1)
                    .foregroundStyle(red)
                Spacer()
                Image(systemName: icon).font(.title2.weight(.semibold)).foregroundStyle(red)
            }
            Text(title).font(.title3.bold())
            Text(detail).font(.caption).foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
                .frame(minHeight: 65, alignment: .topLeading)
            Label(available ? t("检测到候选图片", "Candidate detected") : t("候选不可用", "Candidate unavailable"),
                  systemImage: available ? "checkmark.circle" : "exclamationmark.circle")
                .font(.caption).foregroundStyle(available ? Color.green : Color.secondary)
            Button(actionLabel, action: action)
                .buttonStyle(.borderedProminent).tint(red)
                .disabled(!available || controller.busy || controller.blocked)
        }.padding(16).frame(maxWidth: .infinity, alignment: .topLeading)
         .background(panel, in: RoundedRectangle(cornerRadius: 9))
         .overlay(RoundedRectangle(cornerRadius: 9).strokeBorder(Color.white.opacity(0.10)))
    }

    private func chooseImage(platter: Bool) {
        controller.refreshProcesses()
        guard !controller.blocked, !controller.busy, controller.prepared else { return }
        let picker = NSOpenPanel()
        picker.canChooseDirectories = false
        picker.canChooseFiles = true
        picker.allowsMultipleSelection = false
        picker.allowedContentTypes = [.image]
        guard picker.runModal() == .OK, let url = picker.url else { return }
        confirm(platter ? .platter(url) : .background(url))
    }

    private func confirm(_ action: NativeSkinAction) {
        controller.refreshProcesses()
        guard !controller.busy, !controller.blocked else { return }
        pending = action
        showingConfirmation = true
    }
}
