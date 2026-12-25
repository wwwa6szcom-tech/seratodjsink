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
/// Observed per-deck meter signal, not a claim about the external master output.
public enum LiveChannelSignal: Equatable, Sendable { case present, quiet, unknown }
/// Software mixer output evidence only. Positive output requires a verified
/// signal and verified open output route, not a playing button or a meter
/// whose pre/post-fader semantics are unknown. External hardware remains unknown.
public enum LiveVisualOutput: Equatable, Sendable { case audible, silent, unknown }

/// Mixer evidence is independent of play transport. A closed, positively
/// identified software route can establish silence even if a deck is running.
/// A visible track meter alone is not post-fader output.
public struct LiveMixerSample: Equatable, Sendable {
    public enum Route: Equatable, Sendable { case open, closed, unknown }
    public let identity:String
    public let wallTime:Double
    public let route:Route
    public let softwareMixerVerified:Bool
    public let signalPresent:Bool
    public init(identity:String,wallTime:Double,route:Route,softwareMixerVerified:Bool,signalPresent:Bool) {
        self.identity=identity;self.wallTime=wallTime;self.route=route
        self.softwareMixerVerified=softwareMixerVerified;self.signalPresent=signalPresent
    }
}

/// Pure validation for a *future* live-calibrated software mixer observer.
/// Static screenshots and estimated knob positions cannot set the required
/// calibration or mode flags. No screen action, playback or hardware inference.
public enum LiveMixerGeometry {
    public enum Axis: Sendable { case horizontal, vertical }
    public enum Position: Equatable, Sendable { case minimum, maximum, interior, unknown }

    /// Validate a distinct slider rail, tick sequence and knob against known
    /// end positions. Axis coordinates are in image pixels, and the direction
    /// (which endpoint is minimum) must already have been verified by a real
    /// mode-specific calibration. Neither a decorative meter nor an estimate
    /// of a near-zero slider is proof of a fully closed route.
    public static func position(rail:CGRect,knob:CGRect,axis:Axis,minimum:Double,maximum:Double,
                                verifiedCalibration:Bool,independentTickCount:Int)->Position {
        guard verifiedCalibration,independentTickCount>=4,
              !rail.isNull,!rail.isInfinite,!knob.isNull,!knob.isInfinite,
              rail.width>0,rail.height>0,knob.width>0,knob.height>0,
              minimum.isFinite,maximum.isFinite else { return .unknown }
        let along:Double,across:Double,railAlong:Double,railAcross:Double
        let railStart:Double,railEnd:Double,knobAcross:Double,knobCenterAcross:Double
        switch axis {
        case .horizontal:
            along=Double(knob.midX);across=Double(rail.midY)
            railAlong=Double(rail.width);railAcross=Double(rail.height)
            railStart=Double(rail.minX);railEnd=Double(rail.maxX)
            knobAcross=Double(knob.height);knobCenterAcross=Double(knob.midY)
        case .vertical:
            along=Double(knob.midY);across=Double(rail.midX)
            railAlong=Double(rail.height);railAcross=Double(rail.width)
            railStart=Double(rail.minY);railEnd=Double(rail.maxY)
            knobAcross=Double(knob.width);knobCenterAcross=Double(knob.midX)
        }
        guard railAlong>=80,railAlong>=railAcross*6,
              knobAcross>=railAcross,knobAcross<=railAlong*0.35,
              abs(knobCenterAcross-across)<=max(1,railAcross*0.5),
              abs(maximum-minimum)>=railAlong*0.75,
              min(minimum,maximum)>=railStart-1,max(minimum,maximum)<=railEnd+1,
              along>=min(minimum,maximum)-0.5,along<=max(minimum,maximum)+0.5
        else { return .unknown }
        if abs(along-minimum)<=0.5 { return .minimum }
        if abs(along-maximum)<=0.5 { return .maximum }
        // Near endpoints, localization uncertainty means neither full closure
        // nor an open path can be asserted.
        guard abs(along-minimum)>2,abs(along-maximum)>2 else { return .unknown }
        return .interior
    }

    /// Software mode and fader assignment must be verified independently
    /// from pixels. The crossfader's output state is an independently
    /// calibrated route (including reverse/curve/THRU); mere position cannot
    /// establish it. Channel endpoint closure dominates, otherwise both
    /// routes must be positively known to permit signal.
    public static func route(softwareMixerVerified:Bool,bothChannelsVerified:Bool,
                             channel:Position,crossfader:LiveMixerSample.Route)->LiveMixerSample.Route {
        guard softwareMixerVerified,bothChannelsVerified else { return .unknown }
        if channel == .minimum || crossfader == .closed { return .closed }
        if (channel == .maximum || channel == .interior) && crossfader == .open { return .open }
        return .unknown
    }
}

