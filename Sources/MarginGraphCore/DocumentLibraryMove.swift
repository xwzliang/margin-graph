import Foundation
import SQLite3

public enum DocumentLibraryMove {
    static let directoryName = Database.movedDirectory

    static func isManagedPath(_ path: String) -> Bool {
        Database.isMovedPath(path)
    }

    public enum MoveError: LocalizedError {
        case sameLibrary
        case documentChanged
        case existingDocument(String)
        case existingNote
        case sourceCommitFailed

        public var errorDescription: String? {
            switch self {
            case .sameLibrary: "Choose a different library."
            case .documentChanged: "A selected document was changed or removed. Refresh your selection and try again."
            case .existingDocument(let title): "The destination library already contains “\(title)”."
            case .existingNote: "The destination library already contains one of the selected document’s notes or notebooks."
            case .sourceCommitFailed: "The destination saved the documents, but the source library could not finish removing them. Both libraries may show these documents."
            }
        }
    }

    public struct RetainedPDF: Sendable {
        public let title: String
        public let reason: String
    }

    private struct NotebookMove {
        let original: Topic
        let destination: Topic
        let remaining: Topic?
        let movingCards: [NoteCard]
        let remainingCards: [NoteCard]
        let links: [CardLink]
    }

    #if os(macOS)
    @discardableResult
    public static func move(
        documentIDs: Set<UUID>, from source: Database, to target: Database,
        sourceFolders: [URL] = [], otherLibraryDatabases: [URL] = [], mediaStorage: MediaStorage? = nil
    ) throws -> [RetainedPDF] {
        guard !documentIDs.isEmpty else { return [] }
        let targetURL = URL(fileURLWithPath: target.path).resolvingSymlinksInPath().standardizedFileURL
        guard source !== target, source.isInMemory || target.isInMemory ||
                URL(fileURLWithPath: source.path).resolvingSymlinksInPath().standardizedFileURL != targetURL
        else { throw MoveError.sameLibrary }
        let databaseFolder = URL(fileURLWithPath: source.path).deletingLastPathComponent()
        let roots = source.isInMemory ? sourceFolders : sourceFolders + [databaseFolder]
        return try move(documentIDs: documentIDs, from: source, to: target,
                        into: targetURL.deletingLastPathComponent(), sourceFolders: roots,
                        otherLibraryDatabases: otherLibraryDatabases, mediaStorage: mediaStorage)
    }

    @discardableResult
    static func move(
        documentIDs: Set<UUID>, from source: Database, to target: Database, into directory: URL,
        sourceFolders: [URL] = [], otherLibraryDatabases: [URL] = [], mediaStorage: MediaStorage? = nil
    ) throws -> [RetainedPDF] {
        let originals = try documentIDs.map { id in
            guard let document = try source.getDocument(id: id), !document.filePath.isEmpty else {
                throw MoveError.documentChanged
            }
            return document
        }
        try target.checkDocumentMoveConflicts(originals)

        // Keep staged files out of discovery until the destination catalog commits.
        let staging = directory.resolvingSymlinksInPath().standardizedFileURL
            .appendingPathComponent(directoryName, isDirectory: true)
            .appendingPathComponent(UUID().uuidString, isDirectory: true)
        var destinationSaved = false
        defer {
            if !destinationSaved { try? FileManager.default.removeItem(at: staging) }
        }
        var destinations: [UUID: Document] = [:]
        var retiredPaths: [UUID: [String]] = [:]
        var originalPDFs: [(title: String, file: DocumentMoveSourceFile)] = []
        for var document in originals {
            let sourceURL = URL(fileURLWithPath: document.filePath)
            if sourceURL.pathExtension.caseInsensitiveCompare("pdf") == .orderedSame {
                originalPDFs.append((document.title, DocumentMoveSourceFile(url: sourceURL)))
            }
            let folder = staging.appendingPathComponent(document.id.uuidString, isDirectory: true)
            let copy = try copyDocument(sourceURL, hash: document.md5, into: folder)
            retiredPaths[document.id] = copy.sourcePaths
            document.filePath = copy.url.path
            document.folderId = nil
            destinations[document.id] = document
        }

        try transfer(originals, from: source, to: target, destinationSaved: &destinationSaved) { _, cards in
            if let mediaStorage {
                for hash in Set(cards.compactMap(\.highlightPicHash)) {
                    try mediaStorage.retainImageForLibraryMove(hash: hash)
                }
            }
            return destinations.mapValues(\.filePath)
        } retire: { documents, catalog in
            let otherPaths = Set(catalog.filter { !documentIDs.contains($0.id) }.map {
                URL(fileURLWithPath: $0.filePath).resolvingSymlinksInPath().standardizedFileURL.path
            })
            for document in documents {
                for path in retiredPaths[document.id, default: []] {
                    let canonical = URL(fileURLWithPath: path).resolvingSymlinksInPath().standardizedFileURL.path
                    guard !otherPaths.contains(canonical) else { continue }
                    try source.recordRetiredDocumentPath(path, md5: document.md5)
                    if path != canonical { try source.recordRetiredDocumentPath(canonical, md5: document.md5) }
                }
            }
        }
        return removeOriginalPDFs(originalPDFs, source: source, target: target,
                                  sourceFolders: sourceFolders, otherLibraryDatabases: otherLibraryDatabases)
    }

