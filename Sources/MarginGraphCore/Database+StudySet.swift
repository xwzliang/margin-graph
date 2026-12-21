import Foundation
import SQLite3

public extension Database {
    func addDocument(to topicId: UUID, md5: String) throws {
        guard var topic = try getTopic(id: topicId) else { return }
        try clearDocumentExclusion(topicId: topicId, md5: md5)
        guard !topic.bookMD5List.contains(md5) else { return }
        topic.bookMD5List.append(md5)
        topic.updatedAt = Date()
        try updateTopic(topic)
    }

    private func clearDocumentExclusion(topicId: UUID, md5: String) throws {
        try withStatement("DELETE FROM topic_document_exclusions WHERE topic_id = ? AND book_md5 = ?") { stmt in
            bind(topicId.uuidString, to: 1, in: stmt)
            bind(md5, to: 2, in: stmt)
            try requireDone(stmt)
        }
    }

    /// Resolve the destination at confirmation time and write its tab list once.
    /// Explicitly adding a closed book must also reverse its exclusion.
    func addShelfBooks(_ books: [Document], to existing: UUID?, newTitle: String?) throws -> Topic {
        try transaction {
            guard let first = books.first else { throw DatabaseError.open("Choose at least one book.") }
            var topic: Topic
            if let existing {
                guard let current = try getTopic(id: existing) else {
                    throw DatabaseError.open("This notebook was removed.")
                }
                topic = current
            } else {
                let title = newTitle?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
                guard !title.isEmpty else { throw DatabaseError.open("Enter a notebook name.") }
                topic = Topic(title: title)
            }

            var included = Set(topic.bookMD5List)
            for book in books {
                guard try getDocument(id: book.id)?.md5 == book.md5 else {
                    throw DatabaseError.open("A selected book is no longer available.")
                }
                if existing != nil { try clearDocumentExclusion(topicId: topic.id, md5: book.md5) }
                if included.insert(book.md5).inserted { topic.bookMD5List.append(book.md5) }
            }
            topic.lastDocumentMD5 = first.md5
            topic.updatedAt = Date()
            if existing == nil { try insertTopic(topic) } else { try updateTopic(topic) }
            return topic
        }
    }

    func removeDocument(from topicId: UUID, md5: String) throws {
        guard var topic = try getTopic(id: topicId) else { return }
        try withStatement("INSERT OR IGNORE INTO topic_document_exclusions(topic_id, book_md5) VALUES(?, ?)") { stmt in
            bind(topicId.uuidString, to: 1, in: stmt)
            bind(md5, to: 2, in: stmt)
            try requireDone(stmt)
        }
        topic.bookMD5List.removeAll { Self.bookHashesMatch($0, md5) }
        if let last = topic.lastDocumentMD5, Self.bookHashesMatch(last, md5) {
            topic.lastDocumentMD5 = nil
        }
        topic.updatedAt = Date()
        try updateTopic(topic)
    }

    func documentsForTopic(id: UUID) throws -> [Document] {
        guard let topic = try getTopic(id: id) else { return [] }
        return try documentsForTopic(topic, catalog: allDocuments())
    }

    func documentsForTopic(_ topic: Topic, catalog: [Document]) throws -> [Document] {
        try StudyDocumentIndex(catalog).documents(for: topic, database: self, opening: true)
    }

    // Only needed for notebooks without a resolvable tab. Reading complete
    // NoteCards here would decode every note and attachment just to find IDs.
    internal func cardBookHashes(topicID: UUID) throws -> [String] {
        try withStatement("""
            SELECT book_md5 FROM cards WHERE topic_id = ? AND book_md5 != ''
            GROUP BY book_md5 ORDER BY MIN(created_at), book_md5
            """) { stmt in
            bind(topicID.uuidString, to: 1, in: stmt)
            var hashes: [String] = []
            while try nextRow(stmt) {
                if let hash = text(stmt, 0) { hashes.append(hash) }
            }
            return hashes
        }
    }

    static func bookHashesMatch(_ first: String, _ second: String) -> Bool {
        !first.isEmpty && !second.isEmpty && (first.hasPrefix(second) || second.hasPrefix(first))
    }

