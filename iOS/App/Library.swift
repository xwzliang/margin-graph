import AVFoundation
import BackgroundTasks
import Combine
import PDFKit
import SwiftUI
import UniformTypeIdentifiers

// Match the visible Mac buttons while retaining the full touch area.
// The schedule preview belongs to the same accessible button as its grade.
struct ShelfButtonStyle: ButtonStyle {
  enum Kind { case standard, small, prominent, link }
  static let blue = MarginNoteTheme.Toolbar.selection
  var kind: Kind = .standard
  var interval: String?
  var compact = false
  var accent = Self.blue
  @Environment(\.isEnabled) private var enabled
  @Environment(\.colorScheme) private var scheme
  @ScaledMetric(relativeTo: .body) private var size: CGFloat = 13
  @ScaledMetric(relativeTo: .caption) private var caption: CGFloat = 11

  func makeBody(configuration: Configuration) -> some View {
    let prominent = kind == .prominent
    let large = prominent && interval == nil && !compact
    let fill = scheme == .dark ? Color(white: 0.32) : .white
    VStack(spacing: 3) {
      configuration.label
        .font(.system(size: kind == .small ? caption : size, weight: large ? .medium : .regular))
        .foregroundStyle(prominent ? Color.white : kind == .link ? (scheme == .dark ? .blue : accent) : .primary)
        .padding(.horizontal, kind == .link ? 0 : 8)
        .padding(.vertical, large ? 6 : 2)
        .frame(maxWidth: interval == nil ? nil : .infinity, minHeight: interval == nil ? nil : 28)
        .background(prominent ? accent : kind == .link ? .clear : fill,
                    in: RoundedRectangle(cornerRadius: large ? 6 : 5))
        .shadow(color: kind == .standard || kind == .small ? .black.opacity(0.18) : .clear, radius: 1, y: 0.5)
      if let interval {
        Text(interval).font(.system(size: caption)).foregroundStyle(.secondary)
      }
    }
    .frame(minWidth: 44, maxWidth: interval == nil ? nil : .infinity, minHeight: 44)
    .contentShape(Rectangle())
    .opacity(!enabled ? 0.45 : configuration.isPressed ? 0.65 : 1)
    .hoverEffect(.highlight)
  }
}

struct NotebookWindow: Hashable, Codable {
  // Each request gets its own scene, even for the same page.
  private(set) var id = UUID()
  let library: UUID
  let topic: UUID
  let document: UUID?
  let page: Int?
}

@main
struct MobileApp: App {
  @StateObject private var store = Store.shared
  @Environment(\.scenePhase) private var phase

  var body: some Scene {
    WindowGroup { root(nil).modifier(CloudPresentation(controller: store.cloud)) }
      .backgroundTask(.appRefresh(Store.refreshID)) { await store.backgroundRefresh() }
      .onChange(of: phase) { _, next in
        if next == .background { store.finishSync() }
      }
    WindowGroup("Study", for: NotebookWindow.self) { request in
      root(request.wrappedValue).modifier(CloudPresentation(controller: store.cloud))
    }
  }

