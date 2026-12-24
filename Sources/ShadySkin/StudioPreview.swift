import SwiftUI
import Foundation
import AppKit
import ShadyCore

extension Color {
    init(themeHex: String) {
        let n = UInt32(themeHex.dropFirst(), radix: 16) ?? 0x007EBC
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

/// Code-native reconstruction of the supplied Serato 4.0 extended, two-deck
/// blank layout. The reference screenshot is not embedded or distributed.
/// This is a design preview, not a captured window or a playback controller.
@MainActor
struct StudioPreview: View {
    let draft: SeratoSkinDraft
    let customized: Bool
    let sampleLibrary: Bool
    let english: Bool

    var body: some View {
        Canvas { context, size in
            var scaled = context
            scaled.scaleBy(x: size.width / 1800, y: size.height / 1080)
            let artist = SeratoPreviewPainter(context: scaled,
                                             draft: customized ? draft : SeratoSkinDraft(),
                                             sampleLibrary: customized && sampleLibrary,
                                             english: english)
            artist.draw()
        }
        .aspectRatio(1800.0 / 1080.0, contentMode: .fit)
        .clipShape(RoundedRectangle(cornerRadius: 7))
        .overlay(RoundedRectangle(cornerRadius: 7).strokeBorder(Color.white.opacity(0.20), lineWidth: 1))
        .accessibilityLabel(english ? "Serato extended layout design preview, not live" :
            "Serato 双唱盘扩展布局设计预览，非实时窗口")
    }
}

private struct SeratoPreviewPainter {
    let context: GraphicsContext
    let draft: SeratoSkinDraft
    let sampleLibrary: Bool
    let english: Bool

    private var accent: Color { Color(themeHex: draft.accentHex) }
    private var platterTextColor: Color { Color(themeHex: draft.effectivePlatterTextHex) }
    private let chrome = Color(themeHex: "#292929")
    private let deck = Color(themeHex: "#242424")
    private let dark = Color(themeHex: "#101010")
    private let line = Color(themeHex: "#111111")
    private let muted = Color(themeHex: "#808080")
    private let dim = Color(themeHex: "#555555")
    private let light = Color(themeHex: "#C6C6C6")
    private let white = Color(themeHex: "#EEEEEE")
    private let full = CGRect(x: 0, y: 0, width: 1800, height: 1080)

    private func t(_ zh: String, _ en: String) -> String { english ? en : zh }
    private func rect(_ x: CGFloat, _ y: CGFloat, _ w: CGFloat, _ h: CGFloat) -> CGRect {
        CGRect(x: x, y: y, width: w, height: h)
    }
    private func box(_ x: CGFloat, _ y: CGFloat, _ w: CGFloat, _ h: CGFloat,
                     _ color: Color, radius: CGFloat = 0) {
        let r = rect(x, y, w, h)
        let p = radius > 0 ? Path(roundedRect: r, cornerRadius: radius) : Path(r)
        context.fill(p, with: .color(color))
    }

    private func stroke(_ x: CGFloat, _ y: CGFloat, _ w: CGFloat, _ h: CGFloat,
                        _ color: Color, thickness: CGFloat = 1) {
        context.stroke(Path(rect(x, y, w, h)), with: .color(color), lineWidth: thickness)
    }
    private func rule(_ x1: CGFloat, _ y1: CGFloat, _ x2: CGFloat, _ y2: CGFloat,
                      _ color: Color, thickness: CGFloat = 1) {
        var p = Path()
        p.move(to: CGPoint(x: x1, y: y1))
        p.addLine(to: CGPoint(x: x2, y: y2))
        context.stroke(p, with: .color(color), lineWidth: thickness)
    }
    private func circle(_ x: CGFloat, _ y: CGFloat, _ r: CGFloat, _ color: Color) {
        context.fill(Path(ellipseIn: rect(x-r, y-r, 2*r, 2*r)), with: .color(color))
    }
    private func ring(_ x: CGFloat, _ y: CGFloat, _ r: CGFloat, _ color: Color, thickness: CGFloat = 1) {
        context.stroke(Path(ellipseIn: rect(x-r, y-r, 2*r, 2*r)), with: .color(color), lineWidth: thickness)
    }
    private func label(_ value: String, _ x: CGFloat, _ y: CGFloat, size: CGFloat = 14,
                       color: Color? = nil, weight: Font.Weight = .regular, anchor: UnitPoint = .leading) {
        context.draw(Text(value).font(.system(size: size, weight: weight))
            .foregroundColor(color ?? light), at: CGPoint(x: x, y: y), anchor: anchor)
    }
    private func contrastLabel(_ value: String, _ x: CGFloat, _ y: CGFloat, size: CGFloat) {
        // A dark outline plus a pale inner edge preserves chosen dark and light
        // theme colors against any uploaded platter artwork.
        for offset in [CGPoint(x:-2,y:0),CGPoint(x:2,y:0),CGPoint(x:0,y:-2),CGPoint(x:0,y:2)] {
            label(value,x+offset.x,y+offset.y,size:size,color:.black,weight:.bold,anchor:.center)
        }
        for offset in [CGPoint(x:-0.8,y:0),CGPoint(x:0.8,y:0),CGPoint(x:0,y:-0.8),CGPoint(x:0,y:0.8)] {
            label(value,x+offset.x,y+offset.y,size:size,color:.white,weight:.bold,anchor:.center)
        }
        label(value,x,y,size:size,color:platterTextColor,weight:.bold,anchor:.center)
    }

    private func symbol(_ name: String, _ x: CGFloat, _ y: CGFloat, size: CGFloat = 17, color: Color? = nil) {
        context.draw(Text(Image(systemName: name)).font(.system(size: size, weight: .semibold))
            .foregroundColor(color ?? light), at: CGPoint(x: x, y: y), anchor: .center)
    }

    private func button(_ value: String, _ x: CGFloat, _ y: CGFloat, _ width: CGFloat,
                        _ height: CGFloat = 26, selected: Bool = false, enabled: Bool = true) {
        box(x, y, width, height, selected ? accent : dark, radius: 2)
        label(value, x+width/2, y+height/2, size: 13,
              color: enabled ? white : dim, weight: selected ? .semibold : .medium, anchor: .center)
    }

    private func wallpaper(_ data: Data, strength: Double, clip: CGRect) {
        guard strength > 0, let image = ImageAssets.preview(data), image.size.width > 0, image.size.height > 0 else { return }
        var layer = context
        layer.clip(to: Path(clip))
        layer.opacity = strength
        guard let placement = SkinPreviewLayout.aspectFill(sourceWidth: Double(image.size.width),
                  sourceHeight: Double(image.size.height), width: Double(full.width), height: Double(full.height)) else { return }
        layer.draw(Image(nsImage: image), in: placement)
    }

    func draw() {
        // Original dark surfaces; all wallpaper pixels share one image transform.
        box(0, 0, 1800, 1080, chrome)
        box(0, 0, 1800, 36, Color(themeHex: "#353535"))
        box(0, 36, 1800, 45, Color(themeHex: "#202020"))
        box(7, 82, 1786, 194, deck)
        box(8, 280, 1784, 252, .black)
        box(8, 532, 1784, 96, Color(themeHex: "#292929"))
        box(8, 628, 303, 412, Color(themeHex: "#141414"))
        box(322, 628, 1470, 412, Color(themeHex: "#181818"))
        box(8, 628, 303, 71, chrome)
        box(322, 628, 1470, 71, chrome)
        for row in 0..<8 {
            let y = 699 + CGFloat(row)*42
            box(322, y, 1470, 41, row.isMultiple(of: 2) ? Color(themeHex: "#191919") : Color(themeHex: "#252525"))
        }
        box(8, 699, 303, 41, Color(themeHex: "#454545"))
        if let data = draft.wallpaper {
            wallpaper(data, strength: draft.performanceStrength, clip: rect(0, 36, 1800, 592))
            wallpaper(data, strength: draft.libraryStrength, clip: rect(0, 628, 1800, 452))
        }
        titleBar()
        toolbar()
        drawDeck(origin: 9, right: false, platter: draft.leftPlatter, transform: draft.leftTransform)
        drawDeck(origin: 905, right: true, platter: draft.rightPlatter, transform: draft.rightTransform)
        waveforms()
        mixer()
        library()
        status()
    }

    private func titleBar() {
        circle(18, 18, 7.5, Color(themeHex: "#FF5F57"))
        circle(43, 18, 7.5, Color(themeHex: "#FEBC2E"))
        circle(68, 18, 7.5, Color(themeHex: "#28C840"))
        label("Serato DJ Pro", 900, 18, size: 16, color: light, weight: .semibold, anchor: .center)
        rule(0, 36, 1800, 36, .black)
    }

    private func toolbar() {
        button("☼", 9, 45, 26)
        button("1", 39, 45, 26)
        button("2", 69, 45, 27, selected: true)
        button(t("扩展        ▾", "Extended     ▾"), 102, 45, 103)
        button("Link", 225, 45, 42)
        button("MIDI", 270, 45, 42, enabled: false)
        button("◈", 316, 45, 41)
        button("REC", 377, 45, 41)
        button("FX", 422, 45, 42)
        button("⚑", 467, 45, 41)
        button("◜", 512, 45, 41)
        button("+", 556, 45, 41, selected: true)
        label("serato", 876, 57, size: 25, color: white, weight: .black, anchor: .trailing)
        circle(900, 57, 15, accent)
        symbol("waveform", 900, 57, size: 21, color: .white)
        label("DJ Pro", 919, 57, size: 22, color: white)
        label(t("主输出", "MASTER"), 1193, 57, size: 13)
        for i in 0..<24 {
            box(1240+CGFloat(i)*4, 46, 2, 22, .white.opacity(0.08))
        }
        symbol("headphones", 1377, 57, size: 23, color: white)
        label("Expansions", 1412, 57, size: 13)
        label(t("帮助 ▾", "Help ▾"), 1530, 57, size: 13)
        symbol("gearshape.fill", 1574, 57, size: 17)
        symbol("person.crop.circle", 1616, 57, size: 25)
        label("95%", 1705, 57, size: 14, weight: .semibold)
        label("5:55", 1764, 55, size: 15, anchor: .center)
        box(1745, 67, 16, 4, .green)
    }

    private func drawDeck(origin: CGFloat, right: Bool, platter image: Data?, transform: PlatterTransform) {
        let width: CGFloat = 886
        let trackX: CGFloat = right ? origin+230 : origin+34
        let recordX: CGFloat = right ? origin+138 : origin+743
        let controlsX: CGFloat = right ? origin+230 : origin+424
        let padX: CGFloat = right ? origin+468 : origin+104
        let edgeX: CGFloat = right ? origin+854 : origin+2
        let volumeX: CGFloat = right ? origin+827 : origin+30

        // Each deck has original blue selected border and numbered deck tabs.
        stroke(origin, 82, width, 194, accent, thickness: 2.5)
        button(right ? "2" : "1", edgeX, 87, 28, 30, selected: true)
        button(right ? "4" : "3", edgeX, 118, 28, 29)
        box(trackX, 87, 506, 60, .black)
        label(t("拖动曲目至此处", "Drag track here"), trackX+7, 104, size: 19, color: dim)
        label("TAP", trackX+494, 104, size: 17, color: dim, anchor: .trailing)
        box(trackX+506, 87, 30, 60, dark)
        symbol("paintbrush", trackX+520, 102, size: 15, color: dim)
        symbol("square.grid.2x2", trackX+520, 132, size: 16, color: dim)
        let modeX: CGFloat = right ? origin+51 : origin+657
        button("⧉", modeX, 87, 27, selected: true)
        button("◀", right ? origin+201 : origin+807, 87, 25)
        let meterX = right ? origin+4 : origin+844
        ring(meterX+20, 105, 15, light, thickness: 5)
        circle(meterX+20, 105, 8, dark)
        box(meterX+4, 132, 33, 5, light, radius: 1)
        for i in 0..<27 {
            box(meterX+4, 143+CGFloat(i)*4.5, 11, 3, .white.opacity(0.065))
            box(meterX+17, 143+CGFloat(i)*4.5, 11, 3, .white.opacity(0.065))
        }

        circle(recordX, 179, 85, Color(themeHex: "#151515"))
        if let image, let nsImage = ImageAssets.preview(image) {
            var layer = context
            let bounds = rect(recordX-85, 94, 170, 170)
            layer.clip(to: Path(ellipseIn: bounds))
            if let placement = SkinPreviewLayout.platterPlacement(sourceWidth: Double(nsImage.size.width),
                    sourceHeight: Double(nsImage.size.height), diameter: 170, zoom: transform.zoom,
                    horizontal: transform.horizontal, vertical: transform.vertical) {
                layer.draw(Image(nsImage: nsImage), in: placement.offsetBy(dx: bounds.minX, dy: bounds.minY))
            }
        } else {
            circle(recordX, 179, 11, Color(themeHex: "#B0B0B0"))
        }
        // The empty original layout stays blank. Sample loaded-deck data is
        // deliberately preview-only and never written into the platter image.
        if sampleLibrary {
            let bpm = right ? "126.0" : "128.0"
            contrastLabel(bpm, recordX, 155, size: 23)
            contrastLabel(right ? "-1.6%" : "+0.0%", recordX, 182, size: 12)
            contrastLabel(right ? "00:43" : "01:18", recordX-29, 204, size: 13)
            contrastLabel(right ? "-03:02" : "-02:34", recordX+29, 204, size: 13)
            let pointerAngle: Double = right ? -.pi/3 : -.pi/2
            let px = recordX + CGFloat(cos(pointerAngle))*73
            let py = 179 + CGFloat(sin(pointerAngle))*73
            let qx = recordX + CGFloat(cos(pointerAngle))*84
            let qy = 179 + CGFloat(sin(pointerAngle))*84
            rule(px,py,qx,qy,.black,thickness:8)
            rule(px,py,qx,qy,.white,thickness:5)
            rule(px,py,qx,qy,platterTextColor,thickness:3)
        }
        button("⏏", right ? origin+199 : origin+807, 249, 25)

        // Pitch, cue mode buttons and the eight empty trigger pads.
        button("−", edgeX, 159, 28, 25)
        button("+", edgeX, 187, 28, 25)
        button("R", edgeX, 247, 28, 25, enabled: false)
        rule(volumeX+18, 171, volumeX+18, 252, dim)
        for y in [180, 198, 216, 234, 250] {
            rule(volumeX+6, CGFloat(y), volumeX+24, CGFloat(y), dim)
        }
        box(volumeX+1, 204, 32, 16, .black, radius: 2)
        rule(volumeX+2, 211, volumeX+30, 211, white, thickness: 2.5)
        let modeColumn = right ? origin+785 : origin+71
        let modes = ["▣","☷","◜","⟳"]
        for i in 0..<4 {
            button(modes[i], modeColumn, 159+CGFloat(i)*28, 28, 26, selected: i == 0)
        }
        for i in 0..<8 {
            let x = padX + CGFloat(i%4)*79
            let y = 159+CGFloat(i/4)*56
            box(x, y, 76, 53, .black.opacity(0.20), radius: 2)
            label("+", x+38, y+26.5, size: 20, color: dim, anchor: .center)
        }
        button("OFF", controlsX, 159, 32, enabled: false)
        button("SYNC", controlsX+34, 159, 62)
        button("⏮", controlsX+100, 159, 33)
        button("▶", controlsX+136, 159, 57)
        for row in 0..<2 {
            let labels = ["‹","2","4","8","16","›"]
            for col in 0..<6 {
                let w: CGFloat = col == 0 || col == 5 ? 18 : 37
                let offset: CGFloat = col == 0 ? 0 : col == 5 ? 167 : 18 + CGFloat(col-1)*37
                let y = 190 + CGFloat(row)*27
                button(labels[col], controlsX+offset, y, w-2, 25, enabled: false)
            }
        }
        box(controlsX, 246, 193, 27, dark.opacity(0.70), radius: 3)
        label("↔                    ↔", controlsX+96.5, 260, size: 13, color: dim, anchor: .center)
    }

    private func waveforms() {
        stroke(9, 280, 1782, 252, line)
        rule(9, 385, 1791, 385, .white.opacity(0.23), thickness: 1.5)
        rule(9, 425, 1791, 425, .white.opacity(0.23), thickness: 1.5)
        rule(900, 280, 900, 532, .white.opacity(0.85), thickness: 2)
    }

    private func mixer() {
        let locations: [CGFloat] = [430, 527, 625, 723, 1075, 1172, 1270, 1367]
        let names = ["LOW","MID","HI","FILTER","FILTER","LOW","MID","HI"]
        for (i, x) in locations.enumerated() {
            circle(x, 546, 4.5, accent)
            ring(x, 577, 16, i == 3 || i == 4 ? accent.opacity(0.55) : .white.opacity(0.10), thickness: 9)
            circle(x, 577, 11, dark.opacity(0.50))
            rule(x, 557, x, 568, light, thickness: 2)
            label(names[i], x, 608, size: 15, anchor: .center)
        }
        rule(813, 579, 984, 579, .white.opacity(0.24), thickness: 2)
        for x in [813, 856, 900, 942, 984] { rule(CGFloat(x), 569, CGFloat(x), 588, dim) }
        box(887, 560, 26, 37, .black, radius: 3)
        rule(900, 564, 900, 593, white, thickness: 3)
        button("⚙ ▾", 1752, 566, 37)
    }

    private func library() {
        // Toolbar, crate column, distinct metadata columns and unmodified
        // blank striping according to the actual reference.
        stroke(8, 628, 303, 412, line)
        stroke(322, 628, 1470, 412, line)
        label("+", 24, 649, size: 19, weight: .bold)
        symbol("shippingbox.fill", 54, 649, size: 22, color: .orange)
        rule(85, 629, 85, 669, line)
        label("+", 108, 649, size: 19, weight: .bold)
        symbol("shippingbox.fill", 136, 649, size: 22, color: accent)
        rule(157, 629, 157, 669, line)
        symbol("magnifyingglass", 196, 649, size: 24)
        rule(233, 629, 233, 669, line)
        rule(8, 669, 311, 669, line)
        label(t("排序：自定义", "Sort: custom"), 20, 683, size: 16)
        rule(8, 699, 311, 699, line)
        symbol("list.bullet", 342, 649, size: 17)
        label(t("分析文件      ▾", "Analyze files     ▾"), 373, 649, size: 14)
        rule(482, 629, 482, 669, line)
        label(t("文件", "Files"), 1332, 649, size: 15, anchor: .center)
        label(t("准备", "Prepare"), 1391, 649, size: 15, anchor: .center)
        label(t("历史", "History"), 1450, 649, size: 15, anchor: .center)
        box(1478, 630, 313, 39, .black)
        stroke(1485, 636, 29, 26, light)
        label(t("全部", "All"), 1500, 649, size: 11, anchor: .center)
        symbol("magnifyingglass", 1530, 649, size: 18)
        label(t("搜索", "Search"), 1543, 649, size: 17)
        rule(322, 669, 1792, 669, line)
        symbol("info.circle", 342, 684, size: 17)
        symbol("doc", 381, 684, size: 16)
        symbol("record.circle", 420, 684, size: 16)
        let columns: [CGFloat] = [360, 399, 439, 855, 951, 1025, 1464, 1634, 1731]
        for x in columns { rule(x, 669, x, 1039, .black.opacity(0.55)) }
        rule(322, 699, 1792, 699, line)

        guard sampleLibrary else { return }
        let titles = ["Neon Skyline", "Red Mist", "Gravity (Club Mix)", "Midnight Drive",
                      "City Lights", "Lost in Motion", "Rave Protocol", "Back to 2000s"]
        let keys = ["8A","9A","8B","10A","9B","8A","11A","7A"]
        let artists = ["Lunar Echo","Void Transit","Altair","Phase One","Nova & KIRA","Echo Wave","Cyrex","DJ NB"]
        let bpms = [128, 128, 126, 122, 128, 120, 132, 128]
        // Track color tags and musical keys intentionally do not reference accent.
        let tags: [Color] = [.red,.yellow,.blue,.cyan,.green,.blue,.orange,.pink]
        let keyColors: [Color] = [.pink,.pink,.pink,.cyan,.pink,.pink,.cyan,.pink]
        label(t("歌曲", "Track"), 449, 684, size: 15, color: light)
        label("BPM", 866, 684, size: 15)
        label(t("密钥", "Key"), 961, 684, size: 15)
        label(t("艺术家", "Artist"), 1035, 684, size: 15)
        label(t("长度", "Length"), 1474, 684, size: 15)
        label(t("全部（示例数据）", "All (sample data)"), 25, 719, size: 17)
        for i in 0..<8 {
            let y = 699+CGFloat(i)*42
            if i == 0 { box(322, y, 1470, 41, accent.opacity(0.82)) }
            box(410, y+14, 15, 15, tags[i])
            label(titles[i], 449, y+20, size: 19, color: i == 4 ? accent : white)
            label(String(bpms[i]), 869, y+20, size: 17, color: white)
            label(keys[i], 963, y+20, size: 17, color: keyColors[i])
            label(artists[i], 1035, y+20, size: 17, color: white)
            label("03:42.56", 1474, y+20, size: 17, color: white)
        }
    }

    private func status() {
        box(8, 1047, 75, 24, dark, radius: 2)
        label("Autoplay", 45, 1059, size: 12, color: light, weight: .medium, anchor: .center)
        label(sampleLibrary ? t("8 首示例曲目 · 非真实曲库", "8 sample tracks · not your library") :
            t("0 首歌曲 · 未加载曲库", "0 tracks · no library loaded"), 92, 1059, size: 13, color: muted)
    }
}
