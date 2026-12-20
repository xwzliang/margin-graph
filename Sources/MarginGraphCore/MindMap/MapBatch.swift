import Foundation

enum MapBatch {
    case color(Int), tag(String), deck(UUID?, String), group(String)
    case distill(String, String)
    case link(CardLink?, CardLink)

    var name: String {
        switch self {
        case .color: "Recolor Cards"
        case .tag: "Tag Cards"
        case .deck: "Add Cards to Deck"
        case .group: "Group Cards"
        case .distill: "Distill Selection"
        case .link: "Edit Cross-Link"
        }
    }

    static func sources(_ cards: [NoteCard]) -> String {
        cards.map {
            let heading = NoteTextLinks.displayText($0.heading).split(whereSeparator: \.isNewline).joined(separator: " ")
            return "- " + ZettelLinkSyntax.cardLink(id: $0.id, label: String(heading.prefix(100))
                .replacingOccurrences(of: "[", with: "（").replacingOccurrences(of: "]", with: "）"))
        }.joined(separator: "\n")
    }
}

/// One operation is one entry in the reader's history. Share row checks
/// with Notes so deck memberships and schedules survive an undo exactly.
public struct MapBatchChange: Sendable {
    var rows: ZettelChange
    let first: UUID
    var createdDeck: CardDeck?
    var link: (before: CardLink?, after: CardLink)?
    public var name: String { rows.name }

    public func replay(in db: Database, forward: Bool) throws {
        try db.transaction(immediate: true) {
            if let link {
                let expected = forward ? link.before : link.after
                let target = forward ? link.after : link.before
                let topic = link.after.topicId
                guard try db.linksForTopic(id: topic).first(where: { $0.id == link.after.id }) == expected,
                      try db.getCard(id: link.after.sourceCardId)?.topicId == topic,
                      try db.getCard(id: link.after.targetCardId)?.topicId == topic else { throw ZettelChange.conflict }
                if expected != nil { try db.deleteLink(id: link.after.id) }
                if let target { try db.restoreLink(target) }
                return
            }
            if forward, let deck = createdDeck {
                guard try db.getDeck(id: deck.id) == nil else { throw ZettelChange.conflict }
                _ = try db.createDeck(id: deck.id, title: deck.title)
            }
            try rows.replayInTransaction(in: db, forward: forward)
            if !forward, let deck = createdDeck {
                guard try db.getDeck(id: deck.id)?.title == deck.title,
                      try db.reviewDeckMembers(deck.id).isEmpty else { throw ZettelChange.conflict }
                try db.deleteDeck(id: deck.id)
            }
        }
    }
}

