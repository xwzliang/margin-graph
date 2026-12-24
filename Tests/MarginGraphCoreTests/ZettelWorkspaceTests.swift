import XCTest
import SwiftUI
@testable import MarginGraphCore

@MainActor
final class ZettelWorkspaceTests: XCTestCase {
    private func workspace() throws -> ZettelWorkspaceStore {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        addTeardownBlock { try? FileManager.default.removeItem(at: root) }
        return try ZettelWorkspaceStore(database: Database(inMemory: true), media: MediaStorage(directoryURL: root))
    }

    func testReferenceUsesCurrentDocumentCardsAndKeepsIndependentCitationNotes() async throws {
        let store = try workspace(), db = store.database
        let topic = Topic(title: "Group", bookMD5List: ["book", "second"])
        let other = Topic(title: "Dedicated", bookMD5List: ["book"])
        let stamp = "BACKUP$\(other.id.uuidString)$2026-09-01-12-00-00"
        let old = Topic(id: Document.stableUUID(stamp), title: "Dedicated", marginNoteBackupID: stamp)
        for item in [topic, other, old] { try db.insertTopic(item) }
        let cards = (0..<127).map { index in
            NoteCard(topicId: index.isMultiple(of: 2) ? topic.id : other.id,
                     bookMD5: "book", title: "An observation from page \(index + 1)", startPage: index)
        }
        for card in cards.reversed() { try db.insertCard(card) }
        try db.insertCard(NoteCard(topicId: old.id, bookMD5: "book", title: "Historical"))
        try db.insertCard(NoteCard(topicId: topic.id, bookMD5: "boo", title: "Prefix"))
        try db.insertCard(NoteCard(topicId: topic.id, bookMD5: "second", highlightText: "Original passage"))
        for i in 0..<7 {
            let note = ZettelNote(kind: .literature, title: i < 2 ? "Untitled" : "An independent citation note \(i)",
                                  citationKey: "reading", sourceBookMD5: "book",
                                  extraOrgMetadata: ":MARGINNOTE_LINK: marginnote3app://note/\(UUID())")
            try db.saveZettelNote(note, validate: false)
        }
        let rows = try db.referenceLiterature(key: "reading", book: "book", epub: false)
        XCTAssertEqual(rows.count, try db.cardCountsByDocument()["book"])
        XCTAssertEqual(rows.cards.map(\.id), cards.map(\.id))
        XCTAssertEqual(rows.cards.map(\.title), cards.map(\.title))
        XCTAssertEqual(rows.cards.last?.location, "p. 127")
        XCTAssertEqual(rows.notes.count, 5)
        XCTAssertEqual(try db.zettelNotes(citationKey: "reading").count, 7)
        XCTAssertEqual(try db.referenceLiterature(key: "reading", book: nil, epub: false).count, 5)
        let changed = try db.referenceLiterature(key: "reading", book: "second", epub: false)
        XCTAssertEqual(changed.cards.map(\.title), ["Original passage"])
        XCTAssertEqual(try db.referenceLiterature(key: "x", book: "second-long", epub: false).count, 1)
        XCTAssertEqual(ReferenceLiterature.title("Untitled", excerpt: "Text", body: ""), "Text")
        await store.show(.studyCard(cards[42].id))?.value
        XCTAssertEqual(store.draft?.study?.card.id, cards[42].id)
        XCTAssertEqual(store.draft?.note.title, cards[42].title)
        XCTAssertNil(try db.getZettelNote(id: cards[42].id))
    }

    func testReferenceSuppressesUneditedMergedFragmentDuplicatesOnly() throws {
        let store = try workspace(), db = store.database
        let topic = Topic(title: "Premise", bookMD5List: ["premise-book"])
        let backupStamp = "BACKUP$\(topic.id.uuidString)$2026-11-23-14-05-00"
        let backup = Topic(id: Document.stableUUID(backupStamp), title: "Premise", marginNoteBackupID: backupStamp)
        try db.insertTopic(topic)
        try db.insertTopic(backup)
        let owner = NoteCard(topicId: topic.id, bookMD5: "premise-book", title: "Owner card title",
                             highlightText: "Primary excerpt", notesText: "Merged passage one.\r\nMerged passage two.")
        let backupOwner = NoteCard(topicId: backup.id, bookMD5: "premise-book", title: "Backup owner",
                                   notesText: "Backup passage.")
        try db.insertCard(owner)
        try db.insertCard(backupOwner)

        let duplicate = ZettelNote(kind: .literature, title: "Merged passage one…", citationKey: "Lyons",
                                   pageOrLocation: "p. 101", excerpt: "Merged passage one.\nMerged passage two.",
                                   sourceBookMD5: "premise-book")
        let withBody = ZettelNote(kind: .literature, title: "Merged passage one…", body: "My own reflection",
                                  citationKey: "Lyons", pageOrLocation: "p. 101", excerpt: "Merged passage one.",
                                  sourceBookMD5: "premise-book")
        let editedExcerpt = ZettelNote(kind: .literature, title: "Edited fragment", citationKey: "Lyons",
                                       pageOrLocation: "p. 101", excerpt: "Expanded prose not in card",
                                       sourceBookMD5: "premise-book")
        let linked = ZettelNote(kind: .literature, title: "Linked fragment", citationKey: "Lyons",
                                pageOrLocation: "p. 101", excerpt: "Merged passage one.",
                                sourceBookMD5: "premise-book")
        let backupFragment = ZettelNote(kind: .literature, title: "Backup fragment", citationKey: "Lyons",
                                        pageOrLocation: "p. 10", excerpt: "Backup passage.",
                                        sourceBookMD5: "premise-book")
        let referrer = ZettelNote(kind: .permanent, title: "Permanent note referencing fragment",
                                  body: "See [[id:\(linked.id)]]")
        for note in [duplicate, withBody, editedExcerpt, linked, backupFragment, referrer] {
            try db.saveZettelNote(note, validate: false)
        }
        for id in [duplicate.id, withBody.id, editedExcerpt.id, linked.id] {
            try db.recordImportedNoteAlias(fragment: id, owner: owner.id)
        }
        try db.recordImportedNoteAlias(fragment: backupFragment.id, owner: backupOwner.id)

        let rows = try db.referenceLiterature(key: "Lyons", book: "premise-book", epub: false)
        XCTAssertEqual(rows.cards.map(\.id), [owner.id])
        XCTAssertEqual(Set(rows.notes.map(\.id)), [withBody.id, editedExcerpt.id, linked.id, backupFragment.id])
        XCTAssertFalse(rows.notes.contains { $0.id == duplicate.id })
        // Never mutate or delete the stored vault note, and keep it visible if no book cards are shown.
        XCTAssertNotNil(try db.getZettelNote(id: duplicate.id))
        let unlinked = try db.referenceLiterature(key: "Lyons", book: nil, epub: false)
        XCTAssertTrue(unlinked.notes.contains { $0.id == duplicate.id })
    }

