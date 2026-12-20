import XCTest
@testable import MarginGraphCore

final class ZettelOrgSyncTests: XCTestCase {
    private var db: Database!
    private var root: URL!
    private var note = ZettelNote(kind: .permanent, title: "Independent notes preserve the original evidence", body: "First draft")
    private let fm = FileManager.default

    override func setUpWithError() throws {
        db = try Database(inMemory: true)
        root = fm.temporaryDirectory.resolvingSymlinksInPath().appendingPathComponent(UUID().uuidString)
        try fm.createDirectory(at: root, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws { try fm.removeItem(at: root) }

    private func sync() throws -> ZettelOrgSyncReport {
        try ZettelOrgSyncEngine.syncAll(database: db, mirrorRoot: root)
    }

    private func exported() throws -> URL {
        try db.saveZettelNote(note)
        let url = root.appendingPathComponent(try XCTUnwrap(sync().exported.first))
        XCTAssertTrue(fm.fileExists(atPath: url.path))
        return url
    }

    private func edit(_ file: URL, _ from: String, _ to: String) throws {
        let text = try String(contentsOf: file, encoding: .utf8)
        XCTAssertTrue(text.contains(from))
        try text.replacingOccurrences(of: from, with: to).write(to: file, atomically: true, encoding: .utf8)
    }

    private func single(_ file: URL) throws -> ZettelOrgSingleFileResult {
        try ZettelOrgSyncEngine.importFile(at: file, mirrorRoot: root, database: db)
    }

    func testUnicodeTagsAndMixedOrgIDsSurviveAnExternalEdit() throws {
        let topic = Topic(title: "読書")
        try db.insertTopic(topic)
        let card = NoteCard(topicId: topic.id, title: "日本語のカードです")
        try db.insertCard(card)
        let other = ZettelNote(kind: .permanent, title: "日本語の引用 *原文* [資料]")
        try db.saveZettelNote(other)
        note.title = #"中文：「星*」 / [引文] "标题": 研究"#
        note.tags = ["#wiki", "项目/子项", "注:釈", "two words", #"[書] "本" *"#, "MG%a%3Ab"]
        note.body = "[[id:\(card.id.uuidString.lowercased())][引用 [原文] 内容]] \(other.orgLink)"
        note.excerpt = ""
        try db.saveZettelNote(note)
        XCTAssertEqual(try sync().exported.count, 2)
        let path = try XCTUnwrap(db.zettelOrgSyncState(noteId: note.id)?.relativePath)
        XCTAssertEqual(path.split(separator: "/").count, 2)
        let file = root.appendingPathComponent(path)
        try edit(file, note.body, note.body + "\nNew external keyword")
        XCTAssertEqual(try single(file), .imported)
        let saved = try XCTUnwrap(db.getZettelNote(id: note.id))
        XCTAssertEqual(saved.title, note.title)
        XCTAssertEqual(saved.tags, note.tags)
        XCTAssertEqual(saved.body, note.body + "\nNew external keyword")
        let links = try db.forwardLinks(forZettelId: note.id)
        XCTAssertEqual(links.map(\.targetId), [card.id, other.id])
        XCTAssertEqual(links.map(\.targetKind), [.card, .zettel])
        XCTAssertEqual(links.map(\.label), ["引用 [原文] 内容", other.title])
        XCTAssertEqual(try db.backlinks(forCardId: card.id).map(\.sourceId), [note.id])
        XCTAssertEqual(try db.searchZettelNotes(query: "external").map(\.id), [note.id])
        XCTAssertEqual(try single(file), .unchanged)
        XCTAssertTrue(try sync().exported.isEmpty)
    }

    func testRepeatedIDBlocksDeletionAndLongConflictNameIsSafe() throws {
        let file = try exported()
        let original = try Data(contentsOf: file)
        try edit(file, ":END:", ":ID: \(UUID())\n:END:")
        XCTAssertEqual(try sync().validationIssues.count, 1)
        XCTAssertEqual(try db.allZettelNotes().map(\.id), [note.id])
        let moved = root.appendingPathComponent(String(repeating: "注", count: 80) + ".org")
        try fm.moveItem(at: file, to: moved)
        try original.write(to: moved, options: .atomic)
        XCTAssertEqual(try single(moved), .unchanged)
        note.body = "Local"
        try db.saveZettelNote(note)
        try edit(moved, "First draft", "External")
        let recovery = try XCTUnwrap(sync().conflicts.first)
        XCTAssertEqual(try sync().conflicts, [recovery])
        XCTAssertTrue(try String(contentsOf: moved, encoding: .utf8).contains("External"))
        XCTAssertTrue(try String(contentsOf: root.appendingPathComponent(recovery), encoding: .utf8).contains("Local"))
    }

    func testCreatesEditsAndMetadata() throws {
        let file = try exported()
        XCTAssertTrue(file.path.contains("/permanent/"))
        XCTAssertEqual(try single(file), .unchanged)
        XCTAssertTrue(try sync().exported.isEmpty)
        try edit(file, ":END:", ":ROAM_ALIASES: \"Alias\"\n:CUSTOM: extra\n:END:\n:LOGBOOK:\ndrawer\n:END:")
        try edit(file, "First draft", "Emacs")
        XCTAssertEqual(try sync().imported.count, 1)
        var stored = try XCTUnwrap(db.getZettelNote(id: note.id))
        XCTAssertEqual(stored.body, "Emacs")
        stored.body = "Changed locally"
        try db.saveZettelNote(stored)
        XCTAssertEqual(try sync().exported.count, 1)
        let text = try String(contentsOf: file, encoding: .utf8)
        for token in ["Changed locally", ":ROAM_ALIASES: \"Alias\"", ":CUSTOM: extra", ":LOGBOOK:\ndrawer\n:END:"] {
            XCTAssertTrue(text.contains(token))
        }
        try edit(file, "Changed locally", "Final")
        XCTAssertEqual(try single(file), .imported)
        XCTAssertEqual(try db.getZettelNote(id: note.id)?.extraOrgMetadata, stored.extraOrgMetadata)
        XCTAssertTrue(try sync().imported.isEmpty)
    }

    func testConflictIsStableAndNeverOverwritesEitherSide() throws {
        let file = try exported()
        note.body = "SQLite text"
        try db.saveZettelNote(note)
        try edit(file, "First draft", "External text")
        let before = try Data(contentsOf: file)
        let path = try XCTUnwrap(sync().conflicts.first)
        XCTAssertTrue(path.contains(".conflict-"))
        XCTAssertTrue(try String(contentsOf: root.appendingPathComponent(path), encoding: .utf8).contains("SQLite text"))
        XCTAssertEqual(try single(file), .conflict(conflictPath: path))
        XCTAssertEqual(try sync().conflicts, [path])
        XCTAssertEqual(try Data(contentsOf: file), before)
        XCTAssertEqual(try db.getZettelNote(id: note.id)?.body, note.body)
        XCTAssertEqual(try db.allZettelNotes().count, 1)
    }

    func testBothDeletionDirectionsAndRecoveries() throws {
        let file = try exported()
        try fm.removeItem(at: file)
        XCTAssertEqual(try sync().deletedNotes, [note.id])
        XCTAssertNil(try db.getZettelNote(id: note.id))
        XCTAssertNil(try db.zettelOrgSyncState(noteId: note.id))
        _ = try exported()
        try db.deleteZettelNote(id: note.id)
        XCTAssertEqual(try sync().deletedFiles.count, 1)
        XCTAssertFalse(fm.fileExists(atPath: file.path))
        _ = try exported()
        try db.deleteZettelNote(id: note.id)
        try edit(file, "First draft", "Recovered")
        XCTAssertEqual(try sync().recovered.count, 1)
        XCTAssertEqual(try db.getZettelNote(id: note.id)?.body, "Recovered")
        try fm.removeItem(at: file)
        note.body = "Local recovery"
        try db.saveZettelNote(note)
        XCTAssertEqual(try sync().recovered.count, 1)
        XCTAssertTrue(try String(contentsOf: file, encoding: .utf8).contains("Local recovery"))
    }

    func testRelocationAndNoCitationCollision() throws {
        note.kind = .fleeting
        note.title = ""
        let file = try exported()
        XCTAssertTrue(file.path.contains("/fleeting/"))
        note.kind = .permanent
        note.title = "Five words make an abstract"
        let moved = try exported()
        XCTAssertFalse(fm.fileExists(atPath: file.path))
        XCTAssertTrue(moved.path.contains("/permanent/"))
        note.kind = .literature
        note.citationKey = "../Author/Book"
        note.extraOrgMetadata = ":roam_refs: cite:&Book\n:ROAM_ALIASES: Name"
        let literature = try exported()
        XCTAssertTrue(literature.path.contains("/literature/Author_Book/"))
        let text = try String(contentsOf: literature, encoding: .utf8)
        XCTAssertTrue(OrgLiteratureLibrary.citationKeys(in: text).isEmpty)
        XCTAssertTrue(text.contains(":CITATION_KEY: ../Author/Book"))
        XCTAssertTrue(text.contains("#+nodeSubType: ../Author/Book"))
        XCTAssertTrue(text.contains("#+filetags: :literature:"))
        note.citationKey = "New"
        _ = try exported()
        XCTAssertFalse(fm.fileExists(atPath: literature.path))
    }

    func testOrgCreatesProjectAndDatabaseRenameMovesFile() throws {
        let file = root.appendingPathComponent("new.org")
        note.kind = .project
        note.title = ""
        try ZettelOrgCodec.serialize(note, projectName: "My Project").write(to: file, atomically: true, encoding: .utf8)
        XCTAssertEqual(try sync().imported, ["new.org"])
        var project = try XCTUnwrap(db.zettelProjects().first)
        XCTAssertEqual(try db.getZettelNote(id: note.id)?.projectId, project.id)
        project.name = "Second project"
        try db.saveZettelProject(project)
        let path = try XCTUnwrap(sync().exported.first)
        XCTAssertTrue(path.hasPrefix("project/Second_project/"))
        XCTAssertFalse(fm.fileExists(atPath: file.path))
        try db.deleteZettelProject(id: project.id)
        XCTAssertEqual(try sync().deletedFiles, [path])
    }

    func testInvalidEditsAndNewFilesStayIntact() throws {
        let file = try exported()
        try edit(file, note.title, "Too short")
        let bytes = try Data(contentsOf: file)
        guard case .validationFailed = try single(file) else { return XCTFail() }
        XCTAssertEqual(try sync().validationIssues.count, 1)
        XCTAssertEqual(try db.getZettelNote(id: note.id)?.title, note.title)
        XCTAssertEqual(try Data(contentsOf: file), bytes)
        for kind in [ZettelNoteKind.literature, .project, .permanent] {
            let invalid = ZettelNote(kind: kind)
            let url = root.appendingPathComponent(kind.rawValue + ".org")
            try ZettelOrgCodec.serialize(invalid).write(to: url, atomically: true, encoding: .utf8)
            XCTAssertFalse(try ZettelOrgSyncEngine.validateFile(at: url).isValid)
            guard case .validationFailed = try single(url) else { return XCTFail() }
        }
        XCTAssertEqual(try sync().validationIssues.count, 4)
        XCTAssertEqual(try db.allZettelNotes().count, 1)
        try edit(file, note.id.uuidString, "broken")
        XCTAssertEqual(try sync().validationIssues.count, 4)
        XCTAssertNotNil(try db.getZettelNote(id: note.id))
    }

    func testIgnoresNoiseAndRejectsTraversalAndLinks() throws {
        for name in [".#draft.org", "#draft.org#", "draft.org~", "draft.conflict-123.org", ".DS_Store"] {
            let url = root.appendingPathComponent(name)
            try "noise".write(to: url, atomically: true, encoding: .utf8)
            XCTAssertEqual(try single(url), .unchanged)
        }
        XCTAssertTrue(try sync().validationIssues.isEmpty)
        let outside = root.deletingLastPathComponent().appendingPathComponent(UUID().uuidString + ".org")
        defer { try? fm.removeItem(at: outside) }
        try ZettelOrgCodec.serialize(note).write(to: outside, atomically: true, encoding: .utf8)
        XCTAssertThrowsError(try single(outside))
        XCTAssertThrowsError(try single(root.appendingPathComponent("../" + outside.lastPathComponent)))
        let link = root.appendingPathComponent("bad.org")
        try fm.createSymbolicLink(at: link, withDestinationURL: outside)
        XCTAssertThrowsError(try single(link))
        XCTAssertThrowsError(try sync())
        try fm.removeItem(at: link)
        try db.saveZettelNote(note)
        try fm.createSymbolicLink(at: root.appendingPathComponent("permanent"), withDestinationURL: outside.deletingLastPathComponent())
        XCTAssertThrowsError(try ZettelOrgSyncEngine.exportNote(id: note.id, mirrorRoot: root, database: db))
    }

    func testSameNameAndChangedMirrorDoNotLoseNotes() throws {
        let file = try exported()
        note.id = UUID()
        note.body = "Second note"
        XCTAssertNotEqual(try exported(), file)
        let newRoot = root.appendingPathComponent("other")
        try fm.createDirectory(at: newRoot, withIntermediateDirectories: true)
        XCTAssertEqual(try ZettelOrgSyncEngine.syncAll(database: db, mirrorRoot: newRoot).exported.count, 2)
        XCTAssertEqual(try db.allZettelNotes().count, 2)
    }

    @MainActor func testExternalImportDoesNotOverwriteAnActiveDraft() async throws {
        let file = try exported()
        let store = try ZettelWorkspaceStore(database: db, media: MediaStorage(directoryURL: root))
        await store.open(note.id)?.value
        let draft = try XCTUnwrap(store.draft)
        draft.note.body = "Local unsaved"
        try edit(file, note.body, "Saved by Emacs")
        XCTAssertEqual(try single(file), .imported)
        await store.refresh(afterSync: true).value
        XCTAssertThrowsError(try store.save(draft))
        XCTAssertEqual(draft.note.body, "Local unsaved")
        XCTAssertEqual(try db.getZettelNote(id: note.id)?.body, "Saved by Emacs")
    }

    func testExportAfterExternalRenameDetectsConflictWithoutDuplicatingID() throws {
        let old = try exported()
        let moved = root.appendingPathComponent("移动.org")
        try fm.moveItem(at: old, to: moved)
        try edit(moved, note.body, "External revision")
        note.body = "Local revision"
        try db.saveZettelNote(note)
        XCTAssertThrowsError(try ZettelOrgSyncEngine.exportNote(id: note.id, mirrorRoot: root, database: db)) {
            guard case ZettelOrgSyncError.conflict = $0 else { return XCTFail("\($0)") }
        }
        XCTAssertFalse(fm.fileExists(atPath: old.path))
        XCTAssertEqual(try sync().conflicts.count, 1)
        XCTAssertEqual(try db.getZettelNote(id: note.id)?.body, note.body)
        XCTAssertTrue(try String(contentsOf: moved, encoding: .utf8).contains("External revision"))
    }

    func testExternalMoveWithStableID() throws {
        let old = try exported()
        let new = root.appendingPathComponent("renamed.org")
        try fm.moveItem(at: old, to: new)
        try edit(new, "First draft", "Moved")
        XCTAssertEqual(try single(new), .imported)
        XCTAssertEqual(try db.zettelOrgSyncState(noteId: note.id)?.relativePath, "renamed.org")
        XCTAssertTrue(try sync().deletedNotes.isEmpty)
        XCTAssertEqual(try db.getZettelNote(id: note.id)?.body, "Moved")
    }

    func testCLI() throws {
        // Separate processes require a disposable on-disk store.
        let cli = Bundle(for: Self.self).bundleURL.deletingLastPathComponent().appendingPathComponent("margingraph-org-sync")
        let path = root.appendingPathComponent("cli.sqlite").path
        let file = root.appendingPathComponent("test.org")
        let opts = ["--db", path, "--dir", root.path]
        func run(_ args: [String], _ code: Int32 = 0) throws {
            let process = Process(), pipe = Pipe()
            process.executableURL = cli
            process.arguments = args + ["--json"]
            process.standardOutput = pipe
            try process.run()
            let data = pipe.fileHandleForReading.readDataToEndOfFile()
            process.waitUntilExit()
            XCTAssertEqual(process.terminationStatus, code, String(decoding: data, as: UTF8.self))
            XCTAssertTrue(try JSONSerialization.jsonObject(with: data) is [String: Any])
        }
        try ZettelOrgCodec.serialize(note).write(to: file, atomically: true, encoding: .utf8)
        try run(["validate", file.path])
        try run(["import-file"] + opts + [file.path])
        try run(["export-note"] + opts + [note.id.uuidString])
        try run(["sync"] + opts)
        try edit(file, note.title, "Invalid")
        try run(["validate", file.path], 2)
        try run(["import-file"] + opts + [file.path], 2)
        try run(["sync"] + opts, 2)
        try edit(file, "Invalid", "A new abstract from Emacs")
        note.body = "Simultaneous edit"
        try Database(path: path).saveZettelNote(note)
        try run(["sync"] + opts, 3)
        try run(["import-file"] + opts + [file.path], 3)
        try run(["sync"], 1)
        try run(["watch"] + opts + ["--debounce-ms", "0"], 1)
        try run(["watch"] + opts + ["--debounce-ms", "60001"], 1)
        try run(["watch", "--dir", root.path], 1)
        try run(["study-cards", "--db", root.appendingPathComponent("absent.db").path], 1)
        XCTAssertFalse(fm.fileExists(atPath: root.appendingPathComponent("absent.db").path))
    }
}

extension ZettelOrgSyncTests {
    func testConflictChoicesValidateIDAndKeepRecoveryCopies() throws {
        let file = try exported()
        for choice in ["mine", "other", "manual"] {
            let before = note.body
            note.body = "Database " + choice
            try db.saveZettelNote(note)
            try edit(file, before, "Emacs " + choice)
            let report = try sync()
            let pending = try XCTUnwrap(report.reviews.first)
            let copy = root.appendingPathComponent(try XCTUnwrap(report.conflicts.first))
            XCTAssertFalse(String(decoding: try JSONEncoder().encode(report), as: UTF8.self).contains(note.body))
            let bad = pending.mine.replacingOccurrences(of: note.id.uuidString, with: UUID().uuidString)
            XCTAssertThrowsError(try ZettelOrgSyncEngine.resolve(pending, text: bad, database: db, mirrorRoot: root))
            let selected = choice == "mine" ? pending.mine : choice == "other" ? pending.other :
                pending.mine.replacingOccurrences(of: note.body, with: "Combined")
            try ZettelOrgSyncEngine.resolve(pending, text: selected, database: db, mirrorRoot: root)
            note = try XCTUnwrap(db.getZettelNote(id: note.id))
            XCTAssertEqual(note.body, choice == "mine" ? "Database mine" : choice == "other" ? "Emacs other" : "Combined")
            XCTAssertEqual(try String(contentsOf: file, encoding: .utf8), selected)
            XCTAssertTrue(fm.fileExists(atPath: copy.path))
            XCTAssertTrue(try sync().reviews.isEmpty)
        }
    }

    func testConflictResolutionRefusesNewerFileOrDatabaseText() throws {
        let file = try exported()
        note.body = "Local"
        try db.saveZettelNote(note)
        try edit(file, "First draft", "First save")
        let first = try XCTUnwrap(sync().reviews.first)
        try edit(file, "First save", "Another save")
        XCTAssertThrowsError(try ZettelOrgSyncEngine.resolve(first, text: first.mine, database: db, mirrorRoot: root))
        let second = try XCTUnwrap(sync().reviews.first)
        note.body = "New local draft"
        try db.saveZettelNote(note)
        XCTAssertThrowsError(try ZettelOrgSyncEngine.resolve(second, text: second.other, database: db, mirrorRoot: root))
        XCTAssertEqual(try db.getZettelNote(id: note.id)?.body, note.body)
        XCTAssertTrue(try String(contentsOf: file, encoding: .utf8).contains("Another save"))
    }
}

#if os(macOS)
extension ZettelOrgSyncTests {
    func testWatcherCoalescesPathsAndEscalatesMissingFilesToInventory() throws {
        let file = try exported()
        var batch = OrgWatchBatch()
        batch.add([root.appendingPathComponent(".#draft.org"), root.appendingPathComponent("copy.conflict-1.org")])
        XCTAssertNil(try batch.drain(database: db, root: root))
        try edit(file, note.body, "Emacs")
        let other = ZettelNote(kind: .fleeting, body: "Keep out of incremental work")
        try db.saveZettelNote(other)
        batch.add([file])
        batch.add([file])
        let increment = try XCTUnwrap(batch.drain(database: db, root: root))
        XCTAssertEqual(increment.imported.count, 1)
        XCTAssertTrue(increment.exported.isEmpty)
        XCTAssertNil(try batch.drain(database: db, root: root))
        batch.add(nil)
        batch.add([file])
        XCTAssertEqual(try batch.drain(database: db, root: root)?.exported.count, 1)
        let moved = root.appendingPathComponent("moved.org")
        try fm.moveItem(at: file, to: moved)
        batch.add([file, moved])
        _ = try batch.drain(database: db, root: root)
        XCTAssertEqual(try db.getZettelNote(id: note.id)?.body, "Emacs")
        XCTAssertEqual(try db.zettelOrgSyncState(noteId: note.id)?.relativePath, "moved.org")
    }

    func testWatcherConflictPreservesBothDraftsAcrossRepeatedEvents() throws {
        let file = try exported()
        var batch = OrgWatchBatch()
        try edit(file, note.body, "Emacs version")
        note.body = "Local version"
        try db.saveZettelNote(note)
        batch.add([file])
        let first = try XCTUnwrap(batch.drain(database: db, root: root))
        XCTAssertEqual(first.reviews.count, 1)
        batch.add([file])
        XCTAssertEqual(try batch.drain(database: db, root: root)?.conflicts, first.conflicts)
        XCTAssertEqual(try db.getZettelNote(id: note.id)?.body, note.body)
        XCTAssertTrue(try String(contentsOf: file, encoding: .utf8).contains("Emacs version"))
    }

    func testWatchCLIImportsAtomicSavesAndStopsOnSignals() throws {
        // A child process needs a separate store. Keep it outside the mirror.
        let store = try Database(path: root.appendingPathComponent("watch.sqlite").path)
        let folder = root.appendingPathComponent("notes")
        try fm.createDirectory(at: folder, withIntermediateDirectories: false)
        let file = folder.appendingPathComponent("test.org")
        let cli = Bundle(for: Self.self).bundleURL.deletingLastPathComponent().appendingPathComponent("margingraph-org-sync")
        func eventually(_ condition: () throws -> Bool) throws -> Bool {
            let limit = Date().addingTimeInterval(8)
            repeat {
                if try condition() { return true }
                Thread.sleep(forTimeInterval: 0.05)
            } while Date() < limit
            return false
        }
        for signal in [SIGTERM, SIGINT] {
            let log = root.appendingPathComponent("watch-\(signal).jsonl")
            try Data().write(to: log)
            let handle = try FileHandle(forWritingTo: log)
            let process = Process()
            process.executableURL = cli
            process.arguments = ["watch", "--db", store.path, "--dir", folder.path, "--debounce-ms", "120", "--json"]
            process.standardOutput = handle
            try process.run()
            defer {
                if process.isRunning { kill(process.processIdentifier, SIGKILL) }
                try? handle.close()
            }
            guard try eventually({ try Data(contentsOf: log).contains(10) }) else { return XCTFail("No initial inventory") }
            for i in 0...4 {
                note.body = "保存 \(signal)-\(i)"
                try ZettelOrgCodec.serialize(note).write(to: file, atomically: true, encoding: .utf8)
            }
            XCTAssertTrue(try eventually { try store.getZettelNote(id: note.id)?.body == note.body })
            XCTAssertEqual(kill(process.processIdentifier, signal), 0)
            guard try eventually({ !process.isRunning }) else { return XCTFail("Watcher did not stop") }
            XCTAssertEqual(process.terminationReason, .exit)
            XCTAssertEqual(process.terminationStatus, 0)
            let reports = try Data(contentsOf: log).split(separator: 10).map {
                try JSONDecoder().decode(ZettelOrgSyncReport.self, from: $0)
            }
            XCTAssertEqual(reports.flatMap(\.imported), ["test.org"])
        }
    }

    func testStudyCardCompletionsPreserveIDsAndExcludeMapAnchors() throws {
        let topic = Topic(title: "Study\nnotes")
        try db.insertTopic(topic)
        let a = NoteCard(topicId: topic.id, title: "引文 ]]", notesText: "Private commentary")
        let b = NoteCard(topicId: topic.id, title: "", highlightText: "引文\n]]")
        let map = NoteCard(topicId: topic.id, title: "Child Map 1", mindLinks: [a.id])
        for card in [a, b, map] { try db.insertCard(card) }
        let rows = try ZettelOrgSyncEngine.studyCards(in: db)
        XCTAssertEqual(Set(rows.map(\.id)), [a.id, b.id])
        XCTAssertEqual(rows.map(\.label), ["引文 ]]", "引文 ]]"])
        XCTAssertEqual(Set(rows.map(\.notebook)), ["Study notes"])
        XCTAssertFalse(String(decoding: try JSONEncoder().encode(rows), as: UTF8.self).contains("Private commentary"))
    }
}
#endif
