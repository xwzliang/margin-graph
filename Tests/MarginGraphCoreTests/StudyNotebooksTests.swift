import XCTest
@testable import MarginGraphCore

final class StudyNotebooksTests: XCTestCase {
    func testProtectedContainerPathsRequireExplicitOpen() {
        XCTAssertTrue(DocumentFileAccess.requiresExplicitOpen("/Users/test/Library/Containers/other.app/Data/book.pdf"))
        XCTAssertTrue(DocumentFileAccess.requiresExplicitOpen("/Users/test/Library/Group Containers/group.other/book.pdf"))
        XCTAssertFalse(DocumentFileAccess.requiresExplicitOpen("/Users/test/Library/Application Support/MarginGraph/Documents/book.pdf"))
        XCTAssertFalse(DocumentFileAccess.requiresExplicitOpen("/Volumes/library/Containers/book.pdf"))
    }

    @MainActor
    func testNotebookMatchingDoesNotRequireAnAvailableFile() throws {
        let document = Document(title: "Book", filePath: "/unavailable/share/book.pdf",
                                md5: "abcdef123", totalPages: 10)
        let byHash = Topic(title: "My notebook", bookMD5List: ["abcdef"])
        XCTAssertEqual(try StudyDocumentIndex([document]).cover(for: byHash), document)
        let byTitle = Topic(title: "Book")
        XCTAssertEqual(try StudyDocumentIndex([document]).cover(for: byTitle), document)
        let placeholder = Document(title: "Book", filePath: "", md5: "abcdef123", totalPages: 10)
        XCTAssertNil(try StudyDocumentIndex([placeholder]).cover(for: byTitle))
        XCTAssertNil(try StudyDocumentIndex([document]).cover(for: Topic(title: "Unrelated")))
    }
}

extension StudyNotebooksTests {
    func testNotebookFilterCombinesQueryCardCountsAndSort() {
        let older = Topic(title: "Alpine", updatedAt: Date(timeIntervalSince1970: 100))
        let newer = Topic(title: "Winter", updatedAt: Date(timeIntervalSince1970: 200))
        let topics = [older, newer]
        let counts = [newer.id: 1]
        XCTAssertEqual(NotebookFilter.all.results(topics, counts: counts, query: "", recent: true).map(\.id),
                       [newer.id, older.id])
        XCTAssertEqual(NotebookFilter.all.results(topics, counts: counts, query: " IN ", recent: false).map(\.id),
                       [older.id, newer.id])
        XCTAssertEqual(NotebookFilter.empty.results(topics, counts: counts, query: "", recent: true).map(\.id), [older.id])
        XCTAssertTrue(NotebookFilter.populated.results(topics, counts: counts, query: "Alp", recent: true).isEmpty)
    }