    func testSplitKeepsUnsavedDraftWhileSwitchingAndRefreshingReferences() async throws {
        let store = try workspace()
        let topic = Topic(title: "River surveys")
        try store.database.insertTopic(topic)
        var card = NoteCard(topicId: topic.id, title: "Counts", highlightText: "Thirty birds")
        try store.database.insertCard(card)
        let source = ZettelNote(kind: .literature, title: "候鸟迁徙 🚀", body: "A passage", citationKey: "River")
        try store.database.saveZettelNote(source)
        store.show(.existing(source))
        store.pin(.note(source))
        let draft = try XCTUnwrap(store.draft)
        XCTAssertEqual(draft.note.kind, .permanent)
        XCTAssertNil(draft.saved)
        draft.note.body = "Unsaved"
        draft.newTag = "flock"
        draft.previewing = true
        store.insertReference()
        XCTAssertFalse(draft.previewing)
        XCTAssertEqual(draft.note.body, "Unsaved\n" + source.orgLink)
        await store.pinLink(card.id).value
        XCTAssertEqual(store.reference?.study?.card.highlightText, "Thirty birds")
        card.highlightText = "Forty birds"
        try store.database.updateCard(card)
        await store.refreshReference()
        XCTAssertEqual(store.reference?.study?.card.highlightText, "Forty birds")
        store.insertReference()
        XCTAssertEqual(ZettelLinkSyntax.references(in: draft.note.body).compactMap(\.targetId), [source.id, card.id])
        let pending = store.pinLink(source.id)
        store.closeReference()
        await pending.value
        XCTAssertNil(store.reference)
        XCTAssertTrue(draft === store.draft)
        XCTAssertEqual(draft.newTag, "flock")
        XCTAssertFalse(store.confirmingDiscard)
        XCTAssertEqual(try store.database.getZettelNote(id: source.id)?.body, "A passage")
    }

    func testPinningDirtyNoteShowsSavedTextWithoutSelfLinkOrDiscard() async throws {
        let store = try workspace()
        let source = try store.capture("First draft")
        store.show(.existing(source))
        let draft = try XCTUnwrap(store.draft)
        draft.note.body = "Work in progress"
        store.pin(.note(source))
        store.insertReference()
        XCTAssertTrue(store.draft === draft)
        XCTAssertEqual(draft.note.body, "Work in progress")
        XCTAssertEqual(store.reference?.note.body, "First draft")
        try store.database.deleteZettelNote(id: source.id)
        await store.refreshReference()
        XCTAssertNil(store.reference)
        XCTAssertTrue(store.draft === draft)
    }

    func testSplitClampsDividerWithoutChangingPreferredFraction() {
        for width in [NoteSplitLayout.minimum, 700, 1024, 1400] {
            let layout = NoteSplitLayout(width: width, fraction: 0.55)
            XCTAssertGreaterThanOrEqual(layout.clamped(-100), 272)
            XCTAssertGreaterThanOrEqual(width - layout.clamped(5000) - NoteSplitLayout.divider, 364)
            XCTAssertEqual(layout.left, min(width - 376, width * 0.55))
        }
    }

    func testShelfShortcutOrder() {
        let tabs = MainNavigationTab.allCases
        XCTAssertEqual(tabs, [.document, .study, .notes, .review, .reference])
        XCTAssertEqual(String(tabs.map { $0.shortcut.key.character }), "12345")
        XCTAssertTrue(tabs.allSatisfy { $0.shortcut.modifiers == .command })
    }

