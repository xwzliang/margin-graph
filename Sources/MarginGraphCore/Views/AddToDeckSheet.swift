import SwiftUI

public struct ReviewDeckItem: Identifiable, Sendable, Equatable {
    public var id: UUID
    public var title: String
    public var dueCount: Int
    public var totalCount: Int
    public var topicId: UUID?
    public var deckId: UUID?
    public var lastReviewed: Date?

    // A shelf cover is an explicit request to practice this group. Scheduled
    // reviews use only the due queue, even when that queue is empty.
    public func beginShelfReview<Card>(due: [Card], all: @autoclosure () throws -> [Card],
                                       database: Database, now: Date = Date()) throws -> [Card] {
        let queue = try due.isEmpty ? all() : due
        if !queue.isEmpty { try database.recordDeckReview(id: id, date: now) }
        return queue
    }

    public static func choices(decks: [CardDeck], counts: [UUID: Int], notebooks: [Topic],
                               notebookCounts: [UUID: Int]) -> [Self] {
        let custom = Set(decks.map(\.id))
        return decks.map {
            Self(id: $0.id, title: $0.title, dueCount: 0, totalCount: counts[$0.id, default: 0], deckId: $0.id)
        } + notebooks.compactMap {
            guard !$0.isBackup, !custom.contains($0.id), let count = notebookCounts[$0.id], count > 0 else { return nil }
            return Self(id: $0.id, title: $0.title, dueCount: 0, totalCount: count, topicId: $0.id)
        }
    }

    public static func shelf(decks: [CardDeck], notebooks: [Topic], lastReviewed: [UUID: Date],
                             deckCounts: (UUID) -> (total: Int, due: Int),
                             notebookCounts: (UUID) -> (total: Int, due: Int)) -> [Self] {
        let customIDs = Set(decks.map(\.id))
        let custom: [Self] = decks.compactMap { deck in
            let counts = deckCounts(deck.id)
            guard counts.total > 0 else { return nil }
            return Self(id: deck.id, title: deck.title, dueCount: counts.due, totalCount: counts.total,
                        deckId: deck.id, lastReviewed: lastReviewed[deck.id])
        }
        return custom + notebooks.compactMap { topic in
            guard !topic.isBackup, !customIDs.contains(topic.id) else { return nil }
            let counts = notebookCounts(topic.id)
            guard counts.total > 0 else { return nil }
            return Self(id: topic.id, title: topic.title, dueCount: counts.due, totalCount: counts.total,
                        topicId: topic.id, lastReviewed: lastReviewed[topic.id])
        }
    }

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

public struct AddToDeckSheet: View {
    public var card: NoteCard { didSet { descendants = card.allDescendants(in: allCards) } }
    public var allCards: [NoteCard] { didSet { descendants = card.allDescendants(in: allCards) } }
    public var existingDecks: [ReviewDeckItem]
    public var onAdd: (_ deckId: UUID?, _ newDeckTitle: String?, _ cardIds: [UUID]) throws -> Void
    public var onDismiss: () -> Void

    @State private var error: String?
    @State private var includeChildren: Bool
    @State private var deckChoiceMode: Int // 0: existing deck, 1: create new deck
    @State private var selectedDeckID: UUID?
    @State private var newDeckTitle: String = ""
    @FocusState private var isNewDeckFieldFocused: Bool

    private var descendants: [NoteCard]

    public init(
        card: NoteCard,
        allCards: [NoteCard],
        existingDecks: [ReviewDeckItem],
        onAdd: @escaping (_ deckId: UUID?, _ newDeckTitle: String?, _ cardIds: [UUID]) throws -> Void,
        onDismiss: @escaping () -> Void
    ) {
        self.card = card
        self.allCards = allCards
        self.existingDecks = existingDecks
        self.onAdd = onAdd
        self.onDismiss = onDismiss

        let hasDecks = !existingDecks.isEmpty
        let children = card.allDescendants(in: allCards)
        descendants = children
        _includeChildren = State(initialValue: !children.isEmpty)
        _deckChoiceMode = State(initialValue: hasDecks ? 0 : 1)
        _selectedDeckID = State(initialValue: existingDecks.first?.id)
    }

    private var targetCardIDs: [UUID] {
        if includeChildren {
            return [card.id] + descendants.map(\.id)
        } else {
            return [card.id]
        }
    }

    private var canSubmit: Bool {
        let trimmed = newDeckTitle.trimmingCharacters(in: .whitespacesAndNewlines)
        if deckChoiceMode == 1 {
            return !trimmed.isEmpty
        } else {
            return selectedDeckID != nil
        }
    }

    private var existingDecksListHeight: CGFloat {
        if existingDecks.isEmpty {
            return 44
        }
        let calculated = CGFloat(existingDecks.count) * max(34, rowHeight + 2) + 12
        return min(max(calculated, 78), 175)
    }

    private var sheetHeight: CGFloat {
        descendants.isEmpty ? 460 : 550
    }

