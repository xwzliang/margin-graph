import PDFKit
import SwiftUI

extension PDFView {
    /// Configure PDFKit before it creates any page layers, including those
    /// created later while scrolling. Keep the paper backdrop pure white in
    /// both light and dark modes so mixed-width PDFs never show gray vertical
    /// bars along the left/right screen edges; subtle horizontal page dividers
    /// are rendered separately across the full viewport width.
    public func applySubtlePageSeparators() {
        pageShadowsEnabled = false
        displaysPageBreaks = true
        pageBreakMargins = .init(top: 0.25, left: 0, bottom: 0.25, right: 0)
        backgroundColor = .init(white: 1, alpha: 1)
    }

    /// Computes full-width 0.5pt horizontal divider rects in view coordinates
    /// at the midpoint of each visible inter-page seam in continuous mode.
    public func horizontalPageDividerRects() -> [CGRect] {
        guard displayMode == .singlePageContinuous,
              let document, document.pageCount > 1, !bounds.isEmpty else { return [] }
        let lastIndex = document.pageCount - 1
        let lineThickness: CGFloat = 0.5
        let halfBreak = pageBreakMargins.bottom * scaleFactor
        let topHalfBreak = pageBreakMargins.top * scaleFactor
        var seenSeams = Set<Int>()
        var rects: [CGRect] = []
        func appendIfVisible(seamAfter pageIndex: Int, y seamY: CGFloat) {
            guard seenSeams.insert(pageIndex).inserted else { return }
            guard seamY >= bounds.minY - 2 && seamY <= bounds.maxY + 2 else { return }
            rects.append(CGRect(x: bounds.minX, y: seamY - lineThickness / 2, width: bounds.width, height: lineThickness))
        }
        for page in visiblePages where page.document === document {
            let index = document.index(for: page)
            guard index != NSNotFound else { continue }
            let pageRect = convert(page.bounds(for: displayBox), from: page)
            if index < lastIndex {
                #if os(macOS)
                let bottomSeamY = isFlipped ? (pageRect.maxY + halfBreak) : (pageRect.minY - halfBreak)
                #else
                let bottomSeamY = pageRect.maxY + halfBreak
                #endif
                appendIfVisible(seamAfter: index, y: bottomSeamY)
            }
            if index > 0 {
                #if os(macOS)
                let topSeamY = isFlipped ? (pageRect.minY - topHalfBreak) : (pageRect.maxY + topHalfBreak)
                #else
                let topSeamY = pageRect.minY - topHalfBreak
                #endif
                appendIfVisible(seamAfter: index - 1, y: topSeamY)
            }
        }
        return rects
    }
}

// Store page coordinates, never PDFKit objects or scaled scroll offsets.
// A tab may recreate its PDFDocument or reopen at a different pane width.
struct PDFPageVisit: Equatable {
    let document: String?
    let page: Int
    let edgePage: Int
    let offset: CGFloat

    init(_ page: Int, edge: (index: Int, offset: CGFloat)? = nil, document: String? = nil) {
        self.document = document
        self.page = page
        edgePage = edge?.index ?? page
        offset = edge?.offset ?? 0
    }

    func inBook(_ md5: String) -> Self {
        Self(page, edge: (edgePage, offset), document: md5)
    }

    func matches(_ other: Self) -> Bool {
        document == other.document && page == other.page && edgePage == other.edgePage && abs(offset - other.offset) < 1
    }

    @MainActor func destination(in document: PDFDocument) -> PDFDestination? {
        guard let edge = document.page(at: edgePage) else { return nil }
        let box = edge.bounds(for: .cropBox)
        return PDFDestination(page: edge, at: CGPoint(x: box.minX, y: max(box.minY, box.maxY - offset)))
    }
}

struct PDFPageTrail {
    private(set) var visits: [PDFPageVisit] = []
    private var index = 0
    var canGoBack: Bool { index > 0 }
    var canGoForward: Bool { index + 1 < visits.count }

    func fits(_ count: Int, document: String? = nil) -> Bool {
        visits.allSatisfy {
            $0.document != document || ((0..<count).contains($0.page) && (0..<count).contains($0.edgePage))
        }
    }