  private func root(_ window: NotebookWindow?) -> some View {
    Shelf(window: window).environmentObject(store)
      .persistentSystemOverlays(.hidden)
      .task {
        PomodoroManager.shared.startObservingSystemLifecycle()
        if store.db == nil { store.start() }
        #if DEBUG
        if LibraryStorage.current.isolated, window == nil {
          do {
            if CommandLine.arguments.contains("-sampleThoughtIntent") {
              let capture = CaptureThoughtIntent()
              capture.thought = "Record a tidal observation"
              _ = try await capture.perform()
              let search = SearchLibraryIntent()
              search.query = "tidal observation"
              _ = try await search.perform()
            } else if CommandLine.arguments.contains("-sampleDueIntent") {
              _ = try await OpenDueIntent().perform()
            }
          } catch { store.error = error.localizedDescription }
        }
        #endif
      }
      .task(id: "\(store.db.map { ObjectIdentifier($0) }.debugDescription)-\(store.busy)-\(phase)-\(store.library.name)") {
        guard phase == .active, !store.busy else { return }
        store.attachCloud()
        await store.cloud.monitor()
      }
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

@MainActor final class Store: ObservableObject {
  static let shared = Store()
  @Published var shortcut: ShelfShortcut?
  @Published var capturedThought: UUID?
  static let refreshID = "com.broliang.MarginGraph.refresh"
  let cloud = CloudController()

  func attachCloud() {
    let primary = catalog.isEmpty || catalog.first?.id == library.id || defaultLibraryID == library.id
    cloud.attach(database: db, libraryName: library.name, media: library.media,
                 policy: .mobile(primary: primary), image: { _ in nil }) { [weak self] file, topics in
      guard let self else { return }
      self.run { try self.refresh() }
      for id in topics { self.notebookChanges.send((id, ObjectIdentifier(self))) }
      Task {
        do {
          if let file, !self.bibliographies.contains(file) {
            try await self.bibliographies.open(file)
          } else if let current = self.bibliographies.file {
            try await self.bibliographies.open(current.url)
          }
        } catch { self.error = error.localizedDescription }
      }
    }
  }

  private func scheduleRefresh() {
    guard !isolated, cloud.boundSpace != nil else { return }
    let request = BGAppRefreshTaskRequest(identifier: Self.refreshID)
    request.earliestBeginDate = Date(timeIntervalSinceNow: 15 * 60)
    // A denied background refresh must not prevent normal foreground sync.
    try? BGTaskScheduler.shared.submit(request)
  }

  func backgroundRefresh() async {
    guard !isolated, !busy, UIApplication.shared.isProtectedDataAvailable else { return }
    if db == nil { start() }
    attachCloud()
    scheduleRefresh()
    await cloud.automation.run()
  }

  func finishSync() {
    guard !isolated, cloud.boundSpace != nil else { return }
    scheduleRefresh()
    guard !busy else { return }
    let attempt = Task {
      // Give readers a chance to flush the last scroll position first.
      await Task.yield()
      while cloud.busy {
        do { try await Task.sleep(for: .milliseconds(200)) } catch { return }
      }
      guard !busy, !Task.isCancelled else { return }
      await cloud.automation.run()
    }
    let app = UIApplication.shared
    let token = app.beginBackgroundTask(withName: "Sync reading changes") { attempt.cancel() }
    Task {
      await attempt.value
      if token != .invalid { app.endBackgroundTask(token) }
    }
  }

  let notebookChanges = PassthroughSubject<(topic: UUID, source: ObjectIdentifier), Never>()
  // Readers own their pages through sheets, navigation pushes and window
  // suspension. Weak references protect unsaved drafts without retaining a reader.
  private struct ReaderRegistration {
    weak var pages: Pages?
    let topic: UUID
  }
  private var readers: [ReaderRegistration] = []
  var hasReaders: Bool { readers.contains { $0.pages != nil } }

  func registerReader(_ pages: Pages, topic: UUID) {
    readers.removeAll { $0.pages == nil || $0.pages === pages }
    readers.append(ReaderRegistration(pages: pages, topic: topic))
  }

  func removeNotebooks(_ request: NotebookRemoval) throws {
    guard !busy, let db else { throw NotebookShelfError.changed }
    readers.removeAll { $0.pages == nil }
    let open = Set(readers.map(\.topic))
    guard open.isDisjoint(with: request.topics.map(\.id)) else { throw NotebookShelfError.openReader }
    try request.apply(to: db)
    try refresh()
  }

  let bibliographies: Bibliographies
  let literatureFolder = LiteratureFolder()
  // The catalog owns every local library, including ones removed from the
  // switcher. Their directories and aliases stay intact for restoration.
  @Published private var catalog: [Library] = []
  @Published private var removedIDs: Set<UUID> = []
  @Published private var recentIDs: [UUID] = []
  @Published var library = Library(id: UUID())
  @Published var db: Database?
  @Published var topics: [Topic] = []
  @Published var folders: [DocumentFolder] = []
  @Published var books: [Document] = []
  @Published var decks: [CardDeck] = []
  @Published var documentCounts: [String: Int] = [:]
  @Published var counts: [UUID: Int] = [:]
  @Published var error: String?
  @Published var busy = false
  @Published var deletingShelfItems = false
  @Published var exportingPackage = false
  private let defaults: UserDefaults
  private let isolated = LibraryStorage.current.isolated
  // Keep the UI fixture transient. Hosted catalog tests use independent
  // preference suites to exercise reopening a store in the same process.
  private var persistsCatalog: Bool {
    !isolated || (defaults !== LibraryStorage.current.defaults && defaults !== UserDefaults.standard)
  }
  @Published private(set) var defaultLibraryID: UUID?

  init(defaults: UserDefaults = LibraryStorage.current.defaults, bibliographies: Bibliographies? = nil) {
    self.bibliographies = bibliographies ?? Bibliographies()
    self.defaults = defaults
    guard persistsCatalog else { return }
    func ids(_ key: String) -> [UUID] {
      var seen = Set<UUID>()
      return (defaults.stringArray(forKey: key) ?? []).compactMap(UUID.init(uuidString:)).filter { seen.insert($0).inserted }
    }
    let registered = ids("libraries")
    catalog = registered.map(Library.init)
    removedIDs = Set(ids("removedLibraries")).intersection(registered.dropFirst())
    defaultLibraryID = defaults.string(forKey: "defaultLibrary").flatMap(UUID.init(uuidString:))
    let known = Set(registered).subtracting(removedIDs)
    recentIDs = Array(ids("recentLibraries").filter(known.contains).prefix(RecentLibraries.limit))
    // Older installations stored only the last successful open.
    if let last = defaults.string(forKey: "active").flatMap(UUID.init(uuidString:)), known.contains(last) {
      recentIDs = RecentLibraries.recording(last, in: recentIDs)
    }
  }

  var libraries: [Library] { catalog.filter { !removedIDs.contains($0.id) } }
  var removedLibraries: [Library] { catalog.filter { removedIDs.contains($0.id) } }
  var recentLibraries: [Library] {
    recentIDs.compactMap { id in catalog.first { $0.id == id && !removedIDs.contains(id) } }
  }

  var defaultLibrary: Library? { libraries.first { $0.id == defaultLibraryID } }

  var startupLibrary: Library {
    let last = defaults.string(forKey: "active")
    return defaultLibrary ?? libraries.first { $0.id.uuidString == last } ?? libraries.first ?? library
  }

  func setDefaultLibrary(_ id: UUID?) {
    guard id == nil || libraries.contains(where: { $0.id == id }) else { return }
    defaultLibraryID = id
    guard persistsCatalog else { return }
    defaults.set(id?.uuidString, forKey: "defaultLibrary")
  }

  func canRemove(_ item: Library) -> Bool {
    // The first library is created at startup and serves as the built-in fallback.
    catalog.first?.id != item.id && libraries.contains { $0.id == item.id }
  }

  func fallbackForRemoval(of item: Library) -> Library? {
    guard item.id == library.id else { return nil }
    return defaultLibrary.flatMap { $0.id == item.id ? nil : $0 } ?? catalog.first
  }

  func removeFromList(_ item: Library) throws {
    guard !busy, canRemove(item), let builtIn = catalog.first else { return }
    if let fallback = fallbackForRemoval(of: item) {
      // Open the replacement successfully before changing any registration.
      guard FileManager.default.fileExists(atPath: fallback.database.path) else {
        throw DatabaseError.open("The fallback library is unavailable. Choose another default and try again.")
      }
      try activate(fallback, fallback.open())
    }
    if defaultLibraryID == item.id { setDefaultLibrary(builtIn.id) }
    removedIDs.insert(item.id)
    recentIDs.removeAll { $0 == item.id }
    saveCatalog()
  }

  func restoreToList(_ item: Library) {
    guard !busy, removedIDs.remove(item.id) != nil else { return }
    saveCatalog()
  }

  private func saveCatalog() {
    guard persistsCatalog else { return }
    defaults.set(catalog.map { $0.id.uuidString }, forKey: "libraries")
    defaults.set(removedIDs.map(\.uuidString), forKey: "removedLibraries")
    defaults.set(recentIDs.map(\.uuidString), forKey: "recentLibraries")
    if db != nil { defaults.set(library.id.uuidString, forKey: "active") }
  }

  func renameLibrary(_ item: Library, alias: String) {
    objectWillChange.send()
    item.alias = alias
  }

  func start() {
    #if DEBUG
      if isolated {
        UIView.setAnimationsEnabled(false)
        run {
          try LibraryStorage.current.preparation.get()
          let fixture = try Database(inMemory: true)
          db = fixture
          try FileManager.default.createDirectory(
            at: library.root, withIntermediateDirectories: true)
          #if targetEnvironment(simulator)
          if CommandLine.arguments.contains("-preferStudySnapshot") {
            // Only the isolated test runner reads a locally supplied copy.
            let input = URL.documentsDirectory.appending(path: "LargeStudy")
            if FileManager.default.fileExists(atPath: input.path) {
              let db = try library.open(copy: input.appending(path: "book.sqlite"))
              let counts = try db.cardCountsByDocument()
              let candidates = try db.allDocuments().filter {
                $0.totalPages >= 400 && counts[$0.md5, default: 0] >= 500
              }
              let pdf = input.appending(path: "book.pdf")
              guard candidates.count == 1, let book = candidates.first,
                    PDFDocument(url: pdf)?.pageCount == book.totalPages else {
                throw DatabaseError.open("Expected one matching long PDF with at least 500 cards.")
              }
              try Library.copyFile(pdf, to: library.source(book))
              try activate(library, db)
              books = [book]
              return
            }
          }
          #endif
          if CommandLine.arguments.contains("-emptyShelf") { try refresh(); return }
          if CommandLine.arguments.contains("-sampleNativeRecovery") || CommandLine.arguments.contains("-samplePackagedEPUB") {
            Task {
              do {
                if CommandLine.arguments.contains("-samplePackagedEPUB") {
                  let package = try sampleMarginNote(in: library.root, document: sampleEPUB(in: library.root))
                  let pending = try await PendingMarginNote(package, into: library, db: fixture)
                  _ = try pending.apply(db: fixture, choices: [:])
                } else {
                  _ = try await sampleNativeRecovery(in: library, db: fixture)
                }
                try refresh()
              } catch { self.error = error.localizedDescription }
            }
            return
          }
          if CommandLine.arguments.contains("-sampleLegacySnapshot") {
            let snapshot = try sampleLegacySnapshot(in: library)
            if CommandLine.arguments.contains("-existingLibrary") {
              try Library.copyFile(snapshot, to: library.database)
              try activate(library, library.open())
            } else {
              try activate(library, library.open(copy: snapshot))
            }
            return
          }
          if let flag = CommandLine.arguments.first(where: { ["-sampleMarkdown", "-sampleTextBook"].contains($0) }) {
            load(try sampleTextBook(flag == "-sampleMarkdown" ? .markdown : .text, in: library.root))
            return
          }
          if CommandLine.arguments.contains("-sampleVideo"),
             let encoded = ProcessInfo.processInfo.environment["MG_TEST_VIDEO"], let bytes = Data(base64Encoded: encoded) {
            let url = library.root.appending(path: "Color bars.mp4")
            try bytes.write(to: url)
            load(url)
            return
          }
          if CommandLine.arguments.contains("-sampleMedia") {
            let url = library.root.appending(path: "Field recording.wav")
            let format = AVAudioFormat(standardFormatWithSampleRate: 8000, channels: 1)!
            let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 8000)!
            buffer.frameLength = buffer.frameCapacity
            buffer.floatChannelData![0].update(repeating: 0, count: 8000)
            do {
              let file = try AVAudioFile(forWriting: url, settings: format.settings)
              for _ in 0..<36 { try file.write(from: buffer) }
            }
            if CommandLine.arguments.contains("-sampleCaptions") {
              let vtt = """
              WEBVTT

              00:00.000 --> 00:05.000
              River measurements

              00:05.000 --> 00:09.000
              A gradient points uphill

              00:10.000 --> 00:15.000
              Follow the river downstream
              """
              try vtt.write(to: url.deletingPathExtension().appendingPathExtension("vtt"), atomically: true, encoding: .utf8)
            }
            load(url) { recording in
              let many = CommandLine.arguments.contains("-manyTabs")
              guard many || CommandLine.arguments.contains("-sampleTabs"),
                    let topic = try fixture.allTopics().first else { return }
              let sample = try samplePDF()
              for number in 1...(many ? 12 : 1) {
                let title = number == 1 ? "Tide survey" : "Coastal measurements and field observations — volume \(number)"
                let book = Document(title: title, filePath: title + ".pdf", md5: UUID().uuidString, totalPages: 2)
                try FileManager.default.copyItem(at: sample, to: self.library.source(book))
                try fixture.insertDocument(book)
                try fixture.addDocument(to: topic.id, md5: book.md5)
              }
              try fixture.updateTopicLastDocument(id: topic.id, md5: recording.md5)
              try self.refresh()
            }
            return
          }
          if CommandLine.arguments.contains("-sampleWord"), let encoded = ProcessInfo.processInfo.environment["MG_TEST_DOCX"],
             let bytes = Data(base64Encoded: encoded) {
            let url = library.root.appending(path: "Study document.docx")
            try bytes.write(to: url)
            load(url)
            return
          }
          if CommandLine.arguments.contains("-sampleWebPage") {
            load(try sampleWebPage(in: library.root))
            return
          }
          if CommandLine.arguments.contains("-sampleRichText") {
            load(try sampleRichText(in: library.root))
            return
          }
          if CommandLine.arguments.contains("-sampleComic") {
            load(try sampleComic(in: library.root))
            return
          }
          if CommandLine.arguments.contains("-sampleFictionBook") {
            load(try sampleFictionBook(in: library.root, compressed: true))
            return
          }
          if CommandLine.arguments.contains("-sampleCloudEPUB") {
            let input = try sampleEPUB(in: library.root)
            var book = Document(title: "Field notes.epub", filePath: "", md5: try MobileEBook.hash(input),
                                totalPages: 50, documentType: "epub")
            book.filePath = book.id.uuidString + "-" + UUID().uuidString + ".pdf"
            try Library.copyFile(input, to: library.source(book))
            try fixture.insertDocument(book)
            try fixture.insertTopic(Topic(title: "Field notes", bookMD5List: [book.md5]))
            try refresh()
            return
          }
          if CommandLine.arguments.contains("-sampleEPUB") {
            load(try sampleEPUB(in: library.root))
            return
          }
          if CommandLine.arguments.contains("-sampleNotebookCovers") {
            try sampleNotebookCovers(in: library, db: fixture)
            try refresh()
            return
          }
          if CommandLine.arguments.contains("-sampleNotebookShelf") {
            load(try samplePDF()) { book in
              for name in ["Alpha", "Winter"] {
                let topic = Topic(title: name, bookMD5List: [book.md5], updatedAt: Date(timeIntervalSince1970: 100))
                try fixture.insertTopic(topic)
                if name == "Winter" {
                  try fixture.insertCard(NoteCard(topicId: topic.id, bookMD5: book.md5, title: "Winter review"))
                  let key = "BACKUP$\(topic.id)$2025-04-05-06-07-08"
                  let history = Topic(id: Document.stableUUID(key), title: name, bookMD5List: [book.md5],
                                      marginNoteBackupID: key)
                  try fixture.insertTopic(history)
                  try fixture.insertCard(NoteCard(topicId: history.id, bookMD5: book.md5, title: "Older version"))
                }
              }
              try self.refresh()
            }
            return
          }
          if CommandLine.arguments.contains("-sampleShelfFolders") {
            let parent = DocumentFolder(name: "ImportedDocuments")
            let archive = DocumentFolder(parentId: parent.id, name: "Archive")
            try fixture.insertFolder(parent)
            try fixture.insertFolder(archive)
            try fixture.insertFolder(DocumentFolder(parentId: parent.id, name: "Notes"))
            for name in ["Spring", "Winter"] {
              try fixture.insertFolder(DocumentFolder(parentId: archive.id, name: name))
            }
          }
          if CommandLine.arguments.contains("-dropIntoFolder") {
            try fixture.insertFolder(DocumentFolder(name: "Reading"))
          }
          let sample = try samplePDF(numbered: CommandLine.arguments.contains("-samplePageNumbers"),
                                     long: CommandLine.arguments.contains("-largeStudy"))
          if CommandLine.arguments.contains("-sampleOCR") {
            let pixels = UIGraphicsImageRenderer(size: CGSize(width: 380, height: 85)).image { context in
              UIColor.white.setFill()
              context.fill(CGRect(x: 0, y: 0, width: 380, height: 85))
              "Notebook evidence".draw(at: CGPoint(x: 14, y: 20),
                withAttributes: [.font: UIFont.systemFont(ofSize: 36), .foregroundColor: UIColor.black])
            }
            try UIGraphicsPDFRenderer(bounds: CGRect(x: 0, y: 0, width: 420, height: 590)).writePDF(to: sample) { context in
              context.beginPage()
              pixels.draw(at: CGPoint(x: 20, y: 94))
              context.beginPage()
            }
          }
          if CommandLine.arguments.contains("-sampleManyBookmarks") {
            try UIGraphicsPDFRenderer(bounds: CGRect(x: 0, y: 0, width: 420, height: 590)).writePDF(to: sample) { context in
              for number in 1...32 {
                context.beginPage()
                "Observation \(number)".draw(at: CGPoint(x: 32, y: 65),
                  withAttributes: [.font: UIFont.boldSystemFont(ofSize: 32), .foregroundColor: UIColor.systemTeal])
              }
            }
            load(sample) { book in
              try fixture.updateDocumentPosition(md5: book.md5, pageIndex: 19, pageOffsetY: 0)
              for index in 0..<32 where index != 19 {
                try fixture.setBookmark(md5: book.md5, pageIndex: index, isBookmarked: true)
              }
              try self.refresh()
            }
            return
          }
          if CommandLine.arguments.contains("-sampleNestedContents"),
             let pdf = PDFDocument(data: try Data(contentsOf: sample)) {
            let root = PDFOutline()
            @discardableResult
            func add(_ title: String, to parent: PDFOutline, page: Int? = nil) -> PDFOutline {
              let node = PDFOutline()
              node.label = title
              if let page, let sheet = pdf.page(at: page) {
                node.destination = PDFDestination(page: sheet, at: CGPoint(x: 0, y: sheet.bounds(for: .cropBox).maxY))
              }
              parent.insertChild(node, at: parent.numberOfChildren)
              return node
            }
            let field = add("Field notes", to: root)
            for index in 1...24 { add("Example \(index)", to: field, page: 0) }
            let study = add("Study methods", to: root)
            let memory = add("Memory", to: study)
            let practice = add("Practice", to: memory)
            add("Active recall", to: practice, page: 1)
            pdf.outlineRoot = root
            try pdf.dataRepresentation()?.write(to: sample, options: .atomic)
          }
          if CommandLine.arguments.contains("-samplePageNumbers") {
            load(sample) { book in
              UserDefaults.standard.removeObject(forKey: PDFPageNumberPreferences.key(for: book.md5))
              guard let topic = try fixture.allTopics().first, let pdf = PDFDocument(url: sample),
                    let page = pdf.page(at: 0), let selection = page.selection(for: page.bounds(for: .cropBox))
              else { return }
              try fixture.insertCard(NoteCard(topicId: topic.id, bookMD5: book.md5, title: "Field observation",
                highlightText: selection.string ?? "", notesText: "Keep 41", startPage: 0,
                highlightRects: PDFHighlightResolver.lineRects(from: selection, document: pdf)))
              try self.refresh()
            }
          } else if CommandLine.arguments.contains("-sampleDeepLinks") {
            load(sample) { book in
              let topic = Topic(id: UUID(uuidString: "11111111-1111-4111-8111-111111111111")!,
                                title: "Linked notebook", bookMD5List: [book.md5])
              try fixture.insertTopic(topic)
              let parent = NoteCard(topicId: topic.id, title: "Folded parent", isFolded: true)
              let child = NoteCard(id: UUID(uuidString: "22222222-2222-4222-8222-222222222222")!,
                topicId: topic.id, bookMD5: book.md5, title: "Linked passage", groupNoteId: parent.id, startPage: 1)
              let anchor = NoteCard(topicId: topic.id, title: "Child Map Sources", mindLinks: [parent.id])
              for card in [parent, child, anchor] { try fixture.insertCard(card) }
              try fixture.recordImportedNoteAlias(fragment: UUID(uuidString: "33333333-3333-4333-8333-333333333333")!, owner: child.id)
              try self.refresh()
            }
          } else if CommandLine.arguments.contains("-sampleLibraryMove") {
            let other = Library(id: UUID())
            defaults.set("Archive", forKey: other.id.uuidString)
            try activate(other, other.open())
            let many = CommandLine.arguments.contains("-manyMoveLibraries")
            if many {
              for number in 1...8 {
                let item = Library(id: UUID())
                defaults.set("Collection " + String(number), forKey: item.id.uuidString)
                try activate(item, item.open())
              }
            }
            let source = Library(id: UUID())
            defaults.set("Reading", forKey: source.id.uuidString)
            let connection = try source.open()
            try activate(source, connection)
            load(sample) { book in
              if many { try other.open().insertDocument(book) }
              guard let topic = try connection.allTopics().first else { return }
              try connection.insertCard(NoteCard(topicId: topic.id, bookMD5: book.md5, title: "Travel notes", startPage: 0))
              try self.refresh()
            }
          } else if CommandLine.arguments.contains("-sampleConflict") {
            let topic = Topic(title: "Archive notebook")
            try fixture.insertTopic(topic)
            try fixture.insertCard(NoteCard(topicId: topic.id, title: "Local card"))
            try refresh()
          } else if CommandLine.arguments.contains("-sampleTabs") {
            load(sample) { first in
              guard let topic = try fixture.allTopics().first else { return }
              let second = Document(title: "Companion", filePath: "Companion.pdf",
                                    md5: UUID().uuidString, totalPages: 2)
              let mixed = CommandLine.arguments.contains("-mixedPageSizes")
              if mixed {
                let paper = CGRect(x: 0, y: 0, width: 595, height: 2589)
                try UIGraphicsPDFRenderer(bounds: paper).writePDF(to: self.library.source(second)) { context in
                  for title in ["Companion passage", "Appendix"] {
                    context.beginPage()
                    title.draw(at: CGPoint(x: 40, y: 920), withAttributes: [.font: UIFont.boldSystemFont(ofSize: 36)])
                    if title == "Companion passage" {
                      "Observation 30".draw(at: CGPoint(x: 40, y: 1770), withAttributes: [.font: UIFont.systemFont(ofSize: 30)])
                    }
                  }
                }
              } else {
                let annotated = try annotatedSample(sample, in: self.library.root)
                try FileManager.default.copyItem(at: annotated, to: self.library.source(second))
              }
              try fixture.insertDocument(second)
              if mixed {
                try fixture.updateDocumentPosition(md5: first.md5, pageIndex: 0, pageOffsetY: 505)
                try fixture.updateDocumentPosition(md5: second.md5, pageIndex: 0, pageOffsetY: 780)
              }
              try fixture.addDocument(to: topic.id, md5: second.md5)
              try fixture.updateTopicLastDocument(id: topic.id, md5: first.md5)
              try self.refresh()
            }
          } else if CommandLine.arguments.contains("-sampleAnnotations") {
            load(try annotatedSample(sample, in: library.root,
              consecutive: CommandLine.arguments.contains("-consecutiveHighlights")))
          } else if CommandLine.arguments.contains("-sampleTextbookBottomLine") {
            let url = library.root.appending(path: "Game theory.pdf")
            let bounds = CGRect(x: 0, y: 0, width: 612, height: 792)
            let renderer = UIGraphicsPDFRenderer(bounds: bounds)
            let lines = [
              "While game theory is a relatively young science—just over seventy",
              "years old—it has already provided many useful insights for practical",
              "strategists. But, like all sciences, it has become shrouded in jargon and",
              "mathematics. These are essential research tools, but they prevent all but the",
              "specialists from understanding the basic ideas. Our main motive for writing",
              "Thinking Strategically was the belief that game theory is too interesting and",
              "important to leave to the academic journals. The insights prove useful in",
              "many endeavors—business, politics, sports, and everyday social",
              "interactions. Thus we translated the important insights back into English",
              "and replaced theoretical arguments with illustrative examples and case",
              "studies."
            ]
            let font = UIFont(name: "TimesNewRomanPSMT", size: 16) ?? .systemFont(ofSize: 16)
            let paragraph = NSMutableParagraphStyle()
            paragraph.lineBreakMode = .byClipping
            let attrs: [NSAttributedString.Key: Any] = [.font: font, .paragraphStyle: paragraph]
            let data = renderer.pdfData { ctx in
              ctx.beginPage()
              // Place the paragraph near the bottom of page 1 with a short blank margin below.
              let startY: CGFloat = 490
              let lineHeight: CGFloat = 19
              for (i, text) in lines.enumerated() {
                (text as NSString).draw(at: CGPoint(x: 56, y: startY + CGFloat(i) * lineHeight), withAttributes: attrs)
              }
              ctx.beginPage()
              ("Next page starts here." as NSString).draw(at: CGPoint(x: 56, y: 72), withAttributes: attrs)
            }
            try data.write(to: url, options: .atomic)
            load(url)
            return
          } else if CommandLine.arguments.contains("-sampleIndentedBottomParagraph") {
            let url = library.root.appending(path: "Buddy movies.pdf")
            let bounds = CGRect(x: 0, y: 0, width: 612, height: 792)
            let renderer = UIGraphicsPDFRenderer(bounds: bounds)
            let preceding = [
              "While women-centered stories were often dismissed by studios, audiences",
              "responded enthusiastically whenever ensemble comedies stayed grounded and",
              "comedic."
            ]
            let paragraphLines: [(indent: CGFloat, text: String)] = [
              (80, "Furthermore, most \"buddy\" movies until Bridesmaids had been"),
              (56, "built around male pairs, leaving female ensembles outside the"),
              (56, "studio mainstream. By centering longtime friends navigating"),
              (56, "rivalry, loyalty, embarrassment, and ordinary adulthood, the"),
              (56, "film proved that raucous physical comedy and emotional honesty"),
              (56, "could share the same frame without softening either element."),
              (56, "Critics and audiences alike noted how its set pieces reshaped"),
              (56, "genre expectations across contemporary studio screenwriting,"),
              (56, "extending heartfelt comedic camaraderie and female ownership to"),
              (56, "previously male-oriented raunchy buddy-bonding.")
            ]
            let font = UIFont(name: "TimesNewRomanPSMT", size: 16) ?? .systemFont(ofSize: 16)
            let style = NSMutableParagraphStyle()
            style.lineBreakMode = .byClipping
            let attrs: [NSAttributedString.Key: Any] = [.font: font, .paragraphStyle: style]
            let data = renderer.pdfData { ctx in
              ctx.beginPage()
              let lineHeight: CGFloat = 19.5
              let topY: CGFloat = 415
              for (i, text) in preceding.enumerated() {
                (text as NSString).draw(at: CGPoint(x: 56, y: topY + CGFloat(i) * lineHeight), withAttributes: attrs)
              }
              let paraStartY = topY + CGFloat(preceding.count) * lineHeight
              for (i, line) in paragraphLines.enumerated() {
                (line.text as NSString).draw(
                  at: CGPoint(x: line.indent, y: paraStartY + CGFloat(i) * lineHeight),
                  withAttributes: attrs
                )
              }
              ctx.beginPage()
              ("Next chapter begins here." as NSString).draw(at: CGPoint(x: 56, y: 72), withAttributes: attrs)
            }
            try data.write(to: url, options: .atomic)
            load(url)
            return
          } else if CommandLine.arguments.contains("-sampleMapText") {
            load(sample) { book in
              guard let topic = try fixture.allTopics().first else { return }
              let companion = Topic(title: "Companion notebook")
              let other = NoteCard(topicId: companion.id, title: "Next session")
              let branch = NoteCard(topicId: topic.id, title: "Review branch", isFolded: true)
              let notes = NoteTextLinks.markup(label: "Continue study", target: other.id)
              var prompt = NoteCard(topicId: topic.id, bookMD5: book.md5, title: "Review prompt",
                                    notesText: notes, groupNoteId: branch.id, startPage: 1)
              prompt.richComments = try FormattedNote.encode(NSAttributedString(string: notes,
                attributes: [.font: UIFont.boldSystemFont(ofSize: 14)]))
              let source = NoteCard(topicId: topic.id, bookMD5: book.md5, title: "Active recall",
                highlightText: NoteTextLinks.markup(label: "Review prompt", target: prompt.id)
                  + "\nRecall the passage before reading it again.",
                notesText: "Check your answer.", startPage: 0, emphasisList: ["recall the passage"])
              try fixture.insertTopic(companion)
              for card in [other, source, branch, prompt] { try fixture.insertCard(card) }
              if CommandLine.arguments.contains("-sampleLinkedLayers") {
                try fixture.insertCard(NoteCard(topicId: topic.id, title: "Child Map Review", mindLinks: [branch.id]))
              }
              try self.refresh()
            }
          } else if CommandLine.arguments.contains("-sampleCardCopy") {
            load(sample) { book in
              guard let topic = try fixture.allTopics().first else { return }
              try fixture.insertCard(NoteCard(topicId: topic.id, title: "Lecture",
                highlightText: "Quoted passage", notesText: "My comment",
                mediaType: "video", videoStartTime: 3661.6))
              try fixture.insertCard(NoteCard(topicId: topic.id, bookMD5: book.md5,
                title: "Reading", notesText: "Page note", startPage: 0))
              try self.refresh()
            }
          } else if CommandLine.arguments.contains("-sampleLongExcerpt") {
            load(sample) { book in
              guard let topic = try fixture.allTopics().first else { return }
              let parts = [
                ExcerptSegment(text: """
                  At low tide the marker was visible.
                  The water reached the first notch.
                  The wind was blowing offshore.
                  """),
                ExcerptSegment(text: """
                  By noon the marker was submerged.
                  The second notch was under water.
                  Record the next reading at sunset.
                  """)
              ]
              try fixture.insertCard(NoteCard(topicId: topic.id, bookMD5: book.md5, title: "Tide readings",
                highlightText: parts.map(\.text).joined(separator: "\n\n"), notesText: "Check the marker.",
                startPage: 0, colorIndex: 2, excerptSegments: parts))
              try self.refresh()
            }
          } else if CommandLine.arguments.contains("-sampleTable") {
            load(sample) { book in
              guard let topic = try fixture.allTopics().first else { return }
              let comment = sampleTableComment()
              try fixture.insertCard(NoteCard(topicId: topic.id, bookMD5: book.md5, title: "Survey",
                notesText: comment.text, startPage: 0, richComments: [comment]))
              try self.refresh()
            }
          } else if CommandLine.arguments.contains("-sampleMapDrag") {
            load(sample) { book in
              guard let topic = try fixture.allTopics().first else { return }
              for (index, title) in ["Observe", "Practice", "Review"].enumerated() {
                let card = NoteCard(topicId: topic.id, bookMD5: book.md5, title: title,
                  notesText: "Stage \(index + 1)", startPage: index == 2 ? 1 : 0)
                try fixture.insertCard(card)
              }
              try self.refresh()
            }
          } else if CommandLine.arguments.contains("-sampleLongOutline") {
            load(sample) { book in
              guard let topic = try fixture.allTopics().first else { return }
              for index in 0..<45 {
                let point = CGPoint(x: index % 5 * 260, y: index / 5 * 116)
                var card = NoteCard(topicId: topic.id, bookMD5: book.md5, title: "Observation \(index + 1)",
                                    mindPos: point, startPage: index % 2)
                card.mapOrder = index
                try fixture.insertCard(card)
              }
              try self.refresh()
            }
          } else if CommandLine.arguments.contains("-sampleMapSearch") {
            load(sample) { book in
              guard let topic = try fixture.allTopics().first else { return }
              var root = NoteCard(topicId: topic.id, bookMD5: book.md5, title: "Recall plan", startPage: 0)
              root.isFolded = true
              root.mindPos = .zero
              try fixture.insertCard(root)
              var child = NoteCard(topicId: topic.id, bookMD5: book.md5, title: "Practice", startPage: 1)
              child.groupNoteId = root.id
              child.notesText = "Use active recall"
              child.tags = ["memory"]
              child.colorIndex = 15
              child.mindPos = CGPoint(x: 1400, y: 900)
              try fixture.insertCard(child)
              try fixture.insertCard(NoteCard(topicId: topic.id, title: "Other topic"))
              try self.refresh()
            }
          } else if CommandLine.arguments.contains("-sampleMapLayers") {
            load(sample) { book in
              guard let topic = try fixture.allTopics().first else { return }
              let root = NoteCard(topicId: topic.id, bookMD5: book.md5, title: "Shared branch", startPage: 0)
              try fixture.insertCard(root)
              for index in 1...24 {
                var layer = NoteCard(topicId: topic.id, title: String(format: "Child Map %02d", index))
                layer.mindLinks = [root.id]
                try fixture.insertCard(layer)
              }
              try self.refresh()
            }
          } else if CommandLine.arguments.contains("-sampleMapArrows") || CommandLine.arguments.contains("-sampleMapBranch") {
            load(sample) { book in
              guard let topic = try fixture.allTopics().first else { return }
              let heading = CommandLine.arguments.contains("-validSampleTitle") ? "We learn from field observations" : "Observation"
              var observation = NoteCard(topicId: topic.id, bookMD5: book.md5, title: heading,
                                         notesText: "What did we see?", startPage: 0)
              if CommandLine.arguments.contains("-sampleOCR"),
                 let scan = PDFDocument(url: sample)?.page(at: 0)?.thumbnail(of: CGSize(width: 840, height: 1180), for: .cropBox).pngData() {
                observation.highlightPicHash = try self.library.saveImage(scan)
              }
              if CommandLine.arguments.contains("-sampleReadingExcerpt") {
                observation.highlightText = "The first swallows arrived just after dawn. By the time we returned to the river, they were flying low over the reeds, following the insects that rose from the water."
              }
              var evidence = NoteCard(topicId: topic.id, bookMD5: book.md5, title: "Evidence",
                                      notesText: "What supports the observation?", startPage: 1)
              observation.mindPos = CGPoint(x: 40, y: 40)
              evidence.mindPos = CGPoint(x: 40, y: 280)
              let hierarchy = CommandLine.arguments.contains("-sampleMapBranch")
              if hierarchy {
                observation.colorIndex = 2
                evidence.colorIndex = 4
                evidence.groupNoteId = observation.id
              }
              if CommandLine.arguments.contains("-sampleMath") { observation.notesText = mathSample }
              if CommandLine.arguments.contains("-sampleZettelConnections") {
                let target = ZettelNote(kind: .permanent, title: "Seasons shape the migration of swallows",
                                        tags: CommandLine.arguments.contains("-sampleInlineTags") ? ["wiki", "winter"] : [])
                try fixture.saveZettelNote(target)
                if CommandLine.arguments.contains("-sampleVaultHealth") {
                  try fixture.saveZettelNote(ZettelNote(kind: .permanent, title: "Swallows return to familiar nesting sites",
                    body: "Review [[id:\(UUID())][missing observations]]"))
                  try fixture.saveZettelNote(ZettelNote(kind: .fleeting, body: "River log from spring",
                    createdAt: Date(timeIntervalSince1970: 1)))
                  try fixture.saveZettelNote(ZettelNote(kind: .fleeting, body: "River log from autumn"))
                }
                if CommandLine.arguments.contains("-sampleMentions") {
                  let source = ZettelNote(kind: .permanent, title: "Coastal winds influence migration patterns",
                    body: "In the field we saw how seasons shape the migration of swallows.")
                  try fixture.saveZettelNote(source)
                  try fixture.saveZettelNote(ZettelNote(kind: .permanent, title: "Storms shape local wind patterns", body: source.orgLink))
                  try fixture.saveZettelNote(ZettelNote(kind: .permanent, title: "A separate line of research"))
                }
                if CommandLine.arguments.contains("-sampleOutline") {
                  let project = ZettelProject(name: "Migration draft")
                  try fixture.saveZettelProject(project)
                  try fixture.saveZettelNote(ZettelNote(kind: .project, title: "Introduction",
                    body: target.orgLink, projectId: project.id))
                }
                try fixture.saveZettelNote(ZettelNote(kind: .literature, title: "River surveys reveal seasonal change",
                  body: CommandLine.arguments.contains("-sampleMath") ? mathSample : "Earlier surveys.\nFollow [[id:\(target.id)]] along the river.", citationKey: "River2026"))
              }
              for card in [observation, evidence] { try fixture.insertCard(card) }
              if !hierarchy {
                try fixture.insertLink(CardLink(topicId: topic.id, sourceCardId: observation.id,
                                                targetCardId: evidence.id, label: "Supports"))
                try fixture.insertLink(CardLink(topicId: topic.id, sourceCardId: evidence.id,
                                                targetCardId: observation.id, label: "Refers back"))
              }
              try self.refresh()
            }
          } else if CommandLine.arguments.contains("-sampleReadingTrail") {
            load(sample) { first in
              guard let topic = try fixture.allTopics().first else { return }
              let other = Document(title: "Tide survey", filePath: "survey.pdf", md5: UUID().uuidString, totalPages: 2)
              try FileManager.default.copyItem(at: sample, to: self.library.source(other))
              try fixture.insertDocument(other)
              try fixture.addDocument(to: topic.id, md5: other.md5)
              try fixture.updateTopicLastDocument(id: topic.id, md5: first.md5)
              try fixture.insertCard(NoteCard(topicId: topic.id, bookMD5: other.md5, title: "Survey excerpt",
                                              startPage: 1, endPage: 1))
              try self.refresh()
            }
          } else if CommandLine.arguments.contains("-sampleOverview") || CommandLine.arguments.contains("-manyTabs") {
            load(sample) { _ in
              guard let topic = try fixture.allTopics().first else { return }
              for (index, title) in ["Start", "Middle", "Finish"].enumerated() {
                let point = CGPoint(x: index * 1200 - 250, y: index * 800 - 100)
                var card = NoteCard(topicId: topic.id, title: title, mindPos: point)
                card.colorIndex = index
                try fixture.insertCard(card)
              }
              if CommandLine.arguments.contains("-manyTabs") {
                for number in 1...12 {
                  let title = "Field observations and study exercises — volume \(number)"
                  let book = Document(title: title, filePath: title + ".pdf", md5: UUID().uuidString, totalPages: 2)
                  try FileManager.default.copyItem(at: sample, to: self.library.source(book))
                  try fixture.insertDocument(book)
                  try fixture.addDocument(to: topic.id, md5: book.md5)
                  if number == 11 { try fixture.updateTopicLastDocument(id: topic.id, md5: book.md5) }
                }
              }
              try self.refresh()
            }
          } else if CommandLine.arguments.contains("-sampleReview") || CommandLine.arguments.contains("-sampleEndpointPassage")
            || CommandLine.arguments.contains("-samplePageQuote") {
            load(sample) { book in
              guard let topic = try fixture.allTopics().first else { return }
              let pages = Pages()
              pages.show(book, library: self.library, cards: [], page: 1)
              let selection = pages.view.document?.findString("Active recall", withOptions: []).first
              pages.view.setCurrentSelection(selection, animate: false)
              var card = try pages.excerpt(topic: topic.id)
              if CommandLine.arguments.contains("-twoPassageNote") {
                let heading = pages.view.document?.findString("Field notes", withOptions: []).first
                pages.view.setCurrentSelection(heading, animate: false)
                let first = try pages.excerpt(topic: topic.id)
                card.title = "Practice title"
                card.setPassages(first.effectiveSegments + card.effectiveSegments)
              } else if CommandLine.arguments.contains("-samplePageQuote") {
                card.title = "Legacy passage"
                card.highlightRects = []
              } else if CommandLine.arguments.contains("-sampleEndpointPassage"), let line = card.highlightRects.first {
                card.title = "Legacy passage"
                card.startPos = CGPoint(x: line.bounds.minX + 1, y: line.bounds.midY)
                card.endPos = CGPoint(x: line.bounds.maxX - 1, y: line.bounds.midY)
                card.highlightRects = []
              }
              card.notesText = CommandLine.arguments.contains("-sampleMath") ? mathSample : "Recall the idea before checking your notes."
              card.tags = ["practice"]
              try fixture.insertCard(card)
              if CommandLine.arguments.contains("-sampleReviewShelf") {
                let deck = try fixture.createDeck(title: "Practice")
                try fixture.addCardsToDeck(cardIds: [card.id], deckId: deck.id)
                try fixture.recordDeckReview(id: deck.id)
                _ = try fixture.createDeck(title: "Empty deck")
              }
              try self.refresh()
            }
          } else {
            load(sample)
          }
        }
        return
      }
    #endif
    open(startupLibrary)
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
    if library.id != next.id { readers.removeAll() }
    library = next
    if !catalog.contains(where: { $0.id == next.id }) { catalog.append(next) }
    removedIDs.remove(next.id)
    recentIDs = RecentLibraries.recording(next.id, in: recentIDs)
    saveCatalog()
  }
  func refresh() throws {
    guard let db else { return }
    let t = try db.allTopics()
    let b = try db.allDocuments()
    let d = try db.allDecks()
    let hidden = b.contains { $0.documentType == "epub" } ? try db.epubShelfExclusions() : nil
    let c = try db.cardCountsByTopic().subtractingHiddenHeadings(hidden?.topics ?? [:])
    documentCounts = try db.cardCountsByDocument().subtractingHiddenHeadings(hidden?.books ?? [:])
    folders = try db.allFolders()
    topics = t
    books = b
    decks = d
    counts = c
  }
  func importMarginNote(_ url: URL, opened: @escaping (UUID?) -> Void) {
    guard !busy else { return }
    busy = true
    let next = Library(id: UUID())
    Task {
      defer { busy = false }
      do {
        let (connection, missing) = try await Task.detached(priority: .userInitiated) {
          try await next.importMarginNote(url)
        }.value
        try activate(next, connection)
        if !isolated {
          defaults.set(url.deletingPathExtension().lastPathComponent + " · " + next.id.uuidString.prefix(4),
                       forKey: next.id.uuidString)
        }
        opened(topics.count == 1 ? topics.first?.id : nil)
        if missing > 0 { error = "Opened a separate library. Unavailable documents or images: " + String(missing) + "." }
      } catch { self.error = error.localizedDescription }
    }
  }

  func transfer(_ folder: URL, exporting: Bool, includeOriginals: Bool = false) {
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
            try withFile(folder) { try current.exportFolder(db: db, into: folder, includeOriginals: includeOriginals) }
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
            try await current.importSource(
              url, db: db, replacing: book, topic: topic, folder: folder)
          }.value
          #if DEBUG
          if isolated && CommandLine.arguments.contains("-largeStudy"),
             let topic = try db.preferredTopic(for: imported, topics: db.allTopics()) {
            try seedLargeNotebook(imported, topic: topic, db: db)
          }
          #endif
          try refresh()
          try done(imported)
        }
      } catch { self.error = error.localizedDescription }
    }
  }
}

