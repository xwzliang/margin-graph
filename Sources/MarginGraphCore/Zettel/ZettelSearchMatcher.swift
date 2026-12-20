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

    public init(query: String) { self.init(query: query, literal: false) }

    init(query: String, literal: Bool) {
        terms = query.split(whereSeparator: \.isWhitespace).map(String.init)
        if literal {
            expression = nil
            return
        }
        // Anchor once. Retrying the lookaheads at every offset is quadratic on a miss.
        let pattern = terms.map { "(?=.*(?:\($0)))" }.joined()
        // A single term needs no lookahead. Let ICU seek its first match
        // instead of greedily walking back from the end of every passage.
        let regex = terms.count == 1 ? terms[0] : "\\A" + pattern
        expression = try? NSRegularExpression(pattern: regex, options: [.caseInsensitive, .dotMatchesLineSeparators])
    }

    // Trigrams preserve infix matches. Regex syntax or short terms need the exact matcher.
    var ftsQuery: String? {
        guard expression != nil else {
            // Literal completion queries can contain regex metacharacters (C++, [x]).
            // Leave short terms to the Unicode-aware final pass.
            let words = terms.filter { $0.count >= 3 && $0.allSatisfy { $0.isASCII && $0.isLetter } }
            return words.isEmpty ? nil : words.map { "\"\($0)\"" }.joined(separator: " AND ")
        }
        // Plain runs on either side of a wildcard are still mandatory.
        // Fall back for alternation, optional literals and other syntax.
        var literals = [Substring]()
        for term in terms {
            var body = term[...]
            if body.first == "^" { body = body.dropFirst() }
            if body.last == "$" { body = body.dropLast() }
            // Simple character classes consume exactly one character. As
            // with dots, literals on either side remain mandatory. Reject
            // escapes, nested classes, quantifiers and alternation.
            let plain = body.replacingOccurrences(of: #"\[[A-Za-z0-9-]+\]"#, with: ".", options: .regularExpression)
            let parts = plain.split(separator: ".", omittingEmptySubsequences: false)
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
