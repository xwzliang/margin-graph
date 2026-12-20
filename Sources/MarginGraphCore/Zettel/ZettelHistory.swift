import Foundation
import SQLite3

// A history entry owns only the rows affected by one user action. Read
// both sides back at SQLite precision, including tag-driven deck changes.
struct ZettelChange {
    struct State {
        var notes: [ZettelNote] = []
        var project: ZettelProject?
        var card: CardState?
        var schedule: ReviewItem?
    }

    struct CardState: Equatable {
        let card: NoteCard
        let review: ReviewItem?
        let decks: [UUID: Double]

        init(_ card: NoteCard, in db: Database) throws {
            self.card = card
            review = try db.reviewItem(cardId: card.id)
            decks = try db.memberships(of: card.id)
        }
    }

    let name: String
    var before = State()
    var after = State()
    var deletion: Connections?
    var scheduleID: UUID?
    var steps: [ZettelChange] = []

    var entries: [ZettelChange] { steps.isEmpty ? [self] : steps }

    static var conflict: ZettelValidationError {
        ZettelValidationError(message: "This item or its links changed elsewhere. Reopen it to review the changes.")
    }

    struct Connections: Equatable {
        let links: Set<CardLink>
        let neighbors: [NoteCard]
        let detached: [NoteCard]

        init(_ card: NoteCard, in db: Database) throws {
            links = try Set(db.linksForTopic(id: card.topicId).filter {
                $0.sourceCardId == card.id || $0.targetCardId == card.id
            })
            let rows = try db.cards(sql: """
                SELECT * FROM cards WHERE topic_id=?1 AND id<>?2
                AND (group_note_id=?2 OR instr(mind_links,?2)>0) ORDER BY id
                """, values: [card.topicId.uuidString, card.id.uuidString])
            neighbors = rows
            let branches = card.mindLinks + rows.filter { $0.groupNoteId == card.id }.map(\.id)
            detached = rows.map { original in
                var row = original
                if row.groupNoteId == card.id { row.groupNoteId = card.groupNoteId }
                if MindMapLayers.isAnchor(row), let index = row.mindLinks.firstIndex(of: card.id) {
                    var seen = Set(row.mindLinks + [row.id])
                    row.mindLinks.insert(contentsOf: branches.filter { seen.insert($0).inserted }, at: index)
                }
                row.mindLinks.removeAll { $0 == card.id }
                return row
            }
        }

        func remove(_ card: NoteCard, in db: Database) throws {
            for row in detached { try db.writeCardSnapshot(row) }
            for link in links { try db.deleteLink(id: link.id) }
            try db.zettelDelete("DELETE FROM review_items WHERE card_id=?", id: card.id)
            try db.deleteCard(id: card.id)
        }

        func restore(in db: Database) throws {
            for (prior, expected) in zip(neighbors, detached) {
                guard try db.getCard(id: prior.id) == expected else { throw conflict }
                try db.writeCardSnapshot(prior)
            }
            for link in links {
                guard try db.getCard(id: link.sourceCardId) != nil,
                      try db.getCard(id: link.targetCardId) != nil else { throw conflict }
                try db.restoreLink(link)
            }
        }
    }

    func replay(in db: Database, forward: Bool) throws {
        try db.transaction(immediate: true) {
            try replayInTransaction(in: db, forward: forward)
        }
    }

    func replayInTransaction(in db: Database, forward: Bool) throws {
        // Deleting a Study parent can reparent the next selected card.
        // Undo in reverse so every intermediate snapshot matches.
        if forward {
            for entry in entries { try entry.apply(in: db, forward: true) }
        } else {
            for entry in entries.reversed() { try entry.apply(in: db, forward: false) }
        }
    }

