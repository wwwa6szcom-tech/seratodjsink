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
    public init(identity: String, empty: Bool, seconds: Double?, wallTime: Double, button: Button) {
        self.identity=identity; self.empty=empty; self.seconds=seconds; self.wallTime=wallTime; self.button=button
    }
}

public enum LiveVisualTransport: Equatable, Sendable { case playing, stopped, unknown }

public enum LivePlaybackEvidence {
    /// Require three consistent frames (two monotonic intervals); unknown for
    /// scrubs, loops crossing the cursor, OCR jumps, missing identities,
    /// contradictory play control, time changes without active button, etc.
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
              let a=s[0].seconds,let b=s[1].seconds,let c=s[2].seconds,
              a.isFinite,b.isFinite,c.isFinite else { return .unknown }
        let d1=b-a,d2=c-b
        if s[0].button == .inactive,abs(d1)<0.2,abs(d2)<0.2 { return .stopped }
        guard s[0].button == .active,d1*d2>0 else { return .unknown }
        let speeds=[abs(d1)/intervals[0],abs(d2)/intervals[1]]
        return speeds.allSatisfy{(0.5...1.6).contains($0)} ? .playing : .unknown
    }
}
