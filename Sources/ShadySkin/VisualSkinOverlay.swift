import AppKit
import Combine
import CoreGraphics
import Foundation
import ImageIO
import QuartzCore
import ScreenCaptureKit
import ShadyCore

/// A reversible, mouse-transparent visual mode. No Serato file is written.
/// The compositor receives only the actual Serato window, not the desktop,
/// never captures audio, and retains only the latest in-memory overlay.
extension Notification.Name {
    static let visualSkinSearchWillBegin=Notification.Name("DJNB.visualSkinSearchWillBegin")
    static let visualSkinSearchDidEnd=Notification.Name("DJNB.visualSkinSearchDidEnd")
}

private final class VisualSkinWindow: NSPanel {
    override var canBecomeKey:Bool { false }
    override var canBecomeMain:Bool { false }
    init() {
        super.init(contentRect:.zero,styleMask:[.borderless,.nonactivatingPanel],
                   backing:.buffered,defer:false)
        isFloatingPanel=true
        isOpaque=false
        backgroundColor = .clear
        hasShadow=false
        ignoresMouseEvents=true
        hidesOnDeactivate=false
        isReleasedWhenClosed=false
        collectionBehavior=[.canJoinAllSpaces,.fullScreenAuxiliary,.ignoresCycle]
        // Stay below the separate AI performance floating panel.
        level=NSWindow.Level(rawValue:NSWindow.Level.floating.rawValue-1)
        let view=NSView(frame:.zero)
        view.wantsLayer=true
        view.layer?.backgroundColor=NSColor.clear.cgColor
        view.layer?.contentsGravity = .resize
        contentView=view
    }
    func showImage(_ image:CGImage,frame:CGRect) {
        if self.frame != frame { setFrame(frame,display:false) }
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        contentView?.layer?.contents=image
        CATransaction.commit()
        if !isVisible { orderFrontRegardless() }
    }
    func hideImage() {
        orderOut(nil)
        contentView?.layer?.contents=nil
    }
}

private struct SkinWindowTarget: Sendable, Equatable {
    let id:CGWindowID
    let pid:pid_t
    let session:String
    let bounds:CGRect
}

private struct SkinOverlayResult: @unchecked Sendable {
    let image:CGImage
    let layout:String?
    let themeApplied:Bool
    let discsApplied:Bool
}

