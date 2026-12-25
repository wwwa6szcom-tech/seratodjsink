import XCTest
@testable import ShadyCore

final class LivePlaybackEvidenceTests: XCTestCase {
    func samples(_ times:[Double], button:LiveVisualSample.Button = .active, identity:String="Track|Artist")->[LiveVisualSample] {
        times.enumerated().map { i,t in LiveVisualSample(identity:identity,empty:false,seconds:t,wallTime:Double(i)*1.5,button:button) }
    }
    func testSegmentedStereoMeterCarriesIndependentSignal() {
        let w=32,h=112
        let dark=LiveVisualRGB(14,14,14),dim=LiveVisualRGB(31,31,31),green=LiveVisualRGB(83,189,16)
        func sample(active:Bool,segmented:Bool=true)->[LiveVisualRGB] {
            (0..<w*h).map { i in
                let x=i%w,y=i/w
                guard (4..<13).contains(x) || (18..<28).contains(x) else { return dark }
                if segmented && y%7>=3 { return dark }
                return active && y>40 ? green : dim
            }
        }
        XCTAssertEqual(LivePlaybackEvidence.channelMeter(sample(active:true),width:w,height:h),.present)
        XCTAssertEqual(LivePlaybackEvidence.channelMeter(sample(active:false),width:w,height:h),.quiet)
        XCTAssertEqual(LivePlaybackEvidence.channelMeter(sample(active:true,segmented:false),width:w,height:h),.unknown)
    }

    func testSubpixelMeterProbeFindsNarrowShiftedStereoGap() {
        let w=32,h=112
        let dark=LiveVisualRGB(14,19,17),dim=LiveVisualRGB(30,40,34),green=LiveVisualRGB(99,190,18)
        // Synthetic displaced two-column signal, not a captured screenshot.
        // The original 0.25%-spaced probes step over the narrow gap.
        func sample(_ offset:Double,active:Bool)->[LiveVisualRGB] {
            (0..<w*h).map { i in
                let x=Double(i%w)+offset*32/0.018-1.5,y=i/w
                guard ((4.0..<10.0).contains(x) || (21.0..<27.0).contains(x)),y%4<2 else { return dark }
                return active && y>35 ? green : dim
            }
        }
        func read(_ offset:Double,_ active:Bool)->LiveChannelSignal {
            LivePlaybackEvidence.channelMeter(sample(offset,active:active),width:w,height:h)
        }
        XCTAssertEqual(LivePlaybackEvidence.meterConsensus([0,-0.0025,0.0025].map { read($0,true) }),.unknown)
        XCTAssertEqual(LivePlaybackEvidence.meterConsensus(LivePlaybackEvidence.meterProbeOffsets.map { read($0,true) }),.present)
        XCTAssertEqual(LivePlaybackEvidence.meterConsensus(LivePlaybackEvidence.meterProbeOffsets.map { read($0,false) }),.quiet)
        XCTAssertEqual(LivePlaybackEvidence.meterConsensus([.quiet,.present]),.unknown)
    }

