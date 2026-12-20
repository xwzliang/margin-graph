import SwiftUI
import UniformTypeIdentifiers
import SQLite3

struct MapNoteCreation {
  let card: NoteCard
  let layer: UUID?

  func insert(in db: Database, attachedTo book: Document? = nil) throws -> MapNoteCreation {
    try db.transaction(immediate: true) {
      if let book, try !db.documentsForTopic(id: card.topicId).contains(where: { $0.id == book.id }) {
        throw DatabaseError.open("The media is no longer attached to this notebook.")
      }
      return try save(in: db)
    }
  }

  static func branch(from id: UUID, topic: UUID, child: Bool, layer: UUID?, db: Database) throws -> Self {
    try db.transaction(immediate: true) {
      guard let source = try db.getCard(id: id), source.topicId == topic, !MindMapLayers.isAnchor(source) else {
        throw DatabaseError.open("This card is unavailable. Reopen the notebook.")
      }
      let cards = NoteCard.filterMarginNoteDocumentRootCard(from: try db.cardsForTopic(id: topic))
      let card = MindMapBranch.makeCard(relativeTo: source, child: child, cards: cards)
      return try Self(card: card, layer: layer).save(in: db)
    }
  }

  // The caller owns the transaction, including any editor links or deck.
  func save(in db: Database, replaying: Bool = false) throws -> Self {
    guard try db.getTopic(id: card.topicId) != nil, try db.getCard(id: card.id) == nil else {
      throw DatabaseError.open("The notebook or note changed. Reopen the notebook.")
    }
    if let id = card.groupNoteId {
      guard var parent = try db.getCard(id: id), parent.topicId == card.topicId else {
        throw DatabaseError.open("The parent is unavailable. Reopen the notebook.")
      }
      if parent.isFolded {
        parent.isFolded = false
        parent.updatedAt = Date()
        try db.updateCard(parent)
      }
    }
    if replaying { try db.writeCardSnapshot(card) } else { try db.insertCard(card) }
    try LayerDraft.include(card, in: layer, db: db)
    // Keep SQLite's timestamp precision for a later undo comparison.
    guard let stored = try db.getCard(id: card.id) else { throw DatabaseError.open("Could not save the note.") }
    return Self(card: stored, layer: layer)
  }

  func remove(from db: Database) throws {
    try db.transaction(immediate: true) {
      try removeInTransaction(from: db)
    }
  }

  func removeInTransaction(from db: Database) throws {
    let changed = DatabaseError.open("This note has changed since creation. Open it to review its current content.")
    guard var current = try db.getCard(id: card.id) else { throw changed }
    // Undoing an intervening branch move also updates the modification date.
    current.updatedAt = card.updatedAt
    guard current == card else { throw changed }
    let cards = try db.cardsForTopic(id: card.topicId)
    guard !cards.contains(where: { $0.groupNoteId == card.id || ($0.id != layer && $0.mindLinks.contains(card.id)) }),
          !NoteTextLinks.connections(in: cards).contains(where: { $0.targetCardId == card.id }) else { throw changed }
    let inUse = try db.withStatement("""
      SELECT EXISTS(SELECT 1 FROM deck_cards WHERE card_id=?1)
          OR EXISTS(SELECT 1 FROM review_items WHERE card_id=?1)
          OR EXISTS(SELECT 1 FROM card_links WHERE source_card_id=?1 OR target_card_id=?1)
      """) { statement in
        db.bind(card.id.uuidString, to: 1, in: statement)
        guard sqlite3_step(statement) == SQLITE_ROW else { throw DatabaseError.sqlite("Could not check note references.") }
        return sqlite3_column_int(statement, 0) != 0
      }
    guard !inUse else { throw changed }
    if let layer {
      guard var anchor = cards.first(where: { $0.id == layer }), MindMapLayers.isAnchor(anchor),
            MindMapLayers.members(of: anchor, cards: cards).contains(card.id) else { throw changed }
      if anchor.mindLinks.contains(card.id) {
        anchor.mindLinks.removeAll { $0 == card.id }
        anchor.updatedAt = Date()
        try db.updateCard(anchor)
      }
    }
    try db.deleteCard(id: card.id)
  }
}

struct MapNoteDeletion {
  struct Edges: Equatable {
    let parent: UUID?
    let links: [UUID]
    let anchor: Bool

    init(_ card: NoteCard) {
      parent = card.groupNoteId
      links = card.mindLinks
      anchor = MindMapLayers.isAnchor(card)
    }
  }

  struct Neighbor: Equatable {
    let before: Edges
    let after: Edges
  }

  let card: NoteCard
  let neighbors: [UUID: Neighbor]
  let links: Set<CardLink>
  let decks: [UUID: Double]

