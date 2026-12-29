import SwiftUI

struct MapControlMetrics {
    static let leading: CGFloat = 16
    static let bottom: CGFloat = 20
    static let modeDiameter: CGFloat = 36
    static let modeSpacing: CGFloat = 8
    static let groupSpacing: CGFloat = 10
    static let zoomHeight: CGFloat = 26
    static let touchHeight: CGFloat = 44

    // Reserve the mode buttons and zoom capsule on narrow Mac splits.
    static func overviewLift(width: CGFloat) -> CGFloat {
        let controls = modeDiameter + groupSpacing + MapControlMetrics(largeTargets: false).zoomWidth
        let required = leading * 2 + controls + groupSpacing + OverviewProjection.size.width
        return width < required ? bottom + 2 * modeDiameter + modeSpacing : 0
    }

    let largeTargets: Bool
    var iconWidth: CGFloat { largeTargets ? Self.touchHeight : 28 }
    var percentWidth: CGFloat { largeTargets ? Self.touchHeight : 36 }
    var zoomWidth: CGFloat { 3 * iconWidth + percentWidth + 0.5 }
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
        .foregroundStyle(MarginNoteTheme.Toolbar.selection)
        .padding(.horizontal, 11)
        .padding(.vertical, 6)
        .background(MarginNoteTheme.documentPaper.opacity(0.82), in: RoundedRectangle(cornerRadius: 6))
    }
}

struct MapModeLabel: View {
    let title: String
    let selected: Bool

    var body: some View {
        let accent = MarginNoteTheme.Toolbar.selection
        let size = MapControlMetrics.modeDiameter
        Text(title)
            .font(.system(size: 11, weight: selected ? .bold : .regular))
            .foregroundStyle(selected ? accent : MarginNoteTheme.subtleInk)
            .lineLimit(1)
            .frame(width: size, height: size)
            .background {
                Circle()
                    .fill(MarginNoteTheme.documentPaper.opacity(0.82))
                    .shadow(color: .black.opacity(0.12), radius: 3, y: 1)
                    .overlay(Circle().stroke(selected ? accent.opacity(0.35) : .black.opacity(0.08), lineWidth: 1))
            }
    }
}

struct MapZoomControls: View {
    let scale: CGFloat
    var metrics = MapControlMetrics(largeTargets: false)
    var shortcuts = false
    let zoomOut: () -> Void
    let reset: () -> Void
    let zoomIn: () -> Void
    let fit: () -> Void

    var body: some View {
        HStack(spacing: 0) {
            control("Zoom out", "Zoom Out (⌘-)", key: "-", action: zoomOut) { icon("minus").accessibilityLabel("Zoom out") }
            control("Map zoom percentage", "Reset Zoom (100%, ⌘0)", key: "0", action: reset) {
                Text(scale < 0.01 ? "<1%" : "\(Int((scale * 100).rounded()))%")
                    .font(.system(size: metrics.largeTargets ? 12 : 9.5, weight: .medium))
                    .foregroundStyle(MarginNoteTheme.subtleInk)
                    .lineLimit(1)
                    .frame(width: metrics.percentWidth, height: MapControlMetrics.zoomHeight)
                    .accessibilityValue(Text(scale, format: .percent.precision(.fractionLength(0))))
            }
            control("Zoom in", "Zoom In (⌘+)", key: "+", action: zoomIn) { icon("plus").accessibilityLabel("Zoom in") }
            Rectangle().fill(Color.black.opacity(0.12)).frame(width: 0.5, height: 12)
            control("Fit map", "Zoom to Fit", action: fit) {
                icon("arrow.up.left.and.arrow.down.right", small: true).accessibilityLabel("Fit map")
            }
        }
        .buttonStyle(MapZoomButtonStyle())
        .background {
            Capsule()
                .fill(MarginNoteTheme.documentPaper.opacity(0.82))
                .shadow(color: .black.opacity(0.12), radius: 3, y: 1)
                .overlay(Capsule().stroke(Color.black.opacity(0.08), lineWidth: 1))
                .frame(height: MapControlMetrics.zoomHeight)
        }
    }

    private func icon(_ name: String, small: Bool = false) -> some View {
        Image(systemName: name)
            .font(.system(size: metrics.largeTargets ? 11 : (small ? 8.5 : 9.5), weight: .bold))
            .foregroundStyle(MarginNoteTheme.subtleInk)
            .frame(width: metrics.iconWidth, height: MapControlMetrics.zoomHeight)
    }