/// Position clocks are independent of the appearance or paint of the
/// platter and Play button. In DVS REL/ABS the physical deck can advance
/// while the software Play glyph stays dark. Two actual stacked clocks
/// locate a track; only consistent complementary motion confirms playback.
public enum LiveTrackClockEvidence {
    public struct Token:Equatable,Sendable {
        public let seconds:Double
        public let rect:CGRect // normalized Vision coordinates (bottom origin)
        public init(seconds:Double,rect:CGRect) { self.seconds=seconds;self.rect=rect }
    }
    public struct Pair:Equatable,Sendable {
        public let elapsed:Double
        public let remaining:Double
        public let bounds:CGRect
        public var x:Double { Double(bounds.midX) }
        public var y:Double { Double(bounds.midY) }
    }
    public struct Sample:Equatable,Sendable {
        public let identity:String
        public let pair:Pair
        public let wallTime:Double
        public init(identity:String,pair:Pair,wallTime:Double) {
            self.identity=identity;self.pair=pair;self.wallTime=wallTime
        }
    }
    /// Reject letterboxing/distortion. Size is in screen points versus
    /// actual image pixels, not a guessed constant Retina multiplier.
    public static func captureGeometry(points:CGSize,pixels:CGSize)->Bool {
        guard points.width>=500,points.height>=300,pixels.width>=500,pixels.height>=300 else { return false }
        let sx=Double(pixels.width/points.width),sy=Double(pixels.height/points.height)
        return sx.isFinite && sy.isFinite && (0.5...3).contains(sx) &&
            (0.5...3).contains(sy) && abs(sx-sy)<=max(sx,sy)*0.025
    }
    public static func locate(_ tokens:[Token],deck:Int,previous:CGRect?=nil)->Pair? {
        guard deck==1 || deck==2 else { return nil }
        let x:ClosedRange<Double>=deck==1 ? 0.20...0.48 : 0.52...0.80
        let valid=tokens.filter { t in
            t.seconds.isFinite && abs(t.seconds)<7200 && x.contains(Double(t.rect.midX)) &&
            (0.61...0.88).contains(Double(t.rect.midY)) &&
            (0.005...0.038).contains(Double(t.rect.height)) &&
            (0.015...0.13).contains(Double(t.rect.width))
        }
        var candidates:[Pair]=[]
        for elapsed in valid where elapsed.seconds>=0 {
            for remaining in valid where remaining.rect.midY<elapsed.rect.midY {
                let dy=Double(elapsed.rect.midY-remaining.rect.midY)
                guard (0.010...0.049).contains(dy),
                      abs(elapsed.rect.midX-remaining.rect.midX)<=0.017,
                      abs(elapsed.rect.height-remaining.rect.height)<=0.013,
                      elapsed.seconds+abs(remaining.seconds)>6 else { continue }
                let bounds=elapsed.rect.union(remaining.rect)
                if let previous {
                    guard abs(bounds.midX-previous.midX)<=0.020,
                          abs(bounds.midY-previous.midY)<=0.022 else { continue }
                }
                let pair=Pair(elapsed:elapsed.seconds,remaining:abs(remaining.seconds),bounds:bounds)
                if !candidates.contains(pair) { candidates.append(pair) }
            }
        }
        return candidates.count==1 ? candidates[0] : nil
    }
    /// One line can be hidden by the platter pointer. Recover elapsed or
    /// remaining only from a previously localized pair of the SAME track
    /// and a uniquely positioned timestamp. Do not establish a new clock
    /// geometry using one line. Prior total is track duration, not wall time.
    public static func recoverPartial(_ tokens:[Token],prior:Pair)->Pair? {
        let duration=prior.elapsed+prior.remaining
        guard duration.isFinite,duration>6,prior.bounds.height>0 else { return nil }
        let valid=tokens.filter { t in
            t.seconds.isFinite && abs(t.seconds)<=duration+1 &&
            abs(t.rect.midX-prior.bounds.midX)<=0.016 &&
            (0.005...0.038).contains(Double(t.rect.height)) &&
            (0.015...0.13).contains(Double(t.rect.width)) &&
            prior.bounds.insetBy(dx:-0.016,dy:-0.008).contains(CGPoint(x:t.rect.midX,y:t.rect.midY))
        }
        guard valid.count==1,let v=valid.first else { return nil }
        let dy=Double(v.rect.midY-prior.bounds.midY)
        // Reject a combined/centered OCR observation instead of guessing
        // which timer it represents.
        guard abs(dy)>=0.005 else { return nil }
        if dy>0 {
            guard v.seconds>=0 else { return nil }
            return Pair(elapsed:v.seconds,remaining:max(0,duration-v.seconds),bounds:prior.bounds)
        }
        return Pair(elapsed:max(0,duration-abs(v.seconds)),remaining:abs(v.seconds),bounds:prior.bounds)
    }