    private static func removeOriginalPDFs(
        _ files: [(title: String, file: DocumentMoveSourceFile)], source: Database, target: Database,
        sourceFolders: [URL], otherLibraryDatabases: [URL]
    ) -> [RetainedPDF] {
        guard !files.isEmpty else { return [] }
        let roots = sourceFolders.map { $0.resolvingSymlinksInPath().standardizedFileURL }
        let checked = Set([source.path, target.path].map {
            URL(fileURLWithPath: $0).resolvingSymlinksInPath().standardizedFileURL
        })
        let otherDatabases = Set(otherLibraryDatabases.map { $0.resolvingSymlinksInPath().standardizedFileURL })
            .subtracting(checked)
        do {
            var references = try target.pathsReferencedByDocuments()
            for url in otherDatabases {
                try references.formUnion(Database.pathsReferencedByDocuments(at: url))
            }
            return try source.transaction(immediate: true) {
                try references.formUnion(source.pathsReferencedByDocuments())
                let referencedPaths = Set(references.map {
                    URL(fileURLWithPath: $0).resolvingSymlinksInPath().standardizedFileURL.path
                })
                var handled = Set<String>()
                return files.compactMap { item in
                    let path = item.file.url.standardizedFileURL.path
                    guard handled.insert(path).inserted,
                          let reason = item.file.remove(inside: roots, referencedPaths: referencedPaths) else { return nil }
                    return RetainedPDF(title: item.title, reason: reason)
                }
            }
        } catch {
            return files.map { RetainedPDF(title: $0.title, reason: "The app could not verify access to the source or a registered library.") }
        }
    }

    private static func copyDocument(_ source: URL, hash: String, into folder: URL) throws -> (url: URL, sourcePaths: [String]) {
        let fm = FileManager.default
        let copy = folder.appendingPathComponent(source.lastPathComponent)
        try fm.createDirectory(at: folder, withIntermediateDirectories: true)
        try fm.copyItem(at: source.resolvingSymlinksInPath(), to: copy)
        try hash.write(to: copy.appendingPathExtension("md5"), atomically: true, encoding: .utf8)

        let format = source.deletingPathExtension().appendingPathExtension("format")
        let copiedBase = copy.deletingPathExtension()
        if fm.fileExists(atPath: format.path) {
            try fm.copyItem(at: format, to: copiedBase.appendingPathExtension("format"))
        }
        var paths = [source.path]
        if let original = MediaDocumentHelper.resolveSourceURL(for: source), original != source {
            let originalFolder = folder.appendingPathComponent("Source", isDirectory: true)
            try fm.createDirectory(at: originalFolder, withIntermediateDirectories: false)
            let originalCopy = originalFolder.appendingPathComponent(original.lastPathComponent)
            try fm.copyItem(at: original.resolvingSymlinksInPath(), to: originalCopy)
            try originalCopy.path.write(to: copiedBase.appendingPathExtension("source_path"), atomically: true, encoding: .utf8)
            paths.append(original.path)
        }
        return (copy, paths)
    }

