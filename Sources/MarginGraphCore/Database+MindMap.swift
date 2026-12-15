import Foundation
import CoreGraphics
import SQLite3

public extension Database {
    func reparentCard(id: UUID, to parentID: UUID?) throws {
        guard var card = try getCard(id: id) else { return }
        if let parentID {
            guard parentID != id,
                  let parent = try getCard(id: parentID),
                  parent.topicId == card.topicId else { return }
            var cursor: UUID? = parent.groupNoteId
            var seen: Set<UUID> = [id]
            while let current = cursor {
                guard seen.insert(current).inserted else { return }
                cursor = try getCard(id: current)?.groupNoteId
            }
        }
        card.mapOrder = nil
        card.groupNoteId = parentID
        card.mindPos = nil
        card.updatedAt = Date()
        try updateCard(card)
    }

    func setCardFolded(id: UUID, folded: Bool) throws {
        guard var card = try getCard(id: id) else { return }
        card.isFolded = folded
        card.updatedAt = Date()
        try updateCard(card)
    }

    func moveCard(id: UUID, to position: CGPoint) throws {
        guard var card = try getCard(id: id) else { return }
        card.mindPos = position
        card.updatedAt = Date()
        try updateCard(card)
    }

    func updateCardPositions(_ updates: [(id: UUID, position: CGPoint)]) throws {
        guard !updates.isEmpty else { return }
        try execute("BEGIN TRANSACTION;")
        do {
            try withStatement("UPDATE cards SET mind_x = ?, mind_y = ?, updated_at = ? WHERE id = ?") { stmt in
                let now = Date().timeIntervalSince1970
                for update in updates {
                    sqlite3_reset(stmt)
                    sqlite3_clear_bindings(stmt)
                    bind(Double(update.position.x), to: 1, in: stmt)
                    bind(Double(update.position.y), to: 2, in: stmt)
                    bind(now, to: 3, in: stmt)
                    bind(update.id.uuidString, to: 4, in: stmt)
                    try requireDone(stmt)
                }
            }
            try execute("COMMIT;")
        } catch {
            try? execute("ROLLBACK;")
            throw error
        }
    }

    func indentCard(id: UUID, under siblingID: UUID) throws {
        try reparentCard(id: id, to: siblingID)
    }

    func outdentCard(id: UUID) throws {
        guard let card = try getCard(id: id),
              let parentID = card.groupNoteId,
              let parent = try getCard(id: parentID) else { return }
        try reparentCard(id: id, to: parent.groupNoteId)
    }

    @discardableResult
    func reorderCard(id: UUID, before siblingID: UUID?) throws -> MapMove? {
        try transaction(immediate: true) {
            guard let card = try getCard(id: id) else { return nil }
            let stored = try cardsForTopic(id: card.topicId)
            let visible = NoteCard.filterMarginNoteDocumentRootCard(from: stored)
            guard let siblings = OutlineHierarchy.group(visible).values.first(where: { group in
                group.contains { $0.id == id }
            }) else { return nil }
            var ids = siblings.map(\.id).filter { $0 != id }
            if let siblingID {
                guard let index = ids.firstIndex(of: siblingID) else { return nil }
                ids.insert(id, at: index)
            } else { ids.append(id) }
            guard ids != siblings.map(\.id) else { return nil }
            let original = Dictionary(uniqueKeysWithValues: stored.map { ($0.id, MapPlacement($0)) })
            var next = original
            for (rank, child) in ids.enumerated() { next[child]?.order = rank }
            return try commitMapMove(topic: card.topicId, card: id, original: original, next: next)
        }
    }

    func setCardColor(id: UUID, colorIndex: Int) throws {
        guard var card = try getCard(id: id) else { return }
        card.colorIndex = colorIndex
        card.updatedAt = Date()
        try updateCard(card)
    }
}

// Compare only structural fields. A concurrent text edit must survive both
// a drop and its undo. Never write a projected child-map parent back wholesale.
struct MapPlacement: Equatable, Sendable {
    var parent: UUID?
    var position: CGPoint?
    var order: Int?
    var folded: Bool
    var links: [UUID]

    init(_ card: NoteCard) {
        parent = card.groupNoteId
        position = card.mindPos
        order = card.mapOrder
        folded = card.isFolded
        links = card.mindLinks
    }

}

public struct MapMove: Sendable {
    let topic: UUID
    public let card: UUID
    let before: [UUID: MapPlacement]
    let after: [UUID: MapPlacement]
    public var reversed: MapMove { MapMove(topic: topic, card: card, before: after, after: before) }
}

public enum OutlineMove: Equatable, Sendable {
    case indent(UUID)
    case outdent
    case before(UUID)
    case end
}

extension Database {
    private static var changedMap: DatabaseError {
        .open("The map changed. Reopen the notebook before moving cards.")
    }

    public func applyMapMove(_ move: MapMove) throws {
        try transaction(immediate: true) { try writeMapMove(move) }
    }

