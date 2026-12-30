import AVFoundation
import CryptoKit
import ImageIO
import PDFKit
import SQLite3
import SwiftUI
import UniformTypeIdentifiers

// The UI test app can be killed between launches, so teardown is not reliable.
// Initialize once per process, including when another Study window opens.
struct LibraryStorage {
  static let current: LibraryStorage = {
    #if DEBUG
    if CommandLine.arguments.contains("-isolatedStudyTest") {
      return LibraryStorage(testParent: .temporaryDirectory, suite: "MarginGraph.IsolatedStudyTests")
    }
    #endif
    return LibraryStorage()
  }()

  let directory: URL
  let defaults: UserDefaults
  let isolated: Bool
  let preparation: Result<Void, Error>

  var temporaryDirectory: URL { isolated ? directory : .temporaryDirectory }

  init() {
    directory = .applicationSupportDirectory
    defaults = .standard
    isolated = false
    preparation = .success(())
  }

  #if DEBUG
  init(testParent: URL, suite: String) {
    let scratch = testParent.appending(path: "MarginGraph-UITests")
    directory = scratch
    isolated = true
    guard let preferences = UserDefaults(suiteName: suite) else {
      defaults = .standard
      preparation = .failure(DatabaseError.open("Cannot prepare isolated test preferences."))
      return
    }
    defaults = preferences
    preferences.removePersistentDomain(forName: suite)
    preparation = Result {
      let manager = FileManager.default
      // Never infer that a UUID directory in Application Support is disposable.
      if manager.fileExists(atPath: scratch.path) { try manager.removeItem(at: scratch) }
      try manager.createDirectory(at: scratch, withIntermediateDirectories: true)
    }
  }
  #endif
}

// Keep files keyed by stable document IDs. iOS may move the entire sandbox on update.
struct Library: Identifiable {
  let id: UUID
  let root: URL

  init(cloudRoot: URL) {
    root = cloudRoot
    id = UUID(uuidString: root.lastPathComponent) ?? UUID()
  }

  init(id: UUID) {
    self.id = id
    root = LibraryStorage.current.directory.appending(path: id.uuidString)
  }

  // A terminated import must not leave an unregistered permanent library.
  init(stagingIn directory: URL) {
    id = UUID()
    root = directory.appending(path: id.uuidString)
  }

  var database: URL { root.appending(path: "MarginGraph.sqlite") }
  func source(_ book: Document) -> URL {
    if book.isSourceEPUB { return root.appending(path: book.id.uuidString + "-reading.pdf") }
    if !book.isMedia, book.ownsPDF(book.filePath) { return root.appending(path: book.filePath) }
    let ext = book.isMedia ? URL(fileURLWithPath: book.filePath).pathExtension : "pdf"
    return root.appending(path: book.id.uuidString).appendingPathExtension(ext)
  }
  var originalName: String { LibraryStorage.current.defaults.string(forKey: id.uuidString) ?? "My library" }
  var alias: String? {
    get { LibraryStorage.current.defaults.string(forKey: "libraryAlias." + id.uuidString) }
    nonmutating set {
      let trimmed = newValue?.trimmingCharacters(in: .whitespacesAndNewlines)
      let value = trimmed?.isEmpty == false && trimmed != originalName ? trimmed : nil
      LibraryStorage.current.defaults.set(value, forKey: "libraryAlias." + id.uuidString)
    }
  }
  var name: String { alias ?? originalName }

  func open(copy: URL? = nil) throws -> Database {
    let db = try openDatabase(copy: copy)
    if copy != nil { _ = try transferImages(db: db, from: nil, to: media) }
    return db
  }

  private func openDatabase(copy: URL?) throws -> Database {
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    if let copy {
      try Self.copyFile(copy, to: database)
      var handle: OpaquePointer?
      guard sqlite3_open_v2(database.path, &handle, SQLITE_OPEN_READONLY, nil) == SQLITE_OK else {
        sqlite3_close(handle)
        throw DatabaseError.open("Cannot open this database.")
      }
      defer { sqlite3_close(handle) }
      guard
        sqlite3_exec(
          handle,
          "SELECT id FROM topics LIMIT 0; SELECT topic_id FROM cards LIMIT 0; SELECT md5 FROM documents LIMIT 0",
          nil, nil, nil) == SQLITE_OK
      else {
        throw DatabaseError.open("Choose a standalone MarginGraph SQLite snapshot.")
      }
    }
    let db = try Database(url: database)
    // Snapshot and folder imports run off the main thread. Recover before the
    // first search, review or export, even if no notebook has been opened yet.
    if copy != nil {
      try db.transaction { try ImportedPackageStore.recoverNoteMetadata(database: db) }
    }
    return db
  }

