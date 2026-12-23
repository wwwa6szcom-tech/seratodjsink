import SwiftUI
import Foundation
import AppKit
import ShadyCore

extension Color {
    init(themeHex: String) {
        let n = UInt32(themeHex.dropFirst(), radix: 16) ?? 0xE63B48
        self.init(red: Double((n >> 16) & 255) / 255,
                  green: Double((n >> 8) & 255) / 255,
                  blue: Double(n & 255) / 255)
    }
    var themeHex: String? {
        guard let rgb = NSColor(self).usingColorSpace(.sRGB) else { return nil }
        return String(format: "#%02X%02X%02X",
                      Int((rgb.redComponent * 255).rounded()),
                      Int((rgb.greenComponent * 255).rounded()),
                      Int((rgb.blueComponent * 255).rounded()))
    }
}

@MainActor
struct ArtworkLayer: View {
    var artwork: Artwork?
    var body: some View {
        GeometryReader { geo in
            if let artwork, let image = ImageAssets.preview(artwork.image) {
                Image(nsImage: image)
                    .resizable()
                    .scaledToFill()
                    .frame(width: geo.size.width, height: geo.size.height)
                    .scaleEffect(CGFloat(artwork.zoom))
                    .offset(x: geo.size.width * CGFloat(artwork.x) / 2,
                            y: geo.size.height * CGFloat(artwork.y) / 2)
                    .opacity(artwork.opacity)
            }
        }
        .clipped()
        .allowsHitTesting(false)
    }
}

@MainActor
struct StudioPreview: View {
    let theme: Theme
    let english: Bool
    var color: Color { Color(themeHex: theme.accentHex) }
    private func t(_ zh: String, _ en: String) -> String { english ? en : zh }

    var body: some View {
        VStack(spacing: 10) {
            HStack {
                HStack(spacing: 7) {
                    Image(systemName: "waveform").foregroundStyle(color)
                    Text("DJ NB / SKIN").font(.system(size: 11, weight: .heavy, design: .monospaced)).tracking(2)
                }
                Spacer()
                Text(t("仅模拟 · 非 Serato", "SIMULATION · NOT SERATO"))
                    .font(.system(size: 9, weight: .heavy, design: .monospaced))
                    .foregroundStyle(.orange)
            }
            .padding(9).background(.black.opacity(0.9), in: RoundedRectangle(cornerRadius: 6))
            HStack(spacing: 8) {
                Text("DECK 01")
                Spacer()
                Text(t("独立外观预览", "VISUAL PREVIEW"))
                Spacer()
                Text("DECK 02")
            }.font(.system(size: 9, weight: .heavy, design: .monospaced)).tracking(1).foregroundStyle(.secondary)
            HStack(spacing: 8) {
                deck(.leftDeck, .leftVinyl, "A")
                signal
                deck(.rightDeck, .rightVinyl, "B")
            }
            HStack(spacing: 8) {
                cratePanel
                    .frame(width: 128)
                libraryPanel
            }
            .frame(height: 146)
        }
        .padding(14)
        .background {
            ZStack {
                LinearGradient(colors: [Color(red: 0.09, green: 0.09, blue: 0.12), .black],
                               startPoint: .topLeading, endPoint: .bottomTrailing)
                ArtworkLayer(artwork: theme[.workspace])
            }
        }
        .clipShape(RoundedRectangle(cornerRadius: 14))
        .overlay(RoundedRectangle(cornerRadius: 14).strokeBorder(color.opacity(0.45), lineWidth: 1))
        .accessibilityLabel(t("原创 DJ 外观预览，不连接 Serato", "Original DJ visual preview, not connected to Serato"))
    }

    private func surface(_ region: Region) -> some View {
        ZStack {
            Color.black.opacity(0.54)
            ArtworkLayer(artwork: theme[region])
            Color.black.opacity(0.16)
        }
        .clipShape(RoundedRectangle(cornerRadius: 9))
    }

    private func deck(_ region: Region, _ vinyl: Region, _ label: String) -> some View {
        VStack(spacing: 6) {
            HStack {
                Text(label).font(.system(size: 11, weight: .heavy, design: .monospaced))
                    .padding(.horizontal, 9).padding(.vertical, 5)
                    .background(color, in: RoundedRectangle(cornerRadius: 3))
                Spacer(minLength: 0)
                Text("— BPM").font(.system(size: 12, weight: .bold, design: .monospaced)).foregroundStyle(.secondary)
            }
            RecordPreview(artwork: theme[vinyl], accent: color, rotating: theme.rotateVinyl)
                .frame(width: 108, height: 108)
            HStack(spacing: 4) {
                ForEach(0..<4) { index in
                    RoundedRectangle(cornerRadius: 2)
                        .fill(index == 0 ? color.opacity(0.55) : .white.opacity(0.10))
                        .frame(height: 12)
                }
            }.accessibilityHidden(true)
            Text(t(region == .leftDeck ? "左唱盘" : "右唱盘", region == .leftDeck ? "LEFT DECK" : "RIGHT DECK"))
                .font(.system(size: 10, weight: .medium)).foregroundStyle(.white.opacity(0.85))
        }
        .padding(9)
        .frame(maxWidth: .infinity)
        .background { surface(region) }
    }

