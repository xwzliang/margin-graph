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

public final class PDFDocumentManager: @unchecked Sendable {
    public let url: URL
    public let document: PDFDocument
    public let md5: String
    public let title: String
    public let pageCount: Int
    public let outline: [PDFOutlineItem]
    public let originalURL: URL?
    public let typographyOptions: TypographyOptions?

    public var isReflowable: Bool {
        if let originalURL, MediaDocumentHelper.isReflowable(url: originalURL) {
            return true
        }
        return MediaDocumentHelper.isReflowable(url: url)
    }

    public init(url: URL, md5: String? = nil, typographyOptions: TypographyOptions? = nil) throws {
        let effectiveURL: URL
        let ebookMD5: String?
        let resolvedOriginalURL: URL?
        var cached: PDFDocument?
        let options = typographyOptions ?? md5.map { TypographyPreferences.shared.options(forDocumentMD5: $0) }
        if let md5, !md5.isEmpty, let options,
           let original = EBookConverter.cachedSource(for: url, md5: md5, options: options),
           let edition = PDFDocument(url: url), edition.pageCount > 0 {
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

        guard let document = cached ?? PDFDocument(url: effectiveURL) else {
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
                let data = try Data(contentsOf: url)
                self.md5 = Insecure.MD5.hash(data: data).map { String(format: "%02x", $0) }.joined()
            }
        }

        let attributeTitle = document.documentAttributes?[PDFDocumentAttribute.titleAttribute] as? String
        self.title = (attributeTitle?.isEmpty == false ? attributeTitle : nil)
            ?? url.deletingPathExtension().lastPathComponent

        self.outline = PDFOutlineItem.sections(in: document)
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