    private func control<Label: View>(_ name: String, _ tooltip: String, key: KeyEquivalent? = nil,
                                      action: @escaping () -> Void, @ViewBuilder label: () -> Label) -> some View {
        Button(action: action, label: label)
            #if os(macOS)
            .marginNoteTooltip(tooltip)
            .accessibilityLabel(name)
            #else
            .accessibilityIdentifier(name)
            .keyboardShortcut(shortcuts ? key.map { KeyboardShortcut($0) } : nil)
            #endif
    }
}

private struct MapZoomButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .background(
                RoundedRectangle(cornerRadius: 4)
                    .fill(configuration.isPressed ? Color.black.opacity(0.12) : Color.clear)
            )
            #if os(iOS)
            .frame(height: MapControlMetrics.touchHeight)
            #endif
            .contentShape(Rectangle())
    }
}

/// Track coordinates are in screen points. The range follows the cards in
/// canvas points, including any extra paper the user has panned into view.
struct MapScrollTrack: Equatable {
    let length: CGFloat
    let thumb: CGFloat
    let progress: CGFloat
    let minimum: CGFloat
    let range: CGFloat
    var travel: CGFloat { length - thumb }
    var offset: CGFloat { progress * travel }

    init(length: CGFloat, cards: ClosedRange<CGFloat>, visible: ClosedRange<CGFloat>) {
        self.length = length
        minimum = min(cards.lowerBound - 120, visible.lowerBound)
        let end = max(cards.upperBound + 120, visible.upperBound)
        let span = visible.upperBound - visible.lowerBound
        range = max(0, end - minimum - span)
        progress = range > 0 ? min(1, max(0, (visible.lowerBound - minimum) / range)) : 0
        let ratio = span / max(1, end - minimum)
        // A fully visible map fills the track (travel == 0) so the scrollbar stays hidden and non-interactive.
        thumb = range > 0 ? min(length, max(30, min(length * max(0.08, ratio), 72))) : length
    }

    func origin(at fraction: CGFloat) -> CGFloat {
        minimum + min(1, max(0, fraction)) * range
    }

    func origin(for point: CGFloat, grabbedAt start: CGFloat? = nil) -> CGFloat {
        guard travel > 0 else { return minimum }
        if let start, (offset...offset + thumb).contains(start) {
            return origin(at: progress + (point - start) / travel)
        }
        return origin(at: (point - thumb / 2) / travel)
    }
}

private struct MapScrollbar: View {
    let vertical: Bool
    let track: MapScrollTrack
    let hovering: Bool
    let move: (CGFloat) -> Void
    @GestureState private var grabbed: MapScrollTrack?
    @State private var recentlyScrolled = false
    @State private var fadeTask: Task<Void, Never>?
    @Environment(\.colorScheme) private var scheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private func coordinate(_ point: CGPoint) -> CGFloat { vertical ? point.y : point.x }

    private func flashIndicator() {
        fadeTask?.cancel()
        if !recentlyScrolled {
            MotionTokens.withMotion(MotionTokens.micro, reduceMotion: reduceMotion) { recentlyScrolled = true }
        }
        fadeTask = Task { @MainActor in
            try? await Task.sleep(nanoseconds: 1_000_000_000)
            guard !Task.isCancelled else { return }
            MotionTokens.withMotion(MotionTokens.popoverExit, reduceMotion: reduceMotion) { recentlyScrolled = false }
        }
    }

    var body: some View {
        // A hidden adjustable action can still be exposed by macOS. Keep
        // the control mounted only while it can scroll or owns a drag.
        if grabbed != nil || track.travel > 0 {
            interactiveTrack
        }
    }

