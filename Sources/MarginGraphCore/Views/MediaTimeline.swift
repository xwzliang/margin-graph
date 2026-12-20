import AVFoundation
import SwiftUI

#if os(macOS)
public typealias FilmstripImage = NSImage
#else
public typealias FilmstripImage = UIImage
#endif

public struct FilmstripThumbnail: Identifiable, @unchecked Sendable {
    public let id: Int
    public let time: Double
    public let image: FilmstripImage

    public init(id: Int, time: Double, image: FilmstripImage) {
        self.id = id
        self.time = time
        self.image = image
    }
}

// Keep one set of buttons (including the Space shortcut) mounted as a
// document pane resizes. Measure the clock, rate choices and marking state
// instead of deciding by device model or size class.
struct MediaControlsLayout: Layout {
    #if os(iOS)
    static let rowHeight: CGFloat = 44
    static let transportSpacing: CGFloat = 0
    #else
    static let rowHeight: CGFloat = 42
    static let transportSpacing: CGFloat = 10
    #endif

    struct Rows {
        let width: CGFloat
        let transport: CGFloat
        let clock: CGFloat
        let rates: CGFloat
        let action: CGFloat
        let minimumAction: CGFloat

        private var remaining: CGFloat { width - transport - clock - rates }
        var count: Int {
            if remaining >= minimumAction + 12 { return 1 }
            if width >= clock + rates + 4 { return 2 }
            return 3
        }

        // Keep the full label and Mac gaps when possible. The trailing
        // action may abbreviate only after the gaps have reached 4 pt.
        var gap: CGFloat { min(10, max(4, (remaining - action) / 3)) }
        var actionSpace: CGFloat { count == 1 ? remaining - 3 * gap : width - transport - 4 }
    }

    private func rows(_ width: CGFloat?, _ views: Subviews) -> Rows {
        let transport = views[0].sizeThatFits(.unspecified).width
        let clock = views[1].sizeThatFits(.unspecified).width
        let rates = views[2].sizeThatFits(.unspecified).width
        let action = views[3].sizeThatFits(.unspecified).width
        let minimum = views[3].sizeThatFits(.init(width: 0, height: Self.rowHeight)).width
        let ideal = transport + clock + rates + action + 42
        let available = width ?? ideal
        return Rows(width: available.isFinite ? available : ideal, transport: transport,
                    clock: clock, rates: rates, action: action, minimumAction: minimum)
    }

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let row = rows(proposal.width, subviews)
        return CGSize(width: row.width, height: Self.rowHeight * CGFloat(row.count))
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        let row = rows(bounds.width, subviews)
        let top = bounds.minY + Self.rowHeight / 2
        let single = row.count == 1
        let clockX = single ? bounds.minX + row.transport + row.gap : bounds.minX
        let ratesX = single ? clockX + row.clock + row.gap : bounds.maxX - row.rates
        subviews[0].place(at: CGPoint(x: bounds.minX, y: top), anchor: .leading, proposal: .unspecified)
        subviews[1].place(at: CGPoint(x: clockX, y: single ? top : top + Self.rowHeight),
                          anchor: .leading, proposal: .unspecified)
        subviews[2].place(at: CGPoint(x: ratesX, y: bounds.maxY - Self.rowHeight / 2),
                          anchor: .leading, proposal: .unspecified)
        subviews[3].place(at: CGPoint(x: bounds.maxX, y: top), anchor: .trailing,
                          proposal: .init(width: max(0, row.actionSpace), height: Self.rowHeight))
    }
}

struct MediaTimeline: View {
    let url: URL
    let isVideo: Bool
    let cards: [NoteCard]
    let selectedCardID: UUID?
    let currentTime: Double
    let duration: Double
    let isPlaying: Bool
    let playbackRate: Float
    let loop: LectureLoop
    @Binding var markInTime: Double?
    let seek: (Double) -> Void
    let togglePlayPause: () -> Void
    let setRate: (Float) -> Void
    let save: (MediaExcerpt) -> Void
    let select: (UUID) -> Void
    let scrubbingChanged: (Bool) -> Void

    @Environment(\.colorScheme) private var scheme
    @State private var filmstripThumbnails: [FilmstripThumbnail] = []
    @GestureState private var dragging = false

