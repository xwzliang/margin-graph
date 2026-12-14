import Foundation
import SQLite3
import SwiftUI
import XCTest
@testable import MarginGraphCore

final class ReferenceWorkflowTests: XCTestCase {
    @MainActor
    func testLiteratureNoteChoiceFitsDesktopSheetAndLimitsLongTitles() throws {
        func height(for title: String) throws -> CGFloat {
            let entry = try BibTeXLibrary.entry("@book{reading, title={\(title)}}")
            let choice = LiteratureNoteChoice(entry: entry, cancel: { XCTFail("Unexpected dismissal") }) { _ in
                XCTFail("Opening the prompt should not create a note")
            }
            let host = NSHostingView(rootView: choice.frame(width: 470))
            return host.fittingSize.height
        }
        let short = try height(for: "Field notes")
        XCTAssertEqual(short, 120, accuracy: 1)
        let long = try height(for: String(repeating: "Field notes on reading ", count: 20))
        XCTAssertGreaterThan(long, short)
        XCTAssertLessThanOrEqual(long, short + 18)
    }

    func testReferenceCountFollowsFilteredListSize() {
        XCTAssertEqual(ReferenceLayout.countLabel(0), "0 references")
        XCTAssertEqual(ReferenceLayout.countLabel(1), "1 reference")
        XCTAssertEqual(ReferenceLayout.countLabel(2), "2 references")
    }

