import CoreGraphics
import Foundation
import NaturalLanguage

public enum DictionaryDirection: String, Codable, CaseIterable, Sendable {
    case englishToChinese
    case chineseToEnglish
    case general

    public var badge: String {
        switch self {
        case .englishToChinese: return "EN→ZH"
        case .chineseToEnglish: return "ZH→EN"
        case .general: return "Multi"
        }
    }

    public var displayName: String {
        switch self {
        case .englishToChinese: return "English → Chinese"
        case .chineseToEnglish: return "Chinese → English"
        case .general: return "General / Multilingual"
        }
    }
}

public enum DictionarySourceKind: String, Codable, Sendable {
    case appleSystem
    case ecdict
    case cedict
    case sqlitePack
}

public struct DictionaryEntry: Identifiable, Equatable, Sendable {
    public let id: String
    public let headword: String
    public let phonetic: String?
    public let traditional: String?
    public let definitions: [String]
    public let englishDefinitions: [String]
    public let tags: [String]
    public let sourceName: String
    public let sourceKind: DictionarySourceKind

    public init(
        id: String = UUID().uuidString,
        headword: String,
        phonetic: String? = nil,
        traditional: String? = nil,
        definitions: [String],
        englishDefinitions: [String] = [],
        tags: [String] = [],
        sourceName: String,
        sourceKind: DictionarySourceKind
    ) {
        self.id = id
        self.headword = headword
        self.phonetic = phonetic
        self.traditional = traditional
        self.definitions = definitions
        self.englishDefinitions = englishDefinitions
        self.tags = tags
        self.sourceName = sourceName
        self.sourceKind = sourceKind
    }

    public var copyText: String {
        var lines: [String] = []
        var header = headword
        if let traditional, !traditional.isEmpty, traditional != headword {
            header += " (\(traditional))"
        }
        if let phonetic, !phonetic.isEmpty {
            header += " [\(phonetic)]"
        }
        lines.append(header)
        lines.append(contentsOf: definitions)
        if !englishDefinitions.isEmpty {
            lines.append(contentsOf: englishDefinitions)
        }
        return lines.joined(separator: "\n")
    }
}

public struct DictionaryLookupRequest: Identifiable, Equatable, Sendable {
    public let id: UUID
    public let term: String
    public let anchorFrame: CGRect
    public let initialResult: DictionaryLookupResult?

    public init(
        id: UUID = UUID(),
        term: String,
        anchorFrame: CGRect,
        initialResult: DictionaryLookupResult? = nil
    ) {
        self.id = id
        self.term = term
        self.anchorFrame = anchorFrame
        self.initialResult = initialResult
    }
}

public struct DictionaryLookupResult: Equatable, Sendable {
    public let query: String
    public let normalizedQuery: String
    public let matchedQuery: String?
    public let usedLemmaFallback: Bool
    public let entries: [DictionaryEntry]
    public let hasAppleDefinition: Bool

    public init(
        query: String,
        normalizedQuery: String,
        matchedQuery: String? = nil,
        usedLemmaFallback: Bool = false,
        entries: [DictionaryEntry],
        hasAppleDefinition: Bool = false
    ) {
        self.query = query
        self.normalizedQuery = normalizedQuery
        self.matchedQuery = matchedQuery
        self.usedLemmaFallback = usedLemmaFallback
        self.entries = entries
        self.hasAppleDefinition = hasAppleDefinition
    }
}

public struct DictionaryPackInfo: Identifiable, Codable, Equatable, Sendable {
    public let id: String
    public var name: String
    public var direction: DictionaryDirection
    public var kind: DictionarySourceKind
    public var license: String
    public var attribution: String
    public var entryCount: Int
    public var fileName: String
    public var fileSizeBytes: Int64
    public var installedAt: Date
    public var isEnabled: Bool
    public var catalogID: String?

    public init(
        id: String,
        name: String,
        direction: DictionaryDirection,
        kind: DictionarySourceKind,
        license: String,
        attribution: String,
        entryCount: Int,
        fileName: String,
        fileSizeBytes: Int64,
        installedAt: Date = Date(),
        isEnabled: Bool = true,
        catalogID: String? = nil
    ) {
        self.id = id
        self.name = name
        self.direction = direction
        self.kind = kind
        self.license = license
        self.attribution = attribution
        self.entryCount = entryCount
        self.fileName = fileName
        self.fileSizeBytes = fileSizeBytes
        self.installedAt = installedAt
        self.isEnabled = isEnabled
        self.catalogID = catalogID
    }
}

