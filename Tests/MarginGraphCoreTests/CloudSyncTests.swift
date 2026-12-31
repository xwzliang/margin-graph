import XCTest
import PDFKit
import SQLite3
import os
@testable import MarginGraphCore

final class CloudSyncTests: XCTestCase {
    func liveAccount() throws -> CloudAccount {
        guard let path = ProcessInfo.processInfo.environment["MG_DAV_TEST_PROFILE"] else {
            throw XCTSkip("Point MG_DAV_TEST_PROFILE at a profile for a disposable WebDAV folder.")
        }
        let account = try JSONDecoder().decode(CloudAccount.self, from: Data(contentsOf: URL(fileURLWithPath: path)))
        return account
    }

    func liveTransport() throws -> OpenCloud { try OpenCloud(liveAccount()) }

    func testLiveNamedSpaceRoundTrip() async throws {
        let account = try liveAccount()
        let name = "Study 书 " + UUID().uuidString
        let root = try OpenCloud(account)
        try await root.createSpace(name)
        try await root.createSpace(name)
        let child = try OpenCloud(account, space: .named(name))
        let key = "mg-test-" + UUID().uuidString
        let data = Data(name.utf8)
        try await child.put(data, at: key)
        let value = try await child.get(key)
        let childFiles = try await child.list()
        let rootFiles = try await root.list()
        let directory = try await child.listSpaces()
        XCTAssertEqual(value, data)
        XCTAssertEqual(childFiles, [key])
        XCTAssertFalse(rootFiles.contains(key))
        XCTAssertFalse(rootFiles.contains(name))
        XCTAssertTrue(directory.names.contains(name))
    }

    func testLiveOpenCloudRoundTrip() async throws {
        let remote = try liveTransport()
        let name = "mg-test-\(UUID()).bin"
        let bytes = Data(UUID().uuidString.utf8)
        try await remote.put(bytes, at: name)
        let fetched = try await remote.get(name)
        XCTAssertEqual(fetched, bytes)
        let files = try await remote.list()
        XCTAssertTrue(files.contains(name))
        print("OpenCloud test object", name)
    }
}

private actor MemoryCloud: CloudDAV {
    var lists = 0
    var objectReads = 0
    func listSpaces() -> CloudSpaceDirectory { CloudSpaceDirectory(names: ["main", "testing"]) }
    var spacesCreated: [String] = []
    func createSpace(_ name: String) throws { spacesCreated.append(try CloudLibrarySpace.validatedName(name)) }
    var headerSizes: [Int] = []
    private var failAfterHeaders: Int?
    func interrupt(after headers: Int) { failAfterHeaders = headers }
    var files: [String: Data] = [:]
    var fail = false
    var loseReply = false
    var corrupt = false
    var writes = 0
    func list() throws -> Set<String> {
        lists += 1
        if fail { throw CloudError.http(503) }
        return Set(files.keys)
    }
    func get(_ key: String) throws -> Data {
        if !key.hasSuffix(".json") { objectReads += 1 }
        guard let bytes = files[key] else { throw CloudError.http(404) }
        if corrupt, !key.hasSuffix(".json") { return bytes + Data([0]) }
        return bytes
    }
    func dropNextReply() { loseReply = true }
    func simulateCorruption(_ enabled: Bool) { corrupt = enabled }
    func put(_ data: Data, at key: String) throws {
        if key.hasSuffix(".json") {
            if headerSizes.count == failAfterHeaders {
                failAfterHeaders = nil
                throw URLError(.networkConnectionLost)
            }
            headerSizes.append(try JSONDecoder().decode([CloudEntry].self, from: data).count)
        }
        files[key] = data
        writes += 1
        if key.hasSuffix(".json") && loseReply {
            loseReply = false
            throw URLError(.networkConnectionLost)
        }
    }
    func setOffline(_ value: Bool) { fail = value }
    func removeObject(_ key: String) { files.removeValue(forKey: key) }

    // Simulate an older writer or a metadata-only catalog upgrade.
    func setCatalogMarker(_ key: String?, for id: CloudID) throws {
        for name in files.keys.filter({ $0.hasSuffix(".json") }) {
            var entries = try JSONDecoder().decode([CloudEntry].self, from: files[name]!)
            for i in entries.indices where entries[i].id == id {
                entries[i].marginNoteBackupID = key
            }
            files[name] = try CloudRecord.encode(entries)
        }
    }
}

extension CloudSyncTests {
    private func fixture() throws -> CloudLibrary {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        addTeardownBlock { try FileManager.default.removeItem(at: directory) }
        return CloudLibrary(db: try Database(inMemory: true), storage: directory,
                            media: directory.appendingPathComponent("images"))
    }

    @discardableResult
    private func addBook(_ title: String, to library: CloudLibrary, folder: UUID? = nil) throws -> Document {
        let path = library.storage.appendingPathComponent(UUID().uuidString + ".pdf")
        try Data(title.utf8).write(to: path)
        let book = Document(title: title, filePath: path.path, md5: UUID().uuidString, totalPages: 6, folderId: folder)
        try library.db.insertDocument(book)
        return book
    }

    func testVaultBeforeNotebookAndConcurrentIndependentFields() async throws {
        let server = MemoryCloud()
        let a = try fixture(), b = try fixture()
        let one = try CloudSync(library: a, transport: server)
        let two = try CloudSync(library: b, transport: server)
        let topic = Topic(title: "Research")
        try a.db.insertTopic(topic)
        let card = NoteCard(topicId: topic.id, highlightText: "Original", startPage: 2)
        try a.db.insertCard(card)
        let id = CloudID(.notebook, topic.id)
        let note = ZettelNote(kind: .permanent, title: "Fresh evidence supports the hypothesis",
                              body: "[[id:\(card.id)][original]]")
        let sibling = ZettelNote(kind: .fleeting, body: "Delete me")
        try a.db.saveZettelNote(note)
        try a.db.saveZettelNote(sibling)
        try await one.select(id)
        try await one.select(.zettelVault)
        _ = try await one.sync()
        try await two.select(.zettelVault)
        _ = try await two.sync()
        XCTAssertNil(try b.db.getCard(id: card.id))
        try await two.select(id)
        _ = try await two.sync()
        XCTAssertEqual(try b.db.backlinks(forCardId: card.id).map(\.sourceId), [note.id])

        var left = note, right = note
        left.body += "\nEvidence"
        right.tags = ["#wiki", "project/日本語"]
        try a.db.saveZettelNote(left)
        try b.db.saveZettelNote(right)
        try a.db.deleteZettelNote(id: sibling.id)
        var first = card, second = card
        first.notesText = "Peer comment"
        second.citationLocation = "Preface, iv"
        try a.db.updateCard(first)
        try b.db.updateCard(second)
        _ = try await one.sync()
        _ = try await two.sync()
        _ = try await one.sync()
        for db in [a.db, b.db] {
            XCTAssertNil(try db.getZettelNote(id: sibling.id))
            XCTAssertEqual(try db.getZettelNote(id: note.id)?.body, left.body)
            XCTAssertEqual(try db.getZettelNote(id: note.id)?.tags, right.tags)
            XCTAssertEqual(try db.getCard(id: card.id)?.notesText, first.notesText)
            XCTAssertEqual(try db.getCard(id: card.id)?.citationLocation, second.citationLocation)
            XCTAssertEqual(try db.backlinks(forCardId: card.id).first?.label, "original")
        }
    }

    func testFolderEvictionKeepsSubscribedDeckAndLocalOnlyReferences() async throws {
        let server = MemoryCloud()
        let a = try fixture(), b = try fixture()
        let one = try CloudSync(library: a, transport: server)
        let two = try CloudSync(library: b, transport: server)
        let folder = DocumentFolder(name: "Shared")
        try a.db.insertFolder(folder)
        let book = try addBook("Course", to: a, folder: folder.id)
        let image = Data("Shared media".utf8)
        try FileManager.default.createDirectory(at: a.media, withIntermediateDirectories: true)
        try image.write(to: a.media.appendingPathComponent(image.cloudDigest))
        var cards = [NoteCard]()
        for index in 0..<4 {
            let topic = Topic(title: "Part \(index)", bookMD5List: [book.md5])
            try a.db.insertTopic(topic)
            var card = NoteCard(topicId: topic.id, bookMD5: book.md5, title: "Section \(index)")
            card.highlightPicHash = image.cloudDigest
            try a.db.insertCard(card)
            cards.append(card)
        }
        let deck = try a.db.createDeck(title: "Cloud")
        try a.db.addCardsToDeck(cardIds: [cards[0].id], deckId: deck.id)
        let root = CloudID(.folder, folder.id)
        for sync in [one, two] {
            try await sync.select(root)
            try await sync.select(.init(.deck, deck.id))
            _ = try await sync.sync()
        }
        let local = try b.db.createDeck(title: "Local")
        try b.db.addCardsToDeck(cardIds: [cards[1].id], deckId: local.id)
        try b.db.saveZettelNote(ZettelNote(kind: .permanent, title: "A locally linked study card",
                                           body: "[[id:\(cards[2].id)]]"))
        _ = try await two.removeDownload(root)
        XCTAssertNil(try b.db.getDocumentByMD5(md5: book.md5))
        XCTAssertNil(try b.db.getCard(id: cards[3].id))
        for card in cards.prefix(3) { XCTAssertNotNil(try b.db.getCard(id: card.id)) }
        XCTAssertEqual(try b.db.reviewDeckMembers(deck.id), [cards[0].id])
        XCTAssertEqual(try b.db.reviewDeckMembers(local.id), [cards[1].id])
        XCTAssertEqual(try Data(contentsOf: b.media.appendingPathComponent(image.cloudDigest)), image)
        do {
            _ = try await two.removeDownload(.init(.notebook, cards[2].topicId))
            XCTFail("A local note still needs this card")
        } catch CloudError.invalid { }
        XCTAssertNotNil(try b.db.getCard(id: cards[2].id))
    }

    func testFolderDeckNotebookAndConcurrentEditing() async throws {
        let server = MemoryCloud()
        let a = try fixture(), b = try fixture()
        let one = try CloudSync(library: a, transport: server)
        let two = try CloudSync(library: b, transport: server)
        let folder = DocumentFolder(name: "School")
        let child = DocumentFolder(parentId: folder.id, name: "Physics")
        try a.db.insertFolder(folder)
        try a.db.insertFolder(child)
        let book = try addBook("Forces", to: a, folder: child.id)
        let excluded = try addBook("Chemistry", to: a)
        let topic = Topic(title: "Physics", bookMD5List: [book.md5, excluded.md5])
        try a.db.insertTopic(topic)
        let card = NoteCard(topicId: topic.id, bookMD5: book.md5, title: "Newton",
                            notesText: "one two three", tags: ["lab"])
        try a.db.insertCard(card)
        let deck = try a.db.createDeck(title: "Review")
        try a.db.addCardsToDeck(cardIds: [card.id], deckId: deck.id)
        try a.db.setBookmark(md5: book.md5, pageIndex: 2, isBookmarked: true)
        let root = CloudID(.folder, folder.id)
        let review = CloudID(.deck, deck.id)
        try await one.select(root)
        try await one.select(review)
        let first = try await one.sync()
        XCTAssertEqual(first.verified.count, 5)
        let index = try await two.sync()
        XCTAssertTrue(index.local.isEmpty)
        XCTAssertNil(index.remote[.book(excluded)])
        try await two.select(root)
        try await two.select(review)
        let downloaded = try await two.sync()
        XCTAssertEqual(downloaded.refreshedNotebooks, [topic.id])
        let newBook = try XCTUnwrap(b.db.getDocumentByMD5(md5: book.md5))
        XCTAssertEqual(try Data(contentsOf: b.source(newBook)), Data("Forces".utf8))
        XCTAssertEqual(newBook.folderId, child.id)
        XCTAssertEqual(try b.db.getBookmarks(for: book.md5), [2])
        XCTAssertEqual(try b.db.reviewDeckMembers(deck.id), [card.id])
        XCTAssertEqual(try b.db.getTopic(id: topic.id)?.bookMD5List, topic.bookMD5List)
        XCTAssertNil(try b.db.getDocumentByMD5(md5: excluded.md5))
        let writes = await server.writes
        let unchanged = try await two.sync()
        XCTAssertTrue(unchanged.refreshedNotebooks.isEmpty)
        let after = await server.writes
        XCTAssertEqual(writes, after, "A read-only sync should not republish its downloads")
        var left = try XCTUnwrap(a.db.getCard(id: card.id))
        var right = try XCTUnwrap(b.db.getCard(id: card.id))
        left.notesText = "ONE two three"
        left.tags.append("A")
        left.mindPos = CGPoint(x: 14, y: 82)
        right.notesText = "one two THREE"
        right.tags.append("B")
        right.colorIndex = 3
        try a.db.updateCard(left)
        try b.db.updateCard(right)
        _ = try await one.sync()
        _ = try await two.sync()
        let received = try await one.sync()
        XCTAssertEqual(received.refreshedNotebooks, [topic.id])
        for db in [a.db, b.db] {
            let result = try XCTUnwrap(db.getCard(id: card.id))
            XCTAssertEqual(result.notesText, "ONE two THREE")
            XCTAssertEqual(result.mindPos, left.mindPos)
            XCTAssertEqual(result.colorIndex, 3)
            XCTAssertEqual(Set(result.tags), ["A", "B", "lab"])
        }
        let stopped = try await two.stop(root)
        XCTAssertFalse(stopped.active.contains(.book(book)))
        XCTAssertTrue(stopped.active.contains(.init(.notebook, topic.id)))
        XCTAssertNotNil(try b.db.getDocumentByMD5(md5: book.md5))
    }

    func testRecoveredBackupReachesSubscribedAndFreshDevicesWithoutAnIndex() async throws {
        let server = MemoryCloud()
        let source = try fixture(), existing = try fixture(), fresh = try fixture()
        let mac = try CloudSync(library: source, transport: server)
        let tablet = try CloudSync(library: existing, transport: server)
        let phone = try CloudSync(library: fresh, transport: server)
        let key = "BACKUP$\(UUID().uuidString)$2025-04-05-06-07-08"
        let id = CloudID(.notebook, Document.stableUUID(key))
        XCTAssertNil(Database.legacyBackupIDs[id.uuid])
        let book = try addBook("Winter", to: source)
        let history = Topic(id: id.uuid, title: book.title, bookMD5List: [book.md5])
        let active = Topic(title: book.title, bookMD5List: [book.md5])
        try source.db.insertTopic(history)
        try source.db.insertTopic(active)
        var card = NoteCard(topicId: id.uuid, title: "Keep this")
        try source.db.insertCard(card)
        try await mac.select(.book(book))
        _ = try await mac.sync()
        try await tablet.select(.book(book))
        _ = try await tablet.sync()
        XCTAssertFalse(try XCTUnwrap(existing.db.getTopic(id: id.uuid)).isBackup)

        // Only the source knows the native key. No title, card or mtime edit.
        try source.db.recoverMarginNoteBackups([id.uuid: key])
        card.notesText = "Concurrent offline comment"
        try existing.db.updateCard(card)
        await server.dropNextReply()
        do { _ = try await mac.sync(); XCTFail("Expected a lost catalog acknowledgement") }
        catch is URLError {}
        _ = try await mac.sync()
        let beforeDownload = try await phone.sync()
        XCTAssertEqual(beforeDownload.remote[id]?.verifiedBackupID, key)
        XCTAssertEqual(beforeDownload.remote[id]?.displayTitle, "Backup 2025-04-05 06:07:08 · Winter")
        XCTAssertNil(try fresh.db.getTopic(id: id.uuid))
        let update = try await tablet.sync()
        XCTAssertTrue(update.changed)
        XCTAssertTrue(update.refreshedNotebooks.isEmpty)
        _ = try await mac.sync()
        try await phone.select(.book(book))
        _ = try await phone.sync()
        for db in [source.db, existing.db, fresh.db] {
            XCTAssertEqual(try db.getTopic(id: id.uuid)?.marginNoteBackupID, key)
            XCTAssertEqual(try db.getTopic(id: id.uuid)?.title, book.title)
            XCTAssertFalse(try XCTUnwrap(db.getTopic(id: active.id)).isBackup)
            XCTAssertEqual(try db.cardsForTopic(id: id.uuid).map(\.id), [card.id])
            XCTAssertEqual(try db.getCard(id: card.id)?.notesText, card.notesText)
        }
        let writes = await server.writes
        _ = try await tablet.sync()
        _ = try await phone.sync()
        _ = try await mac.sync()
        let finalWrites = await server.writes
        XCTAssertEqual(finalWrites, writes)
    }

