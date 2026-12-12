import PDFKit
import SwiftUI

extension PDFView {
    // The badge can already show page two while the top edge is on page one.
    // Measure the exact edge so each save/restore cycle uses the same point.
    private var readingEdge: CGPoint {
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

/// The reader’s temporary page indicator on Mac, iPhone and iPad.
struct PDFPageBadge: View {
    let page: Int
    let count: Int

    var body: some View {
        Text("\(page + 1) / \(count)")
            .font(.system(size: 13)).monospacedDigit()
            .foregroundStyle(.white)
            .padding(.horizontal, 16)
            .padding(.vertical, 5)
            .background(RoundedRectangle(cornerRadius: 4.5)
                .fill(Color(white: 0.77).opacity(0.95))
                .shadow(color: .black.opacity(0.08), radius: 2, y: 1))
    }

    static func destination(_ input: String, count: Int) -> Int? {
        guard let page = Int(input.trimmingCharacters(in: .whitespacesAndNewlines)),
              page > 0, page <= count else { return nil }
        return page - 1
    }
}
