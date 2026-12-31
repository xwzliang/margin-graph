import Foundation
import SwiftUI
import XCTest
@testable import MarginGraphCore

final class ReferenceStudyLinkTests: XCTestCase {
    private let bibliography = URL(fileURLWithPath: "/sample/refs.bib")

    func testDedicatedBookBeatsLargerGroupAndPreservesExplicitSelectionAfterMigration() throws {
        let db = try Database(inMemory: true)
        let entry = try BibTeXLibrary.entry("@book{study,title={Field notes},file={notes.pdf}}")
        let book = Document(title: "Field notes", filePath: "/local/notes.pdf", md5: "first", totalPages: 1)
        let other = Document(title: "Other", filePath: "/local/other.pdf", md5: "second", totalPages: 1)
        let single = Topic(title: "Field notes", bookMD5List: [book.md5])
        let alternate = Topic(title: "Earlier notebook", bookMD5List: [book.md5])
        let group = Topic(title: "Other", bookMD5List: [other.md5, book.md5])
        let topics = [group, alternate, single]
        for document in [book, other] { try db.insertDocument(document) }
        for topic in topics { try db.insertTopic(topic) }
        for topic in [single, group, group, group] {
            try db.insertCard(NoteCard(topicId: topic.id, bookMD5: book.md5, title: "Excerpt"))
        }
        func resolve() throws -> ReferenceStudyTarget {
            try db.resolveStudyTarget(for: entry, bibliography: bibliography, topics: topics,
                                      documents: [book, other], readablePDF: { _ in true },
                                      canOpenAttachment: { _ in false })
        }
        XCTAssertEqual(try resolve().topic?.id, single.id)
        let old = ReferenceStudyLink(topicID: group.id, bookMD5: book.md5)
        try db.saveReferenceStudyLink(old, bibliography: bibliography, key: entry.key)
        try db.execute("ALTER TABLE reference_study_links DROP COLUMN pinned; PRAGMA user_version=30")
        try db.initializeSchema()
        XCTAssertEqual(try resolve().topic?.id, single.id)
        XCTAssertEqual(try db.referenceStudyLink(bibliography: bibliography, key: entry.key), old)
        try db.chooseStudyNotebook(group.id, bibliography: bibliography, key: entry.key)
        XCTAssertEqual(try resolve().topic?.id, group.id)
        XCTAssertEqual(try resolve().document?.id, book.id)
        try db.chooseStudyNotebook(nil, bibliography: bibliography, key: entry.key)
        try db.removeDocument(from: single.id, md5: book.md5)
        XCTAssertEqual(try resolve().topic?.id, alternate.id)
        try db.removeDocument(from: alternate.id, md5: book.md5)
        XCTAssertEqual(try resolve().topic?.id, group.id)
    }