    func testSignalHandoffWithoutStoppingTransport() {
        var tracker=LiveReferenceTracker()
        func obs(_ n:Int,_ signal:LiveChannelSignal,_ output:LiveVisualOutput = .unknown)->LiveReferenceTracker.Observation {
            .init(number:n,identity:"deck\(n)",emptyVerified:false,transport:.unknown,output:output,channelSignal:signal)
        }
        XCTAssertEqual(tracker.choose([obs(1,.present),obs(2,.quiet)])?.number,1)
        XCTAssertEqual(tracker.choose([obs(1,.present),obs(2,.present)])?.number,1)
        XCTAssertEqual(tracker.choose([obs(1,.quiet),obs(2,.present)])?.reason,.channelSignal)
        XCTAssertEqual(tracker.choose([obs(1,.quiet),obs(2,.present)])?.number,2)
        XCTAssertNil(tracker.choose([obs(1,.quiet),obs(2,.present,.silent)]))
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
    func testOfflinePlayControlsIndependentOfClockAndTheme() {
        let dark=Array(repeating:LiveVisualRGB(16,18,20),count:100)
        let teal=Array(repeating:LiveVisualRGB(65,165,143),count:100)
        let blue=Array(repeating:LiveVisualRGB(15,108,180),count:100)
        XCTAssertEqual(LivePlaybackEvidence.offlineButtonColor(interior:dark,previous:dark,geometryVerified:true),.inactive)
        for fill in [teal,blue] {
            XCTAssertEqual(LivePlaybackEvidence.offlineButtonColor(interior:fill,previous:dark,geometryVerified:true),.active)
            XCTAssertEqual(LivePlaybackEvidence.offlineButtonColor(interior:fill,previous:dark,geometryVerified:false),.unknown)
            XCTAssertEqual(LivePlaybackEvidence.offlineButtonColor(interior:fill,previous:fill,geometryVerified:true),.unknown)
        }
        XCTAssertEqual(LivePlaybackEvidence.offlineButtonColor(interior:Array(teal.prefix(50))+Array(dark.prefix(50)),previous:dark,geometryVerified:true),.unknown)
        func frame(_ t:Double,_ button:LiveVisualSample.Button,_ id:String="db:X",verified:Bool=true)->LiveVisualSample {
            .init(identity:id,empty:false,seconds:nil,wallTime:t,button:button,controlVerified:verified)
        }
        let play=[frame(1,.active),frame(2.5,.active)]
        let pause=[frame(1,.inactive),frame(2.5,.inactive)]
        XCTAssertEqual(LivePlaybackEvidence.offlineTransport(play,signal:.unknown),.playing)
        XCTAssertEqual(LivePlaybackEvidence.offlineTransport(pause,signal:.quiet),.stopped)
        XCTAssertEqual(LivePlaybackEvidence.offlineTransport(pause,signal:.present),.unknown)
        XCTAssertEqual(LivePlaybackEvidence.offlineTransport([play[0]],signal:.present),.unknown)
        XCTAssertEqual(LivePlaybackEvidence.offlineTransport([play[0],frame(2.5,.active,"db:Y")],signal:.present),.unknown)
        XCTAssertEqual(LivePlaybackEvidence.offlineTransport([play[0],frame(2.5,.active,verified:false)],signal:.present),.unknown)
        XCTAssertEqual(LivePlaybackEvidence.offlineTransport([play[0],frame(2.5,.inactive)],signal:.quiet),.unknown)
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
    func testDVSClockGeometryAndPointPixelScaling() {
        XCTAssertTrue(LiveTrackClockEvidence.captureGeometry(points:CGSize(width:1440,height:857),pixels:CGSize(width:2880,height:1714)))
        XCTAssertTrue(LiveTrackClockEvidence.captureGeometry(points:CGSize(width:1440,height:857),pixels:CGSize(width:1920,height:1142)))
        XCTAssertFalse(LiveTrackClockEvidence.captureGeometry(points:CGSize(width:1440,height:857),pixels:CGSize(width:1920,height:900)))
        func clocks(_ x:Double,_ elapsed:Double=20,_ remaining:Double=180)->[LiveTrackClockEvidence.Token] {
            [.init(seconds:elapsed,rect:CGRect(x:x-0.027,y:0.805,width:0.054,height:0.016)),
             .init(seconds:remaining,rect:CGRect(x:x-0.027,y:0.775,width:0.054,height:0.016))]
        }
        let left=LiveTrackClockEvidence.locate(clocks(0.420),deck:1)!
        let right=LiveTrackClockEvidence.locate(clocks(0.580),deck:2)!
        XCTAssertTrue(LiveTrackClockEvidence.compatible(left,right))
        XCTAssertEqual(LiveTrackClockEvidence.mode(left:left,right:right),.extended)
        XCTAssertNil(LiveTrackClockEvidence.locate(clocks(0.420)+clocks(0.300),deck:1))
        XCTAssertNil(LiveTrackClockEvidence.locate(clocks(0.580),deck:1))
        XCTAssertNil(LiveTrackClockEvidence.locate(Array(clocks(0.420).prefix(1)),deck:1))
    }
    func testEndedPlaceholderCorroboratesGeometryOnly() {
        let ended:[LiveTrackClockEvidence.Token]=[
            .init(seconds:194,rect:CGRect(x:0.393,y:0.805,width:0.054,height:0.016)),
            .init(seconds:.nan,rect:CGRect(x:0.393,y:0.775,width:0.054,height:0.016))]
        let right:[LiveTrackClockEvidence.Token]=[
            .init(seconds:2.1,rect:CGRect(x:0.553,y:0.805,width:0.054,height:0.016)),
            .init(seconds:220.3,rect:CGRect(x:0.553,y:0.775,width:0.054,height:0.016))]
        XCTAssertNil(LiveTrackClockEvidence.locate(ended,deck:1))
        let leftBounds=LiveTrackClockEvidence.placeholderBounds(ended,deck:1)!
        let candidate=LiveTrackClockEvidence.locate(right,deck:2)!
        XCTAssertTrue(LiveTrackClockEvidence.compatible(leftBounds,candidate.bounds))
        XCTAssertEqual(LiveTrackClockEvidence.mode(left:leftBounds,right:candidate.bounds),.extended)
        var tracker=LiveReferenceTracker()
        let unknown=LiveReferenceTracker.Observation(number:1,identity:"old",emptyVerified:false,transport:.unknown)
        let active=LiveReferenceTracker.Observation(number:2,identity:"new",emptyVerified:false,transport:.playing)
        XCTAssertNil(tracker.choose([unknown,active]))
        let quiet=LiveReferenceTracker.Observation(number:1,identity:"old",emptyVerified:false,transport:.unknown,channelSignal:.quiet)
        XCTAssertEqual(tracker.choose([quiet,active])?.number,2)
    }
    func testSingleVerifiedDeckTwoCoherentClocksNotMereLoad() {
        let bounds=LiveTrackClockEvidence.locate([
            .init(seconds:84.0,rect:CGRect(x:0.393,y:0.804,width:0.054,height:0.018)),
            .init(seconds:61.0,rect:CGRect(x:0.393,y:0.783,width:0.054,height:0.018))],deck:1)!
        func frame(_ time:Double,_ elapsed:Double,_ remaining:Double,_ id:String="db:1")->LiveTrackClockEvidence.Sample {
            let pair=LiveTrackClockEvidence.Pair(elapsed:elapsed,remaining:remaining,bounds:bounds.bounds)
            return .init(identity:id,pair:pair,wallTime:time)
        }
        let a=frame(1,84.0,61.0),b=frame(4,87.0,58.0)
        XCTAssertEqual(LiveTrackClockEvidence.transport([a,b],signal:.unknown,oppositeEmptyVerified:true),.playing)
        XCTAssertEqual(LiveTrackClockEvidence.transport([a,b],signal:.unknown),.unknown)
        XCTAssertEqual(LiveTrackClockEvidence.transport([a,frame(4,84.0,61.0)],signal:.quiet,oppositeEmptyVerified:true),.unknown)
        XCTAssertEqual(LiveTrackClockEvidence.transport([a,frame(4,84.0,61.0),frame(7,84.0,61.0)],signal:.quiet,oppositeEmptyVerified:true),.stopped)
        XCTAssertEqual(LiveTrackClockEvidence.transport([a,frame(4,87.0,58.0,"db:2")],signal:.unknown,oppositeEmptyVerified:true),.unknown)
        XCTAssertEqual(LiveTrackClockEvidence.transport([a,frame(4,3,142.0)],signal:.unknown,oppositeEmptyVerified:true),.unknown)
    }

    func testDVSPositionProofWithDarkOrUnobservedPlayButton() {
        func sample(_ elapsed:Double,_ remaining:Double,_ time:Double,_ id:String="db:11")->LiveTrackClockEvidence.Sample {
            let tokens:[LiveTrackClockEvidence.Token]=[
                .init(seconds:elapsed,rect:CGRect(x:0.393,y:0.805,width:0.054,height:0.016)),
                .init(seconds:remaining,rect:CGRect(x:0.393,y:0.775,width:0.054,height:0.016))]
            return .init(identity:id,pair:LiveTrackClockEvidence.locate(tokens,deck:1)!,wallTime:time)
        }
        let advancing=[sample(20,180,1),sample(21.5,178.5,2.5),sample(23,177,4)]
        XCTAssertEqual(LiveTrackClockEvidence.transport(advancing,signal:.unknown),.playing)
        XCTAssertEqual(LiveTrackClockEvidence.transport(Array(advancing.prefix(2)),signal:.unknown),.unknown)
        XCTAssertEqual(LiveTrackClockEvidence.transport(Array(advancing.prefix(2)),signal:.present),.playing)
        XCTAssertEqual(LiveTrackClockEvidence.transport([sample(20,180,1),sample(21.5,180,2.5),sample(23,180,4)],signal:.present),.unknown)
        XCTAssertEqual(LiveTrackClockEvidence.transport([sample(20,180,1),sample(21.5,178.5,2.5),sample(45,155,4)],signal:.unknown),.unknown)
        XCTAssertEqual(LiveTrackClockEvidence.transport([sample(20,180,1),sample(21.5,178.5,2.5),sample(23,177,4,"other")],signal:.unknown),.unknown)
        XCTAssertEqual(LiveTrackClockEvidence.transport([sample(20,180,1),sample(21.5,178.5,2.5),sample(23,177,16)],signal:.unknown),.unknown)
        let staticClocks=[sample(20,180,1),sample(20,180,2.5),sample(20,180,4)]
        XCTAssertEqual(LiveTrackClockEvidence.transport(staticClocks,signal:.unknown),.unknown)
        XCTAssertEqual(LiveTrackClockEvidence.transport(staticClocks,signal:.unknown,otherFrameMoving:true),.stopped)
        XCTAssertEqual(LiveTrackClockEvidence.transport(staticClocks,signal:.quiet),.stopped)
    }
    func testFastPathNeedsTwoFreshAdvancingClockFramesAndActualControl() {
        func frame(_ time:Double,_ wall:Double,_ button:LiveVisualSample.Button = .active,
                   _ verified:Bool=true,_ id:String="db:1")->LiveVisualSample {
            .init(identity:id,empty:false,seconds:time,wallTime:wall,button:button,controlVerified:verified)
        }
        XCTAssertTrue(LivePlaybackEvidence.fastPlaying([frame(20,1),frame(21.5,2.5)]))
        XCTAssertFalse(LivePlaybackEvidence.fastPlaying([frame(20,1),frame(20,2.5)]))
        XCTAssertFalse(LivePlaybackEvidence.fastPlaying([frame(20,1),frame(22,15)]))
        XCTAssertFalse(LivePlaybackEvidence.fastPlaying([frame(20,1),frame(21.5,2.5,.inactive)]))
        XCTAssertFalse(LivePlaybackEvidence.fastPlaying([frame(20,1),frame(21.5,2.5,.active,false)]))
        XCTAssertFalse(LivePlaybackEvidence.fastPlaying([frame(20,1),frame(21.5,2.5,.active,true,"db:2")]))
        XCTAssertFalse(LivePlaybackEvidence.fastPlaying([frame(20,1),frame(35,2.5)]))
    }
    func testWholeRectangularControlsRejectPlainColorAndWrongGlyph() {
        let w=64,h=48,background=LiveVisualRGB(45,45,45),blue=LiveVisualRGB(8,120,180),
            black=LiveVisualRGB(8,8,8),white=LiveVisualRGB(220,220,220)
        func grid(_ paint:LiveVisualRGB,_ glyph:(Int,Int)->Bool)->[LiveVisualRGB] {
            (0..<w*h).map { i in
                let x=i%w,y=i/w
                if glyph(x,y) { return white }
                return (9...54).contains(x) && (9...38).contains(y) ? paint : background
            }
        }
        let play=grid(blue) { x,y in (26...37).contains(x) && abs(y-24)<=7-(x-26)*6/11 }
        let previous=grid(black) { x,y in
            ((23...25).contains(x) && abs(y-24)<=7) ||
            ((28...39).contains(x) && abs(y-24)<=(x-28)*7/11)
        }
        XCTAssertTrue(LivePlaybackEvidence.rectangularControl(play,width:w,height:h,preceding:false))
        XCTAssertTrue(LivePlaybackEvidence.rectangularControl(previous,width:w,height:h,preceding:true))
        XCTAssertFalse(LivePlaybackEvidence.rectangularControl(grid(blue){_,_ in false},width:w,height:h,preceding:false))
        XCTAssertFalse(LivePlaybackEvidence.rectangularControl(Array(repeating:blue,count:w*h),width:w,height:h,preceding:false))
        XCTAssertFalse(LivePlaybackEvidence.rectangularControl(previous,width:w,height:h,preceding:false))
    }
    func testStockBluePlayWithDarkPreviousDespiteClippedDeckAccent() {
        let blue=LiveVisualRGB(8,120,180),black=LiveVisualRGB(12,12,12),
            gray=LiveVisualRGB(210,210,210),red=LiveVisualRGB(220,30,45)
        let clipped=Array(repeating:gray,count:60)+Array(repeating:blue,count:40)
        let dark=Array(repeating:black,count:100),filled=Array(repeating:blue,count:100)
        XCTAssertEqual(LivePlaybackEvidence.pairedButtonColor(interior:filled,accent:clipped,previous:dark),.active)
        XCTAssertEqual(LivePlaybackEvidence.pairedButtonColor(interior:dark,accent:clipped,previous:dark),.inactive)
        XCTAssertEqual(LivePlaybackEvidence.pairedButtonColor(interior:filled,accent:clipped,previous:filled),.unknown)
        XCTAssertEqual(LivePlaybackEvidence.pairedButtonColor(interior:Array(repeating:red,count:100),accent:clipped,previous:dark),.unknown)
        XCTAssertEqual(LivePlaybackEvidence.pairedButtonColor(interior:Array(repeating:blue,count:60)+Array(repeating:black,count:40),accent:clipped,previous:dark),.unknown)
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
    func testSoftwareMixerOutputNeedsVerifiedRouteAndThreeFreshSamples() {
        func samples(_ route:LiveMixerSample.Route,_ verified:Bool,_ signal:Bool,
                     interval:Double=2)->[LiveMixerSample] {
            (0..<3).map { .init(identity:"db:1",wallTime:Double($0)*interval,
                                 route:route,softwareMixerVerified:verified,signalPresent:signal) }
        }
        XCTAssertEqual(LivePlaybackEvidence.output(samples(.closed,true,true)),.silent)
        XCTAssertEqual(LivePlaybackEvidence.output(samples(.open,true,true)),.audible)
        XCTAssertEqual(LivePlaybackEvidence.output(samples(.open,true,false)),.unknown)
        XCTAssertEqual(LivePlaybackEvidence.output(samples(.unknown,true,true)),.unknown)
        XCTAssertEqual(LivePlaybackEvidence.output(samples(.closed,false,true)),.unknown)
        XCTAssertEqual(LivePlaybackEvidence.output(samples(.open,false,true)),.unknown)
        XCTAssertEqual(LivePlaybackEvidence.output(samples(.open,true,true,interval:12)),.unknown)
    }
    func testMixerGeometryRequiresActualCalibrationAndDistinctSlider() {
        let rail=CGRect(x:100,y:20,width:4,height:100)
        let minimum=CGRect(x:92,y:114,width:20,height:8)
        let maximum=CGRect(x:92,y:18,width:20,height:8)
        let nearMinimum=CGRect(x:92,y:112.7,width:20,height:8)
        func read(_ knob:CGRect,_ calibrated:Bool=true,_ ticks:Int=8)->LiveMixerGeometry.Position {
            LiveMixerGeometry.position(rail:rail,knob:knob,axis:.vertical,minimum:118,maximum:22,
                                       verifiedCalibration:calibrated,independentTickCount:ticks)
        }
        XCTAssertEqual(read(minimum),.minimum)
        XCTAssertEqual(read(maximum),.maximum)
        XCTAssertEqual(read(nearMinimum),.unknown)
        XCTAssertEqual(read(minimum,false),.unknown)
        XCTAssertEqual(read(minimum,true,2),.unknown)
        XCTAssertEqual(read(minimum.offsetBy(dx:15,dy:0)),.unknown)
        XCTAssertEqual(read(CGRect(x:92,y:65,width:20,height:8)),.interior)
        XCTAssertEqual(LiveMixerGeometry.route(softwareMixerVerified:false,bothChannelsVerified:true,
                                               channel:.minimum,crossfader:.closed),.unknown)
        XCTAssertEqual(LiveMixerGeometry.route(softwareMixerVerified:true,bothChannelsVerified:false,
                                               channel:.minimum,crossfader:.closed),.unknown)
        XCTAssertEqual(LiveMixerGeometry.route(softwareMixerVerified:true,bothChannelsVerified:true,
                                               channel:.minimum,crossfader:.unknown),.closed)
        XCTAssertEqual(LiveMixerGeometry.route(softwareMixerVerified:true,bothChannelsVerified:true,
                                               channel:.interior,crossfader:.unknown),.unknown)
        XCTAssertEqual(LiveMixerGeometry.route(softwareMixerVerified:true,bothChannelsVerified:true,
                                               channel:.interior,crossfader:.open),.open)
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
    func testPreviousGlyphIsDistinctFromPlayAndSolidRectangle() {
        let dark=LiveVisualRGB(20,20,20),light=LiveVisualRGB(210,210,210)
        let w=24,h=24
        func grid(_ f:(Int,Int)->Bool)->[LiveVisualRGB] {
            (0..<w*h).map{ i in f(i%w,i/w) ? light : dark }
        }
        let previous=grid { x,y in
            ((6...8).contains(x) && abs(y-12)<=6) ||
            ((10...17).contains(x) && abs(y-12)<=(x-10)*5/7)
        }
        XCTAssertTrue(LivePlaybackEvidence.previousGlyph(previous,width:w,height:h))
        XCTAssertFalse(LivePlaybackEvidence.previousGlyph(grid{ x,y in (6...17).contains(x) && (6...18).contains(y) },width:w,height:h))
        XCTAssertFalse(LivePlaybackEvidence.previousGlyph(grid{ x,y in x>=7 && x<=16 && abs(y-12)<=5-(x-7)/2 },width:w,height:h))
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

final class LiveReferenceTrackerTests:XCTestCase {
    private func deck(_ number:Int,_ id:String?=nil,_ state:LiveVisualTransport = .unknown,empty:Bool=false)->LiveReferenceTracker.Observation {
        .init(number:number,identity:id,emptyVerified:empty,transport:state)
    }
    func testCandidateChurnPausedAndOverlapOnlySwitchesAfterStop() {
        var t=LiveReferenceTracker()
        XCTAssertNil(t.choose([deck(1,empty:true),deck(2,empty:true)]))
        XCTAssertNil(t.choose([deck(1,"A",.stopped),deck(2,empty:true)]))
        XCTAssertEqual(t.choose([deck(1,"A",.playing),deck(2,empty:true)])?.number,1)
        for id in ["B","C","D"] {
            XCTAssertEqual(t.choose([deck(1,"A",.playing),deck(2,id,.stopped)])?.number,1)
            XCTAssertEqual(t.choose([deck(1,"A",.playing),deck(2,id)])?.number,1)
        }
        XCTAssertEqual(t.choose([deck(1,"A",.playing),deck(2,"D",.playing)])?.number,1)
        XCTAssertEqual(t.choose([deck(1,"A",.playing),deck(2,"D",.playing)])?.number,1)
        // Missing transport does not prove old deck stopped.
        XCTAssertNil(t.choose([deck(1,"A"),deck(2,"D",.playing)]))
        XCTAssertEqual(t.choose([deck(1,"A",.stopped),deck(2,"D",.playing)])?.number,2)
        XCTAssertEqual(t.choose([deck(1,"A",.playing),deck(2,"D",.playing)])?.number,2)
        XCTAssertEqual(t.choose([deck(1,"A",.playing),deck(2,empty:true)])?.number,1)
    }
    func testExactOfflineReferenceSurvivesClockDropoutsAndOnlyHandoffSwitches() {
        var t=LiveReferenceTracker()
        XCTAssertNil(t.choose([deck(1,"db:A"),deck(2,empty:true)],currentSessionVerified:true))
        XCTAssertEqual(t.choose([deck(1,"db:A",.playing),deck(2,empty:true)],currentSessionVerified:true)?.reason,.playing)
        for _ in 0..<4 {
            let retained=t.choose([deck(1,"db:A"),deck(2,empty:true)],currentSessionVerified:true)
            XCTAssertEqual(retained?.identity,"db:A")
            XCTAssertEqual(retained?.reason,.retainedReference)
        }
        // Loading, or even cueing, the opposite side without proof the
        // original stopped cannot cause an automatic handoff.
        XCTAssertEqual(t.choose([deck(1,"db:A"),deck(2,"db:B")],currentSessionVerified:true)?.identity,"db:A")
        XCTAssertEqual(t.choose([deck(1,"db:A"),deck(2,"db:B",.playing)],currentSessionVerified:true)?.reason,.retainedReference)
        XCTAssertEqual(t.choose([deck(1,"db:A",.stopped),deck(2,"db:B",.playing)],currentSessionVerified:true)?.identity,"db:B")
        XCTAssertEqual(t.choose([deck(1,"db:C"),deck(2,"db:B")],currentSessionVerified:true)?.identity,"db:B")
        // Replacing the reference with another load cannot inherit evidence.
        XCTAssertNil(t.choose([deck(1,"db:C"),deck(2,"db:D")],currentSessionVerified:true))
        XCTAssertNil(t.choose([deck(1,"db:C"),deck(2,"db:B")],currentSessionVerified:true))
        t.reset()
        XCTAssertNil(t.choose([deck(1,"db:A"),deck(2,empty:true)],currentSessionVerified:true))
    }
    func testLoadedRowsNeverInventPlaybackEvenWithRecordedOrder() {
        var t=LiveReferenceTracker()
        let both=[deck(1,"db:old"),deck(2,"db:new")]
        XCTAssertNil(t.choose(both,currentSessionVerified:true,recordedLastLoaded:2))
        XCTAssertNil(t.choose([deck(1,"db:old"),deck(2,empty:true)],currentSessionVerified:true,recordedLastLoaded:1))
        XCTAssertNil(t.choose([deck(1,"db:old",.playing),deck(2,"db:new")]))
        XCTAssertNil(t.choose([deck(1,"db:old",.playing),deck(2,"db:new",.playing)]))
        XCTAssertEqual(t.choose(both,manual:1,currentSessionVerified:true,recordedLastLoaded:2)?.reason,.manual)
    }
    func testUnknownTransportOrBothPausedWaitAndResetClearsEstablishedDeck() {
        var t=LiveReferenceTracker()
        XCTAssertEqual(t.choose([deck(1,"A",.playing),deck(2,"B",.stopped)])?.number,1)
        XCTAssertNil(t.choose([deck(1,"A"),deck(2,"B")]))
        XCTAssertNil(t.choose([deck(1,"A",.stopped),deck(2,"B",.stopped)]))
        XCTAssertEqual(t.choose([deck(1,"A",.playing),deck(2,"B",.playing)])?.number,1)
        t.reset()
        XCTAssertNil(t.choose([deck(1,"A",.playing),deck(2,"B",.playing)]))
    }
    func testQuietMeterCannotStealAnAudibleReference() {
        var t=LiveReferenceTracker()
        func obs(_ n:Int,_ output:LiveVisualOutput,_ signal:LiveChannelSignal)->LiveReferenceTracker.Observation {
            .init(number:n,identity:"track\(n)",emptyVerified:false,transport:.playing,output:output,channelSignal:signal)
        }
        XCTAssertEqual(t.choose([obs(1,.audible,.present),obs(2,.silent,.present)])?.number,1)
        XCTAssertEqual(t.choose([obs(1,.audible,.quiet),obs(2,.unknown,.present)])?.number,1)
        XCTAssertEqual(t.choose([obs(1,.audible,.quiet),obs(2,.audible,.present)])?.number,1)
        XCTAssertEqual(t.choose([obs(1,.silent,.present),obs(2,.audible,.unknown)])?.number,2)
        t.reset()
        XCTAssertNil(t.choose([obs(1,.audible,.quiet),obs(2,.audible,.present)]))
    }
    func testObservedSoftwareOutputCanHandoffWhileBothTransportsRun() {
        var t=LiveReferenceTracker()
        func mixer(_ n:Int,_ id:String,_ output:LiveVisualOutput)->LiveReferenceTracker.Observation {
            .init(number:n,identity:id,emptyVerified:false,transport:.playing,output:output)
        }
        XCTAssertEqual(t.choose([mixer(1,"A",.audible),mixer(2,"B",.silent)])?.reason,.audible)
        XCTAssertEqual(t.choose([mixer(1,"A",.audible),mixer(2,"B",.audible)])?.number,1)
        XCTAssertEqual(t.choose([mixer(1,"A",.unknown),mixer(2,"B",.audible)])?.number,1)
        XCTAssertNil(t.choose([mixer(1,"A",.silent),mixer(2,"B",.unknown)]))
        XCTAssertEqual(t.choose([mixer(1,"A",.silent),mixer(2,"B",.audible)])?.number,2)
        XCTAssertEqual(t.choose([mixer(1,"A",.audible),mixer(2,"B",.audible)])?.number,2)
    }
}

final class HardwareSessionRecognitionTests:XCTestCase {
    private func event(_ deck:Int,_ id:String,_ mark:Bool,_ motion:LiveVisualTransport = .unknown,
                       meter:LiveChannelSignal = .unknown,route:LiveVisualOutput = .unknown,
                       hardware:Bool=true)->LiveReferenceTracker.Observation {
        .init(number:deck,identity:id,emptyVerified:false,transport:motion,output:route,
              channelSignal:meter,recordedPlayed:mark,s11Recorded:hardware)
    }
    private func empty(_ deck:Int)->LiveReferenceTracker.Observation {
        .init(number:deck,identity:nil,emptyVerified:true,transport:.stopped)
    }
    func testHardwareFreshMarkNotMereLoadSelectsFastAndNeverClaimsOutput() {
        var tracker=LiveReferenceTracker()
        XCTAssertNil(tracker.choose([event(1,"db:1",false),empty(2)],currentSessionVerified:true,recordedLastLoaded:1))
        XCTAssertEqual(tracker.choose([event(1,"db:1",true),empty(2)],currentSessionVerified:true)?.reason,.recordedPlay)
        for n in 2...4 {
            // Hardware cue/audition, both actual timers/meter indicators may
            // advance; the standby candidate is not the recommendation basis.
            XCTAssertEqual(tracker.choose([event(1,"db:1",true,.playing,meter:.present),
                                          event(2,"db:\(n)",false,.playing,meter:.present)],currentSessionVerified:true)?.identity,"db:1")
        }
        // Same exact event acquires a played marker during overlap.
        let after=tracker.choose([event(1,"db:1",true,.playing,meter:.present),
                                  event(2,"db:4",true,.playing,meter:.present)],currentSessionVerified:true)
        XCTAssertEqual(after?.identity,"db:4");XCTAssertEqual(after?.reason,.recordedPlay)
        // Clock jumps/occlusions don't erase the current playback-history reference.
        XCTAssertEqual(tracker.choose([event(1,"db:5",false,.playing,meter:.present),
                                      event(2,"db:4",true)],currentSessionVerified:true)?.identity,"db:4")
        XCTAssertEqual(tracker.choose([event(1,"db:6",true),event(2,"db:4",true)],currentSessionVerified:true)?.identity,"db:6")
    }
    func testUnverifiedOfflineMarkersAndAmbiguousHardwareStartupWait() {
        var tracker=LiveReferenceTracker()
        XCTAssertNil(tracker.choose([event(1,"db:a",true,hardware:false),empty(2)],currentSessionVerified:true))
        XCTAssertNil(tracker.choose([event(1,"db:a",true),event(2,"db:b",true)],currentSessionVerified:true,recordedLastLoaded:2))
        XCTAssertNil(tracker.choose([event(1,"db:c",true),event(2,"db:d",true)],currentSessionVerified:true,recordedLastLoaded:2))
        tracker.reset()
        XCTAssertNil(tracker.choose([event(1,"db:e",true),empty(2)],currentSessionVerified:false))
    }
    func testKnownS11OutputRoutesOutrankNewPlayedMarker() {
        var tracker=LiveReferenceTracker()
        XCTAssertEqual(tracker.choose([event(1,"db:a",true,.playing,route:.audible),
                                     event(2,"db:b",false,.playing,route:.silent)],currentSessionVerified:true)?.reason,.audible)
        XCTAssertEqual(tracker.choose([event(1,"db:a",true,.playing,route:.audible),
                                     event(2,"db:b",true,.playing,route:.silent)],currentSessionVerified:true)?.identity,"db:a")
        // Real handoff may occur while both transports still rotate.
        XCTAssertEqual(tracker.choose([event(1,"db:a",true,.playing,route:.silent),
                                     event(2,"db:b",true,.playing,route:.audible)],currentSessionVerified:true)?.identity,"db:b")
    }
    func testClockPointerAndLiveBPMGeometry() {
        let a=LiveTrackClockEvidence.Token(seconds:20.1,rect:CGRect(x:0.393,y:0.854,width:0.054,height:0.016))
        let b=LiveTrackClockEvidence.Token(seconds:179.9,rect:CGRect(x:0.393,y:0.834,width:0.054,height:0.016))
        let pair=LiveTrackClockEvidence.locate([a,b],deck:1)!
        let rest=LiveTrackClockEvidence.Token(seconds:171.4,rect:b.rect)
        XCTAssertEqual(LiveTrackClockEvidence.recoverPartial([rest],prior:pair)?.elapsed ?? -1,28.6,accuracy:0.001)
        XCTAssertNil(LiveTrackClockEvidence.recoverPartial([.init(seconds:20,rect:CGRect(x:0.42,y:0.844,width:0.054,height:0.016))],prior:pair))
        XCTAssertEqual(LiveTrackClockEvidence.liveTempo(["128.3","+6.9%","±16","BPM"]),128.3)
        XCTAssertNil(LiveTrackClockEvidence.liveTempo(["128.3","120.0"]))
        XCTAssertNil(LiveTrackClockEvidence.liveTempo(["+6.9%","±16"]))
    }
}
