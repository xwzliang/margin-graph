import Foundation

struct FictionBookPublication: PrintablePublication {
    let title: String
    let author: String
    let contents: [(title: String, targetURL: URL)]
    let chapters: [URL]

    static func sourceExtension(_ url: URL) -> String {
        url.lastPathComponent.lowercased().hasSuffix(".fb2.zip") ? "zfb2" : url.pathExtension.lowercased()
    }

    init(xml: URL, title fallback: String, directory: URL) throws {
        let reader = try FictionBookXML.read(xml, directory: directory)
        guard let book = reader.root, book.name == "FictionBook" else { throw EPUBPublication.Invalid("Invalid FictionBook XML.") }
        let metadata = book.elements("description").first?.elements("title-info").first
        let bookTitle = metadata?.elements("book-title").first?.label ?? ""
        title = bookTitle.isEmpty ? fallback : bookTitle
        author = (metadata?.elements("author") ?? []).map { person in
            let parts = ["first-name", "middle-name", "last-name"].compactMap { person.elements($0).first?.label }
            return parts.isEmpty ? person.elements("nickname").first?.label ?? "" : parts.joined(separator: " ")
        }.filter { !$0.isEmpty }.joined(separator: ", ")

        var header = "<header><h1>" + TextPublication.escapeHTML(title) + "</h1>"
        if !author.isEmpty { header += "<p>" + TextPublication.escapeHTML(author) + "</p>" }
        header += (metadata?.elements("coverpage").first?.html(images: reader.images) ?? "") + "</header>"
        var pages: [URL] = []
        var entries: [(title: String, targetURL: URL)] = []

        func write(_ nodes: [BookNode], label: String, listed: inout Bool) throws {
            let content = nodes.map { $0.html(images: reader.images) }.joined()
            guard !content.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return }
            let page = directory.appendingPathComponent("section-\(pages.count).html")
            let html = """
                <!doctype html><html><head><meta charset="utf-8"><style>
                body { font: 14pt Georgia, serif; line-height: 1.65; color: #1a1a1a; margin: 0; padding: 40pt 48pt }
                header { text-align: center; border-bottom: 1px solid #ddd; padding-bottom: 20pt; margin-bottom: 30pt }
                h1,h2,h3 { font-family: -apple-system, sans-serif }
                h1 { font-size: 26pt } h2 { font-size: 20pt } p { margin: 0 0 10pt }
                img { max-width: 100%; height: auto; display: block; margin: 16pt auto }
                blockquote { border-left: 3px solid #ccc; padding-left: 12pt; font-style: italic }
                </style></head><body>\(pages.isEmpty ? header : "")\(content)</body></html>
                """
            try html.write(to: page, atomically: true, encoding: .utf8)
            pages.append(page)
            if !listed {
                entries.append((label, page))
                listed = true
            }
        }

        // Flush in document order, including prose after a nested section.
        func emit(_ section: BookNode, fallback: String) throws {
            let heading = section.elements("title").first?.label ?? ""
            let label = heading.isEmpty ? fallback : heading
            var listed = false
            var run: [BookNode] = []
            for child in section.children {
                if child.name == "section" {
                    try write(run, label: label, listed: &listed)
                    run.removeAll(keepingCapacity: true)
                    try emit(child, fallback: "Section \(entries.count + 1)")
                } else {
                    run.append(child)
                }
            }
            try write(run, label: label, listed: &listed)
        }
        for body in book.elements("body") { try emit(body, fallback: body.attributes["name"] ?? title) }
        guard !entries.isEmpty else { throw EPUBPublication.Invalid("This FictionBook contains no readable body.") }
        contents = entries
        chapters = pages
    }
}

private final class BookNode {
    let name: String
    let attributes: [String: String]
    var children: [BookNode] = []
    var text = ""

    init(_ name: String, _ attributes: [String: String] = [:]) {
        self.name = name
        self.attributes = attributes
    }

    func elements(_ name: String) -> [BookNode] { children.filter { $0.name == name } }

    private var plainText: String {
        name.isEmpty ? text : children.map(\.plainText).joined(separator: name == "title" ? " " : "")
    }
    var label: String { plainText.split(whereSeparator: \.isWhitespace).joined(separator: " ") }

