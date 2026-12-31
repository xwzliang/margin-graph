import Foundation
import SQLite3

struct CloudDirtySnapshot: Sendable {
    var ids: Set<CloudID> = []
    var fullScan = false
    var latestSeq: Int64 = 0
}

extension Database {
    /// Installs the lightweight `cloud_dirty` outbox table and SQLite triggers
    /// once per writable database so normal syncs only inspect items actually
    /// modified since the last sync instead of scanning the entire library.
    func ensureCloudDirtyTracking() throws {
        try Self.$applyingCloudChanges.withValue(true) {
            try withDatabaseLock {
            let hasTable = try withStatement("SELECT 1 FROM sqlite_master WHERE type='table' AND name='cloud_dirty'") { stmt in
                sqlite3_step(stmt) == SQLITE_ROW
            }
            if !hasTable {
                try execute("""
                CREATE TABLE IF NOT EXISTS cloud_dirty(
                    seq INTEGER PRIMARY KEY AUTOINCREMENT,
                    kind TEXT NOT NULL,
                    entity_key TEXT NOT NULL
                );
                CREATE INDEX IF NOT EXISTS idx_cloud_dirty_seq ON cloud_dirty(seq);
                """)
            }

            // Core library triggers (idempotent via IF NOT EXISTS).
            try execute("""
            CREATE TRIGGER IF NOT EXISTS mg_dirty_doc_ai AFTER INSERT ON documents BEGIN
                INSERT INTO cloud_dirty(kind, entity_key) VALUES ('document', NEW.md5);
                INSERT INTO cloud_dirty(kind, entity_key) SELECT 'folder', NEW.folder_id WHERE NEW.folder_id IS NOT NULL;
            END;
            CREATE TRIGGER IF NOT EXISTS mg_dirty_doc_au AFTER UPDATE ON documents BEGIN
                INSERT INTO cloud_dirty(kind, entity_key) VALUES ('document', NEW.md5);
                INSERT INTO cloud_dirty(kind, entity_key) SELECT 'document', OLD.md5 WHERE OLD.md5 != NEW.md5;
                INSERT INTO cloud_dirty(kind, entity_key) SELECT 'folder', NEW.folder_id WHERE NEW.folder_id IS NOT NULL AND (OLD.folder_id IS NULL OR OLD.folder_id != NEW.folder_id);
                INSERT INTO cloud_dirty(kind, entity_key) SELECT 'folder', OLD.folder_id WHERE OLD.folder_id IS NOT NULL AND (NEW.folder_id IS NULL OR OLD.folder_id != NEW.folder_id);
            END;
            CREATE TRIGGER IF NOT EXISTS mg_dirty_doc_ad AFTER DELETE ON documents BEGIN
                INSERT INTO cloud_dirty(kind, entity_key) VALUES ('document', OLD.md5);
                INSERT INTO cloud_dirty(kind, entity_key) SELECT 'folder', OLD.folder_id WHERE OLD.folder_id IS NOT NULL;
            END;

            CREATE TRIGGER IF NOT EXISTS mg_dirty_bm_ai AFTER INSERT ON document_bookmarks BEGIN
                INSERT INTO cloud_dirty(kind, entity_key) VALUES ('document', NEW.document_md5);
            END;
            CREATE TRIGGER IF NOT EXISTS mg_dirty_bm_ad AFTER DELETE ON document_bookmarks BEGIN
                INSERT INTO cloud_dirty(kind, entity_key) VALUES ('document', OLD.document_md5);
            END;

            CREATE TRIGGER IF NOT EXISTS mg_dirty_folder_ai AFTER INSERT ON document_folders BEGIN
                INSERT INTO cloud_dirty(kind, entity_key) VALUES ('folder', NEW.id);
                INSERT INTO cloud_dirty(kind, entity_key) SELECT 'folder', NEW.parent_id WHERE NEW.parent_id IS NOT NULL;
            END;
            CREATE TRIGGER IF NOT EXISTS mg_dirty_folder_au AFTER UPDATE ON document_folders BEGIN
                INSERT INTO cloud_dirty(kind, entity_key) VALUES ('folder', NEW.id);
                INSERT INTO cloud_dirty(kind, entity_key) SELECT 'folder', NEW.parent_id WHERE NEW.parent_id IS NOT NULL AND (OLD.parent_id IS NULL OR OLD.parent_id != NEW.parent_id);
                INSERT INTO cloud_dirty(kind, entity_key) SELECT 'folder', OLD.parent_id WHERE OLD.parent_id IS NOT NULL AND (NEW.parent_id IS NULL OR OLD.parent_id != NEW.parent_id);
            END;
            CREATE TRIGGER IF NOT EXISTS mg_dirty_folder_ad AFTER DELETE ON document_folders BEGIN
                INSERT INTO cloud_dirty(kind, entity_key) VALUES ('folder', OLD.id);
                INSERT INTO cloud_dirty(kind, entity_key) SELECT 'folder', OLD.parent_id WHERE OLD.parent_id IS NOT NULL;
            END;

            CREATE TRIGGER IF NOT EXISTS mg_dirty_topic_ai AFTER INSERT ON topics BEGIN
                INSERT INTO cloud_dirty(kind, entity_key) VALUES ('notebook', NEW.id);
                INSERT INTO cloud_dirty(kind, entity_key) VALUES ('doc_links', NEW.id);
            END;
            CREATE TRIGGER IF NOT EXISTS mg_dirty_topic_au AFTER UPDATE ON topics BEGIN
                INSERT INTO cloud_dirty(kind, entity_key) VALUES ('notebook', NEW.id);
                INSERT INTO cloud_dirty(kind, entity_key) SELECT 'doc_links', NEW.id WHERE OLD.book_md5_list != NEW.book_md5_list;
            END;
            CREATE TRIGGER IF NOT EXISTS mg_dirty_topic_ad AFTER DELETE ON topics BEGIN
                INSERT INTO cloud_dirty(kind, entity_key) VALUES ('notebook', OLD.id);
                INSERT INTO cloud_dirty(kind, entity_key) VALUES ('doc_links', OLD.id);
            END;

            CREATE TRIGGER IF NOT EXISTS mg_dirty_card_ai AFTER INSERT ON cards BEGIN
                INSERT INTO cloud_dirty(kind, entity_key) VALUES ('notebook', NEW.topic_id);
                INSERT INTO cloud_dirty(kind, entity_key) SELECT 'document', NEW.book_md5 WHERE NEW.book_md5 IS NOT NULL AND NEW.book_md5 != '';
            END;
            CREATE TRIGGER IF NOT EXISTS mg_dirty_card_au AFTER UPDATE ON cards BEGIN
                INSERT INTO cloud_dirty(kind, entity_key) VALUES ('notebook', NEW.topic_id);
                INSERT INTO cloud_dirty(kind, entity_key) SELECT 'notebook', OLD.topic_id WHERE OLD.topic_id != NEW.topic_id;
            END;
            CREATE TRIGGER IF NOT EXISTS mg_dirty_card_ad AFTER DELETE ON cards BEGIN
                INSERT INTO cloud_dirty(kind, entity_key) VALUES ('notebook', OLD.topic_id);
            END;

            CREATE TRIGGER IF NOT EXISTS mg_dirty_link_ai AFTER INSERT ON card_links BEGIN
                INSERT INTO cloud_dirty(kind, entity_key) VALUES ('notebook', NEW.topic_id);
            END;
            CREATE TRIGGER IF NOT EXISTS mg_dirty_link_au AFTER UPDATE ON card_links BEGIN
                INSERT INTO cloud_dirty(kind, entity_key) VALUES ('notebook', NEW.topic_id);
            END;
            CREATE TRIGGER IF NOT EXISTS mg_dirty_link_ad AFTER DELETE ON card_links BEGIN
                INSERT INTO cloud_dirty(kind, entity_key) VALUES ('notebook', OLD.topic_id);
            END;

            CREATE TRIGGER IF NOT EXISTS mg_dirty_review_ai AFTER INSERT ON review_items BEGIN
                INSERT INTO cloud_dirty(kind, entity_key) SELECT 'notebook', topic_id FROM cards WHERE id = NEW.card_id;
            END;
            CREATE TRIGGER IF NOT EXISTS mg_dirty_review_au AFTER UPDATE ON review_items BEGIN
                INSERT INTO cloud_dirty(kind, entity_key) SELECT 'notebook', topic_id FROM cards WHERE id = NEW.card_id;
            END;
            CREATE TRIGGER IF NOT EXISTS mg_dirty_review_ad AFTER DELETE ON review_items BEGIN
                INSERT INTO cloud_dirty(kind, entity_key) SELECT 'notebook', topic_id FROM cards WHERE id = OLD.card_id;
            END;

            CREATE TRIGGER IF NOT EXISTS mg_dirty_deck_ai AFTER INSERT ON card_decks BEGIN
                INSERT INTO cloud_dirty(kind, entity_key) VALUES ('deck', NEW.id);
            END;
            CREATE TRIGGER IF NOT EXISTS mg_dirty_deck_au AFTER UPDATE ON card_decks BEGIN
                INSERT INTO cloud_dirty(kind, entity_key) VALUES ('deck', NEW.id);
            END;
            CREATE TRIGGER IF NOT EXISTS mg_dirty_deck_ad AFTER DELETE ON card_decks BEGIN
                INSERT INTO cloud_dirty(kind, entity_key) VALUES ('deck', OLD.id);
            END;

            CREATE TRIGGER IF NOT EXISTS mg_dirty_deck_card_ai AFTER INSERT ON deck_cards BEGIN
                INSERT INTO cloud_dirty(kind, entity_key) VALUES ('deck', NEW.deck_id);
            END;
            CREATE TRIGGER IF NOT EXISTS mg_dirty_deck_card_ad AFTER DELETE ON deck_cards BEGIN
                INSERT INTO cloud_dirty(kind, entity_key) VALUES ('deck', OLD.deck_id);
            END;

            CREATE TRIGGER IF NOT EXISTS mg_dirty_deck_rev_ai AFTER INSERT ON deck_reviews BEGIN
                INSERT INTO cloud_dirty(kind, entity_key) VALUES ('deck', NEW.deck_id);
            END;
            CREATE TRIGGER IF NOT EXISTS mg_dirty_deck_rev_au AFTER UPDATE ON deck_reviews BEGIN
                INSERT INTO cloud_dirty(kind, entity_key) VALUES ('deck', NEW.deck_id);
            END;

            CREATE TRIGGER IF NOT EXISTS mg_dirty_cit_ai AFTER INSERT ON notebook_citations BEGIN
                INSERT INTO cloud_dirty(kind, entity_key) VALUES ('notebook', NEW.topic_id);
            END;
            CREATE TRIGGER IF NOT EXISTS mg_dirty_cit_au AFTER UPDATE ON notebook_citations BEGIN
                INSERT INTO cloud_dirty(kind, entity_key) VALUES ('notebook', NEW.topic_id);
            END;
            CREATE TRIGGER IF NOT EXISTS mg_dirty_cit_ad AFTER DELETE ON notebook_citations BEGIN
                INSERT INTO cloud_dirty(kind, entity_key) VALUES ('notebook', OLD.topic_id);
            END;

            CREATE TRIGGER IF NOT EXISTS mg_dirty_excl_ai AFTER INSERT ON topic_document_exclusions BEGIN
                INSERT INTO cloud_dirty(kind, entity_key) VALUES ('notebook', NEW.topic_id);
                INSERT INTO cloud_dirty(kind, entity_key) VALUES ('document', NEW.book_md5);
            END;
            CREATE TRIGGER IF NOT EXISTS mg_dirty_excl_ad AFTER DELETE ON topic_document_exclusions BEGIN
                INSERT INTO cloud_dirty(kind, entity_key) VALUES ('notebook', OLD.topic_id);
                INSERT INTO cloud_dirty(kind, entity_key) VALUES ('document', OLD.book_md5);
            END;
            """)

            let hasReviewSettings = try withStatement("SELECT 1 FROM sqlite_master WHERE type='table' AND name='review_settings'") { stmt in
                sqlite3_step(stmt) == SQLITE_ROW
            }
            if hasReviewSettings {
                try execute("""
                CREATE TRIGGER IF NOT EXISTS mg_dirty_revset_ai AFTER INSERT ON review_settings BEGIN
                    INSERT INTO cloud_dirty(kind, entity_key) VALUES ('review_settings', NEW.scope);
                END;
                CREATE TRIGGER IF NOT EXISTS mg_dirty_revset_au AFTER UPDATE ON review_settings BEGIN
                    INSERT INTO cloud_dirty(kind, entity_key) VALUES ('review_settings', NEW.scope);
                END;
                CREATE TRIGGER IF NOT EXISTS mg_dirty_revset_ad AFTER DELETE ON review_settings BEGIN
                    INSERT INTO cloud_dirty(kind, entity_key) VALUES ('review_settings', OLD.scope);
                END;
                """)
            }

            let hasZettel = try withStatement("SELECT 1 FROM sqlite_master WHERE type='table' AND name='zettel_notes'") { stmt in
                sqlite3_step(stmt) == SQLITE_ROW
            }
            if hasZettel {
                try execute("""
                CREATE TRIGGER IF NOT EXISTS mg_dirty_znote_ai AFTER INSERT ON zettel_notes BEGIN
                    INSERT INTO cloud_dirty(kind, entity_key) VALUES ('zettel', 'vault');
                END;
                CREATE TRIGGER IF NOT EXISTS mg_dirty_znote_au AFTER UPDATE ON zettel_notes BEGIN
                    INSERT INTO cloud_dirty(kind, entity_key) VALUES ('zettel', 'vault');
                END;
                CREATE TRIGGER IF NOT EXISTS mg_dirty_znote_ad AFTER DELETE ON zettel_notes BEGIN
                    INSERT INTO cloud_dirty(kind, entity_key) VALUES ('zettel', 'vault');
                END;
                CREATE TRIGGER IF NOT EXISTS mg_dirty_zproj_ai AFTER INSERT ON zettel_projects BEGIN
                    INSERT INTO cloud_dirty(kind, entity_key) VALUES ('zettel', 'vault');
                END;
                CREATE TRIGGER IF NOT EXISTS mg_dirty_zproj_au AFTER UPDATE ON zettel_projects BEGIN
                    INSERT INTO cloud_dirty(kind, entity_key) VALUES ('zettel', 'vault');
                END;
                CREATE TRIGGER IF NOT EXISTS mg_dirty_zproj_ad AFTER DELETE ON zettel_projects BEGIN
                    INSERT INTO cloud_dirty(kind, entity_key) VALUES ('zettel', 'vault');
                END;
                CREATE TRIGGER IF NOT EXISTS mg_dirty_zlink_ai AFTER INSERT ON zettel_links BEGIN
                    INSERT INTO cloud_dirty(kind, entity_key) VALUES ('zettel', 'vault');
                END;
                CREATE TRIGGER IF NOT EXISTS mg_dirty_zlink_ad AFTER DELETE ON zettel_links BEGIN
                    INSERT INTO cloud_dirty(kind, entity_key) VALUES ('zettel', 'vault');
                END;
                CREATE TRIGGER IF NOT EXISTS mg_dirty_zrev_ai AFTER INSERT ON zettel_reviews BEGIN
                    INSERT INTO cloud_dirty(kind, entity_key) VALUES ('zettel', 'vault');
                END;
                CREATE TRIGGER IF NOT EXISTS mg_dirty_zrev_au AFTER UPDATE ON zettel_reviews BEGIN
                    INSERT INTO cloud_dirty(kind, entity_key) VALUES ('zettel', 'vault');
                END;
                CREATE TRIGGER IF NOT EXISTS mg_dirty_zrev_ad AFTER DELETE ON zettel_reviews BEGIN
                    INSERT INTO cloud_dirty(kind, entity_key) VALUES ('zettel', 'vault');
                END;
                """)
            }

            let hasRefLinkTable = try withStatement("SELECT 1 FROM sqlite_master WHERE type='table' AND name='reference_study_links'") { stmt in
                sqlite3_step(stmt) == SQLITE_ROW
            }
            if hasRefLinkTable {
                let hadRefLinkTrigger = try withStatement("SELECT 1 FROM sqlite_master WHERE type='trigger' AND name='mg_dirty_reflink_ai'") { stmt in
                    sqlite3_step(stmt) == SQLITE_ROW
                }
                try execute("""
                CREATE TRIGGER IF NOT EXISTS mg_dirty_reflink_ai AFTER INSERT ON reference_study_links BEGIN
                    INSERT INTO cloud_dirty(kind, entity_key) VALUES ('bibliography_link', NEW.bibliography_path);
                END;
                CREATE TRIGGER IF NOT EXISTS mg_dirty_reflink_au AFTER UPDATE ON reference_study_links BEGIN
                    INSERT INTO cloud_dirty(kind, entity_key) VALUES ('bibliography_link', NEW.bibliography_path);
                    INSERT INTO cloud_dirty(kind, entity_key) SELECT 'bibliography_link', OLD.bibliography_path WHERE OLD.bibliography_path != NEW.bibliography_path;
                END;
                CREATE TRIGGER IF NOT EXISTS mg_dirty_reflink_ad AFTER DELETE ON reference_study_links BEGIN
                    INSERT INTO cloud_dirty(kind, entity_key) VALUES ('bibliography_link', OLD.bibliography_path);
                END;
                """)
                if !hadRefLinkTrigger {
                    // One-time backfill on upgrade so links created before this trigger existed
                    // are published on the very next delta sync without scanning on steady state.
                    try execute("""
                    INSERT INTO cloud_dirty(kind, entity_key)
                    SELECT DISTINCT 'bibliography_link', bibliography_path FROM reference_study_links;
                    """)
                }
            }
        }
        }
    }

