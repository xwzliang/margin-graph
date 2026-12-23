import XCTest
import SQLite3
@testable import MarginGraphCore

final class ZettelCoreTests: XCTestCase {
    private let title = "Writing clarifies what we understand"
    private let date = Date(timeIntervalSince1970: 1_700_000_000)

    func testAtomicAbstractBoundaries() {
        for count in [5, 6, 140, 141] {
            let result = NoteAbstractValidator.validateAbstract(" \n" + String(repeating: "日", count: count) + "\t")
            XCTAssertTrue(result.isCJK)
            XCTAssertEqual(result.characterCount, min(count, 140))
            XCTAssertEqual(result.isValid, count >= 6)
            XCTAssertEqual(result.counterText, "\(min(count, 140)) / 6–140 chars")
            if !result.isValid { XCTAssertTrue(result.errorMessage?.contains(String(count)) == true) }
        }
        for character in ["あ", "ノ", "㐀", "豈", "ｦ"] {
            XCTAssertTrue(NoteAbstractValidator.validateAbstract("abcde" + character).isValid)
            XCTAssertFalse(NoteAbstractValidator.validateAbstract("abcd" + character).isValid)
        }
        XCTAssertFalse(NoteAbstractValidator.validateAbstract("one two three four").isValid)
        let result = NoteAbstractValidator.validateAbstract("\n one two\tthree\nfour  five ")
        XCTAssertTrue(result.isValid)
        XCTAssertFalse(result.isCJK)
        XCTAssertEqual(result.wordCount, 5)
        XCTAssertEqual(result.counterText, "5 words · 24 / 250 chars")
        let limit = "a b c d " + String(repeating: "e", count: 242)
        XCTAssertTrue(NoteAbstractValidator.validateAbstract(limit).isValid)
        XCTAssertTrue(NoteAbstractValidator.validateAbstract(limit + "e").isValid)
        XCTAssertEqual(NoteAbstractValidator.normalizeCardTitle(limit + "extra").count, 250)
        XCTAssertFalse(NoteAbstractValidator.validateAbstract(" \n ").isValid)
    }

    func testSingleSentenceAcrossScriptsAndNamedExcerptEdits() throws {
        // Multi-sentence titles are permitted; newlines collapse into one paragraph and
        // over-limit titles truncate cleanly to fit <=250 (Latin) or <=140 (CJK) chars.
        for title in ["　中文只有一句话。　", "日本語の題名です！？", "We use e.g. v2.0 and 3.14.",
                      "Dr. Smith found five new examples.", "Examples include i.e. three distinct versions",
                      "中文第一句。第二句", "One short sentence.\nAnother follows right here.",
                      "Does this work? Yes it does right now."] {
            XCTAssertTrue(NoteAbstractValidator.validateAbstract(title).isValid, title)
        }
        XCTAssertEqual(
            NoteAbstractValidator.normalizeCardTitle("Line one here.\n\nLine two here.\r\nLine three."),
            "Line one here. Line two here. Line three."
        )
        let longPassage = String(repeating: "Suspense comes from withholding information from the protagonist. ", count: 6)
        let fitted = NoteAbstractValidator.normalizeCardTitle(longPassage)
        XCTAssertLessThanOrEqual(fitted.count, 250)
        XCTAssertFalse(fitted.contains("\n"))
        XCTAssertTrue(NoteAbstractValidator.validateAbstract(fitted).isValid)

        var card = NoteCard(topicId: UUID(), title: title, highlightText: "Excerpt")
        let named = card
        card.title = "\t　"
        XCTAssertThrowsError(try card.validateEditedTitle(previous: named))
        XCTAssertNoThrow(try card.validateEditedTitle(previous: card))
        XCTAssertNil(ZettelNote(kind: .fleeting, body: "Thought").validationError)
        XCTAssertNotNil(ZettelNote(kind: .permanent, title: "　").validationError)
    }

