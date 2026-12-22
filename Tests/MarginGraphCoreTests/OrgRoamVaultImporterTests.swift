import XCTest
#if os(iOS)
@testable import MarginGraph
#else
@testable import MarginGraphCore
#endif

final class OrgRoamVaultImporterTests: XCTestCase {
    private let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    private var vault: URL { root.appendingPathComponent("vault") }
    private var bib: URL { vault.appendingPathComponent("ebib/refs.bib").resolvingSymlinksInPath() }

    override func tearDownWithError() throws {
        if FileManager.default.fileExists(atPath: root.path) { try FileManager.default.removeItem(at: root) }
    }

    private func media() throws -> MediaStorage {
        #if os(iOS)
        return MediaStorage(library: Library(stagingIn: root))
        #else
        return try MediaStorage(directoryURL: root.appendingPathComponent("media"))
        #endif
    }

    private func write(_ path: String, _ body: String) throws {
        let url = vault.appendingPathComponent(path)
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try body.write(to: url, atomically: true, encoding: .utf8)
    }

    private func file(_ id: UUID, title: String = "Each note contributes another idea", key: String? = nil) -> String {
        let refs = key.map { ":ROAM_REFS: cite:\($0)\n" } ?? ""
        return ":PROPERTIES:\n:ID: \(id.uuidString.lowercased())\n\(refs):END:\n#+title: \(title)\n"
    }

