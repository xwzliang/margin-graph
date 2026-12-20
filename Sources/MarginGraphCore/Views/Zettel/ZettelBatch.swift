import SwiftUI

struct NoteSelection {
    var active = false
    private(set) var ids: Set<String> = []
    private var anchor: String?

    mutating func select(_ id: String, range: Bool, visible: [String], current: String?) {
        active = true
        if range, let start = (anchor ?? current).flatMap({ visible.firstIndex(of: $0) }),
           let end = visible.firstIndex(of: id) {
            anchor = visible[start]
            ids.formUnion(visible[min(start, end)...max(start, end)])
        } else {
            anchor = id
            if !ids.insert(id).inserted { ids.remove(id) }
        }
    }
}

enum NoteBatch {
    case merge, tag(String, remove: Bool), project(ZettelProject), review, delete

    var title: String {
        switch self {
        case .merge: "Merge Fleeting Notes"
        case .tag(_, let remove): remove ? "Remove Tags" : "Add Tags"
        case .project: "Add to Project"
        case .review: "Enroll in Review"
        case .delete: "Delete Selection"
        }
    }

    static func synthesis(_ items: [ZettelListItem]) -> ZettelNote {
        let bullets = items.map { item in
            let label = ZettelRowPreview(item).title.split(whereSeparator: \.isNewline).joined(separator: " ")
            return "- [[id:\(item.note.id)]] — \(label)"
        }
        return ZettelNote(kind: .permanent, body: bullets.joined(separator: "\n"))
    }

    static func tags(_ original: [String], changing values: [String], remove: Bool) -> [String] {
        func key(_ value: String) -> String { VaultTag.clean(value).lowercased() }
        if remove {
            let keys = Set(values.map(key))
            return original.filter { !keys.contains(key($0)) }
        }
        var seen = Set(original.map(key))
        return original + values.filter { !key($0).isEmpty && seen.insert(key($0)).inserted }
    }
}

