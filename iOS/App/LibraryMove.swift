import SwiftUI

extension Library {
  func displayName(in libraries: [Library]) -> String {
    let title = name
    guard libraries.contains(where: { $0.id != id && $0.name == title }) else { return title }
    return title + " · " + String(id.uuidString.prefix(8))
  }

  // Only document-owned filenames may leave the library. Catalog paths can
  // still name a Mac file or an earlier installation's sandbox.
  func move(_ books: [Document], db: Database, to destination: Library, target: Database) throws -> [DocumentLibraryMove.RetainedPDF] {
    guard id != destination.id, db !== target else { throw DocumentLibraryMove.MoveError.sameLibrary }
    guard !books.isEmpty else { return [] }
    let fm = FileManager.default
    var installed: [URL] = []
    var originals: [(file: DocumentMoveSourceFile, title: String)] = []
    var saved = false
    defer {
      if !saved { for url in installed.reversed() { try? fm.removeItem(at: url) } }
    }

    func install(_ input: URL, _ output: URL) throws {
      guard fm.fileExists(atPath: input.path) else {
        throw DatabaseError.open("Missing file “\(input.lastPathComponent)”. Reconnect it before moving.")
      }
      if fm.fileExists(atPath: output.path) {
        guard fm.contentsEqual(atPath: input.path, andPath: output.path) else {
          throw DatabaseError.open("A different file already exists at “\(output.lastPathComponent)”.")
        }
        return
      }
      // Publish complete copies without replacing existing files, even if
      // copying runs out of space. Images can be shared by cards left behind.
      let temporary = destination.root.appending(path: UUID().uuidString)
      defer { try? fm.removeItem(at: temporary) }
      try Self.copyFile(input, to: temporary)
      try fm.moveItem(at: temporary, to: output)
      installed.append(output)
    }

    try DocumentLibraryMove.transfer(books, from: db, to: target, destinationSaved: &saved) { current, cards in
      var paths: [UUID: String] = [:]
      for book in current {
        let active = source(book).lastPathComponent
        guard try target.getDocumentByPath(filePath: active) == nil else {
          throw DocumentLibraryMove.MoveError.existingDocument(book.title)
        }
        paths[book.id] = active
        var names: Set<String> = [active]
        if !book.isMedia {
          let ebook = ebookSource(book)
          if fm.fileExists(atPath: ebook.path) { names.insert(ebook.lastPathComponent) }
          names.formUnion(try otherVersions(book, db: db))
          for name in names {
            let links = try versions(book, db: db, at: name)
            try PDFRevision.moveLinks(at: name, previous: links.previous, next: links.next,
                                      hash: book.md5, from: db, to: target)
          }
        }
        for name in names {
          let input = root.appending(path: name)
          originals.append((DocumentMoveSourceFile(url: input), book.title))
          try install(input, destination.root.appending(path: name))
        }
      }
      try recoverImages(for: cards, db: db)
      for key in Set(cards.compactMap(\.highlightPicHash)) where !key.isEmpty {
        guard let input = imageURL(key) else {
          throw DatabaseError.open("A card image is missing. Restore the image before moving its document.")
        }
        try fm.createDirectory(at: destination.media, withIntermediateDirectories: true)
        try install(input, destination.imageURL(key) ?? destination.media.appendingPathComponent(input.lastPathComponent))
      }
      return paths
    }

    // Recheck under a new lock after both commits. A simultaneous reimport
    // must never lose its source. Keep originals if cleanup cannot be verified.
    do {
      return try db.transaction(immediate: true) {
        let referenced = Set(try db.allDocuments().flatMap { [source($0), ebookSource($0)] }
          .map { $0.resolvingSymlinksInPath().standardizedFileURL.path })
        let folder = root.resolvingSymlinksInPath().standardizedFileURL
        return originals.compactMap { file, title in
          file.remove(inside: [folder], referencedPaths: referenced).map { reason in
            DocumentLibraryMove.RetainedPDF(title: title, reason: file.url.lastPathComponent + " — " + reason)
          }
        }
      }
    } catch {
      return originals.map { file, title in
        DocumentLibraryMove.RetainedPDF(title: title, reason: file.url.lastPathComponent + " — " + error.localizedDescription)
      }
    }
  }
}

struct LibraryMoveSheet: View {
  @EnvironmentObject private var store: Store
  let books: [Document]
  let completed: () -> Void

  var body: some View {
    let source = store.library
    let libraries = store.libraries
    MoveDocumentsToLibrarySheet(documents: books, libraries: libraries.filter { $0.id != source.id }, label: { library in
      Label(library.displayName(in: libraries), systemImage: library.id == libraries.first?.id ? "house" : "externaldrive")
    }) { destination in
      guard let db = store.db, source.id == store.library.id else {
        throw DocumentLibraryMove.MoveError.documentChanged
      }
      let documents = books
      let retained = try await Task.detached(priority: .userInitiated) {
        guard FileManager.default.fileExists(atPath: destination.database.path) else {
          throw DatabaseError.open("The destination library is no longer available.")
        }
        return try source.move(documents, db: db, to: destination, target: destination.open())
      }.value
      store.run { try store.refresh() }
      completed()
      return retained
    }
  }
}
