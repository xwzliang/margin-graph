import SQLite3
import XCTest
@preconcurrency import WebKit
#if os(iOS)
@testable import MarginGraph
#else
@testable import MarginGraphCore
#endif

private actor VaultCloud: CloudTransport {
    var files: [String: Data] = [:]
    var offline = false
    func setOffline(_ value: Bool) { offline = value }
    func list() throws -> Set<String> {
        if offline { throw CloudError.http(503) }
        return Set(files.keys)
    }
    func get(_ key: String) throws -> Data {
        guard let bytes = files[key] else { throw CloudError.http(404) }
        return bytes
    }
    func put(_ data: Data, at key: String) { files[key] = data }
}

final class ZettelGraphAndCloudTests: XCTestCase {
    private func peer(_ server: VaultCloud) throws -> (CloudLibrary, CloudSync) {
        let directory = URL.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let media = directory.appendingPathComponent("Media")
        try FileManager.default.createDirectory(at: media, withIntermediateDirectories: true)
        addTeardownBlock { try FileManager.default.removeItem(at: directory) }
        let library = CloudLibrary(db: try Database(inMemory: true), storage: directory, media: media)
        return (library, try CloudSync(library: library, transport: server))
    }

    private func graph() throws -> ZettelGraphData {
        let db = try Database(inMemory: true)
        let project = ZettelProject(name: "Field notes")
        try db.saveZettelProject(project)
        let scoped = ZettelNote(kind: .project, body: "Draft", projectId: project.id)
        let fleeting = ZettelNote(kind: .fleeting, body: "Inbox")
        let book = ZettelNote(kind: .literature, title: "Reading brings distant lives together")
        let title = "理解世界的方式 \"\u{60}\\\n</script><b> & 👀"
        let note = ZettelNote(kind: .permanent, title: title,
            body: [book.id, scoped.id, fleeting.id, UUID()].map {
                ZettelLinkSyntax.orgLink(id: $0, label: "Link")
            }.joined(separator: "\n"))
        for item in [note, scoped, fleeting, book] { try db.saveZettelNote(item) }
        let result = try db.zettelGraphData()
        XCTAssertEqual(Set(result.nodes.map(\.id)), [book.id, note.id])
        XCTAssertEqual(result.nodes.first { $0.id == note.id }?.label, title)
        XCTAssertEqual(result.links, [ZettelGraphEdge(source: note.id, target: book.id)])
        return result
    }

    func testOfflineGraphResourcesAndPayload() throws {
        let base = try XCTUnwrap(ZettelGraphResources.index).deletingLastPathComponent()
        for name in ["index.html", "draw_graph.js", "force-graph.min.js", "3d-force-graph.min.js"] {
            XCTAssertFalse(try Data(contentsOf: base.appendingPathComponent(name)).isEmpty)
        }
        let payload = try graph()
        XCTAssertEqual(try JSONDecoder().decode(ZettelGraphData.self, from: JSONEncoder().encode(payload)), payload)
    }

    @MainActor func testOfflineWebKitModeChangesAndEmptyState() async throws {
        let url = try XCTUnwrap(ZettelGraphResources.index)
        let web = WKWebView(frame: CGRect(x: 0, y: 0, width: 480, height: 360))
        web.configuration.userContentController.addUserScript(WKUserScript(source: """
            window.graphErrors = [];
            // Offscreen WebKit views may suspend requestAnimationFrame.
            window.requestAnimationFrame = callback => setTimeout(() => callback(performance.now()), 16);
            window.cancelAnimationFrame = clearTimeout;
            window.addEventListener("error", e => graphErrors.push(e.message + " " + e.lineno + ":" + e.colno));
            """, injectionTime: .atDocumentStart, forMainFrameOnly: true))
        web.loadFileURL(url, allowingReadAccessTo: url.deletingLastPathComponent())
        for _ in 0..<200 where web.isLoading { try await Task.sleep(for: .milliseconds(50)) }
        let json = String(decoding: try JSONEncoder().encode(graph()), as: UTF8.self)
        for mode in ["2d", "3d", "2d", "3d"] {
            let state = try await web.callAsyncJavaScript("""
                if (!window.__zettelGraphState.nodeCount) {
                  window.renderZettelGraph(json, mode)
                  window.fitZettelGraph()
                }
                else window.setZettelMode(mode)
                const s = window.__zettelGraphState
                return [s.mode, s.nodeCount, s.linkCount, document.querySelectorAll('#graph canvas').length].join(',')
                """, arguments: ["mode": mode, "json": json], in: nil, contentWorld: .page)
            XCTAssertEqual(state as? String, mode + ",2,1,1")
            try await Task.sleep(for: .milliseconds(400))
            let errors = try await web.evaluateJavaScript("graphErrors.join(',')")
            XCTAssertEqual(errors as? String, "")
            if mode == "2d" {
                let painted = try await web.evaluateJavaScript("""
                    (() => {
                      const c = document.querySelector('#graph canvas')
                      return c.getContext('2d').getImageData(0,0,c.width,c.height).data.some(v => v > 0)
                    })()
                    """)
                XCTAssertEqual(painted as? Bool, true)
            }
        }
        let empty = try await web.evaluateJavaScript("""
            window.renderZettelGraph('{"nodes":[],"links":[]}', '2d');
            !document.querySelector('#empty').hidden && !document.querySelector('#graph canvas')
            """)
        XCTAssertEqual(empty as? Bool, true)
    }