  func apply(in db: Database, redoing: Bool) throws {
    try db.transaction(immediate: true) {
      let changed = DatabaseError.open("The note or its connections changed. Reopen the notebook to review them.")
      if redoing {
        // Reuse the original deletion path. A changed edge or membership rolls
        // back the entire transaction, including any newly promoted children.
        let next = try db.removeNotebookCard(card)
        var current = next.card
        current.updatedAt = card.updatedAt
        guard current == card, next.neighbors == neighbors, next.links == links,
              next.decks == decks else { throw changed }
        return
      }

      guard try db.getTopic(id: card.topicId) != nil, try db.getCard(id: card.id) == nil else { throw changed }
      var parent = card.groupNoteId
      var seen: Set<UUID> = [card.id]
      while let id = parent {
        guard seen.insert(id).inserted, let ancestor = try db.getCard(id: id),
              ancestor.topicId == card.topicId, neighbors[id]?.before.parent != card.id else { throw changed }
        parent = ancestor.groupNoteId
      }
      try db.writeCardSnapshot(card)
      for (id, change) in neighbors {
        guard var neighbor = try db.getCard(id: id), neighbor.topicId == card.topicId,
              Edges(neighbor) == change.after else { throw changed }
        neighbor.groupNoteId = change.before.parent
        neighbor.mindLinks = change.before.links
        neighbor.updatedAt = Date()
        try db.updateCard(neighbor)
      }
      for link in links {
        let other = link.sourceCardId == card.id ? link.targetCardId : link.sourceCardId
        guard try db.getCard(id: other) != nil else { throw changed }
        try db.restoreLink(link)
      }
      for (deck, date) in decks {
        try db.restoreMembership(card: card.id, deck: deck, date: date)
      }
    }
  }
}

struct MapTitleEdit {
  let id: UUID
  let topic: UUID
  let original: String
  let replacement: String

  func apply(in db: Database, forward: Bool) throws {
    try db.transaction(immediate: true) {
      guard var current = try db.getCard(id: id), current.topicId == topic,
            current.title == (forward ? original : replacement), !MindMapLayers.isAnchor(current) else {
        throw DatabaseError.open("The title changed. Reopen the card to review it.")
      }
      let previous = current
      current.title = forward ? replacement : original
      if forward { try current.validateEditedTitle(previous: previous) }
      guard !MindMapLayers.isAnchor(current) else {
        throw DatabaseError.open("Use Mind maps to create a child map.")
      }
      current.updatedAt = Date()
      try db.updateCard(current)
    }
  }
}

struct MapHistory {
  enum Change {
    case selection(PDFSelectionEdit)
    case resize(HighlightResize)
    case pageNumbers([HighlightResize])
    case emphasis(PassageEmphasisEdit)
    case title(MapTitleEdit)
    case move(MapMove)
    case position(MapMove)
    case creation(MapNoteCreation)
    case deletion(MapNoteDeletion)
    case editor(MapCardEdit)
    case color(MapColorEdit)
    case batch(MapBatchChange)
  }
  private var undo: [Change] = []
  private var redo: [Change] = []
  private(set) var revision = 0
  private(set) var lastWasBatch = false

  func changesPosition(redoing: Bool) -> Bool {
    if case .position = redoing ? redo.last : undo.last { return true }
    return false
  }

  func selectsCard(redoing: Bool) -> Bool {
    switch redoing ? redo.last : undo.last {
    case .deletion: return !redoing
    case .editor, .color: return true
    default: return false
    }
  }

  func label(redoing: Bool) -> String? {
    switch redoing ? redo.last : undo.last {
    case .pageNumbers: return redoing ? "Redo Remove Page Numbers from Notes" : "Undo Remove Page Numbers from Notes"
    case .selection, .resize, .emphasis: return passageLabel(redoing: redoing)
    case .title: return redoing ? "Redo Edit Title" : "Undo Edit Title"
    case .deletion: return redoing ? "Redo Delete Note" : "Undo Delete Note"
    case .editor(let edit): return (redoing ? "Redo " : "Undo ") + edit.name
    case .batch(let edit): return (redoing ? "Redo " : "Undo ") + edit.name
    case .color: return redoing ? "Redo Change Color" : "Undo Change Color"
    case .creation: return passageLabel(redoing: redoing) ?? (redoing ? "Redo Create Note" : "Undo Create Note")
    case .move, .position: return redoing ? "Redo map move" : "Undo map move"
    default: return nil
    }
  }