    #if os(macOS)
    private let panel = Color(nsColor: .controlBackgroundColor)
    private let line = Color(nsColor: .separatorColor)
    private let surface = Color(nsColor: .windowBackgroundColor)
    private let rowHeight: CGFloat = 0
    #else
    private let panel = Color(uiColor: .secondarySystemBackground)
    private let line = Color(uiColor: .separator)
    private let surface = Color(uiColor: .systemBackground)
    private let rowHeight: CGFloat = 44
    #endif

    public var body: some View {
        VStack(spacing: 0) {
            // Header
            HStack(spacing: 12) {
                Image(systemName: "rectangle.stack.badge.play")
                    .font(.system(size: 22))
                    .foregroundStyle(Color(red: 0.15, green: 0.45, blue: 0.85))

                VStack(alignment: .leading, spacing: 2) {
                    Text("Add to Review Deck")
                        .font(.system(size: 15, weight: .semibold))
                    Text(displayNoteTitle)
                        .font(.system(size: 12))
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }

                Spacer()
            }
            .padding(.horizontal, 22)
            .padding(.top, 18)
            .padding(.bottom, 14)

            Divider()

            ScrollView { choices }
                #if os(iOS)
                .scrollDismissesKeyboard(.interactively)
                #endif

            Divider()

            // Footer actions
            HStack {
                Text("\(targetCardIDs.count) card\(targetCardIDs.count == 1 ? "" : "s") will be added")
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)

                Spacer()

                Button("Cancel", action: onDismiss)
                    .keyboardShortcut(.cancelAction)

                Button("Add to Deck") {
                    submit()
                }
                .keyboardShortcut(.defaultAction)
                .buttonStyle(.borderedProminent)
                .disabled(!canSubmit)
            }
            .padding(.horizontal, 20)
            .padding(.vertical, 14)
        }
        #if os(macOS)
        .frame(width: 480, height: sheetHeight)
        #else
        .frame(maxWidth: 480)
        .presentationDetents([.height(sheetHeight), .large])
        #endif
        .background(surface)
        .alert("Could not add cards", isPresented: Binding(get: { error != nil }, set: { if !$0 { error = nil } })) {
            Button("OK") {}
        } message: { Text(error ?? "") }
    }

