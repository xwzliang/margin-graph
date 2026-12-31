import Foundation
import CoreGraphics

public struct DocumentFolder: Codable, Hashable, Sendable, Identifiable {
    public var id: UUID
    public var parentId: UUID?
    public var name: String
    public var createdAt: Date
    public var updatedAt: Date

    public init(id: UUID = UUID(), parentId: UUID? = nil, name: String, createdAt: Date = Date(), updatedAt: Date = Date()) {
        self.id = id
        self.parentId = parentId
        self.name = name
        self.createdAt = createdAt
        self.updatedAt = updatedAt
    }
}

public struct Document: Codable, Hashable, Sendable, Identifiable {
    public var id: UUID
    public var title: String
    public var filePath: String
    public var md5: String
    public var totalPages: Int
    public var lastVisited: Date?
    public var lastPageIndex: Int
    public var lastPageOffsetY: Double
    public var mindPanX: Double?
    public var mindPanY: Double?
    public var mindZoomScale: Double?
    public var documentType: String
    public var isMedia: Bool { documentType == "video" || documentType == "audio" }
    /// Replacing a rendered ebook PDF would leave it paired with an unrelated original.
    public var supportsPDFReplacement: Bool { documentType == "pdf" }
    public var folderId: UUID?

    public init(
        id: UUID = UUID(),
        title: String,
        filePath: String,
        md5: String,
        totalPages: Int,
        lastVisited: Date? = nil,
        lastPageIndex: Int = 0,
        lastPageOffsetY: Double = 0.0,
        mindPanX: Double? = nil,
        mindPanY: Double? = nil,
        mindZoomScale: Double? = nil,
        documentType: String = "pdf",
        folderId: UUID? = nil
    ) {
        self.id = id
        self.title = title
        self.filePath = filePath
        self.md5 = md5
        self.totalPages = totalPages
        self.lastVisited = lastVisited
        self.lastPageIndex = lastPageIndex
        self.lastPageOffsetY = lastPageOffsetY
        self.mindPanX = mindPanX
        self.mindPanY = mindPanY
        self.mindZoomScale = mindZoomScale
        self.documentType = documentType
        self.folderId = folderId
    }

    public static func stableUUID(_ raw: String) -> UUID {
        if let uuid = UUID(uuidString: raw) { return uuid }

        var a: UInt64 = 0xcbf29ce484222325
        var b: UInt64 = 0x84222325cbf29ce4
        for byte in raw.utf8 {
            a = (a ^ UInt64(byte)) &* 0x100000001b3
            b = (b ^ UInt64(byte)) &* 0x100000001b3
        }

        var bytes = withUnsafeBytes(of: a.bigEndian, Array.init)
            + withUnsafeBytes(of: b.bigEndian, Array.init)
        bytes[6] = (bytes[6] & 0x0f) | 0x40
        bytes[8] = (bytes[8] & 0x3f) | 0x80

        return UUID(uuid: (
            bytes[0], bytes[1], bytes[2], bytes[3],
            bytes[4], bytes[5], bytes[6], bytes[7],
            bytes[8], bytes[9], bytes[10], bytes[11],
            bytes[12], bytes[13], bytes[14], bytes[15]
        ))
    }
}

public struct Topic: Codable, Hashable, Sendable, Identifiable {
    public var id: UUID
    public var title: String
    public var bookMD5List: [String]
    public var createdAt: Date
    public var updatedAt: Date
    public var mindPanX: Double?
    public var mindPanY: Double?
    public var mindZoomScale: Double?
    public var lastDocumentMD5: String?

    static func displayTitle(_ title: String, id: UUID) -> String {
        let name = title.trimmingCharacters(in: .whitespacesAndNewlines)
        guard name.isEmpty || name.lowercased() == "(null)" else { return title }
        return "Untitled Notebook · " + id.uuidString.prefix(6)
    }

    // Preserve source identity even if the title, dates or book tabs change.
    public private(set) var marginNoteBackupID: String?

