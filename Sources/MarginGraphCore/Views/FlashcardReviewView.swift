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
    @State private var reviewedCount = 0
    @State private var successfulCount = 0
    @State private var nextDueDates: [Date] = []
    @State private var finished = false

    public init(
        cards: [NoteCard],
        documents: [Document] = [],
        database: Database,
        mediaStorage: MediaStorage? = nil,
        onJumpToPDF: @escaping (NoteCard) -> Void,
        onDismiss: @escaping () -> Void
    ) {
        self.cards = cards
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
                summaryView
            } else {
                reviewView
            }
        }
        .padding(ReviewSessionLayout.inset)
        .frame(width: ReviewSessionLayout.sheet.width, height: ReviewSessionLayout.sheet.height)
        .background(scheme == .dark ? Color(nsColor: .windowBackgroundColor) : MarginNoteTheme.shelfBackground)
        .tint(scheme == .dark ? .accentColor : MarginNoteTheme.Notes.teal)
        .tooltipContainer()
    }

    private var reviewView: some View {
        let card = cards[index]
        return VStack(spacing: ReviewSessionLayout.spacing) {
            HStack {
                Text("Card \(index + 1) of \(cards.count)")
                    .font(.headline).monospacedDigit()
                Spacer()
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

            if showingAnswer {
                ReviewGradeRow {
                    ForEach(Array(ReviewGrade.allCases.enumerated()), id: \.element) { index, rating in
                        Button { grade(rating) } label: {
                            Text(rating.title).frame(maxWidth: .infinity, minHeight: 24)
                        }
                        .buttonStyle(.borderedProminent)
                        .hoverHint("Grade " + rating.title + " (" + String(index + 1) + ")")
                        .keyboardShortcut(KeyEquivalent(Character(String(index + 1))), modifiers: [])
                    }
                }
            } else {
                Button("Show Answer") {
                    showingAnswer = true
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.large)
                .hoverHint("Show Answer (Space)")
            }
        }
        .background {
            Button("") {
                if showingAnswer {
                    grade(.good)
                } else {
                    showingAnswer = true
                }
            }
            .keyboardShortcut(.space, modifiers: [])
            .frame(width: 0, height: 0).hidden()
        }
    }

    private var summaryView: some View {
        ReviewCompletion(reviewed: reviewedCount, successful: successfulCount,
                         next: nextDueDates.min(), done: onDismiss)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private func grade(_ rating: ReviewGrade) {
        guard index < cards.count else { return }
        if let item = try? database.recordCardReview(id: cards[index].id, quality: rating.rawValue) {
            nextDueDates.append(item.dueDate)
        }
        reviewedCount += 1
        if rating.successful { successfulCount += 1 }

        if index + 1 >= cards.count {
            finished = true
        } else {
            index += 1
            showingAnswer = false
        }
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
