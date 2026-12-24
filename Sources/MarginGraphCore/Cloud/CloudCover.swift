import AVFoundation
import CoreGraphics
import CryptoKit
import Foundation
import ImageIO
import PDFKit
import SwiftUI
import UniformTypeIdentifiers
#if os(macOS)
import AppKit
#else
import UIKit
#endif

/// Cross-platform compact JPEG cover thumbnail cache and generator for MarginGraph Sync rows.
/// Cached thumbnails are stored outside source document locations so displaying the sync list
/// never requires touching protected containers or downloading full PDFs.
public enum CloudCoverStore {
    private nonisolated(unsafe) static let memoryCache: NSCache<NSString, NSData> = {
        let cache = NSCache<NSString, NSData>()
        cache.countLimit = 400
        return cache
    }()

    public static var defaultDirectory: URL {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("MarginGraph/CloudCovers", isDirectory: true)
    }

    public static func cacheURL(key: String, directory: URL? = nil) -> URL {
        let root = directory ?? defaultDirectory
        let hash = SHA256.hash(data: Data(key.utf8))
            .map { String(format: "%02x", $0) }
            .joined()
        return root.appendingPathComponent(hash).appendingPathExtension("jpg")
    }

    public static func load(key: String, directory: URL? = nil) -> Data? {
        if directory == nil, let cached = memoryCache.object(forKey: key as NSString) {
            return cached as Data
        }
        let url = cacheURL(key: key, directory: directory)
        guard let data = try? Data(contentsOf: url), !data.isEmpty else { return nil }
        if directory == nil {
            memoryCache.setObject(data as NSData, forKey: key as NSString)
        }
        return data
    }

    public static func save(_ data: Data, key: String, directory: URL? = nil) {
        guard !data.isEmpty else { return }
        if directory == nil {
            memoryCache.setObject(data as NSData, forKey: key as NSString)
        }
        let destination = cacheURL(key: key, directory: directory)
        do {
            try FileManager.default.createDirectory(
                at: destination.deletingLastPathComponent(),
                withIntermediateDirectories: true
            )
            try data.write(to: destination, options: .atomic)
        } catch {
            // Cache write failures must never block sync or UI rendering.
        }
    }

    /// Loads or generates a compact JPEG cover thumbnail for a local document.
    public static func localCoverData(
        for url: URL,
        documentType: String? = nil,
        cacheKey: String,
        directory: URL? = nil
    ) -> Data? {
        if let cached = load(key: cacheKey, directory: directory) {
            return cached
        }
        #if os(macOS)
        // Reuse any already-cached shelf cover without touching the original file.
        if let shelfImage = DocumentCoverStore.load(path: url.path, variant: "shelf-v1"),
           let cgImage = shelfImage.cgImage(forProposedRect: nil, context: nil, hints: nil),
           let jpeg = encodeJPEG(from: cgImage, maxDimension: 180, quality: 0.72) {
            save(jpeg, key: cacheKey, directory: directory)
            return jpeg
        }
        #endif
        guard let generated = generateThumbnailData(for: url, documentType: documentType) else {
            return nil
        }
        save(generated, key: cacheKey, directory: directory)
        return generated
    }

    /// Renders a compact JPEG thumbnail (`maxDimension` on longest edge) from a PDF, EPUB, image, or video.
    public static func generateThumbnailData(
        for url: URL,
        documentType: String? = nil,
        maxDimension: CGFloat = 180,
        quality: CGFloat = 0.72
    ) -> Data? {
        guard FileManager.default.fileExists(atPath: url.path) else { return nil }
        let ext = url.pathExtension.lowercased()
        let kind = (documentType ?? MediaDocumentHelper.documentType(for: url)).lowercased()

        #if os(macOS)
        if ext == "epub" || kind == "epub" {
            if let epubImage = MediaDocumentHelper.extractEPUBCoverImage(url: url),
               let cgImage = epubImage.cgImage(forProposedRect: nil, context: nil, hints: nil) {
                return encodeJPEG(from: cgImage, maxDimension: maxDimension, quality: quality)
            }
        }
        #endif

        if kind == "image" || ["png", "jpg", "jpeg", "webp", "heic", "heif", "gif", "tiff", "bmp"].contains(ext) {
            if let source = CGImageSourceCreateWithURL(url as CFURL, nil) {
                let options: [CFString: Any] = [
                    kCGImageSourceCreateThumbnailFromImageAlways: true,
                    kCGImageSourceShouldCacheImmediately: true,
                    kCGImageSourceCreateThumbnailWithTransform: true,
                    kCGImageSourceThumbnailMaxPixelSize: Int(maxDimension)
                ]
                if let cgImage = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary) {
                    return encodeJPEG(from: cgImage, maxDimension: maxDimension, quality: quality)
                }
            }
        }