    mutating func retain(_ documents: Set<String>) {
        guard !visits.isEmpty else { return }
        func valid(_ visit: PDFPageVisit) -> Bool { visit.document.map(documents.contains) ?? true }
        guard valid(visits[index]) else { self = Self(); return }
        index = visits.prefix(index).filter(valid).count
        visits.removeAll { !valid($0) }
    }

    /// Resolve the placeholder recorded before the destination PDF was laid out.
    mutating func resolveExcerpt(_ passage: PDFPageVisit) {
        guard !visits.isEmpty, visits[index].document == passage.document else { return }
        visits[index] = passage
    }

    mutating func visit(from origin: PDFPageVisit, to destination: PDFPageVisit) {
        guard !origin.matches(destination) else { return }
        if canGoForward { visits.removeSubrange((index + 1)...) }
        if visits.last?.document == origin.document, visits.last?.page == origin.page {
            visits[index] = origin
        } else {
            visits.append(origin)
        }
        visits.append(destination)
        if visits.count > 200 { visits.removeFirst(visits.count - 200) }
        index = visits.count - 1
    }

    mutating func step(forward: Bool, leaving current: PDFPageVisit) -> PDFPageVisit? {
        guard forward ? canGoForward : canGoBack else { return nil }
        // Include scrolling since the jump without adding a history entry
        // for each scroll event or losing the rest of the forward path.
        visits[index] = current
        index += forward ? 1 : -1
        return visits[index]
    }
}

// Single Page fits the active page to the pane. Returning to Continuous
// Scroll needs the old top edge, which can be on the preceding page.
@MainActor
struct PDFModeReturnPoint {
    private let activePage: PDFPage
    private let destination: PDFDestination

    init?(activePage: PDFPage?, edge: (index: Int, offset: CGFloat)?) {
        guard let activePage, let edge,
              let page = activePage.document?.page(at: edge.index) else { return nil }
        let box = page.bounds(for: .cropBox)
        self.activePage = activePage
        destination = PDFDestination(page: page, at: CGPoint(x: box.minX, y: box.maxY - edge.offset))
    }

    func destination(for page: PDFPage?) -> PDFDestination? {
        guard page === activePage, let document = activePage.document,
              destination.page?.document === document else { return nil }
        return destination
    }
}

extension PDFView {
    // The badge can already show page two while the top edge is on page one.
    // Measure the exact edge so each save/restore cycle uses the same point.
    var readingEdge: CGPoint {
        #if os(macOS)
        let y = isFlipped ? bounds.minY : bounds.maxY
        #else
        let y = bounds.minY
        #endif
        return CGPoint(x: bounds.midX, y: y)
    }

    var topVisiblePage: PDFPage? {
        guard displayMode == .singlePageContinuous else { return currentPage }
        return page(for: readingEdge, nearest: true) ?? currentPage
    }

    // Measure in the active page's coordinates even when the preceding
    // page is still visible above it. AppKit and UIKit have different origins.
    func contentsTopY(on index: Int) -> CGFloat? {
        guard let document, (0..<document.pageCount).contains(index),
              let page = document.page(at: index), !bounds.isEmpty else { return nil }
        return convert(readingEdge, to: page).y
    }

    func readingPositionAtTop() -> (index: Int, offset: CGFloat)? {
        guard let document, !bounds.isEmpty, let page = topVisiblePage,
              page.document === document else { return nil }
        let index = document.index(for: page)
        let box = page.bounds(for: .cropBox)
        let offset = box.maxY - convert(readingEdge, to: page).y
        guard index != NSNotFound, offset.isFinite else { return nil }
        return (index, min(box.height, max(0, offset)))
    }
}

struct PDFHistoryControls: View {
    let trail: PDFPageTrail
    let step: (Bool) -> Void

    var body: some View {
        HStack(spacing: 0) {
            arrow(forward: false, enabled: trail.canGoBack)
            Divider().frame(height: 14)
            arrow(forward: true, enabled: trail.canGoForward)
        }
        .background {
            Capsule()
                .fill(MarginNoteTheme.control)
                .shadow(color: .black.opacity(0.18), radius: 4, y: 1.5)
                .overlay(Capsule().stroke(MarginNoteTheme.separatorColor, lineWidth: 0.75))
                .frame(width: 53, height: 32)
                .allowsHitTesting(false)
        }
    }

