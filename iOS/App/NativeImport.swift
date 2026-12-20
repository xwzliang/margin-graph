import AVFoundation
import PDFKit
import UIKit
import ZIPFoundation

// The shared importer hands decoded image bytes to the platform's library.
public struct MediaStorage {
  let library: Library

  static func importedPNG(_ data: Data) -> Data? {
    UIImage(data: extractImageData(from: data) ?? data)?.pngData()
  }

  func saveImportedImage(_ data: Data) throws -> String {
    guard let png = Self.importedPNG(data) else {
      throw DatabaseError.open("Unreadable MarginNote image.")
    }
    return try library.saveImage(png)
  }

  func generateVideoPosterFrame(url: URL, timestampSeconds: Double) throws -> String {
    let generator = AVAssetImageGenerator(asset: AVURLAsset(url: url))
    generator.appliesPreferredTrackTransform = true
    generator.requestedTimeToleranceBefore = .zero
    generator.requestedTimeToleranceAfter = .zero
    generator.maximumSize = CGSize(width: 1280, height: 1280)
    let image = try generator.copyCGImage(at: CMTime(seconds: timestampSeconds, preferredTimescale: 600), actualTime: nil)
    guard let png = UIImage(cgImage: image).pngData() else { throw DatabaseError.open("Missing video frame.") }
    return try library.saveImage(png)
  }
}

extension Library {
  var originals: URL { root.appending(path: "Original") }

  // Older libraries store a single input directly in Original. Each additional
  // import gets its own directory so identical filenames never overwrite it.
  var originalPackages: [URL] {
    (try? listedOriginals().map(\.url)) ?? []
  }