  func passageLabel(redoing: Bool) -> String? {
    if case .selection(let edit) = redoing ? redo.last : undo.last {
      return (redoing ? "Redo " : "Undo ") + edit.name
    }
    if case .creation(let note) = redoing ? redo.last : undo.last, !note.card.highlightRects.isEmpty {
      return redoing ? "Redo Create Excerpt" : "Undo Create Excerpt"
    }
    if case .resize(let edit) = redoing ? redo.last : undo.last {
      if edit.after.excerptSegments.count < edit.before.excerptSegments.count {
        return redoing ? "Redo Delete Passage" : "Undo Delete Passage"
      }
      return redoing ? "Redo Update Highlight" : "Undo Update Highlight"
    }
    guard case .emphasis(let edit) = redoing ? redo.last : undo.last else { return nil }
    return (redoing ? "Redo " : "Undo ") + (edit.removing ? "Delete Emphasis" : "Emphasize")
  }
  mutating func record(_ edit: PDFSelectionEdit) { record(.selection(edit)) }
  mutating func recordPageNumberCleanup(_ edits: [HighlightResize]) {
    if !edits.isEmpty { record(.pageNumbers(edits)) }
  }
  mutating func record(_ edit: HighlightResize) { record(.resize(edit)) }
  mutating func record(_ edit: PassageEmphasisEdit) { record(.emphasis(edit)) }
  mutating func record(_ edit: MapTitleEdit) { record(.title(edit)) }
  mutating func record(_ move: MapMove) { record(.move(move)) }
  mutating func record(_ note: MapNoteCreation) { record(.creation(note)) }
  mutating func record(_ deletion: MapNoteDeletion) { record(.deletion(deletion)) }
  mutating func record(_ change: Change) {
    if case .batch = change { lastWasBatch = true } else { lastWasBatch = false }
    undo.append(change)
    redo.removeAll()
    revision += 1
  }

  mutating func reverse(redoing: Bool, db: Database) throws -> UUID? {
    guard let change = redoing ? redo.last : undo.last else { return nil }
    let id: UUID
    lastWasBatch = false
    switch change {
    case .batch(let edit):
      try edit.replay(in: db, forward: redoing)
      id = edit.first
    case .selection(let edit):
      try edit.apply(in: db, forward: redoing)
      id = edit.before.id
    case .pageNumbers(let edits):
      guard let first = edits.first else { return nil }
      try db.transaction(immediate: true) {
        for edit in edits { try edit.applyInTransaction(in: db, forward: redoing) }
      }
      id = first.before.id
    case .resize(let edit):
      try edit.apply(in: db, forward: redoing)
      id = edit.before.id
    case .emphasis(let edit):
      try edit.apply(in: db, forward: redoing)
      id = edit.card.id
    case .title(let edit):
      try edit.apply(in: db, forward: redoing)
      id = edit.id
    case .move(let move), .position(let move):
      try db.applyMapMove(redoing ? move : move.reversed)
      id = move.card
    case .deletion(let deletion):
      try deletion.apply(in: db, redoing: redoing)
      id = deletion.card.id
    case .editor(let edit):
      try edit.apply(in: db, forward: redoing)
      id = edit.after.id
    case .color(let edit):
      try edit.apply(in: db, forward: redoing)
      id = edit.id
    case .creation(let note):
      if redoing { _ = try note.insert(in: db) }
      else { try note.remove(from: db) }
      id = note.card.id
    }
    if redoing { redo.removeLast(); undo.append(change) }
    else { undo.removeLast(); redo.append(change) }
    revision += 1
    return id
  }
}

// The system owns the drag preview, edge scrolling and cancellation. Only the
// marker observes pointer movement. Never rebuild the tree on a hover update.
@MainActor @Observable final class MapDrag {
  static let type = UTType(exportedAs: "com.broliang.MarginGraph.map-branch")
  private struct Session {
    let key: Data
    let source: UUID
    let targets: MindMapDragTargets
  }
  @ObservationIgnored private var session: Session?
  var marker: MapDrop?

  func begin(_ id: UUID, cards: [NoteCard], frames: [UUID: CGRect]) -> NSItemProvider {
    let key = Data(UUID().uuidString.utf8)
    let targets = MindMapDragTargets(draggedID: id, cards: cards, frames: frames, visible: Set(frames.keys))
    session = Session(key: key, source: id, targets: targets)
    marker = nil
    let provider = NSItemProvider()
    provider.registerDataRepresentation(forTypeIdentifier: Self.type.identifier, visibility: .ownProcess) {
      completion in
      Task { @MainActor in completion(key, nil) }
      return nil
    }
    return provider
  }

  func destination(_ point: CGPoint, frames: [UUID: CGRect], scale: CGFloat) -> MapDrop? {
    session?.targets.drop(at: point, frames: frames, scale: scale)
  }

  func cancel() {
    session = nil
    marker = nil
  }

