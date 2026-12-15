import CryptoKit
import Foundation
import SQLite3
import ZIPFoundation

extension MediaStorage {
  func loadImage(hash: String) -> Data? {
    guard let url = library.imageURL(hash) else { return nil }
    guard let bytes = try? Data(contentsOf: url) else { return nil }
    return Self.extractImageData(from: bytes) ?? bytes
  }
}

extension MarginPackageExporter {
  static func zipDirectory(_ directory: URL, to url: URL) throws {
    let archive = try Archive(url: url, accessMode: .create)
    func add(_ folder: URL, prefix: String) throws {
      for file in try FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: [.isDirectoryKey]) {
        try Task.checkCancellation()
        let path = prefix + file.lastPathComponent
        if try file.resourceValues(forKeys: [.isDirectoryKey]).isDirectory == true {
          try add(file, prefix: path + "/")
        } else {
          try archive.addEntry(with: path, fileURL: file, compressionMethod: .deflate)
        }
      }
    }
    try add(directory, prefix: "")
  }
}

enum PackageSelection {
  case document(UUID), folder(UUID), notebook(UUID)
}

// A native import already owns an untouched file in Original. Keep just
// enough information to prove that it still represents the selected book.
struct NativePackageOrigin {
  private let book: Document
  private let sourceHash: String
  private let archiveHash: String

  init(book: Document, source: URL, original: URL) throws {
    self.book = book
    sourceHash = try ImportedPackageStore.fileHash(source)
    archiveHash = try ImportedPackageStore.fileHash(original)
  }

  private struct Record: Codable {
    let path: [String]
    let archiveHash: String
    let topicIDs: [UUID]
    let snapshotHash: String
  }

  func record(_ result: MarginNoteImportResult, original: URL, db: Database) throws {
    let ids = result.topics.map(\.id)
    guard let current = try db.getDocumentByMD5(md5: book.md5),
          current.title == book.title, current.documentType == book.documentType,
          try Self.scopeMatches(book.md5, topics: ids, db: db),
          Set(try ids.flatMap { try db.cardsForTopic(id: $0) }.map(\.id)) == Set(result.cards.map(\.id))
    else { return }
    let data = try ImportedPackageStore.snapshot(document: current, topicIDs: ids, database: db, fileHash: sourceHash)
    let record = Record(path: Array(original.pathComponents.suffix(2)), archiveHash: archiveHash,
                        topicIDs: ids, snapshotHash: SHA256.hash(data: data).description)
    let encoded = String(decoding: try JSONEncoder().encode(record), as: UTF8.self)
    try db.execute("""
      CREATE TABLE IF NOT EXISTS mobile_package_exports(
        document_id TEXT PRIMARY KEY REFERENCES documents(id) ON DELETE CASCADE, receipt TEXT NOT NULL
      )
      """)
    try db.withStatement("INSERT OR REPLACE INTO mobile_package_exports VALUES (?,?)") { statement in
      db.bind(current.id.uuidString, to: 1, in: statement)
      db.bind(encoded, to: 2, in: statement)
      try db.requireDone(statement)
    }
  }

  // A user can attach a new notebook or anchor a card without updating
  // the topic's book list. Either must invalidate the original export.
  private static func scopeMatches(_ hash: String, topics: [UUID], db: Database) throws -> Bool {
    let linked = try db.allTopics().filter { $0.bookMD5List.contains(hash) }.map(\.id)
    let inferred = try db.exportTopicIDs(for: hash)
    return Set(linked).union(inferred).isSubset(of: Set(topics))
  }

  private static func record(for book: Document, db: Database) throws -> Record? {
    let hasRecords = try db.withStatement("SELECT 1 FROM sqlite_master WHERE type='table' AND name='mobile_package_exports'") {
      sqlite3_step($0) == SQLITE_ROW
    }
    guard hasRecords else { return nil }
    return try db.withStatement("SELECT receipt FROM mobile_package_exports WHERE document_id=?") { statement in
      db.bind(book.id.uuidString, to: 1, in: statement)
      guard sqlite3_step(statement) == SQLITE_ROW, let text = db.text(statement, 0) else { return nil }
      return try JSONDecoder().decode(Record.self, from: Data(text.utf8))
    }
  }

