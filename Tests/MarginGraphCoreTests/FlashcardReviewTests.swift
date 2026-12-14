import XCTest
@testable import MarginGraphCore

final class FlashcardReviewTests: XCTestCase {
    func testReviewGradeLayoutMatchesDesktopAndWrapsByMeasuredLabel() {
        XCTAssertEqual(ReviewSessionLayout.sheet, CGSize(width: 680, height: 560))
        XCTAssertEqual(ReviewSessionLayout.contentWidth, 608)
        XCTAssertEqual(ReviewSessionLayout.gradeRowWidth, 436)
        XCTAssertEqual(ReviewSessionLayout.gradeWidth + ReviewSessionLayout.gradeSpacing, 112)
        for label in stride(from: CGFloat(44), through: 180, by: 0.5) {
            let four = label * 4 + 36
            let two = label * 2 + 12
            XCTAssertEqual(ReviewGradeRow.columns(width: four, label: label), 4)
            XCTAssertEqual(ReviewGradeRow.columns(width: four - 0.5, label: label), 2)
            XCTAssertEqual(ReviewGradeRow.columns(width: two, label: label), 2)
            XCTAssertEqual(ReviewGradeRow.columns(width: two - 0.5, label: label), 1)
        }
    }

    func testShelfReviewUsesDueCardsThenFallsBackOnlyToItsOwnMembers() throws {
        let db = try Database(inMemory: true)
        let topic = Topic(title: "Field notes")
        try db.insertTopic(topic)
        let first = NoteCard(topicId: topic.id, title: "Scheduled")
        let second = NoteCard(topicId: topic.id, title: "Due")
        let outside = NoteCard(topicId: topic.id, title: "Another card")
        for card in [first, second, outside] { try db.insertCard(card) }
        let deck = try db.createDeck(id: topic.id, title: "Practice")
        try db.addCardsToDeck(cardIds: [first.id, second.id], deckId: deck.id)
        let item = ReviewDeckItem(id: deck.id, title: deck.title, dueCount: 0, totalCount: 2, deckId: deck.id)
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        try db.insertReviewItem(ReviewItem(cardId: first.id, dueDate: now.addingTimeInterval(60)))
        try db.insertReviewItem(ReviewItem(cardId: second.id, dueDate: now))
        let prior = try db.reviewItem(cardId: second.id)

        func open(at date: Date) throws -> [UUID] {
            try db.transaction {
                try item.beginShelfReview(due: db.dueCardsForDeck(deckId: deck.id, date: date),
                                          all: db.cardsForDeck(deckId: deck.id), database: db, now: date).map(\.id)
            }
        }

        let earlier = now.addingTimeInterval(-10)
        XCTAssertEqual(try open(at: earlier), try db.cardsForDeck(deckId: deck.id).map(\.id))
        XCTAssertEqual(try db.allDeckReviews()[deck.id], earlier)
        XCTAssertEqual(try open(at: now), [second.id])
        XCTAssertEqual(try db.allDeckReviews()[deck.id], now)
        XCTAssertEqual(try db.reviewItem(cardId: second.id), prior)

        // A different window can delete the deck while its old tile is visible.
        try db.deleteDeck(id: deck.id)
        XCTAssertTrue(try open(at: now.addingTimeInterval(120)).isEmpty)
        XCTAssertEqual(try db.allDeckReviews()[deck.id], now)
        XCTAssertEqual(try db.cardsForTopic(id: topic.id).count, 3)
    }

    func testSharedReviewGradesAndIndexedLookup() throws {
        let db = try Database(inMemory: true)
        let topic = Topic(title: "Practice")
        let card = NoteCard(topicId: topic.id, title: "Question")
        try db.insertTopic(topic)
        try db.insertCard(card)
        XCTAssertEqual(ReviewGrade.allCases.map(\.rawValue), [1, 2, 4, 5])
        XCTAssertEqual(ReviewGrade.allCases.filter(\.successful), [.good, .easy])
        XCTAssertNil(try db.reviewItem(cardId: card.id))
        let first = try db.recordCardReview(id: card.id, quality: ReviewGrade.good.rawValue)
        let next = SRSEngine.calculate(item: first, quality: ReviewGrade.good.rawValue)
        XCTAssertEqual(next.intervalDays, 6)
        let hard = try db.recordCardReview(id: card.id, quality: ReviewGrade.hard.rawValue)
        XCTAssertEqual(hard.repetitions, 0)
        XCTAssertEqual(hard.intervalDays, 1)
        XCTAssertEqual(try db.reviewItem(cardId: card.id), try db.dueReviewItems(asOf: .distantFuture).first)
    }

    func testClozeParserMasksAndRevealsSupportedForms() {
        let text = "Alpha {{c1::beta}} gamma {{delta}} and [epsilon]."
        XCTAssertEqual(
            ClozeParser.masked(text),
            "Alpha [...] gamma [...] and [...]."
        )
        XCTAssertEqual(
            ClozeParser.revealed(text),
            "Alpha beta gamma delta and epsilon."
        )
    }

