import Foundation
import SQLite3

public extension Database {
    func createDeck(id: UUID = UUID(), title: String) throws -> CardDeck {
        let deck = CardDeck(id: id, title: title)
        try withStatement("INSERT OR REPLACE INTO card_decks(id, title, created_at, updated_at) VALUES(?, ?, ?, ?)") { stmt in
            bind(deck.id.uuidString, to: 1, in: stmt)
            bind(deck.title, to: 2, in: stmt)
            bind(deck.createdAt.timeIntervalSince1970, to: 3, in: stmt)
            bind(deck.updatedAt.timeIntervalSince1970, to: 4, in: stmt)
            try requireDone(stmt)
        }
        return deck
    }

    func allDecks() throws -> [CardDeck] {
        try withStatement("SELECT id, title, created_at, updated_at FROM card_decks ORDER BY created_at DESC") { stmt in
            var results: [CardDeck] = []
            while sqlite3_step(stmt) == SQLITE_ROW {
                if let idStr = text(stmt, 0), let id = UUID(uuidString: idStr),
                   let title = text(stmt, 1) {
                    let createdAt = Date(timeIntervalSince1970: double(stmt, 2) ?? 0)
                    let updatedAt = Date(timeIntervalSince1970: double(stmt, 3) ?? 0)
                    results.append(CardDeck(id: id, title: title, createdAt: createdAt, updatedAt: updatedAt))
                }
            }
            return results
        }
    }

    func getDeck(id: UUID) throws -> CardDeck? {
        try withStatement("SELECT id, title, created_at, updated_at FROM card_decks WHERE id = ?") { stmt in
            bind(id.uuidString, to: 1, in: stmt)
            if sqlite3_step(stmt) == SQLITE_ROW {
                if let idStr = text(stmt, 0), let id = UUID(uuidString: idStr),
                   let title = text(stmt, 1) {
                    let createdAt = Date(timeIntervalSince1970: double(stmt, 2) ?? 0)
                    let updatedAt = Date(timeIntervalSince1970: double(stmt, 3) ?? 0)
                    return CardDeck(id: id, title: title, createdAt: createdAt, updatedAt: updatedAt)
                }
            }
            return nil
        }
    }

    func updateDeck(_ deck: CardDeck) throws {
        try withStatement("UPDATE card_decks SET title = ?, updated_at = ? WHERE id = ?") { stmt in
            bind(deck.title, to: 1, in: stmt)
            bind(deck.updatedAt.timeIntervalSince1970, to: 2, in: stmt)
            bind(deck.id.uuidString, to: 3, in: stmt)
            try requireDone(stmt)
        }
    }

    func deleteDeck(id: UUID) throws {
        try withStatement("DELETE FROM card_decks WHERE id = ?") { stmt in
            bind(id.uuidString, to: 1, in: stmt)
            try requireDone(stmt)
        }
    }

    func addCardsToDeck(cardIds: [UUID], deckId: UUID) throws {
        let now = Date().timeIntervalSince1970
        for cardId in cardIds {
            try withStatement("INSERT OR IGNORE INTO deck_cards(deck_id, card_id, created_at) VALUES(?, ?, ?)") { stmt in
                bind(deckId.uuidString, to: 1, in: stmt)
                bind(cardId.uuidString, to: 2, in: stmt)
                bind(now, to: 3, in: stmt)
                try requireDone(stmt)
            }
            // Ensure card has a review item initialized for SRS review
            if try reviewItem(cardId: cardId) == nil {
                try insertReviewItem(ReviewItem(cardId: cardId, dueDate: Date()))
            }
        }
        // Update deck's updated_at timestamp
        try withStatement("UPDATE card_decks SET updated_at = ? WHERE id = ?") { stmt in
            bind(now, to: 1, in: stmt)
            bind(deckId.uuidString, to: 2, in: stmt)
            try requireDone(stmt)
        }
    }