    func testLiveBookInMixedNotebookOutranksRepeatedImportedSnapshots() throws {
        let db = try Database(inMemory: true)
        let book = Document(title: "Field notes", filePath: "/local/notes.pdf", md5: "first", totalPages: 1)
        let other = Document(title: "Other", filePath: "/local/other.pdf", md5: "second", totalPages: 1)
        let group = Topic(title: "Other", bookMD5List: [other.md5, book.md5])
        let date = Date(timeIntervalSince1970: 100)
        let copies = (0..<2).map { index in
            let key = "BACKUP$\(group.id)$2025-12-21-12-30-0\(index)"
            return Topic(id: Document.stableUUID(key), title: book.title, bookMD5List: [book.md5],
                         createdAt: date, marginNoteBackupID: key)
        }
        for topic in copies + [group] { try db.insertTopic(topic) }
        for document in [book, other] { try db.insertDocument(document) }
        let child = NoteCard(topicId: group.id, bookMD5: book.md5, title: "Current")
        let unrelated = NoteCard(topicId: group.id, bookMD5: other.md5, title: "Other")
        let root = NoteCard(topicId: group.id, bookMD5: book.md5, title: book.title,
                            mindPos: CGPoint(x: 10000, y: 10000), mindLinks: [child.id])
        for card in [root, child, unrelated] { try db.insertCard(card) }
        let entry = try BibTeXLibrary.entry("@book{study,title={Field notes},file={notes.pdf}}")
        try db.saveReferenceStudyLink(.init(topicID: group.id, bookMD5: book.md5),
                                      bibliography: bibliography, key: entry.key, pinned: false)
        func resolve() throws -> ReferenceStudyTarget {
            try db.resolveStudyTarget(for: entry, bibliography: bibliography, topics: db.allTopics(),
                                      documents: [book, other], readablePDF: { _ in true }, canOpenAttachment: { _ in false })
        }
        let target = try resolve()
        XCTAssertTrue(target.bookOnly)
        XCTAssertEqual(target.title, book.title)
        XCTAssertEqual(target.topic?.id, group.id)
        // A second document can be unavailable locally while its cards are synced.
        let partial = try db.resolveStudyTarget(for: entry, bibliography: bibliography, topics: db.allTopics(),
            documents: [book], readablePDF: { _ in true }, canOpenAttachment: { _ in false })
        XCTAssertTrue(partial.bookOnly)
        XCTAssertEqual(try db.documentsForTopic(group, catalog: [book]).count, 1)
        XCTAssertEqual(NoteCard.forBook(book.md5, in: [child, unrelated]), [child])
        XCTAssertEqual(try db.cardsForTopic(id: group.id).count, 3)
        // The first open converts the raw mind links into parent IDs.
        _ = try db.notebookGraph(id: group.id)
        XCTAssertTrue(try resolve().bookOnly)
        XCTAssertEqual(try resolve().topic?.id, group.id)
        try db.chooseStudyNotebook(group.id, bibliography: bibliography, key: entry.key)
        XCTAssertFalse(try resolve().bookOnly)
        XCTAssertEqual(try resolve().title, group.title)
    }

    func testPrimaryActionPrefersTheExistingDocumentThenTheAttachmentThenTheMap() {
        let pdf = URL(fileURLWithPath: "/sample/reading.pdf")
        var target = ReferenceStudyTarget()
        XCTAssertNil(target.primaryAction)
        target.topic = Topic(title: "Notes")
        XCTAssertEqual(target.primaryAction, .openMap)
        target.attachment = pdf
        XCTAssertEqual(target.primaryAction, .addPDF(pdf))
        target.document = Document(title: "Reading", filePath: pdf.path, md5: "book", totalPages: 2)
        XCTAssertEqual(target.primaryAction, .openDocument)
    }

    @MainActor
    func testReferenceNotebookPickerFitsMacPanelWithAndWithoutSavedLink() {
        let topic = Topic(title: "Field notes")
        for canReset in [false, true] {
            let picker = ReferenceNotebookPicker(topics: [topic], cardCounts: [topic.id: 3],
                                                 selectedID: topic.id, canReset: canReset) { _ in
                XCTFail("Opening the picker should leave the link unchanged")
            }
            let host = NSHostingView(rootView: picker)
            XCTAssertEqual(host.fittingSize, CGSize(width: 480, height: 420))
        }
    }

    func testAttachmentsPreserveExistingFieldsAndAreIdempotent() throws {
        let source = "@book(Key,\r\n  title = \"A Study\",\r\n  publisher = press,\r\n  file = \"old.pdf; notes.txt\"\r\n)"
        let pdf = URL(fileURLWithPath: "/new/A {Study}; revision.PDF")
        let entry = try BibTeXLibrary.entry(source)
        let updated = try BibTeXLibrary.attachingPDF(pdf, to: entry, bibliography: bibliography)
        XCTAssertEqual(updated.source, source.replacingOccurrences(of: "\"old.pdf; notes.txt\"",
            with: "{old.pdf; notes.txt; \(pdf.absoluteString.replacingOccurrences(of: ";", with: "%3B"))}"))
        XCTAssertEqual(updated.key, entry.key)
        XCTAssertTrue(ReferenceStudyMatcher.pdfAttachments(for: updated, bibliography: bibliography).contains(pdf))
        XCTAssertEqual(try BibTeXLibrary.attachingPDF(pdf, to: updated, bibliography: bibliography), updated)
    }

