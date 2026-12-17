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

extension FlashcardReviewTests {
    func testReviewTagsBackfillAndEnrollNewMatchesWithoutResettingProgress() throws {
        let db = try Database(inMemory: true)
        let a = Topic(title: "Books"), b = Topic(title: "Lectures")
        try db.insertTopic(a)
        try db.insertTopic(b)
        let manual = try db.createDeck(title: "#Important")
        let root = NoteCard(topicId: a.id, title: "Document", tags: ["Important"])
        let old = NoteCard(topicId: a.id, title: "Old", groupNoteId: root.id, tags: ["Important", "#IMPORTANT"])
        var other = NoteCard(topicId: b.id, title: "#Important", notesText: "#Important", tags: ["Unimportant"])
        let anchor = NoteCard(topicId: b.id, title: "Child Map 1", mindLinks: [other.id], tags: ["Important"])
        for card in [root, old, other, anchor] { try db.insertCard(card) }
        _ = try db.recordCardReview(id: old.id, quality: ReviewGrade.easy.rawValue)
        let progress = try db.reviewItem(cardId: old.id)
        let initial = try db.reviewTags()
        XCTAssertNotNil(initial.names["important"])
        try db.saveReviewTags([" #Important ", "important", "#Résumé", "#"], original: initial.enabled)
        let rules = try db.reviewTags().enabled
        XCTAssertEqual(rules.count, 2)
        let important = try XCTUnwrap(rules["important"])
        let second = try XCTUnwrap(rules["résumé"])
        XCTAssertNotEqual(important, manual.id)
        XCTAssertTrue(try db.reviewDeckMembers(manual.id).isEmpty)
        XCTAssertEqual(try db.reviewDeckMembers(important), [old.id])
        XCTAssertEqual(try db.reviewItem(cardId: old.id), progress)
        XCTAssertNil(try db.reviewItem(cardId: other.id))
        XCTAssertNil(try db.reviewItem(cardId: root.id))
        XCTAssertTrue(try db.reviewDeckMembers(second).isEmpty)

        let new = NoteCard(topicId: b.id, notesText: "New", tags: ["#important", "RE\u{301}SUME\u{301}"])
        try db.transaction { try db.insertCard(new) }
        let firstSchedule = try XCTUnwrap(db.reviewItem(cardId: new.id))
        XCTAssertNil(firstSchedule.lastReviewed)
        XCTAssertLessThanOrEqual(firstSchedule.dueDate, Date())
        other.tags.append("IMPORTANT")
        try db.updateCard(other)
        XCTAssertEqual(try db.reviewDeckMembers(important), [new.id, old.id, other.id])
        XCTAssertEqual(try db.reviewDeckMembers(second), [new.id])
        XCTAssertEqual(try db.dueCardsForDeck(deckId: important).count, 2)
        XCTAssertEqual(try db.reviewItem(cardId: new.id), firstSchedule)
        try db.removeCardsFromDeck(cardIds: [other.id], deckId: important)
        other = try XCTUnwrap(db.getCard(id: other.id))
        XCTAssertEqual(other.tags, ["Unimportant"])
        other.notesText = "Unrelated edit"
        try db.updateCard(other)
        XCTAssertFalse(try db.reviewDeckMembers(important).contains(other.id))
        other.tags.append("Important")
        try db.updateCard(other)
        XCTAssertTrue(try db.reviewDeckMembers(important).contains(other.id))
    }

