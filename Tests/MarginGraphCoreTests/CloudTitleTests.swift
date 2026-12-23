import Automerge
import XCTest
@testable import MarginGraphCore

final class CloudTitleTests: XCTestCase {
    func testCloudRowsPreserveDistinctDocumentsAndFilteredNotebookActions() throws {
        let title = "球状闪电"
        let a = CloudEntry(id: .init(.notebook, UUID()), title: title)
        let b = CloudEntry(id: .init(.notebook, UUID()), title: title)
        let other = CloudEntry(id: .init(.notebook, UUID()), title: title)
        let empty = CloudEntry(id: .init(.notebook, UUID()), title: " (NULL) ")
        let blank = CloudEntry(id: .init(.notebook, UUID()), title: "")
        let book = CloudEntry(id: .init(.document, UUID()), title: title, includes: [a.id, b.id, b.id])
        let edition = CloudEntry(id: .init(.document, UUID()), title: title)
        let entries = [book, edition, a, b, other, empty, blank]
        var info = CloudOverview(remote: Dictionary(uniqueKeysWithValues: entries.map { ($0.id, $0) }))
        info.local[book.id] = CloudEntry(id: book.id, title: title)
        info.active = [a.id]
        let rows = info.catalogRows(filter: 0, search: "闪电")
        XCTAssertEqual(Set(rows.map(\.id)), [book.id, edition.id, other.id])
        XCTAssertEqual(rows.first { $0.id == book.id }?.notebooks.map(\.id), [a.id, b.id].sorted())
        XCTAssertEqual(info.catalogRows(filter: 1, search: "").map(\.id), [a.id])
        XCTAssertEqual(Set(info.catalogRows(filter: 2, search: title).map(\.id)), [a.id, b.id, other.id, edition.id])
        XCTAssertEqual(info.catalogRows(filter: 0, search: "Untitled Notebook").count, 2)
        XCTAssertNotEqual(empty.displayTitle, blank.displayTitle)
        XCTAssertEqual(info.remote[empty.id]?.title, " (NULL) ")
    }

    func testCatalogRowsGroupsSingleBookNotebookWithPunctuationDifferenceAndKeepsSharedNotebookTopLevel() {
        let book = CloudEntry(id: .init(.document, UUID()),
                              title: "Screenplay_ Writing the Picture 2nd Edition")
        let nb = CloudEntry(id: .init(.notebook, UUID()),
                            title: "Screenplay_ Writing the Picture, 2nd Edition")
        let shared = CloudEntry(id: .init(.notebook, UUID()), title: "Cross-Book Study")
        let book2 = CloudEntry(id: .init(.document, UUID()),
                               title: "Second Book", includes: [shared.id])
        var linkedBook = book
        linkedBook.includes = [nb.id, shared.id]
        let entries = [linkedBook, book2, nb, shared]
        let info = CloudOverview(remote: Dictionary(uniqueKeysWithValues: entries.map { ($0.id, $0) }))
        let rows = info.catalogRows(filter: 0, search: "")
        // Single-book notebook nests under its document even with comma difference;
        // multi-book notebook stays visible at top level.
        XCTAssertEqual(Set(rows.map(\.id)), [linkedBook.id, book2.id, shared.id])
        XCTAssertEqual(rows.first { $0.id == linkedBook.id }?.notebooks.map(\.id), [nb.id])
        XCTAssertTrue(rows.first { $0.id == book2.id }?.notebooks.isEmpty == true)
    }

    func testLegacyCardTitleReplacementsKeepOneWholeTitleAndBothRevisions() throws {
        let key = "card.\(UUID().uuidString).title"
        let original = "The questions must always be asked before reading"
        let replacements = ["The questions should be asked before reading",
                            "The questions need to be considered before reading"]
        let legacy = Automerge.Document()
        let text = try legacy.putObject(obj: .ROOT, key: key, ty: .Text)
        try legacy.updateText(obj: text, value: original)
        let base = try CloudRecord(legacy)
        let bytes = legacy.save()
        let unchanged = try CloudMerge(base: bytes, baseline: base, local: base, peers: [])
        XCTAssertFalse(unchanged.upload)
        XCTAssertEqual(try Automerge.Document(unchanged.bytes).get(obj: .ROOT, key: key), .Object(text, .Text))

        let edits = try replacements.map { title in
            var edit = base
            try edit.set(title, key)
            return try CloudMerge(base: bytes, baseline: base, local: edit, peers: []).bytes
        }
        let merged = try CloudMerge(base: bytes, baseline: base, local: base, peers: edits)
        let reversed = try CloudMerge(base: nil, baseline: nil, local: nil, peers: edits.reversed())
        let winner: String = try merged.record.read(key)
        XCTAssertTrue(replacements.contains(winner))
        XCTAssertEqual(merged.record, reversed.record)
        let doc = try Automerge.Document(merged.bytes)
        let expected = Set(try replacements.map { Value.Scalar(.Bytes(try CloudRecord.encode($0))) })
        XCTAssertEqual(try doc.getAll(obj: .ROOT, key: key), expected)

        // A subsequent save resolves the visible register but keeps both
        // versions in history, even when a stale peer reconnects.
        let restored = try CloudMerge(base: merged.bytes, baseline: merged.record, local: base, peers: edits)
        XCTAssertEqual(restored.record, base)
        let saved = try Automerge.Document(restored.bytes)
        let history = try saved.getHistory().flatMap { try saved.getAllAt(obj: .ROOT, key: key, heads: [$0]) }
        XCTAssertTrue(expected.isSubset(of: Set(history)))
    }

    func testNewCardTitleIsAtomicWhileNotesHighlightsAndNotebookTitlesMergeAsText() throws {
        let card = "card.\(UUID().uuidString)"
        let title = card + ".title"
        let texts = [card + ".notesText", card + ".highlightText", "topic.\(UUID().uuidString).title"]
        var original = CloudRecord()
        try original.set("First title", title)
        for key in texts { try original.set("one two three", key) }
        let first = try CloudMerge(base: nil, baseline: nil, local: original, peers: [])
        let doc = try Automerge.Document(first.bytes)
        XCTAssertEqual(try doc.get(obj: .ROOT, key: title), .Scalar(.Bytes(try CloudRecord.encode("First title"))))
        var left = original, right = original
        try left.set("Left title", title)
        try right.set("Right title", title)
        for key in texts {
            try left.set("ONE two three", key)
            try right.set("one two THREE", key)
        }
        let a = try CloudMerge(base: first.bytes, baseline: original, local: left, peers: [])
        let b = try CloudMerge(base: first.bytes, baseline: original, local: right, peers: [a.bytes])
        let back = try CloudMerge(base: a.bytes, baseline: left, local: left, peers: [b.bytes])
        XCTAssertEqual(back.record, b.record)
        XCTAssertTrue(["Left title", "Right title"].contains(try b.record.read(title)))
        for key in texts { XCTAssertEqual(try b.record.read(key), "ONE two THREE") }
    }
}
