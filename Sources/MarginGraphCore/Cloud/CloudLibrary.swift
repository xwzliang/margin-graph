import Foundation
import SQLite3

// Cache only local file identities. These paths never enter an Automerge record.
// Explicit verification and destructive operations bypass this cache.
struct CloudFileStamp: Codable, Equatable, Sendable {
    let path: String
    let size, inode, modified, modifiedNanos, changed, changedNanos: Int64

    init(_ url: URL) throws {
        path = url.path
        var info = stat()
        guard stat(path, &info) == 0, info.st_mode & S_IFMT == S_IFREG else {
            throw CloudError.invalid("Cannot read file at " + path)
        }
        size = info.st_size
        inode = Int64(bitPattern: info.st_ino)
        modified = Int64(info.st_mtimespec.tv_sec)
        modifiedNanos = Int64(info.st_mtimespec.tv_nsec)
        changed = Int64(info.st_ctimespec.tv_sec)
        changedNanos = Int64(info.st_ctimespec.tv_nsec)
    }
}

struct CloudSnapshot: Equatable, Sendable {
    var record = CloudRecord()
    var files: [String: CloudAssetSource] = [:]
    var stamps: [String: CloudFileStamp] = [:]
    // Keep the raw capture distinct from the projection we merge. A missing
    // local file must trigger a download even on an otherwise clean sync.
    var missingNotebookImages = Set<String>()

    mutating func attach(_ data: Data, suffix: String, name: String) throws {
        let digest = data.cloudDigest
        try record.set(CloudAsset(digest: digest, suffix: suffix), "asset." + name)
        files[digest] = .data(data)
    }

    mutating func attach(_ url: URL, name: String, suffix: String? = nil,
                         cached: [String: CloudFileStamp] = [:],
                         precomputedStamp: CloudFileStamp? = nil) throws {
        let source = CloudAssetSource.file(url)
        let stamp = try precomputedStamp ?? CloudFileStamp(url)
        let digest: String
        if let match = cached.first(where: { $0.value == stamp }) {
            digest = match.key
        } else {
            digest = try source.digest()
            guard try CloudFileStamp(url) == stamp else {
                throw CloudError.changedBecause("file-stamp:\(url.lastPathComponent)")
            }
        }
        try record.set(CloudAsset(digest: digest, suffix: suffix ?? url.pathExtension), "asset." + name)
        files[digest] = source
        stamps[digest] = stamp
    }
}

struct CloudLibrary: Sendable {
    let db: Database
    let storage: URL
    let media: URL
    var references: [CloudID: URL] = [:]
    var readImage: @Sendable (String) -> Data? = { _ in nil }

    // Snapshot indexes are used only during planning. Apply and eviction
    // always recapture from the live library inside the database transaction.
    var indexedFolders: [UUID: DocumentFolder]?
    var indexedBooks: [CloudID: Document]?
    var indexedBookmarks: [String: Set<Int>]?
    var indexedTopics: [UUID: Topic]?
    var indexedCardsByTopic: [UUID: [NoteCard]]?
    var indexedLinksByTopic: [UUID: [CardLink]]?
    var indexedReviewsByCard: [UUID: ReviewItem]?
    var indexedNotebookCitations: [UUID: String]?
    var indexedReviewSettings: [String: ReviewPreference]?
    var indexedDecks: [UUID: CardDeck]?
    var indexedDeckMembers: [UUID: Set<UUID>]?
    var indexedDeckReviews: [UUID: Date]?
    var indexedCitations: [CloudID: BibTeXEntry]?
    var indexedStudyLinks: [String: [StoredReferenceStudyLink]]?
    var indexedMediaFiles: [String: URL]?
    #if os(macOS)
    var indexedSourcePathSidecars: Set<String>?
    #endif
    var precomputedStamps: [String: CloudFileStamp]?

