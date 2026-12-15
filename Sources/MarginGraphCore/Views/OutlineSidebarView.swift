import SwiftUI
#if os(macOS)
import AppKit
#else
import UIKit
#endif

public struct OutlineFilter {
    public var query = "" {
        didSet { if query != oldValue { expandedOnMap.removeAll() } }
    }
    public var color: Int? {
        didSet { if color != oldValue { expandedOnMap.removeAll() } }
    }
    public private(set) var expandedOnMap = Set<UUID>()
    public init() {}

    // Searching alone leaves the map untouched. Choosing a row temporarily
    // opens its path in the owning map, which may include inferred parents.
    public mutating func revealOnMap(_ id: UUID, in layer: [NoteCard]) {
        expandedOnMap = OutlineHierarchy.foldedAncestors(of: id, in: layer)
    }

    public mutating func closeMapPath() { expandedOnMap.removeAll() }

    public mutating func collapseOnMap(_ id: UUID) -> Bool {
        expandedOnMap.remove(id) != nil
    }

    func rows(in cards: [NoteCard], layer: UUID? = nil) -> [OutlineRowModel] {
        let groups = OutlineHierarchy.group(cards)
        let term = query.trimmingCharacters(in: .whitespacesAndNewlines)
        let filtering = !term.isEmpty || color != nil
        var matches = Set<UUID>()
        var ancestors = Set<UUID>()
        if filtering {
            let tag = term.hasPrefix("#") ? String(term.dropFirst()) : nil
            var parents = [UUID: UUID]()
            for (parent, children) in groups {
                for child in children {
                    parents[child.id] = parent
                    guard color == nil || color == child.colorIndex else { continue }
                    if let tag {
                        if child.tags.contains(where: { tag.isEmpty || $0.localizedCaseInsensitiveContains(tag) }) {
                            matches.insert(child.id)
                        }
                    } else if MindMapSearchMatcher.matches(card: child, query: term) {
                        matches.insert(child.id)
                    }
                }
            }
            for id in matches {
                var next = parents[id]
                while let parent = next, ancestors.insert(parent).inserted { next = parents[parent] }
            }
        }

        // A matching descendant temporarily opens the path through folded
        // parents. Do not persist those folds or expand the adjacent map.
        var result: [OutlineRowModel] = []
        var pending = (groups[nil] ?? []).reversed().map { ($0, 0, false) }
        while let (card, depth, matchedBranch) = pending.popLast() {
            let matched = matchedBranch || matches.contains(card.id)
            let required = ancestors.contains(card.id)
            guard !filtering || matched || required else { continue }
            let children = groups[card.id] ?? []
            // Text search includes a matching branch's contents. A color
            // filter limits results to that color and the paths to its hits.
            let showBranch = !filtering || (matched && color == nil)
            result.append(OutlineRowModel(card: card, depth: depth,
                hasChildren: !children.isEmpty && (showBranch || required), requiredForSearch: required))
            if required || !card.isFolded {
                for child in children.reversed() { pending.append((child, depth + 1, showBranch)) }
            }
        }
        // Keep commands tied to the adjacent displayed sibling. Filtering out
        // a row must never cause an indent under an invisible parent.
        let indices = Dictionary(uniqueKeysWithValues: result.indices.map { (result[$0].card.id, $0) })
        for (parent, peers) in groups {
            guard let last = peers.last else { continue }
            for (offset, card) in peers.enumerated() {
                guard let index = indices[card.id], !MindMapLayers.isAnchor(card) else { continue }
                if let parent, let above = indices[parent] {
                    result[index].canOutdent = !MindMapLayers.isAnchor(result[above].card)
                }
                if offset > 0, indices[peers[offset - 1].id] != nil,
                   !MindMapLayers.isAnchor(peers[offset - 1]) {
                    result[index].previousID = peers[offset - 1].id
                }
                result[index].canMoveToEnd = card.id != last.id && indices[last.id] != nil
            }
        }
        if !result.isEmpty, cards.contains(where: MindMapLayers.isAnchor) {
            let notebook = MindMapLayers.Index(cards)
            // Only offer moves that agree with the owning map's projection.
            // A linked card can belong to multiple maps. Prefer the active one.
            var remaining = indices
            func restrictMoves(to owner: UUID?) {
                for (parent, peers) in OutlineHierarchy.group(notebook.cards(in: owner)) {
                    guard let last = peers.last else { continue }
                    for (offset, card) in peers.enumerated() {
                        guard let index = remaining.removeValue(forKey: card.id),
                              !MindMapLayers.isAnchor(card) else { continue }
                        let sameParent = parent == result[index].card.groupNoteId
                        if !sameParent { result[index].canOutdent = false }
                        if !sameParent || offset == 0 || peers[offset - 1].id != result[index].previousID {
                            result[index].previousID = nil
                        }
                        result[index].canMoveToEnd = sameParent && card.id != last.id && indices[last.id] != nil
                    }
                }
            }
            if let layer { restrictMoves(to: layer) }
            for anchor in notebook.anchors where anchor.id != layer && !remaining.isEmpty {
                restrictMoves(to: anchor.id)
            }
            if !remaining.isEmpty { restrictMoves(to: nil) }
        }
        return result
    }
}

