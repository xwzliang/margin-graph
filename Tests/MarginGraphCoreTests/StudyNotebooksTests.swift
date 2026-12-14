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
    func testNotebookMatchingDoesNotRequireAnAvailableFile() {
        let document = Document(title: "Book", filePath: "/unavailable/share/book.pdf",
                                md5: "abcdef123", totalPages: 10)
        let byHash = Topic(title: "My notebook", bookMD5List: ["abcdef"])
        XCTAssertEqual(StudyNotebooksView.matchingDocument(for: byHash, documents: [document]), document)
        let byTitle = Topic(title: "Book")
        XCTAssertEqual(StudyNotebooksView.matchingDocument(for: byTitle, documents: [document]), document)
        let placeholder = Document(title: "Book", filePath: "", md5: "abcdef123", totalPages: 10)
        XCTAssertNil(StudyNotebooksView.matchingDocument(for: byTitle, documents: [placeholder]))
        XCTAssertNil(StudyNotebooksView.matchingDocument(for: Topic(title: "Unrelated"), documents: [document]))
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
