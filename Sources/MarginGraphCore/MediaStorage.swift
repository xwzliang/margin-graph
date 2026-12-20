import Foundation
import CryptoKit
import CoreGraphics
import ImageIO
import UniformTypeIdentifiers
import AVFoundation

import AppKit
import SQLite3

public final class MediaStorage: @unchecked Sendable {
    public let directoryURL: URL
    private let fileManager: FileManager

    public var fallbackDirectories: [URL] = []
    public var fallbackDatabaseURL: URL?
    public var mediaBlobResolver: (@Sendable (String) -> Data?)?

    private let displayImageCache = NSCache<NSString, NSImage>()
    private let memoryCache = NSCache<NSString, NSData>()
    private let dbQueue = DispatchQueue(label: "com.margingraph.mediastorage.db")
    private var cachedDbPointer: OpaquePointer?
    private var cachedDbURL: URL?

    public init(directoryURL: URL? = nil, fileManager: FileManager = .default) throws {
        self.fileManager = fileManager
        memoryCache.countLimit = 512
        memoryCache.totalCostLimit = 32 * 1024 * 1024
        displayImageCache.countLimit = 256
        displayImageCache.totalCostLimit = 96 * 1024 * 1024
        if let directoryURL {
            self.directoryURL = directoryURL
        } else {
            let base = fileManager.urls(for: .applicationSupportDirectory, in: .userDomainMask).first!
            self.directoryURL = base
                .appendingPathComponent("MarginGraph", isDirectory: true)
                .appendingPathComponent("media", isDirectory: true)
        }
        try fileManager.createDirectory(at: self.directoryURL, withIntermediateDirectories: true)
    }

    @discardableResult
    func saveImportedImage(_ data: Data) throws -> String {
        try saveImage(data, format: "heic", quality: 0.85)
    }

    public func saveImage(_ data: Data, format: String = "heic", quality: Double = 0.82) throws -> String {
        let requestedExt = format.lowercased().trimmingCharacters(in: CharacterSet(charactersIn: "."))

        // If HEIC is requested and input data can be converted, recompress to hardware HEIC
        if requestedExt == "heic" {
            if let heicData = convertToHEIC(data: data, quality: quality) {
                return try writeData(heicData, ext: "heic")
            }
        }

        // If direct save or fallback
        let ext = requestedExt.isEmpty ? "png" : requestedExt
        return try writeData(data, ext: ext)
    }

    @discardableResult
    public func saveCGImage(_ image: CGImage, format: String = "heic", quality: Double = 0.82) throws -> String {
        let requestedExt = format.lowercased().trimmingCharacters(in: CharacterSet(charactersIn: "."))
        let utType = (requestedExt == "heic" ? UTType.heic : (requestedExt == "jpg" || requestedExt == "jpeg" ? UTType.jpeg : UTType.png)).identifier

        let mutableData = NSMutableData()
        guard let destination = CGImageDestinationCreateWithData(mutableData as CFMutableData, utType as CFString, 1, nil) else {
            // Fallback to PNG
            guard let pngDest = CGImageDestinationCreateWithData(mutableData as CFMutableData, UTType.png.identifier as CFString, 1, nil) else {
                throw NSError(domain: "MediaStorage", code: 1, userInfo: [NSLocalizedDescriptionKey: "Failed to create image destination"])
            }
            CGImageDestinationAddImage(pngDest, image, nil)
            CGImageDestinationFinalize(pngDest)
            return try writeData(mutableData as Data, ext: "png")
        }

        let options: [CFString: Any] = [
            kCGImageDestinationLossyCompressionQuality: quality
        ]
        CGImageDestinationAddImage(destination, image, options as CFDictionary)
        if CGImageDestinationFinalize(destination) {
            return try writeData(mutableData as Data, ext: requestedExt)
        } else {
            throw NSError(domain: "MediaStorage", code: 2, userInfo: [NSLocalizedDescriptionKey: "Failed to finalize image destination"])
        }
    }

    @discardableResult
    public func generateVideoPosterFrame(url: URL, timestampSeconds: Double, quality: Double = 0.82) throws -> String {
        let asset = AVURLAsset(url: url)
        let generator = AVAssetImageGenerator(asset: asset)
        generator.appliesPreferredTrackTransform = true
        generator.requestedTimeToleranceBefore = .zero
        generator.requestedTimeToleranceAfter = .zero
        generator.maximumSize = CGSize(width: 1280, height: 720)

        let targetTime = CMTime(seconds: max(0, timestampSeconds), preferredTimescale: 600)
        var actualTime = CMTime.zero
        let cgImage = try generator.copyCGImage(at: targetTime, actualTime: &actualTime)
        return try saveCGImage(cgImage, format: "heic", quality: quality)
    }