    @discardableResult
    public func setMapPosition(_ point: CGPoint?, for card: NoteCard) throws -> MapMove? {
        try transaction(immediate: true) {
            guard let stored = try getCard(id: card.id), stored.topicId == card.topicId,
                  stored.mindPos == card.mindPos else { throw Self.changedMap }
            if let point, !(abs(point.x) <= 100_000 && abs(point.y) <= 100_000) {
                throw DatabaseError.open("Move the card closer to the map origin.")
            }
            // A child layer may display a parent inferred from links. Only
            // the stored placement belongs in the reversible change.
            let before = MapPlacement(stored)
            var after = before
            after.position = point
            return try commitMapMove(topic: stored.topicId, card: stored.id,
                                     original: [stored.id: before], next: [stored.id: after])
        }
    }

    private func writeMapMove(_ move: MapMove) throws {
        // A later move of an untouched ancestor can make an undo cyclic.
        for (id, placement) in move.after where placement.parent != move.before[id]?.parent {
            var seen: Set<UUID> = [id]
            var cursor = placement.parent
            while let parent = cursor {
                guard seen.insert(parent).inserted, let card = try getCard(id: parent),
                      card.topicId == move.topic else { throw Self.changedMap }
                if let updated = move.after[parent] { cursor = updated.parent }
                else { cursor = card.groupNoteId }
            }
        }
        // Write only graph columns. Re-encoding a whole imported card can
        // discard metadata that this version does not understand.
        try withStatement("""
            UPDATE cards SET group_note_id=?, mind_x=?, mind_y=?, map_order=?,
                             is_folded=?, mind_links=COALESCE(?, mind_links), updated_at=? WHERE id=?
            """) { statement in
            for (id, placement) in move.after {
                guard let card = try getCard(id: id), card.topicId == move.topic,
                      var expected = move.before[id] else { throw Self.changedMap }
                let keepFold = expected.folded == placement.folded
                if keepFold { expected.folded = card.isFolded }
                guard MapPlacement(card) == expected else { throw Self.changedMap }
                sqlite3_reset(statement)
                bind(placement.parent?.uuidString, to: 1, in: statement)
                bind(placement.position.map { Double($0.x) }, to: 2, in: statement)
                bind(placement.position.map { Double($0.y) }, to: 3, in: statement)
                bind(placement.order, to: 4, in: statement)
                bind((keepFold ? card.isFolded : placement.folded) ? 1 : 0, to: 5, in: statement)
                if placement.links == expected.links {
                    sqlite3_bind_null(statement, 6)
                } else {
                    let links = try JSONEncoder().encode(placement.links.map(\.uuidString))
                    bind(String(decoding: links, as: UTF8.self), to: 6, in: statement)
                }
                bind(Date().timeIntervalSince1970, to: 7, in: statement)
                bind(id.uuidString, to: 8, in: statement)
                try requireDone(statement)
            }
        }
    }

    private func commitMapMove(topic: UUID, card: UUID, original: [UUID: MapPlacement],
                               next: [UUID: MapPlacement]) throws -> MapMove? {
        let changes = next.filter { original[$0.key] != $0.value }
        guard !changes.isEmpty else { return nil }
        let move = MapMove(topic: topic, card: card, before: original.filter { changes[$0.key] != nil },
                           after: changes)
        try writeMapMove(move)
        return move
    }

    public func moveBranch(_ id: UUID, to drop: MapDrop, layer: UUID?, snapshot: [NoteCard],
                           frames: [UUID: CGRect]) throws -> MapMove? {
        try moveBranch(id, destination: .canvas(drop, frames), layer: layer, snapshot: snapshot)
    }

    public func moveOutlineBranch(_ id: UUID, _ move: OutlineMove, layer: UUID?, snapshot: [NoteCard]) throws -> MapMove? {
        try moveBranch(id, destination: .outline(move), layer: layer, snapshot: snapshot)
    }

    private enum BranchDestination {
        case canvas(MapDrop, [UUID: CGRect])
        case outline(OutlineMove)
    }

