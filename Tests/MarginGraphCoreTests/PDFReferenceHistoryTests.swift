import XCTest
import AppKit
import CoreGraphics
import CoreText
import PDFKit
import SwiftUI
@testable import MarginGraphCore

@MainActor
final class PDFReferenceHistoryTests: XCTestCase {
    private final class LinkDelegateSpy: NSObject, PDFViewDelegate {
        var clickedURLs: [URL] = []
        var remoteActions: [PDFActionRemoteGoTo] = []

        func pdfViewWillClick(onLink sender: PDFView, with url: URL) {
            clickedURLs.append(url)
        }

        func pdfViewOpenPDF(_ sender: PDFView, forRemoteGoToAction action: PDFActionRemoteGoTo) {
            remoteActions.append(action)
        }
    }

    private func makeSyntheticPDF(at url: URL, pageCount: Int = 3) throws {
        guard let consumer = CGDataConsumer(url: url as CFURL) else {
            throw CocoaError(.fileWriteUnknown)
        }
        var mediaBox = CGRect(x: 0, y: 0, width: 612, height: 792)
        guard let context = CGContext(consumer: consumer, mediaBox: &mediaBox, nil) else {
            throw CocoaError(.fileWriteUnknown)
        }
        let font = CTFontCreateWithName("Helvetica" as CFString, 20, nil)
        let attributes = [kCTFontAttributeName: font] as CFDictionary
        for index in 0..<pageCount {
            context.beginPDFPage(nil)
            let text = CFAttributedStringCreate(nil, "Synthetic Page \(index + 1) body text" as CFString, attributes)!
            let line = CTLineCreateWithAttributedString(text)
            context.textPosition = CGPoint(x: 60, y: 680)
            CTLineDraw(line, context)
            context.endPDFPage()
        }
        context.closePDF()
    }

    private func findPDFView(in view: NSView) -> InteractivePDFView? {
        if let pdf = view as? InteractivePDFView { return pdf }
        return view.subviews.compactMap { findPDFView(in: $0) }.first
    }

    private func makeHost(
        manager: PDFDocumentManager,
        history: PDFReaderHistory?,
        page: Binding<Int>,
        tool: PDFSelectionTool = .textSelection,
        cards: [NoteCard] = [],
        onSelectCard: ((UUID?) -> Void)? = nil,
        onPageClick: (() -> Void)? = nil,
        onScroll: (() -> Void)? = nil
    ) -> (NSHostingView<PDFReaderView>, NSWindow, InteractivePDFView) {
        var reader = PDFReaderView(
            manager: manager,
            tool: tool,
            cards: cards,
            currentPageIndex: page,
            onSelectCard: onSelectCard,
            onPageClick: onPageClick,
            onScroll: onScroll
        )
        if let history {
            reader = reader.trackingHistory(history)
        }
        let host = NSHostingView(rootView: reader)
        let window = NSWindow(
            contentRect: CGRect(x: 0, y: 0, width: 612, height: 350),
            styleMask: .borderless,
            backing: .buffered,
            defer: false
        )
        window.contentView = host
        host.layoutSubtreeIfNeeded()
        let view = findPDFView(in: host)!
        return (host, window, view)
    }

    private func makeMouseEvent(
        type: NSEvent.EventType,
        in view: InteractivePDFView,
        atViewPoint viewPoint: CGPoint,
        clickCount: Int = 1
    ) throws -> NSEvent {
        let window = try XCTUnwrap(view.window)
        let windowPoint = view.convert(viewPoint, to: nil)
        return try XCTUnwrap(NSEvent.mouseEvent(
            with: type,
            location: windowPoint,
            modifierFlags: [],
            timestamp: ProcessInfo.processInfo.systemUptime,
            windowNumber: window.windowNumber,
            context: nil,
            eventNumber: 1,
            clickCount: clickCount,
            pressure: type == .leftMouseUp ? 0.0 : 1.0
        ))
    }

