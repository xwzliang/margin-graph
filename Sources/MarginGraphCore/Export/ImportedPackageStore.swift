import Foundation
import CryptoKit
import SQLite3

extension Database {
    // Export uses exact document identities. Reader lookups also accept
    // prefix matches, which can include unrelated notebooks in a package.
    func exportTopicIDs(for hash: String) throws -> Set<UUID> {
        try withStatement("SELECT DISTINCT topic_id FROM cards WHERE book_md5 = ?") { statement in
            bind(hash, to: 1, in: statement)
            var ids = Set<UUID>()
            var status = sqlite3_step(statement)
            while status == SQLITE_ROW {
                if let id = text(statement, 0).flatMap(UUID.init(uuidString:)) { ids.insert(id) }
                status = sqlite3_step(statement)
            }
            guard status == SQLITE_DONE else { throw DatabaseError.sqlite("Cannot list document notebooks") }
            return ids
        }
    }
}

/// Retains native fields that are not represented by MarginGraph's editing model.
/// The original ZIP is returned only while the imported notebook is unchanged.
enum ImportedPackageStore {
    private struct Snapshot: Codable {
        var documentMD5: String
        var documentTitle: String
        var documentType: String
        var fileHash: String
        var topics: [Topic]
        var cards: [NoteCard]
        var links: [CardLink]
        var mergesResolved: Bool?
        var richCommentsCaptured: Bool?
        var noteTagsCaptured: Bool?
        var tagCommentsCaptured: Bool?
    }

    private enum TagRecovery {
        case assignmentsAndComments, comments, complete

        init(assignments: Bool, comments: Bool) {
            self = !assignments ? .assignmentsAndComments : (comments ? .complete : .comments)
        }
    }

    static func fileHash(_ url: URL) throws -> String {
        try fileDigest(url).description
    }

    static func fileDigest(_ url: URL) throws -> SHA256.Digest {
        let file = try FileHandle(forReadingFrom: url)
        defer { try? file.close() }
        var hash = SHA256()
        while let chunk = try file.read(upToCount: 256 * 1024), !chunk.isEmpty {
            try Task.checkCancellation()
            hash.update(data: chunk)
        }
        return hash.finalize()
    }

    static func snapshot(document: Document, topicIDs: [UUID], database: Database, fileHash: String) throws -> Data {
        try snapshot(document: document, topicIDs: topicIDs, database: database,
                     fileHash: fileHash, tagRecovery: .complete)
    }

    private static func snapshot(document: Document, topicIDs: [UUID], database: Database,
                                 fileHash: String, originalComments: [UUID: [RichNoteComment]] = [:],
                                 originalTags: [UUID: MarginNoteTags.Assignment] = [:],
                                 tagRecovery: TagRecovery) throws -> Data {
        // A card can point at a document even when the notebook's book
        // list has not been updated. Include that notebook in edit checks.
        let linked = Set(topicIDs).union(try database.exportTopicIDs(for: document.md5))
        let topics = try database.allTopics().filter {
            linked.contains($0.id) || $0.bookMD5List.contains(document.md5)
        }.sorted { $0.id.uuidString < $1.id.uuidString }
        var cards = try topics.flatMap { try database.cardsForTopic(id: $0.id) }
            .sorted { $0.id.uuidString < $1.id.uuidString }
        var links = try topics.flatMap { try database.linksForTopic(id: $0.id) }
            .sorted { $0.id.uuidString < $1.id.uuidString }
        for index in cards.indices {
            install(originalComments, originalTags, recovery: tagRecovery, in: &cards[index])
        }
        let groups = try database.legacyMergedNoteGroups(in: cards)
        _ = MarginNoteMergedNotes.combine(cards: &cards, links: &links, groups: groups)
        MarginNoteHierarchy.restore(cards: &cards, links: &links)
        let state = Snapshot(documentMD5: document.md5, documentTitle: document.title,
                             documentType: document.documentType,
                             fileHash: fileHash,
                             topics: topics.map {
            var topic = $0
            topic.bookMD5List.sort()
            topic.updatedAt = topic.createdAt
            topic.mindPanX = nil
            topic.mindPanY = nil
            topic.mindZoomScale = nil
            topic.lastDocumentMD5 = nil
            return topic
        }, cards: cards.map {
            var card = $0
            card.updatedAt = card.createdAt
            return card
        }, links: links, mergesResolved: true, richCommentsCaptured: true, noteTagsCaptured: true,
           tagCommentsCaptured: true)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        return try encoder.encode(state)
    }

