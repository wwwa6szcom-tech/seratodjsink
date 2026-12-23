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
    private let panel = Color(red: 0.085, green: 0.086, blue: 0.102)
    private let red = Color(red: 0.96, green: 0.24, blue: 0.30)
    private let line = Color.white.opacity(0.10)
    private func t(_ zh: String, _ en: String) -> String { english ? en : zh }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                VStack(alignment: .leading, spacing: 13) {
                    HStack {
                        Text("FLOW / NEXT TRACK").font(.system(size: 11, weight: .heavy, design: .monospaced))
                            .tracking(2).foregroundStyle(red)
                        Spacer()
                        Label(launcher.running ? t("选曲窗口运行中", "Mixing window running") : t("准备启动", "Ready to launch"),
                              systemImage: launcher.running ? "circle.fill" : "arrow.up.right.square")
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(launcher.running ? Color.green : Color.secondary)
                    }
                    Text(t("智能接歌控制室", "Smart mixing control room"))
                        .font(.system(size: 29, weight: .black))
                    Text(t("扫描或导入本地音乐，配置离线 AI 分析并选择参考曲目，查找可衔接的歌曲。",
                           "Scan or import your music, configure offline AI analysis and choose a reference track for transition suggestions."))
                        .foregroundStyle(.secondary)
                    Button {
                        launcher.launch(english: english)
                    } label: {
                        Label(launcher.running ? t("选曲窗口已启动", "Mixing window launched") : t("启动智能选曲", "Launch smart mixing"),
                              systemImage: "arrow.up.right.square")
                            .font(.headline).padding(7)
                    }.buttonStyle(.borderedProminent).tint(red).disabled(launcher.running)
                    if let error = launcher.errorMessage {
                        Label(error, systemImage: "exclamationmark.triangle.fill")
                            .font(.callout).foregroundStyle(.orange).textSelection(.enabled)
                            .padding(11).frame(maxWidth: .infinity, alignment: .leading)
                            .background(Color.orange.opacity(0.08), in: RoundedRectangle(cornerRadius: 6))
                    }
                }
                .padding(22)
                .background(LinearGradient(colors: [red.opacity(0.13), panel, panel],
                                           startPoint: .topLeading, endPoint: .bottomTrailing),
                            in: RoundedRectangle(cornerRadius: 11))
                .overlay(RoundedRectangle(cornerRadius: 11).strokeBorder(line))

                Text(t("工作流程", "MIXING WORKFLOW"))
                    .font(.system(size: 11, weight: .heavy, design: .monospaced)).tracking(2)
                    .foregroundStyle(.secondary)

                LazyVGrid(columns: [GridItem(.flexible(), spacing: 12), GridItem(.flexible(), spacing: 12)], spacing: 12) {
                    feature("01", "folder", t("准备本地曲库", "Prepare library"),
                            t("扫描选定目录或只读导入 Serato 4.x 曲库。", "Scan selected folders or import the Serato 4.x library in read-only mode."))
                    feature("02", "waveform.path", t("音频与 AI 分析", "Audio & AI analysis"),
                            t("标签分类、可选离线 AI、音频估算和 Camelot 匹配。", "Tag classification, optional offline AI, audio analysis and Camelot matching."))
                    feature("03", "music.note.list", t("寻找下一首", "Find the next track"),
                            t("平稳、升速或跨风格；支持半拍、双拍和排除已播歌曲。", "Smooth, build and crossover; half/double tempo and skip played tracks."))
                    feature("04", "macwindow", t("演出辅助窗口", "Live assistance"),
                            t("在选曲窗口启用演出浮窗、快速复制歌名及艺人。全屏和跨空间显示需要实机确认。", "Enable the compact live popover in the mixing window and copy artist and title. Full-screen and Spaces behavior must be verified on the Mac."))
                }
                HStack(alignment: .top, spacing: 11) {
                    Image(systemName: "info.circle.fill").font(.title3).foregroundStyle(.orange)
                    VStack(alignment: .leading, spacing: 5) {
                        Text(t("演出安全 · 实验功能", "Performance safety · experimental")).font(.headline)
                        Text(t("Serato 历史记录监听可能有延迟，不能保证识别正在播放的 Deck。不会修改 Serato 的曲库或程序，也不控制播放。",
                               "Serato history polling may lag and cannot identify the active deck reliably. No Serato database or app changes and no playback control."))
                            .font(.callout).foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    Spacer(minLength: 0)
                }.padding(14).background(panel, in: RoundedRectangle(cornerRadius: 8))
                 .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(line))
            }.frame(maxWidth: 960, alignment: .leading).padding(24)
             .frame(maxWidth: .infinity, alignment: .center)
        }
    }

    private func feature(_ number: String, _ icon: String, _ title: String, _ detail: String) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text(number).font(.system(size: 12, weight: .heavy, design: .monospaced)).foregroundStyle(red)
                Spacer()
                Image(systemName: icon).font(.title3.weight(.semibold)).foregroundStyle(red)
            }
            Text(title).font(.headline)
            Text(detail).font(.caption).foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
                .frame(minHeight: 32, alignment: .topLeading)
        }.padding(14).frame(maxWidth: .infinity, alignment: .topLeading)
            .background(panel, in: RoundedRectangle(cornerRadius: 8))
            .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(line))
    }
}
