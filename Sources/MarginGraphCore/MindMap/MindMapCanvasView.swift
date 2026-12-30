import SwiftUI
import CoreGraphics

public struct MindMapCanvasView: View {
    public var cards: [NoteCard]
    public var links: [CardLink]
    public var selectedCardID: UUID?
    public var activeToolbarOwner: ToolbarOwner
    public var mediaStorage: MediaStorage?
    public var topics: [Topic]
    public var selectedTopic: Topic?
    public var onSelectTopic: ((Topic) -> Void)?
    public var onNewTopic: (() -> Void)?
    public var onSelect: (NoteCard?) -> Void
    public var onDropBranch: ((UUID, MapDrop, UUID?, [UUID: CGRect]) -> Void)?
    public var onToggleFold: (UUID, Bool) -> Void
    public var onChangeColor: ((UUID, Int) -> Void)?
    public var onDeleteCard: ((UUID) -> Void)?
    public var onEditCard: ((NoteCard) -> Void)?
    public var onNewSibling: ((UUID) -> Void)?
    public var onNewChild: ((UUID) -> Void)?
    public var onNewNote: ((CGPoint) -> Void)?
    public var onUpdateTitle: ((UUID, String) -> Void)?
    public var onOpenNoteLink: ((URL) -> Void)?
    public var onSaveNoteLinks: ((NoteCard) -> Void)?
    public var onAddToDeck: ((NoteCard) -> Void)?
    public var initialPanOffset: CGPoint?
    public var initialZoomScale: CGFloat?
    public var onViewportChanged: ((CGPoint, CGFloat) -> Void)?
    @Binding public var editingCardTitleID: UUID?
    public var searchQuery: String
    public var searchScope: MindMapSearchScope
    public var currentSearchMatchID: UUID?
    public var isSearchActive: Bool
    private let expandedOnMap: Set<UUID>
    #if DEBUG
    private var debugPanController: MindMapDebugPanController?
    #endif

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var linkEditorCard: NoteCard?
    @State private var viewport = CanvasViewport()
    @State private var panStart: CGPoint?
    @State private var zoomStart: CGFloat?
    @State private var layerCards: [NoteCard] = []
    @State private var visibleCards: [NoteCard] = []
    @State private var layerAnchors: [NoteCard] = []
    @State private var cardIndex: [UUID: NoteCard] = [:]
    @State private var parentIDs = Set<UUID>()
    @State private var branchGeometry: [MindMapBranchGeometry] = []
    @State private var contentBounds: CGRect = .null
    @State private var cachedReferences: [CardLink] = []
    @State private var cachedTextLinks: [CardLink] = []
    @State private var referenceGeometry: [UUID: ReferenceLinkGeometry.Geometry] = [:]
    @State private var dragTargets: MindMapDragTargets?
    @State private var lastDropTargetCheck: TimeInterval = 0
    @State private var dragLocations: [UUID: CGPoint] = [:]
    @State private var previousFrames: [UUID: CGRect] = [:]
    @State private var previousPanOffset: CGPoint?
    @State private var layoutProgress: CGFloat = 1.0
    @State private var layoutAnimationID: Int = 0
    @State private var pendingFolds: [UUID: Bool] = [:]
    @State private var pendingDrop: UUID?
    @State private var presentation = MapPresentation()
    @State private var coastTarget: CanvasViewport?
    private let batchDatabase: Database?
    private let onBatch: (MapBatchChange) -> Void
    @State private var selecting = false
    @State private var selectionSeed: Set<UUID> = []
    @State private var branchID: UUID?
    @State private var branchFolds: Set<UUID> = []
    @State private var trail: [NoteCard] = []
    @State private var savedViewport: CanvasViewport?
    @State private var isHoveringScrollbars = false
    @State private var showMiniMap = true
    @State private var selectedMapLayerID: UUID?
    @State private var showingMapLayers = false
    @State private var draggingCardID: UUID? = nil
    @State private var hoverDrop: MapDrop?
    private var hoverTargetCardID: UUID? {
        if case .child(let id) = hoverDrop { return id }
        return nil
    }
    @State private var layoutResult: TreeLayoutResult
    @State private var hasInitialFitted = false
    @State private var preparedTopicID: UUID?
    private struct MenuTarget {
        let point: CGPoint
        let cardID: UUID?
    }
    @State private var menuTarget: MenuTarget?
    @State private var viewportDebounceWorkItem: DispatchWorkItem? = nil
    @Binding public var cardIDToCenter: UUID?

    public init(
        cards: [NoteCard],
        links: [CardLink] = [],
        batchDatabase: Database? = nil,
        onBatch: @escaping (MapBatchChange) -> Void = { _ in },
        selectedCardID: UUID? = nil,
        cardIDToCenter: Binding<UUID?> = .constant(nil),
        editingCardTitleID: Binding<UUID?> = .constant(nil),
        initialPanOffset: CGPoint? = nil,
        initialZoomScale: CGFloat? = nil,
        onViewportChanged: ((CGPoint, CGFloat) -> Void)? = nil,
        activeToolbarOwner: ToolbarOwner = .none,
        mediaStorage: MediaStorage? = nil,
        topics: [Topic] = [],
        selectedTopic: Topic? = nil,
        onSelectTopic: ((Topic) -> Void)? = nil,
        onNewTopic: (() -> Void)? = nil,
        onSelect: @escaping (NoteCard?) -> Void,
        onDropBranch: ((UUID, MapDrop, UUID?, [UUID: CGRect]) -> Void)? = nil,
        onToggleFold: @escaping (UUID, Bool) -> Void,
        onChangeColor: ((UUID, Int) -> Void)? = nil,
        onDeleteCard: ((UUID) -> Void)? = nil,
        onEditCard: ((NoteCard) -> Void)? = nil,
        onNewSibling: ((UUID) -> Void)? = nil,
        onNewChild: ((UUID) -> Void)? = nil,
        onNewNote: ((CGPoint) -> Void)? = nil,
        onUpdateTitle: ((UUID, String) -> Void)? = nil,
        onAddToDeck: ((NoteCard) -> Void)? = nil,
        onOpenNoteLink: ((URL) -> Void)? = nil,
        onSaveNoteLinks: ((NoteCard) -> Void)? = nil,
        searchQuery: String = "",
        searchScope: MindMapSearchScope = .all,
        currentSearchMatchID: UUID? = nil,
        isSearchActive: Bool = false,
        expandedOnMap: Set<UUID> = []
    ) {
        self.expandedOnMap = expandedOnMap
        self.onOpenNoteLink = onOpenNoteLink
        self.onSaveNoteLinks = onSaveNoteLinks
        self.batchDatabase = batchDatabase
        self.onBatch = onBatch
        self.cards = cards
        self.links = links
        self.selectedCardID = selectedCardID
        self._cardIDToCenter = cardIDToCenter
        self._editingCardTitleID = editingCardTitleID
        self.initialPanOffset = initialPanOffset
        self.initialZoomScale = initialZoomScale
        self.onViewportChanged = onViewportChanged
        self.activeToolbarOwner = activeToolbarOwner
        self.mediaStorage = mediaStorage
        self.topics = topics
        self.selectedTopic = selectedTopic
        self.onSelectTopic = onSelectTopic
        self.onNewTopic = onNewTopic
        self.onSelect = onSelect
        self.onDropBranch = onDropBranch
        self.onToggleFold = onToggleFold
        self.onChangeColor = onChangeColor
        self.onDeleteCard = onDeleteCard
        self.onEditCard = onEditCard
        self.onNewSibling = onNewSibling
        self.onNewChild = onNewChild
        self.onNewNote = onNewNote
        self.onUpdateTitle = onUpdateTitle
        self.onAddToDeck = onAddToDeck
        self.searchQuery = searchQuery
        self.searchScope = searchScope
        self.currentSearchMatchID = currentSearchMatchID
        self.isSearchActive = isSearchActive
        self._layoutResult = State(initialValue: TreeLayoutResult(frames: [:], visibleCardIDs: []))
    }

    public static func matchesSearch(card: NoteCard, query: String, scope: MindMapSearchScope = .all) -> Bool {
        MindMapSearchMatcher.matches(card: card, query: query, scope: scope)
    }

    nonisolated static func anchoredPanOffset(
        for anchorID: UUID,
        from oldFrames: [UUID: CGRect],
        to newFrames: [UUID: CGRect],
        camera: CanvasViewport
    ) -> CGPoint? {
        guard let oldFrame = oldFrames[anchorID],
              let newFrame = newFrames[anchorID],
              camera.zoomScale > 0 else { return nil }
        let oldAnchor = MindMapBranchGeometry.foldCenter(oldFrame)
        let newAnchor = MindMapBranchGeometry.foldCenter(newFrame)
        return CGPoint(
            x: camera.panOffset.x - (newAnchor.x - oldAnchor.x) * camera.zoomScale,
            y: camera.panOffset.y - (newAnchor.y - oldAnchor.y) * camera.zoomScale
        )
    }

