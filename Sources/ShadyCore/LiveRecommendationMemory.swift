import Foundation

/// Ephemeral recommendation exposure for the current Serato observation
/// session. Only opaque local item IDs cross the local worker boundary.
/// A same-reference refresh never penalizes its own results.
public struct LiveRecommendationMemory: Sendable {
    private struct Entry: Sendable {
        let reference:String
        let ids:[String]
    }
    private var entries:[Entry]=[]
    public init() {}
    public mutating func reset() { entries=[] }
    private func valid(_ id:String)->Bool {
        id.utf8.count==24 && id.utf8.allSatisfy { (48...57).contains($0) || (97...102).contains($0) }
    }
    public mutating func remember(reference:String,ids:[String]) {
        guard !reference.isEmpty else { return }
        let previous=entries.first(where:{$0.reference==reference})?.ids ?? []
        var seen=Set<String>()
        let unique=(ids+previous).filter{valid($0) && seen.insert($0).inserted}
        guard !unique.isEmpty else { return }
        entries.removeAll{$0.reference==reference}
        entries.insert(.init(reference:reference,ids:Array(unique.prefix(72))),at:0)
        entries=Array(entries.prefix(3))
    }
    public func recentIDs(excluding reference:String)->[String] {
        var seen=Set<String>()
        let items=entries.filter{$0.reference != reference}.prefix(2)
        return Array(items.flatMap(\.ids).filter{seen.insert($0).inserted}.prefix(144))
    }
}
