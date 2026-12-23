import SwiftUI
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
                    .scaleEffect(artwork.zoom)
                    .offset(x: geo.size.width * artwork.x / 2, y: geo.size.height * artwork.y / 2)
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
            TimelineView(.animation(minimumInterval: 1.0 / 30.0, paused: !theme.rotateVinyl)) { context in
                let angle = theme.rotateVinyl ? context.date.timeIntervalSinceReferenceDate.truncatingRemainder(dividingBy: 1.8) / 1.8 * 360 : 0
                ZStack {
                    Circle().fill(.black)
                    ForEach(0..<12) { index in
                        Circle().stroke(.white.opacity(0.10), lineWidth: 0.7).padding(CGFloat(index) * 3 + 4)
                    }
                    Circle().fill(color.opacity(0.9)).padding(34)
                    Circle().fill(.white.opacity(0.8)).frame(width: 6, height: 6)
                    if let artwork = theme[vinyl] {
                        ArtworkLayer(artwork: artwork).clipShape(Circle())
                    }
                }
                .rotationEffect(.degrees(angle))
                .overlay(alignment: .top) {
                    Capsule().fill(color).frame(width: 3, height: 12).padding(.top, 3)
                }
                .overlay(Circle().strokeBorder(color.opacity(0.85), lineWidth: 1.5))
            }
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
            ForEach(0..<2) { channel in
                Canvas { ctx, size in
                    let bars = Swift.max(15, Int(size.width / 4))
                    for i in 0..<bars {
                        let x = Double(i) * size.width / Double(bars)
                        let height = (0.12 + 0.82 * abs(sin(Double(i) * 0.49 + Double(channel)) * cos(Double(i) * 1.6))) * size.height
                        let rect = CGRect(x: x, y: (size.height-height)/2, width: 2, height: height)
                        ctx.fill(Path(roundedRect: rect, cornerRadius: 0.8), with: .color(i % 5 == 0 ? .white.opacity(0.75) : color))
                    }
                    var p = Path()
                    p.move(to: CGPoint(x: size.width * 0.55, y: 0))
                    p.addLine(to: CGPoint(x: size.width * 0.55, y: size.height))
                    ctx.stroke(p, with: .color(.white), lineWidth: 1)
                }.frame(height: 34)
            }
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
