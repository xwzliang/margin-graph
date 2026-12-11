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
    @State private var expandedItemIDs: Set<UUID> = []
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
        // By default expand top-level items that have children
        let initialExpanded = Set(items.filter { !$0.children.isEmpty }.map { $0.id })
        self._expandedItemIDs = State(initialValue: initialExpanded)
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

    private static func matchesQuery(_ item: PDFOutlineItem, query: String) -> Bool {
        if query.isEmpty { return true }
        if item.title.localizedCaseInsensitiveContains(query) { return true }
        for child in item.children {
            if matchesQuery(child, query: query) { return true }
        }
        return false
    }

    private var flattenedRows: [FlattenedOutlineRow] {
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()

        var result: [FlattenedOutlineRow] = []

        func traverse(_ list: [PDFOutlineItem], depth: Int) {
            for item in list {
                guard Self.matchesQuery(item, query: trimmed) else { continue }
                let hasChildren = !item.children.isEmpty
                let isExpanded = !trimmed.isEmpty || expandedItemIDs.contains(item.id)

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
        let rows = flattenedRows
        return VStack(spacing: 0) {
            // Header
            HStack(spacing: 8) {
                Image(systemName: "list.bullet.rectangle")
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(Color(red: 0.15, green: 0.45, blue: 0.85))

                Text("Table of Contents")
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
                    .buttonStyle(.plain).accessibilityLabel("Clear contents search")
                }
            }
            .padding(.horizontal, 8)
            .padding(.vertical, 5)
            .background(colorScheme == .dark ? Color.white.opacity(0.08) : Color(white: 0.95), in: RoundedRectangle(cornerRadius: 5))
            .overlay(RoundedRectangle(cornerRadius: 5).stroke(Color.secondary.opacity(0.35), lineWidth: 0.7))
            .padding(.horizontal, 12)
            .padding(.bottom, 8)

            Divider()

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
                ScrollView {
                    LazyVStack(spacing: 1) {
                        ForEach(rows) { row in
                            sectionRow(row, current: row.id == current, range: ranges[row.id], count: counts[row.id] ?? 0)
                        }
                    }
                    .padding(6)
                }
                .frame(maxHeight: listHeight)
            }
        }
        .frame(maxWidth: .infinity)
    }

    private func sectionRow(_ row: FlattenedOutlineRow, current: Bool, range: Range<Int>?, count: Int) -> some View {
        let blue = Color(red: 0.15, green: 0.45, blue: 0.85)
        #if os(iOS)
        let disclosureWidth: CGFloat = 44
        let height: CGFloat = 44
        #else
        let disclosureWidth: CGFloat = 14
        let height: CGFloat = 18
        #endif

        return HStack(spacing: 6) {
            if row.hasChildren {
                Button {
                    if row.isExpanded { expandedItemIDs.remove(row.id) } else { expandedItemIDs.insert(row.id) }
                } label: {
                    Image(systemName: row.isExpanded ? "chevron.down" : "chevron.right")
                        .font(.system(size: 9, weight: .bold)).foregroundStyle(.secondary)
                        .frame(width: disclosureWidth, height: height).contentShape(Rectangle())
                }.buttonStyle(.plain)
                    .accessibilityLabel((row.isExpanded ? "Collapse " : "Expand ") + row.item.title)
                    .disabled(!query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            } else {
                Color.clear.frame(width: disclosureWidth, height: 1).accessibilityHidden(true)
            }
            Button { onSelect(row.item) } label: {
                HStack(alignment: .top, spacing: 6) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(row.item.title)
                            .font(.system(size: 12, weight: current ? .bold : .regular))
                            .foregroundStyle(current ? blue : .primary).lineLimit(1)
                        if count > 0 {
                            Text(count == 1 ? "1 note" : "\(count) notes")
                                .font(.system(size: 10.5)).foregroundStyle(blue)
                        }
                    }
                    Spacer(minLength: 0)
                    if let page = row.item.pageIndex {
                        Text("\(page + 1)").font(.system(size: 10.5, weight: current ? .bold : .regular))
                            .foregroundStyle(current ? blue : .secondary)
                    }
                }
                .frame(maxWidth: .infinity, minHeight: height, alignment: .leading).contentShape(Rectangle())
            }.buttonStyle(.plain).disabled(row.item.pageIndex == nil)
                .accessibilityLabel(row.item.title)
                .accessibilityValue(sectionDescription(range: range, count: count))
                .accessibilityAddTraits(current ? .isSelected : [])
        }
        .padding(.leading, CGFloat(min(row.depth, 6)) * 14)
        .padding(.horizontal, 10)
        #if os(macOS)
        .padding(.vertical, 5)
        #endif
        .background(current ? blue.opacity(0.10) : (hoveredItemID == row.id ? Color.primary.opacity(0.04) : .clear),
                    in: RoundedRectangle(cornerRadius: 5))
        .onHover { hovering in
            if hovering { hoveredItemID = row.id } else if hoveredItemID == row.id { hoveredItemID = nil }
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
