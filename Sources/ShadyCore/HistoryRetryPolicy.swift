import Foundation

/// Bounded retries for history/date metadata are independent of the musical
/// ranking status. A successful AI list is not a successful history read.
public struct HistoryRetryPolicy {
    public private(set) var context:String?
    public private(set) var attempts=0

    public init() {}
    public mutating func reset() { context=nil; attempts=0 }
    public mutating func prepare(_ key:String) {
        if context != key { reset();context=key }
    }
    public static func transient(_ state:String?) -> Bool {
        state == "deadline" || state == "database_unavailable"
    }
    public mutating func nextDelay(for key:String,state:String?) -> UInt64? {
        prepare(key)
        guard Self.transient(state) else { reset();return nil }
        guard attempts<2 else { return nil }
        attempts+=1
        return attempts==1 ? 1_000_000_000 : 4_000_000_000
    }
}
