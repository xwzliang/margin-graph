import Foundation

public enum NoteAbstractValidator {
    public struct ValidationResult: Equatable, Sendable {
        public let isCJK: Bool
        public let characterCount: Int
        public let wordCount: Int
        public let errorMessage: String?
        public var isValid: Bool { errorMessage == nil }
        public var limit: Int { isCJK ? 140 : 250 }
        public var exceedsLimit: Bool { characterCount > limit }
        public var counterText: String {
            isCJK ? "\(characterCount) / 6–140 chars"
                : "\(wordCount) \(wordCount == 1 ? "word" : "words") · \(characterCount) / 250 chars"
        }
    }

    private static let cjk = try! NSRegularExpression(
        pattern: #"[\u3040-\u30ff\u3400-\u4dbf\u4e00-\u9fff\uf900-\ufaff\uff66-\uff9f]"#
    )

    private static func singleParagraphTitle(_ title: String) -> (text: String, isCJK: Bool, limit: Int) {
        let isCJK = cjk.firstMatch(in: title, range: NSRange(title.startIndex..., in: title)) != nil
        let limit = isCJK ? 140 : 250
        let lines = title
            .components(separatedBy: .newlines)
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty }
        let singleParagraph = lines.joined(separator: isCJK ? "" : " ")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        return (singleParagraph, isCJK, limit)
    }

    /// Collapses newline characters into a single paragraph and automatically
    /// truncates titles exceeding the character limit (140 CJK / 250 Latin)
    /// so card titles fit cleanly without showing a character-limit warning.
    public static func normalizeCardTitle(_ title: String) -> String {
        let (singleParagraph, isCJK, limit) = singleParagraphTitle(title)
        guard singleParagraph.count > limit else { return singleParagraph }
        let prefix = String(singleParagraph.prefix(limit))
        if isCJK {
            return prefix.trimmingCharacters(in: .whitespacesAndNewlines)
        }
        let nextIndex = singleParagraph.index(singleParagraph.startIndex, offsetBy: limit)
        if nextIndex < singleParagraph.endIndex && !singleParagraph[nextIndex].isWhitespace,
           let lastSpace = prefix.lastIndex(where: \.isWhitespace) {
            let wholeWords = String(prefix[..<lastSpace]).trimmingCharacters(in: .whitespacesAndNewlines)
            if wholeWords.split(whereSeparator: \.isWhitespace).count >= 5 {
                return wholeWords
            }
        }
        return prefix.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    public static func validateAbstract(_ title: String) -> ValidationResult {
        validateMindMapCardTitle(title, hasExcerpt: false)
    }

    public static func validateMindMapCardTitle(_ title: String, hasExcerpt: Bool,
                                                original: NoteCard? = nil) -> ValidationResult {
        let (singleParagraph, isCJK, _) = singleParagraphTitle(title)
        let count = singleParagraph.count
        let words = singleParagraph.split(whereSeparator: \.isWhitespace).count
        let error: String?
        // Automatic image titles such as "Image · Page 1" predate the
        // length rule. Correcting OCR should never require retitling them.
        if let original, original.highlightPicHash?.isEmpty == false, original.title == title {
            error = nil
        } else if isCJK {
            error = count >= 6 ? nil : "\(count) chars. Use 6+ chars."
        } else if count == 0 && hasExcerpt {
            error = nil
        } else if words < 5 {
            error = "\(words) \(words == 1 ? "word" : "words"), \(count) chars. Use 5+ words."
        } else {
            error = nil
        }
        return .init(isCJK: isCJK, characterCount: count, wordCount: words, errorMessage: error)
    }

    public static func validateProjectNote(title: String, body: String) -> ValidationResult {
        let result = validateAbstract(title)
        let empty = result.characterCount == 0 && body.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        return .init(isCJK: result.isCJK, characterCount: result.characterCount, wordCount: result.wordCount,
                     errorMessage: empty ? "Enter a title or some content." : nil)
    }
}

public extension NoteCard {
    var hasExcerptContent: Bool {
        !highlightText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            || excerptSegments.contains { !$0.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
            || highlightPicHash?.isEmpty == false || mediaType == "video" || mediaType == "audio"
            || videoStartTime != nil
    }

    func validateEditedTitle(previous: NoteCard? = nil) throws {
        let allowsEmpty = hasExcerptContent && (previous?.isFleetingExcerpt ?? true)
        if let message = NoteAbstractValidator.validateMindMapCardTitle(title, hasExcerpt: allowsEmpty).errorMessage {
            throw ZettelValidationError(message: message)
        }
    }

    var isFleetingExcerpt: Bool {
        title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && hasExcerptContent
    }
}
