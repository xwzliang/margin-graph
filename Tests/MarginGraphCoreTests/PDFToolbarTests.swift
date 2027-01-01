import XCTest
import AppKit
import PDFKit
import SwiftUI
@testable import MarginGraphCore

@MainActor
final class PDFToolbarTests: XCTestCase {
    private func makePDF() throws -> (PDFDocument, PDFPage, [HighlightRect]) {
        let data = NSMutableData()
        var box = CGRect(x: 0, y: 0, width: 612, height: 792)
        let consumer = try XCTUnwrap(CGDataConsumer(data: data as CFMutableData))
        let ctx = try XCTUnwrap(CGContext(consumer: consumer, mediaBox: &box, nil))
        ctx.beginPDFPage(nil)
        let nsGC = NSGraphicsContext(cgContext: ctx, flipped: false)
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = nsGC
        let attrs: [NSAttributedString.Key: Any] = [
            .font: NSFont(name: "Times New Roman", size: 16) ?? NSFont.systemFont(ofSize: 16)
        ]
        let text = "This game illustrates an important general conceptual point. In single-person decisions, greater freedom of action can never hurt. But in games, it can hurt because its existence can influence other players' actions. Conversely, tying your own hands can help. We will explore this advantage of commitment in later chapters."
        NSAttributedString(string: text, attributes: attrs)
            .draw(in: CGRect(x: 50, y: 450, width: 500, height: 270))
        NSGraphicsContext.restoreGraphicsState()
        ctx.endPDFPage()
        ctx.closePDF()

        let doc = try XCTUnwrap(PDFDocument(data: data as Data))
        let page = try XCTUnwrap(doc.page(at: 0))
        let sel = try XCTUnwrap(page.selection(for: page.bounds(for: .cropBox)))
        let rects = PDFHighlightResolver.lineRects(from: sel, document: doc)
        return (doc, page, rects)
    }

