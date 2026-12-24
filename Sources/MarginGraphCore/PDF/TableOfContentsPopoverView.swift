import SwiftUI

public struct TableOfContentsPopoverView: View {
    public var items: [PDFOutlineItem]
    public var currentPageIndex: Int
    public var cards: [NoteCard]
    public var totalPageCount: Int
    private var onSelect: (PDFOutlineItem) -> Void
    private var pageTopY: CGFloat?
    private var listHeight: CGFloat
    @Environment(\.colorScheme) private var colorScheme

    @State private var query: String = ""
    @State private var manualExpansion: Set<UUID>?
    @State private var hoveredItemID: UUID? = nil

    public init(
        items: [PDFOutlineItem],
        currentPageIndex: Int,
        cards: [NoteCard] = [],
        totalPageCount: Int = 1,
        onJumpToPage: @escaping (Int) -> Void
    ) {
        self.items = items
        self.currentPageIndex = currentPageIndex
        self.cards = cards
        self.totalPageCount = totalPageCount
        self.onSelect = { item in item.pageIndex.map(onJumpToPage) }
        self.listHeight = 380
    }

    init(items: [PDFOutlineItem], currentPageIndex: Int, cards: [NoteCard],
         totalPageCount: Int, listHeight: CGFloat, pageTopY: CGFloat?, onSelect: @escaping (PDFOutlineItem) -> Void) {
        self.init(items: items, currentPageIndex: currentPageIndex, cards: cards,
                  totalPageCount: totalPageCount, onJumpToPage: { _ in })
        self.pageTopY = pageTopY
        self.listHeight = listHeight
        self.onSelect = onSelect
    }

    private static func pageRanges(_ items: [PDFOutlineItem], total: Int) -> [UUID: Range<Int>] {
        var ranges: [UUID: Range<Int>] = [:]
        var nextStart = total
        // Work backwards so a heading without a destination inherits its first child's start.
        func visit(_ item: PDFOutlineItem) -> Int? {
            var childStart: Int?
            for child in item.children.reversed() {
                if let page = visit(child) { childStart = page }
            }
            guard let page = item.pageIndex ?? childStart, (0..<max(0, total)).contains(page) else { return nil }
            ranges[item.id] = page..<max(page, nextStart)
            nextStart = page
            return page
        }
        for item in items.reversed() { _ = visit(item) }
        return ranges
    }

    public var noteCounts: [UUID: Int] {
        Self.calculateSectionNoteCounts(items: items, cards: cards, totalPageCount: totalPageCount)
    }

    public static func calculateSectionNoteCounts(
        items: [PDFOutlineItem], cards: [NoteCard], totalPageCount: Int
    ) -> [UUID: Int] {
        counts(in: pageRanges(items, total: totalPageCount), cards: cards)
    }

    private static func counts(in ranges: [UUID: Range<Int>], cards: [NoteCard]) -> [UUID: Int] {
        var perPage: [Int: Int] = [:]
        for card in cards {
            if let page = card.startPage ?? card.highlightRects.first?.page ?? card.excerptSegments.first?.rects.first?.page {
                perPage[page, default: 0] += 1
            }
        }
        return ranges.mapValues { range in range.reduce(0) { $0 + perPage[$1, default: 0] } }
    }

    private struct FlattenedOutlineRow: Identifiable {
        let item: PDFOutlineItem
        let depth: Int
        let hasChildren: Bool
        let isExpanded: Bool

        var id: UUID { item.id }
    }

    // Keep the familiar top-level expansion, opening only the extra groups
    // on the current heading's path. Groups need not have PDF destinations.
    static func disclosure(in items: [PDFOutlineItem], current: UUID?, manual: Set<UUID>? = nil)
        -> (expanded: Set<UUID>, target: UUID?) {
        var expanded = manual ?? Set(items.filter { !$0.children.isEmpty }.map(\.id))
        guard let current else { return (expanded, nil) }
        var target = current
        func openPath(in nodes: [PDFOutlineItem]) -> Bool {
            for node in nodes {
                if node.id == current { return true }
                if !node.children.isEmpty && openPath(in: node.children) {
                    // When search clears, respect folded groups and reveal
                    // the outermost closed parent that's still on screen.
                    if manual == nil { expanded.insert(node.id) }
                    else if !expanded.contains(node.id) { target = node.id }
                    return true
                }
            }
            return false
        }
        let found = openPath(in: items)
        return (expanded, found ? target : nil)
    }