extension EnvironmentValues {
  @Entry var showMarginNoteImport: Binding<Bool> = .constant(false)
}

struct Shelf: View {
  static let sidebarThreshold: CGFloat = 652
  let window: NotebookWindow?
  @State private var deliveredWindow = false
  @EnvironmentObject var store: Store
  @State private var picking = false
  private enum Selection: Equatable {
    case source, shelfBook, snapshot, importFolder, exportFolder(UUID, includeOriginals: Bool)
    var types: [UTType] {
      switch self {
      case .source, .shelfBook: return MobileEBook.importTypes
      case .snapshot: return [.data]
      default: return [.folder]
      }
    }
  }
  @State private var selection = Selection.source
  @State private var creating: String?
  @State private var name = ""
  @State private var share: SharedFile?
  @State private var path = NavigationPath()
  @State private var mountedLibrary: UUID?
  @State private var createdTopic: UUID?
  #if DEBUG
  @State private var didAutoOpenProfile = false
  private static let isCadenceProfileEnabled = LibraryStorage.current.isolated
    && ["-isolatedStudyTest", "-largeStudy", "-profileCadence"].allSatisfy(CommandLine.arguments.contains)
    && !CommandLine.arguments.contains("-preferStudySnapshot")

  private var cadenceProfileReady: Bool {
    Self.isCadenceProfileEnabled && !didAutoOpenProfile && window == nil && path.isEmpty
      && mountedLibrary == store.library.id && !store.busy && store.db != nil
      && store.books.contains { $0.title == "Field notes" && $0.totalPages == 441 }
  }
  #endif
  @State private var tab = MainNavigationTab.document
  @State private var notes: ZettelWorkspaceStore?
  @State private var notesNavigationID = UUID()
  @State private var capturing = false