    /// The Mac deck picker also offers notebooks. Materialize that snapshot only
    /// when the user chooses it, in the same transaction as the selected branch.
    func addBranch(_ ids: [UUID], topic: UUID, deck: UUID?, title: String?, allowsNotebook: Bool = false) throws {
        try transaction {
            guard !ids.isEmpty else { throw DatabaseError.open("Choose a card to add.") }
            for id in ids {
                guard try getCard(id: id)?.topicId == topic else {
                    throw DatabaseError.open("A card is no longer in this notebook. Reopen the map and try again.")
                }
            }
            let target: UUID
            if let deck {
                if try getDeck(id: deck) == nil {
                    guard allowsNotebook, let notebook = try getTopic(id: deck) else {
                        throw DatabaseError.open("This deck is no longer available.")
                    }
                    _ = try createDeck(id: deck, title: notebook.title)
                    try addCardsToDeck(cardIds: cardsForTopic(id: deck).map(\.id), deckId: deck)
                }
                target = deck
            } else if let name = title?.trimmingCharacters(in: .whitespacesAndNewlines), !name.isEmpty {
                target = try createDeck(title: name).id
            } else {
                throw DatabaseError.open("Choose an existing deck or enter a new deck name.")
            }
            try addCardsToDeck(cardIds: ids, deckId: target)
        }
    }

    func removeCardsFromDeck(cardIds: [UUID], deckId: UUID) throws {
        guard !cardIds.isEmpty else { return }
        try withReviewTagSavepoint {
            let key = try reviewTagRules().first { $0.value.deck == deckId && $0.value.enabled }?.key
            for cardId in cardIds {
                guard try deleteDeckMembership(cardId: cardId, deckId: deckId),
                      let key, let tags = try storedCardTags(cardId) else { continue }
                let remaining = tags.filter { ReviewTags.key($0) != key }
                guard remaining.count != tags.count else { continue }
                // Change only the source tag. Other edits and the card's
                // schedule survive removal, even from its last deck.
                let json = String(decoding: try JSONEncoder().encode(remaining), as: UTF8.self)
                try withStatement("UPDATE cards SET tags=?, updated_at=? WHERE id=?") { stmt in
                    bind(json, to: 1, in: stmt)
                    bind(Date().timeIntervalSince1970, to: 2, in: stmt)
                    bind(cardId.uuidString, to: 3, in: stmt)
                    try requireDone(stmt)
                }
            }
        }
    }

    // Card edits and history replay already own the tag values. Only an
    // explicit removal from the deck should propagate back to the card.
    @discardableResult
    internal func deleteDeckMembership(cardId: UUID, deckId: UUID) throws -> Bool {
        try withStatement("DELETE FROM deck_cards WHERE deck_id = ? AND card_id = ?") { stmt in
            bind(deckId.uuidString, to: 1, in: stmt)
            bind(cardId.uuidString, to: 2, in: stmt)
            try requireDone(stmt)
            return sqlite3_changes(sqlite3_db_handle(stmt)) > 0
        }
    }

    func cardsForDeck(deckId: UUID) throws -> [NoteCard] {
        let sql = """
        SELECT c.*
        FROM cards c
        INNER JOIN deck_cards dc ON c.id = dc.card_id
        WHERE dc.deck_id = ?
        ORDER BY dc.created_at ASC
        """
        return try withStatement(sql) { stmt in
            bind(deckId.uuidString, to: 1, in: stmt)
            var results: [NoteCard] = []
            while sqlite3_step(stmt) == SQLITE_ROW {
                if let card = try decodeCard(stmt) {
                    results.append(card)
                }
            }
            return results
        }
    }

    func dueCardsForDeck(deckId: UUID, date: Date = Date()) throws -> [NoteCard] {
        try cards(sql: """
            SELECT c.* FROM cards c JOIN deck_cards dc ON dc.card_id=c.id
            LEFT JOIN review_items r ON r.card_id=c.id
            WHERE dc.deck_id=? AND (r.due_date IS NULL OR r.due_date<=CAST(? AS REAL))
            ORDER BY dc.created_at
            """, values: [deckId.uuidString, String(date.timeIntervalSince1970)])
    }

