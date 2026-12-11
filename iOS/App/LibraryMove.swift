import SwiftUI

extension Library {
  func displayName(in libraries: [Library]) -> String {
    let title = name
    guard libraries.contains(where: { $0.id != id && $0.name == title }) else { return title }
    return title + " · " + String(id.uuidString.prefix(8))
  }

  // Only document-owned filenames may leave the library. Catalog paths can
  // still name a Mac file or an earlier installation's sandbox.
  func move(_ books: [Document], db: Database, to destination: Library, target: Database) throws -> [String] {
    guard id != destination.id, db !== target else { throw DocumentLibraryMove.MoveError.sameLibrary }
    guard !books.isEmpty else { return [] }
    let fm = FileManager.default
    var installed: [URL] = []
    var originals: [DocumentMoveSourceFile] = []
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
          originals.append(DocumentMoveSourceFile(url: input))
          try install(input, destination.root.appending(path: name))
        }
      }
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
        return originals.compactMap { file in
          file.remove(inside: [folder], referencedPaths: referenced).map { file.url.lastPathComponent + " — " + $0 }
        }
      }
    } catch { return [error.localizedDescription] }
  }
}

struct LibraryMoveSheet: View {
  @EnvironmentObject private var store: Store
  @Environment(\.dismiss) private var dismiss
  let books: [Document]
  let completed: () -> Void
  @State private var selected: UUID?
  @State private var moving = false
  @State private var problem: String?
  @State private var retained: [String] = []

  private var destinations: [Library] { store.libraries.filter { $0.id != store.library.id } }

  var body: some View {
    ScrollView {
      VStack(alignment: .leading, spacing: 14) {
        if retained.isEmpty {
          Text("Move to Library").font(.headline)
          Text(books.count == 1 ? "Choose a library for “\(books[0].title)”." : "Choose a library for \(books.count) selected documents.")
          if destinations.isEmpty {
            Text("Use New library in the Libraries menu to add a destination.").foregroundStyle(.secondary)
          } else {
            Text("Linked notes and files move with the selected documents. Cards that end up in different libraries will lose their links to each other.")
              .foregroundStyle(.secondary)
            VStack(spacing: 0) {
              ForEach(destinations) { library in
                Button { selected = library.id } label: {
                  HStack {
                    Label(library.displayName(in: store.libraries), systemImage: "externaldrive")
                    Spacer()
                    if selected == library.id { Image(systemName: "checkmark") }
                  }.padding(.horizontal, 12).frame(minHeight: 44)
                    .foregroundStyle(selected == library.id ? Color.white : Color.primary)
                    .background(selected == library.id ? Color.blue : Color.clear, in: RoundedRectangle(cornerRadius: 6))
                    .contentShape(Rectangle())
                }
                .accessibilityAddTraits(selected == library.id ? .isSelected : [])
                .disabled(moving)
              }
            }
          }
          if let problem { Text(problem).foregroundStyle(.red) }
          if moving { ProgressView("Moving documents…") }
          HStack {
            Spacer()
            Button("Cancel", role: .cancel) { dismiss() }.disabled(moving)
            Button("Move") { move() }.buttonStyle(.borderedProminent)
              .disabled(selected == nil || moving || books.isEmpty)
          }.buttonStyle(.bordered).controlSize(.large)
        } else {
          Text(books.count == 1 ? "Document Moved" : "Documents Moved").font(.headline)
          Text("The destination has the documents and linked notes. Some originals may remain on disk.")
          ForEach(retained.indices, id: \.self) { Text(retained[$0]) }
          Button("Done") { dismiss() }.buttonStyle(.borderedProminent).controlSize(.large)
        }
      }.padding(24).frame(maxWidth: 460, alignment: .leading).frame(maxWidth: .infinity)
    }
    .presentationDetents([.medium, .large])
    .interactiveDismissDisabled(moving)
  }

  private func move() {
    guard !moving, let db = store.db, let destination = destinations.first(where: { $0.id == selected }) else { return }
    let source = store.library
    let documents = books
    moving = true
    problem = nil
    Task {
      defer { moving = false }
      do {
        retained = try await Task.detached(priority: .userInitiated) {
          guard FileManager.default.fileExists(atPath: destination.database.path) else {
            throw DatabaseError.open("The destination library is no longer available.")
          }
          return try source.move(documents, db: db, to: destination, target: destination.open())
        }.value
        store.run { try store.refresh() }
        completed()
        if retained.isEmpty { dismiss() }
      } catch { problem = error.localizedDescription }
    }
  }
}
