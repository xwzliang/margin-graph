import SwiftUI

enum NotebookFilter: String, CaseIterable {
    case all = "All", populated = "With Cards", empty = "Empty"

    func results(_ topics: [Topic], counts: [UUID: Int], query: String, recent: Bool) -> [Topic] {
        let term = query.trimmingCharacters(in: .whitespacesAndNewlines)
        return topics.filter { topic in
            let hasCards = counts[topic.id, default: 0] > 0
            return (self == .all || hasCards == (self == .populated))
                && (term.isEmpty || topic.title.localizedCaseInsensitiveContains(term))
        }.sorted {
            if recent && $0.updatedAt != $1.updatedAt { return $0.updatedAt > $1.updatedAt }
            let order = $0.title.localizedCaseInsensitiveCompare($1.title)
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
        overlayPreferenceValue(ShelfMenuAnchor.self) { anchor in
            if let request = menu.wrappedValue {
                GeometryReader { proxy in
                    let size = proxy.size
                    let fallback = CGRect(x: (size.width - 44) / 2, y: 0, width: 44, height: 44)
                    InWindowPopoverContainer(anchorFrame: anchor.map { proxy[$0] } ?? fallback,
                                             containerWidth: size.width, containerHeight: size.height,
                                             popoverWidth: 170, shelfStyle: true,
                                             onDismiss: { menu.wrappedValue = nil }) {
                        #if os(iOS)
                        MenuScroll(availableHeight: max(0, size.height - 32), identifier: "notebook.actions") {
                            request.content
                        }
                        #else
                        request.content
                        #endif
                    }
                }
            }
        }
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
    private var label: String { "Actions for notebook " + topic.title }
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
                    Text(verbatim: topic.title).lineLimit(2).multilineTextAlignment(.leading)
                    Spacer()
                    Text(verbatim: detail).font(.caption).foregroundStyle(.secondary).fixedSize()
                }
                .frame(minHeight: 44).contentShape(Rectangle())
            } else {
                VStack(spacing: 6) {
                    artwork().shelfSelection(enabled: selecting, selected: selected, cornerRadius: 3)
                    ShelfTitle(title: topic.title)
                }.contentShape(Rectangle())
            }
        }
        .buttonStyle(.plain)
        .accessibilityLabel(Text(verbatim: topic.title + ", " + detail))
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
                    Button(action: showActions) {
                        Image(systemName: "ellipsis").frame(width: 44, height: 44).contentShape(Rectangle())
                    }.buttonStyle(.plain).accessibilityLabel(Text(verbatim: label))
                        .anchorPreference(key: ShelfMenuAnchor.self, value: .bounds) { active ? $0 : nil }
                }
            }.font(.system(size: 13)).overlay(alignment: .bottom) { Divider() }
        } else {
            VStack(spacing: 0) {
                cover
                ShelfFooter(active: active, label: label, action: showActions, selecting: selecting) {
                    #if os(macOS)
                    Image(systemName: "icloud.fill").font(.system(size: 9)).foregroundStyle(.secondary.opacity(0.6))
                    #else
                    Text(verbatim: detail).foregroundStyle(.secondary)
                    #endif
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

    private func finishSelection() {
        selecting = false
        selected.removeAll()
    }

    private func toggleSearch() {
        if searching { query = "" }
        searching.toggle()
    }

    private var header: some View {
        HStack(spacing: 0) {
            Button(action: create) { Text("New").frame(minWidth: 44, minHeight: 44).contentShape(Rectangle()) }
            Spacer(minLength: 0)
            Button {
                typing = false
                menu = .filter(filter) { next in
                    menu = nil
                    filter = next
                }
            } label: {
                HStack(spacing: 4) {
                    Text(filter.rawValue).lineLimit(1)
                    Image(systemName: "arrowtriangle.down.fill").font(.system(size: 8))
                }.frame(minWidth: 44, minHeight: 44).contentShape(Rectangle())
            }
            .accessibilityLabel("Filter notebooks").accessibilityValue(filter.rawValue)
            .anchorPreference(key: ShelfMenuAnchor.self, value: .bounds) { menu?.filtering == true ? $0 : nil }
            .foregroundStyle(.secondary)
            Spacer(minLength: 0)
            Button { if selecting { finishSelection() } else { selecting = true } } label: {
                Text(selecting ? "Done" : "Select").frame(minWidth: 44, minHeight: 44).contentShape(Rectangle())
            }
            Button { list.toggle() } label: {
                Image(systemName: list ? "square.grid.2x2" : "list.bullet").font(.system(size: 14))
                    .frame(width: 44, height: 44).contentShape(Rectangle())
            }.accessibilityLabel(list ? "Show notebook grid" : "Show notebook list")
            tools()
        }.buttonStyle(.plain).font(.system(size: 13))
    }

    private var search: some View {
        HStack(spacing: 8) {
            Image(systemName: "magnifyingglass").foregroundStyle(.secondary)
            TextField("Search notebooks…", text: $query)
                .textFieldStyle(.plain).focused($typing).accessibilityLabel("Search Study")
                .onSubmit { typing = false }
            if !query.isEmpty {
                Button { query = "" } label: {
                    Image(systemName: "xmark.circle.fill").frame(width: 44, height: 44).contentShape(Rectangle())
                }.accessibilityLabel("Clear search")
            }
            Button(action: toggleSearch) { Text("Cancel").frame(minHeight: 44).contentShape(Rectangle()) }
        }
        .font(.system(size: 13)).buttonStyle(.plain).padding(.horizontal, 12)
        .frame(minHeight: 44)
        .background(Color.secondary.opacity(0.08), in: RoundedRectangle(cornerRadius: 8))
        .onAppear { typing = true }
        #if os(macOS)
        .onExitCommand(perform: toggleSearch)
        #endif
    }

    private func batch(_ shown: Set<UUID>) -> some View {
        let all = !shown.isEmpty && shown.isSubset(of: selected)
        return HStack {
            Button {
                if all { selected.subtract(shown) } else { selected.formUnion(shown) }
            } label: {
                Text(all ? "Deselect All" : "Select All").frame(minHeight: 44).contentShape(Rectangle())
            }.disabled(shown.isEmpty)
            Divider().frame(height: 18)
            Text("\(selected.count) Selected").fontWeight(.semibold)
            Divider().frame(height: 18)
            Button(role: .destructive) {
                removal = NotebookRemoval(topics: topics.filter { selected.contains($0.id) }, counts: counts,
                                           hidden: selected.subtracting(shown).count)
            } label: {
                Image(systemName: "trash").frame(width: 44, height: 44).contentShape(Rectangle())
            }
            .foregroundStyle(selected.isEmpty ? Color.secondary : Color.red)
            .accessibilityLabel("Delete selected notebooks").disabled(selected.isEmpty)
        }.font(.system(size: 13)).buttonStyle(.plain).padding(.leading, 12)
            .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 10))
            .shadow(color: .black.opacity(0.15), radius: 8, y: 3).padding(.bottom, 6)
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
            title = topic.title
            renaming = topic
        } delete: {
            removal = NotebookRemoval(topics: [topic], counts: counts)
        } artwork: {
            NotebookPreview(topic: topic, count: count, lookup: lookup, artwork: artwork)
        }
    }

    private func content(_ results: [Topic], width: CGFloat) -> some View {
        ScrollView {
            if results.isEmpty {
                let empty = topics.isEmpty
                VStack(spacing: 16) {
                    Image(systemName: "square.grid.2x2").font(.system(size: 48))
                    Text(empty ? "No Study Notebooks" : "No Notebooks Found").font(.headline)
                    if empty { Button("New Notebook", action: create).buttonStyle(.borderedProminent) }
                }.foregroundStyle(.secondary).frame(maxWidth: .infinity, minHeight: 210)
            } else if list {
                LazyVStack(spacing: 0) {
                    ForEach(results) { tile($0) }
                }.padding(.horizontal, 24)
            } else {
                #if os(iOS)
                let extra = ShelfLayout.footerExtraHeight
                #else
                let extra: CGFloat = 0
                #endif
                LazyVGrid(columns: ShelfLayout.columns, spacing: ShelfLayout.rowSpacing - extra) {
                    ForEach(results) { tile($0) }
                }
                .padding(.horizontal, min(ShelfLayout.padding, max(8, (width - 320) / 2)))
                .padding(.top, ShelfLayout.padding).padding(.bottom, ShelfLayout.padding - extra)
            }
        }.scrollDismissesKeyboard(.interactively)
    }

    private func attempt(_ change: () throws -> Void) {
        do { try change() } catch { failure = error.localizedDescription }
    }

    var body: some View {
        let results = filter.results(topics, counts: counts, query: query, recent: recent)
        GeometryReader { proxy in
            let tight = proxy.size.height < 320 && typing
            VStack(spacing: 0) {
                if !tight { header.padding(.horizontal, proxy.size.width < 440 ? 12 : 24) }
                if searching { search.padding(.horizontal, 16) }
                if !tight {
                    Picker("Sort notebooks", selection: $recent) {
                        Text("Recent").tag(true)
                        Text("Name").tag(false)
                    }.labelsHidden().pickerStyle(.segmented).frame(width: 190)
                        .padding(.top, searching ? 8 : 0).padding(.bottom, 18)
                    Divider()
                }
                content(results, width: proxy.size.width)
                if selecting && !tight { batch(Set(results.map(\.id))) }
            }
        }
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
            Button("Delete", role: .destructive) {
                attempt {
                    try remove(request)
                    finishSelection()
                }
            }
            Button("Cancel", role: .cancel) {}
        } message: { request in
            Text(verbatim: request.message)
        }
        .alert("Notebook", isPresented: Binding(get: { failure != nil }, set: { if !$0 { failure = nil } })) {
            Button("OK", role: .cancel) {}
        } message: { Text(verbatim: failure ?? "") }
        #if os(iOS)
        .preference(key: LibraryCommandsSuspended.self, value: selecting || renaming != nil || removal != nil || typing)
        #endif
    }
}