  func listedOriginals() throws -> [(url: URL, path: [String])] {
    func children(_ directory: URL) throws -> [URL] {
      try FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: [.isDirectoryKey],
                                                 options: .skipsHiddenFiles)
    }
    // Foundation can list /var children under /private/var. Record each
    // name at its actual depth instead of subtracting absolute URL prefixes.
    var files: [(url: URL, path: [String])] = []
    for url in try children(originals) {
      if url.hasDirectoryPath {
        try Self.checkOriginalDirectory(url)
        for file in try children(url) {
          files.append((file, [url.lastPathComponent, file.lastPathComponent]))
        }
      } else {
        files.append((url, [url.lastPathComponent]))
      }
    }
    return files.sorted { $0.url.path < $1.url.path }
  }

  var originalPackage: URL? { originalPackages.first }

  // Use the bytes a native package carries, independent of local typography.
  func nativeSource(_ book: Document) -> URL {
    book.documentType == "epub" ? ebookSource(book) : source(book)
  }

  func importMarginNote(_ input: URL) async throws -> (Database, Int) {
    let (staged, missing, origin) = try await stageMarginNote(input)
    var result = staged
    do {
      for book in result.documents where book.documentType == "epub" {
        try result.locateExcerpts(in: source(book), for: book.md5)
      }
      let db = try open()
      try MarginNoteImporter.insertIntoNewLibrary(result, database: db)
      if let origin, let original = originalPackage {
        try origin.record(result, original: original, db: db)
      }
      return (db, missing)
    } catch {
      try? FileManager.default.removeItem(at: root)
      throw error
    }
  }

  // Only a newly created directory belongs to this operation on failure.
  func stageMarginNote(_ input: URL) async throws -> (MarginNoteImportResult, Int, NativePackageOrigin?) {
    let fm = FileManager.default
    try fm.createDirectory(at: root, withIntermediateDirectories: false)
    do {
      try fm.createDirectory(at: originals, withIntermediateDirectories: false)
      let original = try retainMarginNote(input)
      let staging = root.appending(path: "Unpacked")
      try fm.createDirectory(at: staging, withIntermediateDirectories: false)
      defer { try? fm.removeItem(at: staging) }
      let files: [URL]
      if ["sqlite", "marginnotes"].contains(original.pathExtension.lowercased()) {
        let notes = staging.appending(path: "Notes.sqlite")
        try Self.copyFile(original, to: notes)
        files = [notes]
      } else {
        files = try Self.unpack(original, into: staging)
      }
      let notes = files.filter { ["sqlite", "marginnotes"].contains($0.pathExtension.lowercased()) }
      guard notes.count == 1 else { throw DatabaseError.open("Choose a package with one MarginNote database.") }
      let documents = files.filter { ["pdf", "epub", "mp4", "mov", "m4v"].contains($0.pathExtension.lowercased()) }
      let importer = MarginNoteImporter(url: original, documentsDestinationDirectory: staging,
                                        mediaStorage: MediaStorage(library: self))
      var result = try importer.readDatabase(from: notes[0], extractedDocuments: documents)
      guard !result.cards.isEmpty || !result.documents.isEmpty else {
        throw DatabaseError.open("No supported documents or notes found in this package.")
      }
      var hashes = Set<String>()
      var available = Set<String>()
      var reflowed = Set<String>()
      var used = Set<String>()
      for i in result.documents.indices {
        let book = result.documents[i]
        guard hashes.insert(book.md5).inserted else {
          throw DatabaseError.open("Several documents have the same MarginNote identity.")
        }
        let destination = source(book)
        guard used.insert(book.filePath).inserted else {
          throw DatabaseError.open("Several books refer to the same packaged file.")
        }
        if fm.fileExists(atPath: book.filePath) {
          let original = nativeSource(book)
          try fm.moveItem(at: URL(fileURLWithPath: book.filePath), to: original)
          if book.documentType == "epub" {
            try Task.checkCancellation()
            let options = TypographyPreferences.shared.options(forDocumentMD5: book.md5)
            _ = try await MobileEBook.convert(original, to: destination, title: book.title, options: options)
            try Task.checkCancellation()
            guard let count = PDFDocument(url: destination)?.pageCount, count > 0 else {
              throw DatabaseError.open("Empty ebook PDF.")
            }
            result.documents[i].totalPages = count
            reflowed.insert(book.md5)
          }
          available.insert(book.md5)
        }
        result.documents[i].filePath = destination.lastPathComponent
      }
      for i in result.cards.indices {
        if let hash = result.cards[i].bookMD5, reflowed.contains(hash) {
          result.cards[i].removePageAnchorsForReflow()
        }
      }
      let missing = Set(result.cards.compactMap(\.bookMD5) + result.topics.flatMap(\.bookMD5List)).union(hashes).subtracting(available)
      let images = Set(result.cards.compactMap(\.highlightPicHash)).filter { !$0.isEmpty && imageURL($0) == nil }
      // Hash large files in staging, before holding the live catalog's write lock.
      var origin: NativePackageOrigin?
      if original.pathExtension.lowercased() == "marginpkg", documents.count == 1,
         available.count == 1, let book = result.documents.first(where: { available.contains($0.md5) }) {
        origin = try NativePackageOrigin(book: book, source: nativeSource(book), original: original)
      }
      return (result, missing.count + images.count, origin)
    } catch {
      try? fm.removeItem(at: root)
      throw error
    }
  }

  // Files can deliver the same backup as a package directory or a ZIP file.
  // Keep a portable snapshot so recovery, merge and transfer can use the
  // existing single-file path after access to the provider has ended.
  private func retainMarginNote(_ input: URL) throws -> URL {
    let original = originals.appending(path: input.lastPathComponent)
    defer { IncomingDocument.discardInboxCopy(input) }
    return try ReferenceUpdate.coordinated(input, writing: false) { source in
      guard input.pathExtension.lowercased() == "marginbackupall",
            try source.resourceValues(forKeys: [.isDirectoryKey]).isDirectory == true else {
        try Self.copyFile(source, to: original)
        return original
      }
      try Self.checkOriginalDirectory(source)
      let snapshot = original.appendingPathExtension("zip")
      let archive = try Archive(url: snapshot, accessMode: .create)
      let capacity = try originals.resourceValues(forKeys: [.volumeAvailableCapacityKey]).volumeAvailableCapacity
      // Reserve space for the retained copy and its unpacked working files.
      var remaining = max(0, (capacity ?? 512_000_000) - 64_000_000) / 2
      var count = 0
      func append(_ directory: URL, path: [String]) throws {
        let keys: Set<URLResourceKey> = [.isDirectoryKey, .isSymbolicLinkKey, .isRegularFileKey, .fileSizeKey]
        for child in try FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: Array(keys)) {
          try Task.checkCancellation()
          let info = try child.resourceValues(forKeys: keys)
          let name = child.lastPathComponent
          guard info.isSymbolicLink != true, !name.contains("\\"), path.count < 64 else {
            throw DatabaseError.open("Unsafe path in the backup.")
          }
          let parts = path + [name]
          if info.isDirectory == true {
            try append(child, path: parts)
          } else {
            guard info.isRegularFile == true, let size = info.fileSize, size <= remaining, count < 100_000 else {
              throw DatabaseError.open("The backup is too large or contains an unsupported file.")
            }
            try archive.addEntry(with: parts.joined(separator: "/"), fileURL: child)
            remaining -= size
            count += 1
          }
        }
      }
      try append(source, path: [])
      return snapshot
    }
  }

  static func unpack(_ url: URL, into directory: URL, singleFileExtensions: Set<String>? = nil,
                     additionalImages: Set<String> = []) throws -> [URL] {
    let archive = try Archive(url: url, accessMode: .read)
    let fm = FileManager.default
    let capacity = try directory.resourceValues(forKeys: [.volumeAvailableCapacityKey]).volumeAvailableCapacity
    var remaining = max(0, (capacity ?? 512_000_000) - 64_000_000)
    var files: [URL] = []
    var sidecars: [URL] = []
    for entry in archive {
      try Task.checkCancellation()
      let parts = entry.path.split(separator: "/", omittingEmptySubsequences: false)
      guard entry.type != .symlink, !entry.path.contains("\\"), !entry.path.contains("\0"),
            !parts.dropLast().contains(""), !parts.contains(".."), !parts.contains(".") else {
        throw DatabaseError.open("Unsafe path in the archive.")
      }
      guard entry.type == .file, !parts.contains("__MACOSX"), !entry.path.contains("/._"),
            !entry.path.hasPrefix("._") else { continue }
      var sidecar = false
      if let singleFileExtensions {
        let ext = (entry.path as NSString).pathExtension.lowercased()
        if singleFileExtensions.contains(ext) {
          guard files.isEmpty else { throw DatabaseError.open("The archive contains more than one matching document.") }
        } else {
          guard additionalImages.contains(String(parts.last ?? "")),
                entry.uncompressedSize <= UInt64(maxRecoveredImageBytes) else { continue }
          sidecar = true
        }
      }
      guard !parts.isEmpty, parts.last != "", files.count + sidecars.count < 100_000,
            entry.uncompressedSize <= UInt64(remaining) else {
        throw DatabaseError.open("The package is too large or incomplete. Check available storage.")
      }
      let output = parts.reduce(directory) { $0.appendingPathComponent(String($1)) }
      try fm.createDirectory(at: output.deletingLastPathComponent(), withIntermediateDirectories: true)
      try Data().write(to: output, options: .withoutOverwriting)
      let handle = try FileHandle(forWritingTo: output)
      defer { try? handle.close() }
      var written: UInt64 = 0
      let checksum = try archive.extract(entry) { chunk in
        guard UInt64(chunk.count) <= entry.uncompressedSize - written else {
          throw DatabaseError.open("Incorrect file size in the archive.")
        }
        try handle.write(contentsOf: chunk)
        written += UInt64(chunk.count)
      }
      guard checksum == entry.checksum, written == entry.uncompressedSize else {
        throw DatabaseError.open("Damaged archive.")
      }
      remaining -= Int(written)
      if sidecar { sidecars.append(output) } else { files.append(output) }
    }
    // An empty extension set requests only the images identified by a
    // previously extracted notes database. Never extract the book again.
    if singleFileExtensions?.isEmpty == true { return sidecars }
    return files.isEmpty ? [] : files + sidecars
  }
}