    func indexedForCapture() throws -> Self {
        var copy = self
        let folders = try db.allFolders()
        copy.indexedFolders = Dictionary(folders.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        let books = try db.allDocuments()
        copy.indexedBooks = Dictionary(books.map { (CloudID.book($0), $0) }, uniquingKeysWith: { first, _ in first })

        var bookmarks: [String: Set<Int>] = [:]
        try rows("SELECT document_md5, page_index FROM document_bookmarks") { row in
            if let md5 = db.text(row, 0), let page = db.int(row, 1) {
                bookmarks[md5, default: []].insert(page)
            }
        }
        copy.indexedBookmarks = bookmarks

        let topics = try db.allTopics()
        copy.indexedTopics = Dictionary(topics.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })

        let allCards = try db.cards(sql: "SELECT * FROM cards ORDER BY created_at", values: [])
        copy.indexedCardsByTopic = Dictionary(grouping: allCards, by: \.topicId)

        var linksByTopic: [UUID: [CardLink]] = [:]
        try rows("SELECT id,topic_id,source_card_id,target_card_id,label,is_bidirectional,stroke FROM card_links") { row in
            if let linkId = db.text(row, 0).flatMap(UUID.init(uuidString:)),
               let topic = db.text(row, 1).flatMap(UUID.init(uuidString:)),
               let source = db.text(row, 2).flatMap(UUID.init(uuidString:)),
               let target = db.text(row, 3).flatMap(UUID.init(uuidString:)) {
                linksByTopic[topic, default: []].append(CardLink(
                    id: linkId, topicId: topic, sourceCardId: source, targetCardId: target,
                    label: db.text(row, 4), isBidirectional: (db.int(row, 5) ?? 0) != 0,
                    stroke: db.text(row, 6).flatMap(CardLink.Stroke.init(rawValue:))
                ))
            }
        }
        copy.indexedLinksByTopic = linksByTopic

        var reviewsByCard: [UUID: ReviewItem] = [:]
        try rows("SELECT * FROM review_items") { row in
            if let item = try db.decodeReviewItem(row) { reviewsByCard[item.cardId] = item }
        }
        copy.indexedReviewsByCard = reviewsByCard

        var notebookCitations: [UUID: String] = [:]
        try rows("SELECT topic_id, source FROM notebook_citations") { row in
            if let topic = db.text(row, 0).flatMap(UUID.init(uuidString:)), let source = db.text(row, 1) {
                notebookCitations[topic] = source
            }
        }
        copy.indexedNotebookCitations = notebookCitations

        var reviewSettings: [String: ReviewPreference] = [:]
        if try db.hasReviewSettings() {
            let values: [(String, ReviewPreference)] = try db.zettelRows("SELECT scope,preference FROM review_settings") { row in
                guard let key = db.text(row, 0), let raw = db.text(row, 1) else { throw CloudError.changed }
                return (key, try JSONDecoder().decode(ReviewPreference.self, from: Data(raw.utf8)))
            }
            reviewSettings = Dictionary(values, uniquingKeysWith: { _, latest in latest })
        }
        copy.indexedReviewSettings = reviewSettings

        let decks = try db.allDecks()
        copy.indexedDecks = Dictionary(decks.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        var deckMembers: [UUID: Set<UUID>] = [:]
        if !decks.isEmpty {
            try rows("SELECT deck_id, card_id FROM deck_cards") { row in
                if let deck = db.text(row, 0).flatMap(UUID.init(uuidString:)),
                   let card = db.text(row, 1).flatMap(UUID.init(uuidString:)) {
                    deckMembers[deck, default: []].insert(card)
                }
            }
        }
        copy.indexedDeckMembers = deckMembers
        copy.indexedDeckReviews = try db.allDeckReviews()

        var citations: [CloudID: BibTeXEntry] = [:]
        let citationFiles = Set(references.compactMap { id, file in isBibliographyFile(id, url: file) ? nil : file })
            .union([storage.appendingPathComponent("OpenCloud.bib")])
        for file in citationFiles {
            for entry in (try? entries(at: file)) ?? [] {
                let id = CloudID.citation(entry.key)
                if bibliography(id) == file { citations[id] = entry }
            }
        }
        copy.indexedCitations = citations
        if let allLinks = try? db.referenceStudyLinks() {
            copy.indexedStudyLinks = Dictionary(grouping: allLinks, by: \.bibliographyPath)
        }

        var mediaFiles: [String: URL] = [:]
        if let items = try? FileManager.default.contentsOfDirectory(at: media, includingPropertiesForKeys: nil) {
            for item in items {
                let name = item.lastPathComponent
                mediaFiles[name] = media.appendingPathComponent(name)
            }
        }
        copy.indexedMediaFiles = mediaFiles

        #if os(macOS)
        var sidecars = Set<String>()
        let parentDirs = Set(books.map { URL(fileURLWithPath: $0.filePath).deletingLastPathComponent().standardizedFileURL })
        for dir in parentDirs {
            if let items = try? FileManager.default.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil) {
                for item in items where item.pathExtension == "source_path" {
                    sidecars.insert(item.standardizedFileURL.path)
                }
            }
        }
        copy.indexedSourcePathSidecars = sidecars
        #endif
        return copy
    }

