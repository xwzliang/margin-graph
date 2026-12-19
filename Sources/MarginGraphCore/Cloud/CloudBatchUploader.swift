#if os(macOS)
import Foundation

/// Seed a named space without migrating, writing or importing into the source library.
public struct CloudBatchUploader: Sendable {
    public struct Summary: Encodable, Sendable {
        public internal(set) var uploaded = 0
        public internal(set) var alreadyVerified = 0
        public internal(set) var skippedMissing = 0
        public internal(set) var skippedMissingFiles: [String] = []
        public internal(set) var failed = 0
        public internal(set) var elapsedSeconds: Double = 0
        public internal(set) var error: String?
    }

    private let library: CloudLibrary
    private let binding: CloudBinding
    private let name: String
    private let transport: any CloudDAV

    public init(database: URL, space: String, profile: URL? = nil, keychainService: String? = nil) throws {
        guard profile == nil || keychainService == nil else {
            throw CloudError.invalid("Choose either a profile or a Keychain service.")
        }
        let account: CloudAccount
        if let profile {
            guard let value = try? JSONDecoder().decode(CloudAccount.self, from: Data(contentsOf: profile)) else {
                throw CloudError.invalid("Cannot read the OpenCloud connection profile.")
            }
            account = value
        } else {
            guard let value = try AccountStore.load(service: keychainService ?? "com.broliang.MarginGraph.OpenCloud") else {
                throw CloudError.invalid("No OpenCloud account found in Keychain. Supply a connection profile.")
            }
            account = value
        }
        let dav = try OpenCloud(account, space: .named(space))
        let db = try Self.openSource(database)
        let media = try MediaStorage()
        media.configureFallbacks(workingDatabase: database, documents: try db.allDocuments())
        try self.init(db: db, media: media.directoryURL, account: account, support: .applicationSupportDirectory,
                      space: space, transport: dav, readImage: { media.loadImage(hash: $0) })
    }

    static func openSource(_ url: URL) throws -> Database {
        let path = url.standardizedFileURL.path
        // macOS SQLite may require -shm even after a WAL database was
        // checkpointed and closed. Never bypass a live journal or WAL.
        let file = try FileHandle(forReadingFrom: url)
        defer { try? file.close() }
        let header = try file.read(upToCount: 20)
        let closedWAL = header?.suffix(2) == Data([2, 2]) &&
            !["-wal", "-shm", "-journal"].contains { FileManager.default.fileExists(atPath: path + $0) }
        return try Database(readOnlyPath: path, immutable: closedWAL)
    }

    init(db: Database, media: URL, account: CloudAccount, support: URL, space: String,
         transport: any CloudDAV, readImage: @escaping @Sendable (String) -> Data? = { _ in nil }) throws {
        name = try CloudLibrarySpace.validatedName(space)
        binding = CloudBinding(support: support, account: account, identifier: db.isInMemory ? media.path : db.path)
        library = CloudLibrary(db: db, storage: try binding.storage(for: .named(name)), media: media, readImage: readImage)
        self.transport = transport
    }

    public func upload(bibliography: URL? = nil, batchSize: Int = 10, skipMissingFiles: Bool = false,
                       progress: (@Sendable (CloudSyncProgress) -> Void)? = nil) async throws -> Summary {
        let started = Date()
        guard batchSize > 0 else { throw CloudError.invalid("Batch size must be positive.") }
        var source = library
        let revision = try source.uploadRevision()
        let books = try source.db.allDocuments()
        source.indexedBooks = Dictionary(books.map { (CloudID.book($0), $0) }, uniquingKeysWith: { first, _ in first })
        if let bibliography {
            let entries = try source.entries(at: bibliography)
            var citations: [CloudID: BibTeXEntry] = [:]
            for entry in entries {
                let id = CloudID.citation(entry.key)
                guard citations[id] == nil else { throw CloudError.invalid("Duplicate bibliography citation key.") }
                citations[id] = entry
                source.references[id] = bibliography
            }
            source.indexedCitations = citations
        }
        var catalog = try source.catalog()
        var missing: [CloudID: String] = [:]
        for book in books {
            let file = source.source(book)
            guard FileManager.default.isReadableFile(atPath: file.path), (try? CloudFileStamp(file)) != nil else {
                guard skipMissingFiles else { throw CloudError.invalid("Unreadable document at " + book.filePath) }
                missing[.book(book)] = book.filePath
                catalog.removeValue(forKey: .book(book))
                continue
            }
        }
        try await transport.createSpace(name)
        let engine = try CloudSync(library: source, transport: transport)
        try binding.save(.named(name))
        var summary = try await engine.uploadCatalog(catalog, references: source.references, missing: Set(missing.keys),
                                                     revision: revision, batchSize: batchSize, progress: progress)
        summary.skippedMissingFiles = missing.values.sorted()
        summary.skippedMissing = missing.count
        summary.elapsedSeconds = Date().timeIntervalSince(started)
        return summary
    }
}

extension CloudLibrary {
    func uploadRevision() throws -> String? {
        guard !db.isInMemory else { return nil }
        let source = URL(fileURLWithPath: db.path)
        let wal = URL(fileURLWithPath: db.path + "-wal")
        var stamps = [try CloudFileStamp(source)]
        if FileManager.default.fileExists(atPath: wal.path) { stamps.append(try CloudFileStamp(wal)) }
        return try CloudRecord.encode(stamps).cloudDigest
    }
}
#endif
