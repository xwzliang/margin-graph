import Foundation
import SwiftUI

/// Text references are kept in the note itself so imports and exports retain them.
public enum NoteTextLinks {
    public struct Reference: Identifiable, Equatable {
        public var id: Int { range.location }
        public let range: NSRange
        public let target: UUID
        public let label: String
    }

    private static let regex: NSRegularExpression = {
        let uuid = "[0-9A-Fa-f]{8}(?:-[0-9A-Fa-f]{4}){3}-[0-9A-Fa-f]{12}"
        let url = "(?:margin-graph|marginnote3app)://note/(\(uuid))"
        let pattern = "\\[([^\\]\\n]+)\\]\\(\(url)\\)|\(url)(?:[ \\t]*\\r?\\n(?:[ \\t]*\\r?\\n)*((?!\\[\\[id:|margin-graph://zettel/)[^\\r\\n]+))?"
        return try! NSRegularExpression(pattern: pattern, options: .caseInsensitive)
    }()

    public static func references(in text: String) -> [Reference] {
        guard text.utf8.contains(UInt8(ascii: ":")), text.localizedCaseInsensitiveContains("://note/") else { return [] }
        let source = text as NSString
        return regex.matches(in: text, range: NSRange(location: 0, length: source.length)).compactMap { match in
            let markdown = match.range(at: 2).location != NSNotFound
            let idRange = match.range(at: markdown ? 2 : 3)
            guard let target = UUID(uuidString: source.substring(with: idRange)) else { return nil }
            let labelRange = match.range(at: markdown ? 1 : 4)
            let label = labelRange.location == NSNotFound ? "Open linked note" : source.substring(with: labelRange)
            return Reference(range: match.range, target: target, label: label)
        }
    }

    // Zettel references share display and measurement with card references,
    // but must never create MindMap relationship lines or card-editor ranges.
    private static func displayLinks(in text: String) -> [(range: NSRange, label: String, url: URL)] {
        // Both Org IDs and app URLs require a colon. Avoid locale-aware
        // searches over long passages that cannot contain either.
        guard text.utf8.contains(UInt8(ascii: ":")) else { return [] }
        let cards = references(in: text).map { ($0.range, $0.label, DeepLinkHandler.url(forCard: $0.target)) }
        guard text.contains("[[") || text.localizedCaseInsensitiveContains("://zettel/") else { return cards }
        let notes = ZettelLinkSyntax.references(in: text).compactMap { ref -> (NSRange, String, URL)? in
            guard ref.targetKind == .zettel else { return nil }
            return (ref.range, ref.label.isEmpty ? "Zettel note" : ref.label, ref.url)
        }
        let separate = cards.filter { card in !notes.contains { NSIntersectionRange(card.0, $0.0).length > 0 } }
        return (separate + notes).sorted { $0.0.location < $1.0.location }
    }

    public static func attributed(_ text: String, emphasis: [String] = []) -> AttributedString {
        let source = text as NSString
        var result = AttributedString()
        var offset = 0
        for reference in displayLinks(in: text) {
            result.append(AttributedString(source.substring(with: NSRange(location: offset, length: reference.range.location - offset))))
            var link = AttributedString(reference.label)
            link.link = reference.url
            link.foregroundColor = .blue
            link.underlineStyle = .single
            result.append(link)
            offset = NSMaxRange(reference.range)
        }
        result.append(AttributedString(source.substring(from: offset)))
        if !emphasis.isEmpty {
            let visible = String(result.characters)
            for phrase in emphasis {
                for match in ExcerptSegment.rangesOfPhrase(phrase, in: visible) {
                    guard let range = Range(match, in: result) else { continue }
                    let unlinked = result[range].runs.filter { $0.link == nil }.map(\.range)
                    result[range].font = .system(size: MapCardMetrics.text, weight: .heavy)
                    for part in unlinked {
                        result[part].underlineStyle = Text.LineStyle(pattern: .dot, color: MarginNoteTheme.cursorBlue)
                    }
                }
            }
        }
        return result
    }

    public static func displayText(_ text: String) -> String {
        let matches = displayLinks(in: text)
        guard !matches.isEmpty else { return text }
        return replacing(in: text, edits: matches.map { ($0.range, $0.label) })
    }

    public static func markup(label: String, target: UUID) -> String {
        let title = label.replacingOccurrences(of: "]", with: ")").replacingOccurrences(of: "\n", with: " ")
        return "[\(title.isEmpty ? "Open linked note" : title)](\(DeepLinkHandler.url(forCard: target).absoluteString))"
    }

    /// Replace existing references from the end so Unicode ranges stay valid.
    public static func replacing(in text: String, edits: [(range: NSRange, replacement: String)]) -> String {
        let result = NSMutableString(string: text)
        for edit in edits.sorted(by: { $0.range.location > $1.range.location }) {
            guard edit.range.location != NSNotFound, NSMaxRange(edit.range) <= result.length else { continue }
            result.replaceCharacters(in: edit.range, with: edit.replacement)
        }
        return result as String
    }

    public static func connections(in cards: [NoteCard]) -> [CardLink] {
        let topics = Dictionary(uniqueKeysWithValues: cards.map { ($0.id, $0.topicId) })
        return cards.flatMap { card in
            var seen = Set<UUID>()
            // A legacy URL may take its label from the next line in the same field.
            let links = references(in: card.highlightText) + references(in: card.notesText)
            return links.compactMap { reference -> CardLink? in
                guard reference.target != card.id, topics[reference.target] == card.topicId, seen.insert(reference.target).inserted else { return nil }
                return CardLink(id: Document.stableUUID("text-link-\(card.id)-\(reference.target)"), topicId: card.topicId,
                                sourceCardId: card.id, targetCardId: reference.target, label: reference.label)
            }
        }
    }
}
