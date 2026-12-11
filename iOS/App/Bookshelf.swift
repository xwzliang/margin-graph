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

  struct Items: Identifiable {
    let id = UUID()
    var bookIDs = Set<UUID>()
    var folderIDs = Set<UUID>()
    static func books(_ ids: Set<UUID>) -> Self { Self(bookIDs: ids) }
    static func folder(_ id: UUID) -> Self { Self(folderIDs: [id]) }

    func allows(_ destination: UUID?, in tree: FolderTree) -> Bool {
      guard let destination else { return true }
      guard tree.folders[destination] != nil else { return false }
      // Check original links as well, including malformed legacy cycles.
      var seen = Set<UUID>()
      var cursor: UUID? = destination
      while let current = cursor {
        guard !folderIDs.contains(current), seen.insert(current).inserted else { return false }
        cursor = tree.folders[current]?.parentId
      }
      return true
    }

    func move(to destination: UUID?, db: Database) throws {
      try db.transaction {
        let tree = FolderTree(try db.allFolders())
        guard allows(destination, in: tree) else {
          throw DatabaseError.open("Choose a folder outside this branch.")
        }
        // Search can select a parent and its contents together. Keep the subtree intact.
        for id in folderIDs {
          guard tree.folders[id] != nil else { throw DatabaseError.open("A selected folder was removed.") }
          if folderIDs.isDisjoint(with: tree.ancestors(id).dropLast()) {
            try db.updateFolderParent(folderID: id, parentID: destination)
          }
        }
        for id in bookIDs {
          guard let book = try db.getDocument(id: id) else { throw DatabaseError.open("A selected book was removed.") }
          if let parent = tree.location(book), !folderIDs.isDisjoint(with: tree.ancestors(parent)) { continue }
          try db.updateDocumentFolder(documentID: id, folderID: destination)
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
    let image = page.thumbnail(of: CGSize(width: 340, height: 420), for: .cropBox)
    cache.setObject(image, forKey: url as NSURL)
    return image
  }
}

struct ShelfTitle: View {
  let title: String
  @ScaledMetric(relativeTo: .caption) private var size: CGFloat = 11
  var body: some View {
    Text(title).font(.system(size: size)).lineLimit(2).multilineTextAlignment(.center)
      .frame(maxWidth: .infinity, minHeight: 28, alignment: .top)
  }
}

struct ShelfGrid<Content: View>: View {
  @Environment(\.colorScheme) private var scheme
  @ViewBuilder let content: () -> Content
  var body: some View {
    GeometryReader { geometry in
      // Retain two full columns on compact phones when only the margins need to shrink.
      let margin = min(ShelfLayout.padding, max(8, (geometry.size.width - 320) / 2))
      ScrollView {
        LazyVGrid(columns: ShelfLayout.columns, spacing: ShelfLayout.rowSpacing) {
          content()
        }.padding(.horizontal, margin).padding(.vertical, ShelfLayout.padding)
      }
    }.background(scheme == .dark ? Color(uiColor: .systemBackground) : MarginNoteTheme.shelfBackground)
  }
}

struct ShelfCover: View {
  @EnvironmentObject private var store: Store
  let book: Document?
  var notebookCount: Int? = nil
  @State private var cover: UIImage?
  var body: some View {
    let url = book.map { store.library.source($0) }
    let icon = book?.documentType == "audio" ? "waveform.circle.fill"
      : book?.isMedia == true ? "film.fill" : "book.closed.fill"
    Group {
      if let notebookCount {
        ShelfNotebookCover(thumbnail: cover.map { Image(uiImage: $0) }, cardCount: notebookCount)
      } else {
        RoundedRectangle(cornerRadius: 4).fill(MarginNoteTheme.canvasBackground)
          .frame(height: 180)
          .overlay {
            if let cover {
              Image(uiImage: cover).resizable().scaledToFit().clipShape(RoundedRectangle(cornerRadius: 4))
            } else {
              Image(systemName: icon).font(.system(size: 38)).foregroundStyle(.gray)
            }
          }
          .overlay(alignment: .topLeading) {
            if let book {
              Text(book.documentType.uppercased()).font(.system(size: 8.5, weight: .bold)).foregroundStyle(.white)
                .padding(.horizontal, 5).padding(.vertical, 3)
                .background(book.isMedia ? Color.indigo : MarginNoteTheme.badgePDFRed, in: RoundedRectangle(cornerRadius: 4))
                .padding(6)
            }
          }
          .shadow(color: .black.opacity(0.12), radius: 4, y: 2).accessibilityHidden(true)
          .overlay(alignment: .topTrailing) {
            if let book, let count = store.documentCounts[book.md5], count > 0 {
              Text(String(count)).font(.system(size: 9, weight: .semibold)).foregroundStyle(.white)
                .padding(.horizontal, 5).padding(.vertical, 3)
                .background(MarginNoteTheme.badgeGray.opacity(0.85), in: RoundedRectangle(cornerRadius: 2))
                .padding(5)
            }
          }
      }
    }.accessibilityHidden(true)
      .task(id: url) {
        cover = nil
        guard let url, book?.isMedia == false else { return }
        let image = await Covers.shared.image(url)
        if !Task.isCancelled { cover = image }
      }
  }
}

struct Bookshelf<Libraries: View>: View {
  @EnvironmentObject var store: Store
  @AppStorage("sortBooksByRecent") private var recent = true
  @Binding var current: UUID?
  @State private var opened: UUID?
  @State private var share: SharedFile?
  @State private var moving: FolderTree.Items?
  private struct LibrarySelection: Identifiable {
    let id = UUID()
    let books: [Document]
  }
  @State private var libraryMove: LibrarySelection?
  @State private var selected = Set<UUID>()
  @State private var selectedFolders = Set<UUID>()
  @State private var selecting = false
  @State private var query = ""
  @State private var naming: Naming?
  @State private var name = ""
  @State private var removing: DocumentFolder?
  @Binding var importing: Bool
  let wide: Bool
  @ViewBuilder let libraries: () -> Libraries
  @State private var finding = false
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
  private func check(_ selected: Bool) -> some View {
    Image(systemName: selected ? "checkmark.circle.fill" : "circle")
      .font(.title).foregroundStyle(.teal).background(.background, in: Circle()).padding(5)
  }
  private func navigate(_ id: UUID?) {
    current = id
    query = ""
    selected.removeAll()
    selectedFolders.removeAll()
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

  private var selectionButton: some View {
    Button {
      selecting.toggle()
      selected.removeAll()
      selectedFolders.removeAll()
    } label: {
      Label(selecting ? "Done" : "Select", systemImage: selecting ? "checkmark.circle.fill" : "checkmark.circle")
        .frame(minWidth: wide ? 44 : nil, minHeight: wide ? 44 : nil).contentShape(Rectangle())
    }.accessibilityLabel(selecting ? "Done" : "Select")
  }

  private func actions(_ folder: DocumentFolder?) -> some View {
    Menu {
      Button("Search documents", systemImage: "magnifyingglass") { finding = true }
      if !wide {
        Picker("Sort books", selection: $recent) {
          Text("Title").tag(false)
          Text("Recently opened").tag(true)
        }
      }
      Button("New folder") { edit(.create) }
      Button("Import PDF, EPUB or media") { importing = true }
      if let folder {
        Button("Rename folder") { edit(.folder(folder.id), folder.name) }
        Button("Move folder") { moving = .folder(folder.id) }
        Button("Export Folder to MarginNote Package (.marginpkg)…") {
          store.exportPackage(.folder(folder.id)) { share = $0 }
        }
        Button("Delete folder", role: .destructive) { removing = folder }
      }
    } label: {
      if wide { Image(systemName: "ellipsis.circle").frame(width: 44, height: 44) }
      else { Label("Folder actions", systemImage: "ellipsis.circle") }
    }.accessibilityLabel("Folder actions")
  }

  private func header(_ folder: DocumentFolder?, tree: FolderTree) -> some View {
    HStack(spacing: 12) {
      ViewThatFits(in: .horizontal) {
        headerActions(folder).fixedSize()
        headerActions(folder).labelStyle(.iconOnly).fixedSize()
      }
      Spacer(minLength: 0)
      if let folder {
        Button { navigate(tree.parent(folder.id)) } label: {
          Image(systemName: "chevron.left").frame(width: 44, height: 44).contentShape(Rectangle())
        }.accessibilityLabel("Up one level")
      }
      Menu {
        Button("All Documents") { navigate(nil) }
        ForEach(store.folders) { item in
          Button(tree.title(item.id)) { navigate(item.id) }
        }
      } label: {
        HStack(spacing: 5) {
          Text(folder?.name ?? "All Documents").lineLimit(1)
          Image(systemName: "chevron.down")
        }.frame(minWidth: 44, minHeight: 44)
      }.accessibilityIdentifier("current-" + (folder?.name ?? "Bookshelf"))
      Spacer(minLength: 0)
      Picker("Sort books", selection: $recent) {
        Text("Recent").tag(true)
        Text("Name").tag(false)
      }.pickerStyle(.segmented).frame(width: 130)
      selectionButton.labelStyle(.iconOnly)
      actions(folder)
    }.font(.system(size: 13, weight: .medium)).buttonStyle(.plain)
      .padding(.horizontal, 24).frame(minHeight: 54)
  }

  private func headerActions(_ folder: DocumentFolder?) -> some View {
    HStack(spacing: 12) {
      Button("Import", systemImage: "square.and.arrow.down") { importing = true }
        .foregroundStyle(.teal)
      Button(folder == nil ? "New Folder" : "New Subfolder", systemImage: "folder.badge.plus") { edit(.create) }
      libraries()
    }.buttonStyle(.bordered).controlSize(.small)
  }

  var body: some View {
    let tree = FolderTree(store.folders)
    let folder = current.flatMap { tree.folders[$0] }
    let locations = store.books.compactMap(tree.location) + store.folders.compactMap { tree.parent($0.id) }
    let counts = Dictionary(locations.map { ($0, 1) }, uniquingKeysWith: +)
    let total = selected.count + selectedFolders.count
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
    VStack(spacing: 0) {
      if wide {
        header(folder, tree: tree)
        Divider()
      }
      if finding {
        HStack {
          Image(systemName: "magnifyingglass")
          TextField("Search all folders and books", text: $query)
          Button("Cancel") { query = ""; finding = false }
        }.padding(.horizontal, 24).frame(minHeight: 44)
      }
      if let folder, !selecting && !wide {
        Button("Up one level", systemImage: "arrow.up") { navigate(tree.parent(folder.id)) }
          .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading).padding(.horizontal)
      }
      ShelfGrid {
        ForEach(folders) { child in
          VStack(spacing: 4) {
            Button {
              if selecting {
                if !selectedFolders.insert(child.id).inserted { selectedFolders.remove(child.id) }
              } else { navigate(child.id) }
            } label: {
              VStack(spacing: 6) {
                ShelfFolderCover(itemCount: counts[child.id, default: 0])
                  .environment(\.colorScheme, .light)
                  .overlay(alignment: .bottomTrailing) {
                    if selecting { check(selectedFolders.contains(child.id)) }
                  }
                ShelfTitle(title: searching ? tree.title(child.id) : child.name)
              }.contentShape(Rectangle())
            }.buttonStyle(.plain).accessibilityIdentifier("folder-" + child.name)
              .accessibilityAddTraits(selectedFolders.contains(child.id) ? .isSelected : [])
            if !selecting {
              Menu {
                Button("Move") { moving = .folder(child.id) }
                Button("Rename") { edit(.folder(child.id), child.name) }
                Button("Export to MarginNote Package (.marginpkg)…") {
                  store.exportPackage(.folder(child.id)) { share = $0 }
                }
                Button("Delete folder", role: .destructive) { removing = child }
              } label: {
                Image(systemName: "ellipsis").frame(width: 44, height: 44)
              }.accessibilityLabel("Actions for folder " + child.name)
                .frame(maxWidth: .infinity, alignment: .trailing)
            }
          }
        }
        ForEach(books) { book in
          VStack(spacing: 4) {
            Button {
              if selecting {
                if !selected.insert(book.id).inserted { selected.remove(book.id) }
              } else {
                store.run { opened = try store.openBook(book) }
              }
            } label: {
              VStack(spacing: 6) {
                ShelfCover(book: book).overlay(alignment: .bottomTrailing) {
                  if selecting { check(selected.contains(book.id)) }
                }
                ShelfTitle(title: book.title)
              }.contentShape(Rectangle())
            }.buttonStyle(.plain).accessibilityIdentifier("book-" + book.title)
              .accessibilityAddTraits(selected.contains(book.id) ? .isSelected : [])
            HStack {
              if !book.isMedia && book.totalPages > 0 {
                let page = min(book.totalPages, max(1, book.lastPageIndex + 1))
                VStack(alignment: .leading, spacing: 3) {
                  Text("Page \(page) of \(book.totalPages)")
                  ProgressView(value: Double(page), total: Double(book.totalPages))
                }
              } else { Text(book.documentType.uppercased()) }
              Spacer(minLength: 0)
              if !selecting {
                Menu {
                  Button("Move") { moving = .books([book.id]) }
                  Button("Move to Library…", systemImage: "externaldrive") {
                    libraryMove = LibrarySelection(books: [book])
                  }
                  Button("Rename") { edit(.book(book.id), book.title) }
                  Button("Export to MarginNote Package (.marginpkg)…") {
                    store.exportPackage(.document(book.id)) { share = $0 }
                  }
                } label: {
                  Image(systemName: "ellipsis").font(.body).frame(width: 44, height: 44)
                }.accessibilityLabel("Actions for " + book.title)
              }
            }.font(.caption).foregroundStyle(.secondary)
          }
        }
      }.overlay {
        if books.isEmpty && folders.isEmpty {
          ContentUnavailableView {
            Label(searching ? "No matches" : "No books here", systemImage: "books.vertical")
          } actions: {
            if !searching && !selecting {
              Button("Import PDF, EPUB or media") { importing = true }
              if current == nil && store.books.isEmpty {
                Button("Try a sample PDF") { store.run { store.load(try samplePDF()) } }
              }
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
    .toolbar {
      if !wide {
        selectionButton
        actions(folder)
      }
    }
    .safeAreaInset(edge: .bottom) {
      if selecting {
        HStack {
          Button("Select visible") {
            selected.formUnion(books.map(\.id))
            selectedFolders.formUnion(folders.map(\.id))
          }.disabled(books.isEmpty && folders.isEmpty)
          Spacer()
          Menu {
            Button("Move to Library…", systemImage: "externaldrive") {
              libraryMove = LibrarySelection(books: store.books.filter { selected.contains($0.id) })
            }.disabled(selected.isEmpty || !selectedFolders.isEmpty)
          } label: {
            Image(systemName: "ellipsis.circle").frame(width: 44, height: 44)
          }.accessibilityLabel("Selection actions")
          Button("Move (\(total))") { moving = .init(bookIDs: selected, folderIDs: selectedFolders) }
            .buttonStyle(.borderedProminent).disabled(total == 0)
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
    .sheet(item: $share) { ShareSheet(file: $0) }
    .sheet(item: $libraryMove) { selection in
      LibraryMoveSheet(books: selection.books) {
        selected.removeAll()
        selectedFolders.removeAll()
        selecting = false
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
    .fileImporter(isPresented: $importing, allowedContentTypes: MobileEBook.importTypes) { result in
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
