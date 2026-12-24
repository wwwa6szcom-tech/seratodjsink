import XCTest
@testable import ShadyCore

final class HistoryRetryPolicyTests:XCTestCase {
    func testDeadlineThenRecoveryDoesNotRequireChangingTrack() {
        var policy=HistoryRetryPolicy()
        XCTAssertEqual(policy.nextDelay(for:"a",state:"deadline"),1_000_000_000)
        XCTAssertNil(policy.nextDelay(for:"a",state:"ready"))
        XCTAssertEqual(policy.attempts,0)
    }
    func testBoundedRetriesAndContextChange() {
        var policy=HistoryRetryPolicy()
        XCTAssertEqual(policy.nextDelay(for:"a",state:"deadline"),1_000_000_000)
        XCTAssertEqual(policy.nextDelay(for:"a",state:"database_unavailable"),4_000_000_000)
        XCTAssertNil(policy.nextDelay(for:"a",state:"deadline"))
        XCTAssertEqual(policy.nextDelay(for:"b",state:"deadline"),1_000_000_000)
        XCTAssertNil(policy.nextDelay(for:"b",state:"history_unsupported"))
        XCTAssertNil(policy.nextDelay(for:"c",state:"no_authorized_tracks"))
    }
}