    func testCardAndProjectExceptions() {
        for hasExcerpt in [true, false] {
            XCTAssertEqual(NoteAbstractValidator.validateMindMapCardTitle(" \n", hasExcerpt: hasExcerpt).isValid, hasExcerpt)
            XCTAssertFalse(NoteAbstractValidator.validateMindMapCardTitle("Short", hasExcerpt: hasExcerpt).isValid)
            XCTAssertTrue(NoteAbstractValidator.validateMindMapCardTitle(title, hasExcerpt: hasExcerpt).isValid)
        }
        XCTAssertTrue(NoteAbstractValidator.validateProjectNote(title: "x", body: "").isValid)
        XCTAssertTrue(NoteAbstractValidator.validateProjectNote(title: "", body: "x").isValid)
        XCTAssertFalse(NoteAbstractValidator.validateProjectNote(title: "\t", body: " \n").isValid)
    }

    func testFreshSchemaAndUpgradeFrom18() throws {
        let db = try Database(inMemory: true)
        func checkSchema() throws {
            try db.withStatement("PRAGMA user_version") { row in
                XCTAssertEqual(sqlite3_step(row), SQLITE_ROW)
                XCTAssertEqual(sqlite3_column_int(row, 0), 32)
            }
            let note = ZettelNote(kind: .permanent, title: title)
            try db.saveZettelNote(note)
            XCTAssertEqual(try db.searchZettelNotes(query: "clarifies").map(\.id), [note.id])
        }
        try checkSchema()
        let topic = Topic(title: "Existing")
        try db.insertTopic(topic)
        let card = NoteCard(topicId: topic.id, title: "Legacy")
        try db.insertCard(card)
        try db.execute("""
            DROP TABLE zettel_org_sync_state; DROP TABLE zettel_links; DROP TABLE zettel_notes;
            DROP TABLE zettel_notes_fts; DROP TABLE zettel_projects; DROP INDEX idx_reference_study_topic_book;
            PRAGMA user_version=18;
            """)
        try db.initializeSchema()
        try checkSchema()
        XCTAssertEqual(try db.getCard(id: card.id)?.title, "Legacy")
        let start = Date()
        try db.initializeSchema()
        XCTAssertLessThan(Date().timeIntervalSince(start), 0.1)
    }

    func testCatalogIndexUpgradeAndReadOnlyReopen() throws {
        let db = try Database(inMemory: true)
        try db.execute("DROP INDEX idx_cards_topic_book; PRAGMA user_version=20")
        XCTAssertTrue(try db.initializeSchema(deferCatalogIndex: true))
        try db.execute("PRAGMA query_only=ON")
        XCTAssertTrue(try db.initializeSchema(deferCatalogIndex: true))
        try db.execute("PRAGMA query_only=OFF")
        XCTAssertFalse(try db.initializeSchema())
        try db.execute("""
            DROP INDEX idx_cards_topic_book;
            CREATE INDEX IF NOT EXISTS idx_cards_topic_book ON cards(topic_id, book_md5) WHERE book_md5 != '';
            PRAGMA user_version=22;
            """)
        XCTAssertTrue(try db.initializeSchema(deferCatalogIndex: true))
        XCTAssertFalse(try db.initializeSchema())
        for sql in [
            "SELECT DISTINCT topic_id,book_md5 FROM cards WHERE book_md5 != ''",
            "SELECT topic_id,book_md5 FROM cards WHERE book_md5 != '' GROUP BY topic_id,book_md5 ORDER BY MIN(created_at),book_md5"
        ] {
            try db.withStatement("EXPLAIN QUERY PLAN \(sql)") { row in
                XCTAssertEqual(sqlite3_step(row), SQLITE_ROW)
                XCTAssertTrue(db.text(row, 3)?.contains("COVERING INDEX idx_cards_topic_book") == true)
            }
        }
        try db.execute("PRAGMA query_only=ON")
        XCTAssertFalse(try db.initializeSchema(deferCatalogIndex: true))
        XCTAssertFalse(try db.initializeSchema())
    }