struct OutlineRowModel {
    var card: NoteCard
    var depth: Int
    var hasChildren: Bool
    var requiredForSearch: Bool
    var previousID: UUID?
    var canOutdent = false
    var canMoveToEnd = false
}

struct OutlinePane<Content: View>: View {
    @Binding var filter: OutlineFilter
    var fieldID = "Search notes or #tag"
    let rows: [OutlineRowModel]
    let selectedCardID: UUID?
    @ViewBuilder var content: (OutlineRowModel) -> Content
    @Environment(\.colorScheme) private var scheme
    @State private var showingColors = false
    @FocusState private var searching: Bool

    private var colorName: String {
        if let index = filter.color, MapCardToolbar.colorNames.indices.contains(index) {
            return MapCardToolbar.colorNames[index]
        }
        return "All Colors"
    }

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 0) {
                HStack {
                    Image(systemName: "magnifyingglass")
                        .font(.system(size: 11))
                        .foregroundStyle(.secondary)
                    TextField("Search notes or #tag", text: $filter.query)
                        .accessibilityIdentifier(fieldID)
                        .focused($searching)
                        .textFieldStyle(.plain)
                        .font(.system(size: 12))
                        #if os(iOS)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                        #endif
                }
                .padding(.horizontal, 8)
                .padding(.vertical, 5)
                .background(scheme == .dark ? Color(white: 0.17) : Color.white, in: RoundedRectangle(cornerRadius: 5))
                .overlay(RoundedRectangle(cornerRadius: 5).stroke(Color(red: 0.85, green: 0.82, blue: 0.77), lineWidth: 0.8))
                .frame(maxHeight: .infinity)
                .contentShape(Rectangle())
                .onTapGesture { searching = true }

                Button {
                    searching = false
                    showingColors.toggle()
                } label: {
                    Image(systemName: filter.color == nil ? "line.3.horizontal.decrease.circle" : "paintpalette.fill")
                        .font(.system(size: 14))
                        .foregroundStyle(filter.color == nil ? Color.secondary : Color.primary)
                        .overlay(alignment: .bottomTrailing) {
                            if let color = filter.color {
                                Circle().fill(MarginNoteTheme.cardColors(for: color).accent)
                                    .overlay(Circle().stroke(.primary.opacity(0.35), lineWidth: 0.5))
                                    .frame(width: 9, height: 9).offset(x: 4, y: 3)
                            }
                        }
                        .frame(width: 44, height: 44).contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Filter outline by color")
                .accessibilityValue(colorName)
            }
            .padding(.leading, 10)
            .frame(height: MarginNoteTheme.topToolbarHeight)
            .background(Color(white: scheme == .dark ? 0.13 : 0.97))
            .overlay(alignment: .bottom) { Rectangle().fill(MarginNoteTheme.separatorColor).frame(height: 0.5) }

            ScrollViewReader { proxy in
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 1) {
                        ForEach(rows, id: \.card.id) { row in content(row) }
                    }
                    .padding(.vertical, 4)
                }
                // A compact Outline can first appear after the selection.
                // Scroll only as far as necessary and leave hidden rows alone.
                .onChange(of: selectedCardID, initial: true) { _, id in
                    guard let id, rows.contains(where: { $0.card.id == id }) else { return }
                    proxy.scrollTo(id)
                }
            }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .accessibilityHidden(showingColors)
                .overlay {
                    if showingColors {
                        GeometryReader { proxy in
                            Color.clear.contentShape(Rectangle()).onTapGesture { showingColors = false }
                            colorPicker
                                .frame(width: min(192, max(0, proxy.size.width - 12)),
                                       height: min(236, max(0, proxy.size.height - 12)))
                                .background {
                                    RoundedRectangle(cornerRadius: 10).fill(.regularMaterial)
                                        .shadow(color: .black.opacity(0.18), radius: 4, y: 2)
                                }
                                .padding(6)
                                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topTrailing)
                        }
                        .clipped()
                    }
                }
        }
        .background(scheme == .dark ? Color(white: 0.10) : MarginNoteTheme.shelfBackground)
        .onChange(of: searching) { _, focused in if focused { showingColors = false } }
    }

    private var colorPicker: some View {
        ScrollView {
            VStack(spacing: 0) {
                Button { choose(nil) } label: {
                    HStack {
                        Text("All Colors")
                        Spacer()
                        if filter.color == nil { Image(systemName: "checkmark") }
                    }.padding(.horizontal, 8).frame(minHeight: 44).contentShape(Rectangle())
                }
                .accessibilityLabel("All Colors")
                LazyVGrid(columns: [GridItem(.adaptive(minimum: 44), spacing: 0)], spacing: 0) {
                    ForEach(MapCardToolbar.colorNames.indices, id: \.self) { index in
                        Button { choose(index) } label: {
                            Circle().fill(MarginNoteTheme.cardColors(for: index).accent)
                                .frame(width: 23, height: 23)
                                .overlay {
                                    if filter.color == index {
                                        Image(systemName: "checkmark").font(.system(size: 12, weight: .bold)).foregroundStyle(.black)
                                    }
                                }
                                .frame(width: 44, height: 44).contentShape(Rectangle())
                        }
                        .accessibilityLabel("Filter " + MapCardToolbar.colorNames[index])
                        .accessibilityAddTraits(filter.color == index ? .isSelected : [])
                    }
                }
            }.buttonStyle(.plain).padding(8)
        }.scrollBounceBehavior(.basedOnSize)
    }

    private func choose(_ index: Int?) {
        filter.color = index
        showingColors = false
    }
}

