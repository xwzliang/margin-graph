import SwiftUI

/// A projection of a single map layer. Never persist these temporary
/// positions, fold flags or parents through the card editor.
struct MapFocus {
    let path: [NoteCard]
    let cards: [NoteCard]

    init?(_ id: UUID?, in layer: [NoteCard], folded: Set<UUID> = []) {
        guard let id, layer.contains(where: { $0.id == id }) else { return nil }
        let groups = OutlineHierarchy.group(layer)
        let byID = Dictionary(uniqueKeysWithValues: layer.map { ($0.id, $0) })
        var parent: [UUID: UUID] = [:]
        for (key, children) in groups {
            for child in children { parent[child.id] = key }
        }
        var trail: [NoteCard] = []
        var next: UUID? = id
        while let key = next, let card = byID[key] {
            trail.append(card)
            next = parent[key]
        }
        path = trail.reversed()
        var included = Set<UUID>()
        var pending = [id]
        while let current = pending.popLast(), included.insert(current).inserted {
            pending.append(contentsOf: (groups[current] ?? []).map(\.id))
        }
        cards = layer.compactMap { original in
            guard included.contains(original.id) else { return nil }
            var card = original
            card.groupNoteId = card.id == id ? nil : parent[card.id]
            card.isFolded = folded.contains(card.id)
            card.mindPos = nil
            return card
        }
    }
}

struct MapBreadcrumbs: View {
    let path: [NoteCard]
    let focus: (UUID?) -> Void

    var body: some View {
        HStack(spacing: 6) {
            Button("Notebook") { focus(nil) }
                .accessibilityIdentifier("map.focus.return")
                .layoutPriority(1)
            if path.count > 1 {
                chevron
                let parent = path[path.count - 2]
                Button(NoteTextLinks.displayText(parent.heading)) { focus(parent.id) }
                    .accessibilityIdentifier("map.focus.parent")
            }
            chevron
            Text(NoteTextLinks.displayText(path.last?.heading ?? ""))
                .foregroundStyle(.primary).fontWeight(.semibold)
        }
        .lineLimit(1).font(.callout)
        .buttonStyle(.plain).foregroundStyle(MarginNoteTheme.Toolbar.selection)
        .padding(.horizontal, 12)
        #if os(iOS)
        .frame(minHeight: 44)
        #else
        .frame(minHeight: 30)
        #endif
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 10))
        .padding(.horizontal, 12)
        .accessibilityAction(.escape) { focus(nil) }
    }

    private var chevron: some View {
        Image(systemName: "chevron.right").font(.caption2).foregroundStyle(.secondary).accessibilityHidden(true)
    }
}
