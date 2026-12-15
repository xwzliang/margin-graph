import Foundation

enum OutlineHierarchy {
    /// Follow the same repaired edges used by both the tree and the outline.
    static func foldedAncestors(of target: UUID, in cards: [NoteCard]) -> Set<UUID> {
        guard cards.contains(where: \.isFolded) else { return [] }
        var parents: [UUID: UUID] = [:]
        for (parent, children) in group(cards) {
            guard let parent else { continue }
            for child in children { parents[child.id] = parent }
        }
        var ancestors = Set<UUID>()
        var cursor = target
        while let parent = parents[cursor], ancestors.insert(parent).inserted { cursor = parent }
        return Set(cards.lazy.filter { $0.isFolded && ancestors.contains($0.id) }.map(\.id))
    }

    static func expanding(_ parents: Set<UUID>, in cards: [NoteCard]) -> [NoteCard] {
        guard !parents.isEmpty else { return cards }
        return cards.map { card in
            guard parents.contains(card.id) else { return card }
            var displayed = card
            displayed.isFolded = false
            return displayed
        }
    }

    static func group(_ cards: [NoteCard]) -> [UUID?: [NoteCard]] {
        var ids = Set<UUID>()
        let ordered = cards.filter { ids.insert($0.id).inserted }.sorted(by: cardOrder)
        var parents: [UUID: UUID] = [:]
        for card in ordered {
            if let parent = card.groupNoteId, ids.contains(parent) {
                parents[card.id] = parent
            }
        }

        breakCycles(in: &parents, ids: ordered.map(\.id))
        return Dictionary(grouping: ordered, by: { parents[$0.id] })
    }

    static func breakCycles(in parents: inout [UUID: UUID], ids: [UUID], inferred: Set<UUID> = []) {
        // A parent chain can end at a root or enter a cycle. Break one edge
        // inside each cycle so attached branches retain their real parent.
        var resolved = Set<UUID>()
        for startID in ids where !resolved.contains(startID) {
            var path: [UUID] = []
            var positions: [UUID: Int] = [:]
            var next: UUID? = startID
            while let id = next, !resolved.contains(id) {
                if let start = positions[id] {
                    // Prefer dropping a display-only edge to displacing a stored parent.
                    let root = path[start...].min {
                        if inferred.contains($0) != inferred.contains($1) { return inferred.contains($0) }
                        return $0.uuidString < $1.uuidString
                    }!
                    parents.removeValue(forKey: root)
                    break
                }
                positions[id] = path.count
                path.append(id)
                next = parents[id]
            }
            resolved.formUnion(path)
        }
    }

    nonisolated static func cardOrder(_ lhs: NoteCard, _ rhs: NoteCard) -> Bool {
        if lhs.mapOrder != rhs.mapOrder {
            return (lhs.mapOrder ?? .max) < (rhs.mapOrder ?? .max)
        }
        let ly = lhs.mindPos?.y ?? CGFloat(lhs.createdAt.timeIntervalSince1970)
        let ry = rhs.mindPos?.y ?? CGFloat(rhs.createdAt.timeIntervalSince1970)
        return ly == ry ? lhs.createdAt < rhs.createdAt : ly < ry
    }
}
