import Foundation

public struct BibTeXEntry: Identifiable, Equatable, Sendable {
    public let key: String
    public let type: String
    public let fields: [String: String]
    public let source: String
    public var id: String { key }

    public let title: String
    public let author: String

    init(key: String, type: String, fields: [String: String], source: String) {
        self.key = key
        self.type = type
        self.fields = fields
        self.source = source
        title = Self.visibleText(fields["title"] ?? "")
        author = Self.visibleText(fields["author"] ?? fields["editor"] ?? "")
    }

    public var year: String {
        fields["year"] ?? String((fields["date"] ?? "").prefix(4))
    }

    /// Strip grouping and common LaTeX punctuation for display. Keep the original BibTeX for saves.
    public static func visibleText(_ text: String) -> String {
        if !text.utf8.contains(where: { $0 == 38 || $0 == 123 || $0 == 125 || $0 == 92 }) {
            return text.trimmingCharacters(in: .whitespacesAndNewlines)
        }
        return text.replacingOccurrences(of: "&#39;", with: "'")
            .replacingOccurrences(of: "&amp;", with: "&")
            .replacingOccurrences(of: "{", with: "")
            .replacingOccurrences(of: "}", with: "")
            .replacingOccurrences(of: #"\\([&#%_$])"#, with: "$1", options: .regularExpression)
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }
}

public enum BibTeXError: LocalizedError {
    case malformed(String)
    case duplicate(String)
    case invalidEntry
    case changed(String)
    case keyChanged
    case invalidCitationKey
    case invalidEntryType
    case invalidFieldName(String)
    case duplicateField(String)

    public var errorDescription: String? {
        switch self {
        case .malformed(let entry): "Unclosed BibTeX entry near \(entry)."
        case .duplicate(let key): "The citation key “\(key)” already exists."
        case .invalidEntry: "Enter exactly one BibTeX entry with a citation key."
        case .changed(let key): "“\(key)” changed on disk. Reload the bibliography and try again."
        case .keyChanged: "Keep the existing citation key to preserve links from your notes."
        case .invalidCitationKey: "Enter a citation key without spaces, commas, or braces."
        case .invalidEntryType: "Enter an entry type such as book, article, or online."
        case .invalidFieldName(let name):
            name.isEmpty ? "Enter a name for each field." : "Start “\(name)” with a letter and use only letters, numbers, underscores, or hyphens."
        case .duplicateField(let name): "The field “\(name)” is already in this entry."
        }
    }
}

/// Edits replace byte ranges in the latest on-disk file, preserving untouched entries, comments,
/// macros, line endings, and Ebib's file-wide metadata.
public struct BibTeXLibrary: Sendable {
    private let bytes: [UInt8]
    private let records: [Record]
    public let entries: [BibTeXEntry]
    private let entriesByKey: [String: BibTeXEntry]
    private struct Record: Sendable {
        let range: Range<Int>
        let entry: BibTeXEntry
    }

    public func entry(forKey key: String) -> BibTeXEntry? {
        entriesByKey[key]
    }