    func testBackupCatalogUpgradePreservesDigestAndHonorsStoppedSubscription() async throws {
        let server = MemoryCloud()
        let a = try fixture(), b = try fixture()
        let one = try CloudSync(library: a, transport: server)
        let two = try CloudSync(library: b, transport: server)
        let key = "BACKUP$\(UUID().uuidString)$2025-04-05-06-07-08"
        let id = CloudID(.notebook, Document.stableUUID(key))
        try a.db.insertTopic(Topic(id: id.uuid, title: "Notebook"))
        try await one.select(id)
        let old = try await one.sync()
        try await two.select(id)
        _ = try await two.sync()
        try await two.stop(id)
        try await server.setCatalogMarker(key, for: id)
        let stopped = try await two.sync()
        XCTAssertEqual(stopped.remote[id]?.digest, old.remote[id]?.digest)
        XCTAssertFalse(try XCTUnwrap(b.db.getTopic(id: id.uuid)).isBackup)
        try await two.select(id)
        let repaired = try await two.sync()
        XCTAssertTrue(repaired.changed)
        XCTAssertTrue(try XCTUnwrap(b.db.getTopic(id: id.uuid)).isBackup)
        XCTAssertNotEqual(repaired.remote[id]?.digest, old.remote[id]?.digest)

        // A build that already published the marker inside the record may
        // have an older header. Repair that header without uploading content.
        try await server.setCatalogMarker(nil, for: id)
        let writes = await server.writes
        let upgraded = try await two.sync()
        XCTAssertEqual(upgraded.remote[id]?.digest, repaired.remote[id]?.digest)
        XCTAssertEqual(upgraded.remote[id]?.verifiedBackupID, key)
        let after = await server.writes
        XCTAssertEqual(after, writes + 1)
        _ = try await one.sync()
        XCTAssertTrue(try XCTUnwrap(a.db.getTopic(id: id.uuid)).isBackup)
    }

    func testBackupCatalogRejectsMismatchedKeysAndSurvivesNewerLegacyWriters() throws {
        let key = "BACKUP$\(UUID().uuidString)$2025-04-05-06-07-08"
        let id = CloudID(.notebook, Document.stableUUID(key))
        let marked = CloudEntry(id: id, title: "Winter", marginNoteBackupID: key)
        let newer = CloudEntry(id: id, title: "Renamed", generation: 7)
        let result = try XCTUnwrap(CloudEntry.latest([marked, newer]))
        XCTAssertEqual(result.displayTitle, "Backup 2025-04-05 06:07:08 · Renamed")
        XCTAssertEqual(result.generation, 7)
        XCTAssertNil(CloudEntry(id: .init(.notebook, UUID()), title: "Winter", marginNoteBackupID: key).verifiedBackupID)
        XCTAssertNil(CloudEntry(id: .init(.document, id.uuid), title: "Winter", marginNoteBackupID: key).verifiedBackupID)
        XCTAssertNil(CloudEntry(id: id, title: result.displayTitle).verifiedBackupID)
    }

    func testRemoteViewportDoesNotInvalidateReadingCards() async throws {
        let server = MemoryCloud()
        let a = try fixture(), b = try fixture()
        let one = try CloudSync(library: a, transport: server)
        let two = try CloudSync(library: b, transport: server)
        let topic = Topic(title: "Reading")
        let card = NoteCard(topicId: topic.id, title: "Keep reading")
        try a.db.insertTopic(topic)
        try a.db.insertCard(card)
        let id = CloudID(.notebook, topic.id)
        try await one.select(id)
        _ = try await one.sync()
        _ = try await two.sync()
        try await two.select(id)
        _ = try await two.sync()
        try a.db.updateTopicMindMapPosition(id: topic.id, panX: 25, panY: 40, zoomScale: 0.85)
        _ = try await one.sync()
        let changes = try await two.sync()
        XCTAssertTrue(changes.changed)
        XCTAssertTrue(changes.refreshedNotebooks.isEmpty)
        XCTAssertEqual(try b.db.getTopic(id: topic.id)?.mindPanX, 25)
        XCTAssertEqual(try b.db.getCard(id: card.id)?.title, card.title)
    }

    func testBibliographySelectionAndOfflineRetry() async throws {
        let server = MemoryCloud()
        let a = try fixture(), b = try fixture()
        let file = a.storage.appendingPathComponent("Research.bib")
        try "@book{a,title={Research},file={/private/a.pdf}}\n@book{b,title={Private}}".write(to: file, atomically: true, encoding: .utf8)
        let key = CloudID.citation("a")
        let one = try CloudSync(library: a, transport: server)
        let two = try CloudSync(library: b, transport: server)
        try await one.select(key, file: file)
        await server.setOffline(true)
        do { _ = try await one.sync(); XCTFail("Expected offline failure") } catch {}
        await server.setOffline(false)
        let restarted = try CloudSync(library: a, transport: server)
        _ = try await restarted.sync()
        try await two.select(key)
        _ = try await two.sync()
        let entries = try b.entries(at: b.bibliography(key))
        XCTAssertEqual(entries.map(\.key), ["a"])
        XCTAssertEqual(entries.first?.title, "Research")
        XCTAssertNil(entries.first?.fields["file"])
        try "@book{a,title={Updated},file={/private/a.pdf}}\n@book{b,title={Private}}".write(to: file, atomically: true, encoding: .utf8)
        _ = try await restarted.sync()
        _ = try await two.sync()
        XCTAssertEqual(try b.entries(at: b.bibliography(key)).first?.title, "Updated")
    }
}

extension CloudSyncTests {
    func testVerifiedRemovalAndRedownload() async throws {
        let server = MemoryCloud()
        let a = try fixture(), b = try fixture()
        let one = try CloudSync(library: a, transport: server)
        let two = try CloudSync(library: b, transport: server)
        let book = try addBook("First", to: a)
        let other = try addBook("Second", to: a)
        let topic = Topic(title: "Shared", bookMD5List: [book.md5, other.md5])
        try a.db.insertTopic(topic)
        let card = NoteCard(topicId: topic.id, bookMD5: book.md5, title: "Heading")
        try a.db.insertCard(card)
        let id = CloudID.book(book)
        for doc in [book, other] { try await one.select(.book(doc)); try await two.select(.book(doc)) }
        _ = try await one.sync()
        _ = try await two.sync()
        let path = try XCTUnwrap(b.db.getDocumentByMD5(md5: book.md5)).filePath
        var note = try XCTUnwrap(b.db.getCard(id: card.id))
        note.notesText = "offline"
        try b.db.updateCard(note)
        await server.setOffline(true)
        do { _ = try await two.removeDownload(id); XCTFail("Must keep pending edits") } catch {}
        XCTAssertTrue(FileManager.default.fileExists(atPath: path))
        await server.setOffline(false)
        let removed = try await two.removeDownload(id)
        XCTAssertFalse(FileManager.default.fileExists(atPath: path))
        XCTAssertNil(removed.local[id])
        XCTAssertNotNil(removed.remote[id])
        XCTAssertTrue(removed.active.contains(.init(.notebook, topic.id)))
        XCTAssertNotNil(try b.db.getCard(id: card.id))
        _ = try await one.sync()
        XCTAssertEqual(try a.db.getCard(id: card.id)?.notesText, "offline")
        try await two.select(id)
        _ = try await two.sync()
        XCTAssertNotNil(try b.db.getDocumentByMD5(md5: book.md5))
        XCTAssertEqual(try b.db.getCard(id: card.id)?.notesText, "offline")
    }
}

extension CloudSyncTests {
    func testLiveTwoLibraries() async throws {
        let server = try liveTransport()
        let a = try fixture(), b = try fixture()
        let one = try CloudSync(library: a, transport: server)
        let two = try CloudSync(library: b, transport: server)
        let folder = DocumentFolder(name: "Ocean studies")
        try a.db.insertFolder(folder)
        let book = try addBook("Tidal charts", to: a, folder: folder.id)
        let pdf = PDFDocument()
        for i in 1...6 {
            var bounds = CGRect(x: 0, y: 0, width: 400, height: 550)
            let output = NSMutableData()
            let consumer = try XCTUnwrap(CGDataConsumer(data: output))
            let context = try XCTUnwrap(CGContext(consumer: consumer, mediaBox: &bounds, nil))
            context.beginPDFPage(nil)
            context.setFillColor(CGColor(red: 0.04, green: 0.20, blue: 0.32, alpha: 1))
            context.fill(CGRect(x: 0, y: 285, width: 400, height: 265))
            let heading = NSAttributedString(string: "Tidal charts   /   \(i)",
                attributes: [.font: NSFont.systemFont(ofSize: 28), .foregroundColor: NSColor.white])
            context.textPosition = CGPoint(x: 26, y: 410)
            CTLineDraw(CTLineCreateWithAttributedString(heading), context)
            context.endPDFPage()
            context.closePDF()
            pdf.insert(try XCTUnwrap(PDFDocument(data: output as Data)?.page(at: 0)), at: i - 1)
        }
        XCTAssertTrue(pdf.write(to: a.source(book)))
        let topic = Topic(title: "Coastal observations", bookMD5List: [book.md5])
        try a.db.insertTopic(topic)
        let card = NoteCard(topicId: topic.id, bookMD5: book.md5, title: "Spring tides", notesText: "Sun and Moon", startPage: 0)
        let child = NoteCard(topicId: topic.id, bookMD5: book.md5, title: "New moon", groupNoteId: card.id)
        try a.db.insertCard(card)
        try a.db.insertCard(child)
        let deck = try a.db.createDeck(title: "Tides and currents")
        try a.db.addCardsToDeck(cardIds: [card.id, child.id], deckId: deck.id)
        let bib = a.storage.appendingPathComponent("sample.bib")
        let key = "tidal" + String(folder.id.uuidString.prefix(6))
        try "@book{\(key),title={Tides and currents},year={2025}}".write(to: bib, atomically: true, encoding: .utf8)
        try await one.select(.citation(key), file: bib)
        try await two.select(.citation(key))
        for id in [CloudID(.folder, folder.id), CloudID(.deck, deck.id)] {
            try await one.select(id)
            try await two.select(id)
        }
        _ = try await one.sync()
        _ = try await two.sync()
        XCTAssertEqual(try b.db.reviewDeckMembers(deck.id), [card.id, child.id])
        let local = try XCTUnwrap(b.db.getDocumentByMD5(md5: book.md5))
        XCTAssertEqual(PDFDocument(url: b.source(local))?.pageCount, 6)
        var left = try XCTUnwrap(a.db.getCard(id: card.id))
        var right = try XCTUnwrap(b.db.getCard(id: card.id))
        left.notesText = "The Sun and Moon"
        right.notesText = "Sun and Moon align"
        try a.db.updateCard(left)
        try b.db.updateCard(right)
        async let l = one.sync()
        async let r = two.sync()
        _ = try await (l, r)
        _ = try await one.sync()
        _ = try await two.sync()
        XCTAssertEqual(try a.db.getCard(id: card.id)?.notesText, "The Sun and Moon align")
        XCTAssertEqual(try b.db.getCard(id: card.id)?.notesText, "The Sun and Moon align")
        _ = try await two.removeDownload(.book(book))
        XCTAssertNil(try b.db.getDocumentByMD5(md5: book.md5))
        XCTAssertNotNil(try a.db.getDocumentByMD5(md5: book.md5))
        try await two.select(.book(book))
        _ = try await two.sync()
        XCTAssertNotNil(try b.db.getDocumentByMD5(md5: book.md5))
    }
}

extension CloudSyncTests {
    func testPartialDownloadAndFailedEvictionPreserveSharedRelationships() async throws {
        let server = MemoryCloud()
        let a = try fixture(), b = try fixture()
        let one = try CloudSync(library: a, transport: server)
        let two = try CloudSync(library: b, transport: server)
        let folder = DocumentFolder(name: "Archived")
        try a.db.insertFolder(folder)
        let book = try addBook("Book in a folder", to: a, folder: folder.id)
        let topic = Topic(title: "Shared notes", bookMD5List: [book.md5])
        let notes = CloudID(.notebook, topic.id)
        try a.db.insertTopic(topic)
        try await one.select(.init(.folder, folder.id))
        _ = try await one.sync()
        let writes = await server.writes
        try await two.select(.book(book))
        _ = try await two.sync()
        _ = try await two.sync()
        let after = await server.writes
        XCTAssertEqual(writes, after)
        XCTAssertNil(try b.db.getDocumentByMD5(md5: book.md5)?.folderId)
        _ = try await two.stop(notes)
        do {
            _ = try await two.removeDownload(notes)
            XCTFail("The book still needs this notebook.")
        } catch {}
        let resumed = try CloudSync(library: b, transport: server)
        let current = try await resumed.sync()
        XCTAssertFalse(current.active.contains(notes))
        XCTAssertNotNil(try b.db.getTopic(id: topic.id))
        _ = try await one.sync()
        XCTAssertEqual(try a.db.getDocumentByMD5(md5: book.md5)?.folderId, folder.id)
        let parent = CloudID(.folder, folder.id)
        try await resumed.select(parent)
        _ = try await resumed.sync()
        XCTAssertEqual(try b.db.getDocumentByMD5(md5: book.md5)?.folderId, folder.id)
        _ = try await resumed.removeDownload(.book(book))
        try await resumed.select(.book(book))
        _ = try await resumed.sync()
        let third = try fixture()
        let fresh = try CloudSync(library: third, transport: server)
        try await fresh.select(parent)
        _ = try await fresh.sync()
        XCTAssertEqual(try third.db.getDocumentByMD5(md5: book.md5)?.folderId, folder.id)
        XCTAssertNotNil(try third.db.getTopic(id: topic.id))
    }
}

extension CloudSyncTests {
    func testLostAcknowledgementAndDamagedCloudNeverEvictLocalData() async throws {
        let server = MemoryCloud()
        let a = try fixture(), b = try fixture()
        let one = try CloudSync(library: a, transport: server)
        let two = try CloudSync(library: b, transport: server)
        let book = try addBook("Integrity", to: a)
        let topic = Topic(title: "Lab", bookMD5List: [book.md5])
        try a.db.insertTopic(topic)
        let card = NoteCard(topicId: topic.id, bookMD5: book.md5, title: "Experiment", notesText: "start")
        try a.db.insertCard(card)
        let id = CloudID.book(book)
        try await one.select(id)
        _ = try await one.sync()
        try await two.select(id)
        _ = try await two.sync()
        let path = try XCTUnwrap(b.db.getDocumentByMD5(md5: book.md5)).filePath
        var local = try XCTUnwrap(b.db.getCard(id: card.id))
        local.notesText += " once"
        try b.db.updateCard(local)
        await server.dropNextReply()
        do { _ = try await two.sync(); XCTFail("Expected a lost reply") } catch is URLError {}
        let resumed = try CloudSync(library: b, transport: server)
        _ = try await resumed.sync()
        _ = try await one.sync()
        XCTAssertEqual(try a.db.getCard(id: card.id)?.notesText, "start once")
        await server.simulateCorruption(true)
        do { _ = try await resumed.removeDownload(id); XCTFail("Must verify checksums") } catch CloudError.invalid {}
        XCTAssertTrue(FileManager.default.fileExists(atPath: path))
        XCTAssertEqual(try b.db.getCard(id: card.id)?.notesText, "start once")
        await server.simulateCorruption(false)
        let result = try await resumed.removeDownload(id)
        XCTAssertFalse(FileManager.default.fileExists(atPath: path))
        XCTAssertTrue(result.local.isEmpty)
        XCTAssertEqual(result.remote.count, 2)
    }
}

extension CloudSyncTests {
    func testCloudLibraryNames() throws {
        for name in ["", "  ", "..", "a..b", ".hidden", "A/Book", "a\\b", "c:d", "mg1-header",
                     " MG1-object", "a\nb", "a\t", "a\u{0}b", String(repeating: "书", count: 65)] {
            XCTAssertThrowsError(try CloudLibrarySpace.validatedName(name), name)
            let suggestion = CloudLibrarySpace.suggestedName(from: name)
            XCTAssertEqual(try CloudLibrarySpace.validatedName(suggestion), suggestion)
        }
        for name in ["Default Library", "testing", "main", "资料 42", "Book.2", String(repeating: "书", count: 64)] {
            XCTAssertEqual(try CloudLibrarySpace.validatedName("  " + name + " "), name)
            XCTAssertEqual(CloudLibrarySpace.suggestedName(from: name), name)
        }
        XCTAssertThrowsError(try OpenCloud(fixtureAccount, space: .named("../testing")))
    }

    func testSpaceDirectoryOnlyUsesDirectDAVChildren() throws {
        let root = try XCTUnwrap(URL(string: "https://host/dav/My%20Files/"))
        func response(_ href: String, folder: Bool = true, status: Int = 200) -> String {
            """
            <d:response>
              <d:href>\(href)</d:href>
              <d:propstat><d:prop>
                <d:owner><d:href>/dav/My%20Files/mg1-owner</d:href></d:owner>
                <d:resourcetype>\(folder ? "<d:collection/>" : "")</d:resourcetype>
              </d:prop><d:status>HTTP/1.1 \(status) Status</d:status></d:propstat>
            </d:response>
            """
        }
        func listing(_ children: String) throws -> OpenCloud.Listing {
            let xml = #"<d:multistatus xmlns:d="DAV:">"# + children + "</d:multistatus>"
            return try OpenCloud.Listing(data: Data(xml.utf8), folder: root)
        }
        let children = [
            response("/dav/My%20Files/"), response("/dav/My%20Files/testing"),
            response("https://host/dav/My%20Files/main/"), response("A%20B/"), response("Zoo/"),
            response("%E4%B9%A6/"), response(".hidden/"), response("test%2Fbad/"),
            response("testing/nested/"), response("/different/main/"), response("mg1-folder"),
            response("missing", status: 404), response("notes.txt", folder: false)
        ].joined()
        let catalog = try listing(children)
        XCTAssertEqual(catalog.directory.names, ["A B", "main", "testing", "Zoo", "书"])
        XCTAssertFalse(catalog.directory.hasLegacyObjects)
        XCTAssertEqual(catalog.files, ["notes.txt"])
        let mixed = try listing(children + response("mg1-legacy.json", folder: false))
        XCTAssertTrue(mixed.directory.hasLegacyObjects)
        XCTAssertEqual(mixed.files, ["notes.txt", "mg1-legacy.json"])
        XCTAssertThrowsError(try OpenCloud.Listing(data: Data("<html/>".utf8), folder: root))
    }

