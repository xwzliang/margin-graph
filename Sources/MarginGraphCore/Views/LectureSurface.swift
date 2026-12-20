import AVFoundation
import SwiftUI
import UniformTypeIdentifiers

/// The player belongs to the reader, even when the transcript takes over
/// the available space in a very short split.
struct LectureSurface<Picture: View, Timeline: View>: View {
    let session: LectureSession
    let player: AVPlayer?
    let url: URL
    let storage: URL?
    let hash: String
    let time: Double
    let duration: Double
    let playing: Bool
    let seek: (Double) -> Void
    let toggle: () -> Void
    let excerpt: (MediaExcerpt) -> Void
    @ViewBuilder var picture: () -> Picture
    @ViewBuilder var timeline: () -> Timeline

    @State private var transcript: LectureTranscript?
    @State private var error: String?
    @State private var picking = false
    @State private var attachment: URL?
    @State private var loadID = UUID()
    @State private var query = ""
    @FocusState private var searching: Bool

    var body: some View {
        GeometryReader { geo in
            let wide = geo.size.width >= 680
            let full = session.showing && geo.size.height < (wide ? 388 : 490)
            let layout = wide ? AnyLayout(HStackLayout(spacing: 0)) : AnyLayout(VStackLayout(spacing: 0))
            VStack(spacing: 0) {
                layout {
                    if !full {
                        picture()
                            .frame(maxWidth: .infinity, maxHeight: .infinity)
                            .overlay(alignment: .topTrailing) { controls.padding(4) }
                    }
                    if session.showing {
                        pane
                            .frame(width: wide && !full ? min(390, geo.size.width * 0.44) : nil,
                                   height: !wide && !full ? min(350, geo.size.height * 0.4) : nil)
                    }
                }
                if !full { timeline() }
            }.frame(width: geo.size.width, height: geo.size.height).clipped()
        }
        .background {
            if !searching, !picking, duration > 0 {
                LectureKeys { offset in
                    if offset == 0 { toggle() }
                    else if let now = player?.currentTime().seconds, now.isFinite {
                        seek(min(duration, max(0, now + offset)))
                    }
                }.allowsHitTesting(false).accessibilityHidden(true)
            }
        }
        .tooltipContainer()
        .onDisappear { session.clear() }
        .task(id: loadID) {
            let chosen = attachment
            let job = Task.detached(priority: .userInitiated) { [url, storage, hash] in
                try LectureTranscript.load(media: url, storage: storage, hash: hash, chosen: chosen)
            }
            do {
                let result = try await withTaskCancellationHandler { try await job.value } onCancel: { job.cancel() }
                try Task.checkCancellation()
                transcript = result
                error = nil
                query = ""
            } catch {
                if !Task.isCancelled { self.error = error.localizedDescription }
            }
        }
        .fileImporter(isPresented: $picking, allowedContentTypes: ["srt", "vtt"].compactMap { UTType(filenameExtension: $0) }) { result in
            do { attachment = try result.get(); loadID = UUID() }
            catch { self.error = error.localizedDescription }
        }
    }

    private var controls: some View {
        HStack(spacing: 0) {
            Button {
                session.markStart(time, duration: duration)
            } label: {
                Text("A").frame(width: size, height: size).contentShape(Rectangle())
            }.accessibilityLabel("Set loop start A").disabled(time + 0.25 > duration)
                .foregroundStyle(session.loop.a == nil ? Color.white : Color.mint)
            Button {
                guard let player else { return }
                seek(time) // disarm an active card boundary or pending passage
                session.repeatSegment(player, to: time, duration: duration)
            } label: {
                Text("B").frame(width: size, height: size).contentShape(Rectangle())
            }.accessibilityLabel("Set loop end B").disabled(session.loop.b != nil || time < (session.loop.a ?? .infinity) + 0.25)
                .foregroundStyle(session.loop.b == nil ? Color.white : Color.mint)
            if session.loop.a != nil {
                icon("Clear loop", "xmark.circle") { session.clear() }
            }
            if !session.showing {
                icon("Transcript", "captions.bubble") { session.showing = true }
            }
        }
        .buttonStyle(.plain).font(.system(size: 14, weight: .semibold))
        .foregroundStyle(.white).background(.black.opacity(0.72), in: RoundedRectangle(cornerRadius: 10))
    }

    #if os(macOS)
    private let size: CGFloat = 32
    #else
    private let size: CGFloat = 44
    #endif

