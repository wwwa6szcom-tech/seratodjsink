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
        let bounds: CGRect
        let scope: SearchVisualEvidence.Scope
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
        var scope:SearchVisualEvidence.Scope {
            let light=(0..<(width*height)).map {
                max(bytes[$0*4],max(bytes[$0*4+1],bytes[$0*4+2]))
            }
            return SearchVisualEvidence.scope(width:width,height:height,brightness:light)
        }
        func changed(from earlier:Pixels)->Bool {
            guard width==earlier.width,height==earlier.height else { return false }
            // Distinguish an unchanged inactive selection / printed glyphs
            // from newly visible input feedback. A caret can be one pixel
            // wide, but must change several pixels, not a compression speck.
            var count=0
            for i in stride(from:0,to:bytes.count,by:4) {
                let difference=abs(Int(bytes[i])-Int(earlier.bytes[i])) +
                    abs(Int(bytes[i+1])-Int(earlier.bytes[i+1])) +
                    abs(Int(bytes[i+2])-Int(earlier.bytes[i+2]))
                if difference>100 { count+=1;if count>=8 { return true } }
            }
            return false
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

    /// Independent on-screen ownership check: the actual captured window
    /// must be the first window at the target point. Refuse overlays, sheets,
    /// competing Serato windows, moved/resized windows or a changed front app.
    private static func windowStillVerified(_ frame:Frame,pid:pid_t,session:String,
                                            at point:CGPoint?=nil)->Bool {
        guard LiveAX.searchWindowStillVerified(pid:pid,session:session),
              ProcessInfo.processInfo.systemUptime-frame.stamp<2,
              let windows=CGWindowListCopyWindowInfo([.optionOnScreenOnly,.excludeDesktopElements],kCGNullWindowID) as? [[String:Any]]
        else { return false }
        var found=false
        for info in windows {
            guard let rawBounds=info[kCGWindowBounds as String] as? [String:Any],
                  let box=CGRect(dictionaryRepresentation:rawBounds as CFDictionary),
                  let number=(info[kCGWindowNumber as String] as? NSNumber)?.uint32Value,
                  let owner=(info[kCGWindowOwnerPID as String] as? NSNumber)?.int32Value else { continue }
            if let point,box.contains(point),number != frame.windowID { return false }
            if number==frame.windowID {
                guard owner==pid,(info[kCGWindowLayer as String] as? NSNumber)?.intValue==0,
                      abs(box.minX-frame.bounds.minX)<2,abs(box.minY-frame.bounds.minY)<2,
                      abs(box.width-frame.bounds.width)<2,abs(box.height-frame.bounds.height)<2,
                      point.map({ box.contains($0) }) ?? true else { return false }
                found=true;break
            }
        }
        return found
    }

    private static func capture(_ pid:pid_t,session:String) async -> Frame? {
        guard CGPreflightScreenCaptureAccess(),LiveAX.searchWindowStillVerified(pid:pid,session:session),
              let content=try? await SCShareableContent.excludingDesktopWindows(true,onScreenWindowsOnly:true) else { return nil }
        // Full-screen Serato can have an empty title. Require one large
        // owned window, then authenticate via actual toolbar and window ID.
        let candidates=content.windows.filter {
            $0.owningApplication?.processID==pid && $0.frame.width>=950 && $0.frame.height>=560
        }
        guard candidates.count==1,let w=candidates.first else { return nil }
        if let title=w.title,!title.isEmpty,!title.lowercased().contains("serato dj pro") { return nil }
        let filter=SCContentFilter(desktopIndependentWindow:w)
        let config=SCStreamConfiguration()
        let scale=min(2.0,2880.0/w.frame.width)
        config.width=Int(w.frame.width*scale);config.height=Int(w.frame.height*scale)
        config.showsCursor=false;config.capturesAudio=false;config.ignoreShadowsSingleWindow=true
        guard let image=try? await SCScreenshotManager.captureImage(contentFilter:filter,configuration:config) else { return nil }
        let stamp=ProcessInfo.processInfo.systemUptime
        let width=Double(image.width),height=Double(image.height)
        let crop=CGRect(x:width*0.53,y:height*0.27,width:width*0.47,height:height*0.57)
        guard let field=SearchVisualEvidence.locate(read(image,rect:crop),width:width,height:height) else { return nil }
        // Try several small inset expansions of the identified All label:
        // the actual button edge varies with Retina scaling and themes.
        let states=[0.24,0.40,0.56].compactMap { inset -> SearchVisualEvidence.Scope? in
            Pixels(image,rect:field.all.insetBy(dx:-field.glyphHeight*inset,dy:-field.glyphHeight*inset))?.scope
        }
        // A positively outlined badge takes precedence over a smaller
        // OCR glyph crop; its dark interior cannot authorize a paste.
        let scope:SearchVisualEvidence.Scope = states.contains(.outlined) ? .outlined :
            states.filter{$0 == .selected}.count>=2 ? .selected : .unknown
        let frame=Frame(image:image,windowID:w.windowID,field:field,bounds:w.frame,scope:scope,stamp:stamp)
        guard windowStillVerified(frame,pid:pid,session:session) else { return nil }
        return frame
    }

    private static func sameToolbar(_ a:Frame,_ b:Frame)->Bool {
        a.windowID==b.windowID && a.bounds==b.bounds &&
        abs(a.field.all.midX-b.field.all.midX)<=a.field.glyphHeight*0.55 &&
        abs(a.field.all.midY-b.field.all.midY)<=a.field.glyphHeight*0.55 &&
        abs(a.field.input.minX-b.field.input.minX)<=a.field.glyphHeight
    }

    private static func target(_ frame:Frame,_ local:CGPoint,pid:pid_t,session:String)->CGPoint? {
        guard let point=SearchVisualEvidence.screenPoint(local,imageWidth:Double(frame.image.width),
                imageHeight:Double(frame.image.height),window:frame.bounds),
              windowStillVerified(frame,pid:pid,session:session,at:point) else { return nil }
        return point
    }

    /// Mouse events only on freshly located and unobstructed toolbar
    /// controls; send to exact owner PID, not a global input event.
    private static func click(_ frame:Frame,local:CGPoint,pid:pid_t,session:String,count:Int=1)->Bool {
        guard let point=target(frame,local,pid:pid,session:session),count==1 || count==2 else { return false }
        for state in 1...count {
            guard windowStillVerified(frame,pid:pid,session:session,at:point),
                  let down=CGEvent(mouseEventSource:nil,mouseType:.leftMouseDown,mouseCursorPosition:point,mouseButton:.left),
                  let up=CGEvent(mouseEventSource:nil,mouseType:.leftMouseUp,mouseCursorPosition:point,mouseButton:.left)
            else { return false }
            down.setIntegerValueField(.mouseEventClickState,value:Int64(state))
            up.setIntegerValueField(.mouseEventClickState,value:Int64(state))
            down.postToPid(pid);up.postToPid(pid)
        }
        return true
    }

    private static func key(_ code:CGKeyCode,frame:Frame,pid:pid_t,session:String,point:CGPoint)->Bool {
        guard windowStillVerified(frame,pid:pid,session:session,at:point),
              let down=CGEvent(keyboardEventSource:nil,virtualKey:code,keyDown:true),
              let up=CGEvent(keyboardEventSource:nil,virtualKey:code,keyDown:false) else { return false }
        down.flags = .maskCommand;up.flags = .maskCommand
        down.postToPid(pid);up.postToPid(pid)
        return true
    }

    /// Only explicit user clicks reach here. Verify outline -> selected All
    /// when needed, click the verified input, then obtain actual focus proof.
    /// A failed check leaves the complete query on the user's clipboard.
    static func pasteVerified(query:String,pid:pid_t,session:String) async -> String {
        let fallback="已复制歌名和艺人；无法验证 Serato 搜索框，请手动粘贴 / Copied title and artist; search focus unverified"
        let board=NSPasteboard.general
        guard !query.isEmpty,query.count<=500,query.unicodeScalars.allSatisfy({!CharacterSet.controlCharacters.contains($0)}),
              CGPreflightScreenCaptureAccess(),LiveAX.searchWindowStillVerified(pid:pid,session:session),
              board.string(forType:.string)==query else { return fallback }
        let clipboard=board.changeCount
        func clipboardUnchanged()->Bool { board.changeCount==clipboard && board.string(forType:.string)==query }
        guard var frame=await capture(pid,session:session),clipboardUnchanged() else { return fallback }
        if frame.scope == .outlined {
            let p=CGPoint(x:frame.field.all.midX,y:frame.field.all.midY)
            guard click(frame,local:p,pid:pid,session:session) else { return fallback }
            try? await Task.sleep(nanoseconds:150_000_000)
            guard let selected=await capture(pid,session:session),sameToolbar(frame,selected),
                  selected.scope == .selected,clipboardUnchanged() else { return fallback }
            frame=selected
        }
        guard frame.scope == .selected else { return fallback }
        // A double click near the start of the dynamically located edit can
        // select an existing word. For an empty edit prove the caret instead.
        let local=CGPoint(x:frame.field.input.minX+frame.field.glyphHeight*0.45,y:frame.field.input.midY)
        guard let beforeFocus=Pixels(frame.image,rect:frame.field.input),
              click(frame,local:local,pid:pid,session:session,count:2) else { return fallback }
        try? await Task.sleep(nanoseconds:100_000_000)
        var proof:Frame?
        for _ in 0..<3 {
            if let candidate=await capture(pid,session:session),sameToolbar(frame,candidate),
               candidate.scope == .selected,let pixels=Pixels(candidate.image,rect:frame.field.input),
               pixels.changed(from:beforeFocus),pixels.selection(glyph:candidate.field.glyphHeight) || pixels.emptyCaret(glyph:candidate.field.glyphHeight) {
                proof=candidate;break
            }
            try? await Task.sleep(nanoseconds:110_000_000)
        }
        guard let focused=proof,clipboardUnchanged(),
              let point=target(focused,local,pid:pid,session:session) else { return fallback }
        // Only after actual input focus evidence: select the full previous
        // query (not just the double-clicked word). Re-read the field before
        // sending Cmd+V; an empty field remains a proven insertion caret.
        guard key(0,frame:focused,pid:pid,session:session,point:point) else { return fallback }
        try? await Task.sleep(nanoseconds:100_000_000)
        guard let selected=await capture(pid,session:session),sameToolbar(focused,selected),
              selected.scope == .selected,let pixels=Pixels(selected.image,rect:selected.field.input),
              pixels.selection(glyph:selected.field.glyphHeight) || pixels.emptyCaret(glyph:selected.field.glyphHeight),
              clipboardUnchanged(),let pastePoint=target(selected,local,pid:pid,session:session) else { return fallback }
        guard key(9,frame:selected,pid:pid,session:session,point:pastePoint) else { return fallback }
        try? await Task.sleep(nanoseconds:450_000_000)
        if let next=await capture(pid,session:session),sameToolbar(selected,next),next.scope == .selected,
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
        return "已尝试粘贴至 Serato 全部搜索；文字未能完整验证 / Paste attempted; query not fully verified"
    }
}
