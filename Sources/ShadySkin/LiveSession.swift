import SwiftUI
import AppKit
import Combine
import ApplicationServices
import CoreGraphics
import Foundation
import Darwin
import ShadyCore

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
    /// Recommendation reference is separate from actual uniquely verified playback.
    @Published private(set) var referenceDeck: LiveDeck?
    @Published private(set) var referenceLabel="等待唱盘 / Waiting for deck"
    @Published private(set) var referenceStale=false
    @Published private(set) var manualDeck:Int?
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
    private var sessionToken:String?
    private var tracker=LiveReferenceTracker()
    private var lastReport:LiveDeckReport?
    private var knownDecks:[Int:(deck:LiveDeck,date:Date)]=[:]
    private var lastReferenceAt:Date?
    private let staleLimit:TimeInterval=15
    private var panel: LivePanel?
    private var english=false
    private static let visualOptInKey="DJNB.Live.VisualOptIn"

    init() {
        // Restore the user's explicit opt-in without requesting permissions,
        // starting observation, or opening the performance window at launch.
        if #available(macOS 14.0,*),UserDefaults.standard.bool(forKey:Self.visualOptInKey),
           CGPreflightScreenCaptureAccess() {
            visualEnabled=true
        }
    }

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

    /// Permission setup UI can opt in without starting observation. Existing
    /// performance toggle retains its intentional start-on-enable behavior.
    func requestScreenPermission() {
        setVisualEnabled(true,autoStart:false)
    }
    func setVisualEnabled(_ value: Bool,autoStart:Bool=true) {
        if !value {
            UserDefaults.standard.set(false,forKey:Self.visualOptInKey)
            visualEnabled=false
            Task { await vision.reset() }
            if observing { poll() }
            return
        }
        guard #available(macOS 14.0,*) else {
            status="屏幕备用识别需要 macOS 14+ / Visual fallback requires macOS 14+"
            return
        }
        // Remember explicit consent even if the OS requires a relaunch.
        // The next launch checks preflight only, with no automatic prompt.
        UserDefaults.standard.set(true,forKey:Self.visualOptInKey)
        guard CGPreflightScreenCaptureAccess() || CGRequestScreenCaptureAccess() else {
            status="需授权屏幕录制，并可能需要重启 DJ NB / Screen Recording permission required"
            return
        }
        visualEnabled=true
        if autoStart {
            if !observing { setObservationEnabled(true) }
            else { poll() }
        }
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
            clearReferenceState()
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
                    let visual=await self.vision.observe()
                    final=self.merge(report,visual:visual)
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

    private func merge(_ semantic:LiveDeckReport,visual:LiveDeckReport)->LiveDeckReport {
        guard semantic.session==visual.session else { return visual }
        let combined=[1,2].map { number -> LiveDeck in
            let ax=semantic.decks.first(where:{$0.number==number}) ?? .unknown(number)
            let screen=visual.decks.first(where:{$0.number==number}) ?? .unknown(number)
            if ax.knownHeader {
                // Semantic data is preferred; never merge an inconsistent
                // screenshot's transport onto a different song identity.
                if let a=ax.identity,let b=screen.identity,a==b,ax.transport == .unknown {
                    return .init(number:number,title:ax.title,artist:ax.artist,transport:screen.transport,bpm:ax.bpm ?? screen.bpm)
                }
                return ax
            }
            return screen.knownHeader || screen.transport != .unknown ? screen : ax
        }
        let known=combined.allSatisfy{$0.transport != .unknown}
        let description=semantic.decks.allSatisfy{$0.knownHeader} ? semantic.status : visual.status
        return .init(decks:combined,status:description,capability:known,session:semantic.session)
    }

    private func clearReferenceState() {
        activeDeck=nil;referenceDeck=nil;referenceStale=false;latestIdentity=nil;matches=[]
        referenceLabel="等待唱盘 / Waiting for deck"
        queryGeneration=UUID();queryPending=false;retryAfter=nil
        knownDecks=[:];lastReport=nil;lastReferenceAt=nil;manualDeck=nil;tracker.reset()
        sessionToken=nil
    }

    func selectReferenceDeck(_ number:Int?) {
        if let number {
            guard decks.contains(where:{$0.number==number && $0.identity != nil && !$0.isStale}) else {
                feedback="该唱盘歌曲尚未确认 / Deck identity not verified";return
            }
        }
        manualDeck=number
        if let lastReport { consume(lastReport) }
    }

    private func referenceText(_ reason:LiveReferenceTracker.Reason)->String {
        switch reason {
        case .playing:return "正在播放 / Playing"
        case .lastLoaded:return "最后载入 / Last loaded"
        case .soleLoaded:return "已载入（待播放） / Loaded (before playback)"
        case .verifiedLoaded:return "已确认载入 · 另一唱盘待确认 / Verified loaded deck"
        case .manual:return "手动指定 / Manual reference"
        }
    }

    private func consume(_ report: LiveDeckReport) {
        let now=Date()
        if report.session != sessionToken {
            clearReferenceState()
            sessionToken=report.session
        }
        lastReport=report
        status=report.status
        guard report.session != nil else {
            decks=[.unknown(1),.unknown(2)]
            recommendationStatus="等待 Serato / Waiting for Serato"
            return
        }
        let fresh=report.decks
        activeDeck=report.active
        decks=[1,2].map { number in
            let value=fresh.first(where:{$0.number==number}) ?? .unknown(number)
            if value.knownHeader && !value.isStale {
                knownDecks[number]=(value,now)
                return value
            }
            if let old=knownDecks[number],now.timeIntervalSince(old.date)<=staleLimit {
                return old.deck.staleCopy()
            }
            knownDecks[number]=nil
            return value
        }
        let observations=fresh.map { value -> LiveReferenceTracker.Observation in
            let transport:LiveVisualTransport
            switch value.transport {
            case .playing:transport = .playing
            case .stopped:transport = .stopped
            case .unknown:transport = .unknown
            }
            return .init(number:value.number,identity:value.identity,
                         emptyVerified:value.isEmptyVerified && !value.isStale,transport:transport)
        }
        var picked=tracker.choose(observations,manual:manualDeck)
        // A disappearing header must not make us jump to an unrelated deck
        // solely because it is the one currently readable.
        if let choice=picked,choice.reason == .verifiedLoaded,let prior=referenceDeck,
           prior.number != choice.number,let at=lastReferenceAt,
           now.timeIntervalSince(at)<=staleLimit,
           !fresh.contains(where:{$0.number==prior.number && $0.knownHeader}) {
            picked=nil
        }
        guard let picked,let a=fresh.first(where:{$0.number==picked.number && $0.identity==picked.identity}) else {
            // During mode/window transitions keep previous verified output for
            // a short interval, explicitly stale. A confirmed unload/change,
            // timeout or two fresh ambiguous decks clears it immediately.
            if let previous=referenceDeck,let at=lastReferenceAt,
               now.timeIntervalSince(at)<=staleLimit,
               fresh.contains(where:{!$0.knownHeader}),
               !fresh.contains(where:{ $0.number==previous.number &&
                    ($0.isEmptyVerified || ($0.identity != nil && $0.identity != (previous.title+"|"+previous.artist))) }) {
                referenceDeck=previous.staleCopy()
                referenceLabel="暂存上次结果（重新确认中） / Stale previous result"
                referenceStale=true
                recommendationStatus="歌曲暂未重新确认，推荐仅供参考 / Waiting for fresh deck evidence"
                // Invalidate outstanding results; keep already shown matches.
                queryGeneration=UUID();queryPending=false
                return
            }
            if latestIdentity != nil || !matches.isEmpty { queryGeneration=UUID();matches=[];latestIdentity=nil;queryPending=false }
            referenceDeck=nil;referenceStale=false;lastReferenceAt=nil
            referenceLabel="请选择已确认的唱盘 / Select a verified deck"
            recommendationStatus="等待确认歌曲，或手动选择已载入唱盘 / Waiting for verified header or manual deck selection"
            return
        }
        let wasStale=referenceStale
        referenceDeck=a;referenceStale=false;lastReferenceAt=now
        referenceLabel=referenceText(picked.reason)
        let bpm=a.bpm.map { String(format:"%.1f",$0) } ?? ""
        let identity="\(a.number)|\(a.title)|\(a.artist)|\(bpm)|\(a.fromVisual)|\(mode.rawValue)"
        if latestIdentity != identity {
            latestIdentity=identity
            matches=[]
            queryCurrent(force:true)
        } else if wasStale {
            if matches.isEmpty { queryCurrent(force:true) }
            else { recommendationStatus="歌曲已重新确认 / Deck reverified" }
        } else if let date=retryAfter,date<=Date() {
            retryAfter=nil;queryCurrent(force:true)
        }
    }

    private func queryCurrent(force: Bool) {
        guard !preparationRunning,!referenceStale else { return }
        if queryInFlight {
            // Drop older result and coalesce rapidly changing observations.
            queryGeneration=UUID(); queryPending=true
            return
        }
        queryInFlight=true
        queryPending=false
        let token=UUID()
        queryGeneration=token
        let deck=referenceDeck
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
                        if deck != nil, self.latestIdentity==identityAtRequest, self.referenceDeck != nil,!self.referenceStale {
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
        guard referenceDeck != nil,!referenceStale,matches.contains(track),!preparationRunning else {
            feedback="推荐已更新，请重新选择 / Recommendation changed"; return
        }
        let board=NSPasteboard.general
        board.clearContents()
        guard board.setString(track.title,forType:.string) else {
            feedback="复制失败 / Copy failed"; return
        }
        if !autoSearch { feedback="已复制歌名 / Title copied"; return }
        // The user can manually paste the title if AX cannot be verified;
        // an automatically verified search uses title + artist for precision.
        let query=[track.title,track.artist].filter{!$0.trimmingCharacters(in:.whitespacesAndNewlines).isEmpty}.joined(separator:" ")
        feedback="已复制歌名，验证 Serato 搜索框 / Copied title; checking search field"
        ax.async { [weak self] in
            let message=LiveAX.search(query,allowActivate:!fromOverlay)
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
