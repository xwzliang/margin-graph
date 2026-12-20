import SwiftUI
import AVKit
import AVFoundation

public struct MediaPlaybackContainerView: View {
    public var document: Document
    @ObservedObject private var history: PDFReaderHistory
    private let savePosition: (Document, Int, Int) -> Void
    public var cards: [NoteCard]
    public var selectedCardID: UUID?
    public var studyDocuments: [Document]
    public var mediaStorage: MediaStorage?
    public var onSwitchDocument: ((Document) -> Void)?
    public var onCloseDocument: ((Document) -> Void)?
    public var onAddDocument: (() -> Void)?
    public var onManageDocuments: (() -> Void)?
    public var onCreateVideoCard: ((_ startTime: Double, _ endTime: Double, _ title: String) -> Void)?
    public var onSaveExcerpt: ((MediaExcerpt) -> Void)?
    public var onSelectCard: ((UUID) -> Void)?
    public var onOpenBibliography: (() -> Void)?
    public var showsHeader: Bool
    private let navigation: ReaderNavigation?

    @StateObject private var coordinator = MediaPlaybackCoordinator()
    @State private var lecture = LectureSession()
    @State private var showingDocuments = false
    @State private var markInTime: Double? = nil

    private var player: AVPlayer? { coordinator.player }
    private var isPlaying: Bool { coordinator.isPlaying }
    private var currentTime: Double { coordinator.currentTime }
    private var duration: Double { coordinator.duration }
    private var playbackRate: Float { coordinator.playbackRate }

    public init(
        document: Document,
        history: PDFReaderHistory? = nil,
        savePosition: @escaping (Document, Int, Int) -> Void = { _, _, _ in },
        cards: [NoteCard] = [],
        selectedCardID: UUID? = nil,
        studyDocuments: [Document] = [],
        mediaStorage: MediaStorage? = nil,
        showsHeader: Bool = true,
        navigation: ReaderNavigation? = nil,
        onSwitchDocument: ((Document) -> Void)? = nil,
        onCloseDocument: ((Document) -> Void)? = nil,
        onAddDocument: (() -> Void)? = nil,
        onManageDocuments: (() -> Void)? = nil,
        onCreateVideoCard: ((_ startTime: Double, _ endTime: Double, _ title: String) -> Void)? = nil,
        onSaveExcerpt: ((MediaExcerpt) -> Void)? = nil,
        onSelectCard: ((UUID) -> Void)? = nil,
        onOpenBibliography: (() -> Void)? = nil
    ) {
        self.document = document
        self.history = history ?? PDFReaderHistory()
        self.savePosition = savePosition
        self.cards = cards
        self.selectedCardID = selectedCardID
        self.studyDocuments = studyDocuments
        self.mediaStorage = mediaStorage
        self.showsHeader = showsHeader
        self.navigation = navigation
        self.onSwitchDocument = onSwitchDocument
        self.onCloseDocument = onCloseDocument
        self.onAddDocument = onAddDocument
        self.onManageDocuments = onManageDocuments
        self.onCreateVideoCard = onCreateVideoCard
        self.onSaveExcerpt = onSaveExcerpt
        self.onSelectCard = onSelectCard
        self.onOpenBibliography = onOpenBibliography
    }

    private var isVideo: Bool {
        document.documentType == "video" || MediaDocumentHelper.documentType(for: URL(fileURLWithPath: document.filePath)) == "video"
    }

