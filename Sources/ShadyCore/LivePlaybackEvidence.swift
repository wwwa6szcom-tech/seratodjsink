import Foundation

/// Pure state machine for a *visual* transport sample. All samples must come
/// from the same verified layout, identity and transport button. Advancing time
/// alone is insufficient (scratching/seeking may change it).
public struct LiveVisualSample: Equatable, Sendable {
    public enum Button: String, Hashable, Sendable { case active, inactive, unknown }
    public let identity: String
    public let empty: Bool
    public let seconds: Double?
    public let wallTime: Double
    public let button: Button
    /// True only after the actual right-pointing play control, not just a hue, is positively localized.
    public let controlVerified: Bool
    public init(identity: String, empty: Bool, seconds: Double?, wallTime: Double, button: Button, controlVerified: Bool = false) {
        self.identity=identity; self.empty=empty; self.seconds=seconds; self.wallTime=wallTime; self.button=button; self.controlVerified=controlVerified
    }
}

public enum LiveVisualTransport: Equatable, Sendable { case playing, stopped, unknown }

public enum LivePlaybackEvidence {
    /// Three consistent frames of positively identified transport state.
    /// A visible, verified play glyph/control is direct transport evidence;
    /// a missing platter clock is not contradictory evidence. Visible clocks
    /// must agree with transport, never override it or invent a main deck.
    public static func transport(_ samples:[LiveVisualSample]) -> LiveVisualTransport {
        guard samples.count>=3 else { return .unknown }
        let s=Array(samples.suffix(3))
        guard Set(s.map(\.identity)).count==1,
              Set(s.map(\.button)).count==1,
              s.allSatisfy({ $0.wallTime.isFinite }),
              s[0].wallTime<s[1].wallTime,s[1].wallTime<s[2].wallTime else { return .unknown }
        let intervals=[s[1].wallTime-s[0].wallTime,s[2].wallTime-s[1].wallTime]
        guard intervals.allSatisfy({ (0.7...5.5).contains($0) }) else { return .unknown }
        if s.allSatisfy({ $0.empty && $0.button == .inactive }) { return .stopped }
        guard s.allSatisfy({ !$0.empty && !$0.identity.isEmpty }),
              s[0].button != .unknown else { return .unknown }
        let clocks=s.compactMap { sample -> (wall:Double, time:Double)? in
            guard let time=sample.seconds,time.isFinite else { return nil }
            return (sample.wallTime,time)
        }
        if clocks.count<2 {
            guard s.allSatisfy(\.controlVerified) else { return .unknown }
            return s[0].button == .active ? .playing : .stopped
        }
        let pairs=zip(clocks,clocks.dropFirst()).map { (a,b) in
            (delta:b.time-a.time,interval:b.wall-a.wall)
        }
        if s[0].button == .inactive {
            return pairs.allSatisfy { abs($0.delta)<0.2 } ? .stopped : .unknown
        }
        if pairs.count<2 && !s.allSatisfy(\.controlVerified) { return .unknown }
        guard let first=pairs.first,first.delta != 0,
              pairs.allSatisfy({ $0.delta*first.delta>0 }) else { return .unknown }
        return pairs.allSatisfy { (0.5...1.6).contains(abs($0.delta)/$0.interval) } ? .playing : .unknown
    }
}

/// Calibrated against 4.0.0 two-deck layout geometry. A toolbar label
/// is corroborated by two symmetric SYNC anchors; when unreadable only a
/// uniquely close calibrated pair can identify a mode. No actuation.
public enum LiveVisualLayout: String, CaseIterable, Hashable, Sendable {
    case vertical, horizontal, extended
    public var syncCenters: (left:Double,right:Double) {
        switch self {
        case .vertical:return (0.297,0.661)
        case .horizontal:return (0.243,0.716)
        case .extended:return (0.278,0.667)
        }
    }
    public var playOffset: Double { self == .extended ? 0.073 : 0.063 }
    public var rightTitleOffset: Double { self == .extended ? -0.032 : -0.059 }
    public func platterCenter(syncX: Double, number:Int) -> Double {
        if self != .extended { return syncX+0.020 }
        return syncX+(number==1 ? 0.142 : -0.087)
    }
    public var timerBands: (elapsed:ClosedRange<Double>,remaining:ClosedRange<Double>) {
        self == .extended ? (0.15...0.40,0.41...0.72) : (1.12...1.44,1.45...1.76)
    }
    public var chinese: String {
        switch self { case .vertical:return "垂直";case .horizontal:return "水平";case .extended:return "扩展" }
    }
    public static func identify(left:Double,right:Double,mode:Self?) -> Self? {
        guard (0.20...0.34).contains(left),(0.60...0.77).contains(right) else { return nil }
        let ranks=allCases.map { m in
            (m,abs(left-m.syncCenters.left)+abs(right-m.syncCenters.right))
        }.sorted { $0.1<$1.1 }
        if let mode {
            let c=mode.syncCenters
            guard abs(left-c.left)<=0.040,abs(right-c.right)<=0.040 else { return nil }
            // When geometry strongly supports another calibrated mode, do
            // not let a misread toolbar label choose the wrong controls.
            if ranks[0].0 != mode,ranks[0].1<=0.025,ranks[1].1-ranks[0].1>=0.010 { return nil }
            return mode
        }
        guard ranks[0].1<=0.025,ranks[1].1-ranks[0].1>=0.010 else { return nil }
        return ranks[0].0
    }
}

