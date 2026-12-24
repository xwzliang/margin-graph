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
}
