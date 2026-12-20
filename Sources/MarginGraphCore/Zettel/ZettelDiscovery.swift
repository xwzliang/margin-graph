import Foundation
import SQLite3

/// Keep only the matching passage and a revision token, never a whole notebook of card geometry.
struct UnlinkedMention: Identifiable, Equatable, Sendable {
    let id: UUID
    let study: Bool
    let title: String
    let snippet: String
    let updated: Date
    let target: UUID

    // A mention becomes a backlink in the same lazy stack after a write.
    var rowID: String { (study ? "studyMention." : "noteMention.") + id.uuidString }

    static func phrase(_ note: ZettelNote) -> String {
        note.title.trimmingCharacters(in: .whitespacesAndNewlines)
            .trimmingCharacters(in: CharacterSet(charactersIn: ".!?。！？"))
    }

    static func occurrence(_ phrase: String, in text: String) -> Range<String.Index>? {
        guard !phrase.isEmpty, let first = text.range(of: phrase, options: .caseInsensitive) else { return nil }
        let links = ZettelLinkSyntax.references(in: text)
        var match: Range<String.Index>? = first
        while let range = match {
            let span = NSRange(range, in: text)
            if !links.contains(where: { NSIntersectionRange($0.range, span).length > 0 }) { return range }
            match = text.range(of: phrase, options: .caseInsensitive, range: range.upperBound..<text.endIndex)
        }
        return nil
    }

    static func snippet(_ text: String, at range: Range<String.Index>) -> String {
        let start = text.index(range.lowerBound, offsetBy: -50, limitedBy: text.startIndex) ?? text.startIndex
        let end = text.index(range.upperBound, offsetBy: 65, limitedBy: text.endIndex) ?? text.endIndex
        let excerpt = String(text[start..<end]).split(whereSeparator: \.isWhitespace).joined(separator: " ")
        return (start == text.startIndex ? "" : "…") + excerpt + (end == text.endIndex ? "" : "…")
    }

    // Never rewrite a quotation, abstract or RTF run to create a link.
    func insertingLink(to note: ZettelNote, in body: String, rich: Bool = false) -> String {
        if !rich, let range = Self.occurrence(Self.phrase(note), in: body) {
            let link = ZettelLinkSyntax.orgLink(id: note.id, label: String(body[range]))
            return body.replacingCharacters(in: range, with: link)
        }
        return body + (body.isEmpty ? "" : "\n\n") + note.orgLink
    }
}

extension Database {
    func unlinkedMentions(of note: ZettelNote) throws -> [UnlinkedMention] {
        let phrase = UnlinkedMention.phrase(note)
        let key = note.citationKey?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        guard note.canReview, !phrase.isEmpty || !key.isEmpty else { return [] }
        let fts = ZettelSearchMatcher(query: phrase, literal: true).ftsQuery
        func candidates(study: Bool) throws -> [UnlinkedMention] {
            let table = study ? "cards" : "zettel_notes"
            let index = study ? "study_notes_fts" : "zettel_notes_fts"
            let fields = study ? "notes_text,highlight_text" : "body,excerpt"
            let citation = study ? """
                EXISTS (SELECT 1 FROM reference_study_links r WHERE r.citation_key=?2 COLLATE NOCASE
                        AND r.topic_id=s.topic_id AND (r.book_md5 IS NULL OR r.book_md5=s.book_md5))
                """ : "s.citation_key=?2 COLLATE NOCASE"
            var values = [note.id.uuidString, key]
            var condition = phrase.isEmpty ? "0" : "1"
            if let fts {
                values.append(fts)
                condition = "s.rowid IN (SELECT rowid FROM \(index) WHERE \(index) MATCH ?3)"
            }
            let eligible = study ? """
                NOT (title LIKE 'Child Map %' AND highlight_text='' AND highlight_pic_hash IS NULL AND mind_links<>'[]')
                """ : "coalesce(source_card_id,'')<>?1"
            return try zettelRows("""
                SELECT id,title,\(fields),updated_at, (?2<>'' AND \(citation)) AS shared
                FROM \(table) s WHERE id<>?1 AND \(eligible) AND (\(condition) OR shared)
                ORDER BY updated_at DESC,id
                """, values) { row in
                try Task.checkCancellation()
                guard let id = text(row, 0).flatMap(UUID.init(uuidString:)) else { return nil }
                let title = text(row, 1) ?? "", body = text(row, 2) ?? "", excerpt = text(row, 3) ?? ""
                let shared = sqlite3_column_int(row, 5) != 0
                var snippet: String?
                for field in [body, excerpt, title] {
                    if let match = UnlinkedMention.occurrence(phrase, in: field) {
                        snippet = UnlinkedMention.snippet(field, at: match)
                        break
                    }
                }
                guard snippet != nil || shared else { return nil }
                let prose = body + "\n" + excerpt
                guard !ZettelLinkSyntax.references(in: prose).contains(where: { $0.targetId == note.id }) else { return nil }
                let fallback = (study ? "Study card" : "Untitled note")
                let label = title.isEmpty ? String(prose.trimmingCharacters(in: .whitespacesAndNewlines).prefix(80)) : title
                return UnlinkedMention(id: id, study: study, title: label.isEmpty ? fallback : label,
                    snippet: snippet ?? "Shared citation · " + key,
                    updated: Date(timeIntervalSince1970: sqlite3_column_double(row, 4)), target: note.id)
            }
        }
        return try candidates(study: false) + candidates(study: true)
    }

