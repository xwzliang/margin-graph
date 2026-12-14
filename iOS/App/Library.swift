import AVFoundation
import Combine
import PDFKit
import SwiftUI
import UniformTypeIdentifiers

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
  @StateObject private var store = Store()
  var body: some Scene {
    WindowGroup { root(nil) }
    WindowGroup("Study", for: NotebookWindow.self) { request in
      root(request.wrappedValue)
    }
  }

  private func root(_ window: NotebookWindow?) -> some View {
    Shelf(window: window).environmentObject(store).tint(.teal)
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

@MainActor final class Store: ObservableObject {
  let notebookChanges = PassthroughSubject<(topic: UUID, source: ObjectIdentifier), Never>()
  let bibliographies = Bibliographies()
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
  private let isolated = CommandLine.arguments.contains("-isolatedStudyTest")
  @Published private(set) var defaultLibraryID: UUID?

  init(defaults: UserDefaults = .standard) {
    self.defaults = defaults
    guard !isolated else { return }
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
    guard !isolated else { return }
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
    guard !isolated else { return }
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
      if CommandLine.arguments.contains("-isolatedStudyTest") {
        UIView.setAnimationsEnabled(false)
        run {
          let fixture = try Database(inMemory: true)
          db = fixture
          try FileManager.default.createDirectory(
            at: library.root, withIntermediateDirectories: true)
          if CommandLine.arguments.contains("-sampleLegacySnapshot") {
            let snapshot = try sampleLegacySnapshot(in: library)
            try activate(library, library.open(copy: snapshot))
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
          if CommandLine.arguments.contains("-sampleEPUB") {
            load(try sampleEPUB(in: library.root))
            return
          }
          if CommandLine.arguments.contains("-dropIntoFolder") {
            try fixture.insertFolder(DocumentFolder(name: "Reading"))
          }
          let sample = try samplePDF(numbered: CommandLine.arguments.contains("-samplePageNumbers"))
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
            let source = Library(id: UUID())
            defaults.set("Reading", forKey: source.id.uuidString)
            let connection = try source.open()
            try activate(source, connection)
            load(sample) { book in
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
              var observation = NoteCard(topicId: topic.id, bookMD5: book.md5, title: "Observation",
                                         notesText: "What did we see?", startPage: 0)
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
              for card in [observation, evidence] { try fixture.insertCard(card) }
              if !hierarchy {
                try fixture.insertLink(CardLink(topicId: topic.id, sourceCardId: observation.id,
                                                targetCardId: evidence.id, label: "Supports"))
                try fixture.insertLink(CardLink(topicId: topic.id, sourceCardId: evidence.id,
                                                targetCardId: observation.id, label: "Refers back"))
              }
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
          } else if CommandLine.arguments.contains("-sampleReview") || CommandLine.arguments.contains("-sampleEndpointPassage") {
            load(sample) { book in
              guard let topic = try fixture.allTopics().first else { return }
              let pages = Pages()
              pages.show(book, library: self.library, cards: [], page: 1)
              let selection = pages.view.document?.findString("Active recall", withOptions: []).first
              pages.view.setCurrentSelection(selection, animate: false)
              var card = try pages.excerpt(topic: topic.id)
              if CommandLine.arguments.contains("-sampleEndpointPassage"), let line = card.highlightRects.first {
                card.title = "Legacy passage"
                card.startPos = CGPoint(x: line.bounds.minX + 1, y: line.bounds.midY)
                card.endPos = CGPoint(x: line.bounds.maxX - 1, y: line.bounds.midY)
                card.highlightRects = []
              }
              card.notesText = "Recall the idea before checking your notes."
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
    let c = try db.cardCountsByTopic()
    documentCounts = try db.cardCountsByDocument()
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
          try next.importMarginNote(url)
        }.value
        try activate(next, connection)
        if !CommandLine.arguments.contains("-isolatedStudyTest") {
          defaults.set(url.deletingPathExtension().lastPathComponent + " · " + next.id.uuidString.prefix(4),
                       forKey: next.id.uuidString)
        }
        opened(topics.count == 1 ? topics.first?.id : nil)
        if missing > 0 { error = "Opened a separate library. Unavailable documents or images: " + String(missing) + "." }
      } catch { self.error = error.localizedDescription }
    }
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
            try await current.importSource(
              url, db: db, replacing: book, topic: topic, folder: folder)
          }.value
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
  let window: NotebookWindow?
  @State private var deliveredWindow = false
  @EnvironmentObject var store: Store
  @State private var picking = false
  private enum Selection {
    case source, shelfBook, snapshot, importFolder, exportFolder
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
  @State private var tab = MainNavigationTab.document
  @State private var folder: UUID?
  @State private var importedBook: UUID?
  @State private var newPDFs: NewPDFs?
  private struct ImportedStudy: Hashable { let topic: UUID }
  private struct OpenedBook: Hashable {
    let topic: UUID
    let delivery = UUID()
  }
  @State private var managingLibraries = false
  @State private var showingHelp = false
  @Environment(\.colorScheme) private var scheme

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

  private func libraryItem(_ item: Library, in libraries: [Library]) -> some View {
    let current = item.id == store.library.id
    return Button {
      store.open(item)
    } label: {
      Label(item.displayName(in: libraries),
            systemImage: current ? "checkmark" : item.id == store.defaultLibraryID ? "star.fill" : "books.vertical")
    }
    .disabled(current)
  }

  private func libraries(sidebar: Bool) -> some View {
    Menu {
      Section("Libraries") {
        marginNoteImport
        if !store.libraries.isEmpty {
          Menu(RecentLibraries.title, systemImage: "clock") {
            let libraries = store.libraries
            let recent = store.recentLibraries
            let others = libraries.filter { item in !recent.contains { $0.id == item.id } }
            ForEach(recent) { libraryItem($0, in: libraries) }
            if !others.isEmpty {
              Section("Other Libraries") {
                ForEach(others) { libraryItem($0, in: libraries) }
              }
            }
          }.menuOrder(.fixed)
        }
        Button(LibraryCommand.manage.rawValue, systemImage: "gearshape") { managingLibraries = true }
        if let target = store.defaultLibrary, target.id != store.library.id {
          Button("Switch to Default Library", systemImage: "house.fill") { store.open(target) }
        }
        if sidebar {
          Button("Import Document…", systemImage: "square.and.arrow.down", action: importDocument)
          Button("Help & Feedback", systemImage: "questionmark.circle") { showingHelp = true }
        }
      }
      Section {
        newLibrary
        let originals = store.library.originalPackages
        if originals.count == 1, let original = originals.first {
          Button("Share original MarginNote file") { shareOriginal(original) }
        } else if !originals.isEmpty {
          Menu("Share original MarginNote file") {
            ForEach(originals, id: \.self) { original in
              let parent = original.deletingLastPathComponent().lastPathComponent
              let label = parent == "Original" ? "First import" : String(parent.prefix(19)).replacingOccurrences(of: "T", with: " ") + " UTC"
              Button {
                shareOriginal(original)
              } label: {
                Text(verbatim: original.lastPathComponent)
                Text(verbatim: label)
              }
            }
          }
        }
        Button("Import library folder") { importLibrary(.importFolder) }
        Button("Export library with files") {
          selection = .exportFolder
          picking = true
        }
        Button("Import SQLite snapshot") { importLibrary(.snapshot) }
        Button("Share database snapshot") {
          store.run {
            let file = try SharedFile("MarginGraph.sqlite")
            try store.db?.writeSnapshot(to: file.url)
            share = file
          }
        }
      }
    } label: {
      if sidebar {
        Image(systemName: "ellipsis").font(.system(size: 16, weight: .bold))
          .frame(width: 44, height: 44).contentShape(Rectangle())
      } else {
        Label("Libraries", systemImage: "books.vertical")
      }
    }.menuOrder(.fixed)
  }

  private func navigation(wide: Bool, short: Bool = false) -> some View {
    let layout = wide ? AnyLayout(VStackLayout(spacing: 0)) : AnyLayout(HStackLayout(spacing: 0))
    return layout {
      NavigationLink { LibrarySearch() } label: {
        Image(systemName: "magnifyingglass").font(.system(size: 17))
          .frame(maxWidth: .infinity, minHeight: 44).contentShape(Rectangle())
      }.accessibilityLabel("Search library").padding(.top, wide && !short ? 28 : 0)
      if wide { Spacer(minLength: 0) }
      ForEach(MainNavigationTab.allCases) { item in
        Button { tab = item } label: {
          if wide {
            ShelfTabLabel(tab: item, isSelected: tab == item, verticalPadding: short ? 3 : 10)
              .frame(minHeight: 44)
              .fixedSize(horizontal: false, vertical: short)
          } else {
            VStack(spacing: 4) {
              Image(systemName: item.icon).font(.system(size: 19, weight: .medium))
              Text(item.rawValue).font(.caption2).lineLimit(1).minimumScaleFactor(0.75)
            }.frame(maxWidth: .infinity, minHeight: 54)
              .foregroundStyle(tab == item ? MarginNoteTheme.sidebarTextActive : MarginNoteTheme.sidebarTextInactive)
              .background(tab == item ? MarginNoteTheme.sidebarActiveBackground : .clear)
              .overlay(alignment: .top) {
                if tab == item { MarginNoteTheme.sidebarActiveIndicator.frame(height: 3) }
              }.contentShape(Rectangle())
          }
        }.accessibilityLabel(item.rawValue).accessibilityIdentifier("library-" + item.rawValue)
          .accessibilityAddTraits(tab == item ? .isSelected : []).padding(.vertical, wide && !short ? 3 : 0)
      }
      if wide {
        Spacer(minLength: 0)
        Button { showingHelp = true } label: {
          Image(systemName: "questionmark").font(.system(size: 16, weight: .bold))
            .frame(width: 44, height: 44)
        }.accessibilityLabel("Library help")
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
          try PendingMarginNote(url, into: target, db: db)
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
  @AppStorage("recentNotebooks") private var recent = true

  private var wideHeader: some View {
    HStack(spacing: 12) {
      if tab == .study {
        Button("New") { creating = "notebook" }.frame(minWidth: 44, minHeight: 44)
      } else {
        Text(tab.rawValue).fontWeight(.medium)
      }
      Spacer()
      TextField("Search " + tab.rawValue, text: $filter).textFieldStyle(.roundedBorder)
        .frame(maxWidth: 230)
      Spacer()
      if tab == .study {
        Picker("Sort notebooks", selection: $recent) {
          Text("Recent").tag(true)
          Text("Name").tag(false)
        }.pickerStyle(.segmented).frame(width: 130)
      }
      addMenu(wide: true)
    }.font(.system(size: 13)).padding(.horizontal, 24).frame(minHeight: 54)
  }

  @ViewBuilder private func section(wide: Bool, short: Bool) -> some View {
    switch tab {
    case .document:
      Bookshelf(current: $folder, importBook: importDocument, importedBook: $importedBook, newPDFs: $newPDFs,
                wide: wide, short: short, manageLibraries: { managingLibraries = true })
    case .study:
      NotebookShelf(query: $filter).navigationTitle("Study")
    case .review:
      ReviewShelf(query: $filter, open: { path.append($0) }) {
        if wide {
          Menu { addItems } label: { Text("New").frame(minWidth: 44, minHeight: 44) }
            primaryAction: { creating = "deck" }
            .accessibilityLabel("New deck")
        } else {
          Button { creating = "deck" } label: { Text("New").frame(minWidth: 44, minHeight: 44) }
            .accessibilityLabel("New deck")
        }
      }.navigationTitle("Review")
    case .reference:
      ReferenceShelf(files: store.bibliographies, query: $filter, wide: wide, short: short) { addMenu(wide: true) }
        .environmentObject(store.literatureFolder).navigationTitle("Reference")
    }
  }

  var body: some View {
    NavigationStack(path: $path) {
      GeometryReader { geometry in
        let wide = geometry.size.width >= 652
        HStack(spacing: 0) {
          if wide && geometry.size.height >= 430 {
            navigation(wide: true)
          } else if wide {
            // Preserve the shelf and search field when the keyboard leaves less
            // height than the tabs, search, help and library controls require.
            ScrollView(.vertical, showsIndicators: false) {
              navigation(wide: true, short: true)
                .frame(minHeight: geometry.size.height)
            }.scrollBounceBehavior(.basedOnSize)
              .frame(width: MarginNoteTheme.sidebarWidth)
              .background(MarginNoteTheme.sidebarBackground.ignoresSafeArea(edges: .bottom))
          }
          VStack(spacing: 0) {
            if tab == .study {
              if wide { wideHeader }
              else {
                TextField("Search " + tab.rawValue, text: $filter)
                  .textFieldStyle(.roundedBorder).padding(.horizontal, 16).padding(.vertical, 6)
              }
              Divider()
            }
            section(wide: wide, short: geometry.size.height < 500).frame(maxWidth: .infinity, maxHeight: .infinity)
            #if DEBUG
            if CommandLine.arguments.contains("-isolatedStudyTest"), CommandLine.arguments.contains("-sampleDrop"),
               !store.books.contains(where: { $0.title == "Shoreline" }) {
              ShelfDropSample().fixedSize().padding(12)
            }
            #endif
            if !wide { navigation(wide: false) }
          }
        }.toolbar(wide ? .hidden : .visible, for: .navigationBar)
          .toolbar {
            if !wide {
              ToolbarItem(placement: .topBarLeading) { libraries(sidebar: false) }
              ToolbarItem(placement: .primaryAction) { addMenu(wide: false) }
            }
          }
          .onChange(of: tab) { _, _ in filter = "" }
      }
      .id(store.library.id)
      .background(scheme == .dark ? Color(uiColor: .systemBackground) : MarginNoteTheme.shelfBackground)
      .toolbarBackground(scheme == .dark ? Color(uiColor: .systemBackground) : MarginNoteTheme.headerBarBackground, for: .navigationBar)
      .toolbarBackground(.visible, for: .navigationBar)
      .navigationBarTitleDisplayMode(.inline)
      .navigationDestination(isPresented: $showingHelp) {
        List {
          Text("Document opens books and folders. Use the menu under a cover to move or rename it.")
          Text("Study opens notebooks. On a wide screen, select a card to see its source and use the pencil to edit it.")
          Text("Review shows decks and the study schedule. Reference manages bibliographies and notebook citations.")
          Text("Use the magnifying glass to search across the library.")
        }.navigationTitle("Library help")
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
          Reader(topic: topic, db: db).id(book.delivery)
        }
      }
      .navigationDestination(for: ImportedStudy.self) { imported in
        if let topic = store.topics.first(where: { $0.id == imported.topic }), let db = store.db {
          Reader(topic: topic, db: db, initialStudySplit: true)
        }
      }
      .navigationDestination(for: UUID.self) { id in
        if let topic = store.topics.first(where: { $0.id == id }), let db = store.db {
          Reader(topic: topic, db: db)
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
            case "deck":
              if let deck = try store.db?.createDeck(title: name) {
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
    .disabled(managingLibraries)
    .allowsHitTesting(!managingLibraries)
    .accessibilityHidden(managingLibraries)
    .overlay {
      if managingLibraries {
        MobileLibraryManager(presented: $managingLibraries) {
          newLibrary
          marginNoteImport
          Button("Import library folder") { importLibrary(.importFolder) }
          Button("Import SQLite snapshot") { importLibrary(.snapshot) }
        }
      }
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
    .fileImporter(isPresented: $pickingPackage, allowedContentTypes: [.data]) { result in
      store.run { openPackage(try result.get(), current: intoCurrent) }
    }
    .onChange(of: store.library.id, initial: true) { old, current in
      if old != current {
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
    .modifier(OfferPDFHighlights(batch: $newPDFs) { topic in
      tab = .study
      filter = ""
      path = NavigationPath([ImportedStudy(topic: topic)])
    })
    .modifier(NotebookNavigation(createdTopic: $createdTopic, managingLibraries: $managingLibraries,
                                 choosingDestination: $choosingDestination, mountedLibrary: mountedLibrary,
                                 folder: tab == .document ? folder : nil,
                                 blocked: picking || pickingPackage || pending != nil || newPDFs != nil,
                                 openFile: openFile) { destination in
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

private struct ReviewShelf<NewDeck: View>: View {
  @EnvironmentObject private var store: Store
  @Environment(\.scenePhase) private var phase
  @Binding var query: String
  let open: (ReviewShelfDestination) -> Void
  @ViewBuilder let newDeck: () -> NewDeck
  @AppStorage("reviewSortByName") private var byName = false
  @State private var items: [ReviewDeckItem]?
  @State private var reviewing: ReviewDeckItem?
  @State private var searching = false
  @State private var onlyDue = false
  @State private var revision = UUID()
  @FocusState private var focus: Bool

  var body: some View {
    VStack(spacing: 0) {
      HStack(spacing: 0) {
        newDeck()
        Spacer()
        Menu {
          Picker("Show decks", selection: $onlyDue) {
            Text("All").tag(false)
            Text("Due").tag(true)
          }
        } label: {
          HStack(spacing: 4) {
            Text(onlyDue ? "Due" : "All")
            Image(systemName: "arrowtriangle.down.fill").font(.system(size: 8))
          }.frame(minHeight: 44)
        }.accessibilityLabel("Filter review decks").accessibilityValue(onlyDue ? "Due" : "All")
        Spacer()
        headerButton("Search review decks", "magnifyingglass") {
          searching.toggle()
          if !searching { query = "" }
        }
        headerButton("Manage decks", "list.bullet") { open(.decks) }
        headerButton("Study schedule", "calendar.badge.clock") { open(.schedule) }
      }.buttonStyle(.plain).font(.system(size: 13))
        .padding(.horizontal, 24).padding(.vertical, 4)
      if searching {
        HStack {
          Image(systemName: "magnifyingglass").foregroundStyle(.secondary)
          TextField("Search card decks…", text: $query).focused($focus)
            .autocorrectionDisabled().textInputAutocapitalization(.never)
          Button("Cancel") { searching = false; query = "" }
        }.font(.system(size: 13)).padding(10)
          .background(Color.secondary.opacity(0.08), in: RoundedRectangle(cornerRadius: 8))
          .padding(.horizontal, 24).padding(.bottom, 8).onAppear { focus = true }
      }
      if let items {
        ReviewDeckGrid(decks: onlyDue ? items.filter { $0.dueCount > 0 } : items, query: query, byName: $byName,
                       emptyTitle: onlyDue ? "No decks due" : "No Flashcard Decks") { item in
          ReviewDeckTile(deck: item, start: {
            focus = false
            reviewing = item
          }) {
            if let id = item.deckId {
              Button { open(.manage(id)) } label: { moreIcon }
                .accessibilityLabel("Manage " + item.title)
            } else {
              NavigationLink(value: item.id) { moreIcon }
                .accessibilityLabel("Open notebook " + item.title)
            }
          }.buttonStyle(.plain)
        }
      } else {
        ProgressView("Loading review decks…").frame(maxWidth: .infinity, maxHeight: .infinity)
      }
    }
    .sheet(item: $reviewing, onDismiss: { revision = UUID() }) { item in
      Review(topic: item.topicId, deck: item.deckId).sheetContent
    }
    .onChange(of: phase) { _, next in if next == .active { revision = UUID() } }
    .task(id: revision) {
      guard let db = store.db else { return }
      let work = Task.detached(priority: .userInitiated) {
        try db.transaction {
          let schedule = try StudySchedule.load(db)
          return try ReviewDeckItem.shelf(decks: db.allDecks(), notebooks: db.allTopics(), lastReviewed: schedule.last,
                                          deckCounts: { schedule.counts(for: .deck($0)) },
                                          notebookCounts: { schedule.counts(for: .notebook($0)) })
        }
      }
      do {
        let result = try await withTaskCancellationHandler { try await work.value } onCancel: { work.cancel() }
        if !Task.isCancelled { items = result }
      } catch {
        if !Task.isCancelled { items = []; store.error = error.localizedDescription }
      }
    }
  }

  private var moreIcon: some View {
    Image(systemName: "ellipsis").font(.system(size: 9, weight: .bold)).foregroundStyle(.secondary)
      .frame(width: 44, height: 36).contentShape(Rectangle())
  }

  private func headerButton(_ title: String, _ icon: String, action: @escaping () -> Void) -> some View {
    Button(action: action) {
      Image(systemName: icon).font(.system(size: 14)).frame(width: 44, height: 44).contentShape(Rectangle())
    }.accessibilityLabel(title)
  }
}

private struct NotebookShelf: View {
  @EnvironmentObject private var store: Store
  @Binding var query: String
  @AppStorage("recentNotebooks") private var recent = true

  var body: some View {
    let books = Dictionary(store.books.map { ($0.md5, $0) }, uniquingKeysWith: { first, _ in first })
    let topics = store.topics.filter { query.isEmpty || $0.title.localizedCaseInsensitiveContains(query) }
      .sorted {
        if recent && $0.updatedAt != $1.updatedAt { return $0.updatedAt > $1.updatedAt }
        return $0.title.localizedStandardCompare($1.title) == .orderedAscending
      }
    ShelfGrid {
      ForEach(topics) { topic in
        let book = topic.lastDocumentMD5.flatMap { books[$0] }
          ?? topic.bookMD5List.lazy.compactMap { books[$0] }.first
        let count = store.counts[topic.id, default: 0]
        let detail = count == 1 ? "1 card" : "\(count) cards"
        NavigationLink(value: topic.id) {
          VStack(spacing: 6) {
            ShelfCover(book: book, notebookCount: count)
            ShelfTitle(title: topic.title)
          }.contentShape(Rectangle())
        }.buttonStyle(.plain).accessibilityLabel(topic.title + ", " + detail)
          .contextMenu { CopyDeepLink(url: DeepLinkHandler.url(forTopic: topic.id), title: "Copy Notebook Link") }
      }
    }.overlay {
      if topics.isEmpty {
        ContentUnavailableView(query.isEmpty ? "Create a notebook with +" : "No matching notebooks",
                               systemImage: "book.closed")
      }
    }
      .toolbar {
        Menu {
          Picker("Sort notebooks", selection: $recent) {
            Text("Recently updated").tag(true)
            Text("Title").tag(false)
          }
        } label: { Label("Sort notebooks", systemImage: "arrow.up.arrow.down") }
      }
  }
}

private struct LibrarySearch: View {
  @EnvironmentObject private var store: Store
  @State private var query = ""
  private func matches(_ title: String) -> Bool { title.localizedCaseInsensitiveContains(query) }
  var body: some View {
    List {
      if !query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty, let db = store.db {
        CardMatches(db: db, query: query).id(store.library.id)
        Section("Notebooks") {
          ForEach(store.topics.filter { matches($0.title) }) { topic in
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
      .searchable(text: $query, placement: .navigationBarDrawer(displayMode: .always),
                  prompt: "Cards, tags, notebooks, decks and books")
  }
}

private struct BookDestination: View {
  @EnvironmentObject private var store: Store
  let book: Document
  @State private var topic: Topic?
  var body: some View {
    Group {
      if let topic, let db = store.db { Reader(topic: topic, db: db) }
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
