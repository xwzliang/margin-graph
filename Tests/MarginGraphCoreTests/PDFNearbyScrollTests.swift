import AppKit
import PDFKit
import XCTest
@testable import MarginGraphCore

@MainActor
final class PDFNearbyScrollTests: XCTestCase {
    func testShouldAnimateHonorsThresholdsAndGuards() {
        let cases: [(CGFloat, CGFloat, Bool, Bool, Bool, Bool, Bool)] = [
            (120, 800, true, false, true, false, true),
            (1600, 800, true, false, true, false, true),
            (1601, 800, true, false, true, false, false),
            (8, 800, true, false, true, false, false),
            (120, 800, false, false, true, false, false),
            (120, 800, true, true, true, false, false),
            (120, 800, true, false, false, false, false),
            (120, 800, true, false, true, true, false),
            (120, 10, true, false, true, false, false),
            (.nan, 800, true, false, true, false, false),
        ]
        for (distance, height, requested, reduce, windowReady, restoring, expected) in cases {
            XCTAssertEqual(
                PDFNearbyScroll.shouldAnimate(
                    distance: distance,
                    viewportHeight: height,
                    requestedAnimated: requested,
                    reduceMotion: reduce,
                    isWindowReady: windowReady,
                    isRestoring: restoring
                ),
                expected
            )
        }
    }

    func testDurationAndEaseOutAreBoundedAndMonotonic() {
        let short = PDFNearbyScroll.duration(distance: 40, viewportHeight: 800)
        let mid = PDFNearbyScroll.duration(distance: 600, viewportHeight: 800)
        let long = PDFNearbyScroll.duration(distance: 1600, viewportHeight: 800)
        XCTAssertTrue(short >= PDFNearbyScroll.minDuration && short <= mid && mid <= long && long <= PDFNearbyScroll.maxDuration)

        XCTAssertEqual(PDFNearbyScroll.progress(elapsed: -0.1, duration: 0.2), 0, accuracy: 0.0001)
        XCTAssertEqual(PDFNearbyScroll.progress(elapsed: 0.2, duration: 0.2), 1, accuracy: 0.0001)
        XCTAssertEqual(PDFNearbyScroll.progress(elapsed: 0.5, duration: 0.2), 1, accuracy: 0.0001)
        XCTAssertEqual(PDFNearbyScroll.progress(elapsed: 0.1, duration: 0), 1, accuracy: 0.0001)

        var previous: CGFloat = 0
        for step in 1...16 {
            let value = PDFNearbyScroll.progress(elapsed: 0.2 * Double(step) / 16.0, duration: 0.2)
            XCTAssertTrue(value >= previous && value <= 1.0)
            previous = value
        }

        let start = CGPoint(x: 10, y: 100), target = CGPoint(x: 30, y: 500)
        XCTAssertEqual(PDFNearbyScroll.interpolate(from: start, to: target, progress: -1), start)
        XCTAssertEqual(PDFNearbyScroll.interpolate(from: start, to: target, progress: 2), target)
        let halfway = PDFNearbyScroll.interpolate(from: start, to: target, progress: 0.5)
        XCTAssertEqual(halfway.x, 20, accuracy: 0.0001)
        XCTAssertEqual(halfway.y, 300, accuracy: 0.0001)
    }

    func testDistantJumpAndPendingRetrySurviveInitialResize() throws {
        let doc = PDFDocument()
        for _ in 0..<8 {
            let page = PDFPage()
            page.setBounds(CGRect(x: 0, y: 0, width: 600, height: 800), for: .cropBox)
            doc.insert(page, at: doc.pageCount)
        }
        let noteBounds = CGRect(x: 100, y: 100, width: 400, height: 30)

        let pdfView = InteractivePDFView(frame: NSRect(x: 0, y: 0, width: 600, height: 800))
        pdfView.document = doc
        pdfView.displayMode = .singlePageContinuous
        pdfView.layoutDocumentView()

        let docView = try XCTUnwrap(pdfView.documentView)
        let clipView = try XCTUnwrap(pdfView.activeScrollView?.contentView)
        var positions: [(Int, CGFloat)] = []
        pdfView.onPositionChanged = { positions.append(($0, $1)) }

        pdfView.scrollToCenter(target: PDFJumpTarget(pageIndex: 6, bounds: noteBounds), animated: true)

        let targetPage = try XCTUnwrap(doc.page(at: 6))
        let topInDoc = docView.convert(pdfView.convert(CGPoint(x: noteBounds.midX, y: noteBounds.maxY), from: targetPage), from: pdfView)
        XCTAssertEqual(topInDoc.y, clipView.bounds.origin.y + clipView.bounds.height / 2.0, accuracy: 1.0)
        XCTAssertFalse(pdfView.hasActiveScrollAnimation)
        XCTAssertEqual(positions.count, 1)

        // Zero-to-valid and same-size resizes must preserve pending initial layout retry.
        let unlaidOutView = InteractivePDFView(frame: .zero)
        unlaidOutView.document = doc
        unlaidOutView.displayMode = .singlePageContinuous
        unlaidOutView.scrollToCenter(target: PDFJumpTarget(pageIndex: 2, bounds: noteBounds), animated: true)
        XCTAssertTrue(unlaidOutView.hasActiveScrollAnimation)
        unlaidOutView.setFrameSize(NSSize(width: 600, height: 800))
        XCTAssertTrue(unlaidOutView.hasActiveScrollAnimation)
        unlaidOutView.setFrameSize(NSSize(width: 600, height: 800))
        XCTAssertTrue(unlaidOutView.hasActiveScrollAnimation)
        unlaidOutView.cancelScrollAnimation()
        XCTAssertFalse(unlaidOutView.hasActiveScrollAnimation)
    }
}