    public init(source: String) throws {
        let bytes = Array(source.utf8)
        self.bytes = bytes
        var position = 0
        var records: [Record] = []
        var macros: [String: String] = [:]
        while position < bytes.count {
            if bytes[position] == 37 {
                position = Self.endOfLine(bytes, from: position)
                continue
            }
            guard bytes[position] == 64 else {
                position += 1
                continue
            }
            let start = position
            position += 1
            let typeStart = position
            while position < bytes.count, Self.isName(bytes[position]) { position += 1 }
            let type = Self.text(bytes, typeStart..<position).lowercased()
            Self.skipWhitespace(bytes, position: &position, end: bytes.count)
            guard !type.isEmpty, position < bytes.count, bytes[position] == 123 || bytes[position] == 40 else {
                if type == "comment" { position = Self.endOfLine(bytes, from: position) }
                continue
            }
            let open = position
            guard let close = Self.entryEnd(bytes, open: open) else {
                throw BibTeXError.malformed(Self.text(bytes, start..<min(open + 40, bytes.count)))
            }
            position = close + 1
            if type == "preamble" || type == "comment" { continue }
            if type == "string" {
                for (name, value) in Self.fields(bytes, from: open + 1, to: close, macros: macros) {
                    macros[name] = value
                }
                continue
            }
            let comma = (open + 1..<close).first { bytes[$0] == 44 } ?? close
            let key = Self.text(bytes, open + 1..<comma).trimmingCharacters(in: .whitespacesAndNewlines)
            guard Self.validKey(key) else { continue }
            let entry = BibTeXEntry(key: key, type: type,
                fields: Self.fields(bytes, from: min(comma + 1, close), to: close, macros: macros),
                source: Self.text(bytes, start..<position))
            records.append(Record(range: start..<position, entry: entry))
        }
        self.records = records
        let parsedEntries = records.map(\.entry)
        self.entries = parsedEntries
        var byKey = [String: BibTeXEntry](minimumCapacity: parsedEntries.count)
        for entry in parsedEntries where byKey[entry.key] == nil {
            byKey[entry.key] = entry
        }
        self.entriesByKey = byKey
    }

    // Cache complete file parses only. Byte identity matters for replacement
    // ranges, even when two Unicode strings compare equal or a file's date
    // didn't change. Always reread coordinated files before an edit.
    private final class Parse {
        let library: BibTeXLibrary
        init(_ library: BibTeXLibrary) { self.library = library }
    }

    private struct FileCacheEntry: Sendable {
        let size: UInt64
        let modified: Date?
        let library: BibTeXLibrary
    }

    private static let fileCacheLock = NSLock()
    private nonisolated(unsafe) static var fileCache: [String: FileCacheEntry] = [:]

    private static func fileStamp(_ url: URL) -> (size: UInt64, modified: Date?)? {
        let path = url.standardizedFileURL.path
        guard let attrs = try? FileManager.default.attributesOfItem(atPath: path),
              let size = (attrs[.size] as? NSNumber)?.uint64Value else { return nil }
        return (size, attrs[.modificationDate] as? Date)
    }

    public static func invalidateCache(for url: URL) {
        let key = url.standardizedFileURL.path
        fileCacheLock.lock()
        fileCache.removeValue(forKey: key)
        fileCacheLock.unlock()
    }

    private static func cachedLibrary(for url: URL) -> BibTeXLibrary? {
        guard let stamp = fileStamp(url) else { return nil }
        let key = url.standardizedFileURL.path
        fileCacheLock.lock()
        let hit = fileCache[key]
        fileCacheLock.unlock()
        guard let hit, hit.size == stamp.size, hit.modified == stamp.modified else { return nil }
        return hit.library
    }

    private static func storeInFileCache(_ library: BibTeXLibrary, for url: URL, stamp: (size: UInt64, modified: Date?)?) {
        guard let stamp else { return }
        let key = url.standardizedFileURL.path
        fileCacheLock.lock()
        if fileCache.count > 16 {
            fileCache.removeAll(keepingCapacity: true)
        }
        fileCache[key] = FileCacheEntry(size: stamp.size, modified: stamp.modified, library: library)
        fileCacheLock.unlock()
    }

    private nonisolated(unsafe) static let parses: NSCache<NSData, Parse> = {
        let cache = NSCache<NSData, Parse>()
        cache.countLimit = 3
        cache.totalCostLimit = 6 * 1024 * 1024
        return cache
    }()

    static func parsedFile(_ source: String) throws -> Self {
        guard source.utf8.count <= parses.totalCostLimit else { return try Self(source: source) }
        let key = Data(source.utf8) as NSData
        if let hit = parses.object(forKey: key) { return hit.library }
        let library = try Self(source: source)
        parses.setObject(Parse(library), forKey: key, cost: key.length)
        return library
    }

    public static func load(_ url: URL) throws -> Self {
        if let cached = cachedLibrary(for: url) { return cached }
        let stamp = fileStamp(url)
        let library = try parsedFile(String(contentsOf: url, encoding: .utf8))
        storeInFileCache(library, for: url, stamp: stamp)
        return library
    }

