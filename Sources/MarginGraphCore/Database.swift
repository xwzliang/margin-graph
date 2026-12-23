import Foundation
import CoreGraphics
import SQLite3

public enum DatabaseError: Error, LocalizedError {
    case open(String)
    case sqlite(String)
    case encoding

    public var errorDescription: String? {
        switch self {
        case .open(let message): "Unable to open SQLite database: \(message)"
        case .sqlite(let message): "SQLite error: \(message)"
        case .encoding: "Unable to encode or decode stored data."
        }
    }
}

/// Frozen at confirmation so filtering or switching windows cannot change
/// which notebooks a destructive action affects.
public struct NotebookRemoval {
    public let topics: [Topic]
    let counts: [UUID: Int]
    let hidden: Int

    public init(topics: [Topic], counts: [UUID: Int], hidden: Int = 0) {
        self.topics = topics
        self.counts = counts
        self.hidden = hidden
    }

    var title: String {
        topics.count == 1 ? "Delete Notebook?" : "Delete \(topics.count) Notebooks?"
    }

    var message: String {
        let cards = topics.reduce(0) { $0 + counts[$1.id, default: 0] }
        var names = topics.prefix(3).map { "“\($0.title)”" }.joined(separator: ", ")
        if topics.count > 3 { names += " and \(topics.count - 3) more" }
        var text = names + "\n"
        if hidden > 0 { text += "\(hidden) hidden by search or filter.\n" }
        text += "This permanently deletes \(cards) \(cards == 1 ? "card" : "cards") and their review schedules. Documents and bookmarks stay on the shelf."
        return text
    }

    public func apply(to database: Database) throws {
        try database.transaction(immediate: true) {
            for topic in topics {
                guard let current = try database.getTopic(id: topic.id),
                      current.title == topic.title,
                      current.updatedAt.timeIntervalSince1970 == topic.updatedAt.timeIntervalSince1970,
                      try database.notebookCardCount(topic.id) == counts[topic.id, default: 0] else {
                    throw NotebookShelfError.changed
                }
                try database.deleteTopic(id: topic.id)
            }
        }
    }
}

enum NotebookShelfError: LocalizedError {
    case changed, openReader

    var errorDescription: String? {
        switch self {
        case .changed: "The notebook changed. Check the shelf and try again."
        case .openReader: "Close the selected notebook in other windows before deleting it."
        }
    }
}

extension Database {
    fileprivate func notebookCardCount(_ id: UUID) throws -> Int {
        try withStatement("SELECT count(*) FROM cards WHERE topic_id = ?") { statement in
            bind(id.uuidString, to: 1, in: statement)
            guard sqlite3_step(statement) == SQLITE_ROW else { throw NotebookShelfError.changed }
            return Int(sqlite3_column_int64(statement, 0))
        }
    }

    public func renameShelfNotebook(_ topic: Topic, title: String) throws {
        let name = title.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty, name != topic.title else { return }
        try transaction(immediate: true) {
            guard try getTopic(id: topic.id)?.title == topic.title else { throw NotebookShelfError.changed }
            try renameTopic(id: topic.id, newTitle: name)
        }
    }
}

public final class Database: @unchecked Sendable {
    public let path: String
    public var isInMemory: Bool { path == ":memory:" }
    private var db: OpaquePointer?
    private let lock = NSRecursiveLock()
    private var commitListeners: [UUID: AsyncStream<Void>.Continuation] = [:]
    @TaskLocal static var applyingCloudChanges = false
    private let encoder = JSONEncoder()
    private let decoder = JSONDecoder()
    private let transient = unsafeBitCast(-1, to: sqlite3_destructor_type.self)

    public convenience init(inMemory: Bool) throws {
        try self.init(path: inMemory ? ":memory:" : nil)
    }

    public convenience init(url: URL) throws {
        try self.init(path: url.path)
    }

    // Background archive reads must not take the reader's connection lock
    // for the duration of a large ZIP extraction or initialize a new catalog.
    private var immutableSource = false
    private var networkLibrary = false
    internal init(readOnlyPath: String, immutable: Bool = false) throws {
        path = readOnlyPath
        immutableSource = immutable
        readOnlySource = true
        let source = immutable ? URL(fileURLWithPath: path).absoluteString + "?immutable=1" : path
        let flags = SQLITE_OPEN_READONLY | SQLITE_OPEN_FULLMUTEX | (immutable ? SQLITE_OPEN_URI : 0)
        guard sqlite3_open_v2(source, &db, flags, nil) == SQLITE_OK else {
            let message = db.map { String(cString: sqlite3_errmsg($0)) } ?? "Cannot read library"
            sqlite3_close(db)
            db = nil
            throw DatabaseError.open(message)
        }
        // Private readers otherwise fail immediately during the exclusive
        // commit phase on rollback-journal volumes. Do not block cancelled views.
        sqlite3_busy_handler(db, { _, attempts in
            guard !Task.isCancelled, attempts < 250 else { return 0 }
            sqlite3_sleep(min(20, attempts + 1))
            return 1
        }, nil)
        sqlite3_exec(db, "PRAGMA trusted_schema=OFF", nil, nil, nil)
    }

    /// Performs a fast read-only query without acquiring a write transaction or
    /// opening a duplicate SMB connection on network libraries.
    public func fastRead<T>(_ read: (Database) throws -> T) throws -> T {
        if isInMemory || networkLibrary {
            return try withDatabaseLock {
                try Task.checkCancellation()
                return try read(self)
            }
        }
        return try privateSnapshot(cancellable: true, read)
    }

    func withReadSnapshot<T>(cancellable: Bool = false, _ read: (Database) throws -> T) throws -> T {
        // A second :memory: connection would be empty. Hold the recursive lock
        // across all statements so a writer cannot commit between two reads.
        if isInMemory { return try withDatabaseLock { try read(self) } }
        // Rollback journals on network shares cannot commit while a background
        // snapshot holds a shared lock. Serialize these with our writes, keeping
        // the separate read-only connection and its cancellation handler.
        if networkLibrary {
            return try lock.withLock {
                if cancellable { try Task.checkCancellation() }
                return try privateSnapshot(cancellable: cancellable, read)
            }
        }
        return try privateSnapshot(cancellable: cancellable, read)
    }

    private func privateSnapshot<T>(cancellable: Bool, _ read: (Database) throws -> T) throws -> T {
        let reader = try Database(readOnlyPath: path, immutable: immutableSource)
        if cancellable {
            // Only interrupt this private connection. On rollback-journal volumes
            // a cancelled scan can otherwise hold a shared lock until its sort ends.
            sqlite3_progress_handler(reader.db, 500, { _ in Task.isCancelled ? 1 : 0 }, nil)
        }
        return try reader.transaction { try read(reader) }
    }

    public init(path: String? = nil, preserveJournalMode: Bool = false) throws {
        let resolvedPath: String
        if let path {
            resolvedPath = path
        } else {
            let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first!
            let directory = base.appendingPathComponent("MarginGraph", isDirectory: true)
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            resolvedPath = directory.appendingPathComponent("MarginGraph.sqlite").path
        }
        self.path = resolvedPath
        networkLibrary = Self.isNetworkVolume(path: resolvedPath)

        // If database is on a network volume (SMB/NFS), sanitize it to DELETE mode if needed before opening
        if resolvedPath != ":memory:", !preserveJournalMode {
            Self.sanitizeDatabaseForNetworkVolumeIfNeeded(atPath: resolvedPath)
        }

        if sqlite3_open_v2(resolvedPath, &db, SQLITE_OPEN_CREATE | SQLITE_OPEN_READWRITE | SQLITE_OPEN_FULLMUTEX, nil) != SQLITE_OK {
            let message = db.map { String(cString: sqlite3_errmsg($0)) } ?? "unknown error"
            sqlite3_close(db)
            db = nil
            throw DatabaseError.open(message)
        }

        do {
            try execute("PRAGMA foreign_keys = ON;")
            try execute("PRAGMA busy_timeout = 5000;")
            if resolvedPath != ":memory:", !preserveJournalMode {
                if networkLibrary {
                    try? execute("PRAGMA journal_mode = DELETE;")
                } else {
                    try? execute("PRAGMA journal_mode = WAL;")
                }
            }
            // The built-in library opens synchronously at launch. Optional covering
            // indexes can wait. Use a separate connection so
            // the shelf can read immediately without waiting on our lock.
            if try initializeSchema(deferCatalogIndex: path == nil) {
                Task.detached(priority: .utility) {
                    guard FileManager.default.fileExists(atPath: resolvedPath) else { return }
                    do {
                        _ = try Database(path: resolvedPath, preserveJournalMode: true)
                    } catch {
                        // The transaction leaves the prior version intact for a retry on next launch.
                        NSLog("Could not prepare the built-in catalog index: %@", error.localizedDescription)
                    }
                }
            }
        } catch {
            sqlite3_close(db)
            db = nil
            throw error
        }
    }

    deinit {
        for listener in commitListeners.values { listener.finish() }
        sqlite3_close(db)
    }

    // MARK: - Network Volume & Journal Mode Management

    /// Detects whether a given file URL is situated on a remote/network volume (e.g. SMB, NFS, AFP).
    public static func isNetworkVolume(url: URL) -> Bool {
        var checkURL = url
        let fm = FileManager.default
        while !fm.fileExists(atPath: checkURL.path) && checkURL.path != "/" {
            let parent = checkURL.deletingLastPathComponent()
            if parent == checkURL { break }
            checkURL = parent
        }
        if let values = try? checkURL.resourceValues(forKeys: [.volumeIsLocalKey]),
           let isLocal = values.volumeIsLocal {
            return !isLocal
        }
        return false
    }

    /// Detects whether a given file path is situated on a remote/network volume (e.g. SMB, NFS, AFP).
    public static func isNetworkVolume(path: String) -> Bool {
        guard path != ":memory:" else { return false }
        return isNetworkVolume(url: URL(fileURLWithPath: path))
    }

    /// Checks if an existing database located on a network volume has WAL mode enabled in its file header.
    /// Because SMB/NFS mounts do not support POSIX shared memory or mmap for WAL mode (-shm index),
    /// SQLite fails immediately with error 14 (unable to open database file) if opened in WAL mode on a network share.
    /// This method safely converts the database to standard DELETE rollback journal mode using a temporary local copy.
    public static func sanitizeDatabaseForNetworkVolumeIfNeeded(atPath path: String) {
        guard path != ":memory:", isNetworkVolume(path: path) else { return }
        let fileURL = URL(fileURLWithPath: path)
        let fm = FileManager.default
        guard fm.fileExists(atPath: path) else { return }

        // Inspect page 1 header bytes 18 & 19 (file format write/read version: 1 = rollback/delete, 2 = WAL)
        guard let handle = try? FileHandle(forReadingFrom: fileURL) else { return }
        let header = handle.readData(ofLength: 100)
        try? handle.close()

        guard header.count >= 100 else { return }
        let isWAL = (header[18] == 2 || header[19] == 2)
        guard isWAL else { return }

        // Copy to local temporary directory where WAL checkpointing is fully supported by APFS
        let tempDir = fm.temporaryDirectory.appendingPathComponent("mg_wal_fix_\(UUID().uuidString)", isDirectory: true)
        try? fm.createDirectory(at: tempDir, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: tempDir) }

