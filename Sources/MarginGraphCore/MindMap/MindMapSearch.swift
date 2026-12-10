import SwiftUI

public enum MindMapSearchScope: String, CaseIterable, Identifiable, Sendable {
    case all = "All"
    case title = "Title"
    case content = "Content"

    public var id: String { rawValue }
}

public enum MindMapSearchMatcher {
    public static func matches(card: NoteCard, query: String, scope: MindMapSearchScope = .all) -> Bool {
        let clean = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !clean.isEmpty else { return true }

        let inTitle = card.title.localizedCaseInsensitiveContains(clean)
            || (card.title.isEmpty && card.highlightText.localizedCaseInsensitiveContains(clean))

        let inNotes = card.notesText.localizedCaseInsensitiveContains(clean)
        let inHighlight = card.highlightText.localizedCaseInsensitiveContains(clean)
        let inSegments = card.excerptSegments.contains { $0.text.localizedCaseInsensitiveContains(clean) }
        let inTags = card.tags.contains { $0.localizedCaseInsensitiveContains(clean) }
        let inContent = inNotes || inHighlight || inSegments || inTags

        switch scope {
        case .all:
            return inTitle || inContent
        case .title:
            return inTitle
        case .content:
            return inContent
        }
    }
}

public struct MindMapMatchRing: View {
    public let current: Bool
    public init(current: Bool) { self.current = current }

    public var body: some View {
        if current {
            RoundedRectangle(cornerRadius: 6)
                .stroke(Color(red: 0.95, green: 0.55, blue: 0.10), lineWidth: 3.5)
                .shadow(color: Color.orange.opacity(0.6), radius: 5)
        } else {
            RoundedRectangle(cornerRadius: 6)
                .stroke(Color(red: 0.15, green: 0.50, blue: 0.95), lineWidth: 2.2)
        }
    }
}

public struct MindMapResultRow: View {
    let card: NoteCard
    let query: String
    let isSelected: Bool

    public init(card: NoteCard, query: String, isSelected: Bool) {
        self.card = card
        self.query = query
        self.isSelected = isSelected
    }

    public var body: some View {
        HStack(alignment: .top, spacing: 8) {
            Circle()
                .fill(MarginNoteTheme.cardColors(for: card.colorIndex).accent)
                .frame(width: 8, height: 8)
                .padding(.top, 4)

            VStack(alignment: .leading, spacing: 3) {
                Text(cardDisplayTitle(card))
                    .font(.system(size: 12, weight: .medium))
                    .foregroundStyle(.primary)
                    .lineLimit(1)

                if let snippet = cardSnippet(card) {
                    Text(snippet)
                        .font(.system(size: 11))
                        .foregroundStyle(.secondary)
                        .lineLimit(2)
                }
            }

            Spacer()

            if let page = card.startPage {
                Text("p. \(page + 1)")
                    .font(.system(size: 10, weight: .medium))
                    .foregroundStyle(Color.secondary.opacity(0.8))
                    .padding(.horizontal, 5)
                    .padding(.vertical, 2)
                    .background(Color.black.opacity(0.04), in: RoundedRectangle(cornerRadius: 3))
            }
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 6)
        .background(
            RoundedRectangle(cornerRadius: 5)
                .fill(isSelected ? Color(red: 0.15, green: 0.45, blue: 0.85).opacity(0.12) : Color.clear)
        )
    }

    private func cardDisplayTitle(_ card: NoteCard) -> String {
        if !card.title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            return card.title
        }
        if !card.highlightText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            return card.highlightText
        }
        return "Untitled Note"
    }

    private func cardSnippet(_ card: NoteCard) -> String? {
        let clean = query.trimmingCharacters(in: .whitespacesAndNewlines)
        if !clean.isEmpty {
            if card.notesText.localizedCaseInsensitiveContains(clean) {
                return card.notesText
            }
            if card.highlightText.localizedCaseInsensitiveContains(clean) && !card.title.isEmpty {
                return card.highlightText
            }
            for seg in card.excerptSegments where seg.text.localizedCaseInsensitiveContains(clean) {
                return seg.text
            }
        }
        if !card.notesText.isEmpty {
            return card.notesText
        }
        if !card.highlightText.isEmpty && !card.title.isEmpty {
            return card.highlightText
        }
        return nil
    }
}
