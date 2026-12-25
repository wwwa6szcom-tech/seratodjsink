import AppKit
import CoreGraphics
import CoreImage
import Foundation
import ScreenCaptureKit
import Vision
import ShadyCore

/// Explicitly opt-in, conservative visual fallback for calibrated vertical, horizontal
/// and extended two-deck layouts of 4.0.0. No frames persist, no screen coordinates are used
/// for actions, and no screenshot is transmitted to a model/server.
actor LiveVisionObserver {
    private struct Seen {
        let title:String
        let artist:String
        let seconds:Double?
        let button:LiveVisualSample.Button
        let controlVerified:Bool
        let empty:Bool
        let bpm:Double?
        var identity:String { empty ? "" : title+"|"+artist }
    }
    private struct Word {
        let content:String
        let rect:CGRect
    }
    private var samples:[Int:[LiveVisualSample]]=[:]
    private var offlineSamples:[Int:[LiveVisualSample]]=[:]
    private var lastWindow:CGWindowID?
    private var lastLayout:LiveVisualLayout?
    private var headers:[Int:(identity:String,empty:Bool,count:Int,stamp:Double)]=[:]
    private var lastAnchor:LayoutAnchor?
    private var databaseSessionID:Int64?
    private var lastTransportAnchorAttempt:Double?
    private var lastFrameSize:CGSize?
    private var transportCaptureWidth=1920.0
    private var transportDiagnostic=""
    private var lastAnchorDiagnostic=""
    private var raster:TopRaster?
    private var clockBounds:[Int:CGRect]=[:]
    private var clockSamples:[Int:[LiveTrackClockEvidence.Sample]]=[:]
    private var clockMode:LiveVisualLayout?
    private var clockModeProbe:Double?
    private var clockGeometryProven=false
    private var clockBoundsAt:[Int:Double]=[:]
    private var tempoSamples:[Int:(identity:String,value:Double,stamp:Double,count:Int)]=[:]
    private var tempoProbeAt:Double?

    private var meterState:[Int:(identity:String,mode:LiveVisualLayout,signal:LiveChannelSignal,stamp:Double,count:Int)]=[:]
    /// Decode once per frame using explicit byte order and color space.
    /// Pixel sampling is in top-origin CGImage coordinates, never screen
    /// coordinates; no repeated CoreGraphics crop/decode on every probe.
    private struct TopRaster {
        let bytes:[UInt8]
        let width:Int,height:Int,fullHeight:Int
        private static let rowTopFirst:Bool? = {
            // Validate runtime bitmap orientation and channel order once
            // using a synthetic 2×2 red-top/blue-bottom image. This catches
            // an inverted buffer or implicit native-endian channel order.
            let pattern:[UInt8]=[255,0,0,255, 255,0,0,255, 0,0,255,255, 0,0,255,255]
            let info=CGBitmapInfo(rawValue:CGImageAlphaInfo.premultipliedLast.rawValue | CGBitmapInfo.byteOrder32Big.rawValue)
            let space=CGColorSpace(name:CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB()
            guard let provider=CGDataProvider(data:Data(pattern) as CFData),
                  let image=CGImage(width:2,height:2,bitsPerComponent:8,bitsPerPixel:32,bytesPerRow:8,
                    space:space,bitmapInfo:info,provider:provider,decode:nil,shouldInterpolate:false,intent:.defaultIntent)
            else { return nil }
            var output=[UInt8](repeating:0,count:16)
            let drawn=output.withUnsafeMutableBytes { p -> Bool in
                guard let context=CGContext(data:p.baseAddress,width:2,height:2,bitsPerComponent:8,
                    bytesPerRow:8,space:space,bitmapInfo:info.rawValue) else { return false }
                context.interpolationQuality = .none
                context.draw(image,in:CGRect(x:0,y:0,width:2,height:2));return true
            }
            guard drawn else { return nil }
            if output[0]>220,output[2]<30,output[8]<30,output[10]>220 { return true }
            if output[0]<30,output[2]>220,output[8]>220,output[10]<30 { return false }
            return nil
        }()
        init?(_ image:CGImage) {
            width=image.width;fullHeight=image.height;height=Int(Double(image.height)*0.38)
            guard Self.rowTopFirst != nil,width>0,width<=4096,height>0,
                  let top=image.cropping(to:CGRect(x:0,y:0,width:width,height:height)) else { return nil }
            var data=[UInt8](repeating:0,count:width*height*4)
            let w=width,h=height
            let ok=data.withUnsafeMutableBytes { p -> Bool in
                guard let context=CGContext(data:p.baseAddress,width:w,height:h,bitsPerComponent:8,
                    bytesPerRow:w*4,space:CGColorSpace(name:CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB(),
                    bitmapInfo:CGImageAlphaInfo.premultipliedLast.rawValue | CGBitmapInfo.byteOrder32Big.rawValue) else { return false }
                context.draw(top,in:CGRect(x:0,y:0,width:w,height:h));return true
            }
            guard ok else { return nil };bytes=data
        }
        func grid(x:CGFloat,y:CGFloat,halfWidth:CGFloat,halfHeight:CGFloat,w:Int,h:Int)->[LiveVisualRGB]? {
            let x0=(x-halfWidth)*CGFloat(width),x1=(x+halfWidth)*CGFloat(width)
            let y0=(1-y-halfHeight)*CGFloat(fullHeight),y1=(1-y+halfHeight)*CGFloat(fullHeight)
            guard x0>=0,x1<CGFloat(width),y0>=0,y1<=CGFloat(height),w>0,h>0 else { return nil }
            var result:[LiveVisualRGB]=[];result.reserveCapacity(w*h)
            for row in 0..<h {
                let topY=Int(y0+(CGFloat(row)+0.5)*(y1-y0)/CGFloat(h))
                let py=Self.rowTopFirst == true ? topY : height-1-topY
                for col in 0..<w {
                    let px=Int(x0+(CGFloat(col)+0.5)*(x1-x0)/CGFloat(w))
                    let i=(py*width+px)*4
                    result.append(.init(Int(bytes[i]),Int(bytes[i+1]),Int(bytes[i+2])))
                }
            }
            return result
        }
    }
    private let contrastContext=CIContext(options:nil)
    func reset() {
        samples=[:];offlineSamples=[:];meterState=[:];clockBounds=[:];clockSamples=[:];clockMode=nil;clockModeProbe=nil;clockGeometryProven=false;clockBoundsAt=[:];tempoSamples=[:];tempoProbeAt=nil;headers=[:];lastWindow=nil;lastLayout=nil;lastAnchor=nil
        databaseSessionID=nil;lastTransportAnchorAttempt=nil;lastFrameSize=nil;transportCaptureWidth=1920;transportDiagnostic="";lastAnchorDiagnostic="";raster=nil
    }

    @available(macOS 14.0,*)
    func observe(database:LiveDeckReport?=nil) async -> LiveDeckReport {
        guard let running=LiveAX.runningSerato() else {
            reset();return .unavailable("未检测到 Serato / Serato unavailable")
        }
        let session=running.session
        func unavailable(_ message:String)->LiveDeckReport {
            .unavailable(message,session:session)
        }
        guard CGPreflightScreenCaptureAccess(),running.version=="4.0.0" else {
            reset();return unavailable("屏幕识别仅支持已授权的 Serato 4.0.0 双唱盘布局 / Visual layout not supported")
        }
        let exactDatabase:LiveDeckReport? = database.flatMap { value in
            value.databaseVerified && value.session==session ? value : nil
        }
        if database != nil && exactDatabase==nil { reset();return unavailable("当前唱盘会话待验证 / Deck session unverified") }
        if databaseSessionID != exactDatabase?.databaseSessionID {
            samples=[:];offlineSamples=[:];meterState=[:];clockSamples=[:];clockBounds=[:];clockMode=nil;clockGeometryProven=false;clockBoundsAt=[:];tempoSamples=[:];tempoProbeAt=nil;headers=[:];databaseSessionID=exactDatabase?.databaseSessionID
        }
        do {
            let content=try await SCShareableContent.excludingDesktopWindows(true,onScreenWindowsOnly:true)
            let windows=content.windows.filter {
                $0.owningApplication?.processID==running.app.processIdentifier
                    && $0.frame.width>=950 && $0.frame.height>=560
                    && (($0.title ?? "").isEmpty || ($0.title ?? "").lowercased().contains("serato dj pro"))
            }
            guard windows.count==1,let w=windows.first else {
                reset();return unavailable("无法唯一确认 Serato 双唱盘窗口 / No unique Serato window")
            }
            if lastWindow != w.windowID {
                reset();lastWindow=w.windowID;databaseSessionID=exactDatabase?.databaseSessionID
            }
            let filter=SCContentFilter(desktopIndependentWindow:w)
            let config=SCStreamConfiguration()
            // The exact DB path needs only the centered control glyphs,
            // never title OCR. Try 1920px first. If the actual control
            // shapes cannot be verified at that scale, switch to the
            // native calibration resolution for subsequent captures.
            // SCContentFilter owns the actual captured content geometry.
            // Window frame may include framing that the shadow-free stream
            // removes, causing a distorted/letterboxed pixel map.
            let rect=filter.contentRect
            let size=rect.width>=500 && rect.height>=300 ? rect.size : w.frame.size
            let nativeScale=max(1,min(2,Double(filter.pointPixelScale)))
            let scale=min(nativeScale,(exactDatabase == nil ? 2880.0 : transportCaptureWidth)/Double(size.width))
            config.width=Int(Double(size.width)*scale)
            config.height=Int(Double(size.height)*scale)
            config.scalesToFit=true
            if #available(macOS 15.0,*) { config.preservesAspectRatio=true }
            config.showsCursor=false
            config.capturesAudio=false
            config.ignoreShadowsSingleWindow=true
            let image=try await SCScreenshotManager.captureImage(contentFilter:filter,configuration:config)
            let captureTime=ProcessInfo.processInfo.systemUptime
            guard LiveTrackClockEvidence.captureGeometry(points:size,pixels:CGSize(width:CGFloat(image.width),height:CGFloat(image.height))) else {
                reset();return unavailable("画面尺寸不匹配 · \(image.width)×\(image.height) / \(Int(size.width))×\(Int(size.height))pt")
            }
            raster=TopRaster(image)
            defer { raster=nil }
            transportDiagnostic="\(image.width)×\(image.height) / \(Int(size.width))×\(Int(size.height))pt · RGB \(raster == nil ? "未验证" : "已验证")"
            if let db=exactDatabase {
                guard LiveAX.runningSerato()?.session==session else {
                    reset();return unavailable("Serato 会话已变化 / Serato session changed")
                }
                return transportOnly(db,image:image,wallTime:captureTime)
            }
            let request=VNRecognizeTextRequest()
            request.recognitionLevel = .accurate
            request.recognitionLanguages=["en-US","zh-Hans"]
            request.usesLanguageCorrection=false
            // Feed Vision only the upper deck/toolbar crop, never the library.
            // Explicitly map cropped bounding boxes back to the source coordinates.
            let cropHeight=Int(Double(image.height)*0.36)
            guard cropHeight>0,let top=image.cropping(to:CGRect(x:0,y:0,width:CGFloat(image.width),height:CGFloat(cropHeight))) else {
                reset();return unavailable("屏幕裁剪无效 / Visual layout unavailable")
            }
            let fraction=CGFloat(cropHeight)/CGFloat(image.height)
            try VNImageRequestHandler(cgImage:top,options:[:]).perform([request])
            let words=(request.results ?? []).compactMap { result -> Word? in
                guard let first=result.topCandidates(1).first,first.confidence>=0.82 else { return nil }
                let r=result.boundingBox
                return .init(content:first.string.trimmingCharacters(in:.whitespacesAndNewlines),rect:CGRect(x:r.minX,y:1-fraction+r.minY*fraction,width:r.width,height:r.height*fraction))
            }
            // Independently localize actual transport controls; neither a
            // small decorative logo nor OCR of both dim SYNC labels is mandatory.
            let initialAnchor=layout(words)
            var anchor=initialAnchor
            var detail=""
            if anchor == nil {
                let localized=localizedLayout(image)
                anchor=localized.0;detail=localized.1
            }
            if anchor == nil { anchor=pixelLayout(image,words:words) }
            guard let anchor else {
                samples=[:];headers=[:];lastAnchor=nil
                return unavailable("双唱盘布局待验证：\(detail) · 播放控件待定位 / Layout controls unverified")
            }
            if lastLayout != anchor.mode { samples=[:];lastLayout=anchor.mode }
            lastAnchor=anchor
            let left=read(words,image:image,sync:anchor.left,logo:anchor.logo,number:1,layout:anchor.mode,geometry:anchor.leftVerified)
            let right=read(words,image:image,sync:anchor.right,logo:anchor.logo,number:2,layout:anchor.mode,geometry:anchor.rightVerified)
            let d1=consume(left,number:1,wallTime:captureTime)
            let d2=consume(right,number:2,wallTime:captureTime)
            let known=d1.transport != .unknown && d2.transport != .unknown
            let status: String
            if d1.transport == .playing && d2.transport == .playing {
                status="两唱盘均在播放，无法判断主唱盘 / Both decks playing"
            } else if d1.knownHeader || d2.knownHeader {
                status="\(anchor.mode.chinese)双唱盘 · 歌曲状态独立识别 / \(anchor.mode.rawValue) deck headers observed"
            } else {
                status="\(anchor.mode.chinese)布局已定位，正在确认歌曲标题 / Confirming deck headers"
            }
            return .init(decks:[d1,d2],status:status,capability:known,session:session)

        } catch {
            samples=[:];headers=[:];lastAnchor=nil;return unavailable("屏幕读取未验证 / Visual observation unavailable")
        }
    }

    /// Exact DB row identities are authenticated by the caller immediately
    /// before and after this capture. No title/duration OCR or inference from
    /// load order: three recent samples of two positively identified control
    /// glyphs and the current accent-relative color establish transport.
    private func transportOnly(_ database:LiveDeckReport,image:CGImage,wallTime:Double)->LiveDeckReport {
        let frame=CGSize(width:CGFloat(image.width),height:CGFloat(image.height))
        if lastFrameSize != frame {
            samples=[:];offlineSamples=[:];meterState=[:];clockBounds=[:];clockSamples=[:];clockMode=nil;clockModeProbe=nil;clockGeometryProven=false;clockBoundsAt=[:];tempoSamples=[:];tempoProbeAt=nil;lastAnchor=nil;lastLayout=nil;lastTransportAnchorAttempt=nil;lastFrameSize=frame
        }
        // Software-only playback uses the actual Play/Pause controls, not
        // a DVS platter-clock requirement. A direct visual reading is cheap
        // and independent of rotating/pointer-occluded clock text.
        let softwareOnly=database.decks.contains(where:{$0.isLoadedVerified}) &&
            database.decks.allSatisfy({$0.isEmptyVerified || ($0.isLoadedVerified && $0.offlineRecorded)})
        // In the verified software-only session, measure the two actual
        // segmented channel meters FIRST. Do not require platen OCR or
        // Play/SYNC localization to corroborate independently proven signal.
        // A single unique layout and independent consecutive readings are
        // still necessary. Never claim a physical mixer route from meters.
        let softwareMeters=softwareOnly ? channelSignals(database,wallTime:wallTime,softwareOnly:true) : nil
        if let rows=softwareMeters,rows.allSatisfy({$0.isEmptyVerified || $0.channelSignal != .unknown}),
           rows.contains(where:{$0.channelSignal == .present}) {
            let details=rows.map { "D\($0.number) "+($0.channelSignal == .present ? "有信号" : "静音") }.joined(separator:" · ")
            return .init(decks:rows,status:"双盘电平已确认 · "+details+" / Independent deck signals verified",
                         capability:true,session:database.session,databaseSessionID:database.databaseSessionID,
                         lastLoadedNumber:database.lastLoadedNumber)
        }
        var offlineReport:LiveDeckReport?
        if softwareOnly {
            if let observed=offlineControls(database,image:image,wallTime:wallTime,preMetered:softwareMeters) {
                let confirmed=observed.decks.allSatisfy{$0.isEmptyVerified || $0.transport != .unknown}
                if confirmed { return observed }
                offlineReport=observed
            }
        } else { offlineSamples=[:] }
        // Read the actual dual channel LED meters independently of button
        // glyphs. The two-frame result is separate from transport and cannot
        // claim an external mixer's master output is audible.
        // Resolve actual track clocks first. DVS REL/ABS may advance
        // while both software Play controls remain dark. This is the
        // primary independent observation, not a load marker or skin hue.
        observeTrackClocks(database,image:image,wallTime:wallTime)
        // A direct-control pass has already sampled the meters at this exact
        // timestamp. Re-reading them would reset the consecutive-frame count.
        let metered=offlineReport?.decks ?? softwareMeters ?? channelSignals(database,wallTime:wallTime,modeHint:clockMode)
        let moving=positionTransport(metered,wallTime:wallTime).map { row -> LiveDeck in
            guard let control=offlineReport?.decks.first(where:{$0.number==row.number}),
                  control.transport != .unknown else { return row }
            // Positive same-frame clock/control conflict is uncertain.
            if row.transport != .unknown,row.transport != control.transport { return row.withTransport(.unknown) }
            return row.withTransport(control.transport)
        }
        let positioned=applyLiveTempos(moving,image:image,wallTime:wallTime)
        let meterConfirmed=positioned.allSatisfy{$0.isEmptyVerified || $0.channelSignal != .unknown}
        let positionConfirmed=positioned.allSatisfy{$0.isEmptyVerified || $0.transport != .unknown}
        let clockDetail=positioned.map { row in
            "D\(row.number) 时钟 \(clockSamples[row.number]?.count ?? 0)/3"
        }.joined(separator:" · ")
        if positionConfirmed {
            return .init(decks:positioned,status:"唱盘实时位置已确认 · \(clockDetail) / Live deck position verified",
                         capability:true,session:database.session,databaseSessionID:database.databaseSessionID,
                         lastLoadedNumber:database.lastLoadedNumber)
        }
        // On a verified hardware session, playback-history changes already
        // provide a provisional reference. If channel geometry also works,
        // avoid repeatedly searching the transport row; the independent
        // clock and meter samples can enrich (not prove) that reference.
        if meterConfirmed,positioned.contains(where:{$0.s11Recorded && $0.markedPlayed==true}) {
            return .init(decks:positioned,status:"硬件会话 · 唱盘信号已识别 / Hardware session; channel signals observed",
                         capability:true,session:database.session,databaseSessionID:database.databaseSessionID,
                         lastLoadedNumber:database.lastLoadedNumber)
        }
        // Do not run the expensive Play-glyph search while actual clock
        // pairs on every loaded deck are already accumulating. This keeps
        // the capture interval fresh and avoids the old failure loop where
        // repeated localization could starve the three-frame proof.
        if clockGeometryProven,!clockSamples.isEmpty,meterConfirmed,
           positioned.contains(where:{$0.channelSignal == .present}),
           positioned.allSatisfy({$0.isEmptyVerified || clockBounds[$0.number] != nil}) {
            return .init(decks:positioned,status:"实时位置核验中 · \(clockDetail) / Verifying live deck position",
                         capability:meterConfirmed,session:database.session,databaseSessionID:database.databaseSessionID,
                         lastLoadedNumber:database.lastLoadedNumber)
        }
        func geometry(_ anchor:LayoutAnchor)->Bool {
            let offsets=[0.0,-0.004,0.004,-0.008,0.008]
            let parts=[(1,anchor.left),(2,anchor.right)]
            return parts.allSatisfy { number,sync in
                if database.decks.contains(where:{$0.number==number && $0.isEmptyVerified}) { return true }
                return offsets.contains { offset in
                    glyphPair(image,x:sync.midX+CGFloat(anchor.mode.playOffset+offset),y:sync.midY,layout:anchor.mode)
                }
            }
        }
        var anchor=lastAnchor
        // Every cached geometry is corroborated again in the actual frame.
        // Layout changes cannot reuse previous control samples.
        if let cached=anchor,!geometry(cached) {
            anchor=nil;lastAnchor=nil;samples=[:]
        }
        if anchor==nil, lastTransportAnchorAttempt.map({ wallTime-$0>=3 }) ?? true {
            lastTransportAnchorAttempt=wallTime;lastAnchorDiagnostic=""
            // One pixel-only calibration pass. Small mode/SYNC recognition
            // is an infrequent fallback; never run full song-header OCR.
            // A failed calibration yields waiting, not an invented play.
            anchor=calibratedTransportLayout(image,database:database)
            if anchor==nil {
                // OCR only the bounded toolbar/SYNC controls; a known mode
                // can identify the loaded side even if the DB-empty deck's
                // dimmed Play/Previous buttons have no readable glyph.
                let localized=localizedLayout(image)
                anchor=localized.0
                if anchor==nil { lastAnchorDiagnostic=localized.1 }
            }
            if anchor==nil { anchor=pixelLayout(image,words:[],allowOCR:false) }
            if let found=anchor,!geometry(found) { anchor=nil }
            if anchor==nil,transportCaptureWidth<2880,
               !database.decks.contains(where:{$0.s11Recorded && $0.markedPlayed==true}) { transportCaptureWidth=2880 }
        }
        guard let anchor else {
            samples=[:]
            return .init(decks:positioned,status:meterConfirmed ? "双唱盘信号已确认 / Deck channel signals verified" :
                         "实时位置待验证 · \(clockDetail) · \(transportDiagnostic) · \(lastAnchorDiagnostic)",
                         capability:meterConfirmed,session:database.session,databaseSessionID:database.databaseSessionID,
                         lastLoadedNumber:database.lastLoadedNumber)
        }
        if lastLayout != anchor.mode { samples=[:];lastLayout=anchor.mode }
        lastAnchor=anchor
        let rows=positioned.map { row -> LiveDeck in
            if row.transport != .unknown { return row }
            if row.isEmptyVerified { samples[row.number]=nil;return row.withTransport(.stopped) }
            guard row.isLoadedVerified,let identity=row.identity else {
                samples[row.number]=nil;return row.withTransport(.unknown)
            }
            let sync=row.number==1 ? anchor.left : anchor.right
            let state=controlState(image,sync:sync,logo:anchor.logo,number:row.number,layout:anchor.mode)
            // An unlit Play button is not a stopped DVS deck. Require
            // actual static clock evidence (handled above), never infer
            // stopped from the button when no live position is available.
            guard state.verified,state.button == .active else {
                samples[row.number]=nil;return row.withTransport(.unknown)
            }
            var recent=samples[row.number] ?? []
            if let old=recent.last,old.identity != identity || old.button != state.button ||
                !(0.7...5.5).contains(wallTime-old.wallTime) { recent=[] }
            // Only on the first two active frames, OCR the small elapsed
            // platter clock. No song/title OCR. Positive clock motion can
            // shorten confirmation to two frames; all other states keep 3.
            let elapsed=state.button == .active && recent.count<2 ?
                readElapsedClock(image,sync:sync,logo:anchor.logo,number:row.number,layout:anchor.mode) : nil
            let sample=LiveVisualSample(identity:identity,empty:false,seconds:elapsed,wallTime:wallTime,
                                        button:state.button,controlVerified:true)
            recent.append(sample)
            recent=Array(recent.suffix(3));samples[row.number]=recent
            if LivePlaybackEvidence.fastPlaying(recent) { return row.withTransport(.playing) }
            switch LivePlaybackEvidence.transport(recent) {
            case .playing:return row.withTransport(.playing)
            case .stopped:return row.withTransport(.stopped)
            case .unknown:return row.withTransport(.unknown)
            }
        }
        let details=rows.map { row -> String in
            let n=samples[row.number]?.count ?? 0
            let label=row.transport == .playing ? "播放" : row.transport == .stopped ? "停止" : "待验证"
            return "D\(row.number) \(label) \(n)/3"
        }.joined(separator:" · ")
        return .init(decks:rows,status:"\(anchor.mode.chinese) · \(details)",
                     capability:rows.allSatisfy{$0.transport != .unknown || $0.channelSignal != .unknown},session:database.session,
                     databaseSessionID:database.databaseSessionID,lastLoadedNumber:database.lastLoadedNumber)
    }

    private func offlineControls(_ database:LiveDeckReport,image:CGImage,wallTime:Double,preMetered:[LiveDeck]?=nil)->LiveDeckReport? {
        func geometry(_ anchor:LayoutAnchor)->Bool {
            let parts=[(1,anchor.left),(2,anchor.right)]
            return parts.allSatisfy { number,sync in
                if database.decks.contains(where:{$0.number==number && $0.isEmptyVerified}) { return true }
                return [CGFloat(0),-0.004,0.004,-0.008,0.008].contains { offset in
                    glyphPair(image,x:sync.midX+CGFloat(anchor.mode.playOffset)+offset,y:sync.midY,layout:anchor.mode)
                }
            }
        }
        var anchor=lastAnchor
        if let cached=anchor,!geometry(cached) { anchor=nil;lastAnchor=nil;offlineSamples=[:] }
        if anchor==nil,lastTransportAnchorAttempt.map({wallTime-$0>=2}) ?? true {
            lastTransportAnchorAttempt=wallTime
            anchor=calibratedTransportLayout(image,database:database)
            if anchor==nil { anchor=localizedLayout(image).0 }
            if let a=anchor,!geometry(a) { anchor=nil }
            if anchor==nil,transportCaptureWidth<2880 { transportCaptureWidth=2880 }
        }
        guard let anchor else { return nil }
        if lastLayout != anchor.mode { offlineSamples=[:];lastLayout=anchor.mode }
        lastAnchor=anchor
        let metered=preMetered ?? channelSignals(database,wallTime:wallTime,modeHint:anchor.mode,softwareOnly:true)
        let observed=metered.map { row -> LiveDeck in
            if row.isEmptyVerified { offlineSamples[row.number]=nil;return row.withTransport(.stopped) }
            guard row.offlineRecorded,row.isLoadedVerified,let identity=row.identity else { offlineSamples[row.number]=nil;return row }
            let sync=row.number==1 ? anchor.left:anchor.right
            let state=controlState(image,sync:sync,logo:anchor.logo,number:row.number,layout:anchor.mode,offline:true)
            guard state.verified,state.button != .unknown else {
                // Do not interpret an unreadable control as inactive.
                if let old=offlineSamples[row.number]?.last,old.identity != identity || wallTime-old.wallTime>5.5 {
                    offlineSamples[row.number]=nil
                }
                return row
            }
            var recent=offlineSamples[row.number] ?? []
            if let last=recent.last,last.identity != identity || last.button != state.button ||
                !(0.45...5.5).contains(wallTime-last.wallTime) { recent=[] }
            recent.append(.init(identity:identity,empty:false,seconds:nil,wallTime:wallTime,button:state.button,controlVerified:true))
            recent=Array(recent.suffix(2));offlineSamples[row.number]=recent
            switch LivePlaybackEvidence.offlineTransport(recent,signal:row.channelSignal) {
            case .playing:return row.withTransport(.playing)
            case .stopped:return row.withTransport(.stopped)
            case .unknown:return row
            }
        }
        // Once direct controls are confirmed, use small clock crops only
        // periodically for tempo/position corroboration rather than demanding
        // three OCR-readable frames every time a pointer covers the digits.
        if observed.allSatisfy({$0.isEmptyVerified || $0.transport != .unknown}) {
            if tempoProbeAt.map({wallTime-$0>=3}) ?? true { observeTrackClocks(database,image:image,wallTime:wallTime) }
            let timed=applyLiveTempos(observed,image:image,wallTime:wallTime)
            let details=timed.map { "D\($0.number) "+($0.isEmptyVerified ? "空盘" : $0.transport == .playing ? "播放" : "暂停") }.joined(separator:" · ")
            return .init(decks:timed,status:"离线播放控件已确认 · "+details+" / Offline transport verified",capability:true,
                         session:database.session,databaseSessionID:database.databaseSessionID,lastLoadedNumber:database.lastLoadedNumber)
        }
        // Keep valid one-deck evidence even while the other side is still
        // gathering samples. The normal clock path can independently refine it.
        return .init(decks:observed,status:"离线播放控件核验中 / Verifying offline transport",capability:false,
                     session:database.session,databaseSessionID:database.databaseSessionID,lastLoadedNumber:database.lastLoadedNumber)
    }

    private func observeTrackClocks(_ database:LiveDeckReport,image:CGImage,wallTime:Double) {
        var pairs:[Int:LiveTrackClockEvidence.Pair]=[:]
        var fullPairs=Set<Int>()
        var placeholders:[Int:CGRect]=[:]
        let reacquire=clockModeProbe.map{wallTime-$0>=4} ?? true
        for deck in database.decks {
            let number=deck.number
            guard deck.isLoadedVerified,let identity=deck.identity else {
                clockSamples[number]=nil;tempoSamples[number]=nil
                continue
            }
            // A cached clock geometry describes the same layout, but its
            // total duration is valid only for the exact same load event.
            if clockSamples[number]?.last?.identity != identity { clockSamples[number]=nil }
            if let at=clockBoundsAt[number],wallTime-at>8 {
                clockBounds[number]=nil;clockBoundsAt[number]=nil;clockSamples[number]=nil
            }
            let cached=clockBounds[number]
            let broad=CGRect(x:number==1 ? 0.20 : 0.52,y:0.61,width:0.28,height:0.27)
            let mode=clockMode ?? lastLayout ?? .extended
            let center=mode.platterCenter(syncX:number==1 ? mode.syncCenters.left : mode.syncCenters.right,number:number)
            let narrow=CGRect(x:center-0.062,y:broad.minY,width:0.124,height:broad.height).intersection(broad)
            let region=cached.map { $0.insetBy(dx:-0.025,dy:-0.022).intersection(broad) } ?? narrow
            let words=clockWords(image,rect:region)
            if let pair=LiveTrackClockEvidence.locate(words,deck:number,previous:cached) {
                pairs[number]=pair;fullPairs.insert(number)
            } else if let ended=LiveTrackClockEvidence.placeholderBounds(words,deck:number) {
                placeholders[number]=ended;clockSamples[number]=nil
            } else if clockGeometryProven,let last=clockSamples[number]?.last,last.identity==identity,
                      wallTime-last.wallTime<=5.5,
                      let pair=LiveTrackClockEvidence.recoverPartial(words,prior:last.pair) {
                pairs[number]=pair
            } else if cached==nil,reacquire {
                let accurate=clockWords(image,rect:broad,accurate:true)
                if let pair=LiveTrackClockEvidence.locate(accurate,deck:number) {
                    pairs[number]=pair;fullPairs.insert(number)
                } else if let ended=LiveTrackClockEvidence.placeholderBounds(accurate,deck:number) {
                    placeholders[number]=ended
                }
            }
        }
        if let left=pairs[1]?.bounds ?? placeholders[1],let right=pairs[2]?.bounds ?? placeholders[2] {
            if !pairs.isEmpty,LiveTrackClockEvidence.compatible(left,right) {
                clockGeometryProven=true
                clockMode=LiveTrackClockEvidence.mode(left:left,right:right) ?? clockMode
            } else {
                // Actual incompatible geometry (layout change) requires
                // reacquisition; don't reuse one deck's old timing.
                clockBounds=[:];clockBoundsAt=[:];clockSamples=[:];clockMode=nil;clockGeometryProven=false
                return
            }
        } else if !clockGeometryProven || !pairs.keys.allSatisfy({clockBounds[$0] != nil}) {
            // Confirm lone geometry by the actual layout selector or
            // already localized controls. Never accept cue labels merely
            // because the opposite header happens to be empty.
            if pairs.count==1,let (number,pair)=pairs.first,fullPairs.contains(number) {
                var mode=lastAnchor?.mode ?? clockMode
                if mode==nil,reacquire {
                    let words=localizedWords(image,rect:CGRect(x:0.035,y:0.905,width:0.15,height:0.092),
                                             languages:["zh-Hans","en-US"])
                    let modes=Set(words.compactMap{modeLabel($0.content)})
                    if modes.count==1 { mode=modes.first }
                }
                if let mode,abs(pair.x-mode.platterCenter(syncX:number==1 ? mode.syncCenters.left : mode.syncCenters.right,number:number))<=0.042 {
                    clockGeometryProven=true;clockMode=mode
                } else { pairs=[:];fullPairs=[] }
            } else { pairs=[:];fullPairs=[] }
        }
        if reacquire { clockModeProbe=wallTime }
        for (number,bounds) in placeholders where clockGeometryProven {
            clockBounds[number]=bounds;clockBoundsAt[number]=wallTime
        }
        for deck in database.decks {
            guard clockGeometryProven,let identity=deck.identity,!deck.isEmptyVerified else {
                clockSamples[deck.number]=nil
                continue
            }
            var history=clockSamples[deck.number] ?? []
            guard let pair=pairs[deck.number] else {
                // An occluded pointer is a missing sample, not stopped.
                // Keep geometry briefly, but don't publish stale motion.
                if let last=history.last,wallTime-last.wallTime>5.5 { clockSamples[deck.number]=nil }
                continue
            }
            if let last=history.last,last.identity != identity ||
                abs(last.pair.x-pair.x)>0.022 || abs(last.pair.y-pair.y)>0.024 ||
                !(0.45...5.5).contains(wallTime-last.wallTime) { history=[] }
            history.append(.init(identity:identity,pair:pair,wallTime:wallTime))
            clockSamples[deck.number]=Array(history.suffix(3))
            if fullPairs.contains(deck.number) {
                clockBounds[deck.number]=pair.bounds;clockBoundsAt[deck.number]=wallTime
            }
        }
        if clockBounds.isEmpty { clockGeometryProven=false;clockMode=nil }
    }

    // Read the decimal BPM in the top of a previously localized platter,
    // never the fixed title-row tempo or an arbitrary cue-pad number.
    // Two nearby observations are required; retain a short exact-event cache.
    private func applyLiveTempos(_ decks:[LiveDeck],image:CGImage,wallTime:Double)->[LiveDeck] {
        let due=tempoProbeAt.map{wallTime-$0>=2} ?? true
        if due { tempoProbeAt=wallTime }
        return decks.map { deck in
            guard let id=deck.identity,let bounds=clockBounds[deck.number],
                  let at=clockBoundsAt[deck.number],wallTime-at<=8 else {
                tempoSamples[deck.number]=nil;return deck
            }
            if tempoSamples[deck.number]?.identity != id { tempoSamples[deck.number]=nil }
            if due {
                let area=CGRect(x:bounds.midX-0.043,y:bounds.maxY+0.022,width:0.086,height:0.057)
                    .intersection(CGRect(x:0,y:0,width:1,height:1))
                let words=localizedWords(image,rect:area,languages:["en-US"],gamma:1)
                let text=words.filter{abs($0.rect.midX-bounds.midX)<=0.028}.map(\.content)
                if let value=LiveTrackClockEvidence.liveTempo(text) {
                    let prior=tempoSamples[deck.number]
                    let count=prior.map{wallTime-$0.stamp<=6 && abs($0.value-value)<=1.5 ? min(3,$0.count+1) : 1} ?? 1
                    tempoSamples[deck.number]=(id,value,wallTime,count)
                }
            }
            guard let sample=tempoSamples[deck.number],sample.count>=2,wallTime-sample.stamp<=8 else { return deck }
            return deck.withTransport(deck.transport,bpm:sample.value,liveTempoVerified:true)
        }
    }

    private func positionTransport(_ decks:[LiveDeck],wallTime:Double)->[LiveDeck] {
        var states:[Int:LiveVisualTransport]=[:]
        for deck in decks {
            if deck.isEmptyVerified { states[deck.number] = .stopped;continue }
            let recent=clockSamples[deck.number] ?? []
            states[deck.number]=recent.last.map { wallTime-$0.wallTime<=0.01 } == true ?
                LiveTrackClockEvidence.transport(recent,signal:deck.channelSignal,
                    oppositeEmptyVerified:decks.contains(where:{$0.number != deck.number && $0.isEmptyVerified})) : .unknown
        }
        // Static paired clocks are only a positive stopped observation
        // if the same captures show the opposite deck actually advancing,
        // or the independently localized meter is quiet.
        for deck in decks where states[deck.number] == .unknown {
            let opposite=deck.number==1 ? 2 : 1
            let recent=clockSamples[deck.number] ?? []
            states[deck.number]=recent.last.map { wallTime-$0.wallTime<=0.01 } == true ?
                LiveTrackClockEvidence.transport(recent,signal:deck.channelSignal,otherFrameMoving:states[opposite] == .playing,
                    oppositeEmptyVerified:decks.contains(where:{$0.number==opposite && $0.isEmptyVerified})) : .unknown
        }
        return decks.map { deck in
            switch states[deck.number] ?? .unknown {
            case .playing:return deck.withTransport(.playing)
            case .stopped:return deck.withTransport(.stopped)
            case .unknown:return deck
            }
        }
    }

    private func clockWords(_ image:CGImage,rect:CGRect,accurate:Bool=false)->[LiveTrackClockEvidence.Token] {
        let full=CGRect(x:0,y:0,width:CGFloat(image.width),height:CGFloat(image.height))
        let roi=CGRect(x:rect.minX*full.width,y:(1-rect.maxY)*full.height,
                       width:rect.width*full.width,height:rect.height*full.height).integral.intersection(full)
        guard roi.width>=30,roi.height>=20,let crop=image.cropping(to:roi) else { return [] }
        let request=VNRecognizeTextRequest()
        request.recognitionLevel=accurate ? .accurate : .fast
        request.recognitionLanguages=["en-US"];request.usesLanguageCorrection=false
        request.minimumTextHeight=0.012
        guard (try? VNImageRequestHandler(cgImage:crop,options:[:]).perform([request])) != nil else { return [] }
        var result:[LiveTrackClockEvidence.Token]=[]
        let regex=try? NSRegularExpression(pattern:"(?:[-−]?[0-9]{1,2}:[0-5][0-9](?:[.:][0-9]{1,3})?|[-–—−]{2}:[-–—−]{2}(?:[.:][-–—−]{1,3})?)")
        for observation in request.results ?? [] {
            guard let top=observation.topCandidates(1).first,top.confidence>=0.65,let regex else { continue }
            let text=top.string
            for match in regex.matches(in:text,range:NSRange(text.startIndex...,in:text)) {
                guard let range=Range(match.range,in:text) else { continue }
                let recognized=String(text[range])
                let value=parseTime(recognized) ?? (recognized.contains(":") && !recognized.contains(where:{$0.isNumber}) ? Double.nan : nil)
                guard let value else { continue }
                // If OCR combines two lines or labels, use each actual
                // recognized substring's box, not the enclosing row.
                let r=(try? top.boundingBox(for:range))?.boundingBox ?? observation.boundingBox
                let global=CGRect(x:(roi.minX+r.minX*roi.width)/full.width,
                  y:1-roi.maxY/full.height+r.minY*roi.height/full.height,
                  width:r.width*roi.width/full.width,height:r.height*roi.height/full.height)
                result.append(.init(seconds:value,rect:global))
            }
        }
        return result
    }

    private func channelSignals(_ database:LiveDeckReport,wallTime:Double,modeHint:LiveVisualLayout?=nil,softwareOnly:Bool=false)->[LiveDeck] {
        guard let raster else { meterState=[:];return database.decks }
        var candidates:[(LiveVisualLayout,LiveChannelSignal,LiveChannelSignal)]=[]
        // Full screen with hardware removes the software mix strip. In the
        // observed S11 extended layout the LED center is y≈.855, while
        // windowed/offline captures are closer to .81. Use known platter
        // geometry and a small calibrated set of meter bands; require the
        // true dual segmented meter shape, not wallpaper or waveform color.
        for mode in modeHint.map({[$0]}) ?? LiveVisualLayout.allCases {
            let center:Double = mode == .extended ? 0.484 : mode == .vertical ? 0.394 : 0.345
            let fixed:[Double] = mode == .extended ? (softwareOnly ? [0.809,0.832,0.855] : [0.855,0.809,0.832]) : [0.702,0.744]
            let hh:Double = mode == .extended ? 0.061 : 0.082
            func reading(_ number:Int)->LiveChannelSignal {
                if database.decks.contains(where:{$0.number==number && $0.isEmptyVerified}) { return .quiet }
                let x=number==1 ? center : 1-center
                let anchored=clockBounds[number].map{Double($0.midY)+0.014}
                let rows=softwareOnly ? fixed : (anchored.map{[$0]+fixed} ?? fixed)
                // Try centered probes before offsets. Distinct valid
                // readings in one band are ambiguous, but don't let a
                // later crop extending into another control cancel a
                // positively localized earlier meter.
                for y in rows {
                    var values:[LiveChannelSignal]=[]
                    for dx in LivePlaybackEvidence.meterProbeOffsets {
                        if let pixels=raster.grid(x:CGFloat(x+dx),y:CGFloat(y),halfWidth:0.009,halfHeight:CGFloat(hh),w:32,h:112) {
                            let result=LivePlaybackEvidence.channelMeter(pixels,width:32,height:112)
                            if result != .unknown { values.append(result) }
                        }
                    }
                    let consensus=LivePlaybackEvidence.meterConsensus(values)
                    if consensus != .unknown { return consensus }
                }
                return .unknown
            }
            let l=reading(1),r=reading(2)
            if (l != .unknown && r != .unknown) ||
                (modeHint==mode && (l != .unknown || r != .unknown)) {
                candidates.append((mode,l,r))
            }
        }
        guard candidates.count==1,let chosen=candidates.first else {
            meterState=[:];return database.decks
        }
        return database.decks.map { row in
            if row.isEmptyVerified { meterState[row.number]=nil;return row.withTransport(.stopped,channelSignal:.quiet) }
            guard row.isLoadedVerified,let identity=row.identity else { meterState[row.number]=nil;return row }
            let signal=row.number==1 ? chosen.1 : chosen.2
            guard signal != .unknown else { meterState[row.number]=nil;return row }
            let prior=meterState[row.number]
            let consecutive=prior?.identity==identity && prior?.mode==chosen.0 && prior?.signal==signal &&
                prior.map{(0.4...5.5).contains(wallTime-$0.stamp)}==true
            let count=consecutive ? min(3,(prior?.count ?? 0)+1) : 1
            meterState[row.number]=(identity,chosen.0,signal,wallTime,count)
            // One visible signal may be a preview; require two frames for
            // positive meter evidence and three for quiet. Never claim
            // hardware output from a meter.
            return row.withTransport(row.transport,channelSignal:count >= (signal == .quiet ? 3 : 2) ? signal : .unknown)
        }
    }

    /// Fast first pass at the two observed normalized windowed/fullscreen
    /// transport rows. All candidate positions still require a *pair* of
    /// actual Play + Previous glyphs on both decks, so coordinate estimates
    /// alone never authorize transport. Ambiguous layouts fail closed.
    private func calibratedTransportLayout(_ image:CGImage,database:LiveDeckReport)->LayoutAnchor? {
        var candidates:[LayoutAnchor]=[]
        for mode in LiveVisualLayout.allCases {
            let centers=mode.syncCenters
            let left=CGFloat(centers.left+mode.playOffset),right=CGFloat(centers.right+mode.playOffset)
            var found:LayoutAnchor?
            for y in [CGFloat(0.842),0.880,0.838,0.846,0.876,0.884] {
                func verified(_ x:CGFloat)->CGFloat? {
                    [CGFloat(0),-0.003,0.003,-0.006,0.006].lazy.map { x+$0 }.first {
                        glyphPair(image,x:$0,y:y,layout:mode)
                    }
                }
                let l=verified(left),r=verified(right)
                let empty1=database.decks.contains{$0.number==1 && $0.isEmptyVerified}
                let empty2=database.decks.contains{$0.number==2 && $0.isEmptyVerified}
                if (l != nil || empty1),(r != nil || empty2),(l != nil || r != nil) {
                    let a=l ?? left,b=r ?? right
                    let top=min(CGFloat(0.984),y+CGFloat(y>0.865 ? 0.088 : 0.105))
                    func proxy(_ play:CGFloat)->CGRect {
                        CGRect(x:play-CGFloat(mode.playOffset)-0.008,y:y-0.004,width:0.016,height:0.008)
                    }
                    found=LayoutAnchor(left:proxy(a),right:proxy(b),
                                       logo:CGRect(x:0.49,y:top-0.001,width:0.02,height:0.002),mode:mode)
                    break
                }
            }
            if let found { candidates.append(found) }
        }
        if candidates.count==1 { return candidates[0] }
        // An empty opposite deck can leave two geometrically plausible
        // modes. Resolve only by positive OCR of the actual mode dropdown;
        // never use the more recent loaded track or guessed coordinates.
        if candidates.count>1 {
            let labels=localizedWords(image,rect:CGRect(x:0.035,y:0.905,width:0.15,height:0.092),
                                      languages:["zh-Hans","en-US"])
            let modes=Set(labels.compactMap{modeLabel($0.content)})
            if modes.count==1,let actual=modes.first {
                let matching=candidates.filter{$0.mode==actual}
                if matching.count==1 { return matching[0] }
            }
        }
        return nil
    }

    private func glyphPair(_ image:CGImage,x:CGFloat,y:CGFloat,layout:LiveVisualLayout)->Bool {
        let preceding=CGFloat(layout == .extended ? 0.027 : 0.024)
        let play=LivePlaybackEvidence.playGlyph(pixelGrid(image,x:x,y:y,halfWidth:0.008,halfHeight:0.010,size:24),width:24,height:24) ||
            wholeControl(image,x:x,y:y,preceding:false)
        return play && [CGFloat(0),-0.003,0.003].contains { delta in
            previousControl(image,x:x-preceding+delta,y:y)
        }
    }

    private func wholeControl(_ image:CGImage,x:CGFloat,y:CGFloat,preceding:Bool)->Bool {
        let hw:CGFloat=preceding ? 0.012 : 0.023
        guard let grid=raster?.grid(x:x,y:y,halfWidth:hw,halfHeight:0.019,w:64,h:48) else { return false }
        return LivePlaybackEvidence.rectangularControl(grid,width:64,height:48,preceding:preceding)
    }
    private func previousControl(_ image:CGImage,x:CGFloat,y:CGFloat)->Bool {
        LivePlaybackEvidence.previousGlyph(pixelGrid(image,x:x,y:y,halfWidth:0.010,
            halfHeight:0.011,size:24),width:24,height:24) || wholeControl(image,x:x,y:y,preceding:true)
    }
    private func readElapsedClock(_ image:CGImage,sync:CGRect,logo:CGRect,number:Int,layout:LiveVisualLayout)->Double? {
        let gap=Double(logo.midY-sync.midY)
        guard (0.07...0.18).contains(gap) else { return nil }
        let center=layout.platterCenter(syncX:Double(sync.midX),number:number)
        let band=layout.timerBands.elapsed
        let lower=Double(sync.midY)-gap*band.upperBound
        let upper=Double(sync.midY)-gap*band.lowerBound
        let rect=CGRect(x:center-0.035,y:lower,width:0.070,height:upper-lower)
        let words=localizedWords(image,rect:rect,languages:["en-US"],gamma:0.9)
        let clocks=words.compactMap { parseTime($0.content) }.filter { $0>=0 && $0<3600 }
        return clocks.count==1 ? clocks[0] : nil
    }

    private func controlState(_ image:CGImage,sync:CGRect,logo:CGRect,number:Int,layout:LiveVisualLayout,offline:Bool=false)
        -> (button:LiveVisualSample.Button,verified:Bool) {
        let playX=sync.midX+CGFloat(layout.playOffset)
        let accentX:CGFloat=number==1 ? 0.014 : 0.985
        let accentY=sync.midY+(logo.midY-sync.midY)*0.64
        let values=Set([0.0,-0.004,0.004,-0.008,0.008].compactMap { offset -> LiveVisualSample.Button? in
            let x=playX+CGFloat(offset)
            guard glyphPair(image,x:x,y:sync.midY,layout:layout) else { return nil }
            // Uniform side-band fill on the real Play button, corroborated
            // by the adjacent dark Previous control. Probe a few nearby
            // deck-number tab centers to tolerate scaling and tab digits.
            let control=pixelsAt(image,x:x,y:sync.midY,halfWidth:0.012,halfHeight:0.008)
            let previousDistance=CGFloat(layout == .extended ? 0.027 : 0.024)
            let previousCandidates=[CGFloat(0),-0.003,0.003].compactMap { d -> [LiveVisualRGB]? in
                let px=x-previousDistance+d
                guard previousControl(image,x:px,y:sync.midY) else { return nil }
                return pixelsAt(image,x:px,y:sync.midY,halfWidth:0.007,halfHeight:0.007)
            }
            func states(_ accent:[LiveVisualRGB])->Set<LiveVisualSample.Button> {
                Set(previousCandidates.map {
                    let regular=LivePlaybackEvidence.pairedButtonColor(interior:control,accent:accent,previous:$0)
                    return regular != .unknown || !offline ? regular :
                        LivePlaybackEvidence.offlineButtonColor(interior:control,previous:$0,geometryVerified:true)
                }.filter{$0 != .unknown})
            }
            let nominal=pixelsAt(image,x:accentX,y:accentY,halfWidth:0.006,halfHeight:0.009)
            let direct=states(nominal)
            if direct.count==1 { return direct.first }
            if direct.count>1 { return nil }
            // Only unusual theme/tab alignment needs the additional small
            // probes; the stock blue and dark controls take the fast path.
            let alternatives=[CGFloat(0),-0.004,0.004].flatMap { dy in
                [CGFloat(0),-0.003,0.003].map { dx in
                    pixelsAt(image,x:accentX+dx,y:accentY+dy,halfWidth:0.006,halfHeight:0.009)
                }
            }
            let verified=Set(alternatives.flatMap { states($0) })
            return verified.count==1 ? verified.first : nil
        })
        return values.count==1 ? (values.first ?? .unknown,true) : (.unknown,false)
    }

    private func consume(_ seen:Seen?, number:Int,wallTime:Double)->LiveDeck {
        guard let seen else {
            samples[number]=nil;headers[number]=nil
            return .unknown(number)
        }
        // Two independent observations establish a loaded header, even if
        // transport is stopped or color unavailable. Unknown is not empty.
        let prior=headers[number]
        let same=prior?.identity==seen.identity && prior?.empty==seen.empty &&
            prior.map{ (0.5...8.0).contains(wallTime-$0.stamp) } == true
        let count=same ? min(3,(prior?.count ?? 0)+1) : 1
        headers[number]=(seen.identity,seen.empty,count,wallTime)
        let sample=LiveVisualSample(identity:seen.identity,empty:seen.empty,seconds:seen.seconds,wallTime:wallTime,
                                    button:seen.button,controlVerified:seen.controlVerified)
        var old=samples[number] ?? []
        if old.last?.identity != sample.identity || old.last?.button != sample.button { old=[] }
        old.append(sample)
        let last=Array(old.suffix(3));samples[number]=last
        let state:LiveDeck.Transport
        switch LivePlaybackEvidence.transport(last) {
        case .playing: state = .playing
        case .stopped: state = .stopped
        case .unknown: state = .unknown
        }
        guard count>=2 else { return .unknown(number) }
        return .init(number:number,title:seen.title,artist:seen.artist,transport:seen.empty ? .stopped : state,
                     bpm:seen.bpm,fromVisual:true,identityVerified:!seen.empty,isEmptyVerified:seen.empty)
    }

    private struct LayoutAnchor {
        let left:CGRect
        let right:CGRect
        let logo:CGRect
        let mode:LiveVisualLayout
        let leftVerified:Bool
        let rightVerified:Bool
        init(left:CGRect,right:CGRect,logo:CGRect,mode:LiveVisualLayout,leftVerified:Bool=true,rightVerified:Bool=true) {
            self.left=left;self.right=right;self.logo=logo;self.mode=mode
            self.leftVerified=leftVerified;self.rightVerified=rightVerified
        }
    }

    /// Vision coordinates are mapped back from a top-origin image crop.
    /// Small controls receive their own contrast-normalized recognition pass.
    private func localizedWords(_ image:CGImage,rect:CGRect,languages:[String],
                                gamma:Double=0.55)->[Word] {
        let pixels=CGRect(x:rect.minX*CGFloat(image.width),
                          y:(1-rect.maxY)*CGFloat(image.height),
                          width:rect.width*CGFloat(image.width),
                          height:rect.height*CGFloat(image.height)).integral
        guard let crop=image.cropping(to:pixels),
              let filter=CIFilter(name:"CIGammaAdjust",parameters:[
                kCIInputImageKey:CIImage(cgImage:crop),"inputPower":gamma]),
              let out=filter.outputImage,
              let adjusted=contrastContext.createCGImage(out,from:out.extent) else { return [] }
        let request=VNRecognizeTextRequest()
        request.recognitionLevel = .accurate
        request.recognitionLanguages=languages
        request.usesLanguageCorrection=false
        request.minimumTextHeight=0.015
        do {
            try VNImageRequestHandler(cgImage:adjusted,options:[:]).perform([request])
            return (request.results ?? []).compactMap { r in
                guard let candidate=r.topCandidates(1).first,candidate.confidence>=0.65 else { return nil }
                let v=r.boundingBox
                // Use the actual integral crop dimensions, not rounded input coordinates.
                let width=CGFloat(image.width),height=CGFloat(image.height)
                let box=CGRect(x:(pixels.minX+v.minX*pixels.width)/width,
                               y:1-pixels.maxY/height+v.minY*pixels.height/height,
                               width:v.width*pixels.width/width,height:v.height*pixels.height/height)
                return Word(content:candidate.string.trimmingCharacters(in:.whitespacesAndNewlines),rect:box)
            }
        } catch { return [] }
    }

    private func localizedLayout(_ image:CGImage)->(LayoutAnchor?,String) {
        // Window owner, identity and version were verified independently by ScreenCaptureKit.
        // Prefer a readable mode selector and BOTH independently recognized SYNC controls
        // rather than depending on the decorative Serato logo OCR.
        let modeWords=localizedWords(image,rect:CGRect(x:0.035,y:0.905,width:0.15,height:0.092),
                                     languages:["zh-Hans","en-US"])
        let choices=modeWords.compactMap { w -> (LiveVisualLayout,CGRect)? in
            guard let mode=modeLabel(w.content) else { return nil }
            return (mode,w.rect)
        }
        guard choices.count==1,let (mode,toolbar)=choices.first else {
            return (nil,"模式标签未识别")
        }
        let centers=mode.syncCenters
        func sync(_ center:Double)->[Word] {
            localizedWords(image,rect:CGRect(x:center-0.030,y:0.735,width:0.060,height:0.155),
                           languages:["en-US"]).filter {
                isSync($0.content)
            }
        }
        let left=sync(centers.left),right=sync(centers.right)
        guard left.count==1,right.count==1 else {
            return (nil,"\(mode.chinese) · 左 SYNC \(left.count) / 右 SYNC \(right.count)")
        }
        let a=left[0].rect,b=right[0].rect
        guard abs(a.midY-b.midY)<0.015,
              (0.055...0.19).contains(toolbar.midY-a.midY),
              LiveVisualLayout.identify(left:Double(a.midX),right:Double(b.midX),mode:mode)==mode else {
            return (nil,"\(mode.chinese) · 控件几何未通过")
        }
        return (LayoutAnchor(left:a,right:b,logo:toolbar,mode:mode),"")
    }

    private func layout(_ words:[Word])->LayoutAnchor? {
        let logo=words.filter {
            let text=LiveAX.normalize($0.content)
            return text.contains("serato") && (0.25...0.76).contains($0.rect.midX) && $0.rect.midY>0.90
        }
        let left=words.filter {
            isSync($0.content) && (0.20...0.34).contains($0.rect.midX) && (0.73...0.92).contains($0.rect.midY)
        }
        let right=words.filter {
            isSync($0.content) && (0.60...0.77).contains($0.rect.midX) && (0.73...0.92).contains($0.rect.midY)
        }
        guard left.count==1,right.count==1,let brand=logo.min(by:{$0.rect.midY<$1.rect.midY}),
              abs(left[0].rect.midY-right[0].rect.midY)<0.015,
              (0.07...0.18).contains(brand.rect.midY-left[0].rect.midY) else { return nil }
        // The top-left mode selector is an independent layout identity cue.
        // For a blurred/unreadable label, geometry allows only a uniquely
        // close calibrated pair. Explicit contradictory labels fail closed.
        let marked=Set(words.compactMap { w -> LiveVisualLayout? in
            guard (0.045...0.145).contains(w.rect.midX),abs(w.rect.midY-brand.rect.midY)<0.025 else { return nil }
            switch LiveAX.normalize(w.content) {
            case "垂直","vertical","vert": return .vertical
            case "水平","horizontal","horiz": return .horizontal
            case "扩展","extended": return .extended
            default:return nil
            }
        })
        guard marked.count<=1,
              let mode=LiveVisualLayout.identify(left:Double(left[0].rect.midX),right:Double(right[0].rect.midX),mode:marked.first) else { return nil }
        return LayoutAnchor(left:left[0].rect,right:right[0].rect,logo:brand.rect,mode:mode)
    }

    private func isSync(_ value:String)->Bool {
        let text=LiveAX.normalize(value)
        // OCR may attach small adjacent letters; only a bounded control crop
        // can contain a separated SYNC token.
        return text.split(whereSeparator:{ !$0.isLetter }).contains("sync")
    }

    private func modeLabel(_ value:String)->LiveVisualLayout? {
        let t=LiveAX.normalize(value)
        let tokens=t.split(whereSeparator:{ !$0.isLetter }).map(String.init)
        var modes:Set<LiveVisualLayout>=[]
        if tokens.contains("vertical") || tokens.contains("vert") || t.contains("垂直") { modes.insert(.vertical) }
        if tokens.contains("horizontal") || tokens.contains("horiz") || t.contains("水平") { modes.insert(.horizontal) }
        if tokens.contains("extended") || t.contains("扩展") || t.contains("擴展") { modes.insert(.extended) }
        return modes.count==1 ? modes.first : nil
    }

    /// Play + previous track glyphs, each at the observed mode-specific
    /// positions, independently confirm transport-row geometry. A pair of
    /// symmetric verified controls can recover mode when toolbar OCR fails.
    /// If only one side is readable, an explicit toolbar mode still permits
    /// that deck to be read without inventing the other.
    private func pixelLayout(_ image:CGImage,words:[Word],allowOCR:Bool=true)->LayoutAnchor? {
        var markers=words.filter { (0.035...0.185).contains($0.rect.midX) && $0.rect.midY>0.90 }
        if allowOCR && !markers.contains(where:{ modeLabel($0.content) != nil }) {
            markers += localizedWords(image,rect:CGRect(x:0.035,y:0.905,width:0.15,height:0.092),languages:["zh-Hans","en-US"])
        }
        let modes=Set(markers.compactMap{ modeLabel($0.content) })
        guard modes.count<=1 else { return nil }
        let explicit=modes.first
        let toolbar=markers.first(where:{ w in modeLabel(w.content)==explicit && explicit != nil })?.rect

        struct Found {
            let x:CGFloat
            let y:CGFloat
            let score:Double
        }
        struct Candidate {
            let anchor:LayoutAnchor
            let score:Double
            let pair:Bool
        }
        if let prior=lastAnchor,explicit==nil || explicit==prior.mode {
            func reverify(_ sync:CGRect)->Bool {
                let playX=sync.midX+CGFloat(prior.mode.playOffset)
                let prev=CGFloat(prior.mode == .extended ? 0.027 : 0.024)
                return [CGFloat(0),-0.003,0.003].contains { delta in
                    let x=playX+delta
                    return LivePlaybackEvidence.playGlyph(pixelGrid(image,x:x,y:sync.midY,halfWidth:0.008,halfHeight:0.010,size:24),width:24,height:24) &&
                        LivePlaybackEvidence.previousGlyph(pixelGrid(image,x:x-prev,y:sync.midY,halfWidth:0.010,halfHeight:0.011,size:24),width:24,height:24)
                }
            }
            if reverify(prior.left),reverify(prior.right) { return prior }
        }
        let choices=explicit.map{[$0]} ?? LiveVisualLayout.allCases
        var candidates:[Candidate]=[]
        for mode in choices {
            let centers=mode.syncCenters
            func find(_ expected:Double)->[Found] {
                var points:[Found]=[]
                let px=expected+mode.playOffset
                // A previous confirmed anchor is a speed hint only, never
                // proof. Search both observed fullscreen/windowed rows.
                var ys=(0...25).map{0.790+Double($0)*0.005}
                if let hint=lastAnchor, hint.mode==mode {
                    ys.insert(Double(hint.left.midY),at:0)
                }
                for y in ys {
                    for offset in [0.0,-0.004,0.004,-0.008,0.008,-0.012,0.012] {
                        let x=px+offset
                        if !LivePlaybackEvidence.playGlyph(pixelGrid(image,x:CGFloat(x),y:CGFloat(y),
                            halfWidth:0.008,halfHeight:0.010,size:24),width:24,height:24) { continue }
                        let previousDistance=mode == .extended ? 0.027 : 0.024
                        let preceding=[0.0,-0.003,0.003].contains { d in
                            LivePlaybackEvidence.previousGlyph(pixelGrid(image,x:CGFloat(x-previousDistance+d),y:CGFloat(y),
                                halfWidth:0.010,halfHeight:0.011,size:24),width:24,height:24)
                        }
                        if preceding {
                            let nominal=min(abs(y-0.842),abs(y-0.88))
                            points.append(.init(x:CGFloat(x),y:CGFloat(y),score:abs(offset)+nominal*0.1))
                        }
                    }
                }
                // Keep independent glyphs, not dozens of overlapping samples.
                var unique:[Found]=[]
                for p in points.sorted(by:{$0.score<$1.score}) {
                    if !unique.contains(where:{ abs($0.x-p.x)<0.009 && abs($0.y-p.y)<0.010 }) { unique.append(p) }
                }
                return Array(unique.prefix(6))
            }
            let l=find(centers.left),r=find(centers.right)
            var pairs:[(Found,Found,Double)]=[]
            for a in l { for b in r where abs(a.y-b.y)<=0.009 {
                pairs.append((a,b,a.score+b.score))
            }}
            pairs.sort{$0.2<$1.2}
            let left:Found?,right:Found?
            let pair:Bool
            if let best=pairs.first {
                // Distinct equivalent-scoring rows are ambiguous.
                if pairs.count>1,abs(pairs[1].0.y-best.0.y)>0.012,pairs[1].2-best.2<0.004 { continue }
                left=best.0;right=best.1;pair=true
            } else if explicit != nil,l.count==1,r.isEmpty { left=l[0];right=nil;pair=false }
            else if explicit != nil,r.count==1,l.isEmpty { left=nil;right=r[0];pair=false }
            else { continue }
            guard let sample=left ?? right else { continue }
            let rowY=sample.y
            let inferredTop=min(CGFloat(0.984),rowY+CGFloat(rowY>0.865 ? 0.088 : 0.105))
            let logo=toolbar ?? CGRect(x:0.49,y:inferredTop-0.001,width:0.02,height:0.002)
            func proxy(_ point:Found?,_ syncCenter:Double)->CGRect {
                let x=point.map{$0.x-CGFloat(mode.playOffset)} ?? CGFloat(syncCenter)
                let y=point?.y ?? rowY
                return CGRect(x:x-0.008,y:y-0.004,width:0.016,height:0.008)
            }
            let anchor=LayoutAnchor(left:proxy(left,centers.left),right:proxy(right,centers.right),
                                    logo:logo,mode:mode,leftVerified:left != nil,rightVerified:right != nil)
            candidates.append(.init(anchor:anchor,score:(left?.score ?? 0)+(right?.score ?? 0),pair:pair))
        }
        let ranked=candidates.sorted{$0.score<$1.score}
        guard let best=ranked.first else { return nil }
        if ranked.count>1,ranked[1].score-best.score<0.004 { return nil }
        return best.anchor
    }

    private func read(_ words:[Word],image:CGImage,sync:CGRect,logo:CGRect,number:Int,layout:LiveVisualLayout,geometry:Bool)->Seen? {
        guard geometry else { return nil }
        let left=number==1
        let playX=sync.midX+CGFloat(layout.playOffset)
        let accentX:CGFloat=left ? 0.014 : 0.985
        let accentY=sync.midY+(logo.midY-sync.midY)*0.64
        // Accept a slight OCR-anchor error, but only when all eligible actual
        // play-glyph samples agree on the control state.
        let states=Set([0.0,-0.004,0.004,-0.008,0.008].compactMap { offset -> LiveVisualSample.Button? in
            let x=playX+CGFloat(offset)
            let grid=pixelGrid(image,x:x,y:sync.midY,halfWidth:0.008,halfHeight:0.010,size:24)
            guard LivePlaybackEvidence.playGlyph(grid,width:24,height:24) else { return nil }
            let value=buttonAt(image,x:x,y:sync.midY,accentX:accentX,accentY:accentY)
            return value == .unknown ? nil : value
        })
        let button:LiveVisualSample.Button=states.count==1 ? states.first ?? .unknown : .unknown
        let controlVerified=states.count==1
        let startX:CGFloat=left ? 0.027 : sync.midX+CGFloat(layout.rightTitleOffset)
        let startRange=(startX-0.016)...(startX+0.020)
        let topBand=words.filter {
            $0.rect.midY > sync.midY+0.018 && $0.rect.midY < logo.midY-0.010
        }
        func identityLines(_ pool:[Word])->[Word] {
            pool.filter { w in
                let v=LiveAX.normalize(w.content)
                return startRange.contains(w.rect.minX) && w.content.count>=2 &&
                    !["tap","sync","deck","vertical","horizontal","extended"].contains(v)
                    && parseTime(v)==nil && Double(v)==nil && !isEmptyPlaceholder(w.content)
            }.sorted { $0.rect.midY>$1.rect.midY }
        }
        let titles=topBand.filter { startRange.contains($0.rect.minX) }
        if titles.contains(where:{isEmptyPlaceholder($0.content)}) {
            if button != .active { return Seen(title:"",artist:"",seconds:nil,button:.inactive,controlVerified:controlVerified,empty:true,bpm:nil) }
            return nil
        }
        func good(_ lines:[Word])->Bool {
            lines.count==2 && abs(lines[0].rect.minX-lines[1].rect.minX)<0.022 &&
            lines[0].rect.midY-lines[1].rect.midY>0.004
        }
        var identity=identityLines(topBand)
        if !good(identity) {
            // Tight per-deck header crop excludes the BPM, duration and
            // waveform/pad labels that merged into whole-deck OCR.
            let bottom=sync.midY+0.017
            let top=logo.midY-0.008
            let endX:CGFloat=left ? sync.midX-0.024 : 0.85
            let start=max(CGFloat(0.006),startX-0.008)
            if top>bottom,endX>start+0.08 {
                let header=localizedWords(image,rect:CGRect(x:start,y:bottom,width:endX-start,height:top-bottom),
                                           languages:["en-US","zh-Hans"],gamma:0.85)
                if header.contains(where:{isEmptyPlaceholder($0.content)}) && button != .active {
                    return Seen(title:"",artist:"",seconds:nil,button:.inactive,controlVerified:controlVerified,empty:true,bpm:nil)
                }
                identity=identityLines(header)
            }
        }
        if !good(identity) {
            if button != .active && readEmptyPlaceholder(image,logo:logo,startX:startX,number:number) {
                return Seen(title:"",artist:"",seconds:nil,button:.inactive,controlVerified:controlVerified,empty:true,bpm:nil)
            }
            return nil
        }
        let timerWords=words.compactMap { word -> (value:Double,x:Double,y:Double)? in
            guard let value=parseTime(word.content) else { return nil }
            return (value,Double(word.rect.midX),Double(word.rect.midY))
        }
        let center=layout.platterCenter(syncX:Double(sync.midX),number:number)
        let tempoRange:ClosedRange<CGFloat>=left ? (sync.midX-0.027)...(sync.midX+0.062) : 0.86...0.93
        let durations=topBand.filter { tempoRange.contains($0.rect.midX) }.compactMap { parseTime($0.content) }
        let elapsed=LivePlaybackEvidence.elapsedPlatterTime(timerWords,centerX:center,syncY:Double(sync.midY),
            headerHeight:Double(logo.midY-sync.midY),totalDuration:durations.count==1 ? durations[0] : nil,layout:layout)
        let bpms=topBand.filter{tempoRange.contains($0.rect.midX)}.compactMap { w -> Double? in
            guard let d=Double(w.content),(30...300).contains(d) else { return nil }
            return d
        }
        return Seen(title:identity[0].content,artist:identity[1].content,seconds:elapsed,button:button,controlVerified:controlVerified,empty:false,bpm:bpms.count==1 ? bpms[0] : nil)
    }

    private func isEmptyPlaceholder(_ text:String)->Bool {
        let t=LiveAX.normalize(text)
        return t.contains("拖动曲目至此") || t.contains("拖动曲目到此") || t.contains("拖动曲目到这里")
            || t.contains("拖动歌曲至此") || t.contains("拖放曲目") || t.contains("drag song")
            || t.contains("drag track") || t.contains("drag and drop a track") || t.contains("drag music here")
    }

    // Stock empty deck hint is very dark grey against black. Enhance only
    // the bounded header of that deck, in memory; never infer emptiness
    // merely because title OCR failed.
    private func readEmptyPlaceholder(_ image:CGImage,logo:CGRect,startX:CGFloat,number:Int)->Bool {
        let x=max(0.01,startX-0.006)
        let upper=logo.midY-0.015
        let lower=logo.midY-0.061
        let roi=CGRect(x:x*CGFloat(image.width),y:(1-upper)*CGFloat(image.height),
                       width:0.28*CGFloat(image.width),height:(upper-lower)*CGFloat(image.height)).integral
        guard let cropped=image.cropping(to:roi),
              let filter=CIFilter(name:"CIGammaAdjust",parameters:[kCIInputImageKey:CIImage(cgImage:cropped),"inputPower":0.35]),
              let output=filter.outputImage,
              let bright=contrastContext.createCGImage(output,from:output.extent) else { return false }
        let request=VNRecognizeTextRequest()
        request.recognitionLevel = .accurate
        request.recognitionLanguages=["en-US","zh-Hans"]
        request.usesLanguageCorrection=false
        do {
            try VNImageRequestHandler(cgImage:bright,options:[:]).perform([request])
            return (request.results ?? []).contains { row in
                guard let candidate=row.topCandidates(1).first,candidate.confidence>=0.74 else { return false }
                return isEmptyPlaceholder(candidate.string)
            }
        } catch { return false }
    }

    private func parseTime(_ text:String)->Double? {
        let clean=text.replacingOccurrences(of:"−",with:"-")
        guard clean.range(of:"^-?[0-9]{1,2}:[0-5][0-9]([.:][0-9]{1,3})?$",options:.regularExpression) != nil else { return nil }
        let negative=clean.hasPrefix("-")
        let parts=clean.replacingOccurrences(of:"-",with:"").split(separator:":")
        guard parts.count==2 || parts.count==3,
              let min=Double(parts[0]),let sec=Double(parts[1]) else { return nil }
        var value=min*60+sec
        if parts.count==3 { value += (Double(parts[2]) ?? 0)/pow(10,Double(parts[2].count)) }
        return negative ? -value : value
    }

    private func buttonAt(_ image:CGImage,x:CGFloat,y:CGFloat,accentX:CGFloat,accentY:CGFloat)->LiveVisualSample.Button {
        let control=pixelsAt(image,x:x,y:y,halfWidth:0.012,halfHeight:0.008)
        let accent=pixelsAt(image,x:accentX,y:accentY,halfWidth:0.006,halfHeight:0.009)
        return LivePlaybackEvidence.buttonColor(interior:control,accent:accent)
    }

    private func pixelsAt(_ image:CGImage,x:CGFloat,y:CGFloat,halfWidth:CGFloat,halfHeight:CGFloat)->[LiveVisualRGB] {
        let w=16
        let grid=pixelGrid(image,x:x,y:y,halfWidth:halfWidth,halfHeight:halfHeight,size:w)
        guard grid.count==w*w else { return [] }
        return grid.enumerated().compactMap { index,pixel in
            index % w < 5 || index % w > 10 ? pixel : nil
        }
    }
    private func pixelGrid(_ image:CGImage,x:CGFloat,y:CGFloat,halfWidth:CGFloat,halfHeight:CGFloat,size:Int)->[LiveVisualRGB] {
        if let grid=raster?.grid(x:x,y:y,halfWidth:halfWidth,halfHeight:halfHeight,w:size,h:size) { return grid }
        let width=CGFloat(image.width),height=CGFloat(image.height)
        let roi=CGRect(x:(x-halfWidth)*width,y:(1-y-halfHeight)*height,
                       width:2*halfWidth*width,height:2*halfHeight*height).integral
        guard let crop=image.cropping(to:roi),crop.width>0,crop.height>0 else { return [] }
        let w=size,h=size
        var pixels=[UInt8](repeating:0,count:w*h*4)
        return pixels.withUnsafeMutableBytes { data -> [LiveVisualRGB] in
            guard let ctx=CGContext(data:data.baseAddress,width:w,height:h,bitsPerComponent:8,bytesPerRow:w*4,
                                    space:CGColorSpaceCreateDeviceRGB(),bitmapInfo:CGImageAlphaInfo.premultipliedLast.rawValue | CGBitmapInfo.byteOrder32Big.rawValue)
            else { return [] }
            ctx.draw(crop,in:CGRect(x:0,y:0,width:CGFloat(w),height:CGFloat(h)))
            let bytes=data.bindMemory(to:UInt8.self)
            return (0..<w*h).map { i in
                let k=i*4;return .init(Int(bytes[k]),Int(bytes[k+1]),Int(bytes[k+2]))
            }
        }
    }
}
