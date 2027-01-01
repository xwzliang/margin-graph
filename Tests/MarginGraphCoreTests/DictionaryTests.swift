import Foundation
import SQLite3
import XCTest
import zlib
@testable import MarginGraphCore

final class DictionaryTests: XCTestCase {
    private var tempDir: URL!

    override func setUpWithError() throws {
        tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("MarginGraphDictTests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        if let tempDir {
            try? FileManager.default.removeItem(at: tempDir)
        }
    }

    func testTextNormalizer() {
        XCTAssertEqual(DictionaryTextNormalizer.normalize("  “example,”  "), "example")
        XCTAssertEqual(DictionaryTextNormalizer.normalize("ex-\nample"), "example")
        XCTAssertEqual(DictionaryTextNormalizer.normalize("  「图书馆」 "), "图书馆")
        XCTAssertEqual(DictionaryTextNormalizer.normalize("hello\n  world"), "hello world")
        XCTAssertTrue(DictionaryTextNormalizer.containsChinese("图书馆"))
        XCTAssertFalse(DictionaryTextNormalizer.containsChinese("library"))
    }

    func testPinyinToneConversion() {
        XCTAssertEqual(DictionaryTextNormalizer.pinyinWithToneMarks(from: "zhong1 guo2"), "zhōng guó")
        XCTAssertEqual(DictionaryTextNormalizer.pinyinWithToneMarks(from: "nv3 er2"), "nǚ ér")
        XCTAssertEqual(DictionaryTextNormalizer.pinyinWithToneMarks(from: "lu:4"), "lǜ")
        XCTAssertEqual(DictionaryTextNormalizer.pinyinWithToneMarks(from: "hao3"), "hǎo")
        XCTAssertEqual(DictionaryTextNormalizer.pinyinWithToneMarks(from: "you3"), "yǒu")
        XCTAssertEqual(DictionaryTextNormalizer.pinyinWithToneMarks(from: "de5"), "de")
    }

    func testECDICTTagExpansion() {
        let tags = DictionaryTextNormalizer.expandECDICTTags("zk gk cet4 gre")
        XCTAssertEqual(tags, ["中考", "高考", "CET-4", "GRE"])
    }

    func testImportAndLookupCEDICTPlainAndGzip() throws {
        let cedictContent = """
        # CC-CEDICT sample
        #! license=https://creativecommons.org/licenses/by-sa/4.0/
        圖書館 图书馆 [tu2 shu1 guan3] /library/CL:家[jia1],個|个[ge4]/
        學習 学习 [xue2 xi2] /to learn/to study/
        中國 中国 [Zhong1 guo2] /China/
        """
        let gzURL = tempDir.appendingPathComponent("cedict_sample.txt.gz")
        let gzData = try gzipCompress(Data(cedictContent.utf8))
        try gzData.write(to: gzURL)

        let dbURL = tempDir.appendingPathComponent("cc-cedict.sqlite")
        let count = try SQLiteDictionaryStore.importCEDICT(from: gzURL, to: dbURL)
        XCTAssertEqual(count, 3)

        let store = try SQLiteDictionaryStore(
            fileURL: dbURL,
            sourceName: "CC-CEDICT",
            sourceKind: .cedict,
            direction: .chineseToEnglish
        )

        // Simplified lookup
        let lib = store.lookup("图书馆")
        XCTAssertEqual(lib.count, 1)
        XCTAssertEqual(lib[0].headword, "图书馆")
        XCTAssertEqual(lib[0].traditional, "圖書館")
        XCTAssertEqual(lib[0].phonetic, "tú shū guǎn")
        XCTAssertTrue(lib[0].definitions.contains("library"))

        // Traditional lookup
        let trad = store.lookup("學習")
        XCTAssertEqual(trad.count, 1)
        XCTAssertEqual(trad[0].headword, "学习")
        XCTAssertEqual(trad[0].phonetic, "xué xí")

        // Longest-prefix match when phrase has extra trailing characters
        let prefix = store.lookup("图书馆里")
        XCTAssertEqual(prefix.count, 1)
        XCTAssertEqual(prefix[0].headword, "图书馆")
    }

