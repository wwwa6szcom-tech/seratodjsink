import SwiftUI
import AppKit

/// Native non-activating utility panel: does not take keyboard input from
/// Serato and stays with compatible full-screen Spaces. Actual behavior under
/// Serato and Stage Manager still needs on-device validation.
final class LivePanel: NSPanel {
    init() {
        super.init(contentRect:NSRect(x:0,y:0,width:425,height:570),
                   styleMask:[.borderless,.nonactivatingPanel],
                   backing:.buffered,defer:false)
        isFloatingPanel=true
        becomesKeyOnlyIfNeeded=true
        hidesOnDeactivate=false
        isReleasedWhenClosed=false
        isMovableByWindowBackground=true
        isMovable=true
        isOpaque=false
        backgroundColor = .clear
        hasShadow=true
        level = .floating
        collectionBehavior = [.canJoinAllSpaces,.fullScreenAuxiliary,.ignoresCycle]
    }
    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }
}

/// The clear/non-control area can drag the panel without activating the main
/// DJ NB window. Buttons and Slider retain normal mouse hit testing.
final class LiveHostingView<Content: View>: NSHostingView<Content> {
    override var mouseDownCanMoveWindow: Bool { true }
    override func acceptsFirstMouse(for event:NSEvent?) -> Bool { true }
}

@MainActor
struct LiveOverlayView: View {
    @ObservedObject var model: LiveSessionModel
    let english: Bool
    private let red=Color(red:0.98,green:0.18,blue:0.26)
    private var panel: Color { model.overlayDark ? Color(red:0.045,green:0.045,blue:0.055) : .white }
    private func t(_ zh:String,_ en:String)->String { english ? en : zh }
    private func brief(_ value:String)->String {
        let parts=value.components(separatedBy:" / ")
        return english ? (parts.last ?? value) : (parts.first ?? value)
    }

    var body: some View {
        Group {
            if model.collapsed {
                Button { model.collapsed=false } label: {
                    ZStack(alignment:.topTrailing) {
                        Circle().fill(panel.opacity(0.96))
                        Text("NB").font(.system(size:20,weight:.black)).foregroundStyle(red).frame(maxWidth:.infinity,maxHeight:.infinity)
                        Circle().fill(model.referenceDeck != nil && !model.referenceStale ? Color.green : Color.orange).frame(width:8,height:8).padding(7)
                    }.overlay(Circle().strokeBorder(red,lineWidth:1.4)).frame(width:58,height:58)
                }.buttonStyle(.plain).help(t("展开演出浮窗","Expand performance overlay"))
            } else { expanded }
        }.environment(\.colorScheme, model.overlayDark ? .dark : .light).frame(maxWidth:.infinity,maxHeight:.infinity)
    }

