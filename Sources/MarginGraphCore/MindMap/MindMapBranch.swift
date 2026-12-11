import Foundation

public enum MindMapBranch {
    /// Use the same insertion time and paper position for keyboard and toolbar branches.
    public static func makeCard(relativeTo source: NoteCard, child: Bool, cards: [NoteCard]) -> NoteCard {
        let parent = child ? source.id : source.groupNoteId
        let siblings = cards.filter { $0.groupNoteId == parent }.sorted(by: TreeLayout.cardOrder)
        var card = NoteCard(topicId: source.topicId, bookMD5: source.bookMD5, groupNoteId: parent,
                            startPage: source.startPage, colorIndex: source.colorIndex)
        // A manually reordered sibling has an explicit rank. An unranked card
        // would sort after every ranked sibling regardless of its timestamp.
        if !child { card.mapOrder = source.mapOrder }
        if !child, let index = siblings.firstIndex(where: { $0.id == source.id }), index + 1 < siblings.count {
            let next = siblings[index + 1]
            if let p = source.mindPos, let q = next.mindPos {
                card.mindPos = CGPoint(x: p.x, y: (p.y + q.y) / 2)
            }
            let interval = next.mapOrder == source.mapOrder ? next.createdAt.timeIntervalSince(source.createdAt) / 2 : 1
            card.createdAt = source.createdAt.addingTimeInterval(interval)
        } else if let previous = child ? siblings.last : source {
            if let p = previous.mindPos {
                let height = TreeLayout.estimatedCardHeight(for: previous, width: 220)
                card.mindPos = CGPoint(x: p.x, y: p.y + height + 56)
            }
            card.createdAt = previous.createdAt.addingTimeInterval(1)
        } else {
            if let p = source.mindPos { card.mindPos = CGPoint(x: p.x + 260, y: p.y) }
            card.createdAt = source.createdAt.addingTimeInterval(1)
        }
        return card
    }
}