    func html(images: [String: String]) -> String {
        if name.isEmpty { return TextPublication.escapeHTML(text) }
        if name == "empty-line" { return "<br>" }
        if name == "image" {
            let ref = attributes["href"] ?? attributes.first(where: { $0.key.hasSuffix(":href") })?.value ?? ""
            guard ref.hasPrefix("#"), let file = images[String(ref.dropFirst())] else { return "" }
            return "<img src=\"" + file + "\" alt=\"" + TextPublication.escapeHTML(attributes["alt"] ?? "") + "\">"
        }
        let inner = children.map { $0.html(images: images) }.joined()
        let tag: String
        switch name {
        case "title": return "<h2>" + TextPublication.escapeHTML(label) + "</h2>"
        case "subtitle": tag = "h3"
        case "epigraph", "cite", "poem": tag = "blockquote"
        case "emphasis", "text-author": tag = "em"
        case "strikethrough": tag = "s"
        case "stanza", "v": tag = "div"
        case "p", "strong", "code", "sub", "sup", "table", "tr", "td", "th": tag = name
        default: return inner
        }
        return "<" + tag + ">" + inner + "</" + tag + ">"
    }
}

private final class FictionBookXML: NSObject, XMLParserDelegate {
    let directory: URL
    var root: BookNode?
    var images: [String: String] = [:]
    var error: Error?
    private var stack: [BookNode] = []

    init(directory: URL) { self.directory = directory }

    static func read(_ xml: URL, directory: URL) throws -> FictionBookXML {
        func parse(_ parser: XMLParser) throws -> FictionBookXML {
            let reader = FictionBookXML(directory: directory)
            parser.shouldProcessNamespaces = true
            parser.shouldResolveExternalEntities = false
            parser.externalEntityResolvingPolicy = .never
            parser.delegate = reader
            guard parser.parse(), parser.parserError == nil else {
                throw reader.error ?? EPUBPublication.Invalid("Invalid FictionBook XML.")
            }
            return reader
        }

        guard let parser = XMLParser(contentsOf: xml) else { throw EPUBPublication.Invalid("Cannot read the FictionBook file.") }
        do { return try parse(parser) }
        catch is EPUBPublication.Invalid {
            // Older Cyrillic editions sometimes omit their Windows-1251 declaration.
            let bytes = try Data(contentsOf: xml, options: .mappedIfSafe)
            let prefix = String(decoding: bytes.prefix(256), as: UTF8.self)
            let declaration = prefix.components(separatedBy: "?>").first ?? ""
            guard !(declaration.hasPrefix("<?xml") && declaration.lowercased().contains("encoding")),
                  String(data: bytes, encoding: .utf8) == nil,
                  let decoded = String(data: bytes, encoding: .windowsCP1251) else {
                throw EPUBPublication.Invalid("Invalid FictionBook XML.")
            }
            return try parse(XMLParser(data: Data(decoded.utf8)))
        }
    }

    func parser(_ parser: XMLParser, didStartElement name: String, namespaceURI: String?,
                qualifiedName: String?, attributes: [String: String]) {
        guard stack.count < 256 else { parser.abortParsing(); return }
        let node = BookNode(name, attributes)
        if stack.isEmpty { root = node }
        else if name != "binary" { stack.last?.children.append(node) }
        stack.append(node)
    }

    func parser(_ parser: XMLParser, foundCharacters string: String) {
        guard let parent = stack.last else { return }
        if parent.name == "binary" { parent.text += string; return }
        if let last = parent.children.last, last.name.isEmpty { last.text += string }
        else {
            let text = BookNode("")
            text.text = string
            parent.children.append(text)
        }
    }

    func parser(_ parser: XMLParser, foundCDATA data: Data) {
        if let text = String(data: data, encoding: .utf8) { self.parser(parser, foundCharacters: text) }
    }

    func parser(_ parser: XMLParser, didEndElement name: String, namespaceURI: String?, qualifiedName: String?) {
        guard let node = stack.popLast(), name == "binary",
              let id = node.attributes["id"], !id.isEmpty, images[id] == nil,
              let mime = node.attributes["content-type"]?.lowercased(),
              let ext = ["image/png": "png", "image/jpeg": "jpg", "image/jpg": "jpg", "image/gif": "gif",
                         "image/webp": "webp"][mime],
              let data = Data(base64Encoded: node.text, options: .ignoreUnknownCharacters) else { return }
        let file = "image-\(images.count)." + ext
        do {
            try data.write(to: directory.appendingPathComponent(file))
            images[id] = file
        } catch { self.error = error; parser.abortParsing() }
    }
}
