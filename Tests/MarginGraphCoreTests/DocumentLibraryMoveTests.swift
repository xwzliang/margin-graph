import PDFKit
import XCTest
@testable import MarginGraphCore

final class DocumentLibraryMoveTests: XCTestCase {
    func testShelfDeletionPreservesUnselectedCardsAndFiles() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let db = try Database(inMemory: true)
        let first = try insertPDF(title: "One", hash: "scan-one-long", into: root, database: db)
        let second = try insertPDF(title: "Two", hash: "scan-two", into: root, database: db)
        let other = try insertPDF(title: "Other", hash: "scan-two-extra", into: root, database: db)
        let bytes = try Data(contentsOf: URL(fileURLWithPath: first.filePath))
        let shared = Topic(title: "Shared", bookMD5List: ["scan-one", other.md5], lastDocumentMD5: first.md5)
        let empty = Topic(title: "Single", bookMD5List: [second.md5])
        let independent = Topic(title: "Personal", bookMD5List: [second.md5])
        for topic in [shared, empty, independent] { try db.insertTopic(topic) }
        let parent = NoteCard(topicId: shared.id, bookMD5: "scan-one", title: "Selected")
        var retained = NoteCard(topicId: shared.id, bookMD5: other.md5, title: "Kept", groupNoteId: parent.id)
        retained.mindLinks = [parent.id]
        let ambiguous = NoteCard(topicId: shared.id, bookMD5: "scan", title: "Ambiguous legacy hash")
        let personal = NoteCard(topicId: independent.id, title: "Standalone")
        let owned = NoteCard(topicId: empty.id, bookMD5: second.md5, title: "Owned")
        for card in [parent, retained, ambiguous, personal, owned] { try db.insertCard(card) }
        try db.insertLink(CardLink(topicId: shared.id, sourceCardId: parent.id, targetCardId: retained.id))
        try db.insertReviewItem(ReviewItem(cardId: parent.id))
        try db.setBookmark(md5: first.md5, pageIndex: 0, isBookmarked: true)
        let deck = try db.createDeck(title: "Review")
        try db.addCardsToDeck(cardIds: [parent.id, retained.id], deckId: deck.id)

