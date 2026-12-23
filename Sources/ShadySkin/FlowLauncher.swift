import SwiftUI
import Foundation
import AppKit

/// The standalone helper is now a library preparation tool only; live deck
/// detection, ranking and the performance overlay are native to DJ NB.
@MainActor
final class FlowLauncher: ObservableObject {
    @Published private(set) var running=false
    @Published private(set) var errorMessage: String?
    let live=LiveSessionModel()
    private var process: Process?

    func launch(english: Bool) {
        guard !running else { return }
        errorMessage=nil
        do {
            let child=try LiveWorker.child(arguments:[])
            var env=child.environment ?? ProcessInfo.processInfo.environment
            env["SHADY_FLOW_LANG"]=english ? "en" : "zh"
            env["SHADY_FLOW_PREP_ONLY"]="1"
            child.environment=env
            child.terminationHandler={ [weak self] p in
                let status=p.terminationStatus
                Task { @MainActor in
                    guard let self else { return }
                    self.running=false; self.process=nil
                    self.live.setPreparationRunning(false)
                    if status != 0 { self.errorMessage="曲库准备程序退出（\(status)） / Library preparation exited" }
                }
            }
            live.setPreparationRunning(true)
            do {
                try child.run()
                process=child; running=true
            } catch {
                live.setPreparationRunning(false)
                throw error
            }
        } catch {
            errorMessage=english ? "The library preparation helper could not open. Install the complete DMG." : "无法打开曲库准备程序，请安装完整 DMG。"
        }
    }
}

@MainActor
struct FlowModuleView: View {
    @ObservedObject var launcher: FlowLauncher
    let english: Bool
    var body: some View {
        LiveMainPage(model:launcher.live,launcher:launcher,english:english)
    }
}

@MainActor
private struct LiveMainPage: View {
    @ObservedObject var model: LiveSessionModel
    @ObservedObject var launcher: FlowLauncher
    let english: Bool
    private let red=Color(red:0.96,green:0.16,blue:0.25)
    private let panel=Color(red:0.08,green:0.08,blue:0.09)
    private let stroke=Color.white.opacity(0.12)
    private func t(_ zh:String,_ en:String)->String { english ? en : zh }
    private func text(_ value:String)->String {
        let parts=value.components(separatedBy:" / ")
        return english ? (parts.last ?? value) : (parts.first ?? value)
    }
    var body: some View {
        VStack(alignment:.leading,spacing:12) {
            header
            liveStatus
            HStack(alignment:.top,spacing:12) {
                deckColumn
                matchesColumn
            }
            settings
            if !model.feedback.isEmpty {
                Text(text(model.feedback)).font(.caption).foregroundStyle(.orange).fixedSize(horizontal:false,vertical:true)
            }
            Text(t("仅复制和搜索，不会加载歌曲或控制播放。全屏浮窗与实时识别需要真机验证。","Copy and search only; never load or play. Full-screen overlay and live detection require real-device validation."))
                .font(.caption2).foregroundStyle(.secondary)
        }.padding(18).frame(maxWidth:.infinity,maxHeight:.infinity,alignment:.topLeading)
            .onAppear { model.setLanguage(english); model.refreshLibrary() }
            .onChange(of:english) { value in model.setLanguage(value) }
    }

    private var header: some View {
        HStack(spacing:12) {
            VStack(alignment:.leading,spacing:5) {
                Label(t("AI 智能接歌","AI MIXING"),systemImage:"waveform.path")
                    .font(.title2.weight(.bold)).foregroundStyle(red)
                Text(t("读取已验证的实时唱盘，推荐本地兼容歌曲","Observe verified live decks and rank compatible local tracks"))
                    .font(.caption).foregroundStyle(.secondary)
            }
            Spacer()
            Button { model.requestAccessibility() } label: {
                Label(t("辅助功能","Accessibility"),systemImage:"lock.shield")
            }.buttonStyle(.bordered)
            Button { model.setObservationEnabled(!model.observing) } label: {
                Label(model.observing ? t("停止识别","Stop") : t("开启实时识别","Start live"),systemImage:model.observing ? "stop.circle" : "play.circle")
            }.buttonStyle(.borderedProminent).tint(red).disabled(launcher.running)
            Toggle(t("演出浮窗","Show overlay"),isOn:Binding(get:{model.overlayVisible},set:{model.setOverlay($0)}))
                .toggleStyle(.switch).tint(red).disabled(launcher.running)
        }
    }

    private var liveStatus: some View {
        HStack(spacing:10) {
            Circle().fill(model.activeDeck==nil ? Color.orange : Color.green).frame(width:8,height:8)
            Text(text(model.status)).font(.caption).foregroundStyle(.secondary).lineLimit(2)
            Spacer(minLength:8)
            Toggle(t("屏幕备用识别（实验）","Visual fallback (experimental)"),isOn:Binding(get:{model.visualEnabled},set:{model.setVisualEnabled($0)}))
                .toggleStyle(.switch).tint(red).font(.caption)
                .help(t("仅在 AX 无法读取状态时，通过已授权的 Serato 窗口图像确认唱盘，不保存或上传截图。4.0.0 扩展双唱盘布局；不支持时停止识别。","Only with consent and only a Serato window; no screenshots are retained or sent. Experimental 4.0.0 extended two-deck layout."))
        }
    }

