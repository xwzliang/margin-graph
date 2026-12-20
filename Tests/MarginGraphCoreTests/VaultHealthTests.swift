import XCTest
@testable import MarginGraphCore

final class VaultHealthTests: XCTestCase {
    func testLinksAcrossKindsAndStudyOnlyCountDistinctValidSources() async throws {
        let db = try Database(inMemory: true)
        let topic = Topic(title: "Survey")
        try db.insertTopic(topic)
        let note = ZettelNote(kind: .permanent, title: "Flowers respond to the rain")
        let card = NoteCard(topicId: topic.id, notesText: "\(note.orgLink) and \(note.orgLink)")
        try db.insertCard(card)
        let source = ZettelNote(kind: .permanent, title: "A field trip in April", body: "[[id:\(card.id)]]")
        let distilled = ZettelNote(kind: .literature, title: "Records from our first expedition",
                                   body: note.orgLink, sourceCardId: card.id)
        let old = ZettelNote(kind: .permanent, title: "Afternoon rain in the south", tags: ["#flora"],
                             citationKey: "trip2025", createdAt: Date(timeIntervalSince1970: 1))
        let tag = ZettelNote(kind: .literature, title: "A list of flowering plants", tags: ["Flora"])
        let cite = ZettelNote(kind: .literature, title: "The camp stood beside water", citationKey: "Trip2025")
        for item in [old, source, note, distilled, tag, cite] { try db.saveZettelNote(item) }
        let report = try await db.zettelRead { try $0.vaultHealth() }
        XCTAssertEqual(report.hubs.map(\.id), [note.id])
        XCTAssertEqual(report.hubs.first?.count, 2)
        XCTAssertTrue(report.broken.isEmpty)
        XCTAssertEqual(report.orphans.map(\.id), [old.id])
        XCTAssertEqual(report.orphans.first?.suggestions.map(\.id), [cite.id, tag.id, note.id])
        XCTAssertEqual(report.days.count, 14)
        XCTAssertEqual(report.days.last?.created, 5)
        XCTAssertEqual(report.days.last?.distilled, 1)
    }

    func testBrokenNoteLinksKeepUnicodeLabelsAndRejectReappearingTargets() throws {
        let db = try Database(inMemory: true)
        let missing = UUID()
        let target = ZettelNote(kind: .permanent, title: "The first snow arrived early")
        let note = ZettelNote(kind: .literature, title: "A report from the north",
            body: "🌱 [[id:\(missing)][大雪]] and [[id:\(missing)]]", excerpt: "[[id:\(missing)][snow]]")
        try db.saveZettelNote(note)
        try db.saveZettelNote(target)
        let report = try db.vaultHealth()
        XCTAssertEqual(report.broken.count, 1)
        let broken = try XCTUnwrap(report.broken.first)
        let choice = InlineChoice(title: target.title, detail: "", target: target.id)
        let change = try db.repairLink(broken, with: choice)
        XCTAssertEqual(try db.getZettelNote(id: note.id)?.body, "🌱 [[id:\(target.id)][大雪]] and \(target.orgLink)")
        XCTAssertTrue(try db.vaultHealth().broken.isEmpty)
        XCTAssertThrowsError(try db.repairLink(broken, with: nil))
        try change.replay(in: db, forward: false)
        let strip = try db.repairLink(broken, with: nil)
        XCTAssertEqual(try db.getZettelNote(id: note.id)?.body, "🌱 大雪 and ")
        XCTAssertEqual(try db.getZettelNote(id: note.id)?.excerpt, "snow")
        try strip.replay(in: db, forward: false)
        try db.saveZettelNote(ZettelNote(id: missing, kind: .fleeting, body: "Recovered"))
        XCTAssertThrowsError(try db.repairLink(broken, with: nil))
        XCTAssertEqual(try db.getZettelNote(id: note.id)?.body, note.body)
    }

    func testStudyBrokenLinkUndoRestoresCommentAndExcerpt() throws {
        let db = try Database(inMemory: true)
        let topic = Topic(title: "Survey")
        try db.insertTopic(topic)
        let token = "[[id:\(UUID())][field notes]]"
        let card = NoteCard(topicId: topic.id, highlightText: token, notesText: "Look at " + token)
        try db.insertCard(card)
        let broken = try XCTUnwrap(db.vaultHealth().broken.first)
        XCTAssertTrue(broken.study)
        let change = try db.repairLink(broken, with: nil)
        XCTAssertEqual(try db.getCard(id: card.id)?.notesText, "Look at field notes")
        XCTAssertEqual(try db.getCard(id: card.id)?.highlightText, "field notes")
        try change.replay(in: db, forward: false)
        XCTAssertEqual(try db.getCard(id: card.id)?.notesText, card.notesText)
        try change.replay(in: db, forward: true)
        XCTAssertTrue(try db.vaultHealth().broken.isEmpty)
    }
}
