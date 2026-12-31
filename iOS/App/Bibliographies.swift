import SwiftUI
import UniformTypeIdentifiers

// A bibliography edit targets the exact file version shown in the editor.
// Even a change outside the entry can change the expansion of a BibTeX macro.
struct BibliographyFile: Sendable {
  let url: URL
  let bytes: Data
  let entries: [BibTeXEntry]

  static func open(_ url: URL) throws -> Self {
    guard ["bib", "bibtex"].contains(url.pathExtension.lowercased()) else {
      throw DatabaseError.open("Choose a .bib or .bibtex bibliography.")
    }
    return try ReferenceUpdate.coordinated(url, writing: false) { actual in
      let (bytes, text) = try ReferenceUpdate.read(actual)
      return Self(url: url, bytes: bytes, entries: try BibTeXLibrary.parsedFile(text).entries)
    }
  }

  enum Change: Sendable {
    case save(BibTeXEntry, replacing: BibTeXEntry?)
    case delete(BibTeXEntry)
  }

  func applying(_ change: Change) throws -> Self {
    try ReferenceUpdate.coordinated(url, writing: true) { actual in
      let (current, text) = try ReferenceUpdate.read(actual)
      guard current == bytes else {
        throw DatabaseError.open("This bibliography changed in Files. Reload it before editing again.")
      }
      let library = try BibTeXLibrary.parsedFile(text)
      let updated: Data
      switch change {
      case let .save(entry, original): updated = try library.saving(entry, replacing: original)
      case let .delete(entry): updated = try library.deleting(entry)
      }
      let parsed = try BibTeXLibrary.parsedFile(String(decoding: updated, as: UTF8.self))
      if updated != current { try updated.write(to: actual, options: .atomic) }
      return Self(url: url, bytes: updated, entries: parsed.entries)
    }
  }
}

@MainActor final class Bibliographies: ObservableObject {
  struct Tab: Codable, Identifiable {
    let id: UUID
    var name: String
    var bookmark: Data?
    var selectedKey: String?

    func resolve(_ current: URL?) throws -> URL {
      if let current { return current }
      guard let bookmark else { throw DatabaseError.open("Reopen " + name + " in Files.") }
      var stale = false
      return try URL(resolvingBookmarkData: bookmark, options: [.withoutUI], relativeTo: nil,
                     bookmarkDataIsStale: &stale)
    }
  }

  private struct Saved: Codable {
    var tabs: [Tab]
    var active: UUID?
  }

  private let defaults: UserDefaults?
  private let key = "Reference.openBibliographies"
  private var urls: [UUID: URL] = [:]
  private let attachmentKey = "Reference.pdfBookmarks"
  private var attachments: [String: [String: Data]] = [:]
  private var sessionPDFs: [String: [String: URL]] = [:]
  @Published private(set) var tabs: [Tab] = []
  var openFileURLs: [URL] { tabs.compactMap { urls[$0.id] } }
  @Published private(set) var active: UUID?
  @Published private(set) var file: BibliographyFile?
  @Published private(set) var busy = false
  @Published var message: String?

  init(defaults: UserDefaults? = CommandLine.arguments.contains("-isolatedStudyTest") ? nil : .standard) {
    self.defaults = defaults
    attachments = defaults?.dictionary(forKey: attachmentKey) as? [String: [String: Data]] ?? [:]
    if let data = defaults?.data(forKey: key), let saved = try? JSONDecoder().decode(Saved.self, from: data) {
      tabs = saved.tabs
      active = saved.active
    }
  }

  private func persist() {
    let remembered = tabs.filter { $0.bookmark != nil }
    let selected = remembered.contains { $0.id == active } ? active : nil
    defaults?.set(try? JSONEncoder().encode(Saved(tabs: remembered, active: selected)), forKey: key)
  }

  var selectedKey: String? {
    get { tabs.first { $0.id == active }?.selectedKey }
    set {
      guard let index = tabs.firstIndex(where: { $0.id == active }) else { return }
      tabs[index].selectedKey = newValue
      persist()
    }
  }

  func run(_ operation: @escaping @MainActor () async throws -> Void) {
    guard !busy else { return }
    busy = true
    message = nil
    Task {
      defer { busy = false }
      do { try await operation() } catch { message = error.localizedDescription }
    }
  }

  private nonisolated static func bookmark(for url: URL) -> Data? {
    withFile(url) { try? url.bookmarkData(options: .minimalBookmark, includingResourceValuesForKeys: nil, relativeTo: nil) }
  }

  // Keep provider grants local. A desktop file field can help match a book,
  // but cannot authorize opening a path supplied by an imported bibliography.
  func attachment(in file: URL, key: String) async -> URL? {
    let path = file.standardizedFileURL.path
    if let url = sessionPDFs[path]?[key] { return url }
    guard let data = attachments[path]?[key] else { return nil }
    let resolved = await Task.detached(priority: .userInitiated) { () -> (URL, Data?)? in
      var stale = false
      guard let url = try? URL(resolvingBookmarkData: data, options: [.withoutUI], relativeTo: nil,
                               bookmarkDataIsStale: &stale) else { return nil }
      return (url, stale ? Self.bookmark(for: url) : nil)
    }.value
    guard attachments[path]?[key] == data, let (url, refreshed) = resolved else { return nil }
    if let refreshed { remember(url, bookmark: refreshed, in: file, key: key) }
    return url
  }

  private func remember(_ url: URL?, bookmark: Data?, in file: URL, key: String) {
    let path = file.standardizedFileURL.path
    sessionPDFs[path, default: [:]][key] = url
    attachments[path, default: [:]][key] = bookmark
    if attachments[path]?.isEmpty == true { attachments[path] = nil }
    defaults?.set(attachments, forKey: attachmentKey)
  }