  static func copyUnchanged(_ book: Document, library: Library, db: Database, to output: URL) throws -> Bool {
    if let record = try record(for: book, db: db) {
      // Resolve through the local directory, never through a path supplied by a snapshot.
      let base = library.root.resolvingSymlinksInPath().appending(path: "Original")
      guard let original = library.originalPackages.first(where: { Array($0.pathComponents.suffix(2)) == record.path }),
            original.resolvingSymlinksInPath().path.hasPrefix(base.path + "/") else { return false }
      let current = try ImportedPackageStore.snapshot(document: book, topicIDs: record.topicIDs, database: db,
        fileHash: ImportedPackageStore.fileHash(library.nativeSource(book)))
      guard SHA256.hash(data: current).description == record.snapshotHash else { return false }
      try Library.copyFile(original, to: output)
      return try ImportedPackageStore.fileHash(output) == record.archiveHash
    }

    // Mac snapshots keep the original as a SQLite blob. Read it in chunks
    // from the same transaction that verified the notebook.
    guard let match = try ImportedPackageStore.matchingArchive(document: book, database: db, sourceHash: {
      try ImportedPackageStore.fileHash(library.nativeSource($0))
    }) else { return false }
    try db.copyRetainedArchive(row: match.row, to: output)
    // A legacy Mac snapshot has no ZIP digest. Verify the bundled source
    // itself before sharing it, and never include a second book by accident.
    let archive = try Archive(url: output, accessMode: .read)
    var document: Entry?
    var notes = 0
    for entry in archive where entry.type == .file {
      try Task.checkCancellation()
      switch (entry.path as NSString).pathExtension.lowercased() {
      case "pdf", "epub", "mov", "mp4", "m4v":
        guard document == nil else { return false }
        document = entry
      case "sqlite", "marginnotes": notes += 1
      default: break
      }
    }
    guard let document, notes == 1,
          let size = try library.nativeSource(book).resourceValues(forKeys: [.fileSizeKey]).fileSize,
          document.uncompressedSize == UInt64(size) else { return false }
    var hash = SHA256()
    var remaining = size
    let checksum = try archive.extract(document) { chunk in
      try Task.checkCancellation()
      guard chunk.count <= remaining else { throw DatabaseError.open("Invalid document size.") }
      remaining -= chunk.count
      hash.update(data: chunk)
    }
    return remaining == 0 && checksum == document.checksum && hash.finalize().description == match.fileHash
  }
}

private struct PackageContents {
  var name: String
  var books: [Document]
  var paths: [UUID: String] = [:]
  var topics: [Topic] = []
  var cards: [NoteCard] = []

  static func read(_ selection: PackageSelection, db: Database) throws -> Self {
    let books = try db.allDocuments()
    let topics = try db.allTopics()
    var result: Self
    switch selection {
    case .notebook(let id):
      guard var topic = topics.first(where: { $0.id == id }) else { throw MarginPackageExportError.emptyExport }
      let cards = try db.cardsForTopic(id: id)
      let hashes = Set(topic.bookMD5List + cards.compactMap(\.bookMD5)).subtracting([""])
      let linked = books.filter { hashes.contains($0.md5) }
      guard linked.count == hashes.count else {
        throw DatabaseError.open("Relink missing notebook documents before exporting.")
      }
      guard !linked.isEmpty || !cards.isEmpty else { throw MarginPackageExportError.emptyExport }
      topic.bookMD5List = linked.map(\.md5)
      return Self(name: topic.title, books: linked, topics: [topic], cards: cards)
    case .document(let id):
      guard let book = books.first(where: { $0.id == id }) else { throw MarginPackageExportError.emptyExport }
      result = Self(name: book.title, books: [book])
    case .folder(let id):
      let tree = FolderTree(try db.allFolders())
      guard let folder = tree.folders[id] else { throw MarginPackageExportError.emptyExport }
      result = Self(name: folder.name, books: [])
      for book in books {
        guard let parent = book.folderId else { continue }
        let path = tree.ancestors(parent)
        guard let start = path.firstIndex(of: id) else { continue }
        let components = path[start...].compactMap { tree.folders[$0]?.name }.map(MarginPackageExporter.sanitizeFilename)
        result.paths[book.id] = (components + ["book"]).joined(separator: "/")
        result.books.append(book)
      }
    }
    guard !result.books.isEmpty else { throw MarginPackageExportError.emptyExport }
    let hashes = Set(result.books.map(\.md5))
    let inferred = Set(try hashes.flatMap { try db.exportTopicIDs(for: $0) })
    var included = Set<String>()
    for var topic in topics where inferred.contains(topic.id) || !hashes.isDisjoint(with: topic.bookMD5List) {
      let cards = try db.cardsForTopic(id: topic.id).filter { $0.bookMD5.map(hashes.contains) ?? true }
      let ids = Set(cards.map(\.id))
      let linked = Set(topic.bookMD5List + cards.compactMap(\.bookMD5))
      topic.bookMD5List = result.books.map(\.md5).filter(linked.contains)
      included.formUnion(topic.bookMD5List)
      result.topics.append(topic)
      for var card in cards {
        if let parent = card.groupNoteId, !ids.contains(parent) { card.groupNoteId = nil }
        result.cards.append(card)
      }
    }
    for book in result.books where !included.contains(book.md5) {
      result.topics.append(Topic(title: book.title, bookMD5List: [book.md5]))
    }
    return result
  }
}

