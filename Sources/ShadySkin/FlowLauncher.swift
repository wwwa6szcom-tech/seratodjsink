import SwiftUI
import Foundation
import AppKit

/// The standalone helper is now a library preparation tool only; live deck
/// detection, ranking and the performance overlay are native to DJ NB.
@MainActor
final class FlowLauncher: ObservableObject {
    @Published private(set) var running=false
    @Published private(set) var errorMessage: String?
    let live=LiveSessionModel()
    private var process: Process?
    @Published var librarySheet=false
    @Published private(set) var libraryBusy=false
    @Published private(set) var authorizedRoots:[String]=[]
    @Published private(set) var suggestedRoots:[String]=[]
    @Published private(set) var libraryMessage=""
    @Published private(set) var availabilityMessage=""
    @Published private(set) var styleCheckedCount:Int?
    @Published private(set) var stylePendingCount:Int?
    @Published private(set) var verificationRunning=false
    private var verifyGeneration=UUID()
    private var verifyPending=false
    private var verifyCancellation:LibraryImportCancellation?
    private var lastAvailability:String?
    private var syncRequestPending=false
    private var syncRequestInFlight=false
    // Starting with the automatic-analysis revision, the default is ON.
    // A deliberate pause made in this revision persists; legacy opt-in
    // defaults no longer require a manual "Analyze AI" click.
    @Published private(set) var autoAnalyze=UserDefaults.standard.object(forKey:"DJNB.autoAnalyzeEnabled.v2") as? Bool ?? true {
        didSet { UserDefaults.standard.set(autoAnalyze,forKey:"DJNB.autoAnalyzeEnabled.v2") }
    }
    private var bootstrapped=false
    private var refreshPending=false
    private var seratoRefreshInFlight=false
    @Published private(set) var analysisLoop=false
    private var analysisCancellation:LibraryImportCancellation?

    private func libraryCommand(_ args:[String]) async -> LibraryImportReport? {
        guard !libraryBusy,!running else { return nil }
        let heavy=args.first=="analyze"
        if heavy && live.observing { return nil }
        let cancellation=args.first=="analyze" ? LibraryImportCancellation() : nil
        if let cancellation { analysisCancellation=cancellation }
        libraryBusy=true
        if heavy { live.setPreparationRunning(true) }
        defer {
            analysisCancellation=nil
            libraryBusy=false
            if heavy { live.setPreparationRunning(false) }
        }
        do {
            let report=try await Task.detached(priority:.utility) { try LibraryImportWorker.run(args,cancellation:cancellation) }.value
            if report.ok,let roots=report.roots { authorizedRoots=roots }
            if report.ok,let count=report.count { live.applyLibraryCounts(count,audioCount:report.audioCount ?? 0) }
            if report.ok,let checked=report.styleCheckedCount { styleCheckedCount=max(0,checked) }
            if report.ok,let pending=report.stylePendingCount { stylePendingCount=max(0,pending) }
            if let available=report.lastAvailableCount,let unavailable=report.lastFileUnavailableCount,
               let stamp=report.lastVerifiedAt {
                let date=Date(timeIntervalSince1970:stamp)
                let time=DateFormatter.localizedString(from:date,dateStyle:.short,timeStyle:.short)
                lastAvailability="上次核验 \(time)：可用 \(available)，暂不可访问 \(unavailable) / Last checked \(time): \(available) available, \(unavailable) unavailable"
            } else if args.first=="sync" { lastAvailability=nil }
            if let suggestions=report.suggestedRoots { suggestedRoots=suggestions }
            if let message=report.message,!message.isEmpty { libraryMessage=message }
            else if report.ok,let count=report.count {
                libraryMessage="\(count) 首清单索引 · Serato 标记丢失 \(report.offlineCount ?? 0) · 路径未解析 \(report.unresolvedCount ?? 0) / \(count) indexed records · Serato marked missing \(report.offlineCount ?? 0) · unresolved \(report.unresolvedCount ?? 0)"
            }
            if !report.ok && libraryMessage.isEmpty { libraryMessage="曲库操作未完成 / Library operation incomplete" }
            return report
        } catch is CancellationError {
            libraryMessage="AI 分析已暂停，已保存的结果会保留 / AI paused; saved results retained"
            return nil
        } catch {
            libraryMessage="曲库读取失败，请确认文件夹权限和完整安装包 / Check folder access and full installer"
            return nil
        }
    }

    func bootstrap() async {
        guard !bootstrapped else { return }
        bootstrapped=true
        guard let report=await libraryCommand(["status"]),report.ok else { return }
        if authorizedRoots.isEmpty {
            _=await libraryCommand(["inspect"])
            librarySheet=true
        } else {
            if LiveAX.runningSerato() != nil {
                live.setObservationEnabled(true)
            }
            await syncLibrary()
            if LiveAX.runningSerato() != nil && !live.observing {
                live.setObservationEnabled(true)
            }
        }
    }

