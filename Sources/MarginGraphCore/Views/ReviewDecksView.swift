import SwiftUI

enum ReviewFilter: String, CaseIterable {
    case all = "All", due = "Due", custom = "Custom", notebooks = "Notebooks"

    func results(_ items: [ReviewDeckItem], customDecks: [CardDeck], query: String, recent: Bool) -> [ReviewDeckItem] {
        var decks: [ReviewDeckItem]
        switch self {
        case .all: decks = items
        case .due: decks = items.filter { $0.dueCount > 0 }
        case .notebooks: decks = items.filter { $0.topicId != nil }
        case .custom:
            // Empty decks are editable but cannot start a review.
            let populated = Dictionary(uniqueKeysWithValues: items.compactMap { item in item.deckId.map { ($0, item) } })
            decks = customDecks.map {
                populated[$0.id] ?? ReviewDeckItem(id: $0.id, title: $0.title, dueCount: 0, totalCount: 0, deckId: $0.id)
            }
        }
        let term = query.trimmingCharacters(in: .whitespacesAndNewlines)
        return decks.filter { term.isEmpty || $0.title.localizedCaseInsensitiveContains(term) }.sorted {
            let lhs = $0.lastReviewed ?? .distantPast, rhs = $1.lastReviewed ?? .distantPast
            if recent && lhs != rhs { return lhs > rhs }
            let order = $0.title.localizedCaseInsensitiveCompare($1.title)
            return order == .orderedSame ? $0.id.uuidString < $1.id.uuidString : order == .orderedAscending
        }
    }
}

struct ReviewShelfMenu {
    let current: ReviewFilter
    let choose: (ReviewFilter) -> Void

    @MainActor var content: some View {
        VStack(spacing: 0) {
            ForEach(ReviewFilter.allCases, id: \.self) { filter in
                Button { choose(filter) } label: {
                    ShelfMenuLabel(title: filter.rawValue, icon: current == filter ? "checkmark" : "rectangle.stack")
                }.accessibilityAddTraits(current == filter ? .isSelected : [])
            }
        }.buttonStyle(.plain).padding(6)
    }
}

private struct ReviewTile: View {
    let deck: ReviewDeckItem
    let list: Bool
    let selecting: Bool
    let selected: Bool
    let open: () -> Void
    let manage: () -> Void

    private var label: String { (deck.deckId == nil ? "Open notebook " : "Manage ") + deck.title }
    private var detail: String { "\(deck.dueCount) due, \(deck.totalCount) \(deck.totalCount == 1 ? "card" : "cards")" }
    private var selectable: Bool { deck.deckId != nil && selecting }
    private var cloudID: CloudID {
        CloudID(deck.deckId == nil ? .notebook : .deck, deck.deckId ?? deck.topicId ?? deck.id)
    }

    private var cover: some View {
        Button(action: open) {
            if list {
                HStack(spacing: 12) {
                    if selectable {
                        Image(systemName: selected ? "checkmark.circle.fill" : "circle")
                            .foregroundStyle(selected ? Color.accentColor : Color.secondary)
                    }
                    Image(systemName: deck.deckId == nil ? "book.closed" : "rectangle.stack").foregroundStyle(.secondary)
                    Text(verbatim: deck.title).lineLimit(2).multilineTextAlignment(.leading)
                    Spacer()
                    Text(verbatim: detail).font(.caption).monospacedDigit().foregroundStyle(.secondary).fixedSize()
                }.frame(minHeight: 44).contentShape(Rectangle())
            } else {
                VStack(spacing: 6) {
                    ShelfDeckCover(dueCount: deck.dueCount, totalCount: deck.totalCount)
                        .shelfSelection(enabled: selectable, selected: selected, cornerRadius: 3)
                    ShelfTitle(title: deck.title)
                }.contentShape(Rectangle())
            }
        }
        .buttonStyle(.plain).disabled(selecting && !selectable)
        .accessibilityLabel(Text(verbatim: deck.title)).accessibilityValue(detail)
        .accessibilityAddTraits(selected ? .isSelected : [])
    }