    func testAddingMissingFileFieldPreservesCRLFAndHandlesBareEntry() throws {
        let source = "@book{Key,\r\n  title={A Study}\r\n}"
        let file = URL(fileURLWithPath: "/new/A {Study}.pdf")
        let entry = try BibTeXLibrary.entry(source)
        let updated = try BibTeXLibrary.attachingPDF(file, to: entry, bibliography: bibliography)
        XCTAssertEqual(updated.source, "@book{Key,\r\n    file = {/new/A \\{Study\\}.pdf},\r\n  title={A Study}\r\n}")
        XCTAssertEqual(ReferenceStudyMatcher.pdfAttachments(for: updated, bibliography: bibliography), [file])
        let bare = try BibTeXLibrary.entry("@book{Key}")
        let attached = try BibTeXLibrary.attachingPDF(file, to: bare, bibliography: bibliography)
        XCTAssertEqual(attached.key, "Key")
        XCTAssertEqual(ReferenceStudyMatcher.pdfAttachments(for: attached, bibliography: bibliography), [file])
    }

    func testLegacyAttachmentAndTitleMatchingDisambiguatePDFs() throws {
        let entry = try BibTeXLibrary.entry("""
            @book{Key, title = {A Short Story About the Moon and Stars}, file = {/old/The Moon.pdf; notes.txt}}
            """)
        let title = Document(title: "A Short Story About the Moon and Stars -- Author", filePath: "/books/other.pdf",
                             md5: "title", totalPages: 10)
        let moved = Document(title: "Alternate title", filePath: "/books/The Moon.pdf", md5: "moved", totalPages: 10)
        let exact = Document(title: "Exact", filePath: "/old/The Moon.pdf", md5: "exact", totalPages: 10)
        let attachments = ReferenceStudyMatcher.pdfAttachments(for: entry, bibliography: bibliography)
        XCTAssertEqual(ReferenceStudyMatcher.document(for: entry, attachments: attachments,
                                                       in: [title, moved, exact], isReadable: { _ in true }), exact)
        XCTAssertEqual(ReferenceStudyMatcher.document(for: entry, attachments: attachments,
                                                       in: [title, moved, exact], isReadable: { $0 != exact.filePath }), moved)
        XCTAssertEqual(ReferenceStudyMatcher.document(for: entry, attachments: [],
                                                       in: [title, moved], isReadable: { _ in true }), title)
        var duplicate = title
        duplicate.id = UUID()
        duplicate.filePath = "/other/duplicate.pdf"
        XCTAssertNil(ReferenceStudyMatcher.document(for: entry, attachments: [], in: [title, duplicate],
                                                    isReadable: { _ in true }))
    }

    func testLinksAreScopedToBibliographyAndSurviveTopicUpdates() throws {
        let database = try Database(inMemory: true)
        var topic = Topic(title: "Notebook")
        try database.insertTopic(topic)
        let other = URL(fileURLWithPath: "/sample/story.bib")
        let key = "Key"
        let link = ReferenceStudyLink(topicID: topic.id, bookMD5: "pdf")
        try database.saveReferenceStudyLink(link, bibliography: bibliography, key: key)
        XCTAssertNil(try database.referenceStudyLink(bibliography: other, key: key))
        topic.title = "Renamed"
        try database.insertTopic(topic)
        XCTAssertEqual(try database.referenceStudyLink(bibliography: bibliography, key: key), link)
        try database.saveReferenceStudyLink(link, bibliography: other, key: key)
        try database.removeReferenceStudyLink(bibliography: bibliography, key: key)
        XCTAssertNil(try database.referenceStudyLink(bibliography: bibliography, key: key))
        XCTAssertEqual(try database.referenceStudyLink(bibliography: other, key: key), link)
        try database.deleteTopic(id: topic.id)
        XCTAssertNil(try database.referenceStudyLink(bibliography: other, key: key))
    }

