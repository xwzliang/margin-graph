import Foundation
import SQLite3
import zlib

private let sqliteTransient = unsafeBitCast(-1, to: sqlite3_destructor_type.self)

public enum DictionaryStoreError: LocalizedError, Sendable {
    case openFailed(String)
    case queryFailed(String)
    case invalidFormat(String)
    case decompressionFailed(String)

    public var errorDescription: String? {
        switch self {
        case .openFailed(let message): return "Could not open dictionary database: \(message)"
        case .queryFailed(let message): return "Dictionary query failed: \(message)"
        case .invalidFormat(let message): return "Unsupported dictionary format: \(message)"
        case .decompressionFailed(let message): return "Could not decompress dictionary archive: \(message)"
        }
    }
}

/// Reads and builds compact, indexed offline dictionary SQLite files.
/// Supports both MarginGraph's unified `entries` schema and ECDICT's native `stardict` SQLite schema.
public final class SQLiteDictionaryStore: @unchecked Sendable {
    private enum Schema {
        case unifiedEntries
        case ecdictStardict
    }

    public let fileURL: URL
    public let sourceName: String
    public let sourceKind: DictionarySourceKind
    public let direction: DictionaryDirection

    private var db: OpaquePointer?
    private let schema: Schema
    private let lock = NSRecursiveLock()

    public init(
        fileURL: URL,
        sourceName: String,
        sourceKind: DictionarySourceKind,
        direction: DictionaryDirection
    ) throws {
        self.fileURL = fileURL
        self.sourceName = sourceName
        self.sourceKind = sourceKind
        self.direction = direction

        var handle: OpaquePointer?
        let rc = sqlite3_open_v2(fileURL.path, &handle, SQLITE_OPEN_READONLY, nil)
        guard rc == SQLITE_OK, let opened = handle else {
            let msg = handle.map { String(cString: sqlite3_errmsg($0)) } ?? "code \(rc)"
            if let handle { sqlite3_close(handle) }
            throw DictionaryStoreError.openFailed(msg)
        }
        self.db = opened
        sqlite3_busy_timeout(opened, 5000)

        let tables = Self.tableNames(in: opened)
        if tables.contains("entries") {
            self.schema = .unifiedEntries
        } else if tables.contains("stardict") {
            self.schema = .ecdictStardict
        } else {
            sqlite3_close(opened)
            self.db = nil
            throw DictionaryStoreError.invalidFormat("SQLite file must contain an 'entries' or 'stardict' table.")
        }
    }

    deinit {
        lock.lock()
        if let db {
            sqlite3_close(db)
            self.db = nil
        }
        lock.unlock()
    }

    public func lookup(_ query: String, limit: Int = 8) -> [DictionaryEntry] {
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return [] }

        lock.lock()
        defer { lock.unlock() }
        guard let db else { return [] }

        let isChinese = DictionaryTextNormalizer.containsChinese(trimmed)
        var results = queryExact(trimmed, isChinese: isChinese, in: db, limit: limit)

        // If ECDICT points this word to a base lemma via exchange (e.g. "0:run/1:d"), surface the lemma too.
        if !isChinese, let first = results.first, let lemma = extractLemma(for: trimmed, in: db),
           lemma.lowercased() != first.headword.lowercased() {
            let lemmaEntries = queryExact(lemma, isChinese: false, in: db, limit: 3)
            for entry in lemmaEntries where !results.contains(where: { $0.headword.lowercased() == entry.headword.lowercased() && $0.definitions == entry.definitions }) {
                results.append(entry)
            }
        }

        // Longest-prefix match for Chinese phrases selected without spaces (e.g. "图书馆里" -> "图书馆").
        if results.isEmpty && isChinese && trimmed.count > 1 {
            let maxPrefix = min(trimmed.count - 1, 12)
            for length in stride(from: maxPrefix, through: 1, by: -1) {
                let prefix = String(trimmed.prefix(length))
                let matches = queryExact(prefix, isChinese: true, in: db, limit: 5)
                if !matches.isEmpty {
                    results.append(contentsOf: matches)
                    break
                }
            }
        }

