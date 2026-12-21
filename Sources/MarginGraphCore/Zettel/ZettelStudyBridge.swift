import Foundation

public enum ZettelStudyBridge {
    static func location(for card: NoteCard) -> String? {
        card.citationLocation ?? sourceLocation(for: card)
    }

    static func sourceLocation(for card: NoteCard) -> String? {
        let location: String?
        if card.mediaType != "pdf" || card.videoStartTime != nil {
            location = card.mapVideoBadge
        } else if let start = card.startPage, start >= 0 {
            if let end = card.endPage, end > start {
                location = "pp. \(start + 1)–\(end + 1)"
            } else {
                location = "p. \(start + 1)"
            }
        } else {
            location = nil
        }
        return location
    }

    public static func distillLiteratureDraft(from card: NoteCard, database: Database,
                                             document: Document? = nil) throws -> ZettelNote {
        let book = card.bookMD5 ?? document?.md5
        let key = try database.referenceStudyCitations(bookMD5: book ?? "", topicID: card.topicId,
                                                       includesNotebookLink: true).first?.key
        let location = location(for: card)
        let excerpt = card.highlightText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            ? card.excerptSegments.map(\.text).joined(separator: "\n") : card.highlightText
        let title = card.title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? "" : card.title
        return ZettelNote(kind: .literature, title: title, body: card.notesText, tags: card.tags,
                          citationKey: key, pageOrLocation: location, excerpt: excerpt,
                          sourceCardId: card.id, sourceBookMD5: book)
    }

    public static func promoteToPermanentDraft(from card: NoteCard, database: Database) throws -> ZettelNote {
        func label(_ text: String) -> String {
            text.split(whereSeparator: \.isNewline).joined(separator: " ")
                .replacingOccurrences(of: "[", with: "（").replacingOccurrences(of: "]", with: "）")
        }
        let link: String
        if let literature = try database.zettelNotesLinkedToCard(cardId: card.id).first(where: {
            $0.kind == .literature && $0.sourceCardId == card.id
        }) {
            link = ZettelLinkSyntax.orgLink(id: literature.id, label: literature.title)
        } else {
            link = ZettelLinkSyntax.cardLink(id: card.id, label: label(String(card.heading.prefix(100))))
        }
        let comments = card.notesText.trimmingCharacters(in: .whitespacesAndNewlines)
        return ZettelNote(kind: .permanent, body: comments.isEmpty ? link : comments + "\n\n" + link,
                          tags: card.tags, sourceCardId: card.id, sourceBookMD5: card.bookMD5)
    }

    @discardableResult
    public static func saveDistilledLiteratureNote(_ note: ZettelNote, syncUntitledCardTitle: Bool,
                                                   in database: Database, expected: ZettelNote? = nil) throws -> NoteCard? {
        guard note.kind == .literature else { throw ZettelValidationError(message: "Expected a Literature Note.") }
        var updated: NoteCard?
        try database.saveZettelNote(note, validate: true, expected: expected) {
            guard syncUntitledCardTitle, let id = note.sourceCardId,
                  var card = try database.getCard(id: id), card.isFleetingExcerpt else { return }
            card.title = note.title
            card.updatedAt = Date()
            try database.updateCard(card)
            updated = card
        }
        return updated
    }
}

extension Database {
    // A cancelled view must release its private SQLite reader as well as discard its result.
    func zettelRead<T: Sendable>(_ read: @escaping @Sendable (Database) throws -> T) async throws -> T {
        try await readSnapshot(read)
    }

    public func readSnapshot<T: Sendable>(_ read: @escaping @Sendable (Database) throws -> T) async throws -> T {
        let work = Task.detached(priority: .userInitiated) {
            try Task.checkCancellation()
            return try self.withReadSnapshot(cancellable: true, read)
        }
        return try await withTaskCancellationHandler {
            let value = try await work.value
            try Task.checkCancellation()
            return value
        } onCancel: { work.cancel() }
    }
}

extension ZettelStudyBridge {
    static func references(in card: NoteCard) -> [ZettelLinkSyntax.Reference] {
        ZettelLinkSyntax.references(in: card.notesText + "\n" + card.highlightText)
            .filter { $0.targetKind == .zettel }
    }

    static func append(_ note: ZettelNote, to card: inout NoteCard) {
        guard note.kind == .permanent || note.kind == .literature, note.id != card.id,
              !references(in: card).contains(where: { $0.targetId == note.id }) else { return }
        if !card.notesText.isEmpty { card.notesText += "\n\n" }
        card.notesText += note.orgLink
    }

    static func linkedNotes(in card: NoteCard, database: Database) throws -> [ZettelNote] {
        var seen = Set<UUID>()
        return try references(in: card).compactMap { reference in
            try Task.checkCancellation()
            guard let id = reference.targetId, seen.insert(id).inserted,
                  let note = try database.getZettelNote(id: id),
                  note.kind == .permanent || note.kind == .literature else { return nil }
            return note
        }
    }
}