    var body: some View {
        if list {
            HStack(spacing: 4) {
                cover
                if !selecting {
                    CloudItemButton(id: cloudID, title: deck.title)
                    Button(action: manage) {
                        Image(systemName: "ellipsis").frame(width: 44, height: 44).contentShape(Rectangle())
                    }.buttonStyle(.plain).appTooltip(label)
                }
            }.font(.system(size: 13)).overlay(alignment: .bottom) { Divider() }
        } else {
            VStack(spacing: 0) {
                cover
                ShelfFooter(active: false, label: label, action: manage, selecting: selecting,
                            cloudID: cloudID, cloudTitle: deck.title) { Spacer() }
            }.frame(width: ShelfLayout.coverWidth)
        }
    }
}

struct ReviewBrowser<Tools: View>: View {
    let items: [ReviewDeckItem]
    let customDecks: [CardDeck]
    let database: Database
    let tagsChanged: () -> Void
    @Binding var query: String
    @Binding var searching: Bool
    @Binding var recent: Bool
    @Binding var menu: ReviewShelfMenu?
    let create: () -> Void
    let start: (ReviewDeckItem) -> Void
    let manage: (ReviewDeckItem) -> Void
    let remove: ([CardDeck]) throws -> Void
    @ViewBuilder let tools: () -> Tools
    @State private var filter = ReviewFilter.custom
    @State private var list = false
    @State private var selecting = false
    @State private var selected = Set<UUID>()
    @FocusState private var typing: Bool
    @State private var failure: String?
    @State private var removal: Removal?
    @Environment(\.reviewWorkspace) private var workspace
    @State private var editingTags = false
    @State private var statistics = false
    @State private var revision = 0

    private struct Removal {
        let decks: [CardDeck]
        let hidden: Int
        var title: String { decks.count == 1 ? "Delete Deck?" : "Delete \(decks.count) Decks?" }
        var message: String {
            let names = decks.prefix(3).map(\.title).joined(separator: ", ") + (decks.count > 3 ? "…" : "")
            let warning = hidden > 0 ? "\n\(hidden) hidden by search or filter." : ""
            return names + warning + "\nNotebook cards and their review schedules will be kept."
        }
    }

    private func tile(_ deck: ReviewDeckItem) -> some View {
        ReviewTile(deck: deck, list: list, selecting: selecting, selected: deck.deckId.map(selected.contains) == true) {
            typing = false
            if selecting {
                guard let id = deck.deckId else { return }
                if !selected.insert(id).inserted { selected.remove(id) }
            } else if deck.totalCount == 0 {
                manage(deck)
            } else {
                start(deck)
            }
        } manage: {
            typing = false
            manage(deck)
        }
    }

    private var emptyTitle: String {
        if !query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { return "No Decks Found" }
        switch filter {
        case .due: return "No decks due"
        case .custom: return "No custom decks"
        case .notebooks: return "No notebooks with cards"
        case .all: return "No Flashcard Decks"
        }
    }