    func currentDirtySeq() throws -> Int64 {
        try withDatabaseLock {
            let hasTable = try withStatement("SELECT 1 FROM sqlite_master WHERE type='table' AND name='cloud_dirty'") { stmt in
                sqlite3_step(stmt) == SQLITE_ROW
            }
            guard hasTable else { return 0 }
            let rowMax = try withStatement("SELECT COALESCE(MAX(seq), 0) FROM cloud_dirty") { stmt -> Int64 in
                sqlite3_step(stmt) == SQLITE_ROW ? sqlite3_column_int64(stmt, 0) : 0
            }
            let seqMax = try withStatement("SELECT COALESCE(seq, 0) FROM sqlite_sequence WHERE name='cloud_dirty'") { stmt -> Int64 in
                sqlite3_step(stmt) == SQLITE_ROW ? sqlite3_column_int64(stmt, 0) : 0
            }
            return max(rowMax, seqMax)
        }
    }

    func dirtyCloudIDs(since cursor: Int64?) throws -> CloudDirtySnapshot {
        try withDatabaseLock {
            let hasTable = try withStatement("SELECT 1 FROM sqlite_master WHERE type='table' AND name='cloud_dirty'") { stmt in
                sqlite3_step(stmt) == SQLITE_ROW
            }
            guard hasTable else { return CloudDirtySnapshot(fullScan: true, latestSeq: 0) }
            let latest = try currentDirtySeq()
            guard let cursor else {
                return CloudDirtySnapshot(fullScan: true, latestSeq: latest)
            }
            var snapshot = CloudDirtySnapshot(latestSeq: latest)
            guard latest > cursor else { return snapshot }
            var dirtyTopicLinks = Set<UUID>()
            try withStatement("SELECT DISTINCT kind, entity_key FROM cloud_dirty WHERE seq > ?") { stmt in
                sqlite3_bind_int64(stmt, 1, cursor)
                while sqlite3_step(stmt) == SQLITE_ROW {
                    guard let kind = text(stmt, 0), let key = text(stmt, 1) else { continue }
                    switch kind {
                    case "document":
                        if !key.isEmpty {
                            snapshot.ids.insert(CloudID(.document, Document.stableUUID(key)))
                        }
                    case "folder":
                        if let uuid = UUID(uuidString: key) { snapshot.ids.insert(CloudID(.folder, uuid)) }
                    case "notebook":
                        if let uuid = UUID(uuidString: key) { snapshot.ids.insert(CloudID(.notebook, uuid)) }
                    case "doc_links":
                        if let uuid = UUID(uuidString: key) { dirtyTopicLinks.insert(uuid) }
                    case "deck":
                        if let uuid = UUID(uuidString: key) { snapshot.ids.insert(CloudID(.deck, uuid)) }
                    case "zettel":
                        snapshot.ids.insert(.zettelVault)
                    case "bibliography_link":
                        let filename = (key as NSString).lastPathComponent
                        if !filename.isEmpty {
                            snapshot.ids.insert(CloudID.bibliographyFile(filename))
                        }
                    case "review_settings":
                        if key == "library" {
                            snapshot.fullScan = true
                        } else {
                            let parts = key.split(separator: ".", maxSplits: 1)
                            if parts.count == 2,
                               let k = CloudKind(rawValue: String(parts[0])),
                               let uuid = UUID(uuidString: String(parts[1])) {
                                snapshot.ids.insert(CloudID(k, uuid))
                            } else {
                                snapshot.fullScan = true
                            }
                        }
                    default:
                        snapshot.fullScan = true
                    }
                }
            }
            if !dirtyTopicLinks.isEmpty {
                // Topic book_md5_list changes can update a parent document's `includes` list.
                for topicID in dirtyTopicLinks {
                    if let topic = try getTopic(id: topicID) {
                        for md5 in topic.bookMD5List where !md5.isEmpty {
                            snapshot.ids.insert(CloudID(.document, Document.stableUUID(md5)))
                        }
                    } else {
                        snapshot.fullScan = true
                    }
                }
            }
            return snapshot
        }
    }