extension Database {
    func batch(_ action: NoteBatch, items: [ZettelListItem]) throws -> ZettelChange {
        try transaction(immediate: true) {
            guard !items.isEmpty, Set(items.map(\.id)).count == items.count else { throw ZettelChange.conflict }
            // Validate the whole selection before an earlier deletion changes a later card's parent.
            for item in items {
                if let card = item.study?.card {
                    guard !MindMapLayers.isAnchor(card), try getCard(id: card.id) == card else { throw ZettelChange.conflict }
                } else if try getZettelNote(id: item.note.id) != item.note { throw ZettelChange.conflict }
            }
            var change = ZettelChange(name: action.title)
            let now = Date()
            func update(_ original: ZettelNote, _ note: ZettelNote) throws {
                var entry = ZettelChange(name: action.title)
                entry.before.notes = [original]
                var note = note
                note.updatedAt = now
                try writeZettelNote(note, validate: false)
                guard let stored = try getZettelNote(id: note.id) else { throw ZettelChange.conflict }
                entry.after.notes = [stored]
                change.steps.append(entry)
            }
            func remove(_ item: ZettelListItem) throws {
                var entry = ZettelChange(name: action.title)
                let id = item.note.id
                if item.study != nil {
                    guard let card = try getCard(id: id) else { throw ZettelChange.conflict }
                    entry.before.card = try .init(card, in: self)
                    let connections = try ZettelChange.Connections(card, in: self)
                    entry.deletion = connections
                    try connections.remove(card, in: self)
                } else {
                    entry.before.notes = [item.note]
                    entry.scheduleID = id
                    entry.before.schedule = try zettelReviews(id: id).first
                    try zettelDelete("DELETE FROM zettel_notes WHERE id=?", id: id)
                }
                change.steps.append(entry)
            }

            switch action {
            case .delete:
                for item in items { try remove(item) }
            case .tag(let text, let remove):
                let values = text.split(whereSeparator: { $0 == "," || $0.isNewline })
                    .map { VaultTag.clean(String($0)) }.filter { !$0.isEmpty }
                guard !values.isEmpty else { throw ZettelValidationError(message: "Enter a tag.") }
                for item in items {
                    let tags = NoteBatch.tags(item.note.tags, changing: values, remove: remove)
                    guard tags != item.note.tags else { continue }
                    if var card = item.study?.card {
                        var entry = ZettelChange(name: action.title)
                        entry.before.card = try .init(card, in: self)
                        card.tags = tags
                        card.updatedAt = now
                        try updateCard(card)
                        guard let saved = try getCard(id: card.id) else { throw ZettelChange.conflict }
                        entry.after.card = try .init(saved, in: self)
                        change.steps.append(entry)
                    } else {
                        var note = item.note
                        note.tags = tags
                        try update(item.note, note)
                    }
                }
            case .review:
                for item in items {
                    let note = item.note
                    guard item.study == nil, note.canReview else {
                        throw ZettelValidationError(message: "Select only Permanent or Literature notes for Review.")
                    }
                    guard try zettelReviews(id: note.id).isEmpty else { continue }
                    var entry = ZettelChange(name: action.title)
                    entry.scheduleID = note.id
                    try writeZettelReview(ReviewItem(cardId: note.id, dueDate: now))
                    entry.after.schedule = try zettelReviews(id: note.id).first
                    change.steps.append(entry)
                }
            case .project(let project):
                guard try getZettelProject(id: project.id) == project, items.allSatisfy({ $0.study == nil }) else {
                    throw ZettelChange.conflict
                }
                var edited = project
                var outline = project.outline ?? .init()
                outline.order = try outlineNotes(project).map(\.id)
                var members = Set(outline.order)
                for item in items where members.insert(item.note.id).inserted { outline.order.append(item.note.id) }
                outline.omitted.removeAll { members.contains($0) }
                edited.outline = outline
                edited.updatedAt = now
                change.before.project = project
                try writeZettelProject(edited)
                change.after.project = try getZettelProject(id: project.id)
            case .merge:
                guard items.count > 1, items.allSatisfy({ $0.study == nil && $0.note.kind == .fleeting }) else {
                    throw ZettelValidationError(message: "Select at least two Fleeting notes to merge.")
                }
                let ordered = items.sorted {
                    let a = $0.note, b = $1.note
                    return a.createdAt == b.createdAt ? $0.id < $1.id : a.createdAt < b.createdAt
                }
                var merged = ordered[0].note
                let retired = Set(ordered.dropFirst().map { $0.note.id })
                func redirect(_ text: String) -> String {
                    let edits = ZettelLinkSyntax.references(in: text).compactMap { ref -> (NSRange, String)? in
                        guard let id = ref.targetId, retired.contains(id) else { return nil }
                        let token = (text as NSString).substring(with: ref.range)
                        return (ref.range, token.replacingOccurrences(of: id.uuidString, with: merged.id.uuidString,
                                                                     options: .caseInsensitive))
                    }
                    return NoteTextLinks.replacing(in: text, edits: edits)
                }
                for item in ordered.dropFirst() {
                    let note = item.note
                    merged.tags = NoteBatch.tags(merged.tags, changing: note.tags, remove: false)
                    merged.body = [merged.body, note.title, note.excerpt, note.body].filter { !$0.isEmpty }
                        .joined(separator: "\n\n")
                }
                merged.body = redirect(merged.body)
                merged.excerpt = redirect(merged.excerpt)
                try update(ordered[0].note, merged)
                // Keep incoming vault links pointed at the survivor, including links
                // from other fleeting notes omitted by the inspector's backlink filter.
                var sources = Set<UUID>()
                for id in retired {
                    sources.formUnion(try zettelRows("SELECT source_id FROM zettel_links WHERE target_id=?",
                                                      [id.uuidString]) { try zettelID($0, 0) })
                }
                for id in sources where !retired.contains(id) && id != merged.id {
                    guard let source = try getZettelNote(id: id) else { throw ZettelChange.conflict }
                    var edited = source
                    edited.body = redirect(source.body)
                    edited.excerpt = redirect(source.excerpt)
                    try update(source, edited)
                }
                for item in ordered.dropFirst() { try remove(item) }
            }
            guard !change.steps.isEmpty || change.after.project != nil else {
                throw ZettelValidationError(message: "The selected notes already match this action.")
            }
            return change
        }
    }
}


struct NoteBatchBar: View {
    let store: ZettelWorkspaceStore
    let items: [ZettelListItem]
    let finish: () -> Void
    @State private var showing = false