    nonisolated static func interpolatedPanOffset(
        from start: CGPoint,
        to target: CGPoint,
        progress: CGFloat
    ) -> CGPoint {
        let t = max(0, min(1, progress))
        return CGPoint(
            x: start.x + (target.x - start.x) * t,
            y: start.y + (target.y - start.y) * t
        )
    }

    public var body: some View {
        if cards.count > TreeLayout.preparationThreshold, let topic = cards.first?.topicId,
           preparedTopicID != topic {
            ProgressView()
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .task(id: topic) {
                    await TreeLayout.prepareHeights(for: cards)
                    guard !Task.isCancelled else { return }
                    hasInitialFitted = false
                    selectedMapLayerID = nil
                    preparedTopicID = topic
                }
        } else {
            canvas
        }
    }

    private var canvas: some View {
        GeometryReader { proxy in
            let layout = layoutResult
            let frames = displayFrames(layout: layout)
            // Capture before any change handler consumes the binding. A saved
            // pan can arrive in the very update that requested a new center.
            let requestedCenter = cardIDToCenter

            canvasZStack(proxy: proxy, layout: layout, frames: frames, visibleCards: visibleCards)
                .coordinateSpace(name: "MindMapCanvas")
                .background {
                    if !selecting, editingCardTitleID == nil, menuTarget == nil {
                        if let id = selectedCardID, layout.visibleCardIDs.contains(id) {
                            Button("Focus Branch") { focusBranch(id) }.keyboardShortcut(".", modifiers: .command)
                                .hidden().accessibilityHidden(true)
                        }
                        if branchID != nil {
                            Button("Return to Notebook") { focusBranch(nil) }.keyboardShortcut(.escape, modifiers: [])
                                .hidden().accessibilityHidden(true)
                        }
                    }
                }
                .onChange(of: expandedOnMap) { previous, expanded in
                    let oldFrames = presentedFrames()
                    let oldCamera = currentCamera()
                    var matchedFoldID: UUID?
                    for (id, expectedFolded) in pendingFolds {
                        if expectedFolded && previous.contains(id) && !expanded.contains(id) {
                            pendingFolds.removeValue(forKey: id)
                            if matchedFoldID == nil { matchedFoldID = id }
                        }
                    }
                    rebuildCanvasCache(
                        animateFrom: oldFrames,
                        anchorID: matchedFoldID,
                        anchorCamera: matchedFoldID == nil ? nil : oldCamera
                    )
                    if let id = cardIDToCenter, let frame = layoutResult.frames[id] {
                        previousPanOffset = nil
                        MotionTokens.withMotion(MotionTokens.camera, reduceMotion: reduceMotion || !hasInitialFitted) {
                            viewport.center(on: frame)
                        }
                        cardIDToCenter = nil
                    } else if matchedFoldID == nil, expanded.isEmpty, cardIDToCenter == nil,
                              selectedCardID.map({ !layoutResult.visibleCardIDs.contains($0) }) ?? true,
                              let id = previous.first(where: { layoutResult.visibleCardIDs.contains($0) }),
                              let frame = layoutResult.frames[id] {
                        // The child just disappeared. Return to the one visible
                        // folded ancestor, even if the selection was cleared.
                        previousPanOffset = nil
                        MotionTokens.withMotion(MotionTokens.camera, reduceMotion: reduceMotion || !hasInitialFitted) {
                            viewport.center(on: frame)
                        }
                    }
                }
                .onChange(of: cards) { _, newCards in
                    if let branchID, !newCards.contains(where: { $0.id == branchID }) { focusBranch(nil) }
                    let oldFrames = presentedFrames()
                    let oldCamera = currentCamera()
                    var matchedFoldID: UUID?
                    for (id, expectedFolded) in pendingFolds {
                        guard let updated = newCards.first(where: { $0.id == id }) else {
                            pendingFolds.removeValue(forKey: id)
                            continue
                        }
                        if updated.isFolded == expectedFolded {
                            pendingFolds.removeValue(forKey: id)
                            if matchedFoldID == nil, cardIndex[id]?.isFolded != updated.isFolded {
                                matchedFoldID = id
                            }
                        }
                    }
                    let folding = matchedFoldID != nil
                    let moving = folding || pendingDrop != nil
                    pendingDrop = nil
                    rebuildCanvasCache(
                        animateFrom: moving ? oldFrames : nil,
                        anchorID: matchedFoldID,
                        anchorCamera: matchedFoldID == nil ? nil : oldCamera
                    )
                    if viewport.viewportSize.width < 50 && proxy.size.width > 50 {
                        viewport.viewportSize = proxy.size
                    }
                    // Only explicit navigation and structural edits can move the
                    // camera. Fold transitions already preserve the tapped parent.
                    if let id = cardIDToCenter, let frame = layoutResult.frames[id] {
                        cardIDToCenter = nil
                        previousPanOffset = nil
                        MotionTokens.withMotion(MotionTokens.camera, reduceMotion: reduceMotion || !hasInitialFitted) {
                            viewport.center(on: frame)
                        }
                    } else if !folding, moving, let id = selectedCardID,
                              let frame = layoutResult.frames[id],
                              oldFrames[id]?.origin != frame.origin {
                        previousPanOffset = nil
                        MotionTokens.withMotion(MotionTokens.camera, reduceMotion: reduceMotion || !hasInitialFitted) {
                            viewport.center(on: frame)
                        }
                    }
                }
                .clipped()
                // Offset cards can extend past the viewport. Clipping alone still lets them receive clicks there.
                .contentShape(.interaction, Rectangle())
                .focusable()
                .focusEffectDisabled()
                .modifier(MindMapKeyboardHandler(
                    selectedCardID: selectedCardID,
                    blocksCardCommands: selecting || editingCardTitleID != nil,
                    cards: cards,
                    frames: frames,
                    visibleCardIDs: layout.visibleCardIDs,
                    visibleCards: visibleCards,
                    onDeleteCard: onDeleteCard,
                    onNewSibling: onNewSibling,
                    onNewChild: onNewChild,
                    onEditCard: onEditCard,
                    onSelect: onSelect,
                    onInterruptMotion: interruptMotion,
                    viewport: $viewport
                ))
                .onAppear {
                    #if DEBUG
                    attachDebugPanController()
                    #endif
                    if let target = cardIDToCenter ?? selectedCardID {
                        selectedMapLayerID = MindMapLayers.layer(for: target, cards: cards)
                    }
                    rebuildCanvasCache()
                    let frames = layoutResult.frames
                    if proxy.size.width > 20 && proxy.size.height > 20 {
                        viewport.viewportSize = proxy.size
                    }
                    if let targetID = cardIDToCenter, let frame = frames[targetID] {
                        viewport.center(on: frame)
                        hasInitialFitted = true
                        cardIDToCenter = nil
                    } else if let savedPan = initialPanOffset, let savedZoom = initialZoomScale {
                        applyInitialViewport(savedPan: savedPan, savedZoom: savedZoom, frames: frames)
                    } else if let targetID = selectedCardID, let frame = frames[targetID] {
                        viewport.center(on: frame)
                        hasInitialFitted = true
                    } else if !hasInitialFitted && !cards.isEmpty {
                        viewport.zoomToFit(nodes: Array(frames.values))
                        hasInitialFitted = true
                    }
                }
                .onChange(of: proxy.size) { _, size in
                    guard size.width > 20 && size.height > 20 else { return }
                    viewport.viewportSize = size
                    if let targetID = cardIDToCenter, let frame = frames[targetID] {
                        viewport.center(on: frame)
                        cardIDToCenter = nil
                    }
                }
                .onChange(of: cardIDToCenter) { _, newID in
                    guard let newID else { return }
                    if let frame = layoutResult.frames[newID] {
                        previousPanOffset = nil
                        MotionTokens.withMotion(MotionTokens.camera, reduceMotion: reduceMotion || !hasInitialFitted) {
                            viewport.center(on: frame)
                        }
                        cardIDToCenter = nil
                    }
                }
                .onChange(of: reduceMotion) { _, reduced in
                    if reduced { interruptMotion(); settle(from: nil) }
                }
                .onChange(of: selectedTopic?.id) { _, _ in
                    pendingFolds.removeAll()
                    pendingDrop = nil
                    coastTarget = nil
                    presentation.camera = nil
                    settle(from: nil)
                    if let targetID = cardIDToCenter, let frame = frames[targetID] {
                        viewport.center(on: frame)
                        hasInitialFitted = true
                        cardIDToCenter = nil
                    } else if let savedPan = initialPanOffset, let savedZoom = initialZoomScale {
                        applyInitialViewport(savedPan: savedPan, savedZoom: savedZoom, frames: frames)
                    } else {
                        hasInitialFitted = false
                        if !cards.isEmpty {
                            viewport.zoomToFit(nodes: Array(frames.values))
                            hasInitialFitted = true
                        }
                    }
                }
                .onChange(of: initialPanOffset) { _, newPan in
                    if branchID == nil, requestedCenter == nil, let newPan, let newZoom = initialZoomScale {
                        previousPanOffset = nil
                        MotionTokens.withMotion(MotionTokens.camera, reduceMotion: true) {
                            viewport.panOffset = newPan
                            viewport.zoomScale = newZoom
                        }
                        hasInitialFitted = true
                    }
                }
                .onChange(of: viewport.panOffset) { _, newPan in
                    if hasInitialFitted {
                        scheduleViewportChange(pan: newPan, zoom: viewport.zoomScale)
                    }
                }
                .onChange(of: viewport.zoomScale) { _, newZoom in
                    if hasInitialFitted {
                        scheduleViewportChange(pan: viewport.panOffset, zoom: newZoom)
                    }
                }
                .onDisappear {
                    #if DEBUG
                    debugPanController?.applyPan = nil
                    debugPanController?.readViewport = nil
                    #endif
                    NSCursor.arrow.set()
                    NSApp.keyWindow?.resetCursorRects()
                    dragTargets = nil
                    dragLocations = [:]
                    draggingCardID = nil
                    hoverDrop = nil
                    pendingFolds.removeAll()
                    pendingDrop = nil
                    coastTarget = nil
                    previousFrames = [:]
                    previousPanOffset = nil
                    presentation.camera = nil
                    layoutProgress = 1
                    layoutAnimationID &+= 1
                    viewportDebounceWorkItem?.perform()
                    viewportDebounceWorkItem = nil
                }
                .onChange(of: links) { _, _ in rebuildReferenceCache() }
                .onChange(of: selectedCardID) { _, newID in
                    rebuildReferenceCache()
                    if let newID {
                        let layer = MindMapLayers.layer(for: newID, cards: cards)
                        if layer != selectedMapLayerID { selectMapLayer(layer) }
                        else if branchID != nil && !layoutResult.visibleCardIDs.contains(newID) { focusBranch(nil) }
                    }
                    if let newID, let frame = layoutResult.frames[newID] {
                        if cardIDToCenter == newID {
                            previousPanOffset = nil
                            MotionTokens.withMotion(MotionTokens.camera, reduceMotion: reduceMotion || !hasInitialFitted) {
                                viewport.center(on: frame)
                            }
                            cardIDToCenter = nil
                            return
                        }
                        let screenOrigin = viewport.canvasToScreen(CGPoint(x: frame.minX, y: frame.minY))
                        let screenRect = CGRect(origin: screenOrigin, size: CGSize(width: frame.width * viewport.zoomScale, height: frame.height * viewport.zoomScale))
                        let viewRect = CGRect(origin: .zero, size: viewport.viewportSize)
                        if viewport.viewportSize.width > 50, !viewRect.insetBy(dx: 40, dy: 40).contains(screenRect) {
                            previousPanOffset = nil
                            MotionTokens.withMotion(MotionTokens.camera, reduceMotion: reduceMotion || !hasInitialFitted) {
                                viewport.center(on: frame)
                            }
                        }
                    }
                }
                .simultaneousGesture(magnifyGesture(proxy: proxy))
                .onReceive(NotificationCenter.default.publisher(for: .marginGraphZoomIn)) { _ in
                    interruptMotion()
                    MotionTokens.withMotion(MotionTokens.camera, reduceMotion: reduceMotion) {
                        viewport.zoomIn(factor: 1.20)
                    }
                }
                .onReceive(NotificationCenter.default.publisher(for: .marginGraphZoomOut)) { _ in
                    interruptMotion()
                    MotionTokens.withMotion(MotionTokens.camera, reduceMotion: reduceMotion) {
                        viewport.zoomOut(factor: 1.20)
                    }
                }
                .onReceive(NotificationCenter.default.publisher(for: .marginGraphZoomReset)) { _ in
                    interruptMotion()
                    MotionTokens.withMotion(MotionTokens.camera, reduceMotion: reduceMotion) {
                        viewport.resetZoom()
                    }
                }
        }
    }