    func deckCardCounts() throws -> [UUID: Int] {
        try withStatement("SELECT deck_id, count(card_id) FROM deck_cards GROUP BY deck_id") { stmt in
            var counts: [UUID: Int] = [:]
            while sqlite3_step(stmt) == SQLITE_ROW {
                if let idStr = text(stmt, 0), let id = UUID(uuidString: idStr) {
                    counts[id] = int(stmt, 1) ?? 0
                }
            }
            return counts
        }
    }

    func dueDeckCardCounts(date: Date = Date()) throws -> [UUID: Int] {
        try withStatement("""
            SELECT d.id, count(CASE WHEN r.due_date IS NULL OR r.due_date<=? THEN c.id END)
            FROM card_decks d LEFT JOIN deck_cards dc ON d.id=dc.deck_id
            LEFT JOIN cards c ON c.id=dc.card_id LEFT JOIN review_items r ON r.card_id=c.id
            GROUP BY d.id
            """) { stmt in
            bind(date.timeIntervalSince1970, to: 1, in: stmt)
            var counts: [UUID: Int] = [:]
            while sqlite3_step(stmt) == SQLITE_ROW {
                if let id = text(stmt, 0).flatMap(UUID.init(uuidString:)) { counts[id] = int(stmt, 1) ?? 0 }
            }
            return counts
        }
    }

    func recordDeckReview(id: UUID, date: Date = Date()) throws {
        try withStatement("INSERT OR REPLACE INTO deck_reviews(deck_id, last_reviewed) VALUES(?, ?)") { stmt in
            bind(id.uuidString, to: 1, in: stmt)
            bind(date.timeIntervalSince1970, to: 2, in: stmt)
            try requireDone(stmt)
        }
    }

    func allDeckReviews() throws -> [UUID: Date] {
        try withStatement("SELECT deck_id, last_reviewed FROM deck_reviews") { stmt in
            var result: [UUID: Date] = [:]
            while sqlite3_step(stmt) == SQLITE_ROW {
                if let idStr = text(stmt, 0), let id = UUID(uuidString: idStr) {
                    let time = double(stmt, 1) ?? 0
                    result[id] = Date(timeIntervalSince1970: time)
                }
            }
            return result
        }
    }
}

// A custom deck can reuse a notebook ID. Accept only actual card_decks
// snapshots, and keep notebook cards and review_items intact.
extension Database {
    func removeReviewDecks(_ decks: [CardDeck]) throws {
        try transaction(immediate: true) {
            for deck in decks {
                try checkDeck(deck)
                try deleteDeck(id: deck.id)
            }
        }
    }

    private func checkDeck(_ deck: CardDeck) throws {
        guard let current = try getDeck(id: deck.id), current.title == deck.title,
              current.createdAt.timeIntervalSince1970 == deck.createdAt.timeIntervalSince1970,
              current.updatedAt.timeIntervalSince1970 == deck.updatedAt.timeIntervalSince1970 else {
            throw DatabaseError.open("A deck changed. Reopen the shelf and try again.")
        }
    }

    func reviewDeckMembers(_ id: UUID) throws -> Set<UUID> {
        try withStatement("SELECT card_id FROM deck_cards WHERE deck_id = ?") { statement in
            bind(id.uuidString, to: 1, in: statement)
            var result = Set<UUID>()
            while true {
                switch sqlite3_step(statement) {
                case SQLITE_ROW:
                    if let value = text(statement, 0), let card = UUID(uuidString: value) { result.insert(card) }
                case SQLITE_DONE: return result
                default: throw DatabaseError.open("Could not load the cards in this deck.")
                }
            }
        }
    }

