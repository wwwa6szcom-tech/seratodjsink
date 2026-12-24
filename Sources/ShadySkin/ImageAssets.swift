import AppKit
import CoreGraphics
import ImageIO
import UniformTypeIdentifiers
import ShadyCore

enum ImageAssets {
    static func normalized(_ url: URL) throws -> Data {
        let values = try url.resourceValues(forKeys: [.fileSizeKey, .isRegularFileKey])
        guard values.isRegularFile == true, let size = values.fileSize,
              size <= 80 * 1024 * 1024 else { throw ThemeError.tooLarge }
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil),
              let image = CGImageSourceCreateThumbnailAtIndex(source, 0, [
                kCGImageSourceCreateThumbnailFromImageAlways: true,
                kCGImageSourceCreateThumbnailWithTransform: true,
                kCGImageSourceThumbnailMaxPixelSize: 1600,
                kCGImageSourceShouldCacheImmediately: true
              ] as CFDictionary) else { throw ThemeError.invalidImage }
        // Normalize all supported artwork (including indexed and 16-bit PNGs)
        // into the 8-bit RGBA sRGB format required by the native asset validator.
        guard let colorSpace = CGColorSpace(name: CGColorSpace.sRGB),
              let normalized = CGContext(data: nil, width: image.width, height: image.height,
                                         bitsPerComponent: 8, bytesPerRow: image.width * 4,
                                         space: colorSpace,
                                         bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else {
            throw ThemeError.invalidImage
        }
        normalized.draw(image, in: CGRect(x: 0, y: 0, width: CGFloat(image.width), height: CGFloat(image.height)))
        guard let rgba = normalized.makeImage() else { throw ThemeError.invalidImage }
        let buffer = NSMutableData()
        guard let destination = CGImageDestinationCreateWithData(buffer as CFMutableData, UTType.png.identifier as CFString, 1, nil)
        else { throw ThemeError.invalidImage }
        CGImageDestinationAddImage(destination, rgba, nil)
        guard CGImageDestinationFinalize(destination) else { throw ThemeError.invalidImage }
        guard buffer.length <= Theme.maxImageBytes else { throw ThemeError.tooLarge }
        return buffer as Data
    }

    /// Bake one continuous wallpaper; the lower portion is dimmed without
    /// rescaling or duplicating the image. Native renderer mapping is not verified.
    static func bakedWallpaper(_ data: Data, upper: Double, lower: Double,
                               targetWidth: Int?, targetHeight: Int?) throws -> Data {
        guard upper.isFinite, lower.isFinite, (0...1).contains(upper), (0...1).contains(lower),
              let source = CGImageSourceCreateWithData(data as CFData, nil),
              let image = CGImageSourceCreateImageAtIndex(source, 0, nil) else {
            throw ThemeError.invalidImage
        }
        let width = max(1, targetWidth ?? image.width)
        let height = max(1, targetHeight ?? image.height)
        let factor = min(1, 1600.0 / Double(max(width, height)))
        let w = max(1, Int(Double(width) * factor))
        let h = max(1, Int(Double(height) * factor))
        guard let space = CGColorSpace(name: CGColorSpace.sRGB),
              let context = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8,
                                      bytesPerRow: w * 4, space: space,
                                      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else {
            throw ThemeError.invalidImage
        }
        let full = CGRect(x: 0, y: 0, width: CGFloat(w), height: CGFloat(h))
        context.setFillColor(NSColor.black.cgColor)
        context.fill(full)
        guard let drawRect = SkinPreviewLayout.aspectFill(sourceWidth: Double(image.width),
                  sourceHeight: Double(image.height), width: Double(w), height: Double(h)) else { throw ThemeError.invalidImage }
        let lowerHeight = CGFloat(h) * (1 - SeratoSkinDraft.performanceFraction)
        for (clip, opacity) in [(CGRect(x: 0, y: lowerHeight, width: CGFloat(w), height: CGFloat(h)-lowerHeight), upper),
                                (CGRect(x: 0, y: 0, width: CGFloat(w), height: lowerHeight), lower)] {
            context.saveGState()
            context.clip(to: clip)
            context.setAlpha(CGFloat(opacity))
            context.draw(image, in: drawRect)
            context.restoreGState()
        }
        guard let output = context.makeImage() else { throw ThemeError.invalidImage }
        let buffer = NSMutableData()
        guard let destination = CGImageDestinationCreateWithData(buffer as CFMutableData, UTType.png.identifier as CFString, 1, nil) else {
            throw ThemeError.invalidImage
        }
        CGImageDestinationAddImage(destination, output, nil)
        guard CGImageDestinationFinalize(destination), buffer.length <= Theme.maxImageBytes else { throw ThemeError.tooLarge }
        return buffer as Data
    }