  private var captureButton: some View {
    Button { capturing = true } label: {
      Image(systemName: "bolt.fill").font(.system(size: 16))
        .frame(width: 44, height: 44).contentShape(Rectangle())
    }.accessibilityLabel("Quick Fleeting Capture").disabled(notes == nil)
  }
  @State private var folder: UUID?
  @State private var importedBook: UUID?
  @State private var newPDFs: NewPDFs?
  private struct ImportedStudy: Hashable { let topic: UUID }
  private struct OpenedBook: Hashable {
    let topic: UUID
    var scopeToBook = false
    let delivery = UUID()
  }
  @State private var showingLibraryMenu = false
  @State private var switching = false

  private func quickOpen(_ destination: QuickDestination) {
    path = NavigationPath()
    notesNavigationID = UUID()
    closeShelfMenu()
    switch destination {
    case .document(let book):
      do { path.append(OpenedBook(topic: try store.openBook(book))) }
      catch { store.error = error.localizedDescription }
    case .notebook(let topic): path.append(topic.id)
    case .libraries: managingLibraries = true
    case .citation(let key): notes?.onOpenReference?(key)
    case .sync: break
    default:
      tab = .notes
      notes?.quickOpen(destination)
    }
  }
  @State private var shelfMenu: ShelfMenuRequest?
  @State private var notebookMenu: NotebookShelfMenu?
  @State private var reviewMenu: ReviewShelfMenu?
  private var showingShelfMenu: Bool { showingLibraryMenu || shelfMenu != nil || notebookMenu != nil || reviewMenu != nil }

