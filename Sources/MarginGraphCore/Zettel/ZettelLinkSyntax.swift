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

extension ZettelNote {
    var orgLink: String {
        let label = (title.isEmpty ? String(body.prefix(64)) : title)
            .replacingOccurrences(of: "]", with: "）")
            .split(whereSeparator: \.isNewline).joined(separator: " ")
        return ZettelLinkSyntax.orgLink(id: id, label: label)
    }
}

struct ZettelConnection: Identifiable, Sendable {
    let id: UUID
    let title: String
    let icon: String
    let source: String?
    let snippet: String

    // Slice only after resolving every token on the line. Cutting a raw
    // UTF-16 range first can expose half an ID or split a composed character.
    static func context(in text: String, target: UUID, resolve: (UUID) throws -> String?) rethrows -> String {
        var previous = ""
        for line in text.split(whereSeparator: \.isNewline) {
            defer { previous = String(line) }
            let string = String(line)
            guard string.localizedCaseInsensitiveContains(target.uuidString) else { continue }
            let refs = ZettelLinkSyntax.references(in: string)
            guard let hit = refs.first(where: { $0.targetId == target }) else { continue }
            var before = "", after = ""
            let raw = string as NSString
            var offset = 0
            for ref in refs {
                let gap = raw.substring(with: NSRange(location: offset, length: ref.range.location - offset))
                let fallback = ref.label.isEmpty ? (ref.targetId == nil ? ref.url.absoluteString : "Unavailable note") : ref.label
                let label = try ref.targetId.flatMap(resolve) ?? fallback
                if ref.range.location < hit.range.location { before += gap + label }
                else if ref.range == hit.range { before += gap; after += label }
                else { after += gap + label }
                offset = NSMaxRange(ref.range)
            }
            after += raw.substring(from: offset)
            // The picker appends a link on a line of its own. Include the
            // preceding comment when the line would only repeat the title.
            if raw.length == hit.range.length, !previous.isEmpty {
                before = NoteTextLinks.displayText(previous) + " · "
            }
            let prefix = before.suffix(36)
            let suffix = after.prefix(128)
            return ((prefix.startIndex != before.startIndex ? "…" : "") + prefix + suffix +
                    (suffix.endIndex != after.endIndex ? "…" : ""))
                .split(whereSeparator: \.isWhitespace).joined(separator: " ")
        }
        return ""
    }
}