    private func apply(in db: Database, forward: Bool) throws {
        let from = forward ? before : after
        let to = forward ? after : before
        if let scheduleID {
            guard try db.zettelReviews(id: scheduleID).first == from.schedule else { throw Self.conflict }
        }
        if let id = (from.project ?? to.project)?.id {
            guard try db.getZettelProject(id: id) == from.project else { throw Self.conflict }
            if let project = to.project { try db.writeZettelProject(project) }
            else {
                guard try db.zettelNotes(projectId: id) == from.notes else { throw Self.conflict }
                try db.zettelDelete("DELETE FROM zettel_projects WHERE id=?", id: id)
            }
        }
        if from.project == nil || to.project != nil {
            let prior = Dictionary(uniqueKeysWithValues: from.notes.map { ($0.id, $0) })
            for note in to.notes {
                guard try db.getZettelNote(id: note.id) == prior[note.id] else { throw Self.conflict }
                try db.writeZettelNote(note, validate: false)
            }
            for note in from.notes where to.notes.isEmpty {
                guard try db.getZettelNote(id: note.id) == note else { throw Self.conflict }
                try db.zettelDelete("DELETE FROM zettel_notes WHERE id=?", id: note.id)
            }
        }
        if let id = (from.card ?? to.card)?.card.id {
            let current = try db.getCard(id: id)
            guard current == from.card?.card else { throw Self.conflict }
            let decks = try db.memberships(of: id)
            let review = try db.reviewItem(cardId: id)
            if deletion != nil || from.card?.decks != to.card?.decks || from.card?.review != to.card?.review {
                guard decks == (from.card?.decks ?? [:]), review == from.card?.review else { throw Self.conflict }
            }
            if let target = to.card {
                if let parent = target.card.groupNoteId, try db.getCard(id: parent) == nil { throw Self.conflict }
                try db.writeCardSnapshot(target.card)
                try deletion?.restore(in: db)
                if from.card?.decks != target.decks {
                    for deck in decks.keys where target.decks[deck] == nil {
                        try db.deleteDeckMembership(cardId: id, deckId: deck)
                    }
                    for (deck, date) in target.decks where decks[deck] == nil {
                        try db.restoreMembership(card: id, deck: deck, date: date)
                    }
                }
                if from.card?.review != target.review {
                    if let review = target.review { try db.insertReviewItem(review) }
                    else { try db.zettelDelete("DELETE FROM review_items WHERE card_id=?", id: id) }
                }
            } else if let current, let deletion {
                guard try Connections(current, in: db) == deletion else { throw Self.conflict }
                try deletion.remove(current, in: db)
            }
        }
        if let scheduleID {
            if let schedule = to.schedule { try db.writeZettelReview(schedule) }
            else { try db.removeZettelReview(scheduleID) }
        }
    }
}

struct ZettelUndoStack {
    private(set) var undo: [ZettelChange] = []
    private(set) var redo: [ZettelChange] = []

    mutating func record(_ change: ZettelChange) {
        undo.append(change)
        if undo.count > 100 { undo.removeFirst() }
        redo.removeAll()
    }

    mutating func replay(in db: Database, forward: Bool) throws -> ZettelChange? {
        guard let change = forward ? redo.last : undo.last else { return nil }
        try change.replay(in: db, forward: forward)
        if forward { undo.append(redo.removeLast()) }
        else { redo.append(undo.removeLast()) }
        return change
    }
}

extension Database {
    func editNote(_ note: ZettelNote, expected: ZettelNote?, syncTitle: Bool) throws -> ZettelChange {
        try transaction(immediate: true) {
            var change = ZettelChange(name: expected == nil ? "Create Note" :
                expected?.kind == note.kind ? "Edit Note" : "Convert Note")
            let current = try getZettelNote(id: note.id)
            guard current == expected else { throw ZettelChange.conflict }
            if let current { change.before.notes = [current] }
            try writeZettelNote(note, validate: true) {
                if syncTitle, note.kind == .literature, let id = note.sourceCardId,
                   var card = try self.getCard(id: id), card.isFleetingExcerpt {
                    change.before.card = try .init(card, in: self)
                    card.title = note.title
                    card.updatedAt = note.updatedAt
                    try self.updateCard(card)
                    change.after.card = try self.savedCard(id)
                }
            }
            guard let saved = try getZettelNote(id: note.id) else { throw ZettelChange.conflict }
            change.after.notes = [saved]
            return change
        }
    }