private extension MarginNoteImportResult {
  mutating func locateExcerpts(in url: URL, for hash: String) throws {
    let indices = cards.indices.filter {
      cards[$0].bookMD5 == hash && !cards[$0].highlightText.isEmpty && cards[$0].videoStartTime == nil
    }
    guard !indices.isEmpty, let pdf = PDFDocument(url: url) else { return }
    let matches = try PDFHighlightResolver.uniquePassages(Set(indices.map { cards[$0].highlightText }), in: pdf)
    for index in indices {
      guard let lines = matches[cards[index].highlightText], let first = lines.first, let last = lines.last else { continue }
      cards[index].startPage = first.page
      cards[index].endPage = last.page
      // A caption or OCR excerpt can identify the page, but it cannot
      // reconstruct an image crop or safely expose text editing handles.
      if (cards[index].highlightPicHash ?? "").isEmpty {
        cards[index].highlightRects = lines
      }
    }
  }
}

private struct NativeBooks {
  let library: Library
  let byHash: [String: Document]
  let bySize: [Int?: [Document]]

  init(_ books: [Document], in library: Library) {
    self.library = library
    byHash = Dictionary(books.map { ($0.md5, $0) }, uniquingKeysWith: { first, _ in first })
    bySize = Dictionary(grouping: books) { book in
      try? library.nativeSource(book).resourceValues(forKeys: [.fileSizeKey]).fileSize
    }
  }