    var body: some View {
        let results = filter.results(items, customDecks: customDecks, query: query, recent: recent)
        let shown = Set(results.compactMap(\.deckId))
        ShelfBrowser(results: results, kind: "review", newLabel: "New deck", filterLabel: "Filter review decks",
                     sortLabel: "Sort review decks", searchPrompt: "Search card decks…", searchLabel: "Search card decks…",
                     filter: filter.rawValue, filtering: menu != nil,
                     query: $query, searching: $searching, recent: $recent, list: $list,
                     selecting: $selecting, selected: $selected, typing: $typing,
                     reviewByTag: selecting ? nil : { editingTags = true }, create: create) {
            menu = ReviewShelfMenu(current: filter) { next in
                menu = nil
                filter = next
            }
        } tile: { tile($0) } empty: {
            VStack(spacing: 12) {
                Image(systemName: "rectangle.stack").font(.system(size: 44))
                Text(emptyTitle).font(.headline).foregroundStyle(Color.primary)
                Group {
                    if !query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                        Text("Try another deck name or clear the search.")
                    } else if filter == .due {
                        Text("Choose All to review cards early.")
                    } else if filter == .notebooks {
                        Text("Add a card in Study to see its notebook here.")
                    } else {
                        Text("Choose New to build a deck from your Study cards.")
                    }
                }.font(.callout).multilineTextAlignment(.center)
            }.foregroundStyle(.secondary).padding(.horizontal).frame(maxWidth: .infinity, minHeight: 220)
        } batch: {
            ShelfSelectionBar(shown: shown, selected: $selected, label: "Delete selected decks") {
                removal = Removal(decks: customDecks.filter { selected.contains($0.id) },
                                  hidden: selected.subtracting(shown).count)
            }
        } tools: { tools() }
        .safeAreaInset(edge: .bottom, spacing: 0) {
            if !selecting, !searching {
                VStack(spacing: 0) {
                    Divider()
                    Button { statistics = true } label: {
                        Label("Review statistics", systemImage: "chart.bar")
                            .frame(maxWidth: .infinity, minHeight: 44).contentShape(Rectangle())
                    }.buttonStyle(.plain).foregroundStyle(MarginNoteTheme.Notes.teal)
                    if let workspace {
                        ZettelReviewDeck(store: workspace).id(ObjectIdentifier(workspace))
                    }
                }.background(MarginNoteTheme.Notes.paper).id(revision)
            }
        }
        .sheet(isPresented: $statistics, onDismiss: { revision += 1; tagsChanged() }) {
            ReviewStatisticsView(database: database, items: items, custom: customDecks)
        }
        .sheet(isPresented: $editingTags) {
            ReviewTagEditor(database: database) {
                query = ""
                filter = .custom
                tagsChanged()
            }
        }
        .onChange(of: customDecks.map(\.id)) { idsBeforeRefresh, ids in
            selected.formIntersection(ids)
            if !Set(ids).isSubset(of: idsBeforeRefresh) { filter = .custom }
        }
        .alert(removal?.title ?? "", isPresented: Binding(get: { removal != nil }, set: { if !$0 { removal = nil } }),
               presenting: removal) { request in
            Button("Delete", role: .destructive) {
                do {
                    try remove(request.decks)
                    selecting = false
                    selected.removeAll()
                } catch { failure = error.localizedDescription }
            }
            Button("Cancel", role: .cancel) {}
        } message: { Text(verbatim: $0.message) }
        .alert("Couldn’t delete decks", isPresented: Binding(get: { failure != nil }, set: { if !$0 { failure = nil } })) {
            Button("OK") {}
        } message: { Text(verbatim: failure ?? "") }
        #if os(iOS)
        .preference(key: LibraryCommandsSuspended.self, value: selecting || removal != nil || typing || editingTags)
        #endif
    }
}

#if os(macOS)
public struct ReviewDecksView: View {
    let decks: [ReviewDeckItem]
    let customDecks: [CardDeck]
    let topics: [Topic]
    let database: Database
    @Binding var isSearchPresented: Bool
    @Binding var searchQuery: String
    let onStartReview: (ReviewDeckItem) -> Void
    let onOpenTopic: (Topic) -> Void
    let onChange: () -> Void

    private struct Editor: Identifiable {
        let id = UUID()
        let deck: CardDeck?
    }

    @State private var recent = true
    @State private var menu: ReviewShelfMenu?
    @State private var editing: Editor?

    public init(decks: [ReviewDeckItem], customDecks: [CardDeck], topics: [Topic], database: Database,
                isSearchPresented: Binding<Bool>, searchQuery: Binding<String>,
                onStartReview: @escaping (ReviewDeckItem) -> Void, onOpenTopic: @escaping (Topic) -> Void,
                onChange: @escaping () -> Void) {
        self.decks = decks
        self.customDecks = customDecks
        self.topics = topics
        self.database = database
        _isSearchPresented = isSearchPresented
        _searchQuery = searchQuery
        self.onStartReview = onStartReview
        self.onOpenTopic = onOpenTopic
        self.onChange = onChange
    }