    func testDocumentCitationsExcludeOtherBooksAndAmbiguousNotebookLinks() throws {
        let database = try Database(inMemory: true)
        let activeTopic = Topic(title: "Active Notebook")
        let otherTopic = Topic(title: "Other Notebook")
        try database.insertTopic(activeTopic)
        try database.insertTopic(otherTopic)

        let otherBibliography = URL(fileURLWithPath: "/sample/abibliography.bib")
        let shortHash = String(repeating: "a", count: 32)
        let bookHash = shortHash + String(repeating: "b", count: 32)
        try database.saveReferenceStudyLink(ReferenceStudyLink(topicID: activeTopic.id, bookMD5: shortHash),
                                            bibliography: bibliography, key: "SameKey")
        try database.saveReferenceStudyLink(ReferenceStudyLink(topicID: otherTopic.id, bookMD5: bookHash),
                                            bibliography: otherBibliography, key: "SameKey")
        try database.saveReferenceStudyLink(ReferenceStudyLink(topicID: activeTopic.id, bookMD5: "other-book"),
                                            bibliography: bibliography, key: "WrongDocument")
        try database.saveReferenceStudyLink(ReferenceStudyLink(topicID: activeTopic.id),
                                            bibliography: bibliography, key: "NotebookOnly")
        try database.saveReferenceStudyLink(ReferenceStudyLink(topicID: otherTopic.id),
                                            bibliography: otherBibliography, key: "OtherNotebookOnly")

        let direct = try database.referenceStudyCitations(bookMD5: bookHash, topicID: activeTopic.id, includesNotebookLink: false)
        XCTAssertEqual(direct.map(\.key), ["SameKey", "SameKey"])
        XCTAssertEqual(direct.map(\.bibliography), [bibliography, otherBibliography])
        let singleDocument = try database.referenceStudyCitations(bookMD5: bookHash, topicID: activeTopic.id, includesNotebookLink: true)
        XCTAssertEqual(singleDocument.map(\.key), ["SameKey", "SameKey", "NotebookOnly"])
        XCTAssertTrue(try database.referenceStudyCitations(bookMD5: "unlinked", topicID: activeTopic.id,
                                                           includesNotebookLink: false).isEmpty)
    }
}

extension ReferenceStudyLinkTests {
    func testManualChoiceOverridesAutomaticMatchAndResetRestoresIt() throws {
        let db = try Database(inMemory: true)
        let entry = try BibTeXLibrary.entry("@book{study,title={Field notes},file={notes.pdf}}")
        let first = Document(title: "Field notes", filePath: "/local/notes.pdf", md5: "first", totalPages: 1)
        let second = Document(title: "Other", filePath: "/local/other.pdf", md5: "second", totalPages: 1)
        let automatic = Topic(title: "Field notes", bookMD5List: [first.md5])
        let manual = Topic(title: "Other", bookMD5List: [second.md5, first.md5])
        for book in [first, second] { try db.insertDocument(book) }
        for topic in [automatic, manual] { try db.insertTopic(topic) }
        func resolve() throws -> ReferenceStudyTarget {
            try db.resolveStudyTarget(for: entry, bibliography: bibliography, topics: [automatic, manual],
                                      documents: [first, second], readablePDF: { _ in true },
                                      canOpenAttachment: { $0.path == "/sample/notes.pdf" })
        }
        XCTAssertEqual(try resolve().attachment?.path, "/sample/notes.pdf")
        XCTAssertEqual(try resolve().document?.id, first.id)
        try db.saveReferenceStudyLink(.init(topicID: manual.id, bookMD5: second.md5),
                                      bibliography: bibliography, key: entry.key)
        try db.chooseStudyNotebook(manual.id, bibliography: bibliography, key: entry.key)
        XCTAssertThrowsError(try db.chooseStudyNotebook(UUID(), bibliography: bibliography, key: entry.key))
        XCTAssertEqual(try resolve().document?.id, second.id)
        try db.chooseStudyNotebook(automatic.id, bibliography: bibliography, key: entry.key)
        XCTAssertTrue(try resolve().isSaved)
        XCTAssertEqual(try resolve().topic?.id, automatic.id)
        XCTAssertEqual(try resolve().document?.id, first.id)
        try db.chooseStudyNotebook(nil, bibliography: bibliography, key: entry.key)
        XCTAssertFalse(try resolve().isSaved)
        XCTAssertEqual(try resolve().document?.id, first.id)
    }

