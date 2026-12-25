import XCTest
@testable import ShadyCore

final class LiveDiagnosticTraceTests:XCTestCase {
    private func sample(_ revision:Int)->LiveDiagnosticTrace.Sample {
        let left=LiveDiagnosticTrace.Deck(identity:.verified,revision:revision,transport:.playing,signal:.present,output:.unknown)
        let right=LiveDiagnosticTrace.Deck(identity:.empty,revision:0,transport:.stopped,signal:.quiet,output:.unknown)
        return .init(left:left,right:right,session:true,database:true,capability:true,visual:true,s11Connected:false,routed:false,reference:1,stale:false,manual:nil,reason:.playing)
    }
    func testDeduplicatesAndBoundsRelativeTrace() {
        var trace=LiveDiagnosticTrace(capacity:2)
        trace.record(sample(1),uptime:100)
        trace.record(sample(1),uptime:103)
        XCTAssertEqual(trace.count,1)
        trace.record(sample(2),uptime:105)
        trace.record(sample(3),uptime:108)
        trace.record(sample(4),uptime:106)
        trace.record(sample(4),uptime:.nan)
        XCTAssertEqual(trace.count,2)
        XCTAssertTrue(trace.report.contains("+5.0s"))
        XCTAssertTrue(trace.report.contains("+8.0s"))
        XCTAssertTrue(trace.report.contains("D1=verified#3,playing,meter=present,output=unknown"))
        XCTAssertFalse(trace.report.contains("verified#1,"))
        XCTAssertFalse(trace.report.contains("+100"))
    }
}
