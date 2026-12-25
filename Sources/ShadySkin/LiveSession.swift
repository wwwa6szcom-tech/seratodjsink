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
    let genreSource:String?
    let genreConfidence:String?
    let genreModelScore:Double?
    let artworkFile:String?
    let score: Int
    let reason: String
    let audioSimilarity: Double?
    let historyCount: Int?
    let lastTransitionAt: Double?
    let addedAt: Double?
    let addedSource: String?
    let playCount: Int?
    let lastPlayedAt: Double?
    enum CodingKeys: String, CodingKey {
        case id,title,artist,bpm,key,genre,score,reason
        case genreSource="genre_source",genreConfidence="genre_confidence",genreModelScore="genre_model_score"
        case artworkFile="artwork_file"
        case audioSimilarity="audio_similarity"
        case historyCount="history_count",lastTransitionAt="last_transition_at"
        case addedAt="added_at",addedSource="added_source",playCount="play_count",lastPlayedAt="last_played_at"
    }
    func styleLabel(_ english:Bool)->String {
        Self.styleLabel(genre,confidence:genreConfidence,english:english)
    }
    static func styleLabel(_ genre:String,confidence:String?,english:Bool)->String {
        guard !genre.isEmpty,genre != "待确认",genre.lowercased() != "unknown" else {
            return english ? "Genre unverified" : "曲风待确认"
        }
        if confidence=="low" { return genre+(english ? " · uncertain" : " · 待核验") }
        return genre
    }
}

struct LiveGenreReference:Decodable,Sendable,Equatable {
    let genre:String
    let genreSource:String?
    let genreConfidence:String?
    let genreModelScore:Double?
    let artworkFile:String?
    enum CodingKeys:String,CodingKey {
        case genre
        case genreSource="genre_source",genreConfidence="genre_confidence",genreModelScore="genre_model_score",artworkFile="artwork_file"
    }
    func label(_ english:Bool)->String { LiveMatch.styleLabel(genre,confidence:genreConfidence,english:english) }
}

private struct LiveLibraryReport: Decodable, Sendable {
    let ok: Bool
    let count: Int
    let audioCount: Int
    let state: String
    let matches: [LiveMatch]
    let reference:LiveGenreReference?
    let habits: [LiveMatch]?
    let newTracks: [LiveMatch]?
    let dormant: [LiveMatch]?
    let sessionPlayedCount: Int?
    let historyState: String?
    let playedHistoryState:String?
    let playedTracks:[LiveMatch]?
    let previousTrack:LiveMatch?
    let sessionRecordedCount:Int?
    enum CodingKeys: String,CodingKey {
        case ok,count,state,matches,reference
        case audioCount="audio_count"
        case habits,newTracks="new_tracks",dormant,sessionPlayedCount="session_played_count",historyState="history_state"
        case playedHistoryState="played_history_state",playedTracks="played_tracks",previousTrack="previous_track",sessionRecordedCount="session_recorded_count"
    }
}

enum LiveCategory: String, CaseIterable, Identifiable, Sendable {
    case ai,habits,new,dormant
    var id: String { rawValue }
    func label(_ english:Bool)->String {
        switch self {
        case .ai: return english ? "AI picks" : "AI 推荐"
        case .habits: return english ? "Frequent transitions" : "常接歌曲"
        case .new: return english ? "New · 15 days" : "新歌"
        case .dormant: return english ? "Long unplayed" : "久未播放"
        }
    }
    func explanation(_ english:Bool)->String {
        switch self {
        case .ai:return english ? "Style compatibility first, then tempo, key, energy and audio evidence" : "优先相近曲风，结合 BPM、调性、能量及音频证据"
        case .habits:return english ? "Earlier adjacent tracks in the same completed session, following this track" : "当前基准后曾经相邻的历史曲目，按接歌方向和次数排序"
        case .new:return english ? "Verified additions in Serato or on this Mac within the last 15 days" : "最近 15 天加入 Serato 或创建的已授权音乐文件（文件时间非演出核验）"
        case .dormant:return english ? "Previously played tracks with verified last-play dates and counts" : "至少 30 天未有播放历史的曾播曲目，结合 Serato 次数和最后记录日期"
        }
    }
}

