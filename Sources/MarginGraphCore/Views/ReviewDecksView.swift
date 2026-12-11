import SwiftUI

public struct ReviewDecksView: View {
    public var decks: [ReviewDeckItem]
    public var onStartReview: (ReviewDeckItem) -> Void
    public var onDeleteDeck: ((ReviewDeckItem) -> Void)?
    @Binding public var isSearchPresented: Bool
    @Binding public var searchQuery: String

    @State private var byName = false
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

            ReviewDeckGrid(decks: decks, query: searchQuery, byName: $byName) { deck in
                ReviewDeckCardView(deck: deck, onStart: { onStartReview(deck) },
                                   onDelete: onDeleteDeck.map { remove in { remove(deck) } })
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
        ReviewDeckTile(deck: deck, start: onStart) {
            if let onDelete {
                Menu {
                    Button(role: .destructive, action: onDelete) { Label("Delete Deck", systemImage: "trash") }
                } label: {
                    Image(systemName: "ellipsis").font(.system(size: 9, weight: .bold))
                        .foregroundStyle(.secondary.opacity(0.7))
                }.menuStyle(.borderlessButton)
            } else {
                Image(systemName: "ellipsis").font(.system(size: 9, weight: .bold)).foregroundStyle(.secondary)
            }
        }
        .contextMenu {
            if let onDelete {
                Button(role: .destructive, action: onDelete) {
                    Label("Delete Deck", systemImage: "trash")
                }
            }
        }
    }
}