    func testUpgradeFrom19IndexesExistingCardsAndMaintainsInfixSearch() throws {
        let db = try Database(inMemory: true)
        try db.execute("""
            DROP TRIGGER study_notes_ai;
            DROP TRIGGER study_notes_au;
            DROP TRIGGER study_notes_ad;
            DROP TABLE study_notes_fts;
            DROP INDEX idx_cards_recency;
            DROP INDEX idx_zettel_recency;
            PRAGMA user_version=19;
            """)
        let topic = Topic(title: "Study")
        try db.insertTopic(topic)
        var card = NoteCard(topicId: topic.id, title: title, highlightText: "Metacognition")
        try db.insertCard(card)
        try db.initializeSchema()
        func ids(_ query: String) throws -> [UUID] {
            try db.studyLiteratureCards(offset: 0, limit: 64, query: query).items.map(\.id)
        }
        XCTAssertEqual(try ids("tacog"), [card.id])
        card.highlightText = "Neuroplasticity"
        try db.updateCard(card)
        XCTAssertTrue(try ids("tacog").isEmpty)
        XCTAssertEqual(try ids("plastic"), [card.id])
        try db.deleteCard(id: card.id)
        XCTAssertTrue(try ids("plastic").isEmpty)
        try db.execute("INSERT INTO study_notes_fts(study_notes_fts,rank) VALUES('integrity-check',1)")
    }

    func testCRUDValidationAndSyncState() throws {
        let db = try Database(inMemory: true)
        var project = ZettelProject(name: "Draft", createdAt: date)
        try db.saveZettelProject(project)
        project.name = "Manuscript"
        try db.saveZettelProject(project)
        XCTAssertEqual(try db.getZettelProject(id: project.id), project)
        XCTAssertEqual(try db.zettelProjects(), [project])
        for kind in ZettelNoteKind.allCases {
            var note = ZettelNote(kind: kind, createdAt: date)
            if kind != .fleeting { XCTAssertThrowsError(try db.saveZettelNote(note)) }
            if kind == .project { note.projectId = project.id; note.body = "x" }
            if kind == .permanent || kind == .literature {
                note.title = "Legacy"
                XCTAssertThrowsError(try db.saveZettelNote(note))
                note.title = title
            }
            if kind == .literature {
                note.citationKey = "A'95"
                note.excerpt = "quoted"
                note.pageOrLocation = "p. 17"
                note.sourceCardId = UUID()
                note.sourceBookMD5 = "hash"
                note.extraOrgMetadata = ":ROAM_ALIASES: test"
            }
            try db.saveZettelNote(note)
            note.tags = ["Essay", "笔记"]
            note.body = "Edited"
            try db.saveZettelNote(note)
            XCTAssertEqual(try db.getZettelNote(id: note.id), note)
            XCTAssertEqual(try db.zettelNotes(kind: kind), [note])
            if kind == .literature { XCTAssertEqual(try db.zettelNotes(citationKey: "A'95"), [note]) }
            var sync = ZettelOrgSyncState(noteId: note.id, relativePath: "draft.org", lastSyncedDBHash: "a",
                lastSyncedOrgHash: "b", lastSyncedOrgText: "draft", lastSyncedAt: date)
            try db.saveZettelOrgSyncState(sync)
            sync.lastSyncedOrgText = "new text"
            try db.saveZettelOrgSyncState(sync)
            XCTAssertEqual(try db.zettelOrgSyncState(noteId: note.id), sync)
            try db.deleteZettelOrgSyncState(noteId: note.id)
            XCTAssertNil(try db.zettelOrgSyncState(noteId: note.id))
            try db.saveZettelOrgSyncState(sync)
            if kind == .project {
                XCTAssertEqual(try db.zettelNotes(projectId: project.id), [note])
                try db.deleteZettelProject(id: project.id)
            } else { try db.deleteZettelNote(id: note.id) }
            XCTAssertNil(try db.getZettelNote(id: note.id))
            XCTAssertTrue(try db.allZettelOrgSyncStates().isEmpty)
        }
        XCTAssertTrue(try db.zettelProjects().isEmpty)
    }