    private var deckColumn: some View {
        VStack(alignment:.leading,spacing:13) {
            ForEach(model.decks,id:\.number) { deck in deckCard(deck) }
            VStack(alignment:.leading,spacing:9) {
                Label(t("本地曲库","Local library"),systemImage:"internaldrive").font(.headline)
                HStack {
                    Text("\(model.libraryCount) "+t("首已索引","indexed")).font(.title3.weight(.semibold))
                    Spacer()
                    Text("AI \(model.audioCount)").font(.caption.weight(.semibold)).foregroundStyle(red)
                }
                Text(t("本地 AST 音频特征需演出前分析；未分析的歌曲明确标记为规则推荐。","Prepare local AST sound features before playing. Unanalyzed tracks are marked as rule-based."))
                    .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal:false,vertical:true)
                Button { launcher.launch(english:english) } label: {
                    Label(launcher.running ? t("曲库准备进行中","Preparing library") : t("准备曲库 / AI 分析","Prepare / analyze library"),systemImage:"folder")
                        .frame(maxWidth:.infinity)
                }.buttonStyle(.borderedProminent).tint(red).disabled(launcher.running)
                Button { model.refreshLibrary() } label: {
                    Label(t("刷新索引","Refresh index"),systemImage:"arrow.clockwise")
                }.buttonStyle(.plain).font(.caption).disabled(launcher.running)
                if let error=launcher.errorMessage {
                    Text(error).font(.caption).foregroundStyle(.orange).fixedSize(horizontal:false,vertical:true)
                }
            }
            .padding(14).frame(maxWidth:.infinity,alignment:.leading)
            .background(panel,in:RoundedRectangle(cornerRadius:10))
            .overlay(RoundedRectangle(cornerRadius:10).strokeBorder(stroke))
            Spacer(minLength:0)
        }.frame(width:275)
    }

    private var matchesColumn: some View {
        VStack(alignment:.leading,spacing:11) {
            HStack {
                Picker(t("接歌策略","Strategy"),selection:$model.mode) {
                    ForEach(LiveMode.allCases) { mode in Text(mode.label(english)).tag(mode) }
                }.pickerStyle(.segmented).labelsHidden()
                Spacer(minLength:5)
                Button { model.refreshLibrary() } label: { Image(systemName:"arrow.clockwise") }
                    .buttonStyle(.bordered).help(t("重新匹配","Refresh matches")).disabled(launcher.running)
            }
            Text(text(model.recommendationStatus)).font(.caption).foregroundStyle(.secondary)
                .fixedSize(horizontal:false,vertical:true)
            HStack(spacing:7) {
                Text("#").frame(width:24,alignment:.leading)
                Text(t("歌曲 / 艺人","Track / Artist")).frame(maxWidth:.infinity,alignment:.leading)
                Text("BPM").frame(width:47)
                Text("Key").frame(width:42)
                Text(t("匹配分","Fit")).frame(width:54)
                Text(t("理由","Reason")).frame(width:145,alignment:.leading)
                Text(t("操作","Action")).frame(width:90)
            }.font(.caption.weight(.semibold)).foregroundStyle(.secondary).padding(.horizontal,8).padding(.vertical,7)
            Divider()
            if model.matches.isEmpty {
                VStack(spacing:10) {
                    Image(systemName:"waveform.circle").font(.system(size:38)).foregroundStyle(.secondary)
                    Text(t("等待可验证的实时唱盘","Waiting for verified live deck")).font(.headline)
                    Text(t("不会用历史记录、手动输入或演示数据替代实时状态。","No history, manual track input or demo data substitutes for real transport state."))
                        .font(.caption).foregroundStyle(.secondary).multilineTextAlignment(.center)
                }.frame(maxWidth:.infinity,maxHeight:.infinity)
            } else {
                ScrollView {
                    LazyVStack(spacing:5) {
                        ForEach(Array(model.matches.enumerated()),id:\.offset){ index,match in
                            matchRow(index:index,match:match)
                        }
                    }
                }
            }
            HStack {
                Image(systemName:"brain.head.profile").foregroundStyle(red)
                Text(t("AST 本地音频特征 · BPM · 调性 · 相对能量 · 风格","Local AST audio features · BPM · Key · Relative energy · Genre")).font(.caption)
                Spacer()
                Text(t("分数不是成功概率","Scores ≠ probabilities")).font(.caption2).foregroundStyle(.secondary)
            }
        }.padding(12).frame(maxWidth:.infinity,maxHeight:.infinity)
            .background(panel,in:RoundedRectangle(cornerRadius:10))
            .overlay(RoundedRectangle(cornerRadius:10).strokeBorder(stroke))
    }

    private var settings: some View {
        HStack(spacing:10) {
            Label(t("浮窗设置","Overlay"),systemImage:"gearshape").font(.caption.weight(.semibold))
            Text(t("透明度","Opacity")).font(.caption)
            Slider(value:$model.opacity,in:0.3...1).frame(maxWidth:130).tint(red)
            Text("\(Int(model.opacity*100))%").font(.caption.monospacedDigit())
            Divider().frame(height:22)
            Toggle(t("圆球模式","Compact circle"),isOn:$model.collapsed).toggleStyle(.switch).tint(red).font(.caption)
            Divider().frame(height:22)
            Toggle(t("自动全库搜索","Search all automatically"),isOn:$model.autoSearch).toggleStyle(.switch).tint(red).font(.caption)
            Spacer(minLength:0)
        }.padding(10).background(panel,in:RoundedRectangle(cornerRadius:8))
    }

    private func deckCard(_ deck: LiveDeck) -> some View {
        let active=model.activeDeck?.number==deck.number
        let transport=deck.transport
        let color = active ? red : Color.secondary
        let target=model.activeDeck.map { $0.number != deck.number } ?? false
        return VStack(alignment:.leading,spacing:10) {
            HStack {
                Image(systemName:transport == .playing ? "play.fill" : (transport == .stopped ? "pause.fill" : "questionmark.circle"))
                    .foregroundStyle(transport == .playing ? Color.green : Color.secondary)
                Text("DECK \(deck.number)").font(.headline)
                Spacer()
                Text(transport == .playing ? t("正在播放","Playing") : transport == .stopped ? (target ? t("待接歌","Standby") : t("暂停","Stopped")) : t("未验证","Unverified"))
                    .font(.caption.weight(.semibold)).foregroundStyle(color)
            }
            Divider()
            if !deck.title.isEmpty {
                HStack(alignment:.top,spacing:11) {
                    Image(systemName:"opticaldisc").font(.system(size:40)).foregroundStyle(color).frame(width:48,height:48)
                    VStack(alignment:.leading,spacing:5) {
                        Text(deck.title).font(.headline).lineLimit(2)
                        Text(deck.artist).font(.caption).foregroundStyle(.secondary).lineLimit(2)
                        Text(deck.bpm.map { String(format:"%.1f BPM",$0) } ?? "BPM —").font(.caption.monospacedDigit())
                    }
                }
            } else {
                HStack(spacing:12) {
                    Image(systemName:"music.note").font(.title).foregroundStyle(.secondary).frame(width:44,height:44)
                    Text(target ? t("等待下一首接歌","Waiting for next track") : t("暂无可确认歌曲","No verified track"))
                        .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal:false,vertical:true)
                }
            }
            if active, let other=model.decks.first(where:{ $0.number != deck.number }) {
                Label("DECK \(deck.number) → DECK \(other.number)",systemImage:"arrow.right.circle")
                    .font(.caption.weight(.semibold)).foregroundStyle(red)
            }
        }
        .padding(14).frame(maxWidth:.infinity,alignment:.leading)
        .background(panel,in:RoundedRectangle(cornerRadius:10))
        .overlay(RoundedRectangle(cornerRadius:10).strokeBorder(active ? red : stroke,lineWidth:active ? 1.5 : 1))
    }

    private func matchRow(index:Int,match:LiveMatch)->some View {
        HStack(spacing:7) {
            Text("\(index+1)").font(.caption.monospacedDigit()).frame(width:24,alignment:.leading)
            VStack(alignment:.leading,spacing:3) {
                Text(match.title).font(.callout.weight(.semibold)).lineLimit(1)
                Text(match.artist).font(.caption2).foregroundStyle(.secondary).lineLimit(1)
            }.frame(maxWidth:.infinity,alignment:.leading)
            Text(match.bpm.map{String(format:"%.1f",$0)} ?? "—").font(.caption.monospacedDigit()).frame(width:47)
            Text(match.key.isEmpty ? "—" : match.key).font(.caption).frame(width:42)
            VStack(spacing:1) {
                Text("\(match.score)").font(.headline.monospacedDigit()).foregroundStyle(red)
                Text(match.audioSimilarity == nil ? t("规则","Rules") : "AI").font(.caption2).foregroundStyle(.secondary)
            }.frame(width:54)
            Text(match.reason).font(.caption2).foregroundStyle(.secondary).lineLimit(2)
                .frame(width:145,alignment:.leading).help(match.reason)
            Button { model.copyAndSearch(match,fromOverlay:false) } label: {
                Text(model.autoSearch ? t("复制并搜索","Copy & find") : t("复制","Copy")).font(.caption.weight(.medium))
            }.buttonStyle(.bordered).frame(width:90)
        }.padding(8).background(index==0 ? red.opacity(0.12) : Color.white.opacity(0.03),in:RoundedRectangle(cornerRadius:7))
            .overlay(RoundedRectangle(cornerRadius:7).strokeBorder(index==0 ? red.opacity(0.7) : .clear))
    }
}
