import Foundation
import SQLite3

public extension SRSEngine {
    static func calculate(
        item: ReviewItem,
        quality: Int,
        at reviewDate: Date = Date(),
        calendar: Calendar = .current
    ) -> ReviewItem {
        review(item, grade: quality, at: reviewDate, calendar: calendar)
    }
}

public extension Database {
    private static let dueCardsInTopic = """
        FROM cards c WHERE c.topic_id = ?
        AND NOT EXISTS (
            SELECT 1 FROM review_items r WHERE r.card_id = c.id AND r.due_date > CAST(? AS REAL)
        )
        """

    func insertReviewItem(_ item: ReviewItem) throws {
        try upsertReviewItem(item)
    }

    func reviewItem(cardId: UUID) throws -> ReviewItem? {
        try withStatement("SELECT * FROM review_items WHERE card_id = ?") { statement in
            bind(cardId.uuidString, to: 1, in: statement)
            switch sqlite3_step(statement) {
            case SQLITE_DONE: return nil
            case SQLITE_ROW: return try decodeReviewItem(statement)
            default: throw DatabaseError.sqlite("Could not read the review schedule.")
            }
        }
    }

    internal func decodeReviewItem(_ statement: OpaquePointer) throws -> ReviewItem? {
        guard let id = text(statement, 0).flatMap(UUID.init(uuidString:)) else { return nil }
        var item = ReviewItem(
            cardId: id, easeFactor: double(statement, 1) ?? 2.5,
            intervalDays: int(statement, 2) ?? 0, repetitions: int(statement, 3) ?? 0,
            dueDate: Date(timeIntervalSince1970: double(statement, 4) ?? 0),
            lastReviewed: double(statement, 5).map(Date.init(timeIntervalSince1970:))
        )
        if sqlite3_column_count(statement) > 6, let data = text(statement, 6) {
            item.memory = try JSONDecoder().decode(ReviewMemory.self, from: Data(data.utf8))
            try item.validateSchedule()
        }
        return item
    }

    func dueCardsForTopic(id: UUID, date: Date = Date()) throws -> [NoteCard] {
        try cards(
            sql: "SELECT c.* \(Self.dueCardsInTopic) ORDER BY c.created_at",
            values: [id.uuidString, String(date.timeIntervalSince1970)]
        )
    }

    func dueCardIDsForTopic(id: UUID, date: Date = Date()) throws -> Set<UUID> {
        try withStatement("SELECT c.id \(Self.dueCardsInTopic)") { statement in
            bind(id.uuidString, to: 1, in: statement)
            bind(date.timeIntervalSince1970, to: 2, in: statement)
            var ids = Set<UUID>()
            while sqlite3_step(statement) == SQLITE_ROW {
                if let id = text(statement, 0).flatMap(UUID.init(uuidString:)) {
                    ids.insert(id)
                }
            }
            return ids
        }
    }

    @discardableResult
    func recordCardReview(id: UUID, quality: Int, deck: UUID? = nil, at date: Date = Date()) throws -> ReviewItem {
        guard let card = try getCard(id: id) else {
            throw DatabaseError.sqlite("Card not found: \(id.uuidString)")
        }
        let current = try reviewItem(cardId: id) ?? ReviewItem(cardId: id)
        guard !current.paused(at: date) else { throw CloudError.changed }
        let scope = deck.map { CloudID(.deck, $0) } ?? CloudID(.notebook, card.topicId)
        let updated = try current.scheduled(quality, using: reviewScheduler(scope), at: date)
        try insertReviewItem(updated)
        return updated
    }
}
