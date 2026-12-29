import AVFoundation
import PDFKit
import SwiftUI

extension Store {
  func openBook(_ book: Document) throws -> UUID {
    guard let db else { throw DatabaseError.open("Open a library first.") }
    let liveTopics = try db.allTopics()
    let topic: Topic
    if let existing = try db.preferredTopic(for: book, topics: liveTopics) {
      topic = existing
    } else {
      topic = Topic(title: book.title, bookMD5List: [book.md5])
      try db.insertTopic(topic)
    }
    try db.updateTopicLastDocument(id: topic.id, md5: book.md5)
    try refreshOpenedTopic(topic.id)
    return topic.id
  }

  // An ordinary visit only changes this notebook's remembered tab.
  func refreshOpenedTopic(_ id: UUID) throws {
    guard let topic = try db?.getTopic(id: id) else { throw ReferenceStudyError.cannotOpenNotebook }
    if let index = topics.firstIndex(where: { $0.id == id }) {
      if topics[index] != topic { topics[index] = topic }
    } else {
      topics.append(topic)
    }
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

  func counts(books: [Document]) -> [UUID: Int] {
    let parents = books.compactMap(location) + folders.keys.compactMap(parent)
    return Dictionary(parents.map { ($0, 1) }, uniquingKeysWith: +)
  }

  func parent(_ id: UUID) -> UUID? { parents[id] }
  func location(_ book: Document) -> UUID? { book.folderId.flatMap { folders[$0]?.id } }
  func ancestors(_ id: UUID) -> [UUID] {
    var path = [id]
    while let last = path.last, let next = parents[last] { path.append(next) }
    return path.reversed()
  }
  var orderedFolders: [DocumentFolder] {
    let children = Dictionary(grouping: folders.values) { parent($0.id) }
    var result: [DocumentFolder] = []
    var stack: [UUID?] = [nil]
    while let id = stack.popLast() {
      if let id, let item = folders[id] { result.append(item) }
      let items = children[id, default: []].sorted { $0.name.localizedStandardCompare($1.name) == .orderedDescending }
      stack.append(contentsOf: items.map { $0.id })
    }
    return result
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

    func studyBooks(from books: [Document], in tree: FolderTree) -> [Document] {
      // Explicit books open first. Each remaining book belongs to at most one
      // branch, even when both the folder and an ancestor have been selected.
      let direct = books.filter { bookIDs.contains($0.id) }
      guard !folderIDs.isEmpty else { return direct }
      return direct + books.filter { book in
        guard !bookIDs.contains(book.id), let folder = tree.location(book) else { return false }
        return !folderIDs.isDisjoint(with: tree.ancestors(folder))
      }
    }

    func locations(books: [Document], tree: FolderTree) -> Set<UUID?> {
      var result = Set(folderIDs.map(tree.parent))
      for book in books where bookIDs.contains(book.id) { result.insert(tree.location(book)) }
      return result
    }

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

// Freeze the explicit selection shown at confirmation. Study includes descendants,
// but deleting a folder only promotes its remaining contents.
struct ShelfDeletion: Sendable {
  let books: [Document]
  let folders: [DocumentFolder]
  let hidden: Int
  let batch: Bool

  init(books: [Document] = [], folders: [DocumentFolder] = [], hidden: Int = 0, batch: Bool = false) {
    self.books = books
    self.folders = folders
    self.hidden = hidden
    self.batch = batch
  }

  var action: String {
    let count = books.count + folders.count
    return batch ? "Delete \(count) Item\(count == 1 ? "" : "s")" : "Delete"
  }
  var title: String {
    if batch { return action + "?" }
    return books.isEmpty ? "Delete folder?" : "Delete Document?"
  }
  var message: String {
    var lines = [String]()
    if hidden > 0 {
      lines.append(hidden == 1 ? "1 selected item is hidden by search." : "\(hidden) selected items are hidden by search.")
    }
    if let book = books.first {
      let name = books.count == 1 ? "“\(book.title)”" : "\(books.count) documents"
      lines.append("This removes \(name) from this library, including associated notes and bookmarks. Empty notebooks may also be removed. Source files are kept.")
    }
    if let folder = folders.first {
      let name = folders.count == 1 ? "“\(folder.name)”" : "\(folders.count) folders"
      lines.append("Deleting \(name) moves remaining books and subfolders to the nearest surviving parent.")
    }
    lines.append("This cannot be undone.")
    return lines.joined(separator: "\n\n")
  }

  func apply(to db: Database, current: UUID?) throws -> UUID? {
    try db.transaction(immediate: true) {
      let tree = FolderTree(try db.allFolders())
      guard folders.allSatisfy({ tree.folders[$0.id]?.name == $0.name && tree.folders[$0.id]?.parentId == $0.parentId }) else {
        throw DatabaseError.open("A selected folder changed or was removed. Check your selection and try again.")
      }
      let removed = Set(folders.map(\.id))
      var destination = current
      while let id = destination, removed.contains(id) { destination = tree.parent(id) }
      try DocumentLibraryMove.deleteShelfBooks(books, from: db)
      // Repair a broken edge before promoting children. Do this before any
      // deletion, as deleteFolder itself can change another selected parent.
      for folder in tree.folders.values where tree.parent(folder.id) != folder.parentId {
        guard removed.contains(folder.id) || folder.parentId.map(removed.contains) == true else { continue }
        try db.updateFolderParent(folderID: folder.id, parentID: tree.parent(folder.id))
      }
      for folder in folders { try db.deleteFolder(id: folder.id) }
      return destination
    }
  }
}

actor Covers {
  static let shared = Covers()
  private let cache = NSCache<NSURL, UIImage>()

  init() {
    cache.countLimit = 80
    cache.totalCostLimit = 32 * 1024 * 1024
  }

  func image(_ url: URL, video: Bool) async -> UIImage? {
    guard !Task.isCancelled else { return nil }
    if let image = cache.object(forKey: url as NSURL) { return image }
    let size = CGSize(width: 340, height: 420)
    let image: UIImage
    if video {
      let generator = AVAssetImageGenerator(asset: AVURLAsset(url: url))
      generator.appliesPreferredTrackTransform = true
      generator.maximumSize = size
      // Use the Mac's one-second poster where possible, including for
      // variable-frame-rate footage. Very short clips may only have frame 0.
      var poster: CGImage?
      for time in [CMTime(seconds: 1, preferredTimescale: 600), .zero] {
        guard !Task.isCancelled else { return nil }
        if let frame = try? await generator.image(at: time) {
          poster = frame.image
          break
        }
      }
      guard let poster else { return nil }
      image = UIImage(cgImage: poster)
    } else {
      guard let pdf = PDFDocument(url: url), let page = pdf.page(at: 0) else { return nil }
      let box: PDFDisplayBox = page.bounds(for: .cropBox).isEmpty ? .mediaBox : .cropBox
      image = page.thumbnail(of: size, for: box)
    }
    guard !Task.isCancelled else { return nil }
    if let bitmap = image.cgImage {
      cache.setObject(image, forKey: url as NSURL, cost: bitmap.bytesPerRow * bitmap.height)
    }
    return image
  }
}

struct ShelfGrid<Content: View>: View {
  @Environment(\.colorScheme) private var scheme
  var topPadding = ShelfLayout.padding
  var footerInset: CGFloat = 0
  var list = false
  var emptyShelf: EmptyDocumentShelf?
  @ViewBuilder let content: () -> Content
  var body: some View {
    GeometryReader { geometry in
      // Retain two full columns on compact phones when only the margins need to shrink.
      let margin = min(ShelfLayout.padding, max(8, (geometry.size.width - 320) / 2))
      ScrollView {
        if let emptyShelf {
          emptyShelf.padding(.horizontal, margin).padding(.vertical, 8)
        } else if list {
          LazyVStack(spacing: 0) {
            content()
          }.padding(.horizontal, 24)
        } else {
          LazyVGrid(columns: ShelfLayout.columns, spacing: ShelfLayout.rowSpacing - footerInset) {
            content()
          }.padding(.horizontal, margin).padding(.top, topPadding).padding(.bottom, ShelfLayout.padding - footerInset)
        }
      }.modifier(PullToSync())
    }.background(MarginNoteTheme.shelfBackground)
  }
}

struct ShelfCover: View {
  @EnvironmentObject private var store: Store
  let book: Document?
  var notebookCount: Int? = nil
  @State private var loaded: (url: URL, image: UIImage)?

  var body: some View {
    let source = book.flatMap { $0.documentType == "audio" ? nil : store.library.source($0) }
    let thumbnail = loaded.flatMap { $0.url == source ? Image(uiImage: $0.image) : nil }
    ZStack {
      if let notebookCount {
        ShelfNotebookCover(thumbnail: thumbnail, cardCount: notebookCount)
      } else if let book {
        ShelfDocumentCover(title: book.title, format: DocumentFormatStyle(book.documentType),
                           cardCount: store.documentCounts[book.md5, default: 0], thumbnail: thumbnail,
                           progress: ReadingProgress(book))
      }
    }
    .accessibilityHidden(true)
    .task(id: source) {
      guard loaded?.url != source else { return }
      loaded = nil
      guard let source, let image = await Covers.shared.image(source, video: book?.documentType == "video"),
            !Task.isCancelled else { return }
      loaded = (source, image)
    }
  }
}

struct Bookshelf: View {
  @EnvironmentObject var store: Store
  @Environment(\.marginCloud) private var cloud
  @AppStorage("sortBooksByRecent") private var recent = true
  @AppStorage("documentShelfListMode") private var list = false
  @Binding var current: UUID?
  @State private var share: SharedFile?
  @Binding var shelfMenu: ShelfMenuRequest?
  @Environment(\.colorScheme) private var scheme
  @Environment(\.accessibilityReduceMotion) private var reduceMotion
  private struct LibrarySelection: Identifiable {
    let id = UUID()
    let books: [Document]
  }
  @State private var libraryMove: LibrarySelection?
  @State private var studySelection: LibrarySelection?
  @State private var importingHighlights: Document?
  @State private var pendingStudy: UUID?
  @State private var selected = Set<UUID>()
  @State private var selectedFolders = Set<UUID>()
  @State private var selecting = false
  @State private var query = ""
  @State private var naming: ShelfNameRequest?
  @State private var removing: ShelfDeletion?
  let importBook: () -> Void
  @Binding var importedBook: UUID?
  @Binding var newPDFs: NewPDFs?
  let wide: Bool
  let short: Bool
  let manageLibraries: () -> Void
  let openTopic: (_ id: UUID, _ study: Bool) -> Void
  @Binding var finding: Bool
  @FocusState private var searchFocused: Bool
  @State private var dropTargeted = false
  private func navigate(_ id: UUID?) {
    current = id
    query = ""
    selected.removeAll()
    selectedFolders.removeAll()
    selecting = false
  }
  private func createFolder() {
    let parent = store.folders.first { $0.id == current }
    naming = .create(parent: parent, folderCount: store.folders.count)
  }

  private func change(_ action: (Database) throws -> Void) {
    store.run {
      guard let db = store.db else { return }
      try action(db)
      try store.refresh()
    }
  }

  private func toggleSelection() {
    selecting.toggle()
    selected.removeAll()
    selectedFolders.removeAll()
  }

  private func syncedItemIDs(in request: ShelfDeletion) -> [CloudID] {
    guard let cloud else { return [] }
    let syncedBooks = request.books.map(CloudID.book).filter { cloud.isSynced($0) }
    let syncedFolders = request.folders.map { CloudID(.folder, $0.id) }.filter { cloud.isSynced($0) }
    return syncedBooks + syncedFolders
  }

  private func deleteMessage(for request: ShelfDeletion) -> String {
    let syncedCount = syncedItemIDs(in: request).count
    guard syncedCount > 0 else { return request.message }
    let service = cloud?.serviceName ?? "the cloud"
    let totalCount = request.books.count + request.folders.count
    let subject: String
    if syncedCount == 1 && totalCount == 1 {
      if let book = request.books.first {
        subject = "“\(book.title)” is synced with \(service)."
      } else if let folder = request.folders.first {
        subject = "“\(folder.name)” is synced with \(service). Remaining items inside will move to the nearest surviving parent."
      } else {
        subject = "This item is synced with \(service)."
      }
    } else if request.folders.isEmpty {
      subject = "\(syncedCount == 1 ? "1 selected document is" : "\(syncedCount) selected documents are") synced with \(service)."
    } else if request.books.isEmpty {
      subject = "\(syncedCount == 1 ? "1 selected folder is" : "\(syncedCount) selected folders are") synced with \(service)."
    } else {
      subject = "\(syncedCount == 1 ? "1 selected item is" : "\(syncedCount) selected items are") synced with \(service)."
    }
    return "\(subject)\n\nDelete Locally Only removes it from this device and stops syncing it here. Delete Locally and from Cloud removes it from this device and \(service)."
  }

  private func confirmRemoval(_ request: ShelfDeletion, alsoDeleteFromCloud: Bool = false) {
    guard let db = store.db, !store.busy else { return }
    let folder = current
    let syncedIDs = syncedItemIDs(in: request)
    store.busy = true
    store.deletingShelfItems = true
    Task {
      defer {
        store.deletingShelfItems = false
        store.busy = false
      }
      do {
        let destination = try await Task.detached(priority: .userInitiated) {
          try request.apply(to: db, current: folder)
        }.value
        guard store.db === db else { return }
        if !syncedIDs.isEmpty {
          await cloud?.finishLocalDelete(syncedIDs, alsoDeleteFromCloud: alsoDeleteFromCloud)
        }
        try store.refresh()
        if request.batch || destination != folder {
          navigate(destination)
        }
      } catch {
        store.error = error.localizedDescription
      }
    }
  }

  private func open(_ book: Document) {
    store.run {
      let id = try store.openBook(book)
      openTopic(id, false)
    }
  }

  private func present(_ target: ShelfMenuRequest.Target, moving: Bool = false) {
    let items: FolderTree.Items
    switch target {
    case .book(let id): items = .books([id])
    case .folder(let id): items = .folder(id)
    case .selection: items = FolderTree.Items(bookIDs: selected, folderIDs: selectedFolders)
    case .tools, .browse: items = current.map(FolderTree.Items.folder) ?? FolderTree.Items()
    }
    shelfMenu = ShelfMenuRequest(target: target, moving: moving, current: current, items: items) { action in
      let books = store.books.filter { items.bookIDs.contains($0.id) }
      let folders = store.folders.filter { items.folderIDs.contains($0.id) }
      guard books.count == items.bookIDs.count, folders.count == items.folderIDs.count else {
        store.error = "The shelf changed. Select the items again."
        return
      }
      switch action {
      case .study:
        studySelection = LibrarySelection(books: items.studyBooks(from: store.books, in: FolderTree(store.folders)))
      case .library: libraryMove = LibrarySelection(books: books)
      case .rename:
        if let folder = folders.first { naming = .folder(folder) }
        else if let book = books.first { naming = .document(book) }
      case .delete: removing = ShelfDeletion(books: books, folders: folders)
      case .highlights: importingHighlights = books.first
      case .export:
        if let folder = folders.first { store.exportPackage(.folder(folder.id)) { share = $0 } }
        else if let book = books.first { store.exportPackage(.document(book.id)) { share = $0 } }
      case .move(let destination):
        store.run {
          guard let db = store.db else { throw DatabaseError.open("Open a library first.") }
          try items.move(to: destination, db: db)
          try store.refresh()
          if target == .tools { navigate(destination) }
          else if selecting { toggleSelection() }
        }
      case .navigate(let id): navigate(id)
      case .create: createFolder()
      case .search: finding = true
      case .importBook: importBook()
      }
    }
  }

  @ViewBuilder private func bookContext(_ book: Document) -> some View {
    Button("Open", systemImage: "book") { open(book) }
    Divider()
    if !book.isMedia {
      Button("Import PDF Highlights…", systemImage: "highlighter") { importingHighlights = book }
    }
    Button("Export to MarginNote Package (.marginpkg)…", systemImage: "square.and.arrow.up") {
      store.exportPackage(.document(book.id)) { share = $0 }
    }
    Divider()
    Button("Rename", systemImage: "pencil") { naming = .document(book) }
    Button("Add to Study…", systemImage: "book.fill") { studySelection = LibrarySelection(books: [book]) }
    Button("Move to…", systemImage: "folder") { present(.book(book.id), moving: true) }
    Button("Move to Library…", systemImage: "externaldrive") { libraryMove = LibrarySelection(books: [book]) }
    Divider()
    Button("Delete", systemImage: "trash", role: .destructive) { removing = ShelfDeletion(books: [book]) }
  }

  private func finishStudySelection() {
    guard let pendingStudy else { return }
    self.pendingStudy = nil
    if selecting { toggleSelection() }
    openTopic(pendingStudy, true)
  }

  private func selectionBar(_ items: FolderTree.Items, books: [Document], hidden: Int, allSelected: Bool,
                            canSelect: Bool, toggleAll: @escaping () -> Void, compact: Bool) -> some View {
    let count = items.bookIDs.count + items.folderIDs.count
    let shape = RoundedRectangle(cornerRadius: 10)
    return HStack(spacing: compact ? 4 : 16) {
      if wide {
        Text("\(count) Selected").fontWeight(.semibold)
      } else {
        Button(allSelected ? "Deselect All" : "Select All", action: toggleAll)
          .lineLimit(1).minimumScaleFactor(0.85)
          .frame(minWidth: 44, minHeight: 44).disabled(!canSelect)
      }
      Divider().frame(height: 18)
      Button {
        studySelection = LibrarySelection(books: books)
      } label: {
        HStack(spacing: 5) {
          Image(systemName: "book.fill").font(.system(size: 12))
          if !compact { Text("Add to Study…") }
        }.frame(minWidth: 44, minHeight: 44).contentShape(Rectangle())
      }
      .accessibilityLabel("Add to Study…")
      .foregroundStyle(books.isEmpty ? Color.secondary : Color.accentColor)
      .disabled(books.isEmpty)
      if let cloud {
        Divider().frame(height: 18)
        Button {
          let docIDs = store.books
            .filter { items.bookIDs.contains($0.id) }
            .map(CloudID.book)
          let folderIDs = items.folderIDs.map { CloudID(.folder, $0) }
          cloud.quickSyncMany(docIDs + folderIDs)
          toggleSelection()
        } label: {
          HStack(spacing: 5) {
            Image(systemName: "icloud.and.arrow.up").font(.system(size: 12))
            if !compact { Text("Sync to Cloud") }
          }.frame(minWidth: 44, minHeight: 44).contentShape(Rectangle())
        }
        .accessibilityLabel("Sync to Cloud")
        .foregroundStyle(count == 0 ? Color.secondary : Color.accentColor)
        .disabled(count == 0)
      }
      Divider().frame(height: 18)
      Button { present(.selection) } label: {
        HStack(spacing: 5) {
          Image(systemName: "folder").font(.system(size: 12))
          if !compact { Text("Move to…").fixedSize() }
          Image(systemName: "chevron.up").font(.system(size: 8, weight: .semibold))
        }
        .fixedSize()
        .padding(.horizontal, 8).padding(.vertical, 4)
        .background(Color.secondary.opacity(shelfMenu?.target == .selection ? 0.16 : 0.08), in: RoundedRectangle(cornerRadius: 6))
        .frame(minWidth: 44, minHeight: 44).contentShape(Rectangle())
      }.fixedSize().accessibilityLabel("Move to…").disabled(count == 0)
        .shelfAnchor(shelfMenu?.target == .selection)
      Divider().frame(height: 18)
      Button(role: .destructive) {
        let documents = store.books.filter { items.bookIDs.contains($0.id) }
        let folders = store.folders.filter { items.folderIDs.contains($0.id) }
        guard documents.count + folders.count == count else {
          store.error = "The selection changed. Select the items again."
          return
        }
        removing = ShelfDeletion(books: documents, folders: folders, hidden: hidden, batch: true)
      } label: {
        HStack(spacing: 5) {
          Image(systemName: "trash").font(.system(size: 12))
          if !compact { Text("Delete") }
        }.frame(minWidth: 44, minHeight: 44).contentShape(Rectangle())
      }.foregroundStyle(count == 0 ? Color.secondary : Color.red)
        .accessibilityLabel("Delete").disabled(count == 0)
      Divider().frame(height: 18)
      Button(action: toggleSelection) {
        HStack(spacing: 4) {
          Image(systemName: "xmark").font(.system(size: 10, weight: .bold))
          if !compact { Text("Cancel") }
        }.frame(minWidth: 44, minHeight: 44).contentShape(Rectangle())
      }.foregroundStyle(.secondary).accessibilityLabel("Cancel selection")
    }
    .buttonStyle(.plain).font(.system(size: 12.5, weight: .medium))
    .padding(.horizontal, compact ? 8 : 20)
    .background((scheme == .dark ? Color(uiColor: .secondarySystemBackground) : Color(white: 0.98)).opacity(0.96), in: shape)
    .background(.ultraThinMaterial, in: shape)
    .overlay(shape.stroke(Color.black.opacity(0.1), lineWidth: 0.75).allowsHitTesting(false))
    .shadow(color: .black.opacity(0.18), radius: 8, y: 3)
  }

  private var actions: some View {
    Button { present(.tools) } label: {
      if wide { Image(systemName: "ellipsis.circle").frame(width: 44, height: 44) }
      else { Label("Folder actions", systemImage: "ellipsis.circle") }
    }.accessibilityLabel("Folder actions").shelfAnchor(shelfMenu?.target == .tools)
  }

  private func folderPicker(_ folder: DocumentFolder?) -> some View {
    Button { present(.browse) } label: {
      HStack(spacing: 5) {
        Image(systemName: folder == nil ? "folder" : "folder.fill")
          .font(.system(size: 12)).foregroundStyle(folder == nil ? Color.primary : .accentColor)
        Text(folder?.name ?? "Folder: All Documents").lineLimit(1).minimumScaleFactor(0.85)
          .truncationMode(.middle).layoutPriority(1)
        if folder == nil { Image(systemName: "chevron.down").font(.system(size: 8, weight: .semibold)) }
      }
      .padding(.horizontal, 10).padding(.vertical, 5)
      .background(Color.secondary.opacity(folder == nil ? 0.1 : 0.06), in: RoundedRectangle(cornerRadius: 6))
      .frame(minWidth: 44, minHeight: 44).contentShape(Rectangle())
    }
    .accessibilityIdentifier("current-" + (folder?.name ?? "Bookshelf"))
    .shelfAnchor(shelfMenu?.target == .browse)
  }

  private enum ShelfPath { case full, compact, current }

  private func folderPath(_ folder: DocumentFolder?, tree: FolderTree, path: ShelfPath) -> some View {
    HStack(spacing: path == .full ? 8 : 4) {
      if let folder {
        let parent = tree.parent(folder.id)
        Button { navigate(parent) } label: {
          HStack(spacing: 4) {
            Image(systemName: "chevron.left").font(.system(size: 11, weight: .bold))
            if path == .full { Text(parent.flatMap { tree.folders[$0]?.name } ?? "All Documents") }
          }.padding(.horizontal, 8).padding(.vertical, 4)
            .background(Color.secondary.opacity(0.08), in: RoundedRectangle(cornerRadius: 6))
            .frame(minWidth: 44, minHeight: 44).contentShape(Rectangle())
        }.accessibilityLabel("Up one level").foregroundStyle(Color.accentColor)
        if path != .current {
          Button { navigate(nil) } label: {
            Text("All Documents").frame(minHeight: 44)
          }.foregroundStyle(Color.accentColor)
          ForEach(tree.ancestors(folder.id).dropLast(), id: \.self) { id in
            Text("/").foregroundStyle(.secondary)
            Button { navigate(id) } label: {
              Text(tree.folders[id]?.name ?? "").frame(minWidth: 44, minHeight: 44)
            }.accessibilityIdentifier("ancestor-" + id.uuidString).foregroundStyle(Color.accentColor)
          }
          Text("/").foregroundStyle(.secondary)
        }
      }
      folderPicker(folder)
        .layoutPriority(1)
      if folder != nil { actions }
    }
  }

  private func headerButton(_ action: ShelfHeaderLabel.Action, icons: Bool, perform: @escaping () -> Void) -> some View {
    Button(action: perform) {
      ShelfHeaderLabel(action: action, iconOnly: icons)
        .frame(minWidth: 44, minHeight: 44).contentShape(Rectangle())
    }.accessibilityLabel(action.title)
  }

  private func header(_ folder: DocumentFolder?, tree: FolderTree,
                      allSelected: Bool, canSelect: Bool, toggleAll: @escaping () -> Void) -> some View {
    func row(path: ShelfPath, icons: Bool = false) -> some View {
      HStack(spacing: icons ? 6 : path == .compact ? 8 : 12) {
        headerButton(.importDocument, icons: icons, perform: importBook)
        headerButton(.newFolder(nested: folder != nil), icons: icons) { createFolder() }
        headerButton(.manageLibraries, icons: icons, perform: manageLibraries)
          .accessibilityIdentifier("shelf.manageLibraries")
        CloudToolbarButton()
        Spacer(minLength: 0)
        folderPath(folder, tree: tree, path: path)
          .fixedSize(horizontal: !icons, vertical: true)
        Spacer(minLength: 0)
        ShelfTrailingControls(
          sortLabel: "Sort books",
          kind: "document",
          recent: $recent,
          list: $list,
          selecting: selecting,
          iconOnly: icons,
          onToggleSelecting: toggleSelection,
          allSelected: allSelected,
          canSelectAll: canSelect,
          onToggleSelectAll: toggleAll
        )
      }
    }
    return ViewThatFits(in: .horizontal) {
      if folder != nil {
        row(path: .full)
        row(path: .compact)
      }
      row(path: .current)
      row(path: .current, icons: true)
    }
    .font(.system(size: 13, weight: .medium)).buttonStyle(.plain)
    .padding(.horizontal, 24).frame(minHeight: ShelfLayout.toolbarHeight)
  }

  var body: some View {
    let tree = FolderTree(store.folders)
    let folder = current.flatMap { tree.folders[$0] }
    let counts = tree.counts(books: store.books)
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
    let canSelect = !books.isEmpty || !folders.isEmpty
    let allSelected = canSelect
      && books.allSatisfy { selected.contains($0.id) } && folders.allSatisfy { selectedFolders.contains($0.id) }
    let toggleAll = {
      if allSelected {
        selected.subtract(books.map(\.id))
        selectedFolders.subtract(folders.map(\.id))
      } else {
        selected.formUnion(books.map(\.id))
        selectedFolders.formUnion(folders.map(\.id))
      }
    }
    VStack(spacing: 0) {
      if wide || finding {
        VStack(spacing: 0) {
          if wide {
            header(folder, tree: tree, allSelected: allSelected, canSelect: canSelect, toggleAll: toggleAll)
          }
          ZStack {
            if finding {
              ShelfSearchBar(
                text: $query,
                placeholder: "Search all folders and books",
                focus: $searchFocused,
                onClose: { finding = false }
              )
              .padding(.horizontal, wide ? 24 : 16)
              .padding(.top, wide ? 0 : 8)
              .padding(.bottom, 8)
              .transition(reduceMotion ? .opacity : .opacity.combined(with: .move(edge: .top)))
            }
          }
          .allowsHitTesting(finding)
        }
        .background(MarginNoteTheme.headerBarBackground)
        .motionAnimation(MotionTokens.micro, value: finding, reduceMotionFallback: MotionTokens.reduceMotionCrossfade)
        .onChange(of: finding) { _, active in
          if !active {
            query = ""
            searchFocused = false
          }
        }
        Divider()
      }
      if let folder, !selecting && !wide {
        Button("Up one level", systemImage: "arrow.up") { navigate(tree.parent(folder.id)) }
          .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading).padding(.horizontal)
      }
      ShelfGrid(topPadding: short && selecting ? 8 : ShelfLayout.padding, footerInset: ShelfLayout.footerExtraHeight,
                list: list,
                emptyShelf: canSelect ? nil : EmptyDocumentShelf(
                  folderName: folder?.name, hasParent: folder.flatMap { tree.parent($0.id) } != nil,
                  searching: searching, onImport: importBook, onCreate: createFolder,
                  onBack: { navigate(folder.flatMap { tree.parent($0.id) }) },
                  onSample: current == nil && store.books.isEmpty ? { store.run { store.load(try samplePDF()) } } : nil
                )) {
        ForEach(folders) { child in
          if list {
            let count = counts[child.id, default: 0]
            let detail = count == 1 ? "1 item" : "\(count) items"
            HStack(spacing: 4) {
              Button {
                if selecting {
                  if !selectedFolders.insert(child.id).inserted { selectedFolders.remove(child.id) }
                } else { navigate(child.id) }
              } label: {
                HStack(spacing: 12) {
                  if selecting {
                    Image(systemName: selectedFolders.contains(child.id) ? "checkmark.circle.fill" : "circle")
                      .foregroundStyle(selectedFolders.contains(child.id) ? Color.accentColor : Color.secondary)
                  }
                  Image(systemName: "folder.fill").foregroundStyle(Color.accentColor)
                  Text(verbatim: searching ? tree.title(child.id) : child.name)
                    .lineLimit(2).multilineTextAlignment(.leading)
                  Spacer()
                  Text(verbatim: detail).font(.caption).monospacedDigit().foregroundStyle(.secondary).fixedSize()
                }.frame(minHeight: 44).contentShape(Rectangle())
              }.buttonStyle(.plain).accessibilityIdentifier("folder-" + child.name)
                .accessibilityAddTraits(selectedFolders.contains(child.id) ? .isSelected : [])
              if !selecting {
                CloudItemButton(id: .init(.folder, child.id), title: child.name)
                Button { present(.folder(child.id)) } label: {
                  Image(systemName: "ellipsis").frame(width: 44, height: 44).contentShape(Rectangle())
                }.buttonStyle(.plain).accessibilityLabel("Actions for folder " + child.name)
                  .shelfAnchor(shelfMenu?.target == .folder(child.id))
              }
            }.font(.system(size: 13)).overlay(alignment: .bottom) { Divider() }
          } else {
            VStack(spacing: 0) {
              Button {
                if selecting {
                  if !selectedFolders.insert(child.id).inserted { selectedFolders.remove(child.id) }
                } else { navigate(child.id) }
              } label: {
                VStack(spacing: 6) {
                  ShelfFolderCover(itemCount: counts[child.id, default: 0])
                    .shelfSelection(enabled: selecting, selected: selectedFolders.contains(child.id), cornerRadius: 6)
                  ShelfTitle(title: searching ? tree.title(child.id) : child.name, folder: true)
                }.contentShape(Rectangle())
              }.buttonStyle(.plain).accessibilityIdentifier("folder-" + child.name)
                .accessibilityAddTraits(selectedFolders.contains(child.id) ? .isSelected : [])
              ShelfFooter(active: shelfMenu?.target == .folder(child.id), label: "Actions for folder " + child.name,
                          action: { present(.folder(child.id)) }, selecting: selecting,
                          cloudID: .init(.folder, child.id), cloudTitle: child.name) { Spacer() }
            }.frame(width: ShelfLayout.coverWidth)
          }
        }
        ForEach(books) { book in
          if list {
            let cards = store.documentCounts[book.md5, default: 0]
            let progress = ReadingProgress(book)?.label
            let detail = [book.documentType.uppercased(), progress, cards > 0 ? "\(cards) card\(cards == 1 ? "" : "s")" : nil].compactMap { $0 }.joined(separator: " · ")
            HStack(spacing: 4) {
              Button {
                if selecting {
                  if !selected.insert(book.id).inserted { selected.remove(book.id) }
                } else { open(book) }
              } label: {
                HStack(spacing: 12) {
                  if selecting {
                    Image(systemName: selected.contains(book.id) ? "checkmark.circle.fill" : "circle")
                      .foregroundStyle(selected.contains(book.id) ? Color.accentColor : Color.secondary)
                  }
                  Image(systemName: book.isMedia ? "play.rectangle" : "doc.text").foregroundStyle(.secondary)
                  Text(verbatim: book.title).lineLimit(2).multilineTextAlignment(.leading)
                  Spacer()
                  Text(verbatim: detail).font(.caption).monospacedDigit().foregroundStyle(.secondary).fixedSize()
                }.frame(minHeight: 44).contentShape(Rectangle())
              }.buttonStyle(.plain).accessibilityIdentifier("book-" + book.title)
                .accessibilityValue(progress ?? "")
                .accessibilityAddTraits(selected.contains(book.id) ? .isSelected : [])
                .contextMenu { if !selecting { bookContext(book) } }.menuOrder(.fixed)
              if !selecting {
                CloudItemButton(id: .book(book), title: book.title)
                Button { present(.book(book.id)) } label: {
                  Image(systemName: "ellipsis").frame(width: 44, height: 44).contentShape(Rectangle())
                }.buttonStyle(.plain).accessibilityLabel("Actions for " + book.title)
                  .shelfAnchor(shelfMenu?.target == .book(book.id))
              }
            }.font(.system(size: 13)).overlay(alignment: .bottom) { Divider() }
          } else {
            VStack(spacing: 0) {
              Button {
                if selecting {
                  if !selected.insert(book.id).inserted { selected.remove(book.id) }
                } else { open(book) }
              } label: {
                VStack(spacing: 6) {
                  ShelfCover(book: book)
                    .shelfSelection(enabled: selecting, selected: selected.contains(book.id), cornerRadius: 4)
                  ShelfTitle(title: book.title)
                }.contentShape(Rectangle())
              }.buttonStyle(.plain).accessibilityIdentifier("book-" + book.title)
                .accessibilityValue(ReadingProgress(book)?.label ?? "")
                .accessibilityAddTraits(selected.contains(book.id) ? .isSelected : [])
                .contextMenu {
                  if !selecting { bookContext(book) }
                }
                .menuOrder(.fixed)
              ShelfFooter(active: shelfMenu?.target == .book(book.id), label: "Actions for " + book.title,
                          action: { present(.book(book.id)) }, selecting: selecting,
                          cloudID: .book(book), cloudTitle: book.title) {
                if book.isMedia || book.totalPages <= 0 {
                  Text(book.documentType.uppercased()).foregroundStyle(.secondary)
                    .frame(width: 53, alignment: .leading)
                } else {
                  Spacer()
                }
              }
            }.frame(width: ShelfLayout.coverWidth)
          }
        }
      }
    }
    .onAppear {
      store.run {
        if let db = store.db {
          let updated = try db.allDocuments()
          if updated != store.books { store.books = updated }
        }
      }
    }
    .contentShape(Rectangle())
    .overlay(ShelfDropOutline(targeted: dropTargeted))
    .onDrop(of: ShelfDrop.types, isTargeted: $dropTargeted) { providers in
      store.dropBooks(providers, folder: current) { id, added in
        newPDFs = NewPDFs(library: store.library.id, added: added)
        if !selecting { importedBook = id }
      }
    }
    .navigationTitle(folder?.name ?? "Bookshelf")
    .navigationBarTitleDisplayMode(.inline)
    .toolbar {
      if !wide {
        Button(selecting ? "Done" : "Select", systemImage: selecting ? "checkmark.circle.fill" : "checkmark.circle",
               action: toggleSelection)
        CloudToolbarButton()
        actions
      }
    }
    .safeAreaInset(edge: .bottom, spacing: 0) {
      if selecting && (total > 0 || !wide) {
        let items = FolderTree.Items(bookIDs: selected, folderIDs: selectedFolders)
        let studyBooks = items.studyBooks(from: store.books, in: tree)
        let hidden = selected.subtracting(books.map(\.id)).count + selectedFolders.subtracting(folders.map(\.id)).count
        ViewThatFits(in: .horizontal) {
          selectionBar(items, books: studyBooks, hidden: hidden, allSelected: allSelected, canSelect: canSelect,
                       toggleAll: toggleAll, compact: false).fixedSize()
          selectionBar(items, books: studyBooks, hidden: hidden, allSelected: allSelected, canSelect: canSelect,
                       toggleAll: toggleAll, compact: true)
        }
        .padding(.horizontal, 8).padding(.bottom, short ? 0 : (wide ? 20 : 6))
      }
    }
    .preference(key: LibraryCommandsSuspended.self, value: selecting)
    .sheet(item: $share) { ShareSheet(file: $0) }
    .sheet(item: $importingHighlights, onDismiss: finishStudySelection) { book in
      if let db = store.db {
        PDFImportSheet(url: store.library.source(book), book: book, db: db) { id in
          guard store.db === db else { return }
          store.run {
            try store.refresh()
            pendingStudy = id
          }
        }
      }
    }
    .sheet(item: $studySelection, onDismiss: finishStudySelection) { selection in
      AddToStudyNotebookSheet(topics: store.topics, selectedDocuments: selection.books) { target, title in
        studySelection = nil
        change { db in
          pendingStudy = try db.addShelfBooks(selection.books, to: target, newTitle: title).id
        }
      } onCancel: {
        studySelection = nil
      }
    }
    .fullScreenCover(item: $libraryMove) { selection in
      LibraryMoveSheet(books: selection.books) {
        selected.removeAll()
        selectedFolders.removeAll()
        selecting = false
      }
    }
    .fullScreenCover(item: $naming) { request in
      ShelfNameSheet(request) { value in
        change { db in
          switch request {
          case .create(let parent, _): try db.insertFolder(DocumentFolder(parentId: parent?.id, name: value))
          case .folder(let folder): try db.renameFolder(id: folder.id, newName: value)
          case .document(let book): try db.renameDocument(id: book.id, newTitle: value)
          }
          query = ""
        }
      }
    }
    .alert(
      removing?.title ?? "",
      isPresented: Binding(get: { removing != nil }, set: { if !$0 { removing = nil } }),
      presenting: removing
    ) { request in
      if !syncedItemIDs(in: request).isEmpty {
        Button("Delete Locally Only", role: .destructive) {
          confirmRemoval(request, alsoDeleteFromCloud: false)
        }
        Button("Delete Locally and from Cloud", role: .destructive) {
          confirmRemoval(request, alsoDeleteFromCloud: true)
        }
        Button("Cancel", role: .cancel) {}
      } else {
        Button(request.action, role: .destructive) { confirmRemoval(request) }
        Button("Cancel", role: .cancel) {}
      }
    } message: { request in
      Text(deleteMessage(for: request))
    }
    .onChange(of: importedBook) { _, id in
      guard let id, let book = store.books.first(where: { $0.id == id }) else { return }
      navigate(tree.location(book))
      importedBook = nil
    }

  }
}

struct ShelfMenuRequest {
  enum Target: Equatable {
    case book(UUID), folder(UUID), selection, browse, tools
  }
  enum Action {
    case study, library, rename, delete, highlights, export
    case move(UUID?), navigate(UUID?), search, create, importBook
  }
  let target: Target
  let moving: Bool
  let current: UUID?
  let items: FolderTree.Items
  let perform: (Action) -> Void
}

private extension View {
  func shelfAnchor(_ active: Bool) -> some View {
    anchorPreference(key: ShelfMenuAnchor.self, value: .bounds) { active ? $0 : nil }
  }
}

// Render above the entire shelf so outside taps on the sidebar, tab strip or
// navigation bar only dismiss the card. Resolve the anchor after each resize.
struct ShelfActionPanel: View {
  @EnvironmentObject private var store: Store
  @AppStorage("sortBooksByRecent") private var recent = true
  let request: ShelfMenuRequest
  let anchor: Anchor<CGRect>?
  let close: () -> Void
  private enum Page { case main, move, browse }
  @State private var page = Page.main
  @State private var filter = ""

  var body: some View {
    let tree = FolderTree(store.folders)
    GeometryReader { geometry in
      let size = geometry.size
      let wide = size.width >= Shelf.sidebarThreshold
      // A compact navigation bar item may be hosted outside the SwiftUI
      // hierarchy. Keep its fallback attached to the trailing header tools.
      let fallback = CGRect(x: size.width - 96, y: 0, width: 44, height: 44)
      let button = anchor.map { geometry[$0] } ?? fallback
      // Keep the ellipsis visible when a list grows. In short landscape
      // windows use the whole viewport so the keyboard leaves room to scroll.
      let room = max(button.minY, size.height - button.maxY) - 22
      let limit = max(0, size.height - 32)
      InWindowPopoverContainer(anchorFrame: button, containerWidth: size.width, containerHeight: size.height,
                               popoverWidth: width, shelfStyle: true, onDismiss: close) {
        // The bubble reserves 12 points at either edge and 8 for its arrow.
        MenuScroll(availableHeight: room >= 220 ? min(room, limit) : limit, identifier: "shelf.actions") {
          VStack(alignment: .leading, spacing: 0) {
            switch page {
            case .main: main(tree, wide: wide)
            case .move: destinations(tree, moving: true)
            case .browse: destinations(tree, moving: false)
            }
          }
          .padding(6)
          .buttonStyle(.plain)
        }
        .id(page)
      }
    }
  }

  private var width: CGFloat {
    switch request.target {
    case .folder: ShelfMenuLayout.folderWidth
    case .browse, .tools: 260
    default: ShelfMenuLayout.documentWidth
    }
  }

  private var divider: some View { Divider().padding(.vertical, 2) }

  private func choose(_ action: ShelfMenuRequest.Action) {
    close()
    request.perform(action)
  }

  private func row(_ title: String, _ icon: String, submenu: Bool = false,
                   perform: @escaping () -> Void) -> some View {
    Button(action: perform) { ShelfMenuLabel(title: title, icon: icon, submenu: submenu) }
  }

  @ViewBuilder private func main(_ tree: FolderTree, wide: Bool) -> some View {
    if request.moving {
      destinations(tree, moving: true)
    } else {
      primary(tree, wide: wide)
    }
  }

  @ViewBuilder private func primary(_ tree: FolderTree, wide: Bool) -> some View {
    switch request.target {
    case .book(let id):
      let book = store.books.first { $0.id == id }
      ShelfItemActions(folder: false, canStudy: true, study: { choose(.study) },
                       move: { page = .move }, library: { choose(.library) }, rename: { choose(.rename) },
                       highlights: book?.isMedia == false ? { choose(.highlights) } : nil,
                       export: { choose(.export) }, delete: { choose(.delete) })
    case .folder:
      let populated = !request.items.studyBooks(from: store.books, in: tree).isEmpty
      ShelfItemActions(folder: true, canStudy: populated, study: { choose(.study) },
                       move: { page = .move }, library: nil, rename: { choose(.rename) },
                       highlights: nil, export: { choose(.export) }, delete: { choose(.delete) })
    case .selection:
      destinations(tree, moving: true)
    case .browse:
      destinations(tree, moving: false)
    case .tools:
      if request.current != nil {
        row("Export Folder to MarginNote Package (.marginpkg)…", "square.and.arrow.up") { choose(.export) }
        row("Rename Folder…", "pencil") { choose(.rename) }
        row("Move to…", "folder", submenu: true) { page = .move }
        Button(role: .destructive) { choose(.delete) } label: {
          ShelfMenuLabel(title: "Delete Folder", icon: "trash", tint: .red, textColor: .red)
        }
        divider
      }
      row("Folders…", "folder", submenu: true) { page = .browse }
      utilities
      if !wide {
        divider
        row("Recently opened", recent ? "checkmark" : "clock") { recent = true; close() }
        row("Title", recent ? "textformat" : "checkmark") { recent = false; close() }
      }
    }
  }

  @ViewBuilder private var utilities: some View {
    row(request.current == nil ? "New Folder…" : "New Subfolder…", "folder.badge.plus") { choose(.create) }
    row("Search documents", "magnifyingglass") { choose(.search) }
    row("Import PDF, ebook or media", "square.and.arrow.down") { choose(.importBook) }
  }

  @ViewBuilder private func destinations(_ tree: FolderTree, moving: Bool) -> some View {
    let folders = tree.orderedFolders
    let current = moving ? request.items.locations(books: store.books, tree: tree) : [request.current]
    let counts = moving ? [:] : tree.counts(books: store.books)
    if page != .main {
      row(moving ? "Move to" : "Folders", "chevron.left") {
        filter = ""
        page = .main
      }.accessibilityLabel(moving ? "Back from Move to" : "Back from Folders")
      divider
    }
    if folders.count > 4 {
      TextField("Find a folder", text: $filter).textFieldStyle(.roundedBorder)
        .autocorrectionDisabled().frame(minHeight: 44).padding(.horizontal, 6)
    }
    destination(nil, tree: tree, moving: moving, checked: current == [nil], count: nil)
    if !folders.isEmpty { divider }
    ForEach(folders) { item in
      if (!moving || request.items.allows(item.id, in: tree))
          && (filter.isEmpty || tree.title(item.id).localizedCaseInsensitiveContains(filter)) {
        destination(item, tree: tree, moving: moving, checked: current == [item.id], count: counts[item.id, default: 0])
      }
    }
    if request.target == .selection && !request.items.bookIDs.isEmpty && request.items.folderIDs.isEmpty {
      divider
      row("Move to Library…", "externaldrive") { choose(.library) }
    }
    if request.target == .browse && request.current == nil {
      divider
      utilities
    }
  }

  private func destination(_ folder: DocumentFolder?, tree: FolderTree, moving: Bool, checked: Bool, count: Int?) -> some View {
    let depth = folder.map { tree.ancestors($0.id).count - 1 } ?? 0
    let title = folder.map { tree.title($0.id) } ?? "All Documents (Root)"
    let disabled = moving && checked
    return Button {
      choose(moving ? .move(folder?.id) : .navigate(folder?.id))
    } label: {
      HStack(spacing: 8) {
        Image(systemName: folder == nil ? "tray" : "folder")
          .foregroundStyle(disabled ? .secondary : Color.accentColor).frame(width: 16)
        Text(verbatim: filter.isEmpty ? (depth > 0 ? "↳ " : "") + (folder?.name ?? title) : title)
          .padding(.leading, filter.isEmpty ? CGFloat(min(depth, 5)) * 8 : 0)
          .lineLimit(2).truncationMode(.middle).multilineTextAlignment(.leading)
        Spacer(minLength: 0)
        if !moving, let count {
          Text("(\(count))").foregroundStyle(.secondary)
        }
        if checked { Image(systemName: "checkmark").font(.system(size: 10, weight: .semibold)) }
      }
      .font(.system(size: 12, weight: disabled ? .regular : .medium))
      .foregroundStyle(disabled ? .secondary : .primary)
      .padding(.horizontal, 10).frame(minHeight: 44).contentShape(Rectangle())
    }
    .accessibilityLabel(Text(verbatim: title))
    .accessibilityAddTraits(checked ? .isSelected : [])
    .disabled(disabled)
  }
}
