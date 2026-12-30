#if DEBUG && os(macOS)
import AppKit
import CoreGraphics
import CoreText
import PDFKit
import SwiftUI
import XCTest
@testable import MarginGraphCore

@MainActor
final class MotionProfileTests: XCTestCase {
    private static let totalCards = 564
    private static let totalPages = 441
    private static let windowSize = NSSize(width: 1200, height: 760)
    private static let mapZoom: CGFloat = 0.85
    private static let travelPoints: CGFloat = 3000
    private static let minimumObservedTravel: CGFloat = 2500
    private static let phaseSeconds: Double = 4.0

    func testLargeSplitCadence() async throws {
        guard ProcessInfo.processInfo.environment["MARGINGRAPH_PROFILE"] == "1" else {
            throw XCTSkip("Set MARGINGRAPH_PROFILE=1 to run macOS frame-cadence profiling.")
        }

        _ = NSApplication.shared
        let topicID = UUID()
        let cards = Self.makeSyntheticCards(count: Self.totalCards, topicID: topicID)
        XCTAssertEqual(cards.count, Self.totalCards)

        let layout = TreeLayout.layout(cards: cards)
        let contentBounds = layout.frames.values.reduce(CGRect.null) { $0.union($1) }
        XCTAssertFalse(contentBounds.isNull)
        let startMapPan = CGPoint(
            x: 32 - contentBounds.minX * Self.mapZoom,
            y: 32 - contentBounds.minY * Self.mapZoom
        )

        let pdfURL = FileManager.default.temporaryDirectory
            .appendingPathComponent("margingraph-motion-profile-\(UUID().uuidString).pdf")
        defer { try? FileManager.default.removeItem(at: pdfURL) }
        try Self.makeSyntheticPDF(at: pdfURL, pageCount: Self.totalPages)

        let manager = try PDFDocumentManager(
            url: pdfURL,
            md5: "synthetic-motion-profile-\(Self.totalPages)",
            knownPlainPDF: true
        )
        XCTAssertEqual(manager.pageCount, Self.totalPages)

        let paneWidth = Self.windowSize.width / 2
        let panController = MindMapDebugPanController()
        let rootView = HStack(spacing: 0) {
            MindMapCanvasView(
                cards: cards,
                initialPanOffset: startMapPan,
                initialZoomScale: Self.mapZoom,
                onSelect: { _ in },
                onToggleFold: { _, _ in }
            )
            .debugPanController(panController)
            .frame(width: paneWidth, height: Self.windowSize.height)

            PDFReaderView(manager: manager, displayMode: .continuous)
                .frame(width: paneWidth, height: Self.windowSize.height)
        }
        .frame(width: Self.windowSize.width, height: Self.windowSize.height)

        let host = NSHostingView(rootView: rootView)
        let window = NSWindow(
            contentRect: NSRect(origin: NSPoint(x: 80, y: 80), size: Self.windowSize),
            styleMask: [.titled, .closable],
            backing: .buffered,
            defer: false
        )
        window.title = "MarginGraph Motion Profile"
        window.isReleasedWhenClosed = false
        window.contentView = host
        window.orderFrontRegardless()
        window.displayIfNeeded()
        defer {
            window.orderOut(nil)
            window.contentView = nil
        }

        let (pdfScrollView, pdfClipView, docView) = try await Self.waitForWarmup(
            host: host,
            window: window,
            panController: panController
        )

        let initialViewport = try XCTUnwrap(panController.viewport)
        XCTAssertTrue(
            (0.75...1.0).contains(initialViewport.zoomScale),
            "Expected stable map zoom in 0.75...1.0, got \(initialViewport.zoomScale)"
        )
        let scaledMapHeight = contentBounds.height * initialViewport.zoomScale
        XCTAssertGreaterThan(
            scaledMapHeight - initialViewport.viewportSize.height,
            Self.travelPoints,
            "Map content must exceed viewport by more than \(Self.travelPoints)pt (scaledHeight=\(scaledMapHeight))"
        )

        let pdfDirection: CGFloat = docView.isFlipped ? 1 : -1
        let pdfTopY: CGFloat = docView.isFlipped
            ? docView.bounds.minY
            : max(docView.bounds.minY, docView.bounds.maxY - pdfClipView.bounds.height)
        let pdfBaseOrigin = NSPoint(x: pdfClipView.bounds.origin.x, y: pdfTopY)
        Self.scrollPDF(clipView: pdfClipView, scrollView: pdfScrollView, to: pdfBaseOrigin)
        let pdfMaxTravel = docView.bounds.height - pdfClipView.bounds.height
        XCTAssertGreaterThan(
            pdfMaxTravel,
            Self.travelPoints,
            "PDF content must exceed viewport by more than \(Self.travelPoints)pt (maxTravel=\(pdfMaxTravel))"
        )

        let mapBasePan = initialViewport.panOffset
        try await Task.sleep(for: .milliseconds(250))

        for phase in ["mac-map", "mac-pdf", "mac-split"] {
            let moveMap = phase != "mac-pdf"
            let movePDF = phase != "mac-map"
            var mapTravel: CGFloat = 0
            var pdfTravel: CGFloat = 0
            let csv = try await FrameCadenceProbe.run(window: window, phase: phase, seconds: Self.phaseSeconds) { t in
                let distance = Self.travelPoints * (0.5 - 0.5 * cos(2 * .pi * t))
                if moveMap {
                    if let y = panController.viewport?.panOffset.y {
                        mapTravel = max(mapTravel, abs(y - mapBasePan.y))
                    }
                    panController.setPanOffset(CGPoint(x: mapBasePan.x, y: mapBasePan.y - distance))
                }
                if movePDF {
                    let target = NSPoint(x: pdfBaseOrigin.x, y: pdfBaseOrigin.y + pdfDirection * distance)
                    Self.scrollPDF(clipView: pdfClipView, scrollView: pdfScrollView, to: target)
                    pdfTravel = max(pdfTravel, abs(pdfClipView.bounds.origin.y - pdfBaseOrigin.y))
                }
            }
            if moveMap { XCTAssertGreaterThan(mapTravel, Self.minimumObservedTravel) }
            if movePDF { XCTAssertGreaterThan(pdfTravel, Self.minimumObservedTravel) }
            print("\(phase) CSV: \(csv.path) map=\(Int(mapTravel)) pdf=\(Int(pdfTravel))")
            try await Task.sleep(for: .milliseconds(200))
        }
    }