public struct DictionaryCatalogItem: Identifiable, Equatable, Sendable {
    public let id: String
    public let name: String
    public let direction: DictionaryDirection
    public let kind: DictionarySourceKind
    public let summary: String
    public let license: String
    public let attribution: String
    public let downloadURL: URL
    public let approximateBytes: Int64
    public let fileName: String

    public init(
        id: String,
        name: String,
        direction: DictionaryDirection,
        kind: DictionarySourceKind,
        summary: String,
        license: String,
        attribution: String,
        downloadURL: URL,
        approximateBytes: Int64,
        fileName: String
    ) {
        self.id = id
        self.name = name
        self.direction = direction
        self.kind = kind
        self.summary = summary
        self.license = license
        self.attribution = attribution
        self.downloadURL = downloadURL
        self.approximateBytes = approximateBytes
        self.fileName = fileName
    }
}

public enum DictionaryCatalog {
    public static let availablePacks: [DictionaryCatalogItem] = [
        DictionaryCatalogItem(
            id: "cedict-zh-en",
            name: "CC-CEDICT",
            direction: .chineseToEnglish,
            kind: .cedict,
            summary: "Collaborative Chinese–English dictionary (~125k entries) with pinyin and traditional forms.",
            license: "CC BY-SA 4.0",
            attribution: "MDBG CC-CEDICT",
            downloadURL: URL(string: "https://www.mdbg.net/chinese/export/cedict/cedict_1_0_ts_utf-8_mdbg.txt.gz")!,
            approximateBytes: 3_992_985,
            fileName: "cc-cedict.sqlite"
        ),
        DictionaryCatalogItem(
            id: "ecdict-en-zh",
            name: "ECDICT",
            direction: .englishToChinese,
            kind: .ecdict,
            summary: "Open-source English–Chinese dictionary (~770k entries) with phonetics, word forms, and exam tags.",
            license: "MIT",
            attribution: "skywind3000/ECDICT",
            downloadURL: URL(string: "https://raw.githubusercontent.com/skywind3000/ECDICT/master/ecdict.csv")!,
            approximateBytes: 66_009_548,
            fileName: "ecdict.sqlite"
        )
    ]
}

public enum DictionaryTextNormalizer {
    private static let trimCharacters: CharacterSet = {
        var set = CharacterSet.whitespacesAndNewlines
        set.formUnion(.punctuationCharacters)
        set.insert(charactersIn: "“”‘’「」『』《》〈〉【】（）()[]{}<>.,;:!?\"'—–-·•…")
        return set
    }()

