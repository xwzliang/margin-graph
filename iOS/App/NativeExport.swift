import Foundation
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
    let inferred = Set(try hashes.flatMap { try db.topicIDsForCardBookMD5($0) })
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
  func exportPackage(_ selection: PackageSelection, db: Database) throws -> SharedFile {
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
    let date = DateFormatter()
    date.locale = Locale(identifier: "en_US_POSIX")
    date.dateFormat = "yyyy-MM-dd-HH-mm-ss"
    let name = MarginPackageExporter.sanitizeFilename(content.name)
    let file = try SharedFile(name + "(" + date.string(from: Date()) + ").marginpkg")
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
