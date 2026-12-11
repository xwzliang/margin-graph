import PDFKit

public enum PDFHighlightResolver {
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
        let lines = full.selectionsByLine()
        guard !lines.isEmpty else { return point }

        var bestLine: PDFSelection?
        var minDy = CGFloat.infinity
        for line in lines {
            let b = line.bounds(for: page)
            if point.y >= b.minY - 4 && point.y <= b.maxY + 4 {
                bestLine = line
                break
            }
            let dy = abs(b.midY - point.y)
            if dy < minDy {
                minDy = dy
                bestLine = line
            }
        }
        if let bestLine {
            let b = bestLine.bounds(for: page)
            let clampedX = min(max(point.x, b.minX + 2), b.maxX - 2)
            return CGPoint(x: clampedX, y: b.midY)
        }
        return point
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
            return pStart.selection(from: pA, to: pB)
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
              let combined = selFirst.copy() as? PDFSelection else {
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

    static func lineRectsFromEndpoints(for card: NoteCard, in document: PDFDocument) -> [HighlightRect] {
        guard let page = card.startPage, let start = card.startPos, let end = card.endPos,
              page != (card.endPage ?? page) || start != end,
              start.x.isFinite, start.y.isFinite, end.x.isFinite, end.y.isFinite,
              let selection = selection(in: document, startPage: page, startPoint: start,
                                        endPage: card.endPage ?? page, endPoint: end) else { return [] }
        return lineRects(from: selection, document: document)
    }
}