    private static func canonicalSnapshot(_ snapshot: Snapshot, originalComments: [UUID: [RichNoteComment]],
                                          originalTags: [UUID: MarginNoteTags.Assignment]) throws -> Data {
        var state = snapshot
        for index in state.topics.indices { state.topics[index].bookMD5List.sort() }
        let tagRecovery = TagRecovery(assignments: state.noteTagsCaptured == true, comments: state.tagCommentsCaptured == true)
        let comments = state.richCommentsCaptured == true ? [:] : originalComments
        for index in state.cards.indices {
            install(comments, originalTags, recovery: tagRecovery, in: &state.cards[index])
        }
        state.richCommentsCaptured = true
        state.noteTagsCaptured = true
        state.tagCommentsCaptured = true
        if state.mergesResolved != true {
            let groups = MarginNoteMergedNotes.legacyGroups(in: state.cards)
            _ = MarginNoteMergedNotes.combine(cards: &state.cards, links: &state.links, groups: groups)
            state.mergesResolved = true
        }
        MarginNoteHierarchy.restore(cards: &state.cards, links: &state.links)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        return try encoder.encode(state)
    }

    #if os(macOS)
    private static func sourceHash(_ document: Document) throws -> String {
        let url = URL(fileURLWithPath: document.filePath)
        return try fileHash(MediaDocumentHelper.resolveSourceURL(for: url) ?? url)
    }

    static func retain(url: URL, result: MarginNoteImportResult, database: Database) throws {
        guard url.pathExtension.lowercased() == "marginpkg" else { return }
        let topicIDs = result.topics.map(\.id)
        // A merge into another topic or a topic containing additional cards is
        // not an unchanged round trip of the original package.
        let storedCards = try topicIDs.flatMap { try database.cardsForTopic(id: $0) }
        guard Set(storedCards.map(\.id)) == Set(result.cards.map(\.id)) else { return }
        let archive = try Data(contentsOf: url)
        let ids = try JSONEncoder().encode(topicIDs)
        let idsText = String(decoding: ids, as: UTF8.self)
        let transient = unsafeBitCast(-1, to: sqlite3_destructor_type.self)
        for importedDocument in result.documents {
            guard let document = try database.getDocumentByMD5(md5: importedDocument.md5) else { continue }
            guard try database.exportTopicIDs(for: document.md5).isSubset(of: topicIDs),
                  try !database.allTopics().contains(where: { $0.bookMD5List.contains(document.md5) && !topicIDs.contains($0.id) })
            else { continue }
            let state = try snapshot(document: document, topicIDs: topicIDs, database: database, fileHash: sourceHash(document))
            try database.withStatement("INSERT OR REPLACE INTO imported_packages(document_md5, topic_ids, snapshot, archive) VALUES (?, ?, ?, ?)") { stmt in
                database.bind(document.md5, to: 1, in: stmt)
                database.bind(idsText, to: 2, in: stmt)
                _ = state.withUnsafeBytes { sqlite3_bind_blob(stmt, 3, $0.baseAddress, Int32(state.count), transient) }
                _ = archive.withUnsafeBytes { sqlite3_bind_blob(stmt, 4, $0.baseAddress, Int32(archive.count), transient) }
                guard sqlite3_step(stmt) == SQLITE_DONE else { throw DatabaseError.sqlite("Cannot retain native package") }
            }
            try markMetadataRecovered(md5: document.md5, database: database)
        }
    }

    #endif

