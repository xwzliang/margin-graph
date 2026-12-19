import Foundation

public enum ZettelSearchScope: Sendable {
    case all, allIncludingFleeting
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
        // Plain runs on either side of a wildcard are still mandatory.
        // Fall back for alternation, optional literals and other syntax.
        var literals = [Substring]()
        for term in terms {
            let parts = term.split(separator: ".", omittingEmptySubsequences: false)
            var required = [Substring]()
            for (index, part) in parts.enumerated() {
                var run = part
                if index > 0, run.first == "*" || run.first == "+" { run = run.dropFirst() }
                guard run.allSatisfy({ $0.isASCII && ($0.isLetter || $0.isNumber) }) else {
                    required.removeAll()
                    break
                }
                if run.count >= 3 { required.append(run) }
            }
            literals += required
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
        matches([note.title, note.body, note.excerpt, note.tags.joined(separator: " ")].joined(separator: "\n"))
    }
}
