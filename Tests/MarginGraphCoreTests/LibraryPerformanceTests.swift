import XCTest
@testable import MarginGraphCore

@MainActor final class LibraryPerformanceTests: XCTestCase {
    // A normal run always uses synthetic data. For an offline measurement accept
    // only the designated disposable copy, never a URL from the catalog or an
    // arbitrary file passed as a command-line argument. Log counts, not titles.
    private func fixture() throws -> Database {
        if ProcessInfo.processInfo.environment["MG_BENCH_COPY"] == "1" {
            let copy = URL(fileURLWithPath: "/private/tmp/mg-m17-bench/MarginGraph.sqlite")
            let attributes = try FileManager.default.attributesOfItem(atPath: copy.path)
            let base = copy.deletingLastPathComponent()
            let directory = try FileManager.default.attributesOfItem(atPath: base.path)
            guard directory[.type] as? FileAttributeType == .typeDirectory,
                  attributes[.type] as? FileAttributeType == .typeRegular,
                  attributes[.referenceCount] as? Int == 1 else { throw CocoaError(.fileReadNoPermission) }
            return try Database(readOnlyPath: copy.path, immutable: true)
        }
        let db = try Database(inMemory: true)
        let note = ZettelNote(kind: .permanent, title: "Tides affect many coastal wetlands", tags: ["wiki"])
        try db.insertDocument(Document(title: "Hydrology", filePath: "sample.pdf", md5: "wetland", totalPages: 200))
        try db.saveZettelNote(note)
        try db.transaction {
            try db.execute("""
                WITH RECURSIVE n(i) AS (VALUES(0) UNION ALL SELECT i+1 FROM n WHERE i<199)
                INSERT INTO topics(id,title,book_md5_list,created_at,updated_at)
                SELECT printf('10000000-0000-4000-8000-%012d',i),'Field '||i,'["wetland"]',i,i FROM n;
                WITH RECURSIVE n(i) AS (VALUES(0) UNION ALL SELECT i+1 FROM n WHERE i<9999)
                INSERT INTO cards(id,topic_id,book_md5,title,highlight_text,notes_text,group_note_id,mind_links,
                                  is_folded,start_page,color_index,tags,created_at,updated_at)
                SELECT printf('20000000-0000-4000-8000-%012d',i),
                       printf('10000000-0000-4000-8000-%012d',CASE WHEN i<1000 THEN 0 ELSE 1+i%199 END),
                       'wetland','Floodplain '||i,'River water',
                       CASE WHEN i<100 THEN '[[id:\(note.id)]]' WHEN i<120 THEN 'Tides affect many coastal wetlands' ELSE '' END,
                       CASE WHEN i BETWEEN 1 AND 999 THEN '20000000-0000-4000-8000-000000000000' END,
                       '[]',0,i,0,'[]',i,i FROM n;
                WITH RECURSIVE n(i) AS (VALUES(1) UNION ALL SELECT i+1 FROM n WHERE i<599)
                INSERT INTO zettel_notes(id,kind,title,body,created_at,updated_at)
                SELECT printf('30000000-0000-4000-8000-%012d',i),'literature','River observations '||i,
                       'Catchment area '||i,i,i FROM n;
                INSERT INTO review_items(card_id,ease_factor,interval_days,repetitions,due_date)
                SELECT id,2.5,3,2,0 FROM cards WHERE start_page<2000;
                """)
        }
        try db.saveReviewPreference(.init(scheduler: .fsrs, updated: Date()), scope: nil)
        return db
    }

    private func timed<T>(_ label: String, _ ms: Int, _ operation: () throws -> T) rethrows -> T {
        let start = ContinuousClock.now
        let result = try operation()
        check(label, start, ms)
        return result
    }

    private func check(_ label: String, _ start: ContinuousClock.Instant, _ ms: Int) {
        let elapsed = start.duration(to: .now)
        print("Library benchmark \(label) \(elapsed)")
        XCTAssertLessThan(elapsed, .milliseconds(ms), label)
    }

