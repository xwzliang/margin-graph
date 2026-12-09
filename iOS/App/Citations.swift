import SQLite3
import SwiftUI
import UniformTypeIdentifiers

extension Database {
  func citation(topic: UUID) throws -> BibTeXEntry? {
    try withStatement("SELECT source FROM notebook_citations WHERE topic_id = ?") { statement in
      bind(topic.uuidString, to: 1, in: statement)
      let result = sqlite3_step(statement)
      if result == SQLITE_DONE { return nil }
      guard result == SQLITE_ROW, let source = text(statement, 0) else {
        throw DatabaseError.sqlite("Could not read the notebook citation.")
      }
      return try BibTeXLibrary.entry(source)
    }
  }

  func saveCitation(_ entry: BibTeXEntry?, topic: UUID) throws {
    let sql =
      entry == nil
      ? "DELETE FROM notebook_citations WHERE topic_id = ?"
      : "INSERT OR REPLACE INTO notebook_citations(topic_id, source) VALUES(?, ?)"
    try withStatement(sql) { statement in
      bind(topic.uuidString, to: 1, in: statement)
      if let entry { bind(entry.source, to: 2, in: statement) }
      try requireDone(statement)
    }
  }
}

enum MobileCitation {
  static func inspect(_ url: URL?, title: String) -> ReferenceMetadata {
    var metadata =
      url.map { ReferenceMetadata.inspect($0, titleHint: title) }
      ?? ReferenceMetadata(fields: ["title": title])
    metadata.fields["file"] = nil
    return metadata
  }

  // Expand bibliography macros for standalone use. Parsed field values already contain TeX.
  static func editable(_ entry: BibTeXEntry) -> BibTeXEntryDraft {
    var draft = BibTeXEntryDraft()
    draft.type = entry.type
    draft.key = entry.key
    let common = ["title", "author", "year", "publisher", "isbn", "doi"]
    let extra = entry.fields.keys.filter { !common.contains($0) && $0 != "file" }.sorted()
    draft.fields = (common + extra).map { .init(name: $0, value: entry.fields[$0] ?? "") }
    return draft
  }
}

struct CitationPicker: View {
  let notebook: LiteratureNotebook
  let reference: BibTeXEntry?
  let url: URL?
  let title: String
  let save: (BibTeXEntry?) throws -> Void
  @Environment(\.dismiss) private var dismiss
  @State private var picking = false
  @State private var loading = false
  @State private var entries: [BibTeXEntry] = []
  @State private var query = ""
  @State private var failure = ""
  @State private var metadata: ReferenceMetadata?
  @State private var match: BibTeXEntry?
  @State private var matchRequest = UUID()
  @State private var isbn = ""
  @State private var lookup = false
  @State private var draft: BibTeXEntry?
  @State private var share: SharedFile?