    // The caller owns the transaction. Markers cover an entire document, so all
    // matching notebooks must be updated before any marker can be committed.
    static func recoverNoteMetadata(database: Database, topicID: UUID? = nil) throws {
        struct Pending {
            let row: Int64
            let hash: String
            let topics: Set<UUID>
            let rich: Bool
            let tags: TagRecovery
        }
        let pending = try database.withStatement("""
            SELECT p.rowid, p.document_md5, p.topic_ids, c.document_md5 IS NULL,
                   t.document_md5 IS NOT NULL, tc.document_md5 IS NOT NULL,
                   EXISTS (SELECT 1 FROM cards WHERE topic_id = ? AND book_md5 = p.document_md5)
            FROM imported_packages p
            LEFT JOIN imported_comment_recovery c ON c.document_md5 = p.document_md5
            LEFT JOIN imported_tag_assignment_recovery t ON t.document_md5 = p.document_md5
            LEFT JOIN imported_tag_comment_recovery tc ON tc.document_md5 = p.document_md5
            WHERE c.document_md5 IS NULL OR t.document_md5 IS NULL OR tc.document_md5 IS NULL
            """) { statement in
            database.bind(topicID?.uuidString, to: 1, in: statement)
            var result: [Pending] = []
            var status = sqlite3_step(statement)
            while status == SQLITE_ROW {
                defer { status = sqlite3_step(statement) }
                guard let hash = database.text(statement, 1) else { continue }
                let ids = Data((database.text(statement, 2) ?? "").utf8)
                let topics = (try? JSONDecoder().decode(Set<UUID>.self, from: ids)) ?? []
                if let topicID, !topics.contains(topicID), sqlite3_column_int(statement, 6) == 0 { continue }
                result.append(Pending(row: sqlite3_column_int64(statement, 0), hash: hash, topics: topics,
                    rich: sqlite3_column_int(statement, 3) != 0,
                    tags: TagRecovery(assignments: sqlite3_column_int(statement, 4) != 0,
                                      comments: sqlite3_column_int(statement, 5) != 0)))
            }
            guard status == SQLITE_DONE else { throw DatabaseError.sqlite("Cannot read pending note recovery") }
            return result
        }
        for item in pending {
            try Task.checkCancellation()
            // Unreadable archives stay pending. Never prevent opening the existing notes.
            let metadata: MarginNoteImporter.ArchivedNoteMetadata
            do {
                metadata = try MarginNoteImporter.archivedNoteMetadata {
                    try database.copyRetainedArchive(row: item.row, to: $0)
                }
            } catch {
                try Task.checkCancellation()
                continue
            }
            let ids = Set(metadata.richComments.keys).union(metadata.tags.keys)
            for id in ids {
                guard let card = try database.getCard(id: id),
                      card.bookMD5 == item.hash || (card.bookMD5 == nil && item.topics.contains(card.topicId)) else { continue }
                var updated = card
                install(item.rich ? metadata.richComments : [:], metadata.tags, recovery: item.tags, in: &updated)
                if updated != card { try database.updateCard(updated) }
            }
            try markMetadataRecovered(md5: item.hash, database: database)
        }
    }

    private static func install(_ comments: [UUID: [RichNoteComment]], _ tags: [UUID: MarginNoteTags.Assignment],
                                recovery: TagRecovery, in card: inout NoteCard) {
        if card.richComments == nil, let blocks = comments[card.id] {
            card.richComments = RichNoteComment.matching(blocks, in: card.notesText)
        }
        guard recovery != .complete, let imported = tags[card.id] else { return }
        let needsAssignments = recovery == .assignmentsAndComments
        if needsAssignments {
            card.tags = MarginNoteTags.adding(imported.tags, to: card.tags)
        }
        card.notesText = imported.appendingComments(
            to: card.notesText, activeTags: card.tags, moveArchivedEntries: needsAssignments
        )
    }

