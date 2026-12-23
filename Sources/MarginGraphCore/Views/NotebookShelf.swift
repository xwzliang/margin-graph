import SwiftUI

enum NotebookFilter: String, CaseIterable {
    case all = "All", populated = "With Cards", empty = "Empty", backups = "Backups"

    func results(_ topics: [Topic], counts: [UUID: Int], query: String, recent: Bool) -> [Topic] {
        let term = query.trimmingCharacters(in: .whitespacesAndNewlines)
        return topics.filter { topic in
            guard topic.isBackup == (self == .backups) else { return false }
            let hasCards = counts[topic.id, default: 0] > 0
            return (self == .all || self == .backups || hasCards == (self == .populated))
                && (term.isEmpty || topic.displayTitle.localizedCaseInsensitiveContains(term))
        }.sorted {
            if recent && $0.updatedAt != $1.updatedAt { return $0.updatedAt > $1.updatedAt }
            let order = $0.displayTitle.localizedCaseInsensitiveCompare($1.displayTitle)
            return order == .orderedSame ? $0.id.uuidString < $1.id.uuidString : order == .orderedAscending
        }
    }
}

enum NotebookShelfMenu {
    enum Action { case open, rename, delete }
    case actions(Topic, (Action) -> Void)
    case filter(NotebookFilter, (NotebookFilter) -> Void)

    var topicID: UUID? {
        if case .actions(let topic, _) = self { return topic.id }
        return nil
    }

    var filtering: Bool {
        if case .filter = self { return true }
        return false
    }

    @MainActor @ViewBuilder var content: some View {
        switch self {
        case .actions(let topic, let choose):
            NotebookActionCardView(topic: topic, onOpen: { choose(.open) },
                                   onRename: { choose(.rename) }, onDelete: { choose(.delete) })
        case .filter(let current, let choose):
            VStack(spacing: 0) {
                ForEach(NotebookFilter.allCases, id: \.self) { filter in
                    Button { choose(filter) } label: {
                        ShelfMenuLabel(title: filter.rawValue, icon: current == filter ? "checkmark" : "square.grid.2x2")
                    }
                    .accessibilityAddTraits(current == filter ? .isSelected : [])
                }
            }.buttonStyle(.plain).padding(6)
        }
    }
}

extension View {
    func notebookMenu(_ menu: Binding<NotebookShelfMenu?>) -> some View {
        shelfPopup(menu, identifier: "notebook.actions") { $0.content }
    }
}

public struct NotebookActionCardView: View {
    public var topic: Topic
    public var onOpen: () -> Void
    public var onRename: () -> Void
    public var onDelete: () -> Void

    public init(topic: Topic, onOpen: @escaping () -> Void, onRename: @escaping () -> Void, onDelete: @escaping () -> Void) {
        self.topic = topic
        self.onOpen = onOpen
        self.onRename = onRename
        self.onDelete = onDelete
    }

    public var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            Button(action: onOpen) { ShelfMenuLabel(title: "Open Notebook", icon: "book.fill", tint: .accentColor) }
            Divider().padding(.vertical, 2)
            Button(action: onRename) { ShelfMenuLabel(title: "Rename…", icon: "pencil") }
            Divider().padding(.vertical, 2)
            Button(role: .destructive, action: onDelete) {
                ShelfMenuLabel(title: "Delete", icon: "trash", tint: .red, textColor: .red)
            }
        }.buttonStyle(.plain).padding(6).frame(maxWidth: 170)
    }
}

struct NotebookTile<Artwork: View>: View {
    let topic: Topic
    let count: Int
    let list: Bool
    let selecting: Bool
    let selected: Bool
    @Binding var menu: NotebookShelfMenu?
    let open: () -> Void
    let rename: () -> Void
    let delete: () -> Void
    @ViewBuilder let artwork: () -> Artwork

    private var detail: String { count == 1 ? "1 card" : "\(count) cards" }
    private var label: String { "Actions for notebook " + topic.displayTitle }
    private var active: Bool { menu?.topicID == topic.id }

    private func showActions() {
        menu = .actions(topic) { action in
            menu = nil
            switch action {
            case .open: open()
            case .rename: rename()
            case .delete: delete()
            }
        }
    }

