import AppKit
import ApplicationServices
import CoreGraphics
import Foundation
import ShadyCore

/// A returned identity means its source exposed a title, artist, and transport
/// evidence. An empty or unsupported deck is never inferred from history.
struct LiveDeck: Equatable, Sendable {
    enum Transport: String, Hashable, Sendable { case playing, stopped, unknown }
    let number: Int
    let title: String
    let artist: String
    let transport: Transport
    let output:LiveVisualOutput
    let channelSignal:LiveChannelSignal
    let bpm: Double?
    /// Decimal platter tempo from fresh, same-event visual samples.
    let liveTempoVerified:Bool
    let key: String
    let fromVisual: Bool
    /// Positive header identity can be verified independently of transport.
    let identityVerified: Bool
    let isEmptyVerified: Bool
    let isStale: Bool
    let isLoadedVerified:Bool
    /// Only populated by the verified current open Serato session reader.
    let portableID:String?
    let loadEventID:Int64?
    let loadedAt:Double?
    let markedPlayed:Bool?
    let device:String?
    var s11Recorded:Bool { device.map(DJMS11MixerEvidence.isExactModel) ?? false }
    var offlineRecorded:Bool { device?.trimmingCharacters(in:.whitespacesAndNewlines).lowercased()=="offline" }
    init(number:Int,title:String,artist:String,transport:Transport,bpm:Double?,key:String="",
         fromVisual:Bool=false,identityVerified:Bool?=nil,isEmptyVerified:Bool=false,isStale:Bool=false,
         isLoadedVerified:Bool?=nil,portableID:String?=nil,loadEventID:Int64?=nil,loadedAt:Double?=nil,
         output:LiveVisualOutput = .unknown,markedPlayed:Bool?=nil,channelSignal:LiveChannelSignal = .unknown,device:String?=nil,liveTempoVerified:Bool=false) {
        self.number=number;self.title=title;self.artist=artist;self.transport=transport;self.bpm=bpm;self.key=key;self.fromVisual=fromVisual
        self.identityVerified=identityVerified ?? (!title.isEmpty && !artist.isEmpty && !isEmptyVerified)
        self.isEmptyVerified=isEmptyVerified;self.isStale=isStale
        self.isLoadedVerified=isLoadedVerified ?? (!title.isEmpty && !artist.isEmpty && !isEmptyVerified)
        self.portableID=portableID;self.loadEventID=loadEventID;self.loadedAt=loadedAt;self.output=output;self.markedPlayed=markedPlayed;self.channelSignal=channelSignal;self.device=device;self.liveTempoVerified=liveTempoVerified
    }
    var displayIdentity:String? {
        guard identityVerified,!isEmptyVerified else { return nil }
        // Current DB row ID and portable file ID distinguish duplicate/reloaded
        // tracks. Never expose this internal identity as status/log output.
        if let event=loadEventID { return "db:\(event):\(portableID ?? "")|"+title+"|"+artist }
        return title+"|"+artist
    }
    var identity:String? { isStale ? nil : displayIdentity }
    var knownHeader:Bool { identityVerified || isEmptyVerified || isLoadedVerified }
    func staleCopy() -> Self {
        .init(number:number,title:title,artist:artist,transport:.unknown,bpm:bpm,key:key,
              fromVisual:fromVisual,identityVerified:identityVerified,isEmptyVerified:isEmptyVerified,isStale:true,
              isLoadedVerified:isLoadedVerified,portableID:portableID,loadEventID:loadEventID,loadedAt:loadedAt,markedPlayed:markedPlayed,device:device)
    }
    func withTransport(_ transport:Transport,bpm:Double?=nil,output:LiveVisualOutput?=nil,channelSignal:LiveChannelSignal?=nil,liveTempoVerified:Bool?=nil)->Self {
        .init(number:number,title:title,artist:artist,transport:transport,bpm:bpm ?? self.bpm,key:key,
              fromVisual:fromVisual,identityVerified:identityVerified,isEmptyVerified:isEmptyVerified,isStale:isStale,
              isLoadedVerified:isLoadedVerified,portableID:portableID,loadEventID:loadEventID,loadedAt:loadedAt,output:output ?? self.output,markedPlayed:markedPlayed,channelSignal:channelSignal ?? self.channelSignal,device:device,liveTempoVerified:liveTempoVerified ?? self.liveTempoVerified)
    }
    static func unknown(_ number: Int) -> Self {
        .init(number: number, title: "", artist: "", transport: .unknown, bpm: nil,identityVerified:false)
    }
}

