import AVFoundation
import CryptoKit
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
    return try await importStagedSource(staged, originalName: url.lastPathComponent, db: db,
                                        replacing: replacing, topic: topic, folder: folder)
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
#endif

@MainActor
func samplePDF(numbered: Bool = false) throws -> URL {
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
  }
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

  func saveImage(_ data: Data) throws -> String {
    let name = SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined() + ".png"
    try FileManager.default.createDirectory(at: media, withIntermediateDirectories: true)
    try data.write(to: media.appendingPathComponent(name), options: .atomic)
    return name
  }

  // Only copy referenced, regular files. Never follow a link supplied by a transfer folder.
  static func copyIncomingFile(_ input: URL, to output: URL) throws {
    defer { IncomingDocument.discardInboxCopy(input) }
    try ReferenceUpdate.coordinated(input, writing: false) { try copyFile($0, to: output) }
  }

  static func copyFile(_ input: URL, to output: URL) throws {
    let values = try input.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey])
    guard values.isRegularFile == true, values.isSymbolicLink != true else {
      throw DatabaseError.open("Expected a regular file named " + input.lastPathComponent)
    }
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
    let keys = try db.withStatement(
      "SELECT DISTINCT highlight_pic_hash FROM cards WHERE highlight_pic_hash IS NOT NULL AND highlight_pic_hash != ''"
    ) { statement in
      var result: [String] = []
      var status = sqlite3_step(statement)
      while status == SQLITE_ROW {
        if let key = db.text(statement, 0) { result.append(key) }
        status = sqlite3_step(statement)
      }
      guard status == SQLITE_DONE else { throw DatabaseError.sqlite("Could not list card images.") }
      return result
    }
    for key in keys {
      let from = exporting ? media : images
      guard
        let input = Self.imageNames(key).map({ from.appendingPathComponent($0) }).first(where: {
          fm.fileExists(atPath: $0.path)
        })
      else {
        missing += 1
        continue
      }
      let output = (exporting ? images : media).appendingPathComponent(input.lastPathComponent)
      if !fm.fileExists(atPath: output.path) { try Self.copyFile(input, to: output) }
    }
    return missing
  }

  func exportFolder(db: Database, into parent: URL) throws -> (URL, Int) {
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
      let db = try open(copy: folder.appending(path: "MarginGraph.sqlite"))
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