    func testRowPreviewsResolveBeforeTruncatingWithoutChangingSource() async throws {
        let store = try workspace()
        var target = ZettelNote(kind: .permanent, title: "Seasons shape the migration of swallows")
        try store.database.saveZettelNote(target)
        let body = "Earlier surveys.\nFollow [[id:\(target.id)]] and [[id:\(target.id)][the flock]] 🌿 [[file:media/a b.png]]"
        let note = try store.capture(body)
        let key = ZettelListItem.note(note).id
        await store.refresh().value
        XCTAssertEqual(store.previews[key]?.title, "Earlier surveys. Follow \(target.title) and the flock 🌿 [image]")
        XCTAssertEqual(store.notes.first?.body, body)
        target.title = "Swallows migrate south in autumn"
        try store.database.saveZettelNote(target)
        await store.searchAll("surveys").value
        XCTAssertEqual(store.previews[key]?.title, "Earlier surveys. Follow \(target.title) and the flock 🌿 [image]")
        let excerpt = String(repeating: "界", count: 176) + "[[id:\(target.id)]]"
        let item = ZettelListItem.note(ZettelNote(kind: .literature, title: "Title", body: body, excerpt: excerpt))
        let preview = ZettelRowPreview(item, titles: [target.id: target.title])
        XCTAssertTrue(preview.detail.hasSuffix("Swal"))
        XCTAssertEqual(ZettelRowPreview.prose("[[id:\(UUID())]] [[file:./media/test.png][Photo]]"), "Linked note [image]")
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
        await store.search("fleeting")?.value
        XCTAssertEqual(store.notes.map(\.id), [first.id])
        await store.search("")?.value
        await store.refresh().value
        XCTAssertEqual(store.notes.map(\.id), [last.id, first.id])
        await store.open(first.id)?.value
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
        await store.open(fleeting.id)?.value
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
        await store.open(link.targetId)?.value
        XCTAssertEqual(store.mode, .permanent)
        XCTAssertEqual(try db.backlinks(forZettelId: p.id).first?.sourceId, draft.id)
        store.travel(back: true)
        XCTAssertEqual(store.projectID, project.id)
        XCTAssertEqual(store.draft?.id, draft.id)
        store.travel(back: false)
        XCTAssertEqual(store.draft?.id, p.id)
        store.choose(.projects)
        await store.refresh().value
        // The project still owns two working notes. The manuscript also includes
        // the permanent note linked by the draft, without transferring ownership.
        XCTAssertEqual(try db.zettelNotes(projectId: project.id).count, 2)
        XCTAssertEqual(store.counts[project.id], 3)
        XCTAssertEqual(store.projects.first?.name, "Book")
        try store.deleteProject(project)
        XCTAssertNil(try db.getZettelNote(id: draft.id))
        XCTAssertNotNil(try db.getZettelNote(id: p.id))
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
        let target = ZettelNote(kind: .permanent, title: "A chapter can have multiple excerpts")
        try store.database.saveZettelNote(target)
        let existing = try store.capture("Already captured [[id:\(target.id)]]")
        let topic = Topic(title: "Reading")
        try store.database.insertTopic(topic)
        let now = Date()
        for index in 0..<70 {
            try store.database.insertCard(NoteCard(topicId: topic.id, highlightText: "Passage \(index)", updatedAt: now))
        }
        await store.refresh().value
        XCTAssertEqual(store.notes.map(\.id), [existing.id])
        XCTAssertEqual(store.previews[ZettelListItem.note(existing).id]?.title, "Already captured \(target.title)")
        XCTAssertEqual(store.excerpts.count, 64)
        let next = try XCTUnwrap(store.nextExcerpt)
        XCTAssertEqual(next, 64)
        await store.loadExcerpts(offset: next).value
        XCTAssertEqual(store.notes.map(\.id), [existing.id])
        XCTAssertNil(store.nextExcerpt)
        XCTAssertEqual(store.excerpts, try store.database.fleetingMindMapExcerpts())
        let newNote = try store.capture("Visible immediately")
        XCTAssertEqual(store.notes.first?.id, newNote.id)
        XCTAssertEqual(store.excerpts.count, 70)
        let linked = try store.capture("Read [[id:\(newNote.id)]]")
        let key = ZettelListItem.note(linked).id
        for _ in 0..<100 where store.previews[key] == nil {
            try await Task.sleep(for: .milliseconds(10))
        }
        XCTAssertEqual(store.previews[key]?.title, "Read Visible immediately")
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

    func testLiteraturePagesMixByRecencyWithoutRootsOrDistilledDuplicates() async throws {
        let store = try workspace()
        let db = store.database
        let topic = Topic(title: "Observations")
        try db.insertTopic(topic)
        let root = NoteCard(topicId: topic.id, title: "Book", mindPos: .init(x: 10000, y: 10000))
        try db.insertCard(root)
        let now = Date(timeIntervalSince1970: 1_700_000_000)
        var cards = [NoteCard]()
        for index in 0..<70 {
            let card = NoteCard(topicId: topic.id, title: "An observation teaches us something \(index)",
                                groupNoteId: root.id, startPage: index, updatedAt: now.addingTimeInterval(Double(index)))
            try db.insertCard(card)
            cards.append(card)
        }
        try db.insertCard(NoteCard(topicId: topic.id, title: " \t\n", highlightText: "Excerpt"))
        let note = ZettelNote(kind: .literature, title: "Distilled observations inform the next experiment",
                              sourceCardId: cards[68].id, updatedAt: now.addingTimeInterval(67.5))
        try db.saveZettelNote(note)
        let first = try db.studyLiteratureCards(offset: 0, limit: 2)
        XCTAssertEqual(first.items.map(\.id), [cards[69].id, cards[67].id])
        XCTAssertEqual(first.items.first?.topicTitle, topic.title)
        XCTAssertEqual(first.items.first?.note.pageOrLocation, "p. 70")
        let filtered = try db.studyLiteratureCards(offset: 0, limit: 2, query: "SERVAT")
        XCTAssertEqual(filtered.items, first.items)
        let second = try db.studyLiteratureCards(offset: XCTUnwrap(filtered.next), limit: 2, query: "SERVAT")
        XCTAssertEqual(second.items.map(\.id), [cards[66].id, cards[65].id])
        store.choose(.literature)
        await store.refresh().value
        XCTAssertEqual(store.results.count, 64)
        XCTAssertEqual(store.results.prefix(3).map(\.note.id), [cards[69].id, note.id, cards[67].id])
        await store.loadExcerpts(offset: try XCTUnwrap(store.nextExcerpt)).value
        XCTAssertEqual(store.results.count, 70)
        XCTAssertEqual(Set(store.excerpts.map(\.id)), Set(cards.map(\.id)).subtracting([cards[68].id]))
        XCTAssertNil(store.nextExcerpt)
    }

    func testAllSearchIncludesEveryKindAndStudyWithRegexAndCancellation() async throws {
        let store = try workspace()
        let db = store.database
        let project = ZettelProject(name: "Draft")
        try db.saveZettelProject(project)
        for kind in ZettelNoteKind.allCases {
            try db.saveZettelNote(ZettelNote(kind: kind, title: "A common phrase in science",
                tags: ["kinetic"], projectId: kind == .project ? project.id : nil))
        }
        let topic = Topic(title: "Science")
        try db.insertTopic(topic)
        for title in ["", "A useful idea from observation"] {
            try db.insertCard(NoteCard(topicId: topic.id, title: title, highlightText: "common PHRASE", tags: ["kinetic"]))
        }
        XCTAssertEqual(try db.searchZettelNotes(query: "mon").count, 3)
        XCTAssertEqual(try db.searchAllZettelNotes(query: "kine.*IC mmon").count, 4)
        XCTAssertEqual(try db.notesPage(.zettels, offset: 0, limit: 40, query: "m.*n").items.count, 4)
        for mode in ZettelMode.allCases {
            store.choose(mode)
            let old = store.searchAll("stale")
            await store.searchAll("NETIC ph[a-z]+se").value
            XCTAssertTrue(old.isCancelled)
            XCTAssertEqual(store.excerpts.count, 2)
            XCTAssertEqual(store.results.count, 6)
            XCTAssertEqual(Set(store.notes.map(\.kind)), Set(ZettelNoteKind.allCases))
            XCTAssertEqual(store.projects.first?.name, project.name)
            await store.searchAll("").value
            XCTAssertEqual(store.mode, mode)
            XCTAssertEqual(store.searching, mode == .all)
        }
    }

    func testCardEditorValidationHistoryAndDeleteRelationships() async throws {
        for titled in [true, false] {
            let store = try workspace()
            let db = store.database
            let topic = Topic(title: "History")
            try db.insertTopic(topic)
            let card = NoteCard(topicId: topic.id, title: titled ? "Every idea needs a source" : "",
                                highlightText: "Passage", tags: ["original"])
            let child = NoteCard(topicId: topic.id, title: "A child in the tree", groupNoteId: card.id)
            let neighbor = NoteCard(topicId: topic.id, title: "A neighbor in this notebook", mindLinks: [card.id])
            for row in [card, child, neighbor] { try db.insertCard(row) }
            let link = CardLink(topicId: topic.id, sourceCardId: child.id, targetCardId: card.id, label: "source")
            try db.insertLink(link)
            let deck = try db.createDeck(title: "SRS")
            try db.addCardsToDeck(cardIds: [card.id], deckId: deck.id)
            try db.insertReviewItem(ReviewItem(cardId: card.id, intervalDays: 45, repetitions: 7, dueDate: Date()))
            let review = try db.reviewItem(cardId: card.id)
            let decks = try db.memberships(of: card.id)
            var updates = [NoteCard]()
            var deletions = [UUID]()
            store.onCardUpdated = { updates.append($0) }
            store.onCardDeleted = { deletions.append($0.id) }
            store.choose(titled ? .literature : .fleeting)
            await store.refresh().value
            let item = try XCTUnwrap(store.excerpts.first { $0.id == card.id })
            store.editStudy(item)
            let draft = try XCTUnwrap(store.draft)
            for invalid in ["太短", "only four short words"] {
                draft.note.title = invalid
                XCTAssertThrowsError(try store.save(draft))
                XCTAssertFalse(store.canUndo)
            }
            draft.note.title = card.title
            draft.note.body = "New comments"
            draft.note.tags = ["updated"]
            draft.note.excerpt = "Edited passage"
            try store.save(draft)
            let saved = try XCTUnwrap(db.getCard(id: card.id))
            XCTAssertEqual(saved.notesText, "New comments")
            XCTAssertEqual(saved.tags, ["updated"])
            XCTAssertEqual(saved.highlightText, "Edited passage")
            XCTAssertNil(try db.getZettelNote(id: card.id))
            store.undo()
            XCTAssertEqual(try db.getCard(id: card.id), item.card)
            store.redo()
            XCTAssertEqual(try db.getCard(id: card.id), saved)
            XCTAssertEqual(updates, [saved, item.card, saved])
            try store.deleteNote()
            XCTAssertNil(try db.getCard(id: card.id))
            XCTAssertNil(try db.reviewItem(cardId: card.id))
            XCTAssertNil(try db.getCard(id: child.id)?.groupNoteId)
            XCTAssertTrue(try db.linksForTopic(id: topic.id).isEmpty)
            XCTAssertTrue(try db.memberships(of: card.id).isEmpty)
            store.undo()
            XCTAssertNil(store.error)
            XCTAssertEqual(try db.getCard(id: card.id), saved)
            XCTAssertEqual(try db.getCard(id: child.id)?.groupNoteId, card.id)
            XCTAssertEqual(try db.getCard(id: neighbor.id)?.mindLinks, [card.id])
            XCTAssertEqual(try db.reviewItem(cardId: card.id), review)
            XCTAssertEqual(try db.memberships(of: card.id), decks)
            XCTAssertEqual(try db.linksForTopic(id: topic.id), [link])
            store.redo()
            XCTAssertNil(try db.getCard(id: card.id))
            XCTAssertEqual(deletions, [card.id, card.id])
            XCTAssertEqual(store.graphRevision, 6)
        }
    }

    func testDistillationAndDirectTitleConversionRoundTrip() async throws {
        let store = try workspace()
        let db = store.database
        let topic = Topic(title: "Journal")
        try db.insertTopic(topic)
        let card = NoteCard(topicId: topic.id, highlightText: "Excerpt")
        try db.insertCard(card)
        await store.refresh().value
        let item = try XCTUnwrap(store.excerpts.first)
        store.editStudy(item)
        store.convert(to: .literature)
        let draft = try XCTUnwrap(store.draft)
        XCTAssertThrowsError(try store.save(draft))
        draft.note.title = "Reading keeps a thought alive"
        try store.save(draft)
        XCTAssertEqual(store.mode, .literature)
        store.undo()
        XCTAssertEqual(try db.getCard(id: card.id), item.card)
        store.redo()
        XCTAssertEqual(try db.getCard(id: card.id)?.title, "Reading keeps a thought alive")
        store.undo()
        await store.show(.distill(item.card))?.value
        let distilled = try XCTUnwrap(store.draft)
        distilled.note.title = "One paragraph can change everything"
        try store.save(distilled)
        let saved = try db.getCard(id: card.id)
        XCTAssertEqual(saved?.title, distilled.note.title)
        XCTAssertTrue(try db.studyLiteratureCards(offset: 0, limit: 10).items.isEmpty)
        store.undo()
        XCTAssertEqual(try db.getCard(id: card.id), item.card)
        XCTAssertNil(try db.getZettelNote(id: distilled.id))
        store.redo()
        XCTAssertEqual(try db.getCard(id: card.id), saved)
        XCTAssertEqual(try db.getZettelNote(id: distilled.id), distilled.saved)
    }

    func testNoteHistoryRestoresMetadataLinksAndFTS() async throws {
        for kind in [ZettelNoteKind.permanent, .literature] {
            let store = try workspace()
            let db = store.database
            let target = ZettelNote(kind: .permanent, title: "A link needs a destination")
            try db.saveZettelNote(target)
            let first = try store.capture("Original")
            store.undo()
            XCTAssertNil(try db.getZettelNote(id: first.id))
            store.redo()
            XCTAssertEqual(try db.getZettelNote(id: first.id), first)
            await store.open(first.id)?.value
            store.convert(to: kind)
            let draft = try XCTUnwrap(store.draft)
            draft.note.title = "A durable piece of writing"
            draft.note.extraOrgMetadata = "Test metadata"
            draft.note.tags = ["test"]
            draft.append(ZettelLinkSyntax.orgLink(id: target.id, label: "target"))
            try store.save(draft)
            let converted = try XCTUnwrap(draft.saved)
            store.undo()
            XCTAssertEqual(try db.getZettelNote(id: first.id), first)
            store.redo()
            XCTAssertEqual(try db.getZettelNote(id: first.id), converted)
            let edited = try XCTUnwrap(store.draft)
            edited.append("Cinnamon")
            try store.save(edited)
            let saved = edited.saved
            store.undo()
            XCTAssertEqual(try db.getZettelNote(id: first.id), converted)
            store.redo()
            try store.deleteNote()
            XCTAssertTrue(try db.searchAllZettelNotes(query: "cinnamon").isEmpty)
            store.undo()
            XCTAssertEqual(try db.searchAllZettelNotes(query: "cinnamon").first, saved)
            XCTAssertEqual(try db.backlinks(forZettelId: target.id).first?.sourceId, first.id)
            store.redo()
            XCTAssertNil(try db.getZettelNote(id: first.id))
        }
    }

    func testProjectHistoryAndFailedReplayAreAtomic() async throws {
        let store = try workspace()
        let db = store.database
        var project = ZettelProject(name: "Draft")
        try store.saveProject(project)
        let original = try db.getZettelProject(id: project.id)
        store.undo()
        XCTAssertNil(try db.getZettelProject(id: project.id))
        store.redo()
        project.name = "Book"
        try store.saveProject(project)
        store.undo()
        XCTAssertEqual(try db.getZettelProject(id: project.id), original)
        store.redo()
        let one = ZettelNote(kind: .project, body: "First", projectId: project.id)
        let two = ZettelNote(kind: .project, body: ZettelLinkSyntax.orgLink(id: one.id, label: "First"), projectId: project.id)
        try db.saveZettelNote(one)
        try db.saveZettelNote(two)
        let notes = try db.zettelNotes(projectId: project.id)
        try store.deleteProject(project)
        XCTAssertTrue(try db.zettelNotes(projectId: project.id).isEmpty)
        try db.execute("CREATE TRIGGER fail_link BEFORE INSERT ON zettel_links BEGIN SELECT RAISE(ABORT,'stop'); END")
        store.undo()
        XCTAssertNotNil(store.error)
        XCTAssertTrue(store.canUndo)
        XCTAssertNil(try db.getZettelProject(id: project.id))
        try db.execute("DROP TRIGGER fail_link")
        store.error = nil
        store.undo()
        XCTAssertEqual(try db.getZettelProject(id: project.id)?.name, "Book")
        XCTAssertEqual(try db.zettelNotes(projectId: project.id), notes)
        XCTAssertEqual(try db.forwardLinks(forZettelId: two.id).first?.targetId, one.id)
        store.redo()
        XCTAssertTrue(try db.zettelNotes(projectId: project.id).isEmpty)
    }

    func testHistoryLimitAndDivergingEdits() async throws {
        let store = try workspace()
        for index in 0...100 { try store.capture("Thought \(index)") }
        for _ in 0..<100 { store.undo() }
        XCTAssertFalse(store.canUndo)
        XCTAssertTrue(store.canRedo)
        XCTAssertEqual(try store.database.zettelNotes(kind: .fleeting).map(\.body), ["Thought 0"])
        try store.capture("Different")
        XCTAssertFalse(store.canRedo)
    }

    func testReturningFromStudyRefreshesCleanCardAndPreservesUnsavedText() async throws {
        let store = try workspace()
        let topic = Topic(title: "Study")
        try store.database.insertTopic(topic)
        var card = NoteCard(topicId: topic.id, title: "Evidence", notesText: "Original")
        try store.database.insertCard(card)
        await store.open(card.id)?.value
        card.notesText = "Updated in the link editor"
        try store.database.updateCard(card)
        await store.refresh(afterSync: true).value
        XCTAssertEqual(store.draft?.note.body, card.notesText)
        XCTAssertEqual(store.draft?.study?.card, try store.database.getCard(id: card.id))
        store.draft?.note.body = "Unsaved"
        await store.refresh(afterSync: true).value
        XCTAssertEqual(store.draft?.note.body, "Unsaved")
    }

    func testLargeStudyLibrarySchedulesWorkWithoutBlockingTheMainThread() async throws {
        let store = try workspace()
        let db = store.database
        try await Task.detached {
            let topic = Topic(title: "Large library")
            try db.transaction {
                try db.insertTopic(topic)
                for index in 0..<4_000 {
                    let title = index.isMultiple(of: 2) ? "Field notes support this idea" : ""
                    try db.insertCard(NoteCard(topicId: topic.id, title: title,
                        highlightText: "Observation number \(index)", startPage: index))
                }
            }
        }.value
        let clock = ContinuousClock()
        let open = clock.measure { _ = store.refresh() }
        let change = clock.measure { store.choose(.literature) }
        let typing = clock.measure { store.searchAll("OBSERVATION"); store.searchAll("servation 399[89]") }
        print("Notes with 4,000 cards, main-thread dispatch: open \(open), switch \(change), type \(typing)")
        for duration in [open, change, typing] { XCTAssertLessThan(duration, .milliseconds(1)) }
        await store.refresh().value
        XCTAssertEqual(store.results.count, 2)
        await store.searchAll("39[89][0-9]$").value
        XCTAssertEqual(store.results.count, 20)
        XCTAssertNil(store.nextExcerpt)
        await store.searchAll("OBSERVATION").value
        XCTAssertEqual(store.results.count, 64)
        await store.loadExcerpts(offset: try XCTUnwrap(store.nextExcerpt)).value
        XCTAssertEqual(Set(store.results.map(\.id)).count, 128)
        await store.searchAll("").value
        XCTAssertEqual(store.results.count, 64)
        XCTAssertTrue(store.excerpts.allSatisfy { !$0.card.title.isEmpty })
    }

    func testTooltipsNameIconsAndSkipVisibleLabels() throws {
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
            .deletingLastPathComponent().deletingLastPathComponent().appendingPathComponent("Sources")
        func source(_ path: String) throws -> String {
            try String(contentsOf: root.appendingPathComponent(path + ".swift"), encoding: .utf8)
        }
        let sidebar = try source("MarginGraphCore/Views/MarginNoteSidebar")
        let workspace = try source("MarginGraphCore/Views/Zettel/ZettelWorkspace")
        let editor = try source("MarginGraphCore/Views/Zettel/ZettelEditor")
        for (name, shortcut) in [("Search", "⌘F"), ("Quick Fleeting Capture", "⇧⌘N")] {
            XCTAssertTrue(sidebar.contains(".appTooltip(\"\(name)\", shortcut: \"\(shortcut)\")"))
        }
        XCTAssertFalse(sidebar.contains("systemName: \"questionmark\""))
        XCTAssertTrue(sidebar.contains("Help & Feedback"))
        XCTAssertTrue(sidebar.contains(".appTooltip(\"Libraries & Actions\")"))
        XCTAssertFalse(sidebar.contains("Tooltip(tab.rawValue)"))
        XCTAssertFalse(workspace.contains("Tooltip(mode.rawValue)"))
        XCTAssertFalse(workspace.contains("Tooltip(title)"))
        XCTAssertTrue(workspace.contains(".appTooltip(hint ?? title, shortcut: shortcut)"))
        for name in ["More Actions", "Links Inspector", "Insert URL", "Insert Image", "Insert Note Link", "Back", "Forward"] {
            XCTAssertTrue(editor.contains("ZettelTool(\"\(name)\""), name)
        }
        let audited = try [sidebar, workspace, editor, source("MarginGraphApp/ZettelPage"), source("MarginGraphCore/Cloud/CloudPanel"),
            source("MarginGraphCore/Views/Zettel/ZettelLinks"), source("MarginGraphCore/Views/Zettel/ZettelGraphView"),
            source("MarginGraphCore/Views/Zettel/ReferenceZettelNotesSection")].joined()
        for title in ["Cancel", "Sync Now", "Switch…", "Show All Items", "Done", "Open in Study", "New Literature Note"] {
            XCTAssertFalse(audited.contains(".appTooltip(\"\(title)\")"), title)
            XCTAssertFalse(audited.contains(".hoverHint(\"\(title)\")"), title)
        }
        XCTAssertFalse(audited.contains(".help("))
    }

    func testArrowOrderAndResolvedLinkPreviews() async throws {
        let store = try workspace()
        let db = store.database
        let first = try store.capture("An earlier observation")
        let last = try store.capture("A more recent observation")
        let topic = Topic(title: "Source")
        try db.insertTopic(topic)
        let card = NoteCard(topicId: topic.id, highlightText: "Original passage", startPage: 3)
        try db.insertCard(card)
        await store.refresh().value
        XCTAssertEqual(store.adjacentItem(step: 1, includeExcerpts: true)?.note.id, last.id)
        store.show(.existing(first))
        XCTAssertEqual(store.adjacentItem(step: -1, includeExcerpts: true)?.note.id, last.id)
        XCTAssertNil(store.adjacentItem(step: 1, includeExcerpts: false))
        XCTAssertEqual(store.adjacentItem(step: 1, includeExcerpts: true)?.study?.id, card.id)
        let refs = ZettelLinkSyntax.references(in: "[[id:\(first.id)][old label]] [[id:\(card.id)]] https://example.org")
        let links = try await db.zettelRead { try ZettelLinkPreview.resolve(refs, in: $0) }
        XCTAssertEqual(links.map(\.title), [first.body, card.highlightText, "https://example.org"])
        XCTAssertEqual(links.map(\.icon), ["bolt.fill", "arrow.triangle.branch", "globe"])
    }

    func testRapidStudyHistoryKeepsOverrideBacklinksAndSearch() async throws {
        let store = try workspace()
        let db = store.database
        let topic = Topic(title: "History")
        try db.insertTopic(topic)
        let target = ZettelNote(kind: .permanent, title: "The original words have meaning")
        try db.saveZettelNote(target)
        var card = NoteCard(topicId: topic.id, title: "A passage illustrates this argument",
                            highlightText: "Study passage", startPage: 7)
        card.citationLocation = "p. 8"
        try db.insertCard(card)
        let source = ZettelNote(kind: .permanent, title: "Another note links to the passage",
                                body: "[[id:\(card.id)][source]]")
        try db.saveZettelNote(source)
        store.editStudy(try XCTUnwrap(db.studyItems(ids: [card.id.uuidString]).first))
        let draft = try XCTUnwrap(store.draft)
        for index in 0..<12 {
            draft.note.body = "Revision\(index) \(target.orgLink)"
            draft.note.tags = ["tag\(index)"]
            try store.save(draft)
        }
        let saved = try XCTUnwrap(db.getCard(id: card.id))
        XCTAssertEqual(saved.citationLocation, "p. 8")
        for _ in 0..<12 { store.undo() }
        XCTAssertEqual(try db.getCard(id: card.id)?.notesText, "")
        for _ in 0..<12 { store.redo() }
        XCTAssertEqual(try db.getCard(id: card.id), saved)
        try store.deleteNote()
        XCTAssertTrue(try db.studyLiteratureCards(offset: 0, limit: 10, query: "Revision11").items.isEmpty)
        XCTAssertTrue(try db.backlinks(forZettelId: target.id).isEmpty)
        store.undo()
        XCTAssertNil(store.error)
        XCTAssertEqual(try db.getCard(id: card.id), saved)
        XCTAssertEqual(try db.backlinks(forCardId: card.id).map(\.sourceId), [source.id])
        XCTAssertEqual(try db.backlinks(forZettelId: target.id).map(\.sourceId), [card.id])
        XCTAssertEqual(try db.studyLiteratureCards(offset: 0, limit: 10, query: "Revision11").items.map(\.id), [card.id])
    }

    func testCitationOverrideUpgradesWithoutMovingSourceAnchor() throws {
        let store = try workspace()
        let db = store.database
        let topic = Topic(title: "Source")
        try db.insertTopic(topic)
        let card = NoteCard(topicId: topic.id, highlightText: "Text", startPage: 7)
        try db.insertCard(card)
        try db.execute("ALTER TABLE cards DROP COLUMN citation_location; PRAGMA user_version = 20;")
        try db.initializeSchema()
        let item = try XCTUnwrap(db.studyItems(ids: [card.id.uuidString]).first)
        XCTAssertEqual(item.note.pageOrLocation, "p. 8")
        store.editStudy(item)
        let draft = try XCTUnwrap(store.draft)
        draft.note.pageOrLocation = "Introduction, iv"
        try store.save(draft)
        XCTAssertEqual(try db.getCard(id: card.id)?.startPage, 7)
        XCTAssertEqual(try db.studyItems(ids: [card.id.uuidString]).first?.note.pageOrLocation, "Introduction, iv")
        store.undo()
        XCTAssertEqual(draft.note.pageOrLocation, "p. 8")
        store.redo()
        XCTAssertEqual(draft.note.pageOrLocation, "Introduction, iv")
        draft.note.pageOrLocation = nil
        try store.save(draft)
        XCTAssertEqual(draft.note.pageOrLocation, "p. 8")
    }

    func testTooltipFlipsAndClampsAtWindowEdges() {
        let size = CGSize(width: 260, height: 180)
        for x: CGFloat in [0, 120, 239] {
            for y: CGFloat in [0, 150] {
                let button = CGRect(x: x, y: y, width: 20, height: 28)
                let frame = TooltipContainerModifier.labelFrame(for: "Undo Delete Study Card", button: button, size: size)
                XCTAssertTrue(CGRect(origin: .zero, size: size).insetBy(dx: 8, dy: 8).contains(frame))
                XCTAssertEqual(y == 0 ? frame.minY : frame.maxY, y == 0 ? button.maxY + 8 : button.minY - 8)
            }
        }
    }
}

extension ZettelWorkspaceTests {
    func testEditorialContrastAcrossAppearances() {
        for scheme in [ColorScheme.light, .dark] {
            var environment = EnvironmentValues()
            environment.colorScheme = scheme
            func luminance(_ color: Color) -> Double {
                let c = color.resolve(in: environment)
                return 0.2126 * Double(c.linearRed) + 0.7152 * Double(c.linearGreen) + 0.0722 * Double(c.linearBlue)
            }
            func check(_ ink: Color, _ paper: Color) {
                let a = luminance(ink), b = luminance(paper)
                XCTAssertGreaterThanOrEqual((max(a,b) + 0.05) / (min(a,b) + 0.05), 4.5)
            }
            let ink = MarginNoteTheme.Notes.ink
            for paper in [MarginNoteTheme.Notes.paper, MarginNoteTheme.shelfBackground,
                          MarginNoteTheme.raised, MarginNoteTheme.quote] {
                check(ink, paper)
                check(MarginNoteTheme.Notes.teal, paper)
                check(MarginNoteTheme.Notes.muted, paper)
            }
            check(ink, MarginNoteTheme.cardBodyBackground)
            for index in MarginNoteTheme.cardPastels.indices { check(ink, MarginNoteTheme.mapHeader(index)) }
            XCTAssertEqual(luminance(ink) > luminance(MarginNoteTheme.Notes.paper), scheme == .dark)
        }
    }
}

extension ZettelWorkspaceTests {
    func testQuickSwitcherRanksResolvesAndDispatches() async throws {
        let store = try workspace()
        let db = store.database
        let note = ZettelNote(kind: .permanent, title: "Migration starts when temperatures rise")
        try db.saveZettelNote(note)
        let linked = try store.capture("Study migration with [[id:\(note.id)]]")
        let book = Document(title: "Migration guide", filePath: "sample.pdf", md5: "guide", totalPages: 8)
        try db.insertDocument(book)
        let fixed = Date(timeIntervalSince1970: 42)
        let topic = Topic(title: "Bird migration", createdAt: fixed, updatedAt: fixed)
        try db.insertTopic(topic)
        let bib = try BibTeXLibrary.parsedFile("@book{Bird1,title={Migration in spring}}").entries
        let refs = QuickMatch.references(bib + bib)
        let found = try await QuickMatch.search("  MIGRATION ", database: db, references: refs)
        XCTAssertEqual(found.map(\.id), [.document(book), .note(note.id), .citation("Bird1"),
                                         .notebook(topic), .note(linked.id)])
        XCTAssertEqual(found.last?.title, "Study migration with Migration starts when temperatures rise")
        let citation = try await QuickMatch.search("bird1", database: db, references: refs)
        XCTAssertEqual(citation.map(\.id), [.citation("Bird1")])
        for action in QuickMatch.actions {
            let matching = try await QuickMatch.search(action.title, database: db)
            XCTAssertEqual(matching.first?.id, action.id)
        }
        store.quickOpen(.graph)
        XCTAssertTrue(store.showingGraph)
        store.quickOpen(.permanent)
        XCTAssertFalse(store.showingGraph)
        XCTAssertEqual(store.draft?.note.kind, .permanent)
        store.quickOpen(.fleeting)
        XCTAssertEqual(store.draft?.note.kind, .fleeting)
        let task = Task { try await QuickMatch.search("migration", database: db) }
        task.cancel()
        do { _ = try await task.value; XCTFail("Cancelled search returned results") } catch is CancellationError {}
    }
}

extension ZettelWorkspaceTests {
    func testOutlineOrderHistoryAndManuscripts() throws {
        let store = try workspace()
        let db = store.database
        let project = ZettelProject(name: "Fieldwork")
        try db.saveZettelProject(project)
        try db.execute("ALTER TABLE zettel_projects DROP COLUMN outline; PRAGMA user_version=26")
        try db.initializeSchema()
        let source = ZettelNote(kind: .literature, title: "Survey methods affect the final estimate",
                                body: "A field journal.", tags: ["field"], citationKey: "Lee2026",
                                pageOrLocation: "p. 2", excerpt: "North\nSouth")
        let intro = ZettelNote(kind: .project, title: "Methods", body: "See [[id:\(source.id)]].", projectId: project.id)
        try db.saveZettelNote(source)
        try db.saveZettelNote(intro)
        func saved() throws -> ZettelProject { try XCTUnwrap(db.getZettelProject(id: project.id)) }
        func ids() throws -> [UUID] { try db.outlineNotes(saved()).map(\.id) }
        let initial = try saved()
        XCTAssertNil(initial.outline)
        XCTAssertEqual(try db.zettelProjectCounts()[project.id], 2)
        XCTAssertEqual(try db.zettelProjectCounts(tag: "field")[project.id], 1)
        let original = try ids()
        try store.updateOutline(initial, order: original.reversed())
        XCTAssertEqual(try ids(), original.reversed())
        XCTAssertThrowsError(try store.updateOutline(initial, order: original))
        store.undo()
        XCTAssertEqual(try ids(), original)
        store.redo()
        XCTAssertEqual(try ids(), original.reversed())
        try store.updateOutline(saved(), order: [intro.id], removing: source.id)
        XCTAssertEqual(try ids(), [intro.id])
        XCTAssertNotNil(try db.getZettelNote(id: source.id))
        store.undo()
        XCTAssertEqual(try ids(), original.reversed())
        let md = Manuscript(title: project.name, notes: [intro, source], format: .markdown).text
        XCTAssertTrue(md.hasPrefix("# Fieldwork\n\n## Methods\n\nSee \(source.title).\n\n## \(source.title)"))
        XCTAssertTrue(md.hasSuffix("[@Lee2026, p. 2]\n\n> North\n> South\n\nA field journal.\n"))
        let org = Manuscript(title: project.name, notes: [source, intro], format: .org).text
        XCTAssertTrue(org.hasPrefix("#+title: Fieldwork\n\n* \(source.title)\n\n[cite:@Lee2026, p. 2]"))
        XCTAssertTrue(org.contains("#+begin_quote\nNorth\nSouth\n#+end_quote\n\nA field journal.\n\n* Methods"))
    }

