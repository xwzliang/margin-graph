import Foundation

/// MarginNote represents child maps as empty map-anchor notes with outgoing roots.
public enum MindMapLayers {
    public static func isAnchor(_ card: NoteCard) -> Bool {
        card.title.hasPrefix("Child Map ") && card.highlightText.isEmpty &&
            card.highlightPicHash == nil && !card.mindLinks.isEmpty
    }

    public static func anchors(in cards: [NoteCard]) -> [NoteCard] {
        cards.filter(isAnchor)
            .sorted { $0.title.localizedStandardCompare($1.title) == .orderedAscending }
    }

    /// Build once per notebook change. A card can be reachable from multiple maps.
    public struct Index: Sendable {
        public let anchors: [NoteCard]
        private let cards: [NoteCard]
        private let byID: [UUID: NoteCard]
        private let children: [UUID: [UUID]]
        private let owners: Set<UUID>

        public init(_ cards: [NoteCard]) {
            self.cards = cards
            anchors = MindMapLayers.anchors(in: cards)
            owners = Set(anchors.map(\.id))
            byID = Dictionary(uniqueKeysWithValues: cards.map { ($0.id, $0) })
            var groups: [UUID: [UUID]] = [:]
            for card in cards {
                if let parent = card.groupNoteId { groups[parent, default: []].append(card.id) }
            }
            children = groups
        }

        public func members(of anchor: NoteCard) -> Set<UUID> {
            var found = Set<UUID>()
            var pending = anchor.mindLinks
            while let id = pending.popLast() {
                guard !owners.contains(id), let card = byID[id], card.topicId == anchor.topicId,
                      found.insert(id).inserted else { continue }
                pending.append(contentsOf: card.mindLinks)
                pending.append(contentsOf: children[id] ?? [])
            }
            return found
        }

        public func layer(for id: UUID, preferring current: UUID? = nil) -> UUID? {
            if let current, owners.contains(current), let anchor = byID[current],
               members(of: anchor).contains(id) { return current }
            return anchors.first { members(of: $0).contains(id) }?.id
        }

        public func cards(in layer: UUID?) -> [NoteCard] {
            guard let layer, owners.contains(layer), let anchor = byID[layer] else {
                if anchors.isEmpty { return cards }
                let nested = anchors.reduce(into: Set<UUID>()) { $0.formUnion(members(of: $1)) }
                return cards.compactMap { card in
                    guard !nested.contains(card.id) else { return nil }
                    var visible = card
                    if let parent = card.groupNoteId, nested.contains(parent) { visible.groupNoteId = nil }
                    return visible
                }
            }
            let ids = members(of: anchor)
            // Imported ordered links supply display parents only. Follow explicit
            // children too, so a branch can alternate between both encodings.
            var parents: [UUID: UUID] = [:]
            var visited = Set(anchor.mindLinks)
            var queue = anchor.mindLinks
            var cursor = 0
            while cursor < queue.count {
                let id = queue[cursor]; cursor += 1
                guard ids.contains(id), let card = byID[id] else { continue }
                for child in card.mindLinks + (children[id] ?? [])
                    where ids.contains(child) && visited.insert(child).inserted {
                    parents[child] = id
                    queue.append(child)
                }
            }
            let selected = cards.filter { ids.contains($0.id) }
            var inferred = Set(parents.keys)
            for card in selected {
                if let parent = card.groupNoteId, ids.contains(parent) {
                    parents[card.id] = parent
                    inferred.remove(card.id)
                }
            }
            OutlineHierarchy.breakCycles(in: &parents, ids: selected.map(\.id), inferred: inferred)
            return selected.map { card in
                var projected = card
                projected.groupNoteId = parents[card.id]
                return projected
            }
        }
    }

    public static func members(of anchor: NoteCard, cards: [NoteCard]) -> Set<UUID> {
        Index(cards).members(of: anchor)
    }

    public static func layer(for cardID: UUID, cards: [NoteCard]) -> UUID? {
        Index(cards).layer(for: cardID)
    }

    public static func cards(in layer: UUID?, all cards: [NoteCard]) -> [NoteCard] {
        Index(cards).cards(in: layer)
    }
}