    func testBibTeXUpdatesOnlyTargetAndDetectsExternalEdits() throws {
        let folder = try tempDirectory()
        defer { try? FileManager.default.removeItem(at: folder) }
        let file = folder.appendingPathComponent("refs.bib")
        let prefix = """
            % Ebib database; preserve the entire header.
            @String{press = "Book Press"}
            @preamble{"prefix"}
            @Comment{This is not an entry. @book{ignored, title={x}}}

            """
        let original = #"""
            @book(Snyder_2005_SaveTheCat,
              title = "{Save the Cat!}: The \"Last\" Book" # " on Screenwriting",
              file = {/old/path/Title @ work.pdf},
              publisher = press,
              year = 2005,
              isbn = 9781932907001
            )
            """#
        let other = "@movie{Film, title={Movie}, file={/old/video/folder}}"
        let text = (prefix + "\n" + original + "\n\n" + other + "\n").replacingOccurrences(of: "\n", with: "\r\n")
        try text.write(to: file, atomically: true, encoding: .utf8)
        let library = try BibTeXLibrary.load(file)
        XCTAssertEqual(library.entries.map(\.key), ["Snyder_2005_SaveTheCat", "Film"])
        let selected = try XCTUnwrap(library.entries.first)
        XCTAssertEqual(selected.fields["publisher"], "Book Press")
        XCTAssertTrue(selected.fields["title"]?.hasSuffix(" on Screenwriting") == true)
        let edited = try BibTeXLibrary.entry("@book{Snyder_2005_SaveTheCat, title={Save the Cat!}}")
        try BibTeXLibrary.save(edited, replacing: selected, in: file)
        XCTAssertEqual(try String(contentsOf: file, encoding: .utf8),
                       text.replacingOccurrences(of: selected.source, with: edited.source))
        XCTAssertThrowsError(try BibTeXLibrary.delete(selected, from: file))
        XCTAssertThrowsError(try BibTeXLibrary.save(edited, in: file))
        try BibTeXLibrary.delete(edited, from: file)
        XCTAssertEqual(try BibTeXLibrary.load(file).entries.map(\.key), ["Film"])
        try BibTeXLibrary.save(edited, in: file)
        XCTAssertEqual(try BibTeXLibrary.load(file).entries.map(\.key), ["Film", edited.key])
    }

    func testISBNResolutionChecksTheCatalogBeforeLookup() async throws {
        let existing = try BibTeXLibrary.entry("@book{Notes, title={Notes}, isbn={0-14-032872-6}}")
        func unexpectedLookup(_ number: String) async throws -> ReferenceMetadata {
            XCTFail("Unexpected catalog request for \(number)")
            throw ISBNLookup.LookupError.unavailable
        }
        let local = try await ISBNLookup.resolve("9780140328721", in: [existing], lookup: unexpectedLookup)
        XCTAssertEqual(local, existing)
        do {
            _ = try await ISBNLookup.resolve("9780140328722", in: [existing], lookup: unexpectedLookup)
            XCTFail("Invalid checksum accepted")
        } catch ISBNLookup.LookupError.invalidISBN {}

        // A different edition with the same title needs its own draft and key.
        let draft = try await ISBNLookup.resolve("1-932907-00-9", in: [existing]) { number in
            XCTAssertEqual(number, "9781932907001")
            return ReferenceMetadata(fields: ["title": "Notes", "isbn": number])
        }
        XCTAssertEqual(draft.key, "Notes_2")
        XCTAssertEqual(draft.fields["isbn"], "9781932907001")
    }

    func testPDFTextResolutionAndISBNLookupPayload() throws {
        XCTAssertEqual(ISBN.canonical("0-14-032872-6"), "9780140328721")
        XCTAssertNil(ISBN.canonical("9780140328722"))
        XCTAssertEqual(ISBN.candidates(in: "ISBN-13: 978‑1‑932907‑00‑1"), ["9781932907001"])
        let localText = """
            Title: An Article
            Author: Jane O’Neil
            Journal: Example Journal
            DOI: 10.1234/ex.2020
            Copyright © 2020
            Published by Example Press
            """
        let local = ReferenceMetadata.fromPDFText(localText, frontMatter: localText, title: nil, author: nil,
                                                  fallback: "Opaque file name", path: "/tmp/article.pdf")
        XCTAssertEqual(local.type, "article")
        XCTAssertEqual(local.fields["title"], "An Article")
        XCTAssertEqual(local.fields["author"], "Jane O’Neil")
        XCTAssertEqual(local.fields["year"], "2020")
        XCTAssertEqual(local.fields["publisher"], "Example Press")
        XCTAssertEqual(local.fields["doi"], "10.1234/ex.2020")
        XCTAssertNil(local.fields["isbn"])

        let payload = Data("""
            {"ISBN:9780140328721":{"title":"Matilda","authors":[{"name":"Roald Dahl"}],
              "publishers":[{"name":"Puffin"}],"publish_date":"March 7, 1996"}}
            """.utf8)
        let book = try ISBNLookup.decode(payload, key: "ISBN:9780140328721", isbn: "9780140328721")
        let entry = try book.entry(avoiding: ["Dahl_1996_Matilda"])
        XCTAssertEqual(entry.key, "Dahl_1996_Matilda_2")
        XCTAssertEqual(entry.fields["author"], "Roald Dahl")
        XCTAssertEqual(ReferenceMetadata.match(ReferenceMetadata(fields: ["isbn": "0140328726"]),
                                               in: [entry])?.key, entry.key)
    }

    func testExistingEbibNoteIsReusedWithoutOverwritingEmacsEdits() throws {
        let folder = try tempDirectory()
        defer { try? FileManager.default.removeItem(at: folder) }
        let file = folder.appendingPathComponent("old-capture.org")
        let entry = try BibTeXLibrary.entry("@book{Snyder_2005_SaveTheCat, title={Save the Cat!}}")
        let topic = Topic(title: "Notebook")
        let first = NoteCard(topicId: topic.id, title: "Existing parent", tags: ["Important"])
        let sibling = NoteCard(topicId: topic.id, title: "New sibling", createdAt: Date(timeIntervalSince1970: 0))
        let child = NoteCard(topicId: topic.id, title: "New child", groupNoteId: first.id)
        let existing = """
            :PROPERTIES:
            :ID:       \(UUID().uuidString.lowercased())
            :ROAM_REFS: cite:&Snyder_2005_SaveTheCat
            :END:
            #+title: Save the Cat!
            #+filetags: :Snyder_2005_SaveTheCat:book:literature:

            * Save the Cat!
            Hand-edited introduction.

            ** Existing parent (renamed in Emacs) :my_tag:
            :PROPERTIES:
            :ID: \(first.id.uuidString.lowercased())
            :END:
            Hand-edited body.
            """
        try existing.write(to: file, atomically: true, encoding: .utf8)
        let generated = OrgExporter.export(topic: topic, cards: [sibling, first, child], reference: entry)
        let result = try OrgLiteratureLibrary.write(generated, reference: entry, filename: "new.org", directory: folder)
        XCTAssertEqual(result.lastPathComponent, file.lastPathComponent)
        XCTAssertFalse(FileManager.default.fileExists(atPath: folder.appendingPathComponent("new.org").path))
        let saved = try String(contentsOf: result, encoding: .utf8)
        XCTAssertTrue(saved.hasPrefix(existing.replacingOccurrences(of: ":my_tag:", with: ":my_tag:Important:")))
        let headlines = saved.split(separator: "\n").filter { $0.hasPrefix("*") }.map(String.init)
        XCTAssertEqual(headlines, ["* Save the Cat!", "** Existing parent (renamed in Emacs) :my_tag:Important:", "*** New child", "** New sibling"])
        _ = try OrgLiteratureLibrary.write(generated, reference: entry, filename: "new.org", directory: folder)
        XCTAssertEqual(try String(contentsOf: result, encoding: .utf8), saved)
    }

    func testExternalPackagePDFRelocationRepairsExistingOrgPathWithSpaces() throws {
        let folder = try tempDirectory()
        defer { try? FileManager.default.removeItem(at: folder) }
        let legacy = folder.appendingPathComponent("Application Support/MarginGraph/Documents", isDirectory: true)
        let managed = folder.appendingPathComponent("External Library/ImportedDocuments", isDirectory: true)
        try FileManager.default.createDirectory(at: legacy, withIntermediateDirectories: true)
        let source = legacy.appendingPathComponent("Example Book.pdf")
        let data = Data("pdf bytes".utf8)
        try data.write(to: source)
        let db = try Database(inMemory: true)
        let document = Document(title: "Example Book", filePath: source.path, md5: "book", totalPages: 2)
        try db.insertDocument(document)
        XCTAssertEqual(try db.relocateLegacyPackageDocument(document, from: legacy, into: managed).filePath, source.path)
        try db.withStatement("INSERT INTO imported_packages VALUES('book', '[]', X'', X'')") { statement in
            try db.requireDone(statement)
        }

        let relocated = try db.relocateLegacyPackageDocument(document, from: legacy, into: managed)
        XCTAssertEqual(relocated.id, document.id)
        XCTAssertEqual(try db.getDocument(id: document.id)?.filePath, relocated.filePath)
        XCTAssertTrue(relocated.filePath.hasPrefix(managed.resolvingSymlinksInPath().path + "/"))
        XCTAssertEqual(try Data(contentsOf: URL(fileURLWithPath: relocated.filePath)), data)
        XCTAssertEqual(try Data(contentsOf: source), data)
        XCTAssertEqual(try db.relocateLegacyPackageDocument(document, from: legacy, into: managed).filePath, relocated.filePath)

        let topic = Topic(title: "Notebook", bookMD5List: [document.md5])
        let card = NoteCard(topicId: topic.id, bookMD5: document.md5, title: "Card", notesText: "Original comment")
        let original = OrgExporter.export(topic: topic, cards: [card], documents: [document])
        let existing = original.replacingOccurrences(of: "Original comment", with: "Edited in Emacs")
        let incoming = OrgExporter.export(topic: topic, cards: [card], documents: [relocated])
        let repaired = OrgLiteratureLibrary.merge(existing: existing, generated: incoming,
                                                   replacementDocumentPaths: [source.standardizedFileURL.path: relocated.filePath])
        XCTAssertEqual(repaired, existing.replacingOccurrences(of: source.path, with: relocated.filePath))
        let manual = existing.replacingOccurrences(of: source.path, with: "/Other Library/Other Book.pdf")
        XCTAssertEqual(OrgLiteratureLibrary.merge(existing: manual, generated: incoming,
                                                  replacementDocumentPaths: [source.standardizedFileURL.path: relocated.filePath]), manual)
    }

    func testReexportRestoresMissingTagCommentAndKeepsEmacsEdits() throws {
        let topic = Topic(title: "Notebook")
        let old = NoteCard(topicId: topic.id, title: "Card", highlightText: "Excerpt", tags: ["Important"])
        let child = NoteCard(topicId: topic.id, title: "Child", groupNoteId: old.id)
        let existing = OrgExporter.export(topic: topic, cards: [old])
        var updated = old
        updated.notesText = "#Important"
        let generated = OrgExporter.export(topic: topic, cards: [updated, child])

        let edited = existing.replacingOccurrences(of: "Excerpt", with: "Edited in Emacs")
        let saved = OrgLiteratureLibrary.merge(existing: edited, generated: generated)
        XCTAssertTrue(saved.contains("** Card :Important:"))
        XCTAssertTrue(saved.contains(":IS_MERGED: true"))
        XCTAssertTrue(saved.contains("Edited in Emacs\n\n#Important\n\n*** Child"))
        XCTAssertEqual(OrgLiteratureLibrary.merge(existing: saved, generated: generated), saved)
        XCTAssertEqual(OrgLiteratureLibrary.merge(existing: generated, generated: generated), generated)
    }

    func testNewBookAndVideoUseTheEbibCaptureHeaders() throws {
        let folder = try tempDirectory()
        defer { try? FileManager.default.removeItem(at: folder) }
        let entry = try BibTeXLibrary.entry("@movie{Film_2024, title={Film}, file={/books/Film}}")
        let topic = Topic(title: "Notebook")
        let org = OrgExporter.export(topic: topic, cards: [], reference: entry)
        XCTAssertTrue(org.contains(":ROAM_REFS: cite:&Film_2024\n"))
        XCTAssertTrue(org.contains("#+filetags: :Film_2024:video:literature:\n\n* Film"))
        XCTAssertTrue(org.contains(":MPV_VIDEO_DIRECTORY: /books/Film"))
        let result = try OrgLiteratureLibrary.write(org, reference: entry, filename: "film.org", directory: folder)
        XCTAssertEqual(try String(contentsOf: result, encoding: .utf8), org)
    }

    private func tempDirectory() throws -> URL {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }
}