struct LiveDeckReport: Sendable {
    let decks: [LiveDeck]
    let status: String
    let capability: Bool
    let session:String?
    let databaseSessionID:Int64?
    let lastLoadedNumber:Int?
    let databaseInvalidated:Bool
    init(decks:[LiveDeck],status:String,capability:Bool,session:String?=nil,
         databaseSessionID:Int64?=nil,lastLoadedNumber:Int?=nil,databaseInvalidated:Bool=false) {
        self.decks=decks;self.status=status;self.capability=capability;self.session=session
        self.databaseSessionID=databaseSessionID;self.lastLoadedNumber=lastLoadedNumber
        self.databaseInvalidated=databaseInvalidated
    }
    var databaseVerified:Bool { databaseSessionID != nil }
    var databaseSignature:String? {
        guard let sid=databaseSessionID else { return nil }
        return "\(sid)|"+decks.map { "\($0.number):\($0.loadEventID ?? -1):\($0.title):\($0.artist)" }.joined(separator:"|")
    }
    static func unavailable(_ reason: String,session:String?=nil) -> Self {
        .init(decks: [.unknown(1), .unknown(2)], status: reason, capability: false,session:session)
    }
    /// A unique playing transport only if the other deck is positively
    /// stopped or empty; never infer audible mixer/fader state.
    var active: LiveDeck? {
        guard decks.count==2,let playing=decks.first(where:{$0.transport == .playing && $0.identity != nil}),
              decks.contains(where:{$0.number != playing.number && !$0.isStale && ($0.transport == .stopped || $0.isEmptyVerified)})
        else { return nil }
        return playing
    }
}

enum LiveAX {
    struct RunningSerato {
        let app: NSRunningApplication
        let version: String
        var session:String { "\(app.processIdentifier):\(app.launchDate?.timeIntervalSince1970 ?? 0)" }
    }

    static func runningSerato() -> RunningSerato? {
        let possible = NSWorkspace.shared.runningApplications.compactMap { app -> RunningSerato? in
            guard !app.isTerminated, let url = app.bundleURL,
                  let bundle = Bundle(url: url), let identifier = bundle.bundleIdentifier,
                  identifier.lowercased().contains("serato"),
                  let version = bundle.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String,
                  version.compare("4.0.0", options: .numeric) != .orderedAscending else { return nil }
            let name = (app.localizedName ?? "") + " " + (bundle.object(forInfoDictionaryKey: "CFBundleName") as? String ?? "")
            guard normalize(name).replacingOccurrences(of: " ", with: "").contains("seratodjpro") else { return nil }
            return RunningSerato(app: app, version: version)
        }
        // Never choose a process arbitrarily when multiple editions run.
        return possible.count == 1 ? possible[0] : nil
    }