    /// Keep the decoded display representation across viewport redraws and card culling.
    /// Hashes are content identities; failed loads are deliberately not cached.
    @MainActor
    public func displayImage(hash: String) -> NSImage? {
        if let image = displayImageCache.object(forKey: hash as NSString) { return image }
        guard let data = loadImage(hash: hash), let image = NSImage(data: data) else { return nil }
        // Charge the largest representation at four bytes per pixel without
        // forcing lazy images to draw into a second bitmap.
        let pixels = image.representations.map { max(0, $0.pixelsWide) * max(0, $0.pixelsHigh) }.max() ?? 0
        displayImageCache.setObject(image, forKey: hash as NSString, cost: max(data.count, pixels * 4))
        return image
    }

    public func loadImage(hash: String) -> Data? {
        let key = hash as NSString
        if let cached = memoryCache.object(forKey: key) {
            return cached as Data
        }

        let url = imageURL(hash: hash)
        if let data = try? Data(contentsOf: url), !data.isEmpty {
            if let img = Self.extractImageData(from: data) ?? (NSImage(data: data) != nil ? data : nil) {
                memoryCache.setObject(img as NSData, forKey: key, cost: img.count)
                return img
            }
        }
        for fallback in fallbackDirectories {
            let direct = fallback.appendingPathComponent(hash)
            if fileManager.fileExists(atPath: direct.path), let data = try? Data(contentsOf: direct), !data.isEmpty {
                if let img = Self.extractImageData(from: data) ?? (NSImage(data: data) != nil ? data : nil) {
                    memoryCache.setObject(img as NSData, forKey: key, cost: img.count)
                    return img
                }
            }
            if !hash.contains(".") {
                for ext in ["heic", "png", "jpg", "jpeg", "webp"] {
                    let candidate = fallback.appendingPathComponent("\(hash).\(ext)")
                    if fileManager.fileExists(atPath: candidate.path), let data = try? Data(contentsOf: candidate), !data.isEmpty {
                        if let img = Self.extractImageData(from: data) ?? (NSImage(data: data) != nil ? data : nil) {
                            memoryCache.setObject(img as NSData, forKey: key, cost: img.count)
                            return img
                        }
                    }
                }
            }
        }

        if let resolver = mediaBlobResolver, let data = resolver(hash) {
            if let img = Self.extractImageData(from: data) ?? (NSImage(data: data) != nil ? data : nil) {
                memoryCache.setObject(img as NSData, forKey: key, cost: img.count)
                return img
            }
        }

        if let dbURL = fallbackDatabaseURL {
            if let data = loadMediaBlobFromDatabase(dbURL: dbURL, md5: hash) {
                memoryCache.setObject(data as NSData, forKey: key, cost: data.count)
                return data
            }
        }

        return nil
    }

    func retainImageForLibraryMove(hash: String) throws {
        guard !hash.isEmpty, hash == (hash as NSString).lastPathComponent, hash != ".", hash != ".." else { return }
        let local = directoryURL.appendingPathComponent(hash)
        guard !fileManager.fileExists(atPath: local.path), let data = loadImage(hash: hash) else { return }
        try data.write(to: local, options: .atomic)
    }

    private func loadMediaBlobFromDatabase(dbURL: URL, md5: String) -> Data? {
        dbQueue.sync {
            if cachedDbURL != dbURL || cachedDbPointer == nil {
                if let cachedDbPointer {
                    sqlite3_close(cachedDbPointer)
                    self.cachedDbPointer = nil
                }
                var db: OpaquePointer?
                let uri = dbURL.absoluteString + "?immutable=1"
                if sqlite3_open_v2(uri, &db, SQLITE_OPEN_READONLY | SQLITE_OPEN_URI, nil) == SQLITE_OK {
                    self.cachedDbPointer = db
                    self.cachedDbURL = dbURL
                } else {
                    sqlite3_close(db)
                }
            }
            guard let db = cachedDbPointer else { return nil }
            var stmt: OpaquePointer?
            let query = "SELECT ZDATA FROM ZMEDIA WHERE ZMD5=? LIMIT 1"
            guard sqlite3_prepare_v2(db, query, -1, &stmt, nil) == SQLITE_OK, let stmt else { return nil }
            defer { sqlite3_finalize(stmt) }
            let transient = unsafeBitCast(-1, to: sqlite3_destructor_type.self)
            sqlite3_bind_text(stmt, 1, md5, -1, transient)
            if sqlite3_step(stmt) == SQLITE_ROW {
                if let bytes = sqlite3_column_blob(stmt, 0) {
                    let count = Int(sqlite3_column_bytes(stmt, 0))
                    if count > 0 {
                        let rawData = Data(bytes: bytes, count: count)
                        return Self.extractImageData(from: rawData) ?? (NSImage(data: rawData) != nil ? rawData : nil)
                    }
                }
            }
            return nil
        }
    }

