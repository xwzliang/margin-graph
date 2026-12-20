import CoreText
import PDFKit

enum AnnotatedPDF {
    private struct PageMarks {
        var fills: [(HighlightRect, Int)] = []
        var emphasis: [HighlightRect] = []
        var comments: [String] = []
    }

    // Always open a private copy. Reader-owned pages have transient selection
    // handles and may be in the middle of a native annotation edit.
    static func write(source: URL, to output: URL, book: String, cards: [NoteCard],
                      callouts: Bool, hideNumbers: Bool = false,
                      progress: @Sendable (Int, Int) -> Void = { _, _ in }) throws {
        let fm = FileManager.default
        guard source.resolvingSymlinksInPath() != output.resolvingSymlinksInPath(),
              !fm.fileExists(atPath: output.path) else { throw CocoaError(.fileWriteFileExists) }
        let temporary = output.deletingLastPathComponent()
        let draft = temporary.appendingPathComponent(UUID().uuidString + ".pdf")
        let cleaned = temporary.appendingPathComponent(UUID().uuidString + ".pdf")
        defer { try? fm.removeItem(at: draft); try? fm.removeItem(at: cleaned) }
        if hideNumbers { try PDFPageNumberExport.write(source: source, destination: cleaned, hidingPageNumbers: true) }
        guard let pdf = PDFDocument(url: hideNumbers ? cleaned : source), !pdf.isLocked, pdf.allowsPrinting,
              pdf.pageCount > 0 else { throw PortableExportError("This PDF could not be opened for printing.") }
        let pages = try marks(for: cards, book: book, pdf: pdf, callouts: callouts)
        guard let context = CGContext(draft as CFURL, mediaBox: nil, nil) else { throw CocoaError(.fileWriteUnknown) }
        try render(pdf, pages: pages, in: context, progress: progress)
        try Task.checkCancellation()
        guard let saved = PDFDocument(url: draft), saved.pageCount == pdf.pageCount else {
            throw PortableExportError("The PDF copy could not be verified.")
        }
        try fm.moveItem(at: draft, to: output)
    }

    private static func marks(for cards: [NoteCard], book: String, pdf: PDFDocument, callouts: Bool) throws -> [Int: PageMarks] {
        var pages = [Int: PageMarks]()
        var quotes = [Int: [NoteCard]]()
        func valid(_ r: HighlightRect) -> Bool {
            (0..<pdf.pageCount).contains(r.page) && r.width > 0 && r.height > 0 &&
                (r.x + r.width).isFinite && (r.y + r.height).isFinite
        }
        for card in cards where Database.bookHashesMatch(card.bookMD5 ?? "", book) && !MindMapLayers.isAnchor(card) {
            try Task.checkCancellation()
            var lines = card.effectiveSegments.flatMap(\.rects).filter(valid)
            if lines.isEmpty { lines = card.highlightRects.filter(valid) }
            if lines.isEmpty, card.startPos != nil, card.endPos != nil {
                lines = PDFHighlightResolver.lineRectsFromEndpoints(for: card, in: pdf).filter(valid)
            }
            if lines.isEmpty, let index = card.startPage, (0..<pdf.pageCount).contains(index),
               !card.highlightText.isEmpty, card.endPage == nil || card.endPage == index {
                quotes[index, default: []].append(card)
            }
            for line in Set(lines) { pages[line.page, default: PageMarks()].fills.append((line, card.colorIndex)) }
            for line in Set(card.emphasisRects) where valid(line) {
                pages[line.page, default: PageMarks()].emphasis.append(line)
            }
            if callouts, let index = lines.map(\.page).min() ?? card.startPage, (0..<pdf.pageCount).contains(index) {
                let comment = card.notesText.trimmingCharacters(in: .whitespacesAndNewlines)
                let title = card.title.trimmingCharacters(in: .whitespacesAndNewlines)
                let body = [title == card.highlightText ? "" : title, comment].filter { !$0.isEmpty }.joined(separator: "\n")
                if !body.isEmpty { pages[index, default: PageMarks()].comments.append(body) }
            }
        }
        for (index, group) in quotes {
            let found = try PDFHighlightResolver.uniquePassages(Set(group.map(\.highlightText)), in: pdf, onPage: index)
            for card in group {
                for line in found[card.highlightText] ?? [] {
                    pages[index, default: PageMarks()].fills.append((line, card.colorIndex))
                }
            }
        }
        return pages
    }

