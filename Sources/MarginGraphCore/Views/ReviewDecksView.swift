import SwiftUI

public struct ReviewDeckItem: Identifiable {
    public var id: UUID
    public var title: String
    public var dueCount: Int
    public var totalCount: Int
    public var topicId: UUID?
    public var deckId: UUID?
    public var lastReviewed: Date?

    public init(id: UUID = UUID(), title: String, dueCount: Int, totalCount: Int, topicId: UUID? = nil, deckId: UUID? = nil, lastReviewed: Date? = nil) {
        self.id = id
        self.title = title
        self.dueCount = dueCount
        self.totalCount = totalCount
        self.topicId = topicId
        self.deckId = deckId
        self.lastReviewed = lastReviewed
    }
}

public struct ReviewDecksView: View {
    public var decks: [ReviewDeckItem]
    public var onStartReview: (ReviewDeckItem) -> Void
    public var onDeleteDeck: ((ReviewDeckItem) -> Void)?
    @Binding public var isSearchPresented: Bool
    @Binding public var searchQuery: String

    @State private var sortMode: Int = 0 // 0: Recent, 1: Name
    @State private var filter: String = "All"
    @FocusState private var isSearchFieldFocused: Bool

    public init(
        decks: [ReviewDeckItem],
        isSearchPresented: Binding<Bool> = .constant(false),
        searchQuery: Binding<String> = .constant(""),
        onStartReview: @escaping (ReviewDeckItem) -> Void,
        onDeleteDeck: ((ReviewDeckItem) -> Void)? = nil
    ) {
        self.decks = decks
        self._isSearchPresented = isSearchPresented
        self._searchQuery = searchQuery
        self.onStartReview = onStartReview
        self.onDeleteDeck = onDeleteDeck
    }

    private var sortedDecks: [ReviewDeckItem] {
        var list = decks
        let query = searchQuery.trimmingCharacters(in: .whitespacesAndNewlines)
        if !query.isEmpty {
            list = list.filter { $0.title.localizedCaseInsensitiveContains(query) }
        }
        if sortMode == 0 {
            return list.sorted {
                let d0 = $0.lastReviewed ?? .distantPast
                let d1 = $1.lastReviewed ?? .distantPast
                if d0 != d1 {
                    return d0 > d1
                }
                return $0.title.localizedCaseInsensitiveCompare($1.title) == .orderedAscending
            }
        } else {
            return list.sorted { $0.title.localizedCaseInsensitiveCompare($1.title) == .orderedAscending }
        }
    }

