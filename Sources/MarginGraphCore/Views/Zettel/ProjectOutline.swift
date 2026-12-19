import SwiftUI
import UniformTypeIdentifiers

struct Manuscript: FileDocument {
    enum Format: String, CaseIterable {
        case markdown = "md", org
        var type: UTType { UTType(filenameExtension: rawValue, conformingTo: .plainText) ?? .plainText }
    }

    static var readableContentTypes: [UTType] { [.plainText] }
    let text: String

    init(title: String, notes: [ZettelNote], format: Format) {
        let org = format == .org
        let titles = Dictionary(uniqueKeysWithValues: notes.map { ($0.id, $0.title) })
        func prose(_ value: String) -> String {
            let edits = ZettelLinkSyntax.references(in: value).compactMap { ref -> (NSRange, String)? in
                guard let id = ref.targetId else { return nil }
                let label = ref.label.isEmpty ? titles[id] ?? "" : ref.label
                guard !label.isEmpty else { return nil }
                return (ref.range, label)
            }
            return NoteTextLinks.replacing(in: value, edits: edits).trimmingCharacters(in: .whitespacesAndNewlines)
        }
        var blocks = [(org ? "#+title: " : "# ") + title]
        for (index, note) in notes.enumerated() {
            let heading = note.title.isEmpty ? "Note \(index + 1)" : prose(note.title)
            blocks.append((org ? "* " : "## ") + heading)
            if let key = note.citationKey, !key.isEmpty {
                let location = note.pageOrLocation.map { ", " + $0 } ?? ""
                blocks.append(org ? "[cite:@\(key)\(location)]" : "[@\(key)\(location)]")
            }
            let quote = prose(note.excerpt)
            if !quote.isEmpty {
                blocks.append(org ? "#+begin_quote\n\(quote)\n#+end_quote" :
                    quote.components(separatedBy: "\n").map { "> " + $0 }.joined(separator: "\n"))
            }
            let body = prose(note.body)
            if !body.isEmpty { blocks.append(body) }
        }
        text = blocks.joined(separator: "\n\n") + "\n"
    }

    init(configuration: ReadConfiguration) throws {
        guard let data = configuration.file.regularFileContents else { throw CocoaError(.fileReadCorruptFile) }
        text = String(decoding: data, as: UTF8.self)
    }

    func fileWrapper(configuration: WriteConfiguration) throws -> FileWrapper {
        FileWrapper(regularFileWithContents: Data(text.utf8))
    }
}

struct ProjectOutline: View {
    @Bindable var store: ZettelWorkspaceStore
    let projectID: UUID
    @Environment(\.dismiss) private var dismiss
    @State private var snapshot: Snapshot?
    @State private var adding = false
    @State private var query = ""
    @State private var menu = false
    @State private var message: String?
    @State private var export: Manuscript?
    @State private var format = Manuscript.Format.markdown
    @State private var exporting = false
    @State private var preparing = false

    private struct Snapshot: Sendable {
        let project: ZettelProject
        let notes: [ZettelNote]
        let choices: [ZettelNote]
        let previews: [String: ZettelRowPreview]
    }

