import XCTest
import CoreGraphics
@testable import MarginGraphCore

final class ReferenceLinkGeometryTests: XCTestCase {
    func testOverlappingReferencesUseSeparateLanesAndVisibleDestinationArrows() throws {
        let topic = UUID(), a = UUID(), b = UUID(), c = UUID()
        let frames = [a: CGRect(x: 0, y: 0, width: 100, height: 60),
                      b: CGRect(x: 250, y: 0, width: 100, height: 60),
                      c: CGRect(x: 500, y: 0, width: 100, height: 60)]
        let first = CardLink(topicId: topic, sourceCardId: a, targetCardId: c)
        let second = CardLink(topicId: topic, sourceCardId: b, targetCardId: c)
        let one = try XCTUnwrap(ReferenceLinkGeometry.make(link: first, links: [first, second], frames: frames))
        let two = try XCTUnwrap(ReferenceLinkGeometry.make(link: second, links: [first, second], frames: frames))
        XCTAssertNotEqual(one.path.boundingBox.midY, two.path.boundingBox.midY)
        XCTAssertEqual(one.path.currentPoint, CGPoint(x: 550, y: 30))
        XCTAssertFalse(frames[c]!.intersects(one.arrow.boundingBox))
        XCTAssertFalse(frames[c]!.intersects(two.arrow.boundingBox))
    }
    func testSingleReferenceIsStraightAndArrowFollowsReverseDirection() throws {
        let a = UUID(), b = UUID()
        let frames = [a: CGRect(x: 0, y: 0, width: 100, height: 60), b: CGRect(x: 500, y: 0, width: 100, height: 60)]
        let link = CardLink(topicId: UUID(), sourceCardId: b, targetCardId: a)
        let geometry = try XCTUnwrap(ReferenceLinkGeometry.make(link: link, links: [link], frames: frames))
        XCTAssertEqual(geometry.path.boundingBox.height, 0)
        XCTAssertGreaterThan(geometry.arrow.boundingBox.minX, frames[a]!.maxX)
    }
    func testTwoWayReferenceDrawsBothHeadsAndReplacesDuplicateInlineLinks() throws {
        let a = UUID(), b = UUID(), topic = UUID()
        let link = CardLink(topicId: topic, sourceCardId: a, targetCardId: b, isBidirectional: true)
        let text = CardLink(topicId: topic, sourceCardId: b, targetCardId: a)
        let frames = [a: CGRect(x: 0, y: 0, width: 220, height: 60),
                      b: CGRect(x: 0, y: 180, width: 220, height: 60)]
        let links = ReferenceLinkGeometry.displayed(explicit: [link], text: [text], selected: a)
        XCTAssertEqual(links, [link])
        let geometry = try XCTUnwrap(ReferenceLinkGeometry.paths(links: links, frames: frames)[link.id])
        var tips: [CGPoint] = []
        geometry.arrow.applyWithBlock { element in
            if element.pointee.type == .moveToPoint { tips.append(element.pointee.points[0]) }
        }
        XCTAssertEqual(tips.count, 2)
        XCTAssertEqual(tips.map(\.y).sorted(), [67, 173])
    }

    func testDenseReferencesFollowSelectionWhileTextLinksStayVisible() {
        let topic = UUID()
        let links = (0..<16).map { _ in CardLink(topicId: topic, sourceCardId: UUID(), targetCardId: UUID()) }
        let text = CardLink(topicId: topic, sourceCardId: UUID(), targetCardId: UUID())
        XCTAssertEqual(ReferenceLinkGeometry.displayed(explicit: links, text: [text], selected: nil), [text])
        XCTAssertEqual(ReferenceLinkGeometry.displayed(explicit: links, text: [text], selected: links[0].targetCardId),
                       [links[0], text])
    }

}