/// Off-main-actor, bounded raster computation. The source screen image is
/// never saved to disk. Only the transparent artwork frame leaves this actor.
@available(macOS 14.0,*)
private actor VisualSkinCaptureWorker {
    private struct Raster {
        let width:Int,height:Int
        let bytes:[UInt8]
        private static let topFirst:Bool? = {
            let colors:[UInt8]=[255,0,0,255,0,0,255,255]
            let bitmap=CGBitmapInfo(rawValue:CGImageAlphaInfo.premultipliedLast.rawValue | CGBitmapInfo.byteOrder32Big.rawValue)
            let space=CGColorSpace(name:CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB()
            guard let provider=CGDataProvider(data:Data(colors) as CFData),
                  let image=CGImage(width:1,height:2,bitsPerComponent:8,bitsPerPixel:32,bytesPerRow:4,
                    space:space,bitmapInfo:bitmap,provider:provider,decode:nil,shouldInterpolate:false,intent:.defaultIntent)
            else { return nil }
            var bytes=[UInt8](repeating:0,count:8)
            let ok=bytes.withUnsafeMutableBytes { raw -> Bool in
                guard let context=CGContext(data:raw.baseAddress,width:1,height:2,bitsPerComponent:8,
                    bytesPerRow:4,space:space,bitmapInfo:bitmap.rawValue) else { return false }
                context.draw(image,in:CGRect(x:0,y:0,width:1,height:2));return true
            }
            guard ok else { return nil }
            if bytes[0]>220,bytes[2]<30,bytes[4]<30,bytes[6]>220 { return true }
            if bytes[0]<30,bytes[2]>220,bytes[4]>220,bytes[6]<30 { return false }
            return nil
        }()
        init?(_ image:CGImage,width:Int,height:Int,aspectFill:Bool) {
            guard let orientation=Self.topFirst,width>0,height>0,width*height<=2_000_000 else { return nil }
            self.width=width;self.height=height
            let bitmap=CGImageAlphaInfo.premultipliedLast.rawValue | CGBitmapInfo.byteOrder32Big.rawValue
            var output=[UInt8](repeating:0,count:width*height*4)
            let ok=output.withUnsafeMutableBytes { data -> Bool in
                guard let context=CGContext(data:data.baseAddress,width:width,height:height,bitsPerComponent:8,
                     bytesPerRow:width*4,space:CGColorSpace(name:CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB(),
                     bitmapInfo:bitmap) else { return false }
                context.interpolationQuality = .medium
                var rect=CGRect(x:0,y:0,width:width,height:height)
                if aspectFill {
                    let scale=max(Double(width)/Double(image.width),Double(height)/Double(image.height))
                    let w=Double(image.width)*scale,h=Double(image.height)*scale
                    rect=CGRect(x:(Double(width)-w)/2,y:(Double(height)-h)/2,width:w,height:h)
                }
                context.draw(image,in:rect)
                return true
            }
            guard ok else { return nil }
            if !orientation {
                let count=width*4
                var reversed=[UInt8](repeating:0,count:output.count)
                for y in 0..<height {
                    let source=y*count, target=(height-1-y)*count
                    reversed.replaceSubrange(target..<(target+count),with:output[source..<(source+count)])
                }
                output=reversed
            }
            bytes=output
        }
        init?(data:Data?,width:Int,height:Int) {
            guard let data,let source=CGImageSourceCreateWithData(data as CFData,nil),
                  let image=CGImageSourceCreateImageAtIndex(source,0,nil) else { return nil }
            self.init(image,width:width,height:height,aspectFill:true)
        }
    }
    private var cachedTarget:SkinWindowTarget?
    private var filter:SCContentFilter?
    private var draftCache:SeratoSkinDraft?
    private var wallpaper:Raster?
    private var leftArt:Raster?
    private var rightArt:Raster?
    private var lastSize:CGSize = .zero
    func reset() {
        cachedTarget=nil;filter=nil;draftCache=nil
        wallpaper=nil;leftArt=nil;rightArt=nil;lastSize = .zero
    }

    func capture(target:SkinWindowTarget,draft:SeratoSkinDraft,theme:Bool) async -> SkinOverlayResult? {
        guard CGPreflightScreenCaptureAccess() else { return nil }
        if cachedTarget != target || filter==nil {
            guard let content=try? await SCShareableContent.excludingDesktopWindows(true,onScreenWindowsOnly:true) else { return nil }
            let windows=content.windows.filter {
                $0.windowID==target.id && $0.owningApplication?.processID==target.pid
            }
            guard windows.count==1,let w=windows.first else { return nil }
            let candidate=SCContentFilter(desktopIndependentWindow:w)
            let rect=candidate.contentRect
            guard let verified=SearchVisualEvidence.captureBounds(window:target.bounds,content:rect),
                  abs(verified.width-target.bounds.width)<2,abs(verified.height-target.bounds.height)<2 else { return nil }
            filter=candidate;cachedTarget=target
        }
        guard let filter else { return nil }
        // Deliberately bounded screen sample for low overhead during DJ work.
        // The native Serato visuals stay full resolution under the overlay.
        let scale=min(1.0,1000.0/Double(target.bounds.width))
        let width=Int((Double(target.bounds.width)*scale).rounded())
        let height=Int((Double(target.bounds.height)*scale).rounded())
        guard width>=640,height>=360,width*height<=1_000_000 else { return nil }
        let config=SCStreamConfiguration()
        config.width=width;config.height=height;config.capturesAudio=false
        config.showsCursor=false;config.ignoreShadowsSingleWindow=true;config.scalesToFit=true
        if #available(macOS 15.0,*) { config.preservesAspectRatio=true }
        guard let frame=try? await SCScreenshotManager.captureImage(contentFilter:filter,configuration:config),
              abs(frame.width-width)<=1,abs(frame.height-height)<=1,
              let source=Raster(frame,width:width,height:height,aspectFill:false) else { return nil }
        let size=CGSize(width:width,height:height)
        if draftCache != draft || lastSize != size {
            draftCache=draft;lastSize=size
            wallpaper=Raster(data:draft.wallpaper,width:width,height:height)
            leftArt=Raster(data:draft.leftPlatter,width:256,height:256)
            rightArt=Raster(data:draft.rightPlatter,width:256,height:256)
        }
        let bytes=source.bytes
        let geometry=VisualSkinMask.detectGeometry(bytes,width:width,height:height)
        let selectedRows=VisualSkinMask.selectedRows(bytes,width:width,height:height,libraryStart:geometry?.libraryStart ?? 0.60)
        let parsed=Int(draft.accentHex.trimmingCharacters(in:CharacterSet(charactersIn:"#")),radix:16)
        let accent=parsed.map { VisualSkinMask.RGB(($0>>16)&255,($0>>8)&255,$0&255) }
        var output=[UInt8](repeating:0,count:width*height*4)
        var themeCount=0,discCount=0
        func write(_ i:Int,_ r:Int,_ g:Int,_ b:Int,_ alpha:Double) {
            let a=max(0,min(1,alpha))
            output[i]=UInt8(max(0,min(255,Int(Double(r)*a))))
            output[i+1]=UInt8(max(0,min(255,Int(Double(g)*a))))
            output[i+2]=UInt8(max(0,min(255,Int(Double(b)*a))))
            output[i+3]=UInt8(Int(a*255))
        }
        func paint(_ i:Int,_ raster:Raster,_ index:Int,_ alpha:Double) {
            let a=Int(raster.bytes[index+3])
            guard a>0 else { return }
            let r=min(255,Int(raster.bytes[index])*255/a)
            let g=min(255,Int(raster.bytes[index+1])*255/a)
            let b=min(255,Int(raster.bytes[index+2])*255/a)
            write(i,r,g,b,alpha*Double(a)/255)
        }
        func platterIndex(_ art:Raster,_ u:Double,_ v:Double,_ transform:PlatterTransform)->Int? {
            let zoom=max(0.5,min(3,transform.zoom))
            let uu=(u-0.5)/zoom+0.5-transform.horizontal*0.35
            let vv=(v-0.5)/zoom+0.5-transform.vertical*0.35
            guard uu>=0,uu<1,vv>=0,vv<1 else { return nil }
            return (Int(vv*Double(art.height))*art.width+Int(uu*Double(art.width)))*4
        }
        for y in 2..<(height-2) {
            let intensity=VisualSkinMask.strength(y:y,height:height,geometry:geometry,
                    upper:draft.performanceStrength,lower:draft.libraryStrength)
            for x in 2..<(width-2) {
                let i=(y*width+x)*4
                let original=VisualSkinMask.RGB(Int(bytes[i]),Int(bytes[i+1]),Int(bytes[i+2]))
                if theme,draft.changedAccent,let accent,original.isNativeBlue,
                   VisualSkinMask.themeAllowed(x:x,y:y,width:width,height:height,geometry:geometry,selectedRows:selectedRows) {
                    write(i,accent.r,accent.g,accent.b,0.88);themeCount+=1
                    continue
                }
                guard original.isDarkNeutral,wallpaper != nil || leftArt != nil || rightArt != nil else { continue }
                let safe=VisualSkinMask.backgroundSafe(bytes,width:width,height:height,x:x,y:y)
                guard safe else { continue }
                if let geometry {
                    let disc=x<width/2 ? geometry.left:geometry.right
                    let art=x<width/2 ? leftArt:rightArt
                    let transform=x<width/2 ? draft.leftTransform:draft.rightTransform
                    if let art,let uv=VisualSkinMask.platterPoint(x:x,y:y,disc:disc),
                       let index=platterIndex(art,uv.u,uv.v,transform) {
                        paint(i,art,index,0.82);discCount+=1
                        continue
                    }
                }
                if intensity>0,let wallpaper { paint(i,wallpaper,i,intensity) }
            }
        }
        let info=CGBitmapInfo(rawValue:CGImageAlphaInfo.premultipliedLast.rawValue | CGBitmapInfo.byteOrder32Big.rawValue)
        guard let provider=CGDataProvider(data:Data(output) as CFData),
              let image=CGImage(width:width,height:height,bitsPerComponent:8,bitsPerPixel:32,
                    bytesPerRow:width*4,space:CGColorSpace(name:CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB(),
                    bitmapInfo:info,provider:provider,decode:nil,shouldInterpolate:true,intent:.defaultIntent)
        else { return nil }
        return .init(image:image,layout:geometry?.layout.chinese,themeApplied:themeCount>0,discsApplied:discCount>0)
    }
}

@MainActor
final class VisualSkinOverlayController: ObservableObject {
    @Published private(set) var enabled=false
    @Published private(set) var status="视觉换肤未开启 / Visual skin off"
    private var currentDraft=SeratoSkinDraft()
    private var useTheme=false
    private var panel:VisualSkinWindow?
    private var timer:Timer?
    private var generation=UUID()
    private var inFlight=false
    private var suspendedForSearch=false
    private var shownTarget:SkinWindowTarget?
    private var lastFrameTime:TimeInterval=0
    private var captureWorker:AnyObject?
    private func hide(_ reason:String) {
        panel?.hideImage();shownTarget=nil;status=reason
    }
    /// Called only after the DJ explicitly applies their local draft.
    func apply(_ draft:SeratoSkinDraft,theme:Bool) {
        guard #available(macOS 14.0,*) else {
            status="需要 macOS 14 或更新版本 / Requires macOS 14+";return
        }
        guard draft.hasArtwork || (theme && draft.changedAccent) else {
            status="请先选择图片或主题颜色 / Choose artwork or theme color";return
        }
        guard CGPreflightScreenCaptureAccess() else {
            status="需要屏幕读取授权 / Screen capture permission required";return
        }
        currentDraft=draft;useTheme=theme;enabled=true;generation=UUID()
        if captureWorker==nil { captureWorker=VisualSkinCaptureWorker() }
        panel?.hideImage();shownTarget=nil
        status="切换到 Serato 预览 / Switch to Serato"
        if timer==nil {
            timer=Timer.scheduledTimer(withTimeInterval:0.55,repeats:true) { [weak self] _ in
                Task { @MainActor in self?.poll() }
            }
            timer?.tolerance=0.10
        }
        if let running=LiveAX.runningSerato(),running.version=="4.0.0" {
            _=running.app.activate(options:[.activateIgnoringOtherApps])
        }
        poll()
    }
    func frontChanged() {
        guard enabled else { return }
        if currentTarget()==nil { hide("等待切回 Serato / Waiting for Serato") }
        else { poll() }
    }
    func requestPermission() {
        guard !CGPreflightScreenCaptureAccess() else {
            status="屏幕读取已授权 / Screen capture granted";return
        }
        _=CGRequestScreenCaptureAccess()
        status="请在系统设置允许屏幕读取后重新应用 / Grant screen capture, then apply again"
    }
    func stop() {
        generation=UUID();enabled=false;timer?.invalidate();timer=nil
        panel?.hideImage();panel=nil;shownTarget=nil
        captureWorker=nil;suspendedForSearch=false
        status="视觉换肤已关闭，Serato 原始界面未修改 / Visual skin off; original untouched"
    }
    func searchSuspended(_ value:Bool) {
        guard enabled else { return }
        suspendedForSearch=value;generation=UUID()
        if value { hide("搜索时暂时隐藏换肤 / Skin hidden during search") }
        else { poll() }
    }
    private func currentTarget()->SkinWindowTarget? {
        guard let live=LiveAX.runningSerato(),live.version=="4.0.0",
              NSWorkspace.shared.frontmostApplication?.processIdentifier==live.app.processIdentifier,
              let windows=CGWindowListCopyWindowInfo([.optionOnScreenOnly,.excludeDesktopElements],kCGNullWindowID) as? [[String:Any]]
        else { return nil }
        let pid=live.app.processIdentifier
        let own=windows.filter { ($0[kCGWindowOwnerPID as String] as? NSNumber)?.int32Value==pid }
        var candidates:[SkinWindowTarget]=[]
        for info in own {
            guard let layer=(info[kCGWindowLayer as String] as? NSNumber)?.intValue,
                  let raw=info[kCGWindowBounds as String] as? [String:Any],
                  let box=CGRect(dictionaryRepresentation:raw as CFDictionary),
                  let id=(info[kCGWindowNumber as String] as? NSNumber)?.uint32Value else { continue }
            // Do not cover a modal/secondary Serato window.
            if layer>0,box.width>250,box.height>150 { return nil }
            guard layer==0,box.width>=950,box.height>=560 else { continue }
            candidates.append(.init(id:id,pid:pid,session:live.session,bounds:box))
        }
        return candidates.count==1 ? candidates[0]:nil
    }
    private func poll() {
        guard enabled,!suspendedForSearch else { return }
        guard #available(macOS 14.0,*),CGPreflightScreenCaptureAccess(),
              let target=currentTarget(),let worker=captureWorker as? VisualSkinCaptureWorker
        else { hide("等待 Serato 前台或屏幕授权 / Waiting for Serato foreground or permission");return }
        let uptime=ProcessInfo.processInfo.systemUptime
        if shownTarget != target || uptime-lastFrameTime>1.3 { panel?.hideImage();shownTarget=nil }
        guard !inFlight else { return }
        let token=generation,draft=currentDraft,theme=useTheme
        inFlight=true
        Task { @MainActor [weak self] in
            let result=await worker.capture(target:target,draft:draft,theme:theme)
            guard let self else { return }
            self.inFlight=false
            guard self.enabled,!self.suspendedForSearch,self.generation==token,
                  self.currentTarget()==target else { return }
            guard let result,let primary=NSScreen.screens.first else {
                self.hide("无法核验窗口，叠加已隐藏 / Capture geometry unverified; hidden");return
            }
            // CoreGraphics global top-origin to AppKit screen coordinates.
            let bounds=target.bounds
            let local=CGRect(x:bounds.minX,y:primary.frame.maxY-bounds.maxY,
                             width:bounds.width,height:bounds.height)
            guard NSScreen.screens.contains(where:{$0.frame.intersects(local)}) else {
                self.hide("无法确认屏幕位置 / Screen position unverified");return
            }
            if self.panel==nil { self.panel=VisualSkinWindow() }
            self.panel?.showImage(result.image,frame:local)
            self.shownTarget=target;self.lastFrameTime=ProcessInfo.processInfo.systemUptime
            if let layout=result.layout {
                let themeState=theme && draft.changedAccent ? (result.themeApplied ? " · 主题色" : " · 主题色待核验"):""
                let platterState=(draft.leftPlatter != nil || draft.rightPlatter != nil) ?
                    (result.discsApplied ? " · 唱盘外圈" : " · 唱盘待核验"):""
                self.status="视觉换肤测试 · "+layout+themeState+platterState+" / Visual skin beta"
            } else {
                self.status=result.themeApplied ?
                    "保护模式：低强度背景及选中条，唱盘待核验 / Low-strength background and verified selection" :
                    "保护模式：低强度背景，唱盘与主题色待核验 / Low-strength background; geometry unverified"
            }
        }
    }
}
