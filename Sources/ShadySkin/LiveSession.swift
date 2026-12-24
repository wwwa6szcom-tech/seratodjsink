import SwiftUI
import AppKit
import Combine
import ApplicationServices
import CoreGraphics
import Foundation
import Darwin

struct LiveMatch: Decodable, Identifiable, Equatable, Sendable {
    let id: String
    let title: String
    let artist: String
    let bpm: Double?
    let key: String
    let genre: String
    let score: Int
    let reason: String
    let audioSimilarity: Double?
    enum CodingKeys: String, CodingKey {
        case id,title,artist,bpm,key,genre,score,reason
        case audioSimilarity="audio_similarity"
    }
}

private struct LiveLibraryReport: Decodable, Sendable {
    let ok: Bool
    let count: Int
    let audioCount: Int
    let state: String
    let matches: [LiveMatch]
    enum CodingKeys: String,CodingKey {
        case ok,count,state,matches
        case audioCount="audio_count"
    }
}

enum LiveMode: String, CaseIterable, Identifiable, Sendable {
    case combined,smooth,up,down
    var id: String { rawValue }
    func label(_ english: Bool) -> String {
        switch self {
        case .combined: return english ? "Smart" : "智能综合"
        case .smooth: return english ? "Smooth" : "平滑"
        case .up: return english ? "Energy up" : "升能"
        case .down: return english ? "Energy down" : "降能"
        }
    }
}

enum LiveWorker {
    /// Only the bundled helper or an already-installed contributor runtime; no
    /// network and no external shell. The native worker is read-only.
    static func child(arguments: [String]) throws -> Process {
        let process=Process()
        let embedded=Bundle.main.bundleURL.appendingPathComponent("Contents/Helpers/DJ NB Flow.app/Contents/MacOS/DJ NB Flow")
        if FileManager.default.isExecutableFile(atPath:embedded.path) {
            process.executableURL=embedded
            process.arguments=arguments
            process.currentDirectoryURL=FileManager.default.homeDirectoryForCurrentUser
        } else {
            let python=FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Application Support/SHADY DJ/FlowRuntime/bin/python")
            let bundled=Bundle.main.resourceURL?.appendingPathComponent("Flow/main.py")
            let source=URL(fileURLWithPath:#filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent().appendingPathComponent("Flow/main.py")
            let script=bundled.flatMap{FileManager.default.isReadableFile(atPath:$0.path) ? $0 : nil} ?? source
            guard FileManager.default.isExecutableFile(atPath:python.path),
                  FileManager.default.isReadableFile(atPath:script.path) else {
                throw CocoaError(.fileNoSuchFile)
            }
            process.executableURL=python
            process.arguments=[script.path]+arguments
            process.currentDirectoryURL=script.deletingLastPathComponent()
        }
        var env=ProcessInfo.processInfo.environment
        env["PYTHONDONTWRITEBYTECODE"]="1"
        env["HF_HUB_OFFLINE"]="1"
        env["TRANSFORMERS_OFFLINE"]="1"
        process.environment=env
        return process
    }
    fileprivate static func query(_ deck: LiveDeck?, mode: LiveMode) throws -> LiveLibraryReport {
        var arguments=["--live-recommend"]
        if let deck {
            arguments += ["--title=\(deck.title)", "--artist=\(deck.artist)", "--mode=\(mode.rawValue)"]
            if let bpm=deck.bpm { arguments.append("--bpm=\(bpm)") }
            if deck.fromVisual { arguments.append("--allow-ellipsized-ocr") }
        } else { arguments.append("--status") }
        let process=try child(arguments:arguments)
        let stdout=Pipe()
        process.standardOutput=stdout
        process.standardError=FileHandle.nullDevice
        try process.run()
        try? stdout.fileHandleForWriting.close()
        let timeout=DispatchWorkItem {
            if process.isRunning {
                process.terminate()
                // A blocked external-volume stat must not hang the worker
                // forever. Only this child is signalled, never Serato.
                Thread.sleep(forTimeInterval:0.5)
                if process.isRunning { kill(process.processIdentifier,SIGKILL) }
            }
        }
        DispatchQueue.global().asyncAfter(deadline:.now()+25,execute:timeout)
        defer { timeout.cancel() }
        let data=stdout.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        guard data.count<=300_000 else { throw CocoaError(.fileReadCorruptFile) }
        return try JSONDecoder().decode(LiveLibraryReport.self,from:data)
    }
}

/// Sole source for the native main AI page and the performance float.
/// Never invents deck/song data. Only completed, current-generation results
/// from a verified transport observation can appear in the recommendation list.
@MainActor
final class LiveSessionModel: ObservableObject {
    @Published private(set) var decks: [LiveDeck]=[.unknown(1),.unknown(2)]
    @Published private(set) var activeDeck: LiveDeck?
    @Published private(set) var matches: [LiveMatch]=[]
    @Published private(set) var libraryCount=0
    @Published private(set) var audioCount=0
    @Published private(set) var status="未开始实时识别 / Live detection off"
    @Published private(set) var recommendationStatus="导入曲库并完成离线分析后使用 / Prepare local library first"
    @Published private(set) var feedback=""
    @Published private(set) var observing=false
    @Published private(set) var visualEnabled=false
    @Published private(set) var preparationRunning=false
    @Published private(set) var overlayVisible=false
    @Published var opacity=0.70 { didSet { panel?.alphaValue=CGFloat(max(0.3,min(1,opacity))) } }
    @Published var pinned=true { didSet { panel?.level=pinned ? .floating : .normal } }
    @Published var collapsed=false { didSet { resizePanel() } }
    @Published var autoSearch=true
    @Published var mode: LiveMode = .combined { didSet { if oldValue != mode { queryCurrent(force:true) } } }