  func match(_ incoming: Document, source: URL) throws -> Document? {
    if let match = byHash[incoming.md5] { return match }
    guard FileManager.default.fileExists(atPath: source.path) else { return nil }
    // Direct imports use a different hash. Reuse only one byte-identical edition.
    let size = try source.resourceValues(forKeys: [.fileSizeKey]).fileSize
    let identical = (bySize[size] ?? []).filter {
      $0.isMedia == incoming.isMedia && FileManager.default.contentsEqual(atPath: source.path, andPath: library.nativeSource($0).path)
    }
    return identical.count == 1 ? identical[0] : nil
  }
}

// A pending import owns a fresh staging directory until the last prompt closes.
// The live library is untouched during parsing, conflict review and cancellation.
final class PendingMarginNote: Identifiable {
  struct Match: Identifiable, Equatable {
    let incoming: Topic
    let existing: Topic
    let localCount: Int
    let incomingCount: Int
    var id: UUID { incoming.id }
  }

  let target: Library
  let matches: [Match]
  private let staging: Library
  private let parsed: MarginNoteImportResult
  private let origin: NativePackageOrigin?
  private let editions: [String: Edition]

  private struct Edition: Equatable {
    let url: URL
    let file: UInt64
    let modified: Date?

    init(_ url: URL) throws {
      self.url = url
      let attributes = try FileManager.default.attributesOfItem(atPath: url.path)
      file = (attributes[.systemFileNumber] as? NSNumber)?.uint64Value ?? 0
      modified = attributes[.modificationDate] as? Date
    }
  }

  init(_ url: URL, into target: Library, db: Database) async throws {
    let staging = Library(stagingIn: .temporaryDirectory)
    let (staged, _, origin) = try await staging.stageMarginNote(url)
    var parsed = staged
    do {
      matches = try Self.match(parsed, db: db)
      // Resolve against the pages that will actually be read. Do PDFKit
      // extraction before the live catalog's write transaction.
      var editions: [String: Edition] = [:]
      let epubs = parsed.documents.filter { $0.documentType == "epub" }
      if !epubs.isEmpty {
        let books = NativeBooks(try db.allDocuments(), in: target)
        for book in epubs {
          let existing = try books.match(book, source: staging.nativeSource(book))
          let local = existing.map { target.source($0) }.flatMap { FileManager.default.fileExists(atPath: $0.path) ? $0 : nil }
          let pages = local ?? staging.source(book)
          editions[book.md5] = try Edition(pages)
          try parsed.locateExcerpts(in: pages, for: book.md5)
        }
      }
      self.editions = editions
      self.staging = staging
      self.target = target
      self.parsed = parsed
      self.origin = origin
    } catch {
      try? FileManager.default.removeItem(at: staging.root)
      throw error
    }
  }

  deinit { try? FileManager.default.removeItem(at: staging.root) }

