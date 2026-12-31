import Foundation
import SQLite3

public struct ReferenceStudyLink: Hashable, Sendable {
    public var topicID: UUID
    public var bookMD5: String?

    public init(topicID: UUID, bookMD5: String? = nil) {
        self.topicID = topicID
        self.bookMD5 = bookMD5
    }
}

public struct ReferenceStudyCitation: Hashable, Sendable {
    public let bibliography: URL
    public let key: String

    public init(bibliography: URL, key: String) {
        self.bibliography = bibliography
        self.key = key
    }
}

public struct StoredReferenceStudyLink: Hashable, Sendable {
    public var bibliographyPath: String
    public var citationKey: String
    public var topicID: UUID
    public var bookMD5: String?
    public var pinned: Bool

    public init(bibliographyPath: String, citationKey: String, topicID: UUID, bookMD5: String? = nil, pinned: Bool = true) {
        self.bibliographyPath = bibliographyPath
        self.citationKey = citationKey
        self.topicID = topicID
        self.bookMD5 = bookMD5
        self.pinned = pinned
    }
}

public extension Database {
    func allTopicIDs() throws -> Set<UUID> {
        try withStatement("SELECT id FROM topics") { statement in
            var ids = Set<UUID>()
            while true {
                switch sqlite3_step(statement) {
                case SQLITE_ROW:
                    if let raw = text(statement, 0), let id = UUID(uuidString: raw) { ids.insert(id) }
                case SQLITE_DONE: return ids
                default: throw DatabaseError.sqlite("Could not read topic IDs.")
                }
            }
        }
    }

    func referenceStudyLinks(bibliography: URL? = nil) throws -> [StoredReferenceStudyLink] {
        let sql = bibliography == nil
            ? "SELECT bibliography_path, citation_key, topic_id, book_md5, pinned FROM reference_study_links ORDER BY bibliography_path, citation_key"
            : "SELECT bibliography_path, citation_key, topic_id, book_md5, pinned FROM reference_study_links WHERE bibliography_path = ? ORDER BY citation_key"
        return try withStatement(sql) { statement in
            if let bibliography {
                bind(bibliography.standardizedFileURL.path, to: 1, in: statement)
            }
            var links: [StoredReferenceStudyLink] = []
            while true {
                switch sqlite3_step(statement) {
                case SQLITE_ROW:
                    guard let path = text(statement, 0),
                          let key = text(statement, 1),
                          let rawTopic = text(statement, 2),
                          let topicID = UUID(uuidString: rawTopic) else { continue }
                    links.append(StoredReferenceStudyLink(
                        bibliographyPath: path,
                        citationKey: key,
                        topicID: topicID,
                        bookMD5: text(statement, 3),
                        pinned: sqlite3_column_int(statement, 4) != 0
                    ))
                case SQLITE_DONE: return links
                default: throw DatabaseError.sqlite("Could not read reference links.")
                }
            }
        }
    }

    func referenceStudyLink(bibliography: URL, key: String) throws -> ReferenceStudyLink? {
        try storedStudyLink(bibliography: bibliography, key: key)?.link
    }

    private func storedStudyLink(bibliography: URL, key: String) throws -> (link: ReferenceStudyLink, pinned: Bool)? {
        try withStatement("""
            SELECT topic_id, book_md5, pinned FROM reference_study_links
            WHERE bibliography_path = ? AND citation_key = ?
            """) { statement in
            bind(bibliography.standardizedFileURL.path, to: 1, in: statement)
            bind(key, to: 2, in: statement)
            let result = sqlite3_step(statement)
            if result == SQLITE_DONE { return nil }
            guard result == SQLITE_ROW else { throw DatabaseError.sqlite("Could not read reference link.") }
            guard let raw = text(statement, 0), let topicID = UUID(uuidString: raw) else { return nil }
            return (ReferenceStudyLink(topicID: topicID, bookMD5: text(statement, 1)), sqlite3_column_int(statement, 2) != 0)
        }
    }