/// Colour comparisons are relative to the deck's own numbered accent tab,
/// never a fixed stock-blue hue. Uniformity rejects textured wallpaper.
public struct LiveVisualRGB: Equatable, Sendable {
    public let r: Int
    public let g: Int
    public let b: Int
    public init(_ r: Int, _ g: Int, _ b: Int) {
        self.r = r; self.g = g; self.b = b
    }
    fileprivate var high: Int { max(r, max(g, b)) }
    fileprivate var low: Int { min(r, min(g, b)) }
    fileprivate var chromatic: Bool { high >= 75 && high - low >= 35 }
    fileprivate var dark: Bool { high < 90 && high - low < 27 }
    fileprivate func matches(_ other: Self) -> Bool {
        guard high > 0, other.high > 0, chromatic, other.chromatic else { return false }
        let u = Double(high), v = Double(other.high)
        let distances = [abs(Double(r)/u-Double(other.r)/v),
                         abs(Double(g)/u-Double(other.g)/v),
                         abs(Double(b)/u-Double(other.b)/v)]
        return distances.max()! <= 0.17
            && abs(Double(high-other.high)) <= 95
    }
}

extension LivePlaybackEvidence {
    public static func buttonColor(interior: [LiveVisualRGB], accent: [LiveVisualRGB]) -> LiveVisualSample.Button {
        guard interior.count >= 20, accent.count >= 20 else { return .unknown }
        if Double(interior.filter(\.dark).count)/Double(interior.count) > 0.80 { return .inactive }
        // The accent tab includes a white deck number; sample the edges and
        // require a majority of the tab to be one chromatic paint colour.
        let colors = accent.filter(\.chromatic)
        guard let representative = colors.first(where: { candidate in
            Double(accent.filter { $0.matches(candidate) }.count)/Double(accent.count) >= 0.68
        }) else { return .unknown }
        let matching = interior.filter { $0.matches(representative) }.count
        return Double(matching)/Double(interior.count) >= 0.72 ? .active : .unknown
    }

    /// The white/grey, right-pointing triangle distinguishes Play from
    /// adjacent cue pads, previous-track controls, and colored backgrounds.
    /// Operates on an isolated, centered icon crop; only a compact triangular
    /// foreground shape with its broad vertical edge on the left qualifies.
    public static func playGlyph(_ pixels:[LiveVisualRGB],width:Int,height:Int) -> Bool {
        guard width>=12,height>=12,pixels.count==width*height else { return false }
        var points:[(x:Int,y:Int)]=[]
        for y in 0..<height { for x in 0..<width {
            let p=pixels[y*width+x]
            if p.high>=108,p.high-p.low<45 { points.append((x,y)) }
        }}
        guard let minX=points.map{$0.x}.min(),let maxX=points.map{$0.x}.max(),
              let minY=points.map{$0.y}.min(),let maxY=points.map{$0.y}.max() else { return false }
        let w=maxX-minX+1,h=maxY-minY+1
        guard w>=4,h>=5,(0.20...0.82).contains(Double(w)/Double(width)),
              (0.20...0.85).contains(Double(h)/Double(height)),
              (0.55...1.5).contains(Double(w)/Double(h)),
              (0.32...0.69).contains(Double(minX+maxX)/2/Double(width)),
              (0.32...0.69).contains(Double(minY+maxY)/2/Double(height)),
              (0.30...0.78).contains(Double(points.count)/Double(w*h)) else { return false }
        let left=points.filter { $0.x-minX < max(1,w/3) }.count
        let right=points.filter { maxX-$0.x < max(1,w/3) }.count
        return left>=2 && Double(left)>Double(right)*1.4
    }