    func testLinkSyntaxAndRendering() {
        let target = UUID(), card = UUID()
        var note = ZettelNote(kind: .permanent, title: title)
        note.body = """
            🌱 \(ZettelLinkSyntax.orgLink(id: target, label: "Seed")) [[id:\(target)]] [[id:\(note.id)]]
            [Duplicate](margin-graph://zettel/\(target)) margin-graph://zettel/\(target)
            \(ZettelLinkSyntax.cardLink(id: card, label: "Card")) margin-graph://note/\(card)
            [[https://example.org][Site]] [Page](http://example.org/index)
            """
        XCTAssertEqual(ZettelLinkSyntax.links(in: note), [
            ZettelLink(sourceId: note.id, targetId: target, targetKind: .zettel, label: "Seed"),
            ZettelLink(sourceId: note.id, targetId: card, targetKind: .card, label: "Card")
        ])
        let rendered = ZettelLinkSyntax.attributed(note.body)
        XCTAssertEqual(rendered.runs.compactMap(\.link).count, 9)
        XCTAssertTrue(String(rendered.characters).hasSuffix("Site Page"))
        XCTAssertTrue(String(rendered.characters).hasPrefix("🌱 Seed"))
    }

    func testBacklinksGraphAndTransactionalReplacement() throws {
        let db = try Database(inMemory: true)
        let target = ZettelNote(kind: .literature, title: title)
        let fleeting = ZettelNote(kind: .fleeting, body: "[[id:\(target.id)]]")
        let card = UUID()
        var source = ZettelNote(kind: .permanent, title: title, body:
            "[[id:\(target.id)]] [[id:\(fleeting.id)]] margin-graph://note/\(card) [[id:\(target.id)]]")
        for note in [source, fleeting, target] { try db.saveZettelNote(note) }
        XCTAssertEqual(try db.forwardLinks(forZettelId: source.id).map(\.targetId), [target.id, card])
        XCTAssertEqual(try db.forwardLinks(forZettelId: fleeting.id).map(\.targetId), [target.id])
        XCTAssertEqual(try db.backlinks(forZettelId: target.id).map(\.sourceId), [source.id])
        XCTAssertEqual(try db.backlinks(forCardId: card).map(\.sourceId), [source.id])
        XCTAssertTrue(try db.backlinks(forZettelId: fleeting.id).isEmpty)
        let graph = try db.zettelGraphData()
        XCTAssertEqual(Set(graph.nodes.map(\.id)), [source.id, target.id])
        XCTAssertEqual(graph.links, [ZettelGraphEdge(source: source.id, target: target.id)])
        try db.execute("CREATE TRIGGER fail_link BEFORE INSERT ON zettel_links BEGIN SELECT raise(ABORT,'fail'); END;")
        let prior = source.body
        source.body = "[[id:\(target.id)]]"
        XCTAssertThrowsError(try db.saveZettelNote(source))
        XCTAssertEqual(try db.getZettelNote(id: source.id)?.body, prior)
        XCTAssertEqual(try db.forwardLinks(forZettelId: source.id).count, 2)
        source.body = ""
        try db.saveZettelNote(source)
        XCTAssertTrue(try db.backlinks(forZettelId: target.id).isEmpty)
        XCTAssertTrue(try db.backlinks(forCardId: card).isEmpty)
        XCTAssertTrue(try db.zettelGraphData().links.isEmpty)
    }

    func testProjectLinksAndSearchScopes() throws {
        let db = try Database(inMemory: true)
        let a = ZettelProject(name: "A"), b = ZettelProject(name: "B")
        try db.saveZettelProject(a)
        try db.saveZettelProject(b)
        let p = ZettelNote(kind: .permanent, title: title)
        let l = ZettelNote(kind: .literature, title: title)
        let f = ZettelNote(kind: .fleeting, body: title)
        let x = ZettelNote(kind: .project, body: title, projectId: a.id)
        let y = ZettelNote(kind: .project, title: title, projectId: a.id)
        let z = ZettelNote(kind: .project, title: title, projectId: b.id)
        for note in [p,l,f,x,y,z] { try db.saveZettelNote(note) }
        XCTAssertEqual(try db.linkableZettelNotes(for: p).map(\.id), [l.id])
        XCTAssertEqual(try db.linkableZettelNotes(for: l).map(\.id), [p.id])
        XCTAssertEqual(Set(try db.linkableZettelNotes(for: f).map(\.id)), [p.id,l.id])
        XCTAssertEqual(Set(try db.linkableZettelNotes(for: x).map(\.id)), [p.id,l.id,y.id])
        XCTAssertEqual(try db.permanentAndLiteratureZettelNotes(includeLiterature: false).map(\.id), [p.id])
        XCTAssertEqual(try db.permanentAndLiteratureZettelNotes().count, 2)
        XCTAssertEqual(try db.searchZettelNotes(query: "writing", scope: .project(a.id)).count, 2)
        XCTAssertEqual(try db.searchZettelNotes(query: "writing", scope: .permanent(includeLiterature: true)).count, 2)
        XCTAssertTrue(try db.searchZettelNotes(query: "", scope: .kind(.fleeting)).isEmpty)
        XCTAssertEqual(try db.searchZettelNotes(query: "").count, 5)
        XCTAssertEqual(try db.zettelGraphData().nodes.count, 2)
    }