    func testFindEntryFastPathAndCacheInvalidation() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("mg-bib-fast-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let file = dir.appendingPathComponent("refs.bib")

        var entries: [String] = []
        for i in 0..<1000 {
            entries.append("""
            @book{key\(i),
                title = {Sample Volume \(i)},
                author = {Author \(i)},
                year = {\(1900 + (i % 120))},
                abstract = {Some moderately long abstract text describing concepts and references for item \(i).}
            }
            """)
        }
        try entries.joined(separator: "\n\n").write(to: file, atomically: true, encoding: .utf8)
        BibTeXLibrary.invalidateCache(for: file)

        let t0 = CFAbsoluteTimeGetCurrent()
        let found = try BibTeXLibrary.findEntry(key: "key999", in: file)
        let elapsedMs = (CFAbsoluteTimeGetCurrent() - t0) * 1000.0
        XCTAssertEqual(found?.key, "key999")
        XCTAssertEqual(found?.title, "Sample Volume 999")
        XCTAssertLessThan(elapsedMs, 50.0, "Targeted single-entry lookup should be fast even on 1000 entries")
        print(String(format: "⚡️ BibTeX findEntry(1000 entries) elapsed: %.2f ms", elapsedMs))

        // Update via save and confirm cache invalidation returns new title
        var updatedSource = try XCTUnwrap(found?.source)
        updatedSource = updatedSource.replacingOccurrences(of: "Sample Volume 999", with: "Updated Volume 999")
        let updated = try BibTeXLibrary.entry(updatedSource)
        try BibTeXLibrary.save(updated, replacing: found, in: file)
        XCTAssertEqual(try BibTeXLibrary.findEntry(key: "key999", in: file)?.title, "Updated Volume 999")

        // Delete and confirm lookup returns nil
        try BibTeXLibrary.delete(updated, from: file)
        XCTAssertNil(try BibTeXLibrary.findEntry(key: "key999", in: file))
    }

    func testSuggestedReferencesUnlinkedSpeedOn1000Entries() async throws {
        let db = try Database(inMemory: true)
        let bibURL = URL(fileURLWithPath: "/tmp/refs-unlinked-bench.bib")
        let catalog = (0..<1000).map { i in
            let entry = BibTeXEntry(
                key: "item\(i)",
                type: "book",
                fields: [
                    "title": i == 777 ? "The Art of Strategy" : "Unrelated Monograph Volume \(i)",
                    "author": "Author \(i)",
                    "year": "\(1950 + (i % 70))"
                ],
                source: "@book{item\(i), title={...}}"
            )
            return Database.SuggestedReference(bibliography: bibURL, entry: entry)
        }
        let doc = Document(
            id: UUID(),
            title: "The Art of Strategy (2010)",
            filePath: "/tmp/The Art of Strategy.pdf",
            md5: "abc123def456",
            totalPages: 100,
            documentType: "pdf"
        )
        let t0 = CFAbsoluteTimeGetCurrent()
        let matches = try await db.suggestedReferences(for: doc, in: catalog)
        let elapsedMs = (CFAbsoluteTimeGetCurrent() - t0) * 1000.0
        XCTAssertEqual(matches.first?.entry.key, "item777")
        XCTAssertLessThan(elapsedMs, 100.0, "Unlinked ranking over 1000 entries should stay fast")
        print(String(format: "⚡️ suggestedReferences(1000 entries) elapsed: %.2f ms", elapsedMs))
    }
}