  private static func match(_ parsed: MarginNoteImportResult, db: Database) throws -> [Match] {
    let matched = try MarginNoteImporter.notebookMatches(parsed.topics, against: db.allTopics())
    let local = try db.cardCountsByTopic()
    let incoming = Dictionary(grouping: parsed.cards, by: \.topicId)
    return parsed.topics.compactMap { topic in
      guard let existing = matched[topic.id] else { return nil }
      return Match(incoming: topic, existing: existing, localCount: local[existing.id] ?? 0,
                   incomingCount: incoming[topic.id]?.count ?? 0)
    }
  }

  func apply(db: Database, choices: [UUID: NotebookConflictResolution]) throws -> (UUID?, Int) {
    let fm = FileManager.default
    var installed = [URL]()
    var committed = false
    defer {
      if !committed {
        for file in installed.reversed() { try? fm.removeItem(at: file) }
      }
    }
    // Both libraries reside on the same volume. A hard link publishes complete
    // bytes without copying large PDFs again or replacing an existing file.
    func install(_ input: URL, _ output: URL) throws {
      if fm.fileExists(atPath: output.path) {
        guard fm.contentsEqual(atPath: input.path, andPath: output.path) else {
          throw DatabaseError.open("A different file already uses the same identity. Import into a new library.")
        }
        return
      }
      try fm.linkItem(at: input, to: output)
      installed.append(output)
    }
    let outcome = try db.transaction(immediate: true) { () -> (UUID?, Int) in
      guard try Self.match(parsed, db: db) == matches else {
        throw DatabaseError.open("The destination notebooks changed. Start the import again.")
      }
      let matched = Dictionary(uniqueKeysWithValues: matches.map { ($0.id, $0.existing) })
      for match in matches {
        guard let choice = choices[match.id], choice != .cancel else { throw CancellationError() }
      }
      // A card ID is global. Never move a card out of an unrelated notebook.
      for card in parsed.cards {
        if let old = try db.cardForNoteLink(id: card.id), old.topicId != matched[card.topicId]?.id {
          throw DatabaseError.open("A card belongs to another notebook. Import into a new library.")
        }
      }
      var result = parsed
      let owners = Dictionary(uniqueKeysWithValues: parsed.cards.map { ($0.id, $0.topicId) })
      // Native activity tables can contain history for deleted notes. Never
      // apply those rows to an unrelated local card with the same identifier.
      result.reviewItems.removeAll { owners[$0.cardId] == nil }
      for (fragment, owner) in parsed.mergedNoteOwners {
        if let old = try db.cardForNoteLink(id: fragment),
           old.topicId != owners[owner].flatMap({ matched[$0]?.id }) {
          throw DatabaseError.open("A merged note belongs to another notebook. Import into a new library.")
        }
      }
      // Native reference edges receive fresh IDs each time they are parsed.
      // Match endpoints when merging so a second import cannot duplicate them.
      var existingLinks = [UUID: Set<UUID>]()
      for match in matches where choices[match.id] == .merge {
        for link in try db.linksForTopic(id: match.existing.id) where link.stroke == nil && link.label == nil && !link.isBidirectional {
          existingLinks[link.sourceCardId, default: []].insert(link.targetCardId)
        }
      }
      result.links.removeAll { existingLinks[$0.sourceCardId]?.contains($0.targetCardId) == true }
      let folderIDs = Set(try db.allFolders().map(\.id))
      result.folders.removeAll { folderIDs.contains($0.id) }
      let books = try db.allDocuments()
      let sources = NativeBooks(books, in: target)
      var hashes = [String: String]()
      var bundled = Set<String>()
      var used = Set<UUID>()
      for index in result.documents.indices {
        let incoming = result.documents[index]
        let input = staging.nativeSource(incoming)
        let present = fm.fileExists(atPath: input.path)
        let existing = try sources.match(incoming, source: input)
        var book = existing ?? incoming
        if existing == nil, books.contains(where: { $0.id == book.id }) {
          book.id = UUID()
          book.filePath = target.source(book).lastPathComponent
        }
        guard used.insert(book.id).inserted, book.isMedia == incoming.isMedia,
              (book.documentType == "epub") == (incoming.documentType == "epub") else {
          throw DatabaseError.open("Ambiguous document identities. Import into a new library.")
        }
        if present {
          try install(input, target.nativeSource(book))
          // A local edition can have its own typography and anchored annotations.
          if book.documentType == "epub" {
            let local = target.source(book)
            let installing = !fm.fileExists(atPath: local.path)
            let pages = installing ? staging.source(incoming) : local
            guard try Edition(pages) == editions[incoming.md5] else {
              throw DatabaseError.open("The ebook layout changed. Start the import again.")
            }
            if installing {
              try install(pages, local)
              book.totalPages = incoming.totalPages
            }
          }
          bundled.insert(book.md5)
        }
        hashes[incoming.md5] = book.md5
        result.documents[index] = book
      }
      for i in result.topics.indices {
        result.topics[i].bookMD5List = result.topics[i].bookMD5List.map { hashes[$0] ?? $0 }
      }
      for i in result.cards.indices {
        if let hash = result.cards[i].bookMD5 { result.cards[i].bookMD5 = hashes[hash] ?? hash }
      }
      if fm.fileExists(atPath: staging.media.path) {
        try fm.createDirectory(at: target.media, withIntermediateDirectories: true)
        for image in try fm.contentsOfDirectory(at: staging.media, includingPropertiesForKeys: nil) {
          try install(image, target.media.appending(path: image.lastPathComponent))
        }
      }
      guard let original = staging.originalPackage else { throw DatabaseError.open("Missing original package.") }
      let stamp = Date.now.formatted(.iso8601.year().month().day().time(includingFractionalSeconds: true))
      let directory = target.originals.appending(path: stamp + "_" + UUID().uuidString)
      try fm.createDirectory(at: directory, withIntermediateDirectories: true)
      installed.append(directory)
      let installedOriginal = directory.appending(path: original.lastPathComponent)
      try install(original, installedOriginal)

      let decisions = result.topics.map { ($0, matched[$0.id], choices[$0.id] ?? .replace) }
      let applied = try MarginNoteImporter.applyDecisions(
        decisions, result: result, database: db, distinctBooks: Set(result.documents.map(\.md5)),
        bundledBooks: bundled)
      if let origin, !decisions.contains(where: { $0.2 == .merge }) {
        try origin.record(applied, original: installedOriginal, db: db)
      }
      let available = Set(try db.allDocuments().filter { fm.fileExists(atPath: target.source($0).path) }.map(\.md5))
      let required = Set(result.topics.flatMap(\.bookMD5List) + result.cards.compactMap(\.bookMD5) + result.documents.map(\.md5))
      let images = Set(result.cards.compactMap(\.highlightPicHash)).filter { !$0.isEmpty && target.imageURL($0) == nil }
      return (applied.topics.count == 1 ? applied.topics[0].id : nil, required.subtracting(available).count + images.count)
    }
    committed = true
    return outcome
  }
}