  private func loadTab(_ url: URL, replacing id: UUID? = nil) async throws -> (UUID, BibliographyFile) {
    let (loaded, bookmark) = try await Task.detached(priority: .userInitiated) {
      let file = try BibliographyFile.open(url)
      let bookmark = Self.bookmark(for: url)
      return (file, bookmark)
    }.value
    let existing = urls.first { $0.value.standardizedFileURL == url.standardizedFileURL }?.key
    let target = id ?? existing ?? tabs.first(where: { bookmark != nil && $0.bookmark == bookmark })?.id ?? UUID()
    var tab = Tab(id: target, name: url.lastPathComponent, bookmark: bookmark)
    if let index = tabs.firstIndex(where: { $0.id == target }) {
      let previous = tabs[index].selectedKey
      let matches = loaded.entries.filter { $0.key == previous }
      tab.selectedKey = matches.count == 1 ? previous : nil
      tabs[index] = tab
    } else { tabs.append(tab) }
    urls[target] = url
    if bookmark == nil { message = "This provider only allowed access for this session. Reopen the file next time." }
    return (target, loaded)
  }

  // Separate cloud libraries each have a file named OpenCloud.bib.
  func contains(_ url: URL) -> Bool {
    tabs.contains { tab in
      (try? tab.resolve(urls[tab.id]).standardizedFileURL) == url.standardizedFileURL
    }
  }

  /// Keeps the Reference tab aligned with the canonical file updated by Cloud Sync.
  /// Replaces a stale/inaccessible tab sharing the same filename instead of duplicating it.
  func reloadFromCloud(_ url: URL) async throws {
    if let match = tabs.first(where: { (try? $0.resolve(urls[$0.id]).standardizedFileURL) == url.standardizedFileURL }) {
      if active == match.id || file?.url.standardizedFileURL == url.standardizedFileURL {
        try await open(url, replacing: match.id)
      }
      return
    }
    let staleSameName = tabs.first { tab in
      guard tab.name.lowercased() == url.lastPathComponent.lowercased() else { return false }
      guard let resolved = try? tab.resolve(urls[tab.id]) else { return true }
      let scoped = resolved.startAccessingSecurityScopedResource()
      let exists = FileManager.default.fileExists(atPath: resolved.path)
      if scoped { resolved.stopAccessingSecurityScopedResource() }
      return !exists
    }
    try await open(url, replacing: staleSameName?.id)
  }

  func open(_ url: URL, replacing id: UUID? = nil) async throws {
    let (target, loaded) = try await loadTab(url, replacing: id)
    active = target
    file = loaded
    persist()
  }

  // Open Files selections in picker order. Only publish the first readable
  // file as active, so later tabs cannot reset the editor or search.
  func openSelection(_ selection: [URL]) async {
    var opened = false
    var failures: [String] = []
    var seen = Set<URL>()
    for url in selection where seen.insert(url.standardizedFileURL).inserted {
      do {
        let (id, loaded) = try await loadTab(url)
        if !opened {
          active = id
          file = loaded
          opened = true
        }
      } catch { failures.append(url.lastPathComponent + " — " + error.localizedDescription) }
    }
    if opened { persist() }
    if !failures.isEmpty { message = failures.joined(separator: "\n") }
  }

  func quickEntries() async -> [BibTeXEntry] {
    let work = Task.detached(priority: .userInitiated) { [tabs, active, urls] in
      let ordered = tabs.filter { $0.id == active } + tabs.filter { $0.id != active }
      return ordered.flatMap { tab -> [BibTeXEntry] in
        guard !Task.isCancelled, let url = try? tab.resolve(urls[tab.id]) else { return [] }
        return (try? BibliographyFile.open(url).entries) ?? []
      }
    }
    return await withTaskCancellationHandler { await work.value } onCancel: { work.cancel() }
  }

  func openCitation(_ key: String) async throws {
    let match = await Task.detached(priority: .userInitiated) { [tabs, active, urls] () -> (UUID, BibliographyFile)? in
      let ordered = tabs.filter { $0.id == active } + tabs.filter { $0.id != active }
      for tab in ordered {
        guard let url = try? tab.resolve(urls[tab.id]), let file = try? BibliographyFile.open(url),
              file.entries.contains(where: { $0.key == key }) else { continue }
        return (tab.id, file)
      }
      return nil
    }.value
    guard let (id, loaded) = match else {
      message = "Could not find “\(key)” in the open bibliographies."
      return
    }
    active = id
    file = loaded
    selectedKey = key
  }

  func select(_ id: UUID?) async throws {
    active = id
    file = nil
    persist()
    guard let id else { return }
    guard let tab = tabs.first(where: { $0.id == id }) else { return }
    let url = try await Task.detached(priority: .userInitiated) { [current = urls[id]] in
      try tab.resolve(current)
    }.value
    try await open(url, replacing: id)
  }