enum LiveMode: String, CaseIterable, Identifiable, Sendable {
    case combined,smooth,up,down,cross
    var id: String { rawValue }
    func label(_ english: Bool) -> String {
        switch self {
        case .combined: return english ? "Style match" : "同风格"
        case .smooth: return english ? "Smooth" : "平滑"
        case .up: return english ? "Energy up" : "升能"
        case .down: return english ? "Energy down" : "降能"
        case .cross: return english ? "Cross genre" : "跨风格"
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
        if arguments.first=="--live-recommend" || arguments.first=="--live-server" {
            // Small, bounded vector operations on a single worker during DJ
            // playback; don't let BLAS reserve every core on Apple Silicon.
            for key in ["OMP_NUM_THREADS","OPENBLAS_NUM_THREADS","MKL_NUM_THREADS","VECLIB_MAXIMUM_THREADS","NUMEXPR_NUM_THREADS"] {
                env[key]="1"
            }
        }
        process.environment=env
        return process
    }
    /// Independent current-session query. The verified Serato PID window and
    /// launch timestamp are rechecked after reading, so an app restart cannot
    /// promote an old open SQLite session into the current deck display.
    static func loadedDecks() -> LiveDeckReport? {
        guard let running=LiveAX.runningSerato(),running.version=="4.0.0",
              let launch=running.app.launchDate?.timeIntervalSince1970,
              LiveAX.hasOwnedMainWindow(running) else { return nil }
        let token=running.session
        let payload=LiveDeckSQLite.read(launchTime:launch)
        guard let current=LiveAX.runningSerato(),current.session==token,
              LiveAX.hasOwnedMainWindow(current) else { return nil }
        guard payload.ok,let sid=payload.sessionID else {
            let invalid=["session_closed","session_stale","session_ambiguous","no_current_session","session_unverified","decks_ambiguous","deck_unverified","load_unverified"].contains(payload.state)
            if invalid { return .init(decks:[.unknown(1),.unknown(2)],status:"当前曲库会话未确认（\(payload.state)） / Current session unverified",capability:false,session:token,databaseInvalidated:true) }
            return nil
        }
        guard payload.decks.count==2,Set(payload.decks.map(\.number))==Set([1,2]) else { return nil }
        if let latest=payload.lastLoaded, !payload.decks.contains(where:{$0.number==latest && $0.loaded}) { return nil }
        if payload.decks.contains(where:{$0.loaded && ($0.eventID==nil || $0.loadedAt==nil)}) { return nil }
        let decks=payload.decks.sorted{$0.number<$1.number}.map { row in
            LiveDeck(number:row.number,title:row.title,artist:row.artist,
                transport:row.loaded ? .unknown : .stopped,bpm:row.bpm,key:row.key,
                identityVerified:row.loaded && !row.title.isEmpty && (!row.artist.isEmpty || !row.portableID.isEmpty),
                isEmptyVerified:!row.loaded,isLoadedVerified:row.loaded,
                portableID:row.loaded && !row.portableID.isEmpty ? row.portableID : nil,
                loadEventID:row.eventID,loadedAt:row.loadedAt,markedPlayed:row.markedPlayed,device:row.device)
        }
        return .init(decks:decks,status:"Serato 当前会话 · 实时载入状态 / Serato current loaded decks",
                     capability:decks.allSatisfy{$0.transport != .unknown},session:token,
                     databaseSessionID:sid,lastLoadedNumber:payload.lastLoaded)
    }

    fileprivate static func prewarm(token:UInt64) {
        // Verified session waiting for a reference. Warm the same resident
        // metadata snapshot used by the first recommendation. No history,
        // media-file decoding, or background analysis. Failure is optional.
        let result:LiveLibraryReport?=try? LiveRecommendationProcess.shared.query(
            arguments:["--status","--no-history"],
            token:token,as:LiveLibraryReport.self)
        _=result
    }

    fileprivate static func query(_ deck: LiveDeck?, mode: LiveMode, avoidRepeats:Bool=true, residentToken:UInt64, currentSessionID:Int64?=nil, browseCategories:Bool=false, fast:Bool=false,recentRecommendationIDs:[String]=[]) throws -> LiveLibraryReport {
        var arguments=["--live-recommend"]
        if let deck {
            arguments += ["--title=\(deck.title)", "--artist=\(deck.artist)", "--mode=\(mode.rawValue)"]
            if let bpm=deck.bpm { arguments.append("--bpm=\(bpm)") }
            if let portable=deck.portableID,deck.loadEventID != nil,!portable.isEmpty {
                arguments.append("--reference-portable-id=\(portable)")
            }
            if deck.fromVisual { arguments.append("--allow-ellipsized-ocr") }
        } else {
            arguments.append("--status")
            if browseCategories { arguments.append("--browse-categories") }
        }
        if fast { arguments.append("--no-history") }
        if deck != nil,!recentRecommendationIDs.isEmpty {
            arguments.append("--recent-recommendations="+recentRecommendationIDs.prefix(144).joined(separator:","))
        }
        if !avoidRepeats { arguments.append("--include-played") }
        if let currentSessionID { arguments.append("--current-session-id=\(currentSessionID)") }
        if deck != nil || browseCategories {
            do {
                return try LiveRecommendationProcess.shared.query(arguments:Array(arguments.dropFirst()),token:residentToken,as:LiveLibraryReport.self)
            } catch LiveRecommendationProcess.Failure.cancelled {
                throw LiveRecommendationProcess.Failure.cancelled
            } catch {
                guard LiveRecommendationProcess.shared.stillCurrent(residentToken) else { throw LiveRecommendationProcess.Failure.cancelled }
                // Retry once via the existing one-shot worker if the local
                // demand-only helper has exited or index generation changed.
            }
        }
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
    @Published private(set) var habitMatches: [LiveMatch]=[]
    @Published private(set) var newMatches: [LiveMatch]=[]
    @Published private(set) var dormantMatches: [LiveMatch]=[]
    @Published private(set) var sessionPlayedCount:Int?
    @Published private(set) var historyState:String?
    @Published private(set) var referenceGenre:LiveGenreReference?
    @Published private(set) var playedTracks:[LiveMatch]=[]
    @Published private(set) var sessionRecordedCount:Int?
    @Published private(set) var playedHistoryState:String?
    @Published private(set) var lastHistoryTrack:LiveMatch?
    @Published private(set) var previousDeck:LiveDeck?
    @Published private(set) var previousDeckGenre:LiveGenreReference?
    @Published var showPlayedHistory=false
    private var lastReferenceReason:LiveReferenceTracker.Reason?
    private var liveDiagnosticTrace=LiveDiagnosticTrace()
    private var recommendationMemory=LiveRecommendationMemory()
    // Identities are compared only in RAM; only counters leave this process.
    private var diagnosticIdentity:[Int:String]=[:]
    private var diagnosticRevision:[Int:Int]=[:]
    private var lastConfirmedAutomaticDeck:LiveDeck?
    private var lastConfirmedAutomaticGenre:LiveGenreReference?
    var previousTrackTitle:String? { previousDeck?.title ?? lastHistoryTrack?.title }
    var previousTrackArtist:String? { previousDeck?.artist ?? lastHistoryTrack?.artist }
    var previousTrackArtwork:String? { previousDeckGenre?.artworkFile ?? lastHistoryTrack?.artworkFile }
    var previousTrackIsObserved:Bool { previousDeck != nil }
    func togglePlayedHistory() {
        showPlayedHistory.toggle()
        if showPlayedHistory { queryCurrent(force:true) }
    }
    @Published var selectedCategory:LiveCategory = .ai {
        didSet {
            if oldValue != selectedCategory { resultPage=0 }
            // New/long-unplayed can be browsed even before a track is
            // loaded. Changing tabs with a reference uses shared results.
            if oldValue != selectedCategory && referenceDeck==nil && browsesWithoutDeck {
                queryCurrent(force:true)
            }
        }
    }
    private var browsesWithoutDeck:Bool {
        selectedCategory == .new || selectedCategory == .dormant
    }
    @Published var avoidRepeats=true { didSet { if oldValue != avoidRepeats { queryCurrent(force:true) } } }
    var displayMatches:[LiveMatch] {
        switch selectedCategory {
        case .ai:return matches
        case .habits:return habitMatches
        case .new:return newMatches
        case .dormant:return dormantMatches
        }
    }
    static let resultPageSize=12
    @Published private(set) var resultPage=0
    var resultPageCount:Int { max(1,(displayMatches.count+Self.resultPageSize-1)/Self.resultPageSize) }
    var resultPageOffset:Int { min(resultPage,resultPageCount-1)*Self.resultPageSize }
    var visibleMatches:[LiveMatch] {
        Array(displayMatches.dropFirst(resultPageOffset).prefix(Self.resultPageSize))
    }
    func changeResultPage(_ amount:Int) {
        resultPage=max(0,min(resultPageCount-1,resultPage+amount))
    }
    private func clampResultPage() { resultPage=min(resultPage,resultPageCount-1) }
    func emptyCategoryText(_ english:Bool)->String {
        if referenceDeck==nil && !browsesWithoutDeck {
            if observing && decks.contains(where:{$0.isLoadedVerified}) {
                let parts=status.components(separatedBy:" / ")
                let detail=english ? (parts.last ?? status) : (parts.first ?? status)
                return detail + (english ? " · Set a deck as reference to browse manually." : " · 可手动设为基准临时选曲。")
            }
            return english ? "Waiting for a loaded deck and playback evidence" : "等待载入歌曲和播放证据"
        }
        if queryInFlight { return english ? "Matching library…" : "正在匹配曲库…" }
        if selectedCategory != .ai,let historyState,historyState != "ready" {
            if historyState == "deadline" || historyState == "database_unavailable" {
                if historyRetryPending {
                    return english ? "Reading history again…" : "正在重新读取历史及日期资料…"
                }
                return english ? "History reading timed out; change mode to retry" : "历史读取超时，请切换推荐模式重试"
            }
            if historyState == "history_unsupported" || historyState == "unsupported_asset_schema" {
                return english ? "History database layout unsupported" : "当前历史数据库结构未支持"
            }
            return english ? "History / date metadata not verified yet" : "历史或日期资料暂未核验"
        }
        switch selectedCategory {
        case .ai:return recommendationStatus
        case .habits:return english ? "No verified adjacent history for this track" : "暂无此曲真实的历史接歌记录"
        case .new:return english ? "No verified available additions in the last 15 days" : "暂无符合近 15 天条件的可用新歌"
        case .dormant:return english ? "No verified long-unplayed matches" : "暂无符合条件的久未播放歌曲"
        }
    }
    private func clearMatches() {
        matches=[];habitMatches=[];newMatches=[];dormantMatches=[];resultPage=0
        sessionPlayedCount=nil;historyState=nil;referenceGenre=nil
    }
    @Published private(set) var libraryCount=0
    @Published private(set) var audioCount=0
    @Published private(set) var status="未开始实时识别 / Live detection off"
    @Published private(set) var recommendationStatus="导入曲库并完成离线分析后使用 / Prepare local library first"
    @Published private(set) var feedback=""
    @Published private(set) var observing=false
    @Published private(set) var visualEnabled=false
    @Published private(set) var s11Monitoring=UserDefaults.standard.object(forKey:"DJNB.s11.monitor") as? Bool ?? false
    @Published private(set) var s11Status="DJM-S11 监听未开启 / S11 MIDI monitor off"
    @Published private(set) var s11Snapshot=DJMS11MixerEvidence().snapshot
    private let s11=DJMS11Input()
    func setS11Monitoring(_ enabled:Bool) {
        s11Monitoring=enabled
        UserDefaults.standard.set(enabled,forKey:"DJNB.s11.monitor")
        if enabled && observing { s11.start() } else { s11.stop() }
        refreshS11Snapshot()
        if observing { poll() }
    }
    func confirmS11Routing(crossfader:Bool) {
        guard s11Monitoring,observing else { return }
        _=s11.confirmRouting(normalChannels:true,deckMappingVerified:true,standardCrossfaderVerified:crossfader)
        refreshS11Snapshot()
        if observing { poll() }
    }
    private func refreshS11Snapshot() {
        if s11Monitoring && observing { s11.refresh() }
        if s11Snapshot != s11.snapshot { s11Snapshot=s11.snapshot }
        if s11Status != s11.status { s11Status=s11.status }
    }
    private func applyS11Routes(_ report:LiveDeckReport)->LiveDeckReport {
        guard report.databaseVerified,s11Monitoring,s11Snapshot.connected,s11Snapshot.routingConfirmed else { return report }
        let mapped=report.decks.map { deck -> LiveDeck in
            if deck.isEmptyVerified { return deck.withTransport(.stopped,output:.silent) }
            guard deck.s11Recorded else { return deck }
            switch s11Snapshot.route(for:deck.number) {
            case .closed:
                // Physically closed channel route, regardless of transport.
                return deck.withTransport(deck.transport,output:.silent)
            case .open:
                if deck.transport == .playing || deck.channelSignal == .present {
                    return deck.withTransport(deck.transport,output:.audible)
                }
                // A fresh playback marker alone remains a provisional musical
                // reference; never promote it to measured audible output.
                return deck.withTransport(deck.transport,output:.unknown)
            case .unknown:
                return deck.withTransport(deck.transport,output:.unknown)
            }
        }
        return .init(decks:mapped,status:"DJM-S11 推子通路识别（非扬声器实测） / S11 fader routing evidence, not speaker measurement",
                     capability:mapped.allSatisfy{$0.output != .unknown || $0.transport != .unknown},
                     session:report.session,databaseSessionID:report.databaseSessionID,lastLoadedNumber:report.lastLoadedNumber)
    }
    @Published private(set) var preparationRunning=false
    @Published private(set) var overlayVisible=false
    @Published var overlayDark=UserDefaults.standard.bool(forKey:"DJNB.overlay.dark") {
        didSet {
            UserDefaults.standard.set(overlayDark, forKey:"DJNB.overlay.dark")
            panel?.appearance=NSAppearance(named:overlayDark ? .darkAqua : .aqua)
        }
    }
    @Published var opacity=0.70 { didSet { panel?.alphaValue=CGFloat(max(0.3,min(1,opacity))) } }
    @Published var pinned=true { didSet { panel?.level=pinned ? .floating : .normal } }
    @Published var collapsed=false { didSet { resizePanel() } }
    @Published private(set) var overlayWidth:CGFloat={
        let saved=UserDefaults.standard.double(forKey:"DJNB.overlay.width.v1")
        return CGFloat(saved>=360 ? min(720,saved) : 425)
    }()
    @Published private(set) var overlayHeight:CGFloat={
        let saved=UserDefaults.standard.double(forKey:"DJNB.overlay.height.v2")
        return CGFloat(saved>=360 ? min(900,max(390,saved)) : 570)
    }()
    func setOverlaySize(width:CGFloat,height:CGFloat,finished:Bool=true,fromGrip:Bool=false) {
        guard width.isFinite,height.isFinite else { return }
        let screen=(panel?.screen ?? NSScreen.main)?.visibleFrame
        let maximumWidth=max(360,min(720,(screen?.width ?? 740)-20))
        let maximumHeight=max(390,min(900,(screen?.height ?? 920)-18))
        overlayWidth=max(360,min(maximumWidth,width))
        overlayHeight=max(390,min(maximumHeight,height))
        // Compact mode keeps the 60-point ball, but remembers expanded size.
        resizePanel(anchorRight:!fromGrip)
        if finished {
            UserDefaults.standard.set(Double(overlayWidth),forKey:"DJNB.overlay.width.v1")
            UserDefaults.standard.set(Double(overlayHeight),forKey:"DJNB.overlay.height.v2")
        }
    }
    @Published var autoSearch=true
    @Published private(set) var searchVisualEnabled=false
    private var searchInFlight=false
    // The floating panel can cover the right-hand library toolbar. Hide
    // only our own nonactivating panel for an explicit search request, and
    // restore that exact panel when the verified search finishes.
    private weak var searchHiddenPanel: LivePanel?
    private static let searchVisualOptInKey="DJNB.Live.SearchVisualOptIn"
    @Published var mode: LiveMode = .combined { didSet { if oldValue != mode { queryCurrent(force:true) } } }

    private let io=DispatchQueue(label:"DJNB.live.io",qos:.utility)
    private let ax=DispatchQueue(label:"DJNB.live.ax",qos:.userInitiated)
    private let vision=LiveVisionObserver()
    private var timer: Timer?
    private var pollInFlight=false
    private var lastFallbackProbe:Date?
    private var visualPollInFlight=false
    private var lastVisualStarted:Date?
    private var visualCache:(report:LiveDeckReport,signature:String,date:Date)?
    private var databaseSessionID:Int64?
    private var prewarmedSession:String?
    private var quickSessionMarker:String?
    private var generation=UUID()
    private var queryGeneration=UUID()
    private var queryInFlight=false
    private var queryPending=false
    private var retryAfter: Date?
    @Published private var historyRetryPending=false
    private var historyRetryTask:Task<Void,Never>?
    private var historyRetryPolicy=HistoryRetryPolicy()

    private var activeHistoryKey:String {
        "\(databaseSessionID ?? 0)|\(latestIdentity ?? (browsesWithoutDeck ? "browse" : "none"))|\(mode.rawValue)|\(avoidRepeats)"
    }
    private func cancelHistoryRetry(reset:Bool=true) {
        historyRetryTask?.cancel()
        historyRetryTask=nil
        historyRetryPending=false
        if reset { historyRetryPolicy.reset() }
    }
    // A first cold read can time out on a real, large library even when
    // musical ranking succeeds. Retry only the same authorized context,
    // at most twice; avoid permanent polling or repeated heavy analysis.
    private func retryHistoryIfNeeded(_ state:String?) {
        let key=activeHistoryKey
        if historyRetryPolicy.context != key { cancelHistoryRetry();historyRetryPolicy.prepare(key) }
        guard HistoryRetryPolicy.transient(state) else {
            cancelHistoryRetry();return
        }
        guard historyRetryTask==nil,(referenceDeck != nil || browsesWithoutDeck),
              !referenceStale,!preparationRunning,
              let delay=historyRetryPolicy.nextDelay(for:key,state:state) else { return }
        historyRetryPending=true
        historyRetryTask=Task { [weak self] in
            try? await Task.sleep(nanoseconds:delay)
            guard !Task.isCancelled,let self else { return }
            self.historyRetryTask=nil;self.historyRetryPending=false
            guard self.activeHistoryKey==key,(self.referenceDeck != nil || self.browsesWithoutDeck),
                  !self.referenceStale,!self.preparationRunning else { return }
            self.queryCurrent(force:true)
        }
    }
    private var latestIdentity: String?
    private var referenceTempo:Double?
    private var referenceTempoIdentity:String?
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
        if #available(macOS 14.0,*),UserDefaults.standard.bool(forKey:Self.searchVisualOptInKey),
           CGPreflightScreenCaptureAccess() { searchVisualEnabled=true }
    }

    func setSearchVisualEnabled(_ enabled:Bool) {
        if !enabled {
            UserDefaults.standard.set(false,forKey:Self.searchVisualOptInKey)
            searchVisualEnabled=false;return
        }
        guard #available(macOS 14.0,*) else {
            feedback="搜索画面验证需要 macOS 14+ / Visual search requires macOS 14+";return
        }
        UserDefaults.standard.set(true,forKey:Self.searchVisualOptInKey)
        guard CGPreflightScreenCaptureAccess() || CGRequestScreenCaptureAccess() else {
            feedback="请授权屏幕录制后重启 DJ NB / Allow Screen Recording, then relaunch DJ NB";return
        }
        searchVisualEnabled=true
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

    /// A completed, validated library-import result updates visible counters
    /// immediately; does not change active or reference deck identity.
    func applyLibraryCounts(_ count:Int,audioCount:Int) {
        libraryCount=max(0,count)
        self.audioCount=max(0,min(libraryCount,audioCount))
    }

    func refreshLibrary() {
        guard !preparationRunning else { return }
        // The direct importer already sends authoritative counts; status-only
        // re-reads are unnecessary when a usable index is present.
        if referenceDeck==nil && libraryCount>0 && !browsesWithoutDeck { return }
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
            visualCache=nil
            clearReferenceState()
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
        lastFallbackProbe=nil
        observing=enabled
        timer?.invalidate(); timer=nil
        if enabled {
            if s11Monitoring { s11.start();refreshS11Snapshot() }
            status="正在验证 Serato 实时唱盘能力 / Checking Serato live capability"
            poll()
            // No audio inference in these polls; only read-only accessibility
            // observations or opt-in bounded screenshots.
            timer=Timer.scheduledTimer(withTimeInterval:1.5,repeats:true) { [weak self] _ in
                Task { @MainActor in self?.poll() }
            }
            timer?.tolerance=0.18
        } else {
            s11.stop();refreshS11Snapshot()
            decks=[.unknown(1),.unknown(2)]
            clearReferenceState()
            queryGeneration=UUID(); queryPending=false
            status="实时识别已关闭 / Live detection off"
            recommendationStatus="等待实时唱盘 / Waiting for active deck"
            Task { await vision.reset() }
        }
    }

    private func poll() {
        guard observing,!pollInFlight else { return }
        let token=generation
        pollInFlight=true
        let fallbackDue=lastFallbackProbe.map { Date().timeIntervalSince($0)>=8 } ?? true
        ax.async { [weak self] in
            // A verified current DB read already authenticates the process
            // before and after the transaction. Avoid continuous AX traversal
            // of Serato's UI and OCR of its windows during a performance.
            let database=LiveWorker.loadedDecks()
            let currentSession=database?.session ?? LiveAX.runningSerato()?.session
            let needsFallback=database == nil && fallbackDue && currentSession != nil
            let semantic=needsFallback ? LiveAX.observe() : nil
            Task { @MainActor in
                guard let self else { return }
                self.pollInFlight=false
                guard self.observing,self.generation==token else {
                    if self.observing { self.poll() }
                    return
                }
                if let database,database.databaseVerified {
                    self.refreshS11Snapshot()
                    // The database authenticates exact loaded identities, not
                    // transport. Reuse fresh evidence only for the same event;
                    // changing a standby candidate must not erase the active
                    // deck's evidence or trigger a new recommendation.
                    let observedWithTransport:LiveDeckReport
                    if self.visualEnabled,let cached=self.visualCache,
                       cached.report.session==database.session,Date().timeIntervalSince(cached.date)<=6 {
                        observedWithTransport=self.mergeDatabase(database,evidence:cached.report)
                    } else { observedWithTransport=database }
                    let observed=self.applyS11Routes(observedWithTransport)
                    if let last=self.lastReport,last.databaseVerified,
                       last.session==observed.session,last.databaseSessionID==observed.databaseSessionID,
                       last.decks==observed.decks,last.lastLoadedNumber==observed.lastLoadedNumber,
                       !self.referenceStale,self.retryAfter==nil {
                        let now=Date()
                        for value in observed.decks where value.knownHeader {
                            self.knownDecks[value.number]=(value,now)
                        }
                        if self.referenceDeck != nil { self.lastReferenceAt=now }
                    } else { self.consume(observed) }
                    self.warmIfWaiting(database)
                    if self.visualEnabled,database.decks.contains(where:{$0.isLoadedVerified}),#available(macOS 14.0,*) {
                        self.startVisual(database,token:token)
                    } else if !self.visualEnabled && self.referenceDeck==nil &&
                       !self.s11Snapshot.routingConfirmed {
                        self.status="等待播放识别授权（不按载入顺序推荐） / Enable playback observation"
                    }
                    return
                }
                if needsFallback { self.lastFallbackProbe=Date() }
                // Definitive invalidation must not be hidden by fallback
                // throttling or retain a previous DB track as fresh.
                if let database,database.databaseInvalidated {
                    self.consume(database)
                    return
                }
                guard let semantic else {
                    if currentSession != self.sessionToken || self.lastReport?.databaseVerified == true {
                        self.consume(.unavailable("等待确认 Serato 唱盘 / Waiting for verified Serato decks",session:currentSession))
                    }
                    return
                }
                self.consume(semantic)
                if self.visualEnabled,!semantic.capability,#available(macOS 14.0,*) {
                    self.startVisual(semantic,token:token)
                }
            }
        }
    }

    private func warmIfWaiting(_ database:LiveDeckReport) {
        guard database.databaseVerified,referenceDeck==nil,!preparationRunning,
              let sid=database.databaseSessionID,let session=database.session,
              !queryInFlight,libraryCount>0 else { return }
        let marker=session+"|"+String(sid)
        guard prewarmedSession != marker else { return }
        prewarmedSession=marker
        let token=LiveRecommendationProcess.shared.lifecycleToken()
        io.async { LiveWorker.prewarm(token:token) }
    }

    @available(macOS 14.0,*)
    private func startVisual(_ base:LiveDeckReport,token:UUID) {
        guard !visualPollInFlight,base.session != nil else { return }
        // Native DB still polls at 1.5s. Limit expensive visual enrichment
        // once a hardware playback marker already supplies a reference.
        if base.decks.contains(where:{$0.s11Recorded && $0.markedPlayed==true}),
           lastVisualStarted.map({Date().timeIntervalSince($0)<2.5})==true { return }
        lastVisualStarted=Date()
        visualPollInFlight=true
        let capturedSignature=base.databaseSignature
        let capturedSession=base.session
        let started=Date()
        Task { @MainActor [weak self] in
            guard let self else { return }
            let visual=await self.vision.observe(database:base.databaseVerified ? base : nil)
            // A fresh DB read after the visual capture ensures the picture
            // never supplies transport for a just-replaced or ejected song.
            let refreshed:LiveDeckReport?
            if base.databaseVerified {
                refreshed=await Task.detached(priority:.utility) { LiveWorker.loadedDecks() }.value
            } else { refreshed=nil }
            self.visualPollInFlight=false
            guard self.observing,self.visualEnabled,self.generation==token,
                  let current=self.lastReport,current.session==capturedSession,
                  visual.session==capturedSession else { return }
            if current.databaseVerified {
                // Refresh the current session. Merge only exact matching load
                // events per deck; an unrelated standby change must not
                // erase valid evidence from the unchanged playing deck.
                guard let capturedSignature,let refreshed,refreshed.databaseVerified,
                      refreshed.session==capturedSession,refreshed.databaseSessionID==base.databaseSessionID,
                      current.databaseSessionID==base.databaseSessionID,
                      current.databaseSignature==refreshed.databaseSignature else {
                    self.status="唱盘载入状态在读取期间变化，正在重新核验 / Deck changed during capture; retrying"
                    return
                }
                guard Date().timeIntervalSince(started)<=6 else {
                    self.status="屏幕读取超时，正在重新核验 / Playback capture timed out; retrying"
                    return
                }
                self.visualCache=(visual,capturedSignature,started)
                self.refreshS11Snapshot()
                self.consume(self.applyS11Routes(self.mergeDatabase(refreshed,evidence:visual)))
            } else if capturedSignature==nil {
                self.consume(self.merge(current,visual:visual))
            }
        }
    }

    private func mergeDatabase(_ database:LiveDeckReport,evidence:LiveDeckReport)->LiveDeckReport {
        guard database.databaseVerified,database.session==evidence.session else { return database }
        let combined=database.decks.map { row -> LiveDeck in
            guard row.isLoadedVerified,row.identityVerified,
                  let other=evidence.decks.first(where:{$0.number==row.number && $0.identityVerified && !$0.isStale}),
                  other.identity==row.identity,other.loadEventID==row.loadEventID,
                  other.portableID==row.portableID,
                  other.transport != .unknown || other.output != .unknown || other.channelSignal != .unknown || other.liveTempoVerified
            else { return row }
            // Conflicting positive transport cues are not combined. The
            // loaded identity and its exact local portable ID remain intact.
            let transport:LiveDeck.Transport=row.transport != .unknown && other.transport != .unknown && row.transport != other.transport ? .unknown : other.transport
            return row.withTransport(transport,bpm:other.bpm,output:other.output,channelSignal:other.channelSignal,liveTempoVerified:other.liveTempoVerified)
        }
        let allKnown=combined.allSatisfy{$0.transport != .unknown}
        // Expose the actual capture/control verification step rather than
        // masking unavailable window, calibration and sample diagnostics with
        // an indefinite generic waiting message.
        let allSignals=combined.allSatisfy{$0.isEmptyVerified || $0.channelSignal != .unknown}
        return .init(decks:combined,status:allKnown ? "Deck 播放状态已确认，外接主输出未必可见 / Transport verified; mixer output may be unavailable" : evidence.status,capability:allKnown || allSignals,session:database.session,
                     databaseSessionID:database.databaseSessionID,lastLoadedNumber:database.lastLoadedNumber)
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
        return .init(decks:combined,status:description,capability:known,session:semantic.session,databaseInvalidated:semantic.databaseInvalidated)
    }

    private func clearReferenceState() {
        LiveRecommendationProcess.shared.stop()
        activeDeck=nil;referenceDeck=nil;referenceStale=false;latestIdentity=nil;referenceTempo=nil;referenceTempoIdentity=nil;clearMatches()
        referenceLabel="等待唱盘 / Waiting for deck"
        queryGeneration=UUID();queryPending=false;retryAfter=nil
        cancelHistoryRetry()
        knownDecks=[:];lastReport=nil;lastReferenceAt=nil;manualDeck=nil;tracker.reset()
        sessionToken=nil;databaseSessionID=nil;visualCache=nil;lastVisualStarted=nil;prewarmedSession=nil;quickSessionMarker=nil
        playedTracks=[];sessionRecordedCount=nil;playedHistoryState=nil;lastHistoryTrack=nil
        previousDeck=nil;previousDeckGenre=nil;lastReferenceReason=nil
        lastConfirmedAutomaticDeck=nil;lastConfirmedAutomaticGenre=nil
        recommendationMemory.reset()
    }

    func selectReferenceDeck(_ number:Int?) {
        if let number {
            guard decks.contains(where:{$0.number==number && $0.identity != nil && !$0.isStale}) else {
                feedback="该唱盘歌曲尚未确认 / Deck identity not verified";return
            }
        }
        if number==nil,manualDeck != nil {
            // A manual selection has never been automatically established.
            // Do not keep its stale recommendations or inherit its reference
            // after the user returns to Auto.
            tracker.reset();referenceDeck=nil;referenceStale=false;lastReferenceAt=nil
            lastReferenceReason=nil;latestIdentity=nil;queryGeneration=UUID();queryPending=false
            referenceTempo=nil;referenceTempoIdentity=nil;clearMatches()
        }
        manualDeck=number
        if let lastReport { consume(lastReport) }
    }

    private func referenceText(_ reason:LiveReferenceTracker.Reason)->String {
        switch reason {
        case .playing:return "播放状态已确认（主输出未验证） / Transport verified; output unverified"
        case .channelSignal:return "唱盘信号已确认（外接主输出未验证） / Deck signal verified; external output unverified"
        case .audible:return s11Monitoring && s11Snapshot.routingConfirmed ?
            "S11 推子与播放证据（主输出推断） / S11 fader + play evidence" :
            "软件混音通路已确认 / Mixer route verified"
        case .recordedPlay:return "Serato 播放记录推断 · 主输出未验证 / Serato played marker; provisional reference"
        case .retainedReference:return "最近确认的播放唱盘 · 短时信号待核验 / Last verified reference; checking live signal"
        case .lastLoaded:return "最后载入 / Last loaded"
        case .soleLoaded:return "已载入（待播放） / Loaded (before playback)"
        case .verifiedLoaded:return "已确认载入 · 另一唱盘待确认 / Verified loaded deck"
        case .manual:return "手动指定 / Manual reference"
        }
    }

    private func consume(_ report: LiveDeckReport) {
        defer { recordLiveDiagnostic(report) }
        let now=Date()
        if report.session != sessionToken ||
            (report.databaseSessionID != nil && databaseSessionID != nil && report.databaseSessionID != databaseSessionID) ||
            (report.databaseInvalidated && databaseSessionID != nil) {
            clearReferenceState()
            sessionToken=report.session
        }
        if let sid=report.databaseSessionID { databaseSessionID=sid }
        // Switching between exact DB row identities and visual text
        // identities cannot establish a load event.
        if let last=lastReport,last.databaseVerified != report.databaseVerified { tracker.reset() }
        lastReport=report
        status=report.status
        if report.databaseVerified,report.decks.contains(where:{$0.s11Recorded}) {
            let labels=report.decks.map { deck -> String in
                let state:String
                if deck.isEmptyVerified { state="空盘" }
                else if deck.output == .silent { state="通路关闭" }
                else if deck.output == .audible { state="通路+播放证据" }
                else if deck.markedPlayed==true { state="已记播放" }
                else if deck.transport == .playing || deck.channelSignal == .present { state="试听/接歌待确认" }
                else { state="已载入" }
                return "D\(deck.number) \(state)"
            }.joined(separator:" · ")
            let englishLabels=report.decks.map { deck -> String in
                let state:String
                if deck.isEmptyVerified { state="empty" }
                else if deck.output == .silent { state="route closed" }
                else if deck.output == .audible { state="route + play" }
                else if deck.markedPlayed==true { state="recorded play" }
                else if deck.transport == .playing || deck.channelSignal == .present { state="cue or transition?" }
                else { state="loaded" }
                return "D\(deck.number) \(state)"
            }.joined(separator:" · ")
            status=labels+"（主输出未实测） / "+englishLabels+" (master unmeasured)"
        }
        guard report.session != nil else {
            decks=[.unknown(1),.unknown(2)]
            recommendationStatus="等待 Serato / Waiting for Serato"
            return
        }
        let fresh=report.decks
        // A positively observed ejection releases the manual reference.
        // Missing/unreadable observations never release a user's choice.
        if let pinned=manualDeck,fresh.contains(where:{$0.number==pinned && $0.isEmptyVerified && !$0.isStale}) {
            manualDeck=nil
        }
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
                         emptyVerified:value.isEmptyVerified && !value.isStale,transport:transport,output:value.output,channelSignal:value.channelSignal,
                         recordedPlayed:value.markedPlayed,s11Recorded:value.s11Recorded)
        }
        let picked=tracker.choose(observations,manual:manualDeck,currentSessionVerified:report.databaseVerified,
                                  recordedLastLoaded:report.lastLoadedNumber)
        guard let picked,let a=fresh.first(where:{$0.number==picked.number && $0.identity==picked.identity}) else {
            // During mode/window transitions keep previous verified output for
            // a short interval, explicitly stale. A confirmed unload/change,
            // timeout or two fresh ambiguous decks clears it immediately.
            if let previous=referenceDeck,let at=lastReferenceAt,
               now.timeIntervalSince(at)<=staleLimit,
               fresh.contains(where:{$0.number==previous.number && !$0.isEmptyVerified &&
                   $0.transport == .unknown && $0.output != .silent &&
                   ($0.displayIdentity==nil || $0.displayIdentity==previous.displayIdentity)}),
               !fresh.contains(where:{ $0.number==previous.number &&
                    ($0.isEmptyVerified || ($0.isLoadedVerified && $0.displayIdentity != previous.displayIdentity)
                        || ($0.identity != nil && $0.identity != previous.displayIdentity)) }) {
                referenceDeck=previous.staleCopy()
                referenceLabel="暂存上次结果（重新确认中） / Stale previous result"
                referenceStale=true
                recommendationStatus="歌曲暂未重新确认，推荐仅供参考 / Waiting for fresh deck evidence"
                // Invalidate outstanding results; keep already shown matches.
                queryGeneration=UUID();queryPending=false
                return
            }
            let hadReference=latestIdentity != nil || !matches.isEmpty || !habitMatches.isEmpty
            if hadReference { queryGeneration=UUID();clearMatches();latestIdentity=nil;queryPending=false }
            referenceDeck=nil;referenceStale=false;lastReferenceAt=nil
            if hadReference && browsesWithoutDeck { queryCurrent(force:true) }
            referenceLabel="等待实际播放 / Waiting for verified playback"
            recommendationStatus="仅载入歌曲不触发推荐；等待确认播放状态 / Loaded candidates do not trigger recommendations"
            return
        }
        let wasStale=referenceStale
        if picked.reason == .playing || picked.reason == .audible || picked.reason == .channelSignal {
            if let prior=lastConfirmedAutomaticDeck,prior.displayIdentity != a.displayIdentity {
                // Even if the old reference temporarily vanished while the
                // other was being verified, retain the last confirmed deck.
                previousDeck=prior;previousDeckGenre=lastConfirmedAutomaticGenre
                lastConfirmedAutomaticGenre=nil
            }
            lastConfirmedAutomaticDeck=a
        }
        lastReferenceReason=picked.reason
        referenceDeck=a;referenceStale=false;lastReferenceAt=now
        referenceLabel=referenceText(picked.reason)
        let tempoIdentity="\(a.number)|\(a.identity ?? "")"
        if referenceTempoIdentity != tempoIdentity {
            referenceTempoIdentity=tempoIdentity;referenceTempo=a.bpm
        } else if a.liveTempoVerified,let now=a.bpm,referenceTempo.map({ abs(now-$0)>=max(2,$0*0.02) }) ?? true {
            referenceTempo=now
        }
        let bpm=referenceTempo.map { String(format:"%.0f",$0) } ?? ""
        let identity="\(a.number)|\(a.identity ?? "")|\(bpm)|\(a.fromVisual)|\(mode.rawValue)"
        if latestIdentity != identity {
            latestIdentity=identity
            clearMatches()
            queryCurrent(force:true)
        } else if wasStale {
            if matches.isEmpty { queryCurrent(force:true) }
            else { recommendationStatus="歌曲已重新确认 / Deck reverified" }
        } else if let date=retryAfter,date<=Date() {
            retryAfter=nil;queryCurrent(force:true)
        }
    }

    private func recordLiveDiagnostic(_ report:LiveDeckReport) {
        func snapshot(_ number:Int)->LiveDiagnosticTrace.Deck {
            let d=report.decks.first(where:{$0.number==number}) ?? .unknown(number)
            let identity:LiveDiagnosticTrace.Deck.Identity
            if d.isStale { identity = .stale }
            else if d.isEmptyVerified {
                identity = .empty
                diagnosticIdentity[number]=nil
            } else if let id=d.identity {
                identity = .verified
                if diagnosticIdentity[number] != id {
                    diagnosticRevision[number,default:0]+=1
                    diagnosticIdentity[number]=id
                }
            } else { identity=d.isLoadedVerified ? .loaded : .unknown }
            let transport:LiveVisualTransport=d.transport == .playing ? .playing : d.transport == .stopped ? .stopped : .unknown
            return .init(identity:identity,revision:diagnosticRevision[number,default:0],
                         transport:d.isStale ? .unknown : transport,
                         signal:d.isStale ? .unknown : d.channelSignal,
                         output:d.isStale ? .unknown : d.output)
        }
        if report.session==nil { diagnosticIdentity.removeAll() }
        let left=snapshot(1),right=snapshot(2)
        liveDiagnosticTrace.record(.init(left:left,right:right,session:report.session != nil,
            database:report.databaseVerified,capability:report.capability,visual:visualEnabled,
            s11Connected:s11Snapshot.connected,routed:s11Snapshot.routingConfirmed,
            reference:referenceDeck?.number,stale:referenceStale,manual:manualDeck,
            reason:referenceDeck==nil ? nil : lastReferenceReason),
            uptime:ProcessInfo.processInfo.systemUptime)
    }

    func copyLiveDiagnostics() {
        let version=Bundle.main.object(forInfoDictionaryKey:"CFBundleShortVersionString") as? String ?? "development"
        let header="DJ NB \(version) | \(ProcessInfo.processInfo.operatingSystemVersionString)\n" +
            "AX=\(AXIsProcessTrusted()) screen=\(CGPreflightScreenCaptureAccess()) observing=\(observing) library=\(libraryCount) audio=\(audioCount)\n" +
            "AI=\(matches.count) habits=\(habitMatches.count) new=\(newMatches.count) dormant=\(dormantMatches.count) querying=\(queryInFlight)\n"
        let board=NSPasteboard.general
        board.clearContents()
        if board.setString(header+liveDiagnosticTrace.report,forType:.string) {
            feedback="已复制匿名诊断，可粘贴发送 / Anonymous diagnostics copied"
        } else { feedback="诊断复制失败 / Diagnostics copy failed" }
    }

    private func queryCurrent(force: Bool) {
        guard !preparationRunning,!referenceStale else { return }
        if historyRetryPolicy.context != activeHistoryKey { cancelHistoryRetry() }
        if queryInFlight {
            // Drop older result and coalesce rapidly changing observations.
            queryGeneration=UUID(); queryPending=true
            return
        }
        queryInFlight=true
        queryPending=false
        let token=UUID()
        queryGeneration=token
        // If a fresh capture briefly cannot read the platter tempo,
        // don't silently rerank to the original file BPM for the same load.
        let deck=referenceDeck.map { value in
            let id="\(value.number)|\(value.identity ?? "")"
            guard id==referenceTempoIdentity,let tempo=referenceTempo else { return value }
            return value.withTransport(value.transport,bpm:tempo)
        }
        let currentMode=mode
        let currentAvoidRepeats=avoidRepeats
        let currentSessionID=databaseSessionID
        let browseCategories=deck==nil && (browsesWithoutDeck || showPlayedHistory)
        let residentToken=LiveRecommendationProcess.shared.lifecycleToken()
        let identityAtRequest=latestIdentity
        let exposureKey=deck?.displayIdentity
        let recentRecommendationIDs=exposureKey.map { recommendationMemory.recentIDs(excluding:$0) } ?? []
        let quickMarker=sessionToken ?? "unverified-session"
        let quick=deck != nil && selectedCategory == .ai && matches.isEmpty && quickSessionMarker != quickMarker
        if quick { quickSessionMarker=quickMarker }
        if deck != nil {
            recommendationStatus="正在匹配 Serato 曲库 / Matching Serato library"
        }
        io.async { [weak self] in
            // On the first playing deck, surface verified content matches
            // without waiting for past-session history joins. The full pass
            // below retains the usual history and anti-repeat policy.
            if quick,let preview=try? LiveWorker.query(deck,mode:currentMode,avoidRepeats:currentAvoidRepeats,residentToken:residentToken,currentSessionID:currentSessionID,fast:true,recentRecommendationIDs:recentRecommendationIDs),preview.ok,!preview.matches.isEmpty {
                Task { @MainActor in
                    guard let self,self.queryGeneration==token,self.latestIdentity==identityAtRequest,
                          self.referenceDeck != nil,!self.referenceStale,!self.preparationRunning else { return }
                    self.matches=preview.matches
                    if let exposureKey { self.recommendationMemory.remember(reference:exposureKey,ids:preview.matches.map(\.id)) }
                    self.referenceGenre=preview.reference
                    self.libraryCount=preview.count
                    self.audioCount=preview.audioCount
                    self.clampResultPage()
                    self.recommendationStatus="初步曲风匹配已完成 · 正在核验历史 / Initial style matches; checking history"
                }
            }
            let result=Result { try LiveWorker.query(deck,mode:currentMode,avoidRepeats:currentAvoidRepeats,residentToken:residentToken,currentSessionID:currentSessionID,browseCategories:browseCategories,recentRecommendationIDs:recentRecommendationIDs) }
            Task { @MainActor in
                guard let self else { return }
                self.queryInFlight=false
                if self.queryGeneration==token && !self.preparationRunning {
                    switch result {
                    case .failure: self.recommendationStatus="本地分析服务不可用，请检查完整安装包 / Local engine unavailable"; self.clearMatches(); self.retryAfter=Date().addingTimeInterval(30)
                    case .success(let report):
                        self.libraryCount=report.count
                        self.audioCount=report.audioCount
                        if currentSessionID != nil,currentSessionID == self.databaseSessionID {
                            self.playedHistoryState=report.playedHistoryState
                            if report.playedHistoryState=="ready" {
                                self.playedTracks=report.playedTracks ?? []
                                self.sessionRecordedCount=report.sessionRecordedCount
                                self.lastHistoryTrack=report.previousTrack
                            }
                        }
                        // Status-only output cannot populate a live list.
                        if deck != nil, self.latestIdentity==identityAtRequest, self.referenceDeck != nil,!self.referenceStale {
                            self.matches=report.ok ? report.matches : []
                            if report.ok,let exposureKey { self.recommendationMemory.remember(reference:exposureKey,ids:report.matches.map(\.id)) }
                            self.referenceGenre=report.ok ? report.reference : nil
                            if self.referenceDeck?.displayIdentity==self.lastConfirmedAutomaticDeck?.displayIdentity,
                               self.lastReferenceReason != .manual {
                                self.lastConfirmedAutomaticGenre=self.referenceGenre
                            }
                            self.habitMatches=report.ok ? report.habits ?? [] : []
                            self.newMatches=report.ok ? report.newTracks ?? [] : []
                            self.dormantMatches=report.ok ? report.dormant ?? [] : []
                            self.sessionPlayedCount=report.sessionPlayedCount
                            self.historyState=report.historyState
                            self.clampResultPage()
                            self.retryHistoryIfNeeded(report.historyState)
                            self.recommendationStatus=self.describe(report.state)
                            if ["not_indexed","cache_error","stale_reference"].contains(report.state) {
                                self.retryAfter=Date().addingTimeInterval(30)
                            }
                        } else if browseCategories && self.referenceDeck==nil && !self.referenceStale {
                            self.newMatches=report.ok ? report.newTracks ?? [] : []
                            self.dormantMatches=report.ok ? report.dormant ?? [] : []
                            self.sessionPlayedCount=report.sessionPlayedCount
                            self.historyState=report.historyState
                            self.clampResultPage()
                            self.retryHistoryIfNeeded(report.historyState)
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
        case "not_indexed": return "当前歌曲尚未进入可用曲库 / Current song is not indexed or accessible"
        case "ambiguous": return "本地曲库存在同名同艺人版本，未猜测 / Ambiguous local versions"
        case "stale_reference": return "当前音频文件已变化，请重新分析 / Reanalyze changed file"
        case "no_candidates": return "当前策略没有匹配曲目 / No compatible candidates"
        case "cache_error": return "本地曲库读取异常 / Library cache unavailable"
        default: return "等待本地分析 / Waiting for local analysis"
        }
    }

    func copyAndSearch(_ track: LiveMatch, fromOverlay: Bool) {
        // Ensure stale on-screen actions cannot act on a previous generation.
        guard !referenceStale,(referenceDeck != nil || (browsesWithoutDeck && latestIdentity==nil)),
              (matches.contains(track) || habitMatches.contains(track) || newMatches.contains(track) || dormantMatches.contains(track)),
              !preparationRunning else {
            feedback="推荐已更新，请重新选择 / Recommendation changed"; return
        }
        guard !searchInFlight else {
            feedback="正在验证上一条搜索，请稍候 / Verifying previous search";return
        }
        // Preserve the complete recommendation metadata, not a truncated UI
        // label. All-library search uses the same text that remains copied.
        let query=[track.title,track.artist].map{$0.trimmingCharacters(in:.whitespacesAndNewlines)}
            .filter{!$0.isEmpty}.joined(separator:" ")
        guard !query.isEmpty else { feedback="曲目资料为空 / Track metadata empty";return }
        let board=NSPasteboard.general
        board.clearContents()
        guard board.setString(query,forType:.string) else {
            feedback="复制失败 / Copy failed"; return
        }
        if !autoSearch { feedback="已复制完整歌名和艺人 / Copied full title and artist"; return }
        feedback="已复制完整歌名和艺人，验证 Serato 搜索框 / Copied title and artist; checking search field"
        searchInFlight=true
        NotificationCenter.default.post(name:.visualSkinSearchWillBegin,object:nil)
        if let p=panel,p.isVisible {
            searchHiddenPanel=p
            p.orderOut(nil)
        }
        let useVisual=searchVisualEnabled
        ax.async { [weak self] in
            let running=LiveAX.runningSerato()
            let message=LiveAX.search(query,allowActivate:true)
            if message==LiveAX.needsVisualSearch,let running=running {
                if #available(macOS 14.0,*),useVisual {
                    let pid=running.app.processIdentifier,session=running.session
                    Task {
                        let outcome=await LiveSearchVisual.pasteVerified(query:query,pid:pid,session:session)
                        await MainActor.run { self?.finishSearch(outcome) }
                    }
                    return
                }
                Task { @MainActor in
                    self?.finishSearch("已复制歌名和艺人；开启「搜索画面验证」兼容 Serato 搜索框 / Copied title and artist; enable visual search verification")
                }
                return
            }
            Task { @MainActor in self?.finishSearch(message) }
        }
    }

    private func finishSearch(_ outcome:String) {
        feedback=outcome
        searchInFlight=false
        if let hidden=searchHiddenPanel,let current=panel,hidden === current,overlayVisible {
            current.orderFrontRegardless()
        }
        searchHiddenPanel=nil
        NotificationCenter.default.post(name:.visualSkinSearchDidEnd,object:nil)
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
                p.appearance=NSAppearance(named:overlayDark ? .darkAqua : .aqua)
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
    private func resizePanel(anchorRight:Bool=true) {
        guard let p=panel else { return }
        let visible=(p.screen ?? NSScreen.main)?.visibleFrame
        let size=collapsed ? NSSize(width:60,height:60) : NSSize(
            width:min(overlayWidth,(visible?.width ?? 740)-20),height:min(overlayHeight,(visible?.height ?? 920)-18))
        let old=p.frame
        var frame=NSRect(x:anchorRight ? old.maxX-size.width : old.minX,y:old.maxY-size.height,width:size.width,height:size.height)
        if let screen=p.screen ?? NSScreen.main {
            let v=screen.visibleFrame
            frame.origin.x=max(v.minX,min(frame.origin.x,v.maxX-frame.width))
            frame.origin.y=max(v.minY,min(frame.origin.y,v.maxY-frame.height))
        }
        p.setFrame(frame,display:true)
    }
}