    #endif

    // Both catalogs are locked while platform storage resolves and installs assets.
    // The caller may roll back new files only until the destination commits.
    static func transfer(
        _ originals: [Document], from source: Database, to target: Database, destinationSaved: inout Bool,
        prepare: ([Document], [NoteCard]) throws -> [UUID: String],
        retire: ([Document], [Document]) throws -> Void = { _, _ in }
    ) throws {
        let documentIDs = Set(originals.map(\.id))
        do {
            try source.transaction(immediate: true) {
                let catalog = try source.allDocuments()
                let current = catalog.filter { documentIDs.contains($0.id) }
                let byID = Dictionary(uniqueKeysWithValues: current.map { ($0.id, $0) })
                guard originals.allSatisfy({ byID[$0.id]?.filePath == $0.filePath && byID[$0.id]?.md5 == $0.md5 })
                else { throw MoveError.documentChanged }

                let selectedHashes = Set(current.map(\.md5))
                let movedHash = resolveSelection(in: catalog, selected: selectedHashes)

                let notebooks = try notebookMoves(in: source, hashes: selectedHashes, movedHash: movedHash)
                let movingCards = notebooks.flatMap(\.movingCards)
                let movingIDs = Set(movingCards.map(\.id))
                try target.transaction(immediate: true) {
                    try target.checkDocumentMoveConflicts(current)
                    let paths = try prepare(current, movingCards)
                    for var document in current {
                        guard let path = paths[document.id] else { throw MoveError.documentChanged }
                        document.filePath = path
                        document.folderId = nil
                        try target.insertDocument(document, deduplicateByTitle: false)
                        try source.transferMoveRows(
                            "SELECT * FROM document_bookmarks WHERE document_md5 = ?",
                            "INSERT INTO document_bookmarks VALUES (?, ?, ?)", document.md5, to: target
                        )
                    }

                    for notebook in notebooks {
                        if !notebook.destination.bookMD5List.isEmpty {
                            try copyNotebook(notebook, movingIDs: movingIDs, source: source, target: target, movedHash: movedHash)
                        }
                        try removeMovedNotes(notebook, movingIDs: movingIDs, from: source, movedHash: movedHash)
                    }
                    try retire(current, catalog)
                    for document in current {
                        try source.changeMoveRows("DELETE FROM document_bookmarks WHERE document_md5 = ?", document.md5)
                        try source.changeMoveRows("DELETE FROM documents WHERE id = ?", document.id.uuidString)
                    }
                }
                // The target commits first. A failed source commit leaves a complete copy in each library.
                destinationSaved = true
            }
        } catch {
            if destinationSaved { throw MoveError.sourceCommitFailed }
            throw error
        }
    }

    // A legacy short hash must identify exactly one document. An exact match
    // takes precedence over another document sharing the same prefix.
    private static func resolveSelection(in catalog: [Document], selected: Set<String>) -> (String) -> String? {
        let hashes = Set(catalog.map(\.md5))
        return { hash in
            guard !hash.isEmpty else { return nil }
            if hashes.contains(hash) { return selected.contains(hash) ? hash : nil }
            let matches = hashes.filter { Database.bookHashesMatch($0, hash) }
            guard matches.count == 1, let match = matches.first, selected.contains(match) else { return nil }
            return match
        }
    }

