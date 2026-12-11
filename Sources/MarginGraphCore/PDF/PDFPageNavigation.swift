import SwiftUI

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
