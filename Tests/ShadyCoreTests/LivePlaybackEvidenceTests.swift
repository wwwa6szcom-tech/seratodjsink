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
    func testRelativeAccentSupportsRedBlueAndPurpleButNotWallpaper() {
        let blue=LiveVisualRGB(16,116,191),red=LiveVisualRGB(223,35,50),purple=LiveVisualRGB(150,55,190)
        let gray=LiveVisualRGB(24,24,24),white=LiveVisualRGB(235,235,235)
        for color in [blue,red,purple] {
            let accent=Array(repeating:color,count:80)+Array(repeating:white,count:20)
            XCTAssertEqual(LivePlaybackEvidence.buttonColor(interior:Array(repeating:color,count:100),accent:accent),.active)
            XCTAssertEqual(LivePlaybackEvidence.buttonColor(interior:Array(repeating:gray,count:100),accent:accent),.inactive)
            XCTAssertEqual(LivePlaybackEvidence.buttonColor(interior:Array(repeating:gray,count:50)+Array(repeating:color,count:50),accent:accent),.unknown)
        }
        XCTAssertEqual(LivePlaybackEvidence.buttonColor(interior:Array(repeating:red,count:100),accent:Array(repeating:blue,count:100)),.unknown)
    }
    func testElapsedTimerIsReadFromPlatterNotConstantTrackDuration() {
        let timers:[(value:Double,x:Double,y:Double)]=[(238.9,0.294,0.888),(1.2,0.420,0.811),(237.7,0.420,0.792)]
        XCTAssertEqual(LivePlaybackEvidence.elapsedPlatterTime(timers,centerX:0.420,syncY:0.842),1.2)
        XCTAssertNil(LivePlaybackEvidence.elapsedPlatterTime(Array(timers.prefix(1)),centerX:0.420,syncY:0.842))
        XCTAssertNil(LivePlaybackEvidence.elapsedPlatterTime(timers,centerX:0.580,syncY:0.842))
        // Rotating marker can obscure either timer. Remaining alone is
        // usable only with a separately read total duration.
        XCTAssertEqual(LivePlaybackEvidence.elapsedPlatterTime([(1.2,0.420,0.811)],centerX:0.420,syncY:0.842),1.2)
        XCTAssertNil(LivePlaybackEvidence.elapsedPlatterTime([(237.7,0.420,0.792)],centerX:0.420,syncY:0.842))
        let recovered=LivePlaybackEvidence.elapsedPlatterTime([(237.7,0.420,0.792)],centerX:0.420,syncY:0.842,totalDuration:238.9)
        XCTAssertEqual(recovered ?? -1,1.2,accuracy:0.001)

    }
    func testModeAwareDualDeckGeometry() {
        XCTAssertEqual(LiveVisualLayout.identify(left:0.297,right:0.661,mode:.vertical),.vertical)
        XCTAssertEqual(LiveVisualLayout.identify(left:0.243,right:0.716,mode:.horizontal),.horizontal)
        XCTAssertEqual(LiveVisualLayout.identify(left:0.278,right:0.667,mode:.extended),.extended)
        XCTAssertEqual(LiveVisualLayout.identify(left:0.243,right:0.716,mode:nil),.horizontal)
        XCTAssertNil(LiveVisualLayout.identify(left:0.288,right:0.664,mode:nil))
        XCTAssertNil(LiveVisualLayout.identify(left:0.243,right:0.716,mode:.extended))
        XCTAssertEqual(LiveVisualLayout.vertical.platterCenter(syncX:0.297,number:1),0.317,accuracy:0.00001)
        XCTAssertEqual(LiveVisualLayout.horizontal.platterCenter(syncX:0.716,number:2),0.736,accuracy:0.00001)
        // In vertical/horizontal views the same real transport timers are
        // much farther below SYNC than in extended.
        let timers:[(value:Double,x:Double,y:Double)]=[(134.84,0.319,0.877),(84.1,0.318,0.695),(50.7,0.318,0.674)]
        XCTAssertEqual(LivePlaybackEvidence.elapsedPlatterTime(timers,centerX:0.318,syncY:0.842,headerHeight:0.105,totalDuration:134.84,layout:.vertical),84.1)
        XCTAssertNil(LivePlaybackEvidence.elapsedPlatterTime(timers,centerX:0.318,syncY:0.842,headerHeight:0.105,totalDuration:134.84,layout:.extended))
    }
    func testVerifiedPlayControlCanEstablishTransportWithoutPlatterClock() {
        func frames(_ times:[Double?],button:LiveVisualSample.Button,proof:Bool)->[LiveVisualSample] {
            times.enumerated().map { index,time in
                .init(identity:"Song|Artist",empty:false,seconds:time,wallTime:Double(index)*1.5,button:button,controlVerified:proof)
            }
        }
        XCTAssertEqual(LivePlaybackEvidence.transport(frames([nil,nil,nil],button:.active,proof:true)),.playing)
        XCTAssertEqual(LivePlaybackEvidence.transport(frames([nil,nil,nil],button:.inactive,proof:true)),.stopped)
        XCTAssertEqual(LivePlaybackEvidence.transport(frames([nil,nil,nil],button:.active,proof:false)),.unknown)
        XCTAssertEqual(LivePlaybackEvidence.transport(frames([20,nil,23],button:.active,proof:true)),.playing)
        XCTAssertEqual(LivePlaybackEvidence.transport(frames([20,nil,20],button:.active,proof:true)),.unknown)
        XCTAssertEqual(LivePlaybackEvidence.transport(frames([20,nil,23],button:.inactive,proof:true)),.unknown)
        XCTAssertEqual(LivePlaybackEvidence.transport(frames([20,40,nil],button:.active,proof:true)),.unknown)
    }
    func testRightPointingPlayGlyphRejectsAdjacentControls() {
        let dark=LiveVisualRGB(20,20,20),light=LiveVisualRGB(205,205,205)
        let w=24,h=24
        func image(_ condition:(Int,Int)->Bool)->[LiveVisualRGB] {
            (0..<w*h).map { i in condition(i%w,i/w) ? light : dark }
        }
        let triangle=image { x,y in x>=7 && x<=16 && abs(y-12)<=5-(x-7)/2 }
        let previous=image { x,y in x>=7 && x<=16 && abs(y-12)<=5-(16-x)/2 }
        let stop=image { x,y in (7...16).contains(x) && (7...17).contains(y) }
        XCTAssertTrue(LivePlaybackEvidence.playGlyph(triangle,width:w,height:h))
        XCTAssertFalse(LivePlaybackEvidence.playGlyph(previous,width:w,height:h))
        XCTAssertFalse(LivePlaybackEvidence.playGlyph(stop,width:w,height:h))
    }

}