public struct OutlineSidebarView: View {
    public var cards: [NoteCard]
    public var selectedCardID: UUID?
    public var onSelect: (NoteCard) -> Void
    public var onToggleFold: (UUID, Bool) -> Void
    public var onMove: (UUID, OutlineMove) -> Void
    public var onDelete: (UUID) -> Void

    @State private var localFilter = OutlineFilter()
    private var suppliedFilter: Binding<OutlineFilter>?
    private var filter: Binding<OutlineFilter> { suppliedFilter ?? $localFilter }

    public init(
        cards: [NoteCard],
        selectedCardID: UUID?,
        filter: Binding<OutlineFilter>? = nil,
        onSelect: @escaping (NoteCard) -> Void,
        onToggleFold: @escaping (UUID, Bool) -> Void,
        onMove: @escaping (UUID, OutlineMove) -> Void,
        onDelete: @escaping (UUID) -> Void
    ) {
        self.suppliedFilter = filter
        self.cards = cards
        self.selectedCardID = selectedCardID
        self.onSelect = onSelect
        self.onToggleFold = onToggleFold
        self.onMove = onMove
        self.onDelete = onDelete
    }

    public var body: some View {
        OutlinePane(filter: filter, rows: filter.wrappedValue.rows(in: cards), selectedCardID: selectedCardID) { row in
            OutlineRow(
                row: row,
                isSelected: selectedCardID == row.card.id,
                onSelect: { onSelect(row.card) },
                onToggleFold: { onToggleFold(row.card.id, !row.card.isFolded) }
            )
            .contextMenu {
                OutlineRowMenu(row: row, onMove: onMove, onDelete: onDelete)
            }
        }
        .frame(minWidth: 220)
    }
}

