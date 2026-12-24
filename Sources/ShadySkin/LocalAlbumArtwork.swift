import AppKit
import AVFoundation
import ImageIO
import SwiftUI
import UniformTypeIdentifiers

/// Loads embedded art only from positively verified paths returned by the
/// local recommendation helper. No remote artwork, album lookup, playback,
/// scanning or audio decoding. Thumbnail work is serial and low priority.
private final class LocalAlbumArtworkCache: @unchecked Sendable {
    static let shared=LocalAlbumArtworkCache()
    private let queue=DispatchQueue(label:"DJNB.artwork",qos:.background)
    private let cache=NSCache<NSString,NSData>()
    private var absent=Set<String>()
    private let audioExtensions:Set<String>=["mp3","m4a","aac","aif","aiff","flac","wav","alac","ogg","opus"]

    private init() {
        cache.countLimit=200
        cache.totalCostLimit=5*1024*1024
    }

    func load(_ path:String) async -> Data? {
        guard path.hasPrefix("/"),!path.contains("\u{0}"),!Task.isCancelled else { return nil }
        return await withCheckedContinuation { continuation in
            queue.async { [self] in
                autoreleasepool {
                    continuation.resume(returning:thumbnail(path))
                }
            }
        }
    }

    private func thumbnail(_ path:String)->Data? {
        let url=URL(fileURLWithPath:path)
        guard audioExtensions.contains(url.pathExtension.lowercased()),
              url.resolvingSymlinksInPath().standardizedFileURL.path==url.standardizedFileURL.path,
              let value=try? url.resourceValues(forKeys:[.isRegularFileKey,.isSymbolicLinkKey,.fileSizeKey,.contentModificationDateKey]),
              value.isRegularFile == true,value.isSymbolicLink != true,
              let bytes=value.fileSize,bytes>0,let stamp=value.contentModificationDate else { return nil }
        let key=path+"|"+String(bytes)+"|"+String(stamp.timeIntervalSinceReferenceDate)
        if let cached=cache.object(forKey:key as NSString) { return cached as Data }
        if absent.contains(key) { return nil }
        // Read only embedded artwork metadata using the platform media
        // container. Missing/unsupported artwork leaves a neutral placeholder.
        let asset=AVURLAsset(url:url,options:[AVURLAssetPreferPreciseDurationAndTimingKey:false])
        let artwork=AVMetadataItem.metadataItems(from:asset.commonMetadata,filteredByIdentifier:.commonIdentifierArtwork).first
        guard let raw=artwork?.dataValue,raw.count>0,raw.count<=12*1024*1024,
              let source=CGImageSourceCreateWithData(raw as CFData,nil),
              let img=CGImageSourceCreateThumbnailAtIndex(source,0,[
                kCGImageSourceCreateThumbnailFromImageAlways:true,
                kCGImageSourceThumbnailMaxPixelSize:160,
                kCGImageSourceCreateThumbnailWithTransform:true
              ] as CFDictionary) else {
            if absent.count>=256 { absent.removeAll(keepingCapacity:true) }
            absent.insert(key)
            return nil
        }
        let out=NSMutableData()
        guard let destination=CGImageDestinationCreateWithData(out as CFMutableData,UTType.png.identifier as CFString,1,nil) else { return nil }
        CGImageDestinationAddImage(destination,img,nil)
        guard CGImageDestinationFinalize(destination),out.length<=512*1024 else { return nil }
        cache.setObject(out,forKey:key as NSString,cost:out.length)
        return out as Data
    }
}

struct LocalAlbumArtworkView: View {
    let path:String?
    let size:CGFloat
    @State private var image:NSImage?
    var body:some View {
        ZStack {
            RoundedRectangle(cornerRadius:5).fill(Color.primary.opacity(0.07))
            if let image {
                Image(nsImage:image).resizable().scaledToFill()
            } else {
                Image(systemName:"opticaldisc").font(.system(size:size*0.45)).foregroundStyle(Color.secondary)
            }
        }.frame(width:size,height:size).clipShape(RoundedRectangle(cornerRadius:5))
            .task(id:path) {
                image=nil
                guard let path,let bytes=await LocalAlbumArtworkCache.shared.load(path),!Task.isCancelled else { return }
                image=NSImage(data:bytes)
            }
    }
}