    func testImageExcerptOCRTextAndImageSyncTogether() async throws {
        let server = VaultCloud()
        let (a, one) = try peer(server), (b, two) = try peer(server)
        let topic = Topic(title: "Scans")
        try a.db.insertTopic(topic)
        let id = CloudID(.notebook, topic.id)
        let bytes = try XCTUnwrap(Data(base64Encoded: "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mNk+A8AAQUBAScY42YAAAAASUVORK5CYII="))
        let key = bytes.cloudDigest + ".png"
        try bytes.write(to: a.media.appendingPathComponent(key))
        let card = NoteCard(topicId: topic.id, highlightPicHash: key)
        try a.db.insertCard(card)
        try await one.select(id)
        _ = try await one.sync()
        _ = try await two.sync()
        try await two.select(id)
        _ = try await two.sync()
        let saved = try XCTUnwrap(a.db.getCard(id: card.id))
        try a.db.updateCard(XCTUnwrap(saved.applyingCaptureOCR("Field evidence", to: saved)))
        _ = try await one.sync()
        _ = try await two.sync()
        XCTAssertEqual(try b.db.searchCards(query: "evidence").map(\.id), [saved.id])
        XCTAssertEqual(try b.db.getCard(id: saved.id)?.highlightPicHash, key)
        XCTAssertEqual(try Data(contentsOf: b.media.appendingPathComponent(key)), bytes)
    }