    /// Window numbers/owner PID/geometry are sufficient here; no screen
    /// pixels or other app contents are read and Screen Recording is not
    /// requested for metadata. Full-screen Spaces may hide a window from
    /// on-screen-only enumeration, so inspect the available window list.
    static func hasOwnedMainWindow(_ running:RunningSerato)->Bool {
        let pid=running.app.processIdentifier
        if let windows=CGWindowListCopyWindowInfo([.optionAll,.excludeDesktopElements],kCGNullWindowID) as? [[String:Any]] {
            if windows.contains(where:{ info in
                guard (info[kCGWindowOwnerPID as String] as? NSNumber)?.int32Value==pid,
                      (info[kCGWindowLayer as String] as? NSNumber)?.intValue==0,
                      let bounds=info[kCGWindowBounds as String] as? NSDictionary,
                      let w=bounds["Width"] as? NSNumber,let h=bounds["Height"] as? NSNumber
                else { return false }
                return w.doubleValue>=500 && h.doubleValue>=300
            }) { return true }
        }
        if AXIsProcessTrusted() {
            let e=AXUIElementCreateApplication(pid)
            AXUIElementSetMessagingTimeout(e,0.12)
            if let win=window(e),role(win)=="AXWindow" { return true }
        }
        return false
    }

    static func normalize(_ text: String) -> String {
        text.precomposedStringWithCompatibilityMapping.lowercased()
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }
    static func value(_ e: AXUIElement, _ key: String) -> CFTypeRef? {
        var result: CFTypeRef?
        return AXUIElementCopyAttributeValue(e, key as CFString, &result) == .success ? result : nil
    }
    static func string(_ e: AXUIElement, _ key: String) -> String? {
        value(e, key) as? String
    }
    static func bool(_ e: AXUIElement, _ key: String) -> Bool? {
        guard let v = value(e, key), CFGetTypeID(v) == CFBooleanGetTypeID() || CFGetTypeID(v) == CFNumberGetTypeID()
        else { return nil }
        if let n = v as? NSNumber, n.intValue == 0 || n.intValue == 1 { return n.boolValue }
        return nil
    }
    static func element(_ e: AXUIElement, _ key: String) -> AXUIElement? {
        guard let v = value(e, key), CFGetTypeID(v) == AXUIElementGetTypeID() else { return nil }
        return (v as! AXUIElement)
    }
    static func labels(_ e: AXUIElement) -> Set<String> {
        Set([kAXTitleAttribute, kAXDescriptionAttribute, kAXIdentifierAttribute, kAXHelpAttribute]
            .compactMap { string(e, $0) }.map(normalize).filter { !$0.isEmpty })
    }
    static func role(_ e: AXUIElement) -> String {
        string(e, kAXRoleAttribute) ?? ""
    }

    struct Node {
        let element: AXUIElement
        let labels: Set<String>
        let role: String
        let ancestors: [AXUIElement]
    }

    private static let skipDescendants: Set<String> = ["AXTable","AXOutline","AXList","AXMenuBar","AXMenu","AXScrollBar","AXBrowser"]
    private static let groupRoles: Set<String> = ["AXGroup", "AXLayoutArea", "AXSplitGroup", "AXUnknown", "AXScrollArea"]
    static func nodes(_ root: AXUIElement, max: Int = 220, seconds: Double = 0.85, skipLarge: Bool = true) -> [Node] {
        let deadline=Date().addingTimeInterval(seconds)
        var out: [Node] = []
        var pending: [(AXUIElement,[AXUIElement])] = [(root, [])]
        while !pending.isEmpty, out.count < max, Date() < deadline {
            let (e, ancestors)=pending.removeFirst()
            if ancestors.contains(where: { CFEqual($0, e) }) { continue }
            let r=role(e)
            out.append(Node(element: e, labels: labels(e), role: r, ancestors: ancestors))
            if ancestors.count >= 8 || (skipLarge && skipDescendants.contains(r)) { continue }
            // Limit the child list even if an accessibility provider exposes a
            // massive library as siblings. Never traverse tracks or read files.
            var count=0
            guard AXUIElementGetAttributeValueCount(e,kAXChildrenAttribute as CFString,&count) == .success,count>0 else { continue }
            guard count<=80 else { return [] }
            var children: CFArray?
            let err=AXUIElementCopyAttributeValues(e, kAXChildrenAttribute as CFString, 0, count, &children)
            if err == .success, let group=children as? [AXUIElement] {
                let parents=ancestors + [e]
                pending.append(contentsOf: group.map { ($0,parents) })
            }
        }
        return pending.isEmpty ? out : []
    }

