import Foundation
import SQLite3

enum ReviewScheduler: String, Codable, CaseIterable, Sendable {
    case sm2 = "SM-2", fsrs = "FSRS"
}

struct ReviewPreference: Codable, Equatable, Sendable {
    // A dated nil resets a deck to inheritance, even on offline peers.
    let scheduler: ReviewScheduler?
    let updated: Date
}

struct ReviewMemory: Codable, Hashable, Sendable {
    struct Attempt: Codable, Hashable, Sendable {
        let date: Date
        let quality: Int
    }

    var stability: Double?
    var difficulty: Double?
    var originalDue: Date?
    var pausedUntil: Date?
    var attempts: [Attempt] = []
    var changed: Date

    var lapses: Int { attempts.filter { $0.quality <= 1 }.count }
    var valid: Bool {
        (stability == nil) == (difficulty == nil)
            && (0.001...1e9).contains(stability ?? 1) && (1...10).contains(difficulty ?? 1)
            && (originalDue == nil) == (pausedUntil == nil)
            && attempts.allSatisfy { (0...5).contains($0.quality) }
    }
}

extension ReviewItem {
    var leech: Bool { (memory?.lapses ?? 0) >= 8 }
    func paused(at now: Date) -> Bool { (memory?.pausedUntil ?? .distantPast) > now }

    func validateSchedule() throws {
        guard (1...100).contains(easeFactor), (0...1_000_000).contains(intervalDays),
              (0...1_000_000).contains(repetitions), memory?.valid != false else {
            throw DatabaseError.sqlite("Invalid review schedule.")
        }
    }

    func scheduled(_ quality: Int, using scheduler: ReviewScheduler, at date: Date,
                   calendar: Calendar = .current) -> ReviewItem {
        let grade = min(5, max(0, quality))
        var state = memory ?? ReviewMemory(changed: date)
        state.pausedUntil = nil
        state.originalDue = nil
        state.changed = date
        state.attempts.append(.init(date: date, quality: grade))
        var next: ReviewItem
        switch scheduler {
        case .sm2:
            next = SRSEngine.sm2(self, grade: grade, at: date, calendar: calendar)
            state.stability = nil
            state.difficulty = nil
        case .fsrs:
            let rating = grade <= 1 ? 1 : grade == 2 ? 2 : grade == 5 ? 4 : 3
            let elapsed = max(0, floor(date.timeIntervalSince(lastReviewed ?? date) / 86400))
            let (stability, difficulty) = FSRS.update(state, rating: rating, days: elapsed)
            state.stability = stability
            state.difficulty = difficulty
            next = self
            next.lastReviewed = date
            next.repetitions = rating == 1 ? 0 : repetitions + 1
            // At 90% requested retention, stability is the interval in days.
            next.intervalDays = Int(min(36500, max(1, stability.rounded(.toNearestOrEven))))
            next.dueDate = calendar.date(byAdding: .day, value: next.intervalDays, to: date)
                ?? date.addingTimeInterval(Double(next.intervalDays) * 86400)
        }
        next.memory = state
        return next
    }
}

// FSRS-6 with the published default parameters. This daily review queue
// has no minute learning steps or random interval fuzzing.
// https://github.com/open-spaced-repetition/py-fsrs/blob/main/fsrs/scheduler.py
private enum FSRS {
    static func update(_ state: ReviewMemory, rating: Int, days: Double) -> (Double, Double) {
        func initial(_ grade: Int) -> Double { 7.4133 - exp(0.8334 * Double(grade - 1)) }
        func clamp(_ d: Double) -> Double { max(1, min(10, d)) }
        guard let s = state.stability, let d = state.difficulty else {
            return ([0.212, 1.2931, 2.3065, 8.2956][rating - 1], clamp(initial(rating)))
        }
        let delta = Double(rating - 3)
        let difficulty = 0.001 * initial(4) + 0.999 * (d - 3.0194 * delta * (10 - d) / 9)
        let stability: Double
        if days == 0 {
            let growth = exp(0.5425 * (delta + 0.0912)) * pow(s, -0.0658)
            stability = s * (rating == 1 ? growth : max(1, growth))
        } else {
            let decay = -0.1542
            let forgotten = 1 - pow(1 + (pow(0.9, 1 / decay) - 1) * days / s, decay)
            if rating == 1 {
                let loss = 1.4835 * pow(d, -0.0614) * (pow(s + 1, 0.2629) - 1) * exp(1.6483 * forgotten)
                stability = min(loss, s / exp(0.5425 * 0.0912))
            } else {
                let modifier = rating == 2 ? 0.6014 : rating == 4 ? 1.8729 : 1
                let growth = exp(1.8722) * (11 - d) * pow(s, -0.1666) * expm1(0.796 * forgotten)
                stability = s * (1 + growth * modifier)
            }
        }
        return (min(1e9, max(0.001, stability)), clamp(difficulty))
    }
}

extension Database {
    func hasReviewSettings() throws -> Bool {
        try !zettelRows("SELECT 1 FROM sqlite_master WHERE type='table' AND name='review_settings'",
                        decode: { _ in true }).isEmpty
    }

    // Fetch both levels at once for every cloud snapshot, including those
    // backed by a read-only archive that predates the settings table.
    func reviewPreferences(for scope: CloudID?) throws -> (library: ReviewPreference?, group: ReviewPreference?) {
        guard try hasReviewSettings() else { return (nil, nil) }
        let values: [(String, ReviewPreference)] = try zettelRows(
            "SELECT scope,preference FROM review_settings WHERE scope IN ('library',?)", [scope?.id ?? ""]
        ) { row in
            guard let key = text(row, 0), let raw = text(row, 1) else { throw CloudError.changed }
            return (key, try JSONDecoder().decode(ReviewPreference.self, from: Data(raw.utf8)))
        }
        let settings = Dictionary(uniqueKeysWithValues: values)
        return (settings["library"], scope.flatMap { settings[$0.id] })
    }