    public func configureFallbacks(workingDatabase url: URL, documents: [Document]) {
        // Working databases retain document paths into their source backup.
        // Restore attachment lookup from those roots when opened directly.
        let roots = Set(documents.compactMap { document -> URL? in
            let source = URL(fileURLWithPath: document.filePath)
            return source.pathComponents.indices.reversed().compactMap { index -> URL? in
                let component = source.pathComponents[index]
                guard ["marginbackupall", "marginbackup", "marginpkg"].contains((component as NSString).pathExtension.lowercased()) else { return nil }
                return URL(fileURLWithPath: NSString.path(withComponents: Array(source.pathComponents[...index])))
            }.first
        })
        let backups = roots.sorted { $0.path < $1.path }
        configureFallbacks(
            workingDatabase: url,
            backupDirectories: backups.map { $0.appendingPathComponent("MarginNotes.sqlite.files") },
            backupDatabase: backups.first?.appendingPathComponent("MarginNotes.sqlite")
        )
    }

    /// Opening a restored library folder and opening its SQLite file must
    /// resolve the same loose images, ahead of the original backup.
    public func configureFallbacks(workingDatabase: URL, backupDirectories: [URL], backupDatabase: URL?) {
        clearFallbackDatabase()
        let portable = workingDatabase.deletingLastPathComponent().appendingPathComponent("Media", isDirectory: true)
        fallbackDirectories = fileManager.fileExists(atPath: portable.path) ? [portable] + backupDirectories : backupDirectories
        fallbackDatabaseURL = backupDatabase
        memoryCache.removeAllObjects()
        displayImageCache.removeAllObjects()
    }

    public func clearFallbackDatabase() {
        dbQueue.sync {
            if let cachedDbPointer {
                sqlite3_close(cachedDbPointer)
                self.cachedDbPointer = nil
            }
            self.cachedDbURL = nil
            self.fallbackDatabaseURL = nil
        }
    }

    deinit {
        if let cachedDbPointer {
            sqlite3_close(cachedDbPointer)
        }
    }

    public func imageURL(hash: String) -> URL {
        let directURL = directoryURL.appendingPathComponent(hash)
        if fileManager.fileExists(atPath: directURL.path) {
            return directURL
        }

        // Try checking common extensions if hash has none
        if !hash.contains(".") {
            for ext in ["heic", "png", "jpg", "jpeg", "webp"] {
                let candidate = directoryURL.appendingPathComponent("\(hash).\(ext)")
                if fileManager.fileExists(atPath: candidate.path) {
                    return candidate
                }
            }
        }

        // Try checking fallback directories (e.g. MarginNotes.sqlite.files in external backup)
        for fallback in fallbackDirectories {
            let candidateDirect = fallback.appendingPathComponent(hash)
            if fileManager.fileExists(atPath: candidateDirect.path) {
                return candidateDirect
            }
            if !hash.contains(".") {
                for ext in ["heic", "png", "jpg", "jpeg", "webp"] {
                    let candidate = fallback.appendingPathComponent("\(hash).\(ext)")
                    if fileManager.fileExists(atPath: candidate.path) {
                        return candidate
                    }
                }
            }
        }

        return directURL
    }

    private func writeData(_ data: Data, ext: String) throws -> String {
        let digest = SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
        let filename = ext.isEmpty ? digest : "\(digest).\(ext)"
        let fileURL = directoryURL.appendingPathComponent(filename)
        if !fileManager.fileExists(atPath: fileURL.path) {
            try data.write(to: fileURL, options: .atomic)
        }
        return filename
    }

    private func convertToHEIC(data: Data, quality: Double) -> Data? {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil),
              let cgImage = CGImageSourceCreateImageAtIndex(source, 0, nil) else {
            return nil
        }

        let mutableData = NSMutableData()
        guard let dest = CGImageDestinationCreateWithData(mutableData as CFMutableData, UTType.heic.identifier as CFString, 1, nil) else {
            return nil
        }

        let options: [CFString: Any] = [
            kCGImageDestinationLossyCompressionQuality: quality
        ]
        CGImageDestinationAddImage(dest, cgImage, options as CFDictionary)
        guard CGImageDestinationFinalize(dest) else {
            return nil
        }
        return mutableData as Data
    }
}