        return results
    }

    private func queryExact(_ term: String, isChinese: Bool, in db: OpaquePointer, limit: Int) -> [DictionaryEntry] {
        let sql: String
        switch schema {
        case .unifiedEntries:
            if isChinese {
                sql = """
                SELECT word, traditional, phonetic, translation, definition, tag
                FROM entries
                WHERE word = ? OR traditional = ?
                ORDER BY frequency DESC
                LIMIT ?;
                """
            } else {
                sql = """
                SELECT word, traditional, phonetic, translation, definition, tag
                FROM entries
                WHERE word_lower = ?
                ORDER BY frequency DESC
                LIMIT ?;
                """
            }
        case .ecdictStardict:
            sql = """
            SELECT word, NULL, phonetic, translation, definition, tag
            FROM stardict
            WHERE word = ? COLLATE NOCASE
            ORDER BY CASE WHEN frq > 0 THEN 0 ELSE 1 END, frq ASC
            LIMIT ?;
            """
        }

        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK, let stmt else { return [] }
        defer { sqlite3_finalize(stmt) }

        switch schema {
        case .unifiedEntries:
            if isChinese {
                sqlite3_bind_text(stmt, 1, term, -1, sqliteTransient)
                sqlite3_bind_text(stmt, 2, term, -1, sqliteTransient)
                sqlite3_bind_int(stmt, 3, Int32(limit))
            } else {
                sqlite3_bind_text(stmt, 1, term.lowercased(), -1, sqliteTransient)
                sqlite3_bind_int(stmt, 2, Int32(limit))
            }
        case .ecdictStardict:
            sqlite3_bind_text(stmt, 1, term, -1, sqliteTransient)
            sqlite3_bind_int(stmt, 2, Int32(limit))
        }

        var entries: [DictionaryEntry] = []
        var rowIndex = 0
        while sqlite3_step(stmt) == SQLITE_ROW {
            let word = Self.columnText(stmt, 0) ?? term
            let traditional = Self.columnText(stmt, 1)
            let phonetic = Self.columnText(stmt, 2)
            let translationRaw = Self.columnText(stmt, 3) ?? ""
            let definitionRaw = Self.columnText(stmt, 4) ?? ""
            let tagRaw = Self.columnText(stmt, 5) ?? ""

            let translations = Self.splitLines(translationRaw)
            let englishDefs = Self.splitLines(definitionRaw)
            let definitions = translations.isEmpty ? englishDefs : translations
            let extraEnglish = translations.isEmpty ? [] : englishDefs
            guard !definitions.isEmpty else { continue }

            let tags = tagRaw.isEmpty ? [] : DictionaryTextNormalizer.expandECDICTTags(tagRaw)
            entries.append(
                DictionaryEntry(
                    id: "\(sourceName):\(word):\(rowIndex)",
                    headword: word,
                    phonetic: phonetic?.isEmpty == true ? nil : phonetic,
                    traditional: traditional?.isEmpty == true ? nil : traditional,
                    definitions: definitions,
                    englishDefinitions: extraEnglish,
                    tags: tags,
                    sourceName: sourceName,
                    sourceKind: sourceKind
                )
            )
            rowIndex += 1
        }
        return entries
    }

    private func extractLemma(for term: String, in db: OpaquePointer) -> String? {
        let sql: String
        switch schema {
        case .unifiedEntries:
            sql = "SELECT exchange FROM entries WHERE word_lower = ? LIMIT 1;"
        case .ecdictStardict:
            sql = "SELECT exchange FROM stardict WHERE word = ? COLLATE NOCASE LIMIT 1;"
        }
        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK, let stmt else { return nil }
        defer { sqlite3_finalize(stmt) }
        sqlite3_bind_text(stmt, 1, schema == .unifiedEntries ? term.lowercased() : term, -1, sqliteTransient)
        guard sqlite3_step(stmt) == SQLITE_ROW, let exchange = Self.columnText(stmt, 0), !exchange.isEmpty else {
            return nil
        }
        for part in exchange.split(separator: "/") {
            if part.hasPrefix("0:") {
                let lemma = String(part.dropFirst(2)).trimmingCharacters(in: .whitespacesAndNewlines)
                return lemma.isEmpty ? nil : lemma
            }
        }
        return nil
    }

    private static func tableNames(in db: OpaquePointer) -> Set<String> {
        var names = Set<String>()
        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(db, "SELECT name FROM sqlite_master WHERE type='table';", -1, &stmt, nil) == SQLITE_OK,
              let stmt else { return names }
        defer { sqlite3_finalize(stmt) }
        while sqlite3_step(stmt) == SQLITE_ROW {
            if let name = columnText(stmt, 0) {
                names.insert(name)
            }
        }
        return names
    }

    private static func columnText(_ stmt: OpaquePointer, _ index: Int32) -> String? {
        guard let cStr = sqlite3_column_text(stmt, index) else { return nil }
        return String(cString: cStr)
    }

    private static func splitLines(_ raw: String) -> [String] {
        raw.replacingOccurrences(of: "\\n", with: "\n")
            .components(separatedBy: .newlines)
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
    }

    // MARK: - Builders / Importers

    /// Decompresses a gzip (`.gz`) buffer using system `zlib` (cross-platform macOS & iOS).
    public static func decompressGzip(_ data: Data) throws -> Data {
        guard data.count >= 2 else {
            throw DictionaryStoreError.decompressionFailed("Data is too short to be a gzip archive.")
        }
        var stream = z_stream()
        var output = Data()
        let chunkSize = 65_536

        let initResult = inflateInit2_(&stream, 15 + 32, ZLIB_VERSION, Int32(MemoryLayout<z_stream>.size))
        guard initResult == Z_OK else {
            throw DictionaryStoreError.decompressionFailed("inflateInit2 failed with code \(initResult).")
        }
        defer { inflateEnd(&stream) }

        var finished = false
        try data.withUnsafeBytes { (rawInput: UnsafeRawBufferPointer) in
            guard let base = rawInput.bindMemory(to: Bytef.self).baseAddress else { return }
            stream.next_in = UnsafeMutablePointer<Bytef>(mutating: base)
            stream.avail_in = uInt(data.count)

            var buffer = [UInt8](repeating: 0, count: chunkSize)
            while true {
                let status: Int32 = buffer.withUnsafeMutableBytes { rawOut in
                    stream.next_out = rawOut.bindMemory(to: Bytef.self).baseAddress
                    stream.avail_out = uInt(chunkSize)
                    return inflate(&stream, Z_NO_FLUSH)
                }
                let produced = chunkSize - Int(stream.avail_out)
                if produced > 0 {
                    output.append(contentsOf: buffer[0..<produced])
                }
                if status == Z_STREAM_END {
                    finished = true
                    break
                } else if status != Z_OK {
                    throw DictionaryStoreError.decompressionFailed("inflate failed with code \(status).")
                }
            }
        }
        guard finished else {
            throw DictionaryStoreError.decompressionFailed("Unexpected end of gzip stream.")
        }
        return output
    }

    public static func isGzipData(_ data: Data) -> Bool {
        data.count >= 2 && data[data.startIndex] == 0x1F && data[data.startIndex + 1] == 0x8B
    }

    /// Imports a CC-CEDICT file (`.txt`, `.u8`, or `.txt.gz`) into a unified SQLite pack.
    public static func importCEDICT(
        from sourceURL: URL,
        to destinationURL: URL,
        sourceName: String = "CC-CEDICT",
        progress: (@Sendable (Double) -> Void)? = nil
    ) throws -> Int {
        let rawData = try Data(contentsOf: sourceURL)
        let textData = isGzipData(rawData) ? try decompressGzip(rawData) : rawData
        guard let content = String(data: textData, encoding: .utf8) else {
            throw DictionaryStoreError.invalidFormat("CC-CEDICT file is not valid UTF-8 text.")
        }

        let lines = content.components(separatedBy: .newlines)
        let total = max(1, lines.count)
        let writer = try UnifiedPackWriter(
            destinationURL: destinationURL,
            name: sourceName,
            kind: .cedict,
            direction: .chineseToEnglish,
            license: "CC BY-SA 4.0",
            attribution: "MDBG CC-CEDICT"
        )

        var inserted = 0
        try writer.beginTransaction()
        for (idx, rawLine) in lines.enumerated() {
            let line = rawLine.trimmingCharacters(in: .whitespacesAndNewlines)
            if line.isEmpty || line.hasPrefix("#") { continue }
            guard let parsed = parseCEDICTLine(line) else { continue }
            let pinyin = DictionaryTextNormalizer.pinyinWithToneMarks(from: parsed.pinyin)
            let translation = parsed.definitions.joined(separator: "\n")
            try writer.insert(
                word: parsed.simplified,
                traditional: parsed.traditional == parsed.simplified ? nil : parsed.traditional,
                phonetic: pinyin,
                translation: translation,
                definition: nil,
                tag: nil,
                exchange: nil,
                frequency: 0
            )
            inserted += 1
            if inserted % 5_000 == 0 {
                try writer.commitAndBegin()
                progress?(Double(idx) / Double(total))
            }
        }
        try writer.commit()

        guard inserted > 0 else {
            writer.close()
            try? FileManager.default.removeItem(at: destinationURL)
            throw DictionaryStoreError.invalidFormat("No valid CC-CEDICT entries found.")
        }
        try writer.finalize(entryCount: inserted)
        progress?(1.0)
        return inserted
    }

    static func parseCEDICTLine(_ line: String) -> (traditional: String, simplified: String, pinyin: String, definitions: [String])? {
        guard let firstSpace = line.firstIndex(of: " "),
              let openBracket = line.firstIndex(of: "["),
              let closeBracket = line.firstIndex(of: "]"),
              openBracket > firstSpace,
              closeBracket > openBracket,
              let firstSlash = line.range(of: "/", range: closeBracket..<line.endIndex)?.lowerBound,
              let lastSlash = line.lastIndex(of: "/"),
              lastSlash > firstSlash else {
            return nil
        }

        let traditional = String(line[..<firstSpace]).trimmingCharacters(in: .whitespaces)
        let simplified = String(line[line.index(after: firstSpace)..<openBracket]).trimmingCharacters(in: .whitespaces)
        let pinyin = String(line[line.index(after: openBracket)..<closeBracket]).trimmingCharacters(in: .whitespaces)
        let defBody = String(line[line.index(after: firstSlash)..<lastSlash])
        let defs = defBody.split(separator: "/").map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
        guard !simplified.isEmpty, !defs.isEmpty else { return nil }
        return (traditional, simplified, pinyin, defs)
    }

    /// Streams an ECDICT `.csv` file line-by-line into a unified SQLite pack with low memory usage.
    public static func importECDICTCSV(
        from sourceURL: URL,
        to destinationURL: URL,
        sourceName: String = "ECDICT",
        progress: (@Sendable (Double) -> Void)? = nil
    ) throws -> Int {
        let attributes = try FileManager.default.attributesOfItem(atPath: sourceURL.path)
        let fileSize = max(1, (attributes[.size] as? Int64) ?? 1)

        guard let handle = try? FileHandle(forReadingFrom: sourceURL) else {
            throw DictionaryStoreError.openFailed("Cannot read \(sourceURL.lastPathComponent).")
        }
        defer { try? handle.close() }

        let writer = try UnifiedPackWriter(
            destinationURL: destinationURL,
            name: sourceName,
            kind: .ecdict,
            direction: .englishToChinese,
            license: "MIT",
            attribution: "skywind3000/ECDICT"
        )

        var buffer = Data()
        var bytesRead: Int64 = 0
        var sawHeader = false
        var inserted = 0
        let chunkSize = 262_144
        let newlineByte: UInt8 = 0x0A

        func processLineData(_ slice: Data) throws {
            guard !slice.isEmpty else { return }
            var lineData = slice
            if lineData.last == 0x0D { lineData.removeLast() }
            guard let line = String(data: lineData, encoding: .utf8), !line.isEmpty else { return }

            if !sawHeader {
                sawHeader = true
                let lower = line.lowercased()
                if lower.hasPrefix("word,") {
                    return
                }
            }

            let fields = parseCSVLine(line)
            guard fields.count >= 4 else { return }
            let word = fields[0].trimmingCharacters(in: .whitespaces)
            guard !word.isEmpty else { return }

            let phonetic = fields[1].trimmingCharacters(in: .whitespaces)
            let definition = fields[2].trimmingCharacters(in: .whitespaces)
            let translation = fields[3].trimmingCharacters(in: .whitespaces)
            guard !translation.isEmpty || !definition.isEmpty else { return }

            let tag = fields.count > 7 ? fields[7].trimmingCharacters(in: .whitespaces) : ""
            let bnc = fields.count > 8 ? (Int(fields[8]) ?? 0) : 0
            let frq = fields.count > 9 ? (Int(fields[9]) ?? 0) : 0
            let exchange = fields.count > 10 ? fields[10].trimmingCharacters(in: .whitespaces) : ""

            // Convert lower-is-more-frequent rank into higher-is-better score for ORDER BY DESC.
            let rank = frq > 0 ? frq : bnc
            let frequency = rank > 0 ? max(1, 2_000_000 - rank) : 0

            try writer.insert(
                word: word,
                traditional: nil,
                phonetic: phonetic.isEmpty ? nil : phonetic,
                translation: translation.isEmpty ? nil : translation,
                definition: definition.isEmpty ? nil : definition,
                tag: tag.isEmpty ? nil : tag,
                exchange: exchange.isEmpty ? nil : exchange,
                frequency: frequency
            )
            inserted += 1
            if inserted % 10_000 == 0 {
                try writer.commitAndBegin()
                progress?(min(0.95, Double(bytesRead) / Double(fileSize)))
            }
        }

        try writer.beginTransaction()
        while let chunk = try handle.read(upToCount: chunkSize), !chunk.isEmpty {
            bytesRead += Int64(chunk.count)
            buffer.append(chunk)

            var searchStart = buffer.startIndex
            while let nl = buffer[searchStart...].firstIndex(of: newlineByte) {
                let lineSlice = buffer[searchStart..<nl]
                try processLineData(Data(lineSlice))
                searchStart = buffer.index(after: nl)
            }
            if searchStart > buffer.startIndex {
                buffer.removeSubrange(buffer.startIndex..<searchStart)
            }
        }
        if !buffer.isEmpty {
            try processLineData(buffer)
        }
        try writer.commit()

        guard inserted > 0 else {
            writer.close()
            try? FileManager.default.removeItem(at: destinationURL)
            throw DictionaryStoreError.invalidFormat("No valid ECDICT CSV entries found.")
        }
        try writer.finalize(entryCount: inserted)
        progress?(1.0)
        return inserted
    }

    static func parseCSVLine(_ line: String) -> [String] {
        var result: [String] = []
        var field = ""
        var inQuotes = false
        let chars = Array(line)
        var i = 0
        while i < chars.count {
            let c = chars[i]
            if inQuotes {
                if c == "\"" {
                    if i + 1 < chars.count && chars[i + 1] == "\"" {
                        field.append("\"")
                        i += 1
                    } else {
                        inQuotes = false
                    }
                } else {
                    field.append(c)
                }
            } else {
                if c == "," {
                    result.append(field)
                    field = ""
                } else if c == "\"" && field.isEmpty {
                    inQuotes = true
                } else {
                    field.append(c)
                }
            }
            i += 1
        }
        result.append(field)
        return result
    }

    /// Validates an imported `.sqlite`/`.db` file (unified `entries` or ECDICT `stardict` schema) and copies it into place.
    public static func validateAndCopySQLitePack(
        from sourceURL: URL,
        to destinationURL: URL
    ) throws -> (entryCount: Int, kind: DictionarySourceKind, direction: DictionaryDirection, title: String?) {
        var handle: OpaquePointer?
        let rc = sqlite3_open_v2(sourceURL.path, &handle, SQLITE_OPEN_READONLY, nil)
        guard rc == SQLITE_OK, let opened = handle else {
            let msg = handle.map { String(cString: sqlite3_errmsg($0)) } ?? "code \(rc)"
            if let handle { sqlite3_close(handle) }
            throw DictionaryStoreError.openFailed(msg)
        }
        defer { sqlite3_close(opened) }

        let tables = tableNames(in: opened)
        let count: Int
        var kind: DictionarySourceKind = .sqlitePack
        var direction: DictionaryDirection = .general
        var title: String?

        if tables.contains("entries") {
            count = scalarInt(in: opened, sql: "SELECT COUNT(*) FROM entries;")
            if tables.contains("meta") {
                let meta = readMeta(in: opened)
                title = meta["name"]
                if let rawKind = meta["kind"], let parsedKind = DictionarySourceKind(rawValue: rawKind) {
                    kind = parsedKind
                }
                if let rawDir = meta["direction"], let parsedDir = DictionaryDirection(rawValue: rawDir) {
                    direction = parsedDir
                }
            }
        } else if tables.contains("stardict") {
            count = scalarInt(in: opened, sql: "SELECT COUNT(*) FROM stardict;")
            kind = .ecdict
            direction = .englishToChinese
            title = "ECDICT"
        } else {
            throw DictionaryStoreError.invalidFormat("SQLite database must contain an 'entries' or 'stardict' table.")
        }

        guard count > 0 else {
            throw DictionaryStoreError.invalidFormat("Dictionary database contains no entries.")
        }

        let fm = FileManager.default
        if fm.fileExists(atPath: destinationURL.path) {
            try fm.removeItem(at: destinationURL)
        }
        try fm.copyItem(at: sourceURL, to: destinationURL)
        return (count, kind, direction, title)
    }

    private static func scalarInt(in db: OpaquePointer, sql: String) -> Int {
        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK, let stmt else { return 0 }
        defer { sqlite3_finalize(stmt) }
        guard sqlite3_step(stmt) == SQLITE_ROW else { return 0 }
        return Int(sqlite3_column_int64(stmt, 0))
    }

    private static func readMeta(in db: OpaquePointer) -> [String: String] {
        var out: [String: String] = [:]
        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(db, "SELECT key, value FROM meta;", -1, &stmt, nil) == SQLITE_OK, let stmt else {
            return out
        }
        defer { sqlite3_finalize(stmt) }
        while sqlite3_step(stmt) == SQLITE_ROW {
            if let k = columnText(stmt, 0), let v = columnText(stmt, 1) {
                out[k] = v
            }
        }
        return out
    }
}