    func testSearchInfixRegexAndMalformedFallback() throws {
        let db = try Database(inMemory: true)
        var note = ZettelNote(kind: .permanent, title: title, body: "Understory\nseed [", tags: ["Botany"])
        try db.saveZettelNote(note)
        try db.saveZettelNote(ZettelNote(kind: .fleeting, title: title, body: note.body))
        XCTAssertEqual(ZettelSearchMatcher(query: "reapprai.al").ftsQuery, "\"reapprai\"")
        XCTAssertEqual(ZettelSearchMatcher(query: "writ.*seed").ftsQuery, "\"writ\" AND \"seed\"")
        XCTAssertNil(ZettelSearchMatcher(query: "apple.*tree|seed").ftsQuery)
        XCTAssertNil(ZettelSearchMatcher(query: "seeds?").ftsQuery)
        XCTAssertEqual(ZettelSearchMatcher(query: "^[Ww]riting.*[Bb]otany$").ftsQuery, "\"riting\" AND \"otany\"")
        XCTAssertNil(ZettelSearchMatcher(query: "[a-z]eed|tree").ftsQuery)
        XCTAssertNil(ZettelSearchMatcher(query: "se[e]ds?").ftsQuery)
        XCTAssertEqual(try db.searchZettelNotes(query: "^[Ww]riting.*[Bb]otany$").map(\.id), [note.id])
        for query in ["STORY\twrit", "s[e]+d  wr.ting", "seed [", "botan SEED", "writing.*seed"] {
            XCTAssertTrue(ZettelSearchMatcher(query: query).matches(note))
            XCTAssertEqual(try db.searchZettelNotes(query: query).map(\.id), [note.id], query)
        }
        XCTAssertTrue(try db.searchZettelNotes(query: "unknown [").isEmpty)
        note.body = "Orchard"
        try db.saveZettelNote(note)
        XCTAssertTrue(try db.searchZettelNotes(query: "seed").isEmpty)
        XCTAssertEqual(try db.searchZettelNotes(query: "orchard").count, 1)
        try db.deleteZettelNote(id: note.id)
        try db.execute("INSERT INTO zettel_notes_fts(zettel_notes_fts, rank) VALUES('integrity-check', 1)")
    }

    func testReadingExcerptsAndTitlePromotion() throws {
        let db = try Database(inMemory: true)
        let doc = Document(title: "Source", filePath: "source.pdf", md5: "hash", totalPages: 1)
        let topic = Topic(title: "Reading", bookMD5List: [doc.md5])
        try db.insertDocument(doc)
        try db.insertTopic(topic)
        let bib = URL(fileURLWithPath: "/tmp/books.bib")
        try db.saveReferenceStudyLink(.init(topicID: topic.id), bibliography: bib, key: "Notebook")
        try db.saveReferenceStudyLink(.init(topicID: topic.id, bookMD5: doc.md5), bibliography: bib, key: "Book")
        var card = NoteCard(topicId: topic.id, bookMD5: doc.md5, title: "\n\t ", highlightText: "Passage",
                            updatedAt: date.addingTimeInterval(1))
        let others = [
            NoteCard(topicId: topic.id, highlightPicHash: "image", updatedAt: date),
            NoteCard(topicId: topic.id, excerptSegments: [.init(text: "segment")], updatedAt: date),
            NoteCard(topicId: topic.id, mediaType: "audio", updatedAt: date),
            NoteCard(topicId: topic.id, mediaType: "video", updatedAt: date),
            NoteCard(topicId: topic.id, videoStartTime: 0, updatedAt: date)
        ]
        for item in others + [card] {
            XCTAssertTrue(item.isFleetingExcerpt)
            try db.insertCard(item)
        }
        try db.insertCard(NoteCard(topicId: topic.id, highlightText: "\t", notesText: "Standalone",
                                   excerptSegments: [.init(text: " ")]))
        let list = try db.fleetingMindMapExcerpts()
        XCTAssertEqual(list.count, 6)
        XCTAssertEqual(list.first?.id, card.id)
        XCTAssertEqual(list.first?.topicTitle, "Reading")
        XCTAssertEqual(list.first?.documentTitle, "Source")
        XCTAssertEqual(list.first?.citationKey, "Book")
        XCTAssertEqual(list.last?.citationKey, "Notebook")
        card.title = title
        try db.updateCard(card)
        XCTAssertEqual(Set(try db.fleetingMindMapExcerpts().map(\.id)), Set(others.map(\.id)))
    }