    @MainActor func testFullVaultAndNavigation() async throws {
        let db = try Database(inMemory: true)
        let topic = Topic(title: "Source")
        try db.insertTopic(topic)
        let card = NoteCard(topicId: topic.id, bookMD5: "pdf", title: "A Study card in Notes", highlightText: "Passage")
        try db.insertCard(card)
        let a = UUID(), b = UUID(), book = UUID(), child = UUID(), project = UUID(), quick = UUID()
        try write("ebib/refs.bib", "@book{Key, title={Another title}}")
        try write("roam/wiki/topic.org", file(b) + "#+filetags: :wiki:read:wiki:\n[[id:\(a)]]")
        let original = file(a) + "[[id:\(card.id)][Label]] [[id:\(b)]] [[id:\(book)]] [[id:\(child)]] [[file:ltximg/a.png]]"
        try write("roam/a.org", original)
        try write("roam/.duplicate.org", original)
        try FileManager.default.createDirectory(at: vault.appendingPathComponent("roam/ltximg"), withIntermediateDirectories: true)
        let png = try XCTUnwrap(Data(base64Encoded: "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mP8/x8AAwMCAO+ip1sAAAAASUVORK5CYII="))
        try png.write(to: vault.appendingPathComponent("roam/ltximg/a.png"))
        try write("roam/fleeting/daily.org", file(quick) + "Capture")
        try write("roam/project/Story/ideas.org", file(project) + "[[id:\(card.id)]] margin-graph://note/\(card.id)")
        try write("roam/literature/source.org", file(book, title: "It&#39;s &quot;A&amp;B&quot;", key: "&Key") + """
            #+filetags: :book:read:
            * Container
            ** Already in Study
            :PROPERTIES:
            :ID: \(card.id)
            :MARGINGRAPH_LINK: margin-graph://note/\(card.id)
            :END:
            Duplicate text
            *** Short :extra:read:
            :PROPERTIES:
            :ID: \(child)
            :CREATED: [2022-02-22 Tue 09:00]
            :MODIFIED: [2022-02-22 Tue 10:00]
            :NOTER_PAGE: 12
            :NOTER_PAGE_END: 14
            :END:
            &lt;excerpt&gt; [[id:\(card.id)]]
            """)
        let store = try ZettelWorkspaceStore(database: db, media: media())
        await store.importVault(vault)
        let report = try XCTUnwrap(store.report, store.error ?? "")
        XCTAssertEqual(report.importedNoteIDs, [a, b, book, child, project, quick])
        XCTAssertEqual(report.deduplicatedStudyCards, 1)
        XCTAssertEqual(report.cardLinks, 3)
        XCTAssertEqual(report.zettelLinks, 4)
        XCTAssertTrue(report.unresolvedIDs.isEmpty)
        XCTAssertTrue(report.warnings.isEmpty, "\(report.warnings)")
        XCTAssertNotNil(report.legacyNotes[child])
        XCTAssertEqual(report.images.count, 1)
        XCTAssertTrue(try XCTUnwrap(db.getZettelNote(id: a)).body.contains("[[file:media/"))
        XCTAssertEqual(try String(contentsOf: vault.appendingPathComponent("roam/a.org"), encoding: .utf8), original)
        XCTAssertNil(try db.getZettelNote(id: card.id))
        XCTAssertEqual(try db.getZettelNote(id: b)?.tags, ["wiki", "read"])
        XCTAssertEqual(try db.getZettelNote(id: quick)?.kind, .fleeting)
        XCTAssertEqual(try db.getZettelNote(id: project)?.projectId, try db.zettelProjects().first?.id)
        XCTAssertEqual(try db.getZettelNote(id: book)?.title, "It's \"A&B\"")
        XCTAssertEqual(try db.getZettelNote(id: book)?.sourceBookMD5, "pdf")
        XCTAssertEqual(try db.getZettelNote(id: book)?.body, "")
        let quote = try XCTUnwrap(db.getZettelNote(id: child))
        XCTAssertEqual(quote.title, "Short")
        XCTAssertEqual(quote.tags, ["book", "read", "extra"])
        XCTAssertEqual(quote.pageOrLocation, "pp. 12–14")
        XCTAssertEqual(quote.citationKey, "Key")
        XCTAssertTrue(quote.excerpt.hasPrefix("<excerpt>"))
        XCTAssertEqual(quote.updatedAt.timeIntervalSince(quote.createdAt), 3600)
        XCTAssertEqual(try db.referenceStudyLink(bibliography: bib, key: "Key"), .init(topicID: topic.id, bookMD5: "pdf"))
        XCTAssertEqual(try db.forwardLinks(forZettelId: a).first?.targetKind, .card)
        XCTAssertEqual(try db.forwardLinks(forZettelId: project).count, 1)
        XCTAssertEqual(Set(try db.backlinks(forCardId: card.id).map(\.sourceId)), [a, child, project])
        XCTAssertEqual(Set(try db.zettelNotesLinkedToCard(cardId: card.id).map(\.id)), [a, child, project])
        let graph = try db.zettelGraphData()
        XCTAssertEqual(Set(graph.nodes.map(\.id)), [a, b, child, book, card.id])
        let node = try XCTUnwrap(graph.nodes.first { $0.id == card.id })
        XCTAssertEqual(node.group, 2)
        XCTAssertEqual(node.citationKey, "Key")
        XCTAssertEqual(node.label, card.title)
        XCTAssertTrue(graph.links.contains(.init(source: a, target: card.id)))
        await store.open(a)?.value
        await store.open(node.id)?.value
        XCTAssertEqual(store.draft?.study?.id, card.id)
        XCTAssertEqual(store.mode, .literature)
        store.travel(back: true)
        XCTAssertEqual(store.draft?.id, a)
        let before = try db.allZettelNotes()
        await store.importVault(vault)
        XCTAssertEqual(store.report?.importedNoteIDs.count, 0)
        XCTAssertEqual(store.report?.warnings, [])
        XCTAssertEqual(try db.allZettelNotes(), before)
        XCTAssertEqual(try db.zettelProjects().map(\.name), ["Story"])
        XCTAssertEqual(try db.zettelGraphData(), graph)
    }

    @MainActor func testReconcileReverseEdgeSourceAndUntitledPreview() async throws {
        let db = try Database(inMemory: true)
        let topic = Topic(title: "Source")
        try db.insertTopic(topic)
        let a = UUID()
        let card = NoteCard(topicId: topic.id, highlightText: "  Some\ntext  ", notesText: "[[id:\(a)]]")
        try db.saveZettelNote(.init(id: a, kind: .permanent, body: "[[id:\(card.id)]] margin-graph://note/\(card.id)"), validate: false)
        let source = ZettelNote(kind: .literature, sourceCardId: card.id)
        try db.saveZettelNote(source, validate: false)
        try db.insertCard(card)
        try db.reconcileZettelLinkTargets()
        XCTAssertEqual(try db.forwardLinks(forZettelId: a).map(\.targetKind), [.card])
        XCTAssertEqual(Set(try db.backlinks(forCardId: card.id).map(\.sourceId)), [a, source.id])
        let graph = try db.zettelGraphData()
        XCTAssertEqual(graph.nodes.first { $0.id == card.id }?.label, "Some text")
        XCTAssertTrue(graph.links.contains(.init(source: card.id, target: a)))
        XCTAssertEqual(try db.backlinks(forZettelId: a).map(\.sourceId), [card.id])
        XCTAssertTrue(graph.links.contains(.init(source: source.id, target: card.id)))
        let store = try ZettelWorkspaceStore(database: db, media: media())
        await store.open(card.id)?.value
        XCTAssertEqual(store.draft?.study?.id, card.id)
        XCTAssertEqual(store.mode, .fleeting)
        try db.saveZettelNote(.init(id: card.id, kind: .permanent), validate: false)
        try db.reconcileZettelLinkTargets()
        XCTAssertEqual(try db.forwardLinks(forZettelId: a).map(\.targetKind), [.zettel])
    }

