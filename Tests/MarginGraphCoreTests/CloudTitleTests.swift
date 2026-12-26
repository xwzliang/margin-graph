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

    func testCatalogRowsNestsMultiDocumentNotebookUnderUniqueNormalizedTitleMatch() {
        let nb = CloudEntry(
            id: .init(.notebook, UUID()),
            title: "Screenplay_ Writing the Picture, 2nd Edition -- by Robin U_ Russin and William Missouri Downs"
        )
        let primary = CloudEntry(
            id: .init(.document, UUID()),
            title: "Screenplay_ Writing the Picture 2nd Edition -- by Robin U_ Russin and William Missouri Downs",
            includes: [nb.id]
        )
        let ref1 = CloudEntry(id: .init(.document, UUID()), title: "The Art of Character", includes: [nb.id])
        let ref2 = CloudEntry(id: .init(.document, UUID()), title: "The Art of Plotting", includes: [nb.id])
        let entries = [primary, ref1, ref2, nb]
        let info = CloudOverview(remote: Dictionary(uniqueKeysWithValues: entries.map { ($0.id, $0) }))
        let rows = info.catalogRows(filter: 0, search: "")
        // Even though three documents include the notebook, its normalized title
        // uniquely matches the primary Screenplay document, so it nests there.
        XCTAssertEqual(Set(rows.map(\.id)), [primary.id, ref1.id, ref2.id])
        XCTAssertEqual(rows.first { $0.id == primary.id }?.notebooks.map(\.id), [nb.id])
        XCTAssertTrue(rows.first { $0.id == ref1.id }?.notebooks.isEmpty == true)
        XCTAssertTrue(rows.first { $0.id == ref2.id }?.notebooks.isEmpty == true)

        // When filtered down to only the primary document + notebook (e.g. synced subset),
        // the notebook still nests under its matching primary document.
        var syncedSubset = info
        syncedSubset.active = [primary.id, nb.id]
        let syncedRows = syncedSubset.catalogRows(filter: 1, search: "")
        XCTAssertEqual(syncedRows.map(\.id), [primary.id])
        XCTAssertEqual(syncedRows.first?.notebooks.map(\.id), [nb.id])
    }

    func testCatalogRowsDisplaysFoldersRecursivelyAndSupportsFiltersSearchAndPartialLocalState() {
        let nbInFolder = CloudEntry(id: .init(.notebook, UUID()), title: "Lecture 1 Notes")
        let sharedNB = CloudEntry(id: .init(.notebook, UUID()), title: "Shared Cross-Folder Notes")
        let doc1 = CloudEntry(id: .init(.document, UUID()), title: "Lecture 1", includes: [nbInFolder.id, sharedNB.id])
        let doc2 = CloudEntry(id: .init(.document, UUID()), title: "Lecture 2")
        let nestedDoc = CloudEntry(id: .init(.document, UUID()), title: "Deep Dive")
        let rootDoc = CloudEntry(id: .init(.document, UUID()), title: "Standalone Book", includes: [sharedNB.id], uploadedAt: 100)
        let subFolder = CloudEntry(id: .init(.folder, UUID()), title: "Week 1", includes: [nestedDoc.id])
        let betaFolder = CloudEntry(id: .init(.folder, UUID()), title: "Beta Course", includes: [subFolder.id, doc1.id, doc2.id])
        let alphaFolder = CloudEntry(id: .init(.folder, UUID()), title: "Alpha Empty")

        let remoteEntries = [alphaFolder, betaFolder, subFolder, doc1, doc2, nestedDoc, rootDoc, nbInFolder, sharedNB]
        var info = CloudOverview(remote: Dictionary(uniqueKeysWithValues: remoteEntries.map { ($0.id, $0) }))
        // Simulate partial local download: Beta Course exists locally with only doc1 inside it,
        // and nbInFolder is cloud-only while doc1 is local and syncing.
        info.local[betaFolder.id] = CloudEntry(id: betaFolder.id, title: betaFolder.title, includes: [doc1.id])
        info.local[doc1.id] = CloudEntry(id: doc1.id, title: doc1.title, includes: [])
        info.active = [doc1.id]
        info.verified = [doc1.id]

        // Default sort is Date (newest first); folders participate in sorting via their
        // newest descendant's date, so rootDoc (100) precedes undated folders.
        let rootRows = info.catalogRows(filter: 0, search: "")
        XCTAssertEqual(rootRows.map(\.id), [rootDoc.id, alphaFolder.id, betaFolder.id, sharedNB.id])

        // Name sort mixes folders and items alphabetically (A→Z / Z→A).
        XCTAssertEqual(info.catalogRows(filter: 0, search: "", sort: .name, ascending: true).map(\.id),
                       [alphaFolder.id, betaFolder.id, sharedNB.id, rootDoc.id])
        XCTAssertEqual(info.catalogRows(filter: 0, search: "", sort: .name, ascending: false).map(\.id),
                       [rootDoc.id, sharedNB.id, betaFolder.id, alphaFolder.id])

        // Kind sort groups folders first, then documents, then notebooks.
        XCTAssertEqual(info.catalogRows(filter: 0, search: "", sort: .kind, ascending: true).map(\.id),
                       [alphaFolder.id, betaFolder.id, rootDoc.id, sharedNB.id])

        // Folder summary merges remote + local includes and counts recursive leaf items.
        let betaSummary = info.folderSummary(for: betaFolder.id)
        XCTAssertEqual(betaSummary, CloudFolderSummary(directCount: 3, totalItems: 3, activeItems: 1, localItems: 1, verifiedItems: 1))

        // Drilling into Beta Course shows direct items sorted by Name (subfolder mixed in),
        // with single-owner notebooks grouped under their document; sharedNB stays un-nested.
        let betaByName = info.catalogRows(filter: 0, search: "", folder: betaFolder.id, sort: .name, ascending: true)
        XCTAssertEqual(betaByName.map(\.id), [doc1.id, doc2.id, sharedNB.id, subFolder.id])
        XCTAssertEqual(betaByName.first { $0.id == doc1.id }?.notebooks.map(\.id), [nbInFolder.id])
        let betaByKind = info.catalogRows(filter: 0, search: "", folder: betaFolder.id, sort: .kind, ascending: true)
        XCTAssertEqual(betaByKind.map(\.id), [subFolder.id, doc1.id, doc2.id, sharedNB.id])

        // Breadcrumbs traverse nested folders from root to current folder.
        XCTAssertEqual(info.folderBreadcrumbs(for: subFolder.id).map(\.id), [betaFolder.id, subFolder.id])

        // Syncing tab surfaces Beta Course because doc1 inside it is active.
        XCTAssertEqual(info.catalogRows(filter: 1, search: "").map(\.id), [betaFolder.id])
        XCTAssertEqual(info.catalogRows(filter: 1, search: "", folder: betaFolder.id).map(\.id), [doc1.id])

        // Cloud Only tab surfaces Beta Course even though Beta Course row exists locally,
        // and drilling into Beta Course keeps nbInFolder (and sharedNB) reachable even though doc1 is local.
        XCTAssertEqual(Set(info.catalogRows(filter: 2, search: "").map(\.id)),
                       [alphaFolder.id, betaFolder.id, rootDoc.id, sharedNB.id])
        let cloudOnlyInsideBeta = info.catalogRows(filter: 2, search: "", folder: betaFolder.id)
        XCTAssertEqual(Set(cloudOnlyInsideBeta.map(\.id)), [subFolder.id, doc2.id, nbInFolder.id, sharedNB.id])

        // Root search finds nested items inside folders; folder search scopes to that folder.
        XCTAssertEqual(info.catalogRows(filter: 0, search: "Deep Dive").map(\.id), [nestedDoc.id])
        XCTAssertEqual(info.catalogRows(filter: 0, search: "Standalone", folder: betaFolder.id).map(\.id), [])
        XCTAssertEqual(info.catalogRows(filter: 0, search: "Deep Dive", folder: betaFolder.id).map(\.id), [nestedDoc.id])
    }

    func testCatalogRowsHandlesFolderCyclesSafely() {
        let aID = CloudID(.folder, UUID())
        let bID = CloudID(.folder, UUID())
        let doc = CloudEntry(id: .init(.document, UUID()), title: "Doc")
        let a = CloudEntry(id: aID, title: "A", includes: [bID, doc.id])
        let b = CloudEntry(id: bID, title: "B", includes: [aID])
        let info = CloudOverview(remote: [aID: a, bID: b, doc.id: doc])

        let rootRows = info.catalogRows(filter: 0, search: "")
        XCTAssertEqual(Set(rootRows.map(\.id)), [aID, bID])
        XCTAssertEqual(info.folderSummary(for: aID).totalItems, 1)
        XCTAssertEqual(info.folderBreadcrumbs(for: aID).count, 2)
    }

    func testCatalogRowsSortsFoldersByEffectiveDateKindAndStatus() {
        let newestChild = CloudEntry(id: .init(.document, UUID()), title: "Newest Child", uploadedAt: 500)
        let subFolder = CloudEntry(id: .init(.folder, UUID()), title: "Nested", includes: [newestChild.id])
        let activeFolder = CloudEntry(id: .init(.folder, UUID()), title: "Zebra Active Folder", includes: [subFolder.id])
        let oldDoc = CloudEntry(id: .init(.document, UUID()), title: "Alpha Old Doc", uploadedAt: 100)
        let localDoc = CloudEntry(id: .init(.document, UUID()), title: "Beta Local Doc")
        let cloudDoc = CloudEntry(id: .init(.document, UUID()), title: "Gamma Cloud Doc")

        var info = CloudOverview(remote: Dictionary(uniqueKeysWithValues: [
            newestChild, subFolder, activeFolder, oldDoc, localDoc, cloudDoc
        ].map { ($0.id, $0) }))
        info.local[localDoc.id] = localDoc
        info.active = [activeFolder.id, newestChild.id]
        info.verified = [activeFolder.id, newestChild.id]

        // Date (newest first): folder inherits 500 from nested grandchild, beating oldDoc (100); undated items stay last.
        XCTAssertEqual(info.catalogRows(filter: 0, search: "", sort: .date, ascending: false).map(\.id),
                       [activeFolder.id, oldDoc.id, localDoc.id, cloudDoc.id])
        // Date (oldest first): oldDoc (100) beats folder (500); undated items still stay last.
        XCTAssertEqual(info.catalogRows(filter: 0, search: "", sort: .date, ascending: true).map(\.id),
                       [oldDoc.id, activeFolder.id, localDoc.id, cloudDoc.id])

        // Status (Synced → On device → Cloud only): folder participates via its verified state.
        XCTAssertEqual(info.catalogRows(filter: 0, search: "", sort: .status, ascending: true).map(\.id),
                       [activeFolder.id, localDoc.id, oldDoc.id, cloudDoc.id])
        XCTAssertEqual(info.catalogRows(filter: 0, search: "", sort: .status, ascending: false).map(\.id),
                       [oldDoc.id, cloudDoc.id, localDoc.id, activeFolder.id])

        // Kind descending puts documents before folders.
        XCTAssertEqual(info.catalogRows(filter: 0, search: "", sort: .kind, ascending: false).map(\.id),
                       [oldDoc.id, localDoc.id, cloudDoc.id, activeFolder.id])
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
