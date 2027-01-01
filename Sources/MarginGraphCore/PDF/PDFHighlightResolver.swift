import PDFKit

private extension Character {
    var isIdeograph: Bool { unicodeScalars.first?.properties.isIdeographic == true }
}

public extension PDFAnnotation {
    static let marginGraphTagKey = PDFAnnotationKey(rawValue: "/MarginGraphRole")

    /// Internal tag stored outside `contents` so PDFKit on macOS 27+ does not
    /// render a sticky-note bubble icon next to every highlight line.
    var marginGraphTag: String? {
        get { value(forAnnotationKey: Self.marginGraphTagKey) as? String }
        set {
            if let newValue {
                setValue(newValue, forAnnotationKey: Self.marginGraphTagKey)
            } else {
                removeValue(forAnnotationKey: Self.marginGraphTagKey)
            }
        }
    }

    var isMarginGraphAnnotation: Bool {
        marginGraphTag?.hasPrefix("MarginGraph-") == true
            || contents?.hasPrefix("MarginGraph-") == true
    }
}

extension HighlightRect {
    var lassoPath: CGPath? {
        guard let points = lassoPoints, (3...4096).contains(points.count) else { return nil }
        let box = CGRect(x: x, y: y, width: width, height: height).insetBy(dx: -0.01, dy: -0.01)
        guard points.allSatisfy({ $0.x.isFinite && $0.y.isFinite && box.contains($0) }) else { return nil }
        let path = CGMutablePath()
        path.addLines(between: points)
        path.closeSubpath()
        return path
    }

    func lassoAnnotation() -> PDFAnnotation? {
        guard let path = lassoPath else { return nil }
        let bounds = path.boundingBoxOfPath.insetBy(dx: -2, dy: -2)
        var translation = CGAffineTransform(translationX: -bounds.minX, y: -bounds.minY)
        guard let local = path.copy(using: &translation) else { return nil }
        let mark = PDFAnnotation(bounds: bounds, forType: .ink, withProperties: nil)
        let border = PDFBorder()
        border.lineWidth = 2
        mark.border = border
        #if os(macOS)
        mark.add(NSBezierPath(cgPath: local))
        #else
        mark.add(UIBezierPath(cgPath: local))
        #endif
        return mark
    }

    func handlePoint(start: Bool) -> CGPoint {
        // For tall legacy blocks, place the handles on the first and last lines.
        let lineY = height > 24 ? (start ? y + height - 11 : y + 11) : y + height / 2
        return CGPoint(x: start ? x : x + width, y: lineY)
    }
}

public enum PDFHighlightResolver {
    /// Find excerpts in one particular pagination. A page number from a different
    /// edition cannot disambiguate repeated wording, even on the same page.
    static func uniquePassages(_ excerpts: Set<String>, in document: PDFDocument,
                               onPage pageIndex: Int? = nil, within scope: Range<Int>? = nil) throws -> [String: [HighlightRect]] {
        let quotes = excerpts.filter { $0.unicodeScalars.contains(where: CharacterSet.alphanumerics.contains) }
        guard !quotes.isEmpty else { return [:] }

        // A transferred PDF can retain its page anchors even when the card
        // has no coordinates. Index that page just once for all its quotes.
        var indices = 0..<document.pageCount
        if let scope { indices = scope.clamped(to: indices) }
        if let pageIndex {
            guard indices.contains(pageIndex) else { return [:] }
            indices = pageIndex..<(pageIndex + 1)
        }
        var indexedPage: PassageText?
        // Keep one searchable copy of the text. Only reconstruct the UTF-16
        // offsets PDFKit needs for pages that actually contain a unique hit.
        var text = ""
        var pages: [(index: Int, range: NSRange)] = []
        for index in indices {
            try Task.checkCancellation()
            let content = autoreleasepool { document.page(at: index)?.string ?? "" }
            let parsed = PassageText(content, mapOffsets: pageIndex != nil)
            if pageIndex != nil { indexedPage = parsed }
            let page = parsed.text
            if page.isEmpty { continue }
            let separator = PassageText.needsSpace(text.last, page.first)
            if separator { text.append(" ") }
            let start = (pages.last.map { NSMaxRange($0.range) } ?? 0) + (separator ? 1 : 0)
            text.append(page)
            pages.append((index, NSRange(location: start, length: page.utf16.count)))
        }

        let searchable = text as NSString
        var results: [String: [HighlightRect]] = [:]
        for quote in quotes {
            try Task.checkCancellation()
            let needle = PassageText(quote, mapOffsets: false).text
            guard !needle.isEmpty else { continue }
            let hit = searchable.range(of: needle, options: .literal)
            guard hit.location != NSNotFound,
                  hit == searchable.range(of: needle, options: [.literal, .backwards]),
                  let bounds = Range(hit, in: text),
                  !PassageText.splitsWord(at: bounds.lowerBound, in: text),
                  !PassageText.splitsWord(at: bounds.upperBound, in: text) else { continue }
            var lines: [HighlightRect] = []
            for (index, range) in pages where NSIntersectionRange(hit, range).length > 0 {
                let overlap = NSIntersectionRange(hit, range)
                let local = NSRange(location: overlap.location - range.location, length: overlap.length)
                guard let page = document.page(at: index),
                      let parsed = indexedPage ?? page.string.map({ PassageText($0, mapOffsets: true) }),
                      let selection = parsed.selection(local, on: page) else {
                    lines.removeAll()
                    break
                }
                let rects = lineRects(from: selection, document: document)
                guard !rects.isEmpty else { lines.removeAll(); break }
                lines.append(contentsOf: rects)
            }
            if !lines.isEmpty { results[quote] = lines }
        }
        return results
    }