    func testVaultRoundTripAndConcurrentEdits() async throws {
        let server = VaultCloud()
        let (a, one) = try peer(server), (b, two) = try peer(server)
        var project = ZettelProject(name: "Research")
        try a.db.saveZettelProject(project)
        XCTAssertEqual(try a.catalog()[.zettelVault]?.title, "Zettelkasten Notes")
        let bytes = try XCTUnwrap(Data(base64Encoded: "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mNk+A8AAQUBAScY42YAAAAASUVORK5CYII="))
        let name = bytes.cloudDigest + ".png"
        try bytes.write(to: a.media.appendingPathComponent(name))
        let book = ZettelNote(kind: .literature, title: "旧标题", body: "[[file:media/\(name)]]",
                              citationKey: "author", pageOrLocation: "page 7", sourceCardId: UUID(),
                              sourceBookMD5: "source", extraOrgMetadata: ":CUSTOM: preserved")
        let link = ZettelLinkSyntax.orgLink(id: book.id, label: "原文")
        let idea = ZettelNote(kind: .permanent, title: "Close reading makes connections visible",
                              body: "first\n\(link)\nlast", tags: ["ideas", "阅读"], excerpt: "one two three")
        let inbox = ZettelNote(kind: .fleeting, body: "Something to revisit")
        let work = ZettelNote(kind: .project, body: link, projectId: project.id)
        for note in [book, idea, inbox, work] { try a.db.saveZettelNote(note, validate: false) }
        project.outline = .init(order: [idea.id, work.id, book.id])
        try a.db.saveZettelProject(project)
        try await one.select(.zettelVault)
        _ = try await one.sync()
        let catalog = try await two.sync()
        XCTAssertNil(catalog.local[.zettelVault])
        XCTAssertNotNil(catalog.remote[.zettelVault])
        try await two.select(.zettelVault)
        let download = try await two.sync()
        XCTAssertTrue(download.refreshedZettel)
        XCTAssertTrue(download.downloaded.contains(.zettelVault))
        XCTAssertEqual(try b.db.zettelProjects(), try a.db.zettelProjects())
        let remote = try XCTUnwrap(b.db.getZettelProject(id: project.id))
        XCTAssertEqual(try b.db.outlineNotes(remote).map(\.id), [idea.id, work.id, book.id])
        XCTAssertEqual(try b.db.allZettelNotes(), try a.db.allZettelNotes())
        XCTAssertEqual(try b.db.forwardLinks(forZettelId: idea.id), try a.db.forwardLinks(forZettelId: idea.id))
        XCTAssertEqual(try b.db.backlinks(forZettelId: book.id), try a.db.backlinks(forZettelId: book.id))
        XCTAssertEqual(try Data(contentsOf: b.media.appendingPathComponent(name)), bytes)
        try FileManager.default.removeItem(at: b.media.appendingPathComponent(name))
        let repaired = try await two.sync()
        XCTAssertTrue(repaired.refreshedZettel)
        XCTAssertEqual(try Data(contentsOf: b.media.appendingPathComponent(name)), bytes)
        let mirror = ZettelOrgSyncState(noteId: idea.id, relativePath: "idea.org", lastSyncedDBHash: "base",
                                        lastSyncedOrgHash: "org", lastSyncedOrgText: "previous")
        try b.db.saveZettelOrgSyncState(mirror)
        var left = idea, right = idea
        left.body = "opening\n\(link)\nlast"
        right.body = "first\n\(link)\nconclusion"
        left.excerpt = "ONE two three"
        right.excerpt = "one two THREE"
        left.title = "Authors reveal their assumptions gradually"
        right.title = "Readers question their assumptions carefully"
        try a.db.saveZettelNote(left)
        try b.db.saveZettelNote(right)
        _ = try await one.sync()
        _ = try await two.sync()
        _ = try await one.sync()
        let result = try XCTUnwrap(a.db.getZettelNote(id: idea.id))
        XCTAssertEqual(result, try b.db.getZettelNote(id: idea.id))
        XCTAssertEqual(result.body, "opening\n\(link)\nconclusion")
        XCTAssertEqual(result.excerpt, "ONE two THREE")
        XCTAssertTrue([left.title, right.title].contains(result.title))
        XCTAssertEqual(try b.db.zettelOrgSyncState(noteId: idea.id)?.lastSyncedDBHash, "base")
        for db in [a.db, b.db] {
            XCTAssertEqual(try db.searchZettelNotes(query: "opening conclusion").map(\.id), [idea.id])
            XCTAssertTrue(try db.searchZettelNotes(query: "first").isEmpty)
        }
        try a.db.deleteZettelProject(id: project.id)
        try a.db.deleteZettelNote(id: idea.id)
        _ = try await one.sync()
        _ = try await two.sync()
        XCTAssertTrue(try b.db.zettelProjects().isEmpty)
        XCTAssertNil(try b.db.getZettelNote(id: work.id))
        XCTAssertTrue(try b.db.backlinks(forZettelId: book.id).isEmpty)
        XCTAssertTrue(try b.db.searchZettelNotes(query: "conclusion").isEmpty)
    }

