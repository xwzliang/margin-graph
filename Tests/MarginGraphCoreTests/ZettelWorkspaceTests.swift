import XCTest
@testable import MarginGraphCore

@MainActor
final class ZettelWorkspaceTests: XCTestCase {
    private func workspace() throws -> ZettelWorkspaceStore {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        addTeardownBlock { try? FileManager.default.removeItem(at: root) }
        return try ZettelWorkspaceStore(database: Database(inMemory: true), media: MediaStorage(directoryURL: root))
    }

    func testDeepLinksAndPlainURLs() {
        let id = UUID()
        XCTAssertEqual(DeepLinkHandler.parse(DeepLinkHandler.url(forZettel: id)), .openZettel(noteId: id))
        XCTAssertEqual(DeepLinkHandler.parse(DeepLinkHandler.url(forCard: id)), .openCard(cardId: id))
        XCTAssertNil(DeepLinkHandler.parse(URL(string: "margin-graph://zettel/not-a-uuid")!))
        XCTAssertNil(DeepLinkHandler.parse(URL(string: "margin-graph://zettel/\(id)/extra")!))
        let refs = ZettelLinkSyntax.references(in: "[[id:\(id)][Idea]] https://example.org/a. margin-graph://note/\(id)")
        XCTAssertEqual(refs.map(\.url.absoluteString), ["margin-graph://zettel/\(id)", "https://example.org/a", "margin-graph://note/\(id)"])
    }

    func testLazyCaptureAndStrictConversion() async throws {
        let store = try workspace()
        XCTAssertThrowsError(try store.capture("  "))
        let first = try store.capture("A fleeting thought")
        let last = try store.capture("Another thought")
        XCTAssertFalse(store.loaded)
        XCTAssertTrue(store.notes.isEmpty)
        XCTAssertNil(store.search("thought"))
        await store.refresh().value
        XCTAssertEqual(store.notes.map(\.id), [last.id, first.id])
        store.open(first.id)
        store.convert(to: .permanent)
        let draft = try XCTUnwrap(store.draft)
        draft.note.title = "Too short"
        XCTAssertThrowsError(try store.save(draft))
        XCTAssertEqual(try store.database.getZettelNote(id: first.id)?.kind, .fleeting)
        store.choose(.projects)
        XCTAssertTrue(store.confirmingDiscard)
        store.resolveDiscard(false)
        XCTAssertTrue(draft === store.draft)
        draft.note.title = "原子笔记便于思考"
        try store.save(draft)
        XCTAssertEqual(try store.database.getZettelNote(id: first.id)?.kind, .permanent)
        draft.note.title = "Atomic notes help clarify ideas"
        try store.save(draft)
        XCTAssertEqual(try store.database.getZettelNote(id: first.id)?.body, first.body)
    }

    func testLiteratureEyeToggleAndDebouncedSearch() async throws {
        let store = try workspace()
        let fleeting = try store.capture("energy formation")
        let another = try store.capture("energy formation")
        let note = ZettelNote(kind: .permanent, title: "The cost of potential energy")
        try store.database.saveZettelNote(note)
        store.open(fleeting.id)
        store.convert(to: .literature)
        let draft = try XCTUnwrap(store.draft)
        draft.note.citationKey = "Sample"
        draft.note.pageOrLocation = "42"
        draft.note.excerpt = "Heat"
        XCTAssertThrowsError(try store.save(draft))
        draft.note.title = "Energy determines the formation rate"
        try store.save(draft)
        await store.refresh().value
        XCTAssertEqual(Set(store.notes.map(\.id)), [fleeting.id, note.id])
        XCTAssertEqual(store.notes.first?.citationKey, "Sample")
        store.toggleLiterature()
        await store.refresh().value
        XCTAssertEqual(store.notes.map(\.id), [note.id])
        store.toggleLiterature()
        let prior = try XCTUnwrap(store.search("cost"))
        let latest = try XCTUnwrap(store.search("form.*on energy"))
        XCTAssertTrue(prior.isCancelled)
        XCTAssertEqual(store.notes.map(\.id), [note.id])
        await latest.value
        XCTAssertEqual(store.notes.map(\.id), [fleeting.id])
        XCTAssertFalse(store.notes.contains { $0.id == another.id })
    }

    func testProjectsScopedLinksAndHistory() async throws {
        let store = try workspace()
        let db = store.database
        var project = ZettelProject(name: "Draft")
        let other = ZettelProject(name: "Private")
        try store.saveProject(project)
        try store.saveProject(other)
        project.name = "Book"
        try store.saveProject(project)
        store.choose(.projects, project: project.id)
        store.newNote()
        let draft = try XCTUnwrap(store.draft)
        XCTAssertThrowsError(try store.save(draft))
        let p = ZettelNote(kind: .permanent, title: "Small steps build lasting habits")
        let l = ZettelNote(kind: .literature, title: "How to form a habit")
        let sibling = ZettelNote(kind: .project, body: "Index", projectId: project.id)
        let excluded = ZettelNote(kind: .project, body: "Private", projectId: other.id)
        for note in [p, l, sibling, excluded] { try db.saveZettelNote(note) }
        try store.capture("secret")
        draft.append(ZettelLinkSyntax.orgLink(id: p.id, label: p.title))
        try store.save(draft)
        let matches = try await store.candidates(for: draft.note, query: "")
        XCTAssertEqual(Set(matches.map(\.id)), [p.id, l.id, sibling.id])
        let regex = try await store.candidates(for: draft.note, query: "h.bit")
        XCTAssertEqual(Set(regex.map(\.id)), [p.id, l.id])
        let link = try XCTUnwrap(db.forwardLinks(forZettelId: draft.id).first)
        store.open(link.targetId)
        XCTAssertEqual(store.mode, .permanent)
        XCTAssertEqual(try db.backlinks(forZettelId: p.id).first?.sourceId, draft.id)
        store.travel(back: true)
        XCTAssertEqual(store.projectID, project.id)
        XCTAssertEqual(store.draft?.id, draft.id)
        store.travel(back: false)
        XCTAssertEqual(store.draft?.id, p.id)
        store.choose(.projects)
        await store.refresh().value
        XCTAssertEqual(store.counts[project.id], 2)
        XCTAssertEqual(store.projects.first?.name, "Book")
        try store.deleteProject(project)
        XCTAssertNil(try db.getZettelNote(id: draft.id))
        XCTAssertNotNil(try db.getZettelNote(id: excluded.id))
    }