    private func scheduleViewportChange(pan: CGPoint, zoom: CGFloat) {
        guard branchID == nil else { return }
        viewportDebounceWorkItem?.cancel()
        let item = DispatchWorkItem {
            onViewportChanged?(pan, zoom)
        }
        viewportDebounceWorkItem = item
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.20, execute: item)
    }

    private func applyInitialViewport(savedPan: CGPoint, savedZoom: CGFloat, frames: [UUID: CGRect]) {
        let viewW = max(50, viewport.viewportSize.width) / max(0.1, savedZoom)
        let viewH = max(50, viewport.viewportSize.height) / max(0.1, savedZoom)
        let viewRect = CGRect(x: -savedPan.x / max(0.1, savedZoom), y: -savedPan.y / max(0.1, savedZoom), width: viewW, height: viewH)
        let hasVisible = frames.values.contains { $0.intersects(viewRect) }
        if hasVisible {
            viewport.panOffset = savedPan
            viewport.zoomScale = savedZoom
        } else if !frames.isEmpty {
            viewport.zoomToFit(nodes: Array(frames.values))
        }
        hasInitialFitted = true
    }

    private func magnifyGesture(proxy: GeometryProxy) -> some Gesture {
        MagnifyGesture()
            .onChanged { value in
                if zoomStart == nil { interruptMotion(); zoomStart = viewport.zoomScale }
                let oldScale = viewport.zoomScale
                viewport.zoomScale = (zoomStart ?? oldScale) * value.magnification
                let center = CGPoint(x: proxy.size.width / 2, y: proxy.size.height / 2)
                let canvasCenter = CGPoint(
                    x: (center.x - viewport.panOffset.x) / oldScale,
                    y: (center.y - viewport.panOffset.y) / oldScale
                )
                viewport.panOffset = CGPoint(
                    x: center.x - canvasCenter.x * viewport.zoomScale,
                    y: center.y - canvasCenter.y * viewport.zoomScale
                )
            }
            .onEnded { _ in zoomStart = nil }
    }

    @ViewBuilder
    private func canvasZStack(
        proxy: GeometryProxy,
        layout: TreeLayoutResult,
        frames: [UUID: CGRect],
        visibleCards: [NoteCard]
    ) -> some View {
        ZStack(alignment: .topLeading) {
            canvasBackgroundView(frames: frames, visibleCards: visibleCards)

            // Empty-paper pan and tap layer (grid draws inside MapPresentationLayer so it tracks anchored folds).
            Color.clear
                .contentShape(Rectangle())
                .gesture(panGesture, including: editingCardTitleID == nil ? .all : .none)
                .gesture(
                    SpatialTapGesture(count: 2, coordinateSpace: .named("MindMapCanvas"))
                        .onEnded { event in
                            let canvasPoint = viewport.screenToCanvas(event.location)
                            onNewNote?(canvasPoint)
                        }
                        .exclusively(before:
                            SpatialTapGesture(count: 1, coordinateSpace: .named("MindMapCanvas"))
                                .onEnded { _ in
                                    onSelect(nil)
                                    editingCardTitleID = nil
                                }
                        )
                )

            // Grid, connectors, note cards, and anchored pan share one animatable progress
            // scalar so camera, branches, and card frames never drift during fold/drop motion.
            MapPresentationLayer(
                camera: viewport,
                previousPanOffset: previousPanOffset,
                progress: layoutProgress,
                sample: presentation
            ) { camera, progress in
                let animating = progress < 0.9999 && !previousFrames.isEmpty
                let drawFrames = animating
                    ? MindMapFrameInterpolator.interpolate(
                        from: previousFrames,
                        to: frames,
                        progress: progress
                    ) { id in
                        cardIndex[id]?.groupNoteId.flatMap { previousFrames[$0]?.origin ?? frames[$0]?.origin }
                    }
                    : frames
                ZStack(alignment: .topLeading) {
                    MindMapGrid(origin: camera.panOffset, scale: camera.zoomScale)
                        .allowsHitTesting(false)

                    Canvas { context, _ in
                        drawConnectors(
                            context: &context,
                            frames: drawFrames,
                            visible: layout.visibleCardIDs,
                            viewport: camera,
                            animating: animating
                        )
                    }
                    .allowsHitTesting(false)

                    // Note Cards with Viewport Culling
                    ZStack(alignment: .topLeading) {
                        cardsView(
                            visibleCards: visibleCards,
                            frames: drawFrames,
                            staticFrames: layout.frames,
                            canvasSize: proxy.size,
                            viewport: camera,
                            appearingOpacity: animating ? max(0, min(1, progress)) : 1.0
                        )
                    }
                    .frame(width: proxy.size.width, height: proxy.size.height, alignment: .topLeading)
                    .accessibilityHidden(selecting)
                    .allowsHitTesting(!selecting)
                    .overlayPreferenceValue(MapSelectionBounds.self) { anchors in
                        if selecting {
                            MapSelectionOverlay(cards: visibleCards, bounds: anchors, batch: batchDatabase.map {
                                MapBatchActions(db: $0, layer: selectedMapLayerID, complete: onBatch)
                            }, seed: selectionSeed) { selecting = false }
                        }
                    }
                }
                .frame(width: proxy.size.width, height: proxy.size.height, alignment: .topLeading)
            }

            if !selecting {
                Group {
                    if trail.isEmpty { mainMindMapHeader }
                    else { MapBreadcrumbs(path: trail, focus: focusBranch) }
                }
                    .padding(.top, 8)
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
                    .zIndex(150)
            }

            // Draggable Vertical & Horizontal Scrollbars
            scrollBars(proxy: proxy, frames: frames)
                .zIndex(160)
        }
        .frame(width: proxy.size.width, height: proxy.size.height, alignment: .topLeading)
        .sheet(item: $linkEditorCard) { card in
            NoteLinkEditor(card: card, candidates: cards) { onSaveNoteLinks?($0) }
        }
        // HUD controls must not participate in the zoomed content's layout.
        .overlay(alignment: .bottomLeading) {
            bottomLeftControls
        }
        // Anchor the overview to the viewport, independently of zoomed card bounds.
        .overlay(alignment: .bottomTrailing) {
            Group {
                if showMiniMap {
                    let origin = viewport.screenToCanvas(.zero)
                    let visible = CGRect(origin: origin, size: CGSize(
                        width: proxy.size.width / viewport.zoomScale,
                        height: proxy.size.height / viewport.zoomScale))
                    MapOverview(cards: visibleCards, frames: frames, bounds: contentBounds, visible: visible) { point in
                        interruptMotion()
                        viewport.panOffset = CGPoint(
                            x: proxy.size.width / 2 - point.x * viewport.zoomScale,
                            y: proxy.size.height / 2 - point.y * viewport.zoomScale)
                    } close: {
                        MotionTokens.withMotion(MotionTokens.pane, reduceMotion: reduceMotion) { showMiniMap = false }
                    }
                } else {
                    ShowOverviewButton {
                        MotionTokens.withMotion(MotionTokens.pane, reduceMotion: reduceMotion) { showMiniMap = true }
                    }
                }
            }
            .padding(MapControlMetrics.leading)
            .padding(.bottom, showMiniMap ? MapControlMetrics.overviewLift(width: proxy.size.width) : 0)
            .zIndex(150)

        }
        // Keep the floating card toolbar above zoom/mode controls, overview,
        // scrollbars, and headers, while staying below open popovers/menus.
        .overlay(alignment: .topLeading) {
            TransientOverlay(presented: !selecting && activeToolbarOwner == .mindMap && draggingCardID == nil && selectedCardID != nil) {
                if let selectedID = selectedCardID, let card = cardIndex[selectedID],
                   let cardFrame = frames[card.id] {
                    let scale = viewport.zoomScale
                    let screen = CGRect(x: cardFrame.minX * scale + viewport.panOffset.x,
                                        y: cardFrame.minY * scale + viewport.panOffset.y,
                                        width: cardFrame.width * scale, height: (cardFrame.height + 28) * scale)
                    let origin = MapCardToolbar.origin(card: screen, pane: proxy.size, top: 48)
                    MapCardToolbar(color: card.colorIndex, availableWidth: MapCardToolbar.size(in: proxy.size).width) { action in
                        switch action {
                        case .sibling: onNewSibling?(card.id)
                        case .child: onNewChild?(card.id)
                        case .color(let index): onChangeColor?(card.id, index)
                        case .link: linkEditorCard = card
                        case .edit: onEditCard?(card)
                        case .deck: onAddToDeck?(card)
                        case .delete: onDeleteCard?(card.id)
                        }
                    }
                        .id(card.id)
                        .offset(x: origin.x, y: origin.y)
                        .onGeometryChange(for: CGRect.self) { $0.frame(in: .global) } action: { frame in
                            NotebookDivider.FloatingToolbarOverlay.post(source: "mindMap", frame: frame, cornerRadius: 8)
                        }
                        .onDisappear {
                            NotebookDivider.FloatingToolbarOverlay.post(source: "mindMap", frame: .null, cornerRadius: 8)
                        }
                }
            }
        }
        .overlay {
            TransientOverlay(presented: showingMapLayers || menuTarget != nil) {
                if showingMapLayers {
                    InWindowPopoverContainer(
                        anchorFrame: CGRect(x: proxy.size.width / 2, y: 8, width: 0, height: 28),
                        containerWidth: proxy.size.width, containerHeight: proxy.size.height,
                        popoverWidth: MapLayerLabel.menuWidth, onDismiss: { showingMapLayers = false }
                    ) { layerChoices }
                } else if let target = menuTarget {
                    InWindowPopoverContainer(anchorFrame: CGRect(origin: target.point, size: .zero),
                        containerWidth: proxy.size.width, containerHeight: proxy.size.height,
                        popoverWidth: target.cardID == nil ? 160 : 258, onDismiss: { menuTarget = nil }) {
                        if let id = target.cardID, let card = cardIndex[id] {
                            cardContextMenu(for: card, height: proxy.size.height)
                        } else {
                            Button("New Note") {
                                menuTarget = nil
                                onNewNote?(viewport.screenToCanvas(target.point))
                            }.buttonStyle(.plain).padding(10)
                        }
                    }
                }
            }
        }
    }

    private func canvasBackgroundView(frames: [UUID: CGRect], visibleCards: [NoteCard]) -> some View {
        MarginNoteTheme.canvasBackground
            .ignoresSafeArea()
            .background(
                ScrollWheelCatcherView(
                    menuOpen: menuTarget != nil || showingMapLayers,
                    interrupt: interruptMotion,
                    onContext: { point, command in
                        guard !selecting, editingCardTitleID == nil, !showingMapLayers else { return false }
                        let canvas = viewport.screenToCanvas(point)
                        let card = visibleCards.last { card in
                            guard var rect = frames[card.id] else { return false }
                            if card.id == selectedCardID { rect.size.height += 28 }
                            return rect.contains(canvas)
                        }
                        if command {
                            guard let card, menuTarget == nil, !showingMapLayers else { return false }
                            selectionSeed = [card.id]
                            if let selectedCardID, frames[selectedCardID] != nil { selectionSeed.insert(selectedCardID) }
                            selecting = true
                            return true
                        }
                        menuTarget = MenuTarget(point: point, cardID: card?.id)
                        return true
                    },
                    onScroll: { dx, dy in
                        viewport.panOffset = CGPoint(
                            x: viewport.panOffset.x + dx,
                            y: viewport.panOffset.y + dy
                        )
                    },
                    onZoom: { factor, center in
                        viewport.zoom(by: factor, around: center)
                    }
                )
            )
            .onHover { hovering in
                isHoveringScrollbars = hovering
            }
    }

    @ViewBuilder
    private func cardsView(
        visibleCards: [NoteCard],
        frames: [UUID: CGRect],
        staticFrames: [UUID: CGRect],
        canvasSize: CGSize,
        viewport: CanvasViewport,
        appearingOpacity: CGFloat = 1.0
    ) -> some View {
        let visibleCanvasRect = CGRect(
            x: -viewport.panOffset.x / viewport.zoomScale,
            y: -viewport.panOffset.y / viewport.zoomScale,
            width: canvasSize.width / viewport.zoomScale,
            height: canvasSize.height / viewport.zoomScale
        ).insetBy(dx: -150, dy: -150)

        let selectedID = selectedCardID
        let draggingID = draggingCardID
        let hoverID = hoverTargetCardID
        let editingID = editingCardTitleID
        let isSelecting = selecting
        let focusedBranchID = branchID
        let currentParentIDs = parentIDs
        let currentPreviousFrames = previousFrames
        let culledCards = visibleCards.filter { card in
            guard let frame = frames[card.id] else { return false }
            if frame.intersects(visibleCanvasRect) { return true }
            let id = card.id
            return id == selectedID || id == draggingID || id == hoverID || id == editingID
        }

        let isSearching = isSearchActive && !searchQuery.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty

        ForEach(culledCards, id: \.id) { card in
            if let frame = frames[card.id] {
                let isCardSelected = !isSelecting && selectedID == card.id
                let isTargeted = hoverID == card.id
                let isBeingDragged = draggingID == card.id
                let isEditing = editingID == card.id
                let extraHeight: CGFloat = isCardSelected ? 28 : 0
                let isMatch = isSearching ? MindMapSearchMatcher.matches(card: card, query: searchQuery, scope: searchScope) : true
                let isCurrentMatch = isSearching && (currentSearchMatchID == card.id)
                let screenOrigin = viewport.canvasToScreen(frame.origin)
                CardNodeView(
                    card: card,
                    isSelected: isCardSelected,
                    hasChildren: currentParentIDs.contains(card.id),
                    mediaStorage: mediaStorage,
                    isEditingTitle: isEditing,
                    onSelect: {
                        if editingCardTitleID != card.id {
                            editingCardTitleID = nil
                        }
                        onSelect(card)
                    },
                    onToggleFold: { toggleFold(card.id, !card.isFolded) },
                    onEdit: { onEditCard?(cardIndex[card.id] ?? card) },
                    onStartEditTitle: {
                        editingCardTitleID = card.id
                        if selectedCardID != card.id {
                            onSelect(card)
                        }
                    },
                    onCommitTitle: { newTitle in
                        onUpdateTitle?(card.id, newTitle)
                        editingCardTitleID = nil
                    },
                    onComment: { onEditCard?(cardIndex[card.id] ?? card) },
                    onLink: { linkEditorCard = cardIndex[card.id] ?? card },
                    onMerge: {},
                    onBranchStyle: {
                        onChangeColor?(card.id, (card.colorIndex + 1) % 6)
                    },
                    onChangeColor: { newColor in
                        onChangeColor?(card.id, newColor)
                    },
                    onDelete: {
                        onDeleteCard?(card.id)
                    },
                    onNewSibling: onNewSibling != nil ? { onNewSibling?(card.id) } : nil,
                    onNewChild: onNewChild != nil ? { onNewChild?(card.id) } : nil,
                    onAddToDeck: { onAddToDeck?(card) }
                )
                .environment(\.openURL, OpenURLAction { url in
                    onOpenNoteLink?(url)
                    return .handled
                })
                .anchorPreference(key: MapSelectionBounds.self, value: .bounds) { selecting ? [card.id: $0] : [:] }
                .frame(width: frame.width, height: frame.height + extraHeight, alignment: .top)
                .overlay {
                    if isCurrentMatch {
                        MindMapMatchRing(current: true)
                    } else if isSearching && isMatch {
                        MindMapMatchRing(current: false)
                    } else if isTargeted {
                        // Bright blue selection border on target card (MarginNote 3 style)
                        RoundedRectangle(cornerRadius: 6)
                            .stroke(Color(red: 0.05, green: 0.35, blue: 1.0), lineWidth: 3.2)
                    }
                }
                .mapCardEmphasis(dragging: isBeingDragged, dimmed: isSearching && !isMatch)
                .opacity((appearingOpacity < 0.999 && currentPreviousFrames[card.id] == nil) ? appearingOpacity : 1.0)
                .scaleEffect(viewport.zoomScale, anchor: .topLeading)
                .frame(width: frame.width * viewport.zoomScale, height: (frame.height + extraHeight) * viewport.zoomScale, alignment: .topLeading)
                .zIndex(isBeingDragged || isEditing ? 100 : (isCurrentMatch ? 90 : (isCardSelected ? 60 : (isTargeted ? 50 : 1))))
                .contentShape(RoundedRectangle(cornerRadius: 7 * viewport.zoomScale))
                .gesture(
                    nodeDrag(card: card, initialFrame: staticFrames[card.id] ?? frame, staticFrames: staticFrames),
                    including: editingID == nil && focusedBranchID == nil ? .all : .subviews
                )
                .offset(x: screenOrigin.x, y: screenOrigin.y)
            }
        }

        // MarginNote 3 Branch Fold/Unfold circular toggle buttons
        ForEach(culledCards, id: \.id) { card in
            if let frame = frames[card.id], currentParentIDs.contains(card.id) {
                branchFoldButton(card: card, frame: frame, viewport: viewport)
            }
        }

        if case .beside(let id, let after) = hoverDrop, let r = frames[id] {
            let origin = viewport.canvasToScreen(CGPoint(x: r.minX, y: after ? r.maxY : r.minY))
            Capsule().fill(Color.blue).frame(width: r.width * viewport.zoomScale, height: 4)
                .offset(x: origin.x, y: origin.y - 2).zIndex(200).allowsHitTesting(false)
        }

        // Red "Become child" floating banner (MarginNote 3 signature)
        if let targetID = hoverTargetCardID,
           let targetFrame = frames[targetID] {
            let targetCenter = viewport.canvasToScreen(CGPoint(x: targetFrame.midX, y: targetFrame.midY))
            MapChildBanner()
                .scaleEffect(viewport.zoomScale)
                .frame(width: 140, height: 32)
                .offset(x: targetCenter.x - 70, y: targetCenter.y - 16)
                .zIndex(200)
                .allowsHitTesting(false)
        }
    }

    @ViewBuilder
    private func branchFoldButton(card: NoteCard, frame: CGRect, viewport: CanvasViewport) -> some View {
        let accentColor = MarginNoteTheme.cardColors(for: card.colorIndex).accent
        let isFolded = card.isFolded && (branchID != nil || !expandedOnMap.contains(card.id))
        let hitSize: CGFloat = max(26.0, 15 * viewport.zoomScale + 10)
        let screenCenter = viewport.canvasToScreen(MindMapBranchGeometry.foldCenter(frame))

        Button {
            toggleFold(card.id, !isFolded)
        } label: {
            MapFoldSymbol(accentColor: accentColor, isFolded: isFolded, scale: viewport.zoomScale)
                .frame(width: hitSize, height: hitSize)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .frame(width: hitSize, height: hitSize)
        .offset(x: screenCenter.x - hitSize / 2, y: screenCenter.y - hitSize / 2)
        .zIndex(130)
        .onHover { hovering in
            if hovering {
                NSCursor.pointingHand.set()
            } else {
                NSCursor.arrow.set()
            }
        }
        .accessibilityLabel(isFolded ? "Expand Branch" : "Collapse Branch")
        .marginNoteTooltip(isFolded ? "Expand Branch" : "Collapse Branch")
    }

    @ViewBuilder
    private func cardContextMenu(for card: NoteCard, height: CGFloat) -> some View {
        StudyCardContextMenu(focusBranch: { focusBranch(card.id) }, card: card, editable: true, maxHeight: max(1, height - 32)) {
            menuTarget = nil
            editingCardTitleID = card.id
            onSelect(card)
        } perform: { action in
            menuTarget = nil
            switch action {
            case .edit: onEditCard?(card)
            case .deck: onAddToDeck?(card)
            case .color(let index): onChangeColor?(card.id, index)
            case .delete: onDeleteCard?(card.id)
            default: break
            }
        } dismiss: { menuTarget = nil }
    }

    private var bottomLeftControls: some View {
        HStack(alignment: .bottom, spacing: MapControlMetrics.groupSpacing) {
            VStack(spacing: MapControlMetrics.modeSpacing) {
                MapModeButton(selecting: false, active: !selecting) { selecting = false }
                MapModeButton(selecting: true, active: selecting) {
                    showingMapLayers = false
                    selectionSeed = []
                    selecting = true
                }
                .disabled(editingCardTitleID != nil)
            }

            MapZoomControls(scale: viewport.zoomScale) {
                interruptMotion()
                MotionTokens.withMotion(MotionTokens.camera, reduceMotion: reduceMotion) { viewport.zoomOut(factor: 1.20) }
            } reset: {
                interruptMotion()
                MotionTokens.withMotion(MotionTokens.camera, reduceMotion: reduceMotion) { viewport.resetZoom() }
            } zoomIn: {
                interruptMotion()
                MotionTokens.withMotion(MotionTokens.camera, reduceMotion: reduceMotion) { viewport.zoomIn(factor: 1.20) }
            } fit: {
                interruptMotion()
                MotionTokens.withMotion(MotionTokens.camera, reduceMotion: reduceMotion) {
                    viewport.zoomToFit(nodes: Array(layoutResult.frames.values))
                }
            }
        }
        .padding(.leading, MapControlMetrics.leading)
        .padding(.bottom, MapControlMetrics.bottom)
    }

    private func toggleFold(_ id: UUID, _ folded: Bool) {
        guard branchID != nil else {
            pendingFolds[id] = folded
            onToggleFold(id, folded)
            return
        }
        let oldFrames = presentedFrames()
        let oldCamera = currentCamera()
        if folded { branchFolds.insert(id) } else { branchFolds.remove(id) }
        rebuildCanvasCache(animateFrom: oldFrames, anchorID: id, anchorCamera: oldCamera)
    }

    private func focusBranch(_ id: UUID?) {
        pendingFolds.removeAll()
        branchFolds.removeAll()
        let liveCamera = currentCamera()
        interruptMotion()
        if branchID == nil && id != nil { savedViewport = liveCamera }
        branchID = id
        showingMapLayers = false
        rebuildCanvasCache()
        let shouldAnimate = hasInitialFitted && !reduceMotion
        if let id, let root = layoutResult.frames[id] {
            MotionTokens.withMotion(MotionTokens.camera, reduceMotion: !shouldAnimate) {
                viewport.zoomToFit(nodes: Array(layoutResult.frames.values))
                if viewport.zoomScale < 0.6 {
                    viewport.zoomScale = 0.8
                    viewport.center(on: root)
                }
            }
        } else if let savedViewport {
            MotionTokens.withMotion(MotionTokens.camera, reduceMotion: !shouldAnimate) {
                viewport.panOffset = savedViewport.panOffset
                viewport.zoomScale = savedViewport.zoomScale
            }
            self.savedViewport = nil
        }
    }

    private func rebuildCanvasCache(
        animateFrom oldFrames: [UUID: CGRect]? = nil,
        anchorID: UUID? = nil,
        anchorCamera: CanvasViewport? = nil
    ) {
        let layerIndex = MindMapLayers.Index(cards)
        layerAnchors = layerIndex.anchors
        let layer = layerIndex.cards(in: selectedMapLayerID)
        let focus = MapFocus(branchID, in: layer, folded: branchFolds)
        trail = focus?.path ?? []
        layerCards = focus?.cards ?? layer
        cardIndex = Dictionary(uniqueKeysWithValues: cards.map { ($0.id, $0) })
        parentIDs = Set(layerCards.compactMap(\.groupNoteId))
        cachedTextLinks = NoteTextLinks.connections(in: layerCards)
        // Only layout and connectors receive temporary fold flags. Editors and
        // drag transactions still read the original cards in this layer.
        let displayed = branchID == nil ? OutlineHierarchy.expanding(expandedOnMap, in: layerCards) : layerCards
        layoutResult = TreeLayout.layout(cards: displayed)
        visibleCards = layerCards.filter { layoutResult.visibleCardIDs.contains($0.id) }
        branchGeometry = MindMapBranchGeometry.build(cards: displayed, frames: layoutResult.frames, visible: layoutResult.visibleCardIDs)
        contentBounds = layoutResult.frames.values.reduce(CGRect.null) { $0.union($1) }
        rebuildReferenceCache()

        let baseCamera = anchorCamera ?? currentCamera()
        let targetPan = anchorID.flatMap { id in
            oldFrames.flatMap {
                Self.anchoredPanOffset(for: id, from: $0, to: layoutResult.frames, camera: baseCamera)
            }
        }
        settle(from: oldFrames, oldPan: targetPan != nil ? baseCamera.panOffset : nil, targetPan: targetPan)
    }

    private func currentCamera() -> CanvasViewport {
        presentation.camera ?? viewport
    }

    private func presentedFrames() -> [UUID: CGRect] {
        let frames = displayFrames(layout: layoutResult)
        return MindMapFrameInterpolator.interpolate(from: previousFrames, to: frames, progress: presentation.progress) { id in
            cardIndex[id]?.groupNoteId.flatMap { previousFrames[$0]?.origin ?? frames[$0]?.origin }
        }
    }

    private func settle(from oldFrames: [UUID: CGRect]?, oldPan: CGPoint? = nil, targetPan: CGPoint? = nil) {
        pendingDrop = nil
        if let oldFrames,
           !oldFrames.isEmpty,
           hasInitialFitted,
           MotionTokens.shouldAnimateStructure(
               visibleCardCount: max(oldFrames.count, layoutResult.visibleCardIDs.count),
               reduceMotion: reduceMotion
           ),
           oldFrames != layoutResult.frames {
            let cameraChanged = oldPan != nil && targetPan != nil && oldPan != targetPan
            MotionTokens.withMotion(MotionTokens.structure, reduceMotion: true) {
                previousFrames = oldFrames
                previousPanOffset = cameraChanged ? oldPan : nil
                if let targetPan {
                    var startCamera = viewport
                    startCamera.panOffset = oldPan ?? targetPan
                    presentation.camera = startCamera
                    viewport.panOffset = targetPan
                }
                presentation.progress = 0
                layoutProgress = 0
            }
            layoutAnimationID &+= 1
            let token = layoutAnimationID
            DispatchQueue.main.async {
                guard layoutAnimationID == token else { return }
                withAnimation(MotionTokens.structure, completionCriteria: .removed) {
                    layoutProgress = 1
                } completion: {
                    guard layoutAnimationID == token else { return }
                    pendingDrop = nil
                    previousFrames = [:]
                    previousPanOffset = nil
                }
            }
        } else {
            layoutAnimationID &+= 1
            MotionTokens.withMotion(MotionTokens.structure, reduceMotion: true) {
                previousFrames = [:]
                previousPanOffset = nil
                presentation.progress = 1
                layoutProgress = 1
                if let targetPan {
                    viewport.panOffset = targetPan
                    presentation.camera = viewport
                }
            }
        }
    }

    private var displayedReferenceLinks: [CardLink] {
        ReferenceLinkGeometry.displayed(explicit: links, text: cachedTextLinks, selected: selectedCardID)
    }

    private func rebuildReferenceCache() {
        let references = displayedReferenceLinks
        cachedReferences = references
        referenceGeometry = ReferenceLinkGeometry.paths(links: references, frames: layoutResult.frames)
    }

    private func selectMapLayer(_ id: UUID?) {
        pendingFolds.removeAll()
        branchID = nil
        savedViewport = nil
        selectedMapLayerID = id
        showingMapLayers = false
        interruptMotion()
        rebuildCanvasCache()
        MotionTokens.withMotion(MotionTokens.camera, reduceMotion: reduceMotion || !hasInitialFitted) {
            viewport.zoomToFit(nodes: Array(layoutResult.frames.values))
        }
    }

    private var mainMindMapHeader: some View {
        Button { showingMapLayers.toggle() } label: {
            MapLayerLabel(title: selectedMapLayerID.flatMap { cardIndex[$0]?.title } ?? MapLayerLabel.mainTitle)
        }
        .buttonStyle(.plain)
    }

    private var layerChoices: some View {
        VStack(alignment: .leading, spacing: 6) {
            Button(MapLayerLabel.mainTitle) { selectMapLayer(nil) }
            ForEach(layerAnchors) { anchor in
                Button(anchor.title) { selectMapLayer(anchor.id) }
            }
            if let onNewTopic {
                Divider()
                Button(MapLayerLabel.newTitle) { showingMapLayers = false; onNewTopic() }
            }
        }
        .buttonStyle(.plain)
        .padding(10)
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private var panGesture: some Gesture {
        DragGesture(minimumDistance: 2)
            .onChanged { value in
                if panStart == nil { interruptMotion(); panStart = viewport.panOffset }
                let start = panStart ?? .zero
                viewport.panOffset = CGPoint(
                    x: start.x + value.translation.width,
                    y: start.y + value.translation.height
                )
            }
            .onEnded { value in
                let inertia = MindMapFrameInterpolator.clampedPanInertia(
                    translation: value.translation,
                    predictedEndTranslation: value.predictedEndTranslation
                )
                if inertia != .zero, !reduceMotion, hasInitialFitted {
                    let target = CGPoint(
                        x: viewport.panOffset.x + inertia.width,
                        y: viewport.panOffset.y + inertia.height
                    )
                    var destination = viewport
                    destination.panOffset = target
                    coastTarget = destination
                    MotionTokens.withMotion(MotionTokens.camera, reduceMotion: reduceMotion) {
                        viewport.panOffset = target
                    }
                }
                panStart = nil
                NSCursor.arrow.set()
                NSApp.keyWindow?.resetCursorRects()
            }
    }

    private func interruptMotion() {
        if let destination = coastTarget {
            coastTarget = nil
            // A key command or layout update may already have replaced the coast.
            if viewport == destination, let camera = presentation.camera, camera != destination {
                MotionTokens.withMotion(MotionTokens.camera, reduceMotion: true) { viewport = camera }
            }
        }
        if previousPanOffset != nil {
            previousPanOffset = nil
            if let camera = presentation.camera, camera != viewport {
                MotionTokens.withMotion(MotionTokens.camera, reduceMotion: true) { viewport = camera }
            }
        }
    }

    private func displayFrames(layout: TreeLayoutResult) -> [UUID: CGRect] {
        var result = layout.frames
        for (id, origin) in dragLocations {
            if let frame = result[id] { result[id] = CGRect(origin: origin, size: frame.size) }
        }
        return result
    }

    private func nodeDrag(card: NoteCard, initialFrame: CGRect, staticFrames: [UUID: CGRect]) -> some Gesture {
        DragGesture(minimumDistance: 4, coordinateSpace: .named("MindMapCanvas"))
            .onChanged { value in
                let distance = hypot(value.translation.width, value.translation.height)
                if distance >= 4 {
                    if draggingCardID != card.id {
                        interruptMotion()
                        settle(from: nil)
                        draggingCardID = card.id
                        dragTargets = MindMapDragTargets(draggedID: card.id, cards: layerCards,
                                                          frames: staticFrames, visible: layoutResult.visibleCardIDs)
                    }
                    let canvasDelta = CGPoint(
                        x: value.translation.width / viewport.zoomScale,
                        y: value.translation.height / viewport.zoomScale
                    )
                    let currentOrigin = CGPoint(
                        x: initialFrame.minX + canvasDelta.x,
                        y: initialFrame.minY + canvasDelta.y
                    )
                    dragLocations[card.id] = currentOrigin

                    let now = ProcessInfo.processInfo.systemUptime
                    if now - lastDropTargetCheck >= 1.0 / 30.0 {
                        lastDropTargetCheck = now
                        let mouseCanvasPoint = viewport.screenToCanvas(value.location)
                        let drop = dragTargets?.drop(at: mouseCanvasPoint, frames: staticFrames, scale: viewport.zoomScale)
                        if hoverDrop != drop { hoverDrop = drop }
                    }
                }
            }
            .onEnded { value in
                defer {
                    NSCursor.arrow.set()
                    NSApp.keyWindow?.resetCursorRects()
                    dragTargets = nil
                    lastDropTargetCheck = 0
                }
                let point = viewport.screenToCanvas(value.location)
                let releaseFrames = displayFrames(layout: layoutResult)
                dragLocations[card.id] = nil
                // Start the return immediately. A successful move retargets
                // this same release snapshot when the model publishes its layout.
                settle(from: releaseFrames)
                if hypot(value.translation.width, value.translation.height) >= 4,
                   let drop = dragTargets?.drop(at: point, frames: staticFrames, scale: viewport.zoomScale) {
                    pendingDrop = previousFrames.isEmpty ? nil : card.id
                    onDropBranch?(card.id, drop, selectedMapLayerID, staticFrames)
                }
                draggingCardID = nil
                hoverDrop = nil
            }
    }

    private func drawConnectors(
        context: inout GraphicsContext,
        frames: [UUID: CGRect],
        visible: Set<UUID>,
        viewport: CanvasViewport,
        animating: Bool = false
    ) {
        let isSearching = isSearchActive && !searchQuery.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty

        let visibleRect = CGRect(origin: viewport.screenToCanvas(.zero),
                                 size: CGSize(width: viewport.viewportSize.width / viewport.zoomScale,
                                              height: viewport.viewportSize.height / viewport.zoomScale)).insetBy(dx: -12 / viewport.zoomScale, dy: -12 / viewport.zoomScale)
        // Transform the drawing context once, rather than copying every path.
        context.translateBy(x: viewport.panOffset.x, y: viewport.panOffset.y)
        context.scaleBy(x: viewport.zoomScale, y: viewport.zoomScale)
        let draggingID = draggingCardID
        for resting in branchGeometry {
            let moving = animating || (draggingID != nil && (draggingID == resting.sourceID || draggingID == resting.targetID))
            let branch = moving ? resting.moving(frames: frames) : resting
            guard branch.intersects(visibleRect) else { continue }
            let sourceMatch = isSearching && (cardIndex[branch.sourceID].map { MindMapSearchMatcher.matches(card: $0, query: searchQuery, scope: searchScope) } ?? false)
            let targetMatch = isSearching && (branch.targetID.flatMap { cardIndex[$0] }.map { MindMapSearchMatcher.matches(card: $0, query: searchQuery, scope: searchScope) } ?? false)
            let dimmed = isSearching && branch.targetID != nil && !sourceMatch && !targetMatch
            branch.draw(in: context, scale: viewport.zoomScale, dimmed: dimmed)
        }

        // Geometry is independent of pan/zoom. Rebuild only incident links while dragging or animating.
        let references = cachedReferences
        for link in references where visible.contains(link.sourceCardId) && visible.contains(link.targetCardId) {
            let moving = animating || (draggingID != nil && (draggingID == link.sourceCardId || draggingID == link.targetCardId))
            guard let geometry = moving
                ? ReferenceLinkGeometry.make(link: link, links: references, frames: frames)
                : referenceGeometry[link.id] else { continue }
            guard geometry.path.boundingBoxOfPath.insetBy(dx: -12, dy: -12).intersects(visibleRect) else { continue }
            geometry.draw(in: context, scale: viewport.zoomScale)

        }
    }

    @ViewBuilder
    private func scrollBars(proxy: GeometryProxy, frames: [UUID: CGRect]) -> some View {
        if !contentBounds.isNull {
            let movingBounds = dragLocations.reduce(contentBounds) { bounds, entry in
                guard let frame = frames[entry.key] else { return bounds }
                return bounds.union(frame)
            }
            let visible = CGRect(origin: viewport.screenToCanvas(.zero),
                                 size: CGSize(width: proxy.size.width / viewport.zoomScale,
                                              height: proxy.size.height / viewport.zoomScale))
            MapScrollbars(viewport: proxy.size, bounds: movingBounds, visible: visible,
                          hovering: isHoveringScrollbars) { origin in
                interruptMotion()
                viewport.panOffset = CGPoint(x: -origin.x * viewport.zoomScale,
                                             y: -origin.y * viewport.zoomScale)
            }
        }
    }

    public typealias ArrowDirection = MindMapKeyboard.ArrowDirection

    nonisolated public static func nextCardID(from currentID: UUID, direction: ArrowDirection, cards: [NoteCard],
                                             frames: [UUID: CGRect], visibleCardIDs: Set<UUID>) -> UUID? {
        MindMapKeyboard.nextCardID(from: currentID, direction: direction, cards: cards,
                                   frames: frames, visibleCardIDs: visibleCardIDs)
    }

    #if DEBUG
    public func debugPanController(_ controller: MindMapDebugPanController) -> Self {
        var copy = self
        copy.debugPanController = controller
        return copy
    }

    private func attachDebugPanController() {
        guard let controller = debugPanController else { return }
        let viewportState = _viewport
        let presentationRef = presentation
        let coastState = _coastTarget
        let previousPanState = _previousPanOffset
        controller.applyPan = { pan in
            coastState.wrappedValue = nil
            previousPanState.wrappedValue = nil
            viewportState.wrappedValue.panOffset = pan
        }
        controller.readViewport = {
            presentationRef.camera ?? viewportState.wrappedValue
        }
    }
    #endif
}

#if DEBUG
/// Test-only handle used by opt-in frame-cadence profiles to drive `viewport.panOffset` directly.
@MainActor
public final class MindMapDebugPanController {
    fileprivate var applyPan: ((CGPoint) -> Void)?
    fileprivate var readViewport: (() -> CanvasViewport)?

    public init() {}

    public var viewport: CanvasViewport? {
        readViewport?()
    }

    public func setPanOffset(_ panOffset: CGPoint) {
        applyPan?(panOffset)
    }
}
#endif

// Samples do not publish state. A gesture or second fold can take over at
// the displayed location without invalidating the full notebook each frame.
@MainActor private final class MapPresentation {
    var camera: CanvasViewport?
    var progress: CGFloat = 1
}

private struct MapPresentationLayer<Content: View>: View, @preconcurrency Animatable {
    var camera: CanvasViewport
    var previousPanOffset: CGPoint?
    var progress: CGFloat
    let sample: MapPresentation
    @ViewBuilder let content: (CanvasViewport, CGFloat) -> Content

    var animatableData: AnimatablePair<CGPoint.AnimatableData, AnimatablePair<CGFloat, CGFloat>> {
        get { .init(camera.panOffset.animatableData, .init(camera.zoomScale, progress)) }
        set {
            camera.panOffset.animatableData = newValue.first
            camera.zoomScale = newValue.second.first
            progress = newValue.second.second
        }
    }

    var body: some View {
        var displayed = camera
        if let previousPanOffset, progress < 0.9999 {
            displayed.panOffset = MindMapCanvasView.interpolatedPanOffset(
                from: previousPanOffset,
                to: camera.panOffset,
                progress: progress
            )
        }
        sample.camera = displayed
        sample.progress = progress
        // All descendants already have their presentation coordinates.
        return content(displayed, progress).transaction { $0.animation = nil }
    }
}

private struct ScrollWheelCatcherView: NSViewRepresentable {
    var menuOpen: Bool
    var interrupt: () -> Void
    var onContext: (CGPoint, Bool) -> Bool
    var onScroll: (CGFloat, CGFloat) -> Void
    var onZoom: ((CGFloat, CGPoint) -> Void)?

    func makeNSView(context: Context) -> ScrollMonitorNSView {
        let view = ScrollMonitorNSView()
        view.onScroll = onScroll
        view.onZoom = onZoom
        return view
    }

    func updateNSView(_ nsView: ScrollMonitorNSView, context: Context) {
        nsView.interrupt = interrupt
        nsView.onContext = onContext
        nsView.menuOpen = menuOpen
        nsView.onScroll = onScroll
        nsView.onZoom = onZoom
    }

    final class ScrollMonitorNSView: NSView {
        var menuOpen = false
        var interrupt: (() -> Void)?
        var onContext: ((CGPoint, Bool) -> Bool)?
        var onScroll: ((CGFloat, CGFloat) -> Void)?
        var onZoom: ((CGFloat, CGPoint) -> Void)?
        private var monitor: Any?

        override init(frame frameRect: NSRect) {
            super.init(frame: frameRect)
            self.focusRingType = .none
        }

        required init?(coder: NSCoder) {
            super.init(coder: coder)
            self.focusRingType = .none
        }

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            if window != nil {
                if monitor == nil {
                    monitor = NSEvent.addLocalMonitorForEvents(matching: [.scrollWheel, .rightMouseDown, .leftMouseDown]) { [weak self] event in
                        guard let self = self, let window = self.window, event.window == window else {
                            return event
                        }
                        let pointInView = self.convert(event.locationInWindow, from: nil)
                        if self.bounds.contains(pointInView) {
                            self.interrupt?()
                            // Read Command before a delayed title click can lose the modifier.
                            let command = event.type == .leftMouseDown && event.modifierFlags.contains(.command)
                            if event.type == .leftMouseDown && !command && !event.modifierFlags.contains(.control) { return event }
                            if event.type != .scrollWheel {
                                let point = CGPoint(x: pointInView.x, y: self.bounds.maxY - pointInView.y)
                                return self.onContext?(point, command) == true ? nil : event
                            }
                            if self.menuOpen { return event }
                            if event.modifierFlags.contains(.command) {
                                let dy = event.hasPreciseScrollingDeltas ? event.scrollingDeltaY : event.scrollingDeltaY * 12
                                if abs(dy) > 0.001 {
                                    let factor = CanvasViewport.scrollZoomFactor(deltaY: dy)
                                    self.onZoom?(factor, pointInView)
                                    return nil
                                }
                            } else {
                                let dx = event.hasPreciseScrollingDeltas ? event.scrollingDeltaX : event.scrollingDeltaX * 12
                                let dy = event.hasPreciseScrollingDeltas ? event.scrollingDeltaY : event.scrollingDeltaY * 12
                                if abs(dx) > 0.001 || abs(dy) > 0.001 {
                                    self.onScroll?(dx, dy)
                                    return nil
                                }
                            }
                        }
                        return event
                    }
                }
            }
        }

        override func viewWillMove(toWindow newWindow: NSWindow?) {
            super.viewWillMove(toWindow: newWindow)
            if newWindow == nil, let m = monitor {
                NSEvent.removeMonitor(m)
                monitor = nil
            }
        }
    }
}

