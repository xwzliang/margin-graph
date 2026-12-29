import XCTest
@testable import MarginGraphCore

final class MindMapFrameAnimationTests: XCTestCase {
    func testInterpolateReturnsTargetDirectlyWhenCompleteOrEmpty() {
        let id = UUID()
        let target: [UUID: CGRect] = [id: CGRect(x: 100, y: 200, width: 220, height: 80)]

        XCTAssertEqual(MindMapFrameInterpolator.interpolate(from: [:], to: target, progress: 0.5), target)
        XCTAssertEqual(MindMapFrameInterpolator.interpolate(from: [id: .zero], to: target, progress: 1.0), target)
    }

    func testInterpolateMidpointAndClamping() {
        let id = UUID()
        let from: [UUID: CGRect] = [id: CGRect(x: 0, y: 0, width: 100, height: 40)]
        let to: [UUID: CGRect] = [id: CGRect(x: 100, y: 200, width: 200, height: 80)]

        let mid = MindMapFrameInterpolator.interpolate(from: from, to: to, progress: 0.5)[id]
        XCTAssertEqual(mid, CGRect(x: 50, y: 100, width: 150, height: 60))

        // Out-of-range progress clamps cleanly to avoid overshoot overlap.
        let over = MindMapFrameInterpolator.interpolate(from: from, to: to, progress: 1.15)[id]
        XCTAssertEqual(over, to[id])

        let under = MindMapFrameInterpolator.interpolate(from: from, to: to, progress: -0.1)[id]
        XCTAssertEqual(under, from[id])
    }

    func testInterpolateUsesFallbackOriginForNewlyRevealedCards() {
        let parent = UUID()
        let child = UUID()
        let from: [UUID: CGRect] = [parent: CGRect(x: 10, y: 20, width: 100, height: 50)]
        let to: [UUID: CGRect] = [
            parent: CGRect(x: 10, y: 20, width: 100, height: 50),
            child: CGRect(x: 210, y: 120, width: 100, height: 50)
        ]

        let result = MindMapFrameInterpolator.interpolate(from: from, to: to, progress: 0.5) { id in
            id == child ? from[parent]?.origin : nil
        }
        XCTAssertEqual(result[child], CGRect(x: 110, y: 70, width: 100, height: 50))
    }

    func testClampedPanInertiaIgnoresSmallDragsAndCapsFlicks() {
        let small = MindMapFrameInterpolator.clampedPanInertia(
            translation: CGSize(width: 40, height: 20),
            predictedEndTranslation: CGSize(width: 55, height: 25)
        )
        XCTAssertEqual(small, .zero)

        let huge = MindMapFrameInterpolator.clampedPanInertia(
            translation: .zero,
            predictedEndTranslation: CGSize(width: 3000, height: 4000)
        )
        XCTAssertEqual(hypot(huge.width, huge.height), 320, accuracy: 0.5)
        XCTAssertGreaterThan(huge.width, 0)
        XCTAssertGreaterThan(huge.height, 0)
    }
}