        let tempDB = tempDir.appendingPathComponent("temp.sqlite")
        guard (try? fm.copyItem(at: fileURL, to: tempDB)) != nil else { return }

        let walURL = URL(fileURLWithPath: path + "-wal")
        let shmURL = URL(fileURLWithPath: path + "-shm")
        if fm.fileExists(atPath: walURL.path) {
            try? fm.copyItem(at: walURL, to: tempDir.appendingPathComponent("temp.sqlite-wal"))
        }
        if fm.fileExists(atPath: shmURL.path) {
            try? fm.copyItem(at: shmURL, to: tempDir.appendingPathComponent("temp.sqlite-shm"))
        }

        // Open locally and checkpoint WAL completely into main database file, reverting to DELETE mode
        var localDb: OpaquePointer?
        if sqlite3_open_v2(tempDB.path, &localDb, SQLITE_OPEN_READWRITE, nil) == SQLITE_OK, let localDb {
            sqlite3_exec(localDb, "PRAGMA wal_checkpoint(TRUNCATE);", nil, nil, nil)
            sqlite3_exec(localDb, "PRAGMA journal_mode = DELETE;", nil, nil, nil)
            sqlite3_close(localDb)
        }

        // Atomically replace the network database with the converted DELETE-mode database
        do {
            let tempFinal = tempDir.appendingPathComponent("clean.sqlite")
            try fm.moveItem(at: tempDB, to: tempFinal)
            _ = try fm.replaceItemAt(fileURL, withItemAt: tempFinal)
            try? fm.removeItem(at: walURL)
            try? fm.removeItem(at: shmURL)
        } catch {
            // Fallback overwrite if replaceItemAt fails on network filesystem
            try? fm.removeItem(at: fileURL)
            try? fm.copyItem(at: tempDB, to: fileURL)
            try? fm.removeItem(at: walURL)
            try? fm.removeItem(at: shmURL)
        }
    }

    private static let currentSchemaVersion: Int32 = 32

    // Older imports hashed the entire MarginNote key without retaining it.
    // The optional recovery index contains only keys from the original source.
    static let legacyBackupIDs: [UUID: String] = {
        let directory = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
        guard let file = directory?.appendingPathComponent("MarginGraph/MarginNoteBackups.json"),
              let data = try? Data(contentsOf: file),
              let keys = try? JSONDecoder().decode([String].self, from: data) else { return [:] }
        return backupIndex(keys)
    }()

    static func backupIndex(_ keys: [String]) -> [UUID: String] {
        var result = [UUID: String]()
        for key in keys {
            let id = Document.stableUUID(key)
            if Topic.backupStamp(key, for: id) != nil { result[id] = key }
        }
        return result
    }

    private func migrateBackupIDs() throws {
        if try !hasColumn("margin_backup_id", in: "topics") {
            try execute("ALTER TABLE topics ADD COLUMN margin_backup_id TEXT")
            try recoverMarginNoteBackups(Self.legacyBackupIDs)
        }
    }

    func recoverMarginNoteBackups(_ index: [UUID: String]) throws {
        guard !index.isEmpty else { return }
        try withStatement("UPDATE topics SET margin_backup_id=? WHERE id=? AND margin_backup_id IS NULL") { stmt in
            for (id, key) in index where Topic.backupStamp(key, for: id) != nil {
                sqlite3_reset(stmt)
                bind(key, to: 1, in: stmt)
                bind(id.uuidString, to: 2, in: stmt)
                try requireDone(stmt)
            }
        }
    }

    // Read-only batch tools can still open an unmigrated library.
    private var readOnlySource = false
    private var readOnlyBackupColumn: String?
    private var backupColumn: String {
        get throws {
            guard readOnlySource else { return "margin_backup_id" }
            return try lock.withLock {
                if let readOnlyBackupColumn { return readOnlyBackupColumn }
                let column = try hasColumn("margin_backup_id", in: "topics") ? "margin_backup_id" : "NULL"
                readOnlyBackupColumn = column
                return column
            }
        }
    }

    // A recovery index may arrive after migration or on a read-only catalog.
    // Only canonical UUIDs derived here can appear in the statement.
    private static let legacyTopicPredicate: String = {
        guard !legacyBackupIDs.isEmpty else { return "" }
        let ids = legacyBackupIDs.keys.map { "'\($0.uuidString)'" }.joined(separator: ",")
        return " OR id IN (\(ids))"
    }()

    var activeTopicSQL: String {
        get throws {
            "NOT IN (SELECT id FROM topics WHERE \(try backupColumn) IS NOT NULL\(Self.legacyTopicPredicate))"
        }
    }

    private func migrateReferencePins() throws {
        if try !hasColumn("pinned", in: "reference_study_links") {
            try execute("ALTER TABLE reference_study_links ADD COLUMN pinned INTEGER NOT NULL DEFAULT 0;")
        }
    }

    private func migrateReviewSettings() throws {
        if try !hasColumn("memory", in: "review_items") {
            try execute("ALTER TABLE review_items ADD COLUMN memory TEXT;")
        }
        try execute("CREATE TABLE IF NOT EXISTS review_settings(scope TEXT PRIMARY KEY, preference TEXT NOT NULL);")
    }

    /// Returns true only when a separate connection must finish the index.
    @discardableResult
    func initializeSchema(deferCatalogIndex: Bool = false) throws -> Bool {
        var version: Int32 = 0
        try withStatement("PRAGMA user_version;") { stmt in
            if sqlite3_step(stmt) == SQLITE_ROW {
                version = sqlite3_column_int(stmt, 0)
            }
        }
        if version >= Self.currentSchemaVersion { return false }
        let pendingIndex = deferCatalogIndex && version < 28 && version != 24 && version != 26
        if version >= 27 {
            // Version 27 can be reopened query-only while an index is deferred.
            // Later upgrades always write the version, so reserve the writer first.
            try transaction(immediate: version >= 28) {
                if try !hasColumn("stroke", in: "card_links") {
                    try execute("ALTER TABLE card_links ADD COLUMN stroke TEXT;")
                }
                try migrateReviewSettings()
                try migrateReferencePins()
                try migrateBackupIDs()
                if version >= 28 { try execute("PRAGMA user_version = \(Self.currentSchemaVersion);") }
            }
            if version >= 28 || pendingIndex { return pendingIndex }
        }

        if version < 6 { try initializeLegacySchema(from: version) }
        try execute("""
        CREATE TABLE IF NOT EXISTS notebook_citations(
            topic_id TEXT PRIMARY KEY REFERENCES topics(id) ON DELETE CASCADE,
            source TEXT NOT NULL
        );
        CREATE TABLE IF NOT EXISTS reference_study_links(
            bibliography_path TEXT NOT NULL,
            citation_key TEXT NOT NULL,
            topic_id TEXT NOT NULL REFERENCES topics(id) ON DELETE CASCADE,
            book_md5 TEXT,
            PRIMARY KEY(bibliography_path, citation_key)
        );
        CREATE TABLE IF NOT EXISTS imported_note_aliases(
            fragment_id TEXT PRIMARY KEY,
            owner_id TEXT NOT NULL,
            topic_id TEXT NOT NULL REFERENCES topics(id) ON DELETE CASCADE
        );
        CREATE INDEX IF NOT EXISTS idx_imported_note_aliases_owner ON imported_note_aliases(owner_id);
        CREATE TABLE IF NOT EXISTS imported_note_merge_state(
            topic_id TEXT PRIMARY KEY REFERENCES topics(id) ON DELETE CASCADE
        );
        CREATE TABLE IF NOT EXISTS imported_comment_recovery(
            document_md5 TEXT PRIMARY KEY REFERENCES imported_packages(document_md5) ON DELETE CASCADE
        );
        CREATE TABLE IF NOT EXISTS imported_tag_assignment_recovery(
            document_md5 TEXT PRIMARY KEY REFERENCES imported_packages(document_md5) ON DELETE CASCADE
        );
        CREATE TABLE IF NOT EXISTS imported_tag_comment_recovery(
            document_md5 TEXT PRIMARY KEY REFERENCES imported_packages(document_md5) ON DELETE CASCADE
        );
        """)
        if try !hasColumn("rich_comments", in: "cards") {
            try execute("ALTER TABLE cards ADD COLUMN rich_comments TEXT;")
        }
        try transaction {
            if version < 27, try !hasColumn("stroke", in: "card_links") {
                try execute("ALTER TABLE card_links ADD COLUMN stroke TEXT;")
            }
            if try !hasColumn("map_order", in: "cards") {
                try execute("ALTER TABLE cards ADD COLUMN map_order INTEGER;")
            }
            if try !hasColumn("pdf_import_marks", in: "cards") {
                try execute("ALTER TABLE cards ADD COLUMN pdf_import_marks TEXT;")
            }
            if try !hasColumn("citation_location", in: "cards") {
                try execute("ALTER TABLE cards ADD COLUMN citation_location TEXT;")
            }
            if version < 13 { try createPDFReplacementHistory() }
            if version < 14 { try createPDFReplacementRedoHistory(recoverLegacy: version == 13) }
            try execute("""
                CREATE TABLE IF NOT EXISTS review_tags(
                    tag_key TEXT PRIMARY KEY, name TEXT NOT NULL, enabled INTEGER NOT NULL,
                    deck_id TEXT NOT NULL UNIQUE REFERENCES card_decks(id) ON DELETE CASCADE
                );
                """)
            if version < 19 { try createZettelSchema() }
            if version < 20 { try createStudySearchIndex() }
            if try !hasColumn("outline", in: "zettel_projects") {
                try execute("ALTER TABLE zettel_projects ADD COLUMN outline TEXT;")
            }
            try execute("""
                CREATE TABLE IF NOT EXISTS zettel_reviews(
                    note_id TEXT PRIMARY KEY REFERENCES zettel_notes(id) ON DELETE CASCADE,
                    schedule TEXT NOT NULL
                );
                """)
            try migrateReviewSettings()
            try migrateReferencePins()
            try migrateBackupIDs()
            if version == 22 { try execute("DROP INDEX IF EXISTS idx_cards_topic_book") }
            if !pendingIndex {
                // Include creation time so ordered book repair can also avoid
                // reading large card payloads. Replace the two-key preview index.
                try execute("""
                    CREATE INDEX IF NOT EXISTS idx_cards_topic_book ON cards(topic_id, book_md5, created_at)
                    WHERE book_md5 != '';
                    CREATE INDEX IF NOT EXISTS idx_cards_tags ON cards(tags,id) WHERE tags<>'[]';
                    CREATE INDEX IF NOT EXISTS idx_zettel_tags ON zettel_notes(tags,id) WHERE tags<>'[]';
                    CREATE INDEX IF NOT EXISTS idx_cards_created ON cards(created_at DESC,id);
                    CREATE INDEX IF NOT EXISTS idx_cards_title ON cards(title COLLATE NOCASE,id);
                    """)
            }
            try execute("PRAGMA user_version = \(pendingIndex ? 27 : Self.currentSchemaVersion);")
        }
        return pendingIndex
    }

    private func initializeLegacySchema(from version: Int32) throws {
        try execute("""
        CREATE TABLE IF NOT EXISTS imported_packages(
            document_md5 TEXT PRIMARY KEY,
            topic_ids TEXT NOT NULL,
            snapshot BLOB NOT NULL,
            archive BLOB NOT NULL
        );
        CREATE TABLE IF NOT EXISTS retired_import_documents(
            file_path TEXT PRIMARY KEY, md5 TEXT NOT NULL
        );
        CREATE TABLE IF NOT EXISTS documents(
            id TEXT PRIMARY KEY, title TEXT NOT NULL, file_path TEXT NOT NULL,
            md5 TEXT NOT NULL UNIQUE, total_pages INTEGER NOT NULL, last_visited REAL,
            last_page_index INTEGER NOT NULL DEFAULT 0,
            last_page_offset_y REAL NOT NULL DEFAULT 0.0,
            mind_pan_x REAL,
            mind_pan_y REAL,
            mind_zoom_scale REAL,
            document_type TEXT NOT NULL DEFAULT 'pdf',
            folder_id TEXT
        );
        CREATE TABLE IF NOT EXISTS document_folders(
            id TEXT PRIMARY KEY,
            parent_id TEXT,
            name TEXT NOT NULL,
            created_at REAL NOT NULL,
            updated_at REAL NOT NULL
        );
        CREATE TABLE IF NOT EXISTS topics(
            id TEXT PRIMARY KEY, title TEXT NOT NULL, book_md5_list TEXT NOT NULL,
            created_at REAL NOT NULL, updated_at REAL NOT NULL,
            mind_pan_x REAL,
            mind_pan_y REAL,
            mind_zoom_scale REAL,
            last_document_md5 TEXT
        );
        CREATE TABLE IF NOT EXISTS cards(
            id TEXT PRIMARY KEY, topic_id TEXT NOT NULL, book_md5 TEXT, title TEXT NOT NULL,
            highlight_text TEXT NOT NULL, notes_text TEXT NOT NULL, group_note_id TEXT,
            mind_x REAL, mind_y REAL, mind_links TEXT NOT NULL, is_folded INTEGER NOT NULL,
            start_page INTEGER, end_page INTEGER, start_x REAL, start_y REAL, end_x REAL, end_y REAL,
            color_index INTEGER NOT NULL, tags TEXT NOT NULL, highlight_pic_hash TEXT,
            created_at REAL NOT NULL, updated_at REAL NOT NULL,
            highlight_rects TEXT NOT NULL DEFAULT '[]',
            emphasis_list TEXT NOT NULL DEFAULT '[]',
            excerpt_segments TEXT NOT NULL DEFAULT '[]',
            emphasis_rects TEXT NOT NULL DEFAULT '[]',
            media_type TEXT NOT NULL DEFAULT 'pdf',
            video_start_time REAL,
            video_end_time REAL,
            FOREIGN KEY(topic_id) REFERENCES topics(id) ON DELETE CASCADE
        );
        CREATE INDEX IF NOT EXISTS idx_cards_topic ON cards(topic_id);
        CREATE INDEX IF NOT EXISTS idx_cards_parent ON cards(topic_id, group_note_id);
        CREATE INDEX IF NOT EXISTS idx_cards_book_md5 ON cards(book_md5);
        CREATE TABLE IF NOT EXISTS card_links(
            id TEXT PRIMARY KEY, topic_id TEXT NOT NULL, source_card_id TEXT NOT NULL,
            target_card_id TEXT NOT NULL, label TEXT, is_bidirectional INTEGER NOT NULL,
            FOREIGN KEY(topic_id) REFERENCES topics(id) ON DELETE CASCADE
        );
        CREATE INDEX IF NOT EXISTS idx_links_topic ON card_links(topic_id);
        CREATE TABLE IF NOT EXISTS review_items(
            card_id TEXT PRIMARY KEY, ease_factor REAL NOT NULL, interval_days INTEGER NOT NULL,
            repetitions INTEGER NOT NULL, due_date REAL NOT NULL, last_reviewed REAL
        );
        CREATE INDEX IF NOT EXISTS idx_review_due ON review_items(due_date);
        CREATE TABLE IF NOT EXISTS document_bookmarks(
            document_md5 TEXT NOT NULL, page_index INTEGER NOT NULL, created_at REAL NOT NULL,
            PRIMARY KEY(document_md5, page_index)
        );
        CREATE TABLE IF NOT EXISTS card_decks(
            id TEXT PRIMARY KEY, title TEXT NOT NULL,
            created_at REAL NOT NULL, updated_at REAL NOT NULL
        );
        CREATE TABLE IF NOT EXISTS deck_cards(
            deck_id TEXT NOT NULL, card_id TEXT NOT NULL,
            created_at REAL NOT NULL,
            PRIMARY KEY(deck_id, card_id),
            FOREIGN KEY(deck_id) REFERENCES card_decks(id) ON DELETE CASCADE,
            FOREIGN KEY(card_id) REFERENCES cards(id) ON DELETE CASCADE
        );
        CREATE INDEX IF NOT EXISTS idx_deck_cards_deck ON deck_cards(deck_id);
        CREATE INDEX IF NOT EXISTS idx_deck_cards_card ON deck_cards(card_id);
        CREATE TABLE IF NOT EXISTS deck_reviews(
            deck_id TEXT PRIMARY KEY,
            last_reviewed REAL NOT NULL
        );
        CREATE VIRTUAL TABLE IF NOT EXISTS cards_fts USING fts5(
            title, highlight_text, notes_text, tags,
            content='cards', content_rowid='rowid',
            tokenize='unicode61 remove_diacritics 2'
        );
        CREATE TRIGGER IF NOT EXISTS cards_ai AFTER INSERT ON cards BEGIN
            INSERT INTO cards_fts(rowid, title, highlight_text, notes_text, tags)
            VALUES (new.rowid, new.title, new.highlight_text, new.notes_text, new.tags);
        END;
        CREATE TRIGGER IF NOT EXISTS cards_ad AFTER DELETE ON cards BEGIN
            INSERT INTO cards_fts(cards_fts, rowid, title, highlight_text, notes_text, tags)
            VALUES ('delete', old.rowid, old.title, old.highlight_text, old.notes_text, old.tags);
        END;
        CREATE TRIGGER IF NOT EXISTS cards_au AFTER UPDATE ON cards BEGIN
            INSERT INTO cards_fts(cards_fts, rowid, title, highlight_text, notes_text, tags)
            VALUES ('delete', old.rowid, old.title, old.highlight_text, old.notes_text, old.tags);
            INSERT INTO cards_fts(rowid, title, highlight_text, notes_text, tags)
            VALUES (new.rowid, new.title, new.highlight_text, new.notes_text, new.tags);
        END;
        """)
        if try !hasColumn("highlight_rects", in: "cards") {
            try execute("ALTER TABLE cards ADD COLUMN highlight_rects TEXT NOT NULL DEFAULT '[]';")
        }
        if try !hasColumn("emphasis_list", in: "cards") {
            try execute("ALTER TABLE cards ADD COLUMN emphasis_list TEXT NOT NULL DEFAULT '[]';")
        }
        if try !hasColumn("excerpt_segments", in: "cards") {
            try execute("ALTER TABLE cards ADD COLUMN excerpt_segments TEXT NOT NULL DEFAULT '[]';")
        }
        if try !hasColumn("emphasis_rects", in: "cards") {
            try execute("ALTER TABLE cards ADD COLUMN emphasis_rects TEXT NOT NULL DEFAULT '[]';")
        }
        if try !hasColumn("media_type", in: "cards") {
            try execute("ALTER TABLE cards ADD COLUMN media_type TEXT NOT NULL DEFAULT 'pdf';")
        }
        if try !hasColumn("video_start_time", in: "cards") {
            try execute("ALTER TABLE cards ADD COLUMN video_start_time REAL;")
        }
        if try !hasColumn("video_end_time", in: "cards") {
            try execute("ALTER TABLE cards ADD COLUMN video_end_time REAL;")
        }
        if try !hasColumn("document_type", in: "documents") {
            try execute("ALTER TABLE documents ADD COLUMN document_type TEXT NOT NULL DEFAULT 'pdf';")
        }
        if try !hasColumn("last_page_index", in: "documents") {
            try execute("ALTER TABLE documents ADD COLUMN last_page_index INTEGER NOT NULL DEFAULT 0;")
        }
        if try !hasColumn("last_page_offset_y", in: "documents") {
            try execute("ALTER TABLE documents ADD COLUMN last_page_offset_y REAL NOT NULL DEFAULT 0.0;")
        }
        if try !hasColumn("mind_pan_x", in: "documents") {
            try execute("ALTER TABLE documents ADD COLUMN mind_pan_x REAL;")
        }
        if try !hasColumn("mind_pan_y", in: "documents") {
            try execute("ALTER TABLE documents ADD COLUMN mind_pan_y REAL;")
        }
        if try !hasColumn("mind_zoom_scale", in: "documents") {
            try execute("ALTER TABLE documents ADD COLUMN mind_zoom_scale REAL;")
        }
        if try !hasColumn("mind_pan_x", in: "topics") {
            try execute("ALTER TABLE topics ADD COLUMN mind_pan_x REAL;")
        }
        if try !hasColumn("mind_pan_y", in: "topics") {
            try execute("ALTER TABLE topics ADD COLUMN mind_pan_y REAL;")
        }
        if try !hasColumn("mind_zoom_scale", in: "topics") {
            try execute("ALTER TABLE topics ADD COLUMN mind_zoom_scale REAL;")
        }
        if try !hasColumn("last_document_md5", in: "topics") {
            try execute("ALTER TABLE topics ADD COLUMN last_document_md5 TEXT;")
        }
        if try !hasColumn("folder_id", in: "documents") {
            try execute("ALTER TABLE documents ADD COLUMN folder_id TEXT;")
        }
        try execute("""
        CREATE TABLE IF NOT EXISTS document_folders(
            id TEXT PRIMARY KEY,
            parent_id TEXT,
            name TEXT NOT NULL,
            created_at REAL NOT NULL,
            updated_at REAL NOT NULL
        );
        """)
        if try !hasColumn("parent_id", in: "document_folders") {
            try execute("ALTER TABLE document_folders ADD COLUMN parent_id TEXT;")
        }
        if version == 0 {
            try? execute("INSERT INTO cards_fts(cards_fts) VALUES('rebuild');")
        }
        try execute("""
        CREATE TABLE IF NOT EXISTS topic_document_exclusions(
            topic_id TEXT NOT NULL REFERENCES topics(id) ON DELETE CASCADE,
            book_md5 TEXT NOT NULL,
            PRIMARY KEY(topic_id, book_md5)
        );
        """)
        try repairDocumentIDs()
    }

    private func hasColumn(_ column: String, in table: String) throws -> Bool {
        try withStatement("PRAGMA table_info(\(table))") { statement in
            while try nextRow(statement) {
                if let name = text(statement, 1), name == column {
                    return true
                }
            }
            return false
        }
    }

    public func checkpointAndRevertToRollbackJournal() throws {
        try execute("PRAGMA wal_checkpoint(TRUNCATE);")
        try execute("PRAGMA journal_mode = DELETE;")
    }

    public func execute(_ sql: String) throws {
        try withDatabaseLock {
            var error: UnsafeMutablePointer<CChar>?
            guard sqlite3_exec(db, sql, nil, nil, &error) == SQLITE_OK else {
                let message = error.map { String(cString: $0) } ?? String(cString: sqlite3_errmsg(db))
                sqlite3_free(error)
                throw DatabaseError.sqlite(message)
            }
        }
    }

    public func transaction<T>(_ block: () throws -> T) throws -> T {
        try transaction(immediate: false, block)
    }

    public func transaction<T>(immediate: Bool, _ block: () throws -> T) throws -> T {
        try withDatabaseLock {
            try execute(immediate ? "BEGIN IMMEDIATE TRANSACTION;" : "BEGIN TRANSACTION;")
            do {
                let result = try block()
                try execute("COMMIT;")
                return result
            } catch {
                try? execute("ROLLBACK;")
                throw error
            }
        }
    }

    // An existing book is readable even when another connection holds a
    // RESERVED lock, or an old reader prevents our visit from committing.
    // Only callers with an optional write may supply a read-only fallback.
    public func readerTransaction<T>(allowSnapshot: Bool, write: () throws -> T,
                                     snapshot: (Database) throws -> T) throws -> T {
        guard allowSnapshot, !isInMemory else { return try transaction(immediate: true, write) }
        do {
            return try withDatabaseLock {
                let timeout = try withStatement("PRAGMA busy_timeout") { row -> Int32 in
                    guard try nextRow(row) else { throw DatabaseError.encoding }
                    return sqlite3_column_int(row, 0)
                }
                sqlite3_busy_timeout(db, 150)
                defer { sqlite3_busy_timeout(db, timeout) }
                do {
                    try execute("BEGIN IMMEDIATE")
                    do {
                        let value = try write()
                        try execute("COMMIT")
                        return value
                    } catch {
                        let busy = sqlite3_errcode(db) == SQLITE_BUSY
                        try execute("ROLLBACK")
                        if busy { throw ReaderBusy() }
                        throw error
                    }
                } catch {
                    if sqlite3_errcode(db) == SQLITE_BUSY { throw ReaderBusy() }
                    throw error
                }
            }
        } catch is ReaderBusy {
            try Task.checkCancellation()
            return try withReadSnapshot(cancellable: true, snapshot)
        }
    }

    private struct ReaderBusy: Error {}

    // A retained package can contain entire books. Stream SQLite pages to the
    // temporary ZIP instead of materializing the archive in mobile memory.
    func copyRetainedArchive(row: Int64, to url: URL) throws {
        try withDatabaseLock {
            var blob: OpaquePointer?
            guard sqlite3_blob_open(db, "main", "imported_packages", "archive",
                                    row, 0, &blob) == SQLITE_OK, let blob else {
                throw DatabaseError.sqlite("Cannot open retained archive")
            }
            defer { sqlite3_blob_close(blob) }
            let length = sqlite3_blob_bytes(blob)
            #if os(iOS)
            let directory = url.deletingLastPathComponent()
            if let free = try directory.resourceValues(forKeys: [.volumeAvailableCapacityKey]).volumeAvailableCapacity,
               free < Int(length) + 64_000_000 {
                throw DatabaseError.open("Insufficient space to stage the retained package")
            }
            #endif
            try Data().write(to: url)
            let file = try FileHandle(forWritingTo: url)
            defer { try? file.close() }
            var offset: Int32 = 0
            var buffer = Data(count: 256 * 1024)
            while offset < length {
                try Task.checkCancellation()
                let count = min(Int32(buffer.count), length - offset)
                let status = buffer.withUnsafeMutableBytes {
                    sqlite3_blob_read(blob, $0.baseAddress, count, offset)
                }
                guard status == SQLITE_OK else { throw DatabaseError.sqlite("Cannot read retained archive") }
                try file.write(contentsOf: buffer.prefix(Int(count)))
                offset += count
            }
        }
    }

    func localCommits() -> AsyncStream<Void> {
        let id = UUID()
        let (stream, sink) = AsyncStream<Void>.makeStream(bufferingPolicy: .bufferingNewest(1))
        sink.onTermination = { [weak self] _ in
            guard let self else { return }
            self.lock.withLock { self.commitListeners[id] = nil }
        }
        lock.withLock { commitListeners[id] = sink }
        return stream
    }

    internal func withDatabaseLock<T>(_ block: () throws -> T) rethrows -> T {
        lock.lock()
        defer { lock.unlock() }
        // The outer transaction observes completed writes. Nested statements,
        // rolled-back transactions, read snapshots and remote imports are silent.
        guard !commitListeners.isEmpty, !Self.applyingCloudChanges, sqlite3_get_autocommit(db) != 0
        else { return try block() }
        let before = sqlite3_total_changes64(db)
        let result = try block()
        if sqlite3_get_autocommit(db) != 0, sqlite3_total_changes64(db) != before {
            for listener in commitListeners.values { listener.yield() }
        }
        return result
    }

    // SQLITE_BUSY, interruption and IO errors are never a valid end of a list.
    internal func nextRow(_ statement: OpaquePointer) throws -> Bool {
        switch sqlite3_step(statement) {
        case SQLITE_ROW: return true
        case SQLITE_DONE: return false
        default: throw DatabaseError.sqlite(String(cString: sqlite3_errmsg(db)))
        }
    }

    internal func withStatement<T>(_ sql: String, _ body: (OpaquePointer) throws -> T) throws -> T {
        try withDatabaseLock {
            var statement: OpaquePointer?
            guard sqlite3_prepare_v2(db, sql, -1, &statement, nil) == SQLITE_OK, let statement else {
                throw DatabaseError.sqlite(String(cString: sqlite3_errmsg(db)))
            }
            defer { sqlite3_finalize(statement) }
            return try body(statement)
        }
    }

    internal func bind(_ value: String?, to index: Int32, in statement: OpaquePointer) {
        if let value {
            sqlite3_bind_text(statement, index, value, -1, transient)
        } else {
            sqlite3_bind_null(statement, index)
        }
    }

    internal func bind(_ value: Int?, to index: Int32, in statement: OpaquePointer) {
        if let value { sqlite3_bind_int64(statement, index, sqlite3_int64(value)) }
        else { sqlite3_bind_null(statement, index) }
    }

    internal func bind(_ value: Double?, to index: Int32, in statement: OpaquePointer) {
        if let value { sqlite3_bind_double(statement, index, value) }
        else { sqlite3_bind_null(statement, index) }
    }

    internal func text(_ statement: OpaquePointer, _ column: Int32) -> String? {
        guard sqlite3_column_type(statement, column) != SQLITE_NULL,
              let pointer = sqlite3_column_text(statement, column) else { return nil }
        return String(cString: pointer)
    }

    internal func int(_ statement: OpaquePointer, _ column: Int32) -> Int? {
        sqlite3_column_type(statement, column) == SQLITE_NULL ? nil : Int(sqlite3_column_int64(statement, column))
    }

    internal func double(_ statement: OpaquePointer, _ column: Int32) -> Double? {
        sqlite3_column_type(statement, column) == SQLITE_NULL ? nil : sqlite3_column_double(statement, column)
    }

    private func jsonString<T: Encodable>(_ value: T) throws -> String {
        guard let string = String(data: try encoder.encode(value), encoding: .utf8) else {
            throw DatabaseError.encoding
        }
        return string
    }

    private func decodeJSON<T: Decodable>(_ type: T.Type, _ string: String?) throws -> T {
        guard let string, let data = string.data(using: .utf8) else { throw DatabaseError.encoding }
        return try decoder.decode(type, from: data)
    }

    internal func requireDone(_ statement: OpaquePointer) throws {
        guard sqlite3_step(statement) == SQLITE_DONE else {
            throw DatabaseError.sqlite(String(cString: sqlite3_errmsg(db)))
        }
    }

    public func insertDocument(_ document: Document, deduplicateByTitle: Bool = true) throws {
        var doc = document
        // An explicit import can restore a previously retired source; discovery skips it.
        try clearRetiredDocumentPath(document.filePath)

        // 1. Existing by MD5: preserve canonical ID and file path if incoming is empty
        if let existing = try getDocumentByMD5(md5: document.md5) {
            doc.id = existing.id
            if doc.filePath.isEmpty && !existing.filePath.isEmpty {
                doc.filePath = existing.filePath
            }
            if doc.lastPageIndex == 0 && doc.lastPageOffsetY == 0 {
                doc.lastPageIndex = existing.lastPageIndex
                doc.lastPageOffsetY = existing.lastPageOffsetY
            }
            if doc.mindPanX == nil && existing.mindPanX != nil {
                doc.mindPanX = existing.mindPanX
                doc.mindPanY = existing.mindPanY
                doc.mindZoomScale = existing.mindZoomScale
            }
            if doc.folderId == nil && existing.folderId != nil {
                doc.folderId = existing.folderId
            }
        } else if let collision = try getDocument(id: doc.id), collision.md5 != doc.md5 {
            doc.id = Document.stableUUID(doc.md5)
            if let stillCollision = try getDocument(id: doc.id), stillCollision.md5 != doc.md5 {
                doc.id = UUID()
            }
        }

        // 2. Existing by File Path: deduplicate if another document shares the same physical path
        if !doc.filePath.isEmpty, let existingByPath = try getDocumentByPath(filePath: doc.filePath), existingByPath.md5 != doc.md5 {
            let existingCards = (try? cardCountForDocument(md5: existingByPath.md5)) ?? 0
            let newCards = (try? cardCountForDocument(md5: doc.md5)) ?? 0

            // Prefer incoming if it has >= cards, or if existing has 0 cards, or if incoming is 64-char MarginNote hash vs 32-char fallback
            let preferNew = (newCards >= existingCards) || (existingCards == 0) || (doc.md5.count == 64 && existingByPath.md5.count == 32)
            if preferNew {
                try execute("DELETE FROM documents WHERE id = '\(existingByPath.id.uuidString)';")
                try migrateDocumentMD5(from: existingByPath.md5, to: doc.md5)
                let sidecar = URL(fileURLWithPath: doc.filePath).appendingPathExtension("md5")
                try? doc.md5.write(to: sidecar, atomically: true, encoding: .utf8)
            } else {
                // Existing has more cards; adopt existing MD5 and ID
                doc.md5 = existingByPath.md5
                doc.id = existingByPath.id
            }
        }

        // 3. Existing by Folder & Title: prevent duplicate document names in the same folder
        let cleanTitle = doc.title.trimmingCharacters(in: .whitespacesAndNewlines)
        if deduplicateByTitle, !cleanTitle.isEmpty,
           let existingByTitle = try? allDocuments().first(where: {
               $0.id != doc.id &&
               !Self.isMovedPath($0.filePath) &&
               $0.folderId == doc.folderId &&
               $0.title.trimmingCharacters(in: .whitespacesAndNewlines).localizedCaseInsensitiveCompare(cleanTitle) == .orderedSame
           }) {
            let existingCards = (try? cardCountForDocument(md5: existingByTitle.md5)) ?? 0
            let newCards = (try? cardCountForDocument(md5: doc.md5)) ?? 0
            if newCards > existingCards {
                try execute("DELETE FROM documents WHERE id = '\(existingByTitle.id.uuidString)';")
                try migrateDocumentMD5(from: existingByTitle.md5, to: doc.md5)
            } else {
                doc.id = existingByTitle.id
                if doc.md5 != existingByTitle.md5 {
                    try migrateDocumentMD5(from: doc.md5, to: existingByTitle.md5)
                    doc.md5 = existingByTitle.md5
                }
            }
        }

        // 4. Purge any duplicate rows that might share the same file_path with a different ID
        if !doc.filePath.isEmpty {
            try withStatement("DELETE FROM documents WHERE file_path = ? AND id != ?") { statement in
                bind(doc.filePath, to: 1, in: statement)
                bind(doc.id.uuidString, to: 2, in: statement)
                try requireDone(statement)
            }
        }

        try withStatement("INSERT OR REPLACE INTO documents(id,title,file_path,md5,total_pages,last_visited,last_page_index,last_page_offset_y,mind_pan_x,mind_pan_y,mind_zoom_scale,document_type,folder_id) VALUES(?,?,?,?,?,?,?,?,?,?,?,?,?)") { statement in
            bind(doc.id.uuidString, to: 1, in: statement)
            bind(doc.title, to: 2, in: statement)
            bind(doc.filePath, to: 3, in: statement)
            bind(doc.md5, to: 4, in: statement)
            bind(doc.totalPages, to: 5, in: statement)
            bind(doc.lastVisited?.timeIntervalSince1970, to: 6, in: statement)
            bind(doc.lastPageIndex, to: 7, in: statement)
            bind(doc.lastPageOffsetY, to: 8, in: statement)
            bind(doc.mindPanX, to: 9, in: statement)
            bind(doc.mindPanY, to: 10, in: statement)
            bind(doc.mindZoomScale, to: 11, in: statement)
            bind(doc.documentType, to: 12, in: statement)
            bind(doc.folderId?.uuidString, to: 13, in: statement)
            try requireDone(statement)
        }
    }

    public func repairDocumentIDs() throws {
        let docs = try allDocuments()
        for doc in docs {
            let canonicalID = Document.stableUUID(doc.md5)
            if doc.id != canonicalID {
                if let other = try getDocument(id: canonicalID), other.md5 != doc.md5 {
                    let tempID = UUID()
                    try execute("UPDATE documents SET id = '\(tempID.uuidString)' WHERE id = '\(other.id.uuidString)';")
                }
                try execute("UPDATE documents SET id = '\(canonicalID.uuidString)' WHERE id = '\(doc.id.uuidString)';")
            }
        }
    }

    public func getDocument(id: UUID) throws -> Document? {
        try document(where: "id = ?", value: id.uuidString)
    }

    public func getDocumentByMD5(md5: String) throws -> Document? {
        try document(where: "md5 = ?", value: md5)
    }

    public func getDocumentByPath(filePath: String) throws -> Document? {
        try document(where: "file_path = ?", value: filePath)
    }

    public func cardCountForDocument(md5: String) throws -> Int {
        try withStatement("SELECT count(*) FROM cards WHERE book_md5 = ? OR book_md5 LIKE ? OR ? LIKE (book_md5 || '%')") { statement in
            bind(md5, to: 1, in: statement)
            bind("\(md5)%", to: 2, in: statement)
            bind(md5, to: 3, in: statement)
            guard sqlite3_step(statement) == SQLITE_ROW else { return 0 }
            return int(statement, 0) ?? 0
        }
    }

    public func migrateDocumentMD5(from oldMD5: String, to newMD5: String) throws {
        guard oldMD5 != newMD5, !oldMD5.isEmpty, !newMD5.isEmpty else { return }
        try withStatement("UPDATE cards SET book_md5 = ? WHERE book_md5 = ?") { statement in
            bind(newMD5, to: 1, in: statement)
            bind(oldMD5, to: 2, in: statement)
            try requireDone(statement)
        }
        try withStatement("UPDATE document_bookmarks SET document_md5 = ? WHERE document_md5 = ?") { statement in
            bind(newMD5, to: 1, in: statement)
            bind(oldMD5, to: 2, in: statement)
            try requireDone(statement)
        }
        let topics = try allTopics()
        for var topic in topics {
            if topic.bookMD5List.contains(oldMD5) {
                topic.bookMD5List.removeAll { $0 == oldMD5 }
                if !topic.bookMD5List.contains(newMD5) {
                    topic.bookMD5List.append(newMD5)
                }
                try updateTopic(topic)
            }
        }
    }

    public func document(byMD5 md5: String) throws -> Document? {
        try document(where: "md5 = ?", value: md5)
    }

    public func document(id: UUID) throws -> Document? {
        try document(where: "id = ?", value: id.uuidString)
    }

    private func document(where clause: String, value: String) throws -> Document? {
        try withStatement("SELECT id,title,file_path,md5,total_pages,last_visited,last_page_index,last_page_offset_y,mind_pan_x,mind_pan_y,mind_zoom_scale,document_type,folder_id FROM documents WHERE \(clause) LIMIT 1") { statement in
            bind(value, to: 1, in: statement)
            guard sqlite3_step(statement) == SQLITE_ROW else { return nil }
            return decodeDocument(statement)
        }
    }

    public func allDocuments() throws -> [Document] {
        try withStatement("SELECT id,title,file_path,md5,total_pages,last_visited,last_page_index,last_page_offset_y,mind_pan_x,mind_pan_y,mind_zoom_scale,document_type,folder_id FROM documents ORDER BY title") { statement in
            var result: [Document] = []
            while try nextRow(statement) {
                if let row = decodeDocument(statement) { result.append(row) }
            }
            return result
        }
    }

    private func decodeDocument(_ statement: OpaquePointer) -> Document? {
        guard let id = text(statement, 0).flatMap(UUID.init(uuidString:)),
            let title = text(statement, 1),
            let path = text(statement, 2),
            let md5 = text(statement, 3) else { return nil }
        return Document(
            id: id,
            title: title,
            filePath: path,
            md5: md5,
            totalPages: int(statement, 4) ?? 0,
            lastVisited: double(statement, 5).map(Date.init(timeIntervalSince1970:)),
            lastPageIndex: int(statement, 6) ?? 0,
            lastPageOffsetY: double(statement, 7) ?? 0.0,
            mindPanX: double(statement, 8),
            mindPanY: double(statement, 9),
            mindZoomScale: double(statement, 10),
            documentType: text(statement, 11) ?? "pdf",
            folderId: text(statement, 12).flatMap(UUID.init(uuidString:))
        )
    }

    // MARK: - Document Folders

    public func allFolders() throws -> [DocumentFolder] {
        try withStatement("SELECT id, parent_id, name, created_at, updated_at FROM document_folders ORDER BY name COLLATE NOCASE ASC") { statement in
            var result: [DocumentFolder] = []
            while sqlite3_step(statement) == SQLITE_ROW {
                guard let id = text(statement, 0).flatMap(UUID.init(uuidString:)),
                      let name = text(statement, 2),
                      let created = double(statement, 3).map(Date.init(timeIntervalSince1970:)),
                      let updated = double(statement, 4).map(Date.init(timeIntervalSince1970:)) else { continue }
                let parentId = text(statement, 1).flatMap(UUID.init(uuidString:))
                result.append(DocumentFolder(id: id, parentId: parentId, name: name, createdAt: created, updatedAt: updated))
            }
            return result
        }
    }

    public func insertFolder(_ folder: DocumentFolder) throws {
        try withStatement("INSERT OR REPLACE INTO document_folders(id, parent_id, name, created_at, updated_at) VALUES(?,?,?,?,?)") { statement in
            bind(folder.id.uuidString, to: 1, in: statement)
            bind(folder.parentId?.uuidString, to: 2, in: statement)
            bind(folder.name, to: 3, in: statement)
            bind(folder.createdAt.timeIntervalSince1970, to: 4, in: statement)
            bind(folder.updatedAt.timeIntervalSince1970, to: 5, in: statement)
            try requireDone(statement)
        }
    }

    public func renameFolder(id: UUID, newName: String) throws {
        try withStatement("UPDATE document_folders SET name = ?, updated_at = ? WHERE id = ?") { statement in
            bind(newName, to: 1, in: statement)
            bind(Date().timeIntervalSince1970, to: 2, in: statement)
            bind(id.uuidString, to: 3, in: statement)
            try requireDone(statement)
        }
    }

    public func updateFolderParent(folderID: UUID, parentID: UUID?) throws {
        try withStatement("UPDATE document_folders SET parent_id = ?, updated_at = ? WHERE id = ?") { statement in
            bind(parentID?.uuidString, to: 1, in: statement)
            bind(Date().timeIntervalSince1970, to: 2, in: statement)
            bind(folderID.uuidString, to: 3, in: statement)
            try requireDone(statement)
        }
    }

    public func deleteFolder(id: UUID) throws {
        var parentId: String? = nil
        try withStatement("SELECT parent_id FROM document_folders WHERE id = ?") { statement in
            bind(id.uuidString, to: 1, in: statement)
            if sqlite3_step(statement) == SQLITE_ROW {
                parentId = text(statement, 0)
            }
        }
        try withStatement("UPDATE documents SET folder_id = ? WHERE folder_id = ?") { statement in
            bind(parentId, to: 1, in: statement)
            bind(id.uuidString, to: 2, in: statement)
            try requireDone(statement)
        }
        try withStatement("UPDATE document_folders SET parent_id = ? WHERE parent_id = ?") { statement in
            bind(parentId, to: 1, in: statement)
            bind(id.uuidString, to: 2, in: statement)
            try requireDone(statement)
        }
        try delete("DELETE FROM document_folders WHERE id = ?", id.uuidString)
    }

    public func updateDocumentFolder(documentID: UUID, folderID: UUID?) throws {
        try withStatement("UPDATE documents SET folder_id = ? WHERE id = ?") { statement in
            bind(folderID?.uuidString, to: 1, in: statement)
            bind(documentID.uuidString, to: 2, in: statement)
            try requireDone(statement)
        }
    }

    public func renameDocument(id: UUID, newTitle: String) throws {
        try withStatement("UPDATE documents SET title = ? WHERE id = ?") { statement in
            bind(newTitle, to: 1, in: statement)
            bind(id.uuidString, to: 2, in: statement)
            try requireDone(statement)
        }
    }

    public func updateDocumentLastVisited(id: UUID, date: Date = Date()) throws {
        try withStatement("UPDATE documents SET last_visited = ? WHERE id = ?") { stmt in
            bind(date.timeIntervalSince1970, to: 1, in: stmt)
            bind(id.uuidString, to: 2, in: stmt)
            try requireDone(stmt)
        }
    }

    public func updateDocumentPages(id: UUID, pages: Int) throws {
        try withStatement("UPDATE documents SET total_pages = ? WHERE id = ?") { stmt in
            bind(pages, to: 1, in: stmt)
            bind(id.uuidString, to: 2, in: stmt)
            try requireDone(stmt)
        }
    }

    public func updateDocumentPosition(md5: String, pageIndex: Int, pageOffsetY: Double) throws {
        try withStatement("UPDATE documents SET last_page_index = ?, last_page_offset_y = ? WHERE md5 = ?") { statement in
            bind(pageIndex, to: 1, in: statement)
            bind(pageOffsetY, to: 2, in: statement)
            bind(md5, to: 3, in: statement)
            try requireDone(statement)
        }
    }

    public func updateDocumentMindMapPosition(md5: String, panX: Double, panY: Double, zoomScale: Double) throws {
        try withStatement("UPDATE documents SET mind_pan_x = ?, mind_pan_y = ?, mind_zoom_scale = ? WHERE md5 = ?") { statement in
            bind(panX, to: 1, in: statement)
            bind(panY, to: 2, in: statement)
            bind(zoomScale, to: 3, in: statement)
            bind(md5, to: 4, in: statement)
            try requireDone(statement)
        }
    }

    public func insertTopic(_ topic: Topic) throws {
        let books = try jsonString(topic.bookMD5List)
        try withStatement("""
            INSERT INTO topics(id,title,book_md5_list,created_at,updated_at,mind_pan_x,mind_pan_y,mind_zoom_scale,last_document_md5,margin_backup_id)
            VALUES(?,?,?,?,?,?,?,?,?,?)
            ON CONFLICT(id) DO UPDATE SET title=excluded.title, book_md5_list=excluded.book_md5_list,
                created_at=excluded.created_at, updated_at=excluded.updated_at, mind_pan_x=excluded.mind_pan_x,
                mind_pan_y=excluded.mind_pan_y, mind_zoom_scale=excluded.mind_zoom_scale,
                last_document_md5=excluded.last_document_md5,
                margin_backup_id=coalesce(excluded.margin_backup_id,topics.margin_backup_id)
            """) { statement in
            bind(topic.id.uuidString, to: 1, in: statement)
            bind(topic.title, to: 2, in: statement)
            bind(books, to: 3, in: statement)
            bind(topic.createdAt.timeIntervalSince1970, to: 4, in: statement)
            bind(topic.updatedAt.timeIntervalSince1970, to: 5, in: statement)
            bind(topic.mindPanX, to: 6, in: statement)
            bind(topic.mindPanY, to: 7, in: statement)
            bind(topic.mindZoomScale, to: 8, in: statement)
            bind(topic.lastDocumentMD5, to: 9, in: statement)
            bind(topic.isBackup ? topic.marginNoteBackupID : Self.legacyBackupIDs[topic.id], to: 10, in: statement)
            try requireDone(statement)
        }
    }

    public func updateTopic(_ topic: Topic) throws {
        let books = try jsonString(topic.bookMD5List)
        try withStatement("UPDATE topics SET title=?,book_md5_list=?,created_at=?,updated_at=?,mind_pan_x=?,mind_pan_y=?,mind_zoom_scale=?,last_document_md5=? WHERE id=?") { statement in
            bind(topic.title, to: 1, in: statement)
            bind(books, to: 2, in: statement)
            bind(topic.createdAt.timeIntervalSince1970, to: 3, in: statement)
            bind(topic.updatedAt.timeIntervalSince1970, to: 4, in: statement)
            bind(topic.mindPanX, to: 5, in: statement)
            bind(topic.mindPanY, to: 6, in: statement)
            bind(topic.mindZoomScale, to: 7, in: statement)
            bind(topic.lastDocumentMD5, to: 8, in: statement)
            bind(topic.id.uuidString, to: 9, in: statement)
            try requireDone(statement)
        }
    }

    public func updateTopicMindMapPosition(id: UUID, panX: Double, panY: Double, zoomScale: Double) throws {
        try withStatement("UPDATE topics SET mind_pan_x = ?, mind_pan_y = ?, mind_zoom_scale = ? WHERE id = ?") { statement in
            bind(panX, to: 1, in: statement)
            bind(panY, to: 2, in: statement)
            bind(zoomScale, to: 3, in: statement)
            bind(id.uuidString, to: 4, in: statement)
            try requireDone(statement)
        }
    }

    public func updateTopicLastDocument(id: UUID, md5: String) throws {
        try withStatement("UPDATE topics SET last_document_md5 = ? WHERE id = ?") { statement in
            bind(md5, to: 1, in: statement)
            bind(id.uuidString, to: 2, in: statement)
            try requireDone(statement)
        }
    }

    public func renameTopic(id: UUID, newTitle: String) throws {
        try withStatement("UPDATE topics SET title = ?, updated_at = ? WHERE id = ?") { statement in
            bind(newTitle, to: 1, in: statement)
            bind(Date().timeIntervalSince1970, to: 2, in: statement)
            bind(id.uuidString, to: 3, in: statement)
            try requireDone(statement)
        }
    }

    public func deleteTopic(id: UUID) throws {
        try delete("DELETE FROM deck_cards WHERE card_id IN (SELECT id FROM cards WHERE topic_id = ?)", id.uuidString)
        try delete("DELETE FROM review_items WHERE card_id IN (SELECT id FROM cards WHERE topic_id = ?)", id.uuidString)
        try delete("DELETE FROM card_links WHERE topic_id = ?", id.uuidString)
        try delete("DELETE FROM cards WHERE topic_id = ?", id.uuidString)
        try delete("DELETE FROM topics WHERE id = ?", id.uuidString)
    }

    public func getTopic(id: UUID) throws -> Topic? {
        try withStatement("SELECT id,title,book_md5_list,created_at,updated_at,mind_pan_x,mind_pan_y,mind_zoom_scale,last_document_md5,\(try backupColumn) FROM topics WHERE id=?") { statement in
            bind(id.uuidString, to: 1, in: statement)
            guard try nextRow(statement) else { return nil }
            return try decodeTopic(statement)
        }
    }

    public func allTopics() throws -> [Topic] {
        try withStatement("SELECT id,title,book_md5_list,created_at,updated_at,mind_pan_x,mind_pan_y,mind_zoom_scale,last_document_md5,\(try backupColumn) FROM topics ORDER BY title") { statement in
            var result: [Topic] = []
            while try nextRow(statement) {
                if let row = try decodeTopic(statement) { result.append(row) }
            }
            return result
        }
    }

    private func decodeTopic(_ statement: OpaquePointer) throws -> Topic? {
        guard let id = text(statement, 0).flatMap(UUID.init(uuidString:)),
              let title = text(statement, 1) else { return nil }
        let books = (try? decodeJSON([String].self, text(statement, 2))) ?? []
        return Topic(
            id: id,
            title: title,
            bookMD5List: books,
            createdAt: Date(timeIntervalSince1970: double(statement, 3) ?? 0),
            updatedAt: Date(timeIntervalSince1970: double(statement, 4) ?? 0),
            mindPanX: double(statement, 5),
            mindPanY: double(statement, 6),
            mindZoomScale: double(statement, 7),
            lastDocumentMD5: text(statement, 8),
            marginNoteBackupID: text(statement, 9) ?? Self.legacyBackupIDs[id]
        )
    }

    public func insertCard(_ card: NoteCard) throws { try writeCard(card) }
    public func updateCard(_ card: NoteCard) throws { try writeCard(card) }

    private static let writeCardSQL: String = {
        let columns = [
            "id", "topic_id", "book_md5", "title", "highlight_text", "notes_text",
            "group_note_id", "mind_x", "mind_y", "mind_links", "is_folded",
            "start_page", "end_page", "start_x", "start_y", "end_x", "end_y",
            "color_index", "tags", "highlight_pic_hash", "created_at", "updated_at",
            "highlight_rects", "emphasis_list", "excerpt_segments", "emphasis_rects",
            "media_type", "video_start_time", "video_end_time", "rich_comments", "map_order", "pdf_import_marks", "citation_location"
        ]
        let values = Array(repeating: "?", count: columns.count).joined(separator: ",")
        let updates = columns.dropFirst().map { "\($0) = excluded.\($0)" }.joined(separator: ",")
        // Keep the existing row identity and its deck memberships when editing it.
        return "INSERT INTO cards(\(columns.joined(separator: ","))) VALUES(\(values)) ON CONFLICT(id) DO UPDATE SET \(updates)"
    }()

    // Both card saves and explicit deck removals may run inside a larger
    // editor or importer transaction. Keep each tag change atomic either way.
    func withReviewTagSavepoint(_ changes: () throws -> Void) throws {
        try withDatabaseLock {
            try execute("SAVEPOINT tagged_card")
            do {
                try changes()
                try execute("RELEASE tagged_card")
            } catch {
                try? execute("ROLLBACK TO tagged_card; RELEASE tagged_card")
                throw error
            }
        }
    }

    private func writeCard(_ card: NoteCard) throws {
        try withReviewTagSavepoint {
            let decks = try reviewDeckChanges(for: card)
            try writeCardSnapshot(card)
            for deck in decks.removed { try deleteDeckMembership(cardId: card.id, deckId: deck) }
            for deck in decks.added { try addCardsToDeck(cardIds: [card.id], deckId: deck) }
        }
    }

    // History replay restores the captured memberships separately.
    func writeCardSnapshot(_ card: NoteCard) throws {
        let links = try jsonString(card.mindLinks.map(\.uuidString))
        let tags = try jsonString(card.tags)
        let highlightRects = try jsonString(card.highlightRects)
        let emphasisList = try jsonString(card.emphasisList)
        let excerptSegments = try jsonString(card.excerptSegments)
        let emphasisRects = try jsonString(card.emphasisRects)
        let richComments = try card.richComments.map { try jsonString($0) }
        try withStatement(Self.writeCardSQL) { statement in
            bind(card.id.uuidString, to: 1, in: statement)
            bind(card.topicId.uuidString, to: 2, in: statement)
            bind(card.bookMD5, to: 3, in: statement)
            bind(card.title, to: 4, in: statement)
            bind(card.highlightText, to: 5, in: statement)
            bind(card.notesText, to: 6, in: statement)
            bind(card.groupNoteId?.uuidString, to: 7, in: statement)
            bind(card.mindPos.map { Double($0.x) }, to: 8, in: statement)
            bind(card.mindPos.map { Double($0.y) }, to: 9, in: statement)
            bind(links, to: 10, in: statement)
            bind(card.isFolded ? 1 : 0, to: 11, in: statement)
            bind(card.startPage, to: 12, in: statement)
            bind(card.endPage, to: 13, in: statement)
            bind(card.startPos.map { Double($0.x) }, to: 14, in: statement)
            bind(card.startPos.map { Double($0.y) }, to: 15, in: statement)
            bind(card.endPos.map { Double($0.x) }, to: 16, in: statement)
            bind(card.endPos.map { Double($0.y) }, to: 17, in: statement)
            bind(card.colorIndex, to: 18, in: statement)
            bind(tags, to: 19, in: statement)
            bind(card.highlightPicHash, to: 20, in: statement)
            bind(card.createdAt.timeIntervalSince1970, to: 21, in: statement)
            bind(card.updatedAt.timeIntervalSince1970, to: 22, in: statement)
            bind(highlightRects, to: 23, in: statement)
            bind(emphasisList, to: 24, in: statement)
            bind(excerptSegments, to: 25, in: statement)
            bind(emphasisRects, to: 26, in: statement)
            bind(card.mediaType, to: 27, in: statement)
            bind(card.videoStartTime, to: 28, in: statement)
            bind(card.videoEndTime, to: 29, in: statement)
            bind(richComments, to: 30, in: statement)
            bind(card.mapOrder, to: 31, in: statement)
            bind(try card.importedPDFMarks.map { try jsonString($0) }, to: 32, in: statement)
            bind(card.citationLocation, to: 33, in: statement)
            try requireDone(statement)
        }
    }

    public func deleteCard(id: UUID) throws {
        try delete("DELETE FROM cards WHERE id=?", id.uuidString)
    }

    public func getCard(id: UUID) throws -> NoteCard? {
        try withStatement("SELECT * FROM cards WHERE id=?") { statement in
            bind(id.uuidString, to: 1, in: statement)
            guard sqlite3_step(statement) == SQLITE_ROW else { return nil }
            return try decodeCard(statement)
        }
    }

    public func cardForNoteLink(id: UUID) throws -> NoteCard? {
        if let card = try getCard(id: id) { return card }
        return try withStatement("""
            SELECT c.* FROM imported_note_aliases a
            JOIN cards c ON c.id = a.owner_id AND c.topic_id = a.topic_id
            WHERE a.fragment_id = ?
            """) { statement in
            bind(id.uuidString, to: 1, in: statement)
            guard sqlite3_step(statement) == SQLITE_ROW else { return nil }
            return try decodeCard(statement)
        }
    }

    public func totalCardCount() throws -> Int {
        try withStatement("SELECT count(*) FROM cards") { statement in
            guard sqlite3_step(statement) == SQLITE_ROW else { return 0 }
            return Int(sqlite3_column_int(statement, 0))
        }
    }

    public func cardCountsByTopic() throws -> [UUID: Int] {
        try withStatement("SELECT topic_id, count(*) FROM cards WHERE topic_id IS NOT NULL GROUP BY topic_id") { statement in
            var results: [UUID: Int] = [:]
            while sqlite3_step(statement) == SQLITE_ROW {
                if let topicIDStr = text(statement, 0), let topicID = UUID(uuidString: topicIDStr) {
                    results[topicID] = Int(sqlite3_column_int(statement, 1))
                }
            }
            return results
        }
    }

    public func cardCountsByDocument() throws -> [String: Int] {
        try withStatement("SELECT book_md5, count(*) FROM cards WHERE book_md5 IS NOT NULL AND book_md5 != '' AND topic_id \(try activeTopicSQL) GROUP BY book_md5") { statement in
            var results: [String: Int] = [:]
            while try nextRow(statement) {
                if let md5 = text(statement, 0) {
                    results[md5] = Int(sqlite3_column_int(statement, 1))
                }
            }
            return results
        }
    }

    public func dueCardCountsByTopic(asOf date: Date = Date()) throws -> [UUID: Int] {
        try cardCountsAndDueCountsByTopic(asOf: date).due
    }

    public func cardCountsAndDueCountsByTopic(
        asOf date: Date = Date()
    ) throws -> (total: [UUID: Int], due: [UUID: Int]) {
        // Count cards through the covering topic index, then visit card rows only
        // for reviews scheduled in the future. Unreviewed cards are already due.
        let sql = """
        SELECT topic_id, sum(total), sum(total) - sum(deferred)
        FROM (
            SELECT topic_id, count(*) AS total, 0 AS deferred FROM cards GROUP BY topic_id
            UNION ALL
            SELECT c.topic_id, 0, count(*) FROM review_items r
            CROSS JOIN cards c ON c.id = r.card_id
            WHERE r.due_date > ? GROUP BY c.topic_id
        )
        GROUP BY topic_id
        """
        return try withStatement(sql) { statement in
            bind(date.timeIntervalSince1970, to: 1, in: statement)
            var totals: [UUID: Int] = [:]
            var dueCounts: [UUID: Int] = [:]
            while try nextRow(statement) {
                if let topicIDStr = text(statement, 0), let topicID = UUID(uuidString: topicIDStr) {
                    totals[topicID] = Int(sqlite3_column_int64(statement, 1))
                    let due = Int(sqlite3_column_int64(statement, 2))
                    if due > 0 { dueCounts[topicID] = due }
                }
            }
            return (totals, dueCounts)
        }
    }

    public func cardsForTopic(id: UUID) throws -> [NoteCard] {
        try cards(sql: "SELECT * FROM cards WHERE topic_id=? ORDER BY created_at", values: [id.uuidString])
    }

    public func notebookGraph(id: UUID) throws -> (cards: [NoteCard], links: [CardLink]) {
        try transaction(immediate: true) { try restoreMarginNoteHierarchy(in: id) }
    }

    // Also called inside the import transaction before merging into an older notebook.
    public func restoreMarginNoteHierarchy(in topicID: UUID) throws -> (cards: [NoteCard], links: [CardLink]) {
        // Viewing history must not coalesce or delete the original fragments.
        if try getTopic(id: topicID)?.isBackup == true {
            return try (cardsForTopic(id: topicID), linksForTopic(id: topicID))
        }
        try ImportedPackageStore.recoverNoteMetadata(database: self, topicID: topicID)
        let storedCards = try cardsForTopic(id: topicID)
        let storedLinks = try linksForTopic(id: topicID)
        var cards = storedCards
        var links = storedLinks
        let groups = try legacyMergedNoteGroups(in: cards)
        let owners = MarginNoteMergedNotes.combine(cards: &cards, links: &links, groups: groups)
        MarginNoteHierarchy.restore(cards: &cards, links: &links)
        if cards != storedCards {
            let previous = Dictionary(uniqueKeysWithValues: storedCards.map { ($0.id, $0) })
            for card in cards where previous[card.id] != card {
                try updateCard(card)
            }
        }
        if links != storedLinks {
            let remaining = Dictionary(uniqueKeysWithValues: links.map { ($0.id, $0) })
            for link in storedLinks {
                if let updated = remaining[link.id] {
                    if updated != link { try insertLink(updated) }
                } else {
                    try deleteLink(id: link.id)
                }
            }
        }
        for (fragment, owner) in owners {
            try transferMergedNoteState(fragment: fragment, owner: owner)
            try recordImportedNoteAlias(fragment: fragment, owner: owner)
            try deleteCard(id: fragment)
        }
        if !owners.isEmpty { try markImportedNoteMergesResolved(in: topicID) }
        return (cards, links)
    }

    func legacyMergedNoteGroups(in cards: [NoteCard]) throws -> [UUID: [UUID]] {
        let groups = MarginNoteMergedNotes.legacyGroups(in: cards)
        guard !groups.isEmpty else { return [:] }
        let topicIDs = Dictionary(uniqueKeysWithValues: cards.map { ($0.id, $0.topicId) })
        var checked = [UUID: Bool]()
        var unresolved = [UUID: [UUID]]()
        for (owner, fragments) in groups {
            guard let topicID = topicIDs[owner] else { continue }
            if checked[topicID] == nil {
                checked[topicID] = try withStatement("SELECT 1 FROM imported_note_merge_state WHERE topic_id = ?") { statement in
                    bind(topicID.uuidString, to: 1, in: statement)
                    return sqlite3_step(statement) == SQLITE_ROW
                }
            }
            if checked[topicID] == false { unresolved[owner] = fragments }
        }
        return unresolved
    }

    func markImportedNoteMergesResolved(in topicID: UUID) throws {
        try withStatement("INSERT OR IGNORE INTO imported_note_merge_state(topic_id) VALUES (?)") { statement in
            bind(topicID.uuidString, to: 1, in: statement)
            try requireDone(statement)
        }
    }

    func recordImportedNoteAlias(fragment: UUID, owner: UUID) throws {
        try withStatement("""
            INSERT OR REPLACE INTO imported_note_aliases(fragment_id, owner_id, topic_id)
            SELECT ?, id, topic_id FROM cards WHERE id = ?
            """) { statement in
            bind(fragment.uuidString, to: 1, in: statement)
            bind(owner.uuidString, to: 2, in: statement)
            try requireDone(statement)
        }
    }

    private func transferMergedNoteState(fragment: UUID, owner: UUID) throws {
        for sql in [
            "INSERT OR IGNORE INTO deck_cards(deck_id, card_id, created_at) SELECT deck_id, ?, created_at FROM deck_cards WHERE card_id = ?",
            "UPDATE OR IGNORE review_items SET card_id = ? WHERE card_id = ?",
            "UPDATE imported_note_aliases SET owner_id = ? WHERE owner_id = ?"
        ] {
            try withStatement(sql) { statement in
                bind(owner.uuidString, to: 1, in: statement)
                bind(fragment.uuidString, to: 2, in: statement)
                try requireDone(statement)
            }
        }
        try delete("DELETE FROM review_items WHERE card_id = ?", fragment.uuidString)
    }

    public func topicIDsForCardBookMD5(_ md5: String) throws -> [UUID] {
        // Keep prefix matching in the covering hash index, then fetch only
        // matching cards instead of scanning the full cards table over SMB.
        try withStatement("SELECT DISTINCT topic_id FROM cards WHERE book_md5 IN (SELECT DISTINCT book_md5 FROM cards WHERE book_md5 = ? OR book_md5 LIKE ? OR ? LIKE (book_md5 || '%'))") { statement in
            bind(md5, to: 1, in: statement)
            bind(md5 + "%", to: 2, in: statement)
            bind(md5, to: 3, in: statement)
            var ids: [UUID] = []
            while sqlite3_step(statement) == SQLITE_ROW {
                if let str = text(statement, 0), let uuid = UUID(uuidString: str) {
                    ids.append(uuid)
                }
            }
            return ids
        }
    }

    public func childCards(parentId: UUID?, topicId: UUID) throws -> [NoteCard] {
        if let parentId {
            return try cards(
                sql: "SELECT * FROM cards WHERE topic_id=? AND group_note_id=? ORDER BY created_at",
                values: [topicId.uuidString, parentId.uuidString]
            )
        }
        return try cards(
            sql: "SELECT * FROM cards WHERE topic_id=? AND group_note_id IS NULL ORDER BY created_at",
            values: [topicId.uuidString]
        )
    }

    public func searchCards(query: String, limit: Int = 100) throws -> [NoteCard] {
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return [] }
        let sanitized = trimmed.replacingOccurrences(of: "\"", with: "\"\"")
        let ftsQuery = "\"\(sanitized)\"*"
        let sql = """
        SELECT c.*
        FROM cards_fts
        JOIN cards c ON c.rowid = cards_fts.rowid
        WHERE cards_fts MATCH ? AND c.topic_id \(try activeTopicSQL)
        ORDER BY rank
        LIMIT ?;
        """
        return try withStatement(sql) { statement in
            bind(ftsQuery, to: 1, in: statement)
            bind(limit, to: 2, in: statement)
            var result: [NoteCard] = []
            while sqlite3_step(statement) == SQLITE_ROW {
                if let card = try decodeCard(statement) {
                    result.append(card)
                }
            }
            return result
        }
    }

    func cards(sql: String, values: [String]) throws -> [NoteCard] {
        try withStatement(sql) { statement in
            for (offset, value) in values.enumerated() {
                bind(value, to: Int32(offset + 1), in: statement)
            }
            var result: [NoteCard] = []
            while try nextRow(statement) {
                if let card = try decodeCard(statement) {
                    result.append(card)
                }
            }
            return result
        }
    }

    internal func decodeCard(_ statement: OpaquePointer) throws -> NoteCard? {
        guard let id = text(statement, 0).flatMap(UUID.init(uuidString:)),
              let topicId = text(statement, 1).flatMap(UUID.init(uuidString:)) else { return nil }

        let mindPos: CGPoint? = if let x = double(statement, 7), let y = double(statement, 8) {
            CGPoint(x: x, y: y)
        } else { nil }
        let startPos: CGPoint? = if let x = double(statement, 13), let y = double(statement, 14) {
            CGPoint(x: x, y: y)
        } else { nil }
        let endPos: CGPoint? = if let x = double(statement, 15), let y = double(statement, 16) {
            CGPoint(x: x, y: y)
        } else { nil }

        let linkStrings = (try? decodeJSON([String].self, text(statement, 9))) ?? []
        let tags = (try? decodeJSON([String].self, text(statement, 18))) ?? []
        let highlightRects = (try? decodeJSON([HighlightRect].self, text(statement, 22))) ?? []
        let emphasisList = (try? decodeJSON([String].self, text(statement, 23))) ?? []
        let excerptSegments = (try? decodeJSON([ExcerptSegment].self, text(statement, 24))) ?? []
        let emphasisRects = (try? decodeJSON([HighlightRect].self, text(statement, 25))) ?? []

        var card = NoteCard(
            id: id,
            topicId: topicId,
            bookMD5: text(statement, 2),
            title: text(statement, 3) ?? "",
            highlightText: text(statement, 4) ?? "",
            notesText: text(statement, 5) ?? "",
            groupNoteId: text(statement, 6).flatMap(UUID.init(uuidString:)),
            mindPos: mindPos,
            mindLinks: linkStrings.compactMap(UUID.init(uuidString:)),
            isFolded: (int(statement, 10) ?? 0) != 0,
            startPage: int(statement, 11),
            endPage: int(statement, 12),
            startPos: startPos,
            endPos: endPos,
            colorIndex: int(statement, 17) ?? 0,
            tags: tags,
            highlightPicHash: text(statement, 19),
            highlightRects: highlightRects,
            emphasisList: emphasisList,
            emphasisRects: emphasisRects,
            excerptSegments: excerptSegments,
            mediaType: text(statement, 26) ?? "pdf",
            videoStartTime: double(statement, 27),
            videoEndTime: double(statement, 28),
            createdAt: Date(timeIntervalSince1970: double(statement, 20) ?? 0),
            updatedAt: Date(timeIntervalSince1970: double(statement, 21) ?? 0),
            richComments: try? decodeJSON([RichNoteComment].self, text(statement, 29))
        )
        card.citationLocation = text(statement, 32)
        card.mapOrder = int(statement, 30)
        if let marks = text(statement, 31) {
            card.importedPDFMarks = try? decodeJSON([String].self, marks)
        }
        return card
    }

    public func insertLink(_ link: CardLink) throws {
        try withStatement("INSERT OR REPLACE INTO card_links(id,topic_id,source_card_id,target_card_id,label,is_bidirectional,stroke) VALUES(?,?,?,?,?,?,?)") { statement in
            bind(link.id.uuidString, to: 1, in: statement)
            bind(link.topicId.uuidString, to: 2, in: statement)
            bind(link.sourceCardId.uuidString, to: 3, in: statement)
            bind(link.targetCardId.uuidString, to: 4, in: statement)
            bind(link.label, to: 5, in: statement)
            bind(link.isBidirectional ? 1 : 0, to: 6, in: statement)
            bind(link.stroke?.rawValue, to: 7, in: statement)
            try requireDone(statement)
        }
    }

    public func deleteLink(id: UUID) throws {
        try delete("DELETE FROM card_links WHERE id=?", id.uuidString)
    }

    public func linksForTopic(id: UUID) throws -> [CardLink] {
        try withStatement("SELECT id,topic_id,source_card_id,target_card_id,label,is_bidirectional,stroke FROM card_links WHERE topic_id=?") { statement in
            bind(id.uuidString, to: 1, in: statement)
            var result: [CardLink] = []
            while try nextRow(statement) {
                if let linkId = text(statement, 0).flatMap(UUID.init(uuidString:)),
                   let topic = text(statement, 1).flatMap(UUID.init(uuidString:)),
                   let source = text(statement, 2).flatMap(UUID.init(uuidString:)),
                   let target = text(statement, 3).flatMap(UUID.init(uuidString:)) {
                    result.append(CardLink(
                        id: linkId,
                        topicId: topic,
                        sourceCardId: source,
                        targetCardId: target,
                        label: text(statement, 4),
                        isBidirectional: (int(statement, 5) ?? 0) != 0,
                        stroke: text(statement, 6).flatMap(CardLink.Stroke.init(rawValue:))
                    ))
                }
            }
            return result
        }
    }

    public func upsertReviewItem(_ item: ReviewItem) throws {
        try item.validateSchedule()
        try withStatement("INSERT OR REPLACE INTO review_items(card_id,ease_factor,interval_days,repetitions,due_date,last_reviewed,memory) VALUES(?,?,?,?,?,?,?)") { statement in
            bind(item.cardId.uuidString, to: 1, in: statement)
            bind(item.easeFactor, to: 2, in: statement)
            bind(item.intervalDays, to: 3, in: statement)
            bind(item.repetitions, to: 4, in: statement)
            bind(item.dueDate.timeIntervalSince1970, to: 5, in: statement)
            bind(item.lastReviewed?.timeIntervalSince1970, to: 6, in: statement)
            bind(try item.memory.map { String(decoding: try CloudRecord.encode($0), as: UTF8.self) }, to: 7, in: statement)
            try requireDone(statement)
        }
    }

    public func dueReviewItems(asOf date: Date = Date()) throws -> [ReviewItem] {
        try withStatement("SELECT * FROM review_items WHERE due_date<=? ORDER BY due_date") { statement in
            bind(date.timeIntervalSince1970, to: 1, in: statement)
            var result: [ReviewItem] = []
            while sqlite3_step(statement) == SQLITE_ROW {
                if let item = try decodeReviewItem(statement) { result.append(item) }
            }
            return result
        }
    }

    private func delete(_ sql: String, _ id: String) throws {
        try withStatement(sql) { statement in
            bind(id, to: 1, in: statement)
            try requireDone(statement)
        }
    }
}