  private func attempt(_ action: () throws -> Void) {
    do {
      failure = ""
      try action()
    } catch { failure = error.localizedDescription }
  }
  private func generate(_ data: ReferenceMetadata) {
    attempt { draft = try data.entry(avoiding: Set(entries.map(\.key))) }
  }
  private func row(_ entry: BibTeXEntry) -> some View {
    VStack(alignment: .leading) {
      Text(entry.title).font(.headline)
      Text([entry.author, entry.year, entry.key].filter { !$0.isEmpty }.joined(separator: " · "))
        .font(.caption)
    }
  }
  var body: some View {
    NavigationStack {
      List {
        if !failure.isEmpty { Text(failure).foregroundStyle(.red) }
        if let reference {
          Section("Saved for Org exports") {
            row(reference)
            Button("Edit citation") { draft = reference }
            Button("Share BibTeX") {
              attempt { share = try SharedFile("Citation.bib", text: reference.source + "\n") }
            }
            NavigationLink("Update reference files") {
              ReferenceFiles(notebook: notebook, citation: reference)
            }
            Button("Clear citation", role: .destructive) {
              attempt {
                try save(nil)
                dismiss()
              }
            }
          }
        }
        Section {
          Button(loading ? "Opening bibliography…" : "Open bibliography") { picking = true }
            .disabled(loading)
          if let metadata {
            Button("Create citation from document") { generate(metadata) }
            if let match {
              Button {
                draft = match
              } label: {
                VStack(alignment: .leading) {
                  Text("Suggested match").font(.caption)
                  row(match)
                }
              }
            }
          } else {
            ProgressView("Reading document details…")
          }
        } footer: {
          Text(
            "Review a copy for this notebook. Attachment paths are omitted. The original bibliography stays unchanged."
          )
        }
        Section {
          TextField("ISBN", text: $isbn).textInputAutocapitalization(.never)
            .autocorrectionDisabled()
          Button(lookup ? "Looking up book…" : "Look up ISBN") { lookup = true }
            .disabled(lookup || ISBN.canonical(isbn) == nil)
        } header: {
          Text("Optional online lookup")
        } footer: {
          Text(
            "Look up ISBN sends the book number to Open Library. Review the result before saving.")
        }.disabled(lookup)
        ForEach(
          entries.filter { query.isEmpty || $0.source.localizedCaseInsensitiveContains(query) },
          id: \.source
        ) { entry in
          Button {
            draft = entry
          } label: {
            row(entry)
          }
        }
      }.searchable(text: $query).navigationTitle("Citation").navigationBarTitleDisplayMode(.inline)
        .toolbar { Button("Done") { dismiss() } }
        .navigationDestination(
          isPresented: Binding(get: { draft != nil }, set: { if !$0 { draft = nil } })
        ) {
          if let entry = draft {
            CitationEditor(entry: entry, entries: entries) { value in
              try save(value)
              dismiss()
            }
          }
        }
        .sheet(item: $share) { ShareSheet(file: $0) }
        .fileImporter(isPresented: $picking, allowedContentTypes: [.data]) { result in
          loading = true
          Task {
            defer { loading = false }
            do {
              let file = try result.get()
              entries = try await Task.detached(priority: .userInitiated) {
                try withFile(file) { try BibTeXLibrary.load(file).entries }
              }.value
              match = nil
              matchRequest = UUID()
              failure = entries.isEmpty ? "No entries found." : ""
            } catch { failure = error.localizedDescription }
          }
        }
        .task {
          guard metadata == nil else { return }
          let details = await Task.detached(priority: .userInitiated) { [url, title] in
            MobileCitation.inspect(url, title: title)
          }.value
          guard !Task.isCancelled else { return }
          metadata = details
          matchRequest = UUID()
          if isbn.isEmpty { isbn = details.fields["isbn"] ?? "" }
        }
        .task(id: matchRequest) {
          guard let metadata, !entries.isEmpty else { return }
          let suggestion = await Task.detached(priority: .userInitiated) { [entries] in
            ReferenceMetadata.match(metadata, in: entries)
          }.value
          if !Task.isCancelled { match = suggestion }
        }
        .task(id: lookup) {
          guard lookup else { return }
          defer { lookup = false }
          do {
            let result = try await ISBNLookup.fetch(isbn)
            if !Task.isCancelled { generate(result) }
          } catch { if !Task.isCancelled { failure = error.localizedDescription } }
        }
    }
  }
}

private struct CitationEditor: View {
  let entry: BibTeXEntry
  let entries: [BibTeXEntry]
  let save: (BibTeXEntry) throws -> Void
  @State private var fields: BibTeXEntryDraft
  @State private var newField = ""
  @State private var failure = ""

  init(entry: BibTeXEntry, entries: [BibTeXEntry], save: @escaping (BibTeXEntry) throws -> Void) {
    self.entry = entry
    self.entries = entries
    self.save = save
    _fields = State(initialValue: MobileCitation.editable(entry))
  }

  var body: some View {
    Form {
      Section("Notebook citation") {
        LabeledContent("Citation key") {
          TextField("Citation key", text: $fields.key).multilineTextAlignment(.trailing)
        }
        LabeledContent("Entry type") {
          TextField("Entry type", text: $fields.type).multilineTextAlignment(.trailing)
        }
      }
      Section("Bibliography fields") {
        ForEach($fields.fields) { $field in
          VStack(alignment: .leading, spacing: 4) {
            Text(field.name.uppercased()).font(.caption).foregroundStyle(.secondary)
            TextField("Optional", text: $field.value, axis: .vertical)
              .accessibilityLabel(field.name)
              .accessibilityIdentifier("citation-field-" + field.name)
              .frame(minHeight: 36)
          }
        }
        .onDelete { fields.fields.remove(atOffsets: $0) }
        HStack {
          TextField("Additional field name", text: $newField)
          Button("Add field") {
            do {
              let name = try fields.fieldNameForAddition(newField)
              fields.fields.append(.init(name: name))
              newField = ""
            } catch { failure = error.localizedDescription }
          }.disabled(newField.isEmpty)
        }
      }
      Section("BibTeX preview") {
        if let preview = try? fields.entry() {
          Text(preview.source).font(.system(.footnote, design: .monospaced)).textSelection(.enabled)
        }
      }
    }.textInputAutocapitalization(.never).autocorrectionDisabled()
      .alert(
        "Check citation",
        isPresented: Binding(get: { !failure.isEmpty }, set: { if !$0 { failure = "" } })
      ) {
        Button("OK", role: .cancel) {}
      } message: {
        Text(failure)
      }
      .navigationTitle("Review citation").toolbar {
        Button("Save") {
          do {
            let edited = try fields.entry()
            if edited.key != entry.key && entries.contains(where: { $0.key == edited.key }) {
              throw BibTeXError.duplicate(edited.key)
            }
            try save(edited)
          } catch { failure = error.localizedDescription }
        }
      }
  }
}