    /// The preceding-track glyph immediately left of Play is a vertical bar
    /// plus left-facing triangle. Checking both controls localizes the
    /// transport row without relying on OCR of a logo or tiny SYNC text.
    public static func previousGlyph(_ pixels:[LiveVisualRGB],width:Int,height:Int) -> Bool {
        guard width>=12,height>=12,pixels.count==width*height else { return false }
        var points:[(x:Int,y:Int)]=[]
        for y in 0..<height { for x in 0..<width {
            let p=pixels[y*width+x]
            if p.high>=108,p.high-p.low<45 { points.append((x,y)) }
        }}
        guard let minX=points.map({$0.x}).min(),let maxX=points.map({$0.x}).max(),
              let minY=points.map({$0.y}).min(),let maxY=points.map({$0.y}).max() else { return false }
        let w=maxX-minX+1,h=maxY-minY+1
        guard w>=7,h>=5,(0.25...0.88).contains(Double(w)/Double(width)),
              (0.20...0.88).contains(Double(h)/Double(height)),
              (0.55...1.8).contains(Double(w)/Double(h)),
              (0.30...0.72).contains(Double(minX+maxX)/2/Double(width)),
              (0.30...0.72).contains(Double(minY+maxY)/2/Double(height)),
              (0.25...0.78).contains(Double(points.count)/Double(w*h)) else { return false }
        let counts=(minX...maxX).map { x in points.filter{$0.x==x}.count }
        let quarter=max(1,w/4)
        guard let left=counts.prefix(quarter).max(),let right=counts.suffix(quarter).max(),
              let middle=counts.dropFirst(quarter).dropLast(quarter).min()
        else { return false }
        return Double(left)>=Double(h)*0.70 && Double(right)>=Double(h)*0.58
            && Double(middle)<=Double(h)*0.52
    }

    /// Serato's top title line includes a fixed duration; use the top of the
    /// two stacked *platter* timers instead. The lower timer is remaining time.
    public static func elapsedPlatterTime(_ timers: [(value: Double, x: Double, y: Double)],
                                          centerX: Double, syncY: Double, headerHeight: Double = 0.105,
                                          totalDuration: Double? = nil,
                                          layout:LiveVisualLayout = .extended) -> Double? {
        guard (0.07...0.18).contains(headerHeight) else { return nil }
        let candidates = timers.filter { abs($0.x-centerX) <= 0.042 && $0.value.isFinite }
        // Geometry relative to the toolbar/SYNC gap: the pointer can obscure
        // either line, but they occupy distinct vertical bands.
        let bands=layout.timerBands
        let elapsed = candidates.filter { bands.elapsed.contains((syncY-$0.y)/headerHeight) }
        let remaining = candidates.filter { bands.remaining.contains((syncY-$0.y)/headerHeight) }
        guard elapsed.count <= 1, remaining.count <= 1 else { return nil }
        if let value=elapsed.first?.value {
            guard value>=0, totalDuration.map({ value <= $0+2 }) ?? true else { return nil }
            if let totalDuration, let rest=remaining.first?.value,
               abs(value+abs(rest)-totalDuration)>3 { return nil }
            return value
        }
        if let totalDuration, let rest=remaining.first?.value,
           totalDuration.isFinite, totalDuration>0, abs(rest)<=totalDuration+0.5 {
            return max(0,totalDuration-abs(rest))
        }
        return nil
    }
}

/// Select a recommendation *reference*, not mixer audibility. It remembers
/// only positively observed headers within one running Serato session.
/// Missing observations are never treated as ejections or load events.
public struct LiveReferenceTracker: Sendable {
    public enum Reason: String, Equatable, Sendable {
        case playing, lastLoaded, soleLoaded, verifiedLoaded, manual
    }
    public struct Observation: Equatable, Sendable {
        public let number:Int
        public let identity:String?
        public let emptyVerified:Bool
        public let transport:LiveVisualTransport
        public init(number:Int,identity:String?,emptyVerified:Bool,transport:LiveVisualTransport) {
            self.number=number;self.identity=identity;self.emptyVerified=emptyVerified;self.transport=transport
        }
    }
    public struct Choice: Equatable, Sendable {
        public let number:Int
        public let identity:String
        public let reason:Reason
    }
    private enum Known: Equatable, Sendable { case empty;case loaded(String) }
    private var known:[Int:Known]=[:]
    private var lastLoaded:Choice?
    public init() {}
    public mutating func reset() { known=[:];lastLoaded=nil }

