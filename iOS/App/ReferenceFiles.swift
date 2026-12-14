import SwiftUI
import UniformTypeIdentifiers

struct LiteratureNotebook: Sendable {
  let topic: Topic
  let cards: [NoteCard]
  let books: [Document]

  func org(_ citation: BibTeXEntry) -> ReferenceUpdate.Kind {
    .org(
      filename: OrgExporter.suggestedFilename(for: topic),
      generated: OrgExporter.export(
        topic: topic, cards: cards, documents: books, reference: citation))
  }
}

// The preview and commit each acquire their own Files grant and coordination window.
// Re-resolve the Org destination too, since another device may have renamed the note.
struct ReferenceUpdate: Sendable {
  enum Kind: Sendable {
    case bibliography
    case org(filename: String, generated: String)
  }

  let selection: URL
  let kind: Kind
  let citation: BibTeXEntry
  let target: URL
  let before: Data?
  let after: Data
  let oldText: String?
  let newText: String

  static func coordinated<T>(_ url: URL, writing: Bool, _ action: (URL) throws -> T) throws
    -> T
  {
    try withFile(url) {
      let coordinator = NSFileCoordinator()
      var error: NSError?
      var result: Result<T, Error>?
      if writing {
        coordinator.coordinate(writingItemAt: url, options: [], error: &error) { actual in
          result = Result { try action(actual) }
        }
      } else {
        coordinator.coordinate(readingItemAt: url, options: [], error: &error) { actual in
          result = Result { try action(actual) }
        }
      }
      if let error { throw error }
      guard let result else { throw DatabaseError.open("Files could not open this location.") }
      return try result.get()
    }
  }

  static func preview(_ selection: URL, kind: Kind, citation: BibTeXEntry) throws -> Self {
    try coordinated(selection, writing: false) { url in
      try prepare(selection, at: url, kind: kind, citation: citation)
    }
  }

  static func read(_ url: URL) throws -> (Data, String) {
    let info = try url.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey])
    guard info.isRegularFile == true, info.isSymbolicLink != true else {
      throw DatabaseError.open("Choose a regular file.")
    }
    let data = try Data(contentsOf: url)
    guard let text = String(data: data, encoding: .utf8), !text.contains("\0") else {
      throw DatabaseError.open("This file must contain UTF-8 text.")
    }
    return (data, text)
  }

  private static func prepare(_ selection: URL, at url: URL, kind: Kind, citation: BibTeXEntry)
    throws -> Self
  {
    switch kind {
    case .bibliography:
      guard ["bib", "bibtex"].contains(url.pathExtension.lowercased()) else {
        throw DatabaseError.open("Choose a .bib or .bibtex bibliography.")
      }
      let (bytes, text) = try read(url)
      let library = try BibTeXLibrary(source: text)
      let matches = library.entries.filter { $0.key == citation.key }
      guard matches.count <= 1 else { throw BibTeXError.duplicate(citation.key) }
      let original = matches.first
      var draft = try original.map { try BibTeXEntryDraft($0) } ?? BibTeXEntryDraft()
      if original == nil { draft.fields = [] }
      draft.key = citation.key
      draft.type = citation.type
      for name in citation.fields.keys.sorted() where name != "file" {
        guard let value = citation.fields[name], !value.isEmpty else { continue }
        let indices = draft.fields.indices.filter { draft.fields[$0].name.lowercased() == name }
        guard indices.count <= 1 else { throw BibTeXError.duplicateField(name) }
        if let index = indices.first {
          draft.fields[index].value = value
        } else {
          draft.fields.append(.init(name: name, value: value))
        }
      }
      let entry = try draft.entry()
      return Self(
        selection: selection, kind: kind, citation: citation, target: url, before: bytes,
        after: try library.saving(entry, replacing: original),
        oldText: original?.source, newText: entry.source)
    case let .org(filename, generated):
      let (target, existing) = try orgDestination(in: url, citation: citation, filename: filename)
      let output =
        existing.map { OrgLiteratureLibrary.merge(existing: $0.1, generated: generated) }
        ?? generated
      return Self(
        selection: selection, kind: kind, citation: citation, target: target,
        before: existing?.0, after: Data(output.utf8), oldText: existing?.1, newText: output)
    }
  }

  static func orgDestination(in url: URL, citation: BibTeXEntry, filename: String) throws
    -> (URL, (Data, String)?)
  {
    // Hidden iCloud placeholders are skipped by the desktop directory scan.
    // Treating an undownloaded note as absent could create a second Org ID.
    let names = try FileManager.default.contentsOfDirectory(atPath: url.path)
    if names.contains(where: { $0.lowercased().hasSuffix(".org.icloud") }) {
      throw DatabaseError.open("Download the Org notes in Files before updating this folder.")
    }
    let target = try OrgLiteratureLibrary.destination(
      reference: citation, filename: filename, directory: url)
    let existing = FileManager.default.fileExists(atPath: target.path) ? try read(target) : nil
    if let existing, !OrgLiteratureLibrary.citationKeys(in: existing.1).contains(citation.key) {
      throw OrgLiteratureLibrary.WriteError.filenameOccupied(target.lastPathComponent)
    }
    return (target, existing)
  }

  func commit() throws {
    try Self.coordinated(selection, writing: true) { url in
      let current = try Self.prepare(selection, at: url, kind: kind, citation: citation)
      guard current.target == target, current.before == before, current.after == after else {
        throw DatabaseError.open(
          "The destination changed. Choose it again to review the latest version.")
      }
      if before == after { return }
      try after.write(to: target, options: before == nil ? .withoutOverwriting : .atomic)
    }
  }
}

