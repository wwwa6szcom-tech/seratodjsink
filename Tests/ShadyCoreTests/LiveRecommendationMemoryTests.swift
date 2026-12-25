import XCTest
@testable import ShadyCore

final class LiveRecommendationMemoryTests:XCTestCase {
    func testSwitchPenaltyUsesPreviousReferencesNotOwnRefresh() {
        var m=LiveRecommendationMemory()
        let a=String(repeating:"a",count:24),b=String(repeating:"b",count:24),c=String(repeating:"c",count:24)
        m.remember(reference:"deck1-event",ids:[a,b,a,"not-a-valid-id"])
        XCTAssertEqual(m.recentIDs(excluding:"deck1-event"),[])
        XCTAssertEqual(m.recentIDs(excluding:"deck2-event"),[a,b])
        m.remember(reference:"deck2-event",ids:[c,b])
        XCTAssertEqual(m.recentIDs(excluding:"deck2-event"),[a,b])
        XCTAssertEqual(m.recentIDs(excluding:"deck3-event"),[c,b,a])
        m.remember(reference:"deck2-event",ids:[a])
        XCTAssertEqual(m.recentIDs(excluding:"deck2-event"),[a,b])
        m.reset()
        XCTAssertEqual(m.recentIDs(excluding:"deck3-event"),[])
    }
}