    private static func render(_ pdf: PDFDocument, pages: [Int: PageMarks], in context: CGContext,
                               progress: @Sendable (Int, Int) -> Void) throws {
        defer { context.closePDF() }
        for index in 0..<pdf.pageCount {
            try Task.checkCancellation()
            try autoreleasepool {
                guard let page = pdf.page(at: index), let ref = page.pageRef else {
                    throw PortableExportError("Could not read page \(index + 1).")
                }
                let content = pages[index] ?? PageMarks()
                let crop = ref.getBoxRect(.cropBox)
                let rotated = ref.rotationAngle % 180 != 0
                let size = rotated ? CGSize(width: crop.height, height: crop.width) : crop.size
                guard size.width > 0, size.height > 0, size.width.isFinite, size.height.isFinite
                else { throw PortableExportError("Invalid page size.") }
                var paper = CGRect(origin: .zero, size: size)
                let notes = content.comments.isEmpty ? nil : sidebar(content.comments, page: index + 1)
                if let notes {
                    let extent = CTFramesetterSuggestFrameSizeWithConstraints(notes, CFRange(), nil,
                        CGSize(width: 186, height: CGFloat.greatestFiniteMagnitude), nil)
                    paper.size.width += 218
                    paper.size.height = max(size.height, ceil(extent.height) + 44)
                }
                context.beginPDFPage([kCGPDFContextMediaBox: Data(bytes: &paper, count: MemoryLayout<CGRect>.size)] as CFDictionary)
                context.setFillColor(CGColor(gray: 1, alpha: 1))
                context.fill(paper)
                context.saveGState()
                context.translateBy(x: 0, y: paper.height - size.height)
                let bounds = CGRect(origin: .zero, size: size)
                context.clip(to: bounds)
                // PDFKit paints the source page and saved ink. Use the same
                // crop and rotation transform for the app's page-space marks.
                page.draw(with: .cropBox, to: context)
                context.concatenate(ref.getDrawingTransform(.cropBox, rect: bounds, rotate: 0, preserveAspectRatio: true))
                context.setBlendMode(.multiply)
                let colors = MarginNoteTheme.paletteRGBValues
                for (line, color) in content.fills {
                    let rgb = colors[colors.indices.contains(color) ? color : 0]
                    context.setFillColor(CGColor(red: rgb.r, green: rgb.g, blue: rgb.b, alpha: 0.78))
                    if let path = line.lassoPath { context.addPath(path); context.fillPath() }
                    else { context.fill(CGRect(x: line.x, y: line.y, width: line.width, height: line.height)) }
                }
                context.setFillColor(CGColor(red: 0.72, green: 0.25, blue: 0.11, alpha: 1))
                for line in content.emphasis {
                    context.fill(CGRect(x: line.x, y: line.y, width: line.width, height: 1.3))
                }
                context.restoreGState()
                if let notes {
                    let box = CGRect(x: size.width, y: 0, width: 218, height: paper.height)
                    context.setFillColor(CGColor(red: 0.98, green: 0.965, blue: 0.92, alpha: 1))
                    context.fill(box)
                    let path = CGPath(rect: box.insetBy(dx: 16, dy: 16), transform: nil)
                    context.textMatrix = .identity
                    CTFrameDraw(CTFramesetterCreateFrame(notes, CFRange(), path, nil), context)
                }
                context.endPDFPage()
                progress(index + 1, pdf.pageCount)
            }
        }
    }

    private static func sidebar(_ comments: [String], page: Int) -> CTFramesetter {
        let text = "NOTES   /   \(page)\n\n" + comments.enumerated().map {
            "\($0.offset + 1).  \($0.element)"
        }.joined(separator: "\n\n")
        let prose = NSAttributedString(string: text, attributes: [
            NSAttributedString.Key(kCTFontAttributeName as String): CTFontCreateWithName("Helvetica" as CFString, 11, nil),
            NSAttributedString.Key(kCTForegroundColorAttributeName as String): CGColor(gray: 0.16, alpha: 1)
        ])
        return CTFramesetterCreateWithAttributedString(prose)
    }
}
