import XCTest
@testable import MarginGraphCore

final class MotionTokensTests: XCTestCase {
    func testStructuralAnimationCutoffRespectsNodeLimitAndReduceMotion() {
        XCTAssertTrue(MotionTokens.shouldAnimateStructure(visibleCardCount: 0, reduceMotion: false))
        XCTAssertTrue(MotionTokens.shouldAnimateStructure(
            visibleCardCount: MotionTokens.mindMapStructuralAnimationLimit,
            reduceMotion: false
        ))
        XCTAssertFalse(MotionTokens.shouldAnimateStructure(
            visibleCardCount: MotionTokens.mindMapStructuralAnimationLimit + 1,
            reduceMotion: false
        ))
        XCTAssertFalse(MotionTokens.shouldAnimateStructure(visibleCardCount: 1, reduceMotion: true))
    }

    func testAnimationResolutionHonorsReduceMotion() {
        XCTAssertNotNil(MotionTokens.animation(MotionTokens.camera, reduceMotion: false))
        XCTAssertNil(MotionTokens.animation(MotionTokens.camera, reduceMotion: true))
        XCTAssertNil(MotionTokens.animation(MotionTokens.structure, reduceMotion: true))
        XCTAssertNotNil(MotionTokens.animation(
            MotionTokens.popover,
            reduceMotion: true,
            fallback: MotionTokens.reduceMotionCrossfade
        ))
    }

    func testWithMotionReturnsValueAndPropagatesErrorsAcrossReduceMotionModes() {
        struct SampleError: Error, Equatable {}

        XCTAssertEqual(MotionTokens.withMotion(MotionTokens.camera, reduceMotion: false) { 7 }, 7)
        XCTAssertEqual(MotionTokens.withMotion(MotionTokens.structure, reduceMotion: true) { 9 }, 9)
        XCTAssertEqual(
            MotionTokens.withMotion(
                MotionTokens.popover,
                reduceMotion: true,
                fallback: MotionTokens.reduceMotionCrossfade
            ) { 11 },
            11
        )
        XCTAssertThrowsError(
            try MotionTokens.withMotion(MotionTokens.structure, reduceMotion: true) {
                throw SampleError()
            }
        ) { error in
            XCTAssertEqual(error as? SampleError, SampleError())
        }
    }

    func testPopoverAnchorUnitPointClampsWithinUnitBounds() {
        let left = MotionTokens.popoverAnchorUnitPoint(arrowX: -40, width: 200, pointsDown: false)
        XCTAssertEqual(left.x, 0, accuracy: 0.0001)
        XCTAssertEqual(left.y, 0, accuracy: 0.0001)

        let center = MotionTokens.popoverAnchorUnitPoint(arrowX: 100, width: 200, pointsDown: true)
        XCTAssertEqual(center.x, 0.5, accuracy: 0.0001)
        XCTAssertEqual(center.y, 1, accuracy: 0.0001)

        let right = MotionTokens.popoverAnchorUnitPoint(arrowX: 320, width: 200, pointsDown: false)
        XCTAssertEqual(right.x, 1, accuracy: 0.0001)
        XCTAssertEqual(right.y, 0, accuracy: 0.0001)

        let zeroWidth = MotionTokens.popoverAnchorUnitPoint(arrowX: 10, width: 0, pointsDown: true)
        XCTAssertEqual(zeroWidth.x, 1, accuracy: 0.0001)
        XCTAssertEqual(zeroWidth.y, 1, accuracy: 0.0001)

        let negativeWidth = MotionTokens.popoverAnchorUnitPoint(arrowX: 10, width: -50, pointsDown: false)
        XCTAssertEqual(negativeWidth.x, 1, accuracy: 0.0001)
        XCTAssertEqual(negativeWidth.y, 0, accuracy: 0.0001)
    }
}