    private func sendClick(in view: InteractivePDFView, on page: PDFPage, at pagePoint: CGPoint) throws {
        let viewPoint = view.convert(pagePoint, from: page)
        XCTAssertTrue(view.bounds.contains(viewPoint))
        let down = try makeMouseEvent(type: .leftMouseDown, in: view, atViewPoint: viewPoint)
        let up = try makeMouseEvent(type: .leftMouseUp, in: view, atViewPoint: viewPoint)
        view.mouseDown(with: down)
        view.mouseUp(with: up)
    }

    func testGoToLinkAnnotationRecordsHistoryAndPreservesOriginAndPassage() throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".pdf")
        defer { try? FileManager.default.removeItem(at: url) }
        try makeSyntheticPDF(at: url, pageCount: 3)
        let manager = try PDFDocumentManager(url: url)
        let page0 = try XCTUnwrap(manager.page(at: 0))
        let page2 = try XCTUnwrap(manager.page(at: 2))

        let link = PDFAnnotation(bounds: CGRect(x: 60, y: 660, width: 80, height: 24), forType: .link, withProperties: nil)
        let destination = PDFDestination(page: page2, at: CGPoint(x: 0, y: 520))
        link.action = PDFActionGoTo(destination: destination)
        page0.addAnnotation(link)

        let history = PDFReaderHistory()
        var currentPage = 0
        let binding = Binding(get: { currentPage }, set: { currentPage = $0 })
        let (host, window, view) = makeHost(manager: manager, history: history, page: binding)
        defer { withExtendedLifetime((host, window)) {} }

        view.restorePosition(pageIndex: 0, pageOffsetY: 88)
        host.layoutSubtreeIfNeeded()
        XCTAssertFalse(history.trail(for: manager).canGoBack)

        view.perform(try XCTUnwrap(link.action))
        host.layoutSubtreeIfNeeded()

        let afterJump = history.trail(for: manager)
        XCTAssertTrue(afterJump.canGoBack)
        XCTAssertFalse(afterJump.canGoForward)
        XCTAssertEqual(afterJump.visits.count, 2)
        XCTAssertEqual(currentPage, 2)
        XCTAssertEqual(try XCTUnwrap(view.currentVisiblePosition()).pageOffsetY, 272, accuracy: 2)

        history.step(forward: false)
        host.layoutSubtreeIfNeeded()
        let afterBack = history.trail(for: manager)
        XCTAssertFalse(afterBack.canGoBack)
        XCTAssertTrue(afterBack.canGoForward)
        XCTAssertEqual(currentPage, 0)
        XCTAssertEqual(try XCTUnwrap(view.currentVisiblePosition()).pageOffsetY, 88, accuracy: 2)

        history.step(forward: true)
        host.layoutSubtreeIfNeeded()
        let afterForward = history.trail(for: manager)
        XCTAssertTrue(afterForward.canGoBack)
        XCTAssertFalse(afterForward.canGoForward)
        XCTAssertEqual(currentPage, 2)
        XCTAssertEqual(try XCTUnwrap(view.currentVisiblePosition()).pageOffsetY, 272, accuracy: 2)
    }

    func testDirectDestinationLinkRecordsHistoryWithoutDuplicate() throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".pdf")
        defer { try? FileManager.default.removeItem(at: url) }
        try makeSyntheticPDF(at: url, pageCount: 3)
        let manager = try PDFDocumentManager(url: url)
        let page0 = try XCTUnwrap(manager.page(at: 0))
        let page1 = try XCTUnwrap(manager.page(at: 1))

        let directLink = PDFAnnotation(bounds: CGRect(x: 60, y: 600, width: 90, height: 22), forType: .link, withProperties: nil)
        directLink.destination = PDFDestination(page: page1, at: CGPoint(x: 0, y: 400))
        page0.addAnnotation(directLink)

        let history = PDFReaderHistory()
        var currentPage = 0
        let binding = Binding(get: { currentPage }, set: { currentPage = $0 })
        let (host, window, view) = makeHost(manager: manager, history: history, page: binding)
        defer { withExtendedLifetime((host, window)) {} }

        view.restorePosition(pageIndex: 0, pageOffsetY: 64)
        host.layoutSubtreeIfNeeded()

        // Exercises direct /Dest navigation immediately even during restore grace window.
        view.go(to: try XCTUnwrap(directLink.destination))
        host.layoutSubtreeIfNeeded()

        let trail = history.trail(for: manager)
        XCTAssertEqual(trail.visits.count, 2)
        XCTAssertTrue(trail.canGoBack)
        XCTAssertEqual(currentPage, 1)
        XCTAssertEqual(try XCTUnwrap(view.currentVisiblePosition()).pageOffsetY, 392, accuracy: 2)

        history.step(forward: false)
        host.layoutSubtreeIfNeeded()
        XCTAssertEqual(currentPage, 0)
        XCTAssertEqual(try XCTUnwrap(view.currentVisiblePosition()).pageOffsetY, 64, accuracy: 2)
    }

    func testSelfLinkBranchingAndNoDuplicatesFromNavigationPaths() throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".pdf")
        defer { try? FileManager.default.removeItem(at: url) }
        try makeSyntheticPDF(at: url, pageCount: 3)
        let manager = try PDFDocumentManager(url: url)
        let page0 = try XCTUnwrap(manager.page(at: 0))
        let page1 = try XCTUnwrap(manager.page(at: 1))
        let page2 = try XCTUnwrap(manager.page(at: 2))

        let history = PDFReaderHistory()
        var currentPage = 0
        let binding = Binding(get: { currentPage }, set: { currentPage = $0 })
        let (host, window, view) = makeHost(manager: manager, history: history, page: binding)
        defer { withExtendedLifetime((host, window)) {} }

        // Toolbar / outline navigation records exactly one jump.
        history.go(to: 1, destination: PDFDestination(page: page1, at: CGPoint(x: 0, y: 600)))
        host.layoutSubtreeIfNeeded()
        XCTAssertEqual(history.trail(for: manager).visits.count, 2)

        // Same-spot self-link does not append a duplicate.
        let pos = try XCTUnwrap(view.currentVisiblePosition())
        let selfDest = PDFDestination(page: page1, at: CGPoint(x: 0, y: page1.bounds(for: .cropBox).maxY - pos.pageOffsetY))
        view.perform(PDFActionGoTo(destination: selfDest))
        XCTAssertEqual(history.trail(for: manager).visits.count, 2)

        // Restore, direct go(to: page), go(to: rect, on:), and scroll do not append entries.
        view.restorePosition(pageIndex: 1, pageOffsetY: 120)
        view.go(to: page2)
        view.go(to: CGRect(x: 20, y: 500, width: 100, height: 20), on: page2)
        if let clip = view.activeScrollView?.contentView {
            clip.scroll(to: CGPoint(x: clip.bounds.origin.x, y: clip.bounds.origin.y + 40))
            view.activeScrollView?.reflectScrolledClipView(clip)
        }
        XCTAssertEqual(history.trail(for: manager).visits.count, 2)

        // Replay does not append entries.
        history.step(forward: false)
        history.step(forward: true)
        XCTAssertEqual(history.trail(for: manager).visits.count, 2)

        // Chained link jump followed by Back and branch.
        view.perform(PDFActionGoTo(destination: PDFDestination(page: page2, at: CGPoint(x: 0, y: 450))))
        XCTAssertEqual(history.trail(for: manager).visits.count, 3)

        history.step(forward: false)
        XCTAssertTrue(history.trail(for: manager).canGoForward)

        view.perform(PDFActionGoTo(destination: PDFDestination(page: page0, at: CGPoint(x: 0, y: 700))))
        XCTAssertFalse(history.trail(for: manager).canGoForward)
        XCTAssertEqual(history.trail(for: manager).visits.count, 3)
        XCTAssertEqual(currentPage, 0)
    }

    func testInvalidGoToAndExternalActionsDoNotRecordHistory() throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".pdf")
        let otherURL = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".pdf")
        defer {
            try? FileManager.default.removeItem(at: url)
            try? FileManager.default.removeItem(at: otherURL)
        }
        try makeSyntheticPDF(at: url, pageCount: 3)
        try makeSyntheticPDF(at: otherURL, pageCount: 2)

        let manager = try PDFDocumentManager(url: url)
        let otherManager = try PDFDocumentManager(url: otherURL)
        let foreignPage = try XCTUnwrap(otherManager.page(at: 1))

        let history = PDFReaderHistory()
        var currentPage = 0
        let binding = Binding(get: { currentPage }, set: { currentPage = $0 })
        let (host, window, view) = makeHost(manager: manager, history: history, page: binding)
        defer { withExtendedLifetime((host, window)) {} }

        let spy = LinkDelegateSpy()
        view.delegate = spy

        // Invalid internal GoTo pointing to a page owned by another document.
        view.perform(PDFActionGoTo(destination: PDFDestination(page: foreignPage, at: CGPoint(x: 0, y: 500))))
        XCTAssertFalse(history.trail(for: manager).canGoBack)
        XCTAssertTrue(history.trail(for: manager).visits.isEmpty)
        XCTAssertEqual(currentPage, 0)

        // External URL action.
        let externalURL = URL(string: "https://example.com")!
        view.perform(PDFActionURL(url: externalURL))
        XCTAssertEqual(spy.clickedURLs, [externalURL])
        XCTAssertFalse(history.trail(for: manager).canGoBack)

        // Remote PDF GoTo action.
        let remoteAction = PDFActionRemoteGoTo(pageIndex: 1, at: CGPoint(x: 0, y: 500), fileURL: otherURL)
        view.perform(remoteAction)
        XCTAssertEqual(spy.remoteActions.count, 1)
        XCTAssertFalse(history.trail(for: manager).canGoBack)

        // Named navigation action does not enter GoTo link history.
        view.perform(PDFActionNamed(name: .nextPage))
        XCTAssertFalse(history.trail(for: manager).canGoBack)
    }

    func testCrossBookHistoryPreservedAcrossEmbeddedLinkJump() throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".pdf")
        defer { try? FileManager.default.removeItem(at: url) }
        try makeSyntheticPDF(at: url, pageCount: 3)

        let bookA = try PDFDocumentManager(url: url, md5: "book-a")
        let bookB = try PDFDocumentManager(url: url, md5: "book-b")
        let docA = Document(title: "A", filePath: url.path, md5: bookA.md5, totalPages: bookA.pageCount)
        let docB = Document(title: "B", filePath: url.path, md5: bookB.md5, totalPages: bookB.pageCount)

        var reopened: [String] = []
        let history = PDFReaderHistory { key, _, _ in reopened.append(key); return true }
        history.select(docA, page: 0, offset: 0, replay: true)
        var currentPage = 0
        let binding = Binding(get: { currentPage }, set: { currentPage = $0 })
        let (host, window, view) = makeHost(manager: bookA, history: history, page: binding)
        defer { withExtendedLifetime((host, window)) {} }

        history.select(docB, page: 0, offset: 0, replay: false)
        host.rootView = PDFReaderView(manager: bookB, currentPageIndex: binding).trackingHistory(history)
        host.layoutSubtreeIfNeeded()
        view.restorePosition(pageIndex: 0, pageOffsetY: 50)
        host.layoutSubtreeIfNeeded()

        let page2 = try XCTUnwrap(bookB.page(at: 2))
        view.perform(PDFActionGoTo(destination: PDFDestination(page: page2, at: CGPoint(x: 0, y: 500))))
        XCTAssertEqual(history.trail.visits.map(\.document), ["book-a", "book-b", "book-b"])
        XCTAssertTrue(history.trail(for: bookB).canGoBack)

        history.step(forward: false)
        XCTAssertEqual(currentPage, 0)
        XCTAssertEqual(try XCTUnwrap(view.currentVisiblePosition()).pageOffsetY, 50, accuracy: 2)

        history.step(forward: false)
        XCTAssertEqual(reopened, ["book-a"])
    }

    func testStandaloneReaderWithoutHistoryStillFollowsGoToLink() throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".pdf")
        defer { try? FileManager.default.removeItem(at: url) }
        try makeSyntheticPDF(at: url, pageCount: 3)
        let manager = try PDFDocumentManager(url: url)
        let page2 = try XCTUnwrap(manager.page(at: 2))

        var currentPage = 0
        let binding = Binding(get: { currentPage }, set: { currentPage = $0 })
        let (host, window, view) = makeHost(manager: manager, history: nil, page: binding)
        defer { withExtendedLifetime((host, window)) {} }

        view.perform(PDFActionGoTo(destination: PDFDestination(page: page2, at: CGPoint(x: 0, y: 500))))
        host.layoutSubtreeIfNeeded()
        XCTAssertEqual(try XCTUnwrap(view.currentVisiblePosition()).pageIndex, 2)
    }

    func testMouseClickOnInternalLinkOverHighlightNavigatesOnceShowsPageBarAndEnablesBack() throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".pdf")
        defer { try? FileManager.default.removeItem(at: url) }
        try makeSyntheticPDF(at: url, pageCount: 3)
        let manager = try PDFDocumentManager(url: url)
        let page0 = try XCTUnwrap(manager.page(at: 0))
        let page2 = try XCTUnwrap(manager.page(at: 2))

        let linkBounds = CGRect(x: 60, y: 660, width: 80, height: 24)
        let link = PDFAnnotation(bounds: linkBounds, forType: .link, withProperties: nil)
        link.action = PDFActionGoTo(destination: PDFDestination(page: page2, at: CGPoint(x: 0, y: 520)))
        page0.addAnnotation(link)

        // Stack a PDF highlight annotation directly above the link annotation.
        let overlayHighlight = PDFAnnotation(bounds: linkBounds.insetBy(dx: -8, dy: -6), forType: .highlight, withProperties: nil)
        overlayHighlight.color = .systemYellow
        page0.addAnnotation(overlayHighlight)

        let highlightBounds = linkBounds.insetBy(dx: -8, dy: -6)
        let card = NoteCard(
            topicId: UUID(),
            bookMD5: manager.md5,
            title: "Overlapping highlight",
            highlightText: "Synthetic",
            startPage: 0,
            highlightRects: [HighlightRect(
                page: 0,
                x: highlightBounds.minX,
                y: highlightBounds.minY,
                width: highlightBounds.width,
                height: highlightBounds.height
            )]
        )

        let history = PDFReaderHistory()
        var currentPage = 0
        var scrollCount = 0
        var pageClickCount = 0
        var selectedCards: [UUID?] = []
        let binding = Binding(get: { currentPage }, set: { currentPage = $0 })
        let (host, window, view) = makeHost(
            manager: manager,
            history: history,
            page: binding,
            cards: [card],
            onSelectCard: { selectedCards.append($0) },
            onPageClick: { pageClickCount += 1 },
            onScroll: { scrollCount += 1 }
        )
        defer { withExtendedLifetime((host, window)) {} }

        view.restorePosition(pageIndex: 0, pageOffsetY: 88)
        host.layoutSubtreeIfNeeded()
        view.layoutDocumentView()

        let center = CGPoint(x: linkBounds.midX, y: linkBounds.midY)
        XCTAssertTrue(view.areaOfInterest(for: view.convert(center, from: page0)).contains(.linkArea))

        let beforeClick = scrollCount
        try sendClick(in: view, on: page0, at: center)
        host.layoutSubtreeIfNeeded()

        let trail = history.trail(for: manager)
        XCTAssertEqual(currentPage, 2)
        XCTAssertEqual(try XCTUnwrap(view.currentVisiblePosition()).pageOffsetY, 272, accuracy: 2)
        XCTAssertTrue(trail.canGoBack)
        XCTAssertEqual(trail.visits.count, 2)
        // PDFKit also reports clip changes while laying out the document.
        // The trail above counts jumps, this callback reveals the badge.
        XCTAssertGreaterThan(scrollCount, beforeClick)
        XCTAssertEqual(pageClickCount, 0)
        XCTAssertFalse(selectedCards.contains(card.id))

        history.step(forward: false)
        host.layoutSubtreeIfNeeded()
        XCTAssertEqual(currentPage, 0)
        XCTAssertEqual(try XCTUnwrap(view.currentVisiblePosition()).pageOffsetY, 88, accuracy: 2)

        // Ensure no delayed single-click toggle fires to hide the page bar.
        let waitUntil = Date().addingTimeInterval(NSEvent.doubleClickInterval + 0.08)
        RunLoop.main.run(until: waitUntil)
        XCTAssertEqual(pageClickCount, 0)
    }

    func testMouseClickOnExternalLinkAndDragFromInternalLink() throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".pdf")
        defer { try? FileManager.default.removeItem(at: url) }
        try makeSyntheticPDF(at: url, pageCount: 3)
        let manager = try PDFDocumentManager(url: url)
        let page0 = try XCTUnwrap(manager.page(at: 0))
        let page2 = try XCTUnwrap(manager.page(at: 2))

        let externalBounds = CGRect(x: 60, y: 600, width: 100, height: 24)
        let externalURL = URL(string: "https://example.com")!
        let externalLink = PDFAnnotation(bounds: externalBounds, forType: .link, withProperties: nil)
        externalLink.action = PDFActionURL(url: externalURL)
        page0.addAnnotation(externalLink)

        let internalBounds = CGRect(x: 60, y: 676, width: 80, height: 24)
        let internalLink = PDFAnnotation(bounds: internalBounds, forType: .link, withProperties: nil)
        internalLink.action = PDFActionGoTo(destination: PDFDestination(page: page2, at: CGPoint(x: 0, y: 520)))
        page0.addAnnotation(internalLink)

        let history = PDFReaderHistory()
        var currentPage = 0
        var pageClickCount = 0
        let binding = Binding(get: { currentPage }, set: { currentPage = $0 })
        let (host, window, view) = makeHost(
            manager: manager,
            history: history,
            page: binding,
            onPageClick: { pageClickCount += 1 }
        )
        defer { withExtendedLifetime((host, window)) {} }

        let spy = LinkDelegateSpy()
        view.delegate = spy
        view.restorePosition(pageIndex: 0, pageOffsetY: 88)
        host.layoutSubtreeIfNeeded()
        view.layoutDocumentView()

        // Drag starting inside internal link promotes to text selection and does not jump.
        let dragStart = view.convert(CGPoint(x: internalBounds.midX, y: internalBounds.midY), from: page0)
        let dragEnd = CGPoint(x: dragStart.x + 80, y: dragStart.y)
        view.mouseDown(with: try makeMouseEvent(type: .leftMouseDown, in: view, atViewPoint: dragStart))
        view.mouseDragged(with: try makeMouseEvent(type: .leftMouseDragged, in: view, atViewPoint: dragEnd))
        view.mouseUp(with: try makeMouseEvent(type: .leftMouseUp, in: view, atViewPoint: dragEnd))
        XCTAssertEqual(currentPage, 0)
        XCTAssertFalse(history.trail(for: manager).canGoBack)
        XCTAssertTrue(history.trail(for: manager).visits.isEmpty)

        // Click on external link delegates URL opening without adding page history.
        try sendClick(in: view, on: page0, at: CGPoint(x: externalBounds.midX, y: externalBounds.midY))
        XCTAssertEqual(spy.clickedURLs, [externalURL])
        XCTAssertEqual(currentPage, 0)
        XCTAssertFalse(history.trail(for: manager).canGoBack)
        XCTAssertEqual(pageClickCount, 0)
    }
}