    private let io=DispatchQueue(label:"DJNB.live.io",qos:.utility)
    private let ax=DispatchQueue(label:"DJNB.live.ax",qos:.userInitiated)
    private let vision=LiveVisionObserver()
    private var timer: Timer?
    private var pollInFlight=false
    private var generation=UUID()
    private var queryGeneration=UUID()
    private var queryInFlight=false
    private var queryPending=false
    private var retryAfter: Date?
    private var latestIdentity: String?
    private var panel: LivePanel?
    private var english=false

    func setLanguage(_ english: Bool) {
        self.english=english
    }

    func setPreparationRunning(_ value: Bool) {
        preparationRunning=value
        if value {
            setOverlay(false)
            setObservationEnabled(false)
            status="曲库准备期间暂停实时识别 / Live detection paused while preparing library"
        } else {
            refreshLibrary()
        }
    }

    func refreshLibrary() {
        guard !preparationRunning else { return }
        queryCurrent(force:true)
    }

    func requestAccessibility() {
        // Apple permission prompt is only triggered by an explicit button.
        let options=[kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String:true] as CFDictionary
        _=AXIsProcessTrustedWithOptions(options)
        if observing { poll() }
    }

    func setVisualEnabled(_ value: Bool) {
        if !value {
            visualEnabled=false
            Task { await vision.reset() }
            if observing { poll() }
            return
        }
        guard #available(macOS 14.0,*) else {
            status="屏幕备用识别需要 macOS 14+ / Visual fallback requires macOS 14+"
            return
        }
        // Opt-in capture of one Serato window only; Screen Recording permission
        // is not requested during a background poll.
        guard CGPreflightScreenCaptureAccess() || CGRequestScreenCaptureAccess() else {
            status="需授权屏幕录制，并可能需要重启 DJ NB / Screen Recording permission required"
            return
        }
        visualEnabled=true
        if !observing { setObservationEnabled(true) }
        else { poll() }
    }

    func setObservationEnabled(_ enabled: Bool) {
        if enabled && preparationRunning {
            status="请结束曲库准备后再开启识别 / Stop library preparation first"
            return
        }
        if enabled == observing { if enabled { poll() }; return }
        generation=UUID()
        observing=enabled
        timer?.invalidate(); timer=nil
        if enabled {
            status="正在验证 Serato 实时唱盘能力 / Checking Serato live capability"
            poll()
            // No audio inference in these polls; only read-only accessibility
            // observations or opt-in bounded screenshots.
            timer=Timer.scheduledTimer(withTimeInterval:1.7,repeats:true) { [weak self] _ in
                Task { @MainActor in self?.poll() }
            }
        } else {
            decks=[.unknown(1),.unknown(2)]
            activeDeck=nil; latestIdentity=nil; matches=[]
            queryGeneration=UUID(); queryPending=false
            status="实时识别已关闭 / Live detection off"
            recommendationStatus="等待实时唱盘 / Waiting for active deck"
            Task { await vision.reset() }
        }
    }