    private var fixtureAccount: CloudAccount {
        CloudAccount(folder: "https://example.invalid/dav/", username: "reader", token: "mock")
    }

    @MainActor
    private func controller(_ local: CloudLibrary, name: String, server: [CloudLibrarySpace: MemoryCloud],
                            support: URL) -> CloudController {
        let controller = CloudController(fixture: .init(account: fixtureAccount, support: support) { server[$0]! })
        controller.attach(database: local.db, libraryName: name, media: local.media, image: { _ in nil }) { _, _ in }
        return controller
    }

    @MainActor
    func testExplicitBindingAndSelectiveDownloadsAcrossDevices() async throws {
        let main = try fixture(), testing = try fixture(), phone = try fixture()
        let root = MemoryCloud()
        let server: [CloudLibrarySpace: MemoryCloud] = [.legacyRoot: root, .named("main"): MemoryCloud(),
                                                        .named("testing"): MemoryCloud()]
        let support = try fixture().storage
        let one = controller(main, name: "main", server: server, support: support)
        let two = controller(testing, name: "testing", server: server, support: support)
        var expected: [String: Set<CloudID>] = [:]
        for (local, device) in [(main, one), (testing, two)] {
            let name = device.localLibraryName
            let book = try addBook(name, to: local)
            let topic = Topic(title: name + " notes", bookMD5List: [book.md5])
            try local.db.insertTopic(topic)
            let card = NoteCard(topicId: topic.id, bookMD5: book.md5, title: name)
            try local.db.insertCard(card)
            let deck = try local.db.createDeck(title: name)
            try local.db.addCardsToDeck(cardIds: [card.id], deckId: deck.id)
            let bib = local.storage.appendingPathComponent("source.bib")
            try "@book{key,title={\(name)}}".write(to: bib, atomically: true, encoding: .utf8)
            try local.db.saveZettelNote(ZettelNote(kind: .fleeting, body: name))
            let id = CloudID.book(book)
            device.show(CloudEntry(id: id, title: name))
            await device.run()
            await device.run(.select(id, nil))
            XCTAssertNil(device.boundSpace)
            XCTAssertNil(device.lastSync)
            XCTAssertTrue(device.overview.active.isEmpty)
            await device.refreshSpaces()
            XCTAssertEqual(device.availableSpaces, ["main", "testing"])
            await device.selectSpace(.named(name))
            XCTAssertEqual(device.focus?.id, id)
            XCTAssertEqual(device.boundSpace, .named(name))
            XCTAssertTrue(device.isBound(to: local.db, space: .named(name)))
            XCTAssertFalse(device.isBound(to: phone.db, space: .named(name)))
            XCTAssertFalse(device.isBound(to: local.db, space: .named("another")))
            XCTAssertTrue(device.overview.remote.isEmpty)
            XCTAssertTrue(device.overview.active.isEmpty)
            await device.run(.select(id, nil))
            await device.run(.select(.zettelVault, nil))
            await device.run(.select(.init(.deck, deck.id), nil))
            await device.run(.select(.citation("key"), bib))
            XCTAssertNil(device.error)
            expected[name] = [id, .init(.notebook, topic.id), .zettelVault, .init(.deck, deck.id), .citation("key")]
        }
        for (device, local) in [(one, main), (two, testing)] {
            await device.run()
            let name = device.localLibraryName
            XCTAssertEqual(Set(device.overview.remote.keys), expected[name])
            XCTAssertEqual(try local.db.allZettelNotes().map(\.body), [name])
        }
        let writes = await root.writes
        let lists = await root.lists
        XCTAssertEqual(writes, 0)
        XCTAssertEqual(lists, 0)
        let mobile = controller(phone, name: "On my iPhone", server: server, support: support)
        await mobile.selectSpace(.named("main"))
        XCTAssertTrue(mobile.overview.local.isEmpty)
        XCTAssertEqual(Set(mobile.overview.remote.keys), expected["main"])
        let book = try XCTUnwrap(mobile.overview.remote.keys.first { $0.kind == .document })
        await mobile.run(.select(book, nil))
        XCTAssertEqual(try phone.db.allDocuments().map(\.title), ["main"])
        XCTAssertEqual(try phone.db.allTopics().map(\.title), ["main notes"])
        XCTAssertTrue(try phone.db.allZettelNotes().isEmpty)
        XCTAssertTrue(try phone.db.allDecks().isEmpty)
        await mobile.run(.select(.zettelVault, nil))
        XCTAssertEqual(try phone.db.allZettelNotes().map(\.body), ["main"])
        await mobile.run(.select(.citation("key"), nil))
        XCTAssertEqual(mobile.overview.local[.citation("key")]?.title, "key · main")
        XCTAssertNil(mobile.error)
        let binding = CloudBinding(support: support, account: fixtureAccount, identifier: phone.media.path)
        let mainBib = try binding.storage(for: .named("main")).appendingPathComponent("OpenCloud.bib")
        let original = try Data(contentsOf: mainBib)
        await mobile.selectSpace(.named("testing"))
        XCTAssertTrue(mobile.overview.active.isEmpty)
        XCTAssertTrue(mobile.belongsToAnotherSpace(mainBib))
        await mobile.run(.select(.citation("key"), mainBib))
        XCTAssertNotNil(mobile.error)
        XCTAssertTrue(mobile.overview.active.isEmpty)
        await mobile.run(.select(.citation("key"), nil))
        XCTAssertEqual(mobile.overview.local[.citation("key")]?.title, "key · testing")
        XCTAssertEqual(try Data(contentsOf: mainBib), original)
        XCTAssertNil(mobile.error)
    }

    func testSpaceSwitchKeepsDownloadedBytesAndSnapshotsSeparate() async throws {
        let local = try fixture()
        let binding = CloudBinding(support: local.storage, account: fixtureAccount, identifier: local.media.path)
        let spaces: [CloudLibrarySpace] = [.legacyRoot, .named("main"), .named("testing")]
        var saved = [URL: Data]()
        for space in spaces {
            let server = MemoryCloud(), origin = try fixture()
            let book = try addBook(space.title, to: origin)
            let source = try CloudSync(library: origin, transport: server)
            try await source.select(.book(book))
            _ = try await source.sync()
            try binding.save(space)
            let storage = try binding.storage(for: XCTUnwrap(binding.load()))
            let destination = CloudLibrary(db: local.db, storage: storage, media: local.media)
            let receiver = try CloudSync(library: destination, transport: server)
            let before = try await receiver.overview()
            XCTAssertTrue(before.selected.isEmpty)
            XCTAssertTrue(before.downloaded.isEmpty)
            try await receiver.select(.book(book))
            let downloaded = try await receiver.sync()
            XCTAssertEqual(downloaded.downloaded, [.book(book)])
            let file = try XCTUnwrap(local.db.getDocumentByMD5(md5: book.md5))
            let path = destination.source(file)
            XCTAssertTrue(path.path.hasPrefix(storage.appendingPathComponent("Downloads").path + "/"))
            XCTAssertEqual(try Data(contentsOf: path), Data(space.title.utf8))
            for url in [path, storage.appendingPathComponent("subscriptions.json"),
                        storage.appendingPathComponent(CloudID.book(book).id + ".base")] {
                saved[url] = try Data(contentsOf: url)
            }
        }
        XCTAssertEqual(saved.count, 9)
        for space in spaces.reversed() {
            try binding.save(space)
            XCTAssertEqual(try binding.load(), space)
            for (file, bytes) in saved { XCTAssertEqual(try Data(contentsOf: file), bytes) }
        }
    }

    @MainActor
    func testMobileDefaultsToExistingMainAndPreservesExplicitSelection() async throws {
        let local = try fixture()
        let root = MemoryCloud(), main = MemoryCloud(), testing = MemoryCloud()
        let server: [CloudLibrarySpace: MemoryCloud] = [.legacyRoot: root, .named("main"): main, .named("testing"): testing]
        let binding = CloudBinding(support: local.storage, account: fixtureAccount, identifier: local.media.path)
        func phone(_ name: String, primary: Bool = true) -> CloudController {
            let device = CloudController(fixture: .init(account: fixtureAccount, support: local.storage) { server[$0]! })
            device.attach(database: local.db, libraryName: name, media: local.media,
                          policy: .mobile(primary: primary), image: { _ in nil }) { _, _ in }
            return device
        }
        let separate = phone("Archive", primary: false)
        await separate.run()
        XCTAssertNil(separate.boundSpace)
        let isolated = phone("Testing")
        await isolated.run()
        XCTAssertNil(isolated.boundSpace)
        let fresh = phone("My library")
        await fresh.run()
        XCTAssertEqual(fresh.boundSpace, .named("main"))
        XCTAssertEqual(try binding.load(), .named("main"))
        XCTAssertNil(fresh.error)
        XCTAssertTrue(fresh.overview.selected.isEmpty)
        let created = await root.spacesCreated
        XCTAssertEqual(created, [])
        await fresh.selectSpace(.named("testing"))
        let resumed = phone("main")
        await resumed.run()
        XCTAssertEqual(resumed.boundSpace, .named("testing"))
        let rootLists = await root.lists
        XCTAssertEqual(rootLists, 0)
    }

    @MainActor
    func testMobileRetiresImplicitAndSavedRootWithoutCopyingSubscriptions() async throws {
        for saved in [false, true] {
            let local = try fixture()
            let binding = CloudBinding(support: local.storage, account: fixtureAccount, identifier: local.media.path)
            let root = MemoryCloud(), main = MemoryCloud()
            let old = CloudLibrary(db: local.db, storage: binding.root, media: local.media)
            let legacy = try CloudSync(library: old, transport: root)
            let book = try addBook("Legacy", to: local)
            try await legacy.select(.book(book))
            if saved { try binding.save(.legacyRoot) }
            let file = binding.root.appendingPathComponent("subscriptions.json")
            let original = try Data(contentsOf: file)
            let device = CloudController(fixture: .init(account: fixtureAccount, support: local.storage) {
                $0 == .named("main") ? main : root
            })
            device.attach(database: local.db, libraryName: "My library", media: local.media,
                          policy: .mobile(primary: true), image: { _ in nil }) { _, _ in }
            XCTAssertNil(device.boundSpace)
            await device.run()
            XCTAssertNil(device.error)
            XCTAssertEqual(device.boundSpace, .named("main"))
            XCTAssertEqual(try binding.load(), .named("main"))
            XCTAssertTrue(device.overview.selected.isEmpty)
            XCTAssertEqual(try Data(contentsOf: file), original)
            let rootWrites = await root.writes
            let mainWrites = await main.writes
            XCTAssertEqual(rootWrites, 0)
            XCTAssertEqual(mainWrites, 0)
        }
    }

    @MainActor
    func testLegacyMigrationAndSwitchingKeepSeparateSubscriptionsAndBases() async throws {
        let local = try fixture()
        let server: [CloudLibrarySpace: MemoryCloud] = [.legacyRoot: MemoryCloud(), .named("one"): MemoryCloud(),
                                                        .named("two"): MemoryCloud()]
        let support = local.storage
        let binding = CloudBinding(support: support, account: fixtureAccount, identifier: local.media.path)
        XCTAssertNil(try binding.load())
        let legacy = CloudLibrary(db: local.db, storage: binding.root, media: local.media)
        let original = try CloudSync(library: legacy, transport: server[.legacyRoot]!)
        let book = try addBook("Legacy", to: local)
        let id = CloudID.book(book)
        try await original.select(id)
        _ = try await original.sync()
        let base = binding.root.appendingPathComponent(id.id + ".base")
        let saved = try Data(contentsOf: base)
        let device = controller(local, name: "one", server: server, support: support)
        XCTAssertEqual(device.boundSpace, .legacyRoot)
        let file = binding.root.appendingPathComponent("space.json")
        XCTAssertEqual(try JSONDecoder().decode(CloudLibrarySpace.self, from: Data(contentsOf: file)), .legacyRoot)
        let oldReads = await server[.legacyRoot]!.objectReads
        await device.run()
        let newReads = await server[.legacyRoot]!.objectReads
        XCTAssertEqual(oldReads, newReads)
        XCTAssertEqual(device.overview.verified, [id])
        for name in ["one", "two"] {
            device.changeSpace()
            await device.selectSpace(.named(name))
            XCTAssertNil(device.error)
            XCTAssertTrue(device.overview.selected.isEmpty)
            XCTAssertTrue(device.overview.remote.isEmpty)
            XCTAssertEqual(try binding.load(), .named(name))
            let path = try binding.storage(for: .named(name))
            XCTAssertFalse(FileManager.default.fileExists(atPath: path.appendingPathComponent(id.id + ".base").path))
            if name == "one" { await device.run(.select(id, nil)) }
        }
        XCTAssertEqual(try Data(contentsOf: base), saved)
        let resumed = controller(local, name: "Renamed", server: server, support: support)
        XCTAssertEqual(resumed.boundSpace, .named("two"))
        await resumed.selectSpace(.named("one"))
        XCTAssertEqual(resumed.overview.verified, [id])
        XCTAssertEqual(try local.db.allDocuments().count, 1)
        let other = CloudBinding(support: support, account: fixtureAccount, identifier: "another library")
        XCTAssertNil(try other.load())
        try Data("broken".utf8).write(to: file)
        XCTAssertThrowsError(try binding.load(), "A corrupt binding must never fall back to legacy sync.")
    }
}

// Fail if a media object ever takes the in-memory metadata path.
private actor FileCloud: CloudTransport {
    let directory: URL
    var objects: [String: Data] = [:]
    var files = Set<String>()
    var transfers: [URL] = []
    var puts = 0
    init(_ directory: URL) { self.directory = directory }
    func list() -> Set<String> { files.union(objects.keys) }
    func get(_ key: String) throws -> Data {
        guard let data = objects[key] else { throw CloudError.http(404) }
        return data
    }
    func put(_ data: Data, at key: String) {
        XCTAssertLessThan(data.count, 1 << 20)
        objects[key] = data
    }
    func putFile(_ url: URL, at key: String) throws {
        try FileManager.default.copyItem(at: url, to: directory.appendingPathComponent(key))
        files.insert(key)
        puts += 1
    }
    func downloadFile(at key: String, to destination: URL) throws {
        transfers.append(destination)
        try FileManager.default.copyItem(at: directory.appendingPathComponent(key), to: destination)
    }
}

extension CloudSyncTests {
    func testStreamingAssetDigestReadBackRestoreAndCleanup() async throws {
        let source = try fixture(), target = try fixture(), server = FileCloud(try fixture().storage)
        let book = try addBook("Multi-chunk video", to: source)
        let file = source.source(book)
        let handle = try FileHandle(forWritingTo: file)
        let block = Data(repeating: 42, count: 1 << 20)
        for _ in 0..<24 { try handle.write(contentsOf: block) }
        try handle.write(contentsOf: Data("tail".utf8))
        try handle.close()
        let digest = "36ba0d07fc09e4d0ab03dbdc785acc7ee4630794327f029168ccf634c3d7f773"
        let id = CloudID.book(book)
        let snapshot = try XCTUnwrap(source.capture(id, catalog: source.catalog()))
        XCTAssertEqual(snapshot.files[digest], .file(file))
        let sender = try CloudSync(library: source, transport: server)
        try await sender.select(id)
        _ = try await sender.sync()
        let receiver = try CloudSync(library: target, transport: server)
        try await receiver.select(id)
        _ = try await receiver.sync()
        let restored = try XCTUnwrap(target.db.getDocumentByMD5(md5: book.md5))
        XCTAssertEqual(try CloudAssetSource.file(target.source(restored)).digest(), digest)
        let transfers = await server.transfers
        XCTAssertEqual(transfers.count, 2)
        XCTAssertTrue(transfers.allSatisfy { !FileManager.default.fileExists(atPath: $0.path) })
        try Data("replacement".utf8).write(to: file, options: .atomic)
        _ = try await sender.sync()
        let puts = await server.puts
        XCTAssertEqual(puts, 2, "Replacing a source invalidates the local digest cache")
        let stored = server.directory.appendingPathComponent("mg1-" + Data("replacement".utf8).cloudDigest)
        try Data("damaged".utf8).write(to: stored)
        do { _ = try await receiver.sync(); XCTFail("A damaged download must not be installed") }
        catch CloudError.invalid {}
        let rejected = await server.transfers
        XCTAssertTrue(rejected.allSatisfy { !FileManager.default.fileExists(atPath: $0.path) })
        XCTAssertTrue(FileManager.default.fileExists(atPath: restored.filePath))
    }