    /// Fast O(1) cached or single-entry scan for a known citation key.
    /// Avoids parsing hundreds/thousands of unrelated entries on linked-BibTeX lookup.
    public static func findEntry(key: String, in url: URL) throws -> BibTeXEntry? {
        guard validKey(key) else { return nil }
        if let cached = cachedLibrary(for: url) {
            return cached.entry(forKey: key)
        }
        let stamp = fileStamp(url)
        let data = try Data(contentsOf: url)
        let bytes = [UInt8](data)
        // Only take the direct single-entry fast path when the file has no @string macros.
        let keyBytes = Array(key.utf8)
        var hasMacros = false
        var pos = 0
        while pos < bytes.count {
            if bytes[pos] == 37 {
                pos = endOfLine(bytes, from: pos)
                continue
            }
            guard bytes[pos] == 64 else {
                pos += 1
                continue
            }
            let start = pos
            pos += 1
            let typeStart = pos
            while pos < bytes.count, isName(bytes[pos]) { pos += 1 }
            let typeLen = pos - typeStart
            if typeLen == 6 {
                let isString =
                    (bytes[typeStart] | 32) == 115 &&
                    (bytes[typeStart + 1] | 32) == 116 &&
                    (bytes[typeStart + 2] | 32) == 114 &&
                    (bytes[typeStart + 3] | 32) == 105 &&
                    (bytes[typeStart + 4] | 32) == 110 &&
                    (bytes[typeStart + 5] | 32) == 103
                if isString { hasMacros = true; break }
            }
            skipWhitespace(bytes, position: &pos, end: bytes.count)
            guard typeLen > 0, pos < bytes.count, bytes[pos] == 123 || bytes[pos] == 40 else {
                continue
            }
            let open = pos
            guard let close = entryEnd(bytes, open: open) else { break }
            pos = close + 1
            // Compare trimmed entry key against keyBytes without allocating String.
            var ks = open + 1
            skipWhitespace(bytes, position: &ks, end: close)
            var ke = ks
            while ke < close, bytes[ke] != 44 { ke += 1 }
            while ke > ks, isWhitespace(bytes[ke - 1]) { ke -= 1 }
            if ke - ks == keyBytes.count && bytes[ks..<ke].elementsEqual(keyBytes) {
                let entryText = text(bytes, start..<pos)
                if let entry = try? Self(source: entryText).entry(forKey: key) {
                    return entry
                }
            }
        }
        if !hasMacros {
            // Scanned cleanly without finding the key — avoid a second full parse if absent.
            return nil
        }
        let library = try parsedFile(String(decoding: data, as: UTF8.self))
        storeInFileCache(library, for: url, stamp: stamp)
        return library.entry(forKey: key)
    }

    public static func entry(_ source: String) throws -> BibTeXEntry {
        let parsed = try Self(source: source)
        guard let entry = parsed.entries.first, parsed.entries.count == 1,
              entry.source == source.trimmingCharacters(in: .whitespacesAndNewlines) else {
            throw BibTeXError.invalidEntry
        }
        return entry
    }

    /// A citation key can be used in both BibTeX and Org's cite:&key form.
    public static func validKey(_ value: String) -> Bool {
        !value.isEmpty && value.unicodeScalars.allSatisfy {
            CharacterSet.alphanumerics.contains($0) || "_-.:+/@!?*".unicodeScalars.contains($0)
        }
    }