    private func icon(_ name: String, _ symbol: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol).frame(width: size, height: size).contentShape(Rectangle())
        }.buttonStyle(.plain).appTooltip(name)
    }

    private var pane: some View {
        VStack(spacing: 0) {
            HStack(spacing: 2) {
                icon(playing ? "Pause lecture" : "Play lecture", playing ? "pause.fill" : "play.fill", action: toggle)
                TextField("Search transcript", text: $query)
                    .font(.callout).textFieldStyle(.roundedBorder).focused($searching)
                icon("Attach transcript", "paperclip") { picking = true }
                icon("Close transcript", "xmark") { searching = false; session.showing = false }
            }.padding(.horizontal, 5).padding(.vertical, 3)
            Divider()
            if let error { Text(error).font(.callout).foregroundStyle(.red).padding(6) }
            if let transcript {
                TranscriptRows(transcript: transcript, query: query, active: transcript.current(at: time)?.id, duration: duration,
                               seek: { searching = false; seek($0) }, excerpt: excerpt)
                    .id(loadID)
            } else {
                VStack(spacing: 8) {
                    Text("No transcript found").font(.headline)
                    Text("Attach an SRT or WebVTT file, or place one beside the recording with the same name.")
                        .font(.callout).foregroundStyle(.secondary)
                }.multilineTextAlignment(.center).padding(12).frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }.background(MarginNoteTheme.shelfBackground)
    }
}

private struct TranscriptRows: View {
    let transcript: LectureTranscript
    let query: String
    let active: Int?
    let duration: Double
    let seek: (Double) -> Void
    let excerpt: (MediaExcerpt) -> Void
    @State private var matches = [LectureTranscript.Cue]()

    var body: some View {
        ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(spacing: 0) {
                    if !query.isEmpty && matches.isEmpty { Text("No matches").foregroundStyle(.secondary).padding() }
                    ForEach(query.isEmpty ? transcript.cues : matches) { cue in
                        row(cue).id(cue.id)
                    }
                }
            }
            .onChange(of: active, initial: true) { _, id in
                if query.isEmpty, let id { proxy.scrollTo(id, anchor: .center) }
            }
            .task(id: query) {
                if query.isEmpty {
                    matches = []
                    if let active { proxy.scrollTo(active, anchor: .center) }
                } else {
                    try? await Task.sleep(for: .milliseconds(120))
                    guard !Task.isCancelled else { return }
                    let job = Task.detached(priority: .userInitiated) { [transcript, query] in
                        transcript.cues.filter { !Task.isCancelled && $0.text.localizedStandardContains(query) }
                    }
                    let rows = await withTaskCancellationHandler { await job.value } onCancel: { job.cancel() }
                    if !Task.isCancelled {
                        matches = rows
                        if let first = rows.first { proxy.scrollTo(first.id, anchor: .top) }
                    }
                }
            }
        }
    }

    private func row(_ cue: LectureTranscript.Cue) -> some View {
        let current = active == cue.id
        let clock = MediaDocumentHelper.formatDuration(cue.start)
        let selection = cue.excerpt(duration: duration)
        return HStack(alignment: .top, spacing: 0) {
            Button { seek(cue.start) } label: {
                VStack(alignment: .leading, spacing: 4) {
                    Text(clock).font(.caption.monospacedDigit()).foregroundStyle(.secondary)
                    Text(cue.text).font(.callout).multilineTextAlignment(.leading).fixedSize(horizontal: false, vertical: true)
                }
                .padding(10).frame(maxWidth: .infinity, minHeight: 44, alignment: .leading).contentShape(Rectangle())
            }.buttonStyle(.plain).accessibilityLabel("\(clock) \(cue.text)")
                .accessibilityAddTraits(current ? .isSelected : []).disabled(selection == nil)
            Button { if let selection { excerpt(selection) } } label: {
                Image(systemName: "scissors").frame(width: 44, height: 44).contentShape(Rectangle())
            }.buttonStyle(.plain).appTooltip("Excerpt Transcript to MindMap Card")
                .accessibilityIdentifier("transcript.excerpt.\(cue.id)").disabled(selection == nil)
        }
        .background(current ? MarginNoteTheme.sidebarActiveIndicator.opacity(0.18) : .clear)
        .overlay(alignment: .bottom) { Divider() }
    }
}

#if os(macOS)
private struct LectureKeys: NSViewRepresentable {
    let action: (Double) -> Void
    func makeNSView(context: Context) -> Host { Host() }
    func updateNSView(_ view: Host, context: Context) { view.action = action }

    final class Host: NSView {
        var action: ((Double) -> Void)?
        private var monitor: Any?
        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            if let monitor { NSEvent.removeMonitor(monitor); self.monitor = nil }
            guard window != nil else { return }
            monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
                guard let self, let window = self.window, event.window === window, window.isKeyWindow,
                      window.attachedSheet == nil, !(window.firstResponder is NSText),
                      event.modifierFlags.intersection([.command, .option, .control]).isEmpty else { return event }
                let step = event.modifierFlags.contains(.shift) ? 15.0 : 5.0
                switch event.keyCode {
                case 123: self.action?(-step)
                case 124: self.action?(step)
                default:
                    switch event.charactersIgnoringModifiers?.lowercased() {
                    case "j": self.action?(-5)
                    case "k": if !event.isARepeat { self.action?(0) }
                    case "l": self.action?(5)
                    default: return event
                    }
                }
                return nil
            }
        }
    }
}
#endif
