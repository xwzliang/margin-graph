import Foundation

/// The unpacked publication is owned by the caller until rendering finishes.
struct EPUBPublication {
    let title: String
    let author: String
    let chapters: [URL]
    let contents: [(title: String, targetURL: URL)]

    struct Invalid: LocalizedError {
        let errorDescription: String?
        init(_ message: String) { errorDescription = message }
    }

    init(directory: URL, fallbackTitle: String) throws {
        let root = directory.standardizedFileURL.resolvingSymlinksInPath()
        // Resolve each reference against its own document. A manifest may use
        // ../Text, but no reference may escape the unpacked publication.
        func file(_ reference: String, relativeTo base: URL? = nil) throws -> URL {
            // Decode the path once. URLComponents can escape an existing
            // %20 again when the same reference also contains raw Unicode.
            let raw = reference.prefix { $0 != "#" && $0 != "?" }
            guard let path = String(raw).removingPercentEncoding,
                  !path.hasPrefix("/"), !path.contains("\\"), !path.contains("\0"),
                  !path.prefix(while: { $0 != "/" }).contains(":") else {
                throw Invalid("The EPUB references a file outside the book.")
            }
            let folder = base?.deletingLastPathComponent() ?? root
            let candidate = path.isEmpty ? (base ?? root) : folder.appendingPathComponent(path)
            let resolved = candidate.standardizedFileURL.resolvingSymlinksInPath()
            guard resolved.path.hasPrefix(root.path + "/"),
                  (try? resolved.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile) == true else {
                throw Invalid("The EPUB contains a missing or unsafe file reference.")
            }
            return resolved
        }

        let container = try PublicationXML.read(file("META-INF/container.xml"))
        guard let path = container.package else { throw Invalid("The EPUB has no package document.") }
        let package = try file(path)
        let metadata = try PublicationXML.read(package)
        title = metadata.title.isEmpty ? fallbackTitle : metadata.title
        author = metadata.author
        guard !metadata.spine.isEmpty else { throw Invalid("The EPUB has no reading order.") }
        chapters = try metadata.spine.map { id in
            guard let href = metadata.items[id] else { throw Invalid("A chapter is missing from the EPUB manifest.") }
            return try file(href, relativeTo: package)
        }

        // Navigation is optional. Prefer EPUB 3, then the older NCX.
        var outline: [(title: String, targetURL: URL)] = []
        let chapterSet = Set(chapters)
        let encryption = "META-INF/encryption.xml"
        if FileManager.default.fileExists(atPath: root.appendingPathComponent(encryption).path) {
            // Obfuscated fonts alone do not prevent reading the spine.
            let protected = try PublicationXML.read(file(encryption)).encrypted
            for reference in protected {
                if let target = try? file(reference), chapterSet.contains(target) {
                    throw Invalid("This EPUB contains encrypted chapters. Choose an unprotected edition.")
                }
            }
        }
        for href in [metadata.navigation, metadata.items[metadata.tocID], metadata.ncx, metadata.legacyTOC].compactMap({ $0 }) {
            guard let url = try? file(href, relativeTo: package),
                  let navigation = try? PublicationXML.read(url) else { continue }
            for (label, target) in navigation.links {
                if let chapter = try? file(target, relativeTo: url), chapterSet.contains(chapter) {
                    outline.append((label, chapter))
                }
            }
            if !outline.isEmpty { break }
        }
        contents = outline
    }
}

private final class PublicationXML: NSObject, XMLParserDelegate {
    var encrypted: [String] = []
    var package: String?
    var title = ""
    var author = ""
    var items: [String: String] = [:]
    var spine: [String] = []
    var navigation: String?
    var ncx: String?
    var legacyTOC: String?
    var tocID = ""
    var links: [(String, String)] = []
    private var stack: [String] = []
    private var capture: (depth: Int, href: String?, text: String)?
    private var labels: [String] = []
    private var skipNavigation = false

    static func read(_ url: URL) throws -> PublicationXML {
        let result = PublicationXML()
        guard let parser = XMLParser(contentsOf: url) else { throw EPUBPublication.Invalid("Cannot read EPUB metadata.") }
        parser.shouldProcessNamespaces = true
        parser.shouldResolveExternalEntities = false
        parser.externalEntityResolvingPolicy = .never
        parser.delegate = result
        guard parser.parse() else { throw EPUBPublication.Invalid("Invalid EPUB XML in " + url.lastPathComponent + ".") }
        return result
    }

    func parser(_ parser: XMLParser, didStartElement name: String, namespaceURI: String?,
                qualifiedName: String?, attributes a: [String: String]) {
        let parent = stack.last
        stack.append(name)
        switch name {
        case "CipherReference": if let uri = a["URI"] { encrypted.append(uri) }
        case "rootfile" where package == nil: package = a["full-path"]
        case "item" where parent == "manifest":
            guard let id = a["id"], let href = a["href"], items[id] == nil else { parser.abortParsing(); return }
            items[id] = href
            if a["properties"]?.split(whereSeparator: { $0.isWhitespace }).contains("nav") == true { navigation = href }
            if a["media-type"] == "application/x-dtbncx+xml" || id.lowercased() == "ncx" { ncx = href }
            if id.lowercased() == "toc" || href.lowercased().contains("toc.") { legacyTOC = href }
        case "spine": tocID = a["toc"] ?? ""
        case "itemref" where parent == "spine":
            guard let id = a["idref"] else { parser.abortParsing(); return }
            spine.append(id)
        case "nav":
            let type = a["epub:type"] ?? a["type"] ?? ""
            skipNavigation = !type.isEmpty && !type.split(separator: " ").contains("toc")
        case "navPoint": labels.append("")
        case "content" where parent == "navPoint":
            if let label = labels.last, !label.isEmpty, let href = a["src"] { links.append((label, href)) }
        case "title" where parent == "metadata", "creator" where parent == "metadata",
             "text" where parent == "navLabel", "a" where !skipNavigation:
            capture = (stack.count, a["href"], "")
        default: break
        }
    }

    func parser(_ parser: XMLParser, foundCharacters string: String) { capture?.text += string }
    func parser(_ parser: XMLParser, foundCDATA data: Data) { capture?.text += String(decoding: data, as: UTF8.self) }

    func parser(_ parser: XMLParser, didEndElement name: String, namespaceURI: String?, qualifiedName: String?) {
        defer { stack.removeLast() }
        if name == "nav" { skipNavigation = false }
        if name == "navPoint" { labels.removeLast() }
        guard let value = capture, value.depth == stack.count else { return }
        capture = nil
        let text = value.text.split(whereSeparator: { $0.isWhitespace }).joined(separator: " ")
        guard !text.isEmpty else { return }
        switch name {
        case "title" where title.isEmpty: title = text
        case "creator" where author.isEmpty: author = text
        case "text" where !labels.isEmpty: labels[labels.count - 1] = text
        case "a": if let href = value.href { links.append((text, href)) }
        default: break
        }
    }
}
