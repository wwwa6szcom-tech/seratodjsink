import Foundation
import CoreGraphics
import ShadyCore

/// Studio settings represent a visual draft only. The native backend has its
/// own capability report, and unsupported properties are never written.
struct PlatterTransform: Equatable, Sendable {
    var zoom = 1.0
    var horizontal = 0.0
    var vertical = 0.0
}

struct PlatterAsset: Sendable {
    let image: Data
    let transform: PlatterTransform
    let width: Int?
    let height: Int?
}

struct SeratoSkinDraft: Equatable, Sendable {
    static let originalAccent = "#007EBC"
    // Matched to the reference extended-mode layout: toolbar/decks/waves/mixer
    // end at the beginning of the library. One image, two opacity treatments.
    static let performanceFraction: CGFloat = CGFloat(SkinPreviewLayout.performanceFraction)

    var wallpaper: Data?
    var performanceStrength = 0.65
    var libraryStrength = 0.18
    var accentHex = originalAccent
    // nil preserves the original behavior: readouts follow the theme accent.
    var platterTextHex: String? = nil
    var effectivePlatterTextHex: String { platterTextHex ?? accentHex }
    var leftPlatter: Data?
    var rightPlatter: Data?
    var leftTransform = PlatterTransform()
    var rightTransform = PlatterTransform()
    var hasArtwork: Bool { wallpaper != nil || leftPlatter != nil || rightPlatter != nil }
    var changedAccent: Bool { accentHex.uppercased() != Self.originalAccent }
}