    private struct Request: Equatable {
        let revision: Int
        let query: String?
    }

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Text(snapshot?.project.name ?? "Project Outline").font(.headline).lineLimit(1)
                Spacer()
                ZettelTool("Link Note", "plus") { adding.toggle(); query = ""; menu = false }
                ZettelTool("Project Actions", "ellipsis") { menu.toggle(); adding = false }
                Button("Done") { dismiss() }.keyboardShortcut(.cancelAction).frame(minHeight: 44)
            }.padding(.horizontal)
            if menu {
                VStack(alignment: .leading, spacing: 0) {
                    ForEach(Manuscript.Format.allCases, id: \.self) { type in
                        Button(type == .org ? "Export Project as Org Manuscript" : "Export Project as Markdown") {
                            format = type
                            menu = false
                            preparing = true
                        }.frame(minHeight: 44)
                    }
                }.frame(maxWidth: .infinity, alignment: .leading).padding(.horizontal)
                    .background(MarginNoteTheme.raised).disabled(snapshot?.notes.isEmpty != false)
            }
            if adding {
                TextField("Find a note to link", text: $query).textFieldStyle(.roundedBorder).padding(.horizontal)
                    .padding(.bottom, 8)
            }
            Divider()
            if let message { Text(message).foregroundStyle(MarginNoteTheme.destructive).padding(8) }
            if let snapshot {
                ScrollView {
                    LazyVStack(spacing: 10) {
                        let entries = adding ? snapshot.choices : snapshot.notes
                        if entries.isEmpty {
                            Text(adding ? "No matching notes" : "Link a note with + to start your manuscript.")
                                .foregroundStyle(.secondary).padding()
                        }
                        ForEach(Array(entries.enumerated()), id: \.element.id) { index, note in
                            card(snapshot, note, index)
                        }
                    }.padding(14)
                }
            } else { Spacer(); ProgressView(); Spacer() }
            Divider()
            HStack {
                Text("\(snapshot?.notes.count ?? 0) notes").foregroundStyle(.secondary)
                Spacer()
                ZettelTool("Undo", "arrow.uturn.backward", hint: store.undoTitle) { store.undo() }
                    .disabled(!store.canUndo).keyboardShortcut("z", modifiers: .command)
                ZettelTool("Redo", "arrow.uturn.forward", hint: store.redoTitle) { store.redo() }
                    .disabled(!store.canRedo).keyboardShortcut("z", modifiers: [.shift, .command])
            }.padding(.horizontal).frame(minHeight: 48)
        }
        .background(MarginNoteTheme.Notes.paper)
        #if os(macOS)
        .frame(width: 540, height: 560)
        #endif
        .tooltipContainer()
        .task(id: Request(revision: store.graphRevision, query: adding ? query : nil)) { await refresh() }
        .task(id: preparing) {
            guard preparing, let snapshot else { return }
            defer { preparing = false }
            let draft = await Task.detached(priority: .userInitiated) { [format] in
                Manuscript(title: snapshot.project.name, notes: snapshot.notes, format: format)
            }.value
            if !Task.isCancelled { export = draft; exporting = true }
        }
        .fileExporter(isPresented: $exporting, document: export, contentType: format.type,
                      defaultFilename: (snapshot?.project.name ?? "Draft").replacingOccurrences(of: "/", with: "-")
                        + "." + format.rawValue) { result in
            if case .failure(let error) = result { message = error.localizedDescription }
        }
    }

    private func refresh() async {
        do {
            snapshot = try await store.database.zettelRead { [projectID, adding, query] db in
                guard let project = try db.getZettelProject(id: projectID) else {
                    throw ZettelValidationError(message: "Project is no longer available.")
                }
                let notes = try db.outlineNotes(project)
                let included = Set(notes.map(\.id))
                let source = ZettelNote(kind: .project, projectId: projectID)
                let choices = adding ? try db.filteredCandidates(for: source, query: query)
                    .filter { !included.contains($0.id) } : []
                let previews = try db.rowPreviews((notes + choices).map(ZettelListItem.note))
                return Snapshot(project: project, notes: notes, choices: choices, previews: previews)
            }
        } catch {
            if !Task.isCancelled { message = error.localizedDescription; snapshot = nil }
        }
    }

    private enum Edit { case append(UUID), move(Int, Int), remove(Int) }

    private func change(_ snapshot: Snapshot, _ edit: Edit) {
        var ids = snapshot.notes.map(\.id)
        var removed: UUID?
        switch edit {
        case .append(let id): ids.append(id)
        case .move(let index, let delta): ids.swapAt(index, index + delta)
        case .remove(let index): removed = ids.remove(at: index)
        }
        do {
            try store.updateOutline(snapshot.project, order: ids, removing: removed)
            adding = false
            message = nil
        } catch { message = error.localizedDescription }
    }

    private func card(_ snapshot: Snapshot, _ note: ZettelNote, _ index: Int) -> some View {
        let item = ZettelListItem.note(note)
        let preview = snapshot.previews[item.id] ?? ZettelRowPreview(item)
        return VStack(alignment: .leading, spacing: 6) {
            Button {
                if adding { change(snapshot, .append(note.id)) }
                else { dismiss(); store.open(note.id) }
            } label: {
                VStack(alignment: .leading, spacing: 7) {
                    HStack {
                        Text(note.kind.rawValue.capitalized).font(.caption.weight(.medium)).zettelBadge()
                        if let key = note.citationKey { Text(key).font(.caption).lineLimit(1) }
                        Spacer()
                        Image(systemName: adding ? "plus" : "arrow.up.right")
                    }.foregroundStyle(MarginNoteTheme.Notes.teal)
                    Text(preview.title).font(.headline).lineLimit(4)
                    if !preview.detail.isEmpty {
                        Text(preview.detail).font(.system(.body, design: .serif))
                            .foregroundStyle(MarginNoteTheme.Notes.muted).lineLimit(3)
                    }
                }.multilineTextAlignment(.leading).frame(maxWidth: .infinity, alignment: .leading).contentShape(Rectangle())
            }.buttonStyle(.plain).accessibilityHint(adding ? "Add to outline" : "Open in Notes")
                .accessibilityValue(adding ? "" : "\(index + 1) of \(snapshot.notes.count)")
            if !adding {
                HStack {
                    Text("\(index + 1)").monospacedDigit().foregroundStyle(.secondary).accessibilityHidden(true)
                    Spacer()
                    ZettelTool("Move Up", "arrow.up") { change(snapshot, .move(index, -1)) }
                        .accessibilityValue(preview.title).disabled(index == 0)
                    ZettelTool("Move Down", "arrow.down") { change(snapshot, .move(index, 1)) }
                        .accessibilityValue(preview.title).disabled(index + 1 == snapshot.notes.count)
                    ZettelTool("Remove from Project", "minus.circle") { change(snapshot, .remove(index)) }
                        .accessibilityValue(preview.title)
                }
            }
        }.padding(12).background(MarginNoteTheme.raised, in: RoundedRectangle(cornerRadius: 12))
    }
}