    private var signal: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(t("波形预览", "WAVEFORM PREVIEW")).font(.system(size: 9, weight: .heavy, design: .monospaced))
                .foregroundStyle(.white.opacity(0.8))
            WaveformPreviewRow(channel: 0, accent: color)
                .frame(height: 34)
            WaveformPreviewRow(channel: 1, accent: color)
                .frame(height: 34)
            Text(t("示例信号 · 非实时音频", "SAMPLE SIGNAL · NO AUDIO")).font(.system(size: 8)).foregroundStyle(.secondary)
        }
        .padding(11).frame(maxWidth: .infinity, maxHeight: .infinity)
        .background { surface(.waveform) }
    }

    private var cratePanel: some View {
        VStack(alignment: .leading, spacing: 7) {
            Text(t("音乐分类", "COLLECTIONS")).font(.system(size: 10, weight: .heavy))
            ForEach(["HIP HOP", "TRAP", "R&B", "AFRO"], id: \.self) { s in
                HStack(spacing: 6) {
                    RoundedRectangle(cornerRadius: 2).fill(color).frame(width: 7, height: 7)
                    Text(s).font(.system(size: 10, weight: .medium))
                    Spacer(minLength: 0)
                }
            }
            Spacer(minLength: 0)
        }.padding(10).frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            .background { surface(.crates) }
    }

    private var libraryPanel: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text(t("音乐列表", "TRACK LIBRARY")).font(.system(size: 10, weight: .heavy))
                Spacer()
                Text(t("示例曲目", "SAMPLE TRACKS")).font(.system(size: 8)).foregroundStyle(.secondary)
            }
            ForEach(0..<4) { index in
                let item = [("Night Signal", "92"), ("Red Line", "100"), ("After Hours", "112"), ("Low Frequency", "128")][index]
                HStack {
                    Text(item.0).lineLimit(1)
                    Spacer()
                    Text(item.1).monospacedDigit().foregroundStyle(.white.opacity(0.9))
                }.font(.system(size: 10)).padding(.horizontal, 7).padding(.vertical, 4)
                    .background(item.0 == "Red Line" ? color.opacity(0.48) : .black.opacity(0.30), in: RoundedRectangle(cornerRadius: 3))
            }
            Spacer(minLength: 0)
        }.padding(10).frame(maxWidth: .infinity, maxHeight: .infinity)
            .background { surface(.library) }
    }
}


/// Keep each record's animated face in its own small concrete view. The
/// parent deck does not have to infer the TimelineView's nested types.
@MainActor
private struct RecordPreview: View {
    let artwork: Artwork?
    let accent: Color
    let rotating: Bool

    var body: some View {
        TimelineView(.animation(minimumInterval: 1.0 / 30.0, paused: !rotating)) { context in
            recordFace
                .rotationEffect(.degrees(rotation(at: context.date)))
                .overlay(alignment: .top) {
                    Capsule().fill(accent).frame(width: 3, height: 12).padding(.top, 3)
                }
                .overlay(Circle().strokeBorder(accent.opacity(0.85), lineWidth: 1.5))
        }
    }

    private func rotation(at date: Date) -> Double {
        guard rotating else { return 0 }
        let elapsed = date.timeIntervalSinceReferenceDate
        let cycle = elapsed.truncatingRemainder(dividingBy: 1.8)
        return (cycle / 1.8) * 360
    }

    private var recordFace: some View {
        ZStack {
            Circle().fill(Color.black)
            ForEach(0..<12) { index in
                Circle()
                    .stroke(Color.white.opacity(0.10), lineWidth: 0.7)
                    .padding(CGFloat(index) * 3 + 4)
            }
            Circle().fill(accent.opacity(0.9)).padding(34)
            Circle().fill(Color.white.opacity(0.8)).frame(width: 6, height: 6)
            if let artwork {
                ArtworkLayer(artwork: artwork).clipShape(Circle())
            }
        }
    }
}

/// Two simulation-only channels use independent Canvas rows. Drawing and
/// numeric calculations have explicit concrete types, outside the parent's
/// SwiftUI result-builder and outside the Canvas renderer closure.
@MainActor
private struct WaveformPreviewRow: View {
    let channel: Int
    let accent: Color

    var body: some View {
        Canvas { context, size in
            draw(in: context, size: size)
        }
    }

    private func draw(in context: GraphicsContext, size: CGSize) {
        guard size.width > 0, size.height > 0 else { return }
        let barCount: Int = Swift.max(15, Int(size.width / 4))
        let spacing: CGFloat = size.width / CGFloat(barCount)

        for index in 0..<barCount {
            let phase: Double = Double(index)
            let channelOffset: Double = Double(channel)
            let beat: Double = sin(phase * 0.49 + channelOffset)
            let texture: Double = cos(phase * 1.6)
            let magnitude: Double = 0.12 + 0.82 * abs(beat * texture)
            let height: CGFloat = CGFloat(magnitude) * size.height
            let x: CGFloat = CGFloat(index) * spacing
            let y: CGFloat = (size.height - height) * 0.5
            let rect = CGRect(x: x, y: y, width: 2, height: height)
            let path = Path(roundedRect: rect, cornerRadius: 0.8)
            let fillColor: Color = index % 5 == 0 ? Color.white.opacity(0.75) : accent
            context.fill(path, with: .color(fillColor))
        }

        let playheadX: CGFloat = size.width * 0.55
        var playhead = Path()
        playhead.move(to: CGPoint(x: playheadX, y: 0))
        playhead.addLine(to: CGPoint(x: playheadX, y: size.height))
        context.stroke(playhead, with: .color(Color.white), lineWidth: 1)
    }
}