    // Watch the actual Serato process launch, independent from window layout.
    // The direct metadata sync performs no folder recursion or audio analysis.
    // Keep previous results available while a new metadata snapshot is published.
    func seratoLaunched(_ app:NSRunningApplication) {
        let name=(app.bundleURL?.lastPathComponent ?? app.localizedName ?? "").lowercased()
        guard name.contains("serato dj pro") else { return }
        analysisCancellation?.cancel()
        if verificationRunning {
            verifyGeneration=UUID();verifyPending=true;verifyCancellation?.cancel()
        }
        if !authorizedRoots.isEmpty {
            availabilityMessage=lastAvailability ?? "演出优先：退出 Serato 后核对歌曲文件 / Performance first: verify files after Serato exits"
        }
        guard !authorizedRoots.isEmpty else { return }
        refreshPending=true
        guard !seratoRefreshInFlight else { return }
        seratoRefreshInFlight=true
        Task {
            defer { seratoRefreshInFlight=false }
            // Serato may be opening the library; wait only if a command is busy
            // or the read-only database is temporarily unavailable.
            for _ in 0..<12 {
                guard refreshPending,!app.isTerminated else { return }
                if LiveAX.runningSerato()?.app.processIdentifier==app.processIdentifier && !libraryBusy && !running {
                    if !live.observing { live.setObservationEnabled(true) }
                    let ok=await syncLibrary(startIdleAnalysis:false)
                    if ok {
                        refreshPending=false
                        if !live.observing { live.setObservationEnabled(true) }
                        return
                    }
                }
                try? await Task.sleep(nanoseconds:1_000_000_000)
            }
            refreshPending=false
        }
    }

    func seratoTerminated(_ app:NSRunningApplication) {
        let name=(app.bundleURL?.lastPathComponent ?? app.localizedName ?? "").lowercased()
        guard name.contains("serato dj pro"),!authorizedRoots.isEmpty else { return }
        // Resume only after actual process exit. Do not restart the verifier
        // while a new Serato process is launching.
        Task {
            try? await Task.sleep(nanoseconds:700_000_000)
            guard LiveAX.runningSerato()==nil else { return }
            if live.observing { live.setObservationEnabled(false) }
            scheduleAvailabilityVerification()
        }
    }

    func manageLibrary() {
        guard !libraryBusy,!running else { return }
        Task {
            _=await libraryCommand(["inspect"])
            librarySheet=true
        }
    }

    func authorizeFolders(english:Bool,useSuggested:Bool) {
        guard !libraryBusy,!running else { return }
        var paths=Set(authorizedRoots)
        let suggestions=useSuggested ? suggestedRoots.filter { !paths.contains($0) } : []
        if !suggestions.isEmpty {
            for folder in suggestions {
                let panel=NSOpenPanel()
                panel.canChooseFiles=false; panel.canChooseDirectories=true
                panel.allowsMultipleSelection=false
                panel.directoryURL=URL(fileURLWithPath:folder,isDirectory:true)
                panel.message=(english ? "Approve the music folder: " : "请允许此音乐文件夹：")+folder
                panel.prompt=english ? "Allow folder" : "允许文件夹"
                if panel.runModal() == .OK {
                    for url in panel.urls { paths.insert(url.standardizedFileURL.path) }
                }
            }
        } else {
            let panel=NSOpenPanel()
            panel.canChooseFiles=false; panel.canChooseDirectories=true
            panel.allowsMultipleSelection=true
            panel.directoryURL=FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Music")
            panel.prompt=english ? "Allow folders" : "允许文件夹"
            panel.message=english ? "Choose folders that contain your Serato songs, including external drives." : "选择 Serato 歌曲所在文件夹，可多选，也可选择外接硬盘内的音乐文件夹。"
            if panel.runModal() == .OK {
                for url in panel.urls { paths.insert(url.standardizedFileURL.path) }
            }
        }
        guard !paths.isEmpty else { return }
        let args=["authorize"]+paths.sorted().flatMap { ["--root",$0] }
        Task {
            guard let result=await libraryCommand(args),result.ok else { return }
            librarySheet=false
            await syncLibrary()
            if LiveAX.runningSerato() != nil { live.setObservationEnabled(true) }
        }
    }

    func requestSync() {
        if authorizedRoots.isEmpty { manageLibrary(); return }
        syncRequestPending=true
        guard !syncRequestInFlight else { return }
        syncRequestInFlight=true
        Task {
            defer { syncRequestInFlight=false }
            // Coalesce mount/unmount notifications rather than dropping
            // an updated drive state while an import or verification runs.
            while syncRequestPending {
                if libraryBusy || running {
                    try? await Task.sleep(nanoseconds:500_000_000)
                    continue
                }
                syncRequestPending=false
                _=await syncLibrary()
            }
        }
    }

    @discardableResult
    private func syncLibrary(startIdleAnalysis:Bool=true) async -> Bool {
        guard !running,!libraryBusy else { return false }
        libraryMessage="正在直接读取 Serato 歌曲列表 / Reading Serato list directly"
        guard let result=await libraryCommand(["sync"]),result.ok else { return false }
        // Counts were already published by libraryCommand, so do not
        // spawn a second status-only worker on each application startup.
        if live.referenceDeck != nil { live.refreshLibrary() }
        scheduleAvailabilityVerification()
        if startIdleAnalysis && autoAnalyze && LiveAX.runningSerato() == nil && !verificationRunning { startAnalysis() }
        return true
    }