    private static func window(_ app: AXUIElement) -> AXUIElement? {
        element(app,kAXFocusedWindowAttribute) ?? element(app,kAXMainWindowAttribute)
    }

    static func observe() -> LiveDeckReport {
        guard let running=runningSerato() else { return .unavailable("未检测到唯一运行中的 Serato DJ Pro 4.0.0+ / Serato not available") }
        guard AXIsProcessTrusted() else { return .unavailable("需要开启 DJ NB 辅助功能权限 / Accessibility permission required",session:running.session) }
        let application=AXUIElementCreateApplication(running.app.processIdentifier)
        AXUIElementSetMessagingTimeout(application,0.12)
        guard let win=window(application) else { return .unavailable("Serato 未公开可读窗口 / No accessible Serato window",session:running.session) }
        let tree=nodes(win)
        let deck1=readDeck(tree,1)
        let deck2=readDeck(tree,2)
        let available=deck1.transport != .unknown && deck2.transport != .unknown
        var reason="Serato \(running.version) · 实时 AX 唱盘"
        if !available { reason="Serato \(running.version) 部分唱盘状态未验证 / Some deck states unavailable" }
        else if deck1.transport == .playing && deck2.transport == .playing { reason="双唱盘均播放，无法确认主唱盘 / Both decks playing" }
        else if deck1.transport == .stopped && deck2.transport == .stopped { reason="等待唱盘播放 / Waiting for playback" }
        return LiveDeckReport(decks:[deck1,deck2],status:reason,capability:available,session:running.session)
    }

    private static func readDeck(_ tree: [Node], _ number: Int) -> LiveDeck {
        let deckLabels: Set<String> = ["deck \(number)", "deck\(number)", "deck \(number) controls", "唱盘 \(number)", "唱盘\(number)", "转盘 \(number)", "转盘\(number)","deck-\(number)","deck_\(number)"]
        var groups=tree.filter { groupRoles.contains($0.role) && !$0.labels.isDisjoint(with: deckLabels) }
        // If wrapper and its directly nested group duplicate the same label,
        // prefer neither unless there is exactly one distinct subtree.
        let allGroups=groups
        groups=groups.filter { n in !allGroups.contains(where: { other in !CFEqual(n.element,other.element) && n.ancestors.contains(where:{ CFEqual($0,other.element) }) }) }
        guard groups.count == 1 else { return .unknown(number) }
        let children=nodes(groups[0].element, max:100, seconds:0.5)
        func field(_ labels: Set<String>) -> String? {
            let candidates=children.filter { !$0.labels.isDisjoint(with:labels) }.compactMap { n -> String? in
                guard let v=string(n.element,kAXValueAttribute)?.trimmingCharacters(in:.whitespacesAndNewlines), !v.isEmpty, v.count<=500 else { return nil }
                return v
            }
            let unique=Set(candidates)
            return unique.count==1 ? unique.first : nil
        }
        let title=field(["track title","song title","track name","title","歌曲标题","曲目名称","曲目标题","歌名","歌曲名称"]) ?? ""
        let artist=field(["artist","track artist","song artist","艺术家","歌手","艺人"]) ?? ""
        let bpm=field(["bpm","current bpm","tempo","当前 bpm"]).flatMap { Double($0) }.flatMap { (30...300).contains($0) ? $0 : nil }
        var states: Set<LiveDeck.Transport> = []
        var explicitEmpty=false
        if let state=field(["playback state","transport state","play status","播放状态","唱盘状态"]) {
            switch normalize(state) {
            case "playing","play","正在播放","播放中": states.insert(.playing)
            case "empty","无曲目": states.insert(.stopped);explicitEmpty=true
            case "paused","pause","stopped","已暂停","暂停","停止","空闲": states.insert(.stopped)
            default: break
            }
        }
        for n in children where !n.labels.isDisjoint(with:["play/pause","play pause","play-pause","播放/暂停","播放／暂停","播放暂停"]) {
            guard ["AXCheckBox","AXButton","AXRadioButton","AXToggle"].contains(n.role),
                  let on=bool(n.element,kAXValueAttribute) ?? bool(n.element,kAXSelectedAttribute)
            else { continue }
            states.insert(on ? .playing : .stopped)
        }
        let state=states.count==1 ? states.first ?? .unknown : .unknown
        let headerVerified = !title.isEmpty && !artist.isEmpty && !explicitEmpty
        if explicitEmpty, title.isEmpty,artist.isEmpty,state == .stopped {
            return .init(number:number,title:"",artist:"",transport:.stopped,bpm:nil,
                         identityVerified:false,isEmptyVerified:true)
        }
        guard headerVerified else {
            // A stopped transport can corroborate the other deck, but
            // absent title data never establishes an empty deck.
            return .init(number:number,title:"",artist:"",transport:state == .stopped ? .stopped : .unknown,bpm:nil,identityVerified:false)
        }
        return .init(number:number,title:title,artist:artist,transport:state,bpm:bpm,identityVerified:true)
    }