    func testCatalogAndInteractiveReadPaths() async throws {
        let db = try fixture()
        let folder = URL.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let library = CloudLibrary(db: db, storage: folder, media: folder)
        let docs = try timed("documents", 100) { try db.allDocuments() }
        let topics = try timed("topics", 100) { try db.allTopics() }
        let catalog = try timed("cloud catalog", 150) { try library.catalog() }
        XCTAssertGreaterThanOrEqual(catalog.count, topics.count)
        let notes = try timed("notes", 250) { try db.allZettelNotes() }
        let count = try XCTUnwrap(db.zettelRows("SELECT count(*) FROM cards") { db.int($0, 0) }.first)
        let largest = try XCTUnwrap(db.zettelRows("SELECT topic_id FROM cards GROUP BY topic_id ORDER BY count(*) DESC LIMIT 1") {
            db.text($0, 0).flatMap(UUID.init(uuidString:))
        }.first)
        let cards = try timed("largest notebook", 500) { try db.cardsForTopic(id: largest) }
        print("Library benchmark counts \(docs.count) documents \(topics.count) topics \(count) cards \(cards.count) largest \(notes.count) notes")
        let root = try XCTUnwrap(cards.first { $0.groupNoteId == nil } ?? cards.first)
        let focus = try timed("map hoist", 100) { try XCTUnwrap(MapFocus(root.id, in: cards)) }
        XCTAssertTrue(focus.cards.contains { $0.id == root.id })
        let note = try XCTUnwrap(notes.first { $0.canReview && $0.title.prefix(6).allSatisfy { $0.isLetter } && $0.title.count >= 6 }
            ?? notes.first { $0.canReview && $0.title.count >= 6 })
        let term = String(note.title.prefix(6))
        let query = "[[" + term
        let token = try XCTUnwrap(InlineTrigger.detect(query, selection: NSRange(location: query.utf16.count, length: 0)))
        let completion = ContinuousClock.now
        let choices = try await token.matches(in: db, excluding: UUID())
        check("autocomplete", completion, 150)
        XCTAssertFalse(choices.isEmpty)
        let tag = try XCTUnwrap(InlineTrigger.detect("#wi", selection: NSRange(location: 3, length: 0)))
        let tags = ContinuousClock.now
        _ = try await tag.matches(in: db, excluding: UUID())
        check("tag completion", tags, 150)
        let quick = ContinuousClock.now
        let matches = try await QuickMatch.search(term, database: db)
        check("quick switcher", quick, 100)
        XCTAssertFalse(matches.isEmpty)
        let first = try timed("literature", 250) { try db.notesPage(.literature, offset: 0, limit: 64) }
        XCTAssertEqual(first.items.count, 64)
        let miss = try timed("regex miss", 250) {
            try db.notesPage(.all, offset: 0, limit: 64, query: "unnamedCatchment[1-7]zqx")
        }
        XCTAssertTrue(miss.items.isEmpty)
        let health = try timed("vault health", 500) { try db.vaultHealth() }
        XCTAssertEqual(health.counts.values.reduce(0, +), notes.count)
        let target = health.hubs.first { $0.note.canReview }?.note ?? note
        let mentions = try timed("mentions", 200) { try db.unlinkedMentions(of: target) }
        let connections = try timed("inspector", 200) {
            try db.zettelConnections(for: target, study: false, backwards: true)
        }
        let graph = try timed("graph", 150) { try db.zettelGraphData() }
        let index = timed("graph index", 100) { ZettelNeighborhood(graph) }
        let local = timed("ego 2-hop", 100) { index.data(around: target.id, hops: 2) }
        XCTAssertTrue(local.nodes.contains { $0.id == target.id })
        let stats = try timed("review statistics", 250) { try ReviewStatistics(db) }
        XCTAssertEqual(stats.due.count, 30)
        if db.isInMemory {
            XCTAssertEqual(focus.cards.count, 1000)
            XCTAssertEqual(mentions.count, 20)
            XCTAssertEqual(connections.count, 100)
            XCTAssertEqual(stats.preferences["library"], .fsrs)
            XCTAssertEqual(stats.due.first, 2000)
        }
        // Vision works on a crop. Use identical generated pixels for both
        // runs without opening a book or resolving a personal media path.
        let pixels = try ImageTextRecognizerTests.pixels("River observations")
        // Report model loading separately from steady-state recognition.
        let start = ContinuousClock.now
        let firstScan = try await ImageTextRecognizer.shared.read(pixels)
        print("Library benchmark first OCR \(start.duration(to: .now))")
        XCTAssertEqual(firstScan, "River observations")
        let warm = ContinuousClock.now
        let secondScan = try await ImageTextRecognizer.shared.read(pixels)
        check("repeat OCR", warm, 3000)
        XCTAssertEqual(secondScan, firstScan)
        weak var released: Database?
        for _ in 0..<8 {
            try db.withReadSnapshot { reader in
                released = reader
                _ = try reader.notesPage(.literature, offset: 0, limit: 64)
            }
            if !db.isInMemory { XCTAssertNil(released) }
        }
    }
}