    private func scheduleAvailabilityVerification() {
        verifyGeneration=UUID()
        verifyPending=true
        if LiveAX.runningSerato() != nil {
            availabilityMessage=lastAvailability ?? "演出优先：退出 Serato 后核对歌曲文件 / Performance first: verify files after Serato exits"
            verifyCancellation?.cancel()
            return
        }
        availabilityMessage="正在后台核对歌曲文件 / Verifying files in background"
        guard !verificationRunning else { return }
        verificationRunning=true
        Task {
            defer {
                verificationRunning=false;verifyCancellation=nil
                if autoAnalyze && !live.observing && LiveAX.runningSerato()==nil { startAnalysis() }
            }
            while verifyPending && LiveAX.runningSerato()==nil {
                verifyPending=false
                let generation=verifyGeneration
                let cancellation=LibraryImportCancellation()
                verifyCancellation=cancellation
                let result=try? await Task.detached(priority:.background) {
                    try LibraryImportWorker.run(["verify"],cancellation:cancellation)
                }.value
                verifyCancellation=nil
                guard generation==verifyGeneration,LiveAX.runningSerato()==nil else { continue }
                if let result=result,result.ok,let available=result.availableCount,
                   let unavailable=result.fileUnavailableCount,let verified=result.verifiedCount,
                   let indexed=result.count,verified==indexed {
                    availabilityMessage="实际可用 \(available) 首 · 文件暂不可访问 \(unavailable) 首 / \(available) files available · \(unavailable) currently unavailable"
                    let time=DateFormatter.localizedString(from:Date(),dateStyle:.short,timeStyle:.short)
                    lastAvailability="上次核验 \(time)：可用 \(available)，暂不可访问 \(unavailable) / Last checked \(time): \(available) available, \(unavailable) unavailable"
                } else {
                    availabilityMessage="文件完整性未确认；推荐时仍检查实际文件 / File availability unconfirmed; picks still verify files"
                }
            }
        }
    }

    func startAnalysis() {
        guard !analysisLoop,!libraryBusy,!running,!verificationRunning,!authorizedRoots.isEmpty,!live.observing,LiveAX.runningSerato()==nil else { return }
        autoAnalyze=true
        analysisLoop=true
        Task {
            defer { analysisLoop=false; live.refreshLibrary() }
            while autoAnalyze && !live.observing && !running && LiveAX.runningSerato()==nil {
                guard let result=await libraryCommand(["analyze","--limit","12"]),result.ok else { return }
                live.refreshLibrary()
                guard let analyzed=result.analyzedCount, analyzed>0, analyzed>(result.analysisErrors ?? 0) else { return }
                try? await Task.sleep(nanoseconds:1_500_000_000)
            }
        }
    }

    func pauseAnalysis() {
        autoAnalyze=false
        analysisCancellation?.cancel()
        libraryMessage="自动曲风及 AI 分析已暂停 / Automatic style and AI analysis paused"
    }

    func resumeAnalysis() {
        autoAnalyze=true
        if LiveAX.runningSerato() != nil || live.observing {
            libraryMessage="自动分析已开启；Serato 退出后继续 / Automatic analysis will resume after Serato exits"
        } else if !verificationRunning {
            startAnalysis()
        }
    }

    func launch(english: Bool) {
        guard !running,!libraryBusy,!analysisLoop else { return }
        errorMessage=nil
        do {
            let child=try LiveWorker.child(arguments:[])
            var env=child.environment ?? ProcessInfo.processInfo.environment
            env["SHADY_FLOW_LANG"]=english ? "en" : "zh"
            env["SHADY_FLOW_PREP_ONLY"]="1"
            child.environment=env
            child.terminationHandler={ [weak self] p in
                let status=p.terminationStatus
                Task { @MainActor in
                    guard let self else { return }
                    self.running=false; self.process=nil
                    self.live.setPreparationRunning(false)
                    if status != 0 { self.errorMessage="曲库准备程序退出（\(status)） / Library preparation exited" }
                    if self.autoAnalyze && LiveAX.runningSerato()==nil { self.scheduleAvailabilityVerification() }
                }
            }
            live.setPreparationRunning(true)
            do {
                try child.run()
                process=child; running=true
            } catch {
                live.setPreparationRunning(false)
                throw error
            }
        } catch {
            errorMessage=english ? "The library preparation helper could not open. Install the complete DMG." : "无法打开曲库准备程序，请安装完整 DMG。"
        }
    }
}

@MainActor
struct FlowModuleView: View {
    @ObservedObject var launcher: FlowLauncher
    let english: Bool
    let onBack: () -> Void
    var body: some View {
        VStack(spacing:0) {
            HStack {
                Button(action:onBack) {
                    Label(english ? "Back" : "返回上一页", systemImage:"chevron.left")
                }.buttonStyle(.bordered)
                Spacer()
            }
            .padding(.horizontal,18).padding(.vertical,8)
            .layoutPriority(10)
            Divider()
            ScrollView(.vertical) {
                LiveMainPage(model:launcher.live,launcher:launcher,english:english)
            }.frame(maxWidth:.infinity,maxHeight:.infinity)
        }.frame(maxWidth:.infinity,maxHeight:.infinity)
    }
}