    /// Distinct per-platter display tempo, independent of the header BPM.
    /// Permit a uniquely recognized decimal number in the verified
    /// upper platter region; percentages and pitch range are not BPM.
    public static func liveTempo(_ strings:[String])->Double? {
        let values=strings.compactMap { raw -> Double? in
            let text=raw.trimmingCharacters(in:.whitespacesAndNewlines)
            guard text.range(of:"^[0-9]{2,3}[.,][0-9]$",options:.regularExpression) != nil,
                  let value=Double(text.replacingOccurrences(of:",",with:".")),
                  (30...300).contains(value) else { return nil }
            return value
        }
        return values.count==1 ? values[0] : nil
    }
    /// Serato can show elapsed over track end and a literal "--:--.-"
    /// remaining placeholder. It corroborates clock geometry only, never
    /// a stopped/quiet state. NaN is reserved for a positively OCR-read
    /// placeholder rather than an arbitrary missing timestamp.
    public static func placeholderBounds(_ tokens:[Token],deck:Int)->CGRect? {
        guard deck==1 || deck==2 else { return nil }
        let x:ClosedRange<Double>=deck==1 ? 0.20...0.48 : 0.52...0.80
        let valid=tokens.filter {
            x.contains(Double($0.rect.midX)) && (0.61...0.88).contains(Double($0.rect.midY)) &&
            (0.005...0.038).contains(Double($0.rect.height)) && (0.015...0.13).contains(Double($0.rect.width))
        }
        var candidates:[CGRect]=[]
        for e in valid where e.seconds.isFinite && e.seconds>=0 && e.seconds<7200 {
            for p in valid where p.seconds.isNaN {
                let dy=Double(e.rect.midY-p.rect.midY)
                guard (0.010...0.049).contains(dy),abs(e.rect.midX-p.rect.midX)<=0.017,
                      abs(e.rect.height-p.rect.height)<=0.013 else { continue }
                let bounds=e.rect.union(p.rect)
                if !candidates.contains(bounds) { candidates.append(bounds) }
            }
        }
        return candidates.count==1 ? candidates[0] : nil
    }
    public static func compatible(_ left:CGRect,_ right:CGRect)->Bool {
        abs(Double(left.midX+right.midX)-1)<=0.075 && abs(left.midY-right.midY)<=0.035
    }
    public static func mode(left:CGRect,right:CGRect)->LiveVisualLayout? {
        guard compatible(left,right) else { return nil }
        let ranked=LiveVisualLayout.allCases.map { m in
            let l=m.platterCenter(syncX:m.syncCenters.left,number:1)
            let r=m.platterCenter(syncX:m.syncCenters.right,number:2)
            return (m,abs(Double(left.midX)-l)+abs(Double(right.midX)-r))
        }.sorted{$0.1<$1.1}
        guard ranked[0].1<0.085,ranked[1].1-ranked[0].1>0.025 else { return nil }
        return ranked[0].0
    }
    public static func compatible(_ left:Pair,_ right:Pair)->Bool {
        compatible(left.bounds,right.bounds)
    }
    public static func mode(left:Pair,right:Pair)->LiveVisualLayout? {
        mode(left:left.bounds,right:right.bounds)
    }
    public static func transport(_ samples:[Sample],signal:LiveChannelSignal,
                                 otherFrameMoving:Bool=false,oppositeEmptyVerified:Bool=false)->LiveVisualTransport {
        // With only one positively loaded deck, two complementary moving
        // platter clocks are sufficient to select that deck; a loaded title
        // alone is never enough. Still require three samples to declare stop.
        let count=(signal == .present || oppositeEmptyVerified) ? 2 : 3
        guard samples.count>=count else { return .unknown }
        let recent=Array(samples.suffix(count))
        guard let first=recent.first,!first.identity.isEmpty,
              recent.allSatisfy({$0.identity==first.identity && $0.wallTime.isFinite &&
                    abs($0.pair.x-first.pair.x)<=0.022 && abs($0.pair.y-first.pair.y)<=0.024}) else { return .unknown }
        let steps=zip(recent,recent.dropFirst()).map { a,b in
            (b.wallTime-a.wallTime,b.pair.elapsed-a.pair.elapsed,a.pair.remaining-b.pair.remaining)
        }
        guard steps.allSatisfy({(0.45...5.5).contains($0.0)}) else { return .unknown }
        let moving=steps.allSatisfy { dt,elapsed,remaining in
            (0.48...1.68).contains(elapsed/dt) &&
            (0.48...1.68).contains(remaining/dt) &&
            abs(elapsed-remaining)<=0.45
        }
        if moving { return .playing }
        // Static capture alone is not a stopped deck: require three
        // coherent frames, plus a quiet positively identified meter or
        // an independently advancing opposite deck in those fresh frames.
        if samples.count>=3,signal != .present,(signal == .quiet || otherFrameMoving) {
            let stationary=Array(samples.suffix(3))
            guard stationary.allSatisfy({$0.identity==first.identity && $0.wallTime.isFinite &&
                abs($0.pair.x-first.pair.x)<=0.022 && abs($0.pair.y-first.pair.y)<=0.024}) else { return .unknown }
            let staticSteps=zip(stationary,stationary.dropFirst()).map { a,b in
                (b.wallTime-a.wallTime,b.pair.elapsed-a.pair.elapsed,a.pair.remaining-b.pair.remaining)
            }
            if staticSteps.allSatisfy({(0.45...5.5).contains($0.0) && abs($0.1)<=0.16 && abs($0.2)<=0.16}) { return .stopped }
        }
        return .unknown
    }
}