    func testImportAndLookupECDICTCSVAndLemmaExchange() throws {
        let csv = #"""
        word,phonetic,definition,translation,pos,collins,oxford,tag,bnc,frq,exchange,detail,audio
        run,rʌn,"v. move fast by foot","v. 跑，奔跑\nn. 奔跑；运转",v,5,1,zk gk cet4,100,120,"p:ran/d:ran/i:running/3:runs",,
        ran,ræn,,"v. run的过去式",v,,,zk,200,250,"0:run/1:p",,
        "hello, world",həˈloʊ,,"int. ""你好，世界""",,,,,0,0,,,
        """#
        let csvURL = tempDir.appendingPathComponent("ecdict.csv")
        try csv.write(to: csvURL, atomically: true, encoding: .utf8)

        let dbURL = tempDir.appendingPathComponent("ecdict.sqlite")
        let count = try SQLiteDictionaryStore.importECDICTCSV(from: csvURL, to: dbURL)
        XCTAssertEqual(count, 3)

        let store = try SQLiteDictionaryStore(
            fileURL: dbURL,
            sourceName: "ECDICT",
            sourceKind: .ecdict,
            direction: .englishToChinese
        )

        let runEntries = store.lookup("RUN")
        XCTAssertEqual(runEntries.count, 1)
        XCTAssertEqual(runEntries[0].phonetic, "rʌn")
        XCTAssertEqual(runEntries[0].definitions, ["v. 跑，奔跑", "n. 奔跑；运转"])
        XCTAssertEqual(runEntries[0].englishDefinitions, ["v. move fast by foot"])
        XCTAssertEqual(runEntries[0].tags, ["中考", "高考", "CET-4"])

        // Inflected form should pull in base lemma "run" via exchange field
        let ranEntries = store.lookup("ran")
        XCTAssertEqual(ranEntries.count, 2)
        XCTAssertEqual(ranEntries[0].headword, "ran")
        XCTAssertEqual(ranEntries[1].headword, "run")

        // Quoted comma and escaped quotes parsed cleanly
        let quoted = store.lookup("hello, world")
        XCTAssertEqual(quoted.count, 1)
        XCTAssertEqual(quoted[0].definitions, ["int. \"你好，世界\""])
    }

    func testValidateECDICTStardictSQLiteSchema() throws {
        let sourceURL = tempDir.appendingPathComponent("stardict_source.db")
        var handle: OpaquePointer?
        XCTAssertEqual(sqlite3_open(sourceURL.path, &handle), SQLITE_OK)
        guard let db = handle else { return XCTFail("Failed to create stardict fixture") }
        let sql = """
        CREATE TABLE stardict (word TEXT, phonetic TEXT, definition TEXT, translation TEXT, tag TEXT, frq INTEGER, exchange TEXT);
        INSERT INTO stardict VALUES ('ephemeral', 'ɪˈfemərəl', 'lasting for a very short time', 'adj. 短暂的；瞬息的', 'gre toefl', 15000, '');
        """
        XCTAssertEqual(sqlite3_exec(db, sql, nil, nil, nil), SQLITE_OK)
        sqlite3_close(db)

        let destURL = tempDir.appendingPathComponent("copied.sqlite")
        let info = try SQLiteDictionaryStore.validateAndCopySQLitePack(from: sourceURL, to: destURL)
        XCTAssertEqual(info.entryCount, 1)
        XCTAssertEqual(info.kind, .ecdict)
        XCTAssertEqual(info.direction, .englishToChinese)

        let store = try SQLiteDictionaryStore(
            fileURL: destURL,
            sourceName: "ECDICT",
            sourceKind: .ecdict,
            direction: .englishToChinese
        )
        let results = store.lookup("ephemeral")
        XCTAssertEqual(results.count, 1)
        XCTAssertEqual(results[0].definitions, ["adj. 短暂的；瞬息的"])
    }

    func testInvalidSQLitePackRejected() throws {
        let badURL = tempDir.appendingPathComponent("bad.sqlite")
        var handle: OpaquePointer?
        XCTAssertEqual(sqlite3_open(badURL.path, &handle), SQLITE_OK)
        guard let db = handle else { return XCTFail("Failed to create invalid sqlite") }
        XCTAssertEqual(sqlite3_exec(db, "CREATE TABLE other (id INTEGER);", nil, nil, nil), SQLITE_OK)
        sqlite3_close(db)

        let destURL = tempDir.appendingPathComponent("dest.sqlite")
        XCTAssertThrowsError(try SQLiteDictionaryStore.validateAndCopySQLitePack(from: badURL, to: destURL))
    }

    @MainActor
    func testDictionaryManagerDefaultsPersistenceAndPriority() async throws {
        let suiteName = "MarginGraphDictTest-\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let manager = DictionaryManager(directoryURL: tempDir, defaults: defaults)
        XCTAssertTrue(manager.useAppleDictionary, "Apple built-in dictionary must be enabled by default")

        // Create and import both CC-CEDICT and ECDICT local fixtures
        let cedictFile = tempDir.appendingPathComponent("cedict.txt")
        try "測試 测试 [ce4 shi4] /test/to test/\n".write(to: cedictFile, atomically: true, encoding: .utf8)
        let ecdictFile = tempDir.appendingPathComponent("ecdict.csv")
        try "word,phonetic,definition,translation,pos,collins,oxford,tag,bnc,frq,exchange,detail,audio\ntest,test,exam,n. 测试；测验,n,5,1,zk,100,100,,,\n"
            .write(to: ecdictFile, atomically: true, encoding: .utf8)

        manager.useAppleDictionary = false
        await manager.importLocalFile(from: cedictFile)
        await manager.importLocalFile(from: ecdictFile)
        XCTAssertEqual(manager.installedPacks.count, 2)

        // English lookup returns ECDICT result
        let enResult = manager.lookup("test")
        XCTAssertEqual(enResult.entries.first?.sourceKind, .ecdict)
        XCTAssertEqual(enResult.entries.first?.definitions, ["n. 测试；测验"])

        // Chinese lookup returns CC-CEDICT result
        let zhResult = manager.lookup("测试")
        XCTAssertEqual(zhResult.entries.first?.sourceKind, .cedict)
        XCTAssertEqual(zhResult.entries.first?.phonetic, "cè shì")

        // Persistence across re-init
        let reloaded = DictionaryManager(directoryURL: tempDir, defaults: defaults)
        XCTAssertFalse(reloaded.useAppleDictionary)
        XCTAssertEqual(reloaded.installedPacks.count, 2)

        // Toggle disables pack
        let ecdictID = try XCTUnwrap(reloaded.installedPacks.first { $0.kind == .ecdict }?.id)
        reloaded.togglePack(id: ecdictID)
        XCTAssertTrue(reloaded.lookup("test").entries.isEmpty)

        // Custom/downloaded offline packs must appear BEFORE Apple built-in dictionary when both are enabled
        #if os(macOS)
        reloaded.useAppleDictionary = true
        reloaded.togglePack(id: ecdictID)
        let combined = reloaded.lookup("test")
        XCTAssertEqual(combined.entries.first?.sourceKind, .ecdict)
        if combined.hasAppleDefinition {
            XCTAssertEqual(combined.entries.last?.sourceKind, .appleSystem)
        }
        reloaded.togglePack(id: ecdictID)
        #endif

        // Remove deletes file and manifest entry
        reloaded.removePack(id: ecdictID)
        XCTAssertEqual(reloaded.installedPacks.count, 1)
    }

    #if os(macOS)
    func testMacSystemDefinitionParser() {
        let parsed = SystemDictionaryProvider.parseMacDefinition(
            "ephemeral | ɪˈfɛmərəl | adjective lasting for a very short time.",
            query: "ephemeral"
        )
        XCTAssertEqual(parsed.headword, "ephemeral")
        XCTAssertEqual(parsed.phonetic, "ɪˈfɛmərəl")
        XCTAssertEqual(parsed.sourceKind, .appleSystem)
        XCTAssertTrue(parsed.definitions.joined(separator: " ").contains("lasting for a very short time"))
    }
    #endif

    @MainActor
    func testDictionarySpeakerVoiceSelectionAndUtterance() {
        XCTAssertEqual(DictionarySpeaker.voiceLanguage(for: "ephemeral"), "en-US")
        XCTAssertEqual(DictionarySpeaker.voiceLanguage(for: "图书馆"), "zh-CN")
        XCTAssertNil(DictionarySpeaker.makeUtterance(for: "   ...   "))

        let enUtterance = DictionarySpeaker.makeUtterance(for: "  “ephemeral,”  ")
        XCTAssertEqual(enUtterance?.speechString, "ephemeral")
        if let voiceLang = enUtterance?.voice?.language {
            XCTAssertTrue(voiceLang.hasPrefix("en"), "Expected English voice, got \(voiceLang)")
        }

        let zhUtterance = DictionarySpeaker.makeUtterance(for: "「图书馆」")
        XCTAssertEqual(zhUtterance?.speechString, "图书馆")
        if let voiceLang = zhUtterance?.voice?.language {
            XCTAssertTrue(voiceLang.hasPrefix("zh"), "Expected Chinese voice, got \(voiceLang)")
        }
    }

    @MainActor
    func testDictionarySpeakerStopBeforeSpeakIsSafeAndRequestCarriesInitialResult() {
        let speaker = DictionarySpeaker()
        speaker.stop()
        speaker.stopIfPrefix("dict-popover:")
        XCTAssertNil(speaker.speakingID)

        let precomputed = DictionaryLookupResult(
            query: "ephemeral",
            normalizedQuery: "ephemeral",
            matchedQuery: "ephemeral",
            entries: []
        )
        let request = DictionaryLookupRequest(
            term: "ephemeral",
            anchorFrame: CGRect(x: 10, y: 20, width: 60, height: 18),
            initialResult: precomputed
        )
        XCTAssertEqual(request.initialResult, precomputed)
    }

    private func gzipCompress(_ input: Data) throws -> Data {
        var stream = z_stream()
        let rc = deflateInit2_(&stream, Z_DEFAULT_COMPRESSION, Z_DEFLATED, 15 + 16, 8, Z_DEFAULT_STRATEGY, ZLIB_VERSION, Int32(MemoryLayout<z_stream>.size))
        guard rc == Z_OK else { throw DictionaryStoreError.decompressionFailed("deflateInit2 failed: \(rc)") }
        defer { deflateEnd(&stream) }

        var output = Data()
        let chunkSize = 16_384
        var buffer = [UInt8](repeating: 0, count: chunkSize)
        input.withUnsafeBytes { rawIn in
            stream.next_in = UnsafeMutablePointer<Bytef>(mutating: rawIn.bindMemory(to: Bytef.self).baseAddress)
            stream.avail_in = uInt(input.count)
            repeat {
                buffer.withUnsafeMutableBytes { rawOut in
                    stream.next_out = rawOut.bindMemory(to: Bytef.self).baseAddress
                    stream.avail_out = uInt(chunkSize)
                    _ = deflate(&stream, Z_FINISH)
                }
                let written = chunkSize - Int(stream.avail_out)
                if written > 0 { output.append(contentsOf: buffer[0..<written]) }
            } while stream.avail_out == 0
        }
        return output
    }
}