    var root: URL {
        db.isInMemory ? media.deletingLastPathComponent() : URL(fileURLWithPath: db.path).deletingLastPathComponent()
    }

    func source(_ book: Document) -> URL {
        #if os(iOS)
        let library = Library(cloudRoot: root)
        return book.isSourceEPUB ? library.ebookSource(book) : library.source(book)
        #else
        return URL(fileURLWithPath: book.filePath)
        #endif
    }

    func original(_ book: Document) -> URL? {
        #if os(iOS)
        let library = Library(cloudRoot: root)
        if book.isSourceEPUB { return nil }
        return library.hasEBook(book) ? library.ebookSource(book) : nil
        #else
        let file = source(book)
        if let indexedSourcePathSidecars {
            let sidecar = file.deletingPathExtension().appendingPathExtension("source_path").standardizedFileURL.path
            guard indexedSourcePathSidecars.contains(sidecar) else { return nil }
        }
        return MediaDocumentHelper.resolveSourceURL(for: file)
        #endif
    }

    func downloadPaths(_ book: Document) -> [URL] {
        #if os(iOS)
        if book.isSourceEPUB { return [source(book), Library(cloudRoot: root).source(book)] }
        #endif
        return [source(book), original(book)].compactMap { $0 }
    }

    func isBibliographyFile(_ id: CloudID, url: URL? = nil) -> Bool {
        guard id.kind == .bibliography else { return false }
        guard let candidate = url ?? references[id] else { return false }
        return CloudID.bibliographyFile(candidate.lastPathComponent) == id
    }

    func isManagedReference(_ url: URL) -> Bool {
        url.deletingLastPathComponent().standardizedFileURL == storage.standardizedFileURL
    }

    static func makeReferenceBookmark(for url: URL) -> Data? {
        let scoped = url.startAccessingSecurityScopedResource()
        defer { if scoped { url.stopAccessingSecurityScopedResource() } }
        #if os(macOS)
        return try? url.bookmarkData(options: .withSecurityScope, includingResourceValuesForKeys: nil, relativeTo: nil)
        #else
        return try? url.bookmarkData(options: .minimalBookmark, includingResourceValuesForKeys: nil, relativeTo: nil)
        #endif
    }

    static func resolveReferenceBookmark(_ data: Data) -> (url: URL, refreshed: Data?)? {
        var stale = false
        #if os(macOS)
        let options: URL.BookmarkResolutionOptions = [.withSecurityScope, .withoutUI]
        #else
        let options: URL.BookmarkResolutionOptions = [.withoutUI]
        #endif
        guard let url = try? URL(resolvingBookmarkData: data, options: options, relativeTo: nil,
                                 bookmarkDataIsStale: &stale) else {
            return nil
        }
        let refreshed = stale ? makeReferenceBookmark(for: url) : nil
        return (url, refreshed)
    }

    func accessibleBibliographyFile(_ id: CloudID, url: URL? = nil) -> URL? {
        guard id.kind == .bibliography, let candidate = url ?? references[id],
              CloudID.bibliographyFile(candidate.lastPathComponent) == id else { return nil }
        let scoped = candidate.startAccessingSecurityScopedResource()
        let exists = FileManager.default.fileExists(atPath: candidate.path)
        if scoped { candidate.stopAccessingSecurityScopedResource() }
        if exists { return candidate }
        let fallback = storage.appendingPathComponent(candidate.lastPathComponent)
        if fallback.standardizedFileURL != candidate.standardizedFileURL,
           FileManager.default.fileExists(atPath: fallback.path) {
            return fallback
        }
        return nil
    }