    private var interactiveTrack: some View {
        #if os(iOS)
        let hit: CGFloat = 44
        let color: Color = scheme == .dark ? .white : .black
        let thickness: CGFloat = grabbed != nil ? 4.5 : 3.0
        #else
        let hit: CGFloat = 20
        let color = Color.primary
        let thickness: CGFloat = (grabbed != nil || hovering) ? 5.0 : 3.5
        #endif
        let active = grabbed != nil
        let shown = active || hovering || recentlyScrolled
        let axis = grabbed ?? track
        let edgePadding: CGFloat = 3
        return ZStack(alignment: .topLeading) {
            Capsule()
                .fill(color.opacity(active ? 0.50 : (hovering ? 0.38 : 0.32)))
                .frame(width: vertical ? thickness : track.thumb, height: vertical ? track.thumb : thickness)
                .offset(x: vertical ? (hit - thickness - edgePadding) : track.offset,
                        y: vertical ? track.offset : (hit - thickness - edgePadding))
                .opacity(shown ? 1 : 0)
        }
        .frame(width: vertical ? hit : axis.length, height: vertical ? axis.length : hit, alignment: .topLeading)
        .onChange(of: track.progress) { _, _ in flashIndicator() }
        .onDisappear { fadeTask?.cancel(); fadeTask = nil; recentlyScrolled = false }
        .contentShape(Rectangle())
        .gesture(DragGesture(minimumDistance: 1)
            .updating($grabbed) { _, start, _ in
                // Freeze the conversion as the viewport changes the scrollable range.
                if start == nil { start = track }
            }
            .onChanged { value in
                move(axis.origin(for: coordinate(value.location), grabbedAt: coordinate(value.startLocation)))
            })
        .onTapGesture { point in
            let location = coordinate(point)
            guard !(track.offset...track.offset + track.thumb).contains(location) else { return }
            MotionTokens.withMotion(MotionTokens.camera, reduceMotion: reduceMotion) { move(track.origin(for: location)) }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(vertical ? "Vertical map scrollbar" : "Horizontal map scrollbar")
        .accessibilityValue("\(Int((track.progress * 100).rounded()))%")
        .accessibilityAdjustableAction { direction in
            move(track.origin(at: track.progress + (direction == .increment ? 0.1 : -0.1)))
        }
        .accessibilityHidden(track.travel <= 0)
    }
}

struct MapScrollbars: View {
    let viewport: CGSize
    let bounds: CGRect
    let visible: CGRect
    var hovering = false
    var overviewLift: CGFloat = 0
    struct Clearance {
        var belowVertical: CGFloat = 0
        var belowHorizontal: CGFloat = 0
    }
    var clearance = Clearance()
    let scroll: (CGPoint) -> Void

    var body: some View {
        if !bounds.isEmpty && !visible.isEmpty {
            ZStack(alignment: .topLeading) {
                // Keep the track on the paper edge, ending above the overview
                // or the divider's touch target, whichever comes first.
                let verticalLength = viewport.height - max(140 + overviewLift, 16 + clearance.belowVertical)
                if verticalLength >= 50 {
                    let y = MapScrollTrack(length: verticalLength,
                                           cards: bounds.minY...bounds.maxY, visible: visible.minY...visible.maxY)
                    MapScrollbar(vertical: true, track: y, hovering: hovering) {
                        scroll(CGPoint(x: visible.minX, y: $0))
                    }
                    .frame(maxWidth: .infinity, alignment: .trailing)
                    .padding(.top, 16)
                }
                if viewport.width >= 134 {
                    let x = MapScrollTrack(length: max(50, viewport.width - 250),
                                           cards: bounds.minX...bounds.maxX, visible: visible.minX...visible.maxX)
                    MapScrollbar(vertical: false, track: x, hovering: hovering) {
                        scroll(CGPoint(x: $0, y: visible.minY))
                    }
                    .frame(maxHeight: .infinity, alignment: .bottom)
                    // A stacked divider and the zoom row share the lower edge.
                    .padding(.bottom, clearance.belowHorizontal)
                    .padding(.leading, 84)
                }
            }
            .frame(width: viewport.width, height: viewport.height, alignment: .topLeading)
        }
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
            .background(MarginNoteTheme.documentPaper.opacity(0.82))
            .clipShape(shape)
            .overlay(shape.stroke(MarginNoteTheme.cardBorder, lineWidth: 0.8))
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
                        .foregroundStyle(MarginNoteTheme.subtleInk)
                        .frame(width: 16, height: 16)
                        .background(Circle().fill(MarginNoteTheme.documentPaper.opacity(0.82)))
                        .padding(4)
                        #if os(iOS)
                        .frame(width: 44, height: 44, alignment: .topTrailing)
                        .contentShape(Rectangle())
                        #endif
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Hide Overview Window")
                .hoverHint("Hide Overview Window")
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
                .background(Circle().fill(MarginNoteTheme.documentPaper.opacity(0.82))
                    .shadow(color: .black.opacity(0.12), radius: 3, y: 1)
                    .overlay(Circle().stroke(Color.black.opacity(0.08), lineWidth: 1)))
                #if os(iOS)
                .frame(width: 44, height: 44)
                .contentShape(Rectangle())
                #endif
        }
        .buttonStyle(.plain)
        .accessibilityLabel("Show Overview Window")
        .hoverHint("Show Overview Window")
    }
}