    private func moveBranch(_ id: UUID, destination: BranchDestination, layer: UUID?,
                            snapshot: [NoteCard]) throws -> MapMove? {
        try transaction(immediate: true) {
            guard let topic = snapshot.first(where: { $0.id == id })?.topicId else { throw Self.changedMap }
            let stored = try cardsForTopic(id: topic)
            let visible = NoteCard.filterMarginNoteDocumentRootCard(from: stored)
            func placements(_ cards: [NoteCard]) -> [UUID: MapPlacement] {
                Dictionary(uniqueKeysWithValues: cards.map { ($0.id, MapPlacement($0)) })
            }
            let original = placements(stored)
            guard placements(visible) == placements(snapshot),
                  layer == nil || visible.contains(where: { $0.id == layer && MindMapLayers.isAnchor($0) }) else { throw Self.changedMap }
            let projected = MindMapLayers.cards(in: layer, all: visible)
            let groups = OutlineHierarchy.group(projected)
            let rows = groups.flatMap { parent, children in
                children.map { child -> NoteCard in
                    var row = child
                    row.groupNoteId = parent
                    return row
                }
            }
            guard let source = rows.first(where: { $0.id == id }) else { throw Self.changedMap }
            var next = original
            var parent: UUID?
            var rootPlacement: (point: CGPoint, width: CGFloat, frames: [UUID: CGRect])?
            var sibling: (UUID, Bool)?
            switch destination {
            case .canvas(let drop, let frames):
                guard let frame = frames[id] else { throw Self.changedMap }
                let blocked = MindMapDragTargets(draggedID: id, cards: rows, frames: frames,
                                                 visible: Set(frames.keys)).excludedIDs
                switch drop {
                case .child(let target):
                    guard !blocked.contains(target), frames[target] != nil,
                          rows.contains(where: { $0.id == target }) else { return nil }
                    parent = target
                    next[target]?.folded = false
                case .beside(let target, let after):
                    guard !blocked.contains(target), let r = frames[target],
                          let neighbor = rows.first(where: { $0.id == target }) else { return nil }
                    parent = neighbor.groupNoteId
                    sibling = (target, after)
                    if parent == nil {
                        rootPlacement = (CGPoint(x: r.midX, y: after ? r.maxY : r.minY), frame.width, frames)
                    }
                case .root(let point):
                    rootPlacement = (point, frame.width, frames)
                }
            case .outline(let move):
                // Filtered rows can sit inside a folded map branch with no canvas frames.
                // Resolve the command entirely in the normalized sibling order.
                guard !MindMapLayers.isAnchor(source), let peers = groups[source.groupNoteId],
                      let index = peers.firstIndex(where: { $0.id == id }) else { return nil }
                parent = source.groupNoteId
                switch move {
                case .indent(let previous), .before(let previous):
                    guard index > 0, peers[index - 1].id == previous,
                          !MindMapLayers.isAnchor(peers[index - 1]) else { return nil }
                    if case .indent = move {
                        parent = previous
                        next[previous]?.folded = false
                    } else {
                        sibling = (previous, false)
                    }
                case .outdent:
                    guard let above = rows.first(where: { $0.id == source.groupNoteId }),
                          !MindMapLayers.isAnchor(above) else { return nil }
                    parent = above.groupNoteId
                    sibling = (above.id, true)
                case .end:
                    guard let last = peers.last, last.id != id else { return nil }
                    sibling = (last.id, true)
                }
            }

            if parent != source.groupNoteId {
                next[id]?.parent = parent
                next[id]?.position = nil
                next[id]?.order = nil
                if let layer {
                    // Pin detached roots in the active layer. An explicit parent
                    // wins over imported links, which may also be references.
                    if parent == nil {
                        if next[layer]?.links.contains(id) == false { next[layer]?.links.append(id) }
                    } else if let roots = next[layer]?.links, roots.contains(id), roots.count > 1 {
                        next[layer]?.links.removeAll { $0 == id }
                    }
                }
            }

            if let placement = rootPlacement {
                let updates = MindMapDragTargets.rootPositions(moving: source, center: placement.point,
                    width: placement.width, cards: rows, frames: placement.frames)
                for update in updates { next[update.id]?.position = update.position }
                let ordered = updates.sorted {
                    $0.position.x == $1.position.x ? $0.position.y < $1.position.y : $0.position.x < $1.position.x
                }
                for (rank, row) in ordered.enumerated() { next[row.id]?.order = rank }
            } else if let (target, after) = sibling {
                var peers = groups[parent] ?? []
                if case .canvas = destination { peers.sort(by: TreeLayout.cardOrder) }
                var ids = peers.map(\.id).filter { $0 != id }
                guard let index = ids.firstIndex(of: target) else { throw Self.changedMap }
                ids.insert(id, at: index + (after ? 1 : 0))
                for (rank, child) in ids.enumerated() { next[child]?.order = rank }
            }
            // A real title-only parent can become the ancestor of every card.
            // Mark that manually organized root so legacy wrapper detection
            // cannot hide it when the notebook reopens.
            if parent != nil {
                var root = parent
                var visited = Set<UUID>()
                while let current = root, visited.insert(current).inserted, let above = next[current]?.parent {
                    root = above
                }
                if let root, let card = visible.first(where: { $0.id == root }),
                   card.startPage == nil, card.highlightText.isEmpty, card.notesText.isEmpty,
                   next[root]?.order == nil,
                   !NoteCard.filterMarginNoteDocumentRootCard(from: stored.map { original in
                       var copy = original
                       copy.groupNoteId = next[copy.id]?.parent
                       return copy
                   }).contains(where: { $0.id == root }) {
                    let roots = (groups[nil] ?? []).filter { $0.id != id }.sorted(by: TreeLayout.cardOrder)
                    for (rank, row) in roots.enumerated() { next[row.id]?.order = rank }
                }
            }
            return try commitMapMove(topic: topic, card: id, original: original, next: next)
        }
    }
}