    private let speedOptions: [(rate: Float, label: String)] = [
        (0.5, "0.5"),
        (0.75, "0.75"),
        (1.0, "1x"),
        (1.25, "1.25"),
        (1.5, "1.5x"),
        (1.75, "1.75"),
        (2.0, "2x")
    ]

    private struct Source: Equatable {
        let url: URL
        let duration: Double
    }

    var body: some View {
        VStack(spacing: 0) {
            filmstripTrack.frame(minHeight: 44, idealHeight: 68, maxHeight: 68)
            MediaControlsLayout {
                HStack(spacing: MediaControlsLayout.transportSpacing) { playbackButtons }
                timeLabel
                speedSegmentedPills
                markExcerptButton
            }
            .padding(.horizontal, 8)
            .disabled(duration <= 0)
            .background(scheme == .dark ? Color(white: 0.14) : MarginNoteTheme.shelfBackground)
        }
        .layoutPriority(1)
        .overlay(alignment: .top) { Rectangle().fill(MarginNoteTheme.separatorColor).frame(height: 0.5) }
        // GestureState also resets when the system cancels a drag.
        .onChange(of: dragging) { _, active in
            if !active { scrubbingChanged(false) }
        }
        .onDisappear { scrubbingChanged(false) }
        .task(id: Source(url: url, duration: duration)) {
            filmstripThumbnails = []
            guard isVideo, duration.isFinite, duration > 0 else { return }
            let frames = await Self.thumbnails(url: url, duration: duration)
            if !Task.isCancelled { filmstripThumbnails = frames }
        }
    }

    private var timeLabel: some View {
        Text(MediaDocumentHelper.formatDuration(currentTime) + " / " + MediaDocumentHelper.formatDuration(duration))
            .font(.system(size: 11, weight: .medium, design: .monospaced))
            .foregroundStyle(.secondary).fixedSize()
            .accessibilityIdentifier("media.clock")
    }

    @ViewBuilder private var playbackButtons: some View {
        transportButton("Rewind 5 seconds", "gobackward.5") { seek(max(0, currentTime - 5)) }
        transportButton(isPlaying ? "Pause" : "Play", isPlaying ? "pause.fill" : "play.fill", circle: true,
                        action: togglePlayPause)
            .keyboardShortcut(.space, modifiers: [])
        transportButton("Forward 5 seconds", "goforward.5") { seek(min(duration, currentTime + 5)) }
    }