extension Database {
    static let replacementDirectory = ".MarginGraphPDFReplacements"
    static let movedDirectory = ".MarginGraphMovedDocuments"

    static func isMovedPath(_ path: String) -> Bool {
        (path as NSString).pathComponents.contains(movedDirectory)
    }

    /// Catalog-only retirement after an explicit Replace. Source bytes and bookmarks remain intact.
    @discardableResult
    public func retireUnreferencedImportDocument(id: UUID) throws -> Bool {
        guard let doc = try getDocument(id: id), !doc.md5.isEmpty,
              try cardsForDocument(md5: doc.md5).isEmpty else { return false }
        func matches(_ hash: String) -> Bool {
            !hash.isEmpty && (hash == doc.md5 || hash.hasPrefix(doc.md5) || doc.md5.hasPrefix(hash))
        }
        guard try !allTopics().contains(where: { topic in
            topic.bookMD5List.contains(where: matches) || topic.lastDocumentMD5.map(matches) == true
        }) else { return false }
        if !doc.filePath.isEmpty {
            try recordRetiredDocumentPath(doc.filePath, md5: doc.md5)
        }
        try withStatement("DELETE FROM documents WHERE id = ?") { statement in
            bind(id.uuidString, to: 1, in: statement)
            try requireDone(statement)
        }
        return true
    }