struct OutlineRowMenu: View {
    let row: OutlineRowModel
    let onMove: ((UUID, OutlineMove) -> Void)?
    let onDelete: ((UUID) -> Void)?

    var body: some View {
        let id = row.card.id
        if let onMove {
            if let previous = row.previousID {
                Button("Indent under Previous") { onMove(id, .indent(previous)) }
                    .keyboardShortcut(.tab, modifiers: [])
            }
            if row.canOutdent {
                Button("Outdent") { onMove(id, .outdent) }
                    .keyboardShortcut(.tab, modifiers: [.shift])
            }
            Divider()
            if let previous = row.previousID {
                Button("Move Before Previous") { onMove(id, .before(previous)) }
            }
            if row.canMoveToEnd {
                Button("Move to End") { onMove(id, .end) }
            }
        }
        #if os(macOS)
        Button("Copy Deep Link") {
            NSPasteboard.general.clearContents()
            NSPasteboard.general.setString(row.card.deepLinkURL.absoluteString, forType: .string)
        }
        #else
        MapCardCopyActions(card: row.card)
        CopyDeepLink(url: row.card.deepLinkURL)
        #endif
        if let onDelete, !MindMapLayers.isAnchor(row.card) {
            Divider()
            Button("Delete", role: .destructive) { onDelete(id) }
        }
    }
}

struct OutlineRowMarker: View {
    let row: OutlineRowModel
    let onToggleFold: () -> Void

    #if os(iOS)
    private let foldWidth: CGFloat = 44
    #else
    private let foldWidth: CGFloat = 16
    #endif

    var body: some View {
        let collapsed = row.card.isFolded && !row.requiredForSearch
        HStack(spacing: 5) {
            if row.hasChildren {
                Button(action: onToggleFold) {
                    Image(systemName: collapsed ? "chevron.right" : "chevron.down")
                        .font(.system(size: 9, weight: .bold))
                        .foregroundStyle(.secondary)
                        .frame(width: foldWidth, height: foldWidth)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .disabled(row.requiredForSearch)
                .accessibilityLabel(collapsed ? "Expand" : "Collapse")
            } else {
                Color.clear.frame(width: foldWidth, height: foldWidth)
            }
            Circle().fill(MarginNoteTheme.cardColors(for: row.card.colorIndex).accent)
                .frame(width: 7, height: 7)
        }
        .padding(.leading, CGFloat(min(row.depth, 6)) * 14 + 5)
    }
}

private struct OutlineRow: View {
    let row: OutlineRowModel
    var isSelected: Bool
    var onSelect: () -> Void
    var onToggleFold: () -> Void
    private var card: NoteCard { row.card }

    private var title: String {
        NoteTextLinks.displayText(card.title.isEmpty ? (card.highlightText.isEmpty ? "Note" : card.highlightText) : card.title)
    }

    var body: some View {
        HStack(spacing: 5) {
            OutlineRowMarker(row: row, onToggleFold: onToggleFold)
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
        #if os(iOS)
        .frame(minHeight: 44)
        #else
        .padding(.vertical, 5)
        #endif
        .background(isSelected ? Color(red: 0.18, green: 0.65, blue: 0.65).opacity(0.18) : Color.clear)
        .contentShape(Rectangle())
        .onTapGesture(perform: onSelect)
        .accessibilityElement(children: .contain)
        .accessibilityLabel(title)
        .accessibilityAddTraits(isSelected ? [.isButton, .isSelected] : .isButton)
        .accessibilityAction { onSelect() }
    }
}