    /// The caller owns the transaction that also promotes unselected folder contents.
    /// Unlike a transfer, deleting a book must leave independent notebook cards in place.
    static func deleteShelfBooks(_ books: [Document], from db: Database) throws {
        guard !books.isEmpty else { return }
        let catalog = try db.allDocuments()
        let current = Dictionary(uniqueKeysWithValues: catalog.map { ($0.id, $0) })
        guard books.allSatisfy({ book in
            guard let saved = current[book.id] else { return false }
            return saved.md5 == book.md5 && saved.filePath == book.filePath
                && saved.title == book.title && saved.folderId == book.folderId
        }) else { throw MoveError.documentChanged }

        let hashes = Set(books.map(\.md5)).subtracting([""])
        let resolve = resolveSelection(in: catalog, selected: hashes)
        let notebooks = try notebookMoves(in: db, hashes: hashes, movedHash: resolve, deleting: true)
        let removed = Set(notebooks.flatMap { $0.movingCards.map(\.id) })
        for notebook in notebooks {
            try removeMovedNotes(notebook, movingIDs: removed, from: db, movedHash: resolve)
        }
        let ids = Set(books.map(\.id))
        let retainedPaths = Set(catalog.filter { !ids.contains($0.id) }.map(\.filePath))
        for book in books {
            // Only absolute paths participate in desktop filesystem discovery.
            if book.filePath.hasPrefix("/") && !retainedPaths.contains(book.filePath) {
                try db.recordRetiredDocumentPath(book.filePath, md5: book.md5)
            }
            if !book.md5.isEmpty {
                try db.deleteAllBookmarks(for: book.md5)
                try db.changeMoveRows("DELETE FROM topic_document_exclusions WHERE book_md5 = ?", book.md5)
                try db.changeMoveRows("DELETE FROM reference_study_links WHERE book_md5 = ?", book.md5)
            }
            try db.changeMoveRows("DELETE FROM documents WHERE id = ?", book.id.uuidString)
        }
    }

    private static func notebookMoves(
        in database: Database, hashes: Set<String>, movedHash: (String) -> String?, deleting: Bool = false
    ) throws -> [NotebookMove] {
        var candidates = Set<UUID>()
        for hash in hashes { try candidates.formUnion(database.topicIDsForCardBookMD5(hash)) }
        var result: [NotebookMove] = []
        for topic in try database.allTopics() {
            let attached = topic.bookMD5List.compactMap(movedHash)
            let lastMoved = topic.lastDocumentMD5.flatMap(movedHash)
            guard candidates.contains(topic.id) || !attached.isEmpty || lastMoved != nil else { continue }

            let cards = try database.cardsForTopic(id: topic.id)
            let cardHashes = cards.compactMap(\.bookMD5).filter { !$0.isEmpty }
            let books = topic.bookMD5List.filter { !$0.isEmpty } + cardHashes
            let movedBooks = Set(books.compactMap(movedHash))
            let singleDocument = movedBooks.count == 1 && books.allSatisfy { movedHash($0) != nil }
            let movingCards = cards.filter { card in
                guard let hash = card.bookMD5, !hash.isEmpty else { return !deleting && singleDocument }
                return movedHash(hash) != nil
            }
            let movingIDs = Set(movingCards.map(\.id))
            let remainingCards = cards.filter { !movingIDs.contains($0.id) }
            let moveWhole = (!deleting || !attached.isEmpty) && !movedBooks.isEmpty
                && remainingCards.isEmpty && books.allSatisfy { movedHash($0) != nil }

            var destination = topic
            if !moveWhole { destination.id = UUID() }
            // An attachment alone in a shared notebook has no notes to copy.
            destination.bookMD5List = (moveWhole || !movingCards.isEmpty) ? movedBooks.sorted() : []
            destination.lastDocumentMD5 = lastMoved

            var remaining = topic
            remaining.bookMD5List.removeAll { movedHash($0) != nil }
            if lastMoved != nil { remaining.lastDocumentMD5 = nil }
            result.append(NotebookMove(
                original: topic, destination: destination, remaining: moveWhole ? nil : remaining,
                movingCards: movingCards, remainingCards: remainingCards, links: try database.linksForTopic(id: topic.id)
            ))
        }
        return result
    }