    func testPDFPopoverToolbarAllButtonsRespondInSplitView() throws {
        let (doc, _, rects) = try makePDF()
        NSApplication.shared.setActivationPolicy(.prohibited)

        // Simulate Split View where pdfView starts at x = 650 in its superview.
        // Previously, hitTest used `toolbar.convert(point, from: self)` on a
        // superview-coordinate point, which shifted every click by +650pt so
        // only the leftmost Edit Note button hit ToolbarHostingView.
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 1400, height: 600),
            styleMask: [.titled],
            backing: .buffered,
            defer: false
        )
        let root = NSView(frame: NSRect(x: 0, y: 0, width: 1400, height: 600))
        window.contentView = root

        let pdfView = InteractivePDFView(frame: NSRect(x: 650, y: 0, width: 750, height: 600))
        root.addSubview(pdfView)
        pdfView.document = doc
        pdfView.autoScales = false
        pdfView.scaleFactor = 1.0
        pdfView.activeToolbarOwner = .pdf

        let card = NoteCard(
            id: UUID(),
            topicId: UUID(),
            title: "Test",
            highlightText: rects.isEmpty ? "Test" : (doc.page(at: 0)?.string ?? "Test"),
            notesText: "",
            colorIndex: 1,
            highlightRects: rects
        )
        pdfView.cards = [card]
        pdfView.selectedCardID = card.id

        var fired = Set<String>()
        pdfView.editCardHandler = { _ in fired.insert("edit") }
        pdfView.showInSplitViewHandler = { _ in fired.insert("splitView") }
        pdfView.deleteCardHandler = { _ in fired.insert("delete") }
        pdfView.changeCardColorHandler = { _, c in fired.insert("color:\(c)") }
        pdfView.emphasizeHandler = { _, _, _ in fired.insert("emphasize") }
        pdfView.asTitleHandler = { _, _ in fired.insert("asTitle") }
        pdfView.addToCommentsHandler = { _, _ in fired.insert("addNote") }
        pdfView.lookUpHandler = { _, _ in fired.insert("lookUp") }
        pdfView.commentHandler = { _, _, _ in fired.insert("comment") }
        pdfView.tagHandler = { _, _, _ in fired.insert("tag") }

        window.orderBack(nil)
        pdfView.layoutSubtreeIfNeeded()
        pdfView.updateToolbarPosition()
        RunLoop.current.run(until: Date().addingTimeInterval(0.05))
        window.layoutIfNeeded()

        guard let toolbar = pdfView.subviews.first(where: { String(describing: type(of: $0)).contains("ToolbarHostingView") }) else {
            XCTFail("Expected ToolbarHostingView subview")
            return
        }
        let toolbarInWin = pdfView.convert(toolbar.frame, to: root)
        let yWin = toolbarInWin.minY + (toolbarInWin.height - PDFPassageStyle.arrowHeight) / 2.0

        for dx in stride(from: 18.0, to: toolbarInWin.width - 10.0, by: 16.0) {
            pdfView.selectedCardID = card.id
            pdfView.activeToolbarOwner = .pdf
            pdfView.updateToolbarPosition()
            RunLoop.current.run(until: Date().addingTimeInterval(0.005))

            let pt = NSPoint(x: toolbarInWin.minX + dx, y: yWin)
            let hit = root.hitTest(pt)
            XCTAssertTrue(
                hit === toolbar || hit?.isDescendant(of: toolbar) == true,
                "Expected hit inside ToolbarHostingView at dx=\(dx), got \(String(describing: hit))"
            )

            let down = NSEvent.mouseEvent(
                with: .leftMouseDown, location: pt, modifierFlags: [],
                timestamp: ProcessInfo.processInfo.systemUptime,
                windowNumber: window.windowNumber, context: nil,
                eventNumber: 1, clickCount: 1, pressure: 1
            )!
            let up = NSEvent.mouseEvent(
                with: .leftMouseUp, location: pt, modifierFlags: [],
                timestamp: ProcessInfo.processInfo.systemUptime + 0.01,
                windowNumber: window.windowNumber, context: nil,
                eventNumber: 2, clickCount: 1, pressure: 0
            )!
            window.sendEvent(down)
            RunLoop.current.run(until: Date().addingTimeInterval(0.005))
            window.sendEvent(up)
            RunLoop.current.run(until: Date().addingTimeInterval(0.005))
        }

        XCTAssertFalse(fired.contains("addNote"), "Add to comments must be hidden on a saved highlight toolbar")
        for expected in ["edit", "splitView", "delete", "emphasize", "asTitle", "color:0", "color:1", "color:2", "color:3", "color:4", "lookUp", "comment", "tag"] {
            XCTAssertTrue(fired.contains(expected), "Expected toolbar button '\(expected)' to respond in Split View; fired=\(fired.sorted())")
        }
    }

    func testRecentTagStoreOrderingAndExclusion() {
        let suite = "RecentTagStoreTest.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }

        RecentTagStore.record(["#alpha", "beta", "gamma"], defaults: defaults)
        RecentTagStore.record("beta", defaults: defaults)

        let older = NoteCard(topicId: UUID(), title: "Old", highlightText: "", tags: ["oldTag", "gamma"], updatedAt: Date(timeIntervalSince1970: 10))
        let newer = NoteCard(topicId: UUID(), title: "New", highlightText: "", tags: ["newTag", "shared"], updatedAt: Date(timeIntervalSince1970: 100))

        let suggestions = RecentTagStore.suggestions(
            excluding: ["alpha"],
            cards: [older, newer],
            limit: 10,
            defaults: defaults
        )
        XCTAssertEqual(suggestions, ["beta", "gamma", "newTag", "shared", "oldTag"])
    }

    func testSelectionCursorOverlayClipsHandlesToPDFViewport() {
        let pdfView = InteractivePDFView(frame: NSRect(x: 0, y: 0, width: 600, height: 400))
        let overlay = SelectionCursorOverlayView(pdfView: pdfView)
        XCTAssertTrue(overlay.clipsToBounds)
        XCTAssertEqual(overlay.layer?.masksToBounds, true)
    }

    func testFloatingToolbarHidesWhenSelectionScrollsOutOfView() throws {
        let data = NSMutableData()
        var box = CGRect(x: 0, y: 0, width: 612, height: 792)
        let consumer = try XCTUnwrap(CGDataConsumer(data: data as CFMutableData))
        let ctx = try XCTUnwrap(CGContext(consumer: consumer, mediaBox: &box, nil))
        for idx in 0..<5 {
            ctx.beginPDFPage(nil)
            let nsGC = NSGraphicsContext(cgContext: ctx, flipped: false)
            NSGraphicsContext.saveGraphicsState()
            NSGraphicsContext.current = nsGC
            NSAttributedString(string: "Page \(idx + 1) highlighted sample text for scrolling test.")
                .draw(in: CGRect(x: 50, y: 650, width: 400, height: 80))
            NSGraphicsContext.restoreGraphicsState()
            ctx.endPDFPage()
        }
        ctx.closePDF()

        let doc = try XCTUnwrap(PDFDocument(data: data as Data))
        let page0 = try XCTUnwrap(doc.page(at: 0))
        let sel = try XCTUnwrap(page0.selection(for: page0.bounds(for: .cropBox)))
        let rects = PDFHighlightResolver.lineRects(from: sel, document: doc)
        XCTAssertFalse(rects.isEmpty)

        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 800, height: 500),
            styleMask: [.titled],
            backing: .buffered,
            defer: false
        )
        let pdfView = InteractivePDFView(frame: NSRect(x: 0, y: 0, width: 800, height: 500))
        window.contentView = pdfView
        pdfView.document = doc
        pdfView.autoScales = false
        pdfView.scaleFactor = 1.0
        pdfView.activeToolbarOwner = .pdf

        let card = NoteCard(
            id: UUID(),
            topicId: UUID(),
            title: "Scroll Test",
            highlightText: "Page 1 highlighted sample text for scrolling test.",
            notesText: "",
            colorIndex: 0,
            highlightRects: rects
        )
        pdfView.cards = [card]
        pdfView.selectedCardID = card.id

        pdfView.go(to: page0)
        pdfView.layoutSubtreeIfNeeded()
        pdfView.updateToolbarPosition()
        RunLoop.current.run(until: Date().addingTimeInterval(0.05))

        let toolbar = try XCTUnwrap(pdfView.subviews.first(where: { String(describing: type(of: $0)).contains("ToolbarHostingView") }))
        XCTAssertFalse(toolbar.isHidden, "Toolbar should be visible while selection is in view")

        let page4 = try XCTUnwrap(doc.page(at: 4))
        pdfView.go(to: page4)
        pdfView.layoutSubtreeIfNeeded()
        RunLoop.current.run(until: Date().addingTimeInterval(0.05))
        XCTAssertTrue(toolbar.isHidden, "Toolbar should hide when selection scrolls offscreen")

        pdfView.go(to: page0)
        pdfView.layoutSubtreeIfNeeded()
        RunLoop.current.run(until: Date().addingTimeInterval(0.05))
        XCTAssertFalse(toolbar.isHidden, "Toolbar should reappear when scrolling back to the selection")
    }

    func testEmphasisToggleAndWholeMultiLineRemoval() throws {
        let (doc, page, rects) = try makePDF()
        XCTAssertGreaterThanOrEqual(rects.count, 3, "Fixture should span multiple lines")
        NSApplication.shared.setActivationPolicy(.prohibited)

        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 1000, height: 600),
            styleMask: [.titled],
            backing: .buffered,
            defer: false
        )
        let root = NSView(frame: NSRect(x: 0, y: 0, width: 1000, height: 600))
        window.contentView = root
        let pdfView = InteractivePDFView(frame: NSRect(x: 200, y: 0, width: 800, height: 600))
        root.addSubview(pdfView)
        pdfView.document = doc
        pdfView.autoScales = false
        pdfView.scaleFactor = 1.0
        pdfView.activeToolbarOwner = .pdf

        let fullText = try XCTUnwrap(page.string).trimmingCharacters(in: .whitespacesAndNewlines)
        let card = NoteCard(
            id: UUID(),
            topicId: UUID(),
            title: "Multi-line",
            highlightText: fullText,
            notesText: "",
            colorIndex: 1,
            highlightRects: rects
        )
        pdfView.cards = [card]
        pdfView.selectedCardID = card.id

        var emphasizedEvents: [(String, [HighlightRect])] = []
        var deletedEvents: [(String, [HighlightRect])] = []
        pdfView.emphasizeHandler = { _, text, r in emphasizedEvents.append((text, r)) }
        pdfView.deleteEmphasisHandler = { _, text, r in deletedEvents.append((text, r)) }

        window.orderBack(nil)
        pdfView.layoutSubtreeIfNeeded()
        pdfView.updateToolbarPosition()
        RunLoop.current.run(until: Date().addingTimeInterval(0.05))
        window.layoutIfNeeded()

        guard let toolbar = pdfView.subviews.first(where: { String(describing: type(of: $0)).contains("ToolbarHostingView") }) else {
            XCTFail("Expected ToolbarHostingView")
            return
        }

        // Click Emphasize button (dx ~ 215 inside toolbar)
        let toolbarInWin = pdfView.convert(toolbar.frame, to: root)
        let yWin = toolbarInWin.minY + (toolbarInWin.height - PDFPassageStyle.arrowHeight) / 2.0
        let emphasizePt = NSPoint(x: toolbarInWin.minX + 215, y: yWin)
        func click(_ pt: NSPoint) {
            let down = NSEvent.mouseEvent(
                with: .leftMouseDown, location: pt, modifierFlags: [],
                timestamp: ProcessInfo.processInfo.systemUptime,
                windowNumber: window.windowNumber, context: nil,
                eventNumber: 1, clickCount: 1, pressure: 1
            )!
            let up = NSEvent.mouseEvent(
                with: .leftMouseUp, location: pt, modifierFlags: [],
                timestamp: ProcessInfo.processInfo.systemUptime + 0.01,
                windowNumber: window.windowNumber, context: nil,
                eventNumber: 2, clickCount: 1, pressure: 0
            )!
            window.sendEvent(down)
            RunLoop.current.run(until: Date().addingTimeInterval(0.02))
            window.sendEvent(up)
            RunLoop.current.run(until: Date().addingTimeInterval(0.02))
        }

        click(emphasizePt)
        XCTAssertEqual(emphasizedEvents.count, 1)
        XCTAssertFalse(toolbar.isHidden, "Toolbar should stay visible after emphasizing so it toggles to Unemphasize")
        XCTAssertEqual(page.annotations.filter { $0 is DottedLineAnnotation }.count, rects.count)

        // Click again — now labeled Unemphasize — and confirm ALL lines are removed
        click(emphasizePt)
        XCTAssertEqual(deletedEvents.count, 1)
        XCTAssertEqual(deletedEvents[0].1.count, rects.count, "Unemphasize must remove all lines of the emphasis phrase")
        XCTAssertEqual(page.annotations.filter { $0 is DottedLineAnnotation }.count, 0, "All dotted-line annotations should be cleared")
    }

    func testEmphasisMatchingHandlesLineBreaksAndHyphenation() {
        let wrapped = "In single-\nperson decisions,   greater freedom of action."
        let flat = "In single-person decisions, greater freedom of action."
        XCTAssertTrue(ExcerptSegment.emphasisMatches(wrapped, flat))
        XCTAssertEqual(ExcerptSegment.matchingEmphasisPhrase(for: "greater freedom", in: [wrapped]), wrapped)
        XCTAssertNil(ExcerptSegment.matchingEmphasisPhrase(for: "unrelated phrase", in: [wrapped]))
    }
}