private final class UnifiedPackWriter {
    private var db: OpaquePointer?
    private var insertStmt: OpaquePointer?

    init(
        destinationURL: URL,
        name: String,
        kind: DictionarySourceKind,
        direction: DictionaryDirection,
        license: String,
        attribution: String
    ) throws {
        let fm = FileManager.default
        if fm.fileExists(atPath: destinationURL.path) {
            try fm.removeItem(at: destinationURL)
        }
        try fm.createDirectory(at: destinationURL.deletingLastPathComponent(), withIntermediateDirectories: true)

        var handle: OpaquePointer?
        let rc = sqlite3_open_v2(
            destinationURL.path,
            &handle,
            SQLITE_OPEN_READWRITE | SQLITE_OPEN_CREATE,
            nil
        )
        guard rc == SQLITE_OK, let opened = handle else {
            let msg = handle.map { String(cString: sqlite3_errmsg($0)) } ?? "code \(rc)"
            if let handle { sqlite3_close(handle) }
            throw DictionaryStoreError.openFailed(msg)
        }
        self.db = opened

        try exec("PRAGMA synchronous = OFF;")
        try exec("PRAGMA journal_mode = MEMORY;")
        try exec("CREATE TABLE meta (key TEXT PRIMARY KEY, value TEXT NOT NULL);")
        try exec("""
        CREATE TABLE entries (
            id INTEGER PRIMARY KEY AUTOINCREMENT,
            word TEXT NOT NULL,
            word_lower TEXT NOT NULL,
            traditional TEXT,
            phonetic TEXT,
            translation TEXT,
            definition TEXT,
            tag TEXT,
            exchange TEXT,
            frequency INTEGER DEFAULT 0
        );
        """)
        try setMeta("name", name)
        try setMeta("kind", kind.rawValue)
        try setMeta("direction", direction.rawValue)
        try setMeta("license", license)
        try setMeta("attribution", attribution)

        var stmt: OpaquePointer?
        let sql = """
        INSERT INTO entries (word, word_lower, traditional, phonetic, translation, definition, tag, exchange, frequency)
        VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?);
        """
        guard sqlite3_prepare_v2(opened, sql, -1, &stmt, nil) == SQLITE_OK, let stmt else {
            throw DictionaryStoreError.queryFailed(String(cString: sqlite3_errmsg(opened)))
        }
        self.insertStmt = stmt
    }

