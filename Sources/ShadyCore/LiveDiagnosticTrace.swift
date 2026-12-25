import Foundation

/// In-memory, bounded observation trace; deliberately contains no song names,
/// identifiers, paths, device names, screenshots, or absolute timestamps.
public struct LiveDiagnosticTrace: Sendable {
    public struct Deck: Equatable, Sendable {
        public enum Identity: String, Sendable { case unknown, empty, loaded, verified, stale }
        public let identity:Identity
        public let revision:Int
        public let transport:LiveVisualTransport
        public let signal:LiveChannelSignal
        public let output:LiveVisualOutput
        public init(identity:Identity,revision:Int,transport:LiveVisualTransport,signal:LiveChannelSignal,output:LiveVisualOutput) {
            self.identity=identity;self.revision=revision;self.transport=transport;self.signal=signal;self.output=output
        }
        fileprivate var line:String {
            "\(identity.rawValue)#\(revision),\(transport),meter=\(signal),output=\(output)"
        }
    }
    public struct Sample: Equatable, Sendable {
        public let left:Deck
        public let right:Deck
        public let session:Bool
        public let database:Bool
        public let capability:Bool
        public let visual:Bool
        public let s11Connected:Bool
        public let routed:Bool
        public let reference:Int?
        public let stale:Bool
        public let manual:Int?
        public let reason:LiveReferenceTracker.Reason?
        public init(left:Deck,right:Deck,session:Bool,database:Bool,capability:Bool,visual:Bool,
                    s11Connected:Bool,routed:Bool,reference:Int?,stale:Bool,manual:Int?,reason:LiveReferenceTracker.Reason?) {
            self.left=left;self.right=right;self.session=session;self.database=database
            self.capability=capability;self.visual=visual;self.s11Connected=s11Connected;self.routed=routed
            self.reference=reference;self.stale=stale;self.manual=manual;self.reason=reason
        }
        fileprivate var line:String {
            "session=\(session) db=\(database) capability=\(capability) visual=\(visual) s11=\(s11Connected)/\(routed) D1=\(left.line) D2=\(right.line) reference=\(reference ?? 0) stale=\(stale) manual=\(manual ?? 0) reason=\(reason?.rawValue ?? "none")"
        }
    }
    private struct Entry:Sendable {
        let seconds:Double
        let sample:Sample
    }
    private var entries:[Entry]=[]
    private var origin:Double?
    private let capacity:Int
    public init(capacity:Int=180) { self.capacity=max(1,min(capacity,1000)) }
    public mutating func record(_ sample:Sample,uptime:Double) {
        guard uptime.isFinite,uptime>=0 else { return }
        if origin==nil { origin=uptime }
        guard let origin,uptime>=origin else { return }
        let elapsed=uptime-origin
        guard entries.last.map({elapsed >= $0.seconds}) ?? true,
              entries.last?.sample != sample else { return }
        entries.append(.init(seconds:elapsed,sample:sample))
        if entries.count>capacity { entries.removeFirst(entries.count-capacity) }
    }
    public var count:Int { entries.count }
    public var report:String {
        (["DJ NB live observation diagnostics (anonymous, relative seconds)", "Deck revision counts confirmed identity changes, not track names."] +
         entries.map { String(format:"+%.1fs ",$0.seconds)+$0.sample.line }).joined(separator:"\n")
    }
}