    func saveReviewDeck(_ existing: CardDeck?, title: String, original: Set<UUID>, members: Set<UUID>) throws {
        let name = title.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty else { throw DatabaseError.open("Enter a deck name.") }
        try transaction(immediate: true) {
            let id: UUID
            if var deck = existing {
                try checkDeck(deck)
                guard try reviewDeckMembers(deck.id) == original else {
                    throw DatabaseError.open("The cards in this deck changed. Reopen the deck and try again.")
                }
                deck.title = name
                deck.updatedAt = Date()
                try updateDeck(deck)
                id = deck.id
                try removeCardsFromDeck(cardIds: Array(original.subtracting(members)), deckId: id)
            } else {
                id = try createDeck(title: name).id
            }
            let added = existing == nil ? members : members.subtracting(original)
            if !added.isEmpty { try addCardsToDeck(cardIds: added.sorted { $0.uuidString < $1.uuidString }, deckId: id) }
        }
    }
}

// Tags belong to a library. A disabled rule retains its deck ID so a later
// opt-in resumes the same deck, even after the user has renamed it.
struct ReviewTags: Sendable {
    var names: [String: String] = [:]
    var enabled: [String: UUID] = [:]

    static func name(_ raw: String) -> String {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        return String(trimmed.drop(while: { $0 == "#" })).trimmingCharacters(in: .whitespacesAndNewlines)
    }

    static func key(_ raw: String) -> String {
        name(raw).lowercased().precomposedStringWithCanonicalMapping
    }

    static func eligible(_ card: NoteCard) -> Bool {
        !MindMapLayers.isAnchor(card) || !card.notesText.isEmpty || card.startPage != nil || card.videoStartTime != nil
    }
}

extension Database {
    private func reviewTagRules() throws -> [String: (name: String, deck: UUID, enabled: Bool)] {
        try withStatement("SELECT tag_key, name, deck_id, enabled FROM review_tags") { statement in
            var rules: [String: (String, UUID, Bool)] = [:]
            while true {
                let status = sqlite3_step(statement)
                if status == SQLITE_DONE { return rules }
                guard status == SQLITE_ROW, let key = text(statement, 0), let name = text(statement, 1),
                      let deck = text(statement, 2).flatMap(UUID.init(uuidString:)) else {
                    throw DatabaseError.sqlite("Could not read review tags.")
                }
                rules[key] = (name, deck, int(statement, 3) == 1)
            }
        }
    }

    private func forEachTaggedCard(_ visit: (UUID, [String]) -> Void) throws {
        try withStatement("SELECT topic_id, tags FROM cards WHERE tags <> '[]'") { statement in
            let decoder = JSONDecoder()
            while true {
                let status = sqlite3_step(statement)
                if status == SQLITE_DONE { return }
                guard status == SQLITE_ROW else { throw DatabaseError.sqlite("Could not read card tags.") }
                guard let topic = text(statement, 0).flatMap(UUID.init(uuidString:)), let raw = text(statement, 1),
                      let tags = try? decoder.decode([String].self, from: Data(raw.utf8)) else { continue }
                visit(topic, tags)
            }
        }
    }

    func reviewTags() throws -> ReviewTags {
        try transaction {
            var result = ReviewTags()
            for (key, rule) in try reviewTagRules() {
                result.names[key] = rule.name
                if rule.enabled { result.enabled[key] = rule.deck }
            }
            try forEachTaggedCard { _, tags in
                for tag in tags {
                    let key = ReviewTags.key(tag)
                    if !key.isEmpty && result.names[key] == nil { result.names[key] = ReviewTags.name(tag) }
                }
            }
            return result
        }
    }