        if kind == "video" || ["mp4", "mov", "m4v"].contains(ext) {
            let asset = AVURLAsset(url: url)
            let generator = AVAssetImageGenerator(asset: asset)
            generator.appliesPreferredTrackTransform = true
            generator.maximumSize = CGSize(width: maxDimension, height: maxDimension)
            let time = CMTime(seconds: 1, preferredTimescale: 60)
            if let cgImage = try? generator.copyCGImage(at: time, actualTime: nil) {
                return encodeJPEG(from: cgImage, maxDimension: maxDimension, quality: quality)
            }
            if let cgImage = try? generator.copyCGImage(at: .zero, actualTime: nil) {
                return encodeJPEG(from: cgImage, maxDimension: maxDimension, quality: quality)
            }
        }

        if let document = PDFDocument(url: url), let page = document.page(at: 0) {
            let box = page.bounds(for: .cropBox)
            guard box.width > 0, box.height > 0 else { return nil }
            let scale = min(maxDimension / max(box.width, box.height), 1.0)
            let targetSize = CGSize(
                width: max(1, (box.width * scale).rounded()),
                height: max(1, (box.height * scale).rounded())
            )
            let image = page.thumbnail(of: targetSize, for: .cropBox)
            #if os(macOS)
            if let cgImage = image.cgImage(forProposedRect: nil, context: nil, hints: nil) {
                return encodeJPEG(from: cgImage, maxDimension: maxDimension, quality: quality)
            }
            #else
            if let cgImage = image.cgImage {
                return encodeJPEG(from: cgImage, maxDimension: maxDimension, quality: quality)
            }
            #endif
        }

        return nil
    }

    private static func encodeJPEG(from source: CGImage, maxDimension: CGFloat, quality: CGFloat) -> Data? {
        let width = CGFloat(source.width)
        let height = CGFloat(source.height)
        guard width > 0, height > 0 else { return nil }

        let targetImage: CGImage
        let longest = max(width, height)
        if longest > maxDimension {
            let scale = maxDimension / longest
            let newW = max(1, Int((width * scale).rounded()))
            let newH = max(1, Int((height * scale).rounded()))
            guard let colorSpace = CGColorSpace(name: CGColorSpace.sRGB),
                  let ctx = CGContext(
                    data: nil,
                    width: newW,
                    height: newH,
                    bitsPerComponent: 8,
                    bytesPerRow: 0,
                    space: colorSpace,
                    bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
                  ) else {
                return nil
            }
            ctx.interpolationQuality = .high
            ctx.setFillColor(red: 1, green: 1, blue: 1, alpha: 1)
            ctx.fill(CGRect(x: 0, y: 0, width: newW, height: newH))
            ctx.draw(source, in: CGRect(x: 0, y: 0, width: newW, height: newH))
            guard let resized = ctx.makeImage() else { return nil }
            targetImage = resized
        } else {
            targetImage = source
        }

        let mutable = NSMutableData()
        guard let dest = CGImageDestinationCreateWithData(
            mutable,
            UTType.jpeg.identifier as CFString,
            1,
            nil
        ) else {
            return nil
        }
        let props: [CFString: Any] = [kCGImageDestinationLossyCompressionQuality: quality]
        CGImageDestinationAddImage(dest, targetImage, props as CFDictionary)
        guard CGImageDestinationFinalize(dest) else { return nil }
        return mutable as Data
    }

    public static func image(from data: Data) -> Image? {
        #if os(macOS)
        guard let img = NSImage(data: data) else { return nil }
        return Image(nsImage: img)
        #else
        guard let img = UIImage(data: data) else { return nil }
        return Image(uiImage: img)
        #endif
    }
}