    private var expanded: some View {
        VStack(alignment:.leading,spacing:6) {
            HStack(spacing:8) {
                Text("NB").font(.system(size:15,weight:.black)).foregroundStyle(red)
                Text(t("DJ NB · 演出浮窗","DJ NB · Live")).font(.caption.weight(.bold))
                Spacer()
                iconButton(model.overlayDark ? "sun.max" : "moon",t("黑白外观切换","Toggle light or dark appearance")) { model.overlayDark.toggle() }
                iconButton(model.pinned ? "pin.fill" : "pin",model.pinned ? t("取消置顶","Unpin") : t("置顶","Pin")) { model.pinned.toggle() }
                iconButton("circle",t("切换为圆球显示（点击圆球展开）","Switch to circle mode (click to expand)")) { model.collapsed=true }
            }
            if let a=model.referenceDeck {
                HStack(spacing:7) {
                    RoundedRectangle(cornerRadius:2).fill(model.referenceStale ? Color.orange : red).frame(width:3)
                    LocalAlbumArtworkView(path:model.referenceGenre?.artworkFile,size:50)
                    VStack(alignment:.leading,spacing:3) {
                        Text("DECK \(a.number) · \(brief(model.referenceLabel))").font(.caption2).foregroundStyle(.secondary).lineLimit(1)
                        Text(a.title).font(.caption.weight(.bold)).lineLimit(1)
                        Text(a.artist).font(.caption2).foregroundStyle(.secondary).lineLimit(1)
                        if let style=model.referenceGenre {
                            SongGenreBadge(value:style.label(english),source:style.genreSource)
                        }
                    }
                    Spacer(minLength:3)
                    Text((a.bpm.map{String(format:"%.0f BPM",$0)} ?? "—") + (a.key.isEmpty ? "" : " · "+a.key))
                        .font(.caption2.monospacedDigit()).foregroundStyle(.primary)
                }.padding(7).background(Color.primary.opacity(0.06),in:RoundedRectangle(cornerRadius:7))
            } else {
                Text(brief(model.status)).font(.caption2).lineLimit(2).foregroundStyle(.secondary)
            }
            if let title=model.previousTrackTitle {
                HStack(spacing:7) {
                    LocalAlbumArtworkView(path:model.previousTrackArtwork,size:28)
                    VStack(alignment:.leading,spacing:1) {
                        Text(t("上一首","Previous")+(!model.previousTrackIsObserved ? t(" · Serato 记录"," · Serato record") : ""))
                            .font(.caption2).foregroundStyle(.secondary)
                        Text(title+(model.previousTrackArtist.map { " · "+$0 } ?? ""))
                            .font(.caption.weight(.medium)).lineLimit(1)
                    }
                    Spacer(minLength:0)
                }.padding(.vertical,3)
            }
            HStack(spacing:5) {
                referenceButton(nil,t("自动","Auto"))
                referenceButton(1,"DECK 1")
                referenceButton(2,"DECK 2")
                Spacer(minLength:0)
                Button { model.togglePlayedHistory() } label:{
                    Label(model.showPlayedHistory ? t("返回推荐","Back") : t("本场已播","Played")+(model.sessionRecordedCount.map { " "+String($0) } ?? ""),systemImage:model.showPlayedHistory ? "chevron.backward" : "clock.arrow.circlepath")
                        .font(.caption2.weight(.semibold))
                        .padding(.horizontal,6).padding(.vertical,4)
                        .background(model.showPlayedHistory ? red.opacity(0.24) : Color.primary.opacity(0.08),in:RoundedRectangle(cornerRadius:4))
                }.buttonStyle(.plain)
            }
            HStack(spacing:0) {
                ForEach(LiveCategory.allCases) { category in
                    Button {
                        model.showPlayedHistory=false;model.selectedCategory=category
                    } label: {
                        VStack(spacing:4) {
                            Text(category.label(english)).font(.caption2.weight(model.selectedCategory==category ? .semibold : .regular)).lineLimit(1)
                                .foregroundStyle(model.selectedCategory==category ? red : Color.secondary)
                            Rectangle().fill(model.selectedCategory==category ? red : .clear).frame(height:2)
                        }.frame(maxWidth:.infinity)
                    }.buttonStyle(.plain).help(category.explanation(english))
                }
            }
            Divider()
            if model.showPlayedHistory {
                playedHistoryPanel
            } else if model.displayMatches.isEmpty {
                Text(brief(model.emptyCategoryText(english)))
                    .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal:false,vertical:true)
                    .frame(maxWidth:.infinity,maxHeight:.infinity)
            } else {
                HStack {
                    Text(t("推荐","Recommendations")+" · "+String(model.displayMatches.count))
                        .font(.caption2.weight(.semibold))
                    Spacer()
                    Button { model.changeResultPage(-1) } label:{ Image(systemName:"chevron.left").font(.caption2.weight(.semibold)) }
                        .buttonStyle(.plain).disabled(model.resultPage==0)
                    Text("\(model.resultPage+1)/\(model.resultPageCount)").font(.caption2.monospacedDigit())
                    Button { model.changeResultPage(1) } label:{ Image(systemName:"chevron.right").font(.caption2.weight(.semibold)) }
                        .buttonStyle(.plain).disabled(model.resultPage+1>=model.resultPageCount)
                }
                ScrollView(.vertical,showsIndicators:true) {
                    LazyVStack(spacing:4) {
                        ForEach(Array(model.visibleMatches.enumerated()),id:\.offset){ index,track in
                    HStack(spacing:5) {
                        LocalAlbumArtworkView(path:track.artworkFile,size:37)
                        VStack(alignment:.leading,spacing:2) {
                            Text(track.title).font(.caption.weight(.semibold)).lineLimit(1).help(track.title)
                            Text(track.artist).font(.caption2).foregroundStyle(.secondary).lineLimit(1).help(track.artist)
                            HStack(spacing:4) {
                                SongGenreBadge(value:track.styleLabel(english),source:track.genreSource)
                                if track.reason.hasPrefix("拓展推荐") {
                                    Text(t("拓展","Explore")).font(.caption2.weight(.semibold)).foregroundStyle(.orange)
                                        .help(track.reason)
                                }
                            }
                        }.frame(maxWidth:.infinity,alignment:.leading)
                        Text(track.bpm.map { String(format:"%.0f",$0)+" BPM" } ?? "—").font(.caption2.monospacedDigit())
                        Text(track.key.isEmpty ? "—" : track.key).font(.caption2.weight(.semibold)).foregroundStyle(red)
                        if model.selectedCategory == .habits,let count=track.historyCount {
                            Text(t("曾接 ","Used ")+String(count)+t(" 次","x")).font(.caption2.weight(.semibold)).foregroundStyle(red).lineLimit(1)
                        } else if model.selectedCategory == .new,let stamp=track.addedAt {
                            Text(Date(timeIntervalSince1970:stamp),format:.dateTime.month(.twoDigits).day(.twoDigits)).font(.caption2).foregroundStyle(.secondary)
                        } else if model.selectedCategory == .dormant,let stamp=track.lastPlayedAt {
                            Text(Date(timeIntervalSince1970:stamp),format:.dateTime.month(.twoDigits).day(.twoDigits)).font(.caption2).foregroundStyle(.secondary)
                        }
                        Button { model.copyAndSearch(track,fromOverlay:true) } label:{
                            Label(model.autoSearch ? t("复制并搜索","Find") : t("复制","Copy"),systemImage:model.autoSearch ? "magnifyingglass" : "doc.on.doc")
                                .font(.caption2.weight(.semibold)).padding(.horizontal,6).padding(.vertical,5)
                                .background(Color.primary.opacity(0.09),in:RoundedRectangle(cornerRadius:4))
                        }.buttonStyle(.plain).disabled(model.referenceStale)
                    }.padding(7).background(index==0 && model.resultPage==0 ? red.opacity(0.14) : Color.primary.opacity(0.04),in:RoundedRectangle(cornerRadius:6))
                        }
                    }.padding(.trailing,3)
                }.id((model.referenceDeck?.identity ?? "")+model.selectedCategory.rawValue+"|"+String(model.resultPage)).frame(maxHeight:.infinity)
            }
            if !model.feedback.isEmpty {
                Text(brief(model.feedback)).font(.caption2).foregroundStyle(.orange).lineLimit(2)
            }
            HStack(spacing:6) {
                Text(t("透明度","Opacity")).font(.caption2)
                Text("\(Int(model.opacity*100))%").font(.caption2.monospacedDigit())
                Slider(value:$model.opacity,in:0.3...1).tint(red)
                if let count=model.sessionPlayedCount {
                    Text(t("本场 ","Session ")+String(count)).font(.caption2).foregroundStyle(.secondary).lineLimit(1)
                }
                Text(t("拖动缩放","Resize")).font(.caption2).foregroundStyle(.secondary)
                OverlayResizeGrip(currentWidth:model.overlayWidth,currentHeight:model.overlayHeight) { width,height,finished in
                    model.setOverlaySize(width:width,height:height,finished:finished,fromGrip:true)
                }.frame(width:22,height:20)
                    .help(t("拖拽调整浮窗宽度和高度","Drag to resize overlay width and height"))
            }
        }
        .padding(10).frame(maxWidth:.infinity,maxHeight:.infinity,alignment:.topLeading)
        .background(panel.opacity(0.95),in:RoundedRectangle(cornerRadius:12))
        .overlay(RoundedRectangle(cornerRadius:12).strokeBorder(Color.primary.opacity(0.18),lineWidth:1))
    }

    private var playedHistoryPanel:some View {
        VStack(alignment:.leading,spacing:6) {
            Text(t("本场已播（Serato 记录，最近 72 条）","Played this session (last 72 Serato records)"))
                .font(.caption2.weight(.semibold)).foregroundStyle(.secondary)
            if model.playedTracks.isEmpty {
                Text(model.playedHistoryState=="ready" ? t("暂无已完成的播放记录","No completed plays yet") : t("等待核验当前演出记录","Waiting for verified session history"))
                    .font(.caption).foregroundStyle(.secondary).frame(maxWidth:.infinity,maxHeight:.infinity)
            } else {
                ScrollView(.vertical,showsIndicators:true) {
                    LazyVStack(spacing:4) {
                        ForEach(model.playedTracks) { track in
                            HStack(spacing:7) {
                                LocalAlbumArtworkView(path:track.artworkFile,size:33)
                                VStack(alignment:.leading,spacing:2) {
                                    Text(track.title).font(.caption.weight(.semibold)).lineLimit(1).help(track.title)
                                    Text(track.artist).font(.caption2).foregroundStyle(.secondary).lineLimit(1)
                                }.frame(maxWidth:.infinity,alignment:.leading)
                                if let stamp=track.lastPlayedAt {
                                    Text(Date(timeIntervalSince1970:stamp),format:.dateTime.hour().minute())
                                        .font(.caption2.monospacedDigit()).foregroundStyle(.secondary)
                                }
                            }.padding(5).background(Color.primary.opacity(0.04),in:RoundedRectangle(cornerRadius:5))
                        }
                    }
                }.frame(maxHeight:.infinity)
            }
        }.frame(maxWidth:.infinity,maxHeight:.infinity,alignment:.topLeading)
    }

    private func referenceButton(_ number:Int?,_ name:String)->some View {
        let selected=model.manualDeck==number
        let enabled=number.map { deck in model.decks.contains(where:{$0.number==deck && $0.identity != nil && !$0.isStale}) } ?? true
        return Button { model.selectReferenceDeck(number) } label: {
            Text(name).font(.caption2.weight(.semibold)).padding(.horizontal,6).padding(.vertical,4)
                .background(selected ? red.opacity(0.25) : Color.primary.opacity(0.07),in:RoundedRectangle(cornerRadius:4))
                .foregroundStyle(selected ? Color.primary : Color.secondary)
        }.buttonStyle(.plain).disabled(!enabled)
    }

    private func iconButton(_ icon:String,_ help:String,_ action:@escaping ()->Void)->some View {
        Button(action:action) {
            Image(systemName:icon).font(.system(size:12,weight:.semibold)).foregroundStyle(.secondary)
        }.buttonStyle(.plain).help(help)
    }
}