    var body: some View {
        HStack(spacing: 8) {
            Text("\(items.count) selected").font(.callout.weight(.medium)).lineLimit(1)
            Spacer(minLength: 0)
            Button { showing = true } label: {
                Label("Actions", systemImage: "ellipsis.circle")
                    .font(.callout.weight(.medium)).frame(minHeight: 44).contentShape(Rectangle())
            }.buttonStyle(.plain).foregroundStyle(MarginNoteTheme.Notes.teal)
                .disabled(items.isEmpty).accessibilityLabel("Selection Actions")
            ZettelTool("Cancel Selection", "xmark", shortcut: "Esc", action: finish)
                .keyboardShortcut(.cancelAction)
        }.padding(.horizontal, 10).background(MarginNoteTheme.raised)
            .sheet(isPresented: $showing) {
                NoteBatchSheet(store: store, items: items) { showing = false; finish() }
            }
    }
}

private struct NoteBatchSheet: View {
    let store: ZettelWorkspaceStore
    let items: [ZettelListItem]
    let finish: () -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var tags = ""
    @State private var projects: [ZettelProject] = []
    @State private var issue: String?
    @State private var confirming = false
    private enum Page { case actions, project, add, remove }
    @State private var page = Page.actions

    private func apply(_ action: NoteBatch) {
        do {
            try store.performBatch(action, items: items)
            finish()
        } catch { issue = error.localizedDescription }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack {
                if page != .actions {
                    ZettelTool("Back to Actions", "chevron.left") { page = .actions; issue = nil }
                }
                Text("\(items.count) selected").font(.headline)
                Spacer()
                Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction).frame(minHeight: 44)
            }
            Divider()
            if let issue { Text(issue).font(.callout).foregroundStyle(MarginNoteTheme.destructive).padding(.vertical, 6) }
            ScrollView {
                VStack(alignment: .leading, spacing: 0) {
                    switch page {
                    case .actions:
                        action("Synthesize into Permanent Note", "globe") {
                            finish()
                            store.synthesize(items)
                        }
                        action("Merge Fleeting Notes", "arrow.triangle.merge") { apply(.merge) }
                            .disabled(items.count < 2 || !items.allSatisfy { $0.study == nil && $0.note.kind == .fleeting })
                        Divider()
                        action("Add Tags", "tag") { page = .add }
                        action("Remove Tags", "tag.slash") { page = .remove }
                        action("Add to Project", "folder.badge.plus") { page = .project }
                            .disabled(items.contains { $0.study != nil })
                        action("Enroll in Review", "rectangle.stack") { apply(.review) }
                            .disabled(!items.allSatisfy { $0.study == nil && $0.note.canReview })
                        Divider()
                        action("Delete Selection", "trash") { confirming = true }
                            .foregroundStyle(MarginNoteTheme.destructive)
                    case .project:
                        if projects.isEmpty {
                            Text("Create a project in Projects first.").foregroundStyle(.secondary).padding(.top)
                        }
                        ForEach(projects) { project in
                            action(project.name, "folder") { apply(.project(project)) }
                        }
                    case .add, .remove:
                        TextField("Tags separated by commas", text: $tags)
                            .textFieldStyle(.roundedBorder).padding(.vertical, 14)
                            .onSubmit { apply(.tag(tags, remove: page == .remove)) }
                        action(page == .add ? "Add Tags" : "Remove Tags", "checkmark") {
                            apply(.tag(tags, remove: page == .remove))
                        }.disabled(VaultTag.clean(tags).isEmpty)
                    }
                }
            }
        }.padding(.horizontal, 18).padding(.vertical, 8).zettelSheet(height: 430, sized: true)
            .task(id: page) {
                guard page == .project else { return }
                do { projects = try await store.database.zettelRead { try $0.zettelProjects() } }
                catch { if !Task.isCancelled { issue = error.localizedDescription } }
            }
            .alert("Delete \(items.count) selected items?", isPresented: $confirming) {
                Button("Cancel", role: .cancel) {}
                Button("Delete", role: .destructive) { apply(.delete) }
            } message: {
                if items.contains(where: { $0.study != nil }) {
                    Text("This also removes selected Study cards from their mind maps and decks.")
                }
            }
    }

    private func action(_ title: String, _ icon: String, _ handler: @escaping () -> Void) -> some View {
        Button(action: handler) {
            Label(title, systemImage: icon)
                .frame(maxWidth: .infinity, minHeight: 46, alignment: .leading)
                .contentShape(Rectangle())
        }.buttonStyle(.plain)
    }
}