  private func closeShelfMenu() {
    showingLibraryMenu = false
    shelfMenu = nil
    notebookMenu = nil
    reviewMenu = nil
  }

  @State private var managingLibraries = false
  @State private var showingHelp = false
  @State private var showingSettings = false

  private var settingsButton: some View {
    Button { showingSettings = true } label: {
      Image(systemName: "gearshape").font(.system(size: 17))
        .frame(width: 44, height: 44).contentShape(Rectangle())
    }.accessibilityLabel("Settings").keyboardShortcut(",", modifiers: .command)
  }

  @Environment(\.colorScheme) private var scheme
  @Environment(\.accessibilityReduceMotion) private var reduceMotion

  private func importLibrary(_ type: Selection) {
    managingLibraries = false
    selection = type
    picking = true
  }

  private var newLibrary: some View {
    Button("New library", systemImage: "plus") {
      managingLibraries = false
      creating = "library"
    }
  }

  private func importDocument() {
    selection = tab == .document ? .shelfBook : .source
    picking = true
  }

  private func openFile(_ url: URL, destinationFolder: UUID?) {
    switch IncomingDocument(url) {
    case .marginNote:
      incomingPackage = url
      choosingDestination = true
    case .book:
      store.importDocument(url, folder: destinationFolder) { book, added in
        let topic = try store.openBook(book)
        tab = .document
        filter = ""
        folder = book.folderId
        path = NavigationPath([OpenedBook(topic: topic)])
        if added { newPDFs = NewPDFs(library: store.library.id, added: [book]) }
      }
    case nil:
      IncomingDocument.discardInboxCopy(url)
      store.error = "Choose a supported PDF, ebook, media file or MarginNote package."
    }
  }