    func testVerifiedEvictionRedownloadAndLastDeletion() async throws {
        let server = VaultCloud()
        let (a, one) = try peer(server), (b, two) = try peer(server)
        var note = ZettelNote(kind: .fleeting, body: "Original")
        try a.db.saveZettelNote(note)
        try await one.select(.zettelVault)
        _ = try await one.sync()
        try await two.select(.zettelVault)
        _ = try await two.sync()
        note.body = "Offline edit"
        try b.db.saveZettelNote(note)
        await server.setOffline(true)
        do { _ = try await two.removeDownload(.zettelVault); XCTFail("Eviction requires verification") }
        catch CloudError.http(503) {}
        XCTAssertEqual(try b.db.getZettelNote(id: note.id)?.body, note.body)
        await server.setOffline(false)
        let removed = try await two.removeDownload(.zettelVault)
        XCTAssertTrue(removed.refreshedZettel)
        XCTAssertNil(removed.local[.zettelVault])
        XCTAssertNotNil(removed.remote[.zettelVault])
        XCTAssertTrue(try b.db.allZettelNotes().isEmpty)
        _ = try await one.sync()
        XCTAssertEqual(try a.db.getZettelNote(id: note.id)?.body, note.body)
        try await two.select(.zettelVault)
        _ = try await two.sync()
        XCTAssertEqual(try b.db.getZettelNote(id: note.id)?.body, note.body)
        try b.db.deleteZettelNote(id: note.id)
        _ = try await two.sync()
        let empty = try await one.sync()
        XCTAssertTrue(empty.refreshedZettel)
        XCTAssertTrue(empty.verified.contains(.zettelVault))
        XCTAssertTrue(try a.db.allZettelNotes().isEmpty)
        let unchanged = try await two.sync()
        XCTAssertFalse(unchanged.changed)
        XCTAssertTrue(try b.db.allZettelNotes().isEmpty)
    }
}

#if os(macOS)
extension ZettelGraphAndCloudTests {
    @MainActor func testRefreshUpdatesCleanEditorAndPreservesDraftInActiveLibrary() async throws {
        let (library, _) = try peer(VaultCloud())
        let db = library.db
        let store = try ZettelWorkspaceStore(database: db, media: MediaStorage(directoryURL: library.media))
        var note = ZettelNote(kind: .permanent, title: "Ideas grow through repeated revision")
        try db.saveZettelNote(note)
        await store.open(note.id)?.value
        await store.refresh().value
        NotificationCenter.default.post(name: .zettelVaultDidRefresh, object: try Database(inMemory: true))
        XCTAssertEqual(store.graphRevision, 0)
        note.body = "First remote edit"
        try db.saveZettelNote(note)
        NotificationCenter.default.post(name: .zettelVaultDidRefresh, object: db)
        for _ in 0..<100 where store.notes.first?.body != note.body {
            try await Task.sleep(for: .milliseconds(10))
        }
        XCTAssertEqual(store.graphRevision, 1)
        XCTAssertEqual(store.draft?.note.body, note.body)
        store.draft?.note.body = "Local draft"
        note.body = "Another remote edit"
        try db.saveZettelNote(note)
        await store.refresh(afterSync: true).value
        XCTAssertEqual(store.notes.first?.body, note.body)
        XCTAssertEqual(store.draft?.note.body, "Local draft")
    }

    func testVaultMergeKeepsProjectsCreatedOfflineWithTheSameName() async throws {
        let cloud = VaultCloud()
        let (a, one) = try peer(cloud), (b, two) = try peer(cloud)
        for library in [a, b] {
            let project = ZettelProject(name: "Reading")
            try library.db.saveZettelProject(project)
            try library.db.saveZettelNote(ZettelNote(kind: .project, body: "A draft", projectId: project.id))
        }
        try await one.select(.zettelVault)
        try await two.select(.zettelVault)
        _ = try await one.sync()
        _ = try await two.sync()
        _ = try await one.sync()
        XCTAssertEqual(try a.db.zettelProjects(), try b.db.zettelProjects())
        XCTAssertEqual(try a.db.zettelProjectCounts().count, 2)
        XCTAssertEqual(try a.db.allZettelNotes(), try b.db.allZettelNotes())
    }
}
#endif

