import AppKit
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
        let buffer = NSMutableData()
        guard let destination = CGImageDestinationCreateWithData(buffer as CFMutableData, UTType.png.identifier as CFString, 1, nil)
        else { throw ThemeError.invalidImage }
        CGImageDestinationAddImage(destination, image, nil)
        guard CGImageDestinationFinalize(destination) else { throw ThemeError.invalidImage }
        guard buffer.length <= Theme.maxImageBytes else { throw ThemeError.tooLarge }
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
