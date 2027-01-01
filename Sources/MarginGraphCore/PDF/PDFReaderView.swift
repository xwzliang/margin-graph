import SwiftUI
import AppKit
import PDFKit
import QuartzCore

/// PDFKit owns the annotations. Track only overlays installed by this reader,
/// including across SwiftUI view recreation for the same open document.
/// Selecting a card must never fault in every page of a large or remote PDF.
@MainActor
final class ReaderAnnotations {
    enum Kind { case base, handle, pendingHandle, pending, bracket, drag, emphasis }
    private static let documents = NSMapTable<PDFDocument, ReaderAnnotations>.weakToStrongObjects()
    private var groups: [Kind: NSHashTable<PDFAnnotation>] = [:]

    static func add(_ annotation: PDFAnnotation, to page: PDFPage, as kind: Kind) {
        guard let document = page.document else { return }
        let index: ReaderAnnotations
        if let current = documents.object(forKey: document) {
            index = current
        } else {
            index = ReaderAnnotations()
            documents.setObject(index, forKey: document)
        }
        page.addAnnotation(annotation)
        if index.groups[kind] == nil { index.groups[kind] = .weakObjects() }
        index.groups[kind]?.add(annotation)
    }

    static func clear(_ kinds: Kind..., in document: PDFDocument) {
        guard let index = documents.object(forKey: document) else { return }
        for kind in kinds {
            guard let annotations = index.groups.removeValue(forKey: kind) else { continue }
            for annotation in annotations.allObjects {
                if let page = annotation.page, page.document === document {
                    page.removeAnnotation(annotation)
                }
            }
        }
    }
}

public enum PDFSelectionTool: String, CaseIterable, Identifiable, Sendable {
    case textSelection
    case rectMarquee

    public var id: String { rawValue }
}

public struct PDFJumpTarget: Equatable, Sendable {
    public var id: UUID
    public var pageIndex: Int
    public var bounds: CGRect

    public init(id: UUID = UUID(), pageIndex: Int, bounds: CGRect) {
        self.id = id
        self.pageIndex = pageIndex
        self.bounds = bounds
    }

    public static func == (lhs: PDFJumpTarget, rhs: PDFJumpTarget) -> Bool {
        lhs.id == rhs.id && lhs.pageIndex == rhs.pageIndex && lhs.bounds == rhs.bounds
    }
}

public final class CursorHandleAnnotation: PDFAnnotation {
    public var isStart: Bool = true
    public var fillColor: NSColor = MarginNoteTheme.nsCursorColor {
        didSet {
            self.color = fillColor
            self.interiorColor = fillColor
        }
    }
    public var stemWidth: CGFloat = 2.0
    public var stemHeight: CGFloat = 16.0
    public var knobRadius: CGFloat = 3.2

    public override init(bounds: CGRect, forType type: PDFAnnotationSubtype, withProperties properties: [AnyHashable : Any]?) {
        super.init(bounds: bounds, forType: .square, withProperties: properties)
        self.color = fillColor
        self.interiorColor = fillColor
        let border = PDFBorder()
        border.lineWidth = 0
        self.border = border
    }

    public required init?(coder: NSCoder) {
        super.init(coder: coder)
        self.color = fillColor
        self.interiorColor = fillColor
        let border = PDFBorder()
        border.lineWidth = 0
        self.border = border
    }

    public override func draw(with box: PDFDisplayBox, in context: CGContext) {
        // Selection cursors are rendered exclusively by SelectionCursorOverlayView directly in view space.
        // This guarantees handles are never obscured by PDF text, scanned bitmaps, OCR layers, or highlight annotations,
        // and eliminates PDFKit annotation tile clipping and subpixel shift artifacts.
    }
}

public typealias KnobAnnotation = CursorHandleAnnotation

/// Native AppKit overlay that renders selection cursor handles on top of the PDFView.
/// Because it sits above PDFView's documentView/scrollview, it can NEVER be obscured
/// by PDF page content, scanned bitmaps, OCR layers, or highlight annotations.
final class SelectionCursorOverlayView: NSView {
    weak var pdfView: InteractivePDFView?

    struct HandleState {
        var page: PDFPage
        var point: CGPoint // page coordinates (center of line)
        var lineHeight: CGFloat
        var color: NSColor
        var isStart: Bool
    }

    private var startHandle: HandleState?
    private var endHandle: HandleState?
    private var liveHighlightRects: [HighlightRect] = []
    private var liveHighlightColor: NSColor?
    private let liveHighlightLayer: CAShapeLayer = {
        let layer = CAShapeLayer()
        layer.compositingFilter = "multiplyBlendMode"
        layer.actions = ["path": NSNull(), "fillColor": NSNull(), "bounds": NSNull(), "position": NSNull()]
        return layer
    }()
    private let handlesLayer: CAShapeLayer = {
        let layer = CAShapeLayer()
        layer.actions = ["path": NSNull(), "fillColor": NSNull(), "bounds": NSNull(), "position": NSNull()]
        return layer
    }()

    init(pdfView: InteractivePDFView) {
        self.pdfView = pdfView
        super.init(frame: pdfView.bounds)
        self.clipsToBounds = true
        self.wantsLayer = true
        self.layer?.masksToBounds = true
        self.layer?.addSublayer(liveHighlightLayer)
        self.layer?.addSublayer(handlesLayer)
    }

    required init?(coder: NSCoder) {
        super.init(coder: coder)
        self.clipsToBounds = true
        self.wantsLayer = true
        self.layer?.masksToBounds = true
        self.layer?.addSublayer(liveHighlightLayer)
        self.layer?.addSublayer(handlesLayer)
    }

    override func hitTest(_ point: NSPoint) -> NSView? {
        // Transparent to mouse events so InteractivePDFView receives all clicks and drags
        return nil
    }

    func setHandle(page: PDFPage, point: CGPoint, lineHeight: CGFloat, color: NSColor, isStart: Bool) {
        let handle = HandleState(
            page: page,
            point: point,
            lineHeight: lineHeight,
            color: color,
            isStart: isStart
        )
        if isStart {
            startHandle = handle
        } else {
            endHandle = handle
        }
        needsDisplay = true
    }

    func setLiveHighlight(rects: [HighlightRect], color: NSColor) {
        liveHighlightRects = rects
        liveHighlightColor = color
        needsDisplay = true
    }

    func clearLiveHighlight() {
        if !liveHighlightRects.isEmpty || liveHighlightColor != nil {
            liveHighlightRects = []
            liveHighlightColor = nil
            liveHighlightLayer.path = nil
            needsDisplay = true
        }
    }

    func clear() {
        if startHandle != nil || endHandle != nil {
            startHandle = nil
            endHandle = nil
            handlesLayer.path = nil
            needsDisplay = true
        }
    }

    override func draw(_ dirtyRect: NSRect) {
        super.draw(dirtyRect)
        guard let pdfView, pdfView.document != nil else { return }

        let visiblePages = pdfView.visiblePages
        guard !visiblePages.isEmpty else { return }

        guard let ctx = NSGraphicsContext.current?.cgContext else { return }

        if pdfView.hidesPageNumbers {
            ctx.saveGState()
            ctx.setFillColor(MarginNoteTheme.documentPaperNSColor.cgColor)
            for page in visiblePages {
                let pageFrame = pdfView.convert(page.bounds(for: .cropBox), from: page)
                for footer in pdfView.pageNumberFilter.footers(on: page) {
                    let rect = pdfView.convert(footer.bounds.insetBy(dx: -1, dy: -1), from: page)
                    ctx.fill(rect.intersection(pageFrame).intersection(bounds))
                }
            }
            ctx.restoreGState()
        }

        liveHighlightLayer.frame = bounds
        handlesLayer.frame = bounds
        if !liveHighlightRects.isEmpty, let fillColor = liveHighlightColor, let doc = pdfView.document {
            let path = CGMutablePath()
            for line in liveHighlightRects {
                guard let page = doc.page(at: line.page), visiblePages.contains(page) else { continue }
                let viewRect = pdfView.convert(CGRect(x: line.x, y: line.y, width: line.width, height: line.height), from: page)
                if viewRect.intersects(bounds) {
                    path.addRect(viewRect)
                }
            }
            liveHighlightLayer.fillColor = fillColor.cgColor
            liveHighlightLayer.path = path
        } else {
            liveHighlightLayer.path = nil
        }

        let handlesPath = CGMutablePath()
        var handleFillColor: CGColor?
        for handle in [startHandle, endHandle].compactMap({ $0 }) {
            guard visiblePages.contains(handle.page) else { continue }

            let dims = InteractivePDFView.handleDimensions(for: handle.lineHeight, scale: pdfView.scaleFactor)
            let stemHeight = dims.stemHeight
            let stemWidth = dims.stemWidth
            let knobRadius = dims.knobRadius

            let centerPage = handle.point
            let topPage = CGPoint(x: centerPage.x, y: centerPage.y + stemHeight / 2)
            let bottomPage = CGPoint(x: centerPage.x, y: centerPage.y - stemHeight / 2)

            let centerView = pdfView.convert(centerPage, from: handle.page)
            let topView = pdfView.convert(topPage, from: handle.page)
            let bottomView = pdfView.convert(bottomPage, from: handle.page)

            let stemMinY = min(topView.y, bottomView.y)
            let stemMaxY = max(topView.y, bottomView.y)
            let stemCenterX = centerView.x

            // For start handle, knob is at the top of the stem; for end handle, knob is at the bottom of the stem
            let knobCenterY = handle.isStart ? (topView.y >= bottomView.y ? stemMaxY : stemMinY)
                                             : (topView.y >= bottomView.y ? stemMinY : stemMaxY)
            let knobCenter = CGPoint(x: stemCenterX, y: knobCenterY)

            handleFillColor = handle.color.cgColor
            let stemRect = CGRect(
                x: stemCenterX - stemWidth / 2,
                y: stemMinY,
                width: stemWidth,
                height: max(1.0, stemMaxY - stemMinY)
            )
            handlesPath.addRect(stemRect)

            let knobRect = CGRect(
                x: knobCenter.x - knobRadius,
                y: knobCenter.y - knobRadius,
                width: knobRadius * 2,
                height: knobRadius * 2
            )
            handlesPath.addEllipse(in: knobRect)
        }
        handlesLayer.fillColor = handleFillColor
        handlesLayer.path = handlesPath.isEmpty ? nil : handlesPath
    }
}

extension PDFHighlightResolver {
    nonisolated(unsafe) private static var resolvedLineRectsCache: [UUID: [HighlightRect]] = [:]

    public static func invalidateLineRectsCache(for cardID: UUID? = nil) {
        if let cardID {
            resolvedLineRectsCache.removeValue(forKey: cardID)
        } else {
            resolvedLineRectsCache.removeAll()
        }
    }

    public static func lineRects(for card: NoteCard, in document: PDFDocument) -> [HighlightRect] {
        let segRects = card.effectiveSegments.flatMap(\.rects).filter {
            $0.page >= 0 && $0.page < document.pageCount && $0.width > 0 && $0.height > 0
        }
        if !segRects.isEmpty {
            return expandBlockRectsIfNeeded(deduplicate(segRects), in: document)
        }

        let stored = card.highlightRects.filter {
            $0.page >= 0 && $0.page < document.pageCount && $0.width > 0 && $0.height > 0
        }
        if !stored.isEmpty {
            return expandBlockRectsIfNeeded(deduplicate(stored), in: document)
        }

        if let cached = resolvedLineRectsCache[card.id], !cached.isEmpty {
            return cached
        }

        let endpointLines = lineRectsFromEndpoints(for: card, in: document)
        if !endpointLines.isEmpty {
            resolvedLineRectsCache[card.id] = endpointLines
            return endpointLines
        }

        if !card.highlightText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            let matches = document.findString(card.highlightText, withOptions: [.caseInsensitive])
            let expectedPage = card.startPage
            let preferred = expectedPage.map { expected in
                matches.filter { selection in
                    selection.pages.contains { document.index(for: $0) == expected }
                }
            } ?? matches

            let candidates = preferred.isEmpty ? matches : preferred
            let resolved = candidates.flatMap { selection in
                lineRects(from: selection, document: document)
            }
            if !resolved.isEmpty {
                let result = deduplicate(resolved)
                resolvedLineRectsCache[card.id] = result
                return result
            }
        }