    func testScopedSubpageSearchAcrossFleetingLiteraturePermanentProjects() async throws {
        let store = try workspace()
        let db = store.database
        let fleeting = ZettelNote(kind: .fleeting, title: "Shared keyword fleeting note example", body: "Alpha fleeting")
        let lit = ZettelNote(kind: .literature, title: "Shared keyword literature note example", body: "Alpha literature")
        let perm = ZettelNote(kind: .permanent, title: "Shared keyword permanent note example", body: "Alpha permanent")
        let proj = ZettelProject(name: "Shared Project")
        try db.saveZettelProject(proj)
        let projNote = ZettelNote(kind: .project, title: "Shared keyword project note example", body: "Alpha project", projectId: proj.id)
        try db.saveZettelNote(fleeting)
        try db.saveZettelNote(lit)
        try db.saveZettelNote(perm)
        try db.saveZettelNote(projNote)

        // Fleeting subpage search only returns fleeting note.
        store.choose(.fleeting)
        await store.search("Shared keyword")?.value
        XCTAssertEqual(store.notes.map(\.id), [fleeting.id])

        // Literature subpage search only returns literature note.
        store.choose(.literature)
        await store.search("Shared keyword")?.value
        XCTAssertEqual(store.results.map(\.note.id), [lit.id])

        // Permanent subpage search respects permanent mode.
        store.choose(.permanent)
        await store.search("Shared keyword permanent")?.value
        XCTAssertEqual(store.notes.map(\.id), [perm.id])

        // Projects list filters projects by name.
        store.choose(.projects)
        await store.search("Shared Project")?.value
        XCTAssertEqual(store.projects.map(\.id), [proj.id])
        await store.search("Nonexistent")?.value
        XCTAssertTrue(store.projects.isEmpty)
    }