    func referenceStudyCitations(bookMD5: String, topicID: UUID?, includesNotebookLink: Bool) throws -> [ReferenceStudyCitation] {
        guard !bookMD5.isEmpty else { return [] }
        return try withStatement("""
            SELECT bibliography_path, citation_key FROM reference_study_links
            WHERE (book_md5 <> '' AND (instr(book_md5, ?1) = 1 OR instr(?1, book_md5) = 1))
               OR (?3 AND topic_id = ?2 AND book_md5 IS NULL)
            ORDER BY CASE WHEN book_md5 IS NULL THEN 2 WHEN topic_id = ?2 THEN 0 ELSE 1 END,
                     bibliography_path, citation_key
            """) { statement in
            bind(bookMD5, to: 1, in: statement)
            bind(topicID?.uuidString, to: 2, in: statement)
            bind(includesNotebookLink ? 1 : 0, to: 3, in: statement)
            var citations: [ReferenceStudyCitation] = []
            while true {
                switch sqlite3_step(statement) {
                case SQLITE_ROW:
                    guard let path = text(statement, 0), let key = text(statement, 1) else { continue }
                    citations.append(ReferenceStudyCitation(bibliography: URL(fileURLWithPath: path), key: key))
                case SQLITE_DONE: return citations
                default: throw DatabaseError.sqlite("Could not read document reference links.")
                }
            }
        }
    }

    func saveReferenceStudyLink(_ link: ReferenceStudyLink, bibliography: URL, key: String, pinned: Bool = true) throws {
        try withStatement("""
            INSERT INTO reference_study_links (bibliography_path, citation_key, topic_id, book_md5, pinned)
            VALUES (?, ?, ?, ?, ?)
            ON CONFLICT(bibliography_path, citation_key) DO UPDATE
            SET topic_id = excluded.topic_id, book_md5 = excluded.book_md5, pinned = excluded.pinned
            """) { statement in
            bind(bibliography.standardizedFileURL.path, to: 1, in: statement)
            bind(key, to: 2, in: statement)
            bind(link.topicID.uuidString, to: 3, in: statement)
            if let md5 = link.bookMD5 { bind(md5, to: 4, in: statement) }
            else { sqlite3_bind_null(statement, 4) }
            bind(pinned ? 1 : 0, to: 5, in: statement)
            try requireDone(statement)
        }
    }

    func removeReferenceStudyLink(bibliography: URL, key: String) throws {
        try withStatement("""
            DELETE FROM reference_study_links WHERE bibliography_path = ? AND citation_key = ?
            """) { statement in
            bind(bibliography.standardizedFileURL.path, to: 1, in: statement)
            bind(key, to: 2, in: statement)
            try requireDone(statement)
        }
    }

    /// Re-keys study links whose old bibliography file path no longer exists on disk
    /// (for example after an iOS container UUID shift) to the canonical resolved URL,
    /// without touching links belonging to other existing files that share the same name.
    func reconcileReferenceStudyLinkPaths(for canonicalURL: URL) throws {
        let canonicalPath = canonicalURL.standardizedFileURL.path
        let targetName = canonicalURL.lastPathComponent.lowercased()
        guard !targetName.isEmpty else { return }
        let fm = FileManager.default
        let stale = try referenceStudyLinks().filter { link in
            guard link.bibliographyPath != canonicalPath else { return false }
            guard (link.bibliographyPath as NSString).lastPathComponent.lowercased() == targetName else { return false }
            return !fm.fileExists(atPath: link.bibliographyPath)
        }
        guard !stale.isEmpty else { return }
        for link in stale {
            try withStatement("""
                INSERT OR IGNORE INTO reference_study_links (bibliography_path, citation_key, topic_id, book_md5, pinned)
                VALUES (?, ?, ?, ?, ?)
                """) { statement in
                bind(canonicalPath, to: 1, in: statement)
                bind(link.citationKey, to: 2, in: statement)
                bind(link.topicID.uuidString, to: 3, in: statement)
                if let md5 = link.bookMD5 { bind(md5, to: 4, in: statement) }
                else { sqlite3_bind_null(statement, 4) }
                bind(link.pinned ? 1 : 0, to: 5, in: statement)
                try requireDone(statement)
            }
            try withStatement("""
                DELETE FROM reference_study_links WHERE bibliography_path = ? AND citation_key = ?
                """) { statement in
                bind(link.bibliographyPath, to: 1, in: statement)
                bind(link.citationKey, to: 2, in: statement)
                try requireDone(statement)
            }
        }
    }
}