public enum LivePlaybackEvidence {
    public static func output(_ samples:[LiveMixerSample])->LiveVisualOutput {
        guard samples.count>=3 else { return .unknown }
        let frames=Array(samples.suffix(3))
        guard !frames[0].identity.isEmpty,Set(frames.map(\.identity)).count==1,
              frames.allSatisfy({$0.softwareMixerVerified && $0.wallTime.isFinite}),
              (0.7...5.5).contains(frames[1].wallTime-frames[0].wallTime),
              (0.7...5.5).contains(frames[2].wallTime-frames[1].wallTime) else { return .unknown }
        if frames.allSatisfy({$0.route == .closed}) { return .silent }
        if frames.allSatisfy({$0.route == .open && $0.signalPresent}) { return .audible }
        return .unknown
    }

    /// A shorter two-frame positive transport proof requires independent
    /// elapsed-clock motion, not a load marker, hue, or a single screenshot.
    public static func fastPlaying(_ samples:[LiveVisualSample])->Bool {
        guard samples.count>=2 else { return false }
        let a=samples[samples.count-2],b=samples[samples.count-1]
        guard a.identity==b.identity,!a.identity.isEmpty,!a.empty,!b.empty,
              a.controlVerified,b.controlVerified,a.button == .active,b.button == .active,
              let x=a.seconds,let y=b.seconds,x.isFinite,y.isFinite,
              a.wallTime.isFinite,b.wallTime.isFinite else { return false }
        let dt=b.wallTime-a.wallTime,delta=y-x
        return (0.7...3.5).contains(dt) && (0.65...1.45).contains(delta/dt)
    }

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
    /// Two real parallel segmented meter columns, with a narrow dark gap
    /// and regular horizontal breaks. A cue pad or a waveform alone does not
    /// satisfy this shape. Signal requires multiple colored meter segments.
    /// Probe subpixel-normalized offsets around the independently known
    /// meter position. A narrow stereo gap can land between the old 0.25%
    /// steps; on a measured 2880px extended layout the right meter was
    /// 3.6px off-center. Validate each crop using the same segmented shape.
    public static let meterProbeOffsets:[Double] = [0,-0.00125,0.00125,-0.0025,0.0025,-0.00375,0.00375]

    public static func meterConsensus(_ values:[LiveChannelSignal])->LiveChannelSignal {
        let present=values.contains(.present),quiet=values.contains(.quiet)
        return present == quiet ? .unknown : present ? .present : .quiet
    }