  @discardableResult func importSource(
    _ url: URL, db: Database, replacing: Document? = nil, topic: UUID? = nil, folder: UUID? = nil
  ) async throws -> Document {
    let staged = root.appending(path: UUID().uuidString).appendingPathExtension(FictionBookPublication.sourceExtension(url))
    defer { try? FileManager.default.removeItem(at: staged) }
    // Files may need to download or coordinate the original. Release the
    // provider as soon as the copy is safe, before rendering or indexing.
    try Self.copyIncomingFile(url, to: staged)
    let book = try await importStagedSource(staged, originalName: url.lastPathComponent, db: db,
                                            replacing: replacing, topic: topic, folder: folder)
    if book.isMedia { LectureTranscript.importSidecar(from: url, to: source(book)) }
    return book
  }

  // The caller owns the temporary copy. A successful PDF or media import
  // can move it directly into place without another full-size copy.
  func importStagedSource(_ staged: URL, originalName: String, db: Database,
                          replacing: Document? = nil, topic: UUID? = nil, folder: UUID? = nil) async throws -> Document {
    let url = URL(fileURLWithPath: originalName)
    if let format = MobileBookFormat(url: url) {
      guard replacing == nil else { throw EPUBPublication.Invalid("Reconnect the exact rendered PDF to preserve page positions.") }
      let stem = url.deletingPathExtension()
      let title = url.pathExtension.lowercased() == "zip" ? stem.deletingPathExtension().lastPathComponent : stem.lastPathComponent
      return try await importEBook(staged, format: format, title: title,
                                  db: db, topic: topic, folder: folder)
    }
    if url.pathExtension.lowercased() == "zip" {
      throw EPUBPublication.Invalid("Choose a FictionBook archive ending in .fb2.zip or .zfb2.")
    }
    let type = UTType(filenameExtension: url.pathExtension)
    let media = type?.conforms(to: .movie) == true || type?.conforms(to: .audio) == true
    guard replacing == nil || replacing?.isMedia == media else {
      throw DatabaseError.open("Choose the original file type.")
    }
    var count = 0
    if media {
      guard try await AVURLAsset(url: staged).load(.isPlayable) else {
        throw DatabaseError.open("This media format cannot be played.")
      }
    } else {
      guard let pdf = PDFDocument(url: staged), !pdf.isLocked, pdf.pageCount > 0 else {
        throw DatabaseError.open("Choose a readable, unlocked PDF.")
      }
      count = pdf.pageCount
    }
    let hash = try MobileEBook.hash(staged)
    let existing = try db.getDocumentByMD5(md5: hash)
    var book =
      replacing ?? existing
      ?? Document(
        title: url.deletingPathExtension().lastPathComponent, filePath: url.lastPathComponent,
        md5: hash, totalPages: count,
        documentType: media ? (type?.conforms(to: .audio) == true ? "audio" : "video") : "pdf")
    let destination = source(book)
    guard !FileManager.default.fileExists(atPath: destination.path) || replacing == nil else {
      throw DatabaseError.open("This document already has a local copy.")
    }
    let newFile = !FileManager.default.fileExists(atPath: destination.path)
    if newFile { try FileManager.default.moveItem(at: staged, to: destination) }
    do {
      try db.transaction {
        if replacing == nil && existing == nil {
          if let folder, try !db.allFolders().contains(where: { $0.id == folder }) {
            throw DatabaseError.open("The destination folder is no longer available.")
          }
          book.folderId = folder
          book.filePath = destination.lastPathComponent
          try db.insertDocument(book, deduplicateByTitle: false)
        }
        try attach(book, db: db, topic: topic, createNotebook: replacing == nil)
      }
    } catch {
      if newFile { try? FileManager.default.removeItem(at: destination) }
      throw error
    }
    return book
  }

  func attach(_ book: Document, db: Database, topic: UUID?, createNotebook: Bool) throws {
    if let topic {
      try db.addDocument(to: topic, md5: book.md5)
    } else if createNotebook, try db.topicIDsForCardBookMD5(book.md5).isEmpty {
      if try !db.allTopics().contains(where: { $0.bookMD5List.contains(book.md5) }) {
        try db.insertTopic(Topic(title: book.title, bookMD5List: [book.md5]))
      }
    }
  }
}

func withFile<T>(_ url: URL, _ action: () throws -> T) rethrows -> T {
  let scoped = url.startAccessingSecurityScopedResource()
  defer { if scoped { url.stopAccessingSecurityScopedResource() } }
  return try action()
}

struct SharedFile: Identifiable {
  let id = UUID()
  let url: URL
  init(_ name: String, text: String? = nil) throws {
    let dir = LibraryStorage.current.temporaryDirectory.appending(path: id.uuidString)
    try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    url = dir.appending(path: name)
    try text?.write(to: url, atomically: true, encoding: .utf8)
  }
}