    func resolvedBibliographyTarget(_ id: CloudID, filename: String) -> URL {
        let safeName = (filename as NSString).lastPathComponent
        let fallback = storage.appendingPathComponent(safeName)
        guard let candidate = references[id] else { return fallback }
        if candidate.standardizedFileURL == fallback.standardizedFileURL { return fallback }
        let scoped = candidate.startAccessingSecurityScopedResource()
        let accessible = FileManager.default.fileExists(atPath: candidate.path)
            || FileManager.default.isWritableFile(atPath: candidate.deletingLastPathComponent().path)
        if scoped { candidate.stopAccessingSecurityScopedResource() }
        return accessible ? candidate : fallback
    }

    func bibliography(_ id: CloudID) -> URL {
        references[id] ?? storage.appendingPathComponent("OpenCloud.bib")
    }

    func entries(at url: URL) throws -> [BibTeXEntry] {
        let scoped = url.startAccessingSecurityScopedResource()
        defer { if scoped { url.stopAccessingSecurityScopedResource() } }
        if url == storage.appendingPathComponent("OpenCloud.bib"), !FileManager.default.fileExists(atPath: url.path) {
            return []
        }
        return try BibTeXLibrary.load(url).entries
    }

    // Never return a partial set of relationships on an interrupted read.
    private func rows(_ sql: String, topic: UUID? = nil, visit: (OpaquePointer) throws -> Void) throws {
        try db.withStatement(sql) { row in
            if let topic { db.bind(topic.uuidString, to: 1, in: row) }
            while true {
                switch sqlite3_step(row) {
                case SQLITE_ROW: try visit(row)
                case SQLITE_DONE: return
                default: throw DatabaseError.sqlite(String(cString: sqlite3_errmsg(sqlite3_db_handle(row))))
                }
            }
        }
    }

    func notebooksReferencedByNotes() throws -> Set<CloudID> {
        var result = Set<CloudID>()
        try rows("""
            SELECT DISTINCT topic_id FROM cards WHERE id IN (
                SELECT source_card_id FROM zettel_notes WHERE source_card_id IS NOT NULL
                UNION SELECT target_id FROM zettel_links WHERE target_kind='card'
            )
            """) { row in
            if let topic = db.text(row, 0).flatMap(UUID.init(uuidString:)) {
                result.insert(CloudID(.notebook, topic))
            }
        }
        return result
    }

