import XCTest
import PDFKit
import CoreText
@testable import MarginGraphCore

final class PortableExportTests: XCTestCase {
    private var root: URL!
    private let fm = FileManager.default

    override func setUpWithError() throws {
        root = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try fm.createDirectory(at: root, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws { try fm.removeItem(at: root) }

    private func book() throws -> URL {
        let file = root.appendingPathComponent("source.pdf")
        var box = CGRect(x: 0, y: 0, width: 480, height: 330)
        let context = try XCTUnwrap(CGContext(file as CFURL, mediaBox: &box, nil))
        for _ in 0..<2 {
            context.beginPDFPage(nil)
            context.textPosition = CGPoint(x: 80, y: 205)
            let text = NSAttributedString(string: "Rain follows the river", attributes: [
                .font: NSFont.systemFont(ofSize: 16), .foregroundColor: NSColor.black
            ])
            CTLineDraw(CTLineCreateWithAttributedString(text), context)
            context.endPDFPage()
        }
        context.closePDF()
        let pdf = try XCTUnwrap(PDFDocument(url: file))
        for i in 0...1 {
            let page = try XCTUnwrap(pdf.page(at: i))
            page.setBounds(CGRect(x: 35, y: 48, width: 395, height: 225), for: .cropBox)
            page.rotation = i * 90
            let ink = PDFAnnotation(bounds: CGRect(x: 75, y: 130, width: 80, height: 44), forType: .ink, withProperties: nil)
            let path = NSBezierPath()
            path.move(to: CGPoint(x: 10, y: 10))
            path.line(to: CGPoint(x: 70, y: 32))
            ink.add(path)
            ink.color = .red
            ink.border = PDFBorder()
            ink.border?.lineWidth = 4
            page.addAnnotation(ink)
        }
        let saved = root.appendingPathComponent("ink.pdf")
        XCTAssertTrue(pdf.write(to: saved))
        return saved
    }

    func testFlattenedPDFKeepsInkHighlightsAndOptionalCalloutsOffSource() throws {
        let source = try book(), before = try Data(contentsOf: source)
        let marks = (0...1).map { HighlightRect(page: $0, x: 77, y: 201, width: 161, height: 19) }
        var card = NoteCard(topicId: UUID(), bookMD5: "book", title: "River", notesText: "Check precipitation 数据")
        card.highlightRects = marks
        card.colorIndex = 1
        var unrelated = card
        unrelated.bookMD5 = "other"
        unrelated.notesText = "Another book"
        for callouts in [false, true] {
            let result = root.appendingPathComponent("annotated-\(callouts).pdf")
            let done = expectation(description: "per-page progress")
            done.expectedFulfillmentCount = 2
            try AnnotatedPDF.write(source: source, to: result, book: "book", cards: [card, unrelated],
                                   callouts: callouts) { _, total in
                XCTAssertEqual(total, 2)
                done.fulfill()
            }
            wait(for: [done], timeout: 1)
            let pdf = try XCTUnwrap(PDFDocument(url: result))
            XCTAssertEqual(pdf.pageCount, 2)
            XCTAssertEqual(pdf.string?.contains("precipitation"), callouts)
            XCTAssertFalse(pdf.string?.contains("Another book") ?? true)
            for i in 0...1 {
                let page = try XCTUnwrap(pdf.page(at: i))
                XCTAssertTrue(page.annotations.isEmpty)
                XCTAssertTrue(page.string?.contains("Rain follows") == true)
                let bounds = page.bounds(for: .mediaBox)
                XCTAssertEqual(bounds.width, i == 0 ? (callouts ? 613 : 395) : 225)
                let image = try XCTUnwrap(CGContext(data: nil, width: Int(bounds.width), height: Int(bounds.height),
                    bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(),
                    bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
                page.draw(with: .mediaBox, to: image)
                let data = try XCTUnwrap(image.data?.assumingMemoryBound(to: UInt8.self))
                var red = 0, green = 0
                for y in 0..<image.height {
                    for x in 0..<image.width {
                        let pixel = data + y * image.bytesPerRow + 4 * x
                        if pixel[0] > 180 && pixel[1] < 90 && pixel[2] < 90 { red += 1 }
                        if Int(pixel[1]) > Int(pixel[0]) + 15 && pixel[1] > 150 { green += 1 }
                    }
                }
                XCTAssertGreaterThan(red, 40)
                XCTAssertGreaterThan(green, 600)
            }
        }
        XCTAssertThrowsError(try AnnotatedPDF.write(source: source, to: source, book: "book", cards: [], callouts: false))
        XCTAssertEqual(try Data(contentsOf: source), before)
    }
}

extension PortableExportTests {
    func testVaultAndSiteResolveNamesScopeEscapingAndAssets() async throws {
        let db = try Database(inMemory: true)
        let media = try MediaStorage(directoryURL: root.appendingPathComponent("Media"))
        let png = Data(base64Encoded: "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mP8/x8AAusB9Y9ZpLEAAAAASUVORK5CYII=")!
        try png.write(to: media.directoryURL.appendingPathComponent("red fox.png"))
        let project = ZettelProject(name: "A & B")
        try db.saveZettelProject(project)
        let tags = ["Math", "#中文", "quote\" :\n- [x]"]
        let target = ZettelNote(kind: .permanent, title: "River", tags: tags)
        let other = ZettelNote(kind: .fleeting, title: "RIVER", body: "Private capture")
        let literature = ZettelNote(kind: .literature, title: "../:Reading?", body: """
        <script>fish</script> \(ZettelLinkSyntax.orgLink(id: target.id, label: "🌲 & 🌊"))
        [Another](margin-graph://zettel/\(other.id)) [[file:media/red fox.png][<bird>]]
        ![bird](media/red%20fox.png) $x^2$ [cite:@key]
        ```swift
        let x = "<test>" // [[id:\(other.id)]]
        ```
        """, tags: tags, citationKey: "key", pageOrLocation: "p. 7", excerpt: "A < B")
        let member = ZettelNote(kind: .project, title: "<Stream>",
                                body: "[[id:\(target.id)]]", projectId: project.id)
        for n in [target, other, literature, member] { try db.saveZettelNote(n, validate: false) }
        let all = try await NotesArchive.read(db, scope: .all)
        let vault = root.appendingPathComponent("vault")
        try await all.write(to: vault, format: .markdown, media: media)
        let files = try fm.contentsOfDirectory(at: vault, includingPropertiesForKeys: nil).filter { $0.pathExtension == "md" }
        XCTAssertEqual(files.count, 4)
        let content = try files.map { try String(contentsOf: $0, encoding: .utf8) }
        let text = try XCTUnwrap(content.first { $0.contains("kind: literature") })
        let index = try XCTUnwrap(content.firstIndex { $0.contains("kind: permanent") })
        XCTAssertTrue(text.hasPrefix("---\nid: \"\(literature.id)\""))
        for field in ["citation: \"key\"", "created:", "updated:", "quote\\\" :\\n- [x]", "> A < B",
                      "[[\(files[index].deletingPathExtension().lastPathComponent)|🌲 & 🌊]]",
                      "![bird](media/attachment-1.png)", "// [[id:\(other.id)]]"] {
            XCTAssertTrue(text.contains(field), "\(field) missing in \(text)")
        }
        let outline = try await NotesArchive.read(db, scope: .project(project.id))
        XCTAssertEqual(Set(outline.notes.map(\.id)), [target.id, member.id])
        let selected = try await NotesArchive.read(db, scope: .tag("#math"))
        XCTAssertEqual(selected.notes.count, 2)
        let site = root.appendingPathComponent("site")
        let entry = BibTeXEntry(key: "key", type: "book", fields: ["title": "Sea & <Sky>"], source: "RAW")
        try await selected.write(to: site, format: .site, media: media, entries: [entry])
        func page(_ file: String) throws -> String {
            try String(contentsOf: site.appendingPathComponent(file + ".html"), encoding: .utf8)
        }
        let html = try page(literature.id.uuidString)
        for field in ["&lt;script&gt;", "href=\"\(target.id).html\"", "🌲 &amp; 🌊", "data:image/png;base64,",
                      "Sea &amp; &lt;Sky&gt;", "href=\"#ref-1\"", "id=\"ref-1\"", "language-swift", "&lt;bird&gt;",
                      "media/attachment-1.png", "A &lt; B"] { XCTAssertTrue(html.contains(field), field) }
        for field in ["<script>", "\(other.id).html", "RAW", "https://"] { XCTAssertFalse(html.contains(field)) }
        XCTAssertTrue(try page(target.id.uuidString).contains("Backlinks"))
        XCTAssertTrue(try page(target.id.uuidString).contains("\(literature.id).html"))
        XCTAssertFalse(try page("index").contains("RIVER"))
        for folder in [vault, site] {
            XCTAssertEqual(try fm.contentsOfDirectory(atPath: folder.appendingPathComponent("media").path), ["attachment-1.png"])
            XCTAssertEqual(try Data(contentsOf: folder.appendingPathComponent("media/attachment-1.png")), png)
        }
    }

    func testEmptyCollectionExplainsWhyExportIsUnavailable() async throws {
        let media = try MediaStorage(directoryURL: root.appendingPathComponent("Media"))
        do {
            try await NotesArchive(title: "", notes: []).write(to: root.appendingPathComponent("empty"),
                                                               format: .markdown, media: media)
            XCTFail("Empty vault was published")
        } catch {
            XCTAssertEqual(error.localizedDescription, "No saved notes in this collection.")
        }
    }

    func testUnsafeMediaNeverPublishesPartialSite() async throws {
        let media = try MediaStorage(directoryURL: root.appendingPathComponent("Media"))
        let privateFile = root.appendingPathComponent("secret")
        try Data("sensitive".utf8).write(to: privateFile)
        try fm.createSymbolicLink(at: media.directoryURL.appendingPathComponent("link"), withDestinationURL: privateFile)
        let folder = root.appendingPathComponent("vault")
        for name in ["link", "../secret", "%2e%2e%2fsecret", "missing"] {
            let note = ZettelNote(kind: .fleeting, body: "[[file:media/\(name)]]")
            do {
                try await NotesArchive(title: "", notes: [note]).write(to: folder, format: .site, media: media)
                XCTFail("Published \(name)")
            } catch { XCTAssertFalse(fm.fileExists(atPath: folder.path)) }
        }
    }
}

extension PortableExportTests {
    func testRepeatedSaveKeepsPriorCopyAndRemovesDraftOnDismiss() throws {
        var copy: ExportCopy? = try ExportCopy(name: "Book annotated.pdf")
        let file = try XCTUnwrap(copy?.file)
        try Data("A".utf8).write(to: file)
        let first = try XCTUnwrap(copy?.save(in: root))
        try Data("B".utf8).write(to: file)
        let second = try XCTUnwrap(copy?.save(in: root))
        XCTAssertEqual(second.lastPathComponent, "Book annotated 2.pdf")
        XCTAssertEqual(try Data(contentsOf: first), Data("A".utf8))
        XCTAssertEqual(try Data(contentsOf: second), Data("B".utf8))
        copy = nil
        XCTAssertFalse(fm.fileExists(atPath: file.path))
        XCTAssertEqual(try fm.contentsOfDirectory(atPath: root.path).count, 2)
    }

    func testSiteFollowsOutlineOrderAndOmitsPrivateContent() async throws {
        let db = try Database(inMemory: true)
        let media = try MediaStorage(directoryURL: root.appendingPathComponent("Media"))
        var project = ZettelProject(name: "<River> & Rain")
        let first = ZettelNote(kind: .literature, title: "Flow", body: "$$a=b$$")
        let second = ZettelNote(kind: .project, title: "Ideas", body: "[[id:\(first.id)]]", projectId: project.id)
        let hidden = ZettelNote(kind: .project, title: "Private", projectId: project.id)
        project.outline = .init(order: [second.id, first.id], omitted: [hidden.id])
        try db.saveZettelProject(project)
        for n in [first, second, hidden] { try db.saveZettelNote(n, validate: false) }
        let site = try await NotesArchive.read(db, scope: .project(project.id))
        let destination = root.appendingPathComponent("collection")
        try await site.write(to: destination, format: .site, media: media)
        let index = try String(contentsOf: destination.appendingPathComponent("index.html"), encoding: .utf8)
        XCTAssertTrue(index.contains("&lt;River&gt; &amp; Rain"))
        XCTAssertFalse(index.contains("Private"))
        XCTAssertLessThan(try XCTUnwrap(index.range(of: "Ideas")).lowerBound,
                          try XCTUnwrap(index.range(of: "Flow")).lowerBound)
        let formula = try String(contentsOf: destination.appendingPathComponent("\(first.id).html"), encoding: .utf8)
        XCTAssertTrue(formula.contains("data:image/png;base64,"))
        XCTAssertTrue(formula.contains("alt=\"$$a=b$$\""))
    }
}
