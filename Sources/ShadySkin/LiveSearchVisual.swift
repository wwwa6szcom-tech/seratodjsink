import AppKit
import ApplicationServices
import CoreGraphics
import Foundation
import ScreenCaptureKit
import Vision
import ShadyCore

/// On an explicit Copy & Search click only. Qt can expose the entire Serato
/// window but not its focused search edit. In that case inspect the actual
/// library toolbar and selection/caret; pixels and OCR remain in memory.
@available(macOS 14.0, *)
enum LiveSearchVisual {
    private struct Frame {
        let image: CGImage
        let windowID: CGWindowID
        let field: SearchVisualEvidence.Field
        let stamp: TimeInterval
    }
    private struct RGB {
        let r:Int,g:Int,b:Int
        var dark:Bool { max(r,g,b)<75 }
        var neutralBright:Bool { min(r,g,b)>115 && max(r,g,b)-min(r,g,b)<40 }
        var scopeFill:Bool { max(r,g,b)>75 }
        var selectedFill:Bool { neutralBright || (max(r,g,b)>125 && max(r,g,b)-min(r,g,b)>45) }
    }
    private struct Pixels {
        let width:Int,height:Int
        let bytes:[UInt8]
        init?(_ image:CGImage,rect:CGRect) {
            guard let clipped=image.cropping(to:rect.integral) else { return nil }
            let w=clipped.width,h=clipped.height
            guard w>0,h>0,w*h<2_000_000 else { return nil }
            var data=[UInt8](repeating:0,count:w*h*4)
            let ok=data.withUnsafeMutableBytes { buffer -> Bool in
                guard let ctx=CGContext(data:buffer.baseAddress,width:w,height:h,bitsPerComponent:8,
                    bytesPerRow:w*4,space:CGColorSpaceCreateDeviceRGB(),
                    bitmapInfo:CGImageAlphaInfo.premultipliedLast.rawValue | CGBitmapInfo.byteOrder32Big.rawValue) else { return false }
                ctx.draw(clipped,in:CGRect(x:0,y:0,width:w,height:h));return true
            }
            guard ok else { return nil }
            width=w;height=h;bytes=data
        }
        func at(_ x:Int,_ y:Int)->RGB {
            let offset=(y*width+x)*4
            return .init(r:Int(bytes[offset]),g:Int(bytes[offset+1]),b:Int(bytes[offset+2]))
        }
        /// The active All scope is a filled button. Do not hard-code blue:
        /// custom Serato skins can make the confirmed button gray/red/etc.
        /// An outline plus text on black cannot fill most interior pixels.
        var scopeFilled:Bool {
            guard width>=8,height>=8 else { return false }
            var lit=0,total=0,filledRows=0
            for y in 2..<(height-2) {
                var row=0
                for x in 2..<(width-2) {
                    total+=1
                    if at(x,y).scopeFill { lit+=1;row+=1 }
                }
                if Double(row)/Double(width-4)>0.75 { filledRows+=1 }
            }
            return total>0 && Double(lit)/Double(total)>0.62 &&
                Double(filledRows)/Double(height-4)>0.48
        }
        /// Selection is a solid highlighted strip, not a string of white
        /// letters. Require a broad run on at least several adjacent rows.
        func selection(glyph:Double)->Bool {
            let minWidth=max(10,Int(glyph*0.95))
            let minRows=max(3,Int(glyph*0.16))
            var previous:[ClosedRange<Int>]=[], consecutive=0
            for y in 0..<height {
                var start:Int?=nil,runs:[ClosedRange<Int>]=[]
                for x in 0...width {
                    if x<width,at(x,y).selectedFill { if start==nil { start=x } }
                    else if let s=start { if x-s>=minWidth { runs.append(s...(x-1)) };start=nil }
                }
                if !runs.isEmpty && (previous.isEmpty || runs.contains(where: { r in previous.contains(where: { $0.overlaps(r) }) })) {
                    consecutive+=1
                    if consecutive>=minRows { return true }
                } else { consecutive=runs.isEmpty ? 0 : 1 }
                previous=runs
            }
            return false
        }
        /// When a search is empty, Ctrl+F presents a narrow insertion caret
        /// at its left edge. Do not mistake a regular glyph for a caret: the
        /// majority of the rest of the edit must be black.
        func emptyCaret(glyph:Double)->Bool {
            let maxX=min(width-3,max(3,Int(glyph*1.1)))
            let minRun=max(6,Int(glyph*0.72))
            guard maxX>=2 else { return false }
            var brightElsewhere=0,total=0
            if maxX+4<width {
                for y in 0..<height { for x in (maxX+4)..<width {
                    total+=1;if !at(x,y).dark { brightElsewhere+=1 }
                }}
            }
            guard total>0,Double(brightElsewhere)/Double(total)<0.018 else { return false }
            for x in 1...maxX {
                var count=0
                for y in 0..<height {
                    if at(x,y).neutralBright { count+=1 }
                    else { count=0 }
                    if count>=minRun { return true }
                }
            }
            return false
        }
    }