    func reviewPreference(_ scope: CloudID?) throws -> ReviewPreference? {
        let settings = try reviewPreferences(for: scope)
        return scope == nil ? settings.library : settings.group
    }

    func reviewScheduler(_ scope: CloudID?) throws -> ReviewScheduler {
        let settings = try reviewPreferences(for: scope)
        return settings.group?.scheduler ?? settings.library?.scheduler ?? .sm2
    }

    func saveReviewPreference(_ value: ReviewPreference, scope: CloudID?) throws {
        try withStatement("INSERT OR REPLACE INTO review_settings(scope,preference) VALUES(?,?)") { s in
            bind(scope?.id ?? "library", to: 1, in: s)
            bind(String(decoding: try CloudRecord.encode(value), as: UTF8.self), to: 2, in: s)
            try requireDone(s)
        }
    }
}

struct ReviewChange {
    let grade: ReviewGrade?
    let before: ReviewItem?
    let after: ReviewItem
    let group: UUID
    let previousVisit: Date?

    private static func visit(_ group: UUID, db: Database) throws -> Date? {
        try db.withStatement("SELECT last_reviewed FROM deck_reviews WHERE deck_id = ?") { stmt in
            db.bind(group.uuidString, to: 1, in: stmt)
            switch sqlite3_step(stmt) {
            case SQLITE_DONE: return nil
            case SQLITE_ROW: return db.double(stmt, 0).map(Date.init(timeIntervalSince1970:))
            default: throw DatabaseError.sqlite("Could not read the last review date.")
            }
        }
    }

    static func apply(_ grade: ReviewGrade, card: UUID, group: UUID, db: Database, deck: UUID? = nil) throws -> Self {
        try db.transaction {
            let before = try db.reviewItem(cardId: card)
            let previous = try Self.visit(group, db: db)
            let updated = try db.recordCardReview(id: card, quality: grade.rawValue, deck: deck)
            try db.recordDeckReview(id: group, date: updated.lastReviewed ?? Date())
            guard let after = try db.reviewItem(cardId: card) else {
                throw DatabaseError.sqlite("Grade was not saved.")
            }
            return Self(grade: grade, before: before, after: after, group: group, previousVisit: previous)
        }
    }

    static func pause(_ action: ReviewPause, card: UUID, group: UUID, db: Database) throws -> Self {
        try db.transaction(immediate: true) {
            guard try db.getCard(id: card) != nil else { throw CloudError.changed }
            let before = try db.reviewItem(cardId: card)
            let after = (before ?? ReviewItem(cardId: card)).pausing(action)
            try db.upsertReviewItem(after)
            guard let saved = try db.reviewItem(cardId: card) else { throw CloudError.changed }
            return Self(grade: nil, before: before, after: saved, group: group, previousVisit: nil)
        }
    }

    func undo(_ db: Database) throws {
        try db.transaction {
            guard try db.reviewItem(cardId: after.cardId) == after,
                try grade == nil || Self.visit(group, db: db) == after.lastReviewed
            else {
                throw DatabaseError.sqlite(
                    "This schedule changed in another review. Reopen Review to refresh.")
            }
            if let before {
                try db.insertReviewItem(before)
            } else {
                try db.withStatement("DELETE FROM review_items WHERE card_id = ?") { stmt in
                    db.bind(after.cardId.uuidString, to: 1, in: stmt)
                    try db.requireDone(stmt)
                }
            }
            guard grade != nil else { return }
            if let previousVisit {
                try db.recordDeckReview(id: group, date: previousVisit)
            } else {
                try db.withStatement("DELETE FROM deck_reviews WHERE deck_id = ?") { stmt in
                    db.bind(group.uuidString, to: 1, in: stmt)
                    try db.requireDone(stmt)
                }
            }
        }
    }
}

enum ReviewPause: Sendable { case bury, suspend, resume }

extension ReviewItem {
    func pausing(_ action: ReviewPause, now: Date = Date(), calendar: Calendar = .current) -> Self {
        var result = self
        var state = memory ?? ReviewMemory(changed: now)
        state.changed = now
        let prior = state.originalDue ?? dueDate
        if action == .resume {
            result.dueDate = prior
            state.pausedUntil = nil
            state.originalDue = nil
        } else {
            let tomorrow = calendar.date(byAdding: .day, value: 1, to: calendar.startOfDay(for: now))
                ?? now.addingTimeInterval(86400)
            let until = action == .bury ? tomorrow : Date.distantFuture
            state.originalDue = prior
            state.pausedUntil = until
            result.dueDate = max(prior, until)
        }
        result.memory = state
        return result
    }
}

extension Database {
    @discardableResult
    func replaceSchedule(_ expected: ReviewItem, with replacement: ReviewItem, zettel: Bool) throws -> ReviewItem {
        try transaction(immediate: true) {
            let id = expected.cardId
            let current = try zettel ? zettelReviews(id: id).first : reviewItem(cardId: id)
            guard replacement.cardId == id, current == expected else { throw CloudError.changed }
            if zettel { try writeZettelReview(replacement) } else { try upsertReviewItem(replacement) }
            return replacement
        }
    }

    public func availableForEarlyReview(_ cards: [NoteCard], now: Date) throws -> [NoteCard] {
        let held = Set(try zettelRows("SELECT card_id FROM review_items WHERE json_extract(memory,'$.pausedUntil') > CAST(? AS REAL)",
                                     [String(now.timeIntervalSinceReferenceDate)]) { text($0, 0).flatMap(UUID.init(uuidString:)) })
        return cards.filter { !held.contains($0.id) }
    }
}
