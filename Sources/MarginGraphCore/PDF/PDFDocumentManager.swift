import Foundation
import AppKit
import PDFKit
import CryptoKit

// Serialize competing layout changes away from AppKit. A cancelled request
// waiting behind a conversion must never replace a more recent edition.
public actor EBookReader {
    public init() {}

    public func open(url: URL, md5: String, options: TypographyOptions? = nil) throws -> PDFDocumentManager {
        try Task.checkCancellation()
        return try PDFDocumentManager(url: url, md5: md5, typographyOptions: options)
    }
}

// Local SSD read cache for PDFs stored on network/NAS shares (SMB/NFS/AFP).
// PDFKit issues hundreds of tiny random-access pread() calls during open,
// scrolling, and search; serving a verified local copy keyed by (id, size, mtime)
// makes opens and scrolling feel instant while leaving the canonical NAS file untouched.
enum NetworkPDFCache {
    static let maxBytes: Int64 = 512 * 1024 * 1024 // 512 MB

    static var cacheDirectory: URL {
        let base = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first
            ?? URL.temporaryDirectory
        return base.appendingPathComponent("MarginGraph/NetworkPDFCache", isDirectory: true)
    }

    static func localReadableURL(for remoteURL: URL, md5: String?) -> URL? {
        guard Database.isNetworkVolume(url: remoteURL) else { return nil }
        var info = stat()
        guard stat(remoteURL.path, &info) == 0,
              (info.st_mode & S_IFMT) == S_IFREG,
              info.st_size > 0,
              info.st_size <= maxBytes / 2 else { return nil }

        let keySource = (md5?.isEmpty == false ? md5! : SHA256.hash(data: Data(remoteURL.path.utf8)).map { String(format: "%02x", $0) }.joined())
        let safeKey = keySource.filter { $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "_" || $0 == "-") }
        guard !safeKey.isEmpty else { return nil }
        let fileName = "\(safeKey)_\(info.st_size)_\(info.st_mtimespec.tv_sec)_\(info.st_mtimespec.tv_nsec).pdf"
        let dir = cacheDirectory
        let target = dir.appendingPathComponent(fileName, isDirectory: false)
        let fm = FileManager.default

        if fm.fileExists(atPath: target.path) {
            try? fm.setAttributes([.modificationDate: Date()], ofItemAtPath: target.path)
            return target
        }

        do {
            try fm.createDirectory(at: dir, withIntermediateDirectories: true)
            let tmp = dir.appendingPathComponent(".\(UUID().uuidString).tmp", isDirectory: false)
            defer { try? fm.removeItem(at: tmp) }
            try fm.copyItem(at: remoteURL, to: tmp)
            if !fm.fileExists(atPath: target.path) {
                try fm.moveItem(at: tmp, to: target)
            }
            Task.detached(priority: .background) { pruneIfNeeded(in: dir) }
            return target
        } catch {
            return nil
        }
    }

    private static func pruneIfNeeded(in dir: URL) {
        let fm = FileManager.default
        guard let urls = try? fm.contentsOfDirectory(
            at: dir,
            includingPropertiesForKeys: [.fileSizeKey, .contentModificationDateKey],
            options: [.skipsHiddenFiles]
        ) else { return }
        var entries: [(url: URL, size: Int64, date: Date)] = []
        var total: Int64 = 0
        for url in urls {
            guard let vals = try? url.resourceValues(forKeys: [.fileSizeKey, .contentModificationDateKey]),
                  let size = vals.fileSize else { continue }
            let sz = Int64(size)
            total += sz
            entries.append((url, sz, vals.contentModificationDate ?? .distantPast))
        }
        guard total > maxBytes else { return }
        entries.sort { $0.date < $1.date }
        for entry in entries where total > maxBytes {
            try? fm.removeItem(at: entry.url)
            total -= entry.size
        }
    }
}

public final class PDFDocumentManager: @unchecked Sendable {
    public let url: URL
    public let document: PDFDocument
    public let md5: String
    public let title: String
    public let pageCount: Int
    private let outlineLock = NSLock()
    private var cachedOutline: [PDFOutlineItem]?
    public var outline: [PDFOutlineItem] {
        outlineLock.lock()
        if let cachedOutline {
            outlineLock.unlock()
            return cachedOutline
        }
        outlineLock.unlock()
        let computed = PDFOutlineItem.sections(in: document)
        outlineLock.lock()
        if cachedOutline == nil { cachedOutline = computed }
        let result = cachedOutline ?? computed
        outlineLock.unlock()
        return result
    }
    public let originalURL: URL?
    public let typographyOptions: TypographyOptions?

    public var isReflowable: Bool {
        if let originalURL, MediaDocumentHelper.isReflowable(url: originalURL) {
            return true
        }
        return MediaDocumentHelper.isReflowable(url: url)
    }