    public var body: some View {
        VStack(spacing: 0) {
            // 1. Header Bar (optional when embedded under tab bar)
            if showsHeader {
                headerBar
            }

            // 2. Document Tab Bar
            if !studyDocuments.isEmpty {
                DocumentTabBarView(
                    documents: studyDocuments,
                    activeDocument: document,
                    onSelectDocument: { doc in
                        onSwitchDocument?(doc)
                    },
                    onCloseDocument: { doc in
                        onCloseDocument?(doc)
                    },
                    onAddDocument: {
                        onAddDocument?()
                    },
                    onManageDocuments: {
                        onManageDocuments?()
                    }
                )
                .showingProgress(position: ReadingProgress.seconds(currentTime), total: ReadingProgress.seconds(duration))
            }

            LectureSurface(session: lecture, player: player, url: URL(fileURLWithPath: document.filePath),
                           storage: mediaStorage?.directoryURL, hash: document.md5, time: currentTime, duration: duration,
                           playing: isPlaying, seek: seek, toggle: togglePlayPause, excerpt: saveExcerpt) {
                playbackCanvas
            } timeline: { controlsBar }
            .id(document.filePath)
        }
        .background(MarginNoteTheme.control)
        .documentChooser()
        .onAppear {
            setupPlayer()
            if let selectedCardID {
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.15) {
                    handleCardSelected(selectedCardID)
                }
            }
        }
        .onChange(of: duration) { _, _ in saveTime() }
        .onChange(of: ReadingProgress.seconds(currentTime)) { _, seconds in
            history.updateMedia(document.md5, seconds: seconds)
            if seconds % 5 == 0 || !isPlaying { saveTime() }
        }
        .onDisappear {
            saveTime()
            teardownPlayer()
        }
        .onChange(of: document.filePath) { _, _ in
            markInTime = nil
            teardownPlayer()
            setupPlayer()
            if let selectedCardID {
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.15) {
                    handleCardSelected(selectedCardID)
                }
            }
        }
        .onChange(of: selectedCardID) { _, cardID in
            handleCardSelected(cardID)
        }
    }

    private var playbackCanvas: some View {
        ZStack {
            Color.black

            if isVideo {
                if let player {
                    NativeVideoPlayerView(
                        player: player,
                        onTogglePlayPause: {
                            togglePlayPause()
                        }
                    )
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                } else {
                    loadingPlaceholder
                }
            } else {
                audioPlayerView
                    .contentShape(Rectangle())
                    .onTapGesture {
                        togglePlayPause()
                    }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)

        .overlay(alignment: .bottomLeading) {
            if history.trail.canGoBack || history.trail.canGoForward {
                PDFHistoryControls(trail: history.trail, step: history.step)
                    .padding(18)
            }
        }
    }

    // MARK: - Header Bar

    private var headerBar: some View {
        HStack(spacing: 8) {
            navigation
            Button { showingDocuments = true } label: {
                MediaDocumentLabel(document: document)
            }
            .buttonStyle(.plain)
            .frame(maxWidth: MediaDocumentLabel.maximumWidth, alignment: .leading)
            .anchorPreference(key: DocumentChooser.self, value: .bounds) { anchor in
                guard showingDocuments else { return nil }
                return DocumentChooser.Request(anchor: anchor, documents: studyDocuments, active: document,
                                               select: { onSwitchDocument?($0) }, dismiss: { showingDocuments = false },
                                               manage: onManageDocuments)
            }

            Spacer()

            if let onOpenBibliography {
                DocumentBibliographyButton(action: onOpenBibliography)
            }

            // Quick 30s Excerpt Button
            Button {
                quickExcerpt()
            } label: {
                QuickMediaExcerptLabel()
            }
            .buttonStyle(.plain)
        }
        .padding(.horizontal, 12)
        .frame(height: MarginNoteTheme.topToolbarHeight)
        .background(MarginNoteTheme.shelfBackground)
        .overlay(
            Rectangle()
                .frame(height: 0.5)
                .foregroundStyle(MarginNoteTheme.separatorColor),
            alignment: .bottom
        )
        .tooltipContainer()
        .zIndex(1)
    }

    // MARK: - Audio Player View

    private var audioPlayerView: some View {
        MediaAudioArtwork(title: document.title, time: currentTime, duration: duration)
    }

    private var loadingPlaceholder: some View {
        VStack(spacing: 12) {
            ProgressView()
                .progressViewStyle(.circular)
                .controlSize(.regular)
            Text("Loading media…")
                .font(.system(size: 12))
                .foregroundStyle(.white.opacity(0.7))
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    // MARK: - Controls Bar

    private var controlsBar: some View {
        MediaTimeline(url: URL(fileURLWithPath: document.filePath), isVideo: isVideo,
                      cards: cards.filter { card in
                          card.videoStartTime != nil && card.bookMD5.map { Database.bookHashesMatch($0, document.md5) } == true
                      }, selectedCardID: selectedCardID,
                      currentTime: currentTime, duration: duration, isPlaying: isPlaying, playbackRate: playbackRate,
                      loop: lecture.loop, markInTime: $markInTime, seek: seek,
                      togglePlayPause: togglePlayPause, setRate: coordinator.setRate, save: saveExcerpt, select: { id in
                          onSelectCard?(id)
                          handleCardSelected(id)
                      }, scrubbingChanged: { coordinator.isScrubbing = $0 })
    }

    // MARK: - Player Management

    private func setupPlayer() {
        coordinator.setup(filePath: document.filePath, resume: Double(document.lastPageIndex))
    }

    private func seek(_ time: Double) {
        lecture.willSeek(to: time)
        coordinator.stopAtTime = nil
        coordinator.seek(to: time)
    }

    private func saveExcerpt(_ range: MediaExcerpt) {
        lecture.clear()
        if let onSaveExcerpt { onSaveExcerpt(range) }
        else { onCreateVideoCard?(range.start, range.end, range.quote) }
    }

    private func saveTime() {
        guard duration > 0, !coordinator.isScrubbing else { return }
        savePosition(document, ReadingProgress.seconds(currentTime), ReadingProgress.seconds(duration))
    }

    private func teardownPlayer() {
        coordinator.teardown()
    }

    private func togglePlayPause() {
        coordinator.togglePlayPause()
    }

    private func quickExcerpt() {
        guard let range = MediaExcerpt.nextThirtySeconds(at: currentTime, duration: duration) else { return }
        saveExcerpt(range)
    }

    private func handleCardSelected(_ cardID: UUID?) {
        guard let cardID,
              let card = cards.first(where: { $0.id == cardID }),
              let start = card.videoStartTime else { return }
        let end = card.videoEndTime ?? (start + 5.0)
        lecture.clear()
        coordinator.seek(to: start)
        coordinator.play(until: end)
    }
}

// MARK: - Media Playback Coordinator

@MainActor
public final class MediaPlaybackCoordinator: ObservableObject {
    @Published public var player: AVPlayer?
    @Published public var isPlaying: Bool = false
    @Published public var currentTime: Double = 0
    @Published public var duration: Double = 0
    @Published public var playbackRate: Float = 1.0
    @Published public var stopAtTime: Double? = nil
    public var isScrubbing = false {
        didSet {
            if isScrubbing && !oldValue { pause() }
        }
    }

    private var loading: Task<Void, Never>?
    private var timeObserverToken: Any?
    private var endObserverToken: Any?
    private var lastToggleTimestamp: TimeInterval = 0

    public init() {}

    public func setup(filePath: String, resume: Double = 0) {
        teardown()
        guard FileManager.default.fileExists(atPath: filePath) else { return }
        let url = URL(fileURLWithPath: filePath)
        let playerItem = AVPlayerItem(url: url)
        let newPlayer = AVPlayer(playerItem: playerItem)
        newPlayer.actionAtItemEnd = .pause
        newPlayer.rate = 0.0
        self.player = newPlayer
        self.currentTime = 0
        self.isPlaying = false
        self.stopAtTime = nil
        self.duration = 0
        newPlayer.defaultRate = playbackRate
        loading = Task { [weak self, weak newPlayer] in
            let seconds = await MediaDocumentHelper.mediaDuration(url: url)
            guard let self, let newPlayer, !Task.isCancelled, self.player === newPlayer else { return }
            self.duration = seconds
            if resume > 0, resume < seconds, self.currentTime == 0, self.stopAtTime == nil, newPlayer.rate == 0 {
                self.seek(to: resume)
            }
        }

        // Observe end of media playback so pause button automatically becomes play button
        endObserverToken = NotificationCenter.default.addObserver(
            forName: .AVPlayerItemDidPlayToEndTime,
            object: playerItem,
            queue: .main
        ) { [weak self, weak newPlayer] _ in
            DispatchQueue.main.async {
                guard let self, let newPlayer, self.player === newPlayer, newPlayer.rate == 0 else { return }
                self.isPlaying = false
                self.stopAtTime = nil
                self.player?.pause()
            }
        }

        // 50ms interval for precise playback observation and range stopping
        let interval = CMTime(seconds: 0.05, preferredTimescale: 600)
        timeObserverToken = newPlayer.addPeriodicTimeObserver(forInterval: interval, queue: .main) { [weak self, weak newPlayer] _ in
            DispatchQueue.main.async {
                guard let self, let newPlayer, self.player === newPlayer, !self.isScrubbing else { return }
                // A queued tick may predate the final seek or a player change.
                let sec = newPlayer.currentTime().seconds
                if sec.isFinite && !sec.isNaN {
                    self.currentTime = sec

                    // Check if reached end boundary of card excerpt
                    if let stop = self.stopAtTime, sec >= stop {
                        self.stopAtTime = nil
                        self.pause()
                        self.seek(to: stop)
                        return
                    }

                    if self.duration > 0 && sec >= self.duration - 0.15 {
                        self.isPlaying = false
                    } else {
                        self.isPlaying = newPlayer.timeControlStatus == .playing
                    }
                }
            }
        }
    }

    public func teardown() {
        loading?.cancel()
        loading = nil
        if let token = endObserverToken {
            NotificationCenter.default.removeObserver(token)
            endObserverToken = nil
        }
        if let token = timeObserverToken {
            player?.removeTimeObserver(token)
            timeObserverToken = nil
        }
        player?.pause()
        player = nil
        isScrubbing = false
        isPlaying = false
        stopAtTime = nil
    }

    public func play() {
        guard let player else { return }
        // When at or near the end, replay starting from the beginning
        if duration > 0 && currentTime >= max(0, duration - 0.25) {
            seek(to: 0)
        }
        player.defaultRate = playbackRate
        player.play()
        isPlaying = true
    }

    public func play(until endTime: Double?) {
        self.stopAtTime = endTime
        play()
    }

    public func pause() {
        player?.pause()
        isPlaying = false
        stopAtTime = nil
    }

    public func togglePlayPause() {
        let now = Date().timeIntervalSinceReferenceDate
        // 300ms debounce protects against mouse bounce or duplicate event delivery
        guard now - lastToggleTimestamp > 0.3 else { return }
        lastToggleTimestamp = now

        guard player != nil else { return }
        stopAtTime = nil
        if isPlaying {
            pause()
        } else {
            play()
        }
    }

    public func seek(to seconds: Double) {
        currentTime = seconds
        let cmTime = CMTime(seconds: seconds, preferredTimescale: 600)
        player?.seek(to: cmTime, toleranceBefore: .zero, toleranceAfter: .zero)
    }

    public func setRate(_ rate: Float) {
        playbackRate = rate
        player?.defaultRate = rate
        if isPlaying {
            player?.rate = rate
        }
    }
}

// MARK: - Native Video Player View (AppKit AVPlayerView)

#if canImport(AppKit)
public struct NativeVideoPlayerView: NSViewRepresentable {
    public var player: AVPlayer?
    public var showsControls: Bool = false
    public var onTogglePlayPause: (() -> Void)?

    public init(player: AVPlayer?, showsControls: Bool = false, onTogglePlayPause: (() -> Void)? = nil) {
        self.player = player
        self.showsControls = showsControls
        self.onTogglePlayPause = onTogglePlayPause
    }

    public func makeNSView(context: Context) -> CustomAVPlayerView {
        let view = CustomAVPlayerView()
        view.player = player
        view.controlsStyle = showsControls ? .inline : .none
        view.showsFullScreenToggleButton = false
        view.videoGravity = .resizeAspect
        view.onTogglePlayPause = onTogglePlayPause
        return view
    }

    public func updateNSView(_ nsView: CustomAVPlayerView, context: Context) {
        if nsView.player !== player {
            nsView.player = player
        }
        nsView.onTogglePlayPause = onTogglePlayPause
        let targetStyle: AVPlayerViewControlsStyle = showsControls ? .inline : .none
        if nsView.controlsStyle != targetStyle {
            nsView.controlsStyle = targetStyle
        }
    }
}

public final class CustomAVPlayerView: AVPlayerView {
    public var onTogglePlayPause: (() -> Void)?
    private var clickRecognizer: NSClickGestureRecognizer?

    public override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        setupClickHandling()
    }

    public required init?(coder: NSCoder) {
        super.init(coder: coder)
        setupClickHandling()
    }

    private func setupClickHandling() {
        let click = NSClickGestureRecognizer(target: self, action: #selector(handlePlayerClick(_:)))
        click.numberOfClicksRequired = 1
        click.delaysPrimaryMouseButtonEvents = false
        addGestureRecognizer(click)
        self.clickRecognizer = click
    }

    @objc private func handlePlayerClick(_ sender: NSClickGestureRecognizer) {
        onTogglePlayPause?()
    }

    public override func hitTest(_ point: NSPoint) -> NSView? {
        // Intercept hits on internal AVPlayerView subviews and return self
        // so gesture recognizers reliably fire on CustomAVPlayerView.
        guard super.hitTest(point) != nil else { return nil }
        return self
    }

    public override var acceptsFirstResponder: Bool { true }

    public override func keyDown(with event: NSEvent) {
        if event.keyCode == 49 { // Spacebar
            onTogglePlayPause?()
        } else {
            super.keyDown(with: event)
        }
    }
}
#endif
