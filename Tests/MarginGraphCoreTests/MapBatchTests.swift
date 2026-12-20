import XCTest
@testable import MarginGraphCore

final class MapBatchTests: XCTestCase {
    private func sample() throws -> (Database, [NoteCard]) {
        let db = try Database(inMemory: true)
        let topic = Topic(title: "Research")
        try db.insertTopic(topic)
        let a = NoteCard(topicId: topic.id, title: "Observation", tags: ["test"])
        let b = NoteCard(topicId: topic.id, title: "Evidence", groupNoteId: a.id)
        let c = NoteCard(topicId: topic.id, title: "Counterexample")
        for card in [a, b, c] { try db.insertCard(card) }
        return (db, try [a, b, c].map { try XCTUnwrap(db.getCard(id: $0.id)) })
    }

    func testFocusUnfoldsOnlyTheRepairedSubtreeAndDiscardsPins() throws {
        let (_, original) = try sample()
        var cards = original
        cards[1].isFolded = true
        for i in 0..<18 {
            cards.append(NoteCard(topicId: original[0].topicId, title: "Reason \(i)",
                                  groupNoteId: cards[1].id, mindPos: .zero))
        }
        let focus = try XCTUnwrap(MapFocus(cards[1].id, in: cards))
        XCTAssertEqual(focus.path.map(\.id), [cards[0].id, cards[1].id])
        XCTAssertEqual(focus.cards.count, 19)
        XCTAssertTrue(focus.cards.allSatisfy { !$0.isFolded && $0.mindPos == nil })
        XCTAssertNil(focus.cards.first?.groupNoteId)
        XCTAssertTrue(cards[1].isFolded)
        let layout = TreeLayout.layout(cards: focus.cards)
        XCTAssertEqual(layout.frames.count, 19)
        for (id, frame) in layout.frames {
            XCTAssertFalse(layout.frames.contains { $0.key != id && $0.value.intersects(frame) })
        }
        cards[0].groupNoteId = cards[1].id
        XCTAssertNotNil(MapFocus(cards[1].id, in: cards))
        XCTAssertNil(MapFocus(UUID(), in: cards))
    }

    func testLinkRoundTripUndoAndLabelClearance() throws {
        let (db, cards) = try sample()
        let pair = [cards[0], cards[2]]
        let a = pair[0].id, b = pair[1].id, topic = pair[0].topicId
        let link = CardLink(topicId: topic, sourceCardId: a, targetCardId: b, label: "Supports",
                            isBidirectional: true, stroke: .solid)
        let creation = try db.mapBatch(.link(nil, link), cards: pair, layer: nil)
        XCTAssertEqual(try db.linksForTopic(id: topic), [link])
        XCTAssertEqual(try JSONDecoder().decode(CardLink.self, from: JSONEncoder().encode(link)), link)
        var reverse = CardLink(id: link.id, topicId: topic, sourceCardId: b, targetCardId: a, label: "Explains")
        XCTAssertNil(try JSONDecoder().decode(CardLink.self, from: JSONEncoder().encode(reverse)).stroke)
        reverse.stroke = .dashed
        let edit = try db.mapBatch(.link(link, reverse), cards: pair, layer: nil)
        XCTAssertThrowsError(try creation.replay(in: db, forward: false))
        XCTAssertEqual(try db.linksForTopic(id: topic), [reverse])
        try edit.replay(in: db, forward: false)
        try creation.replay(in: db, forward: false)
        XCTAssertTrue(try db.linksForTopic(id: topic).isEmpty)
        try creation.replay(in: db, forward: true)
        try edit.replay(in: db, forward: true)
        XCTAssertEqual(try db.linksForTopic(id: topic), [reverse])
        let frames = [a: CGRect(x: 0, y: 0, width: 180, height: 100),
                      b: CGRect(x: 520, y: 0, width: 180, height: 100),
                      cards[1].id: CGRect(x: 240, y: -50, width: 220, height: 220)]
        let geometry = try XCTUnwrap(ReferenceLinkGeometry.paths(links: [reverse], frames: frames)[reverse.id])
        let pill = try XCTUnwrap(geometry.pill)
        XCTAssertFalse(frames.values.contains { $0.intersects(pill) })
        XCTAssertTrue(geometry.path.boundingBoxOfPath.intersects(pill))
        XCTAssertFalse(geometry.arrow.boundingBox.intersects(frames[a]!))
        XCTAssertEqual(geometry.stroke, .dashed)
        XCTAssertEqual(geometry.label, reverse.label)
    }

    func testUpgradeAndDeferredIndexBothSupportStyledLinks() throws {
        for version in [27, 28] {
            let (db, cards) = try sample()
            let link = CardLink(topicId: cards[0].topicId, sourceCardId: cards[0].id, targetCardId: cards[1].id)
            try db.insertLink(link)
            try db.execute("ALTER TABLE card_links DROP COLUMN stroke; PRAGMA user_version=\(version)")
            XCTAssertEqual(try db.initializeSchema(deferCatalogIndex: true), version == 27)
            XCTAssertEqual(try db.linksForTopic(id: link.topicId), [link])
            var styled = link
            styled.stroke = .solid
            try db.insertLink(styled)
            try db.initializeSchema()
            XCTAssertEqual(try db.linksForTopic(id: link.topicId), [styled])
        }
    }

