import XCTest
@testable import MarginGraphCore

final class EPUBPublicationTests: XCTestCase {
    private let root = URL.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    private var book: URL { root.appendingPathComponent("Book") }

    private func write(_ name: String, _ text: String) throws {
        let url = book.appendingPathComponent(name)
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(text.utf8).write(to: url)
    }

    override func setUpWithError() throws {
        try write("META-INF/container.xml", "<container><rootfiles><rootfile full-path='OPS/package.opf'/></rootfiles></container>")
        try write("Text/一 two.xhtml", "<html/>")
        try write("Text/end.xhtml", "<html/>")
    }

    override func tearDownWithError() throws { try FileManager.default.removeItem(at: root) }

    private func read(_ xml: String) throws -> EPUBPublication {
        try write("OPS/package.opf", xml)
        return try EPUBPublication(directory: book, fallbackTitle: "Fallback")
    }

    func testNamespaceSpineAndNestedNavigation() throws {
        try write("OPS/Nav/index.xhtml", """
        <html xmlns:epub="http://www.idpf.org/2007/ops"><body>
        <nav epub:type="landmarks"><a href="../../Text/end.xhtml">Ignore</a></nav>
        <nav epub:type="toc"><a href="../../Text/一%20two.xhtml#start"><span>One</span> &amp; two</a>
        <a href="https://example.org/">External</a><a href="../../Text/end.xhtml">End</a></nav></body></html>
        """)
        let result = try read("""
        <opf:package xmlns:opf="http://www.idpf.org/2007/opf" xmlns:dc="http://purl.org/dc/elements/1.1/">
        <opf:metadata><dc:title> A &amp; B </dc:title><dc:creator><![CDATA[Writer]]></dc:creator></opf:metadata>
        <opf:manifest><opf:item href='../Text/end.xhtml' id='end'/>
        <opf:item id='nav' properties='scripted nav' href='Nav/index.xhtml'/>
        <opf:item href='../Text/一%20two.xhtml' id='first'/></opf:manifest>
        <opf:spine><opf:itemref idref='first'/><opf:itemref idref='end'/></opf:spine></opf:package>
        """)
        XCTAssertEqual(result.title, "A & B")
        XCTAssertEqual(result.author, "Writer")
        XCTAssertEqual(result.chapters.map(\.lastPathComponent), ["一 two.xhtml", "end.xhtml"])
        XCTAssertEqual(result.contents.map(\.title), ["One & two", "End"])
        XCTAssertEqual(result.contents.map(\.targetURL), result.chapters)
    }

    func testNestedNCXAndFallbackTitle() throws {
        try write("Nav/map.ncx", """
        <ncx><navMap><navPoint><navLabel><text>Part</text></navLabel><content src="../Text/end.xhtml"/>
        <navPoint><navLabel><text>Section</text></navLabel><content src="../Text/end.xhtml#section"/></navPoint>
        </navPoint></navMap></ncx>
        """)
        let result = try read("""
        <package><manifest><item id="map" href="../Nav/map.ncx"/><item id="a" href="../Text/end.xhtml"/></manifest>
        <spine toc="map"><itemref idref="a"/></spine></package>
        """)
        XCTAssertEqual(result.title, "Fallback")
        XCTAssertEqual(result.contents.map(\.title), ["Part", "Section"])
    }

    func testRejectsEncryptedChaptersButAllowsObfuscatedFonts() throws {
        let opf = "<package><manifest><item id='a' href='../Text/end.xhtml'/></manifest><spine><itemref idref='a'/></spine></package>"
        let path = "META-INF/encryption.xml"
        try write(path, "<encryption><CipherReference URI='font.otf'/></encryption>")
        XCTAssertEqual(try read(opf).chapters.count, 1)
        try write(path, "<encryption><CipherReference URI='Text/end.xhtml'/></encryption>")
        XCTAssertThrowsError(try read(opf)) { XCTAssertTrue($0.localizedDescription.contains("encrypted")) }
    }

    func testRejectsMissingRemoteAndEscapingChapters() throws {
        try write("../outside", "private")
        try FileManager.default.createSymbolicLink(at: book.appendingPathComponent("link"),
                                                  withDestinationURL: root.appendingPathComponent("outside"))
        for path in ["missing", "https://example.org/", "../../outside", "%2e%2e/%2e%2e/outside", "../link"] {
            XCTAssertThrowsError(try read("""
            <package><manifest><item id="a" href="\(path)"/></manifest><spine><itemref idref="a"/></spine></package>
            """), path)
        }
        XCTAssertThrowsError(try read("<package><spine><itemref idref='missing'/></spine></package>"))
        XCTAssertThrowsError(try read("<package>"))
    }
}