extension Database {
  func notebookCitations() throws -> [UUID: BibTeXEntry] {
    let sources: [UUID: String] = try withStatement("SELECT topic_id, source FROM notebook_citations") { statement in
      var rows: [UUID: String] = [:]
      while true {
        let result = sqlite3_step(statement)
        if result == SQLITE_DONE { return rows }
        guard result == SQLITE_ROW, let raw = text(statement, 0), let id = UUID(uuidString: raw),
              let source = text(statement, 1) else {
          throw DatabaseError.sqlite("Could not read notebook citations.")
        }
        rows[id] = source
      }
    }
    return try sources.mapValues { try BibTeXLibrary.entry($0) }
  }
}

struct ReferenceShelf: View {
  @EnvironmentObject private var store: Store
  @Binding var query: String
  @State private var entries: [UUID: BibTeXEntry] = [:]
  @State private var editing: Selection?
  @State private var loading = true

  private struct Selection: Identifiable {
    let notebook: LiteratureNotebook
    var id: UUID { notebook.topic.id }
  }

  private func edit(_ topic: Topic) {
    store.run {
      guard let db = store.db else { return }
      let cards = NoteCard.filterMarginNoteDocumentRootCard(from: try db.notebookGraph(id: topic.id).cards)
      editing = Selection(notebook: LiteratureNotebook(topic: topic, cards: cards,
                                                       books: try db.documentsForTopic(id: topic.id)))
    }
  }

  var body: some View {
    let matches = store.topics.filter { topic in
      query.isEmpty || topic.title.localizedCaseInsensitiveContains(query)
        || entries[topic.id]?.source.localizedCaseInsensitiveContains(query) == true
    }
    List {
      ForEach([true, false], id: \.self) { saved in
        let topics = matches.filter { (entries[$0.id] != nil) == saved }
        if !topics.isEmpty {
          Section(saved ? "Notebook citations" : "Without a citation") {
            ForEach(topics) { topic in
              HStack {
                Button { edit(topic) } label: {
                  VStack(alignment: .leading, spacing: 5) {
                    if let entry = entries[topic.id] {
                      Text(entry.title.isEmpty ? entry.key : entry.title).font(.headline)
                      Text([entry.author, entry.year, entry.key].filter { !$0.isEmpty }.joined(separator: " · "))
                        .font(.subheadline)
                      Text(topic.title).font(.caption).foregroundStyle(.secondary)
                    } else {
                      Label(topic.title, systemImage: "plus.circle")
                    }
                  }.frame(maxWidth: .infinity, minHeight: 44, alignment: .leading).contentShape(Rectangle())
                }.buttonStyle(.plain).accessibilityIdentifier("citation-" + topic.title)
                NavigationLink(value: topic.id) {
                  Image(systemName: "book").frame(width: 44, height: 44)
                }.buttonStyle(.borderless).accessibilityLabel("Open notebook " + topic.title)
              }
            }
          }
        }
      }
    }.scrollContentBackground(.hidden).disabled(loading)
      .overlay {
        if loading { ProgressView() }
        else if matches.isEmpty {
          ContentUnavailableView(query.isEmpty ? "Create a notebook to add a citation" : "No matches",
                                 systemImage: "books.vertical")
        }
      }
      .task(id: store.library.id) {
        guard let db = store.db else { return }
        do {
          let result = try await Task.detached(priority: .userInitiated) { try db.notebookCitations() }.value
          guard !Task.isCancelled else { return }
          entries = result
          loading = false
        } catch {
          if !Task.isCancelled { store.error = error.localizedDescription }
        }
      }
      .sheet(item: $editing) { selection in
        let notebook = selection.notebook
        let book = notebook.books.first { $0.md5 == notebook.topic.lastDocumentMD5 } ?? notebook.books.first
        CitationPicker(notebook: notebook, reference: entries[selection.id],
                       url: book.map { store.library.source($0) }, title: book?.title ?? notebook.topic.title) { entry in
          guard let db = store.db else { throw DatabaseError.open("Open a library first.") }
          try db.saveCitation(entry, topic: selection.id)
          entries[selection.id] = entry
        }
      }
  }
}
