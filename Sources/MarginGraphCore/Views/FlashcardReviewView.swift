import SwiftUI
import AppKit

public struct FlashcardReviewView: View {
    public var cards: [NoteCard]
    public var documents: [Document]
    public var database: Database
    public var mediaStorage: MediaStorage?
    public var onJumpToPDF: (NoteCard) -> Void
    public var onDismiss: () -> Void

    @Environment(\.colorScheme) private var scheme
    @State private var index = 0
    @State private var showingAnswer = false
    private let deck: UUID?
    @State private var changes = [ReviewChange]()
    @State private var edited = [UUID: NoteCard]()
    @State private var editing: NoteCard?
    @State private var current: ReviewItem?
    @State private var failure: String?
    @State private var finished = false

    public init(
        cards: [NoteCard], deck: UUID? = nil,
        documents: [Document] = [],
        database: Database,
        mediaStorage: MediaStorage? = nil,
        onJumpToPDF: @escaping (NoteCard) -> Void,
        onDismiss: @escaping () -> Void
    ) {
        self.cards = cards
        self.deck = deck
        self.documents = documents
        self.database = database
        self.mediaStorage = mediaStorage
        self.onJumpToPDF = onJumpToPDF
        self.onDismiss = onDismiss
    }

    public var body: some View {
        VStack(spacing: 24) {
            if cards.isEmpty {
                ContentUnavailableView("No cards due", systemImage: "checkmark.circle")
                Button("Close", action: onDismiss).keyboardShortcut(.cancelAction)
            } else if finished {
                ReviewCompletion(reviewed: changes.compactMap(\.grade).count,
                                 successful: changes.filter { $0.grade?.successful == true }.count,
                                 next: changes.map(\.after.dueDate).filter { $0 < .distantFuture }.min(),
                                 done: onDismiss)
                undoButton
            } else {
                reviewView
            }
        }
        .padding(ReviewSessionLayout.inset)
        .frame(width: ReviewSessionLayout.sheet.width, height: ReviewSessionLayout.sheet.height)
        .background(scheme == .dark ? Color(nsColor: .windowBackgroundColor) : MarginNoteTheme.shelfBackground)
        .tint(scheme == .dark ? .accentColor : MarginNoteTheme.Notes.teal)
        .tooltipContainer()
        .task(id: index) {
            guard index < cards.count else { return }
            let id = cards[index].id
            do { current = try await database.zettelRead { try $0.reviewItem(cardId: id) } }
            catch { if !Task.isCancelled { failure = error.localizedDescription } }
        }
        .sheet(item: $editing) { original in
            CardEditorSheet(card: original, database: database, media: mediaStorage) { updated in
                edited[original.id] = try database.editReviewedCard(original, updated)
            }
        }
        .alert("Review", isPresented: Binding(get: { failure != nil }, set: { if !$0 { failure = nil } })) {
            Button("Done") {}
        } message: { Text(failure ?? "") }
    }

    private var reviewView: some View {
        let card = edited[cards[index].id] ?? cards[index]
        return VStack(spacing: ReviewSessionLayout.spacing) {
            HStack {
                Text("Card \(index + 1) of \(cards.count)")
                    .font(.headline).monospacedDigit()
                Spacer()
                if !changes.isEmpty { undoButton }
                Button("Close", action: onDismiss).keyboardShortcut(.cancelAction)
            }

            ProgressView(value: Double(index), total: Double(max(cards.count, 1)))
                .progressViewStyle(ReviewProgressStyle())

            ScrollView {
                let title = NoteTextLinks.displayText(card.title)
                let excerpt = NoteTextLinks.displayText(card.highlightText)
                let prompt = !showingAnswer && title.isEmpty && excerpt.isEmpty ? NoteTextLinks.displayText(card.notesText) : excerpt
                ReviewCardFace(title: showingAnswer ? ClozeParser.revealed(title) : ClozeParser.masked(title),
                               passage: showingAnswer ? ClozeParser.revealed(prompt) : ClozeParser.masked(prompt)) {
                    if let image = image(for: card) {
                        Image(nsImage: image).resizable().scaledToFit()
                            .frame(maxWidth: ReviewSessionLayout.picture.width, maxHeight: ReviewSessionLayout.picture.height)
                            .clipShape(RoundedRectangle(cornerRadius: 8))
                    }
                } answer: {
                    if showingAnswer {
                        if !card.notesText.isEmpty {
                            TechnicalText(ClozeParser.revealed(NoteTextLinks.displayText(card.notesText)))
                                .font(.body)
                                .foregroundStyle(.primary)
                                .frame(maxWidth: ReviewSessionLayout.contentWidth, alignment: .leading)
                        }

                        let tags = card.tags.map { "#\($0)" }.joined(separator: "  ")
                        if !tags.isEmpty, tags != card.notesText.trimmingCharacters(in: .whitespacesAndNewlines) {
                            Text(tags)
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }

                        Text(sourceLabel(for: card))
                            .font(.caption)
                            .foregroundStyle(.tertiary)

                        Button("Jump to PDF") {
                            onJumpToPDF(card)
                        }
                    }
                }
                .frame(maxWidth: .infinity, minHeight: 280)
                .textSelection(.enabled)
            }
            .scrollBounceBehavior(.basedOnSize)
            .id(card.id)

            ReviewActions(item: current, label: "Edit", edit: { editing = card }) { action in
                advance { try ReviewChange.pause(action, card: card.id, group: deck ?? card.topicId, db: database) }
            }

            if showingAnswer {
                ReviewGradeRow {
                    ForEach(Array(ReviewGrade.allCases.enumerated()), id: \.element) { index, rating in
                        Button { grade(rating) } label: {
                            Text(rating.title).frame(maxWidth: .infinity, minHeight: 24)
                        }
                        .buttonStyle(.borderedProminent)
                        .keyboardShortcut(KeyEquivalent(Character(String(index + 1))), modifiers: [])
                    }
                }
            } else {
                Button("Show Answer") {
                    showingAnswer = true
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.large)
                .keyboardShortcut(.space, modifiers: [])
            }
        }
    }

    private var undoButton: some View {
        Button(changes.last?.grade == nil ? "Undo pause" : "Undo last grade") {
            guard let change = changes.last else { return }
            do {
                try change.undo(database)
                changes.removeLast()
                index = changes.count
                current = change.before
                showingAnswer = change.grade != nil
                finished = false
            } catch { failure = error.localizedDescription }
        }.keyboardShortcut("z", modifiers: [])
    }

    private func grade(_ rating: ReviewGrade) {
        guard showingAnswer, index < cards.count else { return }
        let card = cards[index]
        advance { try ReviewChange.apply(rating, card: card.id, group: deck ?? card.topicId, db: database, deck: deck) }
    }

    private func advance(_ action: () throws -> ReviewChange) {
        guard !finished, editing == nil else { return }
        do {
            changes.append(try action())
            showingAnswer = false
            current = nil
            index += 1
            finished = index == cards.count
        } catch { failure = error.localizedDescription }
    }

    private func image(for card: NoteCard) -> NSImage? {
        guard let hash = card.highlightPicHash,
              let data = mediaStorage?.loadImage(hash: hash) else { return nil }
        return NSImage(data: data)
    }

    private func sourceLabel(for card: NoteCard) -> String {
        let book = card.bookMD5.flatMap { md5 in
            documents.first(where: { $0.md5 == md5 })?.title
        } ?? "Unknown source"
        if let page = card.startPage {
            return "\(book) · Page \(page + 1)"
        }
        return book
    }
}
