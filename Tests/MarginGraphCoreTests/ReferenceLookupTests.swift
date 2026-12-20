import XCTest
@testable import MarginGraphCore

final class ReferenceLookupTests: XCTestCase {
    func testDOIProducesValidatedDraftAndAvoidsExistingKeys() async throws {
        let lookup = ReferenceLookup { request in
            let url = try XCTUnwrap(request.url)
            XCTAssertEqual(url.absoluteString, "https://api.crossref.org/works/10.1000/xyz")
            let body = #"{"message":{"title":["<i>Learning</i> Systems"],"DOI":"10.1000/XYZ","author":[{"family":"Lin","given":"Yu"},{"name":"Example Lab"}],"published":{"date-parts":[[2024,1]]},"container-title":["Science"],"volume":"1","issue":"2","page":"11-16"}}"#
            return (Data(body.utf8), HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil)!)
        }
        let old = try BibTeXLibrary.entry("@book{Lin_2024_LearningSystems,title={Elsewhere}}")
        let entry = try await lookup.resolve(" https://doi.org/10.1000/xyz ", in: [old])
        XCTAssertEqual(entry.key, "Lin_2024_LearningSystems_2")
        XCTAssertEqual(entry.title, "Learning Systems")
        XCTAssertEqual(entry.author, "Lin, Yu and Example Lab")
        XCTAssertEqual(entry.year, "2024")
        XCTAssertEqual(entry.fields["pages"], "11-16")
        XCTAssertEqual(try BibTeXEntryDraft(entry).entry(), entry)
    }

    func testArxivAtomAndOpenLibrary() async throws {
        let lookup = ReferenceLookup { request in
            let url = try XCTUnwrap(request.url)
            let body: String
            if url.host == "export.arxiv.org" {
                XCTAssertEqual(url.query, "id_list=2301.00412")
                body = """
                <feed xmlns="http://www.w3.org/2005/Atom"><title>Query result</title>
                <entry><id>http://arxiv.org/abs/2301.00412v2</id><title>Graph
                Theory &amp; AI</title><author><name>张三</name></author><author><name>Y. Li</name></author>
                <published>2023-01-12T00:00:00Z</published></entry></feed>
                """
            } else {
                XCTAssertEqual(url.host, "openlibrary.org")
                XCTAssertTrue(url.query?.contains("9780140328721") == true)
                body = #"{"ISBN:9780140328721":{"title":"Example","authors":[{"name":"Author"}],"publish_date":"May 2010"}}"#
            }
            return (Data(body.utf8), HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil)!)
        }
        let paper = try await lookup.resolve("arXiv:2301.00412", in: [])
        XCTAssertEqual(paper.title, "Graph Theory & AI")
        XCTAssertEqual(paper.author, "张三 and Y. Li")
        XCTAssertEqual(paper.fields["eprint"], "2301.00412")
        XCTAssertEqual(paper.year, "2023")
        let book = try await lookup.resolve("ISBN: 0-14-032872-6", in: [])
        XCTAssertEqual(book.fields["isbn"], "9780140328721")
        XCTAssertEqual(book.year, "2010")
        XCTAssertEqual(try ReferenceLookup.Identifier("https://arxiv.org/pdf/hep-th/9901001v2.pdf"), .arxiv("hep-th/9901001v2"))
    }

    func testLookupNeverSendsLocalOrInvalidIdentifiers() async throws {
        let lookup = ReferenceLookup { _ in XCTFail("Unexpected network request"); throw CancellationError() }
        let local = try BibTeXLibrary.entry("@misc{a,doi={10.1234/AB},eprint={2001.0001v2},isbn={0-14-032872-6}}")
        for term in ["doi:10.1234/ab", "2001.0001", "9780140328721"] {
            let result = try await lookup.resolve(term, in: [local])
            XCTAssertEqual(result, local)
        }
        for term in ["", "10.12/", "10.1234/../x", "2000.9999", "123", "https://example.org/abs/2001.0001", "10.1234/AB"] {
            do {
                _ = try await lookup.resolve(term, in: [local, local])
                XCTFail(term)
            } catch { XCTAssertFalse(error is CancellationError) }
        }
    }

    func testRejectedResponsesAndUnrelatedRecords() async throws {
        for (id, status, body) in [("10.1000/x", 429, ""), ("10.1000/x", 404, ""),
                                   ("10.1000/x", 200, #"{"message":{"title":["ABC"],"DOI":"10.1000/y"}}"#),
                                   ("2401.1234", 200, "<feed><entry><title>Wrong</title></entry></feed>"),
                                   ("2401.1234", 200, "<feed><entry>")] {
            let lookup = ReferenceLookup { request in
                (Data(body.utf8), HTTPURLResponse(url: request.url!, statusCode: status, httpVersion: nil, headerFields: nil)!)
            }
            do { _ = try await lookup.resolve(id, in: []); XCTFail(id) } catch {}
        }
    }

    func testCitationStylesPreserveSourceAndFormatNames() throws {
        let entry = try BibTeXLibrary.entry("@article{math,title={Linear Algebra},author={Li, Mei and Bo Wu},year={2020},journal={Methods},volume={9},number={1},pages={4--9},doi={10.1234/ab}}")
        XCTAssertEqual(CitationFormat.bibtex.text(for: entry), entry.source)
        XCTAssertEqual(CitationFormat.org.text(for: entry), "[cite:@math]")
        XCTAssertEqual(CitationFormat.pandoc.text(for: entry), "[@math]")
        XCTAssertEqual(CitationFormat.apa.text(for: entry), "Li, M., & Wu, B. (2020). Linear Algebra. Methods, 9(1), 4–9. https://doi.org/10.1234/ab")
        XCTAssertEqual(CitationFormat.chicago.text(for: entry), "Li, Mei and Bo Wu. “Linear Algebra.” Methods 9, no. 1 (2020): 4–9. https://doi.org/10.1234/ab")
        XCTAssertEqual(CitationFormat.ieee.text(for: entry), "[1] M. Li and B. Wu, “Linear Algebra,” Methods, vol. 9, no. 1, pp. 4–9, 2020, doi: 10.1234/ab.")
        let untitled = try BibTeXLibrary.entry("@book{x,title={数学}}")
        XCTAssertEqual(CitationFormat.apa.text(for: untitled), "数学. (n.d.).")
    }

    func testBidirectionalSuggestionsAreLocalAndNeverOverwriteLinks() async throws {
        let db = try Database(inMemory: true)
        let file = URL(fileURLWithPath: "/tmp/example.bib")
        let entry = try BibTeXLibrary.entry("@book{key,title={Statistical Learning Theory},author={Bó Wu},year={2021}}")
        let other = try BibTeXLibrary.entry("@book{old,title={Statistical Learning Theory},year={1980}}")
        let names = ["Wu_2021_Statistical_Learning_Theory", "Statistical Learning Theory", "Learning", "Statistical Learning Theory Video"]
        let docs = names.enumerated().map { i, name in
            Document(title: name, filePath: "/offline/\(i)", md5: "book\(i)", totalPages: 10,
                     documentType: i == 3 ? "video" : "pdf")
        }
        for doc in docs { try db.insertDocument(doc) }
        let pdfs = try await db.suggestedPDFs(for: entry, bibliography: file)
        XCTAssertEqual(pdfs.map(\.id), docs.prefix(2).map(\.id))
        let catalog = [other, entry].map { Database.SuggestedReference(bibliography: file, entry: $0) }
        let matches = try await db.suggestedReferences(for: docs[0], in: catalog)
        XCTAssertEqual(matches.map(\.entry.key), ["key", "old"])
        XCTAssertTrue(try db.allTopics().isEmpty)
        try db.linkSuggestedPDF(docs[0], bibliography: file, key: "key")
        XCTAssertThrowsError(try db.linkSuggestedPDF(docs[1], bibliography: file, key: "key"))
        XCTAssertThrowsError(try db.linkSuggestedPDF(docs[0], bibliography: file, key: "old"))
        let topic = try XCTUnwrap(db.allTopics().first)
        XCTAssertEqual(try db.referenceStudyLink(bibliography: file, key: "key")?.topicID, topic.id)
        let excluded = try await db.suggestedPDFs(for: entry, bibliography: file)
        XCTAssertTrue(excluded.isEmpty)
        let remaining = try await db.suggestedReferences(for: docs[1], in: catalog)
        XCTAssertEqual(remaining.map(\.entry.key), ["old"])
        XCTAssertThrowsError(try db.linkSuggestedPDF(docs[1], bibliography: file, key: "old", topicID: topic.id))
        try db.addDocument(to: topic.id, md5: docs[1].md5)
        try db.linkSuggestedPDF(docs[1], bibliography: file, key: "old", topicID: topic.id)
        XCTAssertEqual(try db.allTopics().count, 1)
    }
}
