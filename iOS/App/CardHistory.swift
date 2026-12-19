import Foundation
import SQLite3

// A swatch belongs to the same history whether it came from the map or a
// saved PDF selection. Only the color participates in conflict detection.
struct MapColorEdit {
  let id: UUID
  let topic: UUID
  let before: Int
  let after: Int

  @discardableResult func apply(in db: Database, forward: Bool) throws -> NoteCard {
    try db.transaction(immediate: true) {
      guard var current = try db.getCard(id: id), current.topicId == topic,
            current.colorIndex == (forward ? before : after) else {
        throw DatabaseError.open("The note’s color changed. Reopen the notebook to review it.")
      }
      current.colorIndex = forward ? after : before
      current.updatedAt = Date()
      try db.updateCard(current)
      guard let saved = try db.getCard(id: id) else { throw DatabaseError.open("Could not save the color.") }
      return saved
    }
  }
}

// Saving the sheet is one operation, including links and a newly chosen
// deck. Take the snapshots from SQLite, not the projected MindMap.
struct MapCardEdit {
  let before: NoteCard?
  let after: NoteCard
  private let layer: UUID?
  private let links: LinkDraft.Change?
  private let memberships: [Membership]

  var name: String {
    if before != nil { return "Edit Card" }
    return after.highlightRects.isEmpty ? "Create Note" : "Create Excerpt"
  }

  // The caller also validates any "Save and open" destination in this transaction.
  static func save(_ draft: NoteCard, replacing original: NoteCard?, layer: UUID?,
                   links: LinkDraft, deck: UUID?, in db: Database) throws -> Self? {
    guard draft.id == links.owner, draft.topicId == links.topic else { throw changed }
    let priorDecks = try db.memberships(of: draft.id)
    let hadSchedule = try db.reviewItem(cardId: draft.id) != nil
    var card = draft
    let before: NoteCard?
    let after: NoteCard
    if let original {
      guard let stored = try db.getCard(id: draft.id), stored.topicId == draft.topicId else { throw changed }
      if MindMapLayers.isAnchor(stored), card.title != original.title || !card.highlightText.isEmpty {
        throw DatabaseError.open("Use Mind maps to rename or dissolve this map before changing its title or excerpt.")
      }
      // A sheet may outlive another window's save or a PDF revision. Merge
      // only the fields the user edited, just as we do for undo and redo.
      guard original.id == stored.id, original.topicId == stored.topicId else { throw changed }
      var baseline = original
      if original.groupNoteId == nil, stored.groupNoteId != nil, card.groupNoteId != nil {
        // A synthetic document root can make a stored child appear top-level.
        let visible = NoteCard.filterMarginNoteDocumentRootCard(from: try db.cardsForTopic(id: stored.topicId))
        if visible.first(where: { $0.id == stored.id })?.groupNoteId == nil {
          baseline.groupNoteId = stored.groupNoteId
        }
      }
      if baseline.groupNoteId != card.groupNoteId { card.mapOrder = nil }
      if original == draft { try checkUnchanged(original, stored: stored) }
      card = try merging(baseline, with: card, into: stored, in: db)
      if stored.title != card.title || (stored.hasExcerptContent && !card.hasExcerptContent) {
        try card.validateEditedTitle()
      }
      before = stored
      if stored == card {
        after = stored
      } else {
        card.updatedAt = Date()
        try db.updateCard(card)
        guard let saved = try db.getCard(id: card.id) else { throw changed }
        after = saved
      }
    } else {
      before = nil
      try card.validateEditedTitle()
      card.updatedAt = Date()
      after = try MapNoteCreation(card: card, layer: layer).save(in: db).card
    }
    let references = try links.apply(to: db)
    var current = try db.memberships(of: card.id)
    if let deck, current[deck] == nil {
      try db.addCardsToDeck(cardIds: [card.id], deckId: deck)
      current = try db.memberships(of: card.id)
    }
    // Retagging can add and remove memberships in the same edit. A removal
    // never owns the schedule, even when it was the last deck.
    let initial = hadSchedule ? nil : try db.reviewItem(cardId: card.id)
    let additions = current.compactMap { id, date in
      priorDecks[id] == nil ? Membership(deck: id, date: date, added: true, initialReview: initial) : nil
    }
    let removals = priorDecks.compactMap { id, date in
      current[id] == nil ? Membership(deck: id, date: date, added: false, initialReview: nil) : nil
    }
    if before == after, references == nil, additions.isEmpty, removals.isEmpty { return nil }
    return Self(before: before, after: after, layer: layer, links: references, memberships: additions + removals)
  }

  func apply(in db: Database, forward: Bool) throws {
    try db.transaction(immediate: true) {
      if let before {
        try Self.replace(forward ? before : after, with: forward ? after : before, in: db)
      } else if forward {
        _ = try MapNoteCreation(card: after, layer: layer).save(in: db, replaying: true)
      }
      try links?.apply(in: db, forward: forward)
      for membership in memberships { try membership.apply(to: after.id, in: db, forward: forward) }
      if before == nil, !forward {
        try MapNoteCreation(card: after, layer: layer).removeInTransaction(from: db)
      }
    }
  }