    func testProgressIncludesDependenciesAndUnchangedItems() async throws {
        let local = try fixture(), server = MemoryCloud()
        let folder = DocumentFolder(name: "Reading")
        try local.db.insertFolder(folder)
        let book = try addBook("First", to: local, folder: folder.id)
        try addBook("Second", to: local, folder: folder.id)
        try local.db.insertTopic(Topic(title: "Notes", bookMD5List: [book.md5]))
        let sender = try CloudSync(library: local, transport: server)
        let reader = try CloudSync(library: fixture(), transport: server)
        for (engine, phase) in [(sender, "Uploading…"), (reader, "Downloading…"), (reader, "Checking…")] {
            try await engine.select(.init(.folder, folder.id))
            let events = OSAllocatedUnfairLock(initialState: [CloudSyncProgress]())
            _ = try await engine.sync { value in events.withLock { $0.append(value) } }
            let log = events.withLock { $0 }
            XCTAssertEqual(log.first?.phase, "Checking catalog…")
            XCTAssertTrue(log.contains { $0.phase == phase && !$0.currentItem.isEmpty })
            XCTAssertEqual(log.map(\.completed), log.map(\.completed).sorted())
            XCTAssertEqual(Set(log.map(\.completed)), Set(0...4))
            XCTAssertTrue(log.dropFirst().allSatisfy { $0.total == 4 })
            XCTAssertEqual(log.last?.completed, 4)
            XCTAssertEqual(log.last?.phase, "Applying changes…")
        }
    }

    func testBatchBackfillsBackupHeaderWithoutWritingToReadOnlyLibrary() async throws {
        let server = MemoryCloud()
        let a = try fixture(), b = try fixture()
        let one = try CloudSync(library: a, transport: server)
        let key = "BACKUP$\(UUID().uuidString)$2025-04-05-06-07-08"
        let id = CloudID(.notebook, Document.stableUUID(key))
        try a.db.insertTopic(Topic(id: id.uuid, title: "Winter", marginNoteBackupID: key))
        try a.db.execute("PRAGMA query_only = ON")
        let catalog = try a.catalog()
        let first = try await one.uploadCatalog(catalog, references: [:], missing: [], revision: nil,
                                                batchSize: 1, progress: nil)
        XCTAssertEqual(first.uploaded, 1)
        try await server.setCatalogMarker(nil, for: id)
        let writes = await server.writes
        let resumed = try await one.uploadCatalog(catalog, references: [:], missing: [], revision: nil,
                                                  batchSize: 1, progress: nil)
        XCTAssertEqual(resumed.alreadyVerified, 1)
        XCTAssertNil(resumed.error)
        let finalWrites = await server.writes
        XCTAssertEqual(finalWrites, writes + 1)
        let two = try CloudSync(library: b, transport: server)
        let remote = try await two.sync()
        XCTAssertEqual(remote.remote[id]?.verifiedBackupID, key)
        try await two.select(id)
        _ = try await two.sync()
        XCTAssertTrue(try XCTUnwrap(b.db.getTopic(id: id.uuid)).isBackup)
    }

    @MainActor
    func testUploadResumesAtPublishedBatchAndAppRecognizesAllKinds() async throws {
        let local = try fixture(), support = try fixture().storage
        let folder = DocumentFolder(name: "Science")
        try local.db.insertFolder(folder)
        let book = try addBook("Biology", to: local, folder: folder.id)
        let topic = Topic(title: "Notebook", bookMD5List: [book.md5])
        try local.db.insertTopic(topic)
        let card = NoteCard(topicId: topic.id, title: "Cell")
        try local.db.insertCard(card)
        let deck = try local.db.createDeck(title: "Review")
        try local.db.addCardsToDeck(cardIds: [card.id], deckId: deck.id)
        try local.db.saveZettelNote(ZettelNote(kind: .fleeting, body: "Thought"))
        let bib = support.appendingPathComponent("refs.bib")
        try "@book{one,title={Sample}}".write(to: bib, atomically: true, encoding: .utf8)
        let server = MemoryCloud(), other = MemoryCloud()
        let spaces: [CloudLibrarySpace: MemoryCloud] = [.named("main"): server, .named("testing"): other]
        let account = fixtureAccount
        func uploader() throws -> CloudBatchUploader {
            try CloudBatchUploader(db: local.db, media: local.media, account: account, support: support,
                                   space: "main", transport: server)
        }
        try local.db.execute("PRAGMA query_only = ON")
        await server.interrupt(after: 1)
        let first = try await uploader().upload(bibliography: bib, batchSize: 2)
        XCTAssertEqual(first.uploaded, 2)
        XCTAssertEqual(first.failed, 4)
        let resumed = try await uploader().upload(bibliography: bib, batchSize: 2)
        XCTAssertNil(resumed.error)
        XCTAssertEqual(resumed.alreadyVerified, 2)
        XCTAssertEqual(resumed.uploaded, 4)
        let sizes = await server.headerSizes
        XCTAssertEqual(sizes, [2, 4, 6])
        let headers = await server.files.keys.filter { $0.hasSuffix(".json") }
        XCTAssertEqual(headers.count, 1)
        let created = await server.spacesCreated
        XCTAssertEqual(created, ["main", "main"])
        let oldReads = await server.objectReads
        let writes = await server.writes
        let rerun = try await uploader().upload(bibliography: bib)
        XCTAssertEqual(rerun.alreadyVerified, 6)
        XCTAssertEqual(rerun.uploaded, 0)
        let reads = await server.objectReads
        XCTAssertEqual(reads, oldReads)
        let binding = CloudBinding(support: support, account: account, identifier: local.media.path)
        XCTAssertEqual(try binding.load(), .named("main"))
        let storage = try binding.storage(for: .named("main"))
        let ids = Set(try local.catalog().keys).union([.citation("one")])
        XCTAssertEqual(Set(ids.map(\.kind)), Set(CloudKind.allCases))
        for file in ["subscriptions.json"] + ids.map({ $0.id + ".base" }) {
            XCTAssertTrue(FileManager.default.fileExists(atPath: storage.appendingPathComponent(file).path))
        }
        let app = controller(local, name: "main", server: spaces, support: support)
        XCTAssertEqual(app.boundSpace, .named("main"))
        await app.run()
        XCTAssertNil(app.error)
        XCTAssertEqual(app.overview.selected, ids)
        XCTAssertEqual(app.overview.verified, ids)
        XCTAssertEqual(Set(app.overview.remote.keys), ids)
        let after = await server.writes, unrelated = await other.writes
        XCTAssertEqual(after, writes)
        XCTAssertEqual(unrelated, 0)
    }

    func testUploadSkipsMissingFolderChildAndReselectsWhenRestored() async throws {
        let source = try fixture(), support = try fixture().storage, server = MemoryCloud()
        let folder = DocumentFolder(name: "Folder")
        try source.db.insertFolder(folder)
        let lost = try addBook("Unavailable", to: source, folder: folder.id)
        let kept = try addBook("Available", to: source, folder: folder.id)
        try FileManager.default.removeItem(at: source.source(lost))
        let topic = Topic(title: "Unlinked notes", bookMD5List: [lost.md5])
        try source.db.insertTopic(topic)
        let uploader = try CloudBatchUploader(db: source.db, media: source.media, account: fixtureAccount,
                                              support: support, space: "main", transport: server)
        do { _ = try await uploader.upload(); XCTFail("Missing files must be explicitly skipped") }
        catch CloudError.invalid {}
        let result = try await uploader.upload(batchSize: 1, skipMissingFiles: true)
        XCTAssertEqual(result.skippedMissingFiles, [lost.filePath])
        XCTAssertEqual(result.skippedMissing, 1)
        XCTAssertEqual(result.uploaded, 3)
        XCTAssertNil(result.error)
        let reader = try CloudSync(library: fixture(), transport: server)
        let root = CloudID(.folder, folder.id)
        try await reader.select(root)
        let index = try await reader.sync()
        XCTAssertEqual(index.remote[root]?.includes, [.book(kept)])
        XCTAssertNotNil(index.remote[.init(.notebook, topic.id)])
        XCTAssertNil(index.remote[.book(lost)])
        try Data("Recovered".utf8).write(to: source.source(lost))
        let retry = try await uploader.upload()
        XCTAssertEqual(retry.uploaded, 2)
        let final = try await reader.sync()
        XCTAssertNotNil(final.local[.book(lost)])
    }
}

extension CloudSyncTests {
    func testReadOnlyUploadUsesExactDiskPathAndRejectsUnmergedPeerChanges() async throws {
        let source = try fixture(), server = MemoryCloud(), support = try fixture().storage
        let topic = Topic(title: "Original")
        try source.db.insertTopic(topic)
        try source.db.saveZettelNote(ZettelNote(kind: .fleeting, body: "Read snapshot"))
        let file = source.storage.appendingPathComponent("Closed WAL #1.sqlite")
        try source.db.execute("VACUUM INTO '\(file.path.replacingOccurrences(of: "'", with: "''"))'")
        var setup: OpaquePointer?
        XCTAssertEqual(sqlite3_open(file.path, &setup), SQLITE_OK)
        XCTAssertEqual(sqlite3_exec(setup, "PRAGMA journal_mode=WAL", nil, nil, nil), SQLITE_OK)
        XCTAssertEqual(sqlite3_close(setup), SQLITE_OK)
        let bytes = try Data(contentsOf: file)
        XCTAssertEqual(Array(bytes[18...19]), [2, 2])
        let db = try CloudBatchUploader.openSource(file)
        XCTAssertThrowsError(try db.execute("DELETE FROM topics"))
        let uploader = try CloudBatchUploader(db: db, media: source.media, account: fixtureAccount,
                                              support: support, space: "main", transport: server)
        await server.dropNextReply()
        let interrupted = try await uploader.upload()
        XCTAssertEqual(interrupted.failed, 2)
        let resumed = try await uploader.upload()
        XCTAssertNil(resumed.error)
        let repeated = try await uploader.upload()
        XCTAssertEqual(repeated.alreadyVerified, 2)
        let root = support.appendingPathComponent("MarginGraph/Cloud")
            .appendingPathComponent(fixtureAccount.identity).appendingPathComponent(Data(file.path.utf8).cloudDigest)
        let binding = try Data(contentsOf: root.appendingPathComponent("space.json"))
        XCTAssertEqual(try JSONDecoder().decode(CloudLibrarySpace.self, from: binding), .named("main"))
        let space = root.appendingPathComponent("spaces").appendingPathComponent(Data("main".utf8).cloudDigest)
        let id = CloudID(.notebook, topic.id)
        for name in ["subscriptions.json", id.id + ".base"] {
            XCTAssertTrue(FileManager.default.fileExists(atPath: space.appendingPathComponent(name).path))
        }
        let other = try fixture()
        let peer = try CloudSync(library: other, transport: server)
        try await peer.select(id)
        _ = try await peer.sync()
        var edited = topic
        edited.title = "Remote edit"
        try other.db.insertTopic(edited)
        _ = try await peer.sync()
        let writes = await server.writes
        let blocked = try await uploader.upload()
        XCTAssertEqual(blocked.failed, 2)
        XCTAssertEqual(blocked.alreadyVerified, 0)
        XCTAssertTrue(blocked.error?.contains("Unmerged") == true)
        let after = await server.writes
        XCTAssertEqual(after, writes)
        XCTAssertEqual(try Data(contentsOf: file), bytes)
        for suffix in ["-wal", "-shm"] {
            XCTAssertFalse(FileManager.default.fileExists(atPath: file.path + suffix))
        }
    }

    func testBatchUploadRetainsLinkedImageWhileLocalMediaIsAbsent() async throws {
        let local = try fixture(), peer = try fixture()
        let server = MemoryCloud()
        let uploader = try CloudBatchUploader(db: local.db, media: local.media, account: fixtureAccount,
                                              support: local.storage, space: "testing", transport: server)
        let bytes = Data("Original image".utf8)
        let name = bytes.cloudDigest + ".png"
        let url = local.media.appendingPathComponent(name)
        try FileManager.default.createDirectory(at: local.media, withIntermediateDirectories: true)
        try bytes.write(to: url)
        var note = ZettelNote(kind: .fleeting, body: "First", excerpt: "[[file:media/\(name)]]")
        try local.db.saveZettelNote(note)
        let first = try await uploader.upload()
        XCTAssertEqual(first.uploaded, 1)
        try FileManager.default.removeItem(at: url)
        note.body = "Edited offline"
        try local.db.saveZettelNote(note)
        let edit = try await uploader.upload()
        XCTAssertNil(edit.error)
        XCTAssertEqual(edit.uploaded, 1)
        XCTAssertFalse(FileManager.default.fileExists(atPath: url.path))
        let download = try CloudSync(library: peer, transport: server)
        try await download.select(.zettelVault)
        _ = try await download.sync()
        XCTAssertEqual(try peer.db.getZettelNote(id: note.id)?.body, note.body)
        XCTAssertEqual(try Data(contentsOf: peer.media.appendingPathComponent(name)), bytes)
    }

    func testBatchUploadRejectsUnverifiedAssetsAndRepairsMissingBlobs() async throws {
        let source = try fixture(), server = MemoryCloud()
        let book = try addBook("Checksum", to: source)
        let uploader = try CloudBatchUploader(db: source.db, media: source.media, account: fixtureAccount,
                                              support: source.storage, space: "testing", transport: server)
        await server.simulateCorruption(true)
        let bad = try await uploader.upload()
        XCTAssertEqual(bad.failed, 1)
        let sizes = await server.headerSizes
        XCTAssertTrue(sizes.isEmpty)
        await server.simulateCorruption(false)
        let first = try await uploader.upload()
        XCTAssertEqual(first.uploaded, 1)
        let key = "mg1-" + Data(book.title.utf8).cloudDigest
        await server.removeObject(key)
        let repair = try await uploader.upload()
        XCTAssertEqual(repair.uploaded, 1)
        XCTAssertEqual(repair.alreadyVerified, 0)
        let restored = try await server.get(key)
        XCTAssertEqual(restored, Data(book.title.utf8))
    }

    func testOpenCloudRetryPolicyExtendsWaitForHTTP425PostProcessing() {
        // HTTP 425 Too Early gets an extended retry window capped at 3s for multi-GB CIFS blobs.
        XCTAssertEqual(OpenCloud.retryDelayMilliseconds(status: 425, attempt: 0), 150)
        XCTAssertEqual(OpenCloud.retryDelayMilliseconds(status: 425, attempt: 1), 300)
        XCTAssertEqual(OpenCloud.retryDelayMilliseconds(status: 425, attempt: 5), 3_000)
        XCTAssertEqual(OpenCloud.retryDelayMilliseconds(status: 425, attempt: 60), 3_000)
        XCTAssertEqual(OpenCloud.retryDelayMilliseconds(status: 425, attempt: 119), 3_000)
        XCTAssertNil(OpenCloud.retryDelayMilliseconds(status: 425, attempt: 120))

        // Standard transient errors keep the 6-attempt exponential backoff.
        XCTAssertEqual(OpenCloud.retryDelayMilliseconds(status: 503, attempt: 0), 150)
        XCTAssertEqual(OpenCloud.retryDelayMilliseconds(status: 503, attempt: 5), 4_800)
        XCTAssertNil(OpenCloud.retryDelayMilliseconds(status: 503, attempt: 6))

        // Non-retryable client errors fail immediately.
        XCTAssertNil(OpenCloud.retryDelayMilliseconds(status: 404, attempt: 0))
        XCTAssertNil(OpenCloud.retryDelayMilliseconds(status: 401, attempt: 0))
    }
}

extension CloudSyncTests {
    func testNotebookRestoresMissingImageWithAndWithoutMergeBase() async throws {
        let server = MemoryCloud()
        let source = try fixture(), copy = try fixture()
        let topic = Topic(title: "Course notes")
        let id = CloudID(.notebook, topic.id)
        let bytes = Data("Archived image".utf8)
        let name = "legacy-md5"
        var card = NoteCard(topicId: topic.id, title: "Lecture")
        card.highlightPicHash = name
        for library in [source, copy] {
            try library.db.insertTopic(topic)
            try library.db.insertCard(card)
        }
        try FileManager.default.createDirectory(at: source.media, withIntermediateDirectories: true)
        try bytes.write(to: source.media.appendingPathComponent(name))
        let first = try CloudSync(library: source, transport: server)
        try await first.select(id)
        _ = try await first.sync()

        let second = try CloudSync(library: copy, transport: server)
        try await second.select(id)
        let restored = copy.media.appendingPathComponent(name)
        _ = try await second.sync()
        XCTAssertEqual(try Data(contentsOf: restored), bytes)
        try FileManager.default.removeItem(at: restored)
        _ = try await second.sync()
        XCTAssertEqual(try Data(contentsOf: restored), bytes)
        try FileManager.default.removeItem(at: restored)
        card.notesText = "Offline edit"
        try copy.db.updateCard(card)
        _ = try await second.sync()
        XCTAssertEqual(try Data(contentsOf: restored), bytes)
        _ = try await first.sync()
        XCTAssertEqual(try source.db.getCard(id: card.id)?.notesText, card.notesText)

        try FileManager.default.removeItem(at: restored)
        await server.removeObject("mg1-" + bytes.cloudDigest)
        let writes = await server.writes
        do {
            _ = try await second.sync()
            XCTFail("A missing blob cannot be treated as verified")
        } catch CloudError.http(404) {}
        XCTAssertFalse(FileManager.default.fileExists(atPath: restored.path))
        let after = await server.writes
        XCTAssertEqual(writes, after)
    }

