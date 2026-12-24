import PDFKit

/// MarginNote can export a one-based EPUB outline index as startPage.
/// Keep the source cards intact. Each rendered edition has its own pagination.
@MainActor
public final class EPUBPassages {
    private weak var document: PDFDocument?
    private struct Quote: Hashable, Sendable {
        let text: String
        let pages: Range<Int>?
    }
    private var quotes: [UUID: Quote] = [:]
    private var task: Task<Void, Never>?
    public private(set) var lines: [UUID: [HighlightRect]] = [:]
    public var pending: UUID?

    public init() {}
    deinit { task?.cancel() }

    private nonisolated static func unpositioned(_ card: NoteCard) -> Bool {
        card.highlightRects.isEmpty && card.excerptSegments.isEmpty &&
        card.startPos == nil && card.endPos == nil && (card.highlightPicHash ?? "").isEmpty &&
        card.videoStartTime == nil && card.videoEndTime == nil
    }

    public static func needsSearch(_ card: NoteCard) -> Bool {
        !card.highlightText.isEmpty && unpositioned(card)
    }

    private static func flattenedOutline(in pdf: PDFDocument) -> [PDFOutline] {
        guard let root = pdf.outlineRoot else { return [] }
        var result: [PDFOutline] = []
        var visited = Set<ObjectIdentifier>()
        func visit(_ node: PDFOutline) {
            for idx in 0..<node.numberOfChildren {
                guard let child = node.child(at: idx),
                      visited.insert(ObjectIdentifier(child)).inserted else { continue }
                result.append(child)
                visit(child)
            }
        }
        visit(root)
        return result
    }

    private static func chapter(_ card: NoteCard, in pdf: PDFDocument, outline: [PDFOutline]? = nil) -> (index: Int, entry: PDFOutline)? {
        guard let number = card.startPage, number >= 0, card.endPage == number,
              !card.title.isEmpty, card.highlightText.isEmpty, unpositioned(card) else { return nil }
        let flat = outline ?? flattenedOutline(in: pdf)
        let targetTitle = card.title.filter { !$0.isWhitespace }
        // MarginNote exports flattened DFS outline indexes that may be 0-based (e.g. Cover = 0)
        // or 1-based depending on the source book and exporter version.
        let candidates = number > 0 ? [number, number - 1] : [number]
        for index in candidates where index < flat.count {
            let entry = flat[index]
            if let label = entry.label, label.filter({ !$0.isWhitespace }) == targetTitle {
                return (index, entry)
            }
        }
        return nil
    }

    public static func chapterPage(_ card: NoteCard, in pdf: PDFDocument) -> Int? {
        chapter(card, in: pdf)?.entry.destination?.page.map { pdf.index(for: $0) }
    }

    /// Only hide untouched, isolated copies of actual outline entries. An
    /// attached heading is part of the author's map, even without an excerpt.
    public static func visibleCards(_ cards: [NoteCard], links: [CardLink], book: Document,
                                    pdf: PDFDocument) -> [NoteCard] {
        guard book.documentType == "epub", pdf.outlineRoot != nil else { return cards }
        let outline = Self.flattenedOutline(in: pdf)
        let candidates = isolatedHeadings(cards, links: links)
        return cards.filter { card in
            !candidates.contains(card.id) || !Database.bookHashesMatch(card.bookMD5 ?? "", book.md5)
                || chapter(card, in: pdf, outline: outline) == nil
        }
    }

    fileprivate nonisolated static func isolatedHeadings(_ cards: [NoteCard], links: [CardLink]) -> Set<UUID> {
        var referenced = Set(cards.compactMap(\.groupNoteId))
        for card in cards { referenced.formUnion(card.mindLinks) }
        for link in links { referenced.insert(link.sourceCardId); referenced.insert(link.targetCardId) }
        return Set(cards.compactMap { card -> UUID? in
            guard card.groupNoteId == nil, !referenced.contains(card.id), card.mindLinks.isEmpty,
                  card.mindPos == nil, card.mapOrder == nil, !card.isFolded,
                  card.createdAt == card.updatedAt, card.colorIndex == 0, card.tags.isEmpty,
                  card.notesText.isEmpty, (card.richComments ?? []).isEmpty,
                  card.emphasisList.isEmpty, card.emphasisRects.isEmpty, card.citationLocation == nil,
                  (card.importedPDFMarks ?? []).isEmpty, !card.title.isEmpty, card.highlightText.isEmpty,
                  card.startPage != nil, card.startPage == card.endPage, unpositioned(card) else { return nil }
            return card.id
        })
    }

    // A phrase may occur in more than one chapter. Trust an index only
    // when its parent heading matches the rendered table of contents.
    private static func scope(_ card: NoteCard, parents: [UUID: NoteCard], in pdf: PDFDocument, outline: [PDFOutline]? = nil) -> Range<Int>? {
        let flat = outline ?? flattenedOutline(in: pdf)
        guard let id = card.groupNoteId, let parent = parents[id], parent.bookMD5 == card.bookMD5,
              let number = card.startPage, number == parent.startPage,
              let match = chapter(parent, in: pdf, outline: flat),
              let startPage = match.entry.destination?.page else { return nil }
        let start = pdf.index(for: startPage)
        guard start < pdf.pageCount else { return nil }
        for next in flat[(match.index + 1)...] {
            if let page = next.destination?.page {
                let end = pdf.index(for: page)
                if end > start && end <= pdf.pageCount { return start..<end }
            }
        }
        return start..<pdf.pageCount
    }