extension Database {
    func mapBatch(_ action: MapBatch, cards: [NoteCard], layer: UUID?) throws -> MapBatchChange {
        try transaction(immediate: true) {
            let ids = Set(cards.map(\.id))
            guard let first = cards.first, ids.count == cards.count else { throw ZettelChange.conflict }
            let topic = first.topicId
            for card in cards {
                guard card.topicId == topic, !MindMapLayers.isAnchor(card),
                      try getCard(id: card.id) == card else { throw ZettelChange.conflict }
            }
            var change = MapBatchChange(rows: ZettelChange(name: action.name), first: first.id)
            let now = Date()
            func edit(_ original: NoteCard, _ update: (inout NoteCard) throws -> Void) throws {
                var entry = ZettelChange(name: action.name)
                entry.before.card = try .init(original, in: self)
                var card = original
                try update(&card)
                if card != original {
                    card.updatedAt = now
                    try updateCard(card)
                }
                guard let stored = try getCard(id: card.id) else { throw ZettelChange.conflict }
                entry.after.card = try .init(stored, in: self)
                if entry.after.card != entry.before.card { change.rows.steps.append(entry) }
            }
            switch action {
            case .color(let color):
                for card in cards { try edit(card) { $0.colorIndex = color } }
            case .tag(let value):
                let tags = value.split { $0 == "," || $0.isWhitespace }.map { VaultTag.clean(String($0)) }
                for card in cards { try edit(card) { $0.tags = NoteBatch.tags($0.tags, changing: tags, remove: false) } }
            case .deck(let existing, let title):
                let deck: UUID
                if let existing {
                    guard try getDeck(id: existing) != nil else { throw ZettelChange.conflict }
                    deck = existing
                } else {
                    let name = title.trimmingCharacters(in: .whitespacesAndNewlines)
                    guard !name.isEmpty else { throw DatabaseError.open("Enter a deck name.") }
                    let created = try createDeck(title: name)
                    change.createdDeck = created
                    deck = created.id
                }
                for card in cards { try edit(card) { try addCardsToDeck(cardIds: [$0.id], deckId: deck) } }
            case .group(let title):
                let notebook = NoteCard.filterMarginNoteDocumentRootCard(from: try cardsForTopic(id: topic))
                let projected = MindMapLayers.cards(in: layer, all: notebook)
                let visible = Set(projected.map(\.id))
                guard ids.isSubset(of: visible) else { throw ZettelChange.conflict }
                // Keep selected descendants inside their existing subtrees.
                let groups = OutlineHierarchy.group(projected)
                var roots: [NoteCard] = []
                var pending = groups[nil] ?? []
                while let node = pending.popLast() {
                    if ids.contains(node.id) { roots.append(node) }
                    else { pending.append(contentsOf: groups[node.id] ?? []) }
                }
                let rootIDs = Set(roots.map(\.id))
                let parents = Set(roots.map(\.groupNoteId))
                let parent = parents.count == 1 ? roots.first?.groupNoteId : nil
                var group = NoteCard(topicId: topic, title: title.trimmingCharacters(in: .whitespacesAndNewlines),
                                     groupNoteId: parent.flatMap { visible.contains($0) ? $0 : nil })
                // Mark a user-created title-only parent as ordered so even
                // grouping the entire notebook cannot turn it into an import root.
                group.mapOrder = roots.compactMap(\.mapOrder).min() ?? 0
                try group.validateEditedTitle()
                try insertCard(group)
                guard let saved = try getCard(id: group.id) else { throw ZettelChange.conflict }
                var creation = ZettelChange(name: action.name)
                creation.after.card = try .init(saved, in: self)
                creation.deletion = try .init(saved, in: self)
                change.rows.steps.append(creation)
                if let layer, group.groupNoteId == nil {
                    guard let anchor = notebook.first(where: { $0.id == layer }), MindMapLayers.isAnchor(anchor)
                    else { throw ZettelChange.conflict }
                    try edit(anchor) { card in
                        let index = card.mindLinks.firstIndex(where: rootIDs.contains) ?? card.mindLinks.endIndex
                        card.mindLinks.removeAll(where: rootIDs.contains)
                        card.mindLinks.insert(group.id, at: index)
                    }
                }
                for card in cards where rootIDs.contains(card.id) {
                    try edit(card) {
                        $0.groupNoteId = group.id
                        $0.mapOrder = nil
                        $0.mindPos = nil
                    }
                }
            case .distill(let title, let body):
                let tags = NoteBatch.tags([], changing: cards.flatMap(\.tags), remove: false)
                let text = [body.trimmingCharacters(in: .whitespacesAndNewlines), MapBatch.sources(cards)]
                    .filter { !$0.isEmpty }.joined(separator: "\n\n")
                let note = ZettelNote(kind: .permanent, title: title, body: text, tags: tags)
                try writeZettelNote(note, validate: true)
                guard let saved = try getZettelNote(id: note.id) else { throw ZettelChange.conflict }
                change.rows.after.notes = [saved]
            case .link(let old, let new):
                guard cards.count == 2, new.topicId == topic, ids == [new.sourceCardId, new.targetCardId],
                      old.map({ $0.id == new.id && $0.topicId == topic && ids == [$0.sourceCardId, $0.targetCardId] }) ?? true,
                      try linksForTopic(id: topic).first(where: { $0.id == new.id }) == old
                else { throw ZettelChange.conflict }
                if old != nil { try deleteLink(id: new.id) }
                try restoreLink(new)
                change.link = (old, new)
            }
            return change
        }
    }
}