  private func libraryAction(_ action: ShelfLibraryMenu.Action) {
    switch action {
    case .backup: choosingDestination = true
    case .manage: managingLibraries = true
    case .open(let item): store.open(item)
    case .importDocument: importDocument()
    case .help: showingHelp = true
    case .create: creating = "library"
    case .shareOriginal(let url): shareOriginal(url)
    case .importFolder: importLibrary(.importFolder)
    case .exportFolder(let originals): importLibrary(.exportFolder(store.library.id, includeOriginals: originals))
    case .snapshot: importLibrary(.snapshot)
    case .shareDatabase:
      store.run {
        let file = try SharedFile("MarginGraph.sqlite")
        try store.db?.writeSnapshot(to: file.url)
        share = file
      }
    }
  }

  private func libraries(sidebar: Bool) -> some View {
    Button { showingLibraryMenu = true } label: {
      if sidebar {
        Image(systemName: "ellipsis").font(.system(size: 16, weight: .bold))
          .foregroundStyle(showingLibraryMenu ? MarginNoteTheme.sidebarTextActive : MarginNoteTheme.sidebarTextInactive)
          .frame(width: 36, height: 32)
          .background(showingLibraryMenu ? Color.white.opacity(0.12) : .clear, in: RoundedRectangle(cornerRadius: 6))
          .frame(width: 44, height: 44).contentShape(Rectangle())
      } else {
        Label("Libraries", systemImage: "books.vertical")
      }
    }
  }

  @ScaledMetric(relativeTo: .caption2) private var preferredCaption = ShelfTabLabel.captionSize

  // Two utility buttons take 44 points each. Give the longer captions
  // the remaining slack without shrinking any other target below 44.
  static func tabWidth(_ tab: MainNavigationTab, width: CGFloat) -> CGFloat {
    let remaining = width - 88
    let long = min(remaining / 5 + 10, (remaining - 3 * 44) / 2)
    return tab == .document || tab == .reference ? long : (remaining - 2 * long) / 3
  }

  static func bottomBarCaption(width: CGFloat, preferred: CGFloat) -> CGFloat {
    var size = preferred
    while size > 8 {
      let font = UIFont.systemFont(ofSize: size, weight: .bold)
      if MainNavigationTab.allCases.allSatisfy({
        ($0.rawValue as NSString).size(withAttributes: [.font: font]).width <= tabWidth($0, width: width) - 4
      }) { break }
      size -= 0.5
    }
    return size
  }

  private func navigation(bottomBarWidth: CGFloat? = nil, short: Bool = false) -> some View {
    let wide = bottomBarWidth == nil
    let caption = bottomBarWidth.map { Self.bottomBarCaption(width: $0, preferred: preferredCaption) }
    let layout = wide ? AnyLayout(VStackLayout(spacing: 0)) : AnyLayout(HStackLayout(spacing: 0))
    return layout {
      Button {
        MotionTokens.withMotion(
          MotionTokens.micro,
          reduceMotion: reduceMotion,
          fallback: MotionTokens.reduceMotionCrossfade
        ) {
          searchingShelf.toggle()
        }
      } label: {
        Image(systemName: "magnifyingglass").font(.system(size: 17))
          .foregroundStyle(searchingShelf ? MarginNoteTheme.sidebarActiveIndicator : MarginNoteTheme.sidebarTextInactive)
          .frame(maxWidth: .infinity, minHeight: 44).contentShape(Rectangle())
      }
      .buttonStyle(.plain)
      .frame(width: wide ? nil : 44)
      .accessibilityLabel("Search library")
      .padding(.top, wide && !short ? 28 : 0)
      if wide { captureButton; Spacer(minLength: 0) }
      ForEach(MainNavigationTab.allCases) { item in
        Button { tab = item } label: {
          ShelfTabLabel(tab: item, isSelected: tab == item, verticalPadding: short ? 3 : 8,
                        bottomBarSize: caption)
            .frame(minHeight: 44)
        }.frame(width: bottomBarWidth.map { Self.tabWidth(item, width: $0) })
          .keyboardShortcut(path.isEmpty && !showingShelfMenu ? item.shortcut : nil)
          .accessibilityLabel(item.rawValue).accessibilityIdentifier("library-" + item.rawValue)
          .accessibilityShowsLargeContentViewer { Label(item.rawValue, systemImage: item.icon) }
          .accessibilityAddTraits(tab == item ? .isSelected : []).padding(.vertical, wide && !short ? 2 : 0)
      }
      if !wide { captureButton }
      if wide {
        Spacer(minLength: 0)
        settingsButton
        libraries(sidebar: true).accessibilityLabel(tab == .document ? "Library options" : "Libraries")
          .labelStyle(.iconOnly).frame(width: 44, height: 44).padding(.bottom, short ? 0 : 10)
      }
    }.buttonStyle(.plain).foregroundStyle(MarginNoteTheme.sidebarTextInactive)
      .frame(width: wide ? MarginNoteTheme.sidebarWidth : nil)
      .background(MarginNoteTheme.sidebarBackground.ignoresSafeArea(edges: .bottom))
  }

  @State private var importedTopic: UUID?

  @State private var choosingDestination = false
  @State private var incomingPackage: URL?
  @State private var pickingPackage = false
  @State private var intoCurrent = false
  @State private var pending: PendingMarginNote?

  private func shareOriginal(_ original: URL) {
    store.busy = true
    Task {
      defer { store.busy = false }
      do {
        share = try await Task.detached(priority: .userInitiated) {
          let file = try SharedFile(original.lastPathComponent)
          try Library.copyFile(original, to: file.url)
          return file
        }.value
      } catch { store.error = error.localizedDescription }
    }
  }

  private var marginNoteImport: some View {
    Button("Import MarginNote 3…", systemImage: "folder.badge.gearshape") {
      managingLibraries = false
      choosingDestination = true
    }
  }

  private func cancelPackage() {
    if let incomingPackage { IncomingDocument.discardInboxCopy(incomingPackage) }
    incomingPackage = nil
  }

  private func choosePackage(current: Bool) {
    if let url = incomingPackage {
      incomingPackage = nil
      openPackage(url, current: current)
      return
    }
    intoCurrent = current
    #if DEBUG
    if CommandLine.arguments.contains("-isolatedStudyTest"), CommandLine.arguments.contains("-sampleMarginNote") {
      store.run { openPackage(try sampleMarginNote(in: store.library.root), current: current) }
      return
    }
    #endif
    pickingPackage = true
  }

  private func openPackage(_ url: URL, current: Bool) {
    guard current else {
      store.importMarginNote(url) { id in
        tab = .study
        importedTopic = id
      }
      return
    }
    guard let db = store.db, !store.busy else { return }
    let target = store.library
    store.busy = true
    Task {
      do {
        let staged = try await Task.detached(priority: .userInitiated) {
          try await PendingMarginNote(url, into: target, db: db)
        }.value
        store.busy = false
        if staged.matches.isEmpty { finishImport(staged, choices: [:]) }
        else { pending = staged }
      } catch {
        store.busy = false
        store.error = error.localizedDescription
      }
    }
  }

  private func finishImport(_ staged: PendingMarginNote, choices: [UUID: NotebookConflictResolution]) {
    pending = nil
    guard let db = store.db, store.library.id == staged.target.id, !store.busy else {
      store.error = "The active library changed. Start the import again."
      return
    }
    store.busy = true
    Task {
      defer { store.busy = false }
      do {
        let (id, missing) = try await Task.detached(priority: .userInitiated) {
          try staged.apply(db: db, choices: choices)
        }.value
        try store.refresh()
        tab = .study
        filter = ""
        path = NavigationPath(id.map { [$0] } ?? [])
        if missing > 0 { store.error = "Imported into this library. Unavailable documents or images: " + String(missing) + "." }
      } catch { store.error = error.localizedDescription }
    }
  }

  @ViewBuilder private var addItems: some View {
    Button("Import PDF, ebook or media", action: importDocument)
    marginNoteImport
    Button("New notebook") { creating = "notebook" }
    Button("New deck") { creating = "deck" }
  }

  private func addMenu(wide: Bool) -> some View {
    Menu {
      addItems
    } label: {
      if wide {
        Image(systemName: "plus").font(.body).frame(width: 44, height: 44).contentShape(Rectangle())
      } else {
        Label("Add", systemImage: "plus")
      }
    }.accessibilityLabel("Add")
  }

  @State private var filter = ""
  @State private var searchingShelf = false
  @ViewBuilder private func section(wide: Bool, short: Bool) -> some View {
    switch tab {
    case .document:
      Bookshelf(current: $folder, shelfMenu: $shelfMenu, importBook: importDocument, importedBook: $importedBook, newPDFs: $newPDFs,
                wide: wide, short: short, manageLibraries: { managingLibraries = true }, openTopic: { id, study in
        guard path.isEmpty else { return }
        if study {
          path.append(ImportedStudy(topic: id))
        } else {
          path.append(OpenedBook(topic: id, scopeToBook: true))
        }
      }, finding: $searchingShelf)
    case .study:
      NotebookShelf(query: $filter, searching: $searchingShelf, menu: $notebookMenu, create: { creating = "notebook" },
                    open: { path.append($0.id) }) {
        CloudToolbarButton(scope: .study)
      }.navigationTitle("Study")
    case .notes:
      if let notes {
        ZettelNotes(workspace: notes, searching: $searchingShelf, query: $filter,
                    references: store.bibliographies.quickEntries) { link in
          guard notes.database === store.db else { return }
          tab = .study
          path = NavigationPath([link])
        }.id(ObjectIdentifier(notes.database))
      }
    case .review:
      ReviewShelf(query: $filter, searching: $searchingShelf, menu: $reviewMenu, open: { path.append($0) },
                  create: { creating = "deck" }, openTopic: { path.append($0) }) {
        CloudToolbarButton(scope: .review)
      }.environment(\.reviewWorkspace, notes).navigationTitle("Review")
    case .reference:
      ReferenceShelf(files: store.bibliographies, query: $filter, searchPresented: $searchingShelf, wide: wide, short: short)
        .environmentObject(store.literatureFolder).navigationTitle("Reference")
    }
  }