    static func backupStamp(_ raw: String?, for id: UUID) -> String? {
        guard let raw, raw.hasPrefix("BACKUP$") else { return nil }
        let parts = raw.split(separator: "$", omittingEmptySubsequences: false)
        guard parts.count == 3, UUID(uuidString: String(parts[1])) != nil,
              Document.stableUUID(raw) == id else { return nil }
        let stamp = parts[2].split(separator: "-", omittingEmptySubsequences: false)
        guard stamp.map(\.count) == [4, 2, 2, 2, 2, 2],
              stamp.allSatisfy({ $0.allSatisfy { $0.isASCII && $0.isNumber } }) else { return nil }
        return stamp.prefix(3).joined(separator: "-") + " " + stamp.suffix(3).joined(separator: ":")
    }

    public var isBackup: Bool { Self.backupStamp(marginNoteBackupID, for: id) != nil }

    public var displayTitle: String {
        let name = Self.displayTitle(title, id: id)
        guard let stamp = Self.backupStamp(marginNoteBackupID, for: id) else { return name }
        return "Backup \(stamp) · \(name)"
    }

    public var exportBasename: String {
        let name = title.replacingOccurrences(of: "/", with: "-").trimmingCharacters(in: .whitespacesAndNewlines)
        return name.isEmpty ? "Notebook" : name
    }

    public init(
        id: UUID = UUID(),
        title: String,
        bookMD5List: [String] = [],
        createdAt: Date = Date(),
        updatedAt: Date = Date(),
        mindPanX: Double? = nil,
        mindPanY: Double? = nil,
        mindZoomScale: Double? = nil,
        lastDocumentMD5: String? = nil,
        marginNoteBackupID: String? = nil
    ) {
        self.id = id
        self.title = title
        self.bookMD5List = bookMD5List
        self.createdAt = createdAt
        self.updatedAt = updatedAt
        self.mindPanX = mindPanX
        self.mindPanY = mindPanY
        self.mindZoomScale = mindZoomScale
        self.lastDocumentMD5 = lastDocumentMD5
        self.marginNoteBackupID = Self.backupStamp(marginNoteBackupID, for: id) == nil ? nil : marginNoteBackupID
    }
}

public struct CardDeck: Codable, Hashable, Sendable, Identifiable {
    public var id: UUID
    public var title: String
    public var createdAt: Date
    public var updatedAt: Date

    public init(id: UUID = UUID(), title: String, createdAt: Date = Date(), updatedAt: Date = Date()) {
        self.id = id
        self.title = title
        self.createdAt = createdAt
        self.updatedAt = updatedAt
    }
}

public struct HighlightRect: Codable, Hashable, Sendable {
    public var page: Int
    public var x: Double
    public var y: Double
    public var width: Double
    public var height: Double
    /// Optional closed capture outline in PDF page coordinates. The box
    /// remains a usable navigation anchor for readers predating lassos.
    public var lassoPoints: [CGPoint]?

    public init(page: Int, x: Double, y: Double, width: Double, height: Double) {
        self.page = page
        self.x = x
        self.y = y
        self.width = width
        self.height = height
    }
}