    private var choices: some View {
        // Content
        VStack(alignment: .leading, spacing: 16) {
            // 1. Scope / Children Option
            if !descendants.isEmpty {
                VStack(alignment: .leading, spacing: 6) {
                    Text("Cards to Include")
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(.secondary)

                    VStack(alignment: .leading, spacing: 6) {
                        Button {
                            includeChildren = false
                        } label: {
                            HStack(spacing: 8) {
                                Image(systemName: !includeChildren ? "largecircle.fill.circle" : "circle")
                                    .foregroundStyle(Color(red: 0.15, green: 0.45, blue: 0.85))
                                Text("This note only (1 card)")
                                    .font(.system(size: 12.5))
                            }.frame(maxWidth: .infinity, minHeight: rowHeight, alignment: .leading).contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)

                        Button {
                            includeChildren = true
                        } label: {
                            HStack(spacing: 8) {
                                Image(systemName: includeChildren ? "largecircle.fill.circle" : "circle")
                                    .foregroundStyle(Color(red: 0.15, green: 0.45, blue: 0.85))
                                Text("This note and all its children (\(1 + descendants.count) cards)")
                                    .font(.system(size: 12.5))
                            }.frame(maxWidth: .infinity, minHeight: rowHeight, alignment: .leading).contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                    }
                    .padding(10)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(panel, in: RoundedRectangle(cornerRadius: 6))
                    .overlay(
                        RoundedRectangle(cornerRadius: 6)
                            .stroke(line.opacity(0.4), lineWidth: 1)
                    )
                }
            }

            // 2. Select Existing Deck Section
            VStack(alignment: .leading, spacing: 6) {
                Text("Select Existing Deck")
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(.secondary)

                if deckChoiceMode == 0, let selected = existingDecks.first(where: { $0.id == selectedDeckID }),
                   selected.topicId != nil {
                    Text("This notebook will become a review deck with its current cards and the selected notes.")
                        .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                }
                if existingDecks.isEmpty {
                    HStack {
                        Text("No existing decks found.")
                            .font(.system(size: 12))
                            .foregroundStyle(.secondary)
                        Spacer()
                    }
                    .padding(12)
                    .background(panel, in: RoundedRectangle(cornerRadius: 6))
                    .overlay(
                        RoundedRectangle(cornerRadius: 6)
                            .stroke(line.opacity(0.4), lineWidth: 1)
                    )
                } else {
                    ScrollView(.vertical, showsIndicators: true) {
                        VStack(spacing: 2) {
                            ForEach(existingDecks) { deck in
                                let isSelected = (deckChoiceMode == 0 && selectedDeckID == deck.id)
                                let countLabel = deck.totalCount == 1 ? "1 card" : "\(deck.totalCount) cards"
                                Button {
                                    deckChoiceMode = 0
                                    selectedDeckID = deck.id
                                    newDeckTitle = ""
                                    isNewDeckFieldFocused = false
                                } label: {
                                    HStack(spacing: 10) {
                                        Image(systemName: isSelected ? "largecircle.fill.circle" : "circle")
                                            .font(.system(size: 13))
                                            .foregroundStyle(isSelected ? Color(red: 0.15, green: 0.45, blue: 0.85) : Color.secondary.opacity(0.6))

                                        Image(systemName: "rectangle.stack")
                                            .font(.system(size: 12))
                                            .foregroundStyle(isSelected ? Color(red: 0.15, green: 0.45, blue: 0.85) : Color.secondary)

                                        Text(deck.title)
                                            .font(.system(size: 12.5, weight: isSelected ? .medium : .regular))
                                            .foregroundStyle(.primary)
                                            .lineLimit(1)

                                        Spacer()

                                        Text(countLabel)
                                            .font(.system(size: 11))
                                            .foregroundStyle(.secondary)
                                            .padding(.horizontal, 6)
                                            .padding(.vertical, 2)
                                            .background(line.opacity(0.35), in: Capsule())
                                    }
                                    .padding(.horizontal, 10)
                                    .padding(.vertical, 7)
                                    .frame(minHeight: rowHeight)
                                    .background(isSelected ? Color(red: 0.15, green: 0.45, blue: 0.85).opacity(0.12) : Color.clear, in: RoundedRectangle(cornerRadius: 5))
                                    .contentShape(Rectangle())
                                }
                                .buttonStyle(.plain)
                                .accessibilityLabel("\(deck.title), \(countLabel)")
                                .accessibilityAddTraits(isSelected ? .isSelected : [])
                            }
                        }
                        .padding(6)
                    }
                    .frame(height: existingDecksListHeight)
                    .background(panel, in: RoundedRectangle(cornerRadius: 6))
                    .overlay(
                        RoundedRectangle(cornerRadius: 6)
                            .stroke(line.opacity(0.4), lineWidth: 1)
                    )
                    .clipped()
                }
            }

            // 3. Or Create New Deck Section
            VStack(alignment: .leading, spacing: 6) {
                Button {
                    deckChoiceMode = 1
                } label: {
                    HStack(spacing: 8) {
                        Image(systemName: deckChoiceMode == 1 ? "largecircle.fill.circle" : "circle")
                            .font(.system(size: 13))
                            .foregroundStyle(deckChoiceMode == 1 ? Color(red: 0.15, green: 0.45, blue: 0.85) : Color.secondary.opacity(0.6))

                        Text("Or Create a New Deck")
                            .font(.system(size: 11, weight: .semibold))
                            .foregroundStyle(deckChoiceMode == 1 ? .primary : .secondary)
                    }.frame(minHeight: rowHeight).contentShape(Rectangle())
                }
                .buttonStyle(.plain)

                VStack(alignment: .leading, spacing: 6) {
                    TextField("Enter new deck name...", text: $newDeckTitle)
                        .textFieldStyle(.roundedBorder)
                        .font(.system(size: 13))
                        .accessibilityIdentifier("New deck name")
                        .focused($isNewDeckFieldFocused)
                        .onChange(of: isNewDeckFieldFocused) { _, isFocused in
                            if isFocused {
                                deckChoiceMode = 1
                            }
                        }
                        .onChange(of: newDeckTitle) { _, text in
                            if !text.isEmpty {
                                deckChoiceMode = 1
                            }
                        }
                        .onTapGesture {
                            deckChoiceMode = 1
                            isNewDeckFieldFocused = true
                        }
                        .onSubmit {
                            if canSubmit { submit() }
                        }
                }
                .padding(10)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(panel, in: RoundedRectangle(cornerRadius: 6))
                .overlay(
                    RoundedRectangle(cornerRadius: 6)
                        .stroke(line.opacity(0.4), lineWidth: 1)
                )
            }

            Spacer(minLength: 0)
        }
        .padding(.horizontal, 22)
        .padding(.vertical, 16)
    }

    private var displayNoteTitle: String {
        let trimmedTitle = card.title.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmedTitle.isEmpty { return trimmedTitle }
        let trimmedHighlight = card.highlightText.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmedHighlight.isEmpty { return trimmedHighlight }
        return "Untitled Note"
    }

    private func submit() {
        let cardIds = targetCardIDs
        let trimmed = newDeckTitle.trimmingCharacters(in: .whitespacesAndNewlines)
        do {
            if deckChoiceMode == 1 {
                guard !trimmed.isEmpty else { return }
                try onAdd(nil, trimmed, cardIds)
            } else if let deckId = selectedDeckID {
                try onAdd(deckId, nil, cardIds)
            } else { return }
            onDismiss()
        } catch { self.error = error.localizedDescription }
    }
}
