import SwiftUI
import SQLite3

/// A match is only a suggestion. No file reads or writes during ranking.
struct ReferenceSimilarity {
    let title: Set<String>
    let authors: Set<String>
    let year: String

    init(_ entry: BibTeXEntry) {
        title = Self.words(entry.title)
        authors = Self.words(entry.author)
        year = entry.year
    }

    private static func words(_ text: String) -> Set<String> {
        let normalized = text.folding(options: [.diacriticInsensitive, .caseInsensitive, .widthInsensitive],
                                      locale: Locale(identifier: "en_US_POSIX"))
        var result = Set<String>()
        for word in normalized.split(whereSeparator: { !$0.isLetter && !$0.isNumber }) {
            if word.count >= 3 && word.contains(where: { $0.isIdeographic }) {
                for pair in zip(word, word.dropFirst()) { result.insert(String(pair.0) + String(pair.1)) }
            } else if !["a", "an", "the", "of", "and", "to", "pdf"].contains(word) {
                result.insert(String(word))
            }
        }
        return result
    }

    func score(_ document: Document) -> Double {
        guard !title.isEmpty, document.documentType.lowercased() == "pdf", !document.md5.isEmpty else { return 0 }
        let filename = (document.filePath as NSString).lastPathComponent
        let tokens = Self.words(document.title)
        let combined = tokens.union(Self.words(filename))
        let overlap = title.intersection(combined).count
        let coverage = Double(overlap) / Double(title.count)
        let author = !authors.isDisjoint(with: combined)
        let dated = !year.isEmpty && combined.contains(year)
        guard coverage >= 0.6, overlap >= 2 || (overlap == 1 && (tokens == title || author || dated)) else { return 0 }
        return coverage * 0.7 + (tokens == title ? 0.1 : 0) + (author ? 0.12 : 0) + (dated ? 0.08 : 0)
    }
}

private extension Character {
    var isIdeographic: Bool {
        unicodeScalars.contains { $0.properties.isIdeographic }
    }
}

public extension Database {
    struct SuggestedReference: Sendable {
        public let bibliography: URL
        public let entry: BibTeXEntry

        public init(bibliography: URL, entry: BibTeXEntry) {
            self.bibliography = bibliography
            self.entry = entry
        }
    }

    private func linkedReferences() throws -> (Set<ReferenceStudyCitation>, Set<String>) {
        try withStatement("SELECT bibliography_path, citation_key, book_md5 FROM reference_study_links") { stmt in
            var citations = Set<ReferenceStudyCitation>(), hashes = Set<String>()
            while true {
                switch sqlite3_step(stmt) {
                case SQLITE_ROW:
                    if let file = text(stmt, 0), let key = text(stmt, 1) {
                        citations.insert(.init(bibliography: URL(fileURLWithPath: file, isDirectory: false), key: key))
                    }
                    if let hash = text(stmt, 2), !hash.isEmpty { hashes.insert(hash) }
                case SQLITE_DONE: return (citations, hashes)
                default: throw DatabaseError.sqlite("Could not read bibliography links.")
                }
            }
        }
    }

    func suggestedPDFs(for entry: BibTeXEntry, bibliography: URL) async throws -> [Document] {
        let (linked, hashes, books) = try await zettelRead { reader in
            let (linked, hashes) = try reader.linkedReferences()
            let key = ReferenceStudyCitation(bibliography: bibliography.standardizedFileURL, key: entry.key)
            let saved = linked.contains(key)
            return (saved, hashes, saved ? [] : try reader.allDocuments())
        }
        guard !linked else { return [] }
        // Unicode tokenization can outlast a writer's busy timeout on a large
        // shelf. Release the SQLite read transaction before ranking candidates.
        let similarity = ReferenceSimilarity(entry)
        var ranked = [(Document, Double)]()
        for book in books {
            try Task.checkCancellation()
            let score = similarity.score(book)
            if score > 0 && !hashes.contains(where: { Database.bookHashesMatch($0, book.md5) }) {
                ranked.append((book, score))
            }
        }
        return ranked.sorted { lhs, rhs in
            lhs.1 == rhs.1 ? lhs.0.md5 < rhs.0.md5 : lhs.1 > rhs.1
        }.prefix(3).map(\.0)
    }

