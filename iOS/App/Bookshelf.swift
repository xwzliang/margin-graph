import PDFKit
import SwiftUI

extension Store {
  func openBook(_ book: Document) throws -> UUID {
    guard let db else { throw DatabaseError.open("Open a library first.") }
    let topic: Topic
    if let existing = try db.preferredTopic(for: book, topics: topics) {
      topic = existing
    } else {
      topic = Topic(title: book.title, bookMD5List: [book.md5])
      try db.insertTopic(topic)
    }
    try db.updateTopicLastDocument(id: topic.id, md5: book.md5)
    try refresh()
    return topic.id
  }
}

// Imported libraries may contain dangling parents or cycles. Make every folder
// reachable without modifying the database just by browsing it.
struct FolderTree {
  let folders: [UUID: DocumentFolder]
  private var parents: [UUID: UUID] = [:]

  init(_ items: [DocumentFolder]) {
    folders = Dictionary(uniqueKeysWithValues: items.map { ($0.id, $0) })
    for item in items {
      if let parent = item.parentId, folders[parent] != nil { parents[item.id] = parent }
    }
    var visited = Set<UUID>()
    for item in items where !visited.contains(item.id) {
      var path = Set<UUID>()
      var current = item.id
      while !visited.contains(current) {
        path.insert(current)
        guard let next = parents[current] else { break }
        if path.contains(next) {
          parents[current] = nil
          break
        }
        current = next
      }
      visited.formUnion(path)
    }
  }

  func parent(_ id: UUID) -> UUID? { parents[id] }
  func location(_ book: Document) -> UUID? { book.folderId.flatMap { folders[$0]?.id } }
  func ancestors(_ id: UUID) -> [UUID] {
    var path = [id]
    while let last = path.last, let next = parents[last] { path.append(next) }
    return path.reversed()
  }
  func title(_ id: UUID) -> String {
    ancestors(id).compactMap { folders[$0]?.name }.joined(separator: " / ")
  }

  enum Items: Identifiable {
    case books(Set<UUID>)
    case folder(UUID)
    var id: String {
      switch self {
      case .books: return "books"
      case .folder(let id): return id.uuidString
      }
    }
    func allows(_ destination: UUID?, in tree: FolderTree) -> Bool {
      guard let destination else { return true }
      guard tree.folders[destination] != nil else { return false }
      if case .folder(let id) = self {
        // Check original links as well, including malformed legacy cycles.
        var seen = Set<UUID>()
        var cursor: UUID? = destination
        while let current = cursor {
          guard current != id, seen.insert(current).inserted else { return false }
          cursor = tree.folders[current]?.parentId
        }
      }
      return true
    }
    func move(to destination: UUID?, db: Database) throws {
      try db.transaction {
        let tree = FolderTree(try db.allFolders())
        guard allows(destination, in: tree) else {
          throw DatabaseError.open("Choose a folder outside this branch.")
        }
        switch self {
        case .folder(let id): try db.updateFolderParent(folderID: id, parentID: destination)
        case .books(let ids):
          for id in ids { try db.updateDocumentFolder(documentID: id, folderID: destination) }
        }
      }
    }
  }
}

private actor Covers {
  static let shared = Covers()
  private let cache = NSCache<NSURL, UIImage>()
  init() { cache.countLimit = 80 }
  func image(_ url: URL) -> UIImage? {
    if let image = cache.object(forKey: url as NSURL) { return image }
    guard !Task.isCancelled, let page = PDFDocument(url: url)?.page(at: 0) else { return nil }
    let image = page.thumbnail(of: CGSize(width: 132, height: 174), for: .cropBox)
    cache.setObject(image, forKey: url as NSURL)
    return image
  }
}

private struct BookRow: View {
  @EnvironmentObject var store: Store
  let book: Document
  @State private var cover: UIImage?
  var body: some View {
    let url = store.library.source(book)
    HStack(spacing: 12) {
      Group {
        if let cover {
          Image(uiImage: cover).resizable().scaledToFit()
            .overlay { Rectangle().strokeBorder(Color(uiColor: .separator), lineWidth: 0.5) }
        } else {
          Image(
            systemName: book.isMedia
              ? (book.documentType == "audio" ? "waveform" : "film") : "doc.richtext"
          ).font(.title2).foregroundStyle(.teal)
        }
      }.frame(width: 44, height: 58).accessibilityHidden(true)
      VStack(alignment: .leading, spacing: 4) {
        Text(book.title).lineLimit(2).foregroundStyle(Color(uiColor: .label))
        if !book.isMedia && book.totalPages > 0 {
          Text("Page \(min(book.totalPages, max(1, book.lastPageIndex + 1))) of \(book.totalPages)")
            .font(.caption).foregroundStyle(Color(uiColor: .secondaryLabel))
        } else {
          Text(book.documentType.uppercased()).font(.caption).foregroundStyle(
            Color(uiColor: .secondaryLabel))
        }
      }
    }.task(id: url) {
      cover = nil
      guard !book.isMedia else { return }
      let image = await Covers.shared.image(url)
      if !Task.isCancelled { cover = image }
    }
  }
}