    func testFallbackPreservedChoicesVideoAndLegacyURLs() throws {
        let db = try Database(inMemory: true)
        let topic = Topic(title: "Matched title")
        let preferred = Topic(title: "My choice")
        try db.insertTopic(topic)
        try db.insertTopic(preferred)
        let card = NoteCard(topicId: topic.id, bookMD5: "pdf", title: "Original")
        try db.insertCard(card)
        try write("ebib/refs.bib", "@book{Key,title={Matched title}}\n@book{Saved,title={Other}}")
        try db.saveReferenceStudyLink(.init(topicID: preferred.id), bibliography: bib, key: "Saved")
        let rootID = UUID(), skipped = UUID(), clip = UUID()
        try write("roam/literature/a.org", file(rootID, key: "Key") + """
            Book prose &amp; notes
            * Lecture
            ** Segment
            :PROPERTIES:
            :ID: \(clip)
            :MPV_POSITION_START: 00:02:04
            :END:
            text
            """)
        try write("roam/literature/b.org", file(skipped, key: "&Saved") + """
            ** undefined
            :PROPERTIES:
            :MARGINNOTE_LINK: marginnote3app://note/\(card.id)
            :END:
            """)
        let report = try OrgRoamVaultImporter(database: db, mediaStorage: media()).importVault(at: vault)
        XCTAssertEqual(report.matchedByLegacyURL, 1)
        XCTAssertEqual(report.matchedReferences, ["Saved", "Key"])
        XCTAssertNil(try db.getZettelNote(id: skipped))
        XCTAssertEqual(try db.getZettelNote(id: rootID)?.body, "Book prose & notes")
        XCTAssertEqual(try db.getZettelNote(id: clip)?.pageOrLocation, "00:02:04")
        XCTAssertEqual(try db.referenceStudyLink(bibliography: bib, key: "Key")?.topicID, topic.id)
        XCTAssertEqual(try db.referenceStudyLink(bibliography: bib, key: "Saved")?.topicID, preferred.id)
    }

    func testUnicodeVaultIgnoresRecoveryFilesAndPreservesLocalChanges() throws {
        let db = try Database(inMemory: true)
        let importer = try OrgRoamVaultImporter(database: db, mediaStorage: media())
        let idea = UUID(), peer = UUID()
        let title = #"日本語の題名: [実例] "引用" *強調*"#
        try write("roam/项目/笔记.org", "\u{feff}" + file(idea, title: title) +
                  "#+filetags: :#wiki:项目/研究:\n[[id:\(peer)][参考 [書籍] 資料]]")
        try write("roam/文献.org", file(peer))
        try write("roam/文献.conflict-123.org", ":MG_CONFLICT_ID: \(peer)")
        try write("roam/#temp.org", "Incomplete buffer")
        XCTAssertEqual(try importer.importVault(at: vault).importedNoteIDs, [idea, peer])
        var saved = try XCTUnwrap(db.getZettelNote(id: idea))
        XCTAssertEqual(saved.title, title)
        XCTAssertEqual(saved.tags, ["#wiki", "项目/研究"])
        XCTAssertEqual(try db.backlinks(forZettelId: peer).first?.label, "参考 [書籍] 資料")
        saved.body += "\nLocalchanges"
        try db.saveZettelNote(saved)
        let repeated = try importer.importVault(at: vault)
        XCTAssertTrue(repeated.importedNoteIDs.isEmpty)
        XCTAssertEqual(repeated.warnings.count, 1)
        XCTAssertEqual(try db.allZettelNotes().count, 2)
        XCTAssertEqual(try db.searchZettelNotes(query: "Localchanges").map(\.id), [idea])
    }

