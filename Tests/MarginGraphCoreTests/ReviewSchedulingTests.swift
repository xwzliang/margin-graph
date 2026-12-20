import XCTest
@testable import MarginGraphCore

final class ReviewSchedulingTests: XCTestCase {
    private let now = Date(timeIntervalSince1970: 1_800_000_000)
    private var calendar: Calendar {
        var value = Calendar(identifier: .gregorian)
        value.timeZone = TimeZone(secondsFromGMT: 0)!
        return value
    }

    private func fixture() throws -> (Database, NoteCard) {
        let db = try Database(inMemory: true)
        let topic = Topic(title: "Field notes")
        let card = NoteCard(topicId: topic.id, title: "How do birds navigate?")
        try db.insertTopic(topic)
        try db.insertCard(card)
        _ = try db.createDeck(id: topic.id, title: "Practice")
        try db.addCardsToDeck(cardIds: [card.id], deckId: topic.id)
        return (db, card)
    }

    func testUpgradePreservesBothLegacyScheduleFormats() throws {
        let (db, card) = try fixture()
        let item = ReviewItem(cardId: card.id, intervalDays: 20, repetitions: 4, dueDate: now)
        try db.insertReviewItem(item)
        let old = try CloudRecord.encode(item)
        XCTAssertFalse(String(decoding: old, as: UTF8.self).contains("memory"))
        try db.execute("ALTER TABLE review_items DROP COLUMN memory; DROP TABLE review_settings; PRAGMA user_version=29")
        XCTAssertEqual(try db.reviewItem(cardId: card.id), item)
        XCTAssertNil(try db.reviewPreference(nil))
        try db.initializeSchema()
        XCTAssertEqual(try db.reviewScheduler(nil), .sm2)
        XCTAssertEqual(try db.reviewItem(cardId: card.id), try JSONDecoder().decode(ReviewItem.self, from: old))
        let next = try db.recordCardReview(id: card.id, quality: 4, at: now)
        XCTAssertEqual(next.intervalDays, 50)
        XCTAssertEqual(next.repetitions, 5)
        XCTAssertNil(next.memory?.stability)
        XCTAssertEqual(next.memory?.attempts.count, 1)
        XCTAssertEqual(try db.reviewItem(cardId: card.id), next)
    }

    func testFSRS6DailyReferenceAndLapses() throws {
        let fresh = ReviewItem(cardId: UUID())
        XCTAssertEqual(ReviewGrade.allCases.map {
            fresh.scheduled($0.rawValue, using: .fsrs, at: now).intervalDays
        }, [1, 1, 2, 8])
        let good = fresh.scheduled(4, using: .fsrs, at: now, calendar: calendar)
        XCTAssertEqual(good.memory?.stability, 2.3065)
        XCTAssertEqual(try XCTUnwrap(good.memory?.difficulty), 2.118103970459015, accuracy: 1e-10)
        let recalled = good.scheduled(4, using: .fsrs, at: good.dueDate, calendar: calendar)
        XCTAssertEqual(recalled.intervalDays, 11)
        XCTAssertEqual(try XCTUnwrap(recalled.memory?.stability), 10.964332335820696, accuracy: 1e-10)
        XCTAssertEqual(try XCTUnwrap(recalled.memory?.difficulty), 2.1112142357853942, accuracy: 1e-10)
        var item = recalled
        for index in 1...8 {
            item = item.scheduled(1, using: .fsrs, at: index < 5 ? item.dueDate : item.lastReviewed!, calendar: calendar)
            XCTAssertEqual(item.leech, index >= 8)
            XCTAssertEqual(item.repetitions, 0)
            try item.validateSchedule()
        }
        let sm2 = item.scheduled(4, using: .sm2, at: item.dueDate)
        XCTAssertTrue(sm2.leech)
        XCTAssertNil(sm2.memory?.difficulty)
        XCTAssertEqual(sm2.intervalDays, 1)
    }

