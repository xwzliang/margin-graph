import SwiftUI
import UniformTypeIdentifiers

@main
struct MobileApp: App {
  @StateObject private var store = Store()
  var body: some Scene {
    WindowGroup {
      Shelf().environmentObject(store).tint(.teal)
        .task { if store.db == nil { store.start() } }
        .alert(
          "MarginGraph",
          isPresented: Binding(get: { store.error != nil }, set: { if !$0 { store.error = nil } })
        ) {
          Button("OK", role: .cancel) {}
        } message: {
          Text(store.error ?? "")
        }
    }
  }
}

@MainActor final class Store: ObservableObject {
  @Published var libraries: [Library] = []
  @Published var library = Library(id: UUID())
  @Published var db: Database?
  @Published var topics: [Topic] = []
  @Published var folders: [DocumentFolder] = []
  @Published var books: [Document] = []
  @Published var decks: [CardDeck] = []
  @Published var counts: [UUID: Int] = [:]
  @Published var error: String?
  @Published var busy = false
  private var defaults: UserDefaults { .standard }

  func start() {
    #if DEBUG
      if CommandLine.arguments.contains("-isolatedStudyTest") {
        UIView.setAnimationsEnabled(false)
        run {
          let fixture = try Database(inMemory: true)
          db = fixture
          try FileManager.default.createDirectory(
            at: library.root, withIntermediateDirectories: true)
          let sample = try samplePDF()
          if CommandLine.arguments.contains("-sampleTabs") {
            load(sample) { first in
              guard let topic = try fixture.allTopics().first else { return }
              let second = Document(title: "Companion", filePath: "Companion.pdf",
                                    md5: UUID().uuidString, totalPages: 2)
              let annotated = try annotatedSample(sample, in: self.library.root)
              try FileManager.default.copyItem(at: annotated, to: self.library.source(second))
              try fixture.insertDocument(second)
              try fixture.addDocument(to: topic.id, md5: second.md5)
              try fixture.updateTopicLastDocument(id: topic.id, md5: first.md5)
              try self.refresh()
            }
          } else if CommandLine.arguments.contains("-sampleAnnotations") {
            load(try annotatedSample(sample, in: library.root))
          } else if CommandLine.arguments.contains("-sampleReview") {
            load(sample) { book in
              guard let topic = try fixture.allTopics().first else { return }
              let pages = Pages()
              pages.show(book, library: self.library, cards: [], page: 1)
              pages.query = "Active recall"
              pages.find()
              var card = try pages.excerpt(topic: topic.id)
              card.notesText = "Recall the idea before checking your notes."
              card.tags = ["practice"]
              try fixture.insertCard(card)
              try self.refresh()
            }
          } else {
            load(sample)
          }
        }
        return
      }
    #endif
    libraries = (defaults.stringArray(forKey: "libraries") ?? []).compactMap(UUID.init(uuidString:))
      .map(Library.init)
    let current = libraries.first { $0.id.uuidString == defaults.string(forKey: "active") }
    open(current ?? libraries.first ?? library)
  }
  func run(_ action: () throws -> Void) {
    do { try action() } catch { self.error = error.localizedDescription }
  }
  func open(_ next: Library) {
    run { try activate(next, try next.open()) }
  }
  func activate(_ next: Library, _ connection: Database) throws {
    let old = db
    db = connection
    do { try refresh() } catch {
      db = old
      throw error
    }
    library = next
    if !libraries.contains(where: { $0.id == next.id }) { libraries.append(next) }
    defaults.set(libraries.map { $0.id.uuidString }, forKey: "libraries")
    defaults.set(next.id.uuidString, forKey: "active")
  }
  func refresh() throws {
    guard let db else { return }
    let t = try db.allTopics()
    let b = try db.allDocuments()
    let d = try db.allDecks()
    let c = try db.cardCountsByTopic()
    folders = try db.allFolders()
    topics = t
    books = b
    decks = d
    counts = c
  }
  func transfer(_ folder: URL, exporting: Bool) {
    guard let db, !busy else { return }
    let current = library
    busy = true
    Task {
      defer { busy = false }
      do {
        let missing: Int
        let message: String
        if exporting {
          let result = try await Task.detached {
            try withFile(folder) { try current.exportFolder(db: db, into: folder) }
          }.value
          missing = result.1
          message = "Saved " + result.0.lastPathComponent + "."
        } else {
          let next = Library(id: UUID())
          let result = try await Task.detached {
            try withFile(folder) { try next.importFolder(folder) }
          }.value
          defaults.set(
            folder.lastPathComponent + " · " + next.id.uuidString.prefix(4),
            forKey: next.id.uuidString)
          try activate(next, result.0)
          missing = result.1
          message = "Opened a separate local copy."
        }
        self.error =
          message
          + (missing == 0 ? "" : " Unavailable source files or images: " + String(missing) + ".")
      } catch { self.error = error.localizedDescription }
    }
  }