struct Bookshelf: View {
  @EnvironmentObject var store: Store
  @AppStorage("sortBooksByRecent") private var recent = false
  @State private var current: UUID?
  @State private var opened: UUID?
  @State private var moving: FolderTree.Items?
  @State private var selected = Set<UUID>()
  @State private var selecting = false
  @State private var query = ""
  @State private var naming: Naming?
  @State private var name = ""
  @State private var removing: DocumentFolder?
  @State private var importing = false
  private enum Naming {
    case create
    case folder(UUID)
    case book(UUID)
    var title: String {
      switch self {
      case .create: return "New folder"
      case .folder: return "Rename folder"
      case .book: return "Rename book"
      }
    }
  }
  private func navigate(_ id: UUID?) {
    current = id
    query = ""
    selected.removeAll()
    selecting = false
  }
  private func edit(_ action: Naming, _ value: String = "") {
    name = value
    naming = action
  }
  private func change(_ action: (Database) throws -> Void) {
    store.run {
      guard let db = store.db else { return }
      try action(db)
      try store.refresh()
    }
  }

  var body: some View {
    let tree = FolderTree(store.folders)
    let folder = current.flatMap { tree.folders[$0] }
    let searching = !query.isEmpty
    let folders = store.folders.filter {
      searching ? $0.name.localizedCaseInsensitiveContains(query) : tree.parent($0.id) == current
    }
    let books = store.books.filter {
      searching ? $0.title.localizedCaseInsensitiveContains(query) : tree.location($0) == current
    }.sorted {
      if recent, $0.lastVisited != $1.lastVisited {
        return ($0.lastVisited ?? .distantPast) > ($1.lastVisited ?? .distantPast)
      }
      return $0.title.localizedStandardCompare($1.title) == .orderedAscending
    }
    List {
      if let folder, !selecting {
        Button("Up one level", systemImage: "arrow.up") { navigate(tree.parent(folder.id)) }
      }
      if !selecting && !folders.isEmpty {
        Section("Folders") {
          ForEach(folders) { child in
            Button {
              navigate(child.id)
            } label: {
              Label(searching ? tree.title(child.id) : child.name, systemImage: "folder.fill")
            }
          }
        }
      }
      Section("Books (\(books.count))") {
        if books.isEmpty { Text("No books here").foregroundStyle(.secondary) }
        ForEach(books) { book in
          Button {
            if selecting {
              if !selected.insert(book.id).inserted { selected.remove(book.id) }
            } else {
              store.run { opened = try store.openBook(book) }
            }
          } label: {
            HStack {
              if selecting {
                Image(systemName: selected.contains(book.id) ? "checkmark.circle.fill" : "circle")
              }
              BookRow(book: book)
            }
          }
          .accessibilityIdentifier("book-" + book.title)
          .accessibilityAddTraits(selected.contains(book.id) ? .isSelected : [])
          .swipeActions {
            if !selecting {
              Button("Move") { moving = .books([book.id]) }.tint(.teal)
              Button("Rename") { edit(.book(book.id), book.title) }.tint(.indigo)
            }
          }
        }
      }
    }
    .onAppear {
      store.run { if let db = store.db { store.books = try db.allDocuments() } }
    }
    .navigationTitle(folder?.name ?? "Bookshelf")
    .navigationBarTitleDisplayMode(.inline)
    .searchable(text: $query, prompt: "Search all folders and books")
    .toolbar {
      if selecting {
        Button("Cancel") {
          selecting = false
          selected.removeAll()
        }
      } else {
        Button("Select") { selecting = true }
        Menu {
          Picker("Sort books", selection: $recent) {
            Text("Title").tag(false)
            Text("Recently opened").tag(true)
          }
          Button("New folder") { edit(.create) }
          Button("Import PDF or media") { importing = true }
          if let folder {
            Button("Rename folder") { edit(.folder(folder.id), folder.name) }
            Button("Move folder") { moving = .folder(folder.id) }
            Button("Delete folder", role: .destructive) { removing = folder }
          }
        } label: {
          Label("Folder actions", systemImage: "ellipsis.circle")
        }
      }
    }
    .safeAreaInset(edge: .bottom) {
      if selecting {
        HStack {
          Button("Select visible") { selected.formUnion(books.map(\.id)) }.disabled(books.isEmpty)
          Spacer()
          Button("Move (\(selected.count))") { moving = .books(selected) }
            .buttonStyle(.borderedProminent).disabled(selected.isEmpty)
        }.padding().background(.bar)
      }
    }
    .navigationDestination(
      isPresented: Binding(get: { opened != nil }, set: { if !$0 { opened = nil } })
    ) {
      if let topic = store.topics.first(where: { $0.id == opened }), let db = store.db {
        Reader(topic: topic, db: db)
      }
    }
    .sheet(item: $moving) { items in
      DestinationPicker(items: items) { target in
        guard let db = store.db else { throw DatabaseError.open("Open a library first.") }
        try items.move(to: target, db: db)
        try store.refresh()
        navigate(target)
      }
    }
    .alert(
      naming?.title ?? "",
      isPresented: Binding(get: { naming != nil }, set: { if !$0 { naming = nil } }),
      presenting: naming
    ) { action in
      TextField("Name", text: $name)
      Button("Save") {
        let value = name.trimmingCharacters(in: .whitespacesAndNewlines)
        change { db in
          switch action {
          case .create: try db.insertFolder(DocumentFolder(parentId: current, name: value))
          case .folder(let id): try db.renameFolder(id: id, newName: value)
          case .book(let id): try db.renameDocument(id: id, newTitle: value)
          }
          query = ""
        }
      }.disabled(name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
      Button("Cancel", role: .cancel) {}
    }
    .alert(
      "Delete folder?",
      isPresented: Binding(get: { removing != nil }, set: { if !$0 { removing = nil } }),
      presenting: removing
    ) { item in
      Button("Delete", role: .destructive) {
        let parent = tree.parent(item.id)
        change { db in
          try db.transaction {
            if parent != item.parentId {
              try db.updateFolderParent(folderID: item.id, parentID: parent)
            }
            try db.deleteFolder(id: item.id)
          }
          navigate(parent)
        }
      }
      Button("Cancel", role: .cancel) {}
    } message: { _ in
      Text("Books and subfolders will move up one level. Your files and notes will be kept.")
    }
    .fileImporter(isPresented: $importing, allowedContentTypes: [.pdf, .audio, .movie]) { result in
      store.run {
        let previous = Set(store.books.map(\.id))
        let target = current
        store.load(try result.get(), folder: target) { book in
          if previous.contains(book.id) {
            navigate(tree.location(book))
            store.error = "This book is already in the library. Its folder is unchanged."
          } else {
            navigate(target)
          }
        }
      }
    }
    .disabled(store.busy)
    .overlay { if store.busy { ProgressView("Importing…").padding().background(.regularMaterial) } }
  }
}

private struct DestinationPicker: View {
  @EnvironmentObject var store: Store
  @Environment(\.dismiss) private var dismiss
  let items: FolderTree.Items
  let move: (UUID?) throws -> Void
  @State private var query = ""
  @State private var error: String?
  var body: some View {
    let tree = FolderTree(store.folders)
    NavigationStack {
      List {
        Button("Bookshelf root") { choose(nil) }
        ForEach(store.folders.filter { items.allows($0.id, in: tree) }) { folder in
          let title = tree.title(folder.id)
          if query.isEmpty || title.localizedCaseInsensitiveContains(query) {
            Button(title) { choose(folder.id) }
          }
        }
      }
      .navigationTitle("Move to")
      .searchable(text: $query, prompt: "Find a folder")
      .toolbar { Button("Cancel") { dismiss() } }
      .alert(
        "Could not move", isPresented: Binding(get: { error != nil }, set: { _ in error = nil })
      ) {
        Button("OK") {}
      } message: {
        Text(error ?? "")
      }
    }
  }
  private func choose(_ target: UUID?) {
    do {
      try move(target)
      dismiss()
    } catch { self.error = error.localizedDescription }
  }
}
