import Foundation

public enum NoteAbstractValidator {
    public struct ValidationResult: Equatable, Sendable {
        public let isCJK: Bool
        public let characterCount: Int
        public let wordCount: Int
        public let errorMessage: String?
        public var isValid: Bool { errorMessage == nil }
        public var counterText: String {
            isCJK ? "\(characterCount) / 6–140 chars"
                : "\(wordCount) \(wordCount == 1 ? "word" : "words") · \(characterCount) / 250 chars"
        }
    }

    private static let cjk = try! NSRegularExpression(
        pattern: #"[\u3040-\u30ff\u3400-\u4dbf\u4e00-\u9fff\uf900-\ufaff\uff66-\uff9f]"#
    )

    // A title may omit its final stop. Ignore periods inside tokens and
    // common abbreviations, but CJK sentences need no space between them.
    private static let abbreviations = try! NSRegularExpression(
        pattern: #"(?i)\b(?:e\.g|i\.e|mr|mrs|ms|dr|prof|vs|etc)\."#
    )
    private static let sentenceBreak = try! NSRegularExpression(
        pattern: #"(?:[。！？!?]|\.(?=[\s"'”’」』】）)\]]))[。！？!?.\s"'”’」』】）)\]]*[^\s。！？!?."'”’」』】）)\]]"#
    )

    private static func hasMultipleSentences(_ title: String) -> Bool {
        let text = abbreviations.stringByReplacingMatches(in: title, range: NSRange(title.startIndex..., in: title),
                                                         withTemplate: "abbr")
        return sentenceBreak.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)) != nil
    }

    public static func validateAbstract(_ title: String) -> ValidationResult {
        validateMindMapCardTitle(title, hasExcerpt: false)
    }

    public static func validateMindMapCardTitle(_ title: String, hasExcerpt: Bool,
                                                original: NoteCard? = nil) -> ValidationResult {
        let trimmed = title.trimmingCharacters(in: .whitespacesAndNewlines)
        let isCJK = cjk.firstMatch(in: trimmed, range: NSRange(trimmed.startIndex..., in: trimmed)) != nil
        let count = trimmed.count
        let words = trimmed.split(whereSeparator: \.isWhitespace).count
        let error: String?
        // Automatic image titles such as "Image · Page 1" predate the
        // sentence rule. Correcting OCR should never require retitling them.
        if let original, original.highlightPicHash?.isEmpty == false, original.title == title {
            error = nil
        } else if count <= 250 && hasMultipleSentences(trimmed) {
            error = "Use a single sentence for the title."
        } else if isCJK {
            error = (6...140).contains(count) ? nil : "\(count) chars. Use 6–140."
        } else if count == 0 && hasExcerpt {
            error = nil
        } else if words < 5 || count > 250 {
            error = "\(words) \(words == 1 ? "word" : "words"), \(count) chars. Use 5+ words and ≤250 chars."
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