    private struct PassageText {
        var text = ""
        var offsets: [Int] = []

        // PDFKit inserts line breaks even between adjacent Chinese characters
        // and right before/after wrapped em/en-dashes.
        static func needsSpace(_ left: Character?, _ right: Character?) -> Bool {
            guard let left, let right else { return false }
            if left == "\u{2014}" || right == "\u{2014}" || left == "\u{2013}" || right == "\u{2013}" {
                return false
            }
            return !(left.isIdeograph && (right.isIdeograph || right.isPunctuation)
                     || left.isPunctuation && right.isIdeograph)
        }

        private static func fold(_ character: Character) -> String {
            switch character {
            case "\u{FB00}": return "ff"
            case "\u{FB01}": return "fi"
            case "\u{FB02}": return "fl"
            case "\u{FB03}": return "ffi"
            case "\u{FB04}": return "ffl"
            case "\u{FB05}", "\u{FB06}": return "st"
            default: return character.lowercased()
            }
        }

        static func splitsWord(at index: String.Index, in string: String) -> Bool {
            guard index > string.startIndex, index < string.endIndex else { return false }
            let a = string[string.index(before: index)], b = string[index]
            return !a.isIdeograph && !b.isIdeograph && (a.isLetter || a.isNumber) && (b.isLetter || b.isNumber)
        }

        init(_ raw: String, mapOffsets: Bool) {
            var offset = 0
            var space: Int?
            for character in raw {
                defer { offset += character.utf16.count }
                if character.isWhitespace { space = space ?? offset; continue }
                if character == "\u{00AD}" { continue }
                if let space, Self.needsSpace(text.last, character) {
                    text.append(" ")
                    if mapOffsets { offsets.append(space) }
                }
                space = nil
                let folded = Self.fold(character)
                text.append(folded)
                if mapOffsets { offsets.append(contentsOf: repeatElement(offset, count: folded.utf16.count)) }
            }
            if mapOffsets { offsets.append(space ?? offset) }
        }

        func selection(_ range: NSRange, on page: PDFPage) -> PDFSelection? {
            guard NSMaxRange(range) < offsets.count else { return nil }
            let start = offsets[range.location], end = offsets[NSMaxRange(range)]
            guard start < end, end <= page.numberOfCharacters,
                  let selection = page.selection(for: NSRange(location: start, length: end - start)),
                  let actual = selection.string,
                  PassageText(actual, mapOffsets: false).text == (text as NSString).substring(with: range)
            else { return nil }
            return selection
        }
    }

    static func handleDimensions(for lineHeight: CGFloat) -> (stemWidth: CGFloat, stemHeight: CGFloat, knobRadius: CGFloat, knobSize: CGFloat) {
        let ratio: CGFloat = 1.2
        let rawHeight = lineHeight > 0 ? min(lineHeight, 28.0) : 14.0
        let stemHeight = max(12.0, rawHeight * ratio)
        let stemWidth: CGFloat = 2.0
        let knobRadius: CGFloat = 3.2
        return (stemWidth, stemHeight, knobRadius, knobRadius)
    }

    public static func sortInReadingOrder(_ rects: [HighlightRect]) -> [HighlightRect] {
        rects.sorted { r1, r2 in
            if r1.page != r2.page {
                return r1.page < r2.page
            }
            if abs(r1.y - r2.y) > 4.0 {
                return r1.y > r2.y
            }
            return r1.x < r2.x
        }
    }