    private func poll() {
        guard observing, !pollInFlight else { return }
        let token=generation
        let permitVisual=visualEnabled
        pollInFlight=true
        ax.async { [weak self] in
            let report=LiveAX.observe()
            Task { @MainActor in
                guard let self else { return }
                // Visual polling is solely a fallback when AX cannot verify
                // dual transport states, and only after explicit permission.
                var final=report
                if !report.capability, permitVisual, self.observing,
                   self.generation==token, #available(macOS 14.0,*) {
                    final=await self.vision.observe()
                } else {
                    await self.vision.reset()
                }
                self.pollInFlight=false
                guard self.observing, self.generation==token else {
                    if self.observing { self.poll() }
                    return
                }
                self.consume(final)
            }
        }
    }

    private func consume(_ report: LiveDeckReport) {
        decks=report.decks
        status=report.status
        activeDeck=report.active
        guard let a=report.active else {
            if latestIdentity != nil || !matches.isEmpty {
                queryGeneration=UUID(); matches=[]; latestIdentity=nil; queryPending=false
            }
            recommendationStatus="没有唯一可确认的正在播放唱盘 / No uniquely verified active deck"
            return
        }
        let bpm=a.bpm.map { String(format:"%.1f",$0) } ?? ""
        let identity="\(a.number)|\(a.title)|\(a.artist)|\(bpm)|\(a.fromVisual)|\(mode.rawValue)"
        if latestIdentity != identity {
            latestIdentity=identity
            matches=[]
            queryCurrent(force:true)
        } else if let date=retryAfter, date<=Date() {
            retryAfter=nil
            queryCurrent(force:true)
        }
    }

    private func queryCurrent(force: Bool) {
        guard !preparationRunning else { return }
        if queryInFlight {
            // Drop older result and coalesce rapidly changing observations.
            queryGeneration=UUID(); queryPending=true
            return
        }
        queryInFlight=true
        queryPending=false
        let token=UUID()
        queryGeneration=token
        let deck=activeDeck
        let currentMode=mode
        let identityAtRequest=latestIdentity
        if deck != nil {
            recommendationStatus="正在匹配本地已分析曲库 / Matching analyzed local library"
        }
        io.async { [weak self] in
            let result=Result { try LiveWorker.query(deck,mode:currentMode) }
            Task { @MainActor in
                guard let self else { return }
                self.queryInFlight=false
                if self.queryGeneration==token && !self.preparationRunning {
                    switch result {
                    case .failure: self.recommendationStatus="本地分析服务不可用，请检查完整安装包 / Local engine unavailable"; self.matches=[]; self.retryAfter=Date().addingTimeInterval(12)
                    case .success(let report):
                        self.libraryCount=report.count
                        self.audioCount=report.audioCount
                        // Status-only output cannot populate a live list.
                        if deck != nil, self.latestIdentity==identityAtRequest, self.activeDeck != nil {
                            self.matches=report.ok ? report.matches : []
                            self.recommendationStatus=self.describe(report.state)
                            if ["not_indexed","cache_error","stale_reference"].contains(report.state) {
                                self.retryAfter=Date().addingTimeInterval(15)
                            }
                        } else if report.count==0 {
                            self.recommendationStatus="本地曲库为空，请先准备音乐 / Local library is empty"
                        }
                    }
                }
                if self.queryPending { self.queryCurrent(force:true) }
            }
        }
    }
    private func describe(_ state: String) -> String {
        switch state {
        case "ready": return "已匹配当前唱盘；分数为估计，不保证完美混音 / Ranked compatibility estimates"
        case "identity_unverified": return "曲名或艺人未确认 / Track identity unverified"
        case "not_indexed": return "当前歌曲不在已分析的本地曲库 / Current song is not indexed"
        case "ambiguous": return "本地曲库存在同名同艺人版本，未猜测 / Ambiguous local versions"
        case "stale_reference": return "当前音频文件已变化，请重新分析 / Reanalyze changed file"
        case "no_candidates": return "当前策略没有匹配曲目 / No compatible candidates"
        case "cache_error": return "本地曲库读取异常 / Library cache unavailable"
        default: return "等待本地分析 / Waiting for local analysis"
        }
    }

    func copyAndSearch(_ track: LiveMatch, fromOverlay: Bool) {
        // Ensure stale on-screen actions cannot act on a previous generation.
        guard activeDeck != nil, matches.contains(track), !preparationRunning else {
            feedback="推荐已更新，请重新选择 / Recommendation changed"; return
        }
        let board=NSPasteboard.general
        board.clearContents()
        guard board.setString(track.title,forType:.string) else {
            feedback="复制失败 / Copy failed"; return
        }
        if !autoSearch { feedback="已复制歌名 / Title copied"; return }
        let title=track.title
        feedback="已复制，验证 Serato 搜索框 / Copied; checking search field"
        ax.async { [weak self] in
            let message=LiveAX.search(title,allowActivate:!fromOverlay)
            Task { @MainActor in self?.feedback=message }
        }
    }

    func setOverlay(_ enabled: Bool) {
        if enabled {
            guard !preparationRunning else {
                status="请先结束曲库准备 / Stop library preparation first"; return
            }
            if !observing { setObservationEnabled(true) }
            overlayVisible=true
            if panel == nil {
                let p=LivePanel()
                p.contentView=LiveHostingView(rootView: LiveOverlayView(model:self,english:english))
                p.alphaValue=CGFloat(max(0.3,min(1,opacity))); p.level=pinned ? .floating : .normal
                let visible=(NSScreen.main?.visibleFrame ?? NSRect(x:0,y:0,width:1200,height:800))
                p.setFrameOrigin(NSPoint(x:visible.maxX-p.frame.width-24,y:visible.minY+32))
                panel=p
            }
            resizePanel()
            panel?.orderFrontRegardless()
        } else {
            overlayVisible=false
            panel?.orderOut(nil)
            panel?.contentView=nil
            panel=nil
        }
    }
    private func resizePanel() {
        guard let p=panel else { return }
        let size=collapsed ? NSSize(width:60,height:60) : NSSize(width:360,height:272)
        let old=p.frame
        var frame=NSRect(x:old.maxX-size.width,y:old.maxY-size.height,width:size.width,height:size.height)
        if let screen=p.screen ?? NSScreen.main {
            let v=screen.visibleFrame
            frame.origin.x=max(v.minX,min(frame.origin.x,v.maxX-frame.width))
            frame.origin.y=max(v.minY,min(frame.origin.y,v.maxY-frame.height))
        }
        p.setFrame(frame,display:true)
    }
}