    public static func channelMeter(_ pixels:[LiveVisualRGB],width:Int,height:Int)->LiveChannelSignal {
        guard width>=20,height>=45,pixels.count==width*height else { return .unknown }
        func level(_ p:LiveVisualRGB)->Int { (p.r+p.g+p.b)/3 }
        func band(_ y:Int,_ range:Range<Int>)->Int {
            let values=range.map{level(pixels[y*width+$0])}.sorted()
            return values[values.count/2]
        }
        let left=width/7..<(width*3/7),mid=width*3/7..<(width*4/7),right=width*4/7..<(width*6/7)
        guard !left.isEmpty,!mid.isEmpty,!right.isEmpty else { return .unknown }
        var runs=0,breaks=0,signalRows=0,shapeRows=0,wasBar=false
        for y in 0..<height {
            let l=band(y,left),m=band(y,mid),r=band(y,right)
            let isBar=min(l,r)>=m+3
            if isBar {
                shapeRows+=1
                if !wasBar { runs+=1 }
                func brightSignal(_ range:Range<Int>)->Bool {
                    let count=range.filter { x in
                        let p=pixels[y*width+x]
                        return p.high>=93 && p.high-p.low>=45
                    }.count
                    return count*2>=range.count
                }
                if brightSignal(left) || brightSignal(right) { signalRows+=1 }
            } else if wasBar { breaks+=1 }
            wasBar=isBar
        }
        guard runs>=6,breaks>=5,shapeRows>=height/5,shapeRows<=height*9/10 else { return .unknown }
        if signalRows>=3 { return .present }
        if signalRows==0 { return .quiet }
        return .unknown
    }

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

    /// For a positively localized Play + Previous pair only. On stock
    /// Serato 4.0.0 an active button is a uniform saturated blue rectangle
    /// and the Previous button remains dark. The small numbered accent tab
    /// is often partially occluded by its digit or a resize; do not require
    /// an exact tab sample when this independently corroborated stock
    /// signature is present. Non-stock colors still require the relative
    /// accent evidence above; never use hue or VU alone as transport.
    public static func pairedButtonColor(interior:[LiveVisualRGB],accent:[LiveVisualRGB],
                                         previous:[LiveVisualRGB])->LiveVisualSample.Button {
        guard previous.count>=20,
              Double(previous.filter(\.dark).count)/Double(previous.count)>=0.80 else { return .unknown }
        let relative=buttonColor(interior:interior,accent:accent)
        if relative != .unknown { return relative }
        guard interior.count>=20 else { return .unknown }
        func stockBlue(_ p:LiveVisualRGB)->Bool {
            p.r<=65 && p.g>=75 && p.b>=110 && p.b-p.g>=10 && p.g-p.r>=35
        }
        guard let reference=interior.first(where:{ stockBlue($0) }),
              Double(interior.filter({stockBlue($0) && $0.matches(reference)}).count)/Double(interior.count)>=0.84
        else { return .unknown }
        return .active
    }

    /// Serato's software-only (current verified Offline session) Play
    /// control is a direct transport toggle. The adjacent Previous glyph and
    /// dark body must be independently localized first. A custom theme's
    /// uniform chromatic Play fill can be valid even if its numbered accent
    /// swatch is occluded. Never apply this relaxed color rule to DVS/hardware.
    public static func offlineButtonColor(interior:[LiveVisualRGB],previous:[LiveVisualRGB],
                                           geometryVerified:Bool)->LiveVisualSample.Button {
        guard geometryVerified,interior.count>=20,previous.count>=20,
              Double(previous.filter(\.dark).count)/Double(previous.count)>=0.75 else { return .unknown }
        if Double(interior.filter(\.dark).count)/Double(interior.count)>=0.80 { return .inactive }
        let colors=interior.filter(\.chromatic)
        guard colors.contains(where:{ dominant in
            Double(interior.filter{$0.matches(dominant)}.count)/Double(interior.count)>=0.72
        }) else { return .unknown }
        return .active
    }

    /// Two fresh, independently identified, same-load software transport
    /// controls establish transport even when the spinning platter occludes
    /// OCR. A conflicting positive meter prevents declaring a running deck
    /// stopped. This is not a hardware master-output measurement.
    public static func offlineTransport(_ samples:[LiveVisualSample],
                                        signal:LiveChannelSignal)->LiveVisualTransport {
        guard samples.count>=2 else { return .unknown }
        let pair=Array(samples.suffix(2))
        let a=pair[0],b=pair[1]
        guard !a.identity.isEmpty,a.identity==b.identity,!a.empty,!b.empty,
              a.controlVerified,b.controlVerified,a.button==b.button,
              a.wallTime.isFinite,b.wallTime.isFinite,(0.45...5.5).contains(b.wallTime-a.wallTime) else { return .unknown }
        switch b.button {
        case .active:return .playing
        case .inactive:return signal == .present ? .unknown : .stopped
        case .unknown:return .unknown
        }
    }