struct ReferenceFiles: View {
  let notebook: LiteratureNotebook
  let citation: BibTeXEntry
  @State private var pickingFolder = false
  @State private var picking = false
  @State private var busy = false
  @State private var preview: ReferenceUpdate?
  @State private var message = ""
  @State private var failure = ""

  private func run(_ work: @escaping @Sendable () throws -> ReferenceUpdate?, success: String = "")
  {
    busy = true
    message = ""
    preview = nil
    Task {
      defer { busy = false }
      do {
        preview = try await Task.detached(priority: .userInitiated, operation: work).value
        message = success
      } catch { failure = error.localizedDescription }
    }
  }

  var body: some View {
    Form {
      Section {
        Button("Choose bibliography") { picking = true }
          .fileImporter(isPresented: $picking, allowedContentTypes: [.data]) {
            select($0, folder: false)
          }
        Button("Choose Org folder") { pickingFolder = true }
          .fileImporter(isPresented: $pickingFolder, allowedContentTypes: [.folder]) {
            select($0, folder: true)
          }
        #if DEBUG
          if CommandLine.arguments.contains("-isolatedStudyTest") {
            Button("Preview sample bibliography") {
              let file = LibraryStorage.current.temporaryDirectory.appendingPathComponent(
                UUID().uuidString + ".bib")
              do {
                try Data("@book{\(citation.key),title={Earlier title},file={book.pdf}}".utf8).write(
                  to: file)
                select(.success(file), folder: false)
              } catch { failure = error.localizedDescription }
            }
          }
        #endif
      } header: {
        Text(citation.key)
      } footer: {
        Text(
          "Review each change before writing. A bibliography receives the entry type and filled fields. Attachments and other fields stay in place. An Org folder receives a note matched by citation key, with missing cards and tags added. Existing prose stays intact."
        )
      }.disabled(busy)
      if busy { ProgressView("Working with Files…") }
      if !message.isEmpty { Text(message) }
      if let preview {
        Section("Destination") {
          Text(preview.target.lastPathComponent).lineLimit(2).truncationMode(.middle)
          if preview.before == preview.after {
            Text("Already up to date.")
          } else {
            Button(
              preview.before == nil
                ? "Create note" : (preview.oldText == nil ? "Append entry" : "Save changes")
            ) {
              run(
                {
                  try preview.commit()
                  return nil
                }, success: "Saved " + preview.target.lastPathComponent)
            }
          }
          Button("Discard preview", role: .cancel) { self.preview = nil }
        }
        Section("Proposed text") { source(preview.newText) }
        if let old = preview.oldText {
          DisclosureGroup("Current text") { source(old) }
        }
      }
    }
    .navigationTitle("Update reference files").navigationBarTitleDisplayMode(.inline)
    .alert(
      "Cannot update file",
      isPresented: Binding(get: { !failure.isEmpty }, set: { if !$0 { failure = "" } })
    ) {
      Button("OK", role: .cancel) {}
    } message: {
      Text(failure)
    }
  }

  private func select(_ result: Result<URL, Error>, folder: Bool) {
    do {
      let url = try result.get()
      run { [notebook, citation] in
        try ReferenceUpdate.preview(
          url, kind: folder ? notebook.org(citation) : .bibliography, citation: citation)
      }
    } catch { failure = error.localizedDescription }
  }

  private func source(_ text: String) -> some View {
    ScrollView {
      Text(verbatim: text).font(.system(.footnote, design: .monospaced))
        .frame(maxWidth: .infinity, alignment: .leading).textSelection(.enabled)
    }.frame(height: 240)
  }
}