    public var body: some View {
        ReviewBrowser(items: decks, customDecks: customDecks, database: database, tagsChanged: onChange,
                      query: $searchQuery, searching: $isSearchPresented,
                      recent: $recent, menu: $menu, create: { editing = Editor(deck: nil) },
                      start: onStartReview, manage: { item in
            if let deck = customDecks.first(where: { $0.id == item.deckId }) {
                editing = Editor(deck: deck)
            } else if let topic = topics.first(where: { $0.id == item.topicId }) {
                onOpenTopic(topic)
            }
        }, remove: { decks in
            try database.removeReviewDecks(decks)
            onChange()
        }) { EmptyView() }
        .background(MarginNoteTheme.shelfBackground)
        .accessibilityHidden(menu != nil)
        .shelfPopup($menu, identifier: "review.actions") { $0.content }
        .sheet(item: $editing) { request in
            DeckEditor(database: database, topics: topics, deck: request.deck) {
                if request.deck == nil { searchQuery = "" }
                onChange()
            }
        }
    }
}

private struct DeckEditor: View {
    let database: Database
    let topics: [Topic]
    let deck: CardDeck?
    let saved: () -> Void

    @Environment(\.dismiss) private var dismiss
    @State private var title = ""
    @State private var original: Set<UUID>?
    @State private var members = Set<UUID>()
    @State private var notebook: UUID?
    @State private var cards: [NoteCard]?
    @State private var query = ""
    @State private var failure: String?

    private func save() {
        guard let original else { return }
        do {
            try database.saveReviewDeck(deck, title: title, original: original, members: members)
            saved()
            dismiss()
        } catch { failure = error.localizedDescription }
    }

    private var cardList: some View {
        VStack(alignment: .leading) {
            TextField("Find cards in notebook", text: $query).textFieldStyle(.roundedBorder)
            if let cards {
                let matches = cards.filter { query.isEmpty || $0.heading.localizedCaseInsensitiveContains(query)
                    || $0.tags.contains { $0.localizedCaseInsensitiveContains(query) } }
                if matches.isEmpty { Text("No cards found").foregroundStyle(.secondary) }
                ScrollView {
                    LazyVStack(alignment: .leading) {
                        ForEach(matches) { card in
                            Toggle(isOn: Binding(get: { members.contains(card.id) }, set: { checked in
                                if checked { members.insert(card.id) } else { members.remove(card.id) }
                            })) { Text(verbatim: card.heading).lineLimit(2) }
                            .toggleStyle(.checkbox)
                        }
                    }
                }
            } else {
                ProgressView()
            }
        }.frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text(deck == nil ? "New Deck" : "Edit Deck").font(.headline)
            TextField("Deck name", text: $title).textFieldStyle(.roundedBorder)
            HStack {
                List(topics, selection: $notebook) { topic in Text(verbatim: topic.title) }
                    .frame(width: 165)
                Divider()
                cardList
            }
            HStack {
                Text("\(members.count) Selected").foregroundStyle(.secondary)
                Spacer()
                Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction)
                Button(deck == nil ? "Create" : "Save", action: save).keyboardShortcut(.defaultAction)
                    .disabled(original == nil || title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }
        }.padding(20).frame(width: 520, height: 390)
        .task {
            title = deck?.title ?? ""
            do {
                members = try deck.map { try database.reviewDeckMembers($0.id) } ?? []
                original = members
                notebook = topics.first?.id
            } catch { failure = error.localizedDescription }
        }
        .task(id: notebook) {
            guard let id = notebook else { cards = []; return }
            cards = nil
            do {
                let result = try await Task.detached(priority: .userInitiated) { [database] in
                    NoteCard.filterMarginNoteDocumentRootCard(from: try database.cardsForTopic(id: id))
                }.value
                if !Task.isCancelled { cards = result }
            } catch {
                if !Task.isCancelled { cards = []; failure = error.localizedDescription }
            }
        }
        .alert("Deck error", isPresented: Binding(get: { failure != nil }, set: { if !$0 { failure = nil } })) {
            Button("OK") {}
        } message: { Text(verbatim: failure ?? "") }
    }
}
#endif

private struct ReviewTagEditor: View {
    let database: Database
    let saved: () -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var original: [String: UUID]?
    @State private var names: [String: String] = [:]
    @State private var selected = Set<String>()
    @State private var query = ""
    @State private var saving = false
    @State private var error: String?
    @FocusState private var typing: Bool