    public init(url: URL, md5: String? = nil, typographyOptions: TypographyOptions? = nil,
                knownPlainPDF: Bool = false) throws {
        let effectiveURL: URL
        let ebookMD5: String?
        let resolvedOriginalURL: URL?
        var cached: PDFDocument?
        let options = knownPlainPDF ? nil : (typographyOptions ?? md5.map { TypographyPreferences.shared.options(forDocumentMD5: $0) })
        if knownPlainPDF {
            effectiveURL = url
            ebookMD5 = nil
            resolvedOriginalURL = nil
            self.typographyOptions = nil
        } else if let md5, !md5.isEmpty, let options,
           let original = EBookConverter.cachedSource(for: url, md5: md5, options: options),
           let edition = PDFDocument(url: NetworkPDFCache.localReadableURL(for: url, md5: md5) ?? url), edition.pageCount > 0 {
            effectiveURL = url
            ebookMD5 = md5
            resolvedOriginalURL = original
            self.typographyOptions = options
            cached = edition
        } else if let source = MediaDocumentHelper.isEBook(url: url) ? url : MediaDocumentHelper.resolveSourceURL(for: url),
                  MediaDocumentHelper.isEBook(url: source) {
            let layout = options ?? TypographyPreferences.shared.options(forDocumentMD5: MediaDocumentHelper.computeFileMD5(url: source))
            let converted = try EBookConverter.ensureConvertedPDF(for: source, options: layout)
            effectiveURL = converted.pdfURL
            ebookMD5 = converted.md5
            resolvedOriginalURL = source
            self.typographyOptions = layout
        } else {
            effectiveURL = url
            ebookMD5 = nil
            resolvedOriginalURL = nil
            self.typographyOptions = nil
        }
        self.originalURL = resolvedOriginalURL

        let readableURL = cached == nil ? (NetworkPDFCache.localReadableURL(for: effectiveURL, md5: md5 ?? ebookMD5) ?? effectiveURL) : effectiveURL
        guard let document = cached ?? PDFDocument(url: readableURL) ?? (readableURL != effectiveURL ? PDFDocument(url: effectiveURL) : nil) else {
            throw CocoaError(.fileReadCorruptFile)
        }
        self.url = effectiveURL
        self.document = document
        self.pageCount = document.pageCount

        if let md5, !md5.isEmpty {
            self.md5 = md5
        } else if let ebookMD5, !ebookMD5.isEmpty {
            self.md5 = ebookMD5
        } else {
            let sidecar1 = url.appendingPathExtension("md5")
            let sidecar2 = url.deletingPathExtension().appendingPathExtension("md5")
            if FileManager.default.fileExists(atPath: sidecar1.path),
               let sidecarContent = try? String(contentsOf: sidecar1, encoding: .utf8).trimmingCharacters(in: .whitespacesAndNewlines),
               !sidecarContent.isEmpty {
                self.md5 = sidecarContent
            } else if FileManager.default.fileExists(atPath: sidecar2.path),
                      let sidecarContent = try? String(contentsOf: sidecar2, encoding: .utf8).trimmingCharacters(in: .whitespacesAndNewlines),
                      !sidecarContent.isEmpty {
                self.md5 = sidecarContent
            } else {
                let data = try Data(contentsOf: readableURL)
                self.md5 = Insecure.MD5.hash(data: data).map { String(format: "%02x", $0) }.joined()
            }
        }

        let attributeTitle = document.documentAttributes?[PDFDocumentAttribute.titleAttribute] as? String
        self.title = (attributeTitle?.isEmpty == false ? attributeTitle : nil)
            ?? url.deletingPathExtension().lastPathComponent
    }

    public func page(at index: Int) -> PDFPage? {
        guard index >= 0, index < document.pageCount else { return nil }
        return document.page(at: index)
    }

    public func text(onPage index: Int) -> String {
        page(at: index)?.string ?? ""
    }

    public func text(in bounds: CGRect, pageIndex: Int) -> String {
        guard let page = page(at: pageIndex) else { return "" }
        return page.selection(for: bounds)?.string ?? ""
    }

    public func thumbnail(pageIndex: Int, size: CGSize = CGSize(width: 220, height: 300)) -> NSImage? {
        page(at: pageIndex)?.thumbnail(of: size, for: .cropBox)
    }

    public func crop(pageIndex: Int, bounds: CGRect, scale: CGFloat = 2) -> Data? {
        guard let page = page(at: pageIndex), bounds.width > 0, bounds.height > 0 else { return nil }

        let width = max(1, Int(ceil(bounds.width * scale)))
        let height = max(1, Int(ceil(bounds.height * scale)))
        guard let colorSpace = CGColorSpace(name: CGColorSpace.sRGB),
              let context = CGContext(
                data: nil,
                width: width,
                height: height,
                bitsPerComponent: 8,
                bytesPerRow: 0,
                space: colorSpace,
                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
              ) else {
            return nil
        }

        context.setFillColor(NSColor.white.cgColor)
        context.fill(CGRect(x: 0, y: 0, width: width, height: height))
        context.scaleBy(x: scale, y: scale)
        context.translateBy(x: -bounds.minX, y: -bounds.minY)
        page.draw(with: .cropBox, to: context)

        guard let image = context.makeImage() else { return nil }
        return NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:])
    }

}
