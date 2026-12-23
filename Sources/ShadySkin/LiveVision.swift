import AppKit
import CoreGraphics
import Foundation
import ScreenCaptureKit
import Vision
import ShadyCore

/// Explicitly opt-in, conservative visual fallback for the original extended
/// dual-deck layout of 4.0.0. No frames persist, no screen coordinates are used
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
    func reset() { samples=[:]; lastWindow=nil }

    @available(macOS 14.0,*)
    func observe() async -> LiveDeckReport {
        guard CGPreflightScreenCaptureAccess(),
              let running=LiveAX.runningSerato(),running.version=="4.0.0" else {
            reset();return .unavailable("屏幕备用识别仅支持已授权的 Serato 4.0.0 原始布局 / Visual layout not supported")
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
            let scale=min(2.0,2000.0/w.frame.width)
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
            guard let anchor=layout(words),let left=read(words,image:image,sync:anchor.0,logo:anchor.2,number:1),
                  let right=read(words,image:image,sync:anchor.1,logo:anchor.2,number:2) else {
                reset();return .unavailable("未验证原始扩展双唱盘布局；不会猜测 / Layout or control unverified")
            }
            let d1=consume(left,number:1,wallTime:captureTime)
            let d2=consume(right,number:2,wallTime:captureTime)
            let known=d1.transport != .unknown && d2.transport != .unknown
            let status: String
            if !known { status="屏幕识别验证中：需要稳定播放控件和时间变化 / Verifying repeated visual observations" }
            else if d1.transport == .playing && d2.transport == .playing { status="两唱盘均在播放，无法判断主唱盘 / Both decks playing" }
            else if d1.transport == .stopped && d2.transport == .stopped { status="等待单个唱盘播放 / Waiting for one active deck" }
            else { status="原始扩展布局 · 屏幕实时识别（实验） / Visual live detection (experimental)" }
            return .init(decks:[d1,d2],status:status,capability:known)
        } catch {
            reset();return .unavailable("屏幕读取未验证 / Visual observation unavailable")
        }
    }

    private func consume(_ seen:Seen, number:Int,wallTime:Double)->LiveDeck {
        let sample=LiveVisualSample(identity:seen.identity,empty:seen.empty,seconds:seen.seconds,wallTime:wallTime,button:seen.button)
        var old=samples[number] ?? []
        if old.last?.identity != sample.identity { old=[] }
        old.append(sample);let last=Array(old.suffix(3));samples[number]=last
        let state:LiveDeck.Transport
        switch LivePlaybackEvidence.transport(last) {
        case .playing: state = .playing
        case .stopped: state = .stopped
        case .unknown: state = .unknown
        }
        return .init(number:number,title:seen.title,artist:seen.artist,transport:state,bpm:seen.bpm)
    }

    private func layout(_ words:[Word])->(CGRect,CGRect,CGRect)? {
        let logo=words.filter {
            let text=LiveAX.normalize($0.content)
            return text.contains("serato") && (0.25...0.76).contains($0.rect.midX) && $0.rect.midY>0.90
        }
        let left=words.filter {
            LiveAX.normalize($0.content)=="sync" && (0.23...0.32).contains($0.rect.midX) && (0.73...0.89).contains($0.rect.midY)
        }
        let right=words.filter {
            LiveAX.normalize($0.content)=="sync" && (0.62...0.72).contains($0.rect.midX) && (0.73...0.89).contains($0.rect.midY)
        }
        // The toolbar may contain more than one word with the brand. Require
        // the lowest brand anchor above the symmetric deck controls.
        guard left.count==1,right.count==1,let brand=logo.min(by:{$0.rect.midY<$1.rect.midY}),
              abs(left[0].rect.midY-right[0].rect.midY)<0.015,
              brand.rect.midY-left[0].rect.midY>0.07 else { return nil }
        return (left[0].rect,right[0].rect,brand.rect)
    }

    private func read(_ words:[Word],image:CGImage,sync:CGRect,logo:CGRect,number:Int)->Seen? {
        // Matches the user's original dual-deck *extended* reference only.
        // Reject alternate layouts, hidden controls or any unexpected hue.
        let x=sync.midX+0.073
        let button=buttonAt(image,x:x,y:sync.midY)
        guard button != .unknown else { return nil }
        let left=number==1
        let titleRange=left ? (0.024...0.32) : (0.59...0.88)
        let tempoRange=left ? (0.29...0.37) : (0.88...0.96)
        let topBand=words.filter {
            $0.rect.midY > sync.midY+0.018 && $0.rect.midY < logo.midY-0.013
        }
        let titles=topBand.filter {
            titleRange.contains($0.rect.midX) && $0.content.count>=2
        }
        let empty=titles.contains {
            let s=LiveAX.normalize($0.content)
            return s.contains("拖动曲目至此") || s.contains("拖动曲目到此") || s.contains("drag song") || s.contains("drag track")
        }
        if empty && button == .inactive {
            return Seen(title:"",artist:"",seconds:nil,button:button,empty:true,bpm:nil)
        }
        let identity=titles.filter { word in
            let v=LiveAX.normalize(word.content)
            return !["tap","sync","deck"].contains(v)
                && parseTime(v)==nil && Double(v)==nil
                && !v.contains("…") && !v.hasSuffix("...")
        }.sorted { $0.rect.midY > $1.rect.midY }
        // Require precisely two aligned text lines; split/merged OCR, unknown
        // artist, and clipped titles are not treated as song identities.
        guard identity.count==2,
              abs(identity[0].rect.minX-identity[1].rect.minX)<0.035,
              identity[0].rect.midY-identity[1].rect.midY>0.008 else { return nil }
        let times=topBand.filter { tempoRange.contains($0.rect.midX) }.compactMap { word -> Double? in parseTime(word.content) }
        guard times.count==1 else { return nil }
        let bpms=topBand.filter{tempoRange.contains($0.rect.midX)}.compactMap { w -> Double? in
            guard let d=Double(w.content),(30...300).contains(d) else { return nil }
            return d
        }
        return Seen(title:identity[0].content,artist:identity[1].content,seconds:times[0],button:button,empty:false,bpm:bpms.count==1 ? bpms[0] : nil)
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

    private func buttonAt(_ image:CGImage,x:CGFloat,y:CGFloat)->LiveVisualSample.Button {
        // Sample the interior, not the white triangle. Stock active Serato
        // playback control is saturated blue; inactive is neutral dark.
        // A custom accent, bright wallpaper or a non-stock UI is unsupported.
        let width=CGFloat(image.width),height=CGFloat(image.height)
        let roi=CGRect(x:(x-0.012)*width,y:(1-y-0.008)*height,width:0.024*width,height:0.016*height).integral
        guard let crop=image.cropping(to:roi),crop.width>0,crop.height>0 else { return .unknown }
        let w=16,h=16
        var pixels=[UInt8](repeating:0,count:w*h*4)
        return pixels.withUnsafeMutableBytes { data -> LiveVisualSample.Button in
            guard let ctx=CGContext(data:data.baseAddress,width:w,height:h,bitsPerComponent:8,bytesPerRow:w*4,
                                    space:CGColorSpaceCreateDeviceRGB(),bitmapInfo:CGImageAlphaInfo.premultipliedLast.rawValue)
            else { return .unknown }
            ctx.draw(crop,in:CGRect(x:0,y:0,width:CGFloat(w),height:CGFloat(h)))
            let bytes=data.bindMemory(to:UInt8.self)
            var blue=0,dark=0,total=0
            for j in 0..<h { for i in 0..<w where i<5 || i>10 {
                let k=(j*w+i)*4
                let r=Int(bytes[k]),g=Int(bytes[k+1]),b=Int(bytes[k+2])
                total+=1
                if b>=90,b>r*14/10,b>g*11/10 { blue+=1 }
                if max(r,max(g,b))<78,max(r,max(g,b))-min(r,min(g,b))<25 { dark+=1 }
            }}
            if Double(blue)/Double(total)>0.65 { return .active }
            if Double(dark)/Double(total)>0.80 { return .inactive }
            return .unknown
        }
    }
}