    private static func matchesQuery(_ item: PDFOutlineItem, query: String) -> Bool {
        if query.isEmpty { return true }
        if item.title.localizedCaseInsensitiveContains(query) { return true }
        for child in item.children {
            if matchesQuery(child, query: query) { return true }
        }
        return false
    }

    private func flattenedRows(query: String, expanded: Set<UUID>) -> [FlattenedOutlineRow] {
        var result: [FlattenedOutlineRow] = []

        func traverse(_ list: [PDFOutlineItem], depth: Int) {
            for item in list {
                guard Self.matchesQuery(item, query: query) else { continue }
                let hasChildren = !item.children.isEmpty
                let isExpanded = !query.isEmpty || expanded.contains(item.id)

                result.append(
                    FlattenedOutlineRow(
                        item: item,
                        depth: depth,
                        hasChildren: hasChildren,
                        isExpanded: isExpanded
                    )
                )

                if hasChildren && isExpanded {
                    traverse(item.children, depth: depth + 1)
                }
            }
        }

        traverse(items, depth: 0)
        return result
    }

    public var body: some View {
        let ranges = Self.pageRanges(items, total: totalPageCount)
        let counts = Self.counts(in: ranges, cards: cards)
        let current = PDFOutlineItem.current(in: items, page: currentPageIndex, topY: pageTopY)
        let (expanded, target) = Self.disclosure(in: items, current: current, manual: manualExpansion)
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        let rows = flattenedRows(query: trimmed, expanded: expanded)
        return VStack(spacing: 0) {
            // Header
            HStack(spacing: 8) {
                Image(systemName: "list.bullet.rectangle")
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(MarginNoteTheme.Toolbar.selection)

                Text("Contents")
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(Color.primary)

                Spacer()

                Text(items.count == 1 ? "1 section" : "\(items.count) sections")
                    .font(.system(size: 11))
                    .foregroundStyle(Color.secondary)
            }
            .padding(.horizontal, 14)
            .padding(.top, 12)
            .padding(.bottom, 8)

            // Search Bar
            HStack(spacing: 6) {
                Image(systemName: "magnifyingglass")
                    .font(.system(size: 11))
                    .foregroundStyle(Color.secondary)

                #if os(iOS)
                TextField("Search contents…", text: $query)
                    .textFieldStyle(.plain).font(.system(size: 13))
                    .textInputAutocapitalization(.never).autocorrectionDisabled()
                    .submitLabel(.search).frame(minHeight: 34)
                #else
                FocusableSearchField(
                    text: $query,
                    placeholder: "Search contents…",
                    onSubmit: {},
                    onCancel: { query = "" }
                )
                .frame(height: 20)
                #endif

                if !query.isEmpty {
                    Button {
                        query = ""
                    } label: {
                        Image(systemName: "xmark.circle.fill")
                            .font(.system(size: 11))
                            .foregroundStyle(Color.secondary)
                    }
                    .buttonStyle(.plain).appTooltip("Clear contents search")
                }
            }
            .padding(.horizontal, 8)
            .padding(.vertical, 5)
            .background(
                colorScheme == .dark ? Color.white.opacity(0.08) : MarginNoteTheme.canvasBackground.opacity(0.6),
                in: RoundedRectangle(cornerRadius: 6)
            )
            .overlay(RoundedRectangle(cornerRadius: 6).stroke(MarginNoteTheme.separatorColor, lineWidth: 0.75))
            .padding(.horizontal, 14)
            .padding(.bottom, 10)

            Rectangle()
                .fill(MarginNoteTheme.separatorColor)
                .frame(height: 0.5)
                .padding(.horizontal, 14)

            // Content Rows
            if rows.isEmpty {
                VStack(spacing: 8) {
                    Image(systemName: "doc.plaintext")
                        .font(.system(size: 24))
                        .foregroundStyle(Color.secondary.opacity(0.45))
                    Text(query.isEmpty ? "No Table of Contents in this document" : "No matching sections")
                        .font(.system(size: 11))
                        .foregroundStyle(Color.secondary)
                }
                .frame(maxWidth: .infinity)
                .padding(.vertical, 32)
            } else {
                ScrollViewReader { proxy in
                    ScrollView {
                        LazyVStack(spacing: 0) {
                            ForEach(Array(rows.enumerated()), id: \.element.id) { index, row in
                                sectionRow(row, current: row.id == current, range: ranges[row.id],
                                           count: counts[row.id] ?? 0, expanded: expanded,
                                           showSeparator: index < rows.count - 1)
                            }
                        }
                        .padding(.vertical, 2)
                    }
                    .task(id: trimmed.isEmpty ? current : nil) {
                        // Wait for the unfiltered lazy stack to install its row IDs.
                        // Manual disclosure changes must not pull the list back.
                        guard trimmed.isEmpty, let target else { return }
                        await Task.yield()
                        if !Task.isCancelled { proxy.scrollTo(target, anchor: .center) }
                    }
                }
                .frame(maxHeight: listHeight)
            }
        }
        .frame(maxWidth: .infinity)
        .background(MarginNoteTheme.documentPaper)
    }

