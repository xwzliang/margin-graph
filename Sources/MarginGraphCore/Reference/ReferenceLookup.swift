import Foundation

public struct ReferenceLookup: Sendable {
    public typealias Transport = @Sendable (URLRequest) async throws -> (Data, URLResponse)
    private let transport: Transport

    public init(transport: @escaping Transport = { try await URLSession.shared.data(for: $0) }) {
        self.transport = transport
    }

    enum Failure: LocalizedError {
        case invalid, missing, unavailable, ambiguous
        var errorDescription: String? {
            switch self {
            case .invalid: "Enter a DOI, arXiv ID or ISBN."
            case .missing: "No matching reference was found. Check the identifier."
            case .unavailable: "The catalog is unavailable. Try again later."
            case .ambiguous: "Multiple open references use this identifier. Search your bibliographies first."
            }
        }
    }

    enum Identifier: Equatable {
        case doi(String), arxiv(String), isbn(String)

        init(_ input: String) throws {
            let value = input.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !value.isEmpty, value.utf8.count < 1024 else { throw Failure.invalid }
            let doi = Self.strip(value, #"(?i)^(?:doi:\s*|https?://(?:dx\.)?doi\.org/)"#)
            if doi.range(of: #"^10\.[0-9]{4,9}/[^\s?#]+$"#, options: .regularExpression) != nil,
               !doi.split(separator: "/").contains(where: { $0 == ".." || $0 == "." }) {
                self = .doi(doi)
                return
            }
            let paper = Self.strip(value, #"(?i)^(?:arxiv:\s*|https?://(?:www\.)?arxiv\.org/(?:abs|pdf)/)"#)
                .replacingOccurrences(of: #"\.pdf$"#, with: "", options: .regularExpression)
            if paper.range(of: #"^(?:[0-9]{2}(?:0[1-9]|1[0-2])\.[0-9]{4,5}|[a-zA-Z.-]+/[0-9]{7})(?:v[1-9]\d*)?$"#,
                           options: .regularExpression) != nil {
                self = .arxiv(paper)
                return
            }
            let digits = Self.strip(value, #"(?i)^isbn(?:-1[03])?:?\s*"#)
            if let isbn = ISBN.canonical(digits) { self = .isbn(isbn); return }
            if digits.first?.isNumber == true && !digits.contains(".") { throw ISBNLookup.LookupError.invalidISBN }
            throw Failure.invalid
        }

        private static func strip(_ value: String, _ pattern: String) -> String {
            value.replacingOccurrences(of: pattern, with: "", options: .regularExpression)
        }

        func matches(_ entry: BibTeXEntry) -> Bool {
            switch self {
            case .isbn(let number):
                return ISBN.candidates(in: entry.fields["isbn"] ?? "").contains { ISBN.canonical($0) == number }
            case .doi(let doi):
                guard case .doi(let other) = try? Self(entry.fields["doi"] ?? "") else { return false }
                return doi.caseInsensitiveCompare(other) == .orderedSame
            case .arxiv(let id):
                return [entry.fields["eprint"], entry.fields["arxivid"], entry.fields["url"]].compactMap { $0 }
                    .contains { raw in
                        guard case .arxiv(let other) = try? Self(raw) else { return false }
                        return Self.matchesArxiv(id, other)
                    }
            }
        }

        static func matchesArxiv(_ id: String, _ other: String) -> Bool {
            other == id || other.replacingOccurrences(of: #"v[0-9]+$"#, with: "", options: .regularExpression) == id
        }

        func request() throws -> URLRequest {
            var parts = URLComponents()
            parts.scheme = "https"
            var accept = "application/json"
            switch self {
            case .isbn(let number): return try ISBNLookup.request(number)
            case .doi(let doi):
                parts.host = "api.crossref.org"
                parts.path = "/works/" + doi
            case .arxiv(let id):
                parts.host = "export.arxiv.org"
                parts.path = "/api/query"
                parts.queryItems = [URLQueryItem(name: "id_list", value: id)]
                accept = "application/atom+xml"
            }
            guard let url = parts.url else { throw Failure.invalid }
            var request = URLRequest(url: url, timeoutInterval: 15)
            request.setValue(accept, forHTTPHeaderField: "Accept")
            return request
        }
    }

    public func resolve(_ input: String, in catalog: [BibTeXEntry]) async throws -> BibTeXEntry {
        let id = try Identifier(input)
        let matches = catalog.filter(id.matches)
        if matches.count > 1 { throw Failure.ambiguous }
        if let local = matches.first { return local }
        try Task.checkCancellation()
        let (data, response) = try await transport(id.request())
        try Task.checkCancellation()
        guard let http = response as? HTTPURLResponse, http.statusCode != 404 else { throw Failure.missing }
        guard (200..<300).contains(http.statusCode), data.count <= 2_000_000 else { throw Failure.unavailable }
        let metadata: ReferenceMetadata
        switch id {
        case .isbn(let number):
            metadata = try ISBNLookup.decode(data, key: "ISBN:" + number, isbn: number)
        case .doi(let doi):
            metadata = try Self.crossref(data, doi: doi)
        case .arxiv(let paper):
            metadata = try AtomEntry().read(data, id: paper)
        }
        guard let title = metadata.fields["title"], !title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        else { throw Failure.missing }
        let entry = try metadata.entry(avoiding: Set(catalog.map(\.key)))
        return try BibTeXEntryDraft(entry).entry()
    }

    private static func crossref(_ data: Data, doi: String) throws -> ReferenceMetadata {
        guard let root = try JSONSerialization.jsonObject(with: data) as? [String: Any],
              let record = root["message"] as? [String: Any],
              let title = (record["title"] as? [String])?.first,
              let found = record["DOI"] as? String, found.caseInsensitiveCompare(doi) == .orderedSame
        else { throw Failure.missing }
        let type: String
        switch record["type"] as? String {
        case "book", "monograph", "edited-book": type = "book"
        case "book-chapter": type = "incollection"
        case "proceedings-article": type = "inproceedings"
        default: type = "article"
        }
        var fields = ["title": title.replacingOccurrences(of: "<[^>]+>", with: "", options: .regularExpression),
                      "doi": found]
        let authors = (record["author"] as? [[String: Any]] ?? []).compactMap { name -> String? in
            guard let family = name["family"] as? String else { return name["name"] as? String }
            return [family, name["given"] as? String].compactMap { $0 }.joined(separator: ", ")
        }
        if !authors.isEmpty { fields["author"] = authors.joined(separator: " and ") }
        for key in ["published-print", "published", "issued", "published-online"] {
            if let date = record[key] as? [String: Any], let year = (date["date-parts"] as? [[Int]])?.first?.first {
                fields["year"] = String(year)
                break
            }
        }
        fields[type == "article" ? "journal" : "booktitle"] = (record["container-title"] as? [String])?.first
        for (name, key) in ["volume": "volume", "number": "issue", "pages": "page", "publisher": "publisher", "url": "URL"] {
            fields[name] = record[key] as? String
        }
        return ReferenceMetadata(type: type, fields: fields)
    }

    private final class AtomEntry: NSObject, XMLParserDelegate {
        private var path = [String]()
        private var buffer = ""
        private var values = [String: String]()
        private var authors = [String]()
        private var complete = false

        func read(_ data: Data, id: String) throws -> ReferenceMetadata {
            let parser = XMLParser(data: data)
            parser.shouldProcessNamespaces = true
            parser.shouldResolveExternalEntities = false
            parser.delegate = self
            guard parser.parse(), complete, let link = values["id"],
                  case .arxiv(let returned) = try? Identifier(link), Identifier.matchesArxiv(id, returned),
                  let title = values["title"] else { throw Failure.missing }
            var fields = ["title": title, "archiveprefix": "arXiv", "eprint": id,
                          "url": "https://arxiv.org/abs/" + id]
            if !authors.isEmpty { fields["author"] = authors.joined(separator: " and ") }
            if let date = values["published"], date.prefix(4).allSatisfy(\.isNumber), date.count >= 4 {
                fields["year"] = String(date.prefix(4))
            }
            fields["doi"] = values["doi"]
            return ReferenceMetadata(type: "misc", fields: fields)
        }

        func parser(_ parser: XMLParser, didStartElement name: String, namespaceURI: String?,
                    qualifiedName: String?, attributes: [String: String]) {
            path.append(name)
            buffer = ""
        }

        func parser(_ parser: XMLParser, foundCharacters string: String) { buffer += string }

        func parser(_ parser: XMLParser, didEndElement name: String, namespaceURI: String?, qualifiedName: String?) {
            defer { path.removeLast() }
            guard !complete else { return }
            let text = buffer.split(whereSeparator: \.isWhitespace).joined(separator: " ")
            if path == ["feed", "entry"] { complete = true }
            if path == ["feed", "entry", "author", "name"], !text.isEmpty { authors.append(text) }
            if path.count == 3, path[1] == "entry", !text.isEmpty { values[name] = text }
        }
    }
}