#if DEBUG
@MainActor func sampleMarginNote(in folder: URL, extraPath: String? = nil, picture: Data? = nil,
                                 document: URL? = nil) throws -> URL {
  let filename = document?.pathExtension.lowercased() == "epub" ? "Field notes.epub" : "Field notes.pdf"
  let db = try Database(inMemory: true)
  try db.execute("""
    CREATE TABLE ZTOPIC(ZTOPICID, ZTITLE);
    INSERT INTO ZTOPIC VALUES('topic','Archive notebook');
    CREATE TABLE ZBOOKCONFIG(ZFILE, ZMD5LONG, ZFILEPATH);
    INSERT INTO ZBOOKCONFIG VALUES('\(filename)','book','/unavailable/source.pdf');
    CREATE TABLE ZBOOKNOTE(ZNOTEID,ZTOPICID,ZBOOKMD5,ZNOTETITLE,ZHIGHLIGHT_TEXT,ZSTARTPAGE,ZMINDLINKS,ZHIGHLIGHTPICHASH);
    INSERT INTO ZBOOKNOTE VALUES('one','topic','book','Archive card','Active recall',2,'two','picture');
    INSERT INTO ZBOOKNOTE VALUES('two','topic','book','Linked card','Field notes',1,NULL,NULL);
    CREATE TABLE ZACTIVITY(ZACTION,ZNOTEID,ZINFO);
    INSERT INTO ZACTIVITY VALUES('Review','one','{"reps":3}');
    """)
  if document?.pathExtension.lowercased() == "epub" {
    try db.execute("""
      UPDATE ZBOOKNOTE SET ZHIGHLIGHT_TEXT='Active recall' WHERE ZNOTEID='two';
      INSERT INTO ZBOOKNOTE VALUES('three','topic','book','Repeated phrase','Record the evidence',2,NULL,NULL);
      """)
  }
  let dir = folder.appending(path: UUID().uuidString)
  try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
  let notes = dir.appending(path: "Notes.marginnotes")
  try db.writeSnapshot(to: notes)
  let package = dir.appending(path: "Sample.marginpkg")
  let archive = try Archive(url: package, accessMode: .create)
  try archive.addEntry(with: "Notebook/Notes.marginnotes", fileURL: notes, compressionMethod: .deflate)
  let source = try document ?? samplePDF()
  try archive.addEntry(with: "Notebook/" + filename, fileURL: source)
  let image = dir.appending(path: "picture.png")
  guard let png = picture ?? UIImage(systemName: "book")?.pngData() else { throw DatabaseError.open("Missing sample image.") }
  try png.write(to: image)
  try archive.addEntry(with: "Notebook/files/picture.png", fileURL: image)
  if let extraPath { try archive.addEntry(with: extraPath, fileURL: image) }
  return package
}

