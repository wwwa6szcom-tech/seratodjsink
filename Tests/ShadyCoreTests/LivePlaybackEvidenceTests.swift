import XCTest
@testable import ShadyCore

final class LivePlaybackEvidenceTests: XCTestCase {
    func samples(_ times:[Double], button:LiveVisualSample.Button = .active, identity:String="Track|Artist")->[LiveVisualSample] {
        times.enumerated().map { i,t in LiveVisualSample(identity:identity,empty:false,seconds:t,wallTime:Double(i)*1.5,button:button) }
    }
    func testRequiresMovementAndActiveControlInThreeFrames() {
        XCTAssertEqual(LivePlaybackEvidence.transport(samples([20,22,23.5])),.playing)
        XCTAssertEqual(LivePlaybackEvidence.transport(samples([-40,-38.5,-37])),.playing)
        XCTAssertEqual(LivePlaybackEvidence.transport(samples([20,21])),.unknown)
        XCTAssertEqual(LivePlaybackEvidence.transport(samples([20,20,20])),.unknown)
        XCTAssertEqual(LivePlaybackEvidence.transport(samples([20,21.5,23],button:.inactive)),.unknown)
        XCTAssertEqual(LivePlaybackEvidence.transport(samples([20,21.5,3])),.unknown)
        XCTAssertEqual(LivePlaybackEvidence.transport(samples([20,50,51.5])),.unknown)
    }
    func testStoppedControlAndStableTime() {
        XCTAssertEqual(LivePlaybackEvidence.transport(samples([20,20,20],button:.inactive)),.stopped)
        XCTAssertEqual(LivePlaybackEvidence.transport(samples([20,20,20],button:.unknown)),.unknown)
        XCTAssertEqual(LivePlaybackEvidence.transport(samples([20,20,20],button:.inactive,identity:"")),.unknown)
        let empty=(0..<3).map { LiveVisualSample(identity:"",empty:true,seconds:nil,wallTime:Double($0)*1.5,button:.inactive) }
        XCTAssertEqual(LivePlaybackEvidence.transport(empty),.stopped)
    }
}