        return []
    }

    public static func lineRects(forPhrase phrase: String, in card: NoteCard, in document: PDFDocument) -> [HighlightRect] {
        let clean = phrase.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !clean.isEmpty else { return [] }

        // If card already has emphasisRects and only 1 emphasis phrase, use stored rects directly
        if card.emphasisList.count <= 1 && !card.emphasisRects.isEmpty {
            let single = (card.emphasisList.first ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            if single.isEmpty || single == clean || single.components(separatedBy: .whitespacesAndNewlines).joined() == clean.components(separatedBy: .whitespacesAndNewlines).joined() {
                return card.emphasisRects
            }
        }

        let cardLines = lineRects(for: card, in: document)
        let targetPages = Array(Set(cardLines.map(\.page))).sorted()
        let pagesToSearch = !targetPages.isEmpty ? targetPages : (card.startPage.map { [$0] } ?? Array(0..<document.pageCount))

        var allRects: [HighlightRect] = []

        // 1. Single-page search on each candidate page
        for pageIdx in pagesToSearch {
            guard let page = document.page(at: pageIdx), let pageStr = page.string else { continue }
            let cardLinesOnPage = cardLines.filter { $0.page == pageIdx }

            var matchedRanges: [NSRange] = []
            if let r = pageStr.range(of: clean, options: .caseInsensitive) {
                matchedRanges.append(NSRange(r, in: pageStr))
            } else {
                let tokens = clean.components(separatedBy: .whitespacesAndNewlines).filter { !$0.isEmpty }
                if !tokens.isEmpty {
                    let pattern = tokens.map { NSRegularExpression.escapedPattern(for: $0) }.joined(separator: #"(?:-\s*|\s+)"#)
                    if let regex = try? NSRegularExpression(pattern: pattern, options: [.caseInsensitive]) {
                        let nsRange = NSRange(pageStr.startIndex..<pageStr.endIndex, in: pageStr)
                        let matches = regex.matches(in: pageStr, options: [], range: nsRange)
                        for m in matches {
                            matchedRanges.append(m.range)
                        }
                    }
                }
            }

            for nsRange in matchedRanges {
                guard let sel = page.selection(for: nsRange) else { continue }
                let rects = lineRects(from: sel, document: document)
                guard !rects.isEmpty else { continue }

                if !cardLinesOnPage.isEmpty {
                    let overlaps = rects.contains { r in
                        let rBox = CGRect(x: r.x, y: r.y, width: r.width, height: r.height)
                        return cardLinesOnPage.contains { c in
                            let cBox = CGRect(x: c.x, y: c.y, width: c.width, height: c.height).insetBy(dx: -4, dy: -4)
                            return cBox.intersects(rBox)
                        }
                    }
                    guard overlaps else { continue }
                }

                allRects.append(contentsOf: rects)
            }
        }

        if !allRects.isEmpty {
            return deduplicate(allRects)
        }

        // 2. Multi-page phrase matching if pagesToSearch spans >= 2 pages
        let tokens = clean.components(separatedBy: .whitespacesAndNewlines).filter { !$0.isEmpty }
        if tokens.count >= 2 && pagesToSearch.count >= 2 {
            for i in 0..<(pagesToSearch.count - 1) {
                let p1Idx = pagesToSearch[i]
                let p2Idx = pagesToSearch[i + 1]
                guard let page1 = document.page(at: p1Idx), let str1 = page1.string,
                      let page2 = document.page(at: p2Idx), let str2 = page2.string else { continue }

                var low = 1
                var high = tokens.count - 1
                var bestSplit: Int? = nil

                func matchesPrefix(_ count: Int) -> NSRange? {
                    let sub = Array(tokens[0..<count])
                    let pat = sub.map { NSRegularExpression.escapedPattern(for: $0) }.joined(separator: #"(?:-\s*|\s+)"#)
                    guard let rx = try? NSRegularExpression(pattern: pat, options: [.caseInsensitive]) else { return nil }
                    let full = NSRange(str1.startIndex..<str1.endIndex, in: str1)
                    return rx.matches(in: str1, options: [], range: full).last?.range
                }

                func matchesSuffix(from start: Int) -> NSRange? {
                    let sub = Array(tokens[start...])
                    let pat = sub.map { NSRegularExpression.escapedPattern(for: $0) }.joined(separator: #"(?:-\s*|\s+)"#)
                    guard let rx = try? NSRegularExpression(pattern: pat, options: [.caseInsensitive]) else { return nil }
                    let full = NSRange(str2.startIndex..<str2.endIndex, in: str2)
                    return rx.matches(in: str2, options: [], range: full).first?.range
                }

                while low <= high {
                    let mid = (low + high) / 2
                    if matchesPrefix(mid) != nil {
                        bestSplit = mid
                        low = mid + 1
                    } else {
                        high = mid - 1
                    }
                }

                if let split = bestSplit,
                   let r1 = matchesPrefix(split),
                   let r2 = matchesSuffix(from: split) {
                    if let s1 = page1.selection(for: r1),
                       let s2 = page2.selection(for: r2) {
                        let rects1 = lineRects(from: s1, document: document)
                        let rects2 = lineRects(from: s2, document: document)
                        if !rects1.isEmpty && !rects2.isEmpty {
                            return deduplicate(rects1 + rects2)
                        }
                    }
                }
            }
        }

        if !card.emphasisRects.isEmpty {
            return card.emphasisRects
        }

        return []
    }

    public static func rangesOfPhrase(_ phrase: String, in text: String) -> [Range<String.Index>] {
        ExcerptSegment.rangesOfPhrase(phrase, in: text)
    }

    public static func createHighlightAnnotation(bounds: CGRect, color: NSColor, contents: String) -> PDFAnnotation {
        let annotation = PDFAnnotation(bounds: bounds, forType: .highlight, withProperties: nil)
        annotation.color = color
        if contents.hasPrefix("MarginGraph-") {
            // PDFKit on macOS 27+ renders a yellow speech-bubble note icon next to
            // markup annotations whenever `contents` is non-nil (even empty string).
            annotation.marginGraphTag = contents
        } else if !contents.isEmpty {
            annotation.contents = contents
        }
        return annotation
    }
}

@MainActor
public final class PDFReaderHistory: ObservableObject {
    fileprivate weak var coordinator: PDFReaderView.Coordinator?
    @Published private(set) var trail = PDFPageTrail()
    private var active: String?
    private var media: PDFPageVisit?
    private var linkedJump: UUID?
    private let reopen: ((String, Int, Double) -> Bool)?

    public init(reopen: ((String, Int, Double) -> Bool)? = nil) {
        self.reopen = reopen
    }

    public func reset() {
        active = nil
        media = nil
        linkedJump = nil
        trail = PDFPageTrail()
    }

    public func retain(_ books: [Document]) {
        let ids = Set(books.map(\.md5))
        if let active, !ids.contains(active) { reset() }
        else if !trail.visits.isEmpty { trail.retain(ids) }
    }

    private var current: PDFPageVisit? {
        if let media { return media }
        guard let coordinator, let view = coordinator.reader, coordinator.parent.manager.md5 == active,
              let active else { return nil }
        return view.historyPosition(page: coordinator.lastPageIndex).inBook(active)
    }

    public func select(_ book: Document, page: Int, offset: Double, replay: Bool,
                       linkedJump: UUID? = nil) {
        let destination = PDFPageVisit(page, edge: (page, CGFloat(offset)), document: book.md5)
        if !replay, active != book.md5, let current {
            trail.visit(from: current, to: destination)
        }
        active = book.md5
        media = book.isMedia ? destination : nil
        self.linkedJump = linkedJump
    }

    func updateMedia(_ md5: String, seconds: Int) {
        if active == md5 { media = PDFPageVisit(seconds, document: md5) }
    }

    func trail(for manager: PDFDocumentManager) -> PDFPageTrail {
        guard active == manager.md5, trail.fits(manager.pageCount, document: manager.md5) else {
            return PDFPageTrail()
        }
        return trail
    }

    fileprivate func record(_ origin: PDFPageVisit, _ destination: PDFPageVisit,
                            in manager: PDFDocumentManager, jump: UUID? = nil) {
        // An excerpt-triggered tab switch and its deferred PDFKit jump are
        // one visit. Never insert the destination tab’s old resume point.
        guard coordinator?.parent.manager === manager else { return }
        if let jump, jump == linkedJump {
            linkedJump = nil
            trail.resolveExcerpt(destination.inBook(manager.md5))
            return
        }
        if active == nil && reopen == nil { active = manager.md5 }
        guard active == manager.md5 else { return }
        var path = trail(for: manager)
        path.visit(from: origin.inBook(manager.md5), to: destination.inBook(manager.md5))
        trail = path
    }

    func contentsTopY(on page: Int) -> CGFloat? {
        coordinator?.reader?.contentsTopY(on: page)
    }

    func go(to section: PDFOutlineItem) {
        guard let document = coordinator?.reader?.document, let page = section.pageIndex else { return }
        go(to: page, destination: section.destination(in: document))
    }

    func go(to page: Int, destination: PDFDestination? = nil) {
        guard let coordinator, let view = coordinator.reader,
              let document = view.document, (0..<document.pageCount).contains(page) else { return }
        let origin = view.historyPosition(page: coordinator.lastPageIndex)
        coordinator.navigate(to: PDFPageVisit(page), destination: destination)
        record(origin, view.historyPosition(page: page), in: coordinator.parent.manager)
    }

    func step(forward: Bool) {
        guard let current else { return }
        var path = trail
        guard let visit = path.step(forward: forward, leaving: current),
              let target = visit.document else { return }
        if target != active {
            guard reopen?(target, visit.edgePage, visit.offset) == true else { return }
        } else {
            guard let coordinator, coordinator.parent.manager.md5 == target else { return }
            coordinator.navigate(to: visit)
        }
        trail = path
    }
}

public struct PDFReaderView: NSViewRepresentable {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    private var history: PDFReaderHistory?

    func trackingHistory(_ history: PDFReaderHistory) -> Self {
        var reader = self
        reader.history = history
        return reader
    }

    public var manager: PDFDocumentManager
    public var displayMode: PDFReaderDisplayMode
    public var tool: PDFSelectionTool
    public var highlightColor: NSColor
    public var hidesPageNumbers: Bool
    public var cards: [NoteCard]
    public var selectedCardID: UUID?
    public var activeToolbarOwner: ToolbarOwner
    public var jumpTarget: PDFJumpTarget?
    @Binding public var currentPageIndex: Int
    private var initialPageIndex: Int?
    public var initialPageOffsetY: CGFloat = 0
    public var onPositionChanged: ((Int, CGFloat) -> Void)? = nil
    public var onExcerpt: ((PDFExcerpt) -> Void)?
    public var onCreateCardWithColor: ((PDFExcerpt, Int) -> Void)?
    public var onEditCard: ((UUID) -> Void)?
    public var onShowInSplitView: ((UUID) -> Void)?
    public var onChangeCardColor: ((UUID, Int) -> Void)?
    public var onDeleteCard: ((UUID) -> Void)?
    public var onSelectCard: ((UUID?) -> Void)?
    public var onUpdateCardHighlight: ((UUID, UUID?, String, [HighlightRect], CGPoint, CGPoint) -> Void)?
    public var onDeleteSegment: ((UUID, UUID) -> Void)?
    public var onAsTitle: ((UUID, String) -> Void)?
    public var onAddToComments: ((UUID, String) -> Void)?
    public var onMerge: ((UUID, String, [HighlightRect]) -> Void)?
    public var onEmphasize: ((UUID, String, [HighlightRect]) -> Void)?
    public var onDeleteEmphasis: ((UUID, String, [HighlightRect]) -> Void)?
    public var onLookUp: ((String, CGRect) -> Void)?
    public var onComment: ((UUID?, PDFExcerpt?, CGRect) -> Void)?
    public var onTag: ((UUID?, PDFExcerpt?, CGRect) -> Void)?
    public var dismissToolbarToken: Int = 0
    public var onPageClick: (() -> Void)?
    public var onScroll: (() -> Void)?
    public var searchQuery: String = ""
    public var searchMatchIndex: Int = 0
    public var onSearchResultCount: ((Int) -> Void)? = nil

    public init(
        manager: PDFDocumentManager,
        displayMode: PDFReaderDisplayMode = .continuous,
        tool: PDFSelectionTool = .textSelection,
        highlightColor: NSColor = .systemYellow,
        hidesPageNumbers: Bool = false,
        cards: [NoteCard] = [],
        selectedCardID: UUID? = nil,
        activeToolbarOwner: ToolbarOwner = .none,
        jumpTarget: PDFJumpTarget? = nil,
        currentPageIndex: Binding<Int> = .constant(0),
        initialPageIndex: Int? = nil,
        initialPageOffsetY: CGFloat = 0,
        searchQuery: String = "",
        searchMatchIndex: Int = 0,
        onSearchResultCount: ((Int) -> Void)? = nil,
        onPositionChanged: ((Int, CGFloat) -> Void)? = nil,
        onExcerpt: ((PDFExcerpt) -> Void)? = nil,
        onCreateCardWithColor: ((PDFExcerpt, Int) -> Void)? = nil,
        onEditCard: ((UUID) -> Void)? = nil,
        onShowInSplitView: ((UUID) -> Void)? = nil,
        onChangeCardColor: ((UUID, Int) -> Void)? = nil,
        onDeleteCard: ((UUID) -> Void)? = nil,
        onDeleteSegment: ((UUID, UUID) -> Void)? = nil,
        onSelectCard: ((UUID?) -> Void)? = nil,
        onUpdateCardHighlight: ((UUID, UUID?, String, [HighlightRect], CGPoint, CGPoint) -> Void)? = nil,
        onAsTitle: ((UUID, String) -> Void)? = nil,
        onAddToComments: ((UUID, String) -> Void)? = nil,
        onMerge: ((UUID, String, [HighlightRect]) -> Void)? = nil,
        onEmphasize: ((UUID, String, [HighlightRect]) -> Void)? = nil,
        onDeleteEmphasis: ((UUID, String, [HighlightRect]) -> Void)? = nil,
        onLookUp: ((String, CGRect) -> Void)? = nil,
        onComment: ((UUID?, PDFExcerpt?, CGRect) -> Void)? = nil,
        onTag: ((UUID?, PDFExcerpt?, CGRect) -> Void)? = nil,
        dismissToolbarToken: Int = 0,
        onPageClick: (() -> Void)? = nil,
        onScroll: (() -> Void)? = nil
    ) {
        self.manager = manager
        self.displayMode = displayMode
        self.tool = tool
        self.highlightColor = highlightColor
        self.hidesPageNumbers = hidesPageNumbers
        self.cards = cards
        self.selectedCardID = selectedCardID
        self.activeToolbarOwner = activeToolbarOwner
        self.jumpTarget = jumpTarget
        self._currentPageIndex = currentPageIndex
        self.initialPageIndex = initialPageIndex
        self.initialPageOffsetY = initialPageOffsetY
        self.searchQuery = searchQuery
        self.searchMatchIndex = searchMatchIndex
        self.onSearchResultCount = onSearchResultCount
        self.onPositionChanged = onPositionChanged
        self.onExcerpt = onExcerpt
        self.onCreateCardWithColor = onCreateCardWithColor
        self.onEditCard = onEditCard
        self.onShowInSplitView = onShowInSplitView
        self.onChangeCardColor = onChangeCardColor
        self.onDeleteCard = onDeleteCard
        self.onDeleteSegment = onDeleteSegment
        self.onSelectCard = onSelectCard
        self.onUpdateCardHighlight = onUpdateCardHighlight
        self.onAsTitle = onAsTitle
        self.onAddToComments = onAddToComments
        self.onMerge = onMerge
        self.onEmphasize = onEmphasize
        self.onDeleteEmphasis = onDeleteEmphasis
        self.onLookUp = onLookUp
        self.onComment = onComment
        self.onTag = onTag
        self.dismissToolbarToken = dismissToolbarToken
        self.onPageClick = onPageClick
        self.onScroll = onScroll
    }

    public func makeCoordinator() -> Coordinator {
        Coordinator(self)
    }

    public func makeNSView(context: Context) -> InteractivePDFView {
        let view = InteractivePDFView()
        view.focusRingType = .none
        view.autoScales = true
        view.document = manager.document
        view.applyFloatingOverlayScroller()
        view.updatePageSeparators()
        view.onPositionChanged = onPositionChanged
        if currentPageIndex > 0 || initialPageOffsetY > 1 {
            view.restorePosition(pageIndex: currentPageIndex, pageOffsetY: initialPageOffsetY)
            context.coordinator.lastPageIndex = currentPageIndex
        }
        configure(view)
        context.coordinator.setupObserver(for: view)
        return view
    }

    static func highlightsEqual(_ a: [NoteCard], _ b: [NoteCard]) -> Bool {
        guard a.count == b.count else { return false }
        for i in 0..<a.count {
            let ca = a[i]
            let cb = b[i]
            if ca.id != cb.id ||
               ca.colorIndex != cb.colorIndex ||
               ca.highlightRects != cb.highlightRects ||
               ca.emphasisRects != cb.emphasisRects ||
               ca.emphasisList != cb.emphasisList ||
               ca.startPage != cb.startPage ||
               ca.highlightText != cb.highlightText ||
               ca.excerptSegments != cb.excerptSegments {
                return false
            }
        }
        return true
    }

    public func updateNSView(_ view: InteractivePDFView, context: Context) {
        context.coordinator.parent = self
        if view.document !== manager.document {
            // SwiftUI reuses the reader across tabs. The live page binding
            // still describes the previous PDF, not the saved top edge.
            let start = initialPageIndex ?? currentPageIndex
            view.prepareForDocumentChange()
            context.coordinator.removeObserver()
            view.clearHandles()
            view.clearPendingSelection()
            view.selectedSegmentID = nil
            view.hideToolbar()
            view.document = manager.document
            view.applyFloatingOverlayScroller()
            view.restorePosition(pageIndex: start, pageOffsetY: initialPageOffsetY)
            context.coordinator.setupObserver(for: view)
            context.coordinator.lastPageIndex = history == nil ? currentPageIndex : start
            let document = manager.document
            DispatchQueue.main.async { [weak view, weak coordinator = context.coordinator] in
                guard let coordinator, let view, view.document === document,
                      let page = view.currentPage else { return }
                let index = document.index(for: page)
                guard index != NSNotFound else { return }
                coordinator.lastPageIndex = index
                coordinator.parent.currentPageIndex = index
            }
        }
        view.onPositionChanged = onPositionChanged

        view.setReaderDisplayMode(displayMode)
        view.autoScales = true
        configure(view)
        let cardsChanged = !Self.highlightsEqual(context.coordinator.lastCards, cards) ||
                           context.coordinator.lastDocument !== view.document
        let selectionChanged = context.coordinator.lastSelectedCardID != selectedCardID
        let toolbarOwnerChanged = context.coordinator.lastToolbarOwner != activeToolbarOwner
        let didDismissToolbar = context.coordinator.lastDismissToolbarToken != dismissToolbarToken

        if didDismissToolbar {
            context.coordinator.lastDismissToolbarToken = dismissToolbarToken
            view.dismissSelectionAndToolbar()
        }

        if cardsChanged {
            context.coordinator.lastCards = cards
            context.coordinator.lastDocument = view.document
            context.coordinator.lastSelectedCardID = selectedCardID
            context.coordinator.lastToolbarOwner = activeToolbarOwner
            applyBaseHighlights(to: view, coordinator: context.coordinator)
            if !didDismissToolbar {
                applyActiveSelection(to: view)
            }
        } else if selectionChanged || toolbarOwnerChanged {
            context.coordinator.lastSelectedCardID = selectedCardID
            context.coordinator.lastToolbarOwner = activeToolbarOwner
            if !didDismissToolbar {
                applyActiveSelection(to: view)
            }
        }

        let isNewJump = (context.coordinator.lastJump != jumpTarget && jumpTarget != nil)
        if isNewJump, let jumpTarget {
            let origin = view.historyPosition(page: context.coordinator.lastPageIndex)
            context.coordinator.lastJump = jumpTarget
            context.coordinator.lastPageIndex = jumpTarget.pageIndex
            if currentPageIndex != jumpTarget.pageIndex {
                DispatchQueue.main.async {
                    self.currentPageIndex = jumpTarget.pageIndex
                }
            }
            jump(view, to: jumpTarget)
            // A card jump can animate within the current page. Keep the
            // origin before PDFKit moves, then sample the destination when
            // leaving it. Publish outside updateNSView.
            if let history, let page = manager.document.page(at: jumpTarget.pageIndex) {
                let box = page.bounds(for: .cropBox)
                let offset = box.maxY - jumpTarget.bounds.maxY
                let edge = jumpTarget.bounds.height > 2
                    ? (jumpTarget.pageIndex, min(box.height, max(0, offset)))
                    : nil
                let destination = PDFPageVisit(jumpTarget.pageIndex, edge: edge)
                DispatchQueue.main.async {
                    history.record(origin, destination, in: manager, jump: jumpTarget.id)
                }
            }
        } else if history == nil, context.coordinator.lastPageIndex != currentPageIndex {
            // The notebook sends explicit navigation commands. Its page
            // binding is a badge and may still show the previous page
            // during the redraw that enables the opposite history arrow.
            context.coordinator.lastPageIndex = currentPageIndex
            if let page = view.document?.page(at: currentPageIndex) {
                view.cancelScrollAnimation()
                view.modeReturnPoint = nil
                view.go(to: page)
            }
        }

        let coordinator = context.coordinator
        let document = view.document
        let newSearch = coordinator.lastSearchQuery != searchQuery || coordinator.searchDocument !== document
        if newSearch || coordinator.lastSearchMatchIndex != searchMatchIndex {
            if newSearch {
                coordinator.lastSearchQuery = searchQuery
                coordinator.searchDocument = document
                coordinator.searchMatches = searchQuery.isEmpty ? [] :
                    document?.findString(searchQuery, withOptions: .caseInsensitive) ?? []
                let count = coordinator.searchMatches.count
                // Deliver after updateNSView so SwiftUI can publish the count.
                DispatchQueue.main.async { [weak coordinator] in
                    guard let coordinator, coordinator.lastSearchQuery == searchQuery,
                          coordinator.searchDocument === document else { return }
                    onSearchResultCount?(count)
                }
            }
            coordinator.lastSearchMatchIndex = searchMatchIndex
            if let document, !coordinator.searchMatches.isEmpty {
                let index = min(max(0, searchMatchIndex), coordinator.searchMatches.count - 1)
                let match = coordinator.searchMatches[index]
                // PDFKit can notify synchronously inside updateNSView, or skip
                // the page notification if both pages are already visible.
                // Publish the matched page with the scroll, after this update.
                DispatchQueue.main.async { [weak coordinator, weak view] in
                    guard let coordinator, let view, view.document === document,
                          coordinator.lastSearchMatchIndex == searchMatchIndex,
                          coordinator.searchMatches.indices.contains(index),
                          coordinator.searchMatches[index] === match,
                          let page = match.pages.first else { return }
                    let pageIndex = document.index(for: page)
                    guard pageIndex != NSNotFound else { return }
                    let origin = view.historyPosition(page: coordinator.lastPageIndex)
                    view.cancelScrollAnimation()
                    view.modeReturnPoint = nil
                    let shouldAnimateSelection = !coordinator.parent.reduceMotion
                        && !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
                    view.setCurrentSelection(match, animate: shouldAnimateSelection)
                    view.go(to: match)
                    coordinator.parent.history?.record(origin, view.historyPosition(page: pageIndex),
                                                       in: coordinator.parent.manager)
                    coordinator.lastPageIndex = pageIndex
                    coordinator.parent.currentPageIndex = pageIndex
                }
            } else if !searchQuery.isEmpty || coordinator.hadSearchSelection {
                view.clearSelection()
            }
            coordinator.hadSearchSelection = !coordinator.searchMatches.isEmpty
        }
    }

    private func configure(_ view: InteractivePDFView) {
        view.hidesPageNumbers = hidesPageNumbers
        view.selectionTool = tool
        view.marqueeColor = highlightColor
        view.cards = cards
        view.selectedCardID = selectedCardID
        view.activeToolbarOwner = activeToolbarOwner
        view.bookMD5 = manager.md5
        view.excerptHandler = { excerpt in
            onExcerpt?(excerpt)
        }
        view.createCardWithColorHandler = onCreateCardWithColor
        view.editCardHandler = onEditCard
        view.showInSplitViewHandler = onShowInSplitView
        view.changeCardColorHandler = onChangeCardColor
        view.deleteCardHandler = onDeleteCard
        view.deleteSegmentHandler = onDeleteSegment
        view.selectCardHandler = onSelectCard
        view.updateCardHighlightHandler = onUpdateCardHighlight
        view.asTitleHandler = onAsTitle
        view.addToCommentsHandler = onAddToComments
        view.mergeHandler = onMerge
        view.emphasizeHandler = onEmphasize
        view.deleteEmphasisHandler = onDeleteEmphasis
        view.lookUpHandler = onLookUp
        view.commentHandler = onComment
        view.tagHandler = onTag
        view.onPageClick = onPageClick
        view.onScroll = onScroll
        view.excerptFactory = { pageIndex, bounds, text in
            PDFExcerpt(
                bookMD5: manager.md5,
                pageIndex: pageIndex,
                bounds: bounds,
                text: text,
                croppedImageData: manager.crop(pageIndex: pageIndex, bounds: bounds)
            )
        }
    }

    private func applyBaseHighlights(to view: InteractivePDFView, coordinator: Coordinator) {
        coordinator.highlightTask?.cancel()
        guard let document = view.document else { return }
        ReaderAnnotations.clear(.base, in: document)

        // PDFKit must mutate the displayed document on the main thread. Paint
        // the current spread first, then yield between short batches of work.
        let page = jumpTarget?.pageIndex ?? coordinator.lastPageIndex
        var later = [NoteCard]()
        for card in cards {
            let start = card.startPage ?? card.highlightRects.first?.page
            if cards.count < 64 || card.id == selectedCardID ||
                (start.map { $0 <= page + 1 && (card.endPage ?? $0) >= page - 1 } ?? false) {
                addHighlights(for: card, to: document)
            } else {
                later.append(card)
            }
        }
        view.setNeedsDisplay(view.bounds)
        guard !later.isEmpty else { return }
        coordinator.highlightTask = Task { @MainActor [weak view] in
            let clock = ContinuousClock()
            var deadline = clock.now + .milliseconds(6)
            for card in later {
                guard !Task.isCancelled, view?.document === document else { return }
                addHighlights(for: card, to: document)
                if clock.now >= deadline {
                    try? await Task.sleep(for: .milliseconds(1))
                    deadline = clock.now + .milliseconds(6)
                }
            }
            if let view, view.document === document { view.setNeedsDisplay(view.bounds) }
        }
    }

    private func addHighlights(for card: NoteCard, to document: PDFDocument) {
        if let bookMD5 = card.bookMD5, !bookMD5.isEmpty {
            let matchesBook = bookMD5 == manager.md5 ||
                bookMD5.hasPrefix(manager.md5) ||
                manager.md5.hasPrefix(bookMD5)
            guard matchesBook else { return }
        }

        let lineRects = PDFHighlightResolver.lineRects(for: card, in: document)
        guard !lineRects.isEmpty else { return }

        let accent = NSColor(MarginNoteTheme.cardColors(for: card.colorIndex).accent)
        for line in lineRects {
            guard let page = document.page(at: line.page) else { continue }
            if let outline = line.lassoAnnotation() {
                outline.color = accent
                outline.marginGraphTag = "MarginGraph-card-highlight"
                ReaderAnnotations.add(outline, to: page, as: .base)
                continue
            }
            let rect = CGRect(x: line.x, y: line.y, width: line.width, height: line.height)
            let annotation = PDFHighlightResolver.createHighlightAnnotation(
                bounds: rect,
                color: accent.withAlphaComponent(0.65),
                contents: "MarginGraph-card-highlight"
            )
            ReaderAnnotations.add(annotation, to: page, as: .base)
        }

        // Draw thick blue dotted underline for emphasized text in this card
        var drawnEmphasisKeys = Set<String>()

        let addDottedLine = { (line: HighlightRect) in
            let key = "\(line.page)_\(Int(line.y))_\(Int(line.x))_\(Int(line.width))"
            if drawnEmphasisKeys.insert(key).inserted {
                if let page = document.page(at: line.page) {
                    ReaderAnnotations.add(DottedLineAnnotation(line: line), to: page, as: .base)
                }
            }
        }

        if !card.emphasisRects.isEmpty {
            for line in card.emphasisRects {
                addDottedLine(line)
            }
        } else {
            for phrase in card.emphasisList {
                let rects = PDFHighlightResolver.lineRects(forPhrase: phrase, in: card, in: document)
                for line in rects {
                    addDottedLine(line)
                }
            }
        }
    }

    private func applyActiveSelection(to view: InteractivePDFView) {
        guard let document = view.document else { return }

        ReaderAnnotations.clear(.handle, .pendingHandle, .drag, .bracket, in: document)

        if let selected = cards.first(where: { isActive(card: $0) }) {
            let matchingSegments = selected.effectiveSegments.filter { seg in
                seg.rects.contains { $0.page >= 0 && $0.page < document.pageCount }
            }
            let segment = matchingSegments.first(where: { $0.id == view.selectedSegmentID }) ?? matchingSegments.first
            let lineRects: [HighlightRect]
            if let segment, !segment.rects.isEmpty {
                lineRects = PDFHighlightResolver.expandBlockRectsIfNeeded(segment.rects, in: document)
            } else {
                lineRects = PDFHighlightResolver.lineRects(for: selected, in: document)
            }
            let accent = NSColor(MarginNoteTheme.cardColors(for: selected.colorIndex).accent)
            view.clearHandles()
            view.installHandleAnnotations(for: selected, lineRects: lineRects, accent: accent)
            if activeToolbarOwner == .pdf {
                view.updateToolbarPosition()
            } else {
                view.hideToolbar()
            }
        } else if view.hasPendingSelection {
            view.updateToolbarPosition()
        } else {
            view.clearHandles()
            view.hideToolbar()
        }
        view.setNeedsDisplay(view.bounds)
    }

    private func isActive(card: NoteCard) -> Bool {
        guard let selectedCardID else { return false }
        guard card.id == selectedCardID else { return false }
        if let bookMD5 = card.bookMD5, !bookMD5.isEmpty {
            let b1 = bookMD5.lowercased()
            let b2 = manager.md5.lowercased()
            let matches = b1 == b2 || b1.hasPrefix(b2) || b2.hasPrefix(b1)
            guard matches else { return false }
        }
        return true
    }

    private func jump(_ view: InteractivePDFView, to target: PDFJumpTarget) {
        view.scrollToCenter(target: target, animated: !reduceMotion)
    }

    @MainActor
    public final class Coordinator: NSObject {
        var parent: PDFReaderView
        weak var reader: InteractivePDFView?

        func navigate(to visit: PDFPageVisit, destination: PDFDestination? = nil) {
            guard let reader else { return }
            reader.navigate(to: visit, destination: destination)
            lastPageIndex = visit.page
            parent.currentPageIndex = visit.page
            parent.onScroll?()
            if let position = reader.currentVisiblePosition() {
                parent.onPositionChanged?(position.pageIndex, position.pageOffsetY)
            }
        }

        func navigateToLinkDestination(pageIndex: Int, destination: PDFDestination) -> Bool {
            guard let history = parent.history else { return false }
            history.coordinator = self
            history.go(to: pageIndex, destination: destination)
            return true
        }

        var lastJump: PDFJumpTarget?
        var lastPageIndex: Int = 0
        var highlightTask: Task<Void, Never>?
        var lastCards: [NoteCard] = []
        var lastSelectedCardID: UUID?
        var lastToolbarOwner: ToolbarOwner = .none
        var lastDismissToolbarToken: Int = 0
        weak var lastDocument: PDFDocument?
        var observer: NSObjectProtocol?
        weak var searchDocument: PDFDocument?
        var searchMatches: [PDFSelection] = []
        var hadSearchSelection = false
        var lastSearchQuery: String = ""
        var lastSearchMatchIndex: Int = 0

        init(_ parent: PDFReaderView) {
            self.parent = parent
            self.lastPageIndex = 0
        }

        func removeObserver() {
            highlightTask?.cancel()
            highlightTask = nil
            if let observer {
                NotificationCenter.default.removeObserver(observer)
                self.observer = nil
            }
        }

        func setupObserver(for view: InteractivePDFView) {
            removeObserver()
            reader = view
            parent.history?.coordinator = self
            view.destinationNavigationHandler = { [weak self] pageIndex, destination in
                self?.navigateToLinkDestination(pageIndex: pageIndex, destination: destination) ?? false
            }
            observer = NotificationCenter.default.addObserver(
                forName: .PDFViewPageChanged,
                object: view,
                queue: .main
            ) { [weak self, weak view] _ in
                MainActor.assumeIsolated {
                    guard let self, let view, !view.isChangingDisplayMode,
                          let doc = view.document, let current = view.currentPage else { return }
                    let idx = doc.index(for: current)
                    if idx != NSNotFound {
                        self.lastPageIndex = idx
                        if self.parent.currentPageIndex != idx {
                            view.modeReturnPoint = nil
                            self.parent.currentPageIndex = idx
                            self.parent.onScroll?()
                        }
                        if !view.isRestoringPosition {
                            if let pos = view.currentVisiblePosition() {
                                self.parent.onPositionChanged?(pos.pageIndex, pos.pageOffsetY)
                            } else {
                                self.parent.onPositionChanged?(idx, 0)
                            }
                        }
                    }
                }
            }
        }
    }

    public static func dismantleNSView(_ nsView: InteractivePDFView, coordinator: Coordinator) {
        nsView.destinationNavigationHandler = nil
        nsView.cancelScrollAnimation()
        nsView.removeScrollObserver()
        coordinator.removeObserver()
    }
}

public final class InteractivePDFView: PDFView {
    var destinationNavigationHandler: ((Int, PDFDestination) -> Bool)?
    private var isNavigatingInternally = false


    private func withInternalNavigation<T>(_ body: () -> T) -> T {
        let previous = isNavigatingInternally
        isNavigatingInternally = true
        defer { isNavigatingInternally = previous }
        return body()
    }

    private func validInternalDestination(_ destination: PDFDestination?) -> (pageIndex: Int, destination: PDFDestination)? {
        guard let document,
              let destination,
              let targetPage = destination.page,
              targetPage.document === document else { return nil }
        let pageIndex = document.index(for: targetPage)
        guard pageIndex != NSNotFound else { return nil }
        return (pageIndex, destination)
    }

    private func internalDestination(for annotation: PDFAnnotation) -> (pageIndex: Int, destination: PDFDestination)? {
        if let action = annotation.action {
            guard let goTo = action as? PDFActionGoTo else { return nil }
            return validInternalDestination(goTo.destination)
        }
        return validInternalDestination(annotation.destination)
    }

    private func linkAnnotation(on page: PDFPage, at pagePoint: CGPoint) -> PDFAnnotation? {
        var fallback: PDFAnnotation?
        for annotation in page.annotations.reversed() {
            guard annotation.shouldDisplay,
                  annotation.type == "Link",
                  annotation.bounds.contains(pagePoint),
                  annotation.action != nil || annotation.destination != nil || annotation.url != nil else {
                continue
            }
            if internalDestination(for: annotation) != nil {
                return annotation
            }
            if fallback == nil {
                fallback = annotation
            }
        }
        return fallback
    }

    private func activateLink(_ annotation: PDFAnnotation) {
        if let action = annotation.action {
            if let goTo = action as? PDFActionGoTo {
                activateInternalDestination(goTo.destination)
                return
            }
            perform(action)
            return
        }
        if let destination = annotation.destination {
            activateInternalDestination(destination)
            return
        }
        if let url = annotation.url {
            perform(PDFActionURL(url: url))
        }
    }

    private func activateInternalDestination(_ destination: PDFDestination?) {
        guard let valid = validInternalDestination(destination) else { return }
        clearPendingSelection()
        clearBrackets()
        selectedEmphasisPhrase = nil
        targetCardID = nil
        selectedCardID = nil
        selectedSegmentID = nil
        activeToolbarOwner = .none
        selectCardHandler?(nil)
        clearHandles()
        hideToolbar()
        if destinationNavigationHandler?(valid.pageIndex, valid.destination) == true {
            return
        }
        withInternalNavigation {
            super.go(to: valid.destination)
        }
        onScroll?()
    }

    public override func perform(_ action: PDFAction) {
        guard !isNavigatingInternally else {
            super.perform(action)
            return
        }
        if let goTo = action as? PDFActionGoTo {
            guard let valid = validInternalDestination(goTo.destination) else { return }
            if destinationNavigationHandler?(valid.pageIndex, valid.destination) == true {
                return
            }
        }
        withInternalNavigation {
            super.perform(action)
        }
    }

    public override func go(to destination: PDFDestination) {
        if !isNavigatingInternally,
           let valid = validInternalDestination(destination),
           destinationNavigationHandler?(valid.pageIndex, valid.destination) == true {
            return
        }
        withInternalNavigation {
            super.go(to: destination)
        }
    }

    public override func go(to page: PDFPage) {
        withInternalNavigation {
            super.go(to: page)
        }
    }

    public override func go(to selection: PDFSelection) {
        withInternalNavigation {
            super.go(to: selection)
        }
    }

    public override func go(to rect: CGRect, on page: PDFPage) {
        withInternalNavigation {
            super.go(to: rect, on: page)
        }
    }

    func historyPosition(page: Int) -> PDFPageVisit {
        PDFPageVisit(page, edge: displayMode == .singlePageContinuous ? readingPositionAtTop() : nil)
    }

    func navigate(to visit: PDFPageVisit, destination: PDFDestination? = nil) {
        guard let document, let active = document.page(at: visit.page) else { return }
        cancelScrollAnimation()
        modeReturnPoint = nil
        let restoring = isRestoringPosition
        isRestoringPosition = true
        defer { isRestoringPosition = restoring }
        withInternalNavigation {
            // Follow the outline's original PDF destination, including GoTo
            // actions. A missing or stale destination falls back to the page.
            if let destination, destination.page === active {
                go(to: destination)
                return
            }
            guard displayMode == .singlePageContinuous,
                  let destination = visit.destination(in: document), let edge = destination.page else {
                go(to: active)
                return
            }
            // Use a single PDFKit jump for a passage on the active page.
            // Only a visible tail above the active page needs a separate scroll.
            if active === edge {
                go(to: destination)
                return
            }
            go(to: active)
            layoutDocumentView()
            guard let scroll = activeScrollView else { return }
            alignReadingEdge(destination.point, on: edge, in: scroll)
        }
    }

    fileprivate var modeReturnPoint: PDFModeReturnPoint?
    fileprivate var isChangingDisplayMode = false

    func setReaderDisplayMode(_ mode: PDFReaderDisplayMode) {
        let next: PDFDisplayMode = mode == .continuous ? .singlePageContinuous : .singlePage
        guard next != displayMode else { return }
        cancelScrollAnimation()
        let active = currentPage
        let destination = modeReturnPoint?.destination(for: active)
        modeReturnPoint = mode == .singlePage
            ? PDFModeReturnPoint(activePage: active, edge: readingPositionAtTop()) : nil
        let restoring = isRestoringPosition
        isChangingDisplayMode = true
        isRestoringPosition = true
        defer {
            isRestoringPosition = restoring
            isChangingDisplayMode = false
        }
        displayMode = next
        applySubtlePageSeparators()
        applyFloatingOverlayScroller()
        autoScales = true
        layoutDocumentView()
        if let active { go(to: active) }
        if mode == .continuous, let destination, let page = destination.page,
           let scroll = activeScrollView {
            // Going directly to the edge page would also activate it.
            alignReadingEdge(destination.point, on: page, in: scroll)
        }
        updatePageSeparators()
    }

    public var onPositionChanged: ((Int, CGFloat) -> Void)?
    internal var isRestoringPosition: Bool = false
    private var pendingRestorePosition: (pageIndex: Int, pageOffsetY: CGFloat)? = nil
    private var lastScrollPositionUpdateTime: TimeInterval = 0
    private var scrollPositionDebounceWorkItem: DispatchWorkItem? = nil
    let pageNumberFilter = PDFPageNumberFilter()
    var hidesPageNumbers = false {
        didSet {
            guard oldValue != hidesPageNumbers else { return }
            clearPendingSelection()
            clearSelection()
            hideToolbar()
            ensureSelectionCursorOverlay()
            selectionCursorOverlay?.needsDisplay = true
        }
    }

    func filteredSelection(_ selection: PDFSelection?) -> PDFSelection? {
        guard let selection else { return nil }
        return hidesPageNumbers ? pageNumberFilter.excludingPageNumbers(from: selection) : selection
    }

    var selectionTool: PDFSelectionTool = .textSelection
    var marqueeColor: NSColor = .systemYellow
    var bookMD5: String = ""
    var excerptHandler: ((PDFExcerpt) -> Void)?
    var excerptFactory: ((Int, CGRect, String) -> PDFExcerpt)?
    var createCardWithColorHandler: ((PDFExcerpt, Int) -> Void)?
    var editCardHandler: ((UUID) -> Void)?
    var showInSplitViewHandler: ((UUID) -> Void)?
    var changeCardColorHandler: ((UUID, Int) -> Void)?
    var deleteCardHandler: ((UUID) -> Void)?
    var deleteSegmentHandler: ((UUID, UUID) -> Void)?
    var cards: [NoteCard] = []
    var selectedCardID: UUID?
    public var selectedSegmentID: UUID?
    var activeToolbarOwner: ToolbarOwner = .none
    var selectCardHandler: ((UUID?) -> Void)?
    var updateCardHighlightHandler: ((UUID, UUID?, String, [HighlightRect], CGPoint, CGPoint) -> Void)?
    var asTitleHandler: ((UUID, String) -> Void)?
    var addToCommentsHandler: ((UUID, String) -> Void)?
    var mergeHandler: ((UUID, String, [HighlightRect]) -> Void)?
    var emphasizeHandler: ((UUID, String, [HighlightRect]) -> Void)?
    var deleteEmphasisHandler: ((UUID, String, [HighlightRect]) -> Void)?
    var lookUpHandler: ((String, CGRect) -> Void)?
    var commentHandler: ((UUID?, PDFExcerpt?, CGRect) -> Void)?
    var tagHandler: ((UUID?, PDFExcerpt?, CGRect) -> Void)?

    struct EmphasisHitInfo: Equatable {
        let cardID: UUID
        let text: String
        let rects: [HighlightRect]
        let hitLine: HighlightRect
    }
    var selectedEmphasisPhrase: EmphasisHitInfo? {
        didSet {
            if selectedEmphasisPhrase == nil {
                clearEmphasisSelectionHighlight()
            }
        }
    }
    var targetCardID: UUID?

    private struct HoldTracker {
        let initialSelectedCardID: UUID?
        let cardHitID: UUID?
        let page: PDFPage
        let pagePoint: CGPoint
        let viewPoint: CGPoint
        var link: PDFAnnotation?
        var timer: Timer?
        var didTrigger: Bool = false
    }
    private var holdTracker: HoldTracker?
    var onPageClick: (() -> Void)? {
        didSet { if onPageClick == nil { pageClickTask?.cancel() } }
    }
    private var pageClickTask: Task<Void, Never>?

    private func schedulePageClick(_ event: NSEvent) {
        guard onPageClick != nil, event.clickCount == 1 else { return }
        // Let a second mouse-down select a word before changing PDF geometry.
        pageClickTask = Task { [weak self] in
            do { try await Task.sleep(for: .seconds(NSEvent.doubleClickInterval)) }
            catch { return }
            self?.onPageClick?()
        }
    }

    private var dragStart: (page: PDFPage, point: CGPoint)?
    private var dragLayer: CAShapeLayer?

    struct PendingSelection {
        var selection: PDFSelection
        var text: String
        var rects: [HighlightRect]
        var startPage: PDFPage
        var startPoint: CGPoint
        var endPage: PDFPage
        var endPoint: CGPoint
    }
    private var pendingSelection: PendingSelection?
    var hasPendingSelection: Bool { pendingSelection != nil }

    final class ToolbarHostingView<Content: View>: NSHostingView<Content> {
        private var trackingAreaRef: NSTrackingArea?

        override func resetCursorRects() {
            super.resetCursorRects()
            discardCursorRects()
            addCursorRect(bounds, cursor: .arrow)
        }

        override func cursorUpdate(with event: NSEvent) {
            if NSCursor.current != .pointingHand {
                NSCursor.arrow.set()
            }
        }

        override func updateTrackingAreas() {
            super.updateTrackingAreas()
            if let existing = trackingAreaRef {
                removeTrackingArea(existing)
            }
            let options: NSTrackingArea.Options = [
                .mouseEnteredAndExited,
                .mouseMoved,
                .cursorUpdate,
                .activeAlways,
                .inVisibleRect
            ]
            let area = NSTrackingArea(rect: bounds, options: options, owner: self, userInfo: nil)
            addTrackingArea(area)
            trackingAreaRef = area
        }

        override func mouseMoved(with event: NSEvent) {
            if NSCursor.current != .pointingHand {
                NSCursor.arrow.set()
            }
        }

        override func mouseEntered(with event: NSEvent) {
            super.mouseEntered(with: event)
            NSCursor.arrow.set()
        }

        override func mouseExited(with event: NSEvent) {
            super.mouseExited(with: event)
            DispatchQueue.main.async { [weak self] in
                self?.window?.resetCursorRects()
            }
        }
    }

    private var cursorResetScheduled = false

    private func scheduleCursorRectReset() {
        guard !cursorResetScheduled else { return }
        cursorResetScheduled = true
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            self.cursorResetScheduled = false
            self.window?.resetCursorRects()
        }
    }

    private final class PaperTintView: NSView {
        override init(frame frameRect: NSRect) {
            super.init(frame: frameRect)
            wantsLayer = true
            layer?.backgroundColor = MarginNoteTheme.documentPaperNSColor.cgColor
            layer?.compositingFilter = "multiplyBlendMode"
            layer?.masksToBounds = true
            layer?.zPosition = 6
        }
        @available(*, unavailable)
        required init?(coder: NSCoder) { fatalError() }
        override func hitTest(_ point: NSPoint) -> NSView? { nil }
    }

    private var toolbarHostingView: ToolbarHostingView<AnyView>?
    private var lastReportedToolbarFrame: CGRect = .null
    private var lastToolbarSignature: ToolbarSignature? = nil

    private struct ToolbarSignature: Equatable {
        let mode: PDFPopoverMode
        let arrowOffset: CGFloat
        let isArrowFlipped: Bool
        let hasTargetCard: Bool
        let isWithinTargetHighlight: Bool
        let isEmphasized: Bool
        let maxWidth: CGFloat?
    }

    private func reportToolbarFrame(_ frameInSelf: CGRect?, isArrowFlipped: Bool) {
        let globalRect: CGRect
        if let frameInSelf, let window, let content = window.contentView {
            let arrow = PDFPassageStyle.arrowHeight
            let pillInSelf = CGRect(
                x: frameInSelf.minX,
                y: frameInSelf.minY + (isArrowFlipped ? arrow : 0),
                width: frameInSelf.width,
                height: max(0, frameInSelf.height - arrow)
            )
            let inContent = convert(pillInSelf, to: content)
            let topY = content.isFlipped ? inContent.minY : (content.bounds.height - inContent.maxY)
            globalRect = CGRect(x: inContent.minX, y: topY, width: inContent.width, height: inContent.height)
        } else {
            globalRect = .null
        }
        guard globalRect != lastReportedToolbarFrame else { return }
        lastReportedToolbarFrame = globalRect
        NotebookDivider.FloatingToolbarOverlay.post(
            source: "pdf",
            frame: globalRect,
            cornerRadius: PDFPassageStyle.radius
        )
    }
    private var selectionCursorOverlay: SelectionCursorOverlayView?
    private var paperTintView: PaperTintView?

    private func ensurePaperTintView() {
        wantsLayer = true
        if paperTintView == nil {
            let tint = PaperTintView(frame: bounds)
            tint.autoresizingMask = [.width, .height]
            addSubview(tint, positioned: .above, relativeTo: nil)
            paperTintView = tint
        } else if let tint = paperTintView, tint.superview !== self {
            addSubview(tint, positioned: .above, relativeTo: nil)
        }
        paperTintView?.frame = bounds
        paperTintView?.layer?.zPosition = 6
    }

    private func ensureSelectionCursorOverlay() {
        ensurePaperTintView()
        if selectionCursorOverlay == nil {
            let overlay = SelectionCursorOverlayView(pdfView: self)
            overlay.frame = bounds
            overlay.autoresizingMask = [.width, .height]
            overlay.wantsLayer = true
            overlay.layer?.zPosition = 20
            addSubview(overlay, positioned: .above, relativeTo: nil)
            selectionCursorOverlay = overlay
        } else if let overlay = selectionCursorOverlay, overlay.superview !== self {
            overlay.wantsLayer = true
            overlay.layer?.zPosition = 20
            addSubview(overlay, positioned: .above, relativeTo: nil)
        }
        if let toolbar = toolbarHostingView, toolbar.superview === self {
            toolbar.wantsLayer = true
            toolbar.layer?.zPosition = 30
            addSubview(toolbar, positioned: .above, relativeTo: nil)
        }
    }
    private var scrollObserver: NSObjectProtocol?
    var onScroll: (() -> Void)?
    private var lastClipOrigin: CGPoint? = nil

    private struct HandleDrag {
        var cardID: UUID? // nil for pendingSelection
        var segmentID: UUID?
        var movingStart: Bool
        var startPage: PDFPage
        var startPoint: CGPoint
        var endPage: PDFPage
        var endPoint: CGPoint
        var grabOffset: CGPoint
        var latestSelection: PDFSelection?
        var hiddenAnnotations: [(page: PDFPage, annotation: PDFAnnotation)] = []
        var originalPending: PendingSelection? = nil
    }
    private var handleDrag: HandleDrag?
    private var lastHandleDragUpdateTime: TimeInterval = 0

    private var pdfScrollView: NSScrollView? {
        subviews.first(where: { $0 is NSScrollView }) as? NSScrollView
    }

    public var activeScrollView: NSScrollView? {
        pdfScrollView ?? documentView?.enclosingScrollView
    }

    public override func setFrameSize(_ newSize: NSSize) {
        let sizeChanged = abs(newSize.width - bounds.width) > PDFNearbyScroll.settleEpsilon
            || abs(newSize.height - bounds.height) > PDFNearbyScroll.settleEpsilon
        // Preserve pending initial layout retries across zero-to-valid and same-size
        // updates; stop only an in-flight display-link scroll when a laid-out view resizes.
        if sizeChanged && !bounds.isEmpty {
            stopScrollAnimation()
        }
        // PDFKit centers the page when a continuous reader changes width.
        // Keep the page point at the top of the pane, even when the badge
        // is already showing the next page. Avoid adding a navigation jump.
        guard newSize.width != bounds.width, newSize.width > 0, newSize.height > 0, !bounds.isEmpty,
              window != nil, autoScales, displayMode == .singlePageContinuous,
              let page = topVisiblePage, let scroll = activeScrollView else {
            super.setFrameSize(newSize)
            return
        }
        let point = convert(readingEdge, to: page)
        let clip = scroll.contentView
        // Avoid accumulating pixel rounding at the start during an animated split.
        let top = clip.isFlipped ? \CGRect.minY : \CGRect.maxY
        let atStart = abs(clip.bounds[keyPath: top] - clip.documentRect[keyPath: top]) <= 1
        let restoring = isRestoringPosition
        isRestoringPosition = true
        defer { isRestoringPosition = restoring }
        super.setFrameSize(newSize)
        alignReadingEdge(point, on: page, in: scroll, atStart: atStart)
    }

    private func alignReadingEdge(_ point: CGPoint, on page: PDFPage,
                                  in scroll: NSScrollView, atStart: Bool = false) {
        let clip = scroll.contentView
        let top = clip.isFlipped ? \CGRect.minY : \CGRect.maxY
        let projectedY = atStart ? clip.documentRect[keyPath: top]
            : clip.convert(convert(point, from: page), from: self).y
        var target = clip.bounds
        target.origin.y += projectedY - target[keyPath: top]
        guard target.origin.y.isFinite else { return }
        clip.scroll(to: clip.constrainBoundsRect(target).origin)
        scroll.reflectScrolledClipView(clip)
    }

    @MainActor
    private final class ScrollAnimationDriver: NSObject {
        weak var owner: InteractivePDFView?
        weak var scrollView: NSScrollView?
        var displayLink: CADisplayLink?
        let startOrigin: NSPoint
        let targetOrigin: NSPoint
        let startTime: CFTimeInterval
        let duration: TimeInterval
        var lastWrittenOrigin: NSPoint
        var isApplyingStep = false

        init(
            owner: InteractivePDFView,
            scrollView: NSScrollView,
            startOrigin: NSPoint,
            targetOrigin: NSPoint,
            duration: TimeInterval
        ) {
            self.owner = owner
            self.scrollView = scrollView
            self.startOrigin = startOrigin
            self.targetOrigin = targetOrigin
            self.startTime = CACurrentMediaTime()
            self.duration = duration
            self.lastWrittenOrigin = startOrigin
        }

        func start() -> Bool {
            guard let owner, owner.window != nil else { return false }
            let link = owner.displayLink(target: self, selector: #selector(tick(_:)))
            displayLink = link
            link.add(to: .main, forMode: .common)
            return true
        }

        func cancel() {
            displayLink?.invalidate()
            displayLink = nil
        }

        @objc private func tick(_ link: CADisplayLink) {
            guard let owner, owner.scrollAnimation === self else {
                cancel()
                return
            }
            guard owner.window != nil, let scrollView else {
                owner.cancelScrollAnimation()
                return
            }
            let elapsed = CACurrentMediaTime() - startTime
            if !(duration > 0 && duration.isFinite && elapsed.isFinite && elapsed < duration) {
                owner.finishScrollAnimation(self)
                return
            }
            let clipView = scrollView.contentView
            let p = PDFNearbyScroll.progress(elapsed: elapsed, duration: duration)
            let next = PDFNearbyScroll.interpolate(from: startOrigin, to: targetOrigin, progress: p)
            isApplyingStep = true
            clipView.scroll(to: next)
            scrollView.reflectScrolledClipView(clipView)
            lastWrittenOrigin = clipView.bounds.origin
            isApplyingStep = false
        }
    }

    private var scrollAnimation: ScrollAnimationDriver?
    private var pendingScrollRetry: Task<Void, Never>?
    private weak var pendingScrollDocument: PDFDocument?
    private var pendingScrollTargetID: UUID?
    private static let maxPendingScrollRetries = 20

    var hasActiveScrollAnimation: Bool {
        scrollAnimation != nil || pendingScrollRetry != nil
    }

    private func stopScrollAnimation() {
        guard let anim = scrollAnimation else { return }
        scrollAnimation = nil
        anim.cancel()
    }

    public func cancelScrollAnimation() {
        pendingScrollRetry?.cancel()
        pendingScrollRetry = nil
        pendingScrollDocument = nil
        pendingScrollTargetID = nil
        stopScrollAnimation()
    }

    private func finishScrollAnimation(_ driver: ScrollAnimationDriver) {
        guard scrollAnimation === driver else { return }
        scrollAnimation = nil
        driver.cancel()
        guard let scrollView = driver.scrollView else { return }
        let clipView = scrollView.contentView
        let wasRestoring = isRestoringPosition
        isRestoringPosition = true
        driver.isApplyingStep = true
        clipView.scroll(to: driver.targetOrigin)
        scrollView.reflectScrolledClipView(clipView)
        driver.lastWrittenOrigin = clipView.bounds.origin
        driver.isApplyingStep = false
        isRestoringPosition = wasRestoring
        if !wasRestoring { reportSettledPosition() }
    }

    private func reportSettledPosition() {
        scrollPositionDebounceWorkItem?.cancel()
        scrollPositionDebounceWorkItem = nil
        guard !isRestoringPosition, let pos = currentVisiblePosition() else { return }
        lastScrollPositionUpdateTime = CACurrentMediaTime()
        onPositionChanged?(pos.pageIndex, pos.pageOffsetY)
    }

    public func scrollToCenter(target: PDFJumpTarget, animated: Bool = true) {
        scrollToCenter(target: target, animated: animated, retryCount: 0)
    }

    private func scrollToCenter(target: PDFJumpTarget, animated: Bool, retryCount: Int) {
        guard let doc = document,
              target.pageIndex >= 0 && target.pageIndex < doc.pageCount,
              let page = doc.page(at: target.pageIndex) else {
            cancelScrollAnimation()
            return
        }

        cancelScrollAnimation()
        modeReturnPoint = nil

        // If target bounds are empty or near-zero, treat as page jump (show top of page)
        if target.bounds.width <= 2 || target.bounds.height <= 2 {
            let wasRestoring = isRestoringPosition
            isRestoringPosition = true
            go(to: page)
            isRestoringPosition = wasRestoring
            if !wasRestoring { reportSettledPosition() }
            return
        }

        layoutDocumentView()

        guard let docView = documentView,
              let scrollView = activeScrollView else {
            let wasRestoring = isRestoringPosition
            isRestoringPosition = true
            go(to: page)
            isRestoringPosition = wasRestoring
            if !wasRestoring { reportSettledPosition() }
            return
        }
        let clipView = scrollView.contentView

        // If view has not finished layout (e.g. view just mounted or sheet dismissing),
        // retry a bounded number of times and snap immediately once layout completes.
        if clipView.bounds.height <= PDFNearbyScroll.minViewportHeight
            || docView.bounds.height <= PDFNearbyScroll.minViewportHeight {
            guard retryCount < Self.maxPendingScrollRetries else { return }
            let targetID = target.id
            pendingScrollDocument = doc
            pendingScrollTargetID = targetID
            pendingScrollRetry = Task { @MainActor [weak self] in
                try? await Task.sleep(for: .milliseconds(50))
                guard !Task.isCancelled,
                      let self,
                      let expectedDoc = self.pendingScrollDocument,
                      self.document === expectedDoc,
                      self.pendingScrollTargetID == targetID else { return }
                self.pendingScrollRetry = nil
                self.pendingScrollDocument = nil
                self.pendingScrollTargetID = nil
                self.scrollToCenter(target: target, animated: false, retryCount: retryCount + 1)
            }
            return
        }

        let isContinuous = displayMode == .singlePageContinuous
        let wasRestoring = isRestoringPosition
        if !isContinuous {
            isRestoringPosition = true
            go(to: page)
            isRestoringPosition = wasRestoring
            layoutDocumentView()
        }

        // The top line of the note in page coordinates is target.bounds.maxY
        let topPointInPage = CGPoint(x: target.bounds.midX, y: target.bounds.maxY)
        let topPointInView = convert(topPointInPage, from: page)
        let topPointInDoc = docView.convert(topPointInView, from: self)
        guard topPointInDoc.x.isFinite, topPointInDoc.y.isFinite else {
            isRestoringPosition = true
            go(to: page)
            isRestoringPosition = wasRestoring
            if !wasRestoring { reportSettledPosition() }
            return
        }

        let viewHeight = clipView.bounds.height
        let minY = docView.bounds.minY
        let maxY = max(minY, docView.bounds.maxY - viewHeight)
        let clampedScrollY = min(maxY, max(minY, topPointInDoc.y - viewHeight / 2.0))
        let startOrigin = clipView.bounds.origin
        let targetPoint = NSPoint(x: startOrigin.x, y: clampedScrollY)
        let distance = abs(targetPoint.y - startOrigin.y)

        if distance <= PDFNearbyScroll.settleEpsilon {
            if !wasRestoring { reportSettledPosition() }
            return
        }

        let reduceMotion = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
        let shouldAnimate = isContinuous && PDFNearbyScroll.shouldAnimate(
            distance: distance,
            viewportHeight: viewHeight,
            requestedAnimated: animated,
            reduceMotion: reduceMotion,
            isWindowReady: window != nil,
            isRestoring: wasRestoring
        )

        if shouldAnimate {
            let duration = PDFNearbyScroll.duration(distance: distance, viewportHeight: viewHeight)
            let driver = ScrollAnimationDriver(
                owner: self,
                scrollView: scrollView,
                startOrigin: startOrigin,
                targetOrigin: targetPoint,
                duration: duration
            )
            scrollAnimation = driver
            if !driver.start() {
                scrollAnimation = nil
            }
        } else {
            // For distant jumps in continuous mode, prime the target page without emitting
            // an intermediate top-of-page position callback, then align to the exact excerpt.
            isRestoringPosition = true
            var finalPoint = targetPoint
            if isContinuous, !visiblePages.contains(page) {
                go(to: page)
                let refreshedView = convert(topPointInPage, from: page)
                let refreshedDoc = docView.convert(refreshedView, from: self)
                if refreshedDoc.y.isFinite {
                    let refreshedY = min(maxY, max(minY, refreshedDoc.y - viewHeight / 2.0))
                    finalPoint = NSPoint(x: clipView.bounds.origin.x, y: refreshedY)
                }
            }
            clipView.scroll(to: finalPoint)
            scrollView.reflectScrolledClipView(clipView)
            isRestoringPosition = wasRestoring
            if !wasRestoring { reportSettledPosition() }
        }
    }

    private var scrollerStyleObserver: NSObjectProtocol?
    private let pageSeparatorLayer: CAShapeLayer = {
        let layer = CAShapeLayer()
        layer.fillColor = CGColor(gray: 0.90, alpha: 1.0)
        layer.zPosition = 5
        return layer
    }()

    /// Draws subtle full-width horizontal hairlines at visible inter-page seams
    /// while keeping the surrounding PDFView backdrop pure white (no gray edge bars).
    func updatePageSeparators() {
        wantsLayer = true
        guard let rootLayer = layer else { return }
        if pageSeparatorLayer.superlayer !== rootLayer {
            rootLayer.addSublayer(pageSeparatorLayer)
        }
        let rects = horizontalPageDividerRects()
        let path = CGMutablePath()
        for rect in rects { path.addRect(rect) }
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        pageSeparatorLayer.frame = bounds
        pageSeparatorLayer.path = rects.isEmpty ? nil : path
        CATransaction.commit()
    }

    /// Keep the PDF scrollbar floating over the page on macOS, even when a
    /// mouse is connected or System Settings prefers legacy scroll bars.
    func applyFloatingOverlayScroller() {
        guard let scroll = activeScrollView else { return }
        let changed = scroll.scrollerStyle != .overlay
        if changed { scroll.scrollerStyle = .overlay }
        scroll.automaticallyAdjustsContentInsets = false
        scroll.contentInsets = NSEdgeInsetsZero
        scroll.scrollerInsets = NSEdgeInsetsZero
        if changed && autoScales { layoutDocumentView() }
    }

    private func observeScrollerStyle() {
        guard scrollerStyleObserver == nil else { return }
        scrollerStyleObserver = NotificationCenter.default.addObserver(
            forName: NSScroller.preferredScrollerStyleDidChangeNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated { self?.applyFloatingOverlayScroller() }
        }
    }

    private func removeScrollerStyleObserver() {
        if let scrollerStyleObserver {
            NotificationCenter.default.removeObserver(scrollerStyleObserver)
            self.scrollerStyleObserver = nil
        }
    }

    public override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        self.focusRingType = .none
        applySubtlePageSeparators()
        applyFloatingOverlayScroller()
        ensurePaperTintView()
    }

    public required init?(coder: NSCoder) {
        super.init(coder: coder)
        self.focusRingType = .none
        applySubtlePageSeparators()
        applyFloatingOverlayScroller()
        ensurePaperTintView()
    }

    public override func acceptsFirstMouse(for event: NSEvent?) -> Bool {
        true
    }

    public override var acceptsFirstResponder: Bool {
        true
    }

    public override func scrollWheel(with event: NSEvent) {
        cancelScrollAnimation()
        if event.type == .scrollWheel {
            super.scrollWheel(with: event)
        }
        onScroll?()
    }

    public override func magnify(with event: NSEvent) {
        cancelScrollAnimation()
        super.magnify(with: event)
    }

    public override func keyDown(with event: NSEvent) {
        cancelScrollAnimation()
        super.keyDown(with: event)
    }

    public override func hitTest(_ point: NSPoint) -> NSView? {
        if let toolbar = toolbarHostingView, !toolbar.isHidden {
            let pointInSelf = superview.map { convert(point, from: $0) } ?? point
            if toolbar.frame.contains(pointInSelf) {
                return toolbar.hitTest(pointInSelf) ?? toolbar
            }
        }
        return super.hitTest(point)
    }

    public override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        applyFloatingOverlayScroller()
        if window != nil {
            observeScrollerStyle()
            setupScrollObserver()
            if let pending = pendingRestorePosition {
                pendingRestorePosition = nil
                restorePosition(pageIndex: pending.pageIndex, pageOffsetY: pending.pageOffsetY)
            }
        } else {
            if holdTracker?.link != nil { holdTracker = nil }
            cancelScrollAnimation()
            removeScrollerStyleObserver()
            removeScrollObserver()
            hideToolbar()
        }
    }

    fileprivate func prepareForDocumentChange() {
        destinationNavigationHandler = nil
        if holdTracker?.link != nil { holdTracker = nil }
        cancelScrollAnimation()
        pageClickTask?.cancel()
        modeReturnPoint = nil
        if scrollPositionDebounceWorkItem != nil, !isRestoringPosition, let position = currentVisiblePosition() {
            onPositionChanged?(position.pageIndex, position.pageOffsetY)
        }
        scrollPositionDebounceWorkItem?.cancel()
        scrollPositionDebounceWorkItem = nil
        pendingRestorePosition = nil
        lastClipOrigin = nil
        onPositionChanged = nil
    }

    public func currentVisiblePosition() -> (pageIndex: Int, pageOffsetY: CGFloat)? {
        guard let position = readingPositionAtTop() else { return nil }
        return (position.index, position.offset)
    }

    public func restorePosition(pageIndex: Int, pageOffsetY: CGFloat) {
        cancelScrollAnimation()
        guard let doc = document, pageIndex >= 0, pageIndex < doc.pageCount,
              let page = doc.page(at: pageIndex) else { return }

        if pageOffsetY <= 1 {
            isRestoringPosition = true
            go(to: page)
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.15) { [weak self] in
                self?.isRestoringPosition = false
            }
            return
        }

        layoutDocumentView()
        guard let scrollView = activeScrollView,
              let docView = documentView else {
            isRestoringPosition = true
            go(to: page)
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.15) { [weak self] in
                self?.isRestoringPosition = false
            }
            return
        }
        let clipView = scrollView.contentView
        if clipView.bounds.height <= 10 || docView.bounds.height <= 10 {
            pendingRestorePosition = (pageIndex, pageOffsetY)
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.05) { [weak self] in
                if let pending = self?.pendingRestorePosition {
                    self?.pendingRestorePosition = nil
                    self?.restorePosition(pageIndex: pending.pageIndex, pageOffsetY: pending.pageOffsetY)
                }
            }
            return
        }

        isRestoringPosition = true
        let pageBounds = page.bounds(for: .cropBox)
        let targetY = max(pageBounds.minY, pageBounds.maxY - pageOffsetY)
        let dest = PDFDestination(page: page, at: CGPoint(x: pageBounds.minX, y: targetY))
        withInternalNavigation {
            go(to: dest)
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.20) { [weak self] in
            self?.isRestoringPosition = false
        }
    }

    private func setupScrollObserver() {
        removeScrollObserver()
        guard let clipView = pdfScrollView?.contentView else { return }
        clipView.postsBoundsChangedNotifications = true
        scrollObserver = NotificationCenter.default.addObserver(
            forName: NSView.boundsDidChangeNotification,
            object: clipView,
            queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self else { return }
                self.updatePageSeparators()
                if self.toolbarHostingView?.isHidden == false || self.activeToolbarOwner == .pdf || self.pendingSelection != nil {
                    self.updateToolbarPosition()
                }
                self.selectionCursorOverlay?.needsDisplay = true
                if let clip = self.pdfScrollView?.contentView {
                    let currentOrigin = clip.bounds.origin
                    if let anim = self.scrollAnimation, !anim.isApplyingStep {
                        if abs(currentOrigin.x - anim.lastWrittenOrigin.x) > PDFNearbyScroll.settleEpsilon
                            || abs(currentOrigin.y - anim.lastWrittenOrigin.y) > PDFNearbyScroll.settleEpsilon {
                            self.cancelScrollAnimation()
                        }
                    }
                    if let last = self.lastClipOrigin {
                        if currentOrigin != last {
                            self.lastClipOrigin = currentOrigin
                            if self.scrollAnimation?.isApplyingStep != true {
                                self.onScroll?()
                            }
                            if !self.isRestoringPosition && self.scrollAnimation == nil {
                                let now = CACurrentMediaTime()
                                if now - self.lastScrollPositionUpdateTime > 0.25 {
                                    self.lastScrollPositionUpdateTime = now
                                    if let pos = self.currentVisiblePosition() {
                                        self.onPositionChanged?(pos.pageIndex, pos.pageOffsetY)
                                    }
                                }
                                self.scrollPositionDebounceWorkItem?.cancel()
                                let item = DispatchWorkItem { [weak self] in
                                    guard let self, !self.isRestoringPosition else { return }
                                    if let pos = self.currentVisiblePosition() {
                                        self.onPositionChanged?(pos.pageIndex, pos.pageOffsetY)
                                    }
                                }
                                self.scrollPositionDebounceWorkItem = item
                                DispatchQueue.main.asyncAfter(deadline: .now() + 0.30, execute: item)
                            }
                        }
                    } else {
                        self.lastClipOrigin = currentOrigin
                    }
                }
            }
        }
    }

    func removeScrollObserver() {
        scrollPositionDebounceWorkItem?.cancel()
        scrollPositionDebounceWorkItem = nil
        if let scrollObserver {
            NotificationCenter.default.removeObserver(scrollObserver)
            self.scrollObserver = nil
        }
    }

    public override func layout() {
        super.layout()
        applyFloatingOverlayScroller()
        updatePageSeparators()
        ensurePaperTintView()
        if scrollObserver == nil && window != nil {
            setupScrollObserver()
        }
        if let overlay = selectionCursorOverlay {
            overlay.frame = bounds
            overlay.needsDisplay = true
        }
        updateToolbarPosition()
    }

    public override func layoutDocumentView() {
        super.layoutDocumentView()
        updatePageSeparators()
    }

    func updateToolbarPosition() {
        guard activeToolbarOwner == .pdf || pendingSelection != nil else {
            hideToolbar()
            return
        }
        if let emp = selectedEmphasisPhrase,
           let doc = document,
           let page = doc.page(at: emp.hitLine.page) {
            guard hasVisibleHighlightRects([emp.hitLine], in: doc) else {
                hideToolbar()
                return
            }
            showEmphasisToolbar(phrase: emp.text, page: page, lineRect: emp.hitLine)
        } else if let pending = pendingSelection {
            if let doc = document, !pending.rects.isEmpty, !hasVisibleHighlightRects(pending.rects, in: doc) {
                hideToolbar()
                return
            }
            let isWithin = checkIfPendingWithinTarget(pending, targetCardID: targetCardID)
            let startHeight = CGFloat(pending.rects.first?.height ?? 16)
            let endHeight = CGFloat(pending.rects.last?.height ?? 16)
            showToolbar(
                mode: .create,
                targetPage: pending.endPage,
                endPoint: pending.endPoint,
                endLineHeight: endHeight,
                startPage: pending.startPage,
                startPoint: pending.startPoint,
                startLineHeight: startHeight,
                hasTargetCard: targetCardID != nil,
                isWithinTargetHighlight: isWithin
            )
        } else if let cardID = selectedCardID,
                  let card = cards.first(where: { $0.id == cardID }),
                  let doc = document {
            let segment = card.effectiveSegments.first(where: { $0.id == selectedSegmentID }) ?? card.effectiveSegments.first
            let rects = (segment?.rects.isEmpty == false) ? segment!.rects : PDFHighlightResolver.lineRects(for: card, in: doc)
            if let first = rects.first, let last = rects.last,
               let firstPage = doc.page(at: first.page),
               let lastPage = doc.page(at: last.page) {
                guard hasVisibleHighlightRects(rects, in: doc) else {
                    hideToolbar()
                    return
                }
                let startPt = endpoint(for: first, start: true)
                let endPt = endpoint(for: last, start: false)
                showToolbar(
                    mode: .edit(colorIndex: card.colorIndex),
                    targetPage: lastPage,
                    endPoint: endPt,
                    endLineHeight: CGFloat(last.height),
                    startPage: firstPage,
                    startPoint: startPt,
                    startLineHeight: CGFloat(first.height),
                    hasTargetCard: true,
                    isWithinTargetHighlight: true
                )
            } else {
                hideToolbar()
            }
        } else {
            hideToolbar()
        }
    }

    private func hasVisibleHighlightRects(_ rects: [HighlightRect], in document: PDFDocument) -> Bool {
        let visibleBounds = bounds
        guard !visibleBounds.isEmpty else { return false }
        for rect in rects {
            guard let page = document.page(at: rect.page) else { continue }
            let pageRect = CGRect(x: rect.x, y: rect.y, width: rect.width, height: rect.height)
            let viewRect = convert(pageRect, from: page)
            if viewRect.intersects(visibleBounds) {
                return true
            }
        }
        return false
    }

    private static var toolbarSizeCache: [String: CGSize] = [:]

    private func currentEmphasisMatch() -> (cardID: UUID, phrase: String, rects: [HighlightRect])? {
        guard let targetID = targetCardID ?? selectedCardID,
              let card = cards.first(where: { $0.id == targetID }),
              !card.emphasisList.isEmpty else { return nil }
        let candidateText: String
        if let pending = pendingSelection {
            candidateText = pending.text.trimmingCharacters(in: .whitespacesAndNewlines)
        } else {
            candidateText = card.highlightText.trimmingCharacters(in: .whitespacesAndNewlines)
        }
        guard let matched = ExcerptSegment.matchingEmphasisPhrase(for: candidateText, in: card.emphasisList) else {
            return nil
        }
        let matchedRects: [HighlightRect]
        if card.emphasisList.count <= 1 && !card.emphasisRects.isEmpty {
            matchedRects = card.emphasisRects
        } else if let doc = document {
            var lookupCard = card
            lookupCard.emphasisRects = []
            let resolved = PDFHighlightResolver.lineRects(forPhrase: matched, in: lookupCard, in: doc)
            matchedRects = resolved.isEmpty ? (pendingSelection?.rects ?? card.emphasisRects) : resolved
        } else {
            matchedRects = pendingSelection?.rects ?? card.emphasisRects
        }
        return (targetID, matched, matchedRects)
    }

    private func measuredToolbarSize(
        for mode: PDFPopoverMode,
        hasTargetCard: Bool,
        isWithinTargetHighlight: Bool,
        isEmphasized: Bool
    ) -> CGSize {
        let key: String
        switch mode {
        case .create:
            key = "create_\(hasTargetCard)_\(isWithinTargetHighlight)_\(isEmphasized)"
        case .edit:
            key = "edit_\(isEmphasized)"
        case .emphasisSelection:
            key = "emphasis"
        }
        if let cached = Self.toolbarSizeCache[key] {
            return cached
        }
        let measureView = PDFPopoverToolbarView(
            mode: mode,
            arrowOffset: 20,
            isArrowFlipped: false,
            hasTargetCard: hasTargetCard,
            isWithinTargetHighlight: isWithinTargetHighlight,
            isEmphasized: isEmphasized
        )
        let measured = NSHostingView(rootView: measureView).fittingSize
        let safeSize = CGSize(width: max(measured.width, 240.0), height: max(measured.height, 46.0))
        Self.toolbarSizeCache[key] = safeSize
        return safeSize
    }

    private func showToolbar(
        mode: PDFPopoverMode,
        targetPage: PDFPage?,
        endPoint: CGPoint,
        endLineHeight: CGFloat = 16.0,
        startPage: PDFPage? = nil,
        startPoint: CGPoint? = nil,
        startLineHeight: CGFloat? = nil,
        hasTargetCard: Bool = false,
        isWithinTargetHighlight: Bool = false
    ) {
        guard let targetPage else { hideToolbar(); return }
        let isEmphasized = (mode != .create || (hasTargetCard && isWithinTargetHighlight))
            && currentEmphasisMatch() != nil

        let measuredSize = measuredToolbarSize(
            for: mode,
            hasTargetCard: hasTargetCard,
            isWithinTargetHighlight: isWithinTargetHighlight,
            isEmphasized: isEmphasized
        )
        let maxAllowedWidth = max(180.0, bounds.width - 20.0)
        let toolbarWidth = min(measuredSize.width, maxAllowedWidth)
        let needsScroll = measuredSize.width > maxAllowedWidth
        let toolbarHeight = measuredSize.height

        let endDims = Self.handleDimensions(for: endLineHeight, scale: self.scaleFactor)
        let stemHeight = endDims.stemHeight
        let knobSize = endDims.knobSize

        // Bottom of the upside-down knob head in page coordinates
        let knobBottomPage = CGPoint(x: endPoint.x, y: endPoint.y - stemHeight / 2 - knobSize)
        let knobBottomView = convert(knobBottomPage, from: targetPage)
        let knobXView = knobBottomView.x

        var x = knobXView - toolbarWidth / 2.0
        let minX: CGFloat = 10.0
        let maxX: CGFloat = max(minX, bounds.width - toolbarWidth - 10.0)
        x = max(minX, min(x, maxX))

        let arrowOffset = max(14, min(knobXView - x - 7, toolbarWidth - 28))

        let marginFromKnob: CGFloat = 6.0
        let spaceBelow = knobBottomView.y - marginFromKnob - toolbarHeight
        let fitsBelow = spaceBelow >= 10.0

        let sPage = startPage ?? targetPage
        let sPt = startPoint ?? endPoint
        let startDims = Self.handleDimensions(for: startLineHeight ?? endLineHeight, scale: self.scaleFactor)
        let sHeight = startDims.stemHeight
        let sKnobSize = startDims.knobSize
        let knobTopPage = CGPoint(x: sPt.x, y: sPt.y + sHeight / 2 + sKnobSize)
        let knobTopView = convert(knobTopPage, from: sPage)

        let spaceAbove = bounds.height - (knobTopView.y + marginFromKnob + toolbarHeight)
        let fitsAbove = spaceAbove >= 10.0

        let isArrowFlipped: Bool
        var y: CGFloat

        if fitsBelow {
            isArrowFlipped = false
            y = knobBottomView.y - marginFromKnob - toolbarHeight
        } else if fitsAbove {
            isArrowFlipped = true
            y = knobTopView.y + marginFromKnob
        } else {
            if spaceAbove >= spaceBelow {
                isArrowFlipped = true
                y = knobTopView.y + marginFromKnob
            } else {
                isArrowFlipped = false
                y = knobBottomView.y - marginFromKnob - toolbarHeight
            }
        }

        // Strict vertical clamping inside view bounds
        let minY: CGFloat = 8.0
        let maxY: CGFloat = max(minY, bounds.height - toolbarHeight - 8.0)
        y = max(minY, min(y, maxY))

        let toolbarView = PDFPopoverToolbarView(
            mode: mode,
            arrowOffset: arrowOffset,
            isArrowFlipped: isArrowFlipped,
            onCopy: { [weak self] in
                self?.handleToolbarCopy()
            },
            onSelectColor: { [weak self] colorIdx in
                self?.handleToolbarColor(colorIdx)
            },
            onEdit: { [weak self] in
                self?.handleToolbarEdit()
            },
            onSplitView: { [weak self] in
                self?.handleToolbarSplitView()
            },
            onDelete: { [weak self] in
                self?.handleToolbarDelete()
            },
            onEmphasize: { [weak self] in
                self?.handleToolbarEmphasize()
            },
            onAsTitle: { [weak self] in
                self?.handleToolbarAsTitle()
            },
            onAddToComments: { [weak self] in
                self?.handleToolbarAddToComments()
            },
            onMerge: { [weak self] in
                self?.handleToolbarMerge()
            },
            onLookUp: { [weak self] in
                self?.handleToolbarLookUp()
            },
            onSpeak: { [weak self] in
                self?.handleToolbarSpeak()
            },
            onResearch: { [weak self] in
                self?.handleToolbarResearch()
            },
            onComment: { [weak self] in
                self?.handleToolbarComment()
            },
            onTag: { [weak self] in
                self?.handleToolbarTag()
            },
            hasTargetCard: hasTargetCard,
            isWithinTargetHighlight: isWithinTargetHighlight,
            isEmphasized: isEmphasized,
            maxWidth: needsScroll ? toolbarWidth : nil
        )

        let frame = CGRect(x: x, y: y, width: toolbarWidth, height: toolbarHeight)
        let signature = ToolbarSignature(
            mode: mode,
            arrowOffset: arrowOffset,
            isArrowFlipped: isArrowFlipped,
            hasTargetCard: hasTargetCard,
            isWithinTargetHighlight: isWithinTargetHighlight,
            isEmphasized: isEmphasized,
            maxWidth: needsScroll ? toolbarWidth : nil
        )
        if let existing = toolbarHostingView {
            if existing.isHidden || lastToolbarSignature != signature {
                existing.rootView = AnyView(toolbarView)
                lastToolbarSignature = signature
            }
            if existing.frame != frame {
                existing.frame = frame
            }
            let wasHidden = existing.isHidden
            existing.isHidden = false
            if wasHidden {
                addSubview(existing, positioned: .above, relativeTo: nil)
                scheduleCursorRectReset()
            }
        } else {
            let hosting = ToolbarHostingView(rootView: AnyView(toolbarView))
            hosting.frame = frame
            hosting.wantsLayer = true
            hosting.layer?.zPosition = 30
            addSubview(hosting, positioned: .above, relativeTo: nil)
            toolbarHostingView = hosting
            lastToolbarSignature = signature
            scheduleCursorRectReset()
        }
        reportToolbarFrame(frame, isArrowFlipped: isArrowFlipped)
    }

    func hideToolbar() {
        reportToolbarFrame(nil, isArrowFlipped: false)
        guard let toolbar = toolbarHostingView, !toolbar.isHidden else { return }
        toolbar.isHidden = true
        toolbar.rootView = AnyView(EmptyView())
        lastToolbarSignature = nil
        NotificationCenter.default.post(name: .marginGraphClearTooltips, object: nil)
        scheduleCursorRectReset()
    }

    func showEmphasisToolbar(phrase: String, page: PDFPage, lineRect: HighlightRect) {
        setupScrollObserver()
        let measureView = PDFPopoverToolbarView(
            mode: .emphasisSelection(phrase: phrase),
            arrowOffset: 20,
            isArrowFlipped: false
        )
        let measured = NSHostingView(rootView: measureView).fittingSize
        let toolbarWidth = max(measured.width, 160.0)
        let toolbarHeight = max(measured.height, 36.0)

        let topCenterPage = CGPoint(x: lineRect.x + lineRect.width / 2.0, y: lineRect.y + lineRect.height)
        let topCenterView = convert(topCenterPage, from: page)

        var x = topCenterView.x - toolbarWidth / 2.0
        let minX: CGFloat = 10.0
        let maxX: CGFloat = max(minX, bounds.width - toolbarWidth - 18.0)
        x = max(minX, min(x, maxX))

        let arrowOffset = max(14, min(topCenterView.x - x - 7, toolbarWidth - 28))

        let fitsAbove = (topCenterView.y + 6.0 + toolbarHeight) <= (bounds.height - 10.0)
        let isArrowFlipped = fitsAbove

        var y: CGFloat
        if fitsAbove {
            y = topCenterView.y + 6.0
        } else {
            let bottomCenterPage = CGPoint(x: lineRect.x + lineRect.width / 2.0, y: lineRect.y)
            let bottomCenterView = convert(bottomCenterPage, from: page)
            y = bottomCenterView.y - toolbarHeight - 6.0
        }
        let minY: CGFloat = 8.0
        let maxY: CGFloat = max(minY, bounds.height - toolbarHeight - 8.0)
        y = max(minY, min(y, maxY))

        let toolbarView = PDFPopoverToolbarView(
            mode: .emphasisSelection(phrase: phrase),
            arrowOffset: arrowOffset,
            isArrowFlipped: isArrowFlipped,
            onLookUp: { [weak self] in
                self?.handleToolbarLookUp()
            },
            onSpeak: { [weak self] in
                self?.handleToolbarSpeak()
            },
            onResearch: { [weak self] in
                self?.handleToolbarResearch()
            },
            onDeleteEmphasis: { [weak self] in
                self?.handleDeleteEmphasis()
            }
        )

        let frame = CGRect(x: x, y: y, width: toolbarWidth, height: toolbarHeight)
        if let existing = toolbarHostingView {
            existing.rootView = AnyView(toolbarView)
            existing.frame = frame
            existing.isHidden = false
            addSubview(existing, positioned: .above, relativeTo: nil)
            scheduleCursorRectReset()
        } else {
            let hosting = ToolbarHostingView(rootView: AnyView(toolbarView))
            hosting.frame = frame
            hosting.wantsLayer = true
            hosting.layer?.zPosition = 30
            addSubview(hosting, positioned: .above, relativeTo: nil)
            toolbarHostingView = hosting
            scheduleCursorRectReset()
        }
        lastToolbarSignature = nil
        reportToolbarFrame(frame, isArrowFlipped: isArrowFlipped)
    }

    func renderEmphasisSelectionHighlight(_ emp: EmphasisHitInfo) {
        clearEmphasisSelectionHighlight()
        clearHandles()
        guard let document else { return }
        for r in emp.rects {
            guard let page = document.page(at: r.page) else { continue }
            let rect = CGRect(x: r.x, y: r.y, width: r.width, height: r.height)
            let annot = PDFHighlightResolver.createHighlightAnnotation(
                bounds: rect,
                color: MarginNoteTheme.nsCursorColor.withAlphaComponent(0.35),
                contents: "MarginGraph-emphasis-selected-highlight"
            )
            ReaderAnnotations.add(annot, to: page, as: .emphasis)
        }
        if let first = emp.rects.first, let last = emp.rects.last,
           let firstPage = document.page(at: first.page),
           let lastPage = document.page(at: last.page) {
            let startPt = endpoint(for: first, start: true)
            let endPt = endpoint(for: last, start: false)
            addHandle(to: firstPage, at: startPt, lineHeight: CGFloat(first.height), accent: MarginNoteTheme.nsCursorColor, isStart: true)
            addHandle(to: lastPage, at: endPt, lineHeight: CGFloat(last.height), accent: MarginNoteTheme.nsCursorColor, isStart: false)
        }
        setNeedsDisplay(bounds)
    }

    func clearEmphasisSelectionHighlight() {
        guard let document else { return }
        ReaderAnnotations.clear(.emphasis, in: document)
        setNeedsDisplay(bounds)
    }

    private func removeEmphasis(cardID: UUID, phrase: String, rects: [HighlightRect]) {
        deleteEmphasisHandler?(cardID, phrase, rects)

        let clean = phrase.trimmingCharacters(in: .whitespacesAndNewlines)
        var cardRemovedAll = false
        var cleanupRects = rects

        if let idx = cards.firstIndex(where: { $0.id == cardID }) {
            var card = cards[idx]
            if !clean.isEmpty {
                card.emphasisList.removeAll { ExcerptSegment.emphasisMatches($0, clean) }
            } else if card.emphasisList.count <= 1 {
                card.emphasisList.removeAll()
            }
            if card.emphasisList.isEmpty {
                cardRemovedAll = true
                cleanupRects.append(contentsOf: card.emphasisRects)
                cleanupRects.append(contentsOf: card.highlightRects)
                card.emphasisRects = []
            } else {
                card.emphasisRects.removeAll { r in
                    rects.contains { e in
                        e.page == r.page && abs(e.y - r.y) < 2.0 && abs(e.x - r.x) < 4.0
                    }
                }
            }
            cards[idx] = card
        }

        if let doc = document {
            for r in cleanupRects {
                guard let page = doc.page(at: r.page) else { continue }
                let rBox = CGRect(x: r.x - 4, y: r.y - 4, width: r.width + 8, height: r.height + 8)
                let annotsToRemove = page.annotations.filter { annot in
                    (annot is DottedLineAnnotation || annot.marginGraphTag == "MarginGraph-card-emphasis" || annot.contents == "MarginGraph-card-emphasis") &&
                    annot.bounds.intersects(rBox)
                }
                for annot in annotsToRemove {
                    page.removeAnnotation(annot)
                }
            }
        }
        if cardRemovedAll {
            setNeedsDisplay(bounds)
        }
    }

    private func handleDeleteEmphasis() {
        guard let emp = selectedEmphasisPhrase else { return }
        removeEmphasis(cardID: emp.cardID, phrase: emp.text, rects: emp.rects)
        clearEmphasisSelectionHighlight()
        selectedEmphasisPhrase = nil
        updateToolbarPosition()
        setNeedsDisplay(bounds)
    }

    private func selectedTextForLookup() -> String? {
        let textToSearch: String
        if let emp = selectedEmphasisPhrase {
            textToSearch = emp.text.trimmingCharacters(in: .whitespacesAndNewlines)
        } else if let pending = pendingSelection {
            textToSearch = pending.text.trimmingCharacters(in: .whitespacesAndNewlines)
        } else if let cardID = selectedCardID, let card = cards.first(where: { $0.id == cardID }) {
            textToSearch = (!card.highlightText.isEmpty ? card.highlightText : card.title).trimmingCharacters(in: .whitespacesAndNewlines)
        } else {
            return nil
        }
        return textToSearch.isEmpty ? nil : textToSearch
    }

    private func currentToolbarAnchorRect() -> CGRect {
        if let toolbar = toolbarHostingView, !toolbar.isHidden {
            let f = toolbar.frame
            return CGRect(x: f.minX, y: bounds.height - f.maxY, width: f.width, height: f.height)
        }
        return CGRect(x: bounds.midX - 10, y: bounds.midY - 10, width: 20, height: 20)
    }

    private func makePendingExcerpt() -> PDFExcerpt? {
        guard let pending = pendingSelection, let document else { return nil }
        let startPageIdx = pageIndex(of: pending.startPage, in: document) ?? 0
        let rect = pending.selection.bounds(for: pending.startPage)
        return PDFExcerpt(
            bookMD5: bookMD5,
            pageIndex: startPageIdx,
            bounds: rect,
            text: pending.text,
            croppedImageData: nil,
            highlightRects: pending.rects,
            startPos: pending.startPoint,
            endPos: pending.endPoint
        )
    }

    private func handleToolbarLookUp() {
        guard let text = selectedTextForLookup() else { return }
        lookUpHandler?(text, currentToolbarAnchorRect())
    }

    private func handleToolbarComment() {
        let anchor = currentToolbarAnchorRect()
        if let id = targetCardID ?? selectedCardID {
            commentHandler?(id, nil, anchor)
        } else if let excerpt = makePendingExcerpt() {
            commentHandler?(nil, excerpt, anchor)
        }
    }

    private func handleToolbarTag() {
        let anchor = currentToolbarAnchorRect()
        if let id = targetCardID ?? selectedCardID {
            tagHandler?(id, nil, anchor)
        } else if let excerpt = makePendingExcerpt() {
            tagHandler?(nil, excerpt, anchor)
        }
    }

    private func handleToolbarSpeak() {
        guard let text = selectedTextForLookup() else { return }
        DictionarySpeaker.shared.speak(text, id: "toolbar:\(DictionaryTextNormalizer.normalize(text))")
    }

    private func handleToolbarResearch() {
        guard let textToSearch = selectedTextForLookup() else { return }
        if let encoded = textToSearch.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed),
           let url = URL(string: "https://www.google.com/search?q=\(encoded)") {
            NSWorkspace.shared.open(url)
        }
    }

    private func handleToolbarCopy() {
        if let pending = pendingSelection {
            NSPasteboard.general.clearContents()
            NSPasteboard.general.setString(pending.text, forType: .string)
            clearPendingSelection()
            clearBrackets()
            hideToolbar()
            if let targetID = targetCardID, let card = cards.first(where: { $0.id == targetID }), let doc = document {
                let rects = PDFHighlightResolver.lineRects(for: card, in: doc)
                let accent = NSColor(MarginNoteTheme.cardColors(for: card.colorIndex).accent)
                installHandleAnnotations(for: card, lineRects: rects, accent: accent)
            }
            targetCardID = nil
        } else if let cardID = selectedCardID, let card = cards.first(where: { $0.id == cardID }) {
            NSPasteboard.general.clearContents()
            NSPasteboard.general.setString(card.clipboardContent, forType: .string)
        }
    }

    private func handleToolbarColor(_ colorIdx: Int) {
        clearBrackets()
        targetCardID = nil
        if let pending = pendingSelection, let document {
            let startPageIdx = pageIndex(of: pending.startPage, in: document) ?? 0
            let bounds = pending.selection.bounds(for: pending.startPage)
            let excerpt = PDFExcerpt(
                bookMD5: bookMD5,
                pageIndex: startPageIdx,
                bounds: bounds,
                text: pending.text,
                croppedImageData: nil,
                highlightRects: pending.rects,
                startPos: pending.startPoint,
                endPos: pending.endPoint
            )
            clearPendingSelection()
            hideToolbar()
            createCardWithColorHandler?(excerpt, colorIdx)
        } else if let cardID = selectedCardID {
            changeCardColorHandler?(cardID, colorIdx)
            if let idx = cards.firstIndex(where: { $0.id == cardID }) {
                cards[idx].colorIndex = colorIdx
            }
            if let doc = document, let card = cards.first(where: { $0.id == cardID }) {
                let rects = PDFHighlightResolver.lineRects(for: card, in: doc)
                let accent = NSColor(MarginNoteTheme.cardColors(for: colorIdx).accent)
                clearHandles()
                installHandleAnnotations(for: card, lineRects: rects, accent: accent)
            }
            updateToolbarPosition()
        }
    }

    private func handleToolbarAsTitle() {
        guard let targetID = targetCardID ?? selectedCardID else { return }
        let text: String
        if let pending = pendingSelection {
            text = pending.text.trimmingCharacters(in: .whitespacesAndNewlines)
        } else if let card = cards.first(where: { $0.id == targetID }) {
            text = (!card.highlightText.isEmpty ? card.highlightText : card.title).trimmingCharacters(in: .whitespacesAndNewlines)
        } else {
            return
        }
        guard !text.isEmpty else { return }
        asTitleHandler?(targetID, text)
        clearPendingSelection()
        clearBrackets()
        hideToolbar()
        if let card = cards.first(where: { $0.id == targetID }), let doc = document {
            let rects = PDFHighlightResolver.lineRects(for: card, in: doc)
            let accent = NSColor(MarginNoteTheme.cardColors(for: card.colorIndex).accent)
            installHandleAnnotations(for: card, lineRects: rects, accent: accent)
        }
        targetCardID = nil
    }

    private func handleToolbarAddToComments() {
        guard let targetID = targetCardID ?? selectedCardID else { return }
        let text: String
        if let pending = pendingSelection {
            text = pending.text.trimmingCharacters(in: .whitespacesAndNewlines)
        } else if let card = cards.first(where: { $0.id == targetID }) {
            text = (!card.highlightText.isEmpty ? card.highlightText : card.title).trimmingCharacters(in: .whitespacesAndNewlines)
        } else {
            return
        }
        guard !text.isEmpty else { return }
        addToCommentsHandler?(targetID, text)
        clearPendingSelection()
        clearBrackets()
        hideToolbar()
        if let card = cards.first(where: { $0.id == targetID }), let doc = document {
            let rects = PDFHighlightResolver.lineRects(for: card, in: doc)
            let accent = NSColor(MarginNoteTheme.cardColors(for: card.colorIndex).accent)
            installHandleAnnotations(for: card, lineRects: rects, accent: accent)
        }
        targetCardID = nil
    }

    private func handleToolbarMerge() {
        guard let targetID = targetCardID ?? selectedCardID else { return }
        guard let pending = pendingSelection else { return }
        let text = pending.text.trimmingCharacters(in: .whitespacesAndNewlines)
        mergeHandler?(targetID, text, pending.rects)
        clearPendingSelection()
        clearBrackets()
        hideToolbar()
        targetCardID = nil
    }

    private func handleToolbarEmphasize() {
        guard let targetID = targetCardID ?? selectedCardID else { return }
        let wasPending = pendingSelection != nil
        if let existing = currentEmphasisMatch() {
            removeEmphasis(cardID: existing.cardID, phrase: existing.phrase, rects: existing.rects)
            clearPendingSelection()
            clearBrackets()
            if wasPending, let card = cards.first(where: { $0.id == targetID }), let doc = document {
                let segment = card.effectiveSegments.first(where: { $0.id == selectedSegmentID }) ?? card.effectiveSegments.first
                let handleRects = (segment?.rects.isEmpty == false) ? segment!.rects : PDFHighlightResolver.lineRects(for: card, in: doc)
                let accent = NSColor(MarginNoteTheme.cardColors(for: card.colorIndex).accent)
                installHandleAnnotations(for: handleRects, accent: accent)
            }
            targetCardID = nil
            selectedCardID = targetID
            activeToolbarOwner = .pdf
            updateToolbarPosition()
            setNeedsDisplay(bounds)
            return
        }

        let text: String
        let rects: [HighlightRect]
        if let pending = pendingSelection {
            text = pending.text.trimmingCharacters(in: .whitespacesAndNewlines)
            rects = pending.rects
        } else if let card = cards.first(where: { $0.id == targetID }) {
            text = card.highlightText.trimmingCharacters(in: .whitespacesAndNewlines)
            rects = card.highlightRects
        } else {
            return
        }
        guard !text.isEmpty else { return }
        emphasizeHandler?(targetID, text, rects)

        // Immediately add DottedLineAnnotation to the PDF view for instant visual feedback
        for line in rects {
            guard let doc = document, let page = doc.page(at: line.page) else { continue }
            ReaderAnnotations.add(DottedLineAnnotation(line: line), to: page, as: .base)
        }

        // Update local in-memory card immediately so redraw won't drop emphasis
        if let idx = cards.firstIndex(where: { $0.id == targetID }) {
            var updated = cards[idx]
            if !updated.emphasisList.contains(where: { ExcerptSegment.emphasisMatches($0, text) }) {
                updated.emphasisList.append(text)
            }
            for r in rects {
                if !updated.emphasisRects.contains(where: { $0.page == r.page && abs($0.y - r.y) < 1.0 && abs($0.x - r.x) < 2.0 && abs($0.width - r.width) < 2.0 }) {
                    updated.emphasisRects.append(r)
                }
            }
            cards[idx] = updated
        }

        clearPendingSelection()
        clearBrackets()
        if let card = cards.first(where: { $0.id == targetID }), let doc = document {
            let segment = card.effectiveSegments.first(where: { $0.id == selectedSegmentID }) ?? card.effectiveSegments.first
            let handleRects = (segment?.rects.isEmpty == false) ? segment!.rects : PDFHighlightResolver.lineRects(for: card, in: doc)
            let accent = NSColor(MarginNoteTheme.cardColors(for: card.colorIndex).accent)
            installHandleAnnotations(for: handleRects, accent: accent)
        }
        targetCardID = nil
        selectedCardID = targetID
        activeToolbarOwner = .pdf
        updateToolbarPosition()
        setNeedsDisplay(bounds)
    }

    private func handleToolbarEdit() {
        if let cardID = selectedCardID {
            hideToolbar()
            editCardHandler?(cardID)
        }
    }

    private func handleToolbarSplitView() {
        if let cardID = selectedCardID {
            hideToolbar()
            showInSplitViewHandler?(cardID)
        }
    }

    private func handleToolbarDelete() {
        if let cardID = selectedCardID {
            let toDelete = cardID
            let segID = selectedSegmentID
            selectedCardID = nil
            selectedSegmentID = nil
            clearHandles()
            clearBrackets()
            hideToolbar()
            if let card = cards.first(where: { $0.id == toDelete }),
               card.effectiveSegments.count > 1,
               let segID {
                deleteSegmentHandler?(toDelete, segID)
            } else {
                deleteCardHandler?(toDelete)
            }
        }
    }

    func clearPendingSelection() {
        guard let document else { pendingSelection = nil; return }
        ReaderAnnotations.clear(.pending, .pendingHandle, in: document)
        pendingSelection = nil
        setNeedsDisplay(bounds)
    }

    func dismissSelectionAndToolbar() {
        if let activeDrag = handleDrag {
            restoreHighlightAnnotations(activeDrag.hiddenAnnotations)
            selectionCursorOverlay?.clearLiveHighlight()
            handleDrag = nil
        }
        clearPendingSelection()
        clearBrackets()
        clearEmphasisSelectionHighlight()
        clearHandles()
        clearSelection()
        selectedEmphasisPhrase = nil
        selectedSegmentID = nil
        selectedCardID = nil
        targetCardID = nil
        hideToolbar()
        setNeedsDisplay(bounds)
    }

    func checkIfPendingWithinTarget(_ pending: PendingSelection, targetCardID: UUID?) -> Bool {
        guard let targetCardID, let targetCard = cards.first(where: { $0.id == targetCardID }) else { return false }
        let trimmedPending = pending.text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedPending.isEmpty else { return false }

        if targetCard.highlightText.contains(trimmedPending) {
            return true
        }

        guard let document else { return false }
        let targetRects = PDFHighlightResolver.lineRects(for: targetCard, in: document)
        for pRect in pending.rects {
            let matching = targetRects.contains { tRect in
                tRect.page == pRect.page &&
                abs(tRect.y - pRect.y) < 6.0 &&
                pRect.x >= tRect.x - 5.0 &&
                (pRect.x + pRect.width) <= (tRect.x + tRect.width + 5.0)
            }
            if !matching { return false }
        }
        return !pending.rects.isEmpty
    }

    func installBracketAnnotations(for card: NoteCard) {
        clearBrackets()
        guard let document else { return }
        let rects = PDFHighlightResolver.lineRects(for: card, in: document)
        guard let first = rects.first, let last = rects.last,
              let firstPage = document.page(at: first.page),
              let lastPage = document.page(at: last.page) else { return }

        let bracketColor = MarginNoteTheme.nsCursorColor
        let thickness: CGFloat = 2.5
        let armLength: CGFloat = 12.0

        // Top-left bracket: ┌ on firstPage
        let startTopArm = PDFAnnotation(
            bounds: CGRect(x: first.x, y: first.y + first.height - thickness, width: armLength, height: thickness),
            forType: .square,
            withProperties: nil
        )
        startTopArm.color = bracketColor
        startTopArm.interiorColor = bracketColor
        startTopArm.contents = "MarginGraph-target-bracket"
        ReaderAnnotations.add(startTopArm, to: firstPage, as: .bracket)

        let startLeftArm = PDFAnnotation(
            bounds: CGRect(x: first.x, y: first.y + first.height - armLength, width: thickness, height: armLength),
            forType: .square,
            withProperties: nil
        )
        startLeftArm.color = bracketColor
        startLeftArm.interiorColor = bracketColor
        startLeftArm.contents = "MarginGraph-target-bracket"
        ReaderAnnotations.add(startLeftArm, to: firstPage, as: .bracket)

        // Bottom-right bracket: ┘ on lastPage
        let endBottomArm = PDFAnnotation(
            bounds: CGRect(x: (first.page == last.page && first.y == last.y) ? (last.x + last.width - armLength) : (last.x + last.width - armLength), y: last.y, width: armLength, height: thickness),
            forType: .square,
            withProperties: nil
        )
        endBottomArm.color = bracketColor
        endBottomArm.interiorColor = bracketColor
        endBottomArm.contents = "MarginGraph-target-bracket"
        ReaderAnnotations.add(endBottomArm, to: lastPage, as: .bracket)

        let endRightArm = PDFAnnotation(
            bounds: CGRect(x: last.x + last.width - thickness, y: last.y, width: thickness, height: armLength),
            forType: .square,
            withProperties: nil
        )
        endRightArm.color = bracketColor
        endRightArm.interiorColor = bracketColor
        endRightArm.contents = "MarginGraph-target-bracket"
        ReaderAnnotations.add(endRightArm, to: lastPage, as: .bracket)

        setNeedsDisplay(bounds)
    }

    func clearBrackets() {
        guard let document else { return }
        ReaderAnnotations.clear(.bracket, in: document)
        setNeedsDisplay(bounds)
    }

    private func renderPendingHighlight(_ pending: PendingSelection) {
        clearPendingSelection()
        self.pendingSelection = pending
        guard let document else { return }

        let lightBlue = MarginNoteTheme.pdfDraftColor
        for line in pending.rects {
            guard let page = document.page(at: line.page) else { continue }
            let rect = CGRect(x: line.x, y: line.y, width: line.width, height: line.height)
            let annotation = PDFHighlightResolver.createHighlightAnnotation(
                bounds: rect,
                color: lightBlue,
                contents: "MarginGraph-pending-highlight"
            )
            ReaderAnnotations.add(annotation, to: page, as: .pending)
        }

        if let first = pending.rects.first, let last = pending.rects.last {
            addHandle(
                to: pending.startPage,
                at: pending.startPoint,
                lineHeight: CGFloat(first.height),
                accent: lightBlue,
                isStart: true,
                isPending: true
            )
            addHandle(
                to: pending.endPage,
                at: pending.endPoint,
                lineHeight: CGFloat(last.height),
                accent: lightBlue,
                isStart: false,
                isPending: true
            )
        }
        setNeedsDisplay(bounds)
    }

    /// Returns a text selection within a small screen-space margin around `pagePoint`
    /// so hovering or starting a drag right next to the start/end glyph (e.g. a narrow
    /// period or the leading edge of a capital letter) still registers as selectable text.
    func nearbyTextSelection(
        on page: PDFPage,
        near pagePoint: CGPoint,
        viewPaddingX: CGFloat = 12.0,
        viewPaddingY: CGFloat = 5.0
    ) -> PDFSelection? {
        let scale = max(0.25, scaleFactor)
        let padX = min(16.0, viewPaddingX / scale)
        let padY = min(7.0, viewPaddingY / scale)
        let hitRect = CGRect(
            x: pagePoint.x - padX,
            y: pagePoint.y - padY,
            width: padX * 2,
            height: padY * 2
        )
        guard let nearby = filteredSelection(page.selection(for: hitRect)),
              let raw = nearby.string,
              !raw.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            return nil
        }
        return nearby
    }

    private func selectionForDragStart(on page: PDFPage, at pagePoint: CGPoint) -> PDFSelection? {
        if let resolved = PDFHighlightResolver.wordSelectionForDragStart(
            on: page,
            at: pagePoint,
            filter: { self.filteredSelection($0) }
        ) {
            return resolved
        }
        guard let nearby = nearbyTextSelection(on: page, near: pagePoint) else { return nil }
        let lines = nearby.selectionsByLine()
        guard let closestLine = lines.min(by: { a, b in
            let ab = a.bounds(for: page), bb = b.bounds(for: page)
            let ad = hypot(max(ab.minX - pagePoint.x, 0, pagePoint.x - ab.maxX),
                           max(ab.minY - pagePoint.y, 0, pagePoint.y - ab.maxY))
            let bd = hypot(max(bb.minX - pagePoint.x, 0, pagePoint.x - bb.maxX),
                           max(bb.minY - pagePoint.y, 0, pagePoint.y - bb.maxY))
            return ad < bd
        }) else { return nil }
        let b = closestLine.bounds(for: page)
        let inset = min(0.5, b.width * 0.25)
        let clamped = CGPoint(x: min(max(pagePoint.x, b.minX + inset), b.maxX - inset), y: b.midY)
        if let word = PDFHighlightResolver.wordSelectionForDragStart(
            on: page,
            at: clamped,
            filter: { self.filteredSelection($0) }
        ) {
            return word
        }
        return PDFHighlightResolver.trimmingLeadingBoundary(closestLine, startPoint: clamped)
    }

    private func triggerHoldSelection() {
        guard var tracker = holdTracker, !tracker.didTrigger else { return }
        tracker.didTrigger = true
        holdTracker = tracker

        guard let document else { return }
        let page = tracker.page
        let pagePoint = tracker.pagePoint

        guard let wordSel = selectionForDragStart(on: page, at: pagePoint) else {
            return
        }

        let rects = PDFHighlightResolver.lineRects(from: wordSel, document: document)
        guard let first = rects.first, let last = rects.last else { return }

        targetCardID = tracker.initialSelectedCardID
        clearHandles()
        hideToolbar()

        if let targetID = targetCardID, let targetCard = cards.first(where: { $0.id == targetID }) {
            installBracketAnnotations(for: targetCard)
        }

        let canonicalStart = endpoint(for: first, start: true)
        let canonicalEnd = endpoint(for: last, start: false)
        let text = PDFHighlightResolver.normalizeExcerptParagraphs(wordSel)

        let pending = PendingSelection(
            selection: wordSel,
            text: text,
            rects: rects,
            startPage: page,
            startPoint: canonicalStart,
            endPage: page,
            endPoint: canonicalEnd
        )
        // Show live highlight & handles while dragging; defer the floating
        // toolbar until mouseUp so it never flickers on and off mid-drag.
        ensureSelectionCursorOverlay()
        selectionCursorOverlay?.setLiveHighlight(rects: rects, color: MarginNoteTheme.pdfDraftColor)
        selectionCursorOverlay?.setHandle(
            page: page,
            point: canonicalStart,
            lineHeight: CGFloat(first.height),
            color: MarginNoteTheme.nsCursorColor,
            isStart: true
        )
        selectionCursorOverlay?.setHandle(
            page: page,
            point: canonicalEnd,
            lineHeight: CGFloat(last.height),
            color: MarginNoteTheme.nsCursorColor,
            isStart: false
        )
        self.pendingSelection = pending

        handleDrag = HandleDrag(
            cardID: nil,
            segmentID: nil,
            movingStart: false,
            startPage: page,
            startPoint: canonicalStart,
            endPage: page,
            endPoint: canonicalEnd,
            grabOffset: .zero,
            latestSelection: wordSel
        )
    }

    public override func mouseDown(with event: NSEvent) {
        cancelScrollAnimation()
        pageClickTask?.cancel()
        if holdTracker?.link != nil { holdTracker = nil }
        let viewPoint = convert(event.locationInWindow, from: nil)
        Swift.print("[MouseDown] viewPoint=\(viewPoint) toolbarHidden=\(toolbarHostingView?.isHidden ?? true) toolbarFrame=\(toolbarHostingView?.frame ?? .zero)")

        // If click is inside floating toolbar, let toolbar handle it
        if let toolbar = toolbarHostingView, !toolbar.isHidden {
            let pInToolbar = toolbar.convert(viewPoint, from: self)
            Swift.print("[MouseDown] pInToolbar=\(pInToolbar) toolbarBounds=\(toolbar.bounds)")
            if toolbar.bounds.contains(pInToolbar) {
                if selectedEmphasisPhrase != nil {
                    if pInToolbar.x >= 70 {
                        handleDeleteEmphasis()
                    } else {
                        handleToolbarResearch()
                    }
                    return
                }
                return
            }
        }

        // Custom selection paths can consume the click before PDFKit gets
        // it. Give the document its editing commands back from the map.
        window?.makeFirstResponder(self)
        guard let page = page(for: viewPoint, nearest: true) else {
            holdTracker?.timer?.invalidate()
            holdTracker = nil
            clearPendingSelection()
            clearBrackets()
            selectedEmphasisPhrase = nil
            targetCardID = nil
            selectedCardID = nil
            activeToolbarOwner = .none
            selectCardHandler?(nil)
            clearHandles()
            hideToolbar()
            super.mouseDown(with: event)
            return
        }
        let pagePoint = convert(viewPoint, to: page)

        if selectionTool == .textSelection,
           beginHandleDragIfNeeded(page: page, point: pagePoint) {
            selectedEmphasisPhrase = nil
            holdTracker?.timer?.invalidate()
            holdTracker = nil
            return
        }

        // Double-click shortcut: immediately select word and show creation toolbar
        if event.clickCount >= 2, selectionTool == .textSelection {
            holdTracker?.timer?.invalidate()
            holdTracker = nil
            selectedEmphasisPhrase = nil
            if let wordSel = filteredSelection(page.selectionForWord(at: pagePoint)),
               let str = wordSel.string, !str.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
               let document {
                let rects = PDFHighlightResolver.lineRects(from: wordSel, document: document)
                if let first = rects.first, let last = rects.last {
                    targetCardID = selectedCardID
                    clearHandles()
                    hideToolbar()

                    if let targetID = targetCardID, let targetCard = cards.first(where: { $0.id == targetID }) {
                        installBracketAnnotations(for: targetCard)
                    }

                    let canonicalStart = endpoint(for: first, start: true)
                    let canonicalEnd = endpoint(for: last, start: false)
                    let text = PDFHighlightResolver.normalizeExcerptParagraphs(wordSel)

                    let pending = PendingSelection(
                        selection: wordSel,
                        text: text,
                        rects: rects,
                        startPage: page,
                        startPoint: canonicalStart,
                        endPage: page,
                        endPoint: canonicalEnd
                    )
                    renderPendingHighlight(pending)
                    let isWithin = checkIfPendingWithinTarget(pending, targetCardID: targetCardID)
                    showToolbar(
                        mode: .create,
                        targetPage: page,
                        endPoint: canonicalEnd,
                        endLineHeight: CGFloat(rects.last?.height ?? 16),
                        startPage: page,
                        startPoint: canonicalStart,
                        startLineHeight: CGFloat(rects.first?.height ?? 16),
                        hasTargetCard: targetCardID != nil,
                        isWithinTargetHighlight: isWithin
                    )
                    return
                }
            }
        }

        if selectionTool == .textSelection {
            // This tool consumes mouse events before PDFKit. Keep the drag
            // threshold for selecting text, but let a click follow the link
            // even when a card highlight covers it.
            if event.clickCount == 1, let link = linkAnnotation(on: page, at: pagePoint) {
                holdTracker?.timer?.invalidate()
                holdTracker = HoldTracker(initialSelectedCardID: selectedCardID, cardHitID: nil,
                                          page: page, pagePoint: pagePoint, viewPoint: viewPoint, link: link)
                return
            }

            let hitInfo = cardHitSegment(on: page, at: pagePoint)
            let initialTargetID = selectedCardID ?? hitInfo?.card.id

            if let (card, segment) = hitInfo {
                if let hitEmphasis = emphasisHit(in: card, on: page, at: pagePoint) {
                    clearPendingSelection()
                    clearBrackets()
                    targetCardID = nil
                    selectedCardID = card.id
                    selectedSegmentID = segment.id
                    activeToolbarOwner = .pdf
                    selectCardHandler?(card.id)
                    selectedEmphasisPhrase = hitEmphasis
                    renderEmphasisSelectionHighlight(hitEmphasis)
                    if let doc = document, let p = doc.page(at: hitEmphasis.hitLine.page) {
                        showEmphasisToolbar(phrase: hitEmphasis.text, page: p, lineRect: hitEmphasis.hitLine)
                    }
                    return
                }

                selectedEmphasisPhrase = nil
                clearEmphasisSelectionHighlight()
                clearPendingSelection()
                clearBrackets()
                targetCardID = nil
                selectedCardID = card.id
                selectedSegmentID = segment.id
                activeToolbarOwner = .pdf
                selectCardHandler?(card.id)
                if let document {
                    let rawRects = (segment.rects.isEmpty == false) ? segment.rects : PDFHighlightResolver.lineRects(for: card, in: document)
                    let rects = PDFHighlightResolver.expandBlockRectsIfNeeded(rawRects, in: document)
                    let accent = NSColor(MarginNoteTheme.cardColors(for: card.colorIndex).accent)
                    clearHandles()
                    installHandleAnnotations(for: card, lineRects: rects, accent: accent)
                }
                updateToolbarPosition()
            }

            // Arm click-and-hold tracker: if held, triggerHoldSelection will turn targetCard into brackets!
            holdTracker?.timer?.invalidate()
            var tracker = HoldTracker(
                initialSelectedCardID: initialTargetID,
                cardHitID: hitInfo?.card.id,
                page: page,
                pagePoint: pagePoint,
                viewPoint: viewPoint
            )
            tracker.timer = Timer.scheduledTimer(withTimeInterval: 0.28, repeats: false) { [weak self] _ in
                MainActor.assumeIsolated {
                    self?.triggerHoldSelection()
                }
            }
            holdTracker = tracker
            return
        }

        // Blank area outside any note or handle in rectMarquee mode
        holdTracker?.timer?.invalidate()
        holdTracker = nil
        clearPendingSelection()
        clearBrackets()
        selectedEmphasisPhrase = nil
        targetCardID = nil
        selectedCardID = nil
        activeToolbarOwner = .none
        selectCardHandler?(nil)
        clearHandles()
        hideToolbar()

        guard selectionTool == .rectMarquee else {
            super.mouseDown(with: event)
            return
        }

        dragStart = (page, pagePoint)
        installDragLayer()
    }

    public override func mouseDragged(with event: NSEvent) {
        if let tracker = holdTracker, !tracker.didTrigger {
            let currentView = convert(event.locationInWindow, from: nil)
            let dist = hypot(currentView.x - tracker.viewPoint.x, currentView.y - tracker.viewPoint.y)
            if dist > 4.0 {
                tracker.timer?.invalidate()
                triggerHoldSelection()
            }
        }

        if var handleDrag {
            let currentView = convert(event.locationInWindow, from: nil)
            guard let currentPage = page(for: currentView, nearest: true) else { return }
            let rawCurrentPoint = convert(currentView, to: currentPage)
            let currentPoint = CGPoint(
                x: rawCurrentPoint.x - handleDrag.grabOffset.x,
                y: rawCurrentPoint.y - handleDrag.grabOffset.y
            )
            if handleDrag.movingStart {
                handleDrag.startPage = currentPage
                handleDrag.startPoint = currentPoint
            } else {
                handleDrag.endPage = currentPage
                handleDrag.endPoint = currentPoint
            }

            let now = ProcessInfo.processInfo.systemUptime
            if now - lastHandleDragUpdateTime < 0.030 {
                self.handleDrag = handleDrag
                return
            }
            lastHandleDragUpdateTime = now

            if let doc = document {
                // Fast raw PDFKit selection during drag (word snapping happens once on mouseUp)
                // rendered purely in SelectionCursorOverlayView with zero PDFPage annotation churn.
                let startIdx = doc.index(for: handleDrag.startPage)
                let endIdx = doc.index(for: handleDrag.endPage)
                let rawSel: PDFSelection?
                if startIdx != NSNotFound && endIdx != NSNotFound {
                    let swapped = startIdx > endIdx || (startIdx == endIdx && handleDrag.startPoint.y < handleDrag.endPoint.y - 6.0)
                    let p1 = swapped ? handleDrag.endPage : handleDrag.startPage
                    let pt1 = swapped ? handleDrag.endPoint : handleDrag.startPoint
                    let p2 = swapped ? handleDrag.startPage : handleDrag.endPage
                    let pt2 = swapped ? handleDrag.startPoint : handleDrag.endPoint
                    rawSel = filteredSelection(doc.selection(from: p1, at: pt1, to: p2, at: pt2))
                        .map { PDFHighlightResolver.trimmingLeadingBoundary($0, startPoint: pt1) }
                } else {
                    rawSel = nil
                }
                if let selection = rawSel {
                    let rects = PDFHighlightResolver.lineRects(from: selection, document: doc)
                    if let first = rects.first, let last = rects.last,
                       let firstPage = doc.page(at: first.page),
                       let lastPage = doc.page(at: last.page) {
                        let startPt = endpoint(for: first, start: true)
                        let endPt = endpoint(for: last, start: false)
                        handleDrag.latestSelection = selection
                        if handleDrag.cardID == nil, pendingSelection != nil {
                            clearPendingSelection()
                        }
                        ensureSelectionCursorOverlay()
                        let color: NSColor
                        if let cardID = handleDrag.cardID,
                           let card = cards.first(where: { $0.id == cardID }) {
                            color = NSColor(MarginNoteTheme.cardColors(for: card.colorIndex).accent)
                        } else {
                            color = MarginNoteTheme.nsCursorColor
                        }
                        selectionCursorOverlay?.setLiveHighlight(
                            rects: rects,
                            color: handleDrag.cardID != nil ? color.withAlphaComponent(0.65) : MarginNoteTheme.pdfDraftColor
                        )
                        selectionCursorOverlay?.setHandle(
                            page: firstPage,
                            point: startPt,
                            lineHeight: CGFloat(first.height),
                            color: color,
                            isStart: true
                        )
                        selectionCursorOverlay?.setHandle(
                            page: lastPage,
                            point: endPt,
                            lineHeight: CGFloat(last.height),
                            color: color,
                            isStart: false
                        )
                        hideToolbar()
                    }
                }
            }
            self.handleDrag = handleDrag
            return
        }

        guard selectionTool == .rectMarquee, let start = dragStart else {
            super.mouseDragged(with: event)
            return
        }

        let currentView = convert(event.locationInWindow, from: nil)
        let currentPage = convert(currentView, to: start.page)
        let rect = normalizedRect(from: start.point, to: currentPage)
        dragLayer?.path = CGPath(rect: convert(rect, from: start.page), transform: nil)
    }

    public override func mouseUp(with event: NSEvent) {
        let tracker = holdTracker
        holdTracker?.timer?.invalidate()
        holdTracker = nil

        if let handleDrag {
            var completed = false
            defer {
                restoreHighlightAnnotations(handleDrag.hiddenAnnotations)
                selectionCursorOverlay?.clearLiveHighlight()
                clearLiveHighlight()
                lastHandleDragUpdateTime = 0
                self.handleDrag = nil
                if !completed, handleDrag.cardID == nil, let original = handleDrag.originalPending {
                    renderPendingHighlight(original)
                }
                setNeedsDisplay(bounds)
            }
            let currentView = convert(event.locationInWindow, from: nil)
            guard let currentPage = page(for: currentView, nearest: true) else { return }
            let rawCurrentPoint = convert(currentView, to: currentPage)
            let currentPoint = CGPoint(
                x: rawCurrentPoint.x - handleDrag.grabOffset.x,
                y: rawCurrentPoint.y - handleDrag.grabOffset.y
            )
            let startPage = handleDrag.movingStart ? currentPage : handleDrag.startPage
            let startPoint = handleDrag.movingStart ? currentPoint : handleDrag.startPoint
            let endPage = handleDrag.movingStart ? handleDrag.endPage : currentPage
            let endPoint = handleDrag.movingStart ? handleDrag.endPoint : currentPoint

            guard let document,
                  let selection = makeMultiPageSelection(from: startPage, at: startPoint, to: endPage, at: endPoint)
            else { return }

            let rects = PDFHighlightResolver.lineRects(from: selection, document: document)
            guard !rects.isEmpty else { return }
            completed = true

            let canonicalStart = endpoint(for: rects.first!, start: true)
            let canonicalEnd = endpoint(for: rects.last!, start: false)
            let normalizedText = PDFHighlightResolver.normalizeExcerptParagraphs(selection)

            if let cardID = handleDrag.cardID {
                updateCardHighlightHandler?(
                    cardID,
                    handleDrag.segmentID,
                    normalizedText,
                    rects,
                    canonicalStart,
                    canonicalEnd
                )
                showToolbar(
                    mode: .edit(colorIndex: cards.first(where: { $0.id == cardID })?.colorIndex ?? 0),
                    targetPage: endPage,
                    endPoint: canonicalEnd,
                    endLineHeight: CGFloat(rects.last?.height ?? 16),
                    startPage: startPage,
                    startPoint: canonicalStart,
                    startLineHeight: CGFloat(rects.first?.height ?? 16)
                )
            } else {
                let pending = PendingSelection(
                    selection: selection,
                    text: normalizedText,
                    rects: rects,
                    startPage: startPage,
                    startPoint: canonicalStart,
                    endPage: endPage,
                    endPoint: canonicalEnd
                )
                renderPendingHighlight(pending)
                let isWithin = checkIfPendingWithinTarget(pending, targetCardID: targetCardID)
                showToolbar(
                    mode: .create,
                    targetPage: endPage,
                    endPoint: canonicalEnd,
                    endLineHeight: CGFloat(rects.last?.height ?? 16),
                    startPage: startPage,
                    startPoint: canonicalStart,
                    startLineHeight: CGFloat(rects.first?.height ?? 16),
                    hasTargetCard: targetCardID != nil,
                    isWithinTargetHighlight: isWithin
                )
            }
            return
        }

        if selectionTool == .rectMarquee, let start = dragStart {
            let currentView = convert(event.locationInWindow, from: nil)
            let end = convert(currentView, to: start.page)
            let bounds = normalizedRect(from: start.point, to: end)
            cleanupDragLayer()
            dragStart = nil

            if bounds.width <= 2 && bounds.height <= 2 {
                schedulePageClick(event)
            } else if bounds.width > 2,
               bounds.height > 2,
               let document,
               let pageIndex = pageIndex(of: start.page, in: document),
               let factory = excerptFactory {
                let rawText = filteredSelection(start.page.selection(for: bounds))?.string ?? ""
                let text = PDFHighlightResolver.normalizeExcerptParagraphs(rawText)
                excerptHandler?(factory(pageIndex, bounds, text))
            }
            return
        }

        if let tracker {
            if tracker.didTrigger {
                // Hold selection triggered and installed pending selection!
                return
            } else if let link = tracker.link {
                let end = convert(event.locationInWindow, from: nil)
                if selectionTool == .textSelection,
                   hypot(end.x - tracker.viewPoint.x, end.y - tracker.viewPoint.y) <= 4 {
                    activateLink(link)
                }
            } else if tracker.cardHitID == nil {
                if pendingSelection == nil && (toolbarHostingView?.isHidden ?? true) {
                    schedulePageClick(event)
                }
                // Quick click without hold on empty space: clear selection
                clearPendingSelection()
                clearBrackets()
                targetCardID = nil
                selectedCardID = nil
                activeToolbarOwner = .none
                selectCardHandler?(nil)
                clearHandles()
                hideToolbar()
            }
            return
        }

        super.mouseUp(with: event)

        guard selectionTool == .textSelection,
              let selection = filteredSelection(currentSelection),
              let str = selection.string,
              !str.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
              let document else { return }

        // Clear PDFKit system selection highlight
        clearSelection()

        let rects = PDFHighlightResolver.lineRects(from: selection, document: document)
        guard let first = rects.first, let last = rects.last,
              let firstPage = document.page(at: first.page),
              let lastPage = document.page(at: last.page) else { return }

        let startPoint = endpoint(for: first, start: true)
        let endPoint = endpoint(for: last, start: false)
        let normalizedText = PDFHighlightResolver.normalizeExcerptParagraphs(selection)

        if let targetID = targetCardID, let targetCard = cards.first(where: { $0.id == targetID }) {
            installBracketAnnotations(for: targetCard)
        } else {
            clearHandles()
        }

        let pending = PendingSelection(
            selection: selection,
            text: normalizedText,
            rects: rects,
            startPage: firstPage,
            startPoint: startPoint,
            endPage: lastPage,
            endPoint: endPoint
        )
        renderPendingHighlight(pending)
        let isWithin = checkIfPendingWithinTarget(pending, targetCardID: targetCardID)
        showToolbar(
            mode: .create,
            targetPage: lastPage,
            endPoint: endPoint,
            endLineHeight: CGFloat(last.height),
            startPage: firstPage,
            startPoint: startPoint,
            startLineHeight: CGFloat(first.height),
            hasTargetCard: targetCardID != nil,
            isWithinTargetHighlight: isWithin
        )
    }

    public override func areaOfInterest(for cursorLocation: CGPoint) -> PDFAreaOfInterest {
        if let toolbar = toolbarHostingView, !toolbar.isHidden, toolbar.frame.contains(cursorLocation) {
            return []
        }
        var area = super.areaOfInterest(for: cursorLocation)
        guard selectionTool == .textSelection,
              area.contains(.pageArea),
              !area.contains(.linkArea),
              !area.contains(.controlArea),
              !area.contains(.textFieldArea),
              let page = page(for: cursorLocation, nearest: false) else {
            return area
        }
        let pagePoint = convert(cursorLocation, to: page)
        if page.annotation(at: pagePoint) != nil, linkAnnotation(on: page, at: pagePoint) != nil {
            area.remove(.textArea)
            area.insert(.linkArea)
            return area
        }
        if !area.contains(.textArea),
           nearbyTextSelection(on: page, near: pagePoint) != nil {
            area.insert(.textArea)
        }
        return area
    }

    public override func mouseMoved(with event: NSEvent) {
        let viewPoint = convert(event.locationInWindow, from: nil)
        if let toolbar = toolbarHostingView, !toolbar.isHidden, toolbar.frame.contains(viewPoint) {
            // Hovering over floating toolbar popover
            // Prevent PDFView from setting NSCursor.iBeam!
            if NSCursor.current != .pointingHand {
                NSCursor.arrow.set()
            }
            return
        }
        super.mouseMoved(with: event)
    }

    public override func cursorUpdate(with event: NSEvent) {
        let viewPoint = convert(event.locationInWindow, from: nil)
        if let toolbar = toolbarHostingView, !toolbar.isHidden, toolbar.frame.contains(viewPoint) {
            if NSCursor.current != .pointingHand {
                NSCursor.arrow.set()
            }
            return
        }
        super.cursorUpdate(with: event)
    }

    public override func menu(for event: NSEvent) -> NSMenu? {
        let viewPoint = convert(event.locationInWindow, from: nil)
        guard let page = page(for: viewPoint, nearest: true) else {
            return super.menu(for: event)
        }
        let pagePoint = convert(viewPoint, to: page)

        let hit = cardHitSegment(on: page, at: pagePoint)
        let resolvedCard = hit?.card ?? (selectedCardID.flatMap { id in cards.first(where: { $0.id == id }) })
        let resolvedSegment = hit?.segment ?? resolvedCard.flatMap { c in c.effectiveSegments.first(where: { $0.id == selectedSegmentID }) ?? c.effectiveSegments.first }

        if let card = resolvedCard {
            let menu = NSMenu(title: "Note")

            for command in PDFNoteAction.actions(for: card, segment: resolvedSegment?.id) {
                let action: Selector
                var target: Any = card
                switch command {
                case .copyContent: action = #selector(copyNoteContentAction(_:))
                case .copyTitle: action = #selector(copyNoteTitleAction(_:))
                case .edit:
                    menu.addItem(.separator())
                    action = #selector(editNoteAction(_:))
                case .deleteSegment:
                    guard let segment = resolvedSegment else { continue }
                    action = #selector(deleteSegmentAction(_:))
                    target = [card.id.uuidString, segment.id.uuidString]
                case .deleteNote: action = #selector(deleteNoteAction(_:))
                }
                let item = NSMenuItem(title: command.rawValue, action: action, keyEquivalent: "")
                item.target = self
                item.representedObject = target
                menu.addItem(item)
            }

            return menu
        }

        return super.menu(for: event)
    }

    @objc private func copyNoteContentAction(_ sender: NSMenuItem) {
        guard let card = sender.representedObject as? NoteCard else { return }
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(card.clipboardContent, forType: .string)
    }

    @objc private func copyNoteTitleAction(_ sender: NSMenuItem) {
        guard let card = sender.representedObject as? NoteCard else { return }
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(card.title, forType: .string)
    }

    @objc private func editNoteAction(_ sender: NSMenuItem) {
        guard let card = sender.representedObject as? NoteCard else { return }
        hideToolbar()
        editCardHandler?(card.id)
    }

    @objc private func deleteSegmentAction(_ sender: NSMenuItem) {
        guard let arr = sender.representedObject as? [String],
              arr.count == 2,
              let cardID = UUID(uuidString: arr[0]),
              let segID = UUID(uuidString: arr[1]) else { return }
        deleteSegmentHandler?(cardID, segID)
    }

    @objc private func deleteNoteAction(_ sender: NSMenuItem) {
        guard let card = sender.representedObject as? NoteCard else { return }
        deleteCardHandler?(card.id)
    }

    static func clampToLine(on page: PDFPage, point: CGPoint) -> CGPoint {
        PDFHighlightResolver.clampToLine(on: page, point: point)
    }

    func makeMultiPageSelection(
        from startPage: PDFPage, at startPoint: CGPoint,
        to endPage: PDFPage, at endPoint: CGPoint
    ) -> PDFSelection? {
        guard let document else { return nil }
        let startIndex = document.index(for: startPage)
        let endIndex = document.index(for: endPage)
        guard startIndex != NSNotFound, endIndex != NSNotFound else { return nil }

        return filteredSelection(PDFHighlightResolver.selection(
            in: document,
            startPage: startIndex,
            startPoint: startPoint,
            endPage: endIndex,
            endPoint: endPoint
        ))
    }

    func installHandleAnnotations(for lineRects: [HighlightRect], accent: NSColor = .systemYellow) {
        installHandleAnnotations(for: nil, lineRects: lineRects, accent: accent)
    }

    func installHandleAnnotations(for card: NoteCard?, lineRects: [HighlightRect], accent: NSColor = .systemYellow) {
        guard let document else { return }

        var targetRects = lineRects.filter {
            $0.page >= 0 && $0.page < document.pageCount && $0.width > 0 && $0.height > 0
        }
        if targetRects.isEmpty, let card {
            targetRects = PDFHighlightResolver.lineRects(for: card, in: document).filter {
                $0.page >= 0 && $0.page < document.pageCount && $0.width > 0 && $0.height > 0
            }
        }
        targetRects = PDFHighlightResolver.expandBlockRectsIfNeeded(targetRects, in: document)
        guard !targetRects.contains(where: { $0.lassoPoints != nil }) else { return }
        let sorted = PDFHighlightResolver.sortInReadingOrder(targetRects)
        guard let first = sorted.first, let last = sorted.last,
              let firstPage = document.page(at: first.page),
              let lastPage = document.page(at: last.page) else { return }

        addHandle(
            to: firstPage,
            at: endpoint(for: first, start: true),
            lineHeight: CGFloat(first.height),
            accent: accent,
            isStart: true
        )
        addHandle(
            to: lastPage,
            at: endpoint(for: last, start: false),
            lineHeight: CGFloat(last.height),
            accent: accent,
            isStart: false
        )
    }

    public static func handleDimensions(for lineHeight: CGFloat, scale: CGFloat = 1.0) -> (stemWidth: CGFloat, stemHeight: CGFloat, knobRadius: CGFloat, knobSize: CGFloat) {
        PDFHighlightResolver.handleDimensions(for: lineHeight)
    }

    private func addHandle(to page: PDFPage, at point: CGPoint, lineHeight: CGFloat, accent: NSColor, isStart: Bool, isPending: Bool = false) {
        let cursorColor = MarginNoteTheme.nsCursorColor
        let dims = Self.handleDimensions(for: lineHeight, scale: self.scaleFactor)
        let stemWidth = dims.stemWidth
        let stemHeight = dims.stemHeight
        let knobRadius = dims.knobRadius

        ensureSelectionCursorOverlay()
        selectionCursorOverlay?.setHandle(
            page: page,
            point: point,
            lineHeight: lineHeight,
            color: cursorColor,
            isStart: isStart
        )

        let pageBounds = page.bounds(for: .cropBox)
        let pad: CGFloat = 1.0

        // Stem & knob horizontal position: centerline clamped within cropBox
        let clampedX = max(pageBounds.minX + knobRadius + pad, min(point.x, pageBounds.maxX - knobRadius - pad))

        let handleBounds: CGRect
        if isStart {
            let clampedY = max(pageBounds.minY + stemHeight / 2 + pad, min(point.y, pageBounds.maxY - stemHeight / 2 - knobRadius - pad))
            handleBounds = CGRect(
                x: clampedX - knobRadius,
                y: clampedY - stemHeight / 2,
                width: knobRadius * 2,
                height: stemHeight + knobRadius
            )
        } else {
            let clampedY = max(pageBounds.minY + stemHeight / 2 + knobRadius + pad, min(point.y, pageBounds.maxY - stemHeight / 2 - pad))
            handleBounds = CGRect(
                x: clampedX - knobRadius,
                y: clampedY - stemHeight / 2 - knobRadius,
                width: knobRadius * 2,
                height: stemHeight + knobRadius
            )
        }

        let prefix = isPending ? (isStart ? "MarginGraph-pending-handle-start" : "MarginGraph-pending-handle-end")
                               : (isStart ? "MarginGraph-handle-start" : "MarginGraph-handle-end")

        for old in page.annotations where old is CursorHandleAnnotation && old.contents == prefix {
            page.removeAnnotation(old)
        }

        let handle = CursorHandleAnnotation(bounds: handleBounds, forType: .square, withProperties: nil)
        handle.isStart = isStart
        handle.stemWidth = stemWidth
        handle.stemHeight = stemHeight
        handle.knobRadius = knobRadius
        handle.fillColor = cursorColor
        handle.contents = prefix
        // Adding at the end of page.annotations guarantees it is drawn on top of all page text and highlights
        ReaderAnnotations.add(handle, to: page, as: isPending ? .pendingHandle : .handle)
    }

    public func bringHandlesToFront(on page: PDFPage) {
        let handles = page.annotations.filter {
            $0.contents?.hasPrefix("MarginGraph-handle") == true ||
            $0.contents?.hasPrefix("MarginGraph-pending-handle") == true
        }
        for handle in handles {
            page.removeAnnotation(handle)
            page.addAnnotation(handle)
        }
    }

    private func handleHitTest(
        point: CGPoint,
        handlePage: PDFPage,
        currentPage: PDFPage,
        handlePoint: CGPoint,
        lineHeight: CGFloat,
        isStart: Bool
    ) -> (isHit: Bool, distance: CGFloat) {
        guard handlePage === currentPage else { return (false, .infinity) }
        let dims = Self.handleDimensions(for: lineHeight, scale: self.scaleFactor)
        let stemHeight = dims.stemHeight
        let knobY = isStart
            ? (handlePoint.y + stemHeight / 2)
            : (handlePoint.y - stemHeight / 2)
        let knobCenter = CGPoint(x: handlePoint.x, y: knobY)

        let currentScale = max(0.5, self.scaleFactor > 0.05 ? self.scaleFactor : 1.0)
        let distToKnob = hypot(point.x - knobCenter.x, point.y - knobCenter.y) * currentScale
        let dx = abs(point.x - handlePoint.x) * currentScale
        let dy = max(0, abs(point.y - handlePoint.y) - stemHeight / 2) * currentScale
        let distToBar = hypot(dx, dy)

        let minDistance = min(distToKnob, distToBar)
        let isHit = (distToKnob <= 22.0) || (dx <= 16.0 && abs(point.y - handlePoint.y) * currentScale <= (stemHeight * currentScale / 2 + 14.0))
        return (isHit, minDistance)
    }

    private func beginHandleDragIfNeeded(page: PDFPage, point: CGPoint) -> Bool {
        if let pending = pendingSelection {
            let startHeight = CGFloat(pending.rects.first?.height ?? 16)
            let endHeight = CGFloat(pending.rects.last?.height ?? 16)

            let startTest = handleHitTest(
                point: point,
                handlePage: pending.startPage,
                currentPage: page,
                handlePoint: pending.startPoint,
                lineHeight: startHeight,
                isStart: true
            )
            let endTest = handleHitTest(
                point: point,
                handlePage: pending.endPage,
                currentPage: page,
                handlePoint: pending.endPoint,
                lineHeight: endHeight,
                isStart: false
            )

            if startTest.isHit || endTest.isHit {
                let pickStart = (startTest.isHit && endTest.isHit) ? (startTest.distance <= endTest.distance) : startTest.isHit
                let activePoint = pickStart ? pending.startPoint : pending.endPoint
                let grabOffset = CGPoint(x: point.x - activePoint.x, y: point.y - activePoint.y)
                // Hand the draft highlight over to the overlay immediately so
                // .pending annotations never multiply beneath liveHighlightLayer.
                ensureSelectionCursorOverlay()
                selectionCursorOverlay?.setLiveHighlight(rects: pending.rects, color: MarginNoteTheme.pdfDraftColor)
                clearPendingSelection()
                clearSelection()
                setNeedsDisplay(bounds)
                handleDrag = HandleDrag(
                    cardID: nil,
                    segmentID: nil,
                    movingStart: pickStart,
                    startPage: pending.startPage,
                    startPoint: pending.startPoint,
                    endPage: pending.endPage,
                    endPoint: pending.endPoint,
                    grabOffset: grabOffset,
                    latestSelection: pending.selection,
                    originalPending: pending
                )
                return true
            }
        }

        guard let selectedCardID,
              let card = cards.first(where: { $0.id == selectedCardID }),
              let document else { return false }
        if let bmd5 = card.bookMD5, !bmd5.isEmpty {
            let b1 = bmd5.lowercased()
            let b2 = bookMD5.lowercased()
            let matchesBook = b1 == b2 || b1.hasPrefix(b2) || b2.hasPrefix(b1)
            guard matchesBook else { return false }
        }
        let segment = card.effectiveSegments.first(where: { $0.id == selectedSegmentID }) ?? card.effectiveSegments.first
        let rawRects = (segment?.rects.isEmpty == false) ? segment!.rects : PDFHighlightResolver.lineRects(for: card, in: document)
        guard !rawRects.contains(where: { $0.lassoPoints != nil }) else { return false }
        let expanded = PDFHighlightResolver.expandBlockRectsIfNeeded(rawRects.filter { $0.page >= 0 && $0.page < document.pageCount && $0.width > 0 && $0.height > 0 }, in: document)
        let sortedRects = PDFHighlightResolver.sortInReadingOrder(expanded)
        guard let first = sortedRects.first, let last = sortedRects.last,
              let firstPage = document.page(at: first.page),
              let lastPage = document.page(at: last.page) else { return false }

        let startPoint = endpoint(for: first, start: true)
        let endPoint = endpoint(for: last, start: false)
        let startHeight = CGFloat(first.height)
        let endHeight = CGFloat(last.height)

        let startTest = handleHitTest(
            point: point,
            handlePage: firstPage,
            currentPage: page,
            handlePoint: startPoint,
            lineHeight: startHeight,
            isStart: true
        )
        let endTest = handleHitTest(
            point: point,
            handlePage: lastPage,
            currentPage: page,
            handlePoint: endPoint,
            lineHeight: endHeight,
            isStart: false
        )

        if startTest.isHit || endTest.isHit {
            let pickStart = (startTest.isHit && endTest.isHit) ? (startTest.distance <= endTest.distance) : startTest.isHit
            let activePoint = pickStart ? startPoint : endPoint
            let grabOffset = CGPoint(x: point.x - activePoint.x, y: point.y - activePoint.y)
            // Hide only the dragged passage's .base annotations while dragging so
            // SelectionCursorOverlayView's multiply layer never darkens the highlight.
            let accent = NSColor(MarginNoteTheme.cardColors(for: card.colorIndex).accent)
            let hidden = hideHighlightAnnotations(matching: sortedRects, in: document)
            ensureSelectionCursorOverlay()
            selectionCursorOverlay?.setLiveHighlight(rects: sortedRects, color: accent.withAlphaComponent(0.65))
            clearSelection()
            setNeedsDisplay(bounds)
            handleDrag = HandleDrag(
                cardID: card.id,
                segmentID: segment?.id,
                movingStart: pickStart,
                startPage: firstPage,
                startPoint: startPoint,
                endPage: lastPage,
                endPoint: endPoint,
                grabOffset: grabOffset,
                latestSelection: nil,
                hiddenAnnotations: hidden
            )
            return true
        }
        return false
    }

    func hideHighlightAnnotations(matching rects: [HighlightRect], in document: PDFDocument) -> [(page: PDFPage, annotation: PDFAnnotation)] {
        var hidden: [(PDFPage, PDFAnnotation)] = []
        for pageIndex in Set(rects.map(\.page)) {
            guard let page = document.page(at: pageIndex) else { continue }
            let targetRects = rects.filter { $0.page == pageIndex }.map {
                CGRect(x: $0.x, y: $0.y, width: $0.width, height: $0.height)
            }
            let matches = page.annotations.filter { annotation in
                guard annotation.marginGraphTag == "MarginGraph-card-highlight"
                        || annotation.contents == "MarginGraph-card-highlight" else { return false }
                let b = annotation.bounds
                return targetRects.contains { r in
                    abs(b.minX - r.minX) < 2 && abs(b.minY - r.minY) < 2
                        && abs(b.width - r.width) < 4 && abs(b.height - r.height) < 4
                }
            }
            for annotation in matches {
                page.removeAnnotation(annotation)
                hidden.append((page, annotation))
            }
        }
        return hidden
    }

    func restoreHighlightAnnotations(_ hidden: [(page: PDFPage, annotation: PDFAnnotation)]) {
        for (page, annotation) in hidden {
            page.addAnnotation(annotation)
        }
    }

    private func cardHitSegment(on page: PDFPage, at point: CGPoint) -> (card: NoteCard, segment: ExcerptSegment)? {
        guard let document else { return nil }
        let pageIndex = document.index(for: page)
        guard pageIndex != NSNotFound else { return nil }

        var matches: [(card: NoteCard, segment: ExcerptSegment)] = []
        for card in cards {
            if let bmd5 = card.bookMD5, !bmd5.isEmpty {
                let b1 = bmd5.lowercased()
                let b2 = bookMD5.lowercased()
                let matchesBook = b1 == b2 || b1.hasPrefix(b2) || b2.hasPrefix(b1)
                guard matchesBook else { continue }
            }
            for segment in card.effectiveSegments {
                let rects = (segment.rects.isEmpty == false) ? segment.rects : PDFHighlightResolver.lineRects(for: card, in: document)
                let hit = rects.contains { line in
                    guard line.page == pageIndex else { return false }
                    if let path = line.lassoPath { return path.contains(point, using: .evenOdd) }
                    let rect = CGRect(x: line.x, y: line.y, width: line.width, height: line.height)
                        .insetBy(dx: -4, dy: -4)
                    return rect.contains(point)
                }
                if hit {
                    matches.append((card, segment))
                }
            }
        }
        guard !matches.isEmpty else { return nil }
        if let selectedCardID, let selectedSegmentID,
           let curIdx = matches.firstIndex(where: { $0.card.id == selectedCardID && $0.segment.id == selectedSegmentID }) {
            return matches[(curIdx + 1) % matches.count]
        }
        return matches.first
    }

    private func cardHit(on page: PDFPage, at point: CGPoint) -> NoteCard? {
        cardHitSegment(on: page, at: point)?.card
    }

    private func emphasisHit(in card: NoteCard, on page: PDFPage, at point: CGPoint) -> EmphasisHitInfo? {
        guard let document else { return nil }
        let pageIndex = document.index(for: page)
        guard pageIndex != NSNotFound else { return nil }

        // 1. Direct hit check on stored card.emphasisRects
        if !card.emphasisRects.isEmpty {
            for rect in card.emphasisRects where rect.page == pageIndex {
                let rBox = CGRect(x: rect.x, y: rect.y - 4, width: rect.width, height: rect.height + 8).insetBy(dx: -4, dy: -3)
                if rBox.contains(point) {
                    if card.emphasisList.count == 1, let onlyPhrase = card.emphasisList.first {
                        return EmphasisHitInfo(cardID: card.id, text: onlyPhrase, rects: card.emphasisRects, hitLine: rect)
                    }
                    var lookupCard = card
                    lookupCard.emphasisRects = []
                    for phrase in card.emphasisList where !phrase.isEmpty {
                        let pRects = PDFHighlightResolver.lineRects(forPhrase: phrase, in: lookupCard, in: document)
                        if pRects.contains(where: { $0.page == rect.page && abs($0.y - rect.y) < 2.0 && abs($0.x - rect.x) < 4.0 }) {
                            return EmphasisHitInfo(cardID: card.id, text: phrase, rects: pRects, hitLine: rect)
                        }
                    }
                    return EmphasisHitInfo(cardID: card.id, text: card.emphasisList.first ?? "", rects: card.emphasisRects, hitLine: rect)
                }
            }
        }

        // 2. Fallback resolution via lineRects(forPhrase:)
        for phrase in card.emphasisList where !phrase.isEmpty {
            let phraseRects = PDFHighlightResolver.lineRects(forPhrase: phrase, in: card, in: document)
            if let hitRect = phraseRects.first(where: { r in
                guard r.page == pageIndex else { return false }
                let rBox = CGRect(x: r.x, y: r.y - 4, width: r.width, height: r.height + 8).insetBy(dx: -4, dy: -2)
                return rBox.contains(point)
            }) {
                return EmphasisHitInfo(cardID: card.id, text: phrase, rects: phraseRects, hitLine: hitRect)
            }
        }
        return nil
    }

    private func renderLiveHighlight(
        _ selection: PDFSelection,
        cardID: UUID,
        startPoint: CGPoint,
        endPoint: CGPoint,
        startHeight: CGFloat,
        endHeight: CGFloat,
        startPage: PDFPage,
        endPage: PDFPage
    ) {
        clearLiveHighlight()
        clearHandles()
        guard let document else { return }
        let accent: NSColor
        if let card = cards.first(where: { $0.id == cardID }) {
            accent = NSColor(MarginNoteTheme.cardColors(for: card.colorIndex).accent)
        } else {
            accent = .systemYellow
        }
        for line in PDFHighlightResolver.lineRects(from: selection, document: document) {
            guard let page = document.page(at: line.page) else { continue }
            let rect = CGRect(x: line.x, y: line.y, width: line.width, height: line.height)
            let annotation = PDFHighlightResolver.createHighlightAnnotation(
                bounds: rect,
                color: accent.withAlphaComponent(0.65),
                contents: "MarginGraph-drag-highlight"
            )
            ReaderAnnotations.add(annotation, to: page, as: .drag)
        }
        addHandle(
            to: startPage,
            at: startPoint,
            lineHeight: startHeight,
            accent: accent,
            isStart: true
        )
        addHandle(
            to: endPage,
            at: endPoint,
            lineHeight: endHeight,
            accent: accent,
            isStart: false
        )
        setNeedsDisplay(bounds)
    }

    private func clearLiveHighlight() {
        guard let document else { return }
        ReaderAnnotations.clear(.drag, in: document)
    }

    func clearHandles() {
        selectionCursorOverlay?.clear()
        guard let document else { return }
        ReaderAnnotations.clear(.handle, .pendingHandle, in: document)
    }

    private func endpoint(for rect: HighlightRect, start: Bool) -> CGPoint {
        rect.handlePoint(start: start)
    }

    private func pageIndex(of page: PDFPage, in document: PDFDocument) -> Int? {
        let index = document.index(for: page)
        return index == NSNotFound ? nil : index
    }

    private func normalizedRect(from a: CGPoint, to b: CGPoint) -> CGRect {
        CGRect(
            x: min(a.x, b.x),
            y: min(a.y, b.y),
            width: abs(b.x - a.x),
            height: abs(b.y - a.y)
        )
    }

    private func installDragLayer() {
        wantsLayer = true
        let dragLayer = CAShapeLayer()
        dragLayer.fillColor = marqueeColor.withAlphaComponent(0.15).cgColor
        dragLayer.strokeColor = marqueeColor.cgColor
        dragLayer.lineWidth = 2
        layer?.addSublayer(dragLayer)
        self.dragLayer = dragLayer
    }

    private func cleanupDragLayer() {
        dragLayer?.removeFromSuperlayer()
        dragLayer = nil
    }
}