    private var input: String { ReviewTags.name(query) }
    private var key: String { ReviewTags.key(query) }
    private var results: [String] {
        names.keys.filter { key.isEmpty || $0.contains(key) }.sorted { lhs, rhs in
            let left = selected.contains(lhs), right = selected.contains(rhs)
            if left != right { return left }
            return lhs.localizedStandardCompare(rhs) == .orderedAscending
        }
    }

    private func add() {
        guard !key.isEmpty else { return }
        if names[key] == nil { names[key] = input }
        selected.insert(key)
        query = ""
        typing = false
    }

    private func save() {
        guard let original, !saving else { return }
        let tags = selected.compactMap { names[$0] }
        saving = true
        Task {
            do {
                try await Task.detached(priority: .userInitiated) { [database] in
                    try database.saveReviewTags(tags, original: original)
                }.value
                saved()
                dismiss()
            } catch {
                saving = false
                self.error = error.localizedDescription
            }
        }
    }

    private func row(_ id: String) -> some View {
        let checked = selected.contains(id)
        let label = "#" + (names[id] ?? id)
        return Button {
            if !selected.insert(id).inserted { selected.remove(id) }
            typing = false
            query = ""
        } label: {
            HStack(spacing: 10) {
                Image(systemName: checked ? "checkmark.circle.fill" : "circle")
                    .foregroundStyle(checked ? Color.accentColor : .secondary)
                Text(verbatim: label).multilineTextAlignment(.leading)
                Spacer()
            }
            .frame(minHeight: 44).contentShape(Rectangle())
        }
        .buttonStyle(.plain).accessibilityLabel(Text(verbatim: label))
        .accessibilityAddTraits(checked ? .isSelected : [])
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction)
                    .frame(minHeight: 44).disabled(saving)
                Spacer()
                Text("Review by Tag").font(.headline)
                Spacer()
                if saving { ProgressView().controlSize(.small) }
                else {
                    Button("Save", action: save)
                        .buttonStyle(.borderedProminent)
                        .disabled(original == nil || selected == Set(original?.keys.map { $0 } ?? []))
                }
            }
            ScrollView {
                VStack(alignment: .leading, spacing: 10) {
                    Text("Each tag creates a deck for matching cards across this library. Newly tagged cards join automatically.")
                    Text("Removing a card from its tag deck also removes that tag, and vice versa. Review history stays intact. Uncheck a tag here to pause syncing.")
                        .foregroundStyle(.secondary)
                    TextField("Find or enter a tag", text: $query)
                        .accessibilityLabel("Find or enter a tag")
                        .textFieldStyle(.roundedBorder).focused($typing)
                        .autocorrectionDisabled().onSubmit(add)
                        #if os(iOS)
                        .textInputAutocapitalization(.never)
                        #endif
                    if original == nil && error == nil { ProgressView() }
                    if !key.isEmpty && names[key] == nil {
                        Button(action: add) {
                            Label("Add #\(input)", systemImage: "plus.circle")
                                .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
                                .contentShape(Rectangle())
                        }.buttonStyle(.plain).foregroundStyle(Color.accentColor)
                    }
                    if names.isEmpty && key.isEmpty && original != nil {
                        Text("Enter a tag like #Important to get started.").foregroundStyle(.secondary)
                    }
                    if let error { Text(verbatim: error).foregroundStyle(.red) }
                }
                .font(.callout).frame(maxWidth: .infinity, alignment: .leading)
                LazyVStack(alignment: .leading, spacing: 0) {
                    ForEach(results, id: \.self) { id in
                        row(id)
                        Divider()
                    }
                }
            }.scrollDismissesKeyboard(.interactively).disabled(saving || original == nil)
        }
        .padding(.horizontal, 20).padding(.vertical, 12)
        #if os(macOS)
        .frame(width: 450, height: 460)
        #endif
        .interactiveDismissDisabled(saving)
        .task {
            do {
                let options = try await Task.detached(priority: .userInitiated) { [database] in
                    try database.reviewTags()
                }.value
                names = options.names
                selected = Set(options.enabled.keys)
                original = options.enabled
            } catch { self.error = error.localizedDescription }
        }
    }
}