  private static var changed: DatabaseError {
    .open("The card or its relationships changed. Reopen the notebook to review them.")
  }

  // Ignore only fields managed outside this editor. In particular a PDF
  // revision can move a source mark without changing the user's card.
  static func checkUnchanged(_ original: NoteCard, stored: NoteCard?) throws {
    guard let stored else { throw changed }
    var expected = original
    expected.importedPDFMarks = stored.importedPDFMarks
    expected.mindLinks = stored.mindLinks
    if original.groupNoteId == nil { expected.groupNoteId = stored.groupNoteId }
    guard expected == stored else { throw changed }
  }

  private static func validateParent(of card: NoteCard, in db: Database) throws {
    var seen: Set<UUID> = [card.id]
    var cursor = card.groupNoteId
    while let id = cursor {
      guard seen.insert(id).inserted, let parent = try db.getCard(id: id),
            parent.topicId == card.topicId else { throw changed }
      cursor = parent.groupNoteId
    }
  }

  private static func replace(_ expected: NoteCard, with target: NoteCard, in db: Database) throws {
    guard let stored = try db.getCard(id: expected.id), stored.topicId == expected.topicId else { throw changed }
    var current = try merging(expected, with: target, into: stored, in: db)
    current.updatedAt = Date()
    try db.writeCardSnapshot(current)
  }

  private static func merging(_ expected: NoteCard, with target: NoteCard, into stored: NoteCard,
                              in db: Database) throws -> NoteCard {
    var current = stored
    // Replay just the fields this save changed. Keep joint representations
    // together so rich text and passage geometry cannot drift from their text.
    func copy<T: Equatable>(_ key: WritableKeyPath<NoteCard, T>) throws {
      guard expected[keyPath: key] != target[keyPath: key] else { return }
      guard current[keyPath: key] == expected[keyPath: key] else { throw changed }
      current[keyPath: key] = target[keyPath: key]
    }
    try copy(\.title)
    try copy(\.tags)
    try copy(\.colorIndex)
    if expected.notesText != target.notesText || expected.richComments != target.richComments {
      guard current.notesText == expected.notesText, current.richComments == expected.richComments else { throw changed }
      current.notesText = target.notesText
      current.richComments = target.richComments
    }
    if expected.groupNoteId != target.groupNoteId {
      guard current.groupNoteId == expected.groupNoteId, current.mapOrder == expected.mapOrder else { throw changed }
      try validateParent(of: target, in: db)
      current.groupNoteId = target.groupNoteId
      current.mapOrder = target.mapOrder
    }
    if expected.highlightText != target.highlightText || expected.excerptSegments != target.excerptSegments
      || expected.highlightRects != target.highlightRects || PassageMarks(expected) != PassageMarks(target) {
      try HighlightResize(before: expected, after: target).replacePassage(in: &current, forward: true)
    }
    guard MindMapLayers.isAnchor(current) == MindMapLayers.isAnchor(target) else { throw changed }
    return current
  }

  private struct Membership {
    let deck: UUID
    let date: Double
    let added: Bool
    let initialReview: ReviewItem?

    func apply(to id: UUID, in db: Database, forward: Bool) throws {
      let memberships = try db.memberships(of: id)
      let inserting = forward == added
      guard memberships[deck] == (inserting ? nil : date) else { throw changed }
      if inserting {
        try db.restoreMembership(card: id, deck: deck, date: date)
        if let initialReview, try db.reviewItem(cardId: id) == nil { try db.insertReviewItem(initialReview) }
      } else {
        try db.deleteDeckMembership(cardId: id, deckId: deck)
        // Never remove a pre-existing schedule or progress made since saving.
        if let initialReview, memberships.count == 1, try db.reviewItem(cardId: id) == initialReview {
          try db.withStatement("DELETE FROM review_items WHERE card_id=?") { statement in
            db.bind(id.uuidString, to: 1, in: statement)
            try db.requireDone(statement)
          }
        }
      }
    }
  }
}

extension Database {
  // Memberships cascade on delete. Review schedules survive independently.
  func memberships(of id: UUID) throws -> [UUID: Double] {
    try withStatement("SELECT deck_id, created_at FROM deck_cards WHERE card_id=?") { statement in
      bind(id.uuidString, to: 1, in: statement)
      var result: [UUID: Double] = [:]
      while true {
        let status = sqlite3_step(statement)
        if status == SQLITE_DONE { return result }
        guard status == SQLITE_ROW, let deck = text(statement, 0).flatMap(UUID.init(uuidString:)) else {
          throw DatabaseError.sqlite("Could not read the note’s decks.")
        }
        result[deck] = sqlite3_column_double(statement, 1)
      }
    }
  }

  func restoreMembership(card: UUID, deck: UUID, date: Double) throws {
    guard try getDeck(id: deck) != nil else { throw DatabaseError.open("This deck is no longer available.") }
    try withStatement("INSERT INTO deck_cards(deck_id, card_id, created_at) VALUES(?,?,?)") { statement in
      bind(deck.uuidString, to: 1, in: statement)
      bind(card.uuidString, to: 2, in: statement)
      bind(date, to: 3, in: statement)
      try requireDone(statement)
    }
  }
}