  var body: some View {
    NavigationStack(path: $path) {
      GeometryReader { geometry in
        let wide = geometry.size.width >= Self.sidebarThreshold
        HStack(spacing: 0) {
          if wide && geometry.size.height >= 604 {
            navigation()
          } else if wide {
            // Preserve the shelf and search field when the keyboard leaves less
            // height than the tabs, search, help and library controls require.
            ScrollView(.vertical, showsIndicators: false) {
              navigation(short: true)
                .frame(minHeight: geometry.size.height)
            }.scrollBounceBehavior(.basedOnSize)
              .frame(width: MarginNoteTheme.sidebarWidth)
              .background(MarginNoteTheme.sidebarBackground.ignoresSafeArea(edges: .bottom))
          }
          VStack(spacing: 0) {
            section(wide: wide, short: geometry.size.height < 500).frame(maxWidth: .infinity, maxHeight: .infinity)
            #if DEBUG
            if CommandLine.arguments.contains("-isolatedStudyTest"), CommandLine.arguments.contains("-sampleDrop"),
               !store.books.contains(where: { $0.title == "Shoreline" }) {
              ShelfDropSample().fixedSize().padding(12)
            }
            #endif
            if !wide { navigation(bottomBarWidth: geometry.size.width) }
          }
        }.toolbar(wide ? .hidden : .visible, for: .navigationBar)
          .toolbar {
            if !wide {
              ToolbarItemGroup(placement: .topBarLeading) { libraries(sidebar: false); settingsButton }
              ToolbarItem(placement: .primaryAction) { addMenu(wide: false) }
            }
          }
          .onChange(of: tab) { _, _ in
            searchingShelf = false
            filter = ""
          }
      }
      .id(store.library.id)
      .background(MarginNoteTheme.shelfBackground)
      .toolbarBackground(MarginNoteTheme.headerBarBackground, for: .navigationBar)
      .toolbarBackground(.visible, for: .navigationBar)
      .navigationBarTitleDisplayMode(.inline)
      .navigationDestination(isPresented: $showingHelp) {
        WorkflowGuide().navigationTitle("Library help")
      }
      .navigationDestination(for: ShelfShortcut.self) { request in
        switch request.destination {
        case .due: ReviewLibrary().environment(\.reviewWorkspace, notes)
        case .search(let term): LibrarySearch(switching: $switching, query: term)
        }
      }
      .navigationDestination(for: ReviewShelfDestination.self) { destination in
        switch destination {
        case .manage(let id): DeckDetail(id: id)
        case .decks: DeckDirectory()
        case .schedule: ReviewLibrary()
        }
      }
      .navigationDestination(for: NotebookLink.self) { link in
        if let topic = store.topics.first(where: { $0.id == link.topic }), let db = store.db {
          Reader(topic: topic, db: db, initialCard: link.card, openingLink: true, initialSourceDocument: link.sourceDocument)
            .id(link.delivery)
        }
      }
      .navigationDestination(for: NotebookWindow.self) { request in
        if request.library == store.library.id,
           let topic = store.topics.first(where: { $0.id == request.topic }), let db = store.db {
          Reader(topic: topic, db: db, initialWindow: request)
        }
      }
      .navigationDestination(for: OpenedBook.self) { book in
        if let topic = store.topics.first(where: { $0.id == book.topic }), let db = store.db {
          Reader.fromShelf(topic: topic, db: db, bookOnly: book.scopeToBook && topic.bookMD5List.count > 1)
            .id(book.delivery)
        }
      }
      .navigationDestination(for: ImportedStudy.self) { imported in
        if let topic = store.topics.first(where: { $0.id == imported.topic }), let db = store.db {
          Reader(topic: topic, db: db, initialStudySplit: true)
        }
      }
      .navigationDestination(for: UUID.self) { id in
        if let topic = store.topics.first(where: { $0.id == id }), let db = store.db {
          Reader.fromShelf(topic: topic, db: db)
        }
      }
      .disabled(store.busy).overlay {
        if store.busy {
          ProgressView(store.deletingShelfItems ? "Deleting…" : store.exportingPackage ? "Creating package…" : "Copying…").padding().background(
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
          case .shelfBook, .source:
            let shelf = selection == .shelfBook
            store.importDocument(url, folder: shelf ? folder : nil) { book, added in
              if shelf { importedBook = book.id }
              if added {
                newPDFs = NewPDFs(library: store.library.id, added: [book])
              } else if shelf {
                store.error = "This book is already in the library. Its folder is unchanged."
              }
            }
          case .snapshot: store.load(url, snapshot: true)
          case .importFolder: store.transfer(url, exporting: false)
          case .exportFolder(let id, let originals):
            guard id == store.library.id else { throw DatabaseError.open("The active library changed. Choose Export again.") }
            store.transfer(url, exporting: true, includeOriginals: originals)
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
              LibraryStorage.current.defaults.set(name, forKey: lib.id.uuidString)
              store.open(lib)
            case "deck":
              if let deck = try store.db?.createDeck(title: name.trimmingCharacters(in: .whitespacesAndNewlines)) {
                tab = .review
                filter = ""
                path.append(ReviewShelfDestination.manage(deck.id))
              }
            default:
              let t = Topic(title: name)
              try store.db?.insertTopic(t)
              tab = .study
              createdTopic = t.id
            }
            try store.refresh()
          }
        }.disabled(name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
        Button("Cancel", role: .cancel) {}
      }
    }
    .id(notesNavigationID)
    .modifier(AppSettings(presented: $showingSettings))
    .disabled(managingLibraries)
    .allowsHitTesting(!managingLibraries)
    .accessibilityHidden(managingLibraries || showingShelfMenu)
    .notebookMenu($notebookMenu)
    .shelfPopup($reviewMenu, identifier: "review.actions") { $0.content }
    .overlayPreferenceValue(ShelfMenuAnchor.self) { anchor in
      TransientOverlay(presented: shelfMenu != nil) {
        if let shelfMenu {
          ShelfActionPanel(request: shelfMenu, anchor: anchor, close: closeShelfMenu)
        }
      }
    }
    .overlay {
      if showingLibraryMenu {
        ShelfLibraryMenu(presented: $showingLibraryMenu, perform: libraryAction)
      }
      if managingLibraries {
        MobileLibraryManager(presented: $managingLibraries) {
          newLibrary
          marginNoteImport
          Button("Import library folder") { importLibrary(.importFolder) }
          Button("Import SQLite snapshot") { importLibrary(.snapshot) }
        }
      }
    }
    .background {
      Button { switching.toggle() } label: { Color.clear.frame(width: 0, height: 0) }
        .keyboardShortcut("k", modifiers: .command).accessibilityHidden(true).allowsHitTesting(false)
        .disabled(store.busy || store.db == nil)
    }
    .quickSwitcher($switching, database: store.db, references: store.bibliographies.quickEntries, perform: quickOpen)
    .onAppear {
      store.cloud.onOpen = { id in
        guard let db = store.db else { return }
        switch id.kind {
        case .document:
          if let book = try? db.allDocuments().first(where: { CloudID.book($0) == id }) {
            quickOpen(.document(book))
          }
        case .notebook:
          if let topic = try? db.allTopics().first(where: { $0.id == id.uuid }) {
            quickOpen(.notebook(topic))
          }
        default:
          break
        }
      }
    }
    .environment(\.zettelNavigation, notes.map { workspace in
      ZettelNavigation(database: workspace.database) { destination in
        guard store.db === workspace.database else { return }
        // Bookshelf and Reference can push readers with local isPresented/item
        // bindings. Clearing the value path alone leaves those readers onscreen.
        path = NavigationPath()
        notesNavigationID = UUID()
        tab = .notes
        workspace.show(destination)
      }
    })
    .environment(\.showFleetingCapture, $capturing)
    .onChange(of: store.db.map(ObjectIdentifier.init), initial: true) { _, _ in
      notes = store.db.map { db in
        let workspace = ZettelWorkspaceStore(database: db, media: MediaStorage(library: store.library))
        workspace.onOpenReference = { [tab = $tab, files = store.bibliographies] key in
          tab.wrappedValue = .reference
          files.run { try await files.openCitation(key) }
        }
        workspace.onCardUpdated = { [weak store] card in
          guard let store, store.db === db else { return }
          store.notebookChanges.send((card.topicId, ObjectIdentifier(store)))
        }
        workspace.onCardDeleted = workspace.onCardUpdated
        return workspace
      }
    }
    .onChange(of: store.capturedThought) { notes?.refresh(afterSync: true) }
    .sheet(isPresented: $capturing) {
      if let notes { QuickFleetingCapture(store: notes) }
    }
    .environment(\.showMarginNoteImport, $choosingDestination)
    .alert("Import MarginNote 3", isPresented: $choosingDestination) {
      Button("Current Library") { choosePackage(current: true) }
      Button("New Library") { choosePackage(current: false) }
      Button("Cancel", role: .cancel, action: cancelPackage)
    } message: {
      Text("Add notebooks to “" + store.library.name + "” or open a separate library. You can review matching notebooks before importing.")
    }
    .sheet(item: $pending) { staged in
      NotebookConflicts(matches: staged.matches) { choices in finishImport(staged, choices: choices) }
    }
    .fileImporter(isPresented: $pickingPackage, allowedContentTypes: IncomingDocument.marginNoteImportTypes) { result in
      store.run { openPackage(try result.get(), current: intoCurrent) }
    }
    .onChange(of: store.library.id, initial: true) { old, current in
      if old != current {
        closeShelfMenu()
        folder = nil
        newPDFs = nil
        cancelPackage()
        choosingDestination = false
        createdTopic = nil
        path = NavigationPath(importedTopic.map { [$0] } ?? [])
        importedTopic = nil
        filter = ""
      }
      mountedLibrary = current
    }
    .onChange(of: mountedLibrary == store.library.id && store.db != nil, initial: true) { _, ready in
      guard ready, !deliveredWindow, let window else { return }
      deliveredWindow = true
      guard window.library == store.library.id, store.topics.contains(where: { $0.id == window.topic }) else { return }
      tab = .study
      path = NavigationPath([window])
    }
    #if DEBUG
    .onChange(of: cadenceProfileReady, initial: true) { _, ready in
      guard ready,
            let book = store.books.first(where: { $0.title == "Field notes" && $0.totalPages == 441 })
      else { return }
      didAutoOpenProfile = true
      do {
        let topicID = try store.openBook(book)
        path.append(ImportedStudy(topic: topicID))
      } catch {
        store.error = error.localizedDescription
        print("[LargeSplitCadence] ERROR: \(error.localizedDescription)")
        fflush(stdout)
      }
    }
    #endif
    .modifier(OfferPDFHighlights(batch: $newPDFs) { topic in
      tab = .study
      filter = ""
      path = NavigationPath([ImportedStudy(topic: topic)])
    })
    .modifier(NotebookNavigation(createdTopic: $createdTopic, dismissShelfMenu: showingShelfMenu ? closeShelfMenu : nil,
                                 managingLibraries: $managingLibraries,
                                 choosingDestination: $choosingDestination, mountedLibrary: mountedLibrary,
                                 folder: tab == .document ? folder : nil,
                                 blocked: picking || pickingPackage || pending != nil || newPDFs != nil,
                                 receivesShortcuts: window == nil, openShortcut: { path.append($0) },
                                 openFile: openFile, openZettel: { id in
      path = NavigationPath()
      tab = .notes
      notes?.open(id)
    }) { destination in
      tab = .study
      filter = ""
      path = destination
    })
  }
}

