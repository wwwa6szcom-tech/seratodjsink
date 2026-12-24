import SwiftUI
import AppKit

/// Native non-activating utility panel: does not take keyboard input from
/// Serato and stays with compatible full-screen Spaces. Actual behavior under
/// Serato and Stage Manager still needs on-device validation.
final class LivePanel: NSPanel {
    init() {
        super.init(contentRect:NSRect(x:0,y:0,width:360,height:320),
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
    private let panel=Color(red:0.045,green:0.045,blue:0.055)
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
                        if let url=Bundle.main.url(forResource:"AppIcon",withExtension:"icns"),
                           let icon=NSImage(contentsOf:url) {
                            Image(nsImage:icon).resizable().aspectRatio(contentMode:.fit).padding(5).clipShape(Circle())
                        } else { Text("NB").font(.system(size:20,weight:.black)).foregroundStyle(red).frame(maxWidth:.infinity,maxHeight:.infinity) }
                        Circle().fill(model.referenceDeck != nil && !model.referenceStale ? Color.green : Color.orange).frame(width:8,height:8).padding(7)
                    }.overlay(Circle().strokeBorder(red,lineWidth:1.4)).frame(width:58,height:58)
                }.buttonStyle(.plain).help(t("展开演出浮窗","Expand performance overlay"))
            } else { expanded }
        }.preferredColorScheme(.dark).frame(maxWidth:.infinity,maxHeight:.infinity)
    }

    private var expanded: some View {
        VStack(alignment:.leading,spacing:6) {
            HStack(spacing:8) {
                Image(systemName:"waveform").foregroundStyle(red)
                Text(t("DJ NB · 演出浮窗","DJ NB · Live")).font(.caption.weight(.bold))
                Spacer()
                iconButton(model.pinned ? "pin.fill" : "pin",model.pinned ? t("取消置顶","Unpin") : t("置顶","Pin")) { model.pinned.toggle() }
                iconButton("circle",t("切换为圆球显示（点击圆球展开）","Switch to circle mode (click to expand)")) { model.collapsed=true }
            }
            if let a=model.referenceDeck {
                HStack(spacing:7) {
                    RoundedRectangle(cornerRadius:2).fill(model.referenceStale ? Color.orange : red).frame(width:3)
                    VStack(alignment:.leading,spacing:3) {
                        Text("DECK \(a.number) · \(brief(model.referenceLabel))").font(.caption2).foregroundStyle(.secondary).lineLimit(1)
                        Text(a.title).font(.caption.weight(.bold)).lineLimit(1)
                        Text(a.artist).font(.caption2).foregroundStyle(.secondary).lineLimit(1)
                    }
                    Spacer(minLength:3)
                    Text((a.bpm.map{String(format:"%.0f BPM",$0)} ?? "—") + (a.key.isEmpty ? "" : " · "+a.key))
                        .font(.caption2.monospacedDigit()).foregroundStyle(.primary)
                }.padding(7).background(Color.white.opacity(0.06),in:RoundedRectangle(cornerRadius:7))
            } else {
                Text(brief(model.status)).font(.caption2).lineLimit(2).foregroundStyle(.secondary)
            }
            HStack(spacing:5) {
                referenceButton(nil,t("自动","Auto"))
                referenceButton(1,"DECK 1")
                referenceButton(2,"DECK 2")
                Spacer(minLength:0)
            }
            HStack(spacing:0) {
                ForEach(LiveCategory.allCases) { category in
                    Button {
                        model.selectedCategory=category
                    } label: {
                        VStack(spacing:4) {
                            Text(category.label(english)).font(.caption2.weight(model.selectedCategory==category ? .semibold : .regular)).lineLimit(1)
                                .foregroundStyle(model.selectedCategory==category ? Color.white : Color.secondary)
                            Rectangle().fill(model.selectedCategory==category ? red : .clear).frame(height:2)
                        }.frame(maxWidth:.infinity)
                    }.buttonStyle(.plain).help(category.explanation(english))
                }
            }
            Divider()
            if model.displayMatches.isEmpty {
                Text(brief(model.emptyCategoryText(english)))
                    .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal:false,vertical:true)
                    .frame(maxWidth:.infinity,maxHeight:.infinity)
            } else {
                HStack {
                    Text(t("推荐","Recommendations")+" · "+String(model.displayMatches.count))
                        .font(.caption2.weight(.semibold))
                    Spacer()
                    Text(t("向下滚动查看更多","Scroll for more"))
                        .font(.caption2).foregroundStyle(.secondary)
                }
                ScrollView(.vertical,showsIndicators:true) {
                    LazyVStack(spacing:4) {
                        ForEach(Array(model.displayMatches.enumerated()),id:\.offset){ index,track in
                    HStack(spacing:5) {
                        Text("\(index+1)").font(.caption2.weight(.semibold)).frame(width:15)
                            .foregroundStyle(.secondary)
                        VStack(alignment:.leading,spacing:2) {
                            Text(track.title).font(.caption.weight(.semibold)).lineLimit(1).help(track.title)
                            Text(track.artist).font(.caption2).foregroundStyle(.secondary).lineLimit(1).help(track.artist)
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
                                .background(Color.white.opacity(0.09),in:RoundedRectangle(cornerRadius:4))
                        }.buttonStyle(.plain).disabled(model.referenceStale)
                    }.padding(6).background(index==0 ? red.opacity(0.14) : Color.white.opacity(0.04),in:RoundedRectangle(cornerRadius:6))
                        }
                    }.padding(.trailing,3)
                }.id((model.referenceDeck?.identity ?? "")+model.selectedCategory.rawValue).frame(maxHeight:.infinity)
            }
            if !model.feedback.isEmpty {
                Text(brief(model.feedback)).font(.caption2).foregroundStyle(.orange).lineLimit(2)
            }
            HStack(spacing:6) {
                Text(t("透明度","Opacity")).font(.caption2)
                Text("\(Int(model.opacity*100))%").font(.caption2.monospacedDigit())
                Slider(value:$model.opacity,in:0.3...1).tint(red)
                if let count=model.sessionPlayedCount {
                    Text(t("本场记录 ","Session ")+String(count)+t(" 首"," tracks")).font(.caption2).foregroundStyle(.secondary).lineLimit(1)
                } else { Text(t("右上角切换","Mode: top right")).font(.caption2).foregroundStyle(.secondary) }
            }
        }
        .padding(10).frame(maxWidth:.infinity,maxHeight:.infinity,alignment:.topLeading)
        .background(panel.opacity(0.95),in:RoundedRectangle(cornerRadius:12))
        .overlay(RoundedRectangle(cornerRadius:12).strokeBorder(red,lineWidth:1.2))
    }

    private func referenceButton(_ number:Int?,_ name:String)->some View {
        let selected=model.manualDeck==number
        let enabled=number.map { deck in model.decks.contains(where:{$0.number==deck && $0.identity != nil && !$0.isStale}) } ?? true
        return Button { model.selectReferenceDeck(number) } label: {
            Text(name).font(.caption2.weight(.semibold)).padding(.horizontal,6).padding(.vertical,4)
                .background(selected ? red.opacity(0.25) : Color.white.opacity(0.07),in:RoundedRectangle(cornerRadius:4))
                .foregroundStyle(selected ? Color.white : Color.secondary)
        }.buttonStyle(.plain).disabled(!enabled)
    }

    private func iconButton(_ icon:String,_ help:String,_ action:@escaping ()->Void)->some View {
        Button(action:action) {
            Image(systemName:icon).font(.system(size:12,weight:.semibold)).foregroundStyle(.secondary)
        }.buttonStyle(.plain).help(help)
    }
}