extension ZettelGraphAndCloudTests {
    @MainActor func testGraphFiltersAndOneHopSearchInBothModes() async throws {
        let web = WKWebView(frame: CGRect(x: 0, y: 0, width: 320, height: 240))
        let url = try XCTUnwrap(ZettelGraphResources.index)
        web.loadFileURL(url, allowingReadAccessTo: url.deletingLastPathComponent())
        for _ in 0..<200 where web.isLoading { try await Task.sleep(for: .milliseconds(50)) }
        let json = """
            {"nodes":[{"id":"a","label":"An inlet","kind":"permanent"},
                      {"id":"b","label":"Inlet","kind":"literature","citationKey":"Sea24"},
                      {"id":"c","label":"A tributary","kind":"study"},
                      {"id":"d","label":"Downstream","kind":"permanent"},
                      {"id":"e","label":"Unlinked","kind":"fleeting"}],
             "links":[{"source":"a","target":"b"},{"source":"b","target":"c"},{"source":"c","target":"d"}]}
            """
        for mode in ["2d", "3d"] {
            let result = try await web.callAsyncJavaScript("""
                const update = (hidden, connected, query) =>
                    updateZettelGraph('', mode, hidden, connected, query, false, false).join(',')
                const counts = updateZettelGraph(json, mode, [], true, 'INLET', false, false)
                const state = window.__zettelGraphState
                const values = [counts.join(','), state.matches.join(','), state.neighbors.join(','), state.best]
                values.push(update([], false, 'sea24'), state.neighbors.sort().join(','))
                values.push(update(['study'], true, ''), update(['literature','study'], true, ''))
                values.push(update(['fleeting'], false, ''), update(['permanent'], false, ''))
                return values
                """, arguments: ["json": json, "mode": mode], in: nil, contentWorld: .page)
            XCTAssertEqual(result as? [String], ["4,3,2", "a,b", "c", "b", "5,3,1", "a,c",
                                                 "2,1,0", "0,0,0", "4,3,0", "3,1,0"])
        }
    }

    @MainActor func testLargeGraphFocusAndPreviewBounds() async throws {
        let web = WKWebView(frame: CGRect(x: 0, y: 0, width: 375, height: 245))
        let url = try XCTUnwrap(ZettelGraphResources.index)
        web.loadFileURL(url, allowingReadAccessTo: url.deletingLastPathComponent())
        for _ in 0..<200 where web.isLoading { try await Task.sleep(for: .milliseconds(50)) }
        let value = try await web.evaluateJavaScript("""
            (() => {
                const nodes = Array.from({length: 640}, (_, id) =>
                    ({id: String(id), label: 'Observation ' + id, kind: id % 2 ? 'permanent' : 'study'}))
                const links = nodes.slice(1).map((n, i) => ({source: String(i), target: n.id}))
                const counts = updateZettelGraph(JSON.stringify({nodes, links}), '2d', [], true, 'Observation 639', true, false)
                const r = document.getElementById('label').getBoundingClientRect()
                const inside = r.width > 0 && r.left >= 0 && r.top >= 0 && r.right <= innerWidth && r.bottom <= innerHeight
                return [counts.join(','), window.__zettelGraphState.best, String(inside)]
            })()
            """)
        XCTAssertEqual(value as? [String], ["640,639,1", "639", "true"])
    }

    func testContextKeepsTheReferenceLineAndResolvesMultipleTokens() {
        let a = UUID(), b = UUID()
        func context(_ text: String) -> String {
            ZettelConnection.context(in: text, target: b) { id in
                id == a ? "A lake" : id == b ? "The reeds" : nil
            }
        }
        XCTAssertEqual(context(""), "")
        XCTAssertEqual(context("[[id:bad]]\n[[id:\(a)]]"), "")
        XCTAssertEqual(context("Unrelated\n🐦 [[id:\(a)]] by [[id:\(b)][stale]] and [[id:\(UUID())]].\r\nEnd"),
                       "🐦 A lake by The reeds and Unavailable note.")
        let long = context(String(repeating: "🪶", count: 200) + " margin-graph://zettel/\(b)")
        XCTAssertTrue(long.hasPrefix("…"))
        XCTAssertTrue(long.hasSuffix("The reeds"))
        XCTAssertFalse(long.contains(b.uuidString))
    }