    private static func copyNotebook(
        _ notebook: NotebookMove, movingIDs: Set<UUID>, source: Database, target: Database,
        movedHash: (String) -> String?
    ) throws {
        let topic = notebook.destination
        guard try target.getTopic(id: topic.id) == nil else { throw MoveError.existingNote }
        try target.insertTopic(topic)
        try source.transferMoveRows(
            "SELECT source FROM notebook_citations WHERE topic_id = ?",
            "INSERT INTO notebook_citations(source, topic_id) VALUES (?, ?)",
            notebook.original.id.uuidString, extra: topic.id.uuidString, to: target
        )
        for var card in notebook.movingCards {
            guard try target.getCard(id: card.id) == nil else { throw MoveError.existingNote }
            card.topicId = topic.id
            card.bookMD5 = card.bookMD5.flatMap(movedHash)
            if let parent = card.groupNoteId, !movingIDs.contains(parent) { card.groupNoteId = nil }
            card.mindLinks.removeAll { !movingIDs.contains($0) }
            let tagDecks = card.tags.isEmpty ? [] : try target.reviewDeckChanges(for: card).added
            try target.writeCardSnapshot(card)
            // A deck may span both libraries. Preserve its identity and the
            // membership timestamp, including when another batch rejoins it.
            try source.transferMoveRows(
                "SELECT d.id,d.title,d.created_at,d.updated_at FROM card_decks d JOIN deck_cards c ON c.deck_id=d.id WHERE c.card_id=?",
                "INSERT INTO card_decks(id,title,created_at,updated_at) VALUES (?,?,?,?) ON CONFLICT(id) DO NOTHING",
                card.id.uuidString, to: target
            )
            try source.transferMoveRows(
                "SELECT r.deck_id,r.last_reviewed FROM deck_reviews r JOIN deck_cards c ON c.deck_id=r.deck_id WHERE c.card_id=?",
                """
                INSERT INTO deck_reviews(deck_id,last_reviewed) VALUES (?,?)
                ON CONFLICT(deck_id) DO UPDATE SET last_reviewed=max(last_reviewed,excluded.last_reviewed)
                """,
                card.id.uuidString, to: target
            )
            try source.transferMoveRows(
                "SELECT deck_id,card_id,created_at FROM deck_cards WHERE card_id=?",
                "INSERT INTO deck_cards(deck_id,card_id,created_at) VALUES (?,?,?)",
                card.id.uuidString, to: target
            )
            if let review = try source.reviewItem(cardId: card.id) {
                try target.upsertReviewItem(review)
            }
            // Import the original schedule before initializing any new one.
            for deck in tagDecks { try target.addCardsToDeck(cardIds: [card.id], deckId: deck) }
            try source.transferMoveRows(
                "SELECT fragment_id, owner_id FROM imported_note_aliases WHERE owner_id = ?",
                "INSERT INTO imported_note_aliases(fragment_id, owner_id, topic_id) VALUES (?, ?, ?)",
                card.id.uuidString, extra: topic.id.uuidString, to: target
            )
        }
        for link in notebook.links where movingIDs.contains(link.sourceCardId) && movingIDs.contains(link.targetCardId) {
            try source.transferMoveRows(
                "SELECT id, source_card_id, target_card_id, label, is_bidirectional, stroke FROM card_links WHERE id = ?",
                "INSERT INTO card_links(id, source_card_id, target_card_id, label, is_bidirectional, stroke, topic_id) VALUES (?, ?, ?, ?, ?, ?, ?)",
                link.id.uuidString, extra: topic.id.uuidString, to: target
            )
        }
        try source.transferMoveRows(
            "SELECT ?2 FROM imported_note_merge_state WHERE topic_id = ?1",
            "INSERT INTO imported_note_merge_state(topic_id) VALUES (?)",
            notebook.original.id.uuidString, replacement: topic.id.uuidString, to: target
        )
        for link in try source.referenceStudyLinks(forTopic: notebook.original.id) {
            if let hash = link.bookMD5 {
                guard let moved = movedHash(hash) else { continue }
                try target.insertMovedReference(link, topicID: topic.id, hash: moved)
            } else if notebook.remaining == nil {
                try target.insertMovedReference(link, topicID: topic.id, hash: nil)
            }
        }
    }

