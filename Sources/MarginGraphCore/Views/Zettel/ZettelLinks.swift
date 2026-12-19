import SwiftUI

struct ZettelLinkPicker: View {
    let store: ZettelWorkspaceStore
    let draft: ZettelDraft
    @State private var query = ""
    @State private var candidates: [ZettelNote] = []
    @State private var error: String?
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        VStack(spacing: 10) {
            HStack {
                Text("Insert Note Link").font(.headline)
                Spacer()
                Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction).appTooltip("Cancel")
            }
            TextField("Search notes · regex", text: $query).textFieldStyle(.roundedBorder)
            if let error { Text(error).foregroundStyle(.red) }
            ScrollView {
                LazyVStack(spacing: 0) {
                    if candidates.isEmpty { Text("No matching notes").foregroundStyle(.secondary).padding() }
                    ForEach(candidates) { note in
                        Button {
                            let title = note.title.isEmpty ? String(note.body.prefix(64)) : note.title
                            let label = title.replacingOccurrences(of: "]", with: "）")
                                .split(whereSeparator: \.isNewline).joined(separator: " ")
                            draft.append(ZettelLinkSyntax.orgLink(id: note.id, label: label))
                            dismiss()
                        } label: { ZettelRow(note: note) }.buttonStyle(.plain)
                            .appTooltip("Insert Note Link").accessibilityLabel(note.title.isEmpty ? note.body : note.title)
                        Divider()
                    }
                }
            }
        }.padding(18).zettelSheet(height: 420)
            .task(id: query) {
                do {
                    if !query.isEmpty { try await Task.sleep(for: .milliseconds(150)) }
                    candidates = try await store.candidates(for: draft.note, query: query)
                } catch { if !Task.isCancelled { self.error = error.localizedDescription } }
            }
    }
}

struct ZettelInspector: View {
    @Bindable var store: ZettelWorkspaceStore
    let draft: ZettelDraft
    var drawer = false
    @State private var rows: [Row] = []

    private struct Row: Identifiable, Sendable {
        let id: UUID
        let title: String
        let card: Bool
    }

    var body: some View {
        VStack(spacing: 0) {
            Picker("Links", selection: $store.backwards) {
                Text("Forward Links").tag(false)
                Text("Backlinks").tag(true)
            }.labelsHidden().pickerStyle(.segmented).padding(.horizontal, 10).frame(height: 44)
            Divider()
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 0) {
                    if rows.isEmpty {
                        Text(store.backwards ? "No backlinks" : "No forward links")
                            .foregroundStyle(.secondary).padding()
                    }
                    ForEach(rows) { row in
                        Button {
                            if drawer { store.inspector = false }
                            store.open(row.id)
                        } label: {
                            Label(row.title, systemImage: row.card ? "arrow.triangle.branch" : "note.text")
                                .multilineTextAlignment(.leading).lineLimit(3).padding(12)
                                .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading).contentShape(Rectangle())
                        }.buttonStyle(.plain).appTooltip(row.card ? "Open Study Card in Notes" : "Open Note").accessibilityLabel(row.title)
                        Divider()
                    }
                }
            }
        }
        .task(id: Request(id: draft.id, updated: draft.saved?.updatedAt, backwards: store.backwards,
                          body: draft.study == nil ? nil : draft.note.body, revision: store.graphRevision)) {
            rows = []
            do {
                let study = draft.study != nil
                if study { try await Task.sleep(for: .milliseconds(150)) }
                let result = try await store.database.zettelRead { [id = draft.id, note = draft.note, back = store.backwards] db in
                    if study && back {
                        return try db.zettelNotesLinkedToCard(cardId: id).map {
                            Row(id: $0.id, title: $0.title.isEmpty ? String($0.body.prefix(100)) : $0.title, card: false)
                        }
                    }
                    let links = try study ? ZettelLinkSyntax.links(in: note) :
                        back ? db.backlinks(forZettelId: id) : db.forwardLinks(forZettelId: id)
                    var seen = Set<UUID>()
                    return try links.compactMap { link -> Row? in
                        let target = back ? link.sourceId : link.targetId
                        guard seen.insert(target).inserted else { return nil }
                        let note = try db.getZettelNote(id: target)
                        if note == nil, let card = try db.studyGraphNodes(ids: [target.uuidString]).first {
                            return Row(id: target, title: card.label, card: true)
                        }
                        let title = note?.title ?? link.label
                        return Row(id: target, title: title.isEmpty ? String((note?.body ?? "").prefix(100)) : title, card: false)
                    }
                }
                if !Task.isCancelled { rows = result }
            } catch { if !Task.isCancelled { store.error = error.localizedDescription } }
        }
    }

    private struct Request: Equatable {
        let id: UUID
        let updated: Date?
        let backwards: Bool
        let body: String?
        let revision: Int
    }
}
