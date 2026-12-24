import Foundation
import PDFKit
import XCTest
@testable import MarginGraphCore

final class CloudCoverTests: XCTestCase {
    private var tempDir: URL!

    override func setUpWithError() throws {
        tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("MarginGraphCloudCoverTests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        if let tempDir {
            try? FileManager.default.removeItem(at: tempDir)
        }
    }

    func testCloudEntryCoverDigestBackwardsCompatibleAndPreserved() throws {
        let id = CloudID(.document, UUID())
        let legacyJSON = """
        {"id":{"kind":"document","uuid":"\(id.uuid.uuidString)"},"title":"Old Book","includes":[],"digest":"abc","generation":1}
        """
        let decoded = try JSONDecoder().decode(CloudEntry.self, from: Data(legacyJSON.utf8))
        XCTAssertNil(decoded.coverDigest)

        let digest = String(repeating: "a", count: 64)
        let olderWithCover = CloudEntry(id: id, title: "Old Book", digest: "abc", generation: 1, coverDigest: digest)
        let newerWithoutCover = CloudEntry(id: id, title: "Old Book", digest: "def", generation: 2, coverDigest: nil)
        let latest = CloudEntry.latest([olderWithCover, newerWithoutCover])
        XCTAssertEqual(latest?.generation, 2)
        XCTAssertEqual(latest?.coverDigest, digest)

        var overview = CloudOverview()
        overview.remote[id] = olderWithCover
        overview.local[id] = CloudEntry(id: id, title: "Old Book", digest: "xyz", generation: 2, coverDigest: nil)
        XCTAssertEqual(overview.all[id]?.coverDigest, digest)
    }

    func testCloudCoverStoreGeneratesAndCachesPDFThumbnail() throws {
        let pdfURL = tempDir.appendingPathComponent("sample.pdf")
        let pdf = PDFDocument()
        let page = PDFPage()
        pdf.insert(page, at: 0)
        XCTAssertTrue(pdf.write(to: pdfURL))

        let cacheDir = tempDir.appendingPathComponent("cache", isDirectory: true)
        let jpeg = try XCTUnwrap(CloudCoverStore.localCoverData(
            for: pdfURL,
            documentType: "pdf",
            cacheKey: "doc-sample",
            directory: cacheDir
        ))
        // JPEG magic bytes: FF D8
        XCTAssertGreaterThan(jpeg.count, 100)
        XCTAssertEqual(jpeg[0], 0xFF)
        XCTAssertEqual(jpeg[1], 0xD8)

        let cached = CloudCoverStore.load(key: "doc-sample", directory: cacheDir)
        XCTAssertEqual(cached, jpeg)
    }

    func testCloudCoverStoreMissingFileReturnsNil() {
        let missing = tempDir.appendingPathComponent("does-not-exist.pdf")
        XCTAssertNil(CloudCoverStore.generateThumbnailData(for: missing, documentType: "pdf"))
    }