public struct ExcerptSegment: Codable, Hashable, Sendable, Identifiable {
    static func rangesOfPhrase(_ phrase: String, in text: String) -> [Range<String.Index>] {
        let clean = phrase.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !clean.isEmpty, !text.isEmpty else { return [] }

        func matchTokens(from input: String) -> [Range<String.Index>] {
            var found: [Range<String.Index>] = []
            let tokens = input.components(separatedBy: .whitespacesAndNewlines).filter { !$0.isEmpty }
            if !tokens.isEmpty {
                var tokenPatterns: [String] = []
                for t in tokens {
                    if t.hasSuffix("-") && t.count > 1 {
                        let base = String(t.dropLast())
                        tokenPatterns.append("(?:" + NSRegularExpression.escapedPattern(for: t) + "|" + NSRegularExpression.escapedPattern(for: base) + ")")
                    } else {
                        tokenPatterns.append(NSRegularExpression.escapedPattern(for: t))
                    }
                }
                let pattern = tokenPatterns.joined(separator: #"(?:-\s*|\s+)"#)
                if let regex = try? NSRegularExpression(pattern: pattern, options: [.caseInsensitive]) {
                    let fullRange = NSRange(text.startIndex..<text.endIndex, in: text)
                    let matches = regex.matches(in: text, options: [], range: fullRange)
                    for m in matches {
                        if let r = Range(m.range, in: text) {
                            found.append(r)
                        }
                    }
                }
            }
            return found
        }

        var result = matchTokens(from: clean)
        if result.isEmpty {
            let normalized = normalizedText(clean)
            if normalized != clean {
                result = matchTokens(from: normalized)
            }
        }
        if result.isEmpty {
            var searchRange = text.startIndex..<text.endIndex
            while let r = text.range(of: clean, options: .caseInsensitive, range: searchRange) {
                result.append(r)
                if r.upperBound < text.endIndex {
                    searchRange = r.upperBound..<text.endIndex
                } else {
                    break
                }
            }
        }
        return result
    }

    private static func canonicalEmphasisText(_ text: String) -> String {
        let lower = text.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        var out = ""
        out.reserveCapacity(lower.count)
        var skipWhitespace = false
        for scalar in lower.unicodeScalars {
            if scalar == "-" || scalar == "\u{00AD}" || scalar == "\u{2010}" || scalar == "\u{2011}" {
                skipWhitespace = true
                continue
            }
            if CharacterSet.whitespacesAndNewlines.contains(scalar) {
                if skipWhitespace { continue }
                if !out.isEmpty && !out.hasSuffix(" ") { out.append(" ") }
                continue
            }
            skipWhitespace = false
            out.unicodeScalars.append(scalar)
        }
        return out.trimmingCharacters(in: .whitespaces)
    }

    public static func emphasisMatches(_ lhs: String, _ rhs: String) -> Bool {
        let a = lhs.trimmingCharacters(in: .whitespacesAndNewlines)
        let b = rhs.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !a.isEmpty, !b.isEmpty else { return false }
        if a.caseInsensitiveCompare(b) == .orderedSame { return true }
        let normA = normalizedText(a)
        let normB = normalizedText(b)
        if normA.caseInsensitiveCompare(normB) == .orderedSame { return true }
        let canonA = canonicalEmphasisText(a)
        let canonB = canonicalEmphasisText(b)
        if !canonA.isEmpty && canonA == canonB { return true }
        return !rangesOfPhrase(a, in: b).isEmpty && !rangesOfPhrase(b, in: a).isEmpty
    }

    public static func matchingEmphasisPhrase(for text: String, in emphasisList: [String]) -> String? {
        let clean = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !clean.isEmpty else { return nil }
        if let exact = emphasisList.first(where: { emphasisMatches($0, clean) }) {
            return exact
        }
        return emphasisList.first(where: { !rangesOfPhrase(clean, in: $0).isEmpty })
    }

    static func normalizedText(_ rawText: String) -> String {
        let blocks = rawText.components(separatedBy: "\n\n")
        var normalizedBlocks: [String] = []
        for block in blocks {
            let lines = block.components(separatedBy: .newlines)
            var current: [String] = []
            for rawLine in lines {
                let line = rawLine.trimmingCharacters(in: .whitespaces)
                if line.isEmpty { continue }

                let isBullet = line.hasPrefix("- ") || line.hasPrefix("* ") || line.hasPrefix("• ") || line.hasPrefix("· ")
                let isNumbered = line.range(of: #"^\d+[\.\)]\s"#, options: .regularExpression) != nil

                if (isBullet || isNumbered) && !current.isEmpty {
                    normalizedBlocks.append(current.joined(separator: " "))
                    current.removeAll()
                }

                if let last = current.last, last.hasSuffix("-") {
                    current[current.count - 1] = String(last.dropLast()) + line
                } else {
                    current.append(line)
                }
            }
            if !current.isEmpty {
                normalizedBlocks.append(current.joined(separator: " "))
            }
        }
        return normalizedBlocks.joined(separator: "\n\n")
    }

    public var id: UUID
    public var text: String
    public var rects: [HighlightRect]

    public init(id: UUID = UUID(), text: String = "", rects: [HighlightRect] = []) {
        self.id = id
        self.text = text
        self.rects = rects
    }
}

public struct RichNoteComment: Codable, Hashable, Sendable {
    public var text: String
    public var rtf: Data

    public init(text: String, rtf: Data) {
        self.text = text
        self.rtf = rtf
    }

    static func matching(_ comments: [Self], in text: String) -> [Self]? {
        var start = text.startIndex
        let matches = comments.filter { comment in
            guard !comment.text.isEmpty, let range = text.range(of: comment.text, range: start..<text.endIndex) else {
                return false
            }
            start = range.upperBound
            return true
        }
        return matches.isEmpty ? nil : matches
    }
}

public struct NoteCard: Codable, Hashable, Sendable, Identifiable {
    public var id: UUID
    public var topicId: UUID
    public var bookMD5: String?
    public var title: String
    public var highlightText: String
    public var notesText: String
    public var richComments: [RichNoteComment]?
    public var groupNoteId: UUID?
    /// Explicit sibling order overrides source-page order only after a manual move.
    public var mapOrder: Int?
    /// Digests of original PDF regions and comments coalesced into this card.
    public var importedPDFMarks: [String]?
    /// Human-readable citation override. Never move a PDF or media anchor to edit this label.
    public var citationLocation: String?
    public var mindPos: CGPoint?
    public var mindLinks: [UUID]
    public var isFolded: Bool
    public var startPage: Int?
    public var endPage: Int?
    public var startPos: CGPoint?
    public var endPos: CGPoint?
    public var colorIndex: Int
    public var tags: [String]
    public var highlightPicHash: String?
    public var highlightRects: [HighlightRect]
    public var emphasisList: [String]
    public var emphasisRects: [HighlightRect]
    public var excerptSegments: [ExcerptSegment]
    public var mediaType: String
    public var videoStartTime: Double?
    public var videoEndTime: Double?
    public var createdAt: Date
    public var updatedAt: Date

    var heading: String {
        [title, highlightText, notesText].first { !$0.isEmpty } ?? "Untitled card"
    }

    /// The plain text used by Copy Note Content in the map and PDF reader.
    var clipboardContent: String {
        if !highlightText.isEmpty { return highlightText }
        return notesText.isEmpty ? title : notesText
    }

    public init(
        id: UUID = UUID(),
        topicId: UUID,
        bookMD5: String? = nil,
        title: String = "",
        highlightText: String = "",
        notesText: String = "",
        groupNoteId: UUID? = nil,
        mindPos: CGPoint? = nil,
        mindLinks: [UUID] = [],
        isFolded: Bool = false,
        startPage: Int? = nil,
        endPage: Int? = nil,
        startPos: CGPoint? = nil,
        endPos: CGPoint? = nil,
        colorIndex: Int = 0,
        tags: [String] = [],
        highlightPicHash: String? = nil,
        highlightRects: [HighlightRect] = [],
        emphasisList: [String] = [],
        emphasisRects: [HighlightRect] = [],
        excerptSegments: [ExcerptSegment] = [],
        mediaType: String = "pdf",
        videoStartTime: Double? = nil,
        videoEndTime: Double? = nil,
        createdAt: Date = Date(),
        updatedAt: Date = Date(),
        richComments: [RichNoteComment]? = nil
    ) {
        self.id = id
        self.topicId = topicId
        self.bookMD5 = bookMD5
        self.title = title
        self.highlightText = highlightText
        self.notesText = notesText
        self.richComments = richComments
        self.groupNoteId = groupNoteId
        self.mindPos = mindPos
        self.mindLinks = mindLinks
        self.isFolded = isFolded
        self.startPage = startPage
        self.endPage = endPage
        self.startPos = startPos
        self.endPos = endPos
        self.colorIndex = colorIndex
        self.tags = tags
        self.highlightPicHash = highlightPicHash
        self.highlightRects = highlightRects
        self.emphasisList = emphasisList
        self.emphasisRects = emphasisRects
        self.excerptSegments = excerptSegments
        self.mediaType = mediaType
        self.videoStartTime = videoStartTime
        self.videoEndTime = videoEndTime
        self.createdAt = createdAt
        self.updatedAt = updatedAt
    }

    /// EPUB ranges and page coordinates from a particular PDF layout aren't interchangeable.
    mutating func removePageAnchorsForReflow() {
        if highlightText.isEmpty {
            highlightText = excerptSegments.map(\.text).filter { !$0.isEmpty }.joined(separator: "\n")
        }
        startPage = nil
        endPage = nil
        startPos = nil
        endPos = nil
        highlightRects = []
        emphasisRects = []
        excerptSegments = []
    }

    public var effectiveSegments: [ExcerptSegment] {
        if !excerptSegments.isEmpty {
            return excerptSegments
        }
        if !highlightRects.isEmpty || !highlightText.isEmpty {
            return [ExcerptSegment(id: id, text: highlightText, rects: highlightRects)]
        }
        return []
    }

    public static func allDescendants(of cardId: UUID, in cards: [NoteCard]) -> [NoteCard] {
        let childrenByParent = Dictionary(grouping: cards.filter { $0.groupNoteId != nil }, by: { $0.groupNoteId! })
        var result: [NoteCard] = []
        var queue: [UUID] = [cardId]
        var visited: Set<UUID> = [cardId]

        var cursor = 0
        while cursor < queue.count {
            let parentId = queue[cursor]
            cursor += 1
            guard let children = childrenByParent[parentId] else { continue }
            for child in children where !visited.contains(child.id) {
                visited.insert(child.id)
                result.append(child)
                queue.append(child.id)
            }
        }
        return result
    }

    public func allDescendants(in cards: [NoteCard]) -> [NoteCard] {
        NoteCard.allDescendants(of: id, in: cards)
    }

    /// A book opened from a mixed notebook uses the same card identities as
    /// Study. Keep unassigned notes and leave stored relationships untouched.
    public static func forBook(_ hash: String, in cards: [NoteCard]) -> [NoteCard] {
        let normalized = hash.lowercased()
        return cards.filter { card in
            guard let source = card.bookMD5, !source.isEmpty else { return true }
            return source == hash || Database.bookHashesMatch(source.lowercased(), normalized)
        }
    }

    /// For MarginNote libraries, backups (.marginbackupall), or exports (.marginpkg),
    /// MarginNote often creates a top-level synthetic "document note card" that is the father
    /// of all other remaining note cards in the notebook.
    /// This method identifies if a single top-level root card exists and is the ancestor of
    /// ALL other remaining note cards in the topic. If so, it ignores that root card and
    /// promotes its direct children to top-level root cards (groupNoteId = nil).
    public static func filterMarginNoteDocumentRootCard(from cards: [NoteCard]) -> [NoteCard] {
        guard cards.count > 1 else { return cards }

        var result = cards
        var removedAny = true

        while removedAny {
            removedAny = false
            let currentCards = result
            // Isolated titles cannot own a document tree. Avoid traversing the
            // entire notebook once per standalone note.
            let parents = Set(currentCards.compactMap(\.groupNoteId))
            let candidates = currentCards.filter { card in
                (parents.contains(card.id) || !card.mindLinks.isEmpty ||
                 (card.mindPos?.x == 10000 && card.mindPos?.y == 10000)) &&
                card.groupNoteId == nil && card.mapOrder == nil && !MindMapLayers.isAnchor(card) &&
                card.highlightText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty &&
                card.notesText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty &&
                card.highlightRects.isEmpty &&
                card.startPage == nil &&
                card.highlightPicHash == nil
            }

            guard !candidates.isEmpty else { break }

            for rootCard in candidates {
                let otherCardsCount = currentCards.count - 1
                guard otherCardsCount > 0 else { continue }

                // Check groupNoteId tree hierarchy
                let descendants = allDescendants(of: rootCard.id, in: currentCards)
                let sameBookCards = (rootCard.bookMD5 != nil)
                    ? currentCards.filter { $0.bookMD5 == rootCard.bookMD5 && $0.id != rootCard.id }
                    : []

                let isGroupTreeRootOverall = descendants.count == otherCardsCount || (otherCardsCount >= 5 && Double(descendants.count) / Double(otherCardsCount) >= 0.8)
                let isGroupTreeRootPerBook = !sameBookCards.isEmpty && sameBookCards.count >= 3 &&
                    Double(descendants.filter { $0.bookMD5 == rootCard.bookMD5 }.count) / Double(sameBookCards.count) >= 0.8

                if isGroupTreeRootOverall || isGroupTreeRootPerBook {
                    // In group hierarchy, direct children have groupNoteId == rootCard.id, but no other card should treat it as child
                    let hasParent = currentCards.contains { $0.id != rootCard.id && $0.mindLinks.contains(rootCard.id) }
                    if !hasParent {
                        result = removeCardAndPromoteChildren(rootCard.id, from: currentCards)
                        removedAny = true
                        break
                    }
                }

                // Check mindLinks graph reachability
                let mindLinksMap = Dictionary(uniqueKeysWithValues: currentCards.map { ($0.id, $0.mindLinks) })
                var reachable = Set<UUID>()
                var queue: [UUID] = [rootCard.id]
                while !queue.isEmpty {
                    let curr = queue.removeFirst()
                    for target in mindLinksMap[curr] ?? [] where target != rootCard.id {
                        if reachable.insert(target).inserted {
                            queue.append(target)
                        }
                    }
                }

                let isMindLinksRootOverall = (reachable.count == otherCardsCount) || (otherCardsCount >= 5 && Double(reachable.count) / Double(otherCardsCount) >= 0.8)
                let reachableSameBook = sameBookCards.filter { reachable.contains($0.id) }
                let isMindLinksRootPerBook = !sameBookCards.isEmpty && sameBookCards.count >= 3 &&
                    (Double(reachableSameBook.count) / Double(sameBookCards.count) >= 0.8)

                let isTargetOfOther = currentCards.contains { $0.id != rootCard.id && ($0.mindLinks.contains(rootCard.id) || $0.groupNoteId == rootCard.id) }
                let isMarginNoteSyntheticRoot = !isTargetOfOther && (
                    (rootCard.mindPos?.x == 10000.0 && rootCard.mindPos?.y == 10000.0) ||
                    (rootCard.mindLinks.count >= 10) ||
                    (!sameBookCards.isEmpty && rootCard.mindLinks.count >= 5 && Double(reachableSameBook.count) / Double(sameBookCards.count) >= 0.05)
                )

                if isGroupTreeRootOverall || isGroupTreeRootPerBook || isMindLinksRootOverall || isMindLinksRootPerBook || isMarginNoteSyntheticRoot {
                    if !isTargetOfOther {
                        result = removeCardAndPromoteChildren(rootCard.id, from: currentCards)
                        removedAny = true
                        break
                    }
                }
            }
        }

        return result
    }

    private static func removeCardAndPromoteChildren(_ rootCardID: UUID, from cards: [NoteCard]) -> [NoteCard] {
        cards.compactMap { card in
            if card.id == rootCardID {
                return nil
            }
            var updated = card
            if updated.groupNoteId == rootCardID {
                updated.groupNoteId = nil
            }
            if updated.mindLinks.contains(rootCardID) {
                updated.mindLinks.removeAll { $0 == rootCardID }
            }
            return updated
        }
    }
}

public struct CardLink: Codable, Hashable, Sendable {
    public var id: UUID
    public var topicId: UUID
    public var sourceCardId: UUID
    public var targetCardId: UUID
    public var label: String?
    public var isBidirectional: Bool
    public enum Stroke: String, Codable, Sendable { case solid, dashed }
    // nil preserves legacy imported hierarchy edges and inline text links.
    public var stroke: Stroke?

    public init(id: UUID = UUID(), topicId: UUID, sourceCardId: UUID, targetCardId: UUID, label: String? = nil, isBidirectional: Bool = false, stroke: Stroke? = nil) {
        self.id = id
        self.topicId = topicId
        self.sourceCardId = sourceCardId
        self.targetCardId = targetCardId
        self.label = label
        self.isBidirectional = isBidirectional
        self.stroke = stroke
    }
}

public struct ReviewItem: Codable, Hashable, Sendable {
    public var cardId: UUID
    public var easeFactor: Double
    public var intervalDays: Int
    public var repetitions: Int
    public var dueDate: Date
    public var lastReviewed: Date?
    var memory: ReviewMemory?

    public init(cardId: UUID, easeFactor: Double = 2.5, intervalDays: Int = 0, repetitions: Int = 0, dueDate: Date = Date(), lastReviewed: Date? = nil) {
        self.cardId = cardId
        self.easeFactor = easeFactor
        self.intervalDays = intervalDays
        self.repetitions = repetitions
        self.dueDate = dueDate
        self.lastReviewed = lastReviewed
    }
}

public enum ToolbarOwner: String, Codable, Hashable, Sendable {
    case none
    case mindMap
    case pdf
}