    func testDeckRemovalClearsOnlyItsLinkedTagAndKeepsHistory() throws {
        let db = try Database(inMemory: true)
        let topic = Topic(title: "Reading")
        try db.insertTopic(topic)
        let card = NoteCard(topicId: topic.id, notesText: "#Important", tags: ["#Important", "Later", "IMPORTANT", "Unimportant"])
        let second = NoteCard(topicId: topic.id, notesText: "Second", tags: ["important"])
        try db.insertCard(card)
        try db.insertCard(second)
        try db.saveReviewTags(["Important", "Later"], original: [:])
        let rules = try db.reviewTags().enabled
        let important = try XCTUnwrap(rules["important"])
        let later = try XCTUnwrap(rules["later"])
        let manual = try db.createDeck(title: "#Important")
        try db.addCardsToDeck(cardIds: [card.id], deckId: manual.id)
        try db.removeCardsFromDeck(cardIds: [card.id], deckId: manual.id)
        XCTAssertEqual(try db.getCard(id: card.id)?.tags, card.tags)

        _ = try db.recordCardReview(id: card.id, quality: ReviewGrade.good.rawValue)
        let history = try XCTUnwrap(db.reviewItem(cardId: card.id))
        let lastDeckHistory = try XCTUnwrap(db.reviewItem(cardId: second.id))
        var renamed = try XCTUnwrap(db.getDeck(id: important))
        renamed.title = "Priority"
        try db.updateDeck(renamed)
        try db.saveReviewDeck(renamed, title: renamed.title, original: [card.id, second.id], members: [])
        XCTAssertTrue(try db.reviewDeckMembers(important).isEmpty)
        XCTAssertEqual(try db.reviewDeckMembers(later), [card.id])
        var edited = try XCTUnwrap(db.getCard(id: card.id))
        XCTAssertEqual(edited.tags, ["Later", "Unimportant"])
        XCTAssertEqual(edited.notesText, card.notesText)
        XCTAssertEqual(try db.getCard(id: second.id)?.tags, [])
        XCTAssertEqual(try db.reviewItem(cardId: card.id), history)
        XCTAssertEqual(try db.reviewItem(cardId: second.id), lastDeckHistory)

        edited.tags.append("Important")
        try db.updateCard(edited)
        XCTAssertEqual(try db.reviewDeckMembers(important), [card.id])
        XCTAssertEqual(try db.reviewItem(cardId: card.id), history)
        try db.saveReviewTags(["Later"], original: rules)
        try db.removeCardsFromDeck(cardIds: [card.id], deckId: important)
        XCTAssertEqual(try db.getCard(id: card.id)?.tags, edited.tags)
        try db.saveReviewTags(["Later", "Important"], original: ["later": later])
        try db.deleteDeck(id: important)
        XCTAssertEqual(try db.getCard(id: card.id)?.tags, edited.tags)
    }

    func testDeckRemovalRollsBackMembershipAndTagsTogether() throws {
        let db = try Database(inMemory: true)
        let topic = Topic(title: "Atomic removal")
        try db.insertTopic(topic)
        try db.saveReviewTags(["Important"], original: [:])
        let deck = try XCTUnwrap(db.reviewTags().enabled["important"])
        let first = NoteCard(topicId: topic.id, notesText: "First", tags: ["Important"])
        let second = NoteCard(topicId: topic.id, notesText: "Second", tags: ["Important"])
        try db.insertCard(first)
        try db.insertCard(second)
        try db.execute("""
            CREATE TRIGGER reject_tag BEFORE UPDATE OF tags ON cards WHEN OLD.notes_text='Second'
            BEGIN SELECT RAISE(ABORT, 'test'); END
            """)
        let ids = [first.id, second.id]
        XCTAssertThrowsError(try db.removeCardsFromDeck(cardIds: ids, deckId: deck))
        XCTAssertEqual(try db.reviewDeckMembers(deck), Set(ids))
        for id in ids { XCTAssertEqual(try db.getCard(id: id)?.tags, ["Important"]) }
        try db.deleteDeckMembership(cardId: first.id, deckId: deck)
        try db.removeCardsFromDeck(cardIds: [first.id], deckId: deck)
        XCTAssertEqual(try db.getCard(id: first.id)?.tags, first.tags)
    }

    func testRemovingReviewTagsKeepsOtherDecksAndGradedSchedule() throws {
        let db = try Database(inMemory: true)
        let topic = Topic(title: "Notebook")
        try db.insertTopic(topic)
        var card = NoteCard(topicId: topic.id, notesText: "Question", tags: ["#Important", "IMPORTANT", "Later"])
        try db.insertCard(card)
        try db.saveReviewTags(["Important", "Later"], original: [:])
        let rules = try db.reviewTags().enabled
        let important = try XCTUnwrap(rules["important"])
        let later = try XCTUnwrap(rules["later"])
        let manual = try db.createDeck(title: "#Important")
        try db.addCardsToDeck(cardIds: [card.id], deckId: manual.id)
        _ = try db.recordCardReview(id: card.id, quality: ReviewGrade.good.rawValue)
        let history = try XCTUnwrap(db.reviewItem(cardId: card.id))
        XCTAssertNotNil(history.lastReviewed)

        card.tags = ["important", "Later"]
        try db.updateCard(card)
        XCTAssertEqual(try db.reviewDeckMembers(important), [card.id])
        card.tags = ["Later"]
        try db.updateCard(card)
        XCTAssertTrue(try db.reviewDeckMembers(important).isEmpty)
        XCTAssertEqual(try db.reviewDeckMembers(later), [card.id])
        XCTAssertEqual(try db.reviewDeckMembers(manual.id), [card.id])
        try db.removeCardsFromDeck(cardIds: [card.id], deckId: manual.id)

        card.tags = []
        try db.updateCard(card)
        XCTAssertTrue(try db.reviewDeckMembers(later).isEmpty)
        XCTAssertEqual(try db.reviewItem(cardId: card.id), history)
        card.tags = ["#IMPORTANT"]
        try db.updateCard(card)
        XCTAssertEqual(try db.reviewDeckMembers(important), [card.id])
        XCTAssertTrue(try db.dueCardsForDeck(deckId: important).isEmpty)
        XCTAssertEqual(try db.reviewItem(cardId: card.id), history)
    }