    private func sectionRow(_ row: FlattenedOutlineRow, current: Bool, range: Range<Int>?,
                            count: Int, expanded: Set<UUID>, showSeparator: Bool) -> some View {
        let blue = MarginNoteTheme.Toolbar.selection
        #if os(iOS)
        let disclosureWidth: CGFloat = 34
        let height: CGFloat = 44
        let titleSize: CGFloat = 13
        let badgeSize: CGFloat = 26
        #else
        let disclosureWidth: CGFloat = 18
        let height: CGFloat = 36
        let titleSize: CGFloat = 12.5
        let badgeSize: CGFloat = 24
        #endif

        return VStack(spacing: 0) {
            HStack(spacing: 8) {
                if row.hasChildren {
                    Button {
                        manualExpansion = expanded.symmetricDifference([row.id])
                    } label: {
                        Image(systemName: row.isExpanded ? "minus" : "plus")
                            .font(.system(size: 10.5, weight: .semibold))
                            .foregroundStyle(current ? blue : Color.primary.opacity(0.85))
                            .frame(width: disclosureWidth, height: height)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .appTooltip((row.isExpanded ? "Collapse " : "Expand ") + row.item.title)
                    .disabled(!query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                } else {
                    Circle()
                        .fill(current ? blue : Color.primary.opacity(0.75))
                        .frame(width: 3.5, height: 3.5)
                        .frame(width: disclosureWidth, height: height)
                        .accessibilityHidden(true)
                }

                Button { onSelect(row.item) } label: {
                    HStack(alignment: .center, spacing: 10) {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(row.item.title)
                                .font(.system(size: titleSize, weight: current ? .semibold : .regular))
                                .foregroundStyle(current ? blue : Color.primary.opacity(0.88))
                                .lineLimit(1)
                            if count > 0 {
                                Text(count == 1 ? "1 note" : "\(count) notes")
                                    .font(.system(size: 10.5))
                                    .foregroundStyle(blue)
                            }
                        }
                        Spacer(minLength: 4)
                        if let page = row.item.pageIndex {
                            Text("\(page + 1)")
                                .font(.system(size: 11, weight: current ? .semibold : .regular))
                                .monospacedDigit()
                                .foregroundStyle(current ? blue : Color.primary.opacity(0.68))
                                .padding(.horizontal, 6)
                                .frame(minWidth: badgeSize, minHeight: badgeSize)
                                .overlay(
                                    Capsule()
                                        .stroke(current ? blue : Color.secondary.opacity(0.5), lineWidth: current ? 1.1 : 0.8)
                                )
                        }
                    }
                    .frame(maxWidth: .infinity, minHeight: height, alignment: .leading)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .disabled(row.item.pageIndex == nil)
                .accessibilityLabel(row.item.title)
                .accessibilityValue(sectionDescription(range: range, count: count))
                .accessibilityAddTraits(current ? .isSelected : [])
            }
            .padding(.leading, 10 + CGFloat(min(row.depth, 6)) * 18)
            .padding(.trailing, 14)
            .background(
                current
                    ? blue.opacity(0.08)
                    : (hoveredItemID == row.id ? Color.primary.opacity(0.035) : Color.clear)
            )
            .onHover { hovering in
                if hovering { hoveredItemID = row.id } else if hoveredItemID == row.id { hoveredItemID = nil }
            }

            if showSeparator {
                Rectangle()
                    .fill(MarginNoteTheme.separatorColor)
                    .frame(height: 0.5)
                    .padding(.horizontal, 14)
            }
        }
    }

    private func sectionDescription(range: Range<Int>?, count: Int) -> String {
        var parts: [String] = []
        if let range {
            parts.append(range.count > 1 ? "Pages \(range.lowerBound + 1)–\(range.upperBound)" : "Page \(range.lowerBound + 1)")
        }
        if count > 0 { parts.append(count == 1 ? "1 note" : "\(count) notes") }
        return parts.joined(separator: ", ")
    }
}