    func testOrgRoundTripsAndHashes() throws {
        for kind in ZettelNoteKind.allCases {
            let project = kind == .project ? "Draft" : nil
            let note = ZettelNote(kind: kind, title: kind == .fleeting ? "" : title, body: "A\n\n** Nested\nText",
                tags: ["reading","书"], citationKey: kind == .literature ? "Author2025" : nil,
                pageOrLocation: kind == .literature ? "p. 8" : nil, excerpt: kind == .literature ? "First\nSecond" : "",
                projectId: project == nil ? nil : UUID(), sourceCardId: UUID(), sourceBookMD5: "hash",
                extraOrgMetadata: ":ROAM_ALIASES: \"Second name\"\n#+custom: yes\n:LOGBOOK:\nentry\n:END:",
                createdAt: date, updatedAt: date.addingTimeInterval(42))
            let text = ZettelOrgCodec.serialize(note, projectName: project)
            let parsed = try ZettelOrgCodec.parse(text)
            XCTAssertEqual(parsed.note, note)
            XCTAssertEqual(parsed.projectName, project)
            XCTAssertEqual(try ZettelOrgCodec.dbHash(note), try ZettelOrgCodec.dbHash(parsed.note))
            XCTAssertNotEqual(ZettelOrgCodec.orgHash(text), ZettelOrgCodec.orgHash(text + " "))
            XCTAssertEqual(ZettelOrgCodec.orgHash(text).count, 64)
            let expected = kind == .fleeting ? "\(note.id.uuidString.lowercased()).org" :
                "20231114221320-writing_clarifies_what_we_understand.org"
            XCTAssertEqual(ZettelOrgCodec.filename(for: note), expected)
        }
        XCTAssertThrowsError(try ZettelOrgCodec.parse("#+title: Missing ID\n* Child\n:PROPERTIES:\n:ID: \(UUID())\n:END:"))
    }

    func testEmacsSectionIDsStayInTheirOwnDrawer() throws {
        let fileID = UUID(), sectionID = UUID()
        let source = """
            :PROPERTIES:
            :ID: \(fileID)
            :CUSTOM: value:
            :END:
            #+TITLE: \(title)
            #+nodeType: literature

            * DETAIL
            Body
            * EXCERPT
            :PROPERTIES:
            :ID: \(sectionID)
            :PAGE_OR_LOCATION: 42
            :END:
            Text
            """
        let note = try ZettelOrgCodec.parse(source).note
        let text = ZettelOrgCodec.serialize(note)
        XCTAssertTrue(text.contains("* EXCERPT\n:PROPERTIES:\n:PAGE_OR_LOCATION: 42\n:ID: \(sectionID)\n:END:"))
        XCTAssertEqual(try ZettelOrgCodec.parse(text).note.id, fileID)
        XCTAssertTrue(text.contains(":CUSTOM: value:\n:END:"))
    }