    func testWholeNotebookGroupSurvivesSyntheticRootFilter() throws {
        let (db, cards) = try sample()
        let change = try db.mapBatch(.group("We compare several sources of evidence"), cards: cards, layer: nil)
        let notebook = try db.cardsForTopic(id: cards[0].topicId)
        XCTAssertEqual(NoteCard.filterMarginNoteDocumentRootCard(from: notebook).count, 4)
        try change.replay(in: db, forward: false)
        XCTAssertEqual(try db.cardsForTopic(id: cards[0].topicId).count, 3)
    }

    func testGroupPreservesSubtreeAndLayerAndReplays() throws {
        let (db, cards) = try sample()
        let anchor = NoteCard(topicId: cards[0].topicId, title: "Child Map 1", mindLinks: [cards[0].id, cards[2].id])
        try db.insertCard(anchor)
        let change = try db.mapBatch(.group("We compare several sources of evidence"), cards: cards, layer: anchor.id)
        let group = try XCTUnwrap(db.getCard(id: cards[0].id)?.groupNoteId)
        XCTAssertEqual(try db.getCard(id: anchor.id)?.mindLinks, [group])
        XCTAssertEqual(try db.getCard(id: cards[2].id)?.groupNoteId, group)
        XCTAssertEqual(try db.getCard(id: cards[1].id)?.groupNoteId, cards[0].id)
        try change.replay(in: db, forward: false)
        XCTAssertNil(try db.getCard(id: group))
        XCTAssertEqual(try db.getCard(id: anchor.id)?.mindLinks, anchor.mindLinks)
        try change.replay(in: db, forward: true)
        XCTAssertEqual(try db.getCard(id: cards[0].id)?.groupNoteId, group)
        let another = NoteCard(topicId: anchor.topicId, title: "Other", groupNoteId: group)
        try db.insertCard(another)
        XCTAssertThrowsError(try change.replay(in: db, forward: false))
        XCTAssertEqual(try db.getCard(id: cards[2].id)?.groupNoteId, group)
    }

    func testBatchTagsAndColorConflictRollback() throws {
        let (db, cards) = try sample()
        let tag = try db.mapBatch(.tag("test, Rain, rain"), cards: cards, layer: nil)
        XCTAssertEqual(try db.getCard(id: cards[1].id)?.tags, ["test", "Rain"])
        XCTAssertThrowsError(try db.mapBatch(.color(3), cards: cards, layer: nil))
        try tag.replay(in: db, forward: false)
        let color = try db.mapBatch(.color(3), cards: cards, layer: nil)
        try color.replay(in: db, forward: false)
        try color.replay(in: db, forward: true)
        var first = try XCTUnwrap(db.getCard(id: cards[0].id))
        first.notesText = "Changed in another window"
        try db.updateCard(first)
        XCTAssertThrowsError(try color.replay(in: db, forward: false))
        XCTAssertEqual(try db.getCard(id: cards[2].id)?.colorIndex, 3)
        XCTAssertEqual(try db.getCard(id: first.id)?.notesText, first.notesText)
    }

    func testDeckPreservesEarlierScheduleAndDistillLinksInOrder() throws {
        let (db, cards) = try sample()
        try db.insertReviewItem(ReviewItem(cardId: cards[0].id, repetitions: 9))
        let deck = try db.mapBatch(.deck(nil, "Rain"), cards: cards, layer: nil)
        let id = try XCTUnwrap(deck.createdDeck?.id)
        XCTAssertEqual(try db.reviewDeckMembers(id), Set(cards.map(\.id)))
        try deck.replay(in: db, forward: false)
        XCTAssertNil(try db.getDeck(id: id))
        XCTAssertNil(try db.reviewItem(cardId: cards[1].id))
        XCTAssertEqual(try db.reviewItem(cardId: cards[0].id)?.repetitions, 9)
        try deck.replay(in: db, forward: true)
        XCTAssertEqual(try db.reviewDeckMembers(id), Set(cards.map(\.id)))
        let other = try db.createDeck(title: "Existing")
        let add = try db.mapBatch(.deck(other.id, ""), cards: cards, layer: nil)
        try add.replay(in: db, forward: false)
        XCTAssertNotNil(try db.getDeck(id: other.id))
        let change = try db.mapBatch(.distill("Clouds help us predict the rain", "Study"), cards: cards, layer: nil)
        let note = try XCTUnwrap(db.zettelNotes(kind: .permanent).first)
        XCTAssertEqual(ZettelLinkSyntax.references(in: note.body).compactMap(\.targetId), cards.map(\.id))
        try change.replay(in: db, forward: false)
        XCTAssertNil(try db.getZettelNote(id: note.id))
        try change.replay(in: db, forward: true)
        XCTAssertEqual(try db.getZettelNote(id: note.id), note)
    }
}
