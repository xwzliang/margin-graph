import XCTest
@testable import MarginGraphCore

final class ZettelBatchTests: XCTestCase {
    private func fixture(_ db: Database) throws -> [ZettelListItem] {
        let first = ZettelNote(kind: .permanent, title: "The earliest reports mention sea birds", body: "Seagulls")
        let last = ZettelNote(kind: .literature, title: "候鸟沿着海岸迁徙", body: first.orgLink)
        return try [first, last].map { note in
            try db.saveZettelNote(note)
            return .note(try XCTUnwrap(db.getZettelNote(id: note.id)))
        }
    }

    @MainActor func testSwipeUndoCannotRevertNewerWork() throws {
        let db = try Database(inMemory: true)
        let items = try fixture(db)
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let store = try ZettelWorkspaceStore(database: db, media: MediaStorage(directoryURL: root))
        try store.performBatch(.delete, items: [items[0]])
        let deletion = store.undoRevision
        XCTAssertNil(try db.getZettelNote(id: items[0].note.id))
        try store.performBatch(.tag("bookmark", remove: false), items: [items[1]])
        let mark = store.undoRevision
        store.undo(ifCurrent: deletion)
        XCTAssertEqual(try db.getZettelNote(id: items[1].note.id)?.tags, ["bookmark"])
        store.undo(ifCurrent: mark)
        XCTAssertEqual(try db.getZettelNote(id: items[1].note.id)?.tags, [])
        store.undo(ifCurrent: mark)
        XCTAssertNil(try db.getZettelNote(id: items[0].note.id))
        store.undo()
        XCTAssertEqual(try db.getZettelNote(id: items[0].note.id), items[0].note)
    }

    func testRangesAndSynthesisPreserveVisibleOrder() throws {
        var selection = NoteSelection()
        let visible = ["a", "b", "c", "d"]
        selection.select("a", range: true, visible: visible, current: "c")
        XCTAssertEqual(selection.ids, ["a", "b", "c"])
        selection.select("b", range: false, visible: visible, current: nil)
        XCTAssertEqual(selection.ids, ["a", "c"])
        selection.select("d", range: true, visible: visible, current: nil)
        XCTAssertEqual(selection.ids, Set(visible))
        let items = try fixture(Database(inMemory: true))
        let note = NoteBatch.synthesis(items)
        XCTAssertEqual(note.kind, .permanent)
        XCTAssertEqual(note.body, items.map { "- [[id:\($0.note.id)]] — \($0.note.title)" }.joined(separator: "\n"))
    }

    func testFTSAndTagBatchAtomicOnWriteAndReplayFailures() throws {
        let db = try Database(inMemory: true)
        let items = try fixture(db)
        let tag = "Seabirdwatch"
        let action = NoteBatch.tag("#\(tag), #seabirdwatch, 海鸟", remove: false)
        try db.execute("""
            CREATE TRIGGER stop_tag BEFORE UPDATE ON zettel_notes WHEN old.id='\(items[1].note.id)'
              BEGIN SELECT RAISE(ABORT, 'stop'); END
            """)
        XCTAssertThrowsError(try db.batch(action, items: items))
        XCTAssertTrue(try db.searchZettelNotes(query: tag).isEmpty)
        try db.execute("DROP TRIGGER stop_tag")
        let change = try db.batch(action, items: items)
        var history = ZettelUndoStack()
        history.record(change)
        XCTAssertEqual(try db.searchZettelNotes(query: tag).count, 2)
        let updated = try items.map { item in
            ZettelListItem.note(try XCTUnwrap(db.getZettelNote(id: item.note.id)))
        }
        XCTAssertEqual(updated[0].note.tags, [tag, "海鸟"])
        let removal = try db.batch(.tag("seabirdwatch", remove: true), items: updated)
        XCTAssertTrue(try db.searchZettelNotes(query: tag).isEmpty)
        try removal.replay(in: db, forward: false)
        _ = try history.replay(in: db, forward: false)
        XCTAssertTrue(try db.searchZettelNotes(query: tag).isEmpty)
        _ = try history.replay(in: db, forward: true)
        var other = updated[0].note
        other.body = "Concurrent change"
        try db.saveZettelNote(other)
        XCTAssertThrowsError(try history.replay(in: db, forward: false))
        XCTAssertEqual(try db.searchZettelNotes(query: tag).count, 2)
        XCTAssertEqual(history.undo.count, 1)
        XCTAssertEqual(try db.getZettelNote(id: other.id)?.body, other.body)
    }