/// A real non-activating AppKit drag grip: do not let the panel's movable
/// background steal this drag. Global mouse coordinates remain stable as
/// the panel grows downward, and no key/focus change is required.
@MainActor
private struct OverlayResizeGrip:NSViewRepresentable {
    let currentWidth:CGFloat
    let currentHeight:CGFloat
    let change:(CGFloat,CGFloat,Bool)->Void
    func makeNSView(context:Context)->Grip {
        let view=Grip()
        view.width=currentWidth;view.height=currentHeight;view.change=change
        return view
    }
    func updateNSView(_ view:Grip,context:Context) {
        view.width=currentWidth;view.height=currentHeight;view.change=change
    }
    final class Grip:NSView {
        var width:CGFloat=425
        var height:CGFloat=570
        var change:((CGFloat,CGFloat,Bool)->Void)?
        private var origin:CGPoint?
        private var initialWidth:CGFloat=0
        private var initialHeight:CGFloat=0
        override var mouseDownCanMoveWindow:Bool { false }
        override func acceptsFirstMouse(for event:NSEvent?)->Bool { true }
        override func resetCursorRects() {
            addCursorRect(bounds,cursor:.crosshair)
        }
        override func draw(_ dirtyRect:NSRect) {
            NSColor.secondaryLabelColor.setStroke()
            let path=NSBezierPath()
            path.lineWidth=1.1
            for i in 0..<3 {
                let n=CGFloat(i)*4
                path.move(to:NSPoint(x:bounds.maxX-3-n,y:3))
                path.line(to:NSPoint(x:bounds.maxX-3,y:3+n))
            }
            path.stroke()
        }
        override func mouseDown(with event:NSEvent) {
            origin=NSEvent.mouseLocation
            initialWidth=window?.frame.width ?? width
            initialHeight=window?.frame.height ?? height
        }
        private func resize(finished:Bool) {
            guard let origin else { return }
            let point=NSEvent.mouseLocation
            change?(initialWidth+point.x-origin.x,initialHeight+origin.y-point.y,finished)
        }
        override func mouseDragged(with event:NSEvent) { resize(finished:false) }
        override func mouseUp(with event:NSEvent) {
            resize(finished:true)
            origin=nil
        }
    }
}