    func testRecoveryKeepsAllSnapshotContentAndDoesNotGuessFromTitlesOrDates() throws {
        let db = try Database(inMemory: true)
        let book = Document(title: "Field notes", filePath: "/tmp/book.pdf", md5: "book", totalPages: 1)
        let live = Topic(title: book.title, bookMD5List: [book.md5])
        let twin = Topic(title: live.title, bookMD5List: live.bookMD5List, createdAt: live.createdAt)
        let key = "BACKUP$\(live.id)$2025-10-01-02-03-04"
        let old = Topic(id: Document.stableUUID(key), title: live.title, bookMD5List: live.bookMD5List,
                        createdAt: live.createdAt)
        try db.insertDocument(book)
        for topic in [live, old, twin] { try db.insertTopic(topic) }
        let current = NoteCard(topicId: live.id, bookMD5: book.md5, title: "Current")
        let one = NoteCard(topicId: old.id, bookMD5: book.md5, title: "Snapshot", notesText: "Unique edit")
        let two = NoteCard(topicId: old.id, bookMD5: book.md5, title: "Second")
        for card in [one, two, current] { try db.insertCard(card) }
        let link = CardLink(topicId: old.id, sourceCardId: one.id, targetCardId: two.id)
        try db.insertLink(link)
        _ = try db.recordCardReview(id: one.id, quality: 4)
        let before = try db.cardsForTopic(id: old.id)
        let index = Database.backupIndex([key, key, "BACKUP$bad", "DELETED_\(live.id)"])
        XCTAssertEqual(index, [old.id: key])
        try db.recoverMarginNoteBackups(index)
        try db.recoverMarginNoteBackups([live.id: key, old.id: key])
        try db.insertTopic(old) // Old sync payload with no marker.
        let topics = try db.allTopics()
        let counts = try db.cardCountsByTopic()
        let visible = NotebookFilter.all.results(topics, counts: counts, query: "", recent: false)
        XCTAssertEqual(Set(visible.map(\.id)), [twin.id, live.id])
        let history = NotebookFilter.backups.results(topics, counts: counts, query: "2025-10-01", recent: true)
        XCTAssertEqual(history.map(\.id), [old.id])
        XCTAssertEqual(history.first?.displayTitle, "Backup 2025-10-01 02:03:04 · Field notes")
        XCTAssertEqual(try db.preferredTopic(for: book, topics: topics)?.id, live.id)
        XCTAssertEqual(try db.cardCountsByDocument()[book.md5], 1)
        XCTAssertTrue(try db.searchCards(query: "Snapshot").isEmpty)
        XCTAssertEqual(try db.notebookGraph(id: old.id).cards, before)
        XCTAssertEqual(try db.linksForTopic(id: old.id), [link])
        XCTAssertNotNil(try db.reviewItem(cardId: one.id))
        XCTAssertTrue(try MarginNoteImporter.notebookMatches(history, against: visible).isEmpty)
        XCTAssertTrue(try MarginNoteImporter.notebookMatches(visible, against: history).isEmpty)
    }

    func testStaleShelfChangesDoNotOverwriteNewWork() throws {
        let db = try Database(inMemory: true)
        let topic = Topic(title: "Draft")
        try db.insertTopic(topic)
        try db.renameShelfNotebook(topic, title: "   ")
        try db.renameShelfNotebook(topic, title: "  Edited\n")
        XCTAssertThrowsError(try db.renameShelfNotebook(topic, title: "Stale"))
        let edited = try XCTUnwrap(db.getTopic(id: topic.id))
        XCTAssertEqual(edited.title, "Edited")
        let removal = NotebookRemoval(topics: [edited], counts: [:])
        try db.insertCard(NoteCard(topicId: topic.id, title: "New work"))
        XCTAssertThrowsError(try removal.apply(to: db))
        XCTAssertEqual(try db.cardCountsByTopic()[topic.id], 1)
    }

    func testNotebookRemovalRollsBackAndKeepsSharedBookAndOtherReviews() throws {
        let db = try Database(inMemory: true)
        let book = Document(title: "Shared", filePath: "/library/shared.pdf", md5: "shared", totalPages: 2)
        try db.insertDocument(book)
        try db.setBookmark(md5: book.md5, pageIndex: 1, isBookmarked: true)
        let deck = try db.createDeck(title: "Shared")
        let topics = ["Alpha", "Winter", "Keep"].map { Topic(title: $0, bookMD5List: [book.md5]) }
        let cards = topics.map { NoteCard(topicId: $0.id, bookMD5: book.md5, title: $0.title) }
        for (topic, card) in zip(topics, cards) {
            try db.insertTopic(topic)
            try db.insertCard(card)
            _ = try db.recordCardReview(id: card.id, quality: 4)
        }
        try db.addCardsToDeck(cardIds: cards.map(\.id), deckId: deck.id)
        let removal = try NotebookRemoval(topics: Array(topics.prefix(2)), counts: db.cardCountsByTopic(), hidden: 1)
        XCTAssertTrue(removal.message.contains("1 hidden"))
        XCTAssertTrue(removal.message.contains("2 cards"))
        try db.execute("""
            CREATE TRIGGER fail_second BEFORE DELETE ON topics WHEN OLD.id = '\(topics[1].id.uuidString)'
            BEGIN SELECT RAISE(ABORT, 'second deletion failed'); END;
            """)
        XCTAssertThrowsError(try removal.apply(to: db))
        XCTAssertEqual(try db.allTopics().count, 3)
        XCTAssertEqual(try db.cardsForDeck(deckId: deck.id).count, 3)
        XCTAssertNotNil(try db.reviewItem(cardId: cards[0].id))
        XCTAssertEqual(try db.searchCards(query: "Alpha").map(\.id), [cards[0].id])
        try db.execute("DROP TRIGGER fail_second")
        try removal.apply(to: db)
        XCTAssertEqual(try db.allTopics().map(\.id), [topics[2].id])
        XCTAssertTrue(try db.searchCards(query: "Alpha").isEmpty)
        XCTAssertEqual(try db.cardsForDeck(deckId: deck.id).map(\.id), [cards[2].id])
        XCTAssertNil(try db.reviewItem(cardId: cards[0].id))
        XCTAssertNotNil(try db.reviewItem(cardId: cards[2].id))
        XCTAssertEqual(try db.allDocuments().map(\.md5), [book.md5])
        XCTAssertEqual(try db.getBookmarks(for: book.md5), [1])
    }
}

