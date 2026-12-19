import XCTest
#if os(iOS)
@testable import MarginGraph
#else
@testable import MarginGraphCore
#endif

final class ZettelStudyBridgeTests: XCTestCase {
    private let abstract = "Reading closely reveals hidden assumptions"

    func testDistillPDFAndMedia() throws {
        let db = try Database(inMemory: true)
        let topic = Topic(title: "Reading")
        let doc = Document(title: "Source", filePath: "source.pdf", md5: "source", totalPages: 12)
        try db.insertTopic(topic)
        try db.insertDocument(doc)
        let file = URL(fileURLWithPath: "/sample.bib")
        try db.saveReferenceStudyLink(.init(topicID: topic.id), bibliography: file, key: "notebook")
        try db.saveReferenceStudyLink(.init(topicID: topic.id, bookMD5: doc.md5), bibliography: file, key: "sourceKey")
        var card = NoteCard(topicId: topic.id, title: " \n", notesText: "Comment", startPage: 0, endPage: 3,
                            tags: ["read"], excerptSegments: [.init(text: "one"), .init(text: "two")])
        let draft = try ZettelStudyBridge.distillLiteratureDraft(from: card, database: db, document: doc)
        XCTAssertEqual(draft.kind, .literature)
        XCTAssertEqual(draft.title, "")
        XCTAssertEqual(draft.excerpt, "one\ntwo")
        XCTAssertEqual(draft.body, card.notesText)
        XCTAssertEqual(draft.tags, card.tags)
        XCTAssertEqual(draft.sourceCardId, card.id)
        XCTAssertEqual(draft.sourceBookMD5, doc.md5)
        XCTAssertEqual(draft.citationKey, "sourceKey")
        XCTAssertEqual(draft.pageOrLocation, "pp. 1–4")
        card.title = abstract
        card.highlightText = "Original"
        card.bookMD5 = "other"
        card.endPage = nil
        let single = try ZettelStudyBridge.distillLiteratureDraft(from: card, database: db, document: doc)
        XCTAssertEqual(single.pageOrLocation, "p. 1")
        XCTAssertEqual(single.title, abstract)
        XCTAssertEqual(single.excerpt, "Original")
        XCTAssertEqual(single.sourceBookMD5, "other")
        XCTAssertEqual(single.citationKey, "notebook")
        card.mediaType = "video"
        card.videoStartTime = 62
        card.videoEndTime = 3662
        XCTAssertEqual(try ZettelStudyBridge.distillLiteratureDraft(from: card, database: db).pageOrLocation,
                       "01:02 - 1:01:02")
    }

    func testPromotionPrefersDistilledSourceOverInlineMention() throws {
        let db = try Database(inMemory: true)
        let card = NoteCard(topicId: UUID(), bookMD5: "book", highlightText: "Excerpt", notesText: "Comment", tags: ["tag"])
        let inline = ZettelLinkSyntax.cardLink(id: card.id, label: "Excerpt")
        try db.saveZettelNote(ZettelNote(kind: .literature, title: abstract, body: inline))
        let draft = try ZettelStudyBridge.promoteToPermanentDraft(from: card, database: db)
        XCTAssertEqual(draft.kind, .permanent)
        XCTAssertEqual(draft.tags, card.tags)
        XCTAssertEqual(draft.sourceBookMD5, card.bookMD5)
        XCTAssertEqual(draft.sourceCardId, card.id)
        XCTAssertEqual(draft.body, "Comment\n\n" + inline)
        let lit = ZettelNote(kind: .literature, title: abstract, sourceCardId: card.id)
        try db.saveZettelNote(lit)
        let promoted = try ZettelStudyBridge.promoteToPermanentDraft(from: card, database: db)
        XCTAssertEqual(promoted.body, "Comment\n\n[[id:\(lit.id)][\(abstract)]]")
        XCTAssertEqual(ZettelLinkSyntax.links(in: promoted).first?.targetId, lit.id)
    }

    func testLinkedNotesUnionDeduplicatesAndOrders() throws {
        let db = try Database(inMemory: true)
        let id = UUID()
        let link = ZettelLinkSyntax.cardLink(id: id, label: "Reading")
        let source = ZettelNote(kind: .literature, title: abstract, sourceCardId: id, updatedAt: .distantPast)
        let both = ZettelNote(kind: .permanent, title: abstract, body: link, sourceCardId: id)
        let project = ZettelProject(name: "Project")
        try db.saveZettelProject(project)
        let mention = ZettelNote(kind: .project, body: link, projectId: project.id, updatedAt: .distantFuture)
        let unrelated = ZettelNote(kind: .permanent, title: abstract, body: ZettelLinkSyntax.orgLink(id: id, label: "Idea"))
        for note in [source, mention, unrelated, both] { try db.saveZettelNote(note) }
        XCTAssertEqual(try db.zettelNotesLinkedToCard(cardId: id).map(\.id), [mention.id, both.id, source.id])
    }