    /// Alternate geometry evidence from a whole rectangular button with
    /// surrounding background. It measures a localized uniform body, the
    /// contrasting edges, and an adaptive foreground glyph rather than
    /// assuming the previous fixed 24px crop exactly fits the icon.
    /// Call for both Play and its adjacent Previous control; neither a
    /// rectangle by itself nor its fill color proves identity.
    public static func rectangularControl(_ pixels:[LiveVisualRGB],width:Int,height:Int,
                                          preceding:Bool)->Bool {
        guard width>=36,height>=30,pixels.count==width*height else { return false }
        func pixel(_ x:Int,_ y:Int)->LiveVisualRGB { pixels[y*width+x] }
        func near(_ a:LiveVisualRGB,_ b:LiveVisualRGB)->Bool {
            max(abs(a.r-b.r),max(abs(a.g-b.g),abs(a.b-b.b)))<=20
        }
        let sideX=[width/4,width*3/4]
        let seeds=sideX.flatMap { x in [height*2/5,height/2,height*3/5].map { pixel(x,$0) } }
        guard let paint=seeds.first(where:{ p in seeds.filter{near(p,$0)}.count>=5 }),
              paint.dark || paint.chromatic else { return false }
        let sideBands=Array(width/5...width*2/5)+Array(width*3/5...width*4/5)
        func rowMatch(_ y:Int)->Double {
            Double(sideBands.filter{ near(pixel($0,y),paint) }.count)/Double(sideBands.count)
        }
        let centerY=height/2
        guard rowMatch(centerY)>=0.68 else { return false }
        var top=centerY,bottom=centerY
        while top>0,rowMatch(top-1)>=0.68 { top-=1 }
        while bottom+1<height,rowMatch(bottom+1)>=0.68 { bottom+=1 }
        let h=bottom-top+1
        guard top>=2,bottom<height-2,(0.38...0.84).contains(Double(h)/Double(height)),
              rowMatch(top-2)<0.70,rowMatch(bottom+2)<0.70 else { return false }
        let rows=[top+max(1,h/6),bottom-max(1,h/6)]
        func colMatch(_ x:Int)->Bool { rows.allSatisfy{near(pixel(x,$0),paint)} }
        var left=width/2,right=width/2
        guard colMatch(left) else { return false }
        while left>0,colMatch(left-1) { left-=1 }
        while right+1<width,colMatch(right+1) { right+=1 }
        let w=right-left+1
        guard left>=1,right<width-1,(0.45...0.90).contains(Double(w)/Double(width)) else { return false }
        var points:[(x:Int,y:Int)]=[]
        // The white symbol must be brighter than the measured body and
        // centered inside it, excluding rectangle edges and nearby labels.
        for y in (top+1)..<bottom { for x in (left+1)..<right {
            let p=pixel(x,y)
            if p.high>=95,p.high-p.low<58,p.high>=paint.high+38 { points.append((x,y)) }
        }}
        guard let minX=points.map({$0.x}).min(),let maxX=points.map({$0.x}).max(),
              let minY=points.map({$0.y}).min(),let maxY=points.map({$0.y}).max() else { return false }
        let gw=maxX-minX+1,gh=maxY-minY+1
        guard gw>=4,gh>=5,(0.18...0.80).contains(Double(gh)/Double(h)),
              (0.32...1.75).contains(Double(gw)/Double(gh)),
              abs(Double(minX+maxX-left-right))<=Double(w)*0.36,
              abs(Double(minY+maxY-top-bottom))<=Double(h)*0.36,
              (0.25...0.82).contains(Double(points.count)/Double(gw*gh)) else { return false }
        if !preceding {
            guard (0.07...0.42).contains(Double(gw)/Double(w)) else { return false }
            let third=max(1,gw/3)
            let broad=points.filter{$0.x-minX<third}.count
            let narrow=points.filter{maxX-$0.x<third}.count
            return Double(broad)>Double(narrow)*1.30
        }
        guard (0.18...0.85).contains(Double(gw)/Double(w)),gw>=6 else { return false }
        let counts=(minX...maxX).map { x in points.filter{$0.x==x}.count }
        let edge=max(1,gw/3)
        guard let a=counts.prefix(edge).max(),let b=counts.suffix(edge).max(),
              let mid=counts.dropFirst(edge).dropLast(edge).min() else { return false }
        return Double(a)>=Double(gh)*0.55 && Double(b)>=Double(gh)*0.50 &&
            Double(mid)<=Double(gh)*0.62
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
        case playing, audible, channelSignal, recordedPlay, retainedReference, lastLoaded, soleLoaded, verifiedLoaded, manual
    }
    public struct Observation: Equatable, Sendable {
        public let number:Int
        public let identity:String?
        public let emptyVerified:Bool
        public let transport:LiveVisualTransport
        public let output:LiveVisualOutput
        public let channelSignal:LiveChannelSignal
        /// Per-load Serato marker, not live transport or output. Only trust
        /// it as a provisional selection cue in a verified hardware session.
        public let recordedPlayed:Bool?
        public let s11Recorded:Bool
        public init(number:Int,identity:String?,emptyVerified:Bool,transport:LiveVisualTransport,output:LiveVisualOutput = .unknown,
                    channelSignal:LiveChannelSignal = .unknown,recordedPlayed:Bool?=nil,s11Recorded:Bool=false) {
            self.number=number;self.identity=identity;self.emptyVerified=emptyVerified;self.transport=transport;self.output=output
            self.channelSignal=channelSignal;self.recordedPlayed=recordedPlayed;self.s11Recorded=s11Recorded
        }
    }
    public struct Choice: Equatable, Sendable {
        public let number:Int
        public let identity:String
        public let reason:Reason
    }
    private var selected:Choice?
    private struct Mark:Sendable { let identity:String;let played:Bool }
    private var observedMarks:[Int:Mark]=[:]
    private var hasHardwareBaseline=false