struct ShareSheet: UIViewControllerRepresentable {
  let file: SharedFile
  func makeUIViewController(context: Context) -> UIActivityViewController {
    UIActivityViewController(activityItems: [file.url], applicationActivities: nil)
  }
  func updateUIViewController(_ controller: UIActivityViewController, context: Context) {}
}

#if DEBUG
@MainActor
func sampleNotebookCovers(in library: Library, db: Database) throws {
  let atlas = Document(title: "Atlas", filePath: "Coastal Guide.pdf", md5: "ab120aba4321", totalPages: 1)
  let marine = Document(title: "Marine life", filePath: "Marine life.pdf", md5: "f003be12345a", totalPages: 1)
  let bounds = CGRect(x: 0, y: 0, width: 420, height: 590)
  for book in [atlas, marine] {
    try UIGraphicsPDFRenderer(bounds: bounds).writePDF(to: library.source(book)) { context in
      context.beginPage()
      let color = book.id == atlas.id ? UIColor(red: 0.77, green: 0.11, blue: 0.53, alpha: 1)
        : UIColor(red: 0, green: 0.59, blue: 0.63, alpha: 1)
      color.setFill()
      context.cgContext.fill(bounds)
      book.title.draw(at: CGPoint(x: 32, y: 68),
                      withAttributes: [.font: UIFont.boldSystemFont(ofSize: 32), .foregroundColor: UIColor.white])
    }
    try db.insertDocument(book)
  }
  let prefix = String(marine.md5.prefix(6))
  let detached = Topic(title: "Detached Atlas", bookMD5List: [atlas.md5])
  let fromCard = Topic(title: "Source cards")
  try db.insertTopic(Topic(title: "Atlas", bookMD5List: [prefix]))
  try db.insertTopic(Topic(title: "Coastal Guide"))
  try db.insertTopic(detached)
  try db.removeDocument(from: detached.id, md5: atlas.md5)
  try db.insertTopic(fromCard)
  try db.insertCard(NoteCard(topicId: fromCard.id, bookMD5: prefix, title: "Reef"))
}

// Hundreds of top-level siblings expose per-card sorting. Keep a long
// unmarked tail and two coincident passages on the first page.
func seedLargeNotebook(_ book: Document, topic: Topic, db: Database) throws {
  try db.transaction {
    for i in 0..<564 {
      let page = i < 2 ? 0 : 2 + (i - 2) % 408
      let title = i < 2 ? "Opening note \(i + 1)" : "Observation \(i)"
      let text = String(repeating: "Compare this passage with the previous chapter. ", count: 3 + i % 8)
      let mark = HighlightRect(page: page, x: 32, y: 484, width: 164, height: 40)
      try db.insertCard(NoteCard(topicId: topic.id, bookMD5: book.md5, title: title,
        highlightText: text, notesText: text, startPage: page, endPage: page,
        colorIndex: i % 4, highlightRects: [mark]))
    }
  }
}
#endif

@MainActor
func samplePDF(numbered: Bool = false, long: Bool = false) throws -> URL {
  let url = LibraryStorage.current.temporaryDirectory.appending(path: numbered ? "Numbered field notes.pdf" : "Field notes.pdf")
  try UIGraphicsPDFRenderer(bounds: CGRect(x: 0, y: 0, width: 420, height: 590)).writePDF(to: url) {
    context in
    for (index, (heading, body)) in [
      (
        "Field notes",
        "Select a sentence, then tap Excerpt to save it as a card. Explore your cards in Map or Outline."
      ), ("Active recall", "Use Review to practise recalling an idea before revealing your notes."),
    ].enumerated() {
      context.beginPage()
      heading.draw(
        at: CGPoint(x: 32, y: 65),
        withAttributes: [
          .font: UIFont.boldSystemFont(ofSize: 32), .foregroundColor: UIColor.systemTeal,
        ])
      if numbered {
        "Page \(index + 41)".draw(at: CGPoint(x: 185, y: 550),
          withAttributes: [.font: UIFont.systemFont(ofSize: 16)])
      }
      body.draw(
        in: CGRect(x: 32, y: 130, width: 350, height: 380),
        withAttributes: [.font: UIFont.systemFont(ofSize: 19)])
    }
    #if DEBUG
    if long {
      for page in 3...441 {
        context.beginPage()
        "Chapter \(page)".draw(at: CGPoint(x: 32, y: 65),
          withAttributes: [.font: UIFont.boldSystemFont(ofSize: 24)])
        String(repeating: "Compare this passage with the previous chapter. ", count: 12)
          .draw(in: CGRect(x: 32, y: 130, width: 350, height: 380),
                withAttributes: [.font: UIFont.systemFont(ofSize: 16)])
      }
    }
    #endif
  }
  #if DEBUG
  if LibraryStorage.current.isolated && CommandLine.arguments.contains("-samplePDFLink"),
     !numbered && !long {
    let data = try Data(contentsOf: url)
    guard let pdf = PDFDocument(data: data),
          let first = pdf.page(at: 0),
          let second = pdf.page(at: 1),
          let selection = pdf.findString("Field notes", withOptions: []).first,
          selection.pages.contains(first) else {
      throw DatabaseError.open("Cannot prepare sample PDF link.")
    }
    let pageBounds = first.bounds(for: .mediaBox)
    let linkBounds = selection.bounds(for: first).insetBy(dx: -2, dy: -2).intersection(pageBounds)
    guard !linkBounds.isNull && !linkBounds.isEmpty else {
      throw DatabaseError.open("Cannot locate sample PDF link.")
    }
    let targetBounds = second.bounds(for: .mediaBox)
    let link = PDFAnnotation(bounds: linkBounds, forType: .link, withProperties: nil)
    let border = PDFBorder()
    border.lineWidth = 0
    link.border = border
    link.color = .clear
    link.action = PDFActionGoTo(
      destination: PDFDestination(page: second, at: CGPoint(x: targetBounds.minX, y: targetBounds.maxY)))
    first.addAnnotation(link)
    guard pdf.write(to: url) else {
      throw DatabaseError.open("Cannot write linked sample PDF.")
    }
  }
  #endif
  return url
}