  func finish(_ provider: NSItemProvider, drop: MapDrop, commit: @escaping @MainActor (UUID, MapDrop) -> Void) -> Bool {
    guard let key = session?.key, provider.hasItemConformingToTypeIdentifier(Self.type.identifier) else { return false }
    provider.loadDataRepresentation(forTypeIdentifier: Self.type.identifier) { [weak self] data, error in
      guard error == nil, data == key else { return }
      // A different window can offer the same type. Consume only our own
      // lift, once, while its original map is still accepting the drop.
      Task { @MainActor in
        guard let self, let current = self.session, current.key == key else { return }
        self.cancel()
        commit(current.source, drop)
      }
    }
    return true
  }
}

struct MapDropDelegate: DropDelegate {
  let drag: MapDrag
  let frames: [UUID: CGRect]
  let geometry: MapScrollGeometry
  let commit: (UUID, MapDrop) -> Void

  private func destination(_ info: DropInfo) -> MapDrop? {
    drag.destination(geometry.canvasPoint(info.location), frames: frames, scale: geometry.scale)
  }

  func dropUpdated(info: DropInfo) -> DropProposal? {
    let next = destination(info)
    if drag.marker != next { drag.marker = next }
    return DropProposal(operation: next == nil ? .forbidden : .move)
  }

  func dropExited(info: DropInfo) { drag.marker = nil }

  func performDrop(info: DropInfo) -> Bool {
    drag.marker = nil
    let providers = info.itemProviders(for: [MapDrag.type])
    guard providers.count == 1, let provider = providers.first,
      let drop = destination(info)
    else { return false }
    return drag.finish(provider, drop: drop, commit: commit)
  }
}

struct MapDropMarker: View {
  let drag: MapDrag
  let frames: [UUID: CGRect]
  let geometry: MapScrollGeometry

  var body: some View {
    let scale = geometry.scale
    ZStack(alignment: .topLeading) {
      Color.clear
      switch drag.marker {
      case .child(let id):
        if let r = frames[id] {
          let origin = geometry.scrollPoint(r.origin)
          RoundedRectangle(cornerRadius: 8).strokeBorder(Color.blue, lineWidth: 3)
            .frame(width: r.width * scale, height: r.height * scale)
            .overlay { MapChildBanner().scaleEffect(min(1, scale)) }
            .offset(x: origin.x, y: origin.y)
        }
      case .beside(let id, let after):
        if let r = frames[id] {
          let edge = geometry.scrollPoint(CGPoint(x: r.minX, y: after ? r.maxY : r.minY))
          Capsule().fill(Color.blue).frame(width: r.width * scale, height: 4)
            .offset(x: edge.x, y: edge.y - 2)
        }
      case .root(let point):
        let center = geometry.scrollPoint(point)
        Circle().fill(Color.blue).frame(width: 12, height: 12)
          .offset(x: center.x - 6, y: center.y - 6)
      case nil: EmptyView()
      }
    }.clipped().allowsHitTesting(false).accessibilityHidden(true)
  }
}

// SwiftUI evaluates accessibility actions even when no drag is in progress.
// Sort each peer group once for the whole map, including the top-level cards.
struct BranchNeighbors {
  var previous: UUID?
  var next: UUID?

  static func index(_ cards: [NoteCard]) -> [UUID: Self] {
    var result: [UUID: Self] = [:]
    for group in Dictionary(grouping: cards, by: \.groupNoteId).values {
      var previous: UUID?
      for card in group.sorted(by: TreeLayout.cardOrder) {
        if let previous { result[previous]?.next = card.id }
        result[card.id] = Self(previous: previous)
        previous = card.id
      }
    }
    return result
  }
}

struct BranchDragSource: ViewModifier {
  let neighbors: BranchNeighbors?
  let enabled: Bool
  let card: NoteCard
  let cards: [NoteCard]
  let frames: [UUID: CGRect]
  let drag: MapDrag
  let commit: (UUID, MapDrop) -> Void

  @ViewBuilder func body(content: Content) -> some View {
    if enabled {
      // Lift the rendered source, including its crop and formatted text.
      content.onDrag { drag.begin(card.id, cards: cards, frames: frames) }
      .accessibilityHint("Drag onto a card to nest, near its edge to reorder, or onto paper for the top level.")
      .accessibilityActions {
        if let previous = neighbors?.previous {
          Button("Move up") { commit(card.id, .beside(previous, after: false)) }
          Button("Indent") { commit(card.id, .child(previous)) }
        }
        if let next = neighbors?.next {
          Button("Move down") { commit(card.id, .beside(next, after: true)) }
        }
        if let parent = card.groupNoteId {
          Button("Outdent") { commit(card.id, .beside(parent, after: true)) }
        }
      }
    } else { content }
  }
}
