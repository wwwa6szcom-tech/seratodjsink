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
        let empty:Bool
        let bpm:Double?
        var identity:String { empty ? "" : title+"|"+artist }
    }
    private struct Word {
        let content:String
        let rect:CGRect
    }
    private var samples:[Int:[LiveVisualSample]]=[:]
    private var lastWindow:CGWindowID?
    private var lastLayout:LiveVisualLayout?
    private let contrastContext=CIContext(options:nil)
    func reset() { samples=[:]; lastWindow=nil; lastLayout=nil }

    @available(macOS 14.0,*)
    func observe() async -> LiveDeckReport {
        guard CGPreflightScreenCaptureAccess(),
              let running=LiveAX.runningSerato(),running.version=="4.0.0" else {
            reset();return .unavailable("屏幕识别仅支持已授权的 Serato 4.0.0 双唱盘布局 / Visual layout not supported")
        }
        do {
            let content=try await SCShareableContent.excludingDesktopWindows(true,onScreenWindowsOnly:true)
            let windows=content.windows.filter {
                $0.owningApplication?.processID==running.app.processIdentifier
                    && $0.frame.width>=950 && $0.frame.height>=560
                    && (($0.title ?? "").lowercased().contains("serato dj pro"))
            }
            guard windows.count==1,let w=windows.first else {
                reset();return .unavailable("无法唯一确认 Serato 双唱盘窗口 / No unique Serato window")
            }
            if lastWindow != w.windowID { reset(); lastWindow=w.windowID }
            let filter=SCContentFilter(desktopIndependentWindow:w)
            let config=SCStreamConfiguration()
            let scale=min(2.0,2880.0/w.frame.width)
            config.width=Int(w.frame.width*scale)
            config.height=Int(w.frame.height*scale)
            config.showsCursor=false
            config.capturesAudio=false
            config.ignoreShadowsSingleWindow=true
            let image=try await SCScreenshotManager.captureImage(contentFilter:filter,configuration:config)
            let captureTime=ProcessInfo.processInfo.systemUptime
            let request=VNRecognizeTextRequest()
            request.recognitionLevel = .accurate
            request.recognitionLanguages=["en-US","zh-Hans"]
            request.usesLanguageCorrection=false
            // Feed Vision only the upper deck/toolbar crop, never the library.
            // Explicitly map cropped bounding boxes back to the source coordinates.
            let cropHeight=Int(Double(image.height)*0.36)
            guard cropHeight>0,let top=image.cropping(to:CGRect(x:0,y:0,width:CGFloat(image.width),height:CGFloat(cropHeight))) else {
                reset();return .unavailable("屏幕裁剪无效 / Visual layout unavailable")
            }
            let fraction=CGFloat(cropHeight)/CGFloat(image.height)
            try VNImageRequestHandler(cgImage:top,options:[:]).perform([request])
            let words=(request.results ?? []).compactMap { result -> Word? in
                guard let first=result.topCandidates(1).first,first.confidence>=0.82 else { return nil }
                let r=result.boundingBox
                return .init(content:first.string.trimmingCharacters(in:.whitespacesAndNewlines),rect:CGRect(x:r.minX,y:1-fraction+r.minY*fraction,width:r.width,height:r.height*fraction))
            }
            guard let anchor=layout(words) else {
                reset();return .unavailable("未识别 Serato 双唱盘布局（标题栏或 SYNC 控件） / Dual-deck layout anchors unverified")
            }
            if lastLayout != anchor.mode { samples=[:];lastLayout=anchor.mode }
            let left=read(words,image:image,sync:anchor.left,logo:anchor.logo,number:1,layout:anchor.mode)
            let right=read(words,image:image,sync:anchor.right,logo:anchor.logo,number:2,layout:anchor.mode)
            if left == nil || right == nil {
                let missing=left == nil && right == nil ? "1 / 2" : (left == nil ? "1" : "2")
                reset();return .unavailable("已识别双唱盘布局，Deck \(missing) 歌曲或播放控件暂不明确 / Deck evidence unverified")
            }
            guard let left,let right else { return .unavailable("唱盘信息暂不明确 / Deck evidence unverified") }
            let d1=consume(left,number:1,wallTime:captureTime)
            let d2=consume(right,number:2,wallTime:captureTime)
            let known=d1.transport != .unknown && d2.transport != .unknown
            let status: String
            if !known { status="屏幕识别验证中：需要稳定歌曲标题与播放控件 / Verifying repeated visual observations" }
            else if d1.transport == .playing && d2.transport == .playing { status="两唱盘均在播放，无法判断主唱盘 / Both decks playing" }
            else if d1.transport == .stopped && d2.transport == .stopped { status="等待单个唱盘播放 / Waiting for one active deck" }
            else { status="\(anchor.mode.chinese)双唱盘 · 屏幕实时识别（实验） / \(anchor.mode.rawValue) visual live detection (experimental)" }
            return .init(decks:[d1,d2],status:status,capability:known)
        } catch {
            reset();return .unavailable("屏幕读取未验证 / Visual observation unavailable")
        }
    }

    private func consume(_ seen:Seen, number:Int,wallTime:Double)->LiveDeck {
        // read() positively checks the play glyph and theme-relative control
        // before returning. A platter clock is corroboration when available.
        let sample=LiveVisualSample(identity:seen.identity,empty:seen.empty,seconds:seen.seconds,wallTime:wallTime,button:seen.button,controlVerified:true)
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
        return .init(number:number,title:seen.title,artist:seen.artist,transport:state,bpm:seen.bpm,fromVisual:true)
    }

    private struct LayoutAnchor {
        let left:CGRect
        let right:CGRect
        let logo:CGRect
        let mode:LiveVisualLayout
    }

    private func layout(_ words:[Word])->LayoutAnchor? {
        let logo=words.filter {
            let text=LiveAX.normalize($0.content)
            return text.contains("serato") && (0.25...0.76).contains($0.rect.midX) && $0.rect.midY>0.90
        }
        let left=words.filter {
            LiveAX.normalize($0.content)=="sync" && (0.20...0.34).contains($0.rect.midX) && (0.73...0.89).contains($0.rect.midY)
        }
        let right=words.filter {
            LiveAX.normalize($0.content)=="sync" && (0.60...0.77).contains($0.rect.midX) && (0.73...0.89).contains($0.rect.midY)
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

    private func read(_ words:[Word],image:CGImage,sync:CGRect,logo:CGRect,number:Int,layout:LiveVisualLayout)->Seen? {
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
        guard states.count==1,let button=states.first else { return nil }
        let startX:CGFloat=left ? 0.027 : sync.midX+CGFloat(layout.rightTitleOffset)
        let startRange=(startX-0.016)...(startX+0.020)
        let topBand=words.filter {
            $0.rect.midY > sync.midY+0.018 && $0.rect.midY < logo.midY-0.010
        }
        let titles=topBand.filter { startRange.contains($0.rect.minX) && $0.content.count>=2 }
        let empty=titles.contains { isEmptyPlaceholder($0.content) }
        if button == .inactive && (empty || (titles.count<2 && readEmptyPlaceholder(image,logo:logo,startX:startX,number:number))) {
            return Seen(title:"",artist:"",seconds:nil,button:button,empty:true,bpm:nil)
        }
        let identity=titles.filter { word in
            let v=LiveAX.normalize(word.content)
            // A genuine visible terminal ellipsis is preserved for the
            // worker's strictly bounded unique metadata match; no fuzzy OCR.
            return !["tap","sync","deck"].contains(v) && parseTime(v)==nil && Double(v)==nil
                && !isEmptyPlaceholder(word.content)
        }.sorted { $0.rect.midY > $1.rect.midY }
        guard identity.count==2,abs(identity[0].rect.minX-identity[1].rect.minX)<0.018,
              identity[0].rect.midY-identity[1].rect.midY>0.006 else { return nil }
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
        return Seen(title:identity[0].content,artist:identity[1].content,seconds:elapsed,button:button,empty:false,bpm:bpms.count==1 ? bpms[0] : nil)
    }

    private func isEmptyPlaceholder(_ text:String)->Bool {
        let t=LiveAX.normalize(text)
        return t.contains("拖动曲目至此") || t.contains("拖动曲目到此") || t.contains("drag song") || t.contains("drag track")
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
        let width=CGFloat(image.width),height=CGFloat(image.height)
        let roi=CGRect(x:(x-halfWidth)*width,y:(1-y-halfHeight)*height,
                       width:2*halfWidth*width,height:2*halfHeight*height).integral
        guard let crop=image.cropping(to:roi),crop.width>0,crop.height>0 else { return [] }
        let w=size,h=size
        var pixels=[UInt8](repeating:0,count:w*h*4)
        return pixels.withUnsafeMutableBytes { data -> [LiveVisualRGB] in
            guard let ctx=CGContext(data:data.baseAddress,width:w,height:h,bitsPerComponent:8,bytesPerRow:w*4,
                                    space:CGColorSpaceCreateDeviceRGB(),bitmapInfo:CGImageAlphaInfo.premultipliedLast.rawValue)
            else { return [] }
            ctx.draw(crop,in:CGRect(x:0,y:0,width:CGFloat(w),height:CGFloat(h)))
            let bytes=data.bindMemory(to:UInt8.self)
            return (0..<w*h).map { i in
                let k=i*4;return .init(Int(bytes[k]),Int(bytes[k+1]),Int(bytes[k+2]))
            }
        }
    }
}
