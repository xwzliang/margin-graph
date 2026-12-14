import Foundation
import SwiftUI
import XCTest
@testable import MarginGraphCore

final class ReferenceStudyLinkTests: XCTestCase {
    private let bibliography = URL(fileURLWithPath: "/sample/refs.bib")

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
}