    func testExcerptProvenanceAndCardNavigation() async throws {
        let store = try workspace()
        let topic = Topic(title: "Reading")
        try store.database.insertTopic(topic)
        let card = NoteCard(topicId: topic.id, highlightText: "Original passage")
        try store.database.insertCard(card)
        await store.refresh().value
        let item = try XCTUnwrap(store.excerpts.first)
        await store.show(.promote(item.card))?.value
        let draft = try XCTUnwrap(store.draft)
        XCTAssertEqual(draft.note.sourceCardId, card.id)
        XCTAssertTrue(draft.note.body.contains(card.highlightText))
        draft.note.title = "A passage informs my thinking"
        try store.save(draft)
        XCTAssertEqual(try store.database.backlinks(forCardId: card.id).first?.sourceId, draft.id)
        XCTAssertTrue(try XCTUnwrap(store.database.getCard(id: card.id)).title.isEmpty)
    }

    func testFleetingFlushAndCancelledConversion() async throws {
        let store = try workspace()
        await store.refresh().value
        store.newNote()
        let draft = try XCTUnwrap(store.draft)
        draft.note.body = "Captured before switching tabs"
        store.flushFleeting()
        store.convert(to: .literature)
        draft.note.title = "Invalid"
        store.flushFleeting()
        store.cancelEditing()
        XCTAssertEqual(store.mode, .fleeting)
        XCTAssertEqual(store.draft?.note.body, "Captured before switching tabs")
        XCTAssertEqual(try store.database.getZettelNote(id: draft.id)?.kind, .fleeting)
        try store.deleteNote()
        XCTAssertNil(try store.database.getZettelNote(id: draft.id))
    }

    func testImageInsertionStoresContentAddressedMedia() async throws {
        let store = try workspace()
        store.choose(.permanent)
        store.newNote()
        let url = store.media.directoryURL.appendingPathComponent("sample.png")
        let png = try XCTUnwrap(Data(base64Encoded: "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mP8/x8AAwMCAO+jRZkAAAAASUVORK5CYII="))
        try png.write(to: url)
        await store.insertImage(url)
        let body = try XCTUnwrap(store.draft?.note.body)
        XCTAssertTrue(body.hasPrefix("[[file:media/"))
        let name = String(body.dropFirst("[[file:media/".count).dropLast(2))
        XCTAssertEqual(name.split(separator: ".").first?.count, 64)
        XCTAssertNotNil(store.media.loadImage(hash: name))
    }

    func testPagedExcerptsKeepEqualDatesAndCaptureDoesNotResetList() async throws {
        let store = try workspace()
        let topic = Topic(title: "Reading")
        try store.database.insertTopic(topic)
        let now = Date()
        for index in 0..<70 {
            try store.database.insertCard(NoteCard(topicId: topic.id, highlightText: "Passage \(index)", updatedAt: now))
        }
        await store.refresh().value
        XCTAssertEqual(store.excerpts.count, 64)
        let next = try XCTUnwrap(store.nextExcerpt)
        await store.loadExcerpts(offset: next).value
        XCTAssertNil(store.nextExcerpt)
        XCTAssertEqual(store.excerpts, try store.database.fleetingMindMapExcerpts())
        let newNote = try store.capture("Visible immediately")
        XCTAssertEqual(store.notes.first?.id, newNote.id)
        XCTAssertEqual(store.excerpts.count, 70)
        let reading = store.loadExcerpts(offset: 0)
        let whileReading = try store.capture("Capture during a page read")
        XCTAssertTrue(reading.isCancelled)
        XCTAssertEqual(store.notes.first?.id, whileReading.id)
        store.choose(.permanent)
        await store.refresh().value
        XCTAssertTrue(store.excerpts.isEmpty)
        XCTAssertNil(store.error)
    }

    func testBackgroundVaultImportAndLegacyReport() async throws {
        let store = try workspace()
        let root = store.media.directoryURL.appendingPathComponent("vault")
        let folder = root.appendingPathComponent("notes/permanent")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let id = UUID()
        try ":PROPERTIES:\n:ID: \(id)\n:END:\n#+title: Legacy\n\nBody"
            .write(to: folder.appendingPathComponent("one.org"), atomically: true, encoding: .utf8)
        let importing = Task { await store.importVault(root) }
        while !store.importing && store.report == nil && store.error == nil { await Task.yield() }
        XCTAssertTrue(store.importing || store.report != nil)
        await importing.value
        XCTAssertFalse(store.importing)
        XCTAssertNil(store.error)
        XCTAssertEqual(store.report?.importedNoteIDs, [id])
        XCTAssertNotNil(store.report?.legacyNotes[id])
        XCTAssertEqual(try store.database.getZettelNote(id: id)?.title, "Legacy")
    }
}