    /// Cleans a PDF/EPUB text selection for dictionary lookup (repairs line-wrap hyphens, trims quotes/punctuation).
    public static func normalize(_ raw: String) -> String {
        var text = raw.replacingOccurrences(of: "\u{00AD}", with: "")
        // Repair PDF hyphenated line wraps like "ex-\nample" -> "example"
        text = text.replacingOccurrences(of: #"([A-Za-z])-\s*\r?\n\s*([A-Za-z])"#, with: "$1$2", options: .regularExpression)
        text = text.replacingOccurrences(of: #"[\r\n\t]+"#, with: " ", options: .regularExpression)
        text = text.replacingOccurrences(of: #"\s{2,}"#, with: " ", options: .regularExpression)
        text = text.trimmingCharacters(in: trimCharacters)
        return text
    }

    public static func containsChinese(_ text: String) -> Bool {
        for scalar in text.unicodeScalars {
            let v = scalar.value
            if (0x4E00...0x9FFF).contains(v)
                || (0x3400...0x4DBF).contains(v)
                || (0x20000...0x2A6DF).contains(v)
                || (0x2A700...0x2B73F).contains(v)
                || (0x2B740...0x2B81F).contains(v)
                || (0xF900...0xFAFF).contains(v)
            {
                return true
            }
        }
        return false
    }

    /// Returns the base lemma for a single inflected English word, or nil if unchanged.
    public static func lemmatize(_ text: String) -> String? {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, !containsChinese(trimmed), !trimmed.contains(" ") else { return nil }
        let tagger = NLTagger(tagSchemes: [.lemma])
        tagger.string = trimmed
        let (tag, _) = tagger.tag(at: trimmed.startIndex, unit: .word, scheme: .lemma)
        guard let lemma = tag?.rawValue.trimmingCharacters(in: .whitespacesAndNewlines),
              !lemma.isEmpty,
              lemma.lowercased() != trimmed.lowercased() else {
            return nil
        }
        return lemma
    }

    private static let toneTable: [Character: [Character]] = [
        "a": ["ā", "á", "ǎ", "à", "a"],
        "e": ["ē", "é", "ě", "è", "e"],
        "i": ["ī", "í", "ǐ", "ì", "i"],
        "o": ["ō", "ó", "ǒ", "ò", "o"],
        "u": ["ū", "ú", "ǔ", "ù", "u"],
        "ü": ["ǖ", "ǘ", "ǚ", "ǜ", "ü"],
        "A": ["Ā", "Á", "Ǎ", "À", "A"],
        "E": ["Ē", "É", "Ě", "È", "E"],
        "I": ["Ī", "Í", "Ǐ", "Ì", "I"],
        "O": ["Ō", "Ó", "Ǒ", "Ò", "O"],
        "U": ["Ū", "Ú", "Ǔ", "Ù", "U"],
        "Ü": ["Ǖ", "Ǘ", "Ǚ", "Ǜ", "Ü"]
    ]

    /// Converts CC-CEDICT numeric pinyin (e.g. "zhong1 guo2", "nv3", "lu:4") into tone-marked pinyin.
    public static func pinyinWithToneMarks(from numeric: String) -> String {
        let parts = numeric.split(separator: " ").map(String.init)
        return parts.map { convertPinyinSyllable($0) }.joined(separator: " ")
    }

    private static func convertPinyinSyllable(_ raw: String) -> String {
        var syllable = raw.replacingOccurrences(of: "u:", with: "ü")
            .replacingOccurrences(of: "U:", with: "Ü")
            .replacingOccurrences(of: "v", with: "ü")
            .replacingOccurrences(of: "V", with: "Ü")
        guard let last = syllable.last, let toneDigit = last.wholeNumberValue, (1...5).contains(toneDigit),
              syllable.count > 1 else {
            return raw
        }
        syllable.removeLast()
        if toneDigit == 5 { return syllable }
        let chars = Array(syllable)
        let toneIndex = toneDigit - 1

        // Standard pinyin tone mark rules:
        // 1. 'a' or 'e' always receives the mark
        // 2. 'ou' puts the mark on 'o'
        // 3. Otherwise the last vowel receives the mark
        var targetIndex: Int?
        if let idx = chars.firstIndex(where: { $0 == "a" || $0 == "A" || $0 == "e" || $0 == "E" }) {
            targetIndex = idx
        } else if let idx = (0..<max(0, chars.count - 1)).first(where: {
            (chars[$0] == "o" || chars[$0] == "O") && (chars[$0 + 1] == "u" || chars[$0 + 1] == "U")
        }) {
            targetIndex = idx
        } else if let idx = chars.lastIndex(where: { toneTable[$0] != nil }) {
            targetIndex = idx
        }

        guard let index = targetIndex, let replacements = toneTable[chars[index]] else {
            return syllable
        }
        var mutable = chars
        mutable[index] = replacements[toneIndex]
        return String(mutable)
    }

    public static func expandECDICTTags(_ rawTag: String) -> [String] {
        let map: [String: String] = [
            "zk": "中考",
            "gk": "高考",
            "ky": "考研",
            "cet4": "CET-4",
            "cet6": "CET-6",
            "toefl": "TOEFL",
            "ielts": "IELTS",
            "gre": "GRE"
        ]
        return rawTag
            .split(whereSeparator: { $0 == " " || $0 == "," || $0 == ";" })
            .map { token in
                let lower = token.lowercased()
                return map[lower] ?? token.uppercased()
            }
            .filter { !$0.isEmpty }
    }

    public static func formatByteCount(_ bytes: Int64) -> String {
        let formatter = ByteCountFormatter()
        formatter.allowedUnits = [.useKB, .useMB, .useGB]
        formatter.countStyle = .file
        return formatter.string(fromByteCount: bytes)
    }
}