    func testBackfillMissingCoversUploadsBlobAndPreservesDigestAndRetriesAfterTransientError() async throws {
        let pdfURL = tempDir.appendingPathComponent("book.pdf")
        let pdf = PDFDocument()
        pdf.insert(PDFPage(), at: 0)
        XCTAssertTrue(pdf.write(to: pdfURL))

        let db = try Database(inMemory: true)
        let md5 = "deadbeefcafebabe0123456789abcdef"
        let doc = Document(id: Document.stableUUID(md5), title: "Book", filePath: pdfURL.path, md5: md5, totalPages: 1)
        try db.insertDocument(doc)
        let cloudID = CloudID.book(doc)

        let transport = MockCoverDeltaTransport()
        let initialEntry = CloudEntry(
            id: cloudID,
            title: "Book",
            includes: [],
            digest: String(repeating: "1", count: 64),
            generation: 3,
            coverDigest: nil
        )
        let initialBytes = Data("automerge-bytes".utf8)
        await transport.seed(doc: CloudRemoteDoc(id: cloudID, rev: "1-abc", entry: initialEntry, automergeBytes: initialBytes))

        let storage = tempDir.appendingPathComponent("cloud-storage", isDirectory: true)
        try FileManager.default.createDirectory(at: storage, withIntermediateDirectories: true)
        let media = tempDir.appendingPathComponent("media", isDirectory: true)
        try FileManager.default.createDirectory(at: media, withIntermediateDirectories: true)

        // Seed subscriptions.json so CloudSync sees the already-synced remote document with no coverDigest.
        let entryJSON = String(data: try CloudRecord.encode(initialEntry), encoding: .utf8)!
        let idJSON = String(data: try CloudRecord.encode(cloudID), encoding: .utf8)!
        let subJSON = """
        {"writer":"\(UUID().uuidString)","selected":[],"excluded":[],"downloaded":[],"verified":[],"references":[],"remote":[\(idJSON),\(entryJSON)]}
        """
        try Data(subJSON.utf8).write(to: storage.appendingPathComponent("subscriptions.json"))

        let library = CloudLibrary(db: db, storage: storage, media: media, readImage: { _ in nil })
        let sync = try CloudSync(library: library, transport: transport)

        // First attempt fails transiently — MUST NOT poison attemptedCoverBackfills!
        await transport.setFailPut(true)
        let firstResult = await sync.backfillMissingCovers()
        XCTAssertNil(firstResult)

        // Second attempt succeeds and uploads both S3 blob and updated CouchDB doc.
        await transport.setFailPut(false)
        let secondResult = await sync.backfillMissingCovers()
        let updated: CloudEntry = try XCTUnwrap(secondResult?.remote[cloudID])
        let coverDigest: String = try XCTUnwrap(updated.coverDigest)
        XCTAssertEqual(updated.digest, initialEntry.digest)
        XCTAssertEqual(updated.generation, 4)
        let fetchedDoc = try await transport.getDoc(cloudID)
        let savedDoc = try XCTUnwrap(fetchedDoc)
        XCTAssertEqual(savedDoc.automergeBytes, initialBytes)
        let blob = try await transport.get("mg1-" + coverDigest)
        XCTAssertEqual(blob.cloudDigest, coverDigest)
        XCTAssertEqual(blob[0], 0xFF)
        XCTAssertEqual(blob[1], 0xD8)
    }
}

private actor MockCoverDeltaTransport: DeltaCloudTransport {
    private var docs: [CloudID: CloudRemoteDoc] = [:]
    private var blobs: [String: Data] = [:]
    private var failPut = false

    func seed(doc: CloudRemoteDoc) { docs[doc.id] = doc }
    func setFailPut(_ flag: Bool) { failPut = flag }

    func listSpaces() async throws -> CloudSpaceDirectory { CloudSpaceDirectory() }
    func createSpace(_ name: String) async throws {}
    func list() async throws -> Set<String> { Set(blobs.keys) }
    func get(_ key: String) async throws -> Data {
        guard let d = blobs[key] else { throw CloudError.http(404) }
        return d
    }
    func put(_ data: Data, at key: String) async throws {
        if failPut { throw CloudError.http(500) }
        blobs[key] = data
    }
    func fetchChanges(since seq: String?) async throws -> CloudDeltaBatch {
        CloudDeltaBatch(docs: [:], lastSeq: seq ?? "0", isFullSnapshot: false)
    }
    func waitForChanges(since seq: String, timeoutSeconds: Int) async throws -> Bool { false }
    func getDoc(_ id: CloudID) async throws -> CloudRemoteDoc? { docs[id] }
    func putDoc(_ id: CloudID, entry: CloudEntry, automergeBytes: Data?, rev: String?) async throws -> String {
        if failPut { throw CloudError.http(500) }
        let newRev = "2-def"
        docs[id] = CloudRemoteDoc(id: id, rev: newRev, entry: entry, automergeBytes: automergeBytes)
        return newRev
    }
    func deleteDoc(_ id: CloudID, entry: CloudEntry, rev: String?) async throws -> String {
        var t = entry
        t.deleted = true
        return try await putDoc(id, entry: t, automergeBytes: nil, rev: rev)
    }
    func assetExists(_ digest: String) async throws -> Bool { blobs["mg1-" + digest] != nil }
    func verifyDigest(_ digest: String, at key: String) async throws -> Bool { blobs[key]?.cloudDigest == digest }
}