    func testLibraryAndDistinctNotebookDeckOverrides() throws {
        let (db, card) = try fixture()
        let notebook = CloudID(.notebook, card.topicId), deck = CloudID(.deck, card.topicId)
        try db.saveReviewPreference(.init(scheduler: .fsrs, updated: now), scope: nil)
        try db.saveReviewPreference(.init(scheduler: .sm2, updated: now), scope: deck)
        XCTAssertEqual(try db.reviewScheduler(notebook), .fsrs)
        XCTAssertEqual(try db.reviewScheduler(.zettelVault), .fsrs)
        let graded = try ReviewChange.apply(.good, card: card.id, group: deck.uuid, db: db, deck: deck.uuid)
        XCTAssertEqual(graded.after.intervalDays, 1)
        try graded.undo(db)
        XCTAssertEqual(try db.reviewItem(cardId: card.id), try XCTUnwrap(graded.before))
        try db.saveReviewPreference(.init(scheduler: nil, updated: now.addingTimeInterval(1)), scope: deck)
        let inherited = try ReviewChange.apply(.good, card: card.id, group: deck.uuid, db: db, deck: deck.uuid)
        XCTAssertEqual(inherited.after.intervalDays, 2)
        XCTAssertEqual(try db.reviewScheduler(deck), .fsrs)
        let change = try ReviewChange.pause(.suspend, card: card.id, group: deck.uuid, db: db)
        XCTAssertThrowsError(try inherited.undo(db))
        try change.undo(db)
        try inherited.undo(db)
        XCTAssertTrue(try db.allDeckReviews().isEmpty)
    }

    func testPauseResumeEarlyPracticeAndDateBoundary() throws {
        let (db, card) = try fixture()
        let original = ReviewItem(cardId: card.id, dueDate: now)
        let hidden = original.pausing(.bury, now: now, calendar: calendar)
        let midnight = calendar.startOfDay(for: now).addingTimeInterval(86400)
        XCTAssertEqual(hidden.dueDate, midnight)
        try db.upsertReviewItem(hidden)
        XCTAssertTrue(try db.availableForEarlyReview([card], now: now).isEmpty)
        XCTAssertEqual(try db.availableForEarlyReview([card], now: midnight), [card])
        XCTAssertTrue(try db.dueCardsForDeck(deckId: card.topicId, date: now).isEmpty)
        XCTAssertEqual(try db.dueDeckCardCounts(date: now)[card.topicId], 0)
        XCTAssertEqual(try db.dueDeckCardCounts(date: midnight)[card.topicId], 1)
        XCTAssertThrowsError(try db.recordCardReview(id: card.id, quality: 4, at: now))
        let paused = hidden.pausing(.suspend, now: now)
        try db.replaceSchedule(hidden, with: paused, zettel: false)
        XCTAssertThrowsError(try db.replaceSchedule(hidden, with: original, zettel: false))
        let stats = try ReviewStatistics(db, now: now)
        XCTAssertEqual(stats.held.first?.title, card.title)
        XCTAssertEqual(stats.due.reduce(0,+), 0)
        let restored = try db.replaceSchedule(paused, with: paused.pausing(.resume), zettel: false)
        XCTAssertEqual(restored.dueDate, original.dueDate)
        XCTAssertFalse(restored.paused(at: now))
        let future = ReviewItem(cardId: UUID(), dueDate: now.addingTimeInterval(172800))
        XCTAssertEqual(future.pausing(.bury, now: now).dueDate, future.dueDate)
    }

    func testStatisticsCountGradesOnceAndUseCalendarDays() async throws {
        let (db, card) = try fixture()
        let note = ZettelNote(kind: .permanent, title: "Writing clarifies what we understand")
        try db.saveZettelNote(note)
        try db.enrollZettel(note.id, at: now)
        let empty = try ReviewStatistics(db, now: now)
        XCTAssertEqual(empty.streak, 0)
        XCTAssertEqual(empty.notes.rate, "—")
        let date = now, utc = calendar
        for (days, score) in [(-84, 1), (-83, 4), (-2, 2), (-1, 4), (0, 4)] {
            try db.recordCardReview(id: card.id, quality: score, at: now.addingTimeInterval(Double(days * 86400)))
        }
        let first = try XCTUnwrap(db.zettelReviews().first)
        let after = try db.rateZettel(first, grade: .again, at: now)
        let stats = try await db.zettelRead { try ReviewStatistics($0, now: date, calendar: utc) }
        XCTAssertEqual(stats.history.count, 84)
        XCTAssertEqual(stats.history.first, 1)
        XCTAssertEqual(stats.history.last, 2)
        XCTAssertEqual(stats.history.reduce(0,+), 5)
        XCTAssertEqual(stats.streak, 3)
        XCTAssertEqual(stats.due.count, 30)
        XCTAssertEqual(stats.due[1], 1)
        XCTAssertEqual(stats.due.reduce(0,+), 2)
        XCTAssertEqual(stats.study.total, 5)
        XCTAssertEqual(stats.study.recalled, 3)
        XCTAssertEqual(stats.notes.total, 1)
        XCTAssertEqual(stats.notes.recalled, 0)
        try db.replaceSchedule(after, with: first, zettel: true)
        XCTAssertEqual(try ReviewStatistics(db, now: date).notes.total, 0)
    }

