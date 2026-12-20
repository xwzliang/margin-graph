import SwiftUI

public struct MediaExcerpt: Sendable {
    public let start: Double
    public let end: Double
    public let quote: String

    public init?(start: Double, end: Double, quote: String = "") {
        guard start.isFinite, end.isFinite, start >= 0, end > start else { return nil }
        self.start = start
        self.end = end
        self.quote = quote
    }

    static func nextThirtySeconds(at time: Double, duration: Double) -> Self? {
        guard time.isFinite, duration.isFinite else { return nil }
        let start = max(0, time)
        return Self(start: start, end: min(start + 30, duration))
    }

    static func marked(from first: Double, to last: Double, duration: Double) -> Self? {
        guard first.isFinite, last.isFinite, duration.isFinite, duration > 0 else { return nil }
        let start = max(0, min(first, last))
        let end = max(first, last)
        return Self(start: start, end: min(duration, end - start < 0.5 ? start + 2 : end))
    }

    public func card(for document: Document, topic: UUID, title: String = "",
              after cards: [NoteCard], poster: String?) -> NoteCard {
        let previous = cards.last?.mindPos ?? CGPoint(x: 100, y: 100)
        let height = cards.last.map { TreeLayout.estimatedCardHeight(for: $0, width: 220) } ?? 100
        var card = NoteCard(topicId: topic, bookMD5: document.md5, title: title,
                        mindPos: CGPoint(x: previous.x, y: previous.y + height + 56),
                        startPage: 0, endPage: 0, colorIndex: cards.count % 6, highlightPicHash: poster,
                        mediaType: document.documentType == "audio" ? "audio" : "video",
                        videoStartTime: start, videoEndTime: end)
        card.highlightText = quote
        return card
    }
}

struct MediaDocumentLabel: View {
    static let maximumWidth: CGFloat = 320
    let document: Document

    var body: some View {
        HStack(spacing: 5) {
            let format = DocumentFormatStyle(document.documentType.isEmpty
                ? MediaDocumentHelper.documentType(for: URL(fileURLWithPath: document.filePath)) : document.documentType)
            Image(systemName: format.symbol).font(.system(size: 11)).foregroundStyle(format.iconColor)
            Text(document.title).font(.system(size: 12.5, weight: .semibold)).lineLimit(1)
            #if os(iOS)
            Spacer(minLength: 0)
            #endif
            Image(systemName: "chevron.down").font(.system(size: 8, weight: .semibold)).foregroundStyle(.secondary)
        }
        .padding(.horizontal, 6).padding(.vertical, 4)
        #if os(macOS)
        .background(Color.secondary.opacity(0.08), in: RoundedRectangle(cornerRadius: 4))
        #endif
    }
}

struct QuickMediaExcerptLabel: View {
    var compact = false

    var body: some View {
        HStack(spacing: 4) {
            Image(systemName: "scissors").font(.system(size: 10))
            Text(compact ? "30s" : "Excerpt 30s").font(.system(size: 11, weight: .medium))
        }
        .fixedSize().padding(.horizontal, 7).padding(.vertical, 4)
        .background(Color.accentColor.opacity(0.12), in: RoundedRectangle(cornerRadius: 4))
        .foregroundStyle(Color.accentColor)
    }
}

struct MediaAudioArtwork: View {
    let title: String
    let time: Double
    let duration: Double

    var body: some View {
        // Artwork can shrink in a short pane without pushing the timeline
        // offscreen. The document tab and timeline also show title and time.
        GeometryReader { space in
            let diameter = min(140, space.size.height - 72)
            VStack(spacing: diameter < 140 ? 8 : 20) {
                if diameter >= 32 { disc(diameter) }
                if space.size.height >= 44 { caption }
            }
            .frame(width: space.size.width, height: space.size.height)
        }
        .clipped()
    }

    private func disc(_ diameter: CGFloat) -> some View {
        ZStack {
            Circle()
                .fill(LinearGradient(
                    colors: [Color(red: 0.12, green: 0.60, blue: 0.42), Color(red: 0.08, green: 0.40, blue: 0.28)],
                    startPoint: .topLeading,
                    endPoint: .bottomTrailing
                ))
                .frame(width: diameter, height: diameter)
                .shadow(color: .black.opacity(0.3), radius: 10, y: 5)

            Image(systemName: "waveform")
                .font(.system(size: diameter * 54 / 140, weight: .light))
                .foregroundStyle(.white)
        }
    }

    private var caption: some View {
        VStack(spacing: 4) {
            Text(title)
                .font(.system(size: 16, weight: .semibold))
                .foregroundStyle(.white)
                .multilineTextAlignment(.center)
                .padding(.horizontal, 24)

            Text(MediaDocumentHelper.formatDuration(time) + " / " + MediaDocumentHelper.formatDuration(duration))
                .font(.system(size: 12, weight: .medium, design: .monospaced))
                .foregroundStyle(.white.opacity(0.7))
                .fixedSize()
        }
    }
}