  func bibliography(for document: Document, database: Database, topicID: UUID,
                    includesNotebookLink: Bool, localPDF: URL) async throws -> [DocumentBibliographyEntry] {
    try await Task.detached(priority: .userInitiated) { [tabs, urls] in
      // Fast path: when a saved link already exists, resolve only the matching
      // tab and scan only that citation key without touching unrelated files.
      let citations = try database.referenceStudyCitations(
        bookMD5: document.md5, topicID: topicID, includesNotebookLink: includesNotebookLink
      )
      if !citations.isEmpty {
        var fastSaved = [DocumentBibliographyEntry]()
        var firstError: Error?
        for citation in citations {
          let targetPath = citation.bibliography.standardizedFileURL.path
          guard let tab = tabs.first(where: { urls[$0.id]?.standardizedFileURL.path == targetPath }) else { continue }
          do {
            let url = try tab.resolve(urls[tab.id])
            if let entry = try BibTeXLibrary.findEntry(key: citation.key, in: url) {
              fastSaved.append(DocumentBibliographyEntry(bibliography: citation.bibliography, entry: entry))
            }
          } catch {
            if firstError == nil { firstError = error }
          }
        }
        if !fastSaved.isEmpty { return fastSaved }
        if firstError == nil {
          // Fall back to full tab resolution in case bookmark URL changed.
        }
      }
      var resolutionError: Error?
      let files = tabs.compactMap { tab -> URL? in
        do { return try tab.resolve(urls[tab.id]) }
        catch {
          if resolutionError == nil { resolutionError = error }
          return nil
        }
      }
      let records = try await DocumentBibliographyEntry.records(for: document, database: database, topicID: topicID,
        includesNotebookLink: includesNotebookLink, files: files, localPDF: localPDF,
        readEntry: { requested, key in
          guard let url = files.first(where: { $0.standardizedFileURL.path == requested.standardizedFileURL.path })
          else { throw DatabaseError.open("Reopen " + requested.lastPathComponent + " in Reference.") }
          return try BibTeXLibrary.findEntry(key: key, in: url)
        }) { requested in
          guard let url = files.first(where: { $0.standardizedFileURL.path == requested.standardizedFileURL.path })
          else { throw DatabaseError.open("Reopen " + requested.lastPathComponent + " in Reference.") }
          return try BibliographyFile.open(url).entries
        }
      if records.isEmpty, !document.isMedia, let resolutionError { throw resolutionError }
      return records
    }.value
  }

  func generateBibliography(for document: Document, database: Database, topicID: UUID,
                            localPDF: URL) async throws -> DocumentBibliographyEntry? {
    guard let targetTab = tabs.first(where: { $0.id == active }) ?? tabs.first else {
      throw DatabaseError.open("Open or create a BibTeX file in Reference first.")
    }
    let resolvedTarget = try await Task.detached(priority: .userInitiated) { [current = urls[targetTab.id]] in
      try targetTab.resolve(current)
    }.value
    let records = try await catalog()
    let entries = records.map { $0.1 }
    let title = document.title
    let titleMatch = ReferenceMetadata.match(ReferenceMetadata(fields: ["title": title]), in: entries, fileURL: localPDF)
    let entry: BibTeXEntry
    if let titleMatch {
      entry = titleMatch
    } else {
      let local = await Task.detached(priority: .userInitiated) {
        ReferenceMetadata.inspect(localPDF, titleHint: title)
      }.value
      if let match = ReferenceMetadata.match(local, in: entries, fileURL: localPDF) {
        entry = match
      } else {
        var resolved = local
        if let isbn = local.fields["isbn"], let online = try? await ISBNLookup.fetch(isbn) {
          resolved.fields.merge(online.fields) { _, remote in remote }
        }
        if let match = ReferenceMetadata.match(resolved, in: entries, fileURL: localPDF) {
          entry = match
        } else {
          entry = try resolved.entry(avoiding: Set(entries.map(\.key)))
        }
      }
    }
    let existingRecord = records.first { $0.1 == entry }
    let saveTabID = existingRecord?.0 ?? targetTab.id
    guard let saveTab = tabs.first(where: { $0.id == saveTabID }) else {
      throw DatabaseError.open("Reopen this bibliography in Reference.")
    }
    let targetURL = existingRecord == nil ? resolvedTarget : try await Task.detached(priority: .userInitiated) {
      [current = urls[saveTabID]] in try saveTab.resolve(current)
    }.value
    let (savedEntry, updatedFile, bookmark, pdfBookmark) = try await Task.detached(priority: .userInitiated) {
      let snapshot = try BibliographyFile.open(targetURL)
      let attached = try BibTeXLibrary.attachingPDF(localPDF, to: entry, bibliography: targetURL)
      let updated: BibliographyFile
      if existingRecord == nil {
        updated = try snapshot.applying(.save(attached, replacing: nil))
      } else if attached.source != entry.source {
        updated = try snapshot.applying(.save(attached, replacing: entry))
      } else {
        updated = snapshot
      }
      return (attached, updated, Self.bookmark(for: updated.url), Self.bookmark(for: localPDF))
    }.value
    if let bookmark, let idx = tabs.firstIndex(where: { $0.id == saveTabID }) {
      tabs[idx].bookmark = bookmark
    }
    if active == saveTabID {
      file = updatedFile
      selectedKey = savedEntry.key
    }
    remember(localPDF, bookmark: pdfBookmark, in: targetURL, key: savedEntry.key)
    try database.linkSuggestedPDF(document, bibliography: targetURL, key: savedEntry.key, topicID: topicID)
    return DocumentBibliographyEntry(bibliography: targetURL, entry: savedEntry)
  }

  private func catalog(excluding selected: URL? = nil) async throws -> [(UUID, BibTeXEntry)] {
    try await Task.detached(priority: .userInitiated) { [tabs, urls] in
      try tabs.flatMap { tab -> [(UUID, BibTeXEntry)] in
        let url = try tab.resolve(urls[tab.id])
        if url.standardizedFileURL == selected?.standardizedFileURL { return [] }
        return try BibliographyFile.open(url).entries.map { (tab.id, $0) }
      }
    }.value
  }