extension Library {
  var media: URL { root.appending(path: "Media", directoryHint: .isDirectory) }

  static func imageNames(_ key: String) -> [String] {
    guard !key.isEmpty, key != ".", key != "..", !key.contains("/"), !key.contains("\0") else {
      return []
    }
    return [key] + ["png", "heic", "jpg", "jpeg", "gif", "webp"].map { key + "." + $0 }
  }

  func imageURL(_ key: String) -> URL? {
    Self.imageNames(key).map { media.appendingPathComponent($0) }.first {
      FileManager.default.fileExists(atPath: $0.path)
    }
  }

  private static func imageKey(_ data: Data) -> String {
    SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined() + ".png"
  }

  func saveImage(_ data: Data) throws -> String {
    let name = Self.imageKey(data)
    try FileManager.default.createDirectory(at: media, withIntermediateDirectories: true)
    try data.write(to: media.appendingPathComponent(name), options: .atomic)
    return name
  }

  // Only copy referenced, regular files. Never follow a link supplied by a transfer folder.
  static func copyIncomingFile(_ input: URL, to output: URL) throws {
    defer { IncomingDocument.discardInboxCopy(input) }
    try ReferenceUpdate.coordinated(input, writing: false) { try copyFile($0, to: output) }
  }

  private static func checkRegularFile(_ input: URL) throws {
    let values = try input.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey])
    guard values.isRegularFile == true, values.isSymbolicLink != true else {
      throw DatabaseError.open("Expected a regular file named " + input.lastPathComponent)
    }
  }

  static func copyFile(_ input: URL, to output: URL) throws {
    try checkRegularFile(input)
    try FileManager.default.copyItem(at: input, to: output)
  }

  private func transferAssets(db: Database, folder: URL, exporting: Bool) throws -> Int {
    let fm = FileManager.default
    let sources = folder.appending(path: "Sources", directoryHint: .isDirectory)
    let images = folder.appending(path: "Media", directoryHint: .isDirectory)
    let versions = folder.appending(path: "Versions", directoryHint: .isDirectory)
    for dir in [sources, images, versions] {
      if exporting {
        try fm.createDirectory(at: dir, withIntermediateDirectories: false)
      } else if fm.fileExists(atPath: dir.path) {
        let values = try dir.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey])
        guard values.isDirectory == true, values.isSymbolicLink != true else {
          throw DatabaseError.open("Invalid transfer directory.")
        }
      }
    }
    if !exporting { try fm.createDirectory(at: media, withIntermediateDirectories: true) }
    var missing = 0
    for book in try db.allDocuments() {
      if !book.isMedia {
        let input = ebookSource(book, in: exporting ? root : sources)
        if fm.fileExists(atPath: input.path) {
          let destination = exporting ? sources : root
          try Self.copyFile(input, to: destination.appendingPathComponent(input.lastPathComponent))
        }
      }
      let local = source(book)
      let portable = sources.appendingPathComponent(book.isMedia ? local.lastPathComponent : book.originalPDFName)
      if !book.isMedia {
        for name in try otherVersions(book, db: db) {
          let saved = root.appending(path: name)
          let archived = versions.appending(path: name)
          let input = exporting ? saved : archived
          guard fm.fileExists(atPath: input.path) else { missing += 1; continue }
          try Self.copyFile(input, to: exporting ? archived : saved)
        }
      }
      let input = exporting ? local : portable
      guard fm.fileExists(atPath: input.path) else {
        missing += 1
        continue
      }
      try Self.copyFile(input, to: exporting ? portable : local)
    }
    return missing + (try transferImages(db: db, from: exporting ? media : images, to: exporting ? images : media))
  }

  // A repair only fills holes. Transfers also copy the available images.
  private enum ImageSelection {
    case transfer
    case notebook(UUID)
    case cards([NoteCard])
  }

  func recoverImages(for cards: [NoteCard], db: Database) throws {
    _ = try transferImages(db: db, from: nil, to: media, selection: .cards(cards))
  }

  fileprivate func recoverImages(in topic: UUID, db: Database) throws {
    try db.withReadSnapshot { reader in
      _ = try transferImages(db: reader, from: nil, to: media, selection: .notebook(topic))
    }
  }

  private func transferImages(db: Database, from input: URL?, to output: URL,
                              selection: ImageSelection = .transfer) throws -> Int {
    let fm = FileManager.default
    var pending = Set<String>()
    var byBook = [String: Set<String>]()
    var byTopic = [UUID: Set<String>]()
    var originalsByCard = [UUID: String]()
    func include(_ key: String, book: String?, topic: UUID?, card: UUID?) {
      guard !key.isEmpty else { return }
      switch selection {
      case .transfer: break
      case .notebook, .cards: guard imageURL(key) == nil else { return }
      }
      pending.insert(key)
      guard !Self.imageNames(key).isEmpty else { return }
      if let card, key.utf8.count == 68, key.hasSuffix(".png"), key.prefix(64).allSatisfy(\.isHexDigit) {
        originalsByCard[card] = key
      }
      if let book {
        byBook[book, default: []].insert(key)
      } else if let topic {
        byTopic[topic, default: []].insert(key)
      }
    }
    if case .cards(let cards) = selection {
      for card in cards {
        if let key = card.highlightPicHash { include(key, book: card.bookMD5, topic: card.topicId, card: card.id) }
      }
    } else {
      var sql = "SELECT highlight_pic_hash, book_md5, topic_id, id FROM cards WHERE highlight_pic_hash != ''"
      if case .notebook = selection { sql += " AND topic_id = ?" }
      try db.withStatement(sql) { statement in
        if case .notebook(let topic) = selection { db.bind(topic.uuidString, to: 1, in: statement) }
        var status = sqlite3_step(statement)
        while status == SQLITE_ROW {
          defer { status = sqlite3_step(statement) }
          try Task.checkCancellation()
          guard let key = db.text(statement, 0), key.utf8.count == sqlite3_column_bytes(statement, 0) else { continue }
          include(key, book: db.text(statement, 1), topic: db.text(statement, 2).flatMap(UUID.init(uuidString:)),
                  card: db.text(statement, 3).flatMap(UUID.init(uuidString:)))
        }
        guard status == SQLITE_DONE else { throw DatabaseError.sqlite("Could not list card images.") }
      }
    }
    guard !pending.isEmpty else { return 0 }
    try fm.createDirectory(at: output, withIntermediateDirectories: true)
    // Recovery is independent of tag/comment markers. Never rewrite a
    // card's key or overwrite a newer loose image with the archived one.
    func save(_ raw: Data, for key: String) throws {
      guard pending.contains(key) else { return }
      let bytes = MediaStorage.extractImageData(from: raw) ?? raw
      guard let source = CGImageSourceCreateWithData(bytes as CFData, nil),
            CGImageSourceCreateThumbnailAtIndex(source, 0, [
              kCGImageSourceCreateThumbnailFromImageAlways: true,
              kCGImageSourceThumbnailMaxPixelSize: 32
            ] as CFDictionary) != nil else { return }
      let file = output.appendingPathComponent(key)
      // Publish the complete image in one rename. A concurrent reader or
      // library move must never see a partially written PNG.
      let temporary = output.appendingPathComponent(UUID().uuidString + ".partial")
      defer { try? fm.removeItem(at: temporary) }
      try bytes.write(to: temporary, options: .withoutOverwriting)
      if !Self.imageNames(key).contains(where: { fm.fileExists(atPath: output.appendingPathComponent($0).path) }) {
        do { try fm.moveItem(at: temporary, to: file) }
        catch CocoaError.fileWriteFileExists { /* Another window finished first. */ }
      }
      pending.remove(key)
    }
    if let input {
      for key in pending {
        try Task.checkCancellation()
        guard let file = Self.imageNames(key).map({ input.appendingPathComponent($0) })
          .first(where: { fm.fileExists(atPath: $0.path) }) else { continue }
        try Self.checkRegularFile(file)
        // Older transfer helpers copied MarginNote's binary plist wrappers
        // verbatim. Read only the header for ordinary image files.
        let handle = try FileHandle(forReadingFrom: file)
        defer { try? handle.close() }
        if try handle.read(upToCount: 6) == Data("bplist".utf8) {
          if try handle.seekToEnd() <= Self.maxRecoveredImageBytes {
            try save(Data(contentsOf: file), for: key)
          }
          continue
        }
        let target = output.appendingPathComponent(file.lastPathComponent)
        if !fm.fileExists(atPath: target.path) { try fm.copyItem(at: file, to: target) }
        pending.remove(key)
      }
    }
    guard !pending.isEmpty else { return 0 }
    try db.withStatement("SELECT rowid, document_md5, topic_ids FROM imported_packages") { statement in
      try Self.readEmbeddedImages(sqlite3_db_handle(statement), keys: pending, save: save)
      guard !pending.isEmpty else { return }
      var status = sqlite3_step(statement)
      while status == SQLITE_ROW {
        defer { status = sqlite3_step(statement) }
        try Task.checkCancellation()
        guard let hash = db.text(statement, 1) else { continue }
        var keys = byBook[hash] ?? []
        let json = Data((db.text(statement, 2) ?? "").utf8)
        for topic in (try? JSONDecoder().decode([UUID].self, from: json)) ?? [] {
          if let more = byTopic[topic] { keys.formUnion(more) }
        }
        keys.formIntersection(pending)
        guard !keys.isEmpty else { continue }
        let staging = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try fm.createDirectory(at: staging, withIntermediateDirectories: false)
        defer { try? fm.removeItem(at: staging) }
        let package = staging.appendingPathComponent("source.marginpkg")
        let files: [URL]
        do {
          try db.copyRetainedArchive(row: sqlite3_column_int64(statement, 0), to: package)
          files = try Self.unpack(package, into: staging, singleFileExtensions: ["sqlite", "marginnotes"],
                                  additionalImages: Set(keys.flatMap(Self.imageNames)))
        } catch {
          try Task.checkCancellation()
          continue // An unreadable package must not prevent access to the notebook.
        }
        guard let notes = files.first else { continue }
        var source: OpaquePointer?
        let result = sqlite3_open_v2(notes.path, &source, SQLITE_OPEN_READONLY, nil)
        defer { sqlite3_close(source) }
        if result == SQLITE_OK {
          sqlite3_exec(source, "PRAGMA trusted_schema=OFF", nil, nil, nil)
          try Self.readEmbeddedImages(source, keys: keys, save: save)
        }
        let sidecars = Dictionary(grouping: files.dropFirst(), by: \.lastPathComponent)
        for key in keys where pending.contains(key) {
          let matches = Self.imageNames(key).flatMap { sidecars[$0] ?? [] }
          if matches.count == 1 { try save(Data(contentsOf: matches[0]), for: key) }
        }
        if pending.isEmpty { return }
      }
      guard status == SQLITE_DONE else { throw DatabaseError.sqlite("Could not list retained packages.") }
    }
    guard !pending.isEmpty else { return 0 }
    var needed = originalsByCard.filter { pending.contains($0.value) }
    guard !needed.isEmpty else { return pending.count }
    for package in originalPackages.reversed() {
      try Task.checkCancellation()
      do {
        try recoverOriginalImages(package, cards: needed, save: save)
      } catch {
        // A damaged later import must not hide an older intact copy.
        try Task.checkCancellation()
      }
      needed = needed.filter { pending.contains($0.value) }
      if needed.isEmpty { break }
    }
    return pending.count
  }

  // Native imports keep the untouched input under Original and name local
  // images by the SHA-256 of the converted PNG. Card IDs and native filenames
  // alone cannot distinguish two revisions of the same notebook.
  private func recoverOriginalImages(_ package: URL, cards: [UUID: String],
                                     save: (Data, String) throws -> Void) throws {
    let fm = FileManager.default
    let base = root.resolvingSymlinksInPath().appending(path: "Original")
    let file = package.resolvingSymlinksInPath()
    guard file.path.hasPrefix(base.path + "/") else { return }
    try Self.checkRegularFile(package)
    let staging = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
    defer { try? fm.removeItem(at: staging) }
    let types: Set<String> = ["sqlite", "marginnotes"]
    let zipped = !types.contains(package.pathExtension.lowercased())
    let notes: URL
    if zipped {
      try fm.createDirectory(at: staging, withIntermediateDirectories: false)
      guard let file = try Self.unpack(package, into: staging, singleFileExtensions: types).first else { return }
      notes = file
    } else {
      notes = package
    }
    var source: OpaquePointer?
    defer { sqlite3_close(source) }
    guard sqlite3_open_v2(notes.absoluteString + "?immutable=1", &source, SQLITE_OPEN_READONLY | SQLITE_OPEN_URI, nil) == SQLITE_OK,
          let source else { return }
    sqlite3_exec(source, "PRAGMA trusted_schema=OFF", nil, nil, nil)
    sqlite3_limit(source, SQLITE_LIMIT_LENGTH, Int32(Self.maxRecoveredImageBytes))
    let importer = MarginNoteImporter(url: package)
    var keys = try importer.originalImageKeys(in: source, for: cards)
    func verify(_ raw: Data, _ key: String) throws {
      guard let expected = keys[key] else { return }
      let data = MediaStorage.extractImageData(from: raw) ?? raw
      var bytes = data
      var name = Self.imageKey(bytes)
      if !expected.contains(name) {
        // Bound the decoded allocation as well as the compressed input.
        guard let image = CGImageSourceCreateWithData(data as CFData, nil),
              let info = CGImageSourceCopyPropertiesAtIndex(image, 0, nil) as? [CFString: Any],
              let width = info[kCGImagePropertyPixelWidth] as? Int, width > 0,
              let height = info[kCGImagePropertyPixelHeight] as? Int, height > 0,
              width <= Self.maxRecoveredImageBytes / 4 / height,
              let png = MediaStorage.importedPNG(data), png.count <= Self.maxRecoveredImageBytes else { return }
        bytes = png
        name = Self.imageKey(png)
      }
      guard expected.contains(name) else { return }
      try save(bytes, name)
      keys[key]?.remove(name)
      if keys[key]?.isEmpty == true { keys[key] = nil }
    }
    guard !keys.isEmpty else { return }
    try Self.readEmbeddedImages(source, keys: Set(keys.keys), save: verify)
    guard zipped, !keys.isEmpty else { return }
    let names = Set(keys.keys.flatMap(Self.imageNames))
    let files = try Self.unpack(package, into: staging, singleFileExtensions: [], additionalImages: names)
    let byName = Dictionary(grouping: files, by: \.lastPathComponent)
    for key in Array(keys.keys) {
      for file in Self.imageNames(key).flatMap({ byName[$0] ?? [] }) {
        try Task.checkCancellation()
        try autoreleasepool { try verify(Data(contentsOf: file), key) }
        if keys[key] == nil { break }
      }
    }
  }

  static let maxRecoveredImageBytes = 64 * 1024 * 1024

  // Many legacy ZMEDIA tables have no index on ZMD5. Scan names once
  // and only read the bytes of referenced images, one row at a time.
  private static func readEmbeddedImages(_ source: OpaquePointer?, keys: Set<String>,
                                         save: (Data, String) throws -> Void) throws {
    var rows: OpaquePointer?
    guard sqlite3_prepare_v2(source, "SELECT rowid,ZMD5,length(ZDATA) FROM ZMEDIA", -1, &rows, nil) == SQLITE_OK,
          let rows else { return }
    defer { sqlite3_finalize(rows) }
    while sqlite3_step(rows) == SQLITE_ROW {
      try Task.checkCancellation()
      guard let name = sqlite3_column_text(rows, 1) else { continue }
      let key = String(cString: name)
      guard keys.contains(key), !imageNames(key).isEmpty, key.utf8.count == sqlite3_column_bytes(rows, 1),
            (1...maxRecoveredImageBytes).contains(Int(sqlite3_column_int64(rows, 2))) else { continue }
      var blob: OpaquePointer?
      guard sqlite3_blob_open(source, "main", "ZMEDIA", "ZDATA", sqlite3_column_int64(rows, 0), 0, &blob) == SQLITE_OK,
            let blob else { continue }
      defer { sqlite3_blob_close(blob) }
      let length = sqlite3_blob_bytes(blob)
      guard length > 0 && length <= maxRecoveredImageBytes else { continue }
      try autoreleasepool {
        var data = Data(count: Int(length))
        if data.withUnsafeMutableBytes({ sqlite3_blob_read(blob, $0.baseAddress, length, 0) }) == SQLITE_OK {
          try save(data, key)
        }
      }
    }
  }

  // Native import receipts refer to Original/name or Original/import-id/name.
  // Preserve both layouts, including repeated filenames. Never copy an entire
  // folder from Files or treat an absolute path in a database as an input.
  private struct OriginalFile: Codable {
    let path: [String]
    let sha256: String
  }

  static func checkOriginalDirectory(_ directory: URL) throws {
    let values = try directory.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey])
    guard values.isDirectory == true, values.isSymbolicLink != true else {
      throw DatabaseError.open("Invalid original import directory.")
    }
  }

  private static func copyOriginal(_ path: [String], from input: URL, to output: URL) throws -> OriginalFile {
    try Task.checkCancellation()
    guard (1...2).contains(path.count), path.allSatisfy({
      !$0.isEmpty && !$0.hasPrefix(".") && !$0.contains("/") && !$0.contains("\\") && !$0.contains("\0")
    }), let name = path.last else { throw DatabaseError.open("Invalid original import name.") }
    let source = path.count == 2 ? input.appendingPathComponent(path[0], isDirectory: true) : input
    let target = path.count == 2 ? output.appendingPathComponent(path[0], isDirectory: true) : output
    if path.count == 2 { try checkOriginalDirectory(source) }
    try FileManager.default.createDirectory(at: target, withIntermediateDirectories: true)
    let file = target.appendingPathComponent(name)
    try copyFile(source.appendingPathComponent(name), to: file)
    let hash = try ImportedPackageStore.fileDigest(file).map { String(format: "%02x", $0) }.joined()
    return OriginalFile(path: path, sha256: hash)
  }

  private func exportOriginals(to folder: URL) throws {
    try Self.checkOriginalDirectory(originals)
    let destination = folder.appending(path: "Original")
    let entries = try listedOriginals().map { file in
      try Self.copyOriginal(file.path, from: originals, to: destination)
    }
    guard !entries.isEmpty else { throw DatabaseError.open("No original imports are available.") }
    let data = try JSONEncoder().encode(entries)
    guard data.count <= 4 * 1024 * 1024 else { throw DatabaseError.open("Too many original imports.") }
    try data.write(to: folder.appending(path: "Originals.json"))
  }

  private func importOriginals(from folder: URL) throws {
    let index = folder.appending(path: "Originals.json")
    guard FileManager.default.fileExists(atPath: index.path) else { return }
    try Self.checkRegularFile(index)
    guard let size = try index.resourceValues(forKeys: [.fileSizeKey]).fileSize, size <= 4 * 1024 * 1024 else {
      throw DatabaseError.open("Invalid original import list.")
    }
    let entries = try JSONDecoder().decode([OriginalFile].self, from: Data(contentsOf: index))
    let source = folder.appending(path: "Original")
    try Self.checkOriginalDirectory(source)
    for entry in entries {
      let copy = try Self.copyOriginal(entry.path, from: source, to: originals)
      guard copy.sha256 == entry.sha256 else {
        throw DatabaseError.open("An original MarginNote file has changed. Copy the complete library folder again.")
      }
    }
  }

  func exportFolder(db: Database, into parent: URL, includeOriginals: Bool = false) throws -> (URL, Int) {
    let fm = FileManager.default
    let name = "MarginGraph-" + UUID().uuidString.prefix(8)
    let staging = parent.appending(path: name + ".partial", directoryHint: .isDirectory)
    let output = parent.appending(path: name, directoryHint: .isDirectory)
    try fm.createDirectory(at: staging, withIntermediateDirectories: false)
    do {
      // File providers need not support SQLite locks or random writes.
      let snapshot = try SharedFile("MarginGraph.sqlite")
      defer { try? fm.removeItem(at: snapshot.url.deletingLastPathComponent()) }
      try db.writeSnapshot(to: snapshot.url)
      try Self.copyFile(snapshot.url, to: staging.appending(path: "MarginGraph.sqlite"))
      // Resolve the active PDF and its history from the exact exported snapshot.
      let missing = try transferAssets(db: Database(url: snapshot.url), folder: staging, exporting: true)
      if includeOriginals { try exportOriginals(to: staging) }
      try fm.moveItem(at: staging, to: output)
      return (output, missing)
    } catch {
      try? fm.removeItem(at: staging)
      throw error
    }
  }

  func importFolder(_ folder: URL) throws -> (Database, Int) {
    let fm = FileManager.default
    try fm.createDirectory(at: root.deletingLastPathComponent(), withIntermediateDirectories: true)
    try fm.createDirectory(at: root, withIntermediateDirectories: false)
    do {
      let db = try openDatabase(copy: folder.appending(path: "MarginGraph.sqlite"))
      try importOriginals(from: folder)
      return (db, try transferAssets(db: db, folder: folder, exporting: false))
    } catch {
      try? fm.removeItem(at: root)
      throw error
    }
  }
}

extension Database {
  func writeSnapshot(to url: URL) throws {
    try execute("VACUUM INTO '\(url.path.replacingOccurrences(of:"'",with:"''"))'")
  }
}

// Thumbnails, the editor and OCR can ask for the same notebook at once.
// Share the in-flight work but never cache a failed recovery across opens.
actor CardImageRecovery {
  static let shared = CardImageRecovery()

  private struct Request: Hashable {
    let root: URL
    let topic: UUID
  }
  private var tasks: [Request: Task<Void, Never>] = [:]

  func resolve(_ key: String, in topic: UUID, library: Library, db: Database?) async -> URL? {
    if let file = library.imageURL(key) { return file }
    guard !Task.isCancelled, !Library.imageNames(key).isEmpty, let db,
          db.isInMemory || db.path == library.database.path else { return nil }
    let request = Request(root: library.root, topic: topic)
    if let task = tasks[request] {
      await task.value
    } else {
      let task = Task.detached(priority: .utility) {
        // Missing or damaged media must leave the rest of the card usable.
        do { try library.recoverImages(in: topic, db: db) } catch { return }
      }
      tasks[request] = task
      await task.value
      tasks[request] = nil
    }
    return library.imageURL(key)
  }
}