    /// Use an independent PDFKit document off the main actor. A second view
    /// or a new font size can have different line breaks for the same card.
    private nonisolated static func locate(_ quotes: Set<Quote>, at url: URL) async throws -> [Quote: [HighlightRect]] {
        guard let pdf = PDFDocument(url: url) else { return [:] }
        var result: [Quote: [HighlightRect]] = [:]
        for (scope, group) in Dictionary(grouping: quotes, by: \.pages) {
            let matches = try PDFHighlightResolver.uniquePassages(Set(group.map(\.text)), in: pdf, within: scope)
            for quote in group { result[quote] = matches[quote.text] }
        }
        return result
    }

    public func reset() {
        task?.cancel()
        task = nil
        pending = nil
        document = nil
        quotes = [:]
        lines = [:]
    }

    public func prepare(_ cards: [NoteCard], in pdf: PDFDocument, ready: @escaping @MainActor () -> Void) {
        let parents = Dictionary(cards.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        let outline = Self.flattenedOutline(in: pdf)
        var requested: [UUID: Quote] = [:]
        for card in cards where Self.needsSearch(card) {
            requested[card.id] = Quote(text: card.highlightText, pages: Self.scope(card, parents: parents, in: pdf, outline: outline))
        }
        guard document !== pdf || quotes != requested else { return }
        task?.cancel()
        document = pdf
        quotes = requested
        lines = requested.mapValues { _ in [] }
        guard !requested.isEmpty, let url = pdf.documentURL else { return }
        task = Task { [weak self, weak pdf] in
            let matches = try? await Self.locate(Set(requested.values), at: url)
            guard !Task.isCancelled, let self, let pdf, self.document === pdf else { return }
            self.lines = requested.mapValues { matches?[$0] ?? [] }
            self.task = nil
            ready()
        }
    }

    /// For the PDF overlay and jump target only. Never persist these copies.
    public func located(_ card: NoteCard, in pdf: PDFDocument) -> NoteCard? {
        var result = card
        if Self.needsSearch(card) {
            guard pdf === document, quotes[card.id]?.text == card.highlightText,
                  let rects = lines[card.id], let first = rects.first else { return nil }
            result.startPage = first.page
            result.endPage = rects.last?.page
            result.highlightRects = rects
        } else if let page = Self.chapterPage(card, in: pdf) {
            result.startPage = page
            result.endPage = page
        }
        return result
    }
}

extension Database {
    /// Shelf metadata must work without opening protected or remote books.
    /// Recognize the legacy import batch only when the numbered headings
    /// form a complete one-based outline and include a real excerpt group.
    /// Never change stored totals, sync manifests, or the underlying cards.
    public func epubShelfExclusions() throws -> (topics: [UUID: Int], books: [String: Int], due: [UUID: Int]) {
        var topics: [UUID: Int] = [:], books: [String: Int] = [:], due: [UUID: Int] = [:]
        try forEachHiddenHeadingBatch { topic, hash, hidden in
            topics[topic, default: 0] += hidden.count
            books[hash, default: 0] += hidden.count
            due[topic, default: 0] += try dueCardIDsForTopic(id: topic).intersection(hidden).count
        }
        return (topics, books, due)
    }

    func hiddenHeadingIDs(book: String) throws -> Set<UUID> {
        var result = Set<UUID>()
        try forEachHiddenHeadingBatch(book: book) { _, _, hidden in result.formUnion(hidden) }
        return result
    }

    private func forEachHiddenHeadingBatch(book: String? = nil,
                                           visit: (UUID, String, Set<UUID>) throws -> Void) throws {
        let batches = try cards(sql: """
            SELECT * FROM cards WHERE topic_id \(try activeTopicSQL) AND book_md5 IN (
                SELECT md5 FROM documents WHERE document_type = 'epub'
            ) AND title != '' AND highlight_text = '' AND start_page > 0 AND end_page = start_page
            \(book == nil ? "" : "AND book_md5 = ?")
            ORDER BY created_at
            """, values: book.map { [$0] } ?? [])
        for (topic, headings) in Dictionary(grouping: batches, by: \.topicId) {
            for (hash, rows) in Dictionary(grouping: headings, by: \.bookMD5) {
                guard let hash, rows.count >= 3, let first = rows.first, let last = rows.last,
                      last.createdAt.timeIntervalSince(first.createdAt) < 1,
                      Set(rows.compactMap(\.startPage)) == Set(1...rows.count) else { continue }
                let all = try cardsForTopic(id: topic)
                let parents = Set(all.filter { $0.bookMD5 == hash && !$0.highlightText.isEmpty }.compactMap(\.groupNoteId))
                guard rows.contains(where: { $0.groupNoteId != nil && parents.contains($0.id) }) else { continue }
                let isolated = EPUBPassages.isolatedHeadings(all, links: try linksForTopic(id: topic))
                let hidden = isolated.intersection(rows.map(\.id))
                try visit(topic, hash, hidden)
            }
        }
    }
}

public extension Dictionary where Value == Int {
    func subtractingHiddenHeadings(_ hidden: [Key: Int]) -> Self {
        var totals = self
        for (id, count) in hidden where totals[id] != nil {
            totals[id] = Swift.max(0, totals[id, default: 0] - count)
        }
        return totals
    }
}