    /// Produce a circularly clipped image at the prepared asset's aspect.
    /// Transparent corners preserve the platter silhouette; the artwork within
    /// the circle has a dark base. No text or playback pointer is baked into it.
    static func bakedPlatter(_ asset: PlatterAsset) throws -> Data {
        guard let source = CGImageSourceCreateWithData(asset.image as CFData, nil),
              let image = CGImageSourceCreateImageAtIndex(source, 0, nil) else { throw ThemeError.invalidImage }
        let width = max(1, asset.width ?? 800)
        let height = max(1, asset.height ?? 800)
        let factor = min(1, 1600.0 / Double(max(width,height)))
        let w = max(1, Int(Double(width)*factor))
        let h = max(1, Int(Double(height)*factor))
        let diameter = Double(min(w,h))
        guard let placement = SkinPreviewLayout.platterPlacement(sourceWidth: Double(image.width), sourceHeight: Double(image.height),
                  diameter: diameter, zoom: asset.transform.zoom, horizontal: asset.transform.horizontal,
                  vertical: asset.transform.vertical),
              let space = CGColorSpace(name: CGColorSpace.sRGB),
              let context = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w*4,
                                      space: space, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { throw ThemeError.invalidImage }
        let originX = (CGFloat(w)-CGFloat(diameter))/2
        let originY = (CGFloat(h)-CGFloat(diameter))/2
        let circle = CGRect(x: originX, y: originY, width: CGFloat(diameter), height: CGFloat(diameter))
        context.clear(CGRect(x: 0,y: 0,width: CGFloat(w),height: CGFloat(h)))
        context.addEllipse(in: circle)
        context.clip()
        context.setFillColor(CGColor(gray: 0.082, alpha: 1))
        context.fill(circle)
        // Core Graphics bitmap coordinates increase upwards, unlike SwiftUI.
        let draw = CGRect(x: originX+placement.minX,
                          y: originY+CGFloat(diameter)-placement.maxY,
                          width: placement.width,height: placement.height)
        context.draw(image, in: draw)
        guard let output = context.makeImage() else { throw ThemeError.invalidImage }
        let buffer = NSMutableData()
        guard let destination = CGImageDestinationCreateWithData(buffer as CFMutableData, UTType.png.identifier as CFString, 1, nil) else { throw ThemeError.invalidImage }
        CGImageDestinationAddImage(destination, output, nil)
        guard CGImageDestinationFinalize(destination), buffer.length <= Theme.maxImageBytes else { throw ThemeError.tooLarge }
        return buffer as Data
    }

    static func validate(_ theme: Theme) throws {
        _ = try theme.validated()
        for item in theme.artwork.values {
            guard let source = CGImageSourceCreateWithData(item.image as CFData, nil),
                  CGImageSourceGetCount(source) == 1,
                  let type = CGImageSourceGetType(source), type as String == UTType.png.identifier,
                  let props = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
                  let width = props[kCGImagePropertyPixelWidth] as? Int,
                  let height = props[kCGImagePropertyPixelHeight] as? Int,
                  (1...1600).contains(width), (1...1600).contains(height),
                  CGImageSourceCreateImageAtIndex(source, 0, nil) != nil
            else { throw ThemeError.invalidImage }
        }
    }

    private static let cache: NSCache<NSData, NSImage> = {
        let c = NSCache<NSData, NSImage>()
        c.countLimit = 16
        c.totalCostLimit = 96 * 1024 * 1024
        return c
    }()

    static func preview(_ data: Data) -> NSImage? {
        let key = data as NSData
        if let cached = cache.object(forKey: key) { return cached }
        guard let image = NSImage(data: data) else { return nil }
        cache.setObject(image, forKey: key, cost: 1600 * 1600 * 4)
        return image
    }
}