    func excludedDocumentHashes(topicID: UUID) throws -> [String] {
        try withStatement("SELECT book_md5 FROM topic_document_exclusions WHERE topic_id = ?") { stmt in
            bind(topicID.uuidString, to: 1, in: stmt)
            var hashes: [String] = []
            while try nextRow(stmt) {
                if let hash = text(stmt, 0) { hashes.append(hash) }
            }
            return hashes
        }
    }

    /// An explicit single-book notebook outranks a larger cross-book collection.
    /// Count only this book's cards within each tier and respect closed tabs.
    func preferredTopic(for document: Document, topics: [Topic]) throws -> Topic? {
        guard !document.md5.isEmpty else { return nil }
        // Keep the nonempty predicate aligned with the covering topic/book index.
        let counts: [UUID: Int] = try withStatement("""
            SELECT topic_id, count(*) FROM cards WHERE book_md5 != ''
                AND (instr(book_md5, ?1) = 1 OR instr(?1, book_md5) = 1) GROUP BY topic_id
            """) { stmt in
            bind(document.md5, to: 1, in: stmt)
            var result: [UUID: Int] = [:]
            while true {
                switch sqlite3_step(stmt) {
                case SQLITE_DONE: return result
                case SQLITE_ROW:
                    if let value = text(stmt, 0), let id = UUID(uuidString: value) {
                        result[id] = Int(sqlite3_column_int(stmt, 1))
                    }
                default: throw DatabaseError.sqlite("Could not read notebook membership.")
                }
            }
        }
        let excluded: Set<UUID> = try withStatement("SELECT topic_id FROM topic_document_exclusions WHERE book_md5 != '' AND (instr(book_md5, ?1)=1 OR instr(?1, book_md5)=1)") { stmt in
            bind(document.md5, to: 1, in: stmt)
            var result = Set<UUID>()
            while try nextRow(stmt) {
                if let value = text(stmt, 0), let id = UUID(uuidString: value) { result.insert(id) }
            }
            return result
        }
        let title = document.title.trimmingCharacters(in: .whitespacesAndNewlines)
        let fileName = ((document.filePath as NSString).lastPathComponent as NSString).deletingPathExtension
        // Older imports lost the BACKUP$ marker. Dated snapshots of one notebook
        // share its creation timestamp. A live MarginNote document root is stronger
        // evidence than these copies, even if another book was added to its tabs.
        let singles = topics.filter {
            !excluded.contains($0.id) && $0.bookMD5List.count == 1 &&
                Self.bookHashesMatch($0.bookMD5List[0], document.md5)
        }
        let families = Dictionary(grouping: singles, by: \.createdAt)
        let repeatedSnapshots = !families.isEmpty && families.values.allSatisfy { family in
            family.count > 1 && Set(family.map(\.title)).count == 1
        }
        var best: Topic?
        var score = (0, 0, 0, 0)
        for topic in topics where !excluded.contains(topic.id) {
            let attached = topic.bookMD5List.contains { Self.bookHashesMatch($0, document.md5) }
            let dedicated = attached && topic.bookMD5List.count == 1
            let topicTitle = topic.title.trimmingCharacters(in: .whitespacesAndNewlines)
            let named = !topicTitle.isEmpty && (topicTitle.localizedCaseInsensitiveCompare(title) == .orderedSame
                || topicTitle.localizedCaseInsensitiveCompare(fileName) == .orderedSame)
            var tier = dedicated ? 1 : 0
            if repeatedSnapshots, attached, !dedicated, counts[topic.id] != nil {
                let hasRoot = try withStatement("""
                    SELECT 1 FROM cards WHERE topic_id=? AND book_md5=? AND group_note_id IS NULL
                    AND start_page IS NULL AND mind_x=10000 AND mind_y=10000
                    AND (mind_links!='[]' OR EXISTS (SELECT 1 FROM cards child
                        WHERE child.topic_id=cards.topic_id AND child.group_note_id=cards.id))
                    AND title IN (?, ?) LIMIT 1
                    """) { row in
                    bind(topic.id.uuidString, to: 1, in: row)
                    bind(document.md5, to: 2, in: row)
                    bind(title, to: 3, in: row)
                    bind(fileName, to: 4, in: row)
                    return try nextRow(row)
                }
                if hasRoot { tier = 2 }
            }
            let rank = (tier, counts[topic.id] ?? 0, attached ? 1 : 0, named ? 1 : 0)
            guard rank > (0, 0, 0, 0) else { continue }
            if rank > score || (rank == score && topic.id.uuidString < (best?.id.uuidString ?? "")) {
                score = rank
                best = topic
            }
        }
        return best
    }