    func pruneCloudDirty(through seq: Int64) throws {
        guard seq > 0 else { return }
        try Self.$applyingCloudChanges.withValue(true) {
            try withDatabaseLock {
                let hasTable = try withStatement("SELECT 1 FROM sqlite_master WHERE type='table' AND name='cloud_dirty'") { stmt in
                    sqlite3_step(stmt) == SQLITE_ROW
                }
                guard hasTable else { return }
                try withStatement("DELETE FROM cloud_dirty WHERE seq <= ?") { stmt in
                    sqlite3_bind_int64(stmt, 1, seq)
                    try requireDone(stmt)
                }
            }
        }
    }

    func deleteCloudDirty(after lowerExclusive: Int64, through upperInclusive: Int64) throws {
        guard upperInclusive > lowerExclusive else { return }
        try Self.$applyingCloudChanges.withValue(true) {
            try withDatabaseLock {
                let hasTable = try withStatement("SELECT 1 FROM sqlite_master WHERE type='table' AND name='cloud_dirty'") { stmt in
                    sqlite3_step(stmt) == SQLITE_ROW
                }
                guard hasTable else { return }
                try withStatement("DELETE FROM cloud_dirty WHERE seq > ? AND seq <= ?") { stmt in
                    sqlite3_bind_int64(stmt, 1, lowerExclusive)
                    sqlite3_bind_int64(stmt, 2, upperInclusive)
                    try requireDone(stmt)
                }
            }
        }
    }
}
