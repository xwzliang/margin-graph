import SwiftUI
#if os(macOS)
import AppKit
#else
import UIKit
#endif

public struct OutlineFilter {
    public var query = ""
    public var color: Int?
    public init() {}
}

public struct OutlineSidebarView: View {
    public var cards: [NoteCard]
    public var selectedCardID: UUID?
    public var onSelect: (NoteCard) -> Void
    public var onToggleFold: (UUID, Bool) -> Void
    public var onIndent: (UUID, UUID) -> Void
    public var onOutdent: (UUID) -> Void
    public var onDelete: (UUID) -> Void
    public var onReorderBefore: (UUID, UUID?) -> Void

    @Environment(\.colorScheme) private var scheme
    @State private var localFilter = OutlineFilter()
    private var suppliedFilter: Binding<OutlineFilter>?
    private var filter: Binding<OutlineFilter> { suppliedFilter ?? $localFilter }
    private var query: String { filter.wrappedValue.query }
    private var colorFilter: Int? { filter.wrappedValue.color }

    public init(
        cards: [NoteCard],
        selectedCardID: UUID?,
        filter: Binding<OutlineFilter>? = nil,
        onSelect: @escaping (NoteCard) -> Void,
        onToggleFold: @escaping (UUID, Bool) -> Void,
        onIndent: @escaping (UUID, UUID) -> Void,
        onOutdent: @escaping (UUID) -> Void,
        onDelete: @escaping (UUID) -> Void,
        onReorderBefore: @escaping (UUID, UUID?) -> Void
    ) {
        self.suppliedFilter = filter
        self.cards = cards
        self.selectedCardID = selectedCardID
        self.onSelect = onSelect
        self.onToggleFold = onToggleFold
        self.onIndent = onIndent
        self.onOutdent = onOutdent
        self.onDelete = onDelete
        self.onReorderBefore = onReorderBefore
    }

    public var body: some View {
        VStack(spacing: 0) {
            // Search Bar
            HStack(spacing: 8) {
                HStack {
                    Image(systemName: "magnifyingglass")
                        .font(.system(size: 11))
                        .foregroundStyle(.secondary)
                    TextField("Search notes or #tag", text: filter.query)
                        .textFieldStyle(.plain)
                        .font(.system(size: 12))
                }
                .padding(.horizontal, 8)
                .padding(.vertical, 5)
                .background(scheme == .dark ? Color(white: 0.17) : Color.white, in: RoundedRectangle(cornerRadius: 5))
                .overlay(RoundedRectangle(cornerRadius: 5).stroke(Color(red: 0.85, green: 0.82, blue: 0.77), lineWidth: 0.8))

                Menu {
                    Button("All Colors") { filter.wrappedValue.color = nil }
                    ForEach(0..<6, id: \.self) { index in
                        Button("Color \(index)") { filter.wrappedValue.color = index }
                    }
                } label: {
                    Image(systemName: colorFilter == nil
                          ? "line.3.horizontal.decrease.circle"
                          : "paintpalette.fill")
                        .font(.system(size: 14))
                        .foregroundStyle(.secondary)
                }
                .accessibilityLabel("Filter outline by color")
                #if os(macOS)
                .menuStyle(.borderlessButton)
                #endif
            }
            .padding(.horizontal, 10)
            .frame(height: MarginNoteTheme.topToolbarHeight)
            .background(Color(white: scheme == .dark ? 0.13 : 0.97))
            .overlay(
                Rectangle()
                    .frame(height: 0.5)
                    .foregroundStyle(MarginNoteTheme.separatorColor),
                alignment: .bottom
            )

            // Rows List
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 1) {
                    ForEach(flattenedRows, id: \.card.id) { row in
                        OutlineRow(
                            card: row.card,
                            depth: row.depth,
                            hasChildren: row.hasChildren,
                            isSelected: selectedCardID == row.card.id,
                            onSelect: { onSelect(row.card) },
                            onToggleFold: { onToggleFold(row.card.id, !row.card.isFolded) }
                        )
                        .contextMenu {
                            if let previous = previousSibling(of: row.card) {
                                Button("Indent under Previous") {
                                    onIndent(row.card.id, previous.id)
                                }
                                .keyboardShortcut(.tab, modifiers: [])
                            }

                            if row.card.groupNoteId != nil {
                                Button("Outdent") {
                                    onOutdent(row.card.id)
                                }
                                .keyboardShortcut(.tab, modifiers: [.shift])
                            }

                            Divider()

                            Button("Move Before Previous") {
                                if let previous = previousSibling(of: row.card) {
                                    onReorderBefore(row.card.id, previous.id)
                                }
                            }

                            Button("Move to End") {
                                onReorderBefore(row.card.id, nil)
                            }

                            Button("Copy Deep Link") {
                                #if os(macOS)
                                NSPasteboard.general.clearContents()
                                NSPasteboard.general.setString(row.card.deepLinkURL.absoluteString, forType: .string)
                                #else
                                UIPasteboard.general.string = row.card.deepLinkURL.absoluteString
                                #endif
                            }

                            Divider()

                            Button("Delete", role: .destructive) {
                                onDelete(row.card.id)
                            }
                        }
                    }
                }
                .padding(.vertical, 4)
            }
        }
        .frame(minWidth: 220)
        .background(scheme == .dark ? Color(white: 0.10) : MarginNoteTheme.shelfBackground)
    }

    private var filteredCards: [NoteCard] {
        cards.filter { card in
            let colorMatches = colorFilter == nil || card.colorIndex == colorFilter
            guard colorMatches else { return false }

            let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty else { return true }

            if trimmed.hasPrefix("#") {
                let tag = String(trimmed.dropFirst()).lowercased()
                return card.tags.contains { $0.lowercased().contains(tag) }
            }

            let needle = trimmed.lowercased()
            return card.title.lowercased().contains(needle)
                || card.highlightText.lowercased().contains(needle)
                || card.notesText.lowercased().contains(needle)
                || card.tags.contains { $0.lowercased().contains(needle) }
        }
    }

    private var flattenedRows: [OutlineRowModel] {
        let groups = OutlineHierarchy.group(cards)
        let filtering = !query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || colorFilter != nil
        let matches = filtering ? Set(filteredCards.map(\.id)) : []
        var ancestors = Set<UUID>()
        if filtering {
            var parents = [UUID: UUID]()
            for (parent, children) in groups {
                for child in children { parents[child.id] = parent }
            }
            for id in matches {
                var next = parents[id]
                while let parent = next, ancestors.insert(parent).inserted { next = parents[parent] }
            }
        }
        var result: [OutlineRowModel] = []
        func append(_ parent: UUID?, depth: Int, matchedBranch: Bool) {
            for card in groups[parent] ?? [] {
                let matched = matchedBranch || matches.contains(card.id)
                guard !filtering || matched || ancestors.contains(card.id) else { continue }
                result.append(OutlineRowModel(card: card, depth: depth, hasChildren: groups[card.id] != nil))
                if !card.isFolded { append(card.id, depth: depth + 1, matchedBranch: matched) }
            }
        }
        append(nil, depth: 0, matchedBranch: false)
        return result
    }

    private func previousSibling(of card: NoteCard) -> NoteCard? {
        let siblings = cards
            .filter { $0.groupNoteId == card.groupNoteId }
            .sorted(by: OutlineHierarchy.cardOrder)

        guard let index = siblings.firstIndex(where: { $0.id == card.id }),
              index > 0 else {
            return nil
        }

        return siblings[index - 1]
    }

}