        try db.transaction { try DocumentLibraryMove.deleteShelfBooks([first, second], from: db) }
        XCTAssertEqual(try db.allDocuments().map(\.id), [other.id])
        XCTAssertEqual(try db.getTopic(id: shared.id)?.bookMD5List, [other.md5])
        XCTAssertNil(try db.getTopic(id: shared.id)?.lastDocumentMD5)
        XCTAssertNil(try db.getTopic(id: empty.id))
        XCTAssertEqual(try db.getTopic(id: independent.id)?.bookMD5List, [])
        XCTAssertNotNil(try db.getCard(id: personal.id))
        XCTAssertNotNil(try db.getCard(id: ambiguous.id))
        XCTAssertNil(try db.getCard(id: parent.id))
        let child = try XCTUnwrap(db.getCard(id: retained.id))
        XCTAssertNil(child.groupNoteId)
        XCTAssertTrue(child.mindLinks.isEmpty)
        XCTAssertTrue(try db.linksForTopic(id: shared.id).isEmpty)
        XCTAssertNil(try db.reviewItem(cardId: parent.id))
        XCTAssertEqual(try db.cardsForDeck(deckId: deck.id).map(\.id), [retained.id])
        XCTAssertTrue(try db.getBookmarks(for: first.md5).isEmpty)
        XCTAssertEqual(try Data(contentsOf: URL(fileURLWithPath: first.filePath)), bytes)
    }

    func testBatchMovesOnlyOwnedNotesAndKeepsSourceFilesRetired() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let sourceDirectory = root.appendingPathComponent("Source")
        let destination = root.appendingPathComponent("Destination")
        let source = try Database(inMemory: true)
        let target = try Database(inMemory: true)
        let first = try insertPDF(title: "First", hash: "first-extended", into: sourceDirectory, database: source)
        let second = try insertPDF(title: "Second", hash: "second", into: sourceDirectory, database: source)
        let other = try insertPDF(title: "Other", hash: "other", into: sourceDirectory, database: source)
        let shared = Topic(title: "Shared", bookMD5List: ["first", other.md5], lastDocumentMD5: first.md5)
        let exclusive = Topic(title: "Exclusive", bookMD5List: [second.md5])
        try source.insertTopic(shared)
        try source.insertTopic(exclusive)

        var retained = NoteCard(topicId: shared.id, bookMD5: other.md5, title: "Other excerpt")
        var parent = NoteCard(topicId: shared.id, bookMD5: "first", title: "Moved excerpt", groupNoteId: retained.id)
        let child = NoteCard(topicId: shared.id, bookMD5: first.md5, title: "Moved child", groupNoteId: parent.id)
        let unlinked = NoteCard(topicId: shared.id, title: "Notes for the shared notebook")
        let exclusiveNote = NoteCard(topicId: exclusive.id, title: "Notes for the single document")
        try target.saveReviewTags(["Important"], original: [:])
        let tagDeck = try XCTUnwrap(target.reviewTags().enabled["important"])
        parent.tags = ["Important"]
        parent.startPage = 1
        parent.mindLinks = [child.id, retained.id]
        retained.mindLinks = [parent.id]
        for card in [parent, child, retained, unlinked, exclusiveNote] { try source.insertCard(card) }
        let deck = try source.createDeck(title: "Shared review")
        try source.addCardsToDeck(cardIds: [parent.id, child.id, retained.id], deckId: deck.id)
        try source.recordDeckReview(id: deck.id)
        let savedExclusiveNote = try source.getCard(id: exclusiveNote.id)
        let internalLink = CardLink(topicId: shared.id, sourceCardId: parent.id, targetCardId: child.id, label: "Kept")
        let crossLink = CardLink(topicId: shared.id, sourceCardId: child.id, targetCardId: retained.id)
        try source.insertLink(internalLink)
        try source.insertLink(crossLink)
        try source.setBookmark(md5: first.md5, pageIndex: 0, isBookmarked: true)
        _ = try source.recordCardReview(id: parent.id, quality: 4)
        let review = try XCTUnwrap(source.reviewItem(cardId: parent.id))
        let bibliography = root.appendingPathComponent("References.bib")
        try source.saveReferenceStudyLink(.init(topicID: shared.id, bookMD5: first.md5), bibliography: bibliography, key: "moved")
        try source.saveReferenceStudyLink(.init(topicID: shared.id, bookMD5: other.md5), bibliography: bibliography, key: "kept")

        let bytes = try Data(contentsOf: URL(fileURLWithPath: first.filePath))
        let firstSidecar = URL(fileURLWithPath: first.filePath).appendingPathExtension("md5")
        try first.md5.write(to: firstSidecar, atomically: true, encoding: .utf8)
        let retainedPDFs = try DocumentLibraryMove.move(
            documentIDs: [first.id, second.id], from: source, to: target, into: destination,
            sourceFolders: [sourceDirectory]
        )

        XCTAssertTrue(retainedPDFs.isEmpty)
        XCTAssertFalse(FileManager.default.fileExists(atPath: first.filePath))
        XCTAssertFalse(FileManager.default.fileExists(atPath: second.filePath))
        XCTAssertFalse(FileManager.default.fileExists(atPath: firstSidecar.path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: other.filePath))
        XCTAssertEqual(try source.allDocuments().map(\.id), [other.id])
        XCTAssertEqual(try source.getTopic(id: shared.id)?.bookMD5List, [other.md5])
        XCTAssertNil(try source.getTopic(id: shared.id)?.lastDocumentMD5)
        XCTAssertEqual(Set(try source.cardsForTopic(id: shared.id).map(\.id)), [retained.id, unlinked.id])
        XCTAssertEqual(try source.getCard(id: retained.id)?.mindLinks, [])
        XCTAssertEqual(try source.linksForTopic(id: shared.id), [])
        XCTAssertNil(try source.getTopic(id: exclusive.id))
        XCTAssertNil(try source.reviewItem(cardId: parent.id))
        XCTAssertEqual(try source.getBookmarks(for: first.md5), [])

        XCTAssertEqual(try source.cardsForDeck(deckId: deck.id).map(\.id), [retained.id])
        XCTAssertEqual(Set(try target.cardsForDeck(deckId: deck.id).map(\.id)), [parent.id, child.id])
        XCTAssertEqual(try target.allDeckReviews()[deck.id], try source.allDeckReviews()[deck.id])
        let newDocument = try XCTUnwrap(target.getDocument(id: first.id))
        XCTAssertEqual(newDocument.lastPageOffsetY, first.lastPageOffsetY)
        XCTAssertNil(newDocument.folderId)
        XCTAssertNotEqual(newDocument.filePath, first.filePath)
        XCTAssertEqual(try Data(contentsOf: URL(fileURLWithPath: newDocument.filePath)), bytes)
        let newParent = try XCTUnwrap(target.getCard(id: parent.id))
        XCTAssertNil(newParent.groupNoteId)
        XCTAssertEqual(newParent.mindLinks, [child.id])
        XCTAssertEqual(newParent.bookMD5, first.md5)
        XCTAssertNotEqual(newParent.topicId, shared.id)
        XCTAssertEqual(try target.getCard(id: child.id)?.groupNoteId, parent.id)
        XCTAssertEqual(try target.linksForTopic(id: newParent.topicId).map(\.id), [internalLink.id])
        XCTAssertEqual(try target.getTopic(id: newParent.topicId)?.bookMD5List, [first.md5])
        XCTAssertEqual(try target.getCard(id: exclusiveNote.id), savedExclusiveNote)
        XCTAssertEqual(try target.getBookmarks(for: first.md5), [0])
        XCTAssertEqual(try target.reviewItem(cardId: parent.id), review)
        XCTAssertEqual(try target.reviewDeckMembers(tagDeck), [parent.id])
        XCTAssertEqual(try target.referenceStudyLink(bibliography: bibliography, key: "moved")?.topicID, newParent.topicId)
        XCTAssertNil(try target.referenceStudyLink(bibliography: bibliography, key: "kept"))
        XCTAssertNil(try source.referenceStudyLink(bibliography: bibliography, key: "moved"))
        XCTAssertNotNil(try source.referenceStudyLink(bibliography: bibliography, key: "kept"))

        try source.syncAvailableDocuments(libraryRoot: sourceDirectory)
        XCTAssertEqual(try source.allDocuments().map(\.id), [other.id])
        try target.syncAvailableDocuments(libraryRoot: destination)
        XCTAssertEqual(Set(try target.allDocuments().map(\.id)), [first.id, second.id])
    }

    func testConflictsAndSourceRemovalFailureLeaveBothCatalogsIntact() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let destination = root.appendingPathComponent("Destination")
        let source = try Database(inMemory: true)
        let target = try Database(inMemory: true)
        let first = try insertPDF(title: "First", hash: "first", into: root, database: source)
        let second = try insertPDF(title: "Second", hash: "second", into: root, database: source)
        let topic = Topic(title: "Notebook", bookMD5List: [first.md5])
        let note = NoteCard(topicId: topic.id, bookMD5: first.md5, title: "Excerpt")
        try source.insertTopic(topic)
        try source.insertCard(note)
        let savedNote = try source.getCard(id: note.id)
        try target.insertDocument(second)

        XCTAssertThrowsError(try DocumentLibraryMove.move(documentIDs: [first.id, second.id], from: source, to: target, into: destination, sourceFolders: [root]))
        XCTAssertEqual(try target.allDocuments(), [second])
        XCTAssertEqual(try source.getCard(id: note.id), savedNote)
        try target.deleteDocument(id: second.id)

        try source.execute("""
            CREATE TRIGGER reject_removal BEFORE DELETE ON documents
            BEGIN SELECT RAISE(ABORT, 'test failure'); END;
            """)
        XCTAssertThrowsError(try DocumentLibraryMove.move(documentIDs: [first.id, second.id], from: source, to: target, into: destination, sourceFolders: [root]))
        XCTAssertTrue(try target.allDocuments().isEmpty)
        XCTAssertTrue(try target.allTopics().isEmpty)
        XCTAssertEqual(Set(try source.allDocuments().map(\.id)), [first.id, second.id])
        XCTAssertEqual(try source.getCard(id: note.id), savedNote)
        XCTAssertTrue(FileManager.default.fileExists(atPath: first.filePath))
        XCTAssertTrue(FileManager.default.fileExists(atPath: second.filePath))
        let staged = destination.appendingPathComponent(DocumentLibraryMove.directoryName)
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: staged.path), [])
    }

    func testRetainsBackupAndPDFReferencedByAnotherLibrary() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let source = try Database(inMemory: true)
        let target = try Database(inMemory: true)
        let other = try Database(inMemory: true)
        let sourceFolder = root.appendingPathComponent("Source", isDirectory: true)
        let backupFolder = sourceFolder.appendingPathComponent("Archive.marginbackupall", isDirectory: true)
        let shared = try insertPDF(title: "Shared", hash: "shared", into: sourceFolder, database: source)
        let backup = try insertPDF(title: "Backup", hash: "backup", into: backupFolder, database: source)
        let outside = try insertPDF(title: "Outside", hash: "outside", into: root, database: source)

        // A third catalog's active revision depends on the shared PDF for Restore.
        let revised = try insertPDF(title: "Revision", hash: "revised", into: root, database: other)
        try other.withStatement("INSERT INTO pdf_replacement_history VALUES (?, ?)") { statement in
            other.bind(revised.filePath, to: 1, in: statement)
            other.bind(shared.filePath, to: 2, in: statement)
            try other.requireDone(statement)
        }
        let otherURL = root.appendingPathComponent("Other.sqlite")
        try other.withStatement("VACUUM INTO ?") { statement in
            other.bind(otherURL.path, to: 1, in: statement)
            try other.requireDone(statement)
        }
        let retained = try DocumentLibraryMove.move(
            documentIDs: [shared.id, backup.id, outside.id], from: source, to: target,
            into: root.appendingPathComponent("Target"), sourceFolders: [sourceFolder],
            otherLibraryDatabases: [otherURL]
        )

        XCTAssertEqual(Set(retained.map(\.title)), ["Shared", "Backup", "Outside"])
        XCTAssertTrue(try source.allDocuments().isEmpty)
        for document in [shared, backup, outside] {
            XCTAssertTrue(FileManager.default.fileExists(atPath: document.filePath))
            let moved = try XCTUnwrap(target.getDocument(id: document.id))
            XCTAssertTrue(FileManager.default.fileExists(atPath: moved.filePath))
            XCTAssertNotEqual(moved.filePath, document.filePath)
        }
    }

    private func insertPDF(title: String, hash: String, into directory: URL, database: Database) throws -> Document {
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let url = directory.appendingPathComponent(title).appendingPathExtension("pdf")
        var box = CGRect(x: 0, y: 0, width: 300, height: 400)
        let context = try XCTUnwrap(CGContext(url as CFURL, mediaBox: &box, nil))
        context.beginPDFPage(nil)
        context.endPDFPage()
        context.closePDF()
        let document = Document(id: Document.stableUUID(hash), title: title, filePath: url.path, md5: hash, totalPages: 1, lastPageOffsetY: 12)
        try database.insertDocument(document)
        return document
    }
}