    public static func mergeContiguousLineRects(_ rects: [HighlightRect]) -> [HighlightRect] {
        let sorted = sortInReadingOrder(deduplicate(rects))
        guard !sorted.isEmpty else { return [] }
        var merged: [HighlightRect] = []
        for r in sorted {
            guard let last = merged.last else {
                merged.append(r)
                continue
            }
            if last.page == r.page && abs(last.y - r.y) <= 4.0 && abs(last.height - r.height) <= 6.0 {
                let lastMaxX = last.x + last.width
                if r.x <= lastMaxX + 14.0 && (r.x + r.width) >= last.x {
                    let newX = min(last.x, r.x)
                    let newMaxX = max(lastMaxX, r.x + r.width)
                    let newY = min(last.y, r.y)
                    let newH = max(last.height, r.height)
                    merged[merged.count - 1] = HighlightRect(
                        page: last.page,
                        x: newX,
                        y: newY,
                        width: newMaxX - newX,
                        height: newH
                    )
                    continue
                }
            }
            merged.append(r)
        }
        return merged
    }

    public static func deduplicate(_ rects: [HighlightRect]) -> [HighlightRect] {
        var seen = Set<String>()
        var result: [HighlightRect] = []
        for r in rects {
            guard let y = Int(exactly: (r.y / 2).rounded()),
                  let x = Int(exactly: (r.x / 4).rounded()),
                  let width = Int(exactly: (r.width / 4).rounded()) else { continue }
            let key = "\(r.page)_\(y)_\(x)_\(width)"
            if seen.insert(key).inserted {
                result.append(r)
            }
        }
        return sortInReadingOrder(result)
    }

    public static func clampToLine(on page: PDFPage, point: CGPoint) -> CGPoint {
        guard let full = page.selection(for: page.bounds(for: .cropBox)) else { return point }
        let lines = full.selectionsByLine().compactMap { line -> CGRect? in
            let b = line.bounds(for: page)
            return (!b.isNull && !b.isEmpty && b.width > 0 && b.height > 0) ? b : nil
        }
        guard !lines.isEmpty else { return point }
        return clampPoint(point, toLineBounds: lines, bottomMarginSnapToEnd: true)
    }

    /// Clamps `point` (in PDF page coordinates) onto the nearest readable line rect
    /// in `lines`. Points in the blank bottom margin below the last line snap cleanly
    /// onto that line so PDFKit's `selection(from:to:)` never collapses to `nil`.
    public static func clampPoint(
        _ point: CGPoint,
        toLineBounds lines: [CGRect],
        bottomMarginSnapToEnd: Bool = true
    ) -> CGPoint {
        guard !lines.isEmpty else { return point }
        guard let bottomLine = lines.min(by: {
            $0.minY == $1.minY ? $0.maxX > $1.maxX : $0.minY < $1.minY
        }),
        let topLine = lines.max(by: {
            $0.maxY == $1.maxY ? $0.minX < $1.minX : $0.maxY < $1.maxY
        }) else {
            return point
        }

        // Below all readable text (bottom blank margin): clamp onto the last line.
        // If dragged far below the last line (> 1.5x line height) or past its right edge,
        // place the endpoint slightly past `maxX` so PDFKit includes any narrow trailing
        // punctuation glyph (`.`, `!`, `?`, `)`, quotes) rather than stopping at its midpoint.
        if point.y < bottomLine.minY {
            let inset = min(0.5, bottomLine.width * 0.25)
            let distanceBelow = bottomLine.minY - point.y
            let snapToEnd = bottomMarginSnapToEnd && distanceBelow > max(18.0, bottomLine.height * 1.5)
            let clampedX: CGFloat
            if snapToEnd || point.x >= bottomLine.maxX {
                clampedX = bottomLine.maxX + 1.0
            } else {
                clampedX = max(point.x, bottomLine.minX + inset)
            }
            return CGPoint(x: clampedX, y: bottomLine.midY)
        }

        // Above all readable text (top blank margin): clamp onto the first line.
        if point.y > topLine.maxY {
            let inset = min(0.5, topLine.width * 0.25)
            let clampedX = min(max(point.x, topLine.minX + inset), topLine.maxX - inset)
            return CGPoint(x: clampedX, y: topLine.midY)
        }

        // Step 1: Match the exact vertical band `[minY, maxY]` with NO inflation so a
        // wide full line above never steals points inside a short line below (such as a
        // short final line `"studies."` with tight leading). When two matched lines are
        // side-by-side columns (non-overlapping X and similar midY), pick the closer
        // column horizontally. When they are stacked lines with slightly overlapping
        // font bounding boxes, pick the one closest vertically (`midY`).
        let exactBand = lines.filter { point.y >= $0.minY && point.y <= $0.maxY }
        let target: CGRect
        if !exactBand.isEmpty {
            target = exactBand.min(by: { a, b in
                let horizontallyDisjoint = a.maxX <= b.minX || b.maxX <= a.minX
                let sameRow = abs(a.midY - b.midY) <= min(a.height, b.height) * 0.5
                if horizontallyDisjoint && sameRow {
                    let dxA = point.x < a.minX ? a.minX - point.x : (point.x > a.maxX ? point.x - a.maxX : 0)
                    let dxB = point.x < b.minX ? b.minX - point.x : (point.x > b.maxX ? point.x - b.maxX : 0)
                    return dxA == dxB ? abs(a.midY - point.y) < abs(b.midY - point.y) : dxA < dxB
                }
                let dyA = abs(a.midY - point.y)
                let dyB = abs(b.midY - point.y)
                if abs(dyA - dyB) > 0.5 { return dyA < dyB }
                let dxA = point.x < a.minX ? a.minX - point.x : (point.x > a.maxX ? point.x - a.maxX : 0)
                let dxB = point.x < b.minX ? b.minX - point.x : (point.x > b.maxX ? point.x - b.maxX : 0)
                return dxA < dxB
            })!
        } else {
            // Step 2: Inter-line gap — pick the vertically nearest line first so a wide
            // line above does not win purely because its horizontal span covers `point.x`.
            target = lines.min(by: { a, b in
                let dyA = abs(a.midY - point.y)
                let dyB = abs(b.midY - point.y)
                if abs(dyA - dyB) > 0.5 { return dyA < dyB }
                let dxA = point.x < a.minX ? a.minX - point.x : (point.x > a.maxX ? point.x - a.maxX : 0)
                let dxB = point.x < b.minX ? b.minX - point.x : (point.x > b.maxX ? point.x - b.maxX : 0)
                return dxA < dxB
            })!
        }

        let inset = min(0.5, target.width * 0.25)
        let clampedX: CGFloat
        if point.x >= target.maxX {
            clampedX = target.maxX + 1.0
        } else {
            clampedX = max(point.x, target.minX + inset)
        }
        return CGPoint(x: clampedX, y: target.midY)
    }