private struct OutlineRowModel {
    var card: NoteCard
    var depth: Int
    var hasChildren: Bool
}

private struct OutlineRow: View {
    var card: NoteCard
    var depth: Int
    var hasChildren: Bool
    var isSelected: Bool
    var onSelect: () -> Void
    var onToggleFold: () -> Void

    private var title: String {
        NoteTextLinks.displayText(card.title.isEmpty ? (card.highlightText.isEmpty ? "Note" : card.highlightText) : card.title)
    }

    var body: some View {
        HStack(spacing: 5) {
            Color.clear.frame(width: CGFloat(depth) * 14)

            if hasChildren {
                Button(action: onToggleFold) {
                    Image(systemName: card.isFolded ? "chevron.right" : "chevron.down")
                        .font(.system(size: 9, weight: .bold))
                        .foregroundStyle(.secondary)
                }
                .buttonStyle(.plain)
                .frame(width: 16)
                .accessibilityLabel(card.isFolded ? "Expand" : "Collapse")
            } else {
                Color.clear.frame(width: 16)
            }

            Circle()
                .fill(accentColor)
                .frame(width: 7, height: 7)

            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                    .font(.system(size: 12, weight: isSelected ? .semibold : .regular))
                    .foregroundStyle(.primary)
                    .lineLimit(1)

                if !card.title.isEmpty && !card.highlightText.isEmpty {
                    Text(NoteTextLinks.displayText(card.highlightText))
                        .font(.system(size: 10))
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
            }

            Spacer(minLength: 4)
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 5)
        .background(isSelected ? Color(red: 0.18, green: 0.65, blue: 0.65).opacity(0.18) : Color.clear)
        .contentShape(Rectangle())
        .onTapGesture(perform: onSelect)
        .accessibilityElement(children: .contain)
        .accessibilityLabel(title)
        .accessibilityAddTraits(isSelected ? [.isButton, .isSelected] : .isButton)
        .accessibilityAction { onSelect() }
    }

    private var accentColor: Color {
        MarginNoteTheme.cardColors(for: card.colorIndex).accent
    }
}