  func proposal(_ metadata: ReferenceMetadata, pdf: URL? = nil) async throws -> BibTeXEntryDraft? {
    let records = try await catalog()
    let entries = records.map { $0.1 }
    let entry = try ReferenceMetadata.match(metadata, in: entries, fileURL: pdf)
      ?? metadata.entry(avoiding: Set(entries.map(\.key)))
    return try await review(entry, in: records)
  }

  func proposeIdentifier(_ number: String) async throws -> BibTeXEntryDraft? {
    let records = try await catalog()
    var service = ReferenceLookup()
    #if DEBUG
    if LibraryStorage.current.isolated, CommandLine.arguments.contains("-sampleLookup") {
      service = ReferenceLookup { request in
        guard let url = request.url, url.host == "api.crossref.org", url.path == "/works/10.1234/field",
              let response = HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil)
        else { throw URLError(.badURL) }
        return (Data(#"{"message":{"title":["Ocean samples"],"DOI":"10.1234/field","author":[{"family":"Li"}]}}"#.utf8), response)
      }
    }
    #endif
    let entry = try await service.resolve(number, in: records.map { $0.1 })
    return try await review(entry, in: records)
  }

  // A notebook needs a portable copy. Keep the current tab and selection
  // intact and count a file opened through both pickers only once.
  func notebookCitation(isbn: String, selected: URL?, entries: [BibTeXEntry]) async throws -> MobileCitation.Editor {
    guard let number = ISBN.canonical(isbn) else { throw ISBNLookup.LookupError.invalidISBN }
    let other = try await catalog(excluding: selected)
    try Task.checkCancellation()
    let catalog = entries + other.map { $0.1 }
    let entry = try await ISBNLookup.resolve(number, in: catalog)
    return MobileCitation.Editor(entry, reservedKeys: Set(catalog.map(\.key)))
  }

  private func review(_ entry: BibTeXEntry, in records: [(UUID, BibTeXEntry)]) async throws -> BibTeXEntryDraft? {
    if let tab = records.first(where: { $0.1 == entry })?.0 {
      try await select(tab)
      selectedKey = entry.key
      if let file { message = "This reference is already in \(file.url.lastPathComponent)." }
      return nil
    }
    return try BibTeXEntryDraft(entry)
  }

  func close() async throws {
    guard let active, let index = tabs.firstIndex(where: { $0.id == active }) else { return }
    tabs.remove(at: index)
    urls[active] = nil
    try await select(tabs.first?.id)
  }

  func apply(_ change: BibliographyFile.Change, to snapshot: BibliographyFile, pdf: URL? = nil) async throws {
    guard let id = active, file?.url == snapshot.url else { throw DatabaseError.open("Reopen this bibliography.") }
    if case let .save(entry, nil) = change,
       try await catalog().contains(where: { $0.1.key == entry.key }) {
      throw BibTeXError.duplicate(entry.key)
    }
    let (updated, bookmark, pdfBookmark) = try await Task.detached(priority: .userInitiated) {
      let updated = try snapshot.applying(change)
      return (updated, Self.bookmark(for: updated.url), pdf.flatMap { Self.bookmark(for: $0) })
    }.value
    switch change {
    case let .save(entry, _):
      if let pdf {
        remember(pdf, bookmark: pdfBookmark, in: snapshot.url, key: entry.key)
        if pdfBookmark == nil { message = "PDF access is temporary. Use Locate PDF to reconnect it later." }
      }
    case let .delete(entry):
      remember(nil, bookmark: nil, in: snapshot.url, key: entry.key)
    }
    guard active == id, let index = tabs.firstIndex(where: { $0.id == id }) else { return }
    // Atomic replacement can change the identity recorded by a Files provider.
    if let bookmark { tabs[index].bookmark = bookmark }
    file = updated
    switch change {
    case let .save(entry, _): selectedKey = entry.key
    case .delete: selectedKey = nil
    }
  }
}

private struct EmptyBibliography: FileDocument {
  static let type = UTType(filenameExtension: "bib") ?? .plainText
  static var readableContentTypes: [UTType] { [type] }
  init() {}
  init(configuration: ReadConfiguration) throws { throw CocoaError(.fileReadUnsupportedScheme) }
  func fileWrapper(configuration: WriteConfiguration) throws -> FileWrapper {
    FileWrapper(regularFileWithContents: Data())
  }
}

struct ReferenceShelf: View {
  @ObservedObject var files: Bibliographies
  @Binding var query: String
  @Binding var searchPresented: Bool
  let wide: Bool
  let short: Bool
  @EnvironmentObject private var store: Store
  @State private var destination: ReferenceDestination?
  @State private var showingCitations = false
  @State private var opening = false
  @State private var creating = false

  @Environment(\.colorScheme) private var scheme
  @FocusState private var searching: Bool
  @ScaledMetric(relativeTo: .title2) private var titleSize: CGFloat = 17
  @ScaledMetric(relativeTo: .footnote) private var tabHeight: CGFloat = 26