    private static func settable(_ e: AXUIElement, _ key: String) -> Bool {
        var flag: DarwinBoolean=false
        return AXUIElementIsAttributeSettable(e,key as CFString,&flag) == .success && flag.boolValue
    }

    /// Only runs after the user clicks Copy & Search. Use AX if possible.
    /// If the verified 4.0.0 window lacks the search field, its documented
    /// Ctrl+F shortcut may focus global library search (target exact PID only).
    /// Never type or paste blindly; re-verify field, All scope and focus first.
    static let needsVisualSearch="已复制；需要画面验证全部搜索框 / Copied; search focus unverified"

    /// Visual actions authenticate the exact front Serato PID and launch,
    /// independently of Qt's incomplete focused/main AX attributes. The
    /// caller additionally verifies CG window ID, bounds and topmost target.
    static func searchWindowStillVerified(pid:pid_t,session:String)->Bool {
        guard AXIsProcessTrusted(),let running=runningSerato(),running.version=="4.0.0",
              running.app.processIdentifier==pid,running.session==session,
              NSWorkspace.shared.frontmostApplication?.processIdentifier==pid else { return false }
        return true
    }

    static func search(_ title: String, allowActivate: Bool) -> String {
        guard !title.isEmpty,title.count<=500 else { return "已复制歌名和艺人；搜索内容无法安全确认 / Copied title and artist only" }
        guard AXIsProcessTrusted() else { return "已复制歌名和艺人；辅助功能未授权 / Copied title and artist; Accessibility unavailable" }
        guard let running=runningSerato() else { return "已复制歌名和艺人；Serato 未确认 / Copied title and artist only" }
        let pid=running.app.processIdentifier
        if NSWorkspace.shared.frontmostApplication?.processIdentifier != pid {
            guard allowActivate else { return "已复制歌名和艺人；Serato 不在前台 / Copied only" }
            // The explicit Copy & Search click authorizes bringing Serato
            // forward, even when DJ NB's floating panel was the active app.
            // AppKit activation belongs on the main thread; Qt also exposes
            // a window Raise action when ordinary activation is delayed.
            DispatchQueue.main.sync {
                _=running.app.activate(options:[.activateIgnoringOtherApps])
            }
            let target=AXUIElementCreateApplication(pid)
            AXUIElementSetMessagingTimeout(target,0.20)
            if let main=window(target) {
                AXUIElementPerformAction(main,kAXRaiseAction as CFString)
            }
            AXUIElementSetAttributeValue(target,kAXFrontmostAttribute as CFString,kCFBooleanTrue)
            for _ in 0..<15 where NSWorkspace.shared.frontmostApplication?.processIdentifier != pid {
                Thread.sleep(forTimeInterval:0.1)
            }
        }
        guard NSWorkspace.shared.frontmostApplication?.processIdentifier==pid else { return "已复制；无法确认 Serato 前台 / Copied only" }
        let app=AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(app,0.12)
        if let win=window(app),let result=verifiedSearch(title,app:app,win:win,pid:pid) { return result }
        // The optional explicit-click visual route authenticates its own
        // frontmost owner and window. Qt can omit AXFocusedWindow altogether;
        // this is not a reason to issue a blind shortcut or blind paste.
        guard running.version=="4.0.0",searchWindowStillVerified(pid:pid,session:running.session) else {
            return "已复制；无法确认「全部」搜索框 / Copied only"
        }
        return needsVisualSearch
    }