    private var cover: some View {
        Button(action: open) {
            if list {
                HStack(spacing: 12) {
                    if selecting {
                        Image(systemName: selected ? "checkmark.circle.fill" : "circle")
                            .foregroundStyle(selected ? Color.accentColor : Color.secondary)
                    }
                    Image(systemName: "book.closed").foregroundStyle(.secondary)
                    Text(verbatim: topic.displayTitle).lineLimit(2).multilineTextAlignment(.leading)
                    Spacer()
                    Text(verbatim: detail).font(.caption).monospacedDigit().foregroundStyle(.secondary).fixedSize()
                }
                .frame(minHeight: 44).contentShape(Rectangle())
            } else {
                VStack(spacing: 6) {
                    artwork().shelfSelection(enabled: selecting, selected: selected, cornerRadius: 3)
                    ShelfTitle(title: topic.displayTitle)
                }.contentShape(Rectangle())
            }
        }
        .buttonStyle(.plain)
        .accessibilityLabel(Text(verbatim: topic.displayTitle + ", " + detail))
        .accessibilityAddTraits(selected ? .isSelected : [])
        .contextMenu {
            if !selecting {
                Button("Open Notebook", action: open)
                Divider()
                Button("Rename…", action: rename)
                #if os(iOS)
                CopyDeepLink(url: DeepLinkHandler.url(forTopic: topic.id), title: "Copy Notebook Link")
                #endif
                Divider()
                Button("Delete", role: .destructive, action: delete)
            }
        }
    }

    var body: some View {
        if list {
            HStack(spacing: 4) {
                cover
                if !selecting {
                    CloudItemButton(id: .init(.notebook, topic.id), title: topic.displayTitle)
                    Button(action: showActions) {
                        Image(systemName: "ellipsis").frame(width: 44, height: 44).contentShape(Rectangle())
                    }.buttonStyle(.plain).appTooltip(label)
                        .anchorPreference(key: ShelfMenuAnchor.self, value: .bounds) { active ? $0 : nil }
                }
            }.font(.system(size: 13)).overlay(alignment: .bottom) { Divider() }
        } else {
            VStack(spacing: 0) {
                cover
                ShelfFooter(active: active, label: label, action: showActions, selecting: selecting,
                            cloudID: .init(.notebook, topic.id), cloudTitle: topic.displayTitle) {
                    Text(verbatim: detail).foregroundStyle(.secondary).lineLimit(1).minimumScaleFactor(0.7).frame(maxWidth: 56, alignment: .leading)
                }
            }.frame(width: ShelfLayout.coverWidth)
        }
    }
}

// Resolve only visible tiles, in order, away from SwiftUI's render pass.
// A changing selection or search must not rebuild the document index.
private actor NotebookCoverLookup {
    let index: StudyDocumentIndex
    let database: Database?

    init(documents: [Document], database: Database?) {
        self.index = StudyDocumentIndex(documents)
        self.database = database
    }

    func cover(for topic: Topic) -> Document? {
        guard !Task.isCancelled else { return nil }
        return try? index.cover(for: topic, database: database)
    }
}

private struct NotebookPreview<Artwork: View>: View {
    let topic: Topic
    let count: Int
    let lookup: NotebookCoverLookup
    let artwork: (Document?, Int) -> Artwork
    @State private var book: Document?

    private struct Request: Equatable {
        let topic: Topic
        let count: Int
        let lookup: ObjectIdentifier
    }

    var body: some View {
        artwork(book, count)
            .task(id: Request(topic: topic, count: count, lookup: ObjectIdentifier(lookup))) {
                let match = await lookup.cover(for: topic)
                guard !Task.isCancelled else { return }
                book = match
            }
    }
}

struct NotebookBrowser<Artwork: View, Tools: View>: View {
    let topics: [Topic]
    let counts: [UUID: Int]
    let documents: [Document]
    let database: Database?
    @Binding var query: String
    @Binding var searching: Bool
    @Binding var recent: Bool
    @Binding var menu: NotebookShelfMenu?
    let create: () -> Void
    let open: (Topic) -> Void
    let rename: (Topic, String) throws -> Void
    let remove: (NotebookRemoval) throws -> Void
    @ViewBuilder let artwork: (Document?, Int) -> Artwork
    @ViewBuilder let tools: () -> Tools

    private struct Catalog: Equatable {
        let documents: [Document]
        let database: ObjectIdentifier?
    }

    @State private var lookup = NotebookCoverLookup(documents: [], database: nil)
    @State private var filter = NotebookFilter.all
    @State private var list = false
    @State private var selecting = false
    @State private var selected = Set<UUID>()
    @State private var renaming: Topic?
    @State private var title = ""
    @State private var removal: NotebookRemoval?
    @State private var failure: String?
    @FocusState private var typing: Bool
    @Environment(\.marginCloud) private var cloud

    private func finishSelection() {
        selecting = false
        selected.removeAll()
    }

    private func batch(_ shown: Set<UUID>) -> some View {
        ShelfSelectionBar(shown: shown, selected: $selected, label: "Delete selected notebooks") {
            removal = NotebookRemoval(topics: topics.filter { selected.contains($0.id) }, counts: counts,
                                       hidden: selected.subtracting(shown).count)
        }
    }

