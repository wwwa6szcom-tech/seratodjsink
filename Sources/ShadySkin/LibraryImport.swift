import Foundation
import SwiftUI
import AppKit
import Darwin

struct LibraryImportReport: Decodable, Sendable {
    let ok: Bool
    let state: String?
    let message: String?
    let roots: [String]?
    let suggestedRoots: [String]?
    let count: Int?
    let audioCount: Int?
    let styleCheckedCount:Int?
    let stylePendingCount:Int?
    let analyzedCount: Int?
    let analysisErrors: Int?
    let availableCount: Int?
    let fileUnavailableCount: Int?
    let verifiedCount: Int?
    let lastAvailableCount: Int?
    let lastFileUnavailableCount: Int?
    let lastVerifiedAt: Double?
    let unauthorizedCount: Int?
    let offlineCount: Int?
    let unresolvedCount: Int?
    enum CodingKeys: String, CodingKey {
        case ok,state,message,roots,count
        case suggestedRoots="suggested_roots",audioCount="audio_count"
        case styleCheckedCount="style_checked_count",stylePendingCount="style_pending_count"
        case analyzedCount="analyzed_count",analysisErrors="analysis_errors",offlineCount="offline_count",unresolvedCount="unresolved_count"
        case availableCount="available_count",unauthorizedCount="unauthorized_count"
        case fileUnavailableCount="file_unavailable_count",verifiedCount="verified_count"
        case lastAvailableCount="last_available_count",lastFileUnavailableCount="last_file_unavailable_count",lastVerifiedAt="last_verified_at"
    }
}

final class LibraryImportCancellation: @unchecked Sendable {
    private let lock=NSLock()
    private var process:Process?
    private var cancelled=false
    func register(_ child:Process) {
        lock.lock(); defer { lock.unlock() }
        process=child
        if cancelled && child.isRunning { child.terminate() }
    }
    func cancel() {
        lock.lock(); defer { lock.unlock() }
        cancelled=true
        if let child=process,child.isRunning { child.terminate() }
    }
    func clear() {
        lock.lock(); defer { lock.unlock() }; process=nil
    }
    var isCancelled:Bool {
        lock.lock(); defer { lock.unlock() }; return cancelled
    }
}

enum LibraryImportWorker {
    static func run(_ args:[String], cancellation:LibraryImportCancellation?=nil) throws -> LibraryImportReport {
        let process=try LiveWorker.child(arguments:["--library-import"]+args)
        let pipe=Pipe()
        process.standardOutput=pipe
        process.standardError=FileHandle.nullDevice
        try process.run()
        cancellation?.register(process)
        defer { cancellation?.clear() }
        try? pipe.fileHandleForWriting.close()
        let timeout=DispatchWorkItem {
            if process.isRunning {
                process.terminate()
                Thread.sleep(forTimeInterval:0.5)
                if process.isRunning { kill(process.processIdentifier,SIGKILL) }
            }
        }
        DispatchQueue.global().asyncAfter(deadline:.now()+(args.first=="analyze" ? 900 : 300),execute:timeout)
        defer { timeout.cancel() }
        let data=pipe.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        if cancellation?.isCancelled == true { throw CancellationError() }
        guard data.count<=2_000_000 else { throw CocoaError(.fileReadCorruptFile) }
        return try JSONDecoder().decode(LibraryImportReport.self,from:data)
    }
}

@MainActor
struct LibraryConsentView: View {
    @ObservedObject var launcher: FlowLauncher
    let english: Bool
    @Environment(\.dismiss) private var dismiss
    private func t(_ zh:String,_ en:String)->String { english ? en : zh }
    var body: some View {
        VStack(alignment:.leading,spacing:16) {
            Label(t("授权 Serato 曲库","Authorize Serato library"),systemImage:"folder.badge.plus")
                .font(.title2.weight(.bold))
            Text(t("允许实际存放歌曲的文件夹后，DJ NB 直接读取 Serato 数据库中的歌曲清单、BPM 与调性，不扫描整个目录、不需要逐首选择。外接硬盘重新连接时自动同步。","Approve the folders that contain your songs. DJ NB reads Serato library metadata directly; no recursive scan or per-song selection. Refresh on external drive mount."))
                .fixedSize(horizontal:false,vertical:true)
            Text(t("音乐及分析结果保留在本机；不修改 Serato 曲库，不需要完整磁盘访问权限。","Music and analysis stay on this Mac. Serato's library is read-only; full disk access is not required."))
                .font(.caption).foregroundStyle(.secondary)
            if !launcher.suggestedRoots.isEmpty {
                Text(t("检测到的曲库位置","Detected music locations")).font(.headline)
                ScrollView {
                    VStack(alignment:.leading,spacing:6) {
                        ForEach(launcher.suggestedRoots,id:\.self) { path in
                            Label(path,systemImage:"folder").font(.caption).lineLimit(2)
                        }
                    }.frame(maxWidth:.infinity,alignment:.leading)
                }.frame(maxHeight:145)
            }
            if !launcher.authorizedRoots.isEmpty {
                Text(t("已授权：","Authorized: ") + String(launcher.authorizedRoots.count)).font(.caption)
            }
            HStack {
                Button(t("授权辅助功能","Allow accessibility")) { launcher.live.requestAccessibility() }
                Button(t("授权 Serato 窗口识别","Allow Serato window recognition")) { launcher.live.setVisualEnabled(true,autoStart:false) }
            }.font(.caption).buttonStyle(.bordered)
            Text(t("这两项用于选曲状态识别和定位搜索框，窗口识别仅处理 Serato 图像。","These permissions support deck recognition and verified search. Visual recognition reads only the Serato window."))
                .font(.caption2).foregroundStyle(.secondary)
            Toggle(t("空闲时分批完成 AI 分析（可暂停）","Analyze AI features in batches when idle (pausable)"),isOn:Binding(get:{launcher.autoAnalyze},set:{enabled in if enabled { launcher.resumeAnalysis() } else { launcher.pauseAnalysis() }}))
            Text(launcher.libraryMessage).font(.caption).foregroundStyle(.secondary)
            HStack {
                Button(t("稍后","Later")) { dismiss() }
                Spacer()
                Button(t("选择其他音乐文件夹","Choose other folders")) {
                    launcher.authorizeFolders(english:english,useSuggested:false)
                }.disabled(launcher.libraryBusy)
                Button(t("授权并自动导入","Authorize and import")) {
                    launcher.authorizeFolders(english:english,useSuggested:true)
                }.buttonStyle(.borderedProminent).disabled(launcher.libraryBusy)
            }
        }.padding(24).frame(width:640)
    }
}