    func testNewNotebookWithUnrecoverableImageCannotPublish() async throws {
        let server = MemoryCloud(), local = try fixture()
        let topic = Topic(title: "Course notes")
        try local.db.insertTopic(topic)
        var card = NoteCard(topicId: topic.id)
        card.highlightPicHash = "unavailable.png"
        try local.db.insertCard(card)
        let sync = try CloudSync(library: local, transport: server)
        try await sync.select(.init(.notebook, topic.id))
        do {
            _ = try await sync.sync()
            XCTFail("Missing image must block publishing")
        } catch CloudError.invalid(let message) {
            XCTAssertTrue(message.contains(topic.title))
            XCTAssertTrue(message.contains("unavailable.png"))
        }
        let writes = await server.writes
        XCTAssertEqual(writes, 0)
    }
}

extension CloudSyncTests {
    func testBatchPreservesNotebookImageAndRejectsDamagedCloudCopy() async throws {
        let server = MemoryCloud(), local = try fixture(), peer = try fixture()
        let uploader = try CloudBatchUploader(db: local.db, media: local.media, account: fixtureAccount,
                                              support: local.storage, space: "testing", transport: server)
        let topic = Topic(title: "Research")
        try local.db.insertTopic(topic)
        var card = NoteCard(topicId: topic.id)
        card.highlightPicHash = "legacy"
        try local.db.insertCard(card)
        let bytes = Data("Original".utf8)
        let url = local.media.appendingPathComponent("legacy")
        try FileManager.default.createDirectory(at: local.media, withIntermediateDirectories: true)
        try bytes.write(to: url)
        let initial = try await uploader.upload()
        XCTAssertNil(initial.error)
        try FileManager.default.removeItem(at: url)
        card.notesText = "Revised"
        try local.db.updateCard(card)
        let edit = try await uploader.upload()
        XCTAssertNil(edit.error)
        XCTAssertFalse(FileManager.default.fileExists(atPath: url.path))
        let sync = try CloudSync(library: peer, transport: server)
        try await sync.select(.init(.notebook, topic.id))
        _ = try await sync.sync()
        XCTAssertEqual(try peer.db.getCard(id: card.id)?.notesText, card.notesText)
        XCTAssertEqual(try Data(contentsOf: peer.media.appendingPathComponent("legacy")), bytes)
        await server.simulateCorruption(true)
        let bad = try await uploader.upload()
        XCTAssertEqual(bad.failed, 1)
    }
}

extension CloudSyncTests {
    @MainActor func testZettelReviewRoundTripAndNavigation() async throws {
        let server = MemoryCloud(), a = try fixture(), b = try fixture()
        let first = try CloudSync(library: a, transport: server)
        let second = try CloudSync(library: b, transport: server)
        var note = ZettelNote(kind: .literature, title: "Research changes how we read")
        try a.db.saveZettelNote(note)
        try a.db.enrollZettel(note.id)
        for sync in [first, second] {
            try await sync.select(.zettelVault)
            _ = try await sync.sync()
        }
        let original = try XCTUnwrap(b.db.zettelReviews().first)
        let rated = try b.db.rateZettel(original, grade: .good)
        XCTAssertThrowsError(try b.db.rateZettel(original, grade: .again))
        note.body = "Edited independently"
        try a.db.saveZettelNote(note)
        _ = try await first.sync()
        _ = try await second.sync()
        _ = try await first.sync()
        XCTAssertEqual(try a.db.zettelReviews(), [rated])
        XCTAssertEqual(try b.db.getZettelNote(id: note.id)?.body, note.body)
        let store = try ZettelWorkspaceStore(database: a.db, media: MediaStorage(directoryURL: a.media))
        await store.show(.linked(rated.cardId))?.value
        XCTAssertEqual(store.draft?.note.id, note.id)
        XCTAssertEqual(store.mode, .literature)
        try a.db.removeZettelReview(note.id)
        _ = try await first.sync()
        _ = try await second.sync()
        XCTAssertTrue(try b.db.zettelReviews().isEmpty)
    }
}

extension CloudSyncTests {
    func testLocalIntegrityFindsMissingImagesAndChangedFilesWithoutNetwork() async throws {
        let local = try fixture(), server = MemoryCloud()
        let sync = try CloudSync(library: local, transport: server)
        let book = try addBook("Field notes", to: local)
        let topic = Topic(title: "Observations")
        try local.db.insertTopic(topic)
        var card = NoteCard(topicId: topic.id, title: "Seasonal change")
        card.highlightPicHash = "autumn.png"
        try local.db.insertCard(card)
        try FileManager.default.createDirectory(at: local.media, withIntermediateDirectories: true)
        let image = local.media.appendingPathComponent("autumn.png")
        try Data("image".utf8).write(to: image)
        try await sync.select(.book(book))
        try await sync.select(CloudID(.notebook, topic.id))
        let before = try await sync.sync()
        XCTAssertEqual(before.counts.verified, 2)
        XCTAssertEqual(before.counts.pending, 0)
        let writes = await server.writes, reads = await server.objectReads, lists = await server.lists
        await server.setOffline(true)
        let result = try await sync.verifyLocal()
        XCTAssertTrue(result.issues.isEmpty)
        XCTAssertEqual(result.checked, 2)
        try Data("different".utf8).write(to: URL(fileURLWithPath: book.filePath))
        try FileManager.default.removeItem(at: image)
        let damaged = try await sync.verifyLocal()
        XCTAssertEqual(damaged.issues.count, 2)
        XCTAssertTrue(damaged.message.contains("autumn.png"))
        let after = try await sync.overview()
        XCTAssertEqual(before.verified, after.verified)
        let finalWrites = await server.writes, finalReads = await server.objectReads, finalLists = await server.lists
        XCTAssertEqual(writes, finalWrites)
        XCTAssertEqual(reads, finalReads)
        XCTAssertEqual(lists, finalLists)
    }

    func testCompetingTitlesAndBodySurviveRestartAndManualResolution() async throws {
        let a = try fixture(), b = try fixture(), server = MemoryCloud()
        let one = try CloudSync(library: a, transport: server), two = try CloudSync(library: b, transport: server)
        let topic = Topic(title: "Field notes")
        let id = CloudID(.notebook, topic.id)
        var card = NoteCard(topicId: topic.id, title: "First idea", notesText: "Intro\nOne\nEnd")
        try a.db.insertTopic(topic)
        try a.db.insertCard(card)
        try await one.select(id)
        _ = try await one.sync()
        try await two.select(id)
        _ = try await two.sync()
        var other = try XCTUnwrap(b.db.getCard(id: card.id))
        card.title = "First title"
        other.title = "Second title"
        card.notesText = "Intro\nTwo\nEnd"
        other.notesText = "Intro\nThree\nEnd"
        try a.db.updateCard(card)
        try b.db.updateCard(other)
        _ = try await one.sync()
        let receipt = try await two.sync()
        XCTAssertEqual(receipt.conflicts.count, 2)
        let restarted = try CloudSync(library: b, transport: server)
        let restored = try await restarted.overview()
        XCTAssertEqual(restored.conflicts, receipt.conflicts)
        let title = try XCTUnwrap(receipt.conflicts.first { $0.mine == "Second title" })
        let body = try XCTUnwrap(receipt.conflicts.first { $0.mine == other.notesText })
        XCTAssertEqual(title.other, "First title")
        XCTAssertEqual(body.lines().map(\.text), ["Intro", "Three", "Two", "End"])
        XCTAssertEqual(body.lines().map(\.kind), [.same, .mine, .other, .same])
        _ = try await restarted.resolve(title, text: title.mine)
        let done = try await restarted.resolve(body, text: "Intro\nBoth\nEnd")
        XCTAssertTrue(done.conflicts.isEmpty)
        _ = try await restarted.sync()
        let applied = try await one.sync()
        XCTAssertTrue(applied.conflicts.isEmpty)
        XCTAssertEqual(try a.db.getCard(id: card.id)?.title, other.title)
        XCTAssertEqual(try a.db.getCard(id: card.id)?.notesText, "Intro\nBoth\nEnd")
        do { _ = try await restarted.resolve(body, text: "Stale"); XCTFail("Replayed a resolved conflict") }
        catch CloudError.changed {}
    }

    func testZettelConflictRejectsStaleChoiceAndPreservesOtherFields() async throws {
        let a = try fixture(), b = try fixture(), server = MemoryCloud()
        let one = try CloudSync(library: a, transport: server), two = try CloudSync(library: b, transport: server)
        var note = ZettelNote(kind: .fleeting, body: "Earlier draft")
        try a.db.saveZettelNote(note)
        try await one.select(.zettelVault)
        _ = try await one.sync()
        try await two.select(.zettelVault)
        _ = try await two.sync()
        note.body = "Remote revision"
        try a.db.saveZettelNote(note)
        note.body = "Local revision"
        try b.db.saveZettelNote(note)
        _ = try await one.sync()
        let result = try await two.sync()
        let item = try XCTUnwrap(result.conflicts.first)
        var merged = try XCTUnwrap(b.db.getZettelNote(id: note.id))
        note.body = "Edited while comparing"
        try b.db.saveZettelNote(note)
        do { _ = try await two.resolve(item, text: item.other); XCTFail("Stale choice overwrote an edit") }
        catch CloudError.invalid {}
        XCTAssertEqual(try b.db.getZettelNote(id: note.id)?.body, note.body)
        let refreshed = try await two.overview()
        let fresh = try XCTUnwrap(refreshed.conflicts.first)
        XCTAssertEqual(fresh.newerDraft, note.body)
        XCTAssertEqual(fresh.mine, item.mine)
        XCTAssertEqual(fresh.other, item.other)
        merged.body = note.body
        merged.tags = ["updated"]
        try b.db.saveZettelNote(merged)
        _ = try await two.resolve(fresh, text: fresh.other)
        let saved = try XCTUnwrap(b.db.getZettelNote(id: note.id))
        XCTAssertEqual(saved.body, "Remote revision")
        XCTAssertEqual(saved.tags, ["updated"])
    }

    func testTextDivergenceAndBoundedDiff() {
        XCTAssertFalse(CloudMerge.overlaps("one two three", "ONE two three", "one two THREE"))
        XCTAssertTrue(CloudMerge.overlaps("abc", "a1bc", "a2bc"))
        let a = String(repeating: "水\n", count: 3_500)
        let item = SyncConflict(source: .org(UUID(), "note.org"), title: "", mine: a + "朝", other: a + "夜", expected: a)
        XCTAssertEqual(item.lines().suffix(2).map(\.text), ["朝", "夜"])
    }

    @MainActor func testActiveSyncCancelsOnTypingAndBoundsRecentEvents() async throws {
        let a = try fixture()
        let auto = CloudAutomation()
        var started = false, cancelled = false
        auto.bind(database: a.db, storage: a.storage) {
            started = true
            do { try await Task.sleep(for: .seconds(5)) } catch { cancelled = Task.isCancelled }
        }
        for i in 0...20 { auto.record("Event " + String(i)) }
        XCTAssertEqual(auto.events.count, 12)
        XCTAssertEqual(auto.events.first?.message, "Event 20")
        XCTAssertEqual(auto.events.last?.message, "Event 9")
        guard !ProcessInfo.processInfo.isLowPowerModeEnabled else { return }
        let task = Task { await auto.run() }
        for _ in 0..<100 where !started { try await Task.sleep(for: .milliseconds(5)) }
        XCTAssertTrue(started)
        auto.typing()
        await task.value
        XCTAssertTrue(cancelled)
        auto.watch(false)
    }

    @MainActor func testSmartChecksDebounceTypingCancellationAndLibraryIsolation() async throws {
        let a = try fixture(), b = try fixture()
        let key = CloudAutomation.preferenceKey(a.storage)
        defer {
            for suffix in [".enabled", ".wifiOnly", ".lastSync"] {
                UserDefaults.standard.removeObject(forKey: key + suffix)
            }
        }
        let path = "/MarginGraph/Cloud/account/library/spaces/testing"
        XCTAssertEqual(CloudAutomation.preferenceKey(URL(fileURLWithPath: "/old" + path)),
                       CloudAutomation.preferenceKey(URL(fileURLWithPath: "/new" + path)))
        XCTAssertNotEqual(CloudAutomation.preferenceKey(URL(fileURLWithPath: "/old" + path)),
                          CloudAutomation.preferenceKey(URL(fileURLWithPath: "/old" + path + "2")))
        let auto = CloudAutomation(delay: .milliseconds(100))
        var checks = 0
        auto.bind(database: a.db, storage: a.storage) { checks += 1 }
        auto.watch(true)
        XCTAssertFalse(auto.enabled)
        XCTAssertFalse(CloudAutomation.allowed(lowPower: true, wifiOnly: false, wifi: true, quiet: true))
        XCTAssertFalse(CloudAutomation.allowed(lowPower: false, wifiOnly: true, wifi: false, quiet: true))
        XCTAssertFalse(CloudAutomation.allowed(lowPower: false, wifiOnly: false, wifi: true, quiet: false))
        XCTAssertTrue(CloudAutomation.allowed(lowPower: false, wifiOnly: true, wifi: true, quiet: true))
        auto.configure(enabled: true, wifiOnly: false)
        for index in 0..<6 { try a.db.insertTopic(Topic(title: "Topic \(index)")) }
        try await Task.sleep(for: .milliseconds(55))
        auto.typing()
        try await Task.sleep(for: .milliseconds(65))
        XCTAssertEqual(checks, 0)
        try await Task.sleep(for: .milliseconds(150))
        let expected = ProcessInfo.processInfo.isLowPowerModeEnabled ? 0 : 1
        XCTAssertEqual(checks, expected)
        try a.db.transaction {
            try a.db.insertTopic(Topic(title: "Committed"))
            try a.db.insertTopic(Topic(title: "Also committed"))
        }
        try await Task.sleep(for: .milliseconds(210))
        XCTAssertEqual(checks, expected * 2)
        XCTAssertThrowsError(try a.db.transaction {
            try a.db.insertTopic(Topic(title: "Rolled back"))
            throw CloudError.changed
        })
        try Database.$applyingCloudChanges.withValue(true) { try a.db.insertTopic(Topic(title: "Remote")) }
        try await Task.sleep(for: .milliseconds(170))
        XCTAssertEqual(checks, expected * 2)
        auto.changed()
        auto.bind(database: b.db, storage: b.storage) { checks += 10 }
        XCTAssertFalse(auto.enabled)
        try await Task.sleep(for: .milliseconds(180))
        XCTAssertEqual(checks, expected * 2)
        auto.bind(database: a.db, storage: a.storage) { checks += 1 }
        XCTAssertTrue(auto.enabled)
        auto.configure(enabled: false, wifiOnly: false)
        auto.watch(false)
    }

    @MainActor
    func testReattachRestoresVerifiedIconsImmediatelyBeforeBackgroundSync() async throws {
        let local = try fixture()
        let space: CloudLibrarySpace = .named("main")
        let mainServer = MemoryCloud()
        let server: [CloudLibrarySpace: MemoryCloud] = [.legacyRoot: MemoryCloud(), space: mainServer]
        let support = try fixture().storage

        let first = controller(local, name: "main", server: server, support: support)
        let folder = DocumentFolder(name: "Reading")
        try local.db.insertFolder(folder)
        var book = try addBook("Synced Book", to: local)
        book.folderId = folder.id
        try local.db.insertDocument(book)
        await first.refreshSpaces()
        await first.selectSpace(space)
        let folderID = CloudID(.folder, folder.id)
        let bookID = CloudID.book(book)
        await first.run(.select(folderID, nil))
        XCTAssertTrue(first.overview.active.contains(folderID))
        XCTAssertTrue(first.overview.verified.contains(folderID))
        XCTAssertTrue(first.overview.active.contains(bookID))
        XCTAssertTrue(first.overview.verified.contains(bookID))

        let listsBefore = await mainServer.lists
        let writesBefore = await mainServer.writes

        // Simulate relaunching the app with a fresh CloudController before any network sync runs.
        let relaunched = controller(local, name: "main", server: server, support: support)
        XCTAssertEqual(relaunched.boundSpace, space)
        XCTAssertTrue(relaunched.overview.active.contains(folderID))
        XCTAssertTrue(relaunched.overview.verified.contains(folderID))
        XCTAssertTrue(relaunched.overview.active.contains(bookID))
        XCTAssertTrue(relaunched.overview.verified.contains(bookID))
        let listsAfter = await mainServer.lists
        let writesAfter = await mainServer.writes
        XCTAssertEqual(listsAfter, listsBefore)
        XCTAssertEqual(writesAfter, writesBefore)
    }