    private static func read(_ image:CGImage,rect:CGRect)->[SearchVisualEvidence.Token] {
        let region=rect.integral
        guard let cropped=image.cropping(to:region) else { return [] }
        let req=VNRecognizeTextRequest()
        req.recognitionLevel = .accurate
        req.recognitionLanguages=["en-US","zh-Hans"]
        req.usesLanguageCorrection=false
        req.minimumTextHeight=0.008
        guard (try? VNImageRequestHandler(cgImage:cropped,options:[:]).perform([req])) != nil else { return [] }
        let labels=["files","prepare","history","all","文件","准备","历史","全部"]
        var tokens:[SearchVisualEvidence.Token]=[]
        func convert(_ r:CGRect)->CGRect {
            .init(x:region.minX+r.minX*region.width,y:region.minY+(1-r.maxY)*region.height,
                  width:r.width*region.width,height:r.height*region.height)
        }
        for observation in req.results ?? [] {
            guard let candidate=observation.topCandidates(1).first,candidate.confidence>=0.72 else { continue }
            let s=candidate.string
            for label in labels {
                guard let range=s.range(of:label,options:[.caseInsensitive]),
                      let box=try? candidate.boundingBox(for:range) else { continue }
                // Require isolated words in English; "all" in a song is not a control.
                if label.utf8.allSatisfy({$0<128}) {
                    if range.lowerBound>s.startIndex,s[s.index(before:range.lowerBound)].isLetter { continue }
                    if range.upperBound<s.endIndex,s[range.upperBound].isLetter { continue }
                }
                tokens.append(.init(label,convert(box.boundingBox)))
            }
        }
        return tokens
    }

    private static func capture(_ pid:pid_t) async -> Frame? {
        guard CGPreflightScreenCaptureAccess(),
              let content=try? await SCShareableContent.excludingDesktopWindows(true,onScreenWindowsOnly:true) else { return nil }
        let candidates=content.windows.filter {
            $0.owningApplication?.processID==pid && $0.frame.width>=950 && $0.frame.height>=560 &&
            (($0.title ?? "").lowercased().contains("serato dj pro"))
        }
        guard candidates.count==1,let w=candidates.first else { return nil }
        let filter=SCContentFilter(desktopIndependentWindow:w)
        let config=SCStreamConfiguration()
        let scale=min(2.0,2880.0/w.frame.width)
        config.width=Int(w.frame.width*scale);config.height=Int(w.frame.height*scale)
        config.showsCursor=false;config.capturesAudio=false;config.ignoreShadowsSingleWindow=true
        guard let image=try? await SCScreenshotManager.captureImage(contentFilter:filter,configuration:config) else { return nil }
        let stamp=ProcessInfo.processInfo.systemUptime
        let width=Double(image.width),height=Double(image.height)
        let crop=CGRect(x:width*0.53,y:height*0.27,width:width*0.47,height:height*0.57)
        guard let field=SearchVisualEvidence.locate(read(image,rect:crop),width:width,height:height),
              let badge=Pixels(image,rect:field.all.insetBy(dx:-field.glyphHeight*0.24,dy:-field.glyphHeight*0.25)),
              badge.scopeFilled else { return nil }
        return .init(image:image,windowID:w.windowID,field:field,stamp:stamp)
    }

    /// Re-read distinct pixels on the exact Serato window. Only a positively
    /// selected entry or empty insertion caret is accepted, not just a
    /// visible search box or a guessed screen coordinate.
    static func pasteVerified(query:String,pid:pid_t,session:String) async -> String {
        let fallback="已复制歌名和艺人；无法验证 Serato 搜索框，请手动粘贴 / Copied title and artist; search focus unverified"
        guard !query.isEmpty,query.count<=500,query.unicodeScalars.allSatisfy({!CharacterSet.controlCharacters.contains($0)}),
              CGPreflightScreenCaptureAccess(),LiveAX.searchWindowStillVerified(pid:pid,session:session) else { return fallback }
        var verified:Frame?
        for _ in 0..<2 {
            if let frame=await capture(pid),
               let pixels=Pixels(frame.image,rect:frame.field.input),
               pixels.selection(glyph:frame.field.glyphHeight) || pixels.emptyCaret(glyph:frame.field.glyphHeight) {
                verified=frame;break
            }
            try? await Task.sleep(nanoseconds:120_000_000)
        }
        guard let frame=verified,ProcessInfo.processInfo.systemUptime-frame.stamp<1.25,
              LiveAX.searchWindowStillVerified(pid:pid,session:session) else { return fallback }
        // The clipboard already contains the exact full query. Never alter
        // or overwrite anything the DJ copied after this explicit click.
        let board=NSPasteboard.general
        guard board.string(forType:.string)==query else { return fallback }
        let before=board.changeCount
        guard LiveAX.searchWindowStillVerified(pid:pid,session:session),
              board.changeCount==before,board.string(forType:.string)==query,
              let down=CGEvent(keyboardEventSource:nil,virtualKey:9,keyDown:true),
              let up=CGEvent(keyboardEventSource:nil,virtualKey:9,keyDown:false) else { return fallback }
        down.flags = .maskCommand;up.flags = .maskCommand
        down.postToPid(pid);up.postToPid(pid)
        try? await Task.sleep(nanoseconds:450_000_000)
        // Confirm actual query OCR on exact same Serato window; when too
        // long/truncated or OCR uncertain report paste, not verified success.
        if let next=await capture(pid),next.windowID==frame.windowID,
           let cropped=next.image.cropping(to:next.field.input.integral) {
            let req=VNRecognizeTextRequest();req.recognitionLevel = .accurate
            req.recognitionLanguages=["en-US","zh-Hans"];req.usesLanguageCorrection=false
            if (try? VNImageRequestHandler(cgImage:cropped,options:[:]).perform([req])) != nil {
                let actual=(req.results ?? []).compactMap{$0.topCandidates(1).first?.string}.joined(separator:" ")
                if LiveAX.normalize(actual)==LiveAX.normalize(query) {
                    return "已复制并搜索完整歌名和艺人 / Copied and searched full title and artist"
                }
            }
        }
        return "已粘贴至 Serato 搜索框；搜索文字未能完整验证 / Pasted into Serato; query not fully verified"
    }
}