    private static func removeMovedNotes(
        _ notebook: NotebookMove, movingIDs: Set<UUID>, from source: Database, movedHash: (String) -> String?
    ) throws {
        guard let remaining = notebook.remaining else {
            try source.deleteTopic(id: notebook.original.id)
            return
        }
        if remaining != notebook.original { try source.updateTopic(remaining) }
        for link in notebook.links where movingIDs.contains(link.sourceCardId) || movingIDs.contains(link.targetCardId) {
            try source.deleteLink(id: link.id)
        }
        for var card in notebook.remainingCards {
            let original = card
            if let parent = card.groupNoteId, movingIDs.contains(parent) { card.groupNoteId = nil }
            card.mindLinks.removeAll { movingIDs.contains($0) }
            if original != card { try source.updateCard(card) }
        }
        for card in notebook.movingCards {
            try source.changeMoveRows("DELETE FROM imported_note_aliases WHERE owner_id = ?", card.id.uuidString)
            try source.changeMoveRows("DELETE FROM review_items WHERE card_id = ?", card.id.uuidString)
            try source.deleteCard(id: card.id)
        }
        if !notebook.destination.bookMD5List.isEmpty {
            for link in try source.referenceStudyLinks(forTopic: remaining.id) where link.bookMD5.flatMap(movedHash) != nil {
                try source.removeReferenceStudyLink(bibliography: URL(fileURLWithPath: link.bibliographyPath), key: link.citationKey)
            }
        }
    }
}

private extension Database {
    func changeMoveRows(_ sql: String, _ value: String) throws {
        try withStatement(sql) { statement in
            bind(value, to: 1, in: statement)
            try requireDone(statement)
        }
    }

    func checkDocumentMoveConflicts(_ documents: [Document]) throws {
        for document in documents {
            if try getDocumentByMD5(md5: document.md5) != nil || getDocument(id: document.id) != nil {
                throw DocumentLibraryMove.MoveError.existingDocument(document.title)
            }
        }
    }

    func transferMoveRows(
        _ select: String, _ insert: String, _ key: String, replacement: String? = nil, extra: String? = nil, to target: Database
    ) throws {
        try withStatement(select) { rows in
            bind(key, to: 1, in: rows)
            if let replacement { bind(replacement, to: 2, in: rows) }
            while true {
                let result = sqlite3_step(rows)
                if result == SQLITE_DONE { break }
                guard result == SQLITE_ROW else { throw DatabaseError.sqlite("Unable to read document move data.") }
                try target.withStatement(insert) { statement in
                    let count = sqlite3_column_count(rows)
                    for column in 0..<count {
                        guard sqlite3_bind_value(statement, column + 1, sqlite3_column_value(rows, column)) == SQLITE_OK else {
                            throw DatabaseError.encoding
                        }
                    }
                    if let extra { target.bind(extra, to: count + 1, in: statement) }
                    try target.requireDone(statement)
                }
            }
        }
    }

    typealias MovedReference = (bibliographyPath: String, citationKey: String, bookMD5: String?, pinned: Int)

    func referenceStudyLinks(forTopic id: UUID) throws -> [MovedReference] {
        try withStatement("SELECT bibliography_path, citation_key, book_md5, pinned FROM reference_study_links WHERE topic_id = ?") { statement in
            bind(id.uuidString, to: 1, in: statement)
            var links: [MovedReference] = []
            while true {
                switch sqlite3_step(statement) {
                case SQLITE_DONE: return links
                case SQLITE_ROW:
                    guard let path = text(statement, 0), let key = text(statement, 1) else { throw DatabaseError.encoding }
                    links.append((path, key, text(statement, 2), Int(sqlite3_column_int(statement, 3))))
                default: throw DatabaseError.sqlite("Unable to read document reference links.")
                }
            }
        }
    }

    func insertMovedReference(_ link: MovedReference, topicID: UUID, hash: String?) throws {
        try withStatement("INSERT INTO reference_study_links(bibliography_path, citation_key, topic_id, book_md5, pinned) VALUES (?, ?, ?, ?, ?)") { statement in
            bind(link.bibliographyPath, to: 1, in: statement)
            bind(link.citationKey, to: 2, in: statement)
            bind(topicID.uuidString, to: 3, in: statement)
            bind(hash, to: 4, in: statement)
            bind(link.pinned, to: 5, in: statement)
            try requireDone(statement)
        }
    }
}
