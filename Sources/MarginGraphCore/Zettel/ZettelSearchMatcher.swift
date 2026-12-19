import Foundation

public enum ZettelSearchScope: Sendable {
    case all
    case kind(ZettelNoteKind)
    case permanent(includeLiterature: Bool)
    case project(UUID)
}

public struct ZettelSearchMatcher: Sendable {
    private let terms: [String]
    private let expression: NSRegularExpression?

    public init(query: String) {
        terms = query.split(whereSeparator: \.isWhitespace).map(String.init)
        // Anchor once. Retrying the lookaheads at every offset is quadratic on a miss.
        let pattern = terms.map { "(?=.*(?:\($0)))" }.joined()
        expression = try? NSRegularExpression(pattern: "\\A" + pattern, options: [.caseInsensitive, .dotMatchesLineSeparators])
    }

    // Trigrams preserve infix matches. Regex syntax or short terms need the exact matcher.
    var ftsQuery: String? {
        guard expression != nil else { return nil }
        let literals = terms.filter {
            $0.count >= 3 && $0.allSatisfy { $0.isASCII && ($0.isLetter || $0.isNumber) }
        }
        return literals.isEmpty ? nil : literals.map { "\"\($0)\"" }.joined(separator: " AND ")
    }

    public func matches(_ text: String) -> Bool {
        guard let expression else {
            return terms.allSatisfy { text.range(of: $0, options: .caseInsensitive) != nil }
        }
        return expression.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)) != nil
    }

    public func matches(_ note: ZettelNote) -> Bool {
        note.kind != .fleeting && matches([note.title, note.body, note.excerpt, note.tags.joined(separator: " ")].joined(separator: "\n"))
    }
}