    private func arrow(forward: Bool, enabled: Bool) -> some View {
        Button { step(forward) } label: {
            Image(systemName: forward ? "chevron.right" : "chevron.left")
                .font(.system(size: 8.5, weight: .bold))
                .foregroundStyle(enabled ? MarginNoteTheme.subtleInk : MarginNoteTheme.subtleInk.opacity(0.45))
                .frame(width: 22, height: 28)
                #if os(iOS)
                // Extend the hit area outward, keeping both glyphs beside
                // the divider at the same spacing as on the Mac.
                .frame(width: 44, height: 44, alignment: forward ? .leading : .trailing)
                #endif
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .keyboardShortcut(forward ? "]" : "[", modifiers: .command)
        .appTooltip(forward ? "Forward in page history" : "Back in page history",
                    shortcut: forward ? "⌘]" : "⌘[")
        .disabled(!enabled)
    }
}

/// The reader’s unified translucent page indicator and page-history pill on Mac, iPhone and iPad.
struct PDFPageBadge: View {
    let page: Int
    let count: Int
    var trail: PDFPageTrail = PDFPageTrail()
    var step: ((Bool) -> Void)? = nil
    var onTapPage: (() -> Void)? = nil

    private var hasHistory: Bool {
        step != nil && (trail.canGoBack || trail.canGoForward)
    }

    var body: some View {
        #if os(iOS)
        let visualHeight: CGFloat = 34
        let iconWidth: CGFloat = 34
        #else
        let visualHeight: CGFloat = 30
        let iconWidth: CGFloat = 30
        #endif
        HStack(spacing: 0) {
            if hasHistory, let step {
                historyButton(forward: false, enabled: trail.canGoBack, width: iconWidth, height: visualHeight, step: step)
                Rectangle()
                    .fill(Color.white.opacity(0.22))
                    .frame(width: 0.75, height: 14)
            }

            if let onTapPage {
                Button(action: onTapPage) {
                    pageLabel(height: visualHeight)
                }
                .buttonStyle(.plain)
                .appTooltip("Go to Page", shortcut: "⌘G")
                .accessibilityIdentifier("pdf.pageBadge")
                .accessibilityHint("Go to Page")
            } else {
                pageLabel(height: visualHeight)
            }

            if hasHistory, let step {
                Rectangle()
                    .fill(Color.white.opacity(0.22))
                    .frame(width: 0.75, height: 14)
                historyButton(forward: true, enabled: trail.canGoForward, width: iconWidth, height: visualHeight, step: step)
            }
        }
        .background {
            Capsule()
                .fill(MarginNoteTheme.tooltip.opacity(0.82))
                .overlay(Capsule().stroke(Color.white.opacity(0.14), lineWidth: 0.75))
                .shadow(color: .black.opacity(0.14), radius: 6, y: 2)
                .frame(height: visualHeight)
                .allowsHitTesting(false)
        }
    }

    private func pageLabel(height: CGFloat) -> some View {
        Text("\(page + 1) / \(count)")
            .font(.system(size: 12.5, weight: .medium))
            .monospacedDigit()
            .foregroundStyle(.white.opacity(0.95))
            .padding(.horizontal, hasHistory ? 13 : 16)
            .frame(height: height)
            #if os(iOS)
            .frame(minWidth: 44, minHeight: 44)
            #endif
            .contentShape(Rectangle())
    }

    private func historyButton(forward: Bool, enabled: Bool, width: CGFloat, height: CGFloat,
                               step: @escaping (Bool) -> Void) -> some View {
        Button { step(forward) } label: {
            Image(systemName: forward ? "chevron.right" : "chevron.left")
                .font(.system(size: 10.5, weight: .semibold))
                .foregroundStyle(enabled ? Color.white.opacity(0.95) : Color.white.opacity(0.32))
                .frame(width: width, height: height)
                #if os(iOS)
                .frame(minWidth: 44, minHeight: 44)
                #endif
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(!enabled)
        .accessibilityLabel(forward ? "Forward in page history" : "Back in page history")
        .appTooltip(forward ? "Forward in page history" : "Back in page history",
                    shortcut: forward ? "⌘]" : "⌘[")
    }

    static func destination(_ input: String, count: Int) -> Int? {
        guard let page = Int(input.trimmingCharacters(in: .whitespacesAndNewlines)),
              page > 0, page <= count else { return nil }
        return page - 1
    }
}
