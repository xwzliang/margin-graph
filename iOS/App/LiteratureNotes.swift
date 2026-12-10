import SwiftUI
import UniformTypeIdentifiers

// Keep the folder grant alive only during coordinated operations. Re-find the
// citation on save, since a sync client can rename a note or add a duplicate.
struct LiteratureNote: Sendable {
  let folder: URL
  let entry: BibTeXEntry
  let name: String
  let bytes: Data
  let text: String

  static func open(in folder: URL, entry: BibTeXEntry, kind: OrgExporter.ReferenceKind) throws -> Self {
    let template = OrgExporter.literatureNote(for: entry, kind: kind)
    guard OrgLiteratureLibrary.citationKeys(in: template.text).contains(entry.key) else {
      throw DatabaseError.open("This citation key cannot be represented in ROAM_REFS.")
    }
    return try ReferenceUpdate.coordinated(folder, writing: true) { directory in
      let (url, existing) = try ReferenceUpdate.orgDestination(
        in: directory, citation: entry, filename: template.filename)
      // Opening a handwritten note must preserve its contents, even if the
      // user chooses another template or has removed the generated headings.
      let text = existing?.1 ?? template.text
      let bytes = existing?.0 ?? Data(text.utf8)
      if existing == nil { try bytes.write(to: url, options: .withoutOverwriting) }
      return Self(folder: folder, entry: entry, name: url.lastPathComponent, bytes: bytes, text: text)
    }
  }

  func save(_ draft: String) throws {
    guard !draft.contains("\0"), OrgLiteratureLibrary.citationKeys(in: draft).contains(entry.key) else {
      throw DatabaseError.open("Keep this citation in the ROAM_REFS property above the first heading.")
    }
    try ReferenceUpdate.coordinated(folder, writing: true) { directory in
      let (url, existing) = try ReferenceUpdate.orgDestination(in: directory, citation: entry, filename: name)
      guard url.lastPathComponent == name, existing?.0 == bytes else {
        throw DatabaseError.open("The note changed in Files. Share a copy of your draft before reopening the latest version.")
      }
      var output = draft
      if text.contains("\r\n") && !text.replacingOccurrences(of: "\r\n", with: "").contains("\n") {
        output = draft.replacingOccurrences(of: "\r\n", with: "\n").replacingOccurrences(of: "\n", with: "\r\n")
      }
      let data = Data(output.utf8)
      if data != bytes { try data.write(to: url, options: .atomic) }
    }
  }
}

@MainActor final class LiteratureFolder: ObservableObject {
  private let defaults: UserDefaults?
  private let key = "Reference.literatureDirectory"
  @Published private(set) var url: URL?
  @Published private(set) var warning: String?

  init(defaults: UserDefaults? = CommandLine.arguments.contains("-isolatedStudyTest") ? nil : .standard) {
    self.defaults = defaults
  }

  func restore() async {
    guard url == nil, let data = defaults?.data(forKey: key) else { return }
    let restored = await Task.detached {
      var stale = false
      return try? URL(resolvingBookmarkData: data, options: [.withoutUI], relativeTo: nil,
                      bookmarkDataIsStale: &stale)
    }.value
    guard url == nil, defaults?.data(forKey: key) == data else { return }
    if let restored { await choose(restored) }
    else { warning = "Choose the literature folder again in Files." }
  }

  func choose(_ folder: URL) async {
    url = folder
    warning = nil
    let bookmark = await Task.detached {
      withFile(folder) {
        try? folder.bookmarkData(options: .minimalBookmark, includingResourceValuesForKeys: nil, relativeTo: nil)
      }
    }.value
    guard url == folder else { return }
    defaults?.set(bookmark, forKey: key)
    if bookmark == nil { warning = "Folder access is limited to this session." }
  }
}

struct LiteratureFolderButton: View {
  @EnvironmentObject private var folder: LiteratureFolder
  @State private var picking = false
  let compact: Bool