    func testDueCardsAndReviewStateTransitions() throws {
        let database = try Database(inMemory: true)
        let topic = Topic(title: "Review")
        try database.insertTopic(topic)

        let first = NoteCard(topicId: topic.id, title: "One")
        let second = NoteCard(topicId: topic.id, title: "Two")
        try database.insertCard(first)
        try database.insertCard(second)

        XCTAssertEqual(Set(try database.dueCardsForTopic(id: topic.id).map(\.id)), Set([first.id, second.id]))

        let reviewed = try database.recordCardReview(id: first.id, quality: 4)
        XCTAssertEqual(reviewed.cardId, first.id)
        XCTAssertEqual(reviewed.repetitions, 1)
        XCTAssertEqual(reviewed.intervalDays, 1)
        XCTAssertNotNil(reviewed.lastReviewed)

        let immediateDue = try database.dueCardsForTopic(id: topic.id, date: Date())
        XCTAssertFalse(immediateDue.contains(where: { $0.id == first.id }))
        XCTAssertTrue(immediateDue.contains(where: { $0.id == second.id }))

        let failed = try database.recordCardReview(id: first.id, quality: 1)
        XCTAssertEqual(failed.repetitions, 0)
        XCTAssertGreaterThanOrEqual(failed.easeFactor, 1.3)
    }

    func testDeepLinkRoundTrip() {
        let topicID = UUID()
        let card = NoteCard(topicId: topicID, title: "Linked")

        XCTAssertEqual(
            DeepLinkHandler.parse(card.deepLinkURL),
            .openCard(cardId: card.id)
        )

        let topicURL = DeepLinkHandler.url(forTopic: topicID)
        XCTAssertEqual(
            DeepLinkHandler.parse(topicURL),
            .openTopic(topicId: topicID)
        )

        XCTAssertNil(DeepLinkHandler.parse(URL(string: "https://example.com/note/\(card.id)")!))
    }

    func testAnkiExporterTSV() {
        let topic = Topic(title: "Deck")
        let card = NoteCard(
            topicId: topic.id,
            bookMD5: "book-md5",
            title: "Card",
            highlightText: "The {{c1::answer}} is hidden.",
            notesText: "Extra notes",
            startPage: 4,
            tags: ["tag1", "tag2"]
        )

        let output = AnkiExporter.export(topic: topic, cards: [card])
        let lines = output.split(separator: "\n", omittingEmptySubsequences: true)

        XCTAssertEqual(String(lines[0]), "Front\tBack\tTags\tSourceBook\tPage")
        XCTAssertTrue(String(lines[1]).contains("The [...] is hidden."))
        XCTAssertTrue(String(lines[1]).contains("The answer is hidden.<br><br>Extra notes"))
        XCTAssertTrue(String(lines[1]).contains("tag1 tag2"))
        XCTAssertTrue(String(lines[1]).contains("book-md5"))
        XCTAssertTrue(String(lines[1]).hasSuffix("\t5"))
    }

    func testDatabaseDocumentLookupByMD5AndID() throws {
        let database = try Database(inMemory: true)
        let doc = Document(title: "Sample Book", filePath: "/path/to/sample.pdf", md5: "sample-md5-123", totalPages: 42)
        try database.insertDocument(doc)

        let byMD5 = try database.document(byMD5: "sample-md5-123")
        XCTAssertNotNil(byMD5)
        XCTAssertEqual(byMD5?.title, "Sample Book")
        XCTAssertEqual(byMD5?.totalPages, 42)

        let byID = try database.document(id: doc.id)
        XCTAssertNotNil(byID)
        XCTAssertEqual(byID?.md5, "sample-md5-123")

        let nonexistent = try database.document(byMD5: "non-existent-md5")
        XCTAssertNil(nonexistent)
    }

    func testJumpToPDFTargetComputation() {
        let card = NoteCard(
            topicId: UUID(),
            bookMD5: "test-book-md5",
            title: "Test Note",
            startPage: 3,
            highlightRects: [
                HighlightRect(page: 3, x: 50, y: 120, width: 200, height: 16),
                HighlightRect(page: 3, x: 50, y: 100, width: 180, height: 16)
            ]
        )
        XCTAssertEqual(card.startPage, 3)
        XCTAssertEqual(card.highlightRects.count, 2)
        let bounds = card.highlightRects.reduce(CGRect.null) { $0.union(CGRect(x: $1.x, y: $1.y, width: $1.width, height: $1.height)) }
        XCTAssertEqual(bounds.minX, 50)
        XCTAssertEqual(bounds.minY, 100)
        XCTAssertEqual(bounds.maxX, 250)
        XCTAssertEqual(bounds.maxY, 136)
    }
}