    @MainActor func testStudyLinksResolveNavigateAndSupplyContextInBothDirections() async throws {
        let (library, _) = try peer(VaultCloud())
        let db = library.db
        let topic = Topic(title: "Fieldwork")
        try db.insertTopic(topic)
        let target = ZettelNote(kind: .permanent, title: "Migration follows the changing seasons")
        let related = ZettelNote(kind: .literature, title: "Surveys reveal a changing climate",
                                 body: "Intro\nSee [[id:\(target.id)][old]] for evidence.")
        for note in [target, related] { try db.saveZettelNote(note) }
        var card = NoteCard(topicId: topic.id, title: "Evidence", notesText: "Observations")
        ZettelStudyBridge.append(target, to: &card)
        ZettelStudyBridge.append(target, to: &card)
        ZettelStudyBridge.append(.init(kind: .fleeting), to: &card)
        XCTAssertEqual(card.notesText, "Observations\n\n" + target.orgLink)
        XCTAssertEqual(NoteTextLinks.displayText(card.notesText), "Observations\n\n" + target.title)
        XCTAssertEqual(NoteTextLinks.attributed(card.notesText).runs.compactMap(\.link),
                       [DeepLinkHandler.url(forZettel: target.id)])
        XCTAssertTrue(NoteTextLinks.connections(in: [card]).isEmpty)
        try db.insertCard(card)
        let excerpt = NoteCard(topicId: topic.id, highlightText: "See [[id:\(target.id)]] here.")
        try db.insertCard(excerpt)
        let graph = try db.zettelGraphData()
        XCTAssertEqual(Set(graph.nodes.filter { $0.kind == .study }.map(\.id)), [card.id, excerpt.id])
        XCTAssertEqual(Set(graph.links.map(\.source)), [card.id, excerpt.id, related.id])
        XCTAssertTrue(graph.links.allSatisfy { $0.target == target.id })
        let back = try await db.zettelRead { try $0.zettelConnections(for: target, study: false, backwards: true) }
        XCTAssertEqual(back.count, 3)
        XCTAssertEqual(back.first { $0.id == card.id }?.source, "Fieldwork")
        XCTAssertEqual(back.first { $0.id == card.id }?.snippet, "Observations · " + target.title)
        let legacy = DeepLinkHandler.url(forCard: card.id).absoluteString + "\n\n" + target.orgLink
        XCTAssertEqual(NoteTextLinks.attributed(legacy).runs.compactMap(\.link),
                       [DeepLinkHandler.url(forCard: card.id), DeepLinkHandler.url(forZettel: target.id)])
        XCTAssertEqual(back.first { $0.id == excerpt.id }?.snippet, "See \(target.title) here.")
        XCTAssertEqual(back.first { $0.id == related.id }?.snippet, "See \(target.title) for evidence.")
        let forward = try db.zettelConnections(for: related, study: false, backwards: false)
        XCTAssertEqual(forward.first?.snippet, "See \(target.title) for evidence.")
        let links = try await db.zettelRead { [card] in try ZettelStudyBridge.linkedNotes(in: card, database: $0) }
        #if os(iOS)
        let media = MediaStorage(library: Library(stagingIn: library.media))
        #else
        let media = try MediaStorage(directoryURL: library.media)
        #endif
        let store = ZettelWorkspaceStore(database: db, media: media)
        let navigation = ZettelNavigation(database: db) { store.show($0) }
        navigation.open(.existing(try XCTUnwrap(links.first)))
        XCTAssertEqual(store.draft?.id, target.id)
        await store.show(.linked(card.id))?.value
        XCTAssertEqual(store.draft?.study?.id, card.id)
    }
}

extension ZettelGraphAndCloudTests {
    // Count actual SQL executions on this isolated in-memory connection. A
    // local N+1 can fit a time budget while still being disastrous on SMB.
    private func measured<T>(_ label: String, budget: Duration, db: Database, statements: Int,
                             _ operation: () throws -> T) throws -> T {
        try db.withStatement("SELECT 1") { row in
            let connection = sqlite3_db_handle(row)
            var count = 0
            let start = ContinuousClock.now
            let value = try withUnsafeMutablePointer(to: &count) { pointer in
                sqlite3_trace_v2(connection, UInt32(SQLITE_TRACE_STMT), { _, context, _, sql in
                    // FTS5 traces its internal index-page reads as SQL comments.
                    if let sql, String(cString: sql.assumingMemoryBound(to: CChar.self)).hasPrefix("--") { return 0 }
                    context?.assumingMemoryBound(to: Int.self).pointee += 1
                    return 0
                }, pointer)
                defer { sqlite3_trace_v2(connection, 0, nil, nil) }
                return try operation()
            }
            let elapsed = start.duration(to: .now)
            print("Large library \(label) \(elapsed), \(count) statements")
            XCTAssertGreaterThan(count, 0)
            XCTAssertLessThanOrEqual(count, statements, label)
            XCTAssertLessThan(elapsed, budget, label)
            return value
        }
    }

