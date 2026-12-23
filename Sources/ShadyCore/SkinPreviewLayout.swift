import Foundation

/// Geometry for a single continuous Serato extended-layout preview wallpaper.
/// Coordinates are independent of the input image size.
public enum SkinPreviewLayout {
    public static let nominalWidth: Double = 1800
    public static let nominalHeight: Double = 1080
    public static let libraryTop: Double = 628
    public static var performanceFraction: Double { libraryTop / nominalHeight }

    /// Centered aspect-fill, used once for the whole canvas. The two strengths
    /// must clip this same placement rather than calculate two separate crops.
    public static func aspectFill(sourceWidth: Double, sourceHeight: Double,
                                  width: Double, height: Double) -> CGRect? {
        guard sourceWidth.isFinite, sourceHeight.isFinite, width.isFinite, height.isFinite,
              sourceWidth > 0, sourceHeight > 0, width > 0, height > 0 else { return nil }
        let scale = max(width/sourceWidth, height/sourceHeight)
        let w = sourceWidth*scale, h = sourceHeight*scale
        guard w.isFinite, h.isFinite else { return nil }
        return CGRect(x: (width-w)/2, y: (height-h)/2, width: w, height: h)
    }
}