    private func tile(_ topic: Topic) -> some View {
        let count = counts[topic.id, default: 0]
        return NotebookTile(topic: topic, count: count, list: list, selecting: selecting,
                            selected: selected.contains(topic.id), menu: $menu) {
            if selecting {
                if !selected.insert(topic.id).inserted { selected.remove(topic.id) }
            } else {
                typing = false
                open(topic)
            }
        } rename: {
            title = topic.isBackup ? topic.title : topic.displayTitle
            renaming = topic
        } delete: {
            removal = NotebookRemoval(topics: [topic], counts: counts)
        } artwork: {
            NotebookPreview(topic: topic, count: count, lookup: lookup, artwork: artwork)
        }
    }

    private func attempt(_ change: () throws -> Void) {
        do { try change() } catch { failure = error.localizedDescription }
    }

    var body: some View {
        let results = filter.results(topics, counts: counts, query: query, recent: recent)
        ShelfBrowser(results: results, kind: "notebook", newLabel: "New", filterLabel: "Filter notebooks",
                     sortLabel: "Sort notebooks", searchPrompt: "Search notebooks…", searchLabel: "Search Study",
                     filter: filter.rawValue, filtering: menu?.filtering == true,
                     query: $query, searching: $searching, recent: $recent, list: $list,
                     selecting: $selecting, selected: $selected, typing: $typing, create: create) {
            menu = .filter(filter) { next in
                menu = nil
                if (filter == .backups) != (next == .backups) { finishSelection() }
                filter = next
            }
        } tile: { tile($0) } empty: {
            let empty = topics.isEmpty
            ShelfEmptyState(
                icon: "square.grid.2x2",
                title: filter == .backups ? "No Backups Found" : (empty ? "No Study Notebooks" : "No Notebooks Found")
            ) {
                if empty {
                    ShelfEmptyButton(title: "New Notebook", prominent: true, action: create)
                }
            }
        } batch: { batch(Set(results.map(\.id))) } tools: { tools() }
        .onChange(of: Catalog(documents: documents, database: database.map(ObjectIdentifier.init)), initial: true) { _, _ in
            lookup = NotebookCoverLookup(documents: documents, database: database)
        }
        .onChange(of: topics.map(\.id)) { _, ids in
            selected.formIntersection(ids)
            if let id = menu?.topicID, !ids.contains(id) { menu = nil }
        }
        .alert("Rename Notebook", isPresented: Binding(get: { renaming != nil }, set: { if !$0 { renaming = nil } }),
               presenting: renaming) { topic in
            TextField("Notebook Title", text: $title)
            Button("Rename") {
                let trimmed = title.trimmingCharacters(in: .whitespacesAndNewlines)
                attempt { try rename(topic, trimmed) }
            }.disabled(title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            Button("Cancel", role: .cancel) {}
        }
        .alert(removal?.title ?? "", isPresented: Binding(get: { removal != nil }, set: { if !$0 { removal = nil } }),
               presenting: removal) { request in
            let syncedIDs = request.topics
                .map { CloudID(.notebook, $0.id) }
                .filter { cloud?.isSynced($0) == true }
            if !syncedIDs.isEmpty {
                Button("Delete Locally Only", role: .destructive) {
                    attempt {
                        try remove(request)
                        finishSelection()
                    }
                    Task { await cloud?.finishLocalDelete(syncedIDs, alsoDeleteFromCloud: false) }
                }
                Button("Delete Locally and from Cloud", role: .destructive) {
                    attempt {
                        try remove(request)
                        finishSelection()
                    }
                    Task { await cloud?.finishLocalDelete(syncedIDs, alsoDeleteFromCloud: true) }
                }
                Button("Cancel", role: .cancel) {}
            } else {
                Button("Delete", role: .destructive) {
                    attempt {
                        try remove(request)
                        finishSelection()
                    }
                }
                Button("Cancel", role: .cancel) {}
            }
        } message: { request in
            let syncedIDs = request.topics
                .map { CloudID(.notebook, $0.id) }
                .filter { cloud?.isSynced($0) == true }
            if !syncedIDs.isEmpty {
                let service = cloud?.serviceName ?? "the cloud"
                #if os(macOS)
                let device = "this Mac"
                #else
                let device = "this device"
                #endif
                Text(verbatim: request.message + "\n\nDelete Locally Only removes it from this library and stops syncing it on \(device). Delete Locally and from Cloud removes it from this library and \(service).")
            } else {
                Text(verbatim: request.message)
            }
        }
        .alert("Notebook", isPresented: Binding(get: { failure != nil }, set: { if !$0 { failure = nil } })) {
            Button("OK", role: .cancel) {}
        } message: { Text(verbatim: failure ?? "") }
        #if os(iOS)
        .preference(key: LibraryCommandsSuspended.self, value: selecting || renaming != nil || removal != nil || typing)
        #endif
    }
}