    internal func recordRetiredDocumentPath(_ path: String, md5: String) throws {
        try withStatement("INSERT OR REPLACE INTO retired_import_documents(file_path,md5) VALUES(?,?)") { statement in
            bind(URL(fileURLWithPath: path).standardizedFileURL.path, to: 1, in: statement)
            bind(md5, to: 2, in: statement)
            try requireDone(statement)
        }
    }

    internal func clearRetiredDocumentPath(_ path: String) throws {
        try withStatement("DELETE FROM retired_import_documents WHERE file_path = ?") { statement in
            bind(URL(fileURLWithPath: path).standardizedFileURL.path, to: 1, in: statement)
            try requireDone(statement)
        }
    }

    func createPDFReplacementRedoHistory(recoverLegacy: Bool) throws {
        try execute("""
            CREATE TABLE IF NOT EXISTS pdf_replacement_redo(
                document_md5 TEXT NOT NULL, previous_path TEXT NOT NULL, replacement_path TEXT NOT NULL,
                PRIMARY KEY(document_md5, previous_path)
            );
            """)
        guard recoverLegacy else { return }
        // Before redo, restoring to the original left only the retired managed replacement.
        // A still-active managed revision can also have retired branches, so leave those alone.
        try withStatement("""
            INSERT OR IGNORE INTO pdf_replacement_redo(document_md5,previous_path,replacement_path)
            SELECT documents.md5, documents.file_path, legacy.file_path
            FROM documents
            JOIN (
                SELECT md5, MIN(file_path) AS file_path
                FROM retired_import_documents
                WHERE instr(file_path, ?1) > 0 AND lower(file_path) LIKE '%.pdf'
                GROUP BY md5 HAVING COUNT(*) = 1
            ) AS legacy ON legacy.md5 = documents.md5
            WHERE documents.document_type = 'pdf' AND lower(documents.file_path) LIKE '%.pdf'
                AND instr(documents.file_path, ?1) = 0
                AND NOT EXISTS (SELECT 1 FROM documents AS active WHERE active.file_path = legacy.file_path)
                AND NOT EXISTS (
                    SELECT 1 FROM pdf_replacement_history
                    WHERE replacement_path = legacy.file_path OR previous_path = legacy.file_path
                )
            """) { statement in
            bind("/\(Self.replacementDirectory)/", to: 1, in: statement)
            try requireDone(statement)
        }
    }

    func createPDFReplacementHistory() throws {
        try execute("""
            CREATE TABLE IF NOT EXISTS pdf_replacement_history(
                replacement_path TEXT PRIMARY KEY NOT NULL, previous_path TEXT NOT NULL
            );
            """)
        // Older replacements recorded a retired path without an explicit link to its successor.
        // Recover a predecessor only when the active file is a managed replacement and the match is unique.
        try withStatement("""
            INSERT OR IGNORE INTO pdf_replacement_history(replacement_path,previous_path)
            SELECT documents.file_path, legacy.file_path
            FROM documents
            JOIN (
                SELECT md5, MIN(file_path) AS file_path
                FROM retired_import_documents
                WHERE lower(file_path) LIKE '%.pdf'
                GROUP BY md5 HAVING COUNT(*) = 1
            ) AS legacy ON legacy.md5 = documents.md5
            WHERE documents.document_type = 'pdf'
                AND instr(documents.file_path, ?) > 0
                AND NOT EXISTS (SELECT 1 FROM documents AS active WHERE active.file_path = legacy.file_path)
            """) { statement in
            bind("/\(Self.replacementDirectory)/", to: 1, in: statement)
            try requireDone(statement)
        }
    }
}