    @MainActor
    func testSelectNewBookSyncsOnlyRequestedItemWithoutRecheckingOthers() async throws {
        let local = try fixture()
        let space: CloudLibrarySpace = .named("main")
        let mainServer = MemoryCloud()
        let server: [CloudLibrarySpace: MemoryCloud] = [.legacyRoot: MemoryCloud(), space: mainServer]
        let support = try fixture().storage

        var existingIDs: [CloudID] = []
        for i in 1...4 {
            let book = try addBook("Existing \(i)", to: local)
            existingIDs.append(.book(book))
        }
        let device = controller(local, name: "main", server: server, support: support)
        await device.refreshSpaces()
        await device.selectSpace(space)
        for id in existingIDs {
            await device.run(.select(id, nil))
        }
        for id in existingIDs {
            XCTAssertTrue(device.overview.verified.contains(id))
        }

        // Import one brand-new book with a linked notebook and sync only that book.
        let newBook = try addBook("Brand New Book", to: local)
        let newTopic = Topic(title: "Brand New Notes", bookMD5List: [newBook.md5])
        try local.db.insertTopic(newTopic)
        let newBookID = CloudID.book(newBook)
        let newTopicID = CloudID(.notebook, newTopic.id)

        let engine = try CloudSync(
            library: CloudLibrary(db: local.db, storage: CloudBinding(support: support, account: fixtureAccount, identifier: local.media.path).storage(for: space), media: local.media),
            transport: mainServer
        )
        try await engine.select(newBookID)
        let events = OSAllocatedUnfairLock(initialState: [CloudSyncProgress]())
        let result = try await engine.sync(roots: [newBookID]) { value in
            events.withLock { $0.append(value) }
        }

        let maxTotal = events.withLock { $0.map(\.total).max() ?? 0 }
        XCTAssertEqual(maxTotal, 2)
        XCTAssertTrue(result.verified.contains(newBookID))
        XCTAssertTrue(result.verified.contains(newTopicID))
        for id in existingIDs {
            XCTAssertTrue(result.verified.contains(id))
        }

        // One-click quickSync on an unsynced item must start background sync without presenting the modal.
        let quickBook = try addBook("Quick Sync Book", to: local)
        let quickID = CloudID.book(quickBook)
        device.quickSync(CloudEntry(id: quickID, title: quickBook.title))
        XCTAssertFalse(device.presented)
        XCTAssertTrue(device.syncingItems.contains(quickID))
        for _ in 0..<50 where !device.overview.verified.contains(quickID) {
            try await Task.sleep(for: .milliseconds(20))
        }
        XCTAssertFalse(device.presented)
        XCTAssertTrue(device.overview.verified.contains(quickID))
        XCTAssertFalse(device.syncingItems.contains(quickID))

        // Catalog rows sort most recently uploaded items first.
        let rows = device.overview.catalogRows(filter: 0, search: "")
        XCTAssertEqual(rows.first?.id, quickID)
    }

    func testIndexedForCaptureMatchesUnindexedCaptureAcrossAllItemKinds() throws {
        let local = try fixture()
        let folder = DocumentFolder(name: "Shelf")
        try local.db.insertFolder(folder)
        var book = try addBook("Indexed Book", to: local)
        book.folderId = folder.id
        try local.db.insertDocument(book)
        try local.db.setBookmark(md5: book.md5, pageIndex: 3, isBookmarked: true)
        let topic = Topic(title: "Indexed Notes", bookMD5List: [book.md5])
        try local.db.insertTopic(topic)
        let imageBytes = Data("fake-png-bytes".utf8)
        let imageHash = "img123"
        try FileManager.default.createDirectory(at: local.media, withIntermediateDirectories: true)
        try imageBytes.write(to: local.media.appendingPathComponent(imageHash + ".png"))
        let cardA = NoteCard(topicId: topic.id, bookMD5: book.md5, title: "A", highlightPicHash: imageHash)
        let cardB = NoteCard(topicId: topic.id, bookMD5: book.md5, title: "B")
        try local.db.insertCard(cardA)
        try local.db.insertCard(cardB)
        try local.db.insertLink(CardLink(topicId: topic.id, sourceCardId: cardA.id, targetCardId: cardB.id, label: "relates"))
        try local.db.upsertReviewItem(ReviewItem(cardId: cardA.id))
        let deck = try local.db.createDeck(title: "Deck")
        try local.db.addCardsToDeck(cardIds: [cardA.id], deckId: deck.id)

        let catalog = try local.catalog()
        let indexed = try local.indexedForCapture()
        let ids: [CloudID] = [
            CloudID(.folder, folder.id),
            .book(book),
            CloudID(.notebook, topic.id),
            CloudID(.deck, deck.id)
        ]
        for id in ids {
            let plainSnap = try local.capture(id, catalog: catalog)
            let indexedSnap = try indexed.capture(id, catalog: catalog)
            XCTAssertEqual(indexedSnap, plainSnap, "Mismatch for \(id.id)")
        }
    }

    func testStopAfterLocalDeletePreventsResyncAndDeleteFromCloudTombstonesAcrossDevices() async throws {
        let server = MemoryCloud()
        let mac = try fixture()
        let ipad = try fixture()

        let bookA = try addBook("Keep In Cloud", to: mac)
        let topicA = Topic(title: "Keep Notes", bookMD5List: [bookA.md5])
        try mac.db.insertTopic(topicA)
        let bookB = try addBook("Delete Everywhere", to: mac)
        let topicB = Topic(title: "Delete Notes", bookMD5List: [bookB.md5])
        try mac.db.insertTopic(topicB)

        let idA = CloudID.book(bookA)
        let idB = CloudID.book(bookB)
        let topicBID = CloudID(.notebook, topicB.id)

        let macEngine = try CloudSync(library: mac, transport: server)
        try await macEngine.select(idA)
        try await macEngine.select(idB)
        _ = try await macEngine.sync()

        let ipadEngine = try CloudSync(library: ipad, transport: server)
        try await ipadEngine.select(idA)
        try await ipadEngine.select(idB)
        _ = try await ipadEngine.sync()
        XCTAssertEqual(try ipad.db.allDocuments().count, 2)

        // 1) Delete Locally Only on iPad: stops syncing on iPad, never re-downloads, cloud copy stays intact.
        let ipadBookA = try XCTUnwrap(try ipad.db.allDocuments().first { CloudID.book($0) == idA })
        try ipad.db.deleteDocument(id: ipadBookA.id)
        let afterLocalOnly = try await ipadEngine.stopAfterLocalDelete([idA])
        XCTAssertFalse(afterLocalOnly.active.contains(idA))
        XCTAssertNotNil(afterLocalOnly.remote[idA])

        _ = try await ipadEngine.sync()
        XCTAssertNil(try ipad.db.allDocuments().first { CloudID.book($0) == idA })

        // 2) Delete Locally and from Cloud on iPad: tombstones bookB + its deleted linked notebook across devices.
        let ipadBookB = try XCTUnwrap(try ipad.db.allDocuments().first { CloudID.book($0) == idB })
        try ipad.db.deleteDocument(id: ipadBookB.id)
        let afterCloudDelete = try await ipadEngine.deleteFromCloud([idB])
        XCTAssertNil(afterCloudDelete.remote[idB])
        XCTAssertNil(afterCloudDelete.remote[topicBID])
        XCTAssertFalse(afterCloudDelete.active.contains(idB))

        // Mac sync observes the tombstone and drops bookB from remote catalog.
        let macAfter = try await macEngine.sync()
        XCTAssertNotNil(macAfter.remote[idA])
        XCTAssertNil(macAfter.remote[idB])
        XCTAssertNil(macAfter.remote[topicBID])
    }

    func testFolderLocalOnlyDeleteAndCloudDeleteKeepContainedDocuments() async throws {
        let server = MemoryCloud()
        let mac = try fixture()
        let ipad = try fixture()

        let keepFolder = DocumentFolder(name: "Keep Folder")
        let dropFolder = DocumentFolder(name: "Drop Folder")
        try mac.db.insertFolder(keepFolder)
        try mac.db.insertFolder(dropFolder)
        var bookA = try addBook("Book Inside Keep", to: mac)
        bookA.folderId = keepFolder.id
        try mac.db.insertDocument(bookA)
        var bookB = try addBook("Book Inside Drop", to: mac)
        bookB.folderId = dropFolder.id
        try mac.db.insertDocument(bookB)

        let keepID = CloudID(.folder, keepFolder.id)
        let dropID = CloudID(.folder, dropFolder.id)
        let bookAID = CloudID.book(bookA)
        let bookBID = CloudID.book(bookB)

        let macEngine = try CloudSync(library: mac, transport: server)
        try await macEngine.select([keepID, dropID])
        _ = try await macEngine.sync()

        let ipadEngine = try CloudSync(library: ipad, transport: server)
        try await ipadEngine.select([keepID, dropID])
        _ = try await ipadEngine.sync()
        XCTAssertEqual(Set(try ipad.db.allFolders().map(\.id)), [keepFolder.id, dropFolder.id])

        // 1) Delete Locally Only on iPad: stops syncing folder locally, keeps cloud folder & documents intact.
        try ipad.db.deleteFolder(id: keepFolder.id)
        let afterLocalOnly = try await ipadEngine.stopAfterLocalDelete([keepID])
        XCTAssertFalse(afterLocalOnly.active.contains(keepID))
        XCTAssertNotNil(afterLocalOnly.remote[keepID])
        XCTAssertNotNil(afterLocalOnly.remote[bookAID])
        _ = try await ipadEngine.sync()
        XCTAssertNil(try ipad.db.allFolders().first { $0.id == keepFolder.id })
        XCTAssertNotNil(try ipad.db.allDocuments().first { CloudID.book($0) == bookAID })

        // 2) Delete Locally and from Cloud on iPad: tombstones folder while keeping contained document intact.
        try ipad.db.deleteFolder(id: dropFolder.id)
        let afterCloudDelete = try await ipadEngine.deleteFromCloud([dropID])
        XCTAssertNil(afterCloudDelete.remote[dropID])
        XCTAssertNotNil(afterCloudDelete.remote[bookBID])
        XCTAssertFalse(afterCloudDelete.active.contains(dropID))

        let macAfter = try await macEngine.sync()
        XCTAssertNotNil(macAfter.remote[keepID])
        XCTAssertNil(macAfter.remote[dropID])
        XCTAssertNotNil(macAfter.remote[bookBID])
        XCTAssertNotNil(try mac.db.allDocuments().first { CloudID.book($0) == bookBID })
    }

    func testParallelPrecheckHandlesLargeLibraryCleanly() async throws {
        let server = MemoryCloud()
        let local = try fixture()
        var ids: [CloudID] = []
        for i in 1...12 {
            let book = try addBook("Parallel Book \(i)", to: local)
            let topic = Topic(title: "Parallel Notes \(i)", bookMD5List: [book.md5])
            try local.db.insertTopic(topic)
            ids.append(.book(book))
        }
        let engine = try CloudSync(library: local, transport: server)
        for id in ids { try await engine.select(id) }
        let first = try await engine.sync()
        XCTAssertEqual(first.verified.count, 24)

        // Second sync exercises the parallel precheckItems (> 8 items) fast path.
        let second = try await engine.sync()
        XCTAssertEqual(second.verified.count, 24)
        XCTAssertFalse(second.changed)
    }
}

// MARK: - CouchDB 3 + Garage S3 + Local cloud_dirty Outbox Tests

private actor MemoryCouchS3: DeltaCloudTransport {
    private struct Stored {
        var seq: Int64
        var rev: String
        var version: Int
        var entry: CloudEntry
        var bytes: Data?
    }

    private var seq: Int64 = 0
    private var docs: [CloudID: Stored] = [:]
    private var blobs: [String: Data] = [:]
    private var spaces: Set<String> = ["testing"]
    private(set) var changeFetches = 0
    private(set) var docGets = 0
    private(set) var docPuts = 0
    private(set) var s3Heads = 0
    private(set) var s3Puts = 0
    private(set) var s3Gets = 0
    private var injectConflictOnce = Set<CloudID>()

    func injectConflictOnNextPut(_ id: CloudID) {
        injectConflictOnce.insert(id)
    }

    func resetCounters() {
        changeFetches = 0
        docGets = 0
        docPuts = 0
        s3Heads = 0
        s3Puts = 0
        s3Gets = 0
    }

    func listSpaces() async throws -> CloudSpaceDirectory {
        CloudSpaceDirectory(names: spaces.sorted(), hasLegacyObjects: false)
    }

    func createSpace(_ name: String) async throws {
        spaces.insert(name)
    }

    func fetchChanges(since cursor: String?) async throws -> CloudDeltaBatch {
        changeFetches += 1
        let after = cursor.flatMap(Int64.init) ?? 0
        var out: [CloudID: CloudRemoteDoc] = [:]
        for (id, stored) in docs where cursor == nil || stored.seq > after {
            out[id] = CloudRemoteDoc(id: id, rev: stored.rev, entry: stored.entry, automergeBytes: stored.bytes)
        }
        return CloudDeltaBatch(docs: out, lastSeq: String(seq), isFullSnapshot: cursor == nil)
    }

    func waitForChanges(since cursor: String, timeoutSeconds: Int) async throws -> Bool {
        let after = Int64(cursor) ?? 0
        return seq > after
    }

    func getDoc(_ id: CloudID) async throws -> CloudRemoteDoc? {
        docGets += 1
        guard let stored = docs[id] else { return nil }
        return CloudRemoteDoc(id: id, rev: stored.rev, entry: stored.entry, automergeBytes: stored.bytes)
    }

    func putDoc(_ id: CloudID, entry: CloudEntry, automergeBytes: Data?, rev: String?) async throws -> String {
        docPuts += 1
        if injectConflictOnce.remove(id) != nil {
            throw DeltaTransportError.conflict
        }
        if let existing = docs[id] {
            guard rev == existing.rev else { throw DeltaTransportError.conflict }
            let nextVersion = existing.version + 1
            let nextRev = "\(nextVersion)-\(UUID().uuidString.prefix(8))"
            seq += 1
            docs[id] = Stored(seq: seq, rev: nextRev, version: nextVersion, entry: entry, bytes: automergeBytes)
            return nextRev
        } else {
            guard rev == nil else { throw DeltaTransportError.conflict }
            let nextRev = "1-\(UUID().uuidString.prefix(8))"
            seq += 1
            docs[id] = Stored(seq: seq, rev: nextRev, version: 1, entry: entry, bytes: automergeBytes)
            return nextRev
        }
    }

    func deleteDoc(_ id: CloudID, entry: CloudEntry, rev: String?) async throws -> String {
        var tombstone = entry
        tombstone.deleted = true
        tombstone.includes = []
        tombstone.digest = ""
        return try await putDoc(id, entry: tombstone, automergeBytes: nil, rev: rev)
    }

    func assetExists(_ digest: String) async throws -> Bool {
        s3Heads += 1
        return blobs["mg1-" + digest] != nil
    }

    func list() async throws -> Set<String> { Set(blobs.keys) }

    func get(_ key: String) async throws -> Data {
        s3Gets += 1
        guard let data = blobs[key] else { throw CloudError.http(404) }
        return data
    }

    func put(_ data: Data, at key: String) async throws {
        s3Puts += 1
        blobs[key] = data
    }
}

extension CloudSyncTests {
    func testCouchS3DeltaSyncUsesDirtyOutboxAndSkipsUntouchedItems() async throws {
        let server = MemoryCouchS3()
        let a = try fixture(), b = try fixture()
        var bookIDs: [CloudID] = []
        var firstTopic: Topic!
        var firstCard: NoteCard!

        for i in 1...10 {
            let book = try addBook("Delta Book \(i)", to: a)
            let topic = Topic(title: "Delta Notes \(i)", bookMD5List: [book.md5])
            try a.db.insertTopic(topic)
            let card = NoteCard(topicId: topic.id, bookMD5: book.md5, title: "Card \(i)", notesText: "Initial \(i)")
            try a.db.insertCard(card)
            bookIDs.append(.book(book))
            if i == 1 {
                firstTopic = topic
                firstCard = card
            }
        }

        let one = try CloudSync(library: a, transport: server)
        for id in bookIDs { try await one.select(id) }
        let initial = try await one.sync()
        XCTAssertEqual(initial.verified.count, 20)

        // Steady-state sync with zero local edits and zero remote changes checks 0 items.
        await server.resetCounters()
        let steadyEvents = OSAllocatedUnfairLock(initialState: [CloudSyncProgress]())
        let steady = try await one.sync { value in steadyEvents.withLock { $0.append(value) } }
        XCTAssertEqual(steady.verified.count, 20)
        XCTAssertFalse(steady.changed)
        XCTAssertEqual(steadyEvents.withLock { $0.map(\.total).max() ?? 0 }, 0)
        let steadyFetches = await server.changeFetches
        let steadyPuts = await server.docPuts
        let steadyGets = await server.docGets
        let steadyS3Puts = await server.s3Puts
        XCTAssertEqual(steadyFetches, 1)
        XCTAssertEqual(steadyPuts, 0)
        XCTAssertEqual(steadyGets, 0)
        XCTAssertEqual(steadyS3Puts, 0)

        // Device B pulls all 10 books + notebooks.
        let two = try CloudSync(library: b, transport: server)
        for id in bookIDs { try await two.select(id) }
        let bFirst = try await two.sync()
        XCTAssertEqual(bFirst.verified.count, 20)
        XCTAssertEqual(try b.db.allDocuments().count, 10)

        // Device B's follow-up sync must NOT treat its own apply triggers as dirty.
        await server.resetCounters()
        let bSteadyEvents = OSAllocatedUnfairLock(initialState: [CloudSyncProgress]())
        let bSteady = try await two.sync { value in bSteadyEvents.withLock { $0.append(value) } }
        XCTAssertFalse(bSteady.changed)
        XCTAssertEqual(bSteadyEvents.withLock { $0.map(\.total).max() ?? 0 }, 0)
        let bSteadyPuts = await server.docPuts
        XCTAssertEqual(bSteadyPuts, 0)

        // Edit ONE card on Device A: dirty outbox must limit Device A's sync to 1 item,
        // and CouchDB _changes must limit Device B's pull to that 1 item.
        firstCard.notesText = "Updated via delta outbox"
        try a.db.updateCard(firstCard)

        await server.resetCounters()
        let editEvents = OSAllocatedUnfairLock(initialState: [CloudSyncProgress]())
        let afterEdit = try await one.sync { value in editEvents.withLock { $0.append(value) } }
        XCTAssertEqual(afterEdit.verified.count, 20)
        XCTAssertEqual(editEvents.withLock { $0.map(\.total).max() ?? 0 }, 1)
        let editPuts = await server.docPuts
        let editS3Puts = await server.s3Puts
        XCTAssertEqual(editPuts, 1)
        XCTAssertEqual(editS3Puts, 0)

        // Live change probe reports pending remote change for Device B.
        let hasRemote = try await two.waitForRemoteChanges(timeoutSeconds: 1)
        XCTAssertTrue(hasRemote)

        await server.resetCounters()
        let pullEvents = OSAllocatedUnfairLock(initialState: [CloudSyncProgress]())
        let bPulled = try await two.sync { value in pullEvents.withLock { $0.append(value) } }
        XCTAssertTrue(bPulled.changed)
        XCTAssertEqual(pullEvents.withLock { $0.map(\.total).max() ?? 0 }, 1)
        XCTAssertEqual(try b.db.getCard(id: firstCard.id)?.notesText, "Updated via delta outbox")
        XCTAssertEqual(bPulled.refreshedNotebooks, [firstTopic.id])
        let pullPuts = await server.docPuts
        XCTAssertEqual(pullPuts, 0)
    }