    func suggestedReferences(for book: Document, in catalog: [SuggestedReference]) async throws -> [SuggestedReference] {
        let (linked, hashes) = try await zettelRead { try $0.linkedReferences() }
        guard !hashes.contains(where: { Database.bookHashesMatch($0, book.md5) }) else { return [] }
        var ranked = [(SuggestedReference, Double)]()
        for item in catalog {
            try Task.checkCancellation()
            guard !linked.contains(.init(bibliography: item.bibliography.standardizedFileURL, key: item.entry.key))
            else { continue }
            let score = ReferenceSimilarity(item.entry).score(book)
            if score > 0 { ranked.append((item, score)) }
        }
        return ranked.sorted { $0.1 > $1.1 }.prefix(3).map(\.0)
    }

    /// Recheck both ends in the write transaction. Never replace a manual link
    /// that arrived while the user was looking at the list.
    func linkSuggestedPDF(_ book: Document, bibliography: URL, key: String, topicID: UUID? = nil) throws {
        try transaction {
            guard let current = try getDocument(id: book.id), current.md5 == book.md5,
                  current.documentType.lowercased() == "pdf" else { throw ReferenceStudyError.cannotOpenPDF }
            guard try referenceStudyLink(bibliography: bibliography, key: key) == nil,
                  try referenceStudyCitations(bookMD5: book.md5, topicID: nil, includesNotebookLink: false).isEmpty
            else { throw DatabaseError.open("A link has changed. Reopen the entry to see its current links.") }
            let topic: Topic
            if let topicID {
                guard let selected = try getTopic(id: topicID),
                      try documentsForTopic(id: topicID).contains(where: { $0.id == book.id }) else {
                    throw ReferenceStudyError.cannotOpenNotebook
                }
                topic = selected
            } else if let existing = try preferredTopic(for: current, topics: allTopics()) {
                topic = existing
                if !existing.bookMD5List.contains(current.md5) { try addDocument(to: existing.id, md5: current.md5) }
            } else {
                topic = Topic(title: current.title, bookMD5List: [current.md5])
                try insertTopic(topic)
            }
            try saveReferenceStudyLink(.init(topicID: topic.id, bookMD5: book.md5), bibliography: bibliography, key: key)
        }
    }
}

public struct SuggestedPDFs: View {
    private let entry: BibTeXEntry
    private let bibliography: URL
    private let database: Database
    private let linked: () -> Void
    @State private var books = [Document]()
    @State private var error: String?

    public init(entry: BibTeXEntry, bibliography: URL, database: Database, linked: @escaping () -> Void) {
        self.entry = entry
        self.bibliography = bibliography
        self.database = database
        self.linked = linked
    }

    public var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            if !books.isEmpty {
                Text("Suggested PDFs").font(.headline)
                ForEach(books) { book in
                    HStack {
                        Text(book.title).lineLimit(2).frame(maxWidth: .infinity, alignment: .leading)
                        Button("Link PDF") {
                            do {
                                try database.linkSuggestedPDF(book, bibliography: bibliography, key: entry.key)
                                books = []
                                linked()
                            } catch { self.error = error.localizedDescription }
                        }
                        .accessibilityHint(book.title)
                        #if os(iOS)
                        .buttonStyle(ShelfButtonStyle())
                        #endif
                    }
                }
                Text("Uses the PDF’s study notebook or creates one if needed.").font(.caption).foregroundStyle(.secondary)
            }
            if let error { Text(error).font(.caption).foregroundStyle(.red) }
        }
        .task(id: entry.source) {
            books = []
            error = nil
            do { books = try await database.suggestedPDFs(for: entry, bibliography: bibliography) }
            catch { if !Task.isCancelled { self.error = error.localizedDescription } }
        }
    }
}