    deinit {
        close()
    }

    func beginTransaction() throws { try exec("BEGIN TRANSACTION;") }
    func commit() throws { try exec("COMMIT;") }
    func commitAndBegin() throws {
        try exec("COMMIT;")
        try exec("BEGIN TRANSACTION;")
    }

    func insert(
        word: String,
        traditional: String?,
        phonetic: String?,
        translation: String?,
        definition: String?,
        tag: String?,
        exchange: String?,
        frequency: Int
    ) throws {
        guard let stmt = insertStmt, let db else { return }
        sqlite3_reset(stmt)
        sqlite3_clear_bindings(stmt)
        sqlite3_bind_text(stmt, 1, word, -1, sqliteTransient)
        sqlite3_bind_text(stmt, 2, word.lowercased(), -1, sqliteTransient)
        bindOptional(stmt, 3, traditional)
        bindOptional(stmt, 4, phonetic)
        bindOptional(stmt, 5, translation)
        bindOptional(stmt, 6, definition)
        bindOptional(stmt, 7, tag)
        bindOptional(stmt, 8, exchange)
        sqlite3_bind_int64(stmt, 9, Int64(frequency))
        guard sqlite3_step(stmt) == SQLITE_DONE else {
            throw DictionaryStoreError.queryFailed(String(cString: sqlite3_errmsg(db)))
        }
    }

