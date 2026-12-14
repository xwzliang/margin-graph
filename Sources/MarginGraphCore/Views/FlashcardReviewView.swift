import SwiftUI
import AppKit

public struct FlashcardReviewView: View {
    public var cards: [NoteCard]
    public var documents: [Document]
    public var database: Database
    public var mediaStorage: MediaStorage?
    public var onJumpToPDF: (NoteCard) -> Void
    public var onDismiss: () -> Void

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
            if finished || cards.isEmpty {
                summaryView
            } else {
                reviewView
            }
        }
        .padding(ReviewSessionLayout.inset)
        .frame(minWidth: ReviewSessionLayout.sheet.width, minHeight: ReviewSessionLayout.sheet.height)
        .background(Color(nsColor: .windowBackgroundColor))
    }

    private var reviewView: some View {
        let card = cards[index]
        return VStack(spacing: ReviewSessionLayout.spacing) {
            HStack {
                Text("Card \(index + 1) of \(cards.count)")
                    .font(.headline)
                Spacer()
                Button("Close", action: onDismiss)
            }

            ProgressView(value: Double(index), total: Double(max(cards.count, 1)))

            Spacer(minLength: 8)

            ReviewCardFace(title: card.title, passage: showingAnswer
                           ? ClozeParser.revealed(card.highlightText) : ClozeParser.masked(card.highlightText)) {
                if let image = image(for: card) {
                    Image(nsImage: image).resizable().scaledToFit()
                        .frame(maxWidth: ReviewSessionLayout.picture.width, maxHeight: ReviewSessionLayout.picture.height)
                        .clipShape(RoundedRectangle(cornerRadius: 8))
                }
            } answer: {
                if showingAnswer {
                    if !card.notesText.isEmpty {
                        Text(card.notesText)
                            .font(.body)
                            .foregroundStyle(.secondary)
                            .frame(maxWidth: ReviewSessionLayout.contentWidth, alignment: .leading)
                    }

                    if !card.tags.isEmpty {
                        Text(card.tags.map { "#\($0)" }.joined(separator: "  "))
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

            Spacer()

            if showingAnswer {
                ReviewGradeRow {
                    ForEach(Array(ReviewGrade.allCases.enumerated()), id: \.element) { index, rating in
                        Button(rating.title) { grade(rating) }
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
            }

            Button("") {
                if showingAnswer {
                    grade(.good)
                } else {
                    showingAnswer = true
                }
            }
            .keyboardShortcut(.space, modifiers: [])
            .hidden()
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