    @MainActor func testLargeLibraryCatalogNotesInspectorAndGraph() async throws {
        let (library, _) = try peer(VaultCloud())
        let db = library.db
        let book = Document(title: "Field journal", filePath: "/sample.pdf", md5: "field", totalPages: 100)
        let target = ZettelNote(id: Document.stableUUID("target"), kind: .permanent,
                                title: "Wetland habitats vary with rainfall")
        try db.insertDocument(book)
        try db.saveZettelNote(target)
        try db.transaction {
            // Populate via the real FTS triggers, with 200 linked cards
            // among 10,000 and no random timing or UUID ordering ties.
            try db.execute("""
                WITH RECURSIVE n(i) AS (VALUES(0) UNION ALL SELECT i+1 FROM n WHERE i<199)
                INSERT INTO topics(id,title,book_md5_list,created_at,updated_at)
                SELECT printf('10000000-0000-4000-8000-%012d',i),'Topic '||i,'[]',i,i FROM n;
                WITH RECURSIVE n(i) AS (VALUES(0) UNION ALL SELECT i+1 FROM n WHERE i<9999)
                INSERT INTO cards(id,topic_id,book_md5,title,highlight_text,notes_text,mind_links,
                                  is_folded,start_page,color_index,tags,created_at,updated_at)
                SELECT printf('20000000-0000-4000-8000-%012d',i),
                       printf('10000000-0000-4000-8000-%012d',i%200),'field','Excerpt '||i,
                       'Observations '||i,CASE WHEN i<200 THEN 'See [[id:\(target.id)]] here.' ELSE '' END,
                       '[]',0,i,0,'[]',i,i FROM n;
                WITH RECURSIVE n(i) AS (VALUES(1) UNION ALL SELECT i+1 FROM n WHERE i<499)
                INSERT INTO zettel_notes(id,kind,title,body,created_at,updated_at)
                SELECT printf('30000000-0000-4000-8000-%012d',i),'literature','Field notes '||i,
                       'Observations '||i,i,i FROM n;
                INSERT INTO topic_document_exclusions(topic_id,book_md5)
                SELECT id,'field' FROM topics WHERE title='Topic 0';
                """)
            for i in 0..<20 {
                let deck = try db.createDeck(title: "Deck \(i)")
                try db.execute("""
                    INSERT INTO deck_cards(deck_id,card_id,created_at)
                    SELECT '\(deck.id)',id,0 FROM cards WHERE start_page IN (\(i),\(i+1),\(i+200))
                    """)
            }
        }
        let switchStart = ContinuousClock.now
        let matches = try await QuickMatch.search("Field journal", database: db)
        let latency = switchStart.duration(to: .now)
        print("Large library quick switcher \(latency)")
        XCTAssertLessThan(latency, .milliseconds(50))
        XCTAssertEqual(matches.first?.id, .document(book))
        let catalog = try measured("catalog", budget: .milliseconds(150), db: db, statements: 12) {
            try library.catalog()
        }
        XCTAssertEqual(catalog[.book(book)]?.includes.count, 199)
        let decks = catalog.values.filter { $0.id.kind == .deck }
        XCTAssertEqual(decks.count, 20)
        XCTAssertTrue(decks.allSatisfy { $0.includes.count == 2 })
        let notebook = try XCTUnwrap(catalog[.book(book)]?.includes.first)
        let card = try XCTUnwrap(db.cardsForTopic(id: notebook.uuid).first)
        let review = ReviewItem(cardId: card.id, repetitions: 7, dueDate: Date(timeIntervalSince1970: 42))
        try db.insertReviewItem(review)
        let snapshot = try measured("notebook capture", budget: .milliseconds(200), db: db, statements: 8) {
            try XCTUnwrap(library.capture(notebook, catalog: catalog))
        }
        let saved: ReviewItem = try snapshot.record.read("review." + card.id.uuidString)
        XCTAssertEqual(saved, review)

        #if os(iOS)
        let media = MediaStorage(library: Library(stagingIn: library.media))
        #else
        let media = try MediaStorage(directoryURL: library.media)
        #endif
        let store = ZettelWorkspaceStore(database: db, media: media)
        store.choose(.literature)
        let start = ContinuousClock.now
        await store.refresh().value
        let load = start.duration(to: .now)
        XCTAssertLessThan(load, .milliseconds(250))
        XCTAssertEqual(store.results.count, 64)
        await store.loadExcerpts(offset: try XCTUnwrap(store.nextExcerpt)).value
        XCTAssertEqual(Set(store.results.map(\.id)).count, 128)
        let searchStart = ContinuousClock.now
        await store.searchAll("observations 49[9]").value
        let search = searchStart.duration(to: .now)
        print("Large library Literature \(load), All including debounce \(search)")
        XCTAssertLessThan(search, .milliseconds(650))
        XCTAssertNil(store.error)
        XCTAssertTrue(store.results.contains { $0.study != nil })
        XCTAssertTrue(store.results.contains { $0.study == nil })

        let connections = try measured("inspector", budget: .milliseconds(200), db: db, statements: 30) {
            try db.zettelConnections(for: target, study: false, backwards: true)
        }
        XCTAssertEqual(connections.count, 200)
        XCTAssertTrue(connections.allSatisfy { $0.snippet == "See \(target.title) here." && $0.source == book.title })
        let graph = try measured("graph", budget: .milliseconds(150), db: db, statements: 30) {
            try db.zettelGraphData()
        }
        XCTAssertEqual(graph.nodes.count, 700)
        XCTAssertEqual(graph.links.count, 200)
        XCTAssertEqual(Set(graph.nodes.filter { $0.kind == .study }.map(\.id)), Set(connections.map(\.id)))
        XCTAssertLessThan(try JSONEncoder().encode(graph).count, 200_000)

        let missing = UUID()
        let orphan = ZettelNote(kind: .permanent, title: "Wetland habitats change over time", body: "[[id:\(missing)]]")
        try db.saveZettelNote(orphan)
        try db.saveZettelNote(ZettelNote(kind: .fleeting, body: "Today"))
        try db.saveZettelNote(ZettelNote(kind: .fleeting, body: "Earlier", createdAt: .distantPast))
        let health = try measured("vault health", budget: .milliseconds(250), db: db, statements: 6) {
            try db.vaultHealth()
        }
        XCTAssertEqual(health.hubs.first?.id, target.id)
        XCTAssertEqual(health.hubs.first?.count, 200)
        XCTAssertEqual(health.orphans.map(\.id), [orphan.id])
        XCTAssertEqual(health.orphans.first?.suggestions.first?.id, target.id)
        XCTAssertEqual(health.inbox.map(\.body), ["Earlier", "Today"])
        let broken = try XCTUnwrap(health.broken.first)
        let fix = try db.repairLink(broken, with: .init(title: target.title, detail: "", target: target.id))
        XCTAssertTrue(try db.vaultHealth().orphans.isEmpty)
        try fix.replay(in: db, forward: false)
        XCTAssertEqual(try db.vaultHealth().broken.first?.missing, missing)
    }