    private static let trailingBoundaryPunctuation: Set<Character> = [
        ".", ",", ";", ":", "!", "?",
        "。", "，", "；", "：", "！", "？", "、",
        ")", "）", "]", "】", "”", "’"
    ]

    /// Trims leading whitespace/newlines and any leading glyph (or narrow
    /// trailing punctuation mark) whose position lies before `startPoint` so
    /// selections started right before a word never pull in the preceding
    /// space or period.
    public static func trimmingLeadingBoundary(
        _ selection: PDFSelection,
        startPoint: CGPoint? = nil
    ) -> PDFSelection {
        guard let firstPage = selection.pages.first else { return selection }
        let rawText = selection.string ?? ""
        guard let firstChar = rawText.first else { return selection }
        let startsWithWhitespace = firstChar.isWhitespace || firstChar.isNewline
        let startsWithTrailingPunct = trailingBoundaryPunctuation.contains(firstChar)
        if !startsWithWhitespace && !startsWithTrailingPunct {
            guard let startPoint else { return selection }
            if let firstLine = selection.selectionsByLine().first {
                let lb = firstLine.bounds(for: firstPage)
                if !lb.isNull, !lb.isEmpty, lb.minX > startPoint.x + 0.1 {
                    return selection
                }
            }
        }
        let rangeCount = selection.numberOfTextRanges(on: firstPage)
        guard rangeCount > 0 else { return selection }

        let pageString = (firstPage.string ?? "") as NSString
        let firstRange = selection.range(at: 0, on: firstPage)
        guard firstRange.location != NSNotFound,
              firstRange.length > 0,
              NSMaxRange(firstRange) <= pageString.length else {
            return selection
        }

        let endLoc = NSMaxRange(firstRange)
        var loc = firstRange.location
        while loc < endLoc {
            let composed = pageString.rangeOfComposedCharacterSequence(at: loc)
            guard NSMaxRange(composed) <= endLoc else { break }
            let chStr = pageString.substring(with: composed)
            if chStr.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                loc = NSMaxRange(composed)
                continue
            }
            if let startPoint,
               let charBounds = firstPage.selection(for: composed)?.bounds(for: firstPage),
               !charBounds.isNull, !charBounds.isEmpty,
               abs(charBounds.midY - startPoint.y) <= max(6.0, charBounds.height * 0.75) {
                let isPastGlyph = charBounds.maxX <= startPoint.x + 0.1
                let isPastTrailingPunct = chStr.count == 1
                    && chStr.first.map { trailingBoundaryPunctuation.contains($0) } == true
                    && charBounds.midX <= startPoint.x
                if isPastGlyph || isPastTrailingPunct {
                    loc = NSMaxRange(composed)
                    continue
                }
            }
            break
        }