  private var header: some View {
    VStack(alignment: .leading, spacing: 0) {
      HStack(spacing: 8) {
        Button { creating = true } label: {
          ShelfToolbarPill(title: "New", icon: "plus", kind: .primary)
            .frame(minWidth: 44, minHeight: 44)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel("New Bibliography…")

        ViewThatFits(in: .horizontal) {
          HStack(spacing: 8) {
            Button { opening = true } label: {
              ShelfToolbarPill(title: "Open…", icon: "folder", kind: .secondary)
                .frame(minWidth: 44, minHeight: 44)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Open Bibliography…")
            LiteratureFolderButton(compact: true)
          }.fixedSize()
          HStack(spacing: 6) {
            Button { opening = true } label: {
              ShelfToolbarPill(title: "Open…", icon: "folder", kind: .secondary, iconOnly: true)
                .frame(minWidth: 44, minHeight: 44)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Open Bibliography…")
            LiteratureFolderButton(compact: true, iconOnly: true)
          }.fixedSize()
        }

        CloudToolbarButton(scope: .reference, referenceFiles: files.openFileURLs)

        Spacer(minLength: 4)

        if !files.tabs.isEmpty && wide {
          HStack(spacing: ReferenceLayout.tabSpacing) {
            scrollingTabs.frame(minWidth: 140, maxWidth: 320, maxHeight: 36)
            tabActions.labelStyle(.titleOnly)
            citationsTab()
          }.font(.footnote)
        }
      }
      .frame(minHeight: ShelfLayout.toolbarHeight)
      #if DEBUG
      if files.tabs.isEmpty, CommandLine.arguments.contains("-sampleBibliography") {
        Button("Open sample bibliography") {
          files.run {
            let dir = LibraryStorage.current.temporaryDirectory.appendingPathComponent(UUID().uuidString)
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            var others: [URL] = []
            if CommandLine.arguments.contains("-manyBibliographies") {
              for number in 1...7 {
                let extra = dir.appendingPathComponent("Coastal research and field observations volume \(number).bib")
                let isbn = number == 1 ? ", isbn={0-14-032872-6}" : ""
                try Data("@book{coast\(number), title={Coast \(number)}\(isbn)}".utf8).write(to: extra)
                others.append(extra)
              }
            }
            let url = dir.appendingPathComponent("Reading.bib")
            var sample = "@book{reading, title={Field notes}, author={Study Author}, year={2024}, file={book.pdf}}\n"
            if CommandLine.arguments.contains("-manyReferences") {
              let preceding = (1...40).map { "@book{coast\($0), title={Coastal research \($0)}, year={2023}}\n" }
              sample = preceding.joined() + sample
            }
            try Data(sample.utf8).write(to: url)
            if CommandLine.arguments.contains("-sampleLiterature") {
              await store.literatureFolder.choose(dir)
            }
            await files.openSelection([url] + others)
            if LibraryStorage.current.isolated, CommandLine.arguments.contains("-sampleLinkedAttachment"),
               let db = store.db, let snapshot = files.file, let entry = snapshot.entries.first {
              let topic = Topic(title: "Reading journal")
              try db.insertTopic(topic)
              try db.chooseStudyNotebook(topic.id, bibliography: url, key: entry.key)
              try store.refresh()
              try await files.apply(.save(entry, replacing: entry), to: snapshot, pdf: samplePDF(numbered: true))
            }
          }
        }.buttonStyle(ShelfButtonStyle())
      }
      #endif
      if !files.tabs.isEmpty && !wide {
        ViewThatFits(in: .horizontal) {
          HStack(spacing: ReferenceLayout.tabSpacing) {
            HStack(spacing: ReferenceLayout.tabSpacing) {
              tabs()
              tabActions.labelStyle(.titleOnly)
            }.fixedSize()
            Spacer(minLength: 0)
            citationsTab().fixedSize()
          }
          GeometryReader { bounds in
            HStack(spacing: ReferenceLayout.tabSpacing) {
              scrollingTabs.frame(minWidth: min(200, bounds.size.width * 0.45))
              // Reserve enough of the strip to identify the selected file
              // before choosing full labels for the trailing controls.
              ViewThatFits(in: .horizontal) {
                HStack(spacing: ReferenceLayout.tabSpacing) {
                  tabActions.labelStyle(.titleOnly)
                  citationsTab()
                }.fixedSize()
                HStack(spacing: ReferenceLayout.tabSpacing) {
                  tabActions.labelStyle(.titleOnly)
                  citationsTab(iconOnly: true)
                }.fixedSize()
                HStack(spacing: ReferenceLayout.tabSpacing) {
                  tabActions.labelStyle(.iconOnly)
                  citationsTab(iconOnly: true)
                }
              }.layoutPriority(1)
            }
          }.frame(height: max(44, tabHeight))
        }.font(.footnote)
      }
    }.padding(.horizontal, wide ? 24 : ReferenceLayout.headerInset)
  }

  private var scrollingTabs: some View {
    GeometryReader { space in
      ScrollViewReader { proxy in
        ScrollView(.horizontal) {
          HStack(spacing: ReferenceLayout.tabSpacing) { tabs(maxWidth: space.size.width) }
            .frame(minHeight: space.size.height)
        }.scrollIndicators(.hidden)
          .accessibilityIdentifier("bibliography-tabs")
          .onChange(of: files.active, initial: true) { _, active in
            if let active { proxy.scrollTo(active, anchor: .center) }
          }
          .onChange(of: space.size.width) { _, _ in
            if let active = files.active { proxy.scrollTo(active, anchor: .center) }
          }
      }
    }
  }

  private func tabs(maxWidth: CGFloat? = nil) -> some View {
    ForEach(files.tabs) { item in
      tab(item.name, id: item.id, maxWidth: maxWidth).id(item.id)
    }
  }

  private func citationsTab(iconOnly: Bool = false) -> some View {
    tab("Notebook citations", id: nil, maxWidth: nil, iconOnly: iconOnly)
  }

  @ViewBuilder private var tabActions: some View {
    if files.active != nil {
      HStack(spacing: ReferenceLayout.tabSpacing) {
        Button { files.run { try await files.close() } } label: {
          ShelfToolbarPill(title: "Close", icon: "xmark", kind: .secondary)
            .frame(minWidth: 44, minHeight: 44).contentShape(Rectangle())
        }
        .accessibilityLabel("Close")
        Button { files.run { try await files.select(files.active) } } label: {
          ShelfToolbarPill(title: "Reload", icon: "arrow.clockwise", kind: .secondary)
            .frame(minWidth: 44, minHeight: 44).contentShape(Rectangle())
        }
        .accessibilityLabel("Reload")
      }.buttonStyle(.plain)
    }
  }

  var body: some View {
    VStack(spacing: 0) {
      VStack(spacing: 0) {
        if !short || !searching {
          header
        }
        if searchPresented && (!files.tabs.isEmpty || showingCitations) {
          ShelfSearchBar(
            text: $query,
            placeholder: files.active == nil ? "Search Reference" : ReferenceLayout.searchPrompt,
            accessibilityLabel: "Search Reference",
            focus: $searching,
            onClose: { searchPresented = false }
          )
          .padding(.horizontal, wide ? 24 : 16)
          .padding(.top, short && searching ? 8 : 0)
          .padding(.bottom, 8)
          .transition(.opacity.combined(with: .move(edge: .top)))
        }
      }
      .background(MarginNoteTheme.headerBarBackground)
      .motionAnimation(MotionTokens.micro, value: searchPresented, reduceMotionFallback: MotionTokens.reduceMotionCrossfade)
      Divider()
      if files.tabs.isEmpty && !showingCitations {
        ReferenceLayout.emptyWorkspace { showingCitations = true }
      } else if files.active == nil {
        if files.tabs.isEmpty {
          HStack(spacing: 8) {
            Button("Bibliographies", systemImage: "chevron.left") {
              searchPresented = false
              searching = false
              query = ""
              showingCitations = false
            }.buttonStyle(ShelfButtonStyle(kind: .link))
            Spacer(minLength: 0)
          }.padding(.horizontal, wide ? 24 : ReferenceLayout.headerInset)
        }
        NotebookCitations(query: $query)
      } else if let file = files.file {
        BibliographyBrowser(files: files, file: file, query: $query, destination: $destination,
                            searching: $searching).id(files.active)
      }
      else if !files.busy {
        ContentUnavailableView("Reopen the bibliography in Files", systemImage: "folder",
                               description: Text("Close the unavailable tab and choose Open Bibliography."))
      } else { Spacer() }
      if let message = files.message {
        Divider()
        Label(message, systemImage: "info.circle")
          .font(.callout).textSelection(.enabled).padding(12)
          .frame(maxWidth: .infinity, alignment: .leading)
      }
    }
    .background(MarginNoteTheme.shelfBackground)
    .onChange(of: searchPresented) { _, presented in
      if presented {
        if files.tabs.isEmpty { showingCitations = true }
        searching = true
      } else {
        query = ""
        searching = false
      }
    }
    .navigationDestination(item: $destination) { route in
      if route.library == store.library.id, let db = store.db,
         let topic = store.topics.first(where: { $0.id == route.topic }) {
        Reader(topic: topic, db: db, initialStudySplit: route.split, bookOnly: route.bookOnly, newPDFs: route.newPDFs)
      }
    }
    .onChange(of: files.active) { _, _ in
      query = ""
      searching = false
      showingCitations = false
    }
    .disabled(files.busy)
    .overlay { if files.busy { ProgressView().padding().background(.regularMaterial) } }
    .task { await store.literatureFolder.restore() }
    .task { if files.active != nil { files.run { try await files.select(files.active) } } }
    .sheet(isPresented: $opening) {
      ReferencePicker(types: [.data], multiple: true) { urls in
        files.run { await files.openSelection(urls) }
      }
    }
    .fileExporter(isPresented: $creating, document: EmptyBibliography(), contentType: EmptyBibliography.type,
                  defaultFilename: ReferenceLayout.defaultFilename) { result in
      files.run {
        let url = try result.get()
        do { try await files.open(url) }
        catch { files.message = "Created " + url.lastPathComponent + ". Choose Open Bibliography to grant access in Files." }
      }
    }
  }

  private func tab(_ name: String, id: UUID?, maxWidth: CGFloat?, iconOnly: Bool = false) -> some View {
    Button { files.run { try await files.select(id) } } label: {
      Group {
        if iconOnly {
          Image(systemName: "books.vertical")
            .font(.body)
            .foregroundStyle(files.active == id ? Color.accentColor : .primary)
        } else {
          ReferenceTabLabel(name: name, selected: files.active == id)
        }
      }
        .lineLimit(1).truncationMode(.middle)
        .frame(minWidth: 44, maxWidth: maxWidth.map { max(44, $0) }, minHeight: 44)
        .contentShape(Rectangle())
    }.buttonStyle(.plain).accessibilityLabel(name).accessibilityAddTraits(files.active == id ? .isSelected : [])
  }
}

private struct BibliographyBrowser: View {
  @EnvironmentObject private var store: Store
  @ObservedObject var files: Bibliographies
  let file: BibliographyFile
  @Binding var query: String
  @Binding var destination: ReferenceDestination?
  let searching: FocusState<Bool>.Binding

  private struct Edit: Identifiable {
    let id = UUID()
    let snapshot: BibliographyFile
    let original: BibTeXEntry?
    let draft: BibTeXEntryDraft
    var pdf: URL? = nil
  }
  @State private var edit: Edit?
  @State private var literature: BibTeXEntry?
  @State private var deletion: BibTeXEntry?
  @State private var copying: BibTeXEntry?
  @State private var choosingPDF = false
  @State private var askingLookup = false
  @State private var lookupInput = ""
  @State private var listSize = CGSize.zero

  private struct ListPosition: Equatable {
    let filter: String
    let size: CGSize
  }

  var body: some View {
    GeometryReader { space in
      let wide = space.size.width >= 600
      let matches = file.entries.filter { $0.matchesReferenceSearch(query) }
      // Searching filters the list, not the open record. Keep the detail and
      // its Study link alive even when the selected row is no longer visible.
      let key = files.selectedKey
      let selected = file.entries.first { $0.key == key }
      HStack(spacing: 0) {
        if wide || selected == nil {
          list(matches, short: space.size.height < 260).frame(width: wide ? space.size.width * ReferenceLayout.listFraction : nil)
        }
        if wide { Divider() }
        if let selected { detail(selected, wide: wide) }
        else if wide { ReferenceLayout.selectionPrompt.frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading) }
      }.frame(maxWidth: .infinity, maxHeight: .infinity)
    }
    .fullScreenCover(item: $edit) { item in
      ReferenceEntryEditor(draft: item.draft, isEditing: item.original != nil) { entry in
        try await files.apply(.save(entry, replacing: item.original), to: item.snapshot, pdf: item.pdf)
        if !entry.matchesReferenceSearch(query) { query = "" }
      }
    }
    .literatureNote(for: $literature)
    .sheet(item: $copying) { entry in NotebookCopyPicker(entry: entry) }
    .alert("Delete reference?", isPresented: Binding(get: { deletion != nil }, set: { if !$0 { deletion = nil } }),
           presenting: deletion) { entry in
      Button("Cancel", role: .cancel) {}
      Button("Delete", role: .destructive) {
        let db = store.db
        files.run {
          try await files.apply(.delete(entry), to: file)
          try db?.removeReferenceStudyLink(bibliography: file.url, key: entry.key)
        }
      }
    } message: { entry in
      Text("Remove “\(entry.key)” from \(file.url.lastPathComponent)? Existing Org notes may still cite this key. Notebook copies stay unchanged.")
    }
    .referenceLookupAlert(isPresented: $askingLookup, input: $lookupInput) { number in
      files.run { review(try await files.proposeIdentifier(number)) }
    }
    .referenceFilePicker(.pdf, isPresented: $choosingPDF) { url in
      files.run {
        let metadata = try await Task.detached(priority: .userInitiated) {
          try ReferenceUpdate.coordinated(url, writing: false) { actual in
            MobileCitation.inspect(actual, title: actual.deletingPathExtension().lastPathComponent)
          }
        }.value
        review(try await files.proposal(metadata, pdf: url), pdf: url)
      }
    }
  }

  private func review(_ draft: BibTeXEntryDraft?, pdf: URL? = nil) {
    guard let draft else {
      query = ""
      return
    }
    edit = Edit(snapshot: file, original: nil, draft: draft, pdf: pdf)
  }

  @ViewBuilder private var entryActions: some View {
    Button("Add Entry…") { edit = Edit(snapshot: file, original: nil, draft: BibTeXEntryDraft()) }
    Button("Lookup…") { lookupInput = ""; askingLookup = true }
    Button("From PDF…") { choosingPDF = true }
  }

  private func list(_ matches: [BibTeXEntry], short: Bool) -> some View {
    VStack(alignment: .leading, spacing: 0) {
      if !short {
        ViewThatFits(in: .horizontal) {
          HStack(spacing: ReferenceLayout.actionSpacing) { entryActions }.buttonStyle(ShelfButtonStyle(kind: .small)).fixedSize()
          Menu("Add reference") { entryActions }.buttonStyle(.bordered)
        }.frame(minHeight: 44).padding(.horizontal, ReferenceLayout.searchInset)
      } else {
        HStack {
          Spacer(minLength: 0)
          Menu { entryActions } label: {
            Image(systemName: "plus.circle").frame(width: 44, height: 44)
          }.accessibilityLabel("Add reference")
        }.padding(.horizontal, ReferenceLayout.searchInset)
      }
      ScrollViewReader { proxy in
        let selectedRow = files.selectedKey.flatMap { key in matches.firstIndex { $0.key == key } }
        ScrollView {
          LazyVStack(spacing: 0) {
            ForEach(matches.indices, id: \.self) { index in
              referenceButton(matches[index], selected: index == selectedRow)
                .padding(.vertical, 1)
                .overlay(alignment: .bottom) {
                  if index < matches.count - 1, index != selectedRow, index + 1 != selectedRow {
                    Divider().padding(.horizontal, 6)
                  }
                }
            }
          }
          .padding(.horizontal, 10)
          .padding(.top, 9)
        }
        .background(Color(uiColor: .systemBackground))
        .accessibilityIdentifier("bibliography-list")
        .onGeometryChange(for: CGSize.self) { $0.size } action: { listSize = $0 }
        .task(id: ListPosition(filter: query, size: listSize)) {
          // Clearing search can restore the header after the rows change.
          // Use the latest layout and leave subsequent manual scrolling alone.
          guard let selectedRow, listSize.height > 0 else { return }
          await Task.yield()
          if !Task.isCancelled { proxy.scrollTo(selectedRow, anchor: .center) }
        }
      }
      Text(ReferenceLayout.countLabel(matches.count)).font(.caption2).foregroundStyle(.secondary).padding(8)
    }
  }

  private func referenceButton(_ entry: BibTeXEntry, selected: Bool) -> some View {
    Button {
      guard file.entries.filter({ $0.key == entry.key }).count == 1 else {
        files.message = BibTeXError.duplicate(entry.key).localizedDescription
        return
      }
      searching.wrappedValue = false
      files.selectedKey = entry.key
    } label: {
      ReferenceRow(entry: entry, selected: selected)
        .frame(maxWidth: .infinity, minHeight: 49, alignment: .leading)
        .padding(.horizontal, 6)
        .foregroundStyle(selected ? Color.white : .primary)
        .background(selected ? Color(red: 0.16, green: 0.35, blue: 0.83) : .clear,
                    in: RoundedRectangle(cornerRadius: 5))
        .contentShape(Rectangle())
    }.buttonStyle(.plain).accessibilityIdentifier("reference-" + entry.key)
      .accessibilityAddTraits(selected ? .isSelected : [])
  }

  @ViewBuilder private func editActions(_ entry: BibTeXEntry) -> some View {
    Button("Edit…") {
      do { edit = Edit(snapshot: file, original: entry, draft: try BibTeXEntryDraft(entry)) }
      catch { files.message = error.localizedDescription }
    }
    Button("Open Literature Note…") { literature = entry }
    Button("Delete…", role: .destructive) { deletion = entry }
  }

  private func detail(_ entry: BibTeXEntry, wide: Bool) -> some View {
    ReferenceEntryDetail(entry: entry, back: wide ? nil : { files.selectedKey = nil }) {
      editActions(entry)
      CloudCitationButton(entry, file: file.url)
    } study: {
      Divider()
      ReferenceStudySection(entry: entry, file: file.url, destination: $destination, copyToNotebook: { copying = entry }) { document in
        ReferenceZettelNotesSection(entry: entry, document: document)
      }
        .id(entry.source)
    }
  }
}

private struct NotebookCopyPicker: View {
  @EnvironmentObject private var store: Store
  @Environment(\.dismiss) private var dismiss
  let entry: BibTeXEntry
  @State private var search = ""
  @State private var selected: Topic?
  @State private var failure = ""

  var body: some View {
    NavigationStack {
      List(store.topics.filter { !$0.isBackup && (search.isEmpty || $0.title.localizedCaseInsensitiveContains(search)) }) { topic in
        Button(topic.title) { selected = topic }
      }
      .searchable(text: $search)
      .navigationTitle("Copy to notebook")
      .navigationBarTitleDisplayMode(.inline)
      .toolbar { Button("Cancel") { dismiss() } }
      .alert("Save notebook citation?", isPresented: Binding(get: { selected != nil }, set: { if !$0 { selected = nil } }),
             presenting: selected) { topic in
        Button("Cancel", role: .cancel) {}
        Button("Save copy") {
          do {
            guard let db = store.db else { throw DatabaseError.open("Open a library first.") }
            try db.saveCitation(MobileCitation.editable(entry).entry(), topic: topic.id)
            dismiss()
          } catch { failure = error.localizedDescription }
        }
      } message: { topic in
        Text("Use “\(entry.key)” for \(topic.title)? This replaces any saved citation with an independent copy without attachment paths.")
      }
      .alert("Cannot save citation", isPresented: Binding(get: { !failure.isEmpty }, set: { if !$0 { failure = "" } })) {
        Button("OK", role: .cancel) {}
      } message: { Text(failure) }
    }
  }
}

// The library already owns a SwiftUI fileImporter. Present a separate picker
// here so the enclosing importer cannot swallow a reference request.
private struct ReferencePicker: UIViewControllerRepresentable {
  let types: [UTType]
  let multiple: Bool
  let picked: ([URL]) -> Void
  @Environment(\.dismiss) private var dismiss

  func makeCoordinator() -> Coordinator { Coordinator(self) }

  func makeUIViewController(context: Context) -> UIDocumentPickerViewController {
    let picker = UIDocumentPickerViewController(forOpeningContentTypes: types, asCopy: false)
    picker.allowsMultipleSelection = multiple
    picker.delegate = context.coordinator
    return picker
  }

  func updateUIViewController(_ picker: UIDocumentPickerViewController, context: Context) {}

  final class Coordinator: NSObject, UIDocumentPickerDelegate {
    let owner: ReferencePicker
    init(_ owner: ReferencePicker) { self.owner = owner }

    func documentPicker(_ controller: UIDocumentPickerViewController, didPickDocumentsAt urls: [URL]) {
      owner.picked(urls)
      owner.dismiss()
    }

    func documentPickerWasCancelled(_ controller: UIDocumentPickerViewController) {
      owner.dismiss()
    }
  }
}

// UIKit can deliver the document before or after SwiftUI dismisses the sheet.
// Keep each presentation independent and present the next screen only once.
@MainActor final class ReferenceFileDelivery {
  private var dismissed = false
  private var pending: (() -> Void)?

  func selected(_ action: @escaping () -> Void) {
    if dismissed { action() } else { pending = action }
  }

  func didDismiss() {
    dismissed = true
    let action = pending
    pending = nil
    action?()
  }
}

private struct ReferenceFilePicker: ViewModifier {
  let type: UTType
  @Binding var isPresented: Bool
  let picked: (URL) -> Void
  @State private var delivery = ReferenceFileDelivery()

  func body(content: Content) -> some View {
    let current = delivery
    content.sheet(isPresented: $isPresented, onDismiss: {
      delivery = ReferenceFileDelivery()
      current.didDismiss()
    }) {
      ReferencePicker(types: [type], multiple: false) { urls in
        guard let url = urls.first else { return }
        current.selected { picked(url) }
      }
    }
  }
}

extension View {
  func referenceFilePicker(_ type: UTType, isPresented: Binding<Bool>, picked: @escaping (URL) -> Void) -> some View {
    modifier(ReferenceFilePicker(type: type, isPresented: isPresented, picked: picked))
  }
}
