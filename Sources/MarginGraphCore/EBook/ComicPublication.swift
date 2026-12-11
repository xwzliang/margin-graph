import Foundation
import ImageIO
import PDFKit

enum ComicPublication {
    private static let extensions: Set<String> = ["jpg", "jpeg", "png", "webp", "gif", "tiff", "tif", "bmp"]

    /// Write each image straight to the PDF so large issues need only one decoded page at a time.
    static func render(directory: URL, fallbackTitle: String, to output: URL) throws -> String {
        let fm = FileManager.default
        let keys: [URLResourceKey] = [.isRegularFileKey, .isSymbolicLinkKey]
        guard let entries = fm.enumerator(at: directory, includingPropertiesForKeys: keys, options: [.skipsHiddenFiles]) else {
            throw EPUBPublication.Invalid("Cannot read this comic archive.")
        }
        var images: [URL] = []
        var metadata: [URL] = []
        for case let url as URL in entries {
            if url.lastPathComponent == "__MACOSX" { entries.skipDescendants(); continue }
            let values = try url.resourceValues(forKeys: Set(keys))
            guard values.isRegularFile == true, values.isSymbolicLink != true else { continue }
            if url.lastPathComponent.lowercased() == "comicinfo.xml" { metadata.append(url) }
            if extensions.contains(url.pathExtension.lowercased()) { images.append(url) }
        }
        images.sort { $0.path.localizedStandardCompare($1.path) == .orderedAscending }
        // Prefer the top-level description when the archive also contains chapter metadata.
        let description = metadata.min {
            ($0.pathComponents.count, $0.path) < ($1.pathComponents.count, $1.path)
        }.flatMap(ComicMetadata.read)
        let title = description?.fields["title"] ?? fallbackTitle
        let info = [kCGPDFContextTitle as String: title, kCGPDFContextAuthor as String: description?.fields["writer"] ?? ""]
        let staged = output.deletingLastPathComponent().appendingPathComponent(UUID().uuidString + ".pdf")
        defer { try? fm.removeItem(at: staged) }
        guard let pdf = CGContext(staged as CFURL, mediaBox: nil, info as CFDictionary) else {
            throw EPUBPublication.Invalid("Could not create the comic PDF.")
        }
        var pages = 0
        for url in images {
            try Task.checkCancellation()
            if autoreleasepool(invoking: { append(url, to: pdf) }) { pages += 1 }
        }
        pdf.closePDF()
        guard pages > 0 else { throw EPUBPublication.Invalid("No readable comic page images were found.") }
        guard PDFDocument(url: staged)?.pageCount == pages else { throw EPUBPublication.Invalid("Could not save every comic page.") }
        if fm.fileExists(atPath: output.path) { _ = try fm.replaceItemAt(output, withItemAt: staged) }
        else { try fm.moveItem(at: staged, to: output) }
        return title
    }

    private static func append(_ url: URL, to pdf: CGContext) -> Bool {
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil),
              let props = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
              let width = props[kCGImagePropertyPixelWidth] as? Int, let height = props[kCGImagePropertyPixelHeight] as? Int,
              width > 0, height > 0 else { return false }
        let orientation = props[kCGImagePropertyOrientation] as? Int ?? 1
        let image: CGImage?
        if orientation == 1 {
            image = CGImageSourceCreateImageAtIndex(source, 0, nil)
        } else {
            let options: [CFString: Any] = [kCGImageSourceCreateThumbnailFromImageAlways: true,
                                           kCGImageSourceCreateThumbnailWithTransform: true,
                                           kCGImageSourceThumbnailMaxPixelSize: max(width, height)]
            image = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary)
        }
        guard let image else { return false }
        func points(_ pixels: Int, _ key: CFString) -> CGFloat {
            let dpi = props[key] as? CGFloat ?? 72
            return CGFloat(pixels) * 72 / (dpi.isFinite && dpi > 0 ? dpi : 72)
        }
        let w = points(width, kCGImagePropertyDPIWidth), h = points(height, kCGImagePropertyDPIHeight)
        var box = CGRect(x: 0, y: 0, width: orientation >= 5 ? h : w, height: orientation >= 5 ? w : h)
        let bounds = Data(bytes: &box, count: MemoryLayout<CGRect>.size)
        pdf.beginPDFPage([kCGPDFContextMediaBox as String: bounds] as CFDictionary)
        pdf.draw(image, in: box)
        pdf.endPDFPage()
        return true
    }
}

private final class ComicMetadata: NSObject, XMLParserDelegate {
    var fields: [String: String] = [:]
    private var path: [String] = []
    private var value = ""

    static func read(_ url: URL) -> ComicMetadata? {
        guard let parser = XMLParser(contentsOf: url) else { return nil }
        let metadata = ComicMetadata()
        parser.delegate = metadata
        parser.externalEntityResolvingPolicy = .never
        return parser.parse() ? metadata : nil
    }

    func parser(_ parser: XMLParser, didStartElement name: String, namespaceURI: String?,
                qualifiedName: String?, attributes: [String: String]) {
        path.append(name.lowercased())
        if path.count == 2 { value = "" }
    }

    func parser(_ parser: XMLParser, foundCharacters string: String) {
        if path.count == 2, path[0] == "comicinfo", ["title", "writer"].contains(path[1]) { value += string }
    }

    func parser(_ parser: XMLParser, foundCDATA data: Data) {
        self.parser(parser, foundCharacters: String(decoding: data, as: UTF8.self))
    }

    func parser(_ parser: XMLParser, didEndElement name: String, namespaceURI: String?, qualifiedName: String?) {
        let text = value.trimmingCharacters(in: .whitespacesAndNewlines)
        if path.count == 2, !text.isEmpty { fields[path[1]] = text }
        path.removeLast()
    }
}