extension StudyNotebooksTests {
    func testCoverMatchesReaderWithPrefixTabsAndLastReadDocument() throws {
        let db = try Database(inMemory: true)
        let decoy = Document(title: "A", filePath: "/share/A.pdf", md5: "abc1234567", totalPages: 1)
        let first = Document(title: "First", filePath: "/share/first.pdf", md5: "abc123", totalPages: 1)
        let second = Document(title: "Second", filePath: "/share/second.pdf", md5: "xyz1234", totalPages: 1)
        for book in [decoy, first, second] { try db.insertDocument(book) }
        let index = StudyDocumentIndex(try db.allDocuments())
        let topic = Topic(title: "A", bookMD5List: ["", "abc123", "xyz123", "xyz1234"], lastDocumentMD5: second.md5)
        try db.insertTopic(topic)
        XCTAssertEqual(try db.documentsForTopic(id: topic.id).map(\.id), [first.id, second.id])
        XCTAssertEqual(try index.cover(for: topic, database: db)?.id, second.id)
        let lastOnly = Topic(title: "A", lastDocumentMD5: second.md5)
        XCTAssertEqual(try index.cover(for: lastOnly)?.id, second.id)
        try db.removeDocument(from: topic.id, md5: second.md5)
        XCTAssertEqual(try index.cover(for: topic, database: db)?.id, first.id, "Even a stale topic respects exclusions")
        XCTAssertEqual(try index.cover(for: Topic(title: "A", bookMD5List: ["xyz12345"]))?.id, second.id)
    }

    func testCoverRecoversCardSourcesInCreationOrderAndRespectsDetachment() throws {
        let db = try Database(inMemory: true)
        let first = Document(title: "Zoology", filePath: "Wildlife.pdf", md5: "zoo1234", totalPages: 1)
        let other = Document(title: "Atlas", filePath: "Maps.pdf", md5: "atlas1234", totalPages: 1)
        for book in [first, other] { try db.insertDocument(book) }
        let topic = Topic(title: "Atlas", bookMD5List: ["stale"])
        try db.insertTopic(topic)
        for (offset, hash) in ["zoo123", "atlas123", "zoo123"].enumerated() {
            var card = NoteCard(topicId: topic.id, bookMD5: hash, title: "Card")
            card.createdAt = Date(timeIntervalSince1970: Double(offset))
            try db.insertCard(card)
        }
        let index = StudyDocumentIndex(try db.allDocuments())
        XCTAssertEqual(try index.cover(for: topic, database: db)?.id, first.id)
        XCTAssertEqual(try db.documentsForTopic(id: topic.id).map(\.id), [first.id, other.id])
        try db.removeDocument(from: topic.id, md5: first.md5)
        XCTAssertEqual(try index.cover(for: topic, database: db)?.id, other.id)
        try db.removeDocument(from: topic.id, md5: other.md5)
        XCTAssertNil(try index.cover(for: topic, database: db))
        XCTAssertTrue(try db.documentsForTopic(id: topic.id).isEmpty)
        XCTAssertEqual(try db.cardsForTopic(id: topic.id).count, 3)
        XCTAssertEqual(try db.allDocuments().count, 2)
    }

