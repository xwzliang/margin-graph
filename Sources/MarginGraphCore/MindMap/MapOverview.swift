import SwiftUI

enum MapControlMetrics {
    static let leading: CGFloat = 16
    static let bottom: CGFloat = 20
    static let zoomHeight: CGFloat = 26
}

struct MapLayerLabel: View {
    static let mainTitle = "Main MindMap"
    static let newTitle = "New MindMap Layer…"
    static let menuWidth: CGFloat = 180
    let title: String

    var body: some View {
        HStack(spacing: 4) {
            Text(title).lineLimit(1)
            Image(systemName: "chevron.down")
        }
        .font(.system(size: 13, weight: .medium))
        .foregroundStyle(Color.blue)
        .padding(.horizontal, 11)
        .padding(.vertical, 6)
        .background(Color.white, in: RoundedRectangle(cornerRadius: 6))
    }
}

struct MapZoomBackground: View {
    var body: some View {
        Capsule()
            .fill(Color(white: 0.98).opacity(0.95))
            .shadow(color: .black.opacity(0.12), radius: 3, y: 1)
            .overlay(Capsule().stroke(Color.black.opacity(0.08), lineWidth: 1))
            .frame(height: MapControlMetrics.zoomHeight)
    }
}

/// Use the same aspect fit (including letterboxing) for drawing and navigation.
struct OverviewProjection: Equatable {
    static let size = CGSize(width: 150, height: 100)
    let scale: CGFloat
    private let origin: CGPoint

    init?(bounds: CGRect, size: CGSize = Self.size) {
        guard !bounds.isNull, !bounds.isInfinite, size.width > 0, size.height > 0 else { return nil }
        let padded = bounds.insetBy(dx: -40, dy: -40)
        scale = min(size.width / padded.width, size.height / padded.height)
        origin = CGPoint(x: size.width / 2 - padded.midX * scale,
                         y: size.height / 2 - padded.midY * scale)
    }

    func project(_ rect: CGRect) -> CGRect {
        CGRect(x: origin.x + rect.minX * scale, y: origin.y + rect.minY * scale,
               width: rect.width * scale, height: rect.height * scale)
    }

    func canvasPoint(_ point: CGPoint) -> CGPoint {
        CGPoint(x: (point.x - origin.x) / scale, y: (point.y - origin.y) / scale)
    }
}

// Keep the expensive card drawing independent of the moving viewport.
private struct OverviewCards: View, Equatable {
    let cards: [NoteCard]
    let frames: [UUID: CGRect]
    let projection: OverviewProjection

    var body: some View {
        Canvas { context, _ in
            for card in cards {
                guard let frame = frames[card.id] else { continue }
                var rect = projection.project(frame)
                rect.size = CGSize(width: max(2, rect.width), height: max(2, rect.height))
                let color = MarginNoteTheme.cardColors(for: card.colorIndex).accent
                context.fill(Path(roundedRect: rect, cornerRadius: 1.5), with: .color(color.opacity(0.8)))
            }
        }
    }
}

struct MapOverview: View {
    let cards: [NoteCard]
    let frames: [UUID: CGRect]
    let bounds: CGRect
    let visible: CGRect
    let center: (CGPoint) -> Void
    let close: () -> Void

    var body: some View {
        if let projection = OverviewProjection(bounds: bounds) {
            let shape = RoundedRectangle(cornerRadius: 6)
            Canvas { context, _ in
                let path = Path(projection.project(visible))
                let blue = Color(red: 0.15, green: 0.45, blue: 0.85)
                context.fill(path, with: .color(blue.opacity(0.12)))
                context.stroke(path, with: .color(blue), lineWidth: 1.5)
            }
            .background {
                OverviewCards(cards: cards, frames: frames, projection: projection).equatable()
            }
            .frame(width: OverviewProjection.size.width, height: OverviewProjection.size.height)
            .background(Color(white: 0.96))
            .clipShape(shape)
            .overlay(shape.stroke(Color(red: 0.80, green: 0.76, blue: 0.70), lineWidth: 0.8))
            .shadow(color: .black.opacity(0.08), radius: 4, y: 1)
            .contentShape(Rectangle())
            .gesture(DragGesture(minimumDistance: 0).onChanged { gesture in
                center(projection.canvasPoint(gesture.location))
            })
            .accessibilityElement(children: .ignore)
            .accessibilityLabel("Map overview")
            .accessibilityValue("Center \(Int(visible.midX)), \(Int(visible.midY))")
            .accessibilityAction(named: "Pan left") { pan(-1, 0) }
            .accessibilityAction(named: "Pan right") { pan(1, 0) }
            .accessibilityAction(named: "Pan up") { pan(0, -1) }
            .accessibilityAction(named: "Pan down") { pan(0, 1) }
            .overlay(alignment: .topTrailing) {
                Button(action: close) {
                    Image(systemName: "xmark")
                        .font(.system(size: 8, weight: .bold))
                        .foregroundStyle(Color(white: 0.45))
                        .frame(width: 16, height: 16)
                        .background(Circle().fill(Color.white.opacity(0.85)))
                        .padding(4)
                        #if os(iOS)
                        .frame(width: 44, height: 44, alignment: .topTrailing)
                        .contentShape(Rectangle())
                        #endif
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Hide Overview Window")
                .help("Hide Overview Window")
            }
        }
    }

    private func pan(_ x: CGFloat, _ y: CGFloat) {
        center(CGPoint(x: visible.midX + x * visible.width / 2,
                       y: visible.midY + y * visible.height / 2))
    }
}

struct ShowOverviewButton: View {
    let show: () -> Void

    var body: some View {
        Button(action: show) {
            Image(systemName: "map")
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(Color(red: 0.15, green: 0.45, blue: 0.85))
                .frame(width: 32, height: 32)
                .background(Circle().fill(Color(white: 0.98).opacity(0.95))
                    .shadow(color: .black.opacity(0.12), radius: 3, y: 1)
                    .overlay(Circle().stroke(Color.black.opacity(0.08), lineWidth: 1)))
                #if os(iOS)
                .frame(width: 44, height: 44)
                .contentShape(Rectangle())
                #endif
        }
        .buttonStyle(.plain)
        .accessibilityLabel("Show Overview Window")
        .help("Show Overview Window")
    }
}
