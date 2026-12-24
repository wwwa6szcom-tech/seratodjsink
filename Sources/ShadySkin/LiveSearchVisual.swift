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
        let bounds: CGRect // verified captured content in screen points
        let windowBounds: CGRect // underlying CG window, not cropped content
        let scope: SearchVisualEvidence.Scope
        let stamp: TimeInterval
    }
    private struct Capture {
        let frame:Frame?
        let zh:String
        let en:String
        static func fail(_ zh:String,_ en:String)->Capture { .init(frame:nil,zh:zh,en:en) }
        static func ok(_ frame:Frame)->Capture { .init(frame:frame,zh:"",en:"") }
    }
    private struct RGB {
        let r:Int,g:Int,b:Int
        var dark:Bool { max(r,g,b)<75 }
        var neutralBright:Bool { min(r,g,b)>115 && max(r,g,b)-min(r,g,b)<40 }
        var scopeFill:Bool { max(r,g,b)>75 }
        var selectedFill:Bool { neutralBright || (max(r,g,b)>85 && max(r,g,b)-min(r,g,b)>35) }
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
            SearchVisualEvidence.scope(width:width,height:height,rgba:bytes)
        }
        func newCaret(from earlier:Pixels,glyph:Double)->Bool {
            guard width==earlier.width,height==earlier.height else { return false }
            return SearchVisualEvidence.newCaret(width:width,height:height,before:earlier.bytes,
                                                 after:bytes,glyphHeight:glyph)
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
            let minRows=max(5,Int(glyph*0.36))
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

    }

    private static func read(_ image:CGImage,rect:CGRect,upscale:Bool=false,confidence:Float=0.72)->[SearchVisualEvidence.Token] {
        let region=rect.intersection(CGRect(x:0,y:0,width:CGFloat(image.width),height:CGFloat(image.height))).integral
        guard !region.isEmpty,let cropped=image.cropping(to:region) else { return [] }
        var ocrImage=cropped
        if upscale {
            let w=cropped.width*2,h=cropped.height*2
            if w*h<=5_000_000,
               let ctx=CGContext(data:nil,width:w,height:h,bitsPerComponent:8,bytesPerRow:w*4,
                                 space:CGColorSpaceCreateDeviceRGB(),bitmapInfo:CGImageAlphaInfo.premultipliedLast.rawValue) {
                ctx.interpolationQuality = .high
                ctx.draw(cropped,in:CGRect(x:0,y:0,width:CGFloat(w),height:CGFloat(h)))
                if let scaled=ctx.makeImage() { ocrImage=scaled }
            }
        }
        let req=VNRecognizeTextRequest()
        req.recognitionLevel = .accurate
        req.recognitionLanguages=upscale ? ["zh-Hans","en-US"] : ["en-US","zh-Hans"]
        req.usesLanguageCorrection=false
        req.minimumTextHeight=0.008
        guard (try? VNImageRequestHandler(cgImage:ocrImage,options:[:]).perform([req])) != nil else { return [] }
        let labels=["files","prepare","history","all","search","文件","准备","历史","全部","搜索"]
        var tokens:[SearchVisualEvidence.Token]=[]
        func convert(_ r:CGRect)->CGRect {
            .init(x:region.minX+r.minX*region.width,y:region.minY+(1-r.maxY)*region.height,
                  width:r.width*region.width,height:r.height*region.height)
        }
        for observation in req.results ?? [] {
            guard let candidate=observation.topCandidates(1).first,candidate.confidence>=confidence else { continue }
            let s=candidate.string
            for label in labels {
                let variants = label.utf8.allSatisfy({$0<128}) ? [label] : [label,label.map(String.init).joined(separator:" ")]
                guard let range=variants.compactMap({s.range(of:$0,options:[.caseInsensitive])}).first else { continue }
                let glyphBox: CGRect
                if let box=try? candidate.boundingBox(for:range) { glyphBox=box.boundingBox }
                else if s.lowercased().filter({!$0.isWhitespace})==label.lowercased() { glyphBox=observation.boundingBox }
                else { continue }
                // Require isolated words in English; "all" in a song is not a control.
                if label.utf8.allSatisfy({$0<128}) {
                    if range.lowerBound>s.startIndex,s[s.index(before:range.lowerBound)].isLetter { continue }
                    if range.upperBound<s.endIndex,s[range.upperBound].isLetter { continue }
                }
                tokens.append(.init(label,convert(glyphBox)))
            }
        }
        return tokens
    }

    /// Independent on-screen ownership check: the actual captured window
    /// must be the first window at the target point. Refuse overlays, sheets,
    /// competing Serato windows, moved/resized windows or a changed front app.
    private static func windowIssue(_ frame:Frame,pid:pid_t,session:String,
                                    at point:CGPoint?=nil)->Capture? {
        guard LiveAX.searchWindowStillVerified(pid:pid,session:session) else {
            return .fail("Serato 前台会话已变化","front Serato session changed")
        }
        guard ProcessInfo.processInfo.systemUptime-frame.stamp<2 else {
            return .fail("搜索画面已过期","search image stale")
        }
        guard let windows=CGWindowListCopyWindowInfo([.optionOnScreenOnly,.excludeDesktopElements],kCGNullWindowID) as? [[String:Any]]
        else { return .fail("无法读取窗口归属","window ownership listing unavailable") }
        for info in windows {
            guard let rawBounds=info[kCGWindowBounds as String] as? [String:Any],
                  let box=CGRect(dictionaryRepresentation:rawBounds as CFDictionary),
                  let number=(info[kCGWindowNumber as String] as? NSNumber)?.uint32Value,
                  let owner=(info[kCGWindowOwnerPID as String] as? NSNumber)?.int32Value else { continue }
            if let point,box.contains(point),number != frame.windowID {
                return .fail("目标被其他窗口遮挡","target obstructed by another window")
            }
            if number==frame.windowID {
                guard owner==pid,(info[kCGWindowLayer as String] as? NSNumber)?.intValue==0 else {
                    return .fail("Serato 窗口归属或层级不匹配","Serato window owner/layer mismatch")
                }
                guard abs(box.minX-frame.windowBounds.minX)<2,abs(box.minY-frame.windowBounds.minY)<2,
                      abs(box.width-frame.windowBounds.width)<2,abs(box.height-frame.windowBounds.height)<2,
                      point.map({box.contains($0)}) ?? true else {
                    return .fail("Serato 窗口位置或尺寸已变化","Serato window geometry changed")
                }
                return nil
            }
        }
        return .fail("未找到已捕获的 Serato 窗口","captured Serato window not on screen")
    }
    private static func windowStillVerified(_ frame:Frame,pid:pid_t,session:String,at point:CGPoint?=nil)->Bool {
        windowIssue(frame,pid:pid,session:session,at:point)==nil
    }

    private static func merged(_ first:[SearchVisualEvidence.Token],_ second:[SearchVisualEvidence.Token])->[SearchVisualEvidence.Token] {
        var result=first
        for token in second where !result.contains(where: {
            $0.text==token.text && abs($0.rect.midX-token.rect.midX)<=max($0.rect.height,token.rect.height)*0.65 &&
            abs($0.rect.midY-token.rect.midY)<=max($0.rect.height,token.rect.height)*0.65
        }) { result.append(token) }
        return result
    }

    private static func scope(_ image:CGImage,_ field:SearchVisualEvidence.Field)->SearchVisualEvidence.Scope {
        let states=[0.08,0.16,0.24,0.32,0.42].compactMap { inset -> SearchVisualEvidence.Scope? in
            Pixels(image,rect:field.badge.insetBy(dx:-field.glyphHeight*inset,dy:-field.glyphHeight*inset))?.scope
        }
        return states.contains(.outlined) ? .outlined : states.filter{$0 == .selected}.count>=2 ? .selected : .unknown
    }

    private static func capture(_ pid:pid_t,session:String,reference:SearchVisualEvidence.Field?=nil,keyboardFocused:Bool=false) async -> Capture {
        guard CGPreflightScreenCaptureAccess() else { return .fail("屏幕录制未授权","screen capture permission missing") }
        guard LiveAX.searchWindowStillVerified(pid:pid,session:session) else { return .fail("Serato 前台会话无法核验","front Serato session unverified") }
        guard let content=try? await SCShareableContent.excludingDesktopWindows(true,onScreenWindowsOnly:true)
        else { return .fail("无法列出可捕获窗口","capture window listing failed") }
        let owned=content.windows.filter { $0.owningApplication?.processID==pid }
        let candidates=owned.filter {
            $0.frame.width>=950 && $0.frame.height>=560 &&
            (($0.title ?? "").isEmpty || ($0.title ?? "").lowercased().contains("serato dj pro"))
        }
        guard candidates.count==1,let w=candidates.first else {
            return .fail("Serato 主窗口数量不唯一（\(candidates.count)）","Serato main window count is \(candidates.count)")
        }
        let filter=SCContentFilter(desktopIndependentWindow:w)
        let contentRect=filter.contentRect,pointScale=CGFloat(filter.pointPixelScale)
        // ScreenCaptureKit supplies content geometry separately from SCWindow.
        // Same-size content can be mapped to the verified on-screen window.
        // A genuine screen-point subrect must be fully within that window.
        // Ambiguous clipping/shadow/local offsets are refused, not stretched.
        guard let bounds=SearchVisualEvidence.captureBounds(window:w.frame,content:contentRect),
              pointScale.isFinite,pointScale>0 else {
            return .fail("屏幕捕获范围与 Serato 窗口不匹配","capture content/window geometry mismatch")
        }
        let config=SCStreamConfiguration()
        let scale=min(pointScale,2880.0/bounds.width)
        config.width=Int((bounds.width*scale).rounded())
        config.height=Int((bounds.height*scale).rounded())
        config.showsCursor=false;config.capturesAudio=false;config.ignoreShadowsSingleWindow=true
        config.scalesToFit=true
        if #available(macOS 15.0,*) { config.preservesAspectRatio=true }
        guard let image=try? await SCScreenshotManager.captureImage(contentFilter:filter,configuration:config) else {
            return .fail("Serato 单帧截图失败","Serato screenshot capture failed")
        }
        let stamp=ProcessInfo.processInfo.systemUptime
        let width=Double(image.width),height=Double(image.height)
        guard abs(image.width-config.width)<=2,abs(image.height-config.height)<=2,
              SearchVisualEvidence.screenPoint(.zero,imageWidth:width,imageHeight:height,window:bounds) != nil else {
            return .fail("截图像素尺寸与内容比例不匹配","screenshot pixel/aspect mismatch")
        }
        if keyboardFocused {
            // Control-F on the verified Serato 4.0.0 main window selects
            // global search and highlights its query. Locate the resulting
            // outline and filled scope badge anywhere along the right side.
            let roi=CGRect(x:floor(width*0.63),y:floor(height*0.22),
                           width:width-floor(width*0.63),height:floor(height*0.66)).integral
            guard let pixels=Pixels(image,rect:roi),
                  let field=SearchVisualEvidence.focusedField(width:pixels.width,height:pixels.height,
                      rgba:pixels.bytes,origin:roi.origin,windowSize:CGSize(width:width,height:height))
            else { return .fail("快捷键后的搜索焦点未确认","focused search outline not verified") }
            let frame=Frame(image:image,windowID:w.windowID,field:field,bounds:bounds,windowBounds:w.frame,
                            scope:.selected,stamp:stamp)
            if let issue=windowIssue(frame,pid:pid,session:session) { return issue }
            return .ok(frame)
        }
        let narrow=CGRect(x:width*0.70,y:height*0.55,width:width*0.30,height:height*0.11)
        let broad=CGRect(x:width*0.53,y:height*0.27,width:width*0.47,height:height*0.57)
        let previous=reference.map {
            CGRect(x:max(0,$0.all.midX-$0.glyphHeight*18),y:$0.all.midY-$0.glyphHeight*2.7,
                   width:width-max(0,$0.all.midX-$0.glyphHeight*18),height:$0.glyphHeight*5.4)
        }
        // First scan the known row from the immediately preceding capture
        // or the observed extended-mode area. OCR upscaling changes only
        // recognition resolution, never the event coordinate transform.
        var tokens=read(image,rect:previous ?? narrow,upscale:true,confidence:0.60)
        func candidate()->SearchVisualEvidence.Field? {
            SearchVisualEvidence.locate(tokens,width:width,height:height) ??
            SearchVisualEvidence.locateAnchored(tokens,width:width,height:height)
        }
        var field=candidate()
        if field==nil {
            // History or the empty search placeholder provides a second
            // small ROI for dim Chinese All text before scanning the broad area.
            if let anchor=tokens.first(where:{["history","历史","search","搜索"].contains($0.text)}) {
                let h=anchor.rect.height
                let x=max(0,anchor.rect.midX-h*16)
                let row=CGRect(x:x,y:anchor.rect.midY-h*2.8,width:width-x,height:h*5.6)
                tokens=merged(tokens,read(image,rect:row,upscale:true,confidence:0.55))
                field=candidate()
            }
        }
        if field==nil {
            tokens=merged(tokens,read(image,rect:broad))
            field=candidate()
        }
        guard let located=field else {
            let hasHistory=tokens.contains{["history","历史"].contains($0.text)}
            let hasAll=tokens.contains{["all","全部"].contains($0.text)}
            if !hasHistory { return .fail("未识别历史标签","History label not recognized") }
            if !hasAll { return .fail("未识别全部标签","All label not recognized") }
            return .fail("历史与全部标签位置不唯一或不匹配","History/All geometry ambiguous")
        }
        let badgeScope=scope(image,located)
        if located.anchored {
            guard badgeScope != .unknown else { return .fail("全部标签已识别但徽标状态未知","All badge shape/scope unverified") }
            guard let icon=Pixels(image,rect:located.icon),
                  SearchVisualEvidence.magnifier(width:icon.width,height:icon.height,rgba:icon.bytes,glyphHeight:located.glyphHeight) else {
                return .fail("历史及全部已识别，但放大镜形状未核验","History/All recognized; magnifier shape unverified")
            }
            guard let edit=Pixels(image,rect:located.editBoundary),
                  SearchVisualEvidence.editBorder(width:edit.width,height:edit.height,rgba:edit.bytes) else {
                return .fail("搜索输入框边框未核验","search edit boundary unverified")
            }
        }
        let frame=Frame(image:image,windowID:w.windowID,field:located,bounds:bounds,windowBounds:w.frame,
                        scope:badgeScope,stamp:stamp)
        if let issue=windowIssue(frame,pid:pid,session:session) { return issue }
        return .ok(frame)
    }

    private static func sameToolbar(_ a:Frame,_ b:Frame)->Bool {
        a.windowID==b.windowID && a.bounds==b.bounds &&
        abs(a.field.all.midX-b.field.all.midX)<=a.field.glyphHeight*0.55 &&
        abs(a.field.all.midY-b.field.all.midY)<=a.field.glyphHeight*0.55 &&
        abs(a.field.input.minX-b.field.input.minX)<=a.field.glyphHeight*1.35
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

    private static func key(_ code:CGKeyCode,frame:Frame,pid:pid_t,session:String,point:CGPoint,flags:CGEventFlags = .maskCommand)->Bool {
        guard windowStillVerified(frame,pid:pid,session:session,at:point),
              let down=CGEvent(keyboardEventSource:nil,virtualKey:code,keyDown:true),
              let up=CGEvent(keyboardEventSource:nil,virtualKey:code,keyDown:false) else { return false }
        down.flags = flags;up.flags = flags
        down.postToPid(pid);up.postToPid(pid)
        return true
    }

    /// Only explicit user clicks reach here. Verify outline -> selected All
    /// when needed, click the verified input, then obtain actual focus proof.
    /// A failed check leaves the complete query on the user's clipboard.
    static func pasteVerified(query:String,pid:pid_t,session:String) async -> String {
        func fallback(_ zh:String,_ en:String)->String {
            "已复制歌名和艺人；\(zh)，请手动粘贴 / Copied title and artist; \(en), paste manually"
        }
        let board=NSPasteboard.general
        guard !query.isEmpty,query.count<=500,query.unicodeScalars.allSatisfy({!CharacterSet.controlCharacters.contains($0)}),
              CGPreflightScreenCaptureAccess(),LiveAX.searchWindowStillVerified(pid:pid,session:session),
              board.string(forType:.string)==query else { return fallback("授权、前台窗口或剪贴板无法核验","permissions, front window or clipboard unverified") }
        let clipboard=board.changeCount
        func clipboardUnchanged()->Bool { board.changeCount==clipboard && board.string(forType:.string)==query }
        // On ACKARY's actual Serato 4.0.0 Mac, Ctrl-F immediately selected
        // All and focused/selected the existing query; Cmd-F did not.
        // Send only this non-destructive shortcut to the verified owner.
        // Do not paste until its unique focused widget has been observed.
        if let running=LiveAX.runningSerato(),running.session==session,
           running.app.processIdentifier==pid,LiveAX.hasOwnedMainWindow(running),
           let down=CGEvent(keyboardEventSource:nil,virtualKey:3,keyDown:true),
           let up=CGEvent(keyboardEventSource:nil,virtualKey:3,keyDown:false),
           LiveAX.searchWindowStillVerified(pid:pid,session:session),clipboardUnchanged() {
            down.flags = .maskControl;up.flags = .maskControl
            down.postToPid(pid);up.postToPid(pid)
            try? await Task.sleep(nanoseconds:160_000_000)
            for _ in 0..<2 {
                let captureResult=await capture(pid,session:session,keyboardFocused:true)
                if let focused=captureResult.frame,clipboardUnchanged() {
                    let local=CGPoint(x:focused.field.input.midX,y:focused.field.input.midY)
                    if let point=target(focused,local,pid:pid,session:session),
                       key(9,frame:focused,pid:pid,session:session,point:point) {
                        // Never retry a possibly successful paste. Read the
                        // specific query afterwards only for confirmation.
                        try? await Task.sleep(nanoseconds:350_000_000)
                        if let next=(await capture(pid,session:session,keyboardFocused:true)).frame,
                           sameToolbar(focused,next),
                           let cropped=next.image.cropping(to:next.field.input.integral) {
                            let req=VNRecognizeTextRequest();req.recognitionLevel = .accurate
                            req.usesLanguageCorrection=false
                            if (try? VNImageRequestHandler(cgImage:cropped,options:[:]).perform([req])) != nil {
                                let actual=(req.results ?? []).compactMap{$0.topCandidates(1).first?.string}.joined(separator:" ")
                                if LiveAX.normalize(actual)==LiveAX.normalize(query) {
                                    return "已复制并搜索完整歌名和艺人 / Copied and searched full title and artist"
                                }
                            }
                        }
                        return "已粘贴至已核验的全部搜索框；请查看结果 / Pasted into verified All search; check results"
                    }
                }
                try? await Task.sleep(nanoseconds:100_000_000)
            }
        }
        // Optional legacy fallback for uncommon themes without a detectable
        // focused outline; never needed by the keyboard-first path.
        var initial=await capture(pid,session:session)
        // At most one fresh retry for a transient stale image, before any events.
        if initial.frame==nil,initial.en=="search image stale" { initial=await capture(pid,session:session) }
        guard var frame=initial.frame else { return fallback(initial.zh,initial.en) }
        guard clipboardUnchanged() else { return fallback("剪贴板已变化","clipboard changed") }
        if frame.scope == .outlined {
            let p=CGPoint(x:frame.field.all.midX,y:frame.field.all.midY)
            guard click(frame,local:p,pid:pid,session:session) else { return fallback("全部按钮被遮挡或窗口已变化","All badge obstructed or window changed") }
            try? await Task.sleep(nanoseconds:150_000_000)
            let selection=await capture(pid,session:session,reference:frame.field)
            guard let selected=selection.frame else { return fallback(selection.zh,selection.en) }
            guard sameToolbar(frame,selected),selected.scope == .selected,clipboardUnchanged()
            else { return fallback("未确认全部搜索范围","All scope unverified") }
            frame=selected
        }
        guard frame.scope == .selected else { return fallback("未确认全部搜索范围","All scope unverified") }
        // A double click near the start of the dynamically located edit can
        // select an existing word. For an empty edit prove the caret instead.
        // Keep a single original input crop across focus/selection captures.
        // The empty placeholder disappears as the caret appears; re-estimated
        // geometry may shift slightly even without a changed window.
        let input=frame.field.input
        let local=CGPoint(x:input.minX+frame.field.glyphHeight*0.45,y:input.midY)
        guard let beforeFocus=Pixels(frame.image,rect:input),
              click(frame,local:local,pid:pid,session:session,count:frame.field.placeholder != nil ? 1 : 2) else {
            return fallback("搜索框被遮挡或窗口已变化","search edit obstructed or window changed")
        }
        try? await Task.sleep(nanoseconds:100_000_000)
        var proof:Frame?
        var lastFocusFailure:Capture?
        for _ in 0..<3 {
            let snapshot=await capture(pid,session:session,reference:frame.field)
            if snapshot.frame==nil { lastFocusFailure=snapshot }
            if let candidate=snapshot.frame,sameToolbar(frame,candidate),
               candidate.scope == .selected,let pixels=Pixels(candidate.image,rect:input),
               pixels.changed(from:beforeFocus),
               pixels.selection(glyph:frame.field.glyphHeight) || pixels.newCaret(from:beforeFocus,glyph:frame.field.glyphHeight) {
                proof=candidate;break
            }
            try? await Task.sleep(nanoseconds:110_000_000)
        }
        // Serato 4.0.0's actual library search shortcut is Control-F.
        // If the verified edit click did not produce focus evidence, retry
        // only this non-paste shortcut after freshly verifying the same
        // selected All toolbar and its exact on-screen owner. Then require
        // the same positive selection/caret evidence before any text event.
        // https://support.serato.com/hc/en-us/articles/233087008-Keyboard-Shortcuts
        if proof==nil,clipboardUnchanged(),
           let retry=(await capture(pid,session:session,reference:frame.field)).frame,
           sameToolbar(frame,retry),retry.scope == .selected,
           let retryPoint=target(retry,local,pid:pid,session:session),
           key(3,frame:retry,pid:pid,session:session,point:retryPoint,flags:.maskControl) {
            try? await Task.sleep(nanoseconds:100_000_000)
            for _ in 0..<2 {
                let snapshot=await capture(pid,session:session,reference:frame.field)
                if snapshot.frame==nil { lastFocusFailure=snapshot }
                if let candidate=snapshot.frame,sameToolbar(frame,candidate),candidate.scope == .selected,
                   let pixels=Pixels(candidate.image,rect:input),pixels.changed(from:beforeFocus),
                   pixels.selection(glyph:frame.field.glyphHeight) || pixels.newCaret(from:beforeFocus,glyph:frame.field.glyphHeight) {
                    proof=candidate;break
                }
                try? await Task.sleep(nanoseconds:90_000_000)
            }
        }
        guard let focused=proof,clipboardUnchanged(),
              let point=target(focused,local,pid:pid,session:session) else {
            if proof==nil,let failure=lastFocusFailure { return fallback(failure.zh,failure.en) }
            return fallback("未确认搜索框焦点","search focus unverified")
        }
        // Only after actual input focus evidence: select the full previous
        // query (not just the double-clicked word). Re-read the field before
        // sending Cmd+V; an empty field remains a proven insertion caret.
        guard key(0,frame:focused,pid:pid,session:session,point:point) else {
            return fallback("焦点已变化","focus changed")
        }
        try? await Task.sleep(nanoseconds:100_000_000)
        // The caret may blink between captures. Retry evidence, not the key
        // event; never paste unless selection or caret is visible again.
        var verified:Frame?
        var lastSelectionFailure:Capture?
        for _ in 0..<3 {
            let snapshot=await capture(pid,session:session,reference:focused.field)
            if snapshot.frame==nil { lastSelectionFailure=snapshot }
            if let selected=snapshot.frame,sameToolbar(focused,selected),
               selected.scope == .selected,let pixels=Pixels(selected.image,rect:input),
               pixels.selection(glyph:frame.field.glyphHeight) || pixels.newCaret(from:beforeFocus,glyph:frame.field.glyphHeight) {
                verified=selected;break
            }
            try? await Task.sleep(nanoseconds:90_000_000)
        }
        guard let selected=verified,clipboardUnchanged(),
              let pastePoint=target(selected,local,pid:pid,session:session) else {
            if verified==nil,let failure=lastSelectionFailure { return fallback(failure.zh,failure.en) }
            return fallback("未确认全选或插入光标","selection or insertion caret unverified")
        }
        guard key(9,frame:selected,pid:pid,session:session,point:pastePoint) else {
            return fallback("粘贴前窗口已变化","window changed before paste")
        }
        try? await Task.sleep(nanoseconds:450_000_000)
        if let next=(await capture(pid,session:session,reference:selected.field)).frame,sameToolbar(selected,next),next.scope == .selected,
           let cropped=next.image.cropping(to:input.integral) {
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