    private static func scrollPDF(clipView: NSClipView, scrollView: NSScrollView, to target: NSPoint) {
        let constrained = clipView.constrainBoundsRect(NSRect(origin: target, size: clipView.bounds.size)).origin
        clipView.scroll(to: constrained)
        scrollView.reflectScrolledClipView(clipView)
    }

    private static func waitForWarmup(
        host: NSView,
        window: NSWindow,
        panController: MindMapDebugPanController
    ) async throws -> (NSScrollView, NSClipView, NSView) {
        for _ in 0..<200 {
            host.layoutSubtreeIfNeeded()
            window.displayIfNeeded()
            if let viewport = panController.viewport,
               viewport.viewportSize.width >= 500,
               viewport.viewportSize.height >= 600,
               let pdfView = findPDFView(in: host),
               let scrollView = pdfView.activeScrollView,
               let docView = pdfView.documentView,
               docView.bounds.height > 10_000,
               scrollView.contentView.bounds.height >= 600 {
                try await Task.sleep(for: .milliseconds(250))
                host.layoutSubtreeIfNeeded()
                window.displayIfNeeded()
                return (scrollView, scrollView.contentView, docView)
            }
            try await Task.sleep(for: .milliseconds(50))
        }
        XCTFail("Timed out waiting for MindMapCanvasView and PDFReaderView layout warmup.")
        throw CancellationError()
    }

    private static func findPDFView(in view: NSView) -> InteractivePDFView? {
        if let pdf = view as? InteractivePDFView { return pdf }
        for subview in view.subviews {
            if let found = findPDFView(in: subview) { return found }
        }
        return nil
    }