    func testReviewTagUpgradePauseResumeRenameAndDelete() throws {
        let db = try Database(inMemory: true)
        let topic = Topic(title: "Notebook")
        try db.insertTopic(topic)
        let card = NoteCard(topicId: topic.id, title: "First", tags: ["Priority"])
        try db.insertCard(card)
        try db.execute("DROP TABLE review_tags; PRAGMA user_version = 17")
        try db.initializeSchema()
        try db.saveReviewTags(["Priority"], original: [:])
        let original = try db.reviewTags().enabled
        let id = try XCTUnwrap(original["priority"])
        var deck = try XCTUnwrap(db.getDeck(id: id))
        deck.title = "Renamed"
        try db.updateDeck(deck)
        try db.saveReviewTags([], original: original)
        XCTAssertThrowsError(try db.saveReviewTags(["New"], original: original))
        let next = NoteCard(topicId: topic.id, title: "Next", tags: ["priority"])
        try db.insertCard(next)
        XCTAssertEqual(try db.reviewDeckMembers(id), [card.id])
        try db.saveReviewTags(["#priority"], original: [:])
        XCTAssertEqual(try db.reviewTags().enabled, original)
        XCTAssertEqual(try db.reviewDeckMembers(id), [card.id, next.id])
        XCTAssertEqual(try db.allDecks().map(\.title), ["Renamed"])
        try db.deleteDeck(id: id)
        XCTAssertTrue(try db.reviewTags().enabled.isEmpty)
        XCTAssertNotNil(try db.reviewItem(cardId: card.id))
        try db.insertCard(NoteCard(topicId: topic.id, title: "Third", tags: ["priority"]))
        XCTAssertTrue(try db.allDecks().isEmpty)
    }

    func testReviewTagEnrollmentRollsBackWithCardOrRule() throws {
        let db = try Database(inMemory: true)
        let topic = Topic(title: "Atomic")
        try db.insertTopic(topic)
        var card = NoteCard(topicId: topic.id, title: "Card", tags: ["A"])
        try db.insertCard(card)
        try db.execute("CREATE TRIGGER reject_review BEFORE INSERT ON review_items BEGIN SELECT RAISE(ABORT, 'test'); END")
        XCTAssertThrowsError(try db.saveReviewTags(["A"], original: [:]))
        XCTAssertTrue(try db.allDecks().isEmpty)
        XCTAssertTrue(try db.reviewTags().enabled.isEmpty)
        try db.saveReviewTags(["B"], original: [:])
        card.tags.append("B")
        XCTAssertThrowsError(try db.updateCard(card))
        XCTAssertEqual(try db.getCard(id: card.id)?.tags, ["A"])
        XCTAssertTrue(try db.deckCardCounts().isEmpty)
        try db.execute("DROP TRIGGER reject_review")
        try db.updateCard(card)
        XCTAssertNotNil(try db.reviewItem(cardId: card.id))
        let deck = try XCTUnwrap(db.reviewTags().enabled["b"])
        try db.execute("CREATE TRIGGER reject_removal BEFORE DELETE ON deck_cards BEGIN SELECT RAISE(ABORT, 'test'); END")
        card.tags = []
        XCTAssertThrowsError(try db.updateCard(card))
        XCTAssertEqual(try db.getCard(id: card.id)?.tags, ["A", "B"])
        XCTAssertEqual(try db.reviewDeckMembers(deck), [card.id])
    }
}