    func testTitleValidationCountsContinuePastLimit() {
        let longLatin = Array(repeating: "Suspense", count: 35).joined(separator: " ") // 35 words, 314 chars
        let latinResult = NoteAbstractValidator.validateMindMapCardTitle(longLatin, hasExcerpt: true)
        XCTAssertTrue(latinResult.isValid)
        XCTAssertTrue(latinResult.exceedsLimit)
        XCTAssertEqual(latinResult.wordCount, 35)
        XCTAssertEqual(latinResult.characterCount, longLatin.count)
        XCTAssertEqual(latinResult.counterText, "35 words · \(longLatin.count) / 250 chars")
        XCTAssertLessThanOrEqual(NoteAbstractValidator.normalizeCardTitle(longLatin).count, 250)

        let longCJK = String(repeating: "漢", count: 160)
        let cjkResult = NoteAbstractValidator.validateMindMapCardTitle(longCJK, hasExcerpt: false)
        XCTAssertTrue(cjkResult.isValid)
        XCTAssertTrue(cjkResult.exceedsLimit)
        XCTAssertEqual(cjkResult.characterCount, 160)
        XCTAssertEqual(cjkResult.counterText, "160 / 6–140 chars")
        XCTAssertLessThanOrEqual(NoteAbstractValidator.normalizeCardTitle(longCJK).count, 140)
    }
}