    func testNamedCoverPrefersExactTitleOrFilenameAndIgnoresEmptyMetadata() throws {
        let short = Document(title: "Field", filePath: "Field.pdf", md5: "a", totalPages: 2)
        let book = Document(title: " Field Notes ", filePath: "/volume/Coastal Guide.pdf", md5: "b", totalPages: 2)
        let unnamed = Document(title: "  ", filePath: "Unfiled.pdf", md5: "", totalPages: 1)
        let index = StudyDocumentIndex([unnamed, short, book])
        for name in ["  FIELD notes  ", "coastal GUIDE", "Coastal Guide excerpts", "Guide"] {
            XCTAssertEqual(try index.cover(for: Topic(title: name))?.id, book.id, name)
        }
        XCTAssertNil(try index.cover(for: Topic(title: "  ")))
        XCTAssertNil(try index.cover(for: Topic(title: "Other", bookMD5List: [""])))
    }
}

extension StudyNotebooksTests {
    func testRepeatedBackupRepairPreservesSharedSourcesAndDetachedNotebooks() throws {
        let db = try Database(inMemory: true)
        let atlas = Document(title: "Atlas", filePath: "Coastal Guide.pdf", md5: "ab120aba4321", totalPages: 1)
        let marine = Document(title: "Marine life", filePath: "Marine life.pdf", md5: "f003be12345a", totalPages: 1)
        try db.insertDocument(atlas)
        try db.insertDocument(marine)
        let prefix = String(marine.md5.prefix(6))
        let linked = Topic(title: "Atlas", bookMD5List: [prefix])
        let named = Topic(title: "Coastal Guide")
        let detached = Topic(title: "Detached Atlas", bookMD5List: [atlas.md5])
        let source = Topic(title: "Source cards")
        for topic in [linked, named, detached, source] { try db.insertTopic(topic) }
        try db.removeDocument(from: detached.id, md5: atlas.md5)
        try db.insertCard(NoteCard(topicId: source.id, bookMD5: prefix, title: "Reef"))

        for _ in 0..<2 {
            try db.syncAvailableDocuments()
            XCTAssertEqual(try db.getTopic(id: linked.id)?.bookMD5List, [marine.md5])
            XCTAssertEqual(try db.getTopic(id: named.id)?.bookMD5List, [atlas.md5])
            XCTAssertEqual(try db.getTopic(id: detached.id)?.bookMD5List, [])
            XCTAssertEqual(try db.getTopic(id: source.id)?.bookMD5List, [marine.md5])
            XCTAssertEqual(try db.documentsForTopic(id: linked.id).map(\.md5), [marine.md5])
            XCTAssertEqual(try db.allTopics().count, 4)
        }
    }
}

extension StudyNotebooksTests {
    func testBackupRepairKeepsExplicitTabOrderAndOnlyCollapsesMatchingStub() throws {
        let db = try Database(inMemory: true)
        let hashes = ["delta", "bravo", "charlie"]
        for hash in hashes {
            try db.insertDocument(Document(title: hash, filePath: hash + ".pdf", md5: hash, totalPages: 1))
        }
        let populated = Topic(title: "Course", bookMD5List: hashes, lastDocumentMD5: hashes[2])
        let stub = Topic(title: "Course", bookMD5List: [hashes[1]])
        let separate = Topic(title: "Standalone", bookMD5List: [hashes[1]])
        let unlinked = Topic(title: "Course")
        for topic in [populated, stub, separate, unlinked] { try db.insertTopic(topic) }
        try db.insertCard(NoteCard(topicId: populated.id, bookMD5: hashes[1], title: "Card"))
        try db.syncAvailableDocuments()
        XCTAssertNil(try db.getTopic(id: stub.id))
        XCTAssertNotNil(try db.getTopic(id: unlinked.id))
        XCTAssertNotNil(try db.getTopic(id: separate.id))
        let repaired = try XCTUnwrap(db.getTopic(id: populated.id))
        XCTAssertEqual(repaired.bookMD5List, hashes)
        XCTAssertEqual(try StudyDocumentIndex(db.allDocuments()).cover(for: repaired, database: db)?.md5, hashes[2])
    }
}