    private func transportButton(_ title: String, _ icon: String, circle: Bool = false,
                                 action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: icon).font(.system(size: circle ? 14 : 13))
                .frame(width: circle ? 30 : nil, height: 30)
                .background(circle ? Color.secondary.opacity(0.12) : .clear, in: Circle())
                .frame(minWidth: controlWidth, minHeight: rowHeight).contentShape(Rectangle())
        }
        .buttonStyle(.plain).appTooltip(title, shortcut: circle ? "Space / K" :
            (icon == "gobackward.5" ? "J / ←, ⇧← 15s" : "L / →, ⇧→ 15s"))
    }

    #if os(iOS)
    private let controlWidth: CGFloat = 44
    #else
    private let controlWidth: CGFloat = 18
    #endif
    private let rowHeight = MediaControlsLayout.rowHeight

    // MARK: - Speed Segmented Controls (MarginNote Style)

    private var speedSegmentedPills: some View {
        HStack(spacing: 0) {
            ForEach(0..<speedOptions.count, id: \.self) { idx in
                let opt = speedOptions[idx]
                let isSelected = abs(playbackRate - opt.rate) < 0.05
                Button {
                    setRate(opt.rate)
                } label: {
                    Text(opt.label)
                        .font(.system(size: 10.5, weight: isSelected ? .bold : .medium))
                        .foregroundStyle(isSelected ? Color.white : Color.primary)
                        .padding(.horizontal, 3.5)
                        .frame(height: 20)
                        .fixedSize(horizontal: true, vertical: false)
                        .background(isSelected ? Color.accentColor : Color.clear)
                        .padding(.vertical, 8)
                        #if os(iOS)
                        .frame(minHeight: rowHeight)
                        #endif
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Playback speed " + opt.label)
                .accessibilityAddTraits(isSelected ? .isSelected : [])

                if idx < speedOptions.count - 1 {
                    Rectangle()
                        .fill(Color.secondary.opacity(0.2))
                        .frame(width: 0.5, height: 12)
                }
            }
        }
        .background(Color.black.opacity(0.04), in: RoundedRectangle(cornerRadius: 3.5))
        .overlay(
            RoundedRectangle(cornerRadius: 3.5)
                .stroke(Color.secondary.opacity(0.2), lineWidth: 0.5)
        )
    }

    // MARK: - Merged Mark Button

    @ViewBuilder
    private var markExcerptButton: some View {
        HStack(spacing: 6) {
            if let inTime = markInTime {
                let time = MediaDocumentHelper.formatDuration(inTime)
                let finish = "Finish Excerpt (\(time))"
                // In-Progress State: Second click performs Mark Out and immediately creates card
                Button {
                    handleMarkButton()
                } label: {
                    HStack(spacing: 5) {
                        Image(systemName: "checkmark.circle.fill")
                            .font(.system(size: 11, weight: .bold))
                        ViewThatFits(in: .horizontal) {
                            Text(finish).fixedSize()
                            Text("Finish (\(time))").fixedSize()
                            Text(time).fixedSize()
                        }
                        .font(.system(size: 11.5, weight: .bold))
                    }
                    .padding(.horizontal, 9)
                    .padding(.vertical, 4.5)
                    .background(Color.accentColor, in: RoundedRectangle(cornerRadius: 4.5))
                    .foregroundStyle(.white)
                    .frame(minHeight: rowHeight).contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel(finish)
                .hoverHint("Complete excerpt and create note card (no title)")

                // Small cancel button to reset marking
                Button {
                    markInTime = nil
                } label: {
                    Image(systemName: "xmark.circle")
                        .font(.system(size: 13))
                        .foregroundStyle(.secondary)
                        .frame(minWidth: controlWidth, minHeight: rowHeight).contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Cancel marking").hoverHint("Cancel marking")
            } else {
                // Idle State: First click performs Mark In
                Button {
                    handleMarkButton()
                } label: {
                    HStack(spacing: 5) {
                        Image(systemName: "bookmark")
                            .font(.system(size: 10, weight: .semibold))
                        Text("Mark Excerpt")
                            .font(.system(size: 11.5, weight: .medium))
                            .fixedSize()
                    }
                    .padding(.horizontal, 8)
                    .padding(.vertical, 4.5)
                    .background(Color.secondary.opacity(0.12), in: RoundedRectangle(cornerRadius: 4.5))
                    .frame(minHeight: rowHeight).contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .hoverHint("First click sets start point (Mark In), second click sets end point (Mark Out)")
            }
        }
    }

    private func handleMarkButton() {
        if let inTime = markInTime {
            if let range = MediaExcerpt.marked(from: inTime, to: currentTime, duration: duration) {
                save(range)
            }
            markInTime = nil
        } else {
            // First click: Mark In
            markInTime = currentTime
        }
    }

    // MARK: - Filmstrip Timeline Track (MarginNote Style)

    private var filmstripTrack: some View {
        GeometryReader { geo in
            let totalW = max(1, geo.size.width)
            let totalH = geo.size.height
            let rulerH: CGFloat = 16
            let bodyH = max(0, totalH - rulerH)

            ZStack(alignment: .topLeading) {
                // 1. Dark Filmstrip Base
                Color(white: 0.12)
                    .frame(width: totalW, height: totalH)

                // 2. Filmstrip Body (Thumbnails or Audio waveform)
                filmstripBodyView(totalW: totalW, bodyH: bodyH)
                    .offset(y: rulerH)

                // 3. Ruler at Top with Ticks & Time Labels
                rulerView(totalW: totalW, rulerH: rulerH)

                // 4. Note Range Highlights with Card Colors (without center horizontal lines)
                noteRangesView(totalW: totalW, bodyH: bodyH, rulerH: rulerH)

                // 5. Active In-Progress Excerpt Box
                if let inTime = markInTime, duration > 0 {
                    activeMarkRangeView(inTime: inTime, totalW: totalW, bodyH: bodyH, rulerH: rulerH)
                }

                if let a = loop.a, duration > 0 {
                    let x = totalW * a / duration
                    let right = totalW * (loop.b ?? a) / duration
                    Rectangle().fill(.mint.opacity(0.25)).frame(width: max(0, right - x), height: bodyH)
                        .offset(x: x, y: rulerH)
                    Rectangle().fill(.mint).frame(width: 2, height: totalH).offset(x: x)
                    if loop.b != nil {
                        Rectangle().fill(.mint).frame(width: 2, height: totalH).offset(x: max(0, right - 2))
                    }
                }

                // 6. Playhead Indicator Needle & Vertical Bar (Dark grey, center-aligned)
                if duration > 0 {
                    let pct = min(1.0, max(0.0, currentTime / duration))
                    let playheadX = pct * totalW
                    playheadIndicator(x: playheadX, totalH: totalH, rulerH: rulerH)
                }
            }
            .frame(width: totalW, height: totalH)
            .clipped()
            .contentShape(Rectangle())
            .accessibilityElement(children: .ignore)
            .accessibilityLabel("Media timeline")
            .accessibilityValue(MediaDocumentHelper.formatDuration(currentTime))
            .accessibilityAdjustableAction { direction in
                switch direction {
                case .increment: seek(min(duration, currentTime + 5))
                case .decrement: seek(max(0, currentTime - 5))
                @unknown default: break
                }
            }
            .gesture(trackGesture(width: totalW, rulerHeight: rulerH))
        }
    }

    private func trackGesture(width: CGFloat, rulerHeight: CGFloat) -> some Gesture {
        func time(at point: CGPoint) -> Double {
            min(1, max(0, point.x / width)) * duration
        }
        // Once the drag wins, returning to its starting point is still a scrub.
        let drag = DragGesture(minimumDistance: 3)
            .updating($dragging) { _, active, _ in active = true }
            .onChanged { value in
                guard duration > 0 else { return }
                scrubbingChanged(true)
                seek(time(at: value.location))
            }
            .onEnded { value in
                if duration > 0 { seek(time(at: value.location)) }
                scrubbingChanged(false)
            }
        let tap = SpatialTapGesture().onEnded { value in
            guard duration > 0 else { return }
            let target = time(at: value.location)
            if value.location.y >= rulerHeight, markInTime == nil,
               let card = cards.last(where: { card in
                   guard let start = card.videoStartTime else { return false }
                   return target >= start && target <= (card.videoEndTime ?? start + 5)
               }) {
                select(card.id)
            } else {
                seek(target)
            }
        }
        return drag.exclusively(before: tap)
    }

    @ViewBuilder
    private func rulerView(totalW: CGFloat, rulerH: CGFloat) -> some View {
        let tickInterval = rulerTickInterval(duration: duration, width: totalW)
        ZStack(alignment: .topLeading) {
            Color(white: 0.95)
                .frame(width: totalW, height: rulerH)

            if duration > 0 && tickInterval > 0 {
                let count = Int(duration / tickInterval)
                ForEach(0...count, id: \.self) { i in
                    let t = Double(i) * tickInterval
                    if t <= duration {
                        let x = (t / duration) * totalW
                        // Major tick mark
                        Rectangle()
                            .fill(Color(white: 0.6))
                            .frame(width: 1, height: 4)
                            .offset(x: x, y: rulerH - 4)

                        // Time label matching MarginNote format (e.g. 3m20s)
                        Text(MediaDocumentHelper.formatRulerTime(t))
                            .font(.system(size: 8.5, weight: .regular, design: .monospaced))
                            .foregroundStyle(MarginNoteTheme.subtleInk)
                            .offset(x: max(2, min(totalW - 35, x - 12)), y: 1)
                    }
                }
            }

            // Bottom border of ruler
            Rectangle()
                .fill(Color.black.opacity(0.15))
                .frame(width: totalW, height: 0.5)
                .offset(y: rulerH - 0.5)
        }
    }

    @ViewBuilder
    private func filmstripBodyView(totalW: CGFloat, bodyH: CGFloat) -> some View {
        ZStack(alignment: .leading) {
            if isVideo && !filmstripThumbnails.isEmpty {
                HStack(spacing: 0) {
                    let itemW = totalW / CGFloat(filmstripThumbnails.count)
                    ForEach(filmstripThumbnails) { thumb in
                        thumbnailImage(thumb)
                            .resizable()
                            .aspectRatio(contentMode: .fill)
                            .frame(width: itemW, height: bodyH)
                            .clipped()
                    }
                }
                .frame(width: totalW, height: bodyH)
            } else if isVideo {
                // Placeholder segments while thumbnails load
                HStack(spacing: 2) {
                    let placeholderCount = max(4, Int(totalW / 60))
                    let segmentW = totalW / CGFloat(placeholderCount)
                    ForEach(0..<placeholderCount, id: \.self) { _ in
                        Rectangle()
                            .fill(Color(white: 0.22))
                            .frame(width: segmentW - 2, height: bodyH)
                    }
                }
                .frame(width: totalW, height: bodyH)
                .background(Color(white: 0.16))
            } else {
                // Stylized audio waveform pattern
                audioWaveformTrack(totalW: totalW, bodyH: bodyH)
            }
        }
        .frame(width: totalW, height: bodyH)
    }

    @ViewBuilder
    private func audioWaveformTrack(totalW: CGFloat, bodyH: CGFloat) -> some View {
        HStack(spacing: 2) {
            let barCount = max(10, Int(totalW / 4.0))
            ForEach(0..<barCount, id: \.self) { i in
                let factor = abs(sin(Double(i) * 0.25) * cos(Double(i) * 0.12))
                let h = max(4, bodyH * CGFloat(0.2 + factor * 0.65))
                RoundedRectangle(cornerRadius: 1)
                    .fill(Color(red: 0.12, green: 0.60, blue: 0.42).opacity(0.75))
                    .frame(width: 2, height: h)
            }
        }
        .frame(width: totalW, height: bodyH)
        .background(Color(white: 0.14))
    }

    @ViewBuilder
    private func noteRangesView(totalW: CGFloat, bodyH: CGFloat, rulerH: CGFloat) -> some View {
        ForEach(cards, id: \.id) { card in
            noteRange(card, width: totalW, height: bodyH, top: rulerH)
        }
    }

    @ViewBuilder
    private func noteRange(_ card: NoteCard, width totalW: CGFloat, height bodyH: CGFloat, top rulerH: CGFloat) -> some View {
        if let start = card.videoStartTime, start.isFinite, duration > 0 {
            let rawEnd = card.videoEndTime ?? (start + 5.0)
            let end = min(duration, max(start + 0.5, rawEnd))
            let x1 = (start / duration) * totalW
            let x2 = (end / duration) * totalW
            let boxW = max(8.0, x2 - x1)
            let isSelected = (card.id == selectedCardID)
            let colors = MarginNoteTheme.cardColors(for: card.colorIndex)

            ZStack(alignment: .topLeading) {
                // Translucent fill matching card accent
                Rectangle()
                    .fill(colors.accent.opacity(isSelected ? 0.38 : 0.22))
                    .frame(width: boxW, height: bodyH)

                // Outer perimeter outline (no horizontal line across center)
                RoundedRectangle(cornerRadius: 2)
                    .strokeBorder(colors.border, lineWidth: isSelected ? 2.0 : 1.5)
                    .frame(width: boxW, height: bodyH)

                // Left cap handle ([)
                RoundedRectangle(cornerRadius: 1.5)
                    .fill(colors.border)
                    .frame(width: isSelected ? 4.0 : 3.0, height: bodyH)
                    .offset(x: 0, y: 0)

                // Right cap handle (])
                RoundedRectangle(cornerRadius: 1.5)
                    .fill(colors.border)
                    .frame(width: isSelected ? 4.0 : 3.0, height: bodyH)
                    .offset(x: boxW - (isSelected ? 4.0 : 3.0), y: 0)
            }
            .frame(width: boxW, height: bodyH)
            .shadow(color: isSelected ? colors.border.opacity(0.5) : Color.clear, radius: 2)
            .hoverHint(rangeTitle(card, start: start, end: end))
            .offset(x: x1, y: rulerH)
        }
    }

    private func rangeTitle(_ card: NoteCard, start: Double, end: Double) -> String {
        let title = card.title.isEmpty ? "Media excerpt" : card.title
        return "\(title) (\(MediaDocumentHelper.formatDuration(start)) - \(MediaDocumentHelper.formatDuration(end)))"
    }

    @ViewBuilder
    private func activeMarkRangeView(inTime: Double, totalW: CGFloat, bodyH: CGFloat, rulerH: CGFloat) -> some View {
        let start = min(inTime, currentTime)
        let end = max(inTime, currentTime)
        let x1 = (start / duration) * totalW
        let x2 = (end / duration) * totalW
        let boxW = max(6.0, x2 - x1)

        ZStack(alignment: .topLeading) {
            Rectangle()
                .fill(Color.accentColor.opacity(0.30))
                .frame(width: boxW, height: bodyH)

            // Outer perimeter border
            RoundedRectangle(cornerRadius: 2)
                .strokeBorder(Color.accentColor, lineWidth: 2.0)
                .frame(width: boxW, height: bodyH)

            // Left cap handle
            RoundedRectangle(cornerRadius: 1.5)
                .fill(Color.accentColor)
                .frame(width: 3.5, height: bodyH)
                .offset(x: 0, y: 0)

            // Right cap handle
            RoundedRectangle(cornerRadius: 1.5)
                .fill(Color.accentColor)
                .frame(width: 3.5, height: bodyH)
                .offset(x: boxW - 3.5, y: 0)
        }
        .frame(width: boxW, height: bodyH)
        .offset(x: x1, y: rulerH)
    }

    @ViewBuilder
    private func playheadIndicator(x: CGFloat, totalH: CGFloat, rulerH: CGFloat) -> some View {
        let darkGrey = Color(white: 0.22)
        let markerW: CGFloat = 11.0
        let markerH: CGFloat = rulerH - 1.0 // 15pt
        let lineW: CGFloat = 1.5

        ZStack(alignment: .top) {
            // Vertical bar through filmstrip and ruler, precisely centered at x = 0
            Rectangle()
                .fill(darkGrey)
                .frame(width: lineW, height: totalH)
                .offset(x: -lineW / 2.0, y: 0)

            // Marker sign at ruler, precisely centered at x = 0
            Path { path in
                let halfW = markerW / 2.0
                path.move(to: CGPoint(x: -halfW, y: 0))
                path.addLine(to: CGPoint(x: halfW, y: 0))
                path.addLine(to: CGPoint(x: halfW, y: markerH - 4.0))
                path.addLine(to: CGPoint(x: 0, y: markerH))
                path.addLine(to: CGPoint(x: -halfW, y: markerH - 4.0))
                path.closeSubpath()
            }
            .fill(darkGrey)
            .shadow(color: .black.opacity(0.3), radius: 1, y: 0.5)
        }
        .frame(width: 0, height: totalH)
        .offset(x: x, y: 0)
        .allowsHitTesting(false)
    }

    private func rulerTickInterval(duration: Double, width: CGFloat) -> Double {
        guard duration > 0, width > 0 else { return 10 }
        let targetCount = max(4, Int(width / 75.0))
        let raw = duration / Double(targetCount)
        let niceIntervals: [Double] = [1, 2, 5, 10, 15, 30, 60, 120, 300, 600, 1200, 1800, 3600]
        return niceIntervals.first(where: { $0 >= raw }) ?? (ceil(raw / 3600) * 3600)
    }


    private func thumbnailImage(_ thumbnail: FilmstripThumbnail) -> Image {
        #if os(macOS)
        Image(nsImage: thumbnail.image)
        #else
        Image(uiImage: thumbnail.image)
        #endif
    }

    static func thumbnails(url: URL, duration: Double) async -> [FilmstripThumbnail] {
        let generator = AVAssetImageGenerator(asset: AVURLAsset(url: url))
        generator.appliesPreferredTrackTransform = true
        generator.maximumSize = CGSize(width: 160, height: 90)
        // Keep short clips from repeating a distant keyframe across the strip.
        let tolerance = CMTime(seconds: min(2, duration / 32), preferredTimescale: 600)
        generator.requestedTimeToleranceBefore = tolerance
        generator.requestedTimeToleranceAfter = tolerance
        var frames: [FilmstripThumbnail] = []
        for index in 0..<16 {
            if Task.isCancelled { break }
            let time = Double(index) * duration / 16
            guard let frame = try? await generator.image(at: CMTime(seconds: time, preferredTimescale: 600)) else { continue }
            #if os(macOS)
            let image = NSImage(cgImage: frame.image, size: CGSize(width: 160, height: 90))
            #else
            let image = UIImage(cgImage: frame.image)
            #endif
            frames.append(FilmstripThumbnail(id: index, time: frame.actualTime.seconds, image: image))
        }
        return frames
    }
}