@MainActor
private struct LiveMainPage: View {
    @ObservedObject var model: LiveSessionModel
    @ObservedObject var launcher: FlowLauncher
    @State private var confirmS11=false
    let english: Bool
    private let red=Color(red:0.96,green:0.16,blue:0.25)
    @Environment(\.colorScheme) private var scheme
    private var panel: Color { scheme == .dark ? Color(red:0.08,green:0.08,blue:0.09) : .white }
    private let stroke=Color.primary.opacity(0.12)
    private func t(_ zh:String,_ en:String)->String { english ? en : zh }
    private func text(_ value:String)->String {
        let parts=value.components(separatedBy:" / ")
        return english ? (parts.last ?? value) : (parts.first ?? value)
    }
    var body: some View {
        VStack(alignment:.leading,spacing:12) {
            header
            liveStatus
            HStack(alignment:.top,spacing:12) {
                ForEach(model.decks,id:\.number) { deck in deckCard(deck) }
            }
            HStack(alignment:.top,spacing:12) {
                deckColumn
                matchesColumn
                transitionMemory
            }.frame(minHeight:450)
            settings
            if !model.feedback.isEmpty {
                Text(text(model.feedback)).font(.caption).foregroundStyle(.orange).fixedSize(horizontal:false,vertical:true)
            }
            Text(t("仅复制和搜索，不会加载歌曲或控制播放。全屏浮窗与实时识别需要真机验证。","Copy and search only; never load or play. Full-screen overlay and live detection require real-device validation."))
                .font(.caption2).foregroundStyle(.secondary)
        }.padding(18).frame(maxWidth:.infinity,alignment:.topLeading)
            .onAppear { model.setLanguage(english); model.refreshLibrary() }
            .onChange(of:english) { value in model.setLanguage(value) }
    }

    private var header: some View {
        HStack(spacing:12) {
            VStack(alignment:.leading,spacing:5) {
                Label(t("AI 智能接歌","AI MIXING"),systemImage:"waveform.path")
                    .font(.title2.weight(.bold)).foregroundStyle(red)
                Text(t("读取 Serato 当前会话与曲库，推荐本地兼容歌曲","Read Serato current session and library; rank compatible local tracks"))
                    .font(.caption).foregroundStyle(.secondary)
            }
            Spacer()
            Button { model.requestAccessibility() } label: {
                Label(t("辅助功能","Accessibility"),systemImage:"lock.shield")
            }.buttonStyle(.bordered)
            Button { model.setObservationEnabled(!model.observing) } label: {
                Label(model.observing ? t("停止识别","Stop") : t("开启实时识别","Start live"),systemImage:model.observing ? "stop.circle" : "play.circle")
            }.buttonStyle(.borderedProminent).tint(red).disabled(launcher.running || (model.preparationRunning && !model.observing))
            Toggle(t("演出浮窗","Show overlay"),isOn:Binding(get:{model.overlayVisible},set:{model.setOverlay($0)}))
                .toggleStyle(.switch).tint(red).disabled(launcher.running || (model.preparationRunning && !model.overlayVisible))
        }
    }

    private var liveStatus: some View {
        VStack(alignment:.leading,spacing:6) {
            HStack(spacing:10) {
                Circle().fill(model.referenceDeck==nil || model.referenceStale ? Color.orange : Color.green).frame(width:8,height:8)
                Text(text(model.status)).font(.caption).foregroundStyle(.secondary).lineLimit(2)
                Spacer(minLength:8)
                Toggle(t("播放状态识别（需授权）","Playback recognition"),isOn:Binding(get:{model.visualEnabled},set:{model.setVisualEnabled($0)}))
                    .toggleStyle(.switch).tint(red).font(.caption)
                    .help(t("经授权轻量读取 Serato 播放控件；不录音、不保存或上传截图。载入歌曲不触发推荐。","With consent, checks Serato transport controls only; no audio recording, stored or uploaded frames. Loading tracks does not trigger picks."))
            }
            HStack(spacing:8) {
                Toggle(t("DJM-S11 推子跟随","DJM-S11 fader follow"),isOn:Binding(get:{model.s11Monitoring},set:{model.setS11Monitoring($0)}))
                    .toggleStyle(.switch).tint(red).font(.caption)
                    .help(t("只读官方 MIDI 推子消息，不会发送任何 MIDI 指令或改变设备设置。","Read-only official MIDI fader messages; never sends commands or modifies hardware."))
                if model.s11Monitoring {
                    Text(text(model.s11Status)).font(.caption2).foregroundStyle(.secondary).lineLimit(2)
                    Spacer(minLength:4)
                    Button(t("确认 S11 通道路由","Verify S11 routing")) { confirmS11=true }
                        .buttonStyle(.bordered).font(.caption2).disabled(!model.s11Snapshot.connected)
                }
            }
            HStack(spacing:8) {
                Spacer(minLength:4)
                Button { model.copyLiveDiagnostics() } label: {
                    Label(t("复制识别诊断","Copy live diagnostics"),systemImage:"doc.on.clipboard")
                }.buttonStyle(.bordered).font(.caption)
                    .help(t("仅复制匿名状态变化、Deck 切换次数和相对时间；不含歌曲名、路径或截图。","Copies anonymous observation changes, deck revisions and relative times; no track names, paths or screenshots."))
            }
        }
        .alert(t("确认当前 DJM-S11 接线与推子方向","Confirm live DJM-S11 routing"),isPresented:$confirmS11) {
            Button(t("通道和交叉推子均标准","Standard channels and crossfader")) { model.confirmS11Routing(crossfader:true) }
            Button(t("仅确认通道推子","Confirm channels only")) { model.confirmS11Routing(crossfader:false) }
            Button(t("取消","Cancel"),role:.cancel) {}
        } message: {
            Text(t("确认当前 Deck 1→CH1、Deck 2→CH2，两个输入来自此 Serato USB，竖推子下拉静音且反向关闭。只有交叉推子启用、左/右标准分配且反向关闭时选择第一项（非 THRU/禁用）。正常操作推子后开始识别，不修改设备。","Confirm Deck 1→CH1 and Deck 2→CH2 from this Serato USB, normal vertical fader direction and reverse off. Choose the first option only for an enabled standard left/right crossfader assignment and reverse off (not THRU/disabled). Ordinary fader movement establishes readings; no hardware changes."))
        }
    }