    func updateTopicUpdatedAt(id: UUID, date: Date = Date()) throws {
        try withStatement("UPDATE topics SET updated_at = ? WHERE id = ?") { stmt in
            bind(date.timeIntervalSince1970, to: 1, in: stmt)
            bind(id.uuidString, to: 2, in: stmt)
            try requireDone(stmt)
        }
    }
}

/// One metadata snapshot for all visible notebooks. The shelf never tests
/// filesystem paths, which may be on an offline share or in another app.
struct StudyDocumentIndex: Sendable {
    private let books: [Document]
    private let byHash: [String: Document]
    private let names: [[String]]?

    init(_ documents: [Document], prepareNames: Bool = false) {
        books = documents.filter { !$0.filePath.isEmpty }
        byHash = Dictionary(books.map { ($0.md5, $0) }, uniquingKeysWith: { first, _ in first })
        names = prepareNames ? books.map(Self.names) : nil
    }

    private static func names(_ book: Document) -> [String] {
        let filename = (book.filePath as NSString).lastPathComponent as NSString
        return [book.title, filename.deletingPathExtension]
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty }
    }

    private func preferred(_ matches: [Document], opening: Bool) -> Document? {
        #if os(macOS)
        if opening && matches.count > 1,
           let available = matches.first(where: { FileManager.default.fileExists(atPath: $0.filePath) }) {
            return available
        }
        #endif
        return matches.first
    }

    func book(matching hash: String, excluding excluded: [String], opening: Bool = false) -> Document? {
        guard !hash.isEmpty else { return nil }
        func allowed(_ book: Document) -> Bool {
            !excluded.contains { Database.bookHashesMatch($0, book.md5) }
        }
        if let exact = byHash[hash] { return allowed(exact) ? exact : nil }
        return preferred(books.filter { Database.bookHashesMatch(hash, $0.md5) && allowed($0) }, opening: opening)
    }

    func named(_ title: String, excluding excluded: [String], opening: Bool = false) -> Document? {
        let query = title.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !query.isEmpty else { return nil }
        var exact = [Document]()
        var partial = [Document]()
        for (i, book) in books.enumerated() {
            guard !excluded.contains(where: { Database.bookHashesMatch($0, book.md5) }) else { continue }
            let labels = names?[i] ?? Self.names(book)
            if labels.contains(where: { $0.localizedCaseInsensitiveCompare(query) == .orderedSame }) {
                exact.append(book)
            } else if labels.contains(where: {
                $0.localizedCaseInsensitiveContains(query) || query.localizedCaseInsensitiveContains($0)
            }) {
                partial.append(book)
            }
        }
        return preferred(exact.isEmpty ? partial : exact, opening: opening)
    }

    func documents(for topic: Topic, database: Database?, opening: Bool = false) throws -> [Document] {
        guard !books.isEmpty else { return [] }
        let excluded = try database?.excludedDocumentHashes(topicID: topic.id) ?? []
        func matching(_ hashes: [String]) -> [Document] {
            var seen = Set<UUID>()
            return hashes.compactMap { hash in
                guard let match = book(matching: hash, excluding: excluded, opening: opening),
                      seen.insert(match.id).inserted else { return nil }
                return match
            }
        }

        let tabs = matching(topic.bookMD5List)
        if !tabs.isEmpty { return tabs }
        if let database {
            let sources = matching(try database.cardBookHashes(topicID: topic.id))
            if !sources.isEmpty { return sources }
        }

        // Some transferred notebooks only have the last document recorded.
        // It must never open an extra tab alongside an explicit study set.
        if let last = topic.lastDocumentMD5, let book = matching([last]).first { return [book] }

        guard let match = named(topic.title, excluding: excluded, opening: opening) else { return [] }
        return [match]
    }

    func cover(for topic: Topic, database: Database? = nil) throws -> Document? {
        let tabs = try documents(for: topic, database: database)
        return tabs.first { $0.md5 == topic.lastDocumentMD5 } ?? tabs.first
    }
}
