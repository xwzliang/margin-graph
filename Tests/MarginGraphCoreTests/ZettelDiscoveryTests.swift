import XCTest
@testable import MarginGraphCore

final class ZettelDiscoveryTests: XCTestCase {
    func testMentionsRespectLinksCitationsAndEdits() throws {
        let db = try Database(inMemory: true)
        var note = ZettelNote(kind: .literature, title: "How swallows navigate the Pacific.", citationKey: "Bird2026")
        note.body = note.title
        try db.saveZettelNote(note)
        note = try XCTUnwrap(db.getZettelNote(id: note.id))
        let source = ZettelNote(kind: .permanent, title: "Flights follow a seasonal pattern",
            body: "🍃 HOW Swallows navigate the Pacific depends on wind.")
        let cited = ZettelNote(kind: .literature, title: "Winds buffet birds during migration", citationKey: "bird2026")
        let linked = ZettelNote(kind: .permanent, title: "A related title about migration", body: note.title + " " + note.orgLink)
        let other = ZettelNote(kind: .permanent, title: "A passage about separate journeys",
            body: ZettelLinkSyntax.orgLink(id: UUID(), label: note.title))
        for n in [source, cited, linked, other] { try db.saveZettelNote(n) }
        let rows = try db.unlinkedMentions(of: note)
        XCTAssertEqual(Set(rows.map(\.id)), [source.id, cited.id])
        let row = try XCTUnwrap(rows.first { $0.id == source.id })
        XCTAssertEqual(row.snippet, source.body)
        var history = ZettelUndoStack()
        history.record(try db.linkMention(row, to: note))
        XCTAssertThrowsError(try db.linkMention(row, to: note))
        let edited = try XCTUnwrap(db.getZettelNote(id: source.id))
        XCTAssertEqual(edited.body, "🍃 [[id:\(note.id)][HOW Swallows navigate the Pacific]] depends on wind.")
        XCTAssertTrue(try db.forwardLinks(forZettelId: source.id).contains { $0.targetId == note.id })
        _ = try history.replay(in: db, forward: false)
        XCTAssertEqual(try db.getZettelNote(id: source.id)?.body, source.body)
        XCTAssertTrue(try db.forwardLinks(forZettelId: source.id).isEmpty)
        _ = try history.replay(in: db, forward: true)
        XCTAssertEqual(try db.getZettelNote(id: source.id), edited)
        let citation = try XCTUnwrap(rows.first { $0.id == cited.id })
        XCTAssertTrue(citation.snippet.contains("Bird2026"))
        _ = try db.linkMention(citation, to: note)
        XCTAssertEqual(try db.getZettelNote(id: cited.id)?.body, note.orgLink)
        XCTAssertTrue(try db.unlinkedMentions(of: note).isEmpty)
    }

    func testStudyMentionsPreserveSourceAndFormattingAndHandleStaleResults() throws {
        let db = try Database(inMemory: true)
        let topic = Topic(title: "Birds")
        try db.insertTopic(topic)
        var target = ZettelNote(kind: .permanent, title: "燕子如何在海上辨别方向")
        try db.saveZettelNote(target, validate: false)
        target = try XCTUnwrap(db.getZettelNote(id: target.id))
        var card = NoteCard(topicId: topic.id, title: "Notes", highlightText: "问题：\(target.title)？", notesText: "Reflections")
        card.richComments = [RichNoteComment(text: card.notesText, rtf: Data([1,2,3]))]
        try db.insertCard(card)
        let linked = NoteCard(topicId: topic.id, title: "Other", notesText: target.orgLink)
        try db.insertCard(linked)
        let rows = try db.unlinkedMentions(of: target)
        XCTAssertEqual(rows.map(\.id), [card.id])
        let row = try XCTUnwrap(rows.first)
        XCTAssertTrue(row.study)
        XCTAssertTrue(row.snippet.contains(target.title))
        let change = try db.linkMention(row, to: target)
        let saved = try XCTUnwrap(db.getCard(id: card.id))
        XCTAssertEqual(saved.highlightText, card.highlightText)
        XCTAssertEqual(saved.richComments, card.richComments)
        XCTAssertEqual(saved.notesText, "Reflections\n\n" + target.orgLink)
        XCTAssertTrue(try db.unlinkedMentions(of: target).isEmpty)
        try change.replay(in: db, forward: false)
        XCTAssertEqual(try db.getCard(id: card.id)?.notesText, card.notesText)
        try change.replay(in: db, forward: true)
        XCTAssertEqual(try db.getCard(id: card.id), saved)
        card.updatedAt = Date().addingTimeInterval(10)
        card.notesText = "Changed in Study"
        try db.updateCard(card)
        XCTAssertThrowsError(try db.linkMention(row, to: target))
        XCTAssertEqual(try db.getCard(id: card.id)?.notesText, card.notesText)
    }

    func testMentionLookupAcrossTenThousandCards() async throws {
        let db = try Database(inMemory: true)
        let topic = Topic(title: "Notes")
        try db.insertTopic(topic)
        let target = ZettelNote(kind: .permanent, title: "Seasons shape the migration of swallows")
        try db.saveZettelNote(target)
        try db.execute("""
            WITH RECURSIVE n(i) AS (VALUES(0) UNION ALL SELECT i+1 FROM n WHERE i<9999)
            INSERT INTO cards(id,topic_id,title,highlight_text,notes_text,mind_links,is_folded,start_page,color_index,tags,created_at,updated_at)
            SELECT printf('20000000-0000-4000-8000-%012d',i),'\(topic.id)','Entry '||i,
                'Record '||i,CASE WHEN i%1000=0 THEN '\(target.title)' ELSE '' END,'[]',0,i,0,'[]',i,i FROM n;
            """)
        let start = ContinuousClock.now
        let rows = try await db.zettelRead { try $0.unlinkedMentions(of: target) }
        let elapsed = start.duration(to: .now)
        print("10,000-card unlinked mentions", elapsed)
        XCTAssertEqual(rows.count, 10)
        XCTAssertLessThan(elapsed, .milliseconds(500))
    }

    func testLocalGraphIncludesIncomingOutgoingCyclesAndIsolates() {
        let nodes = (0..<6).map { ZettelGraphNode(id: UUID(), label: String($0), kind: .permanent,
            group: 1, citationKey: nil, source: nil) }
        let edges = [(0,1),(2,0),(1,2),(1,3),(3,4)].map { ZettelGraphEdge(source: nodes[$0.0].id, target: nodes[$0.1].id) }
        let graph = ZettelGraphData(nodes: nodes, links: edges)
        let index = ZettelNeighborhood(graph)
        let one = index.data(around: nodes[0].id, hops: 1)
        XCTAssertEqual(one.nodes, Array(nodes.prefix(3)))
        XCTAssertEqual(one.links, Array(edges.prefix(3)))
        XCTAssertEqual(index.data(around: nodes[0].id, hops: 2).nodes, Array(nodes.prefix(4)))
        XCTAssertEqual(index.data(around: nodes[5].id, hops: 2).nodes, [nodes[5]])
        XCTAssertEqual(index.data(around: nodes[2].id, hops: 0), graph)
        XCTAssertEqual(index.data(around: UUID(), hops: 1), graph)
    }
}