    public init() {}
    public mutating func reset() {
        selected=nil;observedMarks=[:];hasHardwareBaseline=false
    }

    /// Select a musical reference, NOT actual master sound. Verified
    /// output route outranks the Serato marker. In an S11 history session a
    /// new played=true event, or an observed false→true change on the same
    /// exact load, is useful independent evidence while both decks rotate.
    /// Simultaneous fresh marks are ambiguous. A mere new load, even with
    /// a lit pre-fader meter, cannot displace a recorded-play reference.
    public mutating func choose(_ observations:[Observation],manual:Int?=nil,currentSessionVerified:Bool=false,
                                recordedLastLoaded:Int?=nil) -> Choice? {
        let valid=observations.filter { $0.number==1 || $0.number==2 }
        guard Set(valid.map(\.number)).count==valid.count else { return nil }
        let loaded=valid.filter { $0.identity?.isEmpty==false && !$0.emptyVerified }
        let hardware=currentSessionVerified && valid.count==2 &&
            !loaded.isEmpty && valid.allSatisfy { o in
                o.emptyVerified || (o.identity != nil && o.s11Recorded && o.recordedPlayed != nil)
            }
        let hadBaseline=hasHardwareBaseline
        var fresh:[Observation]=[]
        if hardware {
            for o in valid {
                if o.emptyVerified { observedMarks[o.number]=nil;continue }
                guard let identity=o.identity,let mark=o.recordedPlayed else { continue }
                let old=observedMarks[o.number]
                if hadBaseline,mark,
                   (old?.identity != identity || old?.played == false) {
                    fresh.append(o)
                }
                observedMarks[o.number]=Mark(identity:identity,played:mark)
            }
            hasHardwareBaseline=true
        } else {
            observedMarks=[:];hasHardwareBaseline=false
        }
        if let manual {
            guard let o=loaded.first(where:{$0.number==manual}),let id=o.identity else { return nil }
            return .init(number:o.number,identity:id,reason:.manual)
        }

        let previous=selected
        func same(_ o:Observation)->Bool {
            previous?.number==o.number && previous?.identity==o.identity
        }
        func possible(_ o:Observation)->Bool { o.output != .silent && o.transport != .stopped }
        func pick(_ o:Observation,_ reason:Reason)->Choice? {
            guard let id=o.identity else { return nil }
            return .init(number:o.number,identity:id,reason:reason)
        }
        func opposite(_ o:Observation)->Observation? { valid.first{$0.number != o.number} }
        func distinctlyClosed(_ o:Observation)->Bool {
            o.output != .audible && (o.emptyVerified || o.output == .silent || o.transport == .stopped)
        }

        // Explicit and verified route handoff first; marks cannot override
        // hardware channel silence. Preserve the reference when both route
        // observations are positive, or when the former route is unknown.
        if let route=loaded.first(where:{o in o.output == .audible &&
            (opposite(o).map(distinctlyClosed) ?? false)}),let c=pick(route,.audible) {
            selected=c;return c
        }
        if let old=loaded.first(where:{same($0) && $0.output == .audible}),let c=pick(old,.audible) {
            selected=c;return c
        }

        // An independently verified route cannot be displaced by a quiet
        // pre-fader meter. If both routes are open and no earlier reference
        // survives, wait rather than inventing a master-deck handoff.
        if loaded.filter({$0.output == .audible}).count > 1 { return nil }

        if hardware {
            // Ignore a marked candidate that is now positively stopped or
            // its route closed. This is a history mark, not master sound.
            let marks=loaded.filter{$0.recordedPlayed==true && possible($0)}
            if fresh.count==1,let event=fresh.first,possible(event),
               let c=pick(event,.recordedPlay) {
                selected=c;return c
            }
            // First verified read: only a unique marked deck is usable;
            // never break a tie by load order. If the former reference was
            // replaced, a unique remaining marked event is useful too.
            if marks.count==1,let event=marks.first,
               previous == nil || !loaded.contains(where:{same($0) && possible($0) && $0.recordedPlayed==true}),
               let c=pick(event,.recordedPlay) {
                selected=c;return c
            }
            if let event=marks.first(where: { o in
                o.channelSignal == .present && opposite(o)?.channelSignal == .quiet &&
                opposite(o)?.output != .audible
            }),let c=pick(event,.channelSignal) {
                selected=c;return c
            }
            // Retain current reference through dual transport, cue jumps,
            // loop wraps, occluded clocks, and rapidly replaced previews.
            // A recorded mark alone is not enough for a deck newly loaded
            // into the same slot: compare the exact load identity.
            if let old=marks.first(where:same),let c=pick(old,.recordedPlay) {
                selected=c;return c
            }
            // Two first-observed historical marks are ambiguous. Visual
            // evidence may disambiguate only if the other is known quiet.
        }

        func eligible(_ o:Observation)->Bool {
            guard o.output != .silent else { return false }
            // A verified marked-play event on the opposite hardware deck
            // defeats audition-only evidence on an unmarked standby deck.
            if hardware,o.recordedPlayed==false,
               let other=opposite(o),other.recordedPlayed==true,
               !distinctlyClosed(other),o.output != .audible { return false }
            return true
        }
        if let signal=loaded.first(where:{$0.channelSignal == .present && eligible($0)}),
           let other=opposite(signal),other.output != .audible,
           other.channelSignal == .quiet || other.emptyVerified || other.output == .silent,
           let c=pick(signal,signal.output == .audible ? .audible : .channelSignal) {
            selected=c;return c
        }
        if let old=loaded.first(where:{same($0) && $0.channelSignal == .present && eligible($0)}),
           let c=pick(old,old.output == .audible ? .audible : .channelSignal) {
            selected=c;return c
        }
        let players=loaded.filter { eligible($0) && ($0.output == .audible || $0.transport == .playing) }
        func transportChoice(_ o:Observation)->Choice? {
            pick(o,o.output == .audible ? .audible : .playing)
        }
        if let old=players.first(where:same),let c=transportChoice(old) {
            selected=c;return c
        }
        if players.count==1,let candidate=players.first,let next=transportChoice(candidate),
           let other=opposite(candidate) {
            let outputHandoff=candidate.output == .audible && distinctlyClosed(other)
            // A closed output route is not evidence that the new deck is
            // audible. If the opposite transport still runs and its meter is
            // not known quiet, require the candidate's verified output route.
            let transportHandoff=candidate.transport == .playing && other.output != .audible &&
                (other.emptyVerified || other.transport == .stopped || other.channelSignal == .quiet)
            if outputHandoff || transportHandoff { selected=next;return next }
        }
        // One failed frame is not a new deck, pause, or ejection. Keep the
        // last confirmed musical reference usable if the current database
        // proves the same exact load event remains in that slot. This is not
        // a claim that the deck is still playing; the UI exposes the distinct
        // retained-reference reason. Only positive handoff evidence above
        // can take over. Never bootstrap from a loaded title or old session.
        if currentSessionVerified,let old=loaded.first(where:{same($0) &&
            $0.transport == .unknown && $0.output != .silent && $0.channelSignal != .quiet}),
           let c=pick(old,.retainedReference) {
            selected=c;return c
        }
        if currentSessionVerified { selected=nil }
        return nil
    }
}