    func linkMention(_ mention: UnlinkedMention, to target: ZettelNote) throws -> ZettelChange {
        try transaction(immediate: true) {
            guard target.id == mention.target, target.id != mention.id, target.canReview,
                  try getZettelNote(id: target.id) == target else { throw ZettelChange.conflict }
            var change = ZettelChange(name: "Link Mention")
            func check(_ updated: Date, _ text: String) throws {
                guard updated == mention.updated,
                      !ZettelLinkSyntax.references(in: text).contains(where: { $0.targetId == target.id })
                else { throw ZettelChange.conflict }
            }
            if mention.study {
                guard var card = try getCard(id: mention.id), !MindMapLayers.isAnchor(card) else { throw ZettelChange.conflict }
                try check(card.updatedAt, card.notesText + "\n" + card.highlightText)
                change.before.card = try .init(card, in: self)
                card.notesText = mention.insertingLink(to: target, in: card.notesText, rich: card.richComments?.isEmpty == false)
                card.updatedAt = Date()
                try updateCard(card)
                guard let saved = try getCard(id: card.id) else { throw ZettelChange.conflict }
                change.after.card = try .init(saved, in: self)
            } else {
                guard var source = try getZettelNote(id: mention.id) else { throw ZettelChange.conflict }
                try check(source.updatedAt, source.body + "\n" + source.excerpt)
                change.before.notes = [source]
                source.body = mention.insertingLink(to: target, in: source.body)
                source.updatedAt = Date()
                try writeZettelNote(source, validate: false)
                guard let saved = try getZettelNote(id: source.id) else { throw ZettelChange.conflict }
                change.after.notes = [saved]
            }
            return change
        }
    }
}

/// Adjacency is undirected for traversal. Keep the original edge direction for drawing.
struct ZettelNeighborhood: Sendable {
    let graph: ZettelGraphData
    private let neighbors: [UUID: Set<UUID>]
    let labels: [UUID: String]

    init(_ graph: ZettelGraphData) {
        self.graph = graph
        labels = Dictionary(graph.nodes.map { ($0.id, $0.label) }, uniquingKeysWith: { first, _ in first })
        var adjacent = [UUID: Set<UUID>]()
        for edge in graph.links where labels[edge.source] != nil && labels[edge.target] != nil {
            adjacent[edge.source, default: []].insert(edge.target)
            adjacent[edge.target, default: []].insert(edge.source)
        }
        neighbors = adjacent
    }

    func data(around center: UUID?, hops: Int) -> ZettelGraphData {
        guard let center, hops > 0, labels[center] != nil else { return graph }
        var visible: Set<UUID> = [center], frontier = visible
        for _ in 0..<hops {
            var next = Set<UUID>()
            for id in frontier { next.formUnion(neighbors[id] ?? []) }
            frontier = next.subtracting(visible)
            if frontier.isEmpty { break }
            visible.formUnion(frontier)
        }
        return ZettelGraphData(nodes: graph.nodes.filter { visible.contains($0.id) },
            links: graph.links.filter { visible.contains($0.source) && visible.contains($0.target) })
    }
}
