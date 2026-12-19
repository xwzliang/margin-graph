import Foundation

public enum ZettelLinkSyntax {
    public struct Reference: Equatable, Sendable {
        public let range: NSRange
        public let label: String
        public let url: URL
        public let targetId: UUID?
        public let targetKind: ZettelLinkTargetKind?
    }

    private static let pattern: NSRegularExpression = {
        let uuid = #"[a-f0-9]{8}-(?:[a-f0-9]{4}-){3}[a-f0-9]{12}"#
        let app = #"margin-graph://(?:zettel|note)/"# + uuid
        return try! NSRegularExpression(pattern:
            #"\[\[(id:\#(uuid)|https?://[^\]\s]+)\](?:\[([^\]\n]*)\])?\]"#
            + #"|\[([^\[\]\n]*)\]\((\#(app)|https?://[^\s)]+)\)"#
            + #"|(\#(app)\b|https?://[^\s\]<>]+(?<![.,;:!?)]))"#, options: .caseInsensitive)
    }()

    public static func orgLink(id: UUID, label: String) -> String {
        "[[id:\(id.uuidString)][\(label)]]"
    }

    public static func cardLink(id: UUID, label: String) -> String {
        "[\(label)](margin-graph://note/\(id.uuidString))"
    }

    public static func references(in text: String) -> [Reference] {
        let source = text as NSString
        return pattern.matches(in: text, range: NSRange(location: 0, length: source.length)).compactMap { match in
            func capture(_ i: Int) -> String? {
                let range = match.range(at: i)
                return range.location == NSNotFound ? nil : source.substring(with: range)
            }
            guard let raw = capture(1) ?? capture(4) ?? capture(5) else { return nil }
            let label = capture(2) ?? capture(3) ?? ""
            let lower = raw.lowercased()
            if lower.hasPrefix("id:") || lower.hasPrefix("margin-graph:") {
                let card = lower.hasPrefix("margin-graph://note/")
                guard let id = UUID(uuidString: String(raw.suffix(36))),
                      let url = URL(string: "margin-graph://\(card ? "note" : "zettel")/\(id)") else { return nil }
                return Reference(range: match.range, label: label, url: url, targetId: id,
                                 targetKind: card ? .card : .zettel)
            }
            guard let url = URL(string: raw), url.host != nil else { return nil }
            return Reference(range: match.range, label: label, url: url, targetId: nil, targetKind: nil)
        }
    }

    public static func links(in note: ZettelNote) -> [ZettelLink] {
        var seen = Set<String>()
        return references(in: note.body + "\n" + note.excerpt).compactMap { reference in
            guard let id = reference.targetId, let kind = reference.targetKind,
                  kind == .card || id != note.id else { return nil }
            let link = ZettelLink(sourceId: note.id, targetId: id, targetKind: kind, label: reference.label)
            return seen.insert(link.id).inserted ? link : nil
        }
    }

    public static func attributed(_ text: String) -> AttributedString {
        let source = text as NSString
        var result = AttributedString()
        var offset = 0
        for reference in references(in: text) {
            result += AttributedString(source.substring(with: NSRange(location: offset, length: reference.range.location - offset)))
            var link = AttributedString(reference.label.isEmpty ? source.substring(with: reference.range) : reference.label)
            link.link = reference.url
            result += link
            offset = NSMaxRange(reference.range)
        }
        result += AttributedString(source.substring(from: offset))
        return result
    }
}
