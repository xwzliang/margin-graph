import SwiftUI

enum ReviewSessionLayout {
    static let sheet = CGSize(width: 680, height: 560)
    static let inset: CGFloat = 36
    static let contentWidth = sheet.width - 2 * inset
    static let spacing: CGFloat = 22
    static let gradeWidth: CGFloat = 100
    static let gradeSpacing: CGFloat = 12
    static let gradeRowWidth = 4 * gradeWidth + 3 * gradeSpacing
    static let picture = CGSize(width: 520, height: 190)
}

// Keep the desktop grade centers whenever the row fits. Measure the labels
// including interval text before choosing a narrower row or a second line.
struct ReviewGradeRow: Layout {
    private static let gap = ReviewSessionLayout.gradeSpacing

    static func columns(width: CGFloat, label: CGFloat) -> Int {
        if width >= 4 * label + 3 * gap { return 4 }
        if width >= 2 * label + gap { return 2 }
        return 1
    }

    private func grid(_ width: CGFloat, _ views: Subviews) -> (count: Int, cell: CGSize) {
        let label = views.map { $0.sizeThatFits(.unspecified).width }.max() ?? 0
        let count = Self.columns(width: width, label: label)
        let cell = max(0, (width + Self.gap) / CGFloat(count) - Self.gap)
        let height = views.map { $0.sizeThatFits(ProposedViewSize(width: cell, height: nil)).height }.max() ?? 0
        return (count, CGSize(width: cell, height: height))
    }

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let width = min(proposal.width ?? ReviewSessionLayout.gradeRowWidth, ReviewSessionLayout.gradeRowWidth)
        let (count, cell) = grid(width, subviews)
        let rows = CGFloat((subviews.count + count - 1) / count)
        return CGSize(width: width, height: rows * cell.height + max(0, rows - 1) * Self.gap)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        let (count, cell) = grid(bounds.width, subviews)
        for (index, view) in subviews.enumerated() {
            let x = bounds.minX + cell.width / 2 + CGFloat(index % count) * (cell.width + Self.gap)
            let y = bounds.minY + cell.height / 2 + CGFloat(index / count) * (cell.height + Self.gap)
            view.place(at: CGPoint(x: x, y: y), anchor: .center, proposal: ProposedViewSize(cell))
        }
    }
}

struct ReviewCardFace<Picture: View, Answer: View>: View {
    let title: String
    let passage: String
    @ViewBuilder let picture: () -> Picture
    @ViewBuilder let answer: () -> Answer
    @ScaledMetric(relativeTo: .largeTitle) private var titleSize: CGFloat = 26
    @ScaledMetric(relativeTo: .title3) private var passageSize: CGFloat = 15
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        VStack(spacing: 18) {
            Text(title.isEmpty ? "Flashcard" : title)
                .font(.system(size: titleSize, weight: .bold))
                .multilineTextAlignment(.center)
            picture()
            if !passage.isEmpty {
                Text(passage)
                    .font(.system(size: passageSize))
                    .multilineTextAlignment(.center)
                    .padding(16)
                    .frame(maxWidth: ReviewSessionLayout.contentWidth)
                    #if os(iOS)
                    .background(scheme == .dark ? Color.white.opacity(0.07) : Color(white: 0.89),
                                in: RoundedRectangle(cornerRadius: 12))
                    #else
                    .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 12))
                    #endif
            }
            answer()
        }
    }
}

struct ReviewCompletion: View {
    let reviewed: Int
    let successful: Int
    let next: Date?
    let done: () -> Void

    var body: some View {
        VStack(spacing: 20) {
            Image(systemName: "party.popper.fill").font(.system(size: 58)).foregroundStyle(.tint)
                .accessibilityHidden(true)
            Text("Review Complete").font(.largeTitle.bold())
            Text(reviewed == 1 ? "1 card reviewed" : "\(reviewed) cards reviewed").font(.title3)
            let accuracy = reviewed == 0 ? 0 : Int((Double(successful) * 100 / Double(reviewed)).rounded())
            Text("Accuracy: \(accuracy)%").foregroundStyle(.secondary)
            if let next {
                Text("Next due: \(next.formatted(date: .abbreviated, time: .shortened))")
                    .foregroundStyle(.secondary)
            }
            Button("Done", action: done).buttonStyle(.borderedProminent).controlSize(.large)
        }.multilineTextAlignment(.center)
    }
}