    private var deckColumn: some View {
        VStack(alignment:.leading,spacing:13) {
            VStack(alignment:.leading,spacing:7) {
                Text(t("选曲分类","Track categories")).font(.caption.weight(.semibold)).foregroundStyle(.secondary)
                ForEach(LiveCategory.allCases) { category in
                    Button { model.selectedCategory=category } label: {
                        HStack(spacing:8) {
                            Image(systemName:category == .ai ? "waveform.path" : category == .habits ? "arrow.triangle.swap" : category == .new ? "sparkles" : "clock.arrow.circlepath")
                            Text(category.label(english)).font(.caption.weight(.semibold))
                            Spacer()
                        }.padding(8).background(model.selectedCategory==category ? red.opacity(0.23) : Color.clear,in:RoundedRectangle(cornerRadius:7))
                    }.buttonStyle(.plain).help(category.explanation(english))
                }
            }.padding(10).background(panel,in:RoundedRectangle(cornerRadius:9))
            VStack(alignment:.leading,spacing:9) {
                Label(t("本地曲库","Local library"),systemImage:"internaldrive").font(.headline)
                HStack {
                    Text("\(model.libraryCount) "+t("首已索引","indexed")).font(.title3.weight(.semibold))
                    Spacer()
                    Text("AI \(model.audioCount)").font(.caption.weight(.semibold)).foregroundStyle(red)
                }
                Text(t("自动同步曲库并补齐未完成的曲风及 AI 音频分析；Serato 运行时暂停深度分析，退出后续跑。","Automatically sync and analyze missing style/audio evidence. Deep analysis pauses while Serato runs and resumes after exit."))
                    .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal:false,vertical:true)
                Button { launcher.manageLibrary() } label: {
                    Label(t("授权 Serato 曲库","Authorize Serato library"),systemImage:"folder.badge.plus")
                        .frame(maxWidth:.infinity)
                }.buttonStyle(.borderedProminent).tint(red).disabled(launcher.running || launcher.libraryBusy)
                HStack {
                    Button { launcher.requestSync() } label: {
                        Label(t("同步 Serato 清单","Sync Serato list"),systemImage:"arrow.clockwise")
                    }.buttonStyle(.bordered).font(.caption).disabled(launcher.libraryBusy)
                    Button { launcher.autoAnalyze ? launcher.pauseAnalysis() : launcher.resumeAnalysis() } label: {
                        Text(launcher.autoAnalyze ? t("暂停自动分析","Pause auto") : t("恢复自动分析","Resume auto"))
                    }.buttonStyle(.bordered).font(.caption)
                }
                if let checked=launcher.styleCheckedCount,let pending=launcher.stylePendingCount {
                    Text(t("曲风核验 ","Style checked ")+String(checked)+t(" 首 · 待核验 "," · Pending ")+String(pending))
                        .font(.caption2).foregroundStyle(.secondary)
                }
                Text(launcher.analysisLoop ? t("正在后台分析曲风及音频","Analyzing style and audio") :
                     launcher.autoAnalyze ? t("自动分析已开启","Automatic analysis enabled") : t("自动分析已暂停","Automatic analysis paused"))
                    .font(.caption2).foregroundStyle(.secondary)
                if launcher.libraryBusy { ProgressView().controlSize(.small) }
                if !launcher.libraryMessage.isEmpty {
                    Text(text(launcher.libraryMessage)).font(.caption2).foregroundStyle(.secondary).lineLimit(3)
                }
                if !launcher.availabilityMessage.isEmpty {
                    Text(text(launcher.availabilityMessage)).font(.caption2).foregroundStyle(.secondary).lineLimit(3)
                }
                Button(t("高级曲库工具","Advanced library tools")) { launcher.launch(english:english) }
                    .buttonStyle(.plain).font(.caption).disabled(launcher.running || launcher.libraryBusy || launcher.analysisLoop)
                if let error=launcher.errorMessage {
                    Text(error).font(.caption).foregroundStyle(.orange).fixedSize(horizontal:false,vertical:true)
                }
            }
            .padding(14).frame(maxWidth:.infinity,alignment:.leading)
            .background(panel,in:RoundedRectangle(cornerRadius:10))
            .overlay(RoundedRectangle(cornerRadius:10).strokeBorder(stroke))
            Spacer(minLength:0)
        }.frame(width:215)
    }

    private var transitionMemory: some View {
        VStack(alignment:.leading,spacing:10) {
            Label(t("我的接歌记忆","My transition memory"),systemImage:"arrow.triangle.swap").font(.subheadline.weight(.semibold))
            Text(t("历史相邻曲目记录","Earlier adjacent track records")).font(.caption2).foregroundStyle(.secondary)
            if let ref=model.referenceDeck,!model.referenceStale {
                VStack(alignment:.leading,spacing:4) {
                    Text(t("当前基准","Reference")).font(.caption2).foregroundStyle(.secondary)
                    Text(ref.title).font(.caption.weight(.semibold)).lineLimit(2)
                    Text(ref.artist).font(.caption2).foregroundStyle(.secondary).lineLimit(1)
                }.frame(maxWidth:.infinity,alignment:.leading).padding(8).background(Color.primary.opacity(0.045),in:RoundedRectangle(cornerRadius:6))
                if let next=model.habitMatches.first {
                    Image(systemName:"arrow.down").foregroundStyle(red).font(.caption).frame(maxWidth:.infinity)
                    VStack(alignment:.leading,spacing:4) {
                        Text(next.title).font(.caption.weight(.semibold)).lineLimit(2)
                        Text(next.artist).font(.caption2).foregroundStyle(.secondary).lineLimit(1)
                        if let count=next.historyCount {
                            Text(t("曾相邻 ","Adjacent ")+String(count)+t(" 次"," times")).font(.caption.weight(.semibold)).foregroundStyle(red)
                        }
                        if let stamp=next.lastTransitionAt {
                            Text(t("最近：","Last: ")+DateFormatter.localizedString(from:Date(timeIntervalSince1970:stamp),dateStyle:.short,timeStyle:.none)).font(.caption2).foregroundStyle(.secondary)
                        }
                    }.frame(maxWidth:.infinity,alignment:.leading).padding(8).background(Color.primary.opacity(0.045),in:RoundedRectangle(cornerRadius:6))
                    Button(t("查看全部常接歌曲","View frequent transitions")) { model.selectedCategory = .habits }
                        .buttonStyle(.bordered).font(.caption)
                } else {
                    Text(t("暂无确认的历史接歌","No confirmed adjacent history")).font(.caption2).foregroundStyle(.secondary)
                }
            }
            Divider()
            if let count=model.sessionPlayedCount {
                Label(t("本场已记录 ","Session recorded ")+String(count)+t(" 首"," tracks"),systemImage:"list.bullet").font(.caption)
            } else {
                Text(t("本场记录未确认","Session records unverified")).font(.caption2).foregroundStyle(.secondary)
            }
            Toggle(t("防重复推荐","Avoid repeats"),isOn:$model.avoidRepeats).toggleStyle(.switch).tint(red).font(.caption)
                .help(t("仅排除本场已结束且满足历史记录条件的歌曲，不把刚载入的曲目当作已播放。","Only exclude completed qualifying history entries in this session; a loaded track is not a confirmed play."))
            Spacer(minLength:0)
        }.padding(12).frame(width:192).frame(maxHeight:.infinity,alignment:.topLeading)
        .background(panel,in:RoundedRectangle(cornerRadius:10))
        .overlay(RoundedRectangle(cornerRadius:10).strokeBorder(stroke))
    }

    private var matchesColumn: some View {
        VStack(alignment:.leading,spacing:11) {
            Picker(t("推荐分类","Category"),selection:$model.selectedCategory) {
                ForEach(LiveCategory.allCases) { category in Text(category.label(english)).tag(category) }
            }.pickerStyle(.segmented).labelsHidden()
            HStack {
                Picker(t("接歌策略","Strategy"),selection:$model.mode) {
                    ForEach(LiveMode.allCases) { mode in Text(mode.label(english)).tag(mode) }
                }.pickerStyle(.segmented).labelsHidden()
                Spacer(minLength:5)
                Button { model.refreshLibrary() } label: { Image(systemName:"arrow.clockwise") }
                    .buttonStyle(.bordered).help(t("重新匹配","Refresh matches")).disabled(launcher.running)
            }
            HStack {
                Text(text(model.referenceLabel)).font(.caption.weight(.semibold))
                    .foregroundStyle(model.referenceStale ? Color.orange : red)
                Spacer()
                Button(t("自动基准","Automatic")) { model.selectReferenceDeck(nil) }
                    .buttonStyle(.bordered).font(.caption).disabled(model.manualDeck == nil)
            }
            HStack {
                Text(model.selectedCategory.explanation(english)).font(.caption).foregroundStyle(.secondary)
                    .fixedSize(horizontal:false,vertical:true)
                Spacer(minLength:4)
                Text(String(model.displayMatches.count)+t(" 首"," tracks")).font(.caption2).foregroundStyle(.secondary)
                Button { model.changeResultPage(-1) } label:{ Image(systemName:"chevron.left") }
                    .buttonStyle(.bordered).disabled(model.resultPage==0)
                Text("\(model.resultPage+1)/\(model.resultPageCount)").font(.caption.monospacedDigit())
                Button { model.changeResultPage(1) } label:{ Image(systemName:"chevron.right") }
                    .buttonStyle(.bordered).disabled(model.resultPage+1>=model.resultPageCount)
            }
            HStack(spacing:7) {
                Text("#").frame(width:24,alignment:.leading)
                Text(t("歌曲 / 艺人","Track / Artist")).frame(maxWidth:.infinity,alignment:.leading)
                Text("BPM").frame(width:47)
                Text("Key").frame(width:42)
                Text(model.selectedCategory == .habits ? t("接歌次数","Uses") : t("匹配分","Fit")).frame(width:54)
                Text(t("理由","Reason")).frame(width:145,alignment:.leading)
                Text(t("操作","Action")).frame(width:90)
            }.font(.caption.weight(.semibold)).foregroundStyle(.secondary).padding(.horizontal,8).padding(.vertical,7)
            Divider()
            if model.displayMatches.isEmpty {
                VStack(spacing:10) {
                    Image(systemName:"waveform.circle").font(.system(size:38)).foregroundStyle(.secondary)
                    Text(text(model.emptyCategoryText(english))).font(.headline)
                    Text(t("不会用历史记录或演示数据替代实时状态。","History and demo data never substitute for real transport state."))
                        .font(.caption).foregroundStyle(.secondary).multilineTextAlignment(.center)
                }.frame(maxWidth:.infinity,maxHeight:.infinity)
            } else {
                ScrollView {
                    LazyVStack(spacing:5) {
                        ForEach(Array(model.visibleMatches.enumerated()),id:\.offset){ index,match in
                            matchRow(index:model.resultPageOffset+index,match:match)
                        }
                    }
                }.frame(minHeight:280).id(model.selectedCategory.rawValue+"|"+String(model.resultPage))
            }
            HStack {
                Image(systemName:"brain.head.profile").foregroundStyle(red)
                Text(t("AST 本地音频特征 · BPM · 调性 · 相对能量 · 风格","Local AST audio features · BPM · Key · Relative energy · Genre")).font(.caption)
                Spacer()
                Text(t("分数不是成功概率","Scores ≠ probabilities")).font(.caption2).foregroundStyle(.secondary)
            }
        }.padding(12).frame(maxWidth:.infinity,maxHeight:.infinity)
            .background(panel,in:RoundedRectangle(cornerRadius:10))
            .overlay(RoundedRectangle(cornerRadius:10).strokeBorder(stroke))
    }

    private var settings: some View {
        VStack(alignment:.leading,spacing:8) {
        HStack(spacing:10) {
            Label(t("浮窗设置","Overlay"),systemImage:"gearshape").font(.caption.weight(.semibold))
            Button { model.overlayDark.toggle() } label: {
                Image(systemName: model.overlayDark ? "sun.max" : "moon").font(.caption)
            }.buttonStyle(.bordered).help(t("浮窗独立黑白切换","Toggle overlay appearance independently"))
            Text(t("透明度","Opacity")).font(.caption)
            Slider(value:$model.opacity,in:0.3...1).frame(maxWidth:130).tint(red)
            Text("\(Int(model.opacity*100))%").font(.caption.monospacedDigit())
            Divider().frame(height:22)
            Toggle(t("圆球模式","Compact circle"),isOn:$model.collapsed).toggleStyle(.switch).tint(red).font(.caption)
            Divider().frame(height:22)
            Toggle(t("自动全库搜索","Search all automatically"),isOn:$model.autoSearch).toggleStyle(.switch).tint(red).font(.caption)
            Toggle(t("搜索画面验证","Visual search verification"),isOn:Binding(get:{model.searchVisualEnabled},set:{model.setSearchVisualEnabled($0)}))
                .toggleStyle(.switch).tint(red).font(.caption)
                .help(t("仅在点击复制并搜索时读取 Serato 搜索栏，确认焦点才粘贴。不保存、不上传画面，无需开启唱盘屏幕识别。","Reads the Serato search toolbar only on Copy & Search, pastes only after focus is verified. No images are saved or uploaded; deck visual recognition is not required."))
            Spacer(minLength:0)
        }
        HStack(spacing:10) {
            Text(t("浮窗宽度","Width")).font(.caption)
            Slider(value:Binding(get:{Double(model.overlayWidth)},set:{
                model.setOverlaySize(width:CGFloat($0),height:model.overlayHeight)
            }),in:360...720).frame(maxWidth:130).tint(red)
            Text("\(Int(model.overlayWidth))").font(.caption.monospacedDigit())
            Divider().frame(height:22)
            Text(t("浮窗高度","Height")).font(.caption)
            Slider(value:Binding(get:{Double(model.overlayHeight)},set:{
                model.setOverlaySize(width:model.overlayWidth,height:CGFloat($0))
            }),in:390...900).frame(maxWidth:130).tint(red)
            Text("\(Int(model.overlayHeight))").font(.caption.monospacedDigit())
            Button(t("默认大小","Reset size")) { model.setOverlaySize(width:425,height:570) }
                .buttonStyle(.bordered).font(.caption)
            Spacer(minLength:0)
        }
        }.padding(10).background(panel,in:RoundedRectangle(cornerRadius:8))
    }

    private func deckCard(_ deck: LiveDeck) -> some View {
        let active=model.referenceDeck?.number==deck.number
        let transport=deck.transport
        let color=active ? red : Color.secondary
        return VStack(alignment:.leading,spacing:7) {
            HStack(spacing:7) {
                Text("DECK \(deck.number)").font(.caption.weight(.bold))
                    .padding(.horizontal,7).padding(.vertical,4).background(color.opacity(0.17),in:RoundedRectangle(cornerRadius:4))
                Text(deck.isStale ? t("上次确认","Stale") : transport == .playing ? t("正在播放","Playing") : deck.channelSignal == .present ? t("有信号","Signal present") : deck.isEmptyVerified ? t("空盘","Empty") : deck.isLoadedVerified ? t("已载入","Loaded") : t("未验证","Unverified"))
                    .font(.caption2.weight(.semibold)).foregroundStyle(transport == .playing || deck.channelSignal == .present ? Color.green : Color.secondary)
                if active { Text(t("当前基准","Reference")).font(.caption2.weight(.semibold)).foregroundStyle(red) }
                Spacer(minLength:6)
                if deck.identityVerified && !deck.isStale {
                    Button(model.manualDeck==deck.number ? t("自动","Auto") : t("设为基准","Set reference")) {
                        model.selectReferenceDeck(model.manualDeck==deck.number ? nil : deck.number)
                    }.buttonStyle(.bordered).font(.caption2)
                }
            }
            HStack(spacing:11) {
                Image(systemName:"opticaldisc").font(.title2).foregroundStyle(color).frame(width:32)
                VStack(alignment:.leading,spacing:3) {
                    Text(deck.title.isEmpty ? t("等待确认歌曲","Waiting for track") : deck.title).font(.headline).lineLimit(1)
                    Text(deck.artist.isEmpty ? "—" : deck.artist).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                    if active,let style=model.referenceGenre {
                        SongGenreBadge(value:style.label(english),source:style.genreSource)
                    }
                }.frame(maxWidth:.infinity,alignment:.leading)
                Text(deck.bpm.map { String(format:"%.0f BPM",$0) } ?? "BPM —").font(.subheadline.monospacedDigit().weight(.semibold)).lineLimit(1)
                Text(deck.key.isEmpty ? "—" : deck.key).font(.caption.weight(.semibold)).padding(5).background(Color.primary.opacity(0.08),in:RoundedRectangle(cornerRadius:5))
            }
        }.padding(12).frame(maxWidth:.infinity,alignment:.leading)
        .background(panel,in:RoundedRectangle(cornerRadius:9))
        .overlay(RoundedRectangle(cornerRadius:9).strokeBorder(active ? red : stroke,lineWidth:active ? 1.5 : 1))
    }

    private func matchRow(index:Int,match:LiveMatch)->some View {
        HStack(spacing:7) {
            Text("\(index+1)").font(.caption.monospacedDigit()).frame(width:24,alignment:.leading)
            VStack(alignment:.leading,spacing:3) {
                Text(match.title).font(.callout.weight(.semibold)).lineLimit(1).help(match.title)
                Text(match.artist).font(.caption2).foregroundStyle(.secondary).lineLimit(1).help(match.artist)
                SongGenreBadge(value:match.styleLabel(english),source:match.genreSource)
            }.frame(maxWidth:.infinity,alignment:.leading)
            Text(match.bpm.map{String(format:"%.1f",$0)} ?? "—").font(.caption.monospacedDigit()).frame(width:47)
            Text(match.key.isEmpty ? "—" : match.key).font(.caption).frame(width:42)
            VStack(spacing:1) {
                if model.selectedCategory == .habits,let count=match.historyCount {
                    Text("\(count)").font(.headline.monospacedDigit()).foregroundStyle(red)
                    Text(t("曾接","History")).font(.caption2).foregroundStyle(.secondary)
                } else {
                    Text(match.score>0 ? String(match.score) : "—").font(.headline.monospacedDigit()).foregroundStyle(red)
                    Text(match.score==0 ? t("待试听","Audition") : match.audioSimilarity == nil ? t("规则","Rules") : "AI").font(.caption2).foregroundStyle(.secondary)
                }
            }.frame(width:54)
            Text(match.reason).font(.caption2).foregroundStyle(.secondary).lineLimit(2)
                .frame(width:145,alignment:.leading).help(match.reason)
            Button { model.copyAndSearch(match,fromOverlay:false) } label: {
                Text(model.autoSearch ? t("复制并搜索","Copy & find") : t("复制","Copy")).font(.caption.weight(.medium))
            }.buttonStyle(.bordered).frame(width:90).disabled(model.referenceStale)
        }.padding(8).background(index==0 ? red.opacity(0.12) : Color.primary.opacity(0.03),in:RoundedRectangle(cornerRadius:7))
            .overlay(RoundedRectangle(cornerRadius:7).strokeBorder(index==0 ? red.opacity(0.7) : .clear))
    }
}