    func testCouchS3ConcurrentEditResolves409WithAutomergeCRDT() async throws {
        let server = MemoryCouchS3()
        let a = try fixture(), b = try fixture()
        let topic = Topic(title: "CRDT Notebook")
        let id = CloudID(.notebook, topic.id)
        var card = NoteCard(topicId: topic.id, title: "Shared Card", notesText: "Start middle end")
        try a.db.insertTopic(topic)
        try a.db.insertCard(card)

        let one = try CloudSync(library: a, transport: server)
        let two = try CloudSync(library: b, transport: server)
        try await one.select(id)
        _ = try await one.sync()
        try await two.select(id)
        _ = try await two.sync()

        // Non-overlapping offline edits + forced 409 Conflict on Device B's first PUT.
        var cardB = try XCTUnwrap(b.db.getCard(id: card.id))
        card.notesText = "BEGIN middle end"
        cardB.notesText = "Start middle FINISH"
        try a.db.updateCard(card)
        try b.db.updateCard(cardB)

        _ = try await one.sync()
        await server.injectConflictOnNextPut(id)
        let bMerged = try await two.sync()
        XCTAssertTrue(bMerged.conflicts.isEmpty)
        XCTAssertEqual(try b.db.getCard(id: card.id)?.notesText, "BEGIN middle FINISH")

        let aMerged = try await one.sync()
        XCTAssertTrue(aMerged.conflicts.isEmpty)
        XCTAssertEqual(try a.db.getCard(id: card.id)?.notesText, "BEGIN middle FINISH")
    }

    func testCouchS3StopAfterLocalDeleteAndCloudTombstone() async throws {
        let server = MemoryCouchS3()
        let mac = try fixture(), ipad = try fixture()

        let bookA = try addBook("Keep Cloud", to: mac)
        let bookB = try addBook("Delete Cloud", to: mac)
        let topicB = Topic(title: "Delete Notes", bookMD5List: [bookB.md5])
        try mac.db.insertTopic(topicB)

        let idA = CloudID.book(bookA)
        let idB = CloudID.book(bookB)
        let topicBID = CloudID(.notebook, topicB.id)

        let macEngine = try CloudSync(library: mac, transport: server)
        try await macEngine.select(idA)
        try await macEngine.select(idB)
        _ = try await macEngine.sync()

        let ipadEngine = try CloudSync(library: ipad, transport: server)
        try await ipadEngine.select(idA)
        try await ipadEngine.select(idB)
        _ = try await ipadEngine.sync()
        XCTAssertEqual(try ipad.db.allDocuments().count, 2)

        // Delete Locally Only on iPad: stops syncing, never re-downloads, keeps cloud copy.
        let ipadBookA = try XCTUnwrap(try ipad.db.allDocuments().first { CloudID.book($0) == idA })
        try ipad.db.deleteDocument(id: ipadBookA.id)
        let afterLocal = try await ipadEngine.stopAfterLocalDelete([idA])
        XCTAssertFalse(afterLocal.active.contains(idA))
        XCTAssertNotNil(afterLocal.remote[idA])
        _ = try await ipadEngine.sync()
        XCTAssertNil(try ipad.db.allDocuments().first { CloudID.book($0) == idA })

        // Delete Locally and from Cloud on iPad: tombstones bookB + linked notebook in CouchDB.
        let ipadBookB = try XCTUnwrap(try ipad.db.allDocuments().first { CloudID.book($0) == idB })
        try ipad.db.deleteDocument(id: ipadBookB.id)
        let afterCloud = try await ipadEngine.deleteFromCloud([idB])
        XCTAssertNil(afterCloud.remote[idB])
        XCTAssertNil(afterCloud.remote[topicBID])

        let macAfter = try await macEngine.sync()
        XCTAssertNotNil(macAfter.remote[idA])
        XCTAssertNil(macAfter.remote[idB])
        XCTAssertNil(macAfter.remote[topicBID])
    }

    func testGarageS3SignerCouchSpaceNamingAndConnectionFile() async throws {
        // 1) CouchSpaceNaming round-trip
        XCTAssertEqual(try CouchSpaceNaming.databaseName(for: .named("testing")), "mg_testing")
        XCTAssertEqual(try CouchSpaceNaming.databaseName(for: .named("main")), "mg_main")
        XCTAssertEqual(CouchSpaceNaming.spaceName(from: "mg_testing"), "testing")
        let complexDB = try CouchSpaceNaming.databaseName(for: .named("Research Notes 2026"))
        XCTAssertTrue(complexDB.hasPrefix("mgx_"))
        XCTAssertEqual(CouchSpaceNaming.spaceName(from: complexDB), "Research Notes 2026")
        XCTAssertNil(CouchSpaceNaming.spaceName(from: "_users"))

        // 2) GarageS3Signer deterministic AWS SigV4 output
        let signer = GarageS3Signer(accessKey: "GKtestkey123", secretKey: "secret456", region: "garage")
        var req = URLRequest(url: URL(string: "https://daily.local:9443/margingraph-blobs/mg1-abc")!)
        let fixedDate = Date(timeIntervalSince1970: 1_700_000_000)
        signer.sign(&req, method: "GET", canonicalURI: "/margingraph-blobs/mg1-abc",
                    payloadHash: GarageS3Signer.emptyPayloadHash, now: fixedDate)
        XCTAssertEqual(req.value(forHTTPHeaderField: "Host"), "daily.local:9443")
        XCTAssertEqual(req.value(forHTTPHeaderField: "x-amz-date"), "20231114T221320Z")
        XCTAssertEqual(req.value(forHTTPHeaderField: "x-amz-content-sha256"), GarageS3Signer.emptyPayloadHash)
        let auth = try XCTUnwrap(req.value(forHTTPHeaderField: "Authorization"))
        XCTAssertTrue(auth.hasPrefix("AWS4-HMAC-SHA256 Credential=GKtestkey123/20231114/garage/s3/aws4_request, SignedHeaders=host;x-amz-content-sha256;x-amz-date, Signature="))
        let sig = try XCTUnwrap(auth.components(separatedBy: "Signature=").last)
        XCTAssertEqual(sig.count, 64)
        XCTAssertTrue(sig.allSatisfy(\.isHexDigit))

        // 3) CloudAccount .couchS3 validation & CloudConnectionFile round-trip
        let missingS3 = CloudAccount(folder: "https://daily.local:9443", username: "admin", token: "pw", backend: .couchS3)
        XCTAssertThrowsError(try missingS3.validatedURL())

        let valid = CloudAccount(
            folder: "https://daily.local:9443",
            username: "admin",
            token: "couch-pass",
            fingerprint: String(repeating: "a", count: 64),
            backend: .couchS3,
            s3AccessKey: "GKkey",
            s3SecretKey: "s3secret",
            s3Bucket: "margingraph-blobs",
            s3Region: "garage"
        )
        XCTAssertEqual(try valid.validatedURL().absoluteString, "https://daily.local:9443")

        // Plaintext import (matches daily's margingraph-connection.json)
        let plainData = try JSONEncoder().encode(valid)
        guard case .legacy(let imported) = try CloudConnectionFile.decode(plainData) else {
            return XCTFail("Expected legacy plaintext CloudAccount")
        }
        XCTAssertEqual(imported, valid)

        // Encrypted transfer export/unlock preserves S3 fields
        let encrypted = try await CloudConnectionFile.export(valid, password: "correct-horse-battery")
        guard case .encrypted(let envelope) = try CloudConnectionFile.decode(encrypted) else {
            return XCTFail("Expected encrypted envelope")
        }
        let unlocked = try await envelope.unlock(password: "correct-horse-battery")
        XCTAssertEqual(unlocked, valid)
    }

    func testLiveDailyCouchS3TestingSpaceRoundTrip() async throws {
        guard let configPath = ProcessInfo.processInfo.environment["MARGINGRAPH_LIVE_COUCH_CONFIG"],
              !configPath.isEmpty else {
            throw XCTSkip("Set MARGINGRAPH_LIVE_COUCH_CONFIG to run live CouchDB + Garage S3 integration test against mg_testing")
        }
        let data = try Data(contentsOf: URL(fileURLWithPath: configPath))
        let account = try JSONDecoder().decode(CloudAccount.self, from: data)
        XCTAssertEqual(account.effectiveBackend, .couchS3)

        let transportA = try CouchS3Transport(account, space: .named("testing"))
        let transportB = try CouchS3Transport(account, space: .named("testing"))

        // 1) Verify S3 bucket + CouchDB _all_dbs
        let directory = try await transportA.listSpaces()
        XCTAssertTrue(directory.names.contains("testing"), "Expected mg_testing in \(directory.names)")

        // 2) Two isolated temp local libraries sync a PDF book + linked notebook + card through live daily
        let a = try fixture(), b = try fixture()
        let runTag = UUID().uuidString.prefix(8)
        let book = try addBook("Live CouchS3 Smoke \(runTag)", to: a)
        let topic = Topic(title: "Live Notes \(runTag)", bookMD5List: [book.md5])
        try a.db.insertTopic(topic)
        var card = NoteCard(topicId: topic.id, bookMD5: book.md5, title: "Live Card \(runTag)", notesText: "Alpha middle omega")
        try a.db.insertCard(card)

        let bookID = CloudID.book(book)
        let topicID = CloudID(.notebook, topic.id)

        let one = try CloudSync(library: a, transport: transportA)
        let two = try CloudSync(library: b, transport: transportB)

        do {
            try await one.select(bookID)
            let uploaded = try await one.sync()
            XCTAssertTrue(uploaded.verified.contains(bookID))
            XCTAssertTrue(uploaded.verified.contains(topicID))

            // Steady-state delta sync on Device A should complete with 0 work in milliseconds.
            let t0 = Date()
            let steady = try await one.sync()
            let steadyMs = Date().timeIntervalSince(t0) * 1000
            XCTAssertFalse(steady.changed)
            XCTAssertLessThan(steadyMs, 2000, "Steady-state delta sync took \(steadyMs)ms")

            // Device B pulls book PDF from Garage S3 + notebook/card from CouchDB.
            try await two.select(bookID)
            let pulled = try await two.sync()
            XCTAssertTrue(pulled.verified.contains(bookID))
            XCTAssertTrue(pulled.verified.contains(topicID))
            XCTAssertEqual(try b.db.getCard(id: card.id)?.notesText, "Alpha middle omega")

            // Concurrent non-overlapping edits on A and B -> Automerge CRDT merge on live CouchDB 3.
            var cardB = try XCTUnwrap(b.db.getCard(id: card.id))
            card.notesText = "ALPHA middle omega"
            cardB.notesText = "Alpha middle OMEGA"
            try a.db.updateCard(card)
            try b.db.updateCard(cardB)

            _ = try await one.sync()
            let bMerged = try await two.sync()
            XCTAssertTrue(bMerged.conflicts.isEmpty)
            XCTAssertEqual(try b.db.getCard(id: card.id)?.notesText, "ALPHA middle OMEGA")

            let aMerged = try await one.sync()
            XCTAssertTrue(aMerged.conflicts.isEmpty)
            XCTAssertEqual(try a.db.getCard(id: card.id)?.notesText, "ALPHA middle OMEGA")
        } catch {
            // Best-effort cleanup in mg_testing on failure
            _ = try? await one.deleteFromCloud([bookID, topicID])
            throw error
        }

        // Clean up smoke-test docs from mg_testing via cloud tombstone.
        try a.db.deleteDocument(id: book.id)
        try a.db.deleteTopic(id: topic.id)
        let cleaned = try await one.deleteFromCloud([bookID, topicID])
        XCTAssertNil(cleaned.remote[bookID])
        XCTAssertNil(cleaned.remote[topicID])
    }

    @MainActor
    func testQuickSyncManyBatchSyncsSelectedDocumentsAndReflectsServiceName() async throws {
        let local = try fixture()
        let space: CloudLibrarySpace = .named("testing")
        let server = MemoryCouchS3()
        let support = try fixture().storage
        let couchAccount = CloudAccount(
            folder: "https://daily.local:9443",
            username: "admin",
            token: "pw",
            backend: .couchS3,
            s3AccessKey: "GKkey",
            s3SecretKey: "s3secret",
            s3Bucket: "margingraph-blobs",
            s3Region: "garage"
        )
        let device = CloudController(fixture: .init(account: couchAccount, support: support, transport: { _ in server }))
        device.attach(database: local.db, libraryName: "testing", media: local.media, image: { _ in nil }, refresh: { _, _ in })
        XCTAssertEqual(device.serviceName, "MarginGraph Sync")

        await device.refreshSpaces()
        await device.selectSpace(space)

        let b1 = try addBook("Batch Book 1", to: local)
        let b2 = try addBook("Batch Book 2", to: local)
        let b3 = try addBook("Batch Book 3", to: local)
        let ids = [CloudID.book(b1), CloudID.book(b2), CloudID.book(b3)]

        device.quickSyncMany(ids)
        XCTAssertFalse(device.presented)
        XCTAssertEqual(device.syncingItems, Set(ids))
        for _ in 0..<80 where !Set(ids).isSubset(of: device.overview.verified) {
            try await Task.sleep(for: .milliseconds(25))
        }
        XCTAssertFalse(device.presented)
        XCTAssertTrue(device.syncingItems.isEmpty)
        for id in ids {
            XCTAssertTrue(device.overview.active.contains(id))
            XCTAssertTrue(device.overview.verified.contains(id))
        }
    }

    func testRedownloadingLocallyDeletedBookUnexcludesLinkedNotebook() async throws {
        let mac = try fixture()
        let ipad = try fixture()
        let server = MemoryCouchS3()

        let book = try addBook("Screenplay 2nd Edition", to: mac)
        let topic = Topic(title: "Screenplay, 2nd Edition", bookMD5List: [book.md5])
        try mac.db.insertTopic(topic)
        let card = NoteCard(topicId: topic.id, bookMD5: book.md5, title: "Existing note", highlightText: "Premise")
        try mac.db.insertCard(card)

        let bookID = CloudID.book(book)
        let topicID = CloudID(.notebook, topic.id)

        let macSync = try CloudSync(library: mac, transport: server)
        try await macSync.select(bookID)
        _ = try await macSync.sync(roots: [bookID])

        // Download on iPad, then delete locally only (which excludes both book and linked notebook).
        let ipadSync = try CloudSync(library: ipad, transport: server)
        try await ipadSync.select(bookID)
        let first = try await ipadSync.sync(roots: [bookID])
        XCTAssertTrue(first.verified.contains(bookID))
        XCTAssertTrue(first.verified.contains(topicID))
        XCTAssertEqual(try ipad.db.allTopics().count, 1)

        try ipad.db.deleteDocument(id: book.id)
        try ipad.db.deleteTopic(id: topic.id)
        _ = try await ipadSync.stopAfterLocalDelete([bookID])

        // Re-downloading the document later must un-exclude AND restore its linked notebook
        // so opening/highlighting the book reuses the existing notebook instead of creating a duplicate.
        try await ipadSync.select(bookID)
        let restored = try await ipadSync.sync(roots: [bookID])
        XCTAssertTrue(restored.verified.contains(bookID))
        XCTAssertTrue(restored.verified.contains(topicID))
        let restoredTopics = try ipad.db.allTopics()
        XCTAssertEqual(restoredTopics.map(\.id), [topic.id])
        let restoredBook = try XCTUnwrap(ipad.db.allDocuments().first)
        let preferred = try ipad.db.preferredTopic(for: restoredBook, topics: restoredTopics)
        XCTAssertEqual(preferred?.id, topic.id)
    }

