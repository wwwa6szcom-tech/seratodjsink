import SwiftUI
import Foundation
import AppKit

/// Launches the independent Flow worker/UI; the original theme model stays isolated.
@MainActor
final class FlowLauncher: ObservableObject {
    @Published private(set) var running = false
    @Published private(set) var errorMessage: String?
    private var process: Process?

    private var sourceDirectory: URL {
        if let resources = Bundle.main.resourceURL {
            let bundled = resources.appendingPathComponent("Flow")
            if FileManager.default.fileExists(atPath: bundled.appendingPathComponent("main.py").path) { return bundled }
        }
        return URL(fileURLWithPath: #filePath).deletingLastPathComponent()
            .deletingLastPathComponent().deletingLastPathComponent().appendingPathComponent("Flow")
    }

    // Preserve the pre-rename runtime location so existing installs continue to work.
    private var pythonURL: URL {
        FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/Application Support/SHADY DJ/FlowRuntime/bin/python")
    }

    func launch(english: Bool) {
        guard !running else { return }
        errorMessage = nil
        let child = Process()
        // Installed DMG: launch the signed, frozen helper inside this same bundle.
        let embedded = Bundle.main.bundleURL
            .appendingPathComponent("Contents/Helpers/DJ NB Flow.app/Contents/MacOS/DJ NB Flow")
        if FileManager.default.isExecutableFile(atPath: embedded.path) {
            child.executableURL = embedded
            child.arguments = []
            child.currentDirectoryURL = FileManager.default.homeDirectoryForCurrentUser
        } else {
            // Keep the source-build workflow for contributors.
            let entry = sourceDirectory.appendingPathComponent("main.py")
            guard FileManager.default.isExecutableFile(atPath: pythonURL.path) else {
                errorMessage = english ? "The Flow runtime is missing. Download the complete DJ NB DMG." :
                    "缺少 Flow 运行环境，请下载完整 DJ NB DMG 安装包。"
                return
            }
            guard FileManager.default.isReadableFile(atPath: entry.path) else {
                errorMessage = english ? "Flow source was not found. Rebuild the app." : "找不到 Flow 模块，请重新构建应用。"
                return
            }
            child.executableURL = pythonURL
            child.arguments = [entry.path]
            child.currentDirectoryURL = sourceDirectory
        }
        var env = ProcessInfo.processInfo.environment
        env["SHADY_FLOW_LANG"] = english ? "en" : "zh"
        env["PYTHONDONTWRITEBYTECODE"] = "1"
        child.environment = env
        child.terminationHandler = { [weak self] p in
            let status = p.terminationStatus
            DispatchQueue.main.async {
                guard let self else { return }
                self.running = false
                self.process = nil
                if status != 0 { self.errorMessage = "Flow exited with code \(status). Please try reinstalling the complete app." }
            }
        }
        do {
            try child.run()
            process = child
            running = true
        } catch { errorMessage = error.localizedDescription }
    }
}

@MainActor
struct FlowModuleView: View {
    @ObservedObject var launcher: FlowLauncher
    let english: Bool
    private func t(_ zh: String, _ en: String) -> String { english ? en : zh }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 20) {
                Label("DJ NB · FLOW", systemImage: "waveform.path")
                    .font(.system(size: 28, weight: .black, design: .monospaced))
                    .foregroundStyle(Color(red: 0.93, green: 0.26, blue: 0.31))
                Text(t("你的本地曲库与下一首灵感", "Your local library and next-track suggestions"))
                    .font(.title2.weight(.semibold))
                Button {
                    launcher.launch(english: english)
                } label: {
                    Label(launcher.running ? t("演出窗口已打开", "Flow window is running") : t("打开智能选曲", "Open intelligent mixing"),
                          systemImage: "arrow.up.right.square")
                        .padding(7)
                }.buttonStyle(.borderedProminent).tint(.red).disabled(launcher.running)
                if let error = launcher.errorMessage {
                    Text(error).foregroundStyle(.orange).textSelection(.enabled)
                }
                Divider()
                feature("folder", t("本地与 Serato 曲库", "Local and Serato library"), t("扫描指定音乐目录、只读导入 Serato 4.x 曲库。", "Scan music folders; read-only Serato 4.x import."))
                feature("tag", t("曲风、BPM 与调性", "Genre, BPM and key"), t("标签分类、可选离线 AI、音频估算及 Camelot 匹配。", "Tag classification, optional offline AI, audio estimates and Camelot matching."))
                feature("music.note.list", t("衔接推荐", "Transition suggestions"), t("平稳、升速和跨风格；支持半拍/双拍及已播排除。", "Smooth, build and crossover; half/double tempo and skip played."))
                feature("macwindow", t("演出浮窗与复制", "Overlay and clipboard"), t("置顶推荐窗口，一键复制歌名或艺人+歌名。", "Always-on-top suggestions and one-click title / artist + title copy."))
                Text(t("实验功能：Serato 历史记录监听可能延迟，不能保证识别正在播放的 Deck。不会修改 Serato 的曲库或程序，也不控制播放。",
                       "Experimental: history polling may lag and cannot identify the active deck reliably. No Serato database or app changes and no playback control."))
                    .font(.callout).foregroundStyle(.secondary)
                    .padding(12)
                    .background(.white.opacity(0.05), in: RoundedRectangle(cornerRadius: 10))
            }.frame(maxWidth: 750, alignment: .leading).padding(25)
        }
    }
    private func feature(_ icon: String, _ title: String, _ detail: String) -> some View {
        HStack(alignment: .top, spacing: 12) {
            Image(systemName: icon).font(.title2).foregroundStyle(.red).frame(width: 34)
            VStack(alignment: .leading, spacing: 3) {
                Text(title).font(.headline)
                Text(detail).foregroundStyle(.secondary)
            }
        }
    }
}