    public mutating func choose(_ observations:[Observation],manual:Int?=nil,currentSessionVerified:Bool=false,recordedLastLoaded:Int?=nil) -> Choice? {
        let valid=observations.filter { $0.number==1 || $0.number==2 }
        guard Set(valid.map(\.number)).count==valid.count else { return nil }
        var changes:[Choice]=[]
        for obs in valid {
            if obs.emptyVerified,obs.identity==nil {
                known[obs.number] = .empty
                if lastLoaded?.number==obs.number { lastLoaded=nil }
            } else if let id=obs.identity,!id.isEmpty,!obs.emptyVerified {
                let value=Known.loaded(id)
                if let old=known[obs.number],old != value {
                    if case let .loaded(previous)=old,Self.sameDisplay(previous,id) {
                        // Changing layout can reveal or clip the same text.
                        // Never invent a load event from such a display change.
                        if lastLoaded?.number==obs.number,lastLoaded?.identity==previous {
                            lastLoaded = .init(number:obs.number,identity:id,reason:.lastLoaded)
                        }
                    } else {
                        changes.append(.init(number:obs.number,identity:id,reason:.lastLoaded))
                    }
                }
                known[obs.number]=value
                if lastLoaded?.number==obs.number,lastLoaded?.identity != id { lastLoaded=nil }
            }
        }
        // Two simultaneous observations cannot establish relative load order.
        if changes.count==1 { lastLoaded=changes[0] }
        else if changes.count>1 { lastLoaded=nil }

        let loaded=valid.filter { $0.identity?.isEmpty==false && !$0.emptyVerified }
        if let manual {
            guard let o=loaded.first(where:{$0.number==manual}),let id=o.identity else { return nil }
            return .init(number:o.number,identity:id,reason:.manual)
        }
        let players=loaded.filter { $0.transport == .playing }
        if players.count==1,let o=players.first,let id=o.identity,
           valid.contains(where:{$0.number != o.number && ($0.transport == .stopped || $0.emptyVerified)}) {
            return .init(number:o.number,identity:id,reason:.playing)
        }
        // An open current-session database snapshot can establish load
        // sequence even when both decks were loaded before the observer
        // started. This does not establish playback or mixer audibility.
        if currentSessionVerified {
            if let n=recordedLastLoaded,let o=loaded.first(where:{$0.number==n}),let id=o.identity {
                return .init(number:n,identity:id,reason:.lastLoaded)
            }
        } else if let last=lastLoaded,loaded.contains(where:{$0.number==last.number && $0.identity==last.identity}) { return last }
        // One loaded header and a positively observed empty opposite deck are
        // enough for a pre-play reference, but not evidence of last load order.
        if loaded.count==1,let only=loaded.first,let id=only.identity {
            let otherEmpty=valid.contains(where:{$0.number != only.number && $0.emptyVerified})
            return .init(number:only.number,identity:id,reason:otherEmpty ? .soleLoaded : .verifiedLoaded)
        }
        return nil
    }

    /// Solely suppress false load events when layouts show the same visible
    /// prefix with an explicit ellipsis. The library worker still must
    /// independently verify unique track identity before generating matches.
    private static func sameDisplay(_ left:String,_ right:String)->Bool {
        if left==right { return true }
        let a=left.components(separatedBy:"|"),b=right.components(separatedBy:"|")
        guard a.count==2,b.count==2 else { return false }
        func normalize(_ value:String)->String {
            value.precomposedStringWithCompatibilityMapping.lowercased().trimmingCharacters(in:.whitespacesAndNewlines)
        }
        func visible(_ value:String)->(String,Bool) {
            let text=normalize(value)
            if text.hasSuffix("...") { return (String(text.dropLast(3)).trimmingCharacters(in:.whitespaces),true) }
            if text.hasSuffix("…") { return (String(text.dropLast()).trimmingCharacters(in:.whitespaces),true) }
            return (text,false)
        }
        func equivalent(_ x:String,_ y:String)->Bool {
            let (p,px)=visible(x),(q,qx)=visible(y)
            if p==q { return true }
            if px,p.filter({$0.isLetter || $0.isNumber}).count>=8,q.hasPrefix(p) { return true }
            if qx,q.filter({$0.isLetter || $0.isNumber}).count>=8,p.hasPrefix(q) { return true }
            return false
        }
        return (normalize(a[0])==normalize(b[0]) && equivalent(a[1],b[1])) ||
               (normalize(a[1])==normalize(b[1]) && equivalent(a[0],b[0]))
    }
}