    func catalog(includeEmptyVault: Bool = false) throws -> [CloudID: CloudEntry] {
        var result: [CloudID: CloudEntry] = [:]
        let hasVault = try db.withStatement("""
            SELECT EXISTS(SELECT 1 FROM zettel_notes) OR EXISTS(SELECT 1 FROM zettel_projects)
            """) { row in
            guard sqlite3_step(row) == SQLITE_ROW else { throw DatabaseError.encoding }
            return sqlite3_column_int(row, 0) != 0
        }
        if hasVault || includeEmptyVault { result[.zettelVault] = .zettelVault }
        let books = try db.allDocuments()
        let topics = try db.allTopics()
        let folders = try db.allFolders()
        var hashes = [UUID: Set<String>]()
        var exclusions = [UUID: [String]]()
        try rows("SELECT DISTINCT topic_id, book_md5 FROM cards WHERE book_md5 != ''") { row in
            if let topic = db.text(row, 0).flatMap(UUID.init(uuidString:)), let hash = db.text(row, 1) {
                hashes[topic, default: []].insert(hash)
            }
        }
        try rows("SELECT topic_id, book_md5 FROM topic_document_exclusions") { row in
            if let topic = db.text(row, 0).flatMap(UUID.init(uuidString:)), let hash = db.text(row, 1) {
                exclusions[topic, default: []].append(hash)
            }
        }
        var contents = [UUID: [CloudID]]()
        for folder in folders {
            if let parent = folder.parentId { contents[parent, default: []].append(CloudID(.folder, folder.id)) }
        }
        for book in books {
            if let folder = book.folderId { contents[folder, default: []].append(.book(book)) }
        }
        for folder in folders {
            let id = CloudID(.folder, folder.id)
            result[id] = CloudEntry(id: id, title: folder.name, includes: contents[folder.id, default: []].sorted())
        }
        let index = StudyDocumentIndex(books)
        var related: [CloudID: Set<CloudID>] = [:]
        for topic in topics {
            let id = CloudID(.notebook, topic.id)
            result[id] = CloudEntry(id: id, title: topic.isBackup ? topic.displayTitle : topic.title,
                                    marginNoteBackupID: topic.isBackup ? topic.marginNoteBackupID : nil)
            let excluded = exclusions[topic.id] ?? []
            var sources = Set(topic.bookMD5List).union(hashes[topic.id] ?? [])
            if sources.isEmpty, let last = topic.lastDocumentMD5 { sources.insert(last) }
            for hash in sources {
                if let book = index.book(matching: hash, excluding: excluded) {
                    related[.book(book), default: []].insert(id)
                }
            }
        }
        for book in books {
            let id = CloudID.book(book)
            result[id] = CloudEntry(id: id, title: book.title, includes: related[id, default: []].sorted())
        }
        let decks = try db.allDecks()
        var members = [UUID: [CloudID]]()
        if !decks.isEmpty {
            try rows("""
                SELECT DISTINCT deck_id, topic_id FROM deck_cards JOIN cards ON cards.id=deck_cards.card_id
                """) { row in
                if let deck = db.text(row, 0).flatMap(UUID.init(uuidString:)),
                   let topic = db.text(row, 1).flatMap(UUID.init(uuidString:)) {
                    members[deck, default: []].append(CloudID(.notebook, topic))
                }
            }
        }
        for deck in decks {
            let id = CloudID(.deck, deck.id)
            result[id] = CloudEntry(id: id, title: deck.title, includes: members[deck.id, default: []].sorted())
        }
        for (id, file) in references where isBibliographyFile(id, url: file) {
            guard let accessible = accessibleBibliographyFile(id, url: file) else { continue }
            result[id] = CloudEntry(id: id, title: accessible.lastPathComponent)
        }
        let citationFiles = Set(references.compactMap { id, file in isBibliographyFile(id, url: file) ? nil : file })
            .union([storage.appendingPathComponent("OpenCloud.bib")])
        for file in citationFiles {
            // A disconnected external bibliography must not prevent stopping its subscription.
            guard let rows = try? entries(at: file) else { continue }
            for entry in rows {
                let id = CloudID.citation(entry.key)
                if bibliography(id) == file {
                    result[id] = CloudEntry(id: id, title: entry.key + " · " + entry.title)
                }
            }
        }
        return result
    }