    func testConcurrentGradesConvergeWithoutDoubleCounting() throws {
        let id = UUID()
        let initial = ReviewItem(cardId: id).scheduled(4, using: .fsrs, at: now)
        for prefix in ["review.", "zettelReview."] {
            let key = prefix + id.uuidString
            var seed = CloudRecord()
            try seed.set(initial, key)
            let base = try CloudMerge(base: nil, baseline: nil, local: seed, peers: [])
            func branch(_ time: TimeInterval, _ quality: Int, _ method: ReviewScheduler) throws -> Data {
                var local = seed
                let date = now.addingTimeInterval(time)
                try local.set(initial.scheduled(quality, using: method, at: date), key)
                try local.set(ReviewPreference(scheduler: method, updated: date), "scheduler.group")
                return try CloudMerge(base: base.bytes, baseline: seed, local: local, peers: []).bytes
            }
            let a = try branch(60, 1, .sm2), b = try branch(90, 4, .fsrs)
            let merged = try CloudMerge(base: a, baseline: nil, local: nil, peers: [b])
            let reversed = try CloudMerge(base: b, baseline: nil, local: nil, peers: [a])
            XCTAssertEqual(merged.record, reversed.record)
            let value: ReviewItem = try merged.record.read(key)
            XCTAssertEqual(value.memory?.attempts.map(\.quality), [4, 1, 4])
            XCTAssertNotNil(value.memory?.stability)
            XCTAssertEqual(try merged.record.read("scheduler.group", as: ReviewPreference.self).scheduler, .fsrs)
            XCTAssertThrowsError(try CloudRecord.resolveReview(prefix + UUID().uuidString, [CloudRecord.encode(value)]))
        }
    }

    func testCloudSnapshotTransfersPreferencesAndUndo() throws {
        let (db, card) = try fixture()
        let folder = URL.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let source = CloudLibrary(db: db, storage: folder, media: folder)
        let target = CloudLibrary(db: try Database(inMemory: true), storage: folder, media: folder)
        let id = CloudID(.notebook, card.topicId)
        try db.saveReviewPreference(.init(scheduler: .sm2, updated: now), scope: nil)
        try db.saveReviewPreference(.init(scheduler: .fsrs, updated: now), scope: id)
        // An unscheduled notebook card has no prior row, unlike an enrolled deck member.
        try db.zettelDelete("DELETE FROM review_items WHERE card_id=?", id: card.id)
        let grade = try ReviewChange.apply(.good, card: card.id, group: card.topicId, db: db)
        func sync() throws {
            let snapshot = try XCTUnwrap(source.capture(id, catalog: source.catalog()))
            try target.db.transaction { try target.apply(id, record: snapshot.record, assets: [:], folders: []) }
        }
        try sync()
        XCTAssertEqual(try target.db.reviewItem(cardId: card.id), grade.after)
        XCTAssertEqual(try target.db.reviewScheduler(id), .fsrs)
        XCTAssertEqual(try target.db.reviewScheduler(nil), .sm2)
        try target.db.saveReviewPreference(.init(scheduler: .fsrs, updated: now.addingTimeInterval(1)), scope: nil)
        try grade.undo(db)
        try sync()
        XCTAssertNil(try target.db.reviewItem(cardId: card.id))
        XCTAssertEqual(try target.db.reviewScheduler(nil), .fsrs)
    }
}