    func testVaultImportPreservesUUIDsMediaReferencesAndLegacyWarnings() throws {
        let db = try Database(inMemory: true)
        let tmp = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: tmp) }
        let root = tmp.appendingPathComponent("vault")
        let media = try MediaStorage(directoryURL: tmp.appendingPathComponent("media"))
        let importer = RomanticNoteImporter(database: db, mediaStorage: media, bibliographyDirectory: tmp.appendingPathComponent("bib"))
        let a = UUID(), b = UUID(), c = UUID(), d = UUID()
        func write(_ path: String, _ text: String) throws {
            let url = root.appendingPathComponent(path)
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try text.write(to: url, atomically: true, encoding: .utf8)
        }
        try write("notes/permanent/a.org", """
            :PROPERTIES:
            :ID: \(a)
            :ROAM_ALIASES: "Other name"
            :END:
            #+TITLE: Legacy
            #+nodeType: permanent

            [[id:\(b)][Reference]] [[file:../../image.png]]
            """)
        try write("notes/literature/Key/b.org", """
            :PROPERTIES:
            :ID: \(b)
            :END:
            #+title: \(title)
            #+nodeType: literature
            #+nodeSubType: Key#+filetags: :study:book:

            * DETAIL
            Explanation
            * EXCERPT
            :PROPERTIES:
            :PAGE_OR_LOCATION: 15
            :END:
            Quotation
            """)
        try write("notes/project/Manuscript/c.org", ":PROPERTIES:\n:ID: \(c)\n:END:\n#+title:\n\nA draft")
        try write("notes/fleeting/d.org", ":PROPERTIES:\n:ID: \(d)\n:END:\n#+title:\n\nCapture")
        try write("refs.bib", "@book{Key,title={Reading}}")
        let png = try XCTUnwrap(Data(base64Encoded: "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mP8/x8AAwMCAO+jRZkAAAAASUVORK5CYII="))
        try png.write(to: root.appendingPathComponent("image.png"))
        for pass in 0..<2 {
            if pass == 1 {
                var local = try XCTUnwrap(db.getZettelNote(id: d))
                local.body = "Edited locally"
                try db.saveZettelNote(local)
            }
            let report = try importer.importVault(at: root)
            XCTAssertEqual(report.warnings.count, pass, "\(report.warnings)")
            XCTAssertEqual(report.importedNoteIDs, pass == 0 ? [a,b,c,d] : [])
            XCTAssertEqual(try db.getZettelNote(id: d)?.body, pass == 0 ? "Capture" : "Edited locally")
            XCTAssertEqual(Set(report.legacyNotes.keys), [a])
            XCTAssertEqual(report.bibliographies.values.first?.first?.key, "Key")
            let image = try XCTUnwrap(report.images.values.first)
            XCTAssertNotNil(media.loadImage(hash: image))
            let first = try XCTUnwrap(db.getZettelNote(id: a))
            XCTAssertTrue(first.body.contains("[[file:media/\(image)]]"))
            XCTAssertEqual(first.extraOrgMetadata, ":ROAM_ALIASES: \"Other name\"")
            XCTAssertEqual(try db.forwardLinks(forZettelId: a).map(\.targetId), [b])
            let second = try XCTUnwrap(db.getZettelNote(id: b))
            XCTAssertEqual(second.tags, ["study","book"])
            XCTAssertEqual(second.pageOrLocation, "15")
            XCTAssertEqual(second.citationKey, "Key")
            XCTAssertEqual(second.body, "Explanation")
            XCTAssertEqual(second.excerpt, "Quotation")
            XCTAssertEqual(try db.zettelProjects().map(\.name), ["Manuscript"])
            XCTAssertEqual(try db.getZettelNote(id: c)?.projectId, try db.zettelProjects().first?.id)
            for kind in ZettelNoteKind.allCases { XCTAssertEqual(try db.zettelNotes(kind: kind).count, 1) }
        }
    }
}