    @MainActor func testLargeNotebookLayoutAndPreparedFrames() async throws {
        let topic = Document.stableUUID("large-map")
        let cards = (0..<1_000).map { index in
            NoteCard(id: Document.stableUUID("map-\(index)"), topicId: topic, title: "Observation \(index)",
                     highlightText: String(repeating: "River levels rose in spring. ", count: index % 7 + 1),
                     groupNoteId: index % 10 == 0 ? nil : Document.stableUUID("map-\(index - index % 10)"),
                     startPage: index)
        }
        let start = ContinuousClock.now
        let layout = TreeLayout.layout(cards: cards)
        let cold = start.duration(to: .now)
        await TreeLayout.prepareHeights(for: cards)
        let prepared = ContinuousClock.now
        let frames = TreeLayout.layout(cards: cards).frames
        let warm = prepared.duration(to: .now)
        print("Large notebook cold \(cold), prepared \(warm)")
        XCTAssertLessThan(cold, .milliseconds(500))
        XCTAssertLessThan(warm, .milliseconds(100))
        XCTAssertEqual(frames, layout.frames)
        XCTAssertEqual(frames.count, cards.count)
        let ordered = frames.values.sorted { $0.minX < $1.minX }
        for (i, frame) in ordered.enumerated() {
            for next in ordered[(i + 1)...] {
                if next.minX >= frame.maxX { break }
                if frame.intersects(next) { return XCTFail("Overlapping frames \(frame), \(next)") }
            }
        }
    }
}