public enum ReferenceStudyMatcher {
    /// Ebib accepts multiple attachments, relative paths, and filenames under its files directory.
    /// Zotero-style values may also include a description and a trailing MIME type.
    public static func pdfAttachments(for entry: BibTeXEntry, bibliography: URL) -> [URL] {
        guard let raw = entry.fields["file"], !raw.isEmpty else { return [] }
        let base = bibliography.deletingLastPathComponent()
        return raw.split(separator: ";").flatMap { value -> [URL] in
            var path = value.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !path.isEmpty else { return [] }
            if path.contains(":"),
               let zotero = path.range(of: #"(?i)\.pdf(?=:(?:application/pdf|pdf)$)"#, options: .regularExpression) {
                path = String(path[..<zotero.upperBound])
                if !path.hasPrefix("/"), let delimiter = path.range(of: ":/") {
                    path = String(path[delimiter.upperBound...])
                    path = "/" + path
                }
            }
            if path.lowercased().hasPrefix("file://"), let url = URL(string: path), url.isFileURL {
                return url.pathExtension.lowercased() == "pdf" ? [url.standardizedFileURL] : []
            }
            if path.contains("\\") {
                path = path.replacingOccurrences(of: #"\\([{}])"#, with: "$1", options: .regularExpression)
            }
            path = (path as NSString).expandingTildeInPath
            guard (path as NSString).pathExtension.lowercased() == "pdf" else { return [] }
            if (path as NSString).isAbsolutePath { return [URL(fileURLWithPath: path).standardizedFileURL] }
            return [base, base.appendingPathComponent("files", isDirectory: true)]
                .map { $0.appendingPathComponent(path).standardizedFileURL }
        }
    }

    public static func document(for entry: BibTeXEntry, attachments: [URL], in documents: [Document],
                                isReadable: (String) -> Bool = { FileManager.default.isReadableFile(atPath: $0) }) -> Document? {
        document(for: entry, attachments: attachments, in: documents, readableDocument: { isReadable($0.filePath) })
    }

    fileprivate static func document(for entry: BibTeXEntry, attachments: [URL], in documents: [Document],
                                     readableDocument: (Document) -> Bool) -> Document? {
        let candidates = documents.filter {
            !$0.filePath.isEmpty && ($0.documentType == "pdf" ||
                                    URL(fileURLWithPath: $0.filePath, isDirectory: false).pathExtension.lowercased() == "pdf")
        }
        // Attachment evidence outranks titles. Avoid tokenizing the entire
        // shelf, or probing unrelated network paths, for a known filename.
        if !attachments.isEmpty {
            let names = Set(attachments.map { $0.lastPathComponent.lowercased() })
            let named = candidates.filter { names.contains(($0.filePath as NSString).lastPathComponent.lowercased()) }
            let exact = named.filter {
                attachments.contains(URL(fileURLWithPath: $0.filePath, isDirectory: false).standardizedFileURL)
            }.filter(readableDocument)
            if !exact.isEmpty { return exact.count == 1 ? exact[0] : nil }
            let moved = named.filter(readableDocument)
            if !moved.isEmpty { return moved.count == 1 ? moved[0] : nil }
        }
        let referenceWords = normalizedWords(entry.title)
        let ranked = candidates.map { document -> (Document, Int) in
            let url = URL(fileURLWithPath: document.filePath, isDirectory: false)
            let titleScore = titleRank(referenceWords, matches: document.title)
            let filenameScore = titleRank(referenceWords, matches: url.deletingPathExtension().lastPathComponent)
            return (document, max(titleScore, filenameScore))
        }
        // Check only candidates with positive evidence. A shelf can hold many files on a network share.
        for rank in [2, 1] {
            let matches = ranked.filter { $0.1 == rank && readableDocument($0.0) }.map(\.0)
            if !matches.isEmpty { return matches.count == 1 ? matches.first : nil }
        }
        return nil
    }

    public static func topic(for entry: BibTeXEntry, in topics: [Topic]) -> Topic? {
        let referenceWords = normalizedWords(entry.title)
        let ranked = topics.filter { !$0.isBackup }.map { ($0, titleRank(referenceWords, matches: $0.title)) }
        for rank in [2, 1] {
            let matches = ranked.filter { $0.1 == rank }
            if !matches.isEmpty { return matches.count == 1 ? matches.first?.0 : nil }
        }
        return nil
    }

    private static func titleRank(_ referenceWords: [String], matches libraryTitle: String) -> Int {
        guard !referenceWords.isEmpty else { return 0 }
        let libraryWords = normalizedWords(libraryTitle)
        if referenceWords == libraryWords { return 2 }
        // MarginNote/imported filenames often append publisher and author information after “ -- ”.
        let filenameTitle = libraryTitle.components(separatedBy: " -- ")[0]
        let sourceWords = normalizedWords(filenameTitle)
        if referenceWords == sourceWords { return 2 }
        let shorter = min(referenceWords.count, sourceWords.count)
        // Allow substantial, unambiguous-looking prefixes, but not generic titles such as "Introduction".
        if shorter >= 6 && referenceWords.prefix(shorter) == sourceWords.prefix(shorter) { return 1 }
        return 0
    }

    private static func normalizedWords(_ title: String) -> [String] {
        BibTeXEntry.visibleText(title)
            .replacingOccurrences(of: "’", with: "'")
            .replacingOccurrences(of: "'", with: "")
            .folding(options: [.caseInsensitive, .diacriticInsensitive], locale: Locale(identifier: "en_US_POSIX"))
            .components(separatedBy: CharacterSet.alphanumerics.inverted)
            .filter { !$0.isEmpty }
    }
}

public struct ReferenceStudyTarget: Sendable {
    public var topic: Topic?
    public var document: Document?
    public var attachment: URL?
    public var isSaved = false
    public var isPinned = false