private struct NotebookConflicts: View {
  let matches: [PendingMarginNote.Match]
  let apply: ([UUID: NotebookConflictResolution]) -> Void
  @Environment(\.dismiss) private var dismiss
  @State private var choices: [UUID: NotebookConflictResolution] = [:]
  @State private var confirming = false

  var body: some View {
    NavigationStack {
      Form {
        Section {
          Text("Merge keeps other cards and imports updates to matching cards and their review records. Replace removes the existing notebook, including its local cards and review history.")
        }
        ForEach(matches) { match in
          Section(match.existing.title) {
            if match.incoming.title != match.existing.title {
              Text("Incoming notebook: " + match.incoming.title)
            }
            Text("Local cards: \(match.localCount) · Incoming cards: \(match.incomingCount)")
              .font(.subheadline).foregroundStyle(.secondary)
            ForEach([NotebookConflictResolution.merge, .replace], id: \.self) { choice in
              Button {
                choices[match.id] = choice
              } label: {
                HStack {
                  Text(choice == .merge ? "Merge" : "Replace")
                  Spacer()
                  if choices[match.id] == choice { Image(systemName: "checkmark") }
                }.contentShape(Rectangle())
              }.accessibilityAddTraits(choices[match.id] == choice ? .isSelected : [])
            }
          }
        }
      }
      .navigationTitle("Notebook Already Exists")
      .navigationBarTitleDisplayMode(.inline)
      .toolbar {
        ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
        ToolbarItem(placement: .confirmationAction) {
          Button("Import") {
            if choices.values.contains(.replace) { confirming = true }
            else { apply(choices) }
          }.disabled(choices.count != matches.count)
        }
      }
      .alert("Replace selected notebooks?", isPresented: $confirming) {
        Button("Replace", role: .destructive) { apply(choices) }
        Button("Cancel", role: .cancel) {}
      } message: {
        Text("Local changes in these notebooks will be lost. This cannot be undone.")
      }
    }
  }
}

private enum ReviewShelfDestination: Hashable {
  case manage(UUID), decks, schedule
}

private struct DeckDirectory: View {
  @EnvironmentObject private var store: Store

  var body: some View {
    List(store.decks) { deck in
      NavigationLink(deck.title, value: ReviewShelfDestination.manage(deck.id))
    }.overlay {
      if store.decks.isEmpty { ContentUnavailableView("No decks", systemImage: "rectangle.stack") }
    }.navigationTitle("Manage decks")
  }
}

private struct ReviewShelf<Tools: View>: View {
  @EnvironmentObject private var store: Store
  @Environment(\.scenePhase) private var phase
  @Binding var query: String
  @Binding var searching: Bool
  @Binding var menu: ReviewShelfMenu?
  let open: (ReviewShelfDestination) -> Void
  let create: () -> Void
  let openTopic: (UUID) -> Void
  @ViewBuilder let tools: () -> Tools
  @AppStorage("reviewSortByName") private var byName = false
  private struct Snapshot: Sendable {
    let items: [ReviewDeckItem]
    let decks: [CardDeck]
  }
  @State private var snapshot: Snapshot?
  @State private var reviewing: ReviewDeckItem?
  @State private var revision = UUID()

  var body: some View {
    Group {
      if let snapshot, let database = store.db {
        ReviewBrowser(items: snapshot.items, customDecks: snapshot.decks, database: database, tagsChanged: {
          store.run { try store.refresh() }
          revision = UUID()
        }, query: $query, searching: $searching,
                      recent: Binding(get: { !byName }, set: { byName = !$0 }), menu: $menu,
                      create: create, start: { reviewing = $0 }, manage: { item in
          if let id = item.deckId { open(.manage(id)) }
          else if let id = item.topicId { openTopic(id) }
        }, remove: { decks in
          guard !store.busy, let db = store.db else { throw DatabaseError.open("Library unavailable.") }
          try db.removeReviewDecks(decks)
          try store.refresh()
          revision = UUID()
        }) {
          headerButton("Manage decks", "rectangle.stack") { open(.decks) }
          headerButton("Study schedule", "calendar.badge.clock") { open(.schedule) }
          tools()
        }
      } else {
        ProgressView("Loading review decks…").frame(maxWidth: .infinity, maxHeight: .infinity)
      }
    }
    .sheet(item: $reviewing, onDismiss: { revision = UUID() }) { item in
      Review(shelf: item).sheetContent
    }
    .onChange(of: phase) { _, next in if next == .active { revision = UUID() } }
    .task(id: revision) {
      guard let db = store.db else { return }
      let work = Task.detached(priority: .userInitiated) {
        try db.transaction {
          let schedule = try StudySchedule.load(db)
          let decks = try db.allDecks()
          let items = try ReviewDeckItem.shelf(decks: decks, notebooks: db.allTopics(), lastReviewed: schedule.last,
                                               deckCounts: { schedule.counts(for: .deck($0)) },
                                               notebookCounts: { schedule.counts(for: .notebook($0)) })
          return Snapshot(items: items, decks: decks)
        }
      }
      do {
        let result = try await withTaskCancellationHandler { try await work.value } onCancel: { work.cancel() }
        if !Task.isCancelled { snapshot = result }
      } catch {
        if !Task.isCancelled { snapshot = Snapshot(items: [], decks: []); store.error = error.localizedDescription }
      }
    }
  }

  private func headerButton(_ title: String, _ icon: String, action: @escaping () -> Void) -> some View {
    Button(action: action) {
      Image(systemName: icon).font(.system(size: 14)).frame(width: 44, height: 44).contentShape(Rectangle())
    }.accessibilityLabel(title)
  }
}

private struct NotebookShelf<Tools: View>: View {
  @EnvironmentObject private var store: Store
  @Binding var query: String
  @Binding var searching: Bool
  @Binding var menu: NotebookShelfMenu?
  let create: () -> Void
  let open: (Topic) -> Void
  @ViewBuilder let tools: () -> Tools
  @AppStorage("recentNotebooks") private var recent = true

  var body: some View {
    NotebookBrowser(topics: store.topics, counts: store.counts, documents: store.books, database: store.db,
                    query: $query, searching: $searching,
                    recent: $recent, menu: $menu, create: create, open: open, rename: { topic, name in
      guard !store.busy, let db = store.db else { throw NotebookShelfError.changed }
      try db.renameShelfNotebook(topic, title: name)
      try store.refresh()
    }, remove: store.removeNotebooks) { book, count in
      ShelfCover(book: book, notebookCount: count)
    } tools: {
      tools()
    }
  }
}

private struct LibrarySearch: View {
  @Binding var switching: Bool
  @EnvironmentObject private var store: Store
  @State private var query = ""

  init(switching: Binding<Bool>, query: String = "") {
    _switching = switching
    _query = State(initialValue: query)
  }

  private func matches(_ title: String) -> Bool { title.localizedCaseInsensitiveContains(query) }
  var body: some View {
    List {
      if !query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty, let db = store.db {
        ZettelMatches(db: db, query: query).id(store.library.id)
        CardMatches(db: db, query: query).id(store.library.id)
        Section("Notebooks") {
          ForEach(store.topics.filter { !$0.isBackup && matches($0.title) }) { topic in
            NavigationLink(topic.title, value: topic.id)
          }
        }
        Section("Review decks") {
          ForEach(store.decks.filter { matches($0.title) }) { deck in
            NavigationLink(deck.title) { DeckDetail(id: deck.id) }
          }
        }
        Section("Bookshelf") {
          ForEach(store.books.filter { matches($0.title) }) { book in
            NavigationLink {
              BookDestination(book: book)
            } label: { Text(book.title) }
          }
        }
      }
    }.navigationTitle("Search library")
      .toolbar {
        Button("Quick Switcher") { switching = true }
      }
      .searchable(text: $query, placement: .navigationBarDrawer(displayMode: .always),
                  prompt: "Notes, cards, tags, notebooks, decks and books")
  }
}

private struct BookDestination: View {
  @EnvironmentObject private var store: Store
  let book: Document
  @State private var topic: Topic?
  var body: some View {
    Group {
      if let topic, let db = store.db { Reader.fromShelf(topic: topic, db: db) }
      else { ProgressView() }
    }.task(id: book.id) {
      guard topic == nil else { return }
      store.run {
        let id = try store.openBook(book)
        topic = store.topics.first { $0.id == id }
      }
    }
  }
}

private struct ZettelMatches: View {
  let db: Database
  let query: String
  @Environment(\.zettelNavigation) private var navigation
  @State private var previews: [String: ZettelRowPreview] = [:]
  @State private var matches: [ZettelNote] = []
  @State private var offset = 0
  @State private var next: Int?
  @State private var error: String?

  private struct Request: Equatable {
    let query: String
    let offset: Int
  }

  var body: some View {
    Section("Zettel Notes") {
      if let error { Text(error).foregroundStyle(.red) }
      ForEach(matches) { note in
        Button { navigation?.open(.existing(note)) } label: {
          ZettelRow(note: note, preview: previews[ZettelListItem.note(note).id] ?? ZettelRowPreview(.note(note)), kind: note.kind.rawValue.capitalized)
        }.buttonStyle(.plain).accessibilityIdentifier("zettelMatch." + note.id.uuidString)
      }
      if let next { Button("Show more notes") { offset = next } }
    }
    .onChange(of: query) { _, _ in
      offset = 0
      next = nil
      matches = []
    }
    .task(id: Request(query: query, offset: offset)) {
      do {
        let start = offset
        if start == 0 { try await Task.sleep(for: .milliseconds(150)) }
        let (page, rows) = try await db.zettelRead { [query] in
          let page = try $0.notesPage(.zettels, offset: start, limit: 40, query: query)
          return (page, try $0.rowPreviews(page.items))
        }
        guard !Task.isCancelled else { return }
        if start == 0 { matches = []; previews = [:] }
        previews.merge(rows) { _, new in new }
        matches += page.items.map(\.note)
        next = page.next
        error = nil
      } catch { if !Task.isCancelled { self.error = error.localizedDescription } }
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
      let matches = try await db.zettelRead { try $0.searchCards(query: term, limit: count) }
      try Task.checkCancellation()
      cards = matches
      error = nil
    } catch {
      if !Task.isCancelled { self.error = error.localizedDescription }
    }
  }
}

#if DEBUG
private let mathSample = #"""
Estimate $\mu$ from samples.
$$\bar{x}=\frac{1}{n}\sum_{i=1}^n x_i$$
```python
def mean(xs):
    return sum(xs) / len(xs)
```
$\missingcommand{n}$
"""#
#endif