func sampleChart() -> Data {
  UIGraphicsImageRenderer(size: CGSize(width: 200, height: 80)).pngData { context in
    UIColor.systemTeal.setFill()
    context.fill(CGRect(x: 0, y: 0, width: 200, height: 80))
    for column in 0..<5 {
      UIColor.white.setFill()
      context.fill(CGRect(x: 20 + 34 * column, y: 55 - 10 * column, width: 22, height: 12 + 10 * column))
    }
  }
}

@MainActor func sampleNativeRecovery(in library: Library, db: Database) async throws -> NoteCard {
  let input = try sampleMarginNote(in: library.root, picture: sampleChart())
  let pending = try await PendingMarginNote(input, into: library, db: db)
  let (topic, _) = try pending.apply(db: db, choices: [:])
  guard let topic, let card = try db.cardsForTopic(id: topic).first(where: { $0.title == "Archive card" }),
        let key = card.highlightPicHash, let file = library.imageURL(key) else {
    throw DatabaseError.open("Missing sample package image.")
  }
  try FileManager.default.removeItem(at: file)
  return card
}

// Model an older Mac snapshot whose retained package is the only copy of
// formatting and assigned tags. The visible text has since been edited.
func sampleLegacySnapshot(in library: Library) throws -> URL {
  let db = try Database(inMemory: true)
  let topic = Topic(title: "Legacy notebook")
  try db.insertTopic(topic)
  var card = NoteCard(topicId: topic.id, title: "Recovered card", notesText: "Original")
  card.richComments = try FormattedNote.encode(NSAttributedString(
    string: "Original", attributes: [.font: UIFont.boldSystemFont(ofSize: 17)]))
  card.tags = ["archived"]
  card.highlightPicHash = try library.saveImage(sampleChart())
  try db.insertCard(card)
  let file = try library.exportPackage(.notebook(topic.id), db: db)
  defer { try? FileManager.default.removeItem(at: file.url.deletingLastPathComponent()) }
  // Only the retained ZMEDIA row can restore this image.
  if let key = card.highlightPicHash, let image = library.imageURL(key) {
    try FileManager.default.removeItem(at: image)
  }
  let bytes = try Data(contentsOf: file.url)
  let hex = bytes.map { String(format: "%02x", $0) }.joined()
  card.notesText = "Original with local edits"
  card.richComments = nil
  card.tags = ["local"]
  try db.updateCard(card)
  try db.execute("""
    INSERT INTO imported_packages VALUES('book', '["\(topic.id)"]', X'', X'\(hex)')
    """)
  let snapshot = library.root.appending(path: "Legacy.sqlite")
  try db.writeSnapshot(to: snapshot)
  return snapshot
}
#endif