    public var bookOnly: Bool {
        !isPinned && document != nil && (topic?.bookMD5List.count ?? 0) > 1
    }

    public init(topic: Topic? = nil, document: Document? = nil, attachment: URL? = nil, isSaved: Bool = false) {
        self.topic = topic
        self.document = document
        self.attachment = attachment
        self.isSaved = isSaved
    }

    public var title: String? {
        if bookOnly { return document?.title }
        return topic?.title ?? document?.title ?? attachment?.deletingPathExtension().lastPathComponent
    }

    public enum Action: Equatable, Sendable {
        case openDocument, addPDF(URL), openMap

        var label: String {
            switch self {
            case .openDocument: "Open PDF & Mind Map"
            case .addPDF: "Add PDF & Open Study"
            case .openMap: "Open Mind Map"
            }
        }
    }

    public var primaryAction: Action? {
        if document != nil { return .openDocument }
        if let attachment { return .addPDF(attachment) }
        if topic != nil { return .openMap }
        return nil
    }
}

public enum ReferenceStudyError: LocalizedError {
    case cannotOpenPDF
    case cannotOpenNotebook

    public var errorDescription: String? {
        switch self {
        case .cannotOpenPDF: "MarginGraph couldn’t open this PDF. Choose its current location and try again."
        case .cannotOpenNotebook: "This study notebook is no longer available in the current library."
        }
    }
}

public extension Database {
    /// Reconfirming the same notebook must preserve its explicitly opened PDF.
    func chooseStudyNotebook(_ topicID: UUID?, bibliography: URL, key: String) throws {
        guard let topicID else {
            try removeReferenceStudyLink(bibliography: bibliography, key: key)
            return
        }
        guard try getTopic(id: topicID) != nil else { throw ReferenceStudyError.cannotOpenNotebook }
        let previous = try referenceStudyLink(bibliography: bibliography, key: key)
        let hash = previous?.topicID == topicID ? previous?.bookMD5 : nil
        try saveReferenceStudyLink(.init(topicID: topicID, bookMD5: hash), bibliography: bibliography, key: key)
    }