    /// Nil means no verified safe field was found/changed. A text-set
    /// operation is never retried after any possibly successful write.
    private static func verifiedSearch(_ title:String,app:AXUIElement,win:AXUIElement,pid:pid_t)->String? {
        guard NSWorkspace.shared.frontmostApplication?.processIdentifier==pid else { return nil }
        let tree=nodes(win,max:260,seconds:0.9)
        let explicit: Set<String> = ["library search","search library","search all tracks","曲库搜索","搜索曲库","全部搜索","搜索歌曲","library search field"]
        let generic: Set<String> = ["search","搜索"]
        let library: Set<String> = ["library","music library","track library","曲库","音乐库","歌曲库","曲目库","library panel"]
        let fields=tree.filter { n in
            guard n.role=="AXSearchField" || n.role=="AXTextField" else { return false }
            let local = n.ancestors.contains { !labels($0).isDisjoint(with: library) }
            let isSearch = n.role=="AXSearchField" || string(n.element,kAXSubroleAttribute)=="AXSearchField"
            return !n.labels.isDisjoint(with:explicit) || (local && isSearch && !n.labels.isDisjoint(with:generic))
        }
        guard fields.count==1 else { return nil }
        let f=fields[0].element
        guard settable(f,kAXValueAttribute), settable(f,kAXFocusedAttribute) else { return nil }
        // Scope must be an explicitly identified All control, not a track
        // titled 'All'. Require a semantic toggle and a library ancestor.
        let allLabels: Set<String> = ["all","全部","all tracks","全部曲目","search all","搜索全部","all library","全部歌曲"]
        let scopes=tree.filter { n in
            ["AXRadioButton","AXCheckBox","AXButton","AXTab","AXToggle"].contains(n.role)
                && !n.labels.isDisjoint(with:allLabels)
                && n.ancestors.contains { !labels($0).isDisjoint(with:library) }
        }
        guard scopes.count==1 else { return nil }
        let scope=scopes[0].element
        func selected() -> Bool {
            (bool(scope,kAXSelectedAttribute) ?? false) || (bool(scope,kAXValueAttribute) ?? false)
        }
        if !selected() {
            // A toggle action might be confused with unrelated controls. Only
            // set the explicitly exposed selection/value and verify afterwards.
            let key = settable(scope,kAXSelectedAttribute) ? kAXSelectedAttribute : kAXValueAttribute
            guard settable(scope,key),
                  AXUIElementSetAttributeValue(scope,key as CFString,kCFBooleanTrue) == .success,
                  selected() else { return nil }
        }
        let focused=AXUIElementSetAttributeValue(f,kAXFocusedAttribute as CFString,kCFBooleanTrue)
        guard focused == .success, let actual=element(app,kAXFocusedUIElementAttribute), CFEqual(actual,f),
              selected(), NSWorkspace.shared.frontmostApplication?.processIdentifier == pid
        else { return nil }
        guard AXUIElementSetAttributeValue(f,kAXValueAttribute as CFString,title as CFString) == .success,
              string(f,kAXValueAttribute) == title
        else { return "已复制；搜索结果未验证，请检查 / Search not confirmed" }
        return "已复制并搜索完整歌名和艺人 / Copied and searched full title and artist"
    }
}