extension Library {
  private func unchangedPackage(_ id: UUID, db: Database, date: String) throws -> SharedFile? {
    try db.withReadSnapshot { reader in
      guard let book = try reader.getDocument(id: id), !PDFPageNumberPreferences.isHidden(for: book.md5)
      else { return nil }
      let file = try SharedFile(MarginPackageExporter.sanitizeFilename(book.title) + "(" + date + ").marginpkg")
      var keep = false
      defer { if !keep { try? FileManager.default.removeItem(at: file.url.deletingLastPathComponent()) } }
      keep = try NativePackageOrigin.copyUnchanged(book, library: self, db: reader, to: file.url)
      return keep ? file : nil
    }
  }

  func exportPackage(_ selection: PackageSelection, db: Database) throws -> SharedFile {
    let date = DateFormatter()
    date.locale = Locale(identifier: "en_US_POSIX")
    date.dateFormat = "yyyy-MM-dd-HH-mm-ss"
    let stamp = date.string(from: Date())
    if case .document(let id) = selection {
      // Missing, obsolete or unreadable originals can still be reconstructed.
      if let original = try? unchangedPackage(id, db: db, date: stamp) { return original }
      try Task.checkCancellation()
    }
    // Release SQLite before copying sources or compressing the archive.
    var content = try db.transaction(immediate: false) { try PackageContents.read(selection, db: db) }
    for index in content.books.indices {
      let url = source(content.books[index])
      guard ["pdf", "mov", "mp4", "m4v"].contains(url.pathExtension.lowercased()) else {
        throw DatabaseError.open("Unsupported MarginNote document type for " + content.books[index].title)
      }
      content.books[index].filePath = url.path
    }
    try recoverImages(for: content.cards, db: db)
    let name = MarginPackageExporter.sanitizeFilename(content.name)
    let file = try SharedFile(name + "(" + stamp + ").marginpkg")
    do {
      try MarginPackageExporter.exportPackage(
        baseName: name, documents: content.books, relativePaths: content.paths,
        topics: content.topics, cards: content.cards, mediaStorage: MediaStorage(library: self),
        destinationURL: file.url, hiddenPageNumberDocumentMD5s: Set(content.books.map(\.md5).filter(PDFPageNumberPreferences.isHidden)))
      return file
    } catch {
      try? FileManager.default.removeItem(at: file.url.deletingLastPathComponent())
      throw error
    }
  }
}

extension Store {
  func exportPackage(_ selection: PackageSelection, share: @escaping (SharedFile) -> Void) {
    guard !busy, let db else { return }
    exportingPackage = true
    busy = true
    Task { [library] in
      defer {
        exportingPackage = false
        busy = false
      }
      do {
        let file = try await Task.detached(priority: .userInitiated) {
          try library.exportPackage(selection, db: db)
        }.value
        share(file)
      } catch { self.error = error.localizedDescription }
    }
  }
}