    // A bibliography path may identify a library document without granting access
    // to that path. Each platform supplies its own local and external access rules.
    func resolveStudyTarget(for entry: BibTeXEntry, bibliography: URL, topics: [Topic], documents: [Document],
                            readablePDF: (Document) -> Bool, canOpenAttachment: (URL) -> Bool) throws -> ReferenceStudyTarget {
        let stored = try storedStudyLink(bibliography: bibliography, key: entry.key)
        let attachments = ReferenceStudyMatcher.pdfAttachments(for: entry, bibliography: bibliography)
        let attachment = attachments.first(where: canOpenAttachment)
        if let saved = stored?.link, let topic = topics.first(where: { $0.id == saved.topicID }),
           !topic.isBackup || stored?.pinned == true || saved.bookMD5 == nil {
            // Before v31, opening an inferred match saved it just like a manual choice.
            // Only reconsider groups when the citation independently identifies the saved PDF.
            if stored?.pinned == false, topic.bookMD5List.count > 1, let hash = saved.bookMD5,
               let book = documents.first(where: { $0.md5 == hash }),
               ReferenceStudyMatcher.document(for: entry, attachments: attachments, in: [book],
                                              readableDocument: readablePDF) != nil,
               let single = try preferredTopic(for: book, topics: topics),
               single.bookMD5List.count == 1, Self.bookHashesMatch(single.bookMD5List[0], hash) {
                return ReferenceStudyTarget(topic: single, document: book, attachment: attachment)
            }
            let notebookDocuments = try StudyDocumentIndex(documents).documents(for: topic, database: self, opening: true).filter(readablePDF)
            let preferred = saved.bookMD5.flatMap { hash in
                notebookDocuments.first { Database.bookHashesMatch(hash, $0.md5) }
            }
            let matched = preferred ?? ReferenceStudyMatcher.document(for: entry, attachments: attachments,
                                                                    in: notebookDocuments, readableDocument: readablePDF)
            let defaultPDF = saved.bookMD5 == nil
                ? topic.lastDocumentMD5.flatMap { hash in
                    notebookDocuments.first { Database.bookHashesMatch(hash, $0.md5) }
                } ?? notebookDocuments.first
                : nil
            var target = ReferenceStudyTarget(topic: topic, document: matched ?? defaultPDF,
                                              attachment: attachment, isSaved: true)
            target.isPinned = stored?.pinned == true || saved.bookMD5 == nil
            return target
        }

        let document = ReferenceStudyMatcher.document(for: entry, attachments: attachments,
                                                      in: documents, readableDocument: readablePDF)
        if let document {
            let topic = try preferredTopic(for: document, topics: topics)
            return ReferenceStudyTarget(topic: topic, document: document, attachment: attachment)
        }
        if let topic = ReferenceStudyMatcher.topic(for: entry, in: topics) {
            let notebookDocuments = try StudyDocumentIndex(documents).documents(for: topic, database: self, opening: true).filter(readablePDF)
            if notebookDocuments.count <= 1 {
                return ReferenceStudyTarget(topic: topic, document: notebookDocuments.first, attachment: attachment)
            }
            // A title match alone cannot choose a PDF within a multi-document notebook.
        }
        return ReferenceStudyTarget(attachment: attachment)
    }
}