  var body: some View {
    HStack {
      Button { picking = true } label: {
        ViewThatFits(in: .horizontal) {
          Text("Literature Folder…").fixedSize()
          Image(systemName: "folder").frame(minWidth: 24, minHeight: 30)
        }
      }
      .accessibilityLabel("Literature Folder…")
      .buttonStyle(.bordered).font(.subheadline)
      if !compact {
        Group {
          if let warning = folder.warning {
            Text(warning).fixedSize(horizontal: false, vertical: true)
          } else if let url = folder.url {
            ViewThatFits(in: .horizontal) {
              Text(url.path).fixedSize()
              Text(url.lastPathComponent).lineLimit(1).truncationMode(.middle)
            }
          } else {
            ViewThatFits(in: .horizontal) {
              Text("Choose the literature folder inside your Org-roam directory.").fixedSize()
              Text("Choose an Org-roam folder.")
            }
          }
        }.font(.caption).foregroundStyle(.secondary)
      }
    }
    .referenceFilePicker(.folder, isPresented: $picking) { url in
      Task { await folder.choose(url) }
    }
  }
}

struct LiteratureNoteSheet: View {
  @EnvironmentObject private var folder: LiteratureFolder
  @Environment(\.dismiss) private var dismiss
  let entry: BibTeXEntry
  @State private var pending: OrgExporter.ReferenceKind?
  @State private var picking = false
  @State private var busy = false
  @State private var failure = ""
  @State private var note: LiteratureNote?
  @State private var draft = ""
  @State private var discard = false
  @State private var share: SharedFile?

  private var changed: Bool { note.map { !$0.text.utf8.elementsEqual(draft.utf8) } ?? false }

  var body: some View {
    Group {
      if let note {
        NavigationStack {
          TextEditor(text: $draft)
            .accessibilityIdentifier("literature-text")
            .font(.system(.body, design: .monospaced))
            .textInputAutocapitalization(.never).autocorrectionDisabled()
            .padding(.horizontal, 12)
            .navigationTitle(note.name).navigationBarTitleDisplayMode(.inline)
            .toolbar {
              ToolbarItem(placement: .cancellationAction) {
                Button(changed ? "Cancel" : "Done") {
                  if changed { discard = true } else { dismiss() }
                }
              }
              ToolbarItem(placement: .secondaryAction) {
                Button("Share a copy") {
                  do { share = try SharedFile(note.name, text: draft) }
                  catch { failure = error.localizedDescription }
                }
              }
              ToolbarItem(placement: .confirmationAction) {
                Button("Save") { save(note) }.disabled(!changed)
              }
            }
        }
      } else {
        LiteratureNoteChoice(entry: entry, cancel: { dismiss() }) { kind in
          if let url = folder.url { open(url, kind: kind) }
          else { pending = kind; picking = true }
        }
      }
    }
    .disabled(busy)
    .overlay { if busy { ProgressView().padding().background(.regularMaterial) } }
    .interactiveDismissDisabled(changed || busy)
    .presentationDetents(note == nil ? [.medium, .large] : [.large])
    .referenceFilePicker(.folder, isPresented: $picking) { url in
      guard let pending else { return }
      Task { await folder.choose(url) }
      open(url, kind: pending)
    }
    .sheet(item: $share) { ShareSheet(file: $0) }
    .confirmationDialog("Discard unsaved changes?", isPresented: $discard, titleVisibility: .visible) {
      Button("Discard changes", role: .destructive) { dismiss() }
      Button("Keep editing", role: .cancel) {}
    }
    .alert("Literature note", isPresented: Binding(get: { !failure.isEmpty }, set: { if !$0 { failure = "" } })) {
      Button("OK", role: .cancel) {}
    } message: { Text(failure) }
  }

  private func open(_ url: URL, kind: OrgExporter.ReferenceKind) {
    busy = true
    Task {
      defer { busy = false }
      do {
        let loaded = try await Task.detached(priority: .userInitiated) { [entry] in
          try LiteratureNote.open(in: url, entry: entry, kind: kind)
        }.value
        draft = loaded.text
        note = loaded
      } catch { failure = error.localizedDescription }
    }
  }

  private func save(_ note: LiteratureNote) {
    busy = true
    Task {
      defer { busy = false }
      do {
        try await Task.detached(priority: .userInitiated) { [draft] in try note.save(draft) }.value
        dismiss()
      } catch { failure = error.localizedDescription }
    }
  }
}
