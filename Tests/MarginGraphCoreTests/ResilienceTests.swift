import SQLite3
import XCTest
@testable import MarginGraphCore

final class ResilienceTests: XCTestCase {
    private let root = URL.temporaryDirectory.appendingPathComponent(UUID().uuidString)

    override func setUpWithError() throws {
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false)
    }

    override func tearDownWithError() throws {
        try FileManager.default.removeItem(at: root)
    }

    func testUnversionedLibraryReopensWithSearchAndAnnotations() throws {
        // Start from actual legacy columns, without any of the current indexes or triggers.
        let file = root.appendingPathComponent("legacy.sqlite")
        let book = UUID(), topic = UUID(), card = UUID()
        do {
            var raw: OpaquePointer?
            guard sqlite3_open(file.path, &raw) == SQLITE_OK else { throw DatabaseError.open("fixture") }
            defer { sqlite3_close(raw) }
            let sql = """
                CREATE TABLE documents(id TEXT PRIMARY KEY,title TEXT,file_path TEXT,md5 TEXT UNIQUE,total_pages INTEGER,last_visited REAL);
                CREATE TABLE topics(id TEXT PRIMARY KEY,title TEXT,book_md5_list TEXT,created_at REAL,updated_at REAL);
                CREATE TABLE cards(id TEXT PRIMARY KEY,topic_id TEXT,book_md5 TEXT,title TEXT,highlight_text TEXT,notes_text TEXT,
                    group_note_id TEXT,mind_x REAL,mind_y REAL,mind_links TEXT,is_folded INTEGER,start_page INTEGER,
                    end_page INTEGER,start_x REAL,start_y REAL,end_x REAL,end_y REAL,color_index INTEGER,tags TEXT,
                    highlight_pic_hash TEXT,created_at REAL,updated_at REAL);
                INSERT INTO documents VALUES('\(book)','Maps','maps.pdf','atlas',40,8);
                INSERT INTO topics VALUES('\(topic)','Water','["atlas"]',2,3);
                INSERT INTO cards VALUES('\(card)','\(topic)','atlas','Streams','Tidal basin','水系',NULL,NULL,NULL,
                    '[]',0,7,7,NULL,NULL,NULL,NULL,2,'[]',NULL,1,3);
                """
            XCTAssertEqual(sqlite3_exec(raw, sql, nil, nil, nil), SQLITE_OK)
        }
        for _ in 0..<2 {
            let db = try Database(url: file)
            XCTAssertEqual(try db.documentsForTopic(id: topic).first?.md5, "atlas")
            XCTAssertEqual(try db.cardsForTopic(id: topic).first?.notesText, "水系")
            XCTAssertEqual(try db.searchCards(query: "basin").first?.startPage, 7)
            XCTAssertTrue(try db.zettelRows("PRAGMA foreign_key_check") { _ in true }.isEmpty)
            XCTAssertEqual(try db.zettelRows("PRAGMA integrity_check") { db.text($0, 0) }, ["ok"])
        }
    }

    func testReviewStatisticsBeforeAndAfterDeferredUpgrade() throws {
        for version in [27, 28, 29] {
            let db = try Database(inMemory: true)
            let topic = Topic(title: "Channels")
            let card = NoteCard(topicId: topic.id, title: "Aquifer")
            try db.insertTopic(topic)
            try db.insertCard(card)
            let now = Date(timeIntervalSince1970: 1_800_000_000)
            try db.insertReviewItem(.init(cardId: card.id, repetitions: 4, dueDate: now))
            try db.execute("DROP TABLE review_settings; ALTER TABLE review_items DROP COLUMN memory; PRAGMA user_version=\(version)")
            for pass in 0..<3 {
                if pass > 0 { try db.initializeSchema(deferCatalogIndex: pass == 1) }
                let stats = try ReviewStatistics(db, now: now)
                XCTAssertEqual(stats.due.first, 1)
                XCTAssertTrue(stats.preferences.isEmpty)
                XCTAssertEqual(try db.reviewItem(cardId: card.id)?.repetitions, 4)
            }
            try db.saveReviewPreference(.init(scheduler: .fsrs, updated: now), scope: nil)
            XCTAssertEqual(try ReviewStatistics(db, now: now).preferences["library"], .fsrs)
        }
    }

    func testMalformedInputsPreserveBytesAndRecoverValidCue() throws {
        let file = root.appendingPathComponent("bad.pdf")
        let bytes = Data("%PDF-1.7\n1 0 obj\n<< /Type /Catalog".utf8)
        try bytes.write(to: file)
        XCTAssertThrowsError(try PDFDocumentManager(url: file))
        XCTAssertEqual(try Data(contentsOf: file), bytes)
        let meta = root.appendingPathComponent("META-INF")
        try FileManager.default.createDirectory(at: meta, withIntermediateDirectories: false)
        let xml = meta.appendingPathComponent("container.xml")
        for path in ["../outside.opf", "missing.opf", ""] {
            try "<container><rootfiles><rootfile full-path='\(path)'/></rootfiles></container>"
                .write(to: xml, atomically: true, encoding: .utf8)
            XCTAssertThrowsError(try EPUBPublication(directory: root, fallbackTitle: "Book"))
        }
        let bib = root.appendingPathComponent("refs.bib")
        for record in ["@book{key,title={unfinished}", "@article{key,title=\"unterminated}"] {
            let source = Data(("@book{safe,title={Safe}}\n" + record).utf8)
            try source.write(to: bib)
            XCTAssertThrowsError(try BibTeXLibrary.load(bib))
            XCTAssertEqual(try Data(contentsOf: bib), source)
        }
        let invalid = "1\n00:00:08,999 --> 00:00:05,001\nBackwards\n\n2\n00:78:00,001 --> 00:80:90,999\nInvalid\n\n"
        XCTAssertThrowsError(try LectureTranscript(data: Data(invalid.utf8)))
        let mixed = invalid + "3\n00:01:00,000 --> 00:01:02,250\n河流"
        XCTAssertEqual(try LectureTranscript(data: Data(mixed.utf8)).cues.map(\.text), ["河流"])
    }

    func testMalformedOrgThenMidImportFailureRestoresIndexesAndAllowsRetry() throws {
        let db = try Database(inMemory: true)
        let saved = ZettelNote(kind: .permanent, title: "Early observations of a coastal river")
        try db.saveZettelNote(saved)
        let roam = root.appendingPathComponent("roam")
        try FileManager.default.createDirectory(at: roam, withIntermediateDirectories: false)
        let importer = try OrgRoamVaultImporter(database: db, mediaStorage: MediaStorage(directoryURL: root.appendingPathComponent("media")))
        let file = roam.appendingPathComponent("one.org")
        for header in [":ID: bad\n:END:", ":ID: \(UUID())", ":ID: \(UUID())\n:ID: \(UUID())\n:END:"] {
            try ":PROPERTIES:\n\(header)\nBody".write(to: file, atomically: true, encoding: .utf8)
            XCTAssertThrowsError(try importer.importVault(at: root))
        }
        for name in ["one", "two", "three"] {
            let text = ":PROPERTIES:\n:ID: \(UUID())\n:END:\n#+title: Estuaries observed at site \(name)\n\(saved.orgLink)"
            try text.write(to: roam.appendingPathComponent(name + ".org"), atomically: true, encoding: .utf8)
        }
        try db.execute("""
            CREATE TEMP TRIGGER stop_import BEFORE INSERT ON zettel_notes
            WHEN (SELECT count(*) FROM zettel_notes)=2 BEGIN SELECT RAISE(ABORT,'second insert'); END;
            """)
        XCTAssertThrowsError(try importer.importVault(at: root)) {
            XCTAssertTrue($0.localizedDescription.contains("second insert"), "\($0)")
        }
        XCTAssertEqual(try db.allZettelNotes().map(\.id), [saved.id])
        XCTAssertTrue(try db.searchZettelNotes(query: "Estuaries").isEmpty)
        XCTAssertTrue(try db.backlinks(forZettelId: saved.id).isEmpty)
        try db.execute("DROP TRIGGER stop_import")
        XCTAssertEqual(try importer.importVault(at: root).importedNoteIDs.count, 3)
        XCTAssertEqual(try db.searchZettelNotes(query: "Estuaries").count, 3)
        XCTAssertEqual(try db.backlinks(forZettelId: saved.id).count, 3)
    }

    func testReaderCanOpenWhileVisitIsBlockedAtBeginOrCommit() throws {
        // Two rollback-journal connections model a reader and a competing sync.
        let db = try Database(url: root.appendingPathComponent("visits.sqlite"))
        try db.checkpointAndRevertToRollbackJournal()
        let other = try Database(path: db.path, preserveJournalMode: true)
        let topic = Topic(title: "Anatomy of a Premise Line")
        let card = NoteCard(topicId: topic.id, title: "Original")
        try db.insertTopic(topic)
        try db.insertCard(card)
        try db.execute("PRAGMA busy_timeout=25")
        for begin in ["BEGIN IMMEDIATE", "BEGIN; SELECT * FROM topics"] {
            try other.execute(begin)
            defer { try? other.execute("ROLLBACK") }
            let seen = try db.readerTransaction(allowSnapshot: true) {
                try db.renameTopic(id: topic.id, newTitle: "Uncommitted")
                return [NoteCard]()
            } snapshot: { reader in
                XCTAssertEqual(try reader.getTopic(id: topic.id)?.title, topic.title)
                return try reader.cardsForTopic(id: topic.id)
            }
            XCTAssertEqual(seen.map(\.id), [card.id])
            XCTAssertThrowsError(try db.readerTransaction(allowSnapshot: false) {
                try db.renameTopic(id: topic.id, newTitle: "Required")
            } snapshot: { _ in XCTFail("Required write must never be skipped") })
        }
        XCTAssertThrowsError(try db.readerTransaction(allowSnapshot: true) {
            throw DatabaseError.encoding
        } snapshot: { _ in XCTFail("Do not hide unrelated failures") })
        XCTAssertEqual(try db.getTopic(id: topic.id)?.title, topic.title)
        try db.readerTransaction(allowSnapshot: true) {
            try db.renameTopic(id: topic.id, newTitle: "Saved")
        } snapshot: { _ in XCTFail() }
        XCTAssertEqual(try db.getTopic(id: topic.id)?.title, "Saved")
    }

    func testSnapshotWaitsForRollbackJournalWriter() async throws {
        // Independent SQLite connections require a disposable on-disk fixture.
        let db = try Database(url: root.appendingPathComponent("busy.sqlite"))
        let topic = Topic(title: "Notebook")
        try db.insertTopic(topic)
        try db.execute("PRAGMA journal_mode=DELETE; BEGIN EXCLUSIVE")
        let started = expectation(description: "Private reader started")
        let read = Task {
            try await db.readSnapshot { reader in
                started.fulfill()
                return try reader.allTopics()
            }
        }
        await fulfillment(of: [started], timeout: 2)
        try await Task.sleep(for: .milliseconds(80))
        try db.execute("ROLLBACK")
        let found = try await read.value
        XCTAssertEqual(found.map(\.id), [topic.id])
    }

    func testConcurrentSnapshotsNeverMixCommittedRevisions() async throws {
        // Use a disposable file to exercise independent SQLite connections as well as shared memory.
        for db in [try Database(inMemory: true), try Database(url: root.appendingPathComponent("snapshot.sqlite"))] {
            try db.execute("CREATE TABLE revisions(id INTEGER PRIMARY KEY, n INTEGER); INSERT INTO revisions VALUES(1,0),(2,0)")
            try await withThrowingTaskGroup(of: Void.self) { group in
                for _ in 0..<4 {
                    group.addTask {
                        for _ in 0..<64 {
                            try db.withReadSnapshot(cancellable: true) { reader in
                                let a = try reader.zettelRows("SELECT n FROM revisions WHERE id=1") { reader.int($0, 0) }
                                let b = try reader.zettelRows("SELECT n FROM revisions WHERE id=2") { reader.int($0, 0) }
                                guard a.count == 1, a == b else { throw DatabaseError.sqlite("Torn read \(a), \(b)") }
                            }
                            await Task.yield()
                        }
                    }
                }
                for _ in 0..<2 {
                    group.addTask {
                        for _ in 0..<80 {
                            try db.transaction(immediate: true) {
                                try db.execute("UPDATE revisions SET n=n+1 WHERE id=1")
                                try db.execute("UPDATE revisions SET n=n+1 WHERE id=2")
                            }
                            await Task.yield()
                        }
                    }
                }
                try await group.waitForAll()
            }
            XCTAssertEqual(try db.zettelRows("SELECT n FROM revisions") { db.int($0, 0) }, [160, 160])
        }
    }
}