extension ZettelCoreTests {
    func testTagScopeAndStableSortedPages() throws {
        let db = try Database(inMemory: true)
        let topic = Topic(title: "Source")
        try db.insertTopic(topic)
        let a = ZettelNote(kind: .permanent, title: "Zulu", tags: ["wiki", "#Wiki", "alpha"],
                           createdAt: date, updatedAt: date.addingTimeInterval(2))
        let b = ZettelNote(kind: .literature, title: "Bravo", body: "[[id:\(a.id)]]", tags: ["wiki"],
                           createdAt: date.addingTimeInterval(1))
        let c = ZettelNote(kind: .permanent, title: "Alpha", body: "[[id:\(a.id)]]", tags: ["beta"],
                           createdAt: date.addingTimeInterval(3))
        for note in [a,b,c] { try db.saveZettelNote(note, validate: false) }
        let orders: [(NotesSort, [UUID])] = [(.updated, [c.id,a.id,b.id]), (.created, [c.id,b.id,a.id]),
                                            (.title, [c.id,b.id,a.id]), (.linked, [a.id,c.id,b.id])]
        for (sort, expected) in orders {
            var ids = [UUID]()
            var cursor: Int? = 0
            while let offset = cursor {
                let page = try db.notesPage(.all, offset: offset, limit: 1, sort: sort)
                ids += page.items.map(\.note.id)
                cursor = page.next
                if let cursor, cursor <= offset { XCTFail("Cursor did not advance"); break }
            }
            XCTAssertEqual(ids, expected)
        }
        try db.insertCard(NoteCard(topicId: topic.id, title: "Tagged", tags: ["#wiki"]))
        let tags = try db.vaultTags()
        XCTAssertEqual(tags.map { $0.name.lowercased() }, ["wiki","alpha","beta"])
        XCTAssertEqual(tags.map(\.count), [3,1,1])
        XCTAssertEqual(try db.notesPage(.all, offset: 0, limit: 64, tag: "WIKI").items.count, 3)
        XCTAssertEqual(try db.notesPage(.permanent(true), offset: 0, limit: 64, query: "Bravo", tag: "wiki").items.map(\.note.id), [b.id])
        let catalog = (0..<10).map { VaultTag(name: "wiki\($0)", count: 1) }
        XCTAssertEqual(VaultTag.matching(catalog, query: "#Wi", excluding: ["wiki0"]), Array(catalog[1...6]))
    }

    func testFormattedNoteBlocksAndLinks() throws {
        let id = UUID()
        let blocks = try ZettelProse.parse("""
            # Ideas
            **Strong** _soft_ `code`
            - [[id:\(id)]] and [[id:\(id)][Custom]]
            2. [[https://example.org][Web]]
            > quote
            [[file:media/first.png]]![](media/second.jpg)
            ** Org
            #+begin_quote
            *bold* /italic/ ~code~
            #+end_quote
            """, titles: [id: "Resolved"])
        XCTAssertEqual(blocks.map(\.style), [.heading(1), .paragraph, .list("•"), .list("2."), .quote,
                                            .image("first.png"), .image("second.jpg"), .heading(2), .quote])
        XCTAssertEqual(String(blocks[1].text.characters), "Strong soft code")
        XCTAssertEqual(String(blocks[2].text.characters), "Resolved and Custom")
        XCTAssertEqual(blocks[2].text.runs.compactMap(\.link).map(\.lastPathComponent), [id.uuidString, id.uuidString])
        XCTAssertEqual(blocks[3].text.runs.first?.link?.host, "example.org")
        XCTAssertEqual(String(blocks[8].text.characters), "bold italic code")
        XCTAssertEqual(try ZettelProse.parse("![](media/../x)").first?.style, .paragraph)
    }
}

extension ZettelCoreTests {
    func testReviewMigrationAndGrades() throws {
        let db = try Database(inMemory: true)
        let note = ZettelNote(kind: .permanent, title: title)
        try db.saveZettelNote(note)
        try db.execute("DROP TABLE zettel_reviews; PRAGMA user_version=24")
        try db.initializeSchema()
        try db.enrollZettel(note.id, at: date)
        var item = try XCTUnwrap(db.zettelReviews().first)
        for grade in [ReviewGrade.good, .easy, .again, .hard] {
            let next = try db.rateZettel(item, grade: grade, at: item.dueDate)
            XCTAssertEqual(next, SRSEngine.review(item, grade: grade.rawValue, at: item.dueDate))
            try db.enrollZettel(note.id)
            XCTAssertEqual(try db.zettelReviews(), [next])
            item = next
        }
        try db.deleteZettelNote(id: note.id)
        XCTAssertTrue(try db.zettelReviews().isEmpty)
        let fleeting = ZettelNote(kind: .fleeting, body: "Quick idea")
        try db.saveZettelNote(fleeting)
        XCTAssertThrowsError(try db.enrollZettel(fleeting.id))
    }
}
