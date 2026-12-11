import Foundation
import ImageIO
import UniformTypeIdentifiers
#if os(iOS)
import UIKit
#else
import AppKit
#endif

extension TextPublication {
    static func richText(_ input: URL, title: String, in directory: URL) throws -> Self {
        let type: NSAttributedString.DocumentType = input.pathExtension.lowercased() == "rtfd" ? .rtfd : .rtf
        let text = try NSAttributedString(url: input, options: [.documentType: type], documentAttributes: nil)
        let printable = NSMutableAttributedString(attributedString: text)
        let range = NSRange(location: 0, length: text.length)
        var replacements: [(token: String, image: String)] = []
        // Cocoa's HTML writer can emit attachment filenames relative to the original document.
        // Materialize readable pictures inside the same private directory as the chapter.
        text.enumerateAttribute(.attachment, in: range, options: .reverse) { value, span, _ in
            guard let attachment = value as? NSTextAttachment else { return }
            let wrapper = attachment.fileWrapper
            let bytes = wrapper?.isRegularFile == true ? wrapper?.regularFileContents : attachment.contents
            guard let data = bytes,
                  let source = CGImageSourceCreateWithData(data as CFData, nil),
                  let image = CGImageSourceCreateImageAtIndex(source, 0, nil) else { return }
            let filename = "illustration-" + String(replacements.count) + ".png"
            let url = directory.appendingPathComponent(filename)
            guard let dest = CGImageDestinationCreateWithURL(url as CFURL, UTType.png.identifier as CFString, 1, nil) else { return }
            CGImageDestinationAddImage(dest, image, nil)
            guard CGImageDestinationFinalize(dest) else { return }
            let token = "MGImage" + UUID().uuidString
            printable.replaceCharacters(in: span, with: NSAttributedString(string: token))
            replacements.append((token, filename))
        }
        let html = try printable.data(from: NSRange(location: 0, length: printable.length), documentAttributes: [
            .documentType: NSAttributedString.DocumentType.html,
            .characterEncoding: String.Encoding.utf8.rawValue
        ])
        var page = String(decoding: html, as: UTF8.self)
        for item in replacements {
            page = page.replacingOccurrences(of: item.token, with: "<img src=\"" + item.image + "\">")
        }
        // Exported span styles otherwise override the reader's size and family on individual runs.
        if let head = page.range(of: "</head>", options: .caseInsensitive) {
            let printStyle = """
                <meta name="viewport" content="width=device-width,initial-scale=1">
                <style>body {-webkit-text-size-adjust:100%} p span {font-size:inherit !important;font-family:inherit !important}</style>
                """
            page.insert(contentsOf: printStyle, at: head.lowerBound)
        }
        let url = directory.appendingPathComponent("index.html")
        try page.write(to: url, atomically: true, encoding: .utf8)
        return TextPublication(title: title, contents: [(title, url)])
    }
}