    func testMissingTargetDoesNotCommitBrokenLinks() throws {
        let db = try Database(inMemory: true)
        let missing = UUID()
        try write("roam/a.org", file(UUID()) + "[[id:\(missing)]]")
        let importer = try OrgRoamVaultImporter(database: db, mediaStorage: media())
        XCTAssertThrowsError(try importer.importVault(at: vault)) { error in
            XCTAssertTrue(error.localizedDescription.contains(missing.uuidString))
        }
        XCTAssertTrue(try db.allZettelNotes().isEmpty)
    }

    func testLateFailureRollsBackVault() throws {
        let db = try Database(inMemory: true)
        let id = UUID()
        try write("roam/a.org", file(id))
        try write("roam/project/Story/b.org", file(UUID()) + "[[id:\(id)]]")
        try db.execute("CREATE TRIGGER reject_link BEFORE INSERT ON zettel_links BEGIN SELECT RAISE(ABORT,'stop'); END;")
        let importer = try OrgRoamVaultImporter(database: db, mediaStorage: media())
        XCTAssertThrowsError(try importer.importVault(at: vault))
        XCTAssertTrue(try db.zettelProjects().isEmpty)
        XCTAssertTrue(try db.allZettelNotes().isEmpty)
    }

    func testDeduplicatesUneditedMergedFragmentAliasesWhilePreservingLinkedOrEditedOnes() throws {
        let db = try Database(inMemory: true)
        let topic = Topic(title: "Premise", bookMD5List: ["pdf-premise"])
        try db.insertTopic(topic)
        let owner = NoteCard(topicId: topic.id, bookMD5: "pdf-premise", title: "Owner card",
                             highlightText: "Primary text", notesText: "Merged child passage.\r\nSecond sentence.")
        try db.insertCard(owner)

        let dupID = UUID(), legacyDupID = UUID(), referencedID = UUID(), editedID = UUID()
        let outgoingID = UUID(), peerID = UUID(), bookRootID = UUID()
        for id in [dupID, legacyDupID, referencedID, editedID, outgoingID] {
            try db.recordImportedNoteAlias(fragment: id, owner: owner.id)
        }

        try write("ebib/refs.bib", "@book{PremiseKey, title={Premise}}")
        try write("roam/peer.org", file(peerID) + "Links to [[id:\(referencedID)]]")
        try write("roam/literature/premise.org", file(bookRootID, title: "Premise", key: "PremiseKey") + """
            *** Merged child passage…
            :PROPERTIES:
            :ID: \(dupID)
            :NOTER_PAGE: 101
            :MARGINNOTE_LINK: marginnote3app://note/\(dupID)
            :END:
            Merged child passage.
            Second sentence.
            *** Legacy duplicate
            :PROPERTIES:
            :MARGINNOTE_LINK: marginnote3app://note/\(legacyDupID)
            :END:
            Merged child passage.
            *** Referenced fragment
            :PROPERTIES:
            :ID: \(referencedID)
            :NOTER_PAGE: 101
            :END:
            Merged child passage.
            *** Edited fragment
            :PROPERTIES:
            :ID: \(editedID)
            :NOTER_PAGE: 101
            :END:
            User added extra commentary not in owner card.
            *** Fragment with outgoing link
            :PROPERTIES:
            :ID: \(outgoingID)
            :NOTER_PAGE: 101
            :END:
            Merged child passage. [[id:\(peerID)]]
            """)

        let report = try OrgRoamVaultImporter(database: db, mediaStorage: media()).importVault(at: vault)
        XCTAssertEqual(report.deduplicatedStudyCards, 1)
        XCTAssertEqual(report.matchedByLegacyURL, 1)
        XCTAssertEqual(report.matchedReferences, ["PremiseKey"])
        XCTAssertEqual(try db.referenceStudyLink(bibliography: bib, key: "PremiseKey"),
                       .init(topicID: topic.id, bookMD5: "pdf-premise"))
        XCTAssertNil(try db.getZettelNote(id: dupID))
        XCTAssertNil(try db.getZettelNote(id: legacyDupID))
        XCTAssertNil(try db.getZettelNote(id: bookRootID))
        XCTAssertNotNil(try db.getZettelNote(id: referencedID))
        XCTAssertNotNil(try db.getZettelNote(id: editedID))
        XCTAssertNotNil(try db.getZettelNote(id: outgoingID))
        XCTAssertEqual(try db.forwardLinks(forZettelId: peerID).map(\.targetId), [referencedID])
        XCTAssertEqual(try db.forwardLinks(forZettelId: outgoingID).map(\.targetId), [peerID])
    }
}
