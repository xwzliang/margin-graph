import Foundation
#if os(macOS)
import CoreServices
#else
import UIKit
#endif

public protocol DictionaryProvider: Sendable {
    var id: String { get }
    var displayName: String { get }
    func lookup(_ query: String) -> [DictionaryEntry]
}

/// Queries Apple's built-in system dictionaries.
/// - macOS: reads definitions inline via `DCSCopyTextDefinition` (includes Oxford EN↔ZH when enabled in Dictionary.app).
/// - iOS/iPadOS: reports availability via `UIReferenceLibraryViewController.dictionaryHasDefinition(forTerm:)`;
///   the UI opens Apple's native dictionary sheet on tap.
public struct SystemDictionaryProvider: DictionaryProvider, Sendable {
    public let id = "apple.system"
    public let displayName = "Apple Dictionary"

    public init() {}

    public func lookup(_ query: String) -> [DictionaryEntry] {
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return [] }
        #if os(macOS)
        var candidates: [String] = [trimmed]
        let lower = trimmed.lowercased()
        if lower != trimmed { candidates.append(lower) }
        for candidate in candidates {
            if let raw = Self.copyTextDefinition(for: candidate) {
                return [Self.parseMacDefinition(raw, query: candidate)]
            }
        }
        return []
        #else
        return []
        #endif
    }

    #if os(macOS)
    public static func copyTextDefinition(for term: String) -> String? {
        guard !term.isEmpty else { return nil }
        let range = CFRange(location: 0, length: term.utf16.count)
        guard let cfString = DCSCopyTextDefinition(nil, term as CFString, range) else {
            return nil
        }
        let text = (cfString.takeRetainedValue() as String).trimmingCharacters(in: .whitespacesAndNewlines)
        return text.isEmpty ? nil : text
    }

    public static func hasDefinition(for term: String) -> Bool {
        copyTextDefinition(for: term) != nil
    }

    /// Formats the plain-text response returned by `DCSCopyTextDefinition` into a readable headword,
    /// optional phonetic transcription (`| ... |`), and separated definition lines.
    static func parseMacDefinition(_ raw: String, query: String) -> DictionaryEntry {
        var text = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        var headword = query
        var phonetic: String?

        // Apple dictionaries frequently start with: "headword | phonetic | ..."
        if let firstPipe = text.range(of: "|"),
           let secondPipe = text.range(of: "|", range: firstPipe.upperBound..<text.endIndex) {
            let leading = text[..<firstPipe.lowerBound].trimmingCharacters(in: .whitespacesAndNewlines)
            let mid = text[firstPipe.upperBound..<secondPipe.lowerBound].trimmingCharacters(in: .whitespacesAndNewlines)
            if !leading.isEmpty, leading.count <= 80, mid.count <= 80 {
                headword = leading
                phonetic = mid.isEmpty ? nil : mid
                text = text[secondPipe.upperBound...].trimmingCharacters(in: .whitespacesAndNewlines)
            }
        }

        // Split into readable lines around common sense markers while preserving order.
        let formatted = text
            .replacingOccurrences(of: #"\s+(?=(?:▶|•|▪︎|\d+\s|\([a-z]+\)\s))"#, with: "\n", options: .regularExpression)
            .components(separatedBy: .newlines)
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }

        return DictionaryEntry(
            id: "apple:\(query)",
            headword: headword,
            phonetic: phonetic,
            definitions: formatted.isEmpty ? [text] : formatted,
            sourceName: "Apple Dictionary",
            sourceKind: .appleSystem
        )
    }
    #else
    @MainActor
    public static func hasDefinition(for term: String) -> Bool {
        let trimmed = term.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return false }
        return UIReferenceLibraryViewController.dictionaryHasDefinition(forTerm: trimmed)
    }
    #endif
}