private struct MindMapKeyboardHandler: ViewModifier {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    let selectedCardID: UUID?
    let blocksCardCommands: Bool
    let cards: [NoteCard]
    let frames: [UUID: CGRect]
    let visibleCardIDs: Set<UUID>
    let visibleCards: [NoteCard]
    let onDeleteCard: ((UUID) -> Void)?
    let onNewSibling: ((UUID) -> Void)?
    let onNewChild: ((UUID) -> Void)?
    let onEditCard: ((NoteCard) -> Void)?
    let onSelect: (NoteCard?) -> Void
    let onInterruptMotion: () -> Void
    @Binding var viewport: CanvasViewport

    func body(content: Content) -> some View {
        content
            .onKeyPress(.delete) {
                guard !blocksCardCommands else { return .ignored }
                if let id = selectedCardID {
                    onDeleteCard?(id)
                    return .handled
                }
                return .ignored
            }
            .onKeyPress(.return) {
                guard !blocksCardCommands else { return .ignored }
                if let id = selectedCardID {
                    onNewSibling?(id)
                    return .handled
                }
                return .ignored
            }
            .onKeyPress(.tab) {
                guard !blocksCardCommands else { return .ignored }
                if let id = selectedCardID {
                    onNewChild?(id)
                    return .handled
                }
                return .ignored
            }
            .onKeyPress(.space) {
                guard !blocksCardCommands else { return .ignored }
                if let id = selectedCardID, let card = cards.first(where: { $0.id == id }) {
                    onEditCard?(card)
                    return .handled
                }
                return .ignored
            }
            .onKeyPress(.rightArrow) {
                guard !blocksCardCommands else { return .ignored }
                if let curID = selectedCardID {
                    if let targetID = MindMapCanvasView.nextCardID(from: curID, direction: .right, cards: cards, frames: frames, visibleCardIDs: visibleCardIDs),
                       let targetCard = cards.first(where: { $0.id == targetID }) {
                        onSelect(targetCard)
                        return .handled
                    }
                } else if let first = visibleCards.first {
                    onSelect(first)
                    return .handled
                }
                return .ignored
            }
            .onKeyPress(.leftArrow) {
                guard !blocksCardCommands else { return .ignored }
                if let curID = selectedCardID {
                    if let targetID = MindMapCanvasView.nextCardID(from: curID, direction: .left, cards: cards, frames: frames, visibleCardIDs: visibleCardIDs),
                       let targetCard = cards.first(where: { $0.id == targetID }) {
                        onSelect(targetCard)
                        return .handled
                    }
                } else if let first = visibleCards.first {
                    onSelect(first)
                    return .handled
                }
                return .ignored
            }
            .onKeyPress(.downArrow) {
                guard !blocksCardCommands else { return .ignored }
                if let curID = selectedCardID {
                    if let targetID = MindMapCanvasView.nextCardID(from: curID, direction: .down, cards: cards, frames: frames, visibleCardIDs: visibleCardIDs),
                       let targetCard = cards.first(where: { $0.id == targetID }) {
                        onSelect(targetCard)
                        return .handled
                    }
                } else if let first = visibleCards.first {
                    onSelect(first)
                    return .handled
                }
                return .ignored
            }
            .onKeyPress(.upArrow) {
                guard !blocksCardCommands else { return .ignored }
                if let curID = selectedCardID {
                    if let targetID = MindMapCanvasView.nextCardID(from: curID, direction: .up, cards: cards, frames: frames, visibleCardIDs: visibleCardIDs),
                       let targetCard = cards.first(where: { $0.id == targetID }) {
                        onSelect(targetCard)
                        return .handled
                    }
                } else if let first = visibleCards.first {
                    onSelect(first)
                    return .handled
                }
                return .ignored
            }
            .onKeyPress { press in
                if press.modifiers.contains(.command) {
                    if press.characters == "+" || press.characters == "=" {
                        onInterruptMotion()
                        MotionTokens.withMotion(MotionTokens.camera, reduceMotion: reduceMotion || press.phase == .repeat) { viewport.zoomIn(factor: 1.20) }
                        return .handled
                    } else if press.characters == "-" {
                        onInterruptMotion()
                        MotionTokens.withMotion(MotionTokens.camera, reduceMotion: reduceMotion || press.phase == .repeat) { viewport.zoomOut(factor: 1.20) }
                        return .handled
                    } else if press.characters == "0" {
                        onInterruptMotion()
                        MotionTokens.withMotion(MotionTokens.camera, reduceMotion: reduceMotion || press.phase == .repeat) { viewport.zoomToFit(nodes: Array(frames.values)) }
                        return .handled
                    }
                }
                return .ignored
            }
    }
}