    func capture(_ id: CloudID, catalog: [CloudID: CloudEntry], inTransaction: Bool = false,
                 cached: [String: CloudFileStamp] = [:]) throws -> CloudSnapshot? {
        guard let entry = catalog[id] else { return nil }
        var snapshot = CloudSnapshot()
        if [.notebook, .deck, .zettel].contains(id.kind) {
            let settings: (library: ReviewPreference?, group: ReviewPreference?)
            if let indexedReviewSettings {
                settings = (indexedReviewSettings["library"], indexedReviewSettings[id.id])
            } else {
                settings = try db.reviewPreferences(for: id)
            }
            if let value = settings.library { try snapshot.record.set(value, "scheduler.library") }
            if let value = settings.group { try snapshot.record.set(value, "scheduler.group") }
        }
        for child in entry.includes { try snapshot.record.set(child, "include." + child.id) }
        switch id.kind {
        case .folder:
            guard let folder = try indexedFolders?[id.uuid] ?? db.allFolders().first(where: { $0.id == id.uuid }) else { throw CloudError.changed }
            try snapshot.record.row(folder, "folder." + folder.id.uuidString)
        case .document:
            guard var book = try indexedBooks?[id] ?? db.allDocuments().first(where: { CloudID.book($0) == id }) else { throw CloudError.changed }
            let file = source(book)
            var suffix: String?
            #if os(iOS)
            // Preserve the wire format even before the first open repairs a legacy download.
            if Library.isDisguisedEPUB(book, at: file) { suffix = "epub" }
            #endif
            try snapshot.attach(file, name: "book", suffix: suffix, cached: cached, precomputedStamp: precomputedStamps?[file.path])
            if suffix == nil, let other = original(book), other != file {
                try snapshot.attach(other, name: "original", cached: cached, precomputedStamp: precomputedStamps?[other.path])
            }
            book.id = id.uuid
            book.filePath = ""
            try snapshot.record.row(book, "book." + id.uuid.uuidString)
            let pages = try indexedBookmarks?[book.md5] ?? (indexedBookmarks != nil ? [] : db.getBookmarks(for: book.md5))
            for page in pages { try snapshot.record.set(page, "page.\(page)") }
        case .notebook:
            guard var topic = try indexedTopics?[id.uuid] ?? db.getTopic(id: id.uuid) else { throw CloudError.changed }
            for (i, hash) in topic.bookMD5List.enumerated() {
                try snapshot.record.set(OrderedHash(order: i, hash: hash), "bookHash." + Data(hash.utf8).cloudDigest)
            }
            topic.bookMD5List = []
            try snapshot.record.row(topic, "topic." + id.uuid.uuidString)
            let topicCards = try indexedCardsByTopic != nil ? (indexedCardsByTopic?[id.uuid] ?? []) : db.cardsForTopic(id: id.uuid)
            let topicLinks = try indexedLinksByTopic != nil ? (indexedLinksByTopic?[id.uuid] ?? []) : db.linksForTopic(id: id.uuid)
            let reviews: [UUID: ReviewItem]
            if let indexedReviewsByCard {
                reviews = indexedReviewsByCard
            } else {
                var loaded = [UUID: ReviewItem]()
                try rows("""
                    SELECT r.*
                    FROM cards c JOIN review_items r ON r.card_id=c.id WHERE c.topic_id=?
                    """, topic: id.uuid) { row in
                    if let item = try db.decodeReviewItem(row) { loaded[item.cardId] = item }
                }
                reviews = loaded
            }
            for var card in topicCards {
                let key = card.id.uuidString
                for tag in card.tags { try snapshot.record.set(tag, "tag-\(key)." + Data(tag.utf8).cloudDigest) }
                for link in card.mindLinks { try snapshot.record.set(link, "edge-\(key)." + link.uuidString) }
                card.tags = []
                card.mindLinks = []
                try snapshot.record.row(card, "card." + key)
                if let review = reviews[card.id] { try snapshot.record.set(review, "review." + key) }
            }
            for link in topicLinks { try snapshot.record.set(link, "link." + link.id.uuidString) }
            for hash in Set(topicCards.compactMap(\.highlightPicHash)) where !hash.isEmpty {
                try Self.checkName(hash)
                let possible = [hash] + ["png","jpg","jpeg","heic","gif","webp"].map { hash + "." + $0 }
                let onDisk: URL?
                if let indexedMediaFiles {
                    onDisk = possible.compactMap { indexedMediaFiles[$0] }.first
                } else {
                    onDisk = possible.map { media.appendingPathComponent($0) }.first { FileManager.default.fileExists(atPath: $0.path) }
                }
                if let onDisk {
                    try snapshot.attach(onDisk, name: "image-" + hash, suffix: "", cached: cached, precomputedStamp: precomputedStamps?[onDisk.path])
                } else if let data = readImage(hash) {
                    try snapshot.attach(data, suffix: "", name: "image-" + hash)
                } else {
                    snapshot.missingNotebookImages.insert(hash)
                }
            }
            if let indexedNotebookCitations {
                if let source = indexedNotebookCitations[id.uuid] { try snapshot.record.set(source, "citation") }
            } else {
                try db.withStatement("SELECT source FROM notebook_citations WHERE topic_id=?") { s in
                    db.bind(id.uuid.uuidString, to: 1, in: s)
                    if sqlite3_step(s) == SQLITE_ROW, let source = db.text(s, 0) { try snapshot.record.set(source, "citation") }
                }
            }
        case .deck:
            guard let deck = try indexedDecks?[id.uuid] ?? db.getDeck(id: id.uuid) else { throw CloudError.changed }
            try snapshot.record.row(deck, "deck." + id.uuid.uuidString)
            let members = try indexedDeckMembers != nil ? (indexedDeckMembers?[id.uuid] ?? []) : db.reviewDeckMembers(id.uuid)
            for card in members { try snapshot.record.set(card, "member." + card.uuidString) }
            let deckReviews = try indexedDeckReviews ?? db.allDeckReviews()
            if let date = deckReviews[id.uuid] { try snapshot.record.set(date, "lastReview") }
        case .zettel:
            guard id == .zettelVault else { throw CloudError.changed }
            func rows(_ reader: Database) throws -> ([ZettelProject], [ZettelNote], [ReviewItem]) {
                try (reader.zettelProjects(), reader.allZettelNotes(), reader.zettelReviews())
            }
            // During apply, use the writer so recapture sees uncommitted changes.
            let (projects, notes, reviews) = try inTransaction ? rows(db) : db.withReadSnapshot(rows)
            for project in projects {
                try snapshot.record.row(project, "zettelProject." + project.id.uuidString)
            }
            for note in notes {
                try snapshot.record.row(note, "zettelNote." + note.id.uuidString)
            }
            for review in reviews {
                try snapshot.record.set(review, "zettelReview." + review.cardId.uuidString)
            }
            for name in Self.zettelImages(notes) {
                let url = media.appendingPathComponent(name)
                if FileManager.default.fileExists(atPath: url.path) {
                    let info = try url.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey])
                    guard info.isRegularFile == true, info.isSymbolicLink != true else {
                        throw CloudError.invalid("Invalid note image.")
                    }
                    try snapshot.attach(url, name: "image-" + name, cached: cached)
                } else if let bytes = readImage(name) {
                    try snapshot.attach(bytes, suffix: url.pathExtension, name: "image-" + name)
                }
            }
        case .bibliography:
            if isBibliographyFile(id) {
                guard let url = accessibleBibliographyFile(id) else { return nil }
                let scoped = url.startAccessingSecurityScopedResource()
                defer { if scoped { url.stopAccessingSecurityScopedResource() } }
                try snapshot.record.set("file", "mode")
                try snapshot.record.set(url.lastPathComponent, "filename")
                try snapshot.attach(url, name: "bibfile", cached: cached)
                let links = try indexedStudyLinks.map { $0[url.standardizedFileURL.path] ?? [] }
                    ?? db.referenceStudyLinks(bibliography: url)
                for link in links {
                    try snapshot.record.set(
                        StudyLink(citationKey: link.citationKey, topicID: link.topicID,
                                  bookMD5: link.bookMD5, pinned: link.pinned),
                        Self.studyLinkKey(link.citationKey)
                    )
                }
                return snapshot
            }
            guard let row = try indexedCitations?[id] ?? entries(at: bibliography(id)).first(where: { CloudID.citation($0.key) == id }) else {
                throw CloudError.changed
            }
            try snapshot.record.set(row.key, "key")
            try snapshot.record.set(row.type, "type")
            for field in try BibTeXEntryDraft(row).fields where field.name.lowercased() != "file" {
                try snapshot.record.set(field.value, "bib." + field.name.lowercased())
            }
        }
        return snapshot
    }

    // Imported Org and Markdown images can occur in either the detail or excerpt.
    static func zettelImages(_ notes: [ZettelNote]) -> Set<String> {
        var names = Set<String>()
        for note in notes {
            for text in [note.body, note.excerpt] {
                for match in text.matches(of: /(?:\[\[(?:file:)?|\]\()media\/([^\]\/\\\n\r)]+)[\]\)]/) {
                    let name = String(match.1)
                    if (try? checkName(name)) != nil { names.insert(name) }
                }
            }
        }
        return names
    }

    struct OrderedHash: Codable { let order: Int; let hash: String }
    struct StudyLink: Codable, Equatable, Sendable {
        let citationKey: String
        let topicID: UUID
        let bookMD5: String?
        let pinned: Bool
    }

    static func studyLinkKey(_ citationKey: String) -> String {
        "refLink." + Data(citationKey.utf8).cloudDigest
    }

    static func checkName(_ name: String) throws {
        guard !name.isEmpty, name != ".", name != "..", !name.contains("/"), !name.contains("\0"),
              !name.contains("\\") else { throw CloudError.invalid("Invalid cloud file name.") }
    }
}
