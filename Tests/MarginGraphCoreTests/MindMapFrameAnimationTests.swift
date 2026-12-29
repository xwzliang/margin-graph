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

    func testRapidRetargetingMaintainsContinuityWithoutOvershoot() throws {
        let parent = UUID()
        let stationary = UUID()
        let revealed = UUID()
        let stationaryFrame = CGRect(x: 400, y: 20, width: 140, height: 60)
        let from: [UUID: CGRect] = [
            parent: CGRect(x: 0, y: 0, width: 100, height: 40),
            stationary: stationaryFrame
        ]
        let firstTarget: [UUID: CGRect] = [
            parent: CGRect(x: 100, y: 200, width: 200, height: 80),
            stationary: stationaryFrame
        ]

        let midFlight = MindMapFrameInterpolator.interpolate(from: from, to: firstTarget, progress: 0.4)
        assertRectEqual(try XCTUnwrap(midFlight[parent]), CGRect(x: 40, y: 80, width: 140, height: 56))
        XCTAssertEqual(midFlight[stationary], stationaryFrame)

        let secondTarget: [UUID: CGRect] = [
            parent: CGRect(x: 240, y: 40, width: 180, height: 100),
            stationary: stationaryFrame,
            revealed: CGRect(x: 240, y: 160, width: 120, height: 60)
        ]
        let fallback: (UUID) -> CGPoint? = { id in
            id == revealed ? midFlight[parent]?.origin : nil
        }

        let restart = MindMapFrameInterpolator.interpolate(from: midFlight, to: secondTarget, progress: 0.0, fallbackOrigin: fallback)
        assertRectEqual(try XCTUnwrap(restart[parent]), try XCTUnwrap(midFlight[parent]))
        assertRectEqual(try XCTUnwrap(restart[revealed]), CGRect(x: 40, y: 80, width: 120, height: 60))
        XCTAssertEqual(restart[stationary], stationaryFrame)

        let half = MindMapFrameInterpolator.interpolate(from: midFlight, to: secondTarget, progress: 0.5, fallbackOrigin: fallback)
        assertRectEqual(try XCTUnwrap(half[parent]), CGRect(x: 140, y: 60, width: 160, height: 78))
        assertRectEqual(try XCTUnwrap(half[revealed]), CGRect(x: 140, y: 120, width: 120, height: 60))
        XCTAssertEqual(half[stationary], stationaryFrame)

        XCTAssertEqual(
            MindMapFrameInterpolator.interpolate(from: midFlight, to: secondTarget, progress: 1.0, fallbackOrigin: fallback),
            secondTarget
        )
        XCTAssertEqual(
            MindMapFrameInterpolator.interpolate(from: midFlight, to: secondTarget, progress: 1.25, fallbackOrigin: fallback),
            secondTarget
        )
        assertRectEqual(
            try XCTUnwrap(MindMapFrameInterpolator.interpolate(from: midFlight, to: secondTarget, progress: -0.25, fallbackOrigin: fallback)[parent]),
            try XCTUnwrap(midFlight[parent])
        )
    }

    func testConnectorAndFoldedStemTrackInterpolatedFramesAtFirstMidLast() throws {
        let topic = UUID()
        let parent = NoteCard(topicId: topic, title: "Parent", colorIndex: 1)
        let child = NoteCard(topicId: topic, title: "Child", groupNoteId: parent.id, colorIndex: 2)
        var foldedParent = parent
        foldedParent.isFolded = true

        let from: [UUID: CGRect] = [
            parent.id: CGRect(x: 20, y: 40, width: 120, height: 60),
            child.id: CGRect(x: 220, y: 100, width: 140, height: 80)
        ]
        let to: [UUID: CGRect] = [
            parent.id: CGRect(x: 60, y: 120, width: 120, height: 60),
            child.id: CGRect(x: 340, y: 220, width: 140, height: 80)
        ]

        let edge = try XCTUnwrap(
            MindMapBranchGeometry.build(cards: [parent, child], frames: from, visible: [parent.id, child.id]).first
        )
        let stem = try XCTUnwrap(
            MindMapBranchGeometry.build(cards: [foldedParent, child], frames: from, visible: [foldedParent.id]).first
        )

        for progress in [CGFloat(0.0), 0.5, 1.0] {
            let interpolated = MindMapFrameInterpolator.interpolate(from: from, to: to, progress: progress)
            let parentFrame = try XCTUnwrap(interpolated[parent.id])
            let childFrame = try XCTUnwrap(interpolated[child.id])

            let movedEdge = edge.moving(frames: interpolated)
            assertPointEqual(
                try XCTUnwrap(pathStartPoint(movedEdge.path)),
                CGPoint(x: parentFrame.maxX, y: parentFrame.midY)
            )
            assertPointEqual(
                movedEdge.path.currentPoint,
                CGPoint(x: childFrame.minX, y: childFrame.midY)
            )

            let movedStem = stem.moving(frames: interpolated)
            assertPointEqual(
                try XCTUnwrap(pathStartPoint(movedStem.path)),
                CGPoint(x: parentFrame.maxX, y: parentFrame.midY)
            )
            assertPointEqual(
                movedStem.path.currentPoint,
                MindMapBranchGeometry.foldCenter(parentFrame)
            )
        }

        // Resting geometry stays untouched and missing frames keep the prior path.
        assertPointEqual(edge.path.currentPoint, CGPoint(x: 220, y: 140))
        assertPointEqual(stem.path.currentPoint, MindMapBranchGeometry.foldCenter(try XCTUnwrap(from[parent.id])))
        assertPointEqual(edge.moving(frames: [parent.id: try XCTUnwrap(to[parent.id])]).path.currentPoint, edge.path.currentPoint)
    }

    func testBenchmark180NodeInterpolationCost() {
        let nodeCount = MotionTokens.mindMapStructuralAnimationLimit
        let ids = (0..<nodeCount).map { _ in UUID() }
        var from: [UUID: CGRect] = Dictionary(minimumCapacity: nodeCount)
        var to: [UUID: CGRect] = Dictionary(minimumCapacity: nodeCount)
        var parentOrigins: [UUID: CGPoint] = [:]

        for (index, id) in ids.enumerated() {
            let col = CGFloat(index / 60)
            let row = CGFloat(index % 60)
            let base = CGRect(x: col * 280, y: row * 96, width: 220, height: 72)
            let target: CGRect
            if index % 4 == 0 {
                target = base
            } else {
                target = CGRect(x: base.origin.x + 32, y: base.origin.y + 48, width: base.width, height: base.height + 12)
            }
            if index < nodeCount - 6 {
                from[id] = base
            } else {
                parentOrigins[id] = from[ids[max(0, index - 10)]]?.origin
            }
            to[id] = target
        }

        let fallback: (UUID) -> CGPoint? = { parentOrigins[$0] }
        _ = MindMapFrameInterpolator.interpolate(from: from, to: to, progress: 0.25, fallbackOrigin: fallback)

        let frameCount = 60
        let sampleID = ids[nodeCount - 1]
        let clock = ContinuousClock()
        let start = clock.now
        var checksum: CGFloat = 0
        for step in 0..<frameCount {
            let progress = CGFloat(step) / CGFloat(frameCount)
            let interpolated = MindMapFrameInterpolator.interpolate(from: from, to: to, progress: progress, fallbackOrigin: fallback)
            checksum += interpolated[sampleID]?.origin.x ?? 0
        }
        let elapsed = start.duration(to: clock.now)
        let totalMs = Double(elapsed.components.seconds) * 1_000
            + Double(elapsed.components.attoseconds) / 1_000_000_000_000_000
        let avgMs = totalMs / Double(frameCount)
        print("180-node interpolation avg: \(avgMs) ms/frame (\(frameCount) frames, total \(totalMs) ms)")
        XCTAssertTrue(checksum.isFinite)
    }

    func testTallFocusedBranchFoldAndExpandPreserveParentScreenPositionInLockstep() throws {
        let parent = UUID()
        let oldParentFrame = CGRect(x: 40, y: 2570, width: 220, height: 80)
        let collapsedParentFrame = CGRect(x: 40, y: 40, width: 220, height: 80)
        let expandedFrames: [UUID: CGRect] = [parent: oldParentFrame]
        let collapsedFrames: [UUID: CGRect] = [parent: collapsedParentFrame]

        var camera = CanvasViewport(panOffset: .zero, zoomScale: 0.6, viewportSize: CGSize(width: 1000, height: 700))
        camera.center(on: oldParentFrame)
        let screenBefore = camera.canvasToScreen(MindMapBranchGeometry.foldCenter(oldParentFrame))
        let viewRect = CGRect(origin: .zero, size: camera.viewportSize)
        XCTAssertTrue(viewRect.contains(screenBefore))

        // Folding collapses the tall subtree so the parent jumps from y=2570 to y=40.
        let collapsedPan = try XCTUnwrap(
            MindMapCanvasView.anchoredPanOffset(for: parent, from: expandedFrames, to: collapsedFrames, camera: camera)
        )
        for progress in [CGFloat(-0.2), 0.0, 0.25, 0.5, 0.75, 1.0, 1.25] {
            let drawFrames = MindMapFrameInterpolator.interpolate(from: expandedFrames, to: collapsedFrames, progress: progress)
            let drawPan = MindMapCanvasView.interpolatedPanOffset(from: camera.panOffset, to: collapsedPan, progress: progress)
            let drawCamera = CanvasViewport(panOffset: drawPan, zoomScale: camera.zoomScale, viewportSize: camera.viewportSize)
            let drawScreen = drawCamera.canvasToScreen(MindMapBranchGeometry.foldCenter(try XCTUnwrap(drawFrames[parent])))
            assertPointEqual(drawScreen, screenBefore, accuracy: 0.001)
            XCTAssertTrue(viewRect.contains(drawScreen))
        }

        // Expanding again after Fit must also keep the parent pinned at its post-Fit screen position.
        var fitCamera = CanvasViewport(panOffset: .zero, zoomScale: 0.6, viewportSize: CGSize(width: 1000, height: 700))
        fitCamera.zoomToFit(nodes: [collapsedParentFrame])
        let screenAfterFit = fitCamera.canvasToScreen(MindMapBranchGeometry.foldCenter(collapsedParentFrame))
        XCTAssertTrue(viewRect.contains(screenAfterFit))

        let expandedPan = try XCTUnwrap(
            MindMapCanvasView.anchoredPanOffset(for: parent, from: collapsedFrames, to: expandedFrames, camera: fitCamera)
        )
        for progress in [CGFloat(0.0), 0.3, 0.6, 1.0] {
            let drawFrames = MindMapFrameInterpolator.interpolate(from: collapsedFrames, to: expandedFrames, progress: progress)
            let drawPan = MindMapCanvasView.interpolatedPanOffset(from: fitCamera.panOffset, to: expandedPan, progress: progress)
            let drawCamera = CanvasViewport(panOffset: drawPan, zoomScale: fitCamera.zoomScale, viewportSize: fitCamera.viewportSize)
            let drawScreen = drawCamera.canvasToScreen(MindMapBranchGeometry.foldCenter(try XCTUnwrap(drawFrames[parent])))
            assertPointEqual(drawScreen, screenAfterFit, accuracy: 0.001)
            XCTAssertTrue(viewRect.contains(drawScreen))
        }
    }

    func testAnchoredPanRetargetAndZeroDeltaRestoreCamera() throws {
        let anchorA = UUID()
        let anchorB = UUID()
        let f0: [UUID: CGRect] = [
            anchorA: CGRect(x: 40, y: 2000, width: 200, height: 80),
            anchorB: CGRect(x: 320, y: 2100, width: 200, height: 100)
        ]
        let f1: [UUID: CGRect] = [
            anchorA: CGRect(x: 40, y: 40, width: 200, height: 80),
            anchorB: CGRect(x: 320, y: 120, width: 200, height: 100)
        ]
        let startCamera = CanvasViewport(panOffset: CGPoint(x: 120, y: -900), zoomScale: 0.75, viewportSize: CGSize(width: 1000, height: 700))
        let targetPan1 = try XCTUnwrap(MindMapCanvasView.anchoredPanOffset(for: anchorA, from: f0, to: f1, camera: startCamera))

        // Retarget mid-flight at 0.4 while tapping B, whose height also changes slightly.
        let midFrames = MindMapFrameInterpolator.interpolate(from: f0, to: f1, progress: 0.4)
        let midPan = MindMapCanvasView.interpolatedPanOffset(from: startCamera.panOffset, to: targetPan1, progress: 0.4)
        let midCamera = CanvasViewport(panOffset: midPan, zoomScale: startCamera.zoomScale, viewportSize: startCamera.viewportSize)
        let screenB = midCamera.canvasToScreen(MindMapBranchGeometry.foldCenter(try XCTUnwrap(midFrames[anchorB])))

        let f2: [UUID: CGRect] = [
            anchorA: CGRect(x: 40, y: 600, width: 200, height: 80),
            anchorB: CGRect(x: 480, y: 900, width: 200, height: 140)
        ]
        let targetPan2 = try XCTUnwrap(MindMapCanvasView.anchoredPanOffset(for: anchorB, from: midFrames, to: f2, camera: midCamera))
        for progress in [CGFloat(0.0), 0.5, 1.0] {
            let drawFrames = MindMapFrameInterpolator.interpolate(from: midFrames, to: f2, progress: progress)
            let drawPan = MindMapCanvasView.interpolatedPanOffset(from: midPan, to: targetPan2, progress: progress)
            let drawCamera = CanvasViewport(panOffset: drawPan, zoomScale: midCamera.zoomScale, viewportSize: midCamera.viewportSize)
            assertPointEqual(
                drawCamera.canvasToScreen(MindMapBranchGeometry.foldCenter(try XCTUnwrap(drawFrames[anchorB]))),
                screenB,
                accuracy: 0.001
            )
        }

        // Retargeting back to the exact starting frame (zero delta) must return startCamera.panOffset.
        let restored = try XCTUnwrap(MindMapCanvasView.anchoredPanOffset(for: anchorA, from: f0, to: f0, camera: startCamera))
        assertPointEqual(restored, startCamera.panOffset, accuracy: 0.001)

        // Missing anchor returns nil.
        XCTAssertNil(MindMapCanvasView.anchoredPanOffset(for: UUID(), from: f0, to: f1, camera: startCamera))
    }

    private func pathStartPoint(_ path: CGPath) -> CGPoint? {
        var start: CGPoint?
        path.applyWithBlock { element in
            if start == nil && element.pointee.type == .moveToPoint {
                start = element.pointee.points[0]
            }
        }
        return start
    }

    private func assertPointEqual(_ lhs: CGPoint, _ rhs: CGPoint, accuracy: CGFloat = 0.0001) {
        XCTAssertEqual(lhs.x, rhs.x, accuracy: accuracy)
        XCTAssertEqual(lhs.y, rhs.y, accuracy: accuracy)
    }

    private func assertRectEqual(_ lhs: CGRect, _ rhs: CGRect, accuracy: CGFloat = 0.0001) {
        XCTAssertEqual(lhs.origin.x, rhs.origin.x, accuracy: accuracy)
        XCTAssertEqual(lhs.origin.y, rhs.origin.y, accuracy: accuracy)
        XCTAssertEqual(lhs.size.width, rhs.size.width, accuracy: accuracy)
        XCTAssertEqual(lhs.size.height, rhs.size.height, accuracy: accuracy)
    }
}