    private static func makeSyntheticCards(count: Int, topicID: UUID) -> [NoteCard] {
        let titles = [
            "Concept",
            "Structured Overview Note",
            "Detailed Multi-Line Synthesis of Section Findings",
            "Brief Topic"
        ]
        let excerpts = [
            "",
            "Synthetic excerpt sentence covering baseline study material for layout measurement.",
            "Synthetic excerpt spanning two sentences to vary card heights across adjacent columns. Each row exercises text wrapping without any personal content.",
            "Longer synthetic excerpt block created purely for performance profiling. It contains several phrases describing nodes, hierarchies, connectors, and scrollable viewport geometry so cards have realistic vertical density across levels."
        ]
        let notes = [
            "",
            "Short annotation.",
            "Follow-up observation comparing sibling and parent card spacing across the canvas.",
            "Extended synthetic remark checking text contrast and multiline wrapping inside stacked card bodies."
        ]

        // 24 roots + 72 level-1 + 144 level-2 + 324 level-3 = 564 cards.
        var cards: [NoteCard] = []
        cards.reserveCapacity(count)
        let baseDate = Date(timeIntervalSince1970: 1_700_000_000)

        func appendCard(parentID: UUID?, level: Int) {
            let index = cards.count
            let card = NoteCard(
                topicId: topicID,
                title: "\(titles[index % titles.count]) L\(level)-\(index)",
                highlightText: excerpts[(index * 3 + level) % excerpts.count],
                notesText: notes[(index * 5 + level) % notes.count],
                groupNoteId: parentID,
                startPage: (index % totalPages) + 1,
                colorIndex: index % 6,
                createdAt: baseDate.addingTimeInterval(Double(index))
            )
            cards.append(card)
        }

        var level1IDs: [UUID] = []
        var level2IDs: [UUID] = []
        for _ in 0..<24 where cards.count < count {
            appendCard(parentID: nil, level: 0)
            let rootID = cards[cards.count - 1].id
            for _ in 0..<3 where cards.count < count {
                appendCard(parentID: rootID, level: 1)
                level1IDs.append(cards[cards.count - 1].id)
            }
        }
        for parentID in level1IDs where cards.count < count {
            for _ in 0..<2 where cards.count < count {
                appendCard(parentID: parentID, level: 2)
                level2IDs.append(cards[cards.count - 1].id)
            }
        }
        var parentIndex = 0
        while cards.count < count {
            appendCard(parentID: level2IDs[parentIndex % level2IDs.count], level: 3)
            parentIndex += 1
        }
        return cards
    }

    private static func makeSyntheticPDF(at url: URL, pageCount: Int) throws {
        guard let consumer = CGDataConsumer(url: url as CFURL) else {
            throw CocoaError(.fileWriteUnknown)
        }
        var mediaBox = CGRect(x: 0, y: 0, width: 612, height: 792)
        guard let context = CGContext(consumer: consumer, mediaBox: &mediaBox, nil) else {
            throw CocoaError(.fileWriteUnknown)
        }

        let headingAttrs = [kCTFontAttributeName: CTFontCreateWithName("Helvetica-Bold" as CFString, 16, nil)] as CFDictionary
        let bodyAttrs = [kCTFontAttributeName: CTFontCreateWithName("Helvetica" as CFString, 11, nil)] as CFDictionary

        let paragraphLines = [
            "Synthetic benchmark text line for PDFKit rendering and scroll cadence measurement.",
            "No personal library data or external documents are referenced during this profile run.",
            "Multiple rows of vector text and subtle rules simulate a dense technical reading page."
        ]

        for page in 1...pageCount {
            context.beginPDFPage(nil)
            context.setFillColor(gray: 0.12, alpha: 1.0)
            let heading = CTLineCreateWithAttributedString(
                CFAttributedStringCreate(nil, "Synthetic Document Page \(page) of \(pageCount)" as CFString, headingAttrs)!
            )
            context.textPosition = CGPoint(x: 54, y: 730)
            CTLineDraw(heading, context)

            context.setStrokeColor(gray: 0.78, alpha: 1.0)
            context.setLineWidth(0.75)
            context.move(to: CGPoint(x: 54, y: 716))
            context.addLine(to: CGPoint(x: 558, y: 716))
            context.strokePath()

            var y: CGFloat = 688
            var lineIndex = 0
            while y >= 72 {
                let text = "[\(page).\(lineIndex + 1)] \(paragraphLines[(page + lineIndex) % paragraphLines.count])"
                let line = CTLineCreateWithAttributedString(
                    CFAttributedStringCreate(nil, text as CFString, bodyAttrs)!
                )
                context.textPosition = CGPoint(x: 54, y: y)
                CTLineDraw(line, context)
                y -= 24
                lineIndex += 1
            }
            context.endPDFPage()
        }
        context.closePDF()
    }
}
#endif
