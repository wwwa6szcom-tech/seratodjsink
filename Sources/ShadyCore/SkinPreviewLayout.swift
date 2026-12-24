import Foundation
import CoreGraphics

/// Geometry for a single continuous Serato extended-layout preview wallpaper.
/// Coordinates are independent of the input image size.
public enum SkinPreviewLayout {
    public static let nominalWidth: Double = 1800
    public static let nominalHeight: Double = 1080
    public static let libraryTop: Double = 628
    public static var performanceFraction: Double { libraryTop / nominalHeight }

    /// One circular image crop shared by the visual preview and exported
    /// prepared-asset PNG. Pan uses normalized screen coordinates (+Y down).
    public static func platterPlacement(sourceWidth: Double, sourceHeight: Double,
                                         diameter: Double, zoom: Double,
                                         horizontal: Double, vertical: Double) -> CGRect? {
        guard zoom.isFinite, horizontal.isFinite, vertical.isFinite,
              (0.5...3).contains(zoom), (-1...1).contains(horizontal), (-1...1).contains(vertical),
              let base = aspectFill(sourceWidth: sourceWidth, sourceHeight: sourceHeight,
                                    width: diameter, height: diameter) else { return nil }
        let w = Double(base.width) * zoom
        let h = Double(base.height) * zoom
        guard w.isFinite, h.isFinite else { return nil }
        return CGRect(x: CGFloat((diameter-w)/2 + horizontal*diameter/2),
                      y: CGFloat((diameter-h)/2 + vertical*diameter/2),
                      width: CGFloat(w), height: CGFloat(h))
    }

    /// Centered aspect-fill, used once for the whole canvas. The two strengths
    /// must clip this same placement rather than calculate two separate crops.
    public static func aspectFill(sourceWidth: Double, sourceHeight: Double,
                                  width: Double, height: Double) -> CGRect? {
        guard sourceWidth.isFinite, sourceHeight.isFinite, width.isFinite, height.isFinite,
              sourceWidth > 0, sourceHeight > 0, width > 0, height > 0 else { return nil }
        let scale = max(width/sourceWidth, height/sourceHeight)
        let w = sourceWidth*scale, h = sourceHeight*scale
        guard w.isFinite, h.isFinite else { return nil }
        return CGRect(x: CGFloat((width-w)/2), y: CGFloat((height-h)/2),
                      width: CGFloat(w), height: CGFloat(h))
    }
}
