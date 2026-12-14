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
                    Text(verbatim: detail).font(.caption).foregroundStyle(.secondary).fixedSize()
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
                    Button(action: manage) {
                        Image(systemName: "ellipsis").frame(width: 44, height: 44).contentShape(Rectangle())
                    }.buttonStyle(.plain).accessibilityLabel(Text(verbatim: label))
                }
            }.font(.system(size: 13)).overlay(alignment: .bottom) { Divider() }
        } else {
            VStack(spacing: 0) {
                cover
                ShelfFooter(active: false, label: label, action: manage, selecting: selecting) { Spacer() }
            }.frame(width: ShelfLayout.coverWidth)
        }
    }
}

struct ReviewBrowser<Tools: View>: View {
    let items: [ReviewDeckItem]
    let customDecks: [CardDeck]
    @Binding var query: String
    @Binding var searching: Bool
    @Binding var recent: Bool
    @Binding var menu: ReviewShelfMenu?
    let create: () -> Void
    let start: (ReviewDeckItem) -> Void
    let manage: (ReviewDeckItem) -> Void
    let remove: ([CardDeck]) throws -> Void
    @ViewBuilder let tools: () -> Tools
    @State private var filter = ReviewFilter.all
    @State private var list = false
    @State private var selecting = false
    @State private var selected = Set<UUID>()
    @FocusState private var typing: Bool
    @State private var failure: String?
    @State private var removal: Removal?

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
                     selecting: $selecting, selected: $selected, typing: $typing, create: create) {
            menu = ReviewShelfMenu(current: filter) { next in
                menu = nil
                filter = next
            }
        } tile: { tile($0) } empty: {
            VStack(spacing: 12) {
                Image(systemName: "rectangle.stack").font(.system(size: 44))
                Text(emptyTitle).font(.headline)
            }.foregroundStyle(.secondary).frame(maxWidth: .infinity, minHeight: 150)
        } batch: {
            ShelfSelectionBar(shown: shown, selected: $selected, label: "Delete selected decks") {
                removal = Removal(decks: customDecks.filter { selected.contains($0.id) },
                                  hidden: selected.subtracting(shown).count)
            }
        } tools: { tools() }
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
        .preference(key: LibraryCommandsSuspended.self, value: selecting || removal != nil || typing)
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
        ReviewBrowser(items: decks, customDecks: customDecks, query: $searchQuery, searching: $isSearchPresented,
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