    func saveReviewTags(_ names: [String], original: [String: UUID]) throws {
        try transaction(immediate: true) {
            let rules = try reviewTagRules()
            guard rules.compactMapValues({ $0.enabled ? $0.deck : nil }) == original else {
                throw DatabaseError.open("Review tags changed. Reopen Review by Tag and try again.")
            }
            var selected: [String: String] = [:]
            for name in names {
                let key = ReviewTags.key(name)
                if !key.isEmpty && selected[key] == nil { selected[key] = ReviewTags.name(name) }
            }
            for (key, rule) in rules where rule.enabled != (selected[key] != nil) {
                try withStatement("UPDATE review_tags SET enabled=? WHERE tag_key=?") { statement in
                    bind(rule.enabled ? 0 : 1, to: 1, in: statement)
                    bind(key, to: 2, in: statement)
                    try requireDone(statement)
                }
            }
            var added: [String: UUID] = [:]
            for (key, name) in selected where original[key] == nil {
                if let rule = rules[key] {
                    added[key] = rule.deck
                } else {
                    let deck = try createDeck(title: "#" + name)
                    try withStatement("INSERT INTO review_tags(tag_key,name,enabled,deck_id) VALUES(?,?,1,?)") { statement in
                        bind(key, to: 1, in: statement)
                        bind(name, to: 2, in: statement)
                        bind(deck.id.uuidString, to: 3, in: statement)
                        try requireDone(statement)
                    }
                    added[key] = deck.id
                }
            }
            guard !added.isEmpty else { return }
            // Only decode notebooks with matches. Root detection needs the
            // complete tree, including untagged parents and siblings.
            var topics = Set<UUID>()
            try forEachTaggedCard { topic, tags in
                if tags.contains(where: { added[ReviewTags.key($0)] != nil }) { topics.insert(topic) }
            }
            var matches: [UUID: [UUID]] = [:]
            for topic in topics {
                let cards = NoteCard.filterMarginNoteDocumentRootCard(from: try cardsForTopic(id: topic))
                for card in cards where ReviewTags.eligible(card) {
                    for deck in Set(card.tags.compactMap({ added[ReviewTags.key($0)] })) {
                        matches[deck, default: []].append(card.id)
                    }
                }
            }
            for (deck, ids) in matches { try addCardsToDeck(cardIds: ids, deckId: deck) }
        }
    }

    private func storedCardTags(_ id: UUID) throws -> [String]? {
        try withStatement("SELECT tags FROM cards WHERE id=?") { statement in
            bind(id.uuidString, to: 1, in: statement)
            switch sqlite3_step(statement) {
            case SQLITE_DONE: return nil
            case SQLITE_ROW:
                guard let raw = text(statement, 0), raw != "[]" else { return [] }
                return try JSONDecoder().decode([String].self, from: Data(raw.utf8))
            default: throw DatabaseError.sqlite("Could not read the card’s tags.")
            }
        }
    }

    func reviewDeckChanges(for card: NoteCard) throws -> (added: [UUID], removed: [UUID]) {
        let active = try reviewTagRules().filter { $0.value.enabled }
        guard !active.isEmpty else { return ([], []) }
        // Compare tags before the upsert, including when the last tag was
        // cleared. Avoid decoding the full card and its annotations on every save.
        let previous = try storedCardTags(card.id)
        // Only changes to a tag affect its deck. Unrelated saves must still
        // respect manual deck edits and tags with equivalent spellings.
        let old = Set((previous ?? []).map(ReviewTags.key))
        let new = Set(card.tags.map(ReviewTags.key))
        let removed = old.subtracting(new).compactMap { active[$0]?.deck }
        let added = new.subtracting(old).compactMap { active[$0]?.deck }
        guard !added.isEmpty, ReviewTags.eligible(card) else { return ([], removed) }
        if previous != nil && card.groupNoteId == nil && card.mapOrder == nil && card.notesText.isEmpty
            && card.highlightText.isEmpty && card.startPage == nil {
            let cards = try cardsForTopic(id: card.topicId).map { $0.id == card.id ? card : $0 }
            guard NoteCard.filterMarginNoteDocumentRootCard(from: cards).contains(where: { $0.id == card.id })
            else { return ([], removed) }
        }
        return (added, removed)
    }
}