    func testReviewEnrollmentProjectAndDeleteRestoreSchedulesAndOutline() throws {
        let db = try Database(inMemory: true)
        let items = try fixture(db)
        let ids = items.map { $0.note.id }
        try db.enrollZettel(ids[0])
        let original = try db.zettelReviews()
        let enroll = try db.batch(.review, items: items)
        XCTAssertEqual(try db.zettelReviews().count, 2)
        try enroll.replay(in: db, forward: false)
        XCTAssertEqual(try db.zettelReviews(), original)
        try enroll.replay(in: db, forward: true)
        let schedules = Set(try db.zettelReviews().map(\.cardId))
        XCTAssertEqual(schedules, Set(ids))

        let project = ZettelProject(name: "Draft")
        try db.saveZettelProject(project)
        func read() throws -> ZettelProject { try XCTUnwrap(db.getZettelProject(id: project.id)) }
        let add = try db.batch(.project(read()), items: items)
        XCTAssertEqual(try db.outlineNotes(read()).map(\.id), ids)
        try add.replay(in: db, forward: false)
        XCTAssertNil(try read().outline)
        try add.replay(in: db, forward: true)
        let deletion = try db.batch(.delete, items: items)
        XCTAssertTrue(try db.zettelReviews().isEmpty)
        XCTAssertTrue(try db.outlineNotes(read()).isEmpty)
        try deletion.replay(in: db, forward: false)
        XCTAssertEqual(try db.outlineNotes(read()).map(\.id), ids)
        XCTAssertEqual(try db.zettelReviews(id: ids[0]), original)
        XCTAssertEqual(try db.forwardLinks(forZettelId: ids[1]).first?.targetId, ids[0])
        try deletion.replay(in: db, forward: true)
        XCTAssertTrue(try db.searchZettelNotes(query: "Seagulls").isEmpty)
    }

    func testMergePreservesMediaAndRewritesIncomingVaultLinks() throws {
        let db = try Database(inMemory: true)
        let target = try fixture(db)[0].note
        let first = ZettelNote(kind: .fleeting, body: "Earliest", tags: ["sea"], createdAt: Date(timeIntervalSince1970: 12))
        let second = ZettelNote(kind: .fleeting, body: "Later [[file:media/tern.png]] \(target.orgLink)",
                                tags: ["Sea", "bird"], createdAt: Date(timeIntervalSince1970: 22))
        var external = target
        external.body = "See \(second.orgLink)"
        for note in [first, second, external] { try db.saveZettelNote(note) }
        let merge = try db.batch(.merge, items: [.note(second), .note(first)])
        let merged = try XCTUnwrap(db.getZettelNote(id: first.id))
        XCTAssertEqual(merged.body, "Earliest\n\n" + second.body)
        XCTAssertEqual(merged.tags, ["sea", "bird"])
        XCTAssertNil(try db.getZettelNote(id: second.id))
        XCTAssertTrue(try XCTUnwrap(db.getZettelNote(id: target.id)).body.contains(first.id.uuidString))
        try merge.replay(in: db, forward: false)
        XCTAssertEqual(try db.getZettelNote(id: first.id), first)
        XCTAssertEqual(try db.getZettelNote(id: second.id), second)
        XCTAssertEqual(try db.getZettelNote(id: target.id)?.body, external.body)
        try merge.replay(in: db, forward: true)
        XCTAssertEqual(try db.getZettelNote(id: first.id), merged)
    }

    func testMixedDeletionReplaysParentChildAndZettelAsOne() throws {
        let db = try Database(inMemory: true)
        let notes = try fixture(db)
        let topic = Topic(title: "Study")
        try db.insertTopic(topic)
        let parent = NoteCard(topicId: topic.id, title: "Parent")
        var child = NoteCard(topicId: topic.id, title: "Child")
        child.groupNoteId = parent.id
        for card in [parent, child] { try db.insertCard(card) }
        let items = try [parent, child].map { card in
            ZettelListItem.study(try XCTUnwrap(db.studyItems(ids: [card.id.uuidString]).first))
        } + notes
        let tag = try db.batch(.tag("mixed", remove: false), items: items)
        XCTAssertEqual(try db.getCard(id: child.id)?.tags, ["mixed"])
        try tag.replay(in: db, forward: false)
        let change = try db.batch(.delete, items: items)
        XCTAssertNil(try db.getCard(id: child.id))
        try change.replay(in: db, forward: false)
        XCTAssertEqual(try db.getCard(id: child.id)?.groupNoteId, parent.id)
        XCTAssertNotNil(try db.getZettelNote(id: notes[0].note.id))
        try change.replay(in: db, forward: true)
        XCTAssertNil(try db.getCard(id: parent.id))
    }
}