    func testPeerCloudDeleteOfLinkedNotebookRemovesFromMacAndNeverResurrectsAcrossSyncs() async throws {
        let mac = try fixture()
        let ipad = try fixture()
        let server = MemoryCouchS3()

        let book = try addBook("Screenplay 2nd Edition", to: mac)
        let keepTopic = Topic(title: "Screenplay, 2nd Edition", bookMD5List: [book.md5])
        let dupTopic = Topic(title: "Screenplay 2nd Edition", bookMD5List: [book.md5])
        try mac.db.insertTopic(keepTopic)
        try mac.db.insertTopic(dupTopic)
        try mac.db.insertCard(NoteCard(topicId: keepTopic.id, bookMD5: book.md5, title: "Original note", highlightText: "Keep"))
        try mac.db.insertCard(NoteCard(topicId: dupTopic.id, bookMD5: book.md5, title: "Duplicate note", highlightText: "Drop"))

        let bookID = CloudID.book(book)
        let keepID = CloudID(.notebook, keepTopic.id)
        let dupID = CloudID(.notebook, dupTopic.id)

        let macSync = try CloudSync(library: mac, transport: server)
        try await macSync.select(bookID)
        _ = try await macSync.sync()

        let ipadSync = try CloudSync(library: ipad, transport: server)
        try await ipadSync.select(bookID)
        let ipadInitial = try await ipadSync.sync()
        XCTAssertTrue(ipadInitial.verified.contains(keepID))
        XCTAssertTrue(ipadInitial.verified.contains(dupID))
        XCTAssertEqual(try ipad.db.allTopics().count, 2)

        // Delete the duplicate notebook locally and from cloud on iPad.
        try ipad.db.deleteTopic(id: dupTopic.id)
        let ipadAfterDelete = try await ipadSync.deleteFromCloud([dupID])
        XCTAssertNil(ipadAfterDelete.remote[dupID])
        XCTAssertEqual(ipadAfterDelete.remote[bookID]?.includes, [keepID])

        // Sync iPad so the parent document's updated include list is also published.
        _ = try await ipadSync.sync()

        // Mac sync #1 observes the tombstone, removes the clean duplicate locally,
        // excludes it from sync, and lists only one notebook under the document.
        let mac1 = try await macSync.sync()
        XCTAssertTrue(mac1.changed)
        XCTAssertTrue(mac1.refreshedNotebooks.contains(dupTopic.id))
        XCTAssertNil(mac1.remote[dupID])
        XCTAssertFalse(mac1.active.contains(dupID))
        XCTAssertEqual(try mac.db.allTopics().map(\.id), [keepTopic.id])
        XCTAssertEqual(mac1.all[bookID]?.includes, [keepID])
        let macRows = mac1.catalogRows(filter: 0, search: "")
        let macBookRow = try XCTUnwrap(macRows.first { $0.id == bookID })
        XCTAssertEqual(macBookRow.notebooks.map(\.id), [keepID])

        // Mac sync #2 and #3 must NEVER resurrect the deleted duplicate notebook back to CouchDB.
        let mac2 = try await macSync.sync()
        let mac3 = try await macSync.sync()
        XCTAssertNil(mac2.remote[dupID])
        XCTAssertNil(mac3.remote[dupID])
        XCTAssertFalse(mac3.active.contains(dupID))

        // iPad syncs again and must NOT see a resurrected standalone Cloud-only duplicate notebook.
        let ipadFinal = try await ipadSync.sync()
        XCTAssertNil(ipadFinal.remote[dupID])
        let ipadRows = ipadFinal.catalogRows(filter: 0, search: "")
        XCTAssertFalse(ipadRows.contains { $0.id == dupID })
        let ipadBookRow = try XCTUnwrap(ipadRows.first { $0.id == bookID })
        XCTAssertEqual(ipadBookRow.notebooks.map(\.id), [keepID])
    }

    func testPeerCloudDeletePreservesUnsyncedLocalEditsWithoutResurrection() async throws {
        let mac = try fixture()
        let ipad = try fixture()
        let server = MemoryCouchS3()

        let book = try addBook("Screenplay 2nd Edition", to: mac)
        let keepTopic = Topic(title: "Screenplay, 2nd Edition", bookMD5List: [book.md5])
        let dupTopic = Topic(title: "Screenplay 2nd Edition", bookMD5List: [book.md5])
        try mac.db.insertTopic(keepTopic)
        try mac.db.insertTopic(dupTopic)
        var dupCard = NoteCard(topicId: dupTopic.id, bookMD5: book.md5, title: "Draft note", highlightText: "Before")
        try mac.db.insertCard(dupCard)

        let bookID = CloudID.book(book)
        let keepID = CloudID(.notebook, keepTopic.id)
        let dupID = CloudID(.notebook, dupTopic.id)

        let macSync = try CloudSync(library: mac, transport: server)
        try await macSync.select(bookID)
        _ = try await macSync.sync()

        let ipadSync = try CloudSync(library: ipad, transport: server)
        try await ipadSync.select(bookID)
        _ = try await ipadSync.sync()

        // Make an unsynced local edit on Mac before iPad deletes dupTopic from cloud.
        dupCard.notesText = "Unsynced Mac thought"
        try mac.db.updateCard(dupCard)

        try ipad.db.deleteTopic(id: dupTopic.id)
        _ = try await ipadSync.deleteFromCloud([dupID])
        _ = try await ipadSync.sync()

        // Mac preserves its unsynced local notebook, but excludes it from sync and
        // never resurrects it back to CouchDB across repeated syncs.
        let mac1 = try await macSync.sync()
        let mac2 = try await macSync.sync()
        XCTAssertEqual(try mac.db.getCard(id: dupCard.id)?.notesText, "Unsynced Mac thought")
        XCTAssertFalse(mac1.active.contains(dupID))
        XCTAssertFalse(mac2.active.contains(dupID))
        XCTAssertNil(mac1.remote[dupID])
        XCTAssertNil(mac2.remote[dupID])
        XCTAssertEqual(mac2.local[bookID]?.includes, [keepID])

        let ipadFinal = try await ipadSync.sync()
        XCTAssertNil(ipadFinal.remote[dupID])
    }

    func testWholeBibFileSyncAcrossDevices() async throws {
        try await assertWholeBibFileSync(using: MemoryCloud())
    }

    func testWholeBibFileDeltaSyncAcrossDevices() async throws {
        try await assertWholeBibFileSync(using: MemoryCouchS3())
    }

    private func assertWholeBibFileSync(using server: any CloudDAV) async throws {
        let mac = try fixture()
        let ipad = try fixture()

        let refsURL = mac.storage.appendingPathComponent("refs.bib")
        let initial = """
        @book{alpha2020,
            title = {Alpha Book},
            author = {Alice},
            year = {2020}
        }
        """
        try initial.write(to: refsURL, atomically: true, encoding: .utf8)

        let bibID = CloudID.bibliographyFile("refs.bib")
        let macSync = try CloudSync(library: mac, transport: server)
        let ipadSync = try CloudSync(library: ipad, transport: server)

        try await macSync.select(bibID, file: refsURL)
        let macUp = try await macSync.sync()
        XCTAssertTrue(macUp.verified.contains(bibID))
        XCTAssertEqual(macUp.remote[bibID]?.title, "refs.bib")

        // iPad sees refs.bib in the cloud catalog as a single file item and downloads it.
        let ipadBefore = try await ipadSync.sync()
        XCTAssertEqual(ipadBefore.remote[bibID]?.title, "refs.bib")
        try await ipadSync.select(bibID)
        let ipadDown = try await ipadSync.sync()
        XCTAssertTrue(ipadDown.verified.contains(bibID))
        let ipadRefsURL = ipad.storage.appendingPathComponent("refs.bib")
        XCTAssertTrue(FileManager.default.fileExists(atPath: ipadRefsURL.path))
        XCTAssertTrue(ipadDown.refreshedBibliographies.contains(where: { $0.lastPathComponent == "refs.bib" }))
        let ipadLoaded = try BibTeXLibrary.load(ipadRefsURL)
        XCTAssertEqual(ipadLoaded.entries.first(where: { $0.key == "alpha2020" })?.title, "Alpha Book")

        // iPad appends a new entry to the same synced file; Mac receives it on sync.
        let updated = initial + "\n\n@book{beta2024,\n    title = {Beta Book},\n    author = {Bob},\n    year = {2024}\n}\n"
        try updated.write(to: ipadRefsURL, atomically: true, encoding: .utf8)
        _ = try await ipadSync.sync()

        let macDown = try await macSync.sync()
        XCTAssertTrue(macDown.refreshedBibliographies.contains(where: { $0.standardizedFileURL == refsURL.standardizedFileURL }))
        let macLoaded = try BibTeXLibrary.load(refsURL)
        XCTAssertEqual(macLoaded.entries.first(where: { $0.key == "beta2024" })?.title, "Beta Book")
    }

    func testWholeBibFileSyncsStudyLinksBothOrdersAndUpdates() async throws {
        try await assertWholeBibFileStudyLinks(using: MemoryCloud())
    }

    func testWholeBibFileDeltaSyncsStudyLinksBothOrdersAndUpdates() async throws {
        try await assertWholeBibFileStudyLinks(using: MemoryCouchS3())
    }

    private func assertWholeBibFileStudyLinks(using server: any CloudDAV) async throws {
        let mac = try fixture()
        let ipad = try fixture()

        let bookA = try addBook("Art of Strategy", to: mac)
        let topicA = Topic(title: bookA.title, bookMD5List: [bookA.md5])
        try mac.db.insertTopic(topicA)

        let bookB = try addBook("Thinking Fast and Slow", to: mac)
        let topicB = Topic(title: bookB.title, bookMD5List: [bookB.md5])
        try mac.db.insertTopic(topicB)

        let refsURL = mac.storage.appendingPathComponent("refs.bib")
        let bib = """
        @book{Dixit_2010_ArtOfStrategy,
            title = {Art of Strategy},
            author = {Avinash K. Dixit},
            year = {2010}
        }

        @book{Kahneman_2011_Thinking,
            title = {Thinking, Fast and Slow},
            author = {Daniel Kahneman},
            year = {2011}
        }
        """
        try bib.write(to: refsURL, atomically: true, encoding: .utf8)

        let bookAID = CloudID.book(bookA)
        let bookBID = CloudID.book(bookB)
        let bibID = CloudID.bibliographyFile("refs.bib")

        let macSync = try CloudSync(library: mac, transport: server)
        let ipadSync = try CloudSync(library: ipad, transport: server)

        // Sync bookA and bookB from Mac first, but download ONLY bookA on iPad.
        try await macSync.select(bookAID)
        try await macSync.select(bookBID)
        _ = try await macSync.sync()

        try await ipadSync.select(bookAID)
        _ = try await ipadSync.sync()

        // Create study links on Mac before uploading refs.bib (bookA is already on iPad, bookB is NOT).
        try mac.db.saveReferenceStudyLink(.init(topicID: topicA.id, bookMD5: bookA.md5),
                                          bibliography: refsURL, key: "Dixit_2010_ArtOfStrategy", pinned: true)
        try mac.db.saveReferenceStudyLink(.init(topicID: topicB.id, bookMD5: bookB.md5),
                                          bibliography: refsURL, key: "Kahneman_2011_Thinking", pinned: true)

        try await macSync.select(bibID, file: refsURL)
        _ = try await macSync.sync()

        // iPad syncs refs.bib -> bookA link is immediately present; missing bookB does not fail.
        _ = try await ipadSync.sync()
        try await ipadSync.select(bibID)
        _ = try await ipadSync.sync()
        let ipadRefsURL = ipad.storage.appendingPathComponent("refs.bib")
        let linkA = try ipad.db.referenceStudyLink(bibliography: ipadRefsURL, key: "Dixit_2010_ArtOfStrategy")
        XCTAssertEqual(linkA, .init(topicID: topicA.id, bookMD5: bookA.md5))
        let citationsA = try ipad.db.referenceStudyCitations(bookMD5: bookA.md5, topicID: topicA.id, includesNotebookLink: true)
        XCTAssertEqual(citationsA.map(\.key), ["Dixit_2010_ArtOfStrategy"])
        XCTAssertNil(try ipad.db.referenceStudyLink(bibliography: ipadRefsURL, key: "Kahneman_2011_Thinking"))

        // Steady-state re-sync on iPad must NOT delete Mac's link to bookB.
        _ = try await ipadSync.sync()
        _ = try await macSync.sync()
        XCTAssertEqual(try mac.db.referenceStudyLink(bibliography: refsURL, key: "Kahneman_2011_Thinking"),
                       .init(topicID: topicB.id, bookMD5: bookB.md5))

        // Downloading bookB later automatically reconciles its deferred study link from refs.bib.
        try await ipadSync.select(bookBID)
        _ = try await ipadSync.sync()
        XCTAssertEqual(try ipad.db.referenceStudyLink(bibliography: ipadRefsURL, key: "Kahneman_2011_Thinking"),
                       .init(topicID: topicB.id, bookMD5: bookB.md5))

        // Removing a link on Mac without touching refs.bib on disk propagates to iPad.
        try mac.db.removeReferenceStudyLink(bibliography: refsURL, key: "Dixit_2010_ArtOfStrategy")
        _ = try await macSync.sync()
        _ = try await ipadSync.sync()
        XCTAssertNil(try ipad.db.referenceStudyLink(bibliography: ipadRefsURL, key: "Dixit_2010_ArtOfStrategy"))
        XCTAssertEqual(try ipad.db.referenceStudyLink(bibliography: ipadRefsURL, key: "Kahneman_2011_Thinking"),
                       .init(topicID: topicB.id, bookMD5: bookB.md5))

        // Steady-state syncs on both devices must settle with zero changes (and cache bib stamps).
        let macQuiet = try await macSync.sync()
        let ipadQuiet = try await ipadSync.sync()
        XCTAssertFalse(macQuiet.changed)
        XCTAssertFalse(ipadQuiet.changed)
        XCTAssertTrue(macQuiet.verified.contains(bibID))
        XCTAssertTrue(ipadQuiet.verified.contains(bibID))

        // Removing the local .bib copy (e.g. stale iOS container path or expired Files grant)
        // must NOT throw bibfile-missing; it self-heals by re-downloading refs.bib and its links.
        try FileManager.default.removeItem(at: ipadRefsURL)
        let healed = try await ipadSync.sync()
        XCTAssertTrue(FileManager.default.fileExists(atPath: ipadRefsURL.path))
        XCTAssertTrue(healed.verified.contains(bibID))
        XCTAssertEqual(try ipad.db.referenceStudyLink(bibliography: ipadRefsURL, key: "Kahneman_2011_Thinking"),
                       .init(topicID: topicB.id, bookMD5: bookB.md5))
    }

    func testManagedBibPathAndStudyLinksSurviveContainerRelocation() async throws {
        let server = MemoryCouchS3()
        let mac = try fixture()
        let oldContainer = FileManager.default.temporaryDirectory.appendingPathComponent("mg-old-\(UUID().uuidString)")
        let newContainer = FileManager.default.temporaryDirectory.appendingPathComponent("mg-new-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: oldContainer, withIntermediateDirectories: true)
        addTeardownBlock {
            try? FileManager.default.removeItem(at: oldContainer)
            try? FileManager.default.removeItem(at: newContainer)
        }

        let book = try addBook("Container Shift Book", to: mac)
        let topic = Topic(title: book.title, bookMD5List: [book.md5])
        try mac.db.insertTopic(topic)
        let macRefs = mac.storage.appendingPathComponent("refs.bib")
        try "@book{shift2026, title={Shift Book}, year={2026}}\n".write(to: macRefs, atomically: true, encoding: .utf8)
        try mac.db.saveReferenceStudyLink(.init(topicID: topic.id, bookMD5: book.md5),
                                          bibliography: macRefs, key: "shift2026", pinned: true)

        let bookID = CloudID.book(book)
        let bibID = CloudID.bibliographyFile("refs.bib")
        let macSync = try CloudSync(library: mac, transport: server)
        try await macSync.select(bookID)
        try await macSync.select(bibID, file: macRefs)
        _ = try await macSync.sync()

        // iPad downloads into oldContainer/refs.bib and records managedReferences + study link.
        let ipadDB = try Database(inMemory: true)
        let ipadOldLib = CloudLibrary(db: ipadDB, storage: oldContainer, media: oldContainer.appendingPathComponent("images"))
        let ipadOldSync = try CloudSync(library: ipadOldLib, transport: server)
        try await ipadOldSync.select(bookID)
        try await ipadOldSync.select(bibID)
        _ = try await ipadOldSync.sync()

        let oldRefsURL = oldContainer.appendingPathComponent("refs.bib")
        XCTAssertEqual(try ipadDB.referenceStudyLink(bibliography: oldRefsURL, key: "shift2026"),
                       .init(topicID: topic.id, bookMD5: book.md5))

        // Unrelated existing refs.bib in another folder must NOT be touched during reconciliation.
        let otherDir = FileManager.default.temporaryDirectory.appendingPathComponent("mg-other-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: otherDir, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: otherDir) }
        let otherRefs = otherDir.appendingPathComponent("refs.bib")
        try "@book{other2026, title={Other}, year={2026}}\n".write(to: otherRefs, atomically: true, encoding: .utf8)
        try ipadDB.saveReferenceStudyLink(.init(topicID: topic.id, bookMD5: book.md5),
                                          bibliography: otherRefs, key: "other2026", pinned: true)

        // Simulate an iOS app container UUID shift by moving the entire storage folder.
        try FileManager.default.moveItem(at: oldContainer, to: newContainer)
        let newRefsURL = newContainer.appendingPathComponent("refs.bib")
        let ipadNewLib = CloudLibrary(db: ipadDB, storage: newContainer, media: newContainer.appendingPathComponent("images"))
        let ipadNewSync = try CloudSync(library: ipadNewLib, transport: server)
        let synced = try await ipadNewSync.sync()

        XCTAssertTrue(synced.verified.contains(bibID))
        XCTAssertEqual(try ipadDB.referenceStudyLink(bibliography: newRefsURL, key: "shift2026"),
                       .init(topicID: topic.id, bookMD5: book.md5))
        XCTAssertNil(try ipadDB.referenceStudyLink(bibliography: oldRefsURL, key: "shift2026"))
        XCTAssertEqual(try ipadDB.referenceStudyLink(bibliography: otherRefs, key: "other2026"),
                       .init(topicID: topic.id, bookMD5: book.md5))
    }
}