        guard loc > firstRange.location else { return selection }

        let hasRemainder = loc < endLoc || rangeCount > 1 || selection.pages.count > 1
        guard hasRemainder else { return selection }

        let rebuilt: PDFSelection
        if loc < endLoc, let head = firstPage.selection(for: NSRange(location: loc, length: endLoc - loc))?.copy() as? PDFSelection {
            rebuilt = head
        } else {
            rebuilt = PDFSelection(document: firstPage.document ?? PDFDocument())
        }

        for i in 1..<rangeCount {
            let r = selection.range(at: i, on: firstPage)
            if r.location != NSNotFound, r.length > 0, let part = firstPage.selection(for: r) {
                rebuilt.add(part)
            }
        }
        for page in selection.pages.dropFirst() {
            let rc = selection.numberOfTextRanges(on: page)
            for i in 0..<rc {
                let r = selection.range(at: i, on: page)
                if r.location != NSNotFound, r.length > 0, let part = page.selection(for: r) {
                    rebuilt.add(part)
                }
            }
        }

        guard let text = rebuilt.string,
              !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            return selection
        }
        return rebuilt
    }

    /// Resolves the initial word selection for a drag starting at `pagePoint`.
    /// Uses `selectionForWord(at:)` and `range(at: 0, on:)` exclusively — never
    /// `characterIndex(at:)` or `characterBounds(at:)`, which Apple PDFKit can
    /// misalign by line-break counts on wrapped paragraphs.
    /// When the pointer lands in whitespace, past a single glyph's right edge,
    /// or on the right half of trailing punctuation (such as `. ` before `The`),
    /// this advances to the next non-whitespace word on the same line instead
    /// of pulling in the preceding character or falling back to the whole line.
    public static func wordSelectionForDragStart(
        on page: PDFPage,
        at pagePoint: CGPoint,
        initialWord: PDFSelection? = nil,
        filter: (PDFSelection?) -> PDFSelection? = { $0 }
    ) -> PDFSelection? {
        let filteredDirect: PDFSelection
        if let initialWord {
            filteredDirect = initialWord
        } else {
            guard let direct = page.selectionForWord(at: pagePoint),
                  let filtered = filter(direct) else {
                return nil
            }
            filteredDirect = filtered
        }

        let directStr = filteredDirect.string ?? ""
        let trimmed = directStr.trimmingCharacters(in: .whitespacesAndNewlines)
        let baseBounds = filteredDirect.bounds(for: page)
        let isWhitespace = trimmed.isEmpty
        let isSingleChar = trimmed.count == 1
        let isTrailingPunct = isSingleChar
            && trimmed.first.map { trailingBoundaryPunctuation.contains($0) } == true
        let isPastSingleGlyph = !baseBounds.isNull && !baseBounds.isEmpty
            && !isWhitespace && isSingleChar
            && abs(baseBounds.midY - pagePoint.y) <= max(6.0, baseBounds.height * 0.75)
            && baseBounds.maxX <= pagePoint.x + 0.1
        let isPastTrailingPunct = !baseBounds.isNull && !baseBounds.isEmpty
            && isTrailingPunct
            && abs(baseBounds.midY - pagePoint.y) <= max(6.0, baseBounds.height * 0.75)
            && baseBounds.midX <= pagePoint.x

        if isWhitespace || isPastSingleGlyph || isPastTrailingPunct {
            let pageString = (page.string ?? "") as NSString
            if filteredDirect.numberOfTextRanges(on: page) > 0 {
                let wordRange = filteredDirect.range(at: 0, on: page)
                if wordRange.location != NSNotFound,
                   wordRange.length > 0,
                   NSMaxRange(wordRange) <= pageString.length {
                    var nextLoc = NSMaxRange(wordRange)
                    while nextLoc < pageString.length {
                        let r = pageString.rangeOfComposedCharacterSequence(at: nextLoc)
                        let s = pageString.substring(with: r)
                        guard let charSel = page.selection(for: r) else { break }
                        let b = charSel.bounds(for: page)
                        guard !b.isNull, !b.isEmpty,
                              abs(b.midY - baseBounds.midY) <= max(6.0, baseBounds.height * 0.65),
                              b.minX >= baseBounds.minX - 1.0 else {
                            break
                        }
                        if s.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                            nextLoc = NSMaxRange(r)
                            continue
                        }
                        let anchor = CGPoint(x: b.midX, y: b.midY)
                        if let word = filter(page.selectionForWord(at: anchor)),
                           let ws = word.string,
                           !ws.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                            return trimmingLeadingBoundary(word, startPoint: pagePoint)
                        }
                        if let filteredChar = filter(charSel),
                           let cs = filteredChar.string,
                           !cs.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                            return filteredChar
                        }
                        break
                    }
                }
            }
            if isWhitespace {
                return nil
            }
        }

        guard !trimmed.isEmpty else { return nil }
        return trimmingLeadingBoundary(filteredDirect, startPoint: pagePoint)
    }

    public static func selection(
        in document: PDFDocument,
        startPage: Int,
        startPoint: CGPoint,
        endPage: Int,
        endPoint: CGPoint
    ) -> PDFSelection? {
        guard startPage >= 0, startPage < document.pageCount,
              endPage >= 0, endPage < document.pageCount,
              let pStart = document.page(at: startPage),
              let pEnd = document.page(at: endPage) else { return nil }

        if startPage == endPage {
            let clampedStart = clampToLine(on: pStart, point: startPoint)
            let clampedEnd = clampToLine(on: pStart, point: endPoint)
            let isForward: Bool
            if abs(clampedStart.y - clampedEnd.y) > 6 {
                isForward = clampedStart.y > clampedEnd.y
            } else {
                isForward = clampedStart.x <= clampedEnd.x
            }
            let pA = isForward ? clampedStart : clampedEnd
            let pB = isForward ? clampedEnd : clampedStart
            guard let raw = pStart.selection(from: pA, to: pB) else { return nil }
            return trimmingLeadingBoundary(raw, startPoint: pA)
        }

        let forward = startPage < endPage
        let firstPage = forward ? pStart : pEnd
        let firstPoint = forward ? startPoint : endPoint
        let lastPage = forward ? pEnd : pStart
        let lastPoint = forward ? endPoint : startPoint
        let idxFirst = forward ? startPage : endPage
        let idxLast = forward ? endPage : startPage

        let clampedStart = clampToLine(on: firstPage, point: firstPoint)
        let clampedEnd = clampToLine(on: lastPage, point: lastPoint)

        var endOfFirstPage = CGPoint(x: firstPage.bounds(for: .cropBox).maxX - 5, y: firstPage.bounds(for: .cropBox).minY + 5)
        if let fullFirst = firstPage.selection(for: firstPage.bounds(for: .cropBox)),
           let lastLine = fullFirst.selectionsByLine().last {
            let lb = lastLine.bounds(for: firstPage)
            endOfFirstPage = CGPoint(x: lb.maxX - 2, y: lb.midY)
        }

        guard let selFirst = firstPage.selection(from: clampedStart, to: endOfFirstPage),
              let combined = trimmingLeadingBoundary(selFirst, startPoint: clampedStart).copy() as? PDFSelection else {
            return nil
        }

        if idxLast > idxFirst + 1 {
            for midIdx in (idxFirst + 1)..<idxLast {
                guard let midPage = document.page(at: midIdx) else { continue }
                if let fullSel = midPage.selection(for: midPage.bounds(for: .cropBox)) {
                    combined.add(fullSel)
                }
            }
        }

        var startOfLastPage = CGPoint(x: lastPage.bounds(for: .cropBox).minX + 5, y: lastPage.bounds(for: .cropBox).maxY - 5)
        if let fullLast = lastPage.selection(for: lastPage.bounds(for: .cropBox)),
           let firstLine = fullLast.selectionsByLine().first {
            let fb = firstLine.bounds(for: lastPage)
            startOfLastPage = CGPoint(x: fb.minX + 2, y: fb.midY)
        }

        if let selLast = lastPage.selection(from: startOfLastPage, to: clampedEnd) {
            combined.add(selLast)
        }

        return combined
    }

    static func lineRects(from selection: PDFSelection, document: PDFDocument) -> [HighlightRect] {
        var result: [HighlightRect] = []
        let lines = selection.selectionsByLine()
        for line in lines {
            for page in line.pages {
                let pageIndex = document.index(for: page)
                guard pageIndex != NSNotFound else { continue }
                let bounds = line.bounds(for: page)
                guard bounds.width > 0, bounds.height > 0 else { continue }
                result.append(HighlightRect(
                    page: pageIndex,
                    x: bounds.minX,
                    y: bounds.minY,
                    width: bounds.width,
                    height: bounds.height
                ))
            }
        }
        return deduplicate(result)
    }

    public static func expandBlockRectsIfNeeded(_ rects: [HighlightRect], in document: PDFDocument) -> [HighlightRect] {
        var result: [HighlightRect] = []
        for r in rects {
            guard r.page >= 0, r.page < document.pageCount,
                  let page = document.page(at: r.page) else {
                result.append(r)
                continue
            }
            // If the rect is tall enough to contain multiple lines (height > 20), extract individual text lines
            if r.lassoPoints == nil && r.height > 20.0 {
                let box = CGRect(x: r.x, y: r.y, width: r.width, height: r.height).insetBy(dx: -2, dy: -2)
                if let sel = page.selection(for: box) {
                    let subLines = lineRects(from: sel, document: document)
                    if subLines.count > 1 || (subLines.count == 1 && subLines[0].height < r.height * 0.7) {
                        result.append(contentsOf: subLines)
                        continue
                    }
                }
            }
            result.append(r)
        }
        return sortInReadingOrder(result)
    }

    static func selectionFromEndpoints(for card: NoteCard, in document: PDFDocument) -> PDFSelection? {
        guard let page = card.startPage, let start = card.startPos, let end = card.endPos,
              page != (card.endPage ?? page) || start != end,
              start.x.isFinite, start.y.isFinite, end.x.isFinite, end.y.isFinite else { return nil }
        return selection(in: document, startPage: page, startPoint: start,
                         endPage: card.endPage ?? page, endPoint: end)
    }

    static func lineRectsFromEndpoints(for card: NoteCard, in document: PDFDocument) -> [HighlightRect] {
        guard let selection = selectionFromEndpoints(for: card, in: document) else { return [] }
        return lineRects(from: selection, document: document)
    }

    public struct PhysicalLine {
        public var text: String
        public var bounds: CGRect
        public var page: PDFPage

        public init(text: String, bounds: CGRect, page: PDFPage) {
            self.text = text
            self.bounds = bounds
            self.page = page
        }
    }

    public static func groupPhysicalLines(_ selections: [PDFSelection]) -> [PhysicalLine] {
        var rawChunks: [(page: PDFPage, bounds: CGRect, text: String)] = []
        for sel in selections {
            guard let p = sel.pages.first, let t = sel.string else { continue }
            let b = sel.bounds(for: p)
            rawChunks.append((page: p, bounds: b, text: t))
        }

        var lines: [PhysicalLine] = []
        for chunk in rawChunks {
            if let idx = lines.lastIndex(where: {
                $0.page === chunk.page && abs($0.bounds.midY - chunk.bounds.midY) < 3.0
            }) {
                var line = lines[idx]
                let leftToRight = line.bounds.minX <= chunk.bounds.minX
                let firstText = leftToRight ? line.text : chunk.text
                let secondText = leftToRight ? chunk.text : line.text

                let joinedText: String
                if firstText.hasSuffix("-") && !firstText.hasSuffix("--") {
                    joinedText = firstText + secondText
                } else if firstText.hasSuffix(" ") || secondText.hasPrefix(" ") {
                    joinedText = firstText + secondText
                } else {
                    joinedText = firstText + " " + secondText
                }

                line.text = joinedText
                line.bounds = line.bounds.union(chunk.bounds)
                lines[idx] = line
            } else {
                lines.append(PhysicalLine(text: chunk.text, bounds: chunk.bounds, page: chunk.page))
            }
        }
        return lines
    }

    public static func buildParagraphs(from lines: [PhysicalLine], fallbackRaw: String) -> String {
        guard !lines.isEmpty else { return normalizeExcerptParagraphs(fallbackRaw) }

        let minXs = lines.map { $0.bounds.minX }.sorted()
        let baseMinX = minXs[Int(Double(minXs.count) * 0.2)]
        let maxXs = lines.map { $0.bounds.maxX }.sorted()
        let baseMaxX = maxXs[Int(Double(maxXs.count) * 0.8)]

        var dyList: [CGFloat] = []
        for i in 1..<lines.count {
            if lines[i].page === lines[i-1].page {
                let dy = lines[i-1].bounds.midY - lines[i].bounds.midY
                if dy > 5 && dy < 60 {
                    dyList.append(dy)
                }
            }
        }
        let normalDy = dyList.sorted().isEmpty ? 18.0 : dyList.sorted()[dyList.count / 2]

        var paragraphs: [String] = []
        var currentLines: [String] = []

        func flush() {
            if !currentLines.isEmpty {
                paragraphs.append(currentLines.joined(separator: " "))
                currentLines.removeAll()
            }
        }

        for i in 0..<lines.count {
            let line = lines[i]
            let raw = line.text
                .components(separatedBy: .newlines)
                .map { $0.trimmingCharacters(in: .whitespaces) }
                .filter { !$0.isEmpty }
                .joined(separator: " ")
            if raw.isEmpty {
                flush()
                continue
            }

            if i > 0 {
                let prev = lines[i - 1]
                let prevText = prev.text.trimmingCharacters(in: .whitespacesAndNewlines)

                var isNewParagraph = false

                // 1. Check vertical gap
                if line.page === prev.page {
                    let dy = prev.bounds.midY - line.bounds.midY
                    if dy > normalDy * 1.42 {
                        isNewParagraph = true
                    }
                }

                // 2. Check bullet / numbered list
                let isBullet = raw.hasPrefix("- ") || raw.hasPrefix("* ") || raw.hasPrefix("• ") || raw.hasPrefix("· ")
                let isNumbered = raw.range(of: #"^\d+[\.\)]\s"#, options: .regularExpression) != nil
                if isBullet || isNumbered {
                    isNewParagraph = true
                }

                // 3. Check indent + short previous line + sentence end
                let prevEndsWithPunct = prevText.hasSuffix(".") || prevText.hasSuffix("!") || prevText.hasSuffix("?") || prevText.hasSuffix("”") || prevText.hasSuffix("\"")
                let prevEndedShort = prev.bounds.maxX < baseMaxX - 22.0
                let currIndented = line.bounds.minX > baseMinX + 10.0

                if prevEndsWithPunct && prevEndedShort && currIndented {
                    isNewParagraph = true
                }

                if isNewParagraph {
                    flush()
                }
            }

            if let last = currentLines.last, last.hasSuffix("-") && !last.hasSuffix("--") {
                currentLines[currentLines.count - 1] = String(last.dropLast()) + raw
            } else {
                currentLines.append(raw)
            }
        }
        flush()

        return paragraphs.joined(separator: "\n\n")
    }

    public static func normalizeExcerptParagraphs(_ selection: PDFSelection) -> String {
        let lines = selection.selectionsByLine()
        let rawText = selection.string ?? ""

        guard !lines.isEmpty else {
            return normalizeExcerptParagraphs(rawText)
        }

        let physicalLines = groupPhysicalLines(lines)
        return buildParagraphs(from: physicalLines, fallbackRaw: rawText)
    }

    public static func normalizeExcerptParagraphs(_ rawText: String) -> String {
        ExcerptSegment.normalizedText(rawText)
    }

    /// Extends a multi-word PDF selection to include an immediately following
    /// sentence-ending punctuation mark (and optional closing quote) on the
    /// same physical line when the user's handle drag stops just short of the
    /// narrow terminal glyph (e.g. a period at the end of a paragraph).
    public static func includingTrailingSentencePunctuation(_ selection: PDFSelection) -> PDFSelection? {
        guard let raw = selection.string else { return nil }
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        // Leave single-word lookups untouched; only snap multi-word passages.
        guard trimmed.count >= 8, trimmed.contains(where: { $0.isWhitespace }) || trimmed.count >= 16 else {
            return nil
        }
        let terminals: Set<Character> = [".", "!", "?", "。", "！", "？"]
        let closers: Set<Character> = ["”", "\"", "’", "'", ")", "）", "」", "』", "》"]
        if let last = trimmed.last, terminals.contains(last) || closers.contains(last) {
            return nil
        }
        let origLines = selection.selectionsByLine()
        guard !origLines.isEmpty, let probe = selection.copy() as? PDFSelection else { return nil }
        probe.extend(atEnd: 1)
        guard let afterOne = probe.string,
              afterOne.count == raw.count + 1,
              afterOne.hasPrefix(raw),
              let punct = afterOne.last,
              terminals.contains(punct),
              probe.selectionsByLine().count == origLines.count else {
            return nil
        }
        // Check if a closing quote immediately follows the terminal punctuation on the same line.
        var extended = probe
        if let quoteProbe = probe.copy() as? PDFSelection {
            quoteProbe.extend(atEnd: 1)
            if let afterTwo = quoteProbe.string,
               afterTwo.count == afterOne.count + 1,
               afterTwo.hasPrefix(afterOne),
               let nextChar = afterTwo.last {
                if closers.contains(nextChar), quoteProbe.selectionsByLine().count == origLines.count {
                    extended = quoteProbe
                } else if !nextChar.isWhitespace && !nextChar.isNewline {
                    // Mid-token period (e.g. "P.O.V." or "example.com") — do not snap.
                    return nil
                }
            }
        }
        return extended
    }
}