    func finalize(entryCount: Int) throws {
        try setMeta("entryCount", String(entryCount))
        try exec("CREATE INDEX idx_entries_word_lower ON entries(word_lower);")
        try exec("CREATE INDEX idx_entries_word ON entries(word);")
        try exec("CREATE INDEX idx_entries_traditional ON entries(traditional);")
        try exec("ANALYZE;")
        close()
    }

    func close() {
        if let insertStmt {
            sqlite3_finalize(insertStmt)
            self.insertStmt = nil
        }
        if let db {
            sqlite3_close(db)
            self.db = nil
        }
    }

    private func bindOptional(_ stmt: OpaquePointer, _ index: Int32, _ value: String?) {
        if let value, !value.isEmpty {
            sqlite3_bind_text(stmt, index, value, -1, sqliteTransient)
        } else {
            sqlite3_bind_null(stmt, index)
        }
    }

    private func setMeta(_ key: String, _ value: String) throws {
        guard let db else { return }
        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(db, "INSERT OR REPLACE INTO meta (key, value) VALUES (?, ?);", -1, &stmt, nil) == SQLITE_OK,
              let stmt else {
            throw DictionaryStoreError.queryFailed(String(cString: sqlite3_errmsg(db)))
        }
        defer { sqlite3_finalize(stmt) }
        sqlite3_bind_text(stmt, 1, key, -1, sqliteTransient)
        sqlite3_bind_text(stmt, 2, value, -1, sqliteTransient)
        guard sqlite3_step(stmt) == SQLITE_DONE else {
            throw DictionaryStoreError.queryFailed(String(cString: sqlite3_errmsg(db)))
        }
    }

    private func exec(_ sql: String) throws {
        guard let db else { return }
        var errorMsg: UnsafeMutablePointer<CChar>?
        guard sqlite3_exec(db, sql, nil, nil, &errorMsg) == SQLITE_OK else {
            let msg = errorMsg.map { String(cString: $0) } ?? String(cString: sqlite3_errmsg(db))
            if let errorMsg { sqlite3_free(errorMsg) }
            throw DictionaryStoreError.queryFailed(msg)
        }
    }
}