    private func savedCard(_ id: UUID) throws -> ZettelChange.CardState {
        guard let card = try getCard(id: id) else { throw ZettelChange.conflict }
        return try .init(card, in: self)
    }

    func editStudyCard(_ expected: NoteCard, draft: ZettelNote?) throws -> ZettelChange {
        try transaction(immediate: true) {
            var change = ZettelChange(name: draft == nil ? "Delete Study Card" : "Edit Study Card")
            var card = expected
            change.before.card = try savedCard(card.id)
            guard change.before.card?.card == expected, !MindMapLayers.isAnchor(card) else { throw ZettelChange.conflict }
            if let draft {
                card.title = draft.title.trimmingCharacters(in: .whitespacesAndNewlines)
                card.tags = draft.tags
                card.highlightText = draft.excerpt
                let location = draft.pageOrLocation?.trimmingCharacters(in: .whitespacesAndNewlines)
                // An explicit printed label may happen to match the PDF page.
                // Editing unrelated fields must not silently clear that override.
                if draft.pageOrLocation != ZettelStudyBridge.location(for: expected) {
                    card.citationLocation = location == ZettelStudyBridge.sourceLocation(for: card) || location == "" ? nil : location
                }
                if card.notesText != draft.body {
                    card.notesText = draft.body
                    card.richComments = RichNoteComment.matching(card.richComments ?? [], in: draft.body)
                }
                if !expected.isFleetingExcerpt || draft.kind != .fleeting || !card.title.isEmpty {
                    if let error = NoteAbstractValidator.validateMindMapCardTitle(
                        card.title, hasExcerpt: false, original: expected
                    ).errorMessage {
                        throw ZettelValidationError(message: error)
                    }
                } else { try card.validateEditedTitle() }
                card.updatedAt = Date()
                try updateCard(card)
                change.after.card = try savedCard(card.id)
            } else {
                let connections = try ZettelChange.Connections(card, in: self)
                try connections.remove(card, in: self)
                change.deletion = connections
            }
            return change
        }
    }

    func removeNote(_ expected: ZettelNote) throws -> ZettelChange {
        try transaction(immediate: true) {
            guard let note = try getZettelNote(id: expected.id), note == expected else { throw ZettelChange.conflict }
            var change = ZettelChange(name: "Delete Note")
            change.before.notes = [note]
            change.scheduleID = note.id
            change.before.schedule = try zettelReviews(id: note.id).first
            try zettelDelete("DELETE FROM zettel_notes WHERE id=?", id: note.id)
            return change
        }
    }

    func editProject(_ project: ZettelProject, deleting: Bool, expected: ZettelProject? = nil) throws -> ZettelChange {
        try transaction(immediate: true) {
            let current = try getZettelProject(id: project.id)
            if let expected, current != expected { throw ZettelChange.conflict }
            var project = project
            // A rename sheet may predate an outline edit on a second device.
            if expected == nil, let current { project.outline = current.outline }
            let edit = current?.outline != project.outline ? "Edit Outline" : "Rename Project"
            var change = ZettelChange(name: deleting ? "Delete Project" : current == nil ? "Create Project" : edit)
            change.before.project = current
            if deleting {
                guard current != nil else { throw ZettelChange.conflict }
                change.before.notes = try zettelNotes(projectId: project.id)
                try zettelDelete("DELETE FROM zettel_projects WHERE id=?", id: project.id)
            } else {
                try writeZettelProject(project)
                change.after.project = try getZettelProject(id: project.id)
            }
            return change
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

extension Database {
  func restoreLink(_ link: CardLink) throws {
    // insertLink uses INSERT OR REPLACE. Never overwrite a reused ID.
    try withStatement("SELECT 1 FROM card_links WHERE id=?") { statement in
      bind(link.id.uuidString, to: 1, in: statement)
      guard sqlite3_step(statement) == SQLITE_DONE else {
        throw DatabaseError.open("The card’s links changed. Reopen it to review them.")
      }
    }
    try insertLink(link)
  }
}