    private var searchBar: some View {
        HStack(spacing: 8) {
            Image(systemName: "magnifyingglass")
                .font(.system(size: 13, weight: .medium))
                .foregroundStyle(.secondary)

            TextField("Search card decks…", text: $searchQuery)
                .textFieldStyle(.plain)
                .font(.system(size: 13))
                .focused($isSearchFieldFocused)

            if !searchQuery.isEmpty {
                Button {
                    searchQuery = ""
                } label: {
                    Image(systemName: "xmark.circle.fill")
                        .font(.system(size: 13))
                        .foregroundStyle(.secondary)
                }
                .buttonStyle(.plain)
            }

            Button("Cancel") {
                withAnimation(.easeInOut(duration: 0.15)) {
                    searchQuery = ""
                    isSearchPresented = false
                    isSearchFieldFocused = false
                }
            }
            .buttonStyle(.plain)
            .font(.system(size: 12.5, weight: .medium))
            .foregroundStyle(Color.accentColor)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 7)
        .background(Color.secondary.opacity(0.08), in: RoundedRectangle(cornerRadius: 8))
        .padding(.horizontal, 24)
        .padding(.bottom, 8)
        .onAppear {
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.05) {
                isSearchFieldFocused = true
            }
        }
        .onChange(of: isSearchPresented) { presented in
            if presented {
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.05) {
                    isSearchFieldFocused = true
                }
            } else {
                isSearchFieldFocused = false
            }
        }
        .onExitCommand {
            withAnimation(.easeInOut(duration: 0.15)) {
                searchQuery = ""
                isSearchPresented = false
                isSearchFieldFocused = false
            }
        }
    }

    public var body: some View {
        VStack(spacing: 0) {
            // Top Bar
            HStack(spacing: 12) {
                Text("New")
                    .font(.system(size: 13, weight: .regular))
                    .foregroundStyle(.primary)

                Spacer()

                Menu {
                    Button("All") { filter = "All" }
                } label: {
                    HStack(spacing: 4) {
                        Text(filter)
                            .font(.system(size: 13, weight: .regular))
                        Image(systemName: "arrowtriangle.down.fill")
                            .font(.system(size: 8))
                    }
                    .foregroundStyle(.secondary)
                }
                .menuStyle(.borderlessButton)

                Spacer()

                Button("Select") {
                }
                .buttonStyle(.plain)
                .font(.system(size: 13))
                .foregroundStyle(.secondary)

                Image(systemName: "list.bullet")
                    .font(.system(size: 14))
                    .foregroundStyle(.secondary)
            }
            .padding(.horizontal, 24)
            .padding(.top, 14)
            .padding(.bottom, 8)

            if isSearchPresented {
                searchBar
            }

            // Subheader
            Picker("", selection: $sortMode) {
                Text("Recent").tag(0)
                Text("Name").tag(1)
            }
            .pickerStyle(.segmented)
            .frame(width: 190)
            .padding(.bottom, 18)

            Divider()
                .background(MarginNoteTheme.separatorColor)

            // Grid
            ScrollView {
                if sortedDecks.isEmpty {
                    VStack(spacing: 16) {
                        Image(systemName: "rectangle.stack.badge.play")
                            .font(.system(size: 48))
                            .foregroundStyle(.secondary)
                        Text(searchQuery.isEmpty ? "No Flashcard Decks" : "No Decks Found")
                            .font(.headline)
                            .foregroundStyle(.secondary)
                    }
                    .frame(maxWidth: .infinity, minHeight: 300)
                } else {
                    LazyVGrid(columns: ShelfLayout.columns, spacing: ShelfLayout.rowSpacing) {
                        ForEach(sortedDecks) { deck in
                            ReviewDeckCardView(
                                deck: deck,
                                onStart: { onStartReview(deck) },
                                onDelete: onDeleteDeck != nil ? { onDeleteDeck?(deck) } : nil
                            )
                        }
                    }
                    .padding(ShelfLayout.padding)
                }
            }
        }
        .background(MarginNoteTheme.shelfBackground)
    }
}

public struct ReviewDeckCardView: View {
    public var deck: ReviewDeckItem
    public var onStart: () -> Void
    public var onDelete: (() -> Void)?

    public init(deck: ReviewDeckItem, onStart: @escaping () -> Void, onDelete: (() -> Void)? = nil) {
        self.deck = deck
        self.onStart = onStart
        self.onDelete = onDelete
    }

    public var body: some View {
        Button(action: onStart) {
            VStack(alignment: .leading, spacing: 6) {
                ShelfDeckCover(dueCount: deck.dueCount, totalCount: deck.totalCount)

                // Title
                Text(deck.title)
                    .font(.system(size: 11, weight: .regular))
                    .foregroundStyle(.primary)
                    .lineLimit(2)
                    .multilineTextAlignment(.center)
                    .frame(maxWidth: .infinity, minHeight: 28, alignment: .top)

                // More dots
                HStack {
                    Spacer()
                    if let onDelete {
                        Menu {
                            Button(role: .destructive, action: onDelete) {
                                Label("Delete Deck", systemImage: "trash")
                            }
                        } label: {
                            Image(systemName: "ellipsis")
                                .font(.system(size: 9, weight: .bold))
                                .foregroundStyle(.secondary.opacity(0.7))
                        }
                        .menuStyle(.borderlessButton)
                    } else {
                        Image(systemName: "ellipsis")
                            .font(.system(size: 9, weight: .bold))
                            .foregroundStyle(.secondary.opacity(0.7))
                    }
                }
                .padding(.horizontal, 4)
            }
            .frame(width: 148)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .contextMenu {
            if let onDelete {
                Button(role: .destructive, action: onDelete) {
                    Label("Delete Deck", systemImage: "trash")
                }
            }
        }
    }
}