    public static func rendered(type: String, key: String, fields: [String: String]) -> String {
        let lines = fields.keys.sorted().compactMap { name -> String? in
            guard let value = fields[name], !value.isEmpty else { return nil }
            // Plain lookup text can include literal braces and percent characters.
            let escaped = value.replacingOccurrences(of: #"([{}%])"#, with: #"\\$1"#, options: .regularExpression)
            return "    \(name) = {\(escaped)}"
        }
        return "@\(type){\(key),\n" + lines.joined(separator: ",\n") + "\n}"
    }

    /// Keep the existing Ebib attachments and edit only the file property of this entry.
    public static func attachingPDF(_ pdf: URL, to entry: BibTeXEntry, bibliography: URL) throws -> BibTeXEntry {
        guard pdf.isFileURL, pdf.pathExtension.lowercased() == "pdf" else { return entry }
        let canonical = pdf.standardizedFileURL.resolvingSymlinksInPath()
        if ReferenceStudyMatcher.pdfAttachments(for: entry, bibliography: bibliography)
            .contains(where: { $0.resolvingSymlinksInPath() == canonical }) {
            return entry
        }
        var bytes = Array(entry.source.utf8)
        guard let open = bytes.firstIndex(where: { $0 == 123 || $0 == 40 }),
              let close = entryEnd(bytes, open: open) else { throw BibTeXError.invalidEntry }
        let comma = (open + 1..<close).first { bytes[$0] == 44 }
        var fileRange: Range<Int>?
        if let comma {
            _ = fields(bytes, from: comma + 1, to: close, macros: [:]) { field, _ in
                if field.name == "file" { fileRange = field.value }
            }
        }
        let path = pdf.path.contains(";") || pdf.path.contains(where: \.isNewline)
            ? pdf.absoluteString.replacingOccurrences(of: ";", with: "%3B") : pdf.standardizedFileURL.path
        let escaped = path.replacingOccurrences(of: #"([{}])"#, with: #"\\$1"#, options: .regularExpression)
        if let fileRange {
            let previous = entry.fields["file"]?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            let prefix = previous.isEmpty ? "" : previous + "; "
            bytes.replaceSubrange(fileRange, with: "{\(prefix)\(escaped)}".utf8)
        } else {
            let newline = entry.source.contains("\r\n") ? "\r\n" : "\n"
            let offset = comma.map { $0 + 1 } ?? close
            let separator = comma == nil ? "," : ""
            let padding = comma == nil || (bytes[offset] != 10 && bytes[offset] != 13) ? newline : ""
            let insertion = "\(separator)\(newline)    file = {\(escaped)},\(padding)"
            bytes.insert(contentsOf: insertion.utf8, at: offset)
        }
        return try Self.entry(String(decoding: bytes, as: UTF8.self))
    }

    public static func save(_ entry: BibTeXEntry, replacing original: BibTeXEntry? = nil, in url: URL) throws {
        defer { invalidateCache(for: url) }
        try coordinate(url) { actualURL in
            let current = try parsedFile(String(contentsOf: actualURL, encoding: .utf8))
            return try current.saving(entry, replacing: original)
        }
    }

    func saving(_ entry: BibTeXEntry, replacing original: BibTeXEntry?) throws -> Data {
        if let original {
            guard entry.key == original.key else { throw BibTeXError.keyChanged }
            return try replacing(original, with: entry.source)
        }
        guard !records.contains(where: { $0.entry.key == entry.key }) else {
            throw BibTeXError.duplicate(entry.key)
        }
        if bytes.isEmpty { return Data((entry.source + "\n").utf8) }
        let newline = bytes.last == 10 ? "\n" : "\n\n"
        return Data(bytes + Array((newline + entry.source + "\n").utf8))
    }

    public static func delete(_ entry: BibTeXEntry, from url: URL) throws {
        defer { invalidateCache(for: url) }
        try coordinate(url) { try parsedFile(String(contentsOf: $0, encoding: .utf8)).deleting(entry) }
    }

    func deleting(_ entry: BibTeXEntry) throws -> Data {
        try replacing(entry, with: "")
    }

    private static func coordinate(_ url: URL, edit: (URL) throws -> Data) throws {
        var error: NSError?
        var editError: Error?
        NSFileCoordinator().coordinate(writingItemAt: url, options: .forReplacing, error: &error) { target in
            do { try edit(target).write(to: target, options: .atomic) }
            catch { editError = error }
        }
        if let editError { throw editError }
        if let error { throw error }
    }

    private func replacing(_ original: BibTeXEntry, with content: String) throws -> Data {
        let matches = records.filter { $0.entry.key == original.key }
        guard matches.count < 2 else { throw BibTeXError.duplicate(original.key) }
        guard let record = matches.first, record.entry.source == original.source else {
            throw BibTeXError.changed(original.key)
        }
        var result = bytes
        result.replaceSubrange(record.range, with: content.utf8)
        return Data(result)
    }

    static func entryEnd(_ bytes: [UInt8], open: Int) -> Int? {
        let close: UInt8 = bytes[open] == 123 ? 125 : 41
        var position = open + 1
        var braces = 0
        var quoted = false
        while position < bytes.count {
            switch bytes[position] {
            case 92: position += 2; continue
            case 37 where braces == 0 && !quoted:
                position = endOfLine(bytes, from: position)
                continue
            case 34 where braces == 0: quoted.toggle()
            case 123: braces += 1
            case 125 where braces > 0: braces -= 1
            case close where braces == 0 && !quoted: return position
            default: break
            }
            position += 1
        }
        return nil
    }

    struct FieldRange {
        let name: String
        let label: Range<Int>
        let value: Range<Int>
    }

    static func fields(_ bytes: [UInt8], from start: Int, to end: Int,
                               macros: [String: String],
                               recordRange: ((FieldRange, String) -> Void)? = nil) -> [String: String] {
        var position = start
        var output: [String: String] = [:]
        while position < end {
            skipWhitespace(bytes, position: &position, end: end)
            if position == end { break }
            if bytes[position] == 37 {
                position = min(end, endOfLine(bytes, from: position))
                continue
            }
            if bytes[position] == 44 { position += 1; continue }
            let nameStart = position
            while position < end, isName(bytes[position]) { position += 1 }
            let nameRange = nameStart..<position
            let name = text(bytes, nameRange).lowercased()
            skipWhitespace(bytes, position: &position, end: end)
            guard !name.isEmpty, position < end, bytes[position] == 61 else { break }
            position += 1
            skipWhitespace(bytes, position: &position, end: end)
            let valueStart = position
            var valueEnd = position
            var pieces: [String] = []
            repeat {
                skipWhitespace(bytes, position: &position, end: end)
                guard position < end else { break }
                pieces.append(fieldValue(bytes, position: &position, end: end, macros: macros))
                valueEnd = position
                skipWhitespace(bytes, position: &position, end: end)
                guard position < end, bytes[position] == 35 else { break }
                position += 1
            } while true
            let value = pieces.joined()
            output[name] = value
            recordRange?(FieldRange(name: name, label: nameRange, value: valueStart..<valueEnd), value)
        }
        return output
    }

    private static func fieldValue(_ bytes: [UInt8], position: inout Int, end: Int,
                                   macros: [String: String]) -> String {
        let first = bytes[position]
        guard first == 34 || first == 123 else {
            let start = position
            while position < end, !isWhitespace(bytes[position]), ![35, 37, 44].contains(bytes[position]) {
                position += 1
            }
            let token = text(bytes, start..<position)
            return macros[token.lowercased()] ?? token
        }
        position += 1
        let start = position
        var braces = 0
        while position < end {
            switch bytes[position] {
            case 92: position = min(end, position + 2); continue
            case 123: braces += 1
            case 125 where braces > 0: braces -= 1
            case 125 where first == 123, 34 where first == 34 && braces == 0:
                let value = text(bytes, start..<position)
                position += 1
                return value
            default: break
            }
            position += 1
        }
        return text(bytes, start..<position)
    }

    static func isName(_ byte: UInt8) -> Bool {
        (65...90).contains(byte) || (97...122).contains(byte) || (48...57).contains(byte) ||
            byte == 95 || byte == 45
    }

    static func isWhitespace(_ byte: UInt8) -> Bool {
        byte == 32 || byte == 9 || byte == 10 || byte == 13
    }

    private static func skipWhitespace(_ bytes: [UInt8], position: inout Int, end: Int) {
        while position < end, isWhitespace(bytes[position]) { position += 1 }
    }

    static func endOfLine(_ bytes: [UInt8], from start: Int) -> Int {
        var end = start
        while end < bytes.count, bytes[end] != 10 { end += 1 }
        return end
    }

    static func text(_ bytes: [UInt8], _ range: Range<Int>) -> String {
        String(decoding: bytes[range], as: UTF8.self)
    }
}