    private func example(_ db: Database) throws -> NoteCard {
        let topic = Topic(title: "Reading")
        try db.insertTopic(topic)
        let card = NoteCard(topicId: topic.id, highlightText: "Original words", startPage: 2)
        try db.insertCard(card)
        return card
    }

    func testSaveRespectsOptOutAndRechecksTitle() throws {
        let db = try Database(inMemory: true)
        let card = try example(db)
        var note = try ZettelStudyBridge.distillLiteratureDraft(from: card, database: db)
        note.title = "Too short"
        XCTAssertThrowsError(try ZettelStudyBridge.saveDistilledLiteratureNote(note, syncUntitledCardTitle: true, in: db))
        XCTAssertNil(try db.getZettelNote(id: note.id))
        note.title = abstract
        try ZettelStudyBridge.saveDistilledLiteratureNote(note, syncUntitledCardTitle: false, in: db)
        XCTAssertEqual(try db.getCard(id: card.id)?.title, "")
        XCTAssertEqual(try db.fleetingMindMapExcerpts().map(\.id), [card.id])
        try ZettelStudyBridge.saveDistilledLiteratureNote(note, syncUntitledCardTitle: true, in: db)
        XCTAssertEqual(try db.getCard(id: card.id)?.title, abstract)
        XCTAssertTrue(try db.fleetingMindMapExcerpts().isEmpty)
        note.title = "Another idea about the same text"
        try ZettelStudyBridge.saveDistilledLiteratureNote(note, syncUntitledCardTitle: true, in: db)
        XCTAssertEqual(try db.getCard(id: card.id)?.title, abstract)
        XCTAssertEqual(try db.getZettelNote(id: note.id)?.title, note.title)
    }

    func testLateLinkFailureRollsBackNoteAndTitle() throws {
        let db = try Database(inMemory: true)
        let card = try example(db)
        let note = ZettelNote(kind: .literature, title: abstract, body: "margin-graph://note/\(card.id)", sourceCardId: card.id)
        try db.execute("""
            CREATE TRIGGER reject_link BEFORE INSERT ON zettel_links BEGIN SELECT RAISE(ABORT,'test'); END;
            """)
        XCTAssertThrowsError(try ZettelStudyBridge.saveDistilledLiteratureNote(note, syncUntitledCardTitle: true, in: db))
        XCTAssertNil(try db.getZettelNote(id: note.id))
        XCTAssertEqual(try db.getCard(id: card.id)?.title, "")
    }

    @MainActor func testWorkspaceReferenceRoundTripAndExcerpt() async throws {
        let db = try Database(inMemory: true)
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        #if os(iOS)
        let media = MediaStorage(library: Library(stagingIn: root))
        #else
        let media = try MediaStorage(directoryURL: root)
        #endif
        let store = ZettelWorkspaceStore(database: db, media: media)
        let entry = try BibTeXLibrary.entry("@book{sample, title={Reading}}")
        let doc = Document(title: "Source", filePath: "source.pdf", md5: "book", totalPages: 12)
        var key: String?
        store.onOpenReference = { key = $0 }
        store.show(.reference(entry, doc))
        let reference = try XCTUnwrap(store.draft)
        XCTAssertEqual(reference.note.citationKey, "sample")
        XCTAssertEqual(reference.note.sourceBookMD5, doc.md5)
        XCTAssertEqual(reference.note.kind, .literature)
        store.openReference(for: reference)
        XCTAssertEqual(key, entry.key)
        reference.note.title = abstract
        try store.save(reference)
        XCTAssertEqual(try db.zettelNotes(citationKey: entry.key).first?.id, reference.id)
        let card = try example(db)
        store.choose(.fleeting)
        await store.refresh().value
        let item = try XCTUnwrap(store.excerpts.first)
        let stale = store.show(.promote(item.card))
        await store.show(.distill(item.card))?.value
        XCTAssertTrue(stale?.isCancelled == true)
        let draft = try XCTUnwrap(store.draft)
        XCTAssertTrue(draft.syncUntitledCardTitle && draft.canSyncTitle)
        XCTAssertEqual(draft.note.excerpt, card.highlightText)
        var updated: NoteCard?
        store.onCardUpdated = { updated = $0 }
        draft.note.title = abstract
        draft.syncUntitledCardTitle = false
        try store.save(draft)
        XCTAssertNil(updated)
        draft.syncUntitledCardTitle = true
        try store.save(draft)
        XCTAssertEqual(updated?.title, abstract)
        XCTAssertFalse(draft.canSyncTitle)
        store.choose(.fleeting)
        await store.refresh().value
        XCTAssertTrue(store.excerpts.isEmpty)
    }

    #if os(iOS)
    @MainActor func testCitationSelectsAnotherBibliography() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let files = Bibliographies(defaults: nil)
        for key in ["first", "second"] {
            let url = root.appendingPathComponent(key + ".bib")
            try Data("@book{\(key),title={Book}}".utf8).write(to: url)
            try await files.open(url)
        }
        try await files.openCitation("first")
        XCTAssertEqual(files.selectedKey, "first")
        XCTAssertEqual(files.file?.url.lastPathComponent, "first.bib")
    }
    #endif
}