    private static func markMetadataRecovered(md5: String, database: Database) throws {
        for table in ["imported_comment_recovery", "imported_tag_assignment_recovery", "imported_tag_comment_recovery"] {
            try database.withStatement("INSERT OR IGNORE INTO \(table) VALUES (?)") { statement in
                database.bind(md5, to: 1, in: statement)
                try database.requireDone(statement)
            }
        }
    }

    private static func remainingTagRecovery(md5: String, database: Database) throws -> TagRecovery {
        try database.withStatement("""
            SELECT EXISTS (SELECT 1 FROM imported_tag_assignment_recovery WHERE document_md5 = ?1),
                   EXISTS (SELECT 1 FROM imported_tag_comment_recovery WHERE document_md5 = ?1)
            """) { statement in
            database.bind(md5, to: 1, in: statement)
            guard sqlite3_step(statement) == SQLITE_ROW else { throw DatabaseError.sqlite("Cannot read tag recovery state") }
            return TagRecovery(assignments: sqlite3_column_int(statement, 0) != 0,
                               comments: sqlite3_column_int(statement, 1) != 0)
        }
    }

    // Callers on mobile can stream the matching row straight to Files.
    // Compare the snapshot first, without materializing a potentially huge ZIP.
    static func matchingArchive(document: Document, database: Database,
                                sourceHash: (Document) throws -> String) throws -> (row: Int64, fileHash: String)? {
        let stored: (String, Data, Int64)? = try database.withStatement("SELECT topic_ids, snapshot, rowid FROM imported_packages WHERE document_md5 = ?") { stmt in
            database.bind(document.md5, to: 1, in: stmt)
            guard sqlite3_step(stmt) == SQLITE_ROW,
                  let ids = sqlite3_column_text(stmt, 0),
                  let state = sqlite3_column_blob(stmt, 1) else { return nil }
            return (String(cString: ids),
                    Data(bytes: state, count: Int(sqlite3_column_bytes(stmt, 1))),
                    sqlite3_column_int64(stmt, 2))
        }
        guard let (ids, state, row) = stored else { return nil }
        let topicIDs = try JSONDecoder().decode([UUID].self, from: Data(ids.utf8))
        let baseline = try JSONDecoder().decode(Snapshot.self, from: state)
        let metadata = baseline.richCommentsCaptured == true && baseline.tagCommentsCaptured == true
            ? MarginNoteImporter.ArchivedNoteMetadata()
            : ((try? MarginNoteImporter.archivedNoteMetadata { try database.copyRetainedArchive(row: row, to: $0) })
               ?? MarginNoteImporter.ArchivedNoteMetadata())
        let originalComments = baseline.richCommentsCaptured == true ? [:] : metadata.richComments
        let tagRecovery: TagRecovery = metadata.tags.isEmpty ? .complete : try remainingTagRecovery(md5: document.md5, database: database)
        guard let storedDocument = try database.getDocumentByMD5(md5: document.md5),
              let current = try? snapshot(document: storedDocument, topicIDs: topicIDs, database: database,
                                          fileHash: sourceHash(storedDocument),
                                          originalComments: originalComments, originalTags: metadata.tags, tagRecovery: tagRecovery),
              current == (try canonicalSnapshot(baseline, originalComments: originalComments,
                                                originalTags: metadata.tags)) else { return nil }
        return (row, baseline.fileHash)
    }

    #if os(macOS)
    static func originalArchive(document: Document, database: Database) throws -> Data? {
        try database.withStatement("SELECT archive FROM imported_packages WHERE rowid = ? AND document_md5 = ?") { stmt in
            guard let match = try matchingArchive(document: document, database: database, sourceHash: sourceHash)
            else { return nil }
            sqlite3_bind_int64(stmt, 1, match.row)
            database.bind(document.md5, to: 2, in: stmt)
            guard sqlite3_step(stmt) == SQLITE_ROW, let archive = sqlite3_column_blob(stmt, 0) else { return nil }
            return Data(bytes: archive, count: Int(sqlite3_column_bytes(stmt, 0)))
        }
    }
    #endif
}