  func load(
    _ url: URL, snapshot: Bool = false, book: Document? = nil, topic: UUID? = nil,
    folder: UUID? = nil, done: @escaping (Document) throws -> Void = { _ in }
  ) {
    guard let db, !busy else { return }
    busy = true
    let current = library
    Task {
      defer { busy = false }
      do {
        if snapshot {
          let next = Library(id: UUID())
          do {
            let connection = try await Task.detached {
              try withFile(url) { try next.open(copy: url) }
            }.value
            self.defaults.set(
              url.deletingPathExtension().lastPathComponent + " · " + next.id.uuidString.prefix(4),
              forKey: next.id.uuidString)
            try activate(next, connection)
          } catch {
            try? FileManager.default.removeItem(at: next.root)
            throw error
          }
        } else {
          let imported = try await Task.detached {
            let scoped = url.startAccessingSecurityScopedResource()
            defer { if scoped { url.stopAccessingSecurityScopedResource() } }
            return try await current.importSource(
              url, db: db, replacing: book, topic: topic, folder: folder)
          }.value
          try refresh()
          try done(imported)
        }
      } catch { self.error = error.localizedDescription }
    }
  }
}

struct Shelf: View {
  @EnvironmentObject var store: Store
  @State private var query = ""
  @State private var picking = false
  private enum Selection {
    case source, snapshot, importFolder, exportFolder
    var types: [UTType] {
      switch self {
      case .source: return [.pdf, .movie, .audio]
      case .snapshot: return [.data]
      default: return [.folder]
      }
    }
  }
  @State private var selection = Selection.source
  @State private var creating: String?
  @State private var name = ""
  @State private var share: SharedFile?
  @State private var path: [UUID] = []
  func matches(_ s: String) -> Bool { query.isEmpty || s.localizedCaseInsensitiveContains(query) }
  var body: some View {
    NavigationStack(path: $path) {
      List {
        if store.topics.isEmpty && query.isEmpty {
          Section {
            ContentUnavailableView(
              "Start a notebook", systemImage: "books.vertical",
              description: Text("Bring in a PDF, audio or video, or start with your own cards."))
            Button("Import PDF or media", systemImage: "doc.badge.plus") {
              selection = .source
              picking = true
            }
            Button("Try a sample PDF") { store.run { store.load(try samplePDF()) } }
          }
        }
        if !query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty, let db = store.db {
          CardMatches(db: db, query: query).id(store.library.id)
        }
        if query.isEmpty {
          NavigationLink {
            Bookshelf()
          } label: {
            Label("Browse folders", systemImage: "folder")
          }
          NavigationLink {
            ReviewLibrary()
          } label: {
            Label("Study schedule", systemImage: "calendar.badge.clock")
          }
        }
        Section("Notebooks") {
          ForEach(store.topics.filter { matches($0.title) }) { topic in
            NavigationLink(value: topic.id) {
              Label {
                VStack(alignment: .leading) {
                  Text(topic.title).font(.headline)
                  let count = store.counts[topic.id, default: 0]
                  Text(count == 1 ? "1 card" : "\(count) cards").font(.caption).foregroundStyle(
                    .secondary)
                }.padding(.vertical, 4)
              } icon: {
                Image(systemName: "book.closed.fill")
              }
            }
          }
        }
        Section("Review decks") {
          ForEach(store.decks.filter { matches($0.title) }) { deck in
            NavigationLink {
              DeckDetail(id: deck.id)
            } label: {
              Label(deck.title, systemImage: "rectangle.stack")
            }
          }
          Button("New deck", systemImage: "plus") { creating = "deck" }
        }
        Section("Bookshelf") {
          ForEach(store.books.filter { matches($0.title) }) { book in
            Button {
              store.run {
                path.append(try store.openBook(book))
              }
            } label: {
              Label(book.title, systemImage: "doc.richtext")
            }
          }
        }
      }
      .navigationTitle("MarginGraph")
      .searchable(text: $query, prompt: "Search library")
      .navigationDestination(for: UUID.self) { id in
        if let topic = store.topics.first(where: { $0.id == id }), let db = store.db {
          Reader(topic: topic, db: db)
        }
      }
      .toolbar {
        ToolbarItem(placement: .topBarLeading) {
          Menu {
            Section("Libraries") {
              ForEach(store.libraries) { lib in
                Button {
                  store.open(lib)
                } label: {
                  Label(
                    lib.name,
                    systemImage: lib.id == store.library.id ? "checkmark" : "books.vertical")
                }
              }
              Button("New library") { creating = "library" }
              Button("Import library folder") {
                selection = .importFolder
                picking = true
              }
              Button("Export library with files") {
                selection = .exportFolder
                picking = true
              }
              Button("Import SQLite snapshot") {
                selection = .snapshot
                picking = true
              }
              Button("Share database snapshot") {
                store.run {
                  let file = try SharedFile("MarginGraph.sqlite")
                  try store.db?.writeSnapshot(to: file.url)
                  share = file
                }
              }
            }
          } label: {
            Label("Libraries", systemImage: "books.vertical")
          }
        }
        ToolbarItem(placement: .primaryAction) {
          Menu {
            Button("Import PDF or media") {
              selection = .source
              picking = true
            }
            Button("New notebook") { creating = "notebook" }
            Button("New deck") { creating = "deck" }
          } label: {
            Label("Add", systemImage: "plus")
          }
        }
      }
      .disabled(store.busy).overlay {
        if store.busy {
          ProgressView("Copying…").padding().background(
            .regularMaterial, in: RoundedRectangle(cornerRadius: 14))
        }
      }
      .sheet(item: $share) { ShareSheet(file: $0) }
      .fileImporter(
        isPresented: $picking, allowedContentTypes: selection.types
      ) {
        result in
        store.run {
          let url = try result.get()
          switch selection {
          case .source, .snapshot: store.load(url, snapshot: selection == .snapshot)
          case .importFolder, .exportFolder:
            store.transfer(url, exporting: selection == .exportFolder)
          }
        }
      }
      .alert(
        "New " + (creating ?? ""),
        isPresented: Binding(
          get: { creating != nil },
          set: {
            if !$0 {
              creating = nil
              name = ""
            }
          }), presenting: creating
      ) { kind in
        TextField("Name", text: $name)
        Button("Create") {
          store.run {
            switch kind {
            case "library":
              let lib = Library(id: UUID())
              UserDefaults.standard.set(name, forKey: lib.id.uuidString)
              store.open(lib)
            case "deck": _ = try store.db?.createDeck(title: name)
            default:
              let t = Topic(title: name)
              try store.db?.insertTopic(t)
              path.append(t.id)
            }
            try store.refresh()
          }
        }.disabled(name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
        Button("Cancel", role: .cancel) {}
      }
    }
  }
}

private struct CardMatches: View {
  let db: Database
  let query: String
  @EnvironmentObject var store: Store
  @State private var cards: [NoteCard] = []
  @State private var error: String?
  @State private var limit = 40

  var body: some View {
    Section("Matching cards") {
      if let error { Text(error).foregroundStyle(.red) }
      ForEach(cards.prefix(limit)) { card in
        if let topic = store.topics.first(where: { $0.id == card.topicId }) {
          NavigationLink {
            Reader(topic: topic, db: db, initialCard: card.id)
          } label: {
            VStack(alignment: .leading, spacing: 4) {
              Text(card.heading).lineLimit(2)
              Text(topic.title).font(.caption).foregroundStyle(.secondary)
            }
          }
        }
      }
      if cards.count > limit { Button("Show more cards") { limit += 40 } }
    }
    .onChange(of: query) { _, _ in
      limit = 40
      cards = []
    }
    .task(id: Request(query: query, limit: limit)) { await search() }
  }

  private struct Request: Equatable {
    let query: String
    let limit: Int
  }

  private func search() async {
    let term = query
    let count = limit + 1
    do {
      try await Task.sleep(for: .milliseconds(200))
      let matches = try await Task.detached(priority: .userInitiated) { [db] in
        try db.searchCards(query: term, limit: count)
      }.value
      try Task.checkCancellation()
      cards = matches
      error = nil
    } catch {
      if !Task.isCancelled { self.error = error.localizedDescription }
    }
  }
}
