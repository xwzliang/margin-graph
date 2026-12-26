import PDFKit
import SwiftUI

struct SavedPDFHighlight: Equatable {
  let card: NoteCard
  let segment: UUID?
  let lines: [HighlightRect]
  var emphasis: PassageEmphasisEdit? = nil

  var text: String {
    let passage = card.excerptSegments.first { $0.id == segment }?.text ?? card.highlightText
    return passage.isEmpty ? card.title : passage
  }
  func removal() -> HighlightResize? {
    guard let segment, card.excerptSegments.count > 1,
          card.excerptSegments.contains(where: { $0.id == segment }) else { return nil }
    var updated = card
    updated.setPassages(card.excerptSegments.filter { $0.id != segment })
    return HighlightResize(before: card, after: updated)
  }

  var deleteLabel: String { segment == nil ? "Delete Note" : "Delete Passage" }
}

/// A secondary click targets the passage under the pointer. A touch user
/// opens the same menu from the saved passage strip.
struct PDFNoteMenu: View {
  struct Target {
    let highlight: SavedPDFHighlight
    let anchor: CGPoint
  }

  let target: Target
  let viewport: CGRect
  let dismiss: () -> Void
  let perform: (PDFNoteAction) -> Void
  @Environment(\.pdfGrip) private var grip
  @State private var height: CGFloat = 0

  static func frame(in bounds: CGRect, grip: PDFPaneGrip?, anchor: CGPoint, height: CGFloat) -> CGRect {
    var area = bounds
    if let grip {
      let occupied = grip.frame(in: bounds)
      if !occupied.isNull {
        switch grip {
        case .bottom: area.size.height -= occupied.height
        case .side(_, let leading, _):
          area.size.width -= occupied.width
          if leading { area.origin.x += occupied.width }
        }
      }
    }
    guard area.width >= 56, area.height >= 56 else { return .zero }
    let safe = area.insetBy(dx: 6, dy: 6)
    let width = min(236, safe.width)
    let h = min(height, safe.height)
    let x = min(max(safe.minX, anchor.x), safe.maxX - width)
    let above = anchor.y - 6 - h
    let below = anchor.y + 6
    let y = below + h <= safe.maxY || above < safe.minY ? below : above
    return CGRect(x: x, y: min(max(safe.minY, y), safe.maxY - h), width: width, height: h)
  }

  var body: some View {
    let note = target.highlight
    let actions = PDFNoteAction.actions(for: note.card, segment: note.segment)
    // The menu stays in the PDF viewport, but dismissal owns the whole
    // notebook, including the map, tabs, toolbars and split divider.
    let anchor = CGPoint(x: viewport.minX + target.anchor.x, y: viewport.minY + target.anchor.y)
    let frame = Self.frame(in: viewport, grip: grip, anchor: anchor, height: height > 0 ? height : viewport.height)
    ZStack(alignment: .topLeading) {
      Button(action: dismiss) { Color.clear.contentShape(Rectangle()) }
        .buttonStyle(.plain).accessibilityLabel("Close PDF note menu")
        .keyboardShortcut(.cancelAction)
      ScrollView {
        VStack(spacing: 0) {
          ForEach(actions, id: \.self) { action in
            if action == .edit { Divider() }
            let destructive = action == .deleteNote || action == .deleteSegment
            Button(role: destructive ? .destructive : nil) {
              dismiss()
              perform(action)
            } label: {
              Text(action.rawValue)
                .foregroundStyle(destructive ? Color.red : Color.primary)
                .multilineTextAlignment(.leading)
                .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
                .padding(.horizontal, 12).contentShape(Rectangle())
            }.buttonStyle(.plain)
          }
        }.onGeometryChange(for: CGFloat.self, of: { $0.size.height }) { height = $0 }
      }
      .scrollBounceBehavior(.basedOnSize)
      .accessibilityIdentifier("PDF note menu")
      .accessibilityAddTraits(.isModal)
      .accessibilityAction(.escape, dismiss)
      .frame(width: frame.width, height: frame.height)
      .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 12))
      .clipShape(RoundedRectangle(cornerRadius: 12))
      .shadow(color: .black.opacity(0.22), radius: 5, y: 2)
      .offset(x: frame.minX, y: frame.minY)
    }
  }
}

/// Passive window-level touch observer that tracks active fingers without
/// interfering with or being prevented by PDFKit / UIKit selection gestures.
private final class SelectionTouchObserver: UIGestureRecognizer, UIGestureRecognizerDelegate {
  private var activeTouches = NSHashTable<UITouch>.weakObjects()
  private func pruneStaleTouches() {
    for touch in activeTouches.allObjects where touch.phase == .ended || touch.phase == .cancelled {
      activeTouches.remove(touch)
    }
  }
  var hasActiveTouches: Bool {
    pruneStaleTouches()
    return activeTouches.anyObject != nil
  }
  var shouldIgnoreTouch: ((UITouch) -> Bool)?
  var onTouchesBegan: (() -> Void)?
  var onTouchesMoved: (() -> Void)?
  var onTouchesEnded: (() -> Void)?

  override init(target: Any?, action: Selector?) {
    super.init(target: target, action: action)
    cancelsTouchesInView = false
    delaysTouchesBegan = false
    delaysTouchesEnded = false
    delegate = self
  }

  override func canPrevent(_ preventedGestureRecognizer: UIGestureRecognizer) -> Bool { false }
  override func canBePrevented(by preventingGestureRecognizer: UIGestureRecognizer) -> Bool { false }

  override func reset() {
    super.reset()
    activeTouches.removeAllObjects()
  }

  override func touchesBegan(_ touches: Set<UITouch>, with event: UIEvent) {
    pruneStaleTouches()
    let hasFreshBegin = touches.contains { $0.phase == .began }
    for touch in touches { activeTouches.add(touch) }
    super.touchesBegan(touches, with: event)
    if hasFreshBegin { onTouchesBegan?() }
  }

  override func touchesMoved(_ touches: Set<UITouch>, with event: UIEvent) {
    pruneStaleTouches()
    for touch in touches { activeTouches.add(touch) }
    super.touchesMoved(touches, with: event)
    onTouchesMoved?()
  }

  override func touchesEnded(_ touches: Set<UITouch>, with event: UIEvent) {
    for touch in touches { activeTouches.remove(touch) }
    pruneStaleTouches()
    super.touchesEnded(touches, with: event)
    if !hasActiveTouches {
      onTouchesEnded?()
    }
  }

  override func touchesCancelled(_ touches: Set<UITouch>, with event: UIEvent) {
    for touch in touches { activeTouches.remove(touch) }
    pruneStaleTouches()
    super.touchesCancelled(touches, with: event)
    if !hasActiveTouches {
      onTouchesEnded?()
    }
  }

  func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer, shouldReceive touch: UITouch) -> Bool {
    shouldIgnoreTouch?(touch) != true
  }

  func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer,
                         shouldRecognizeSimultaneouslyWith otherGestureRecognizer: UIGestureRecognizer) -> Bool {
    true
  }
}

/// Owns only the action strip. The rest of the viewport passes hits to PDFKit.
@MainActor final class PDFSelectionBar: UIView {
  private let pdf: PDFView
  private let strip = UIScrollView()
  var grip: PDFPaneGrip? {
    didSet { if oldValue != grip { setNeedsLayout() } }
  }
  private let pill = CAShapeLayer()
  private let tint = CAShapeLayer()
  private let endpoints = CAShapeLayer()
  private weak var documentScroll: UIScrollView?
  private var observations: [NSKeyValueObservation] = []
  private struct CommandKey: Hashable {
    let arrangement: PDFSelectionCommands.Arrangement
    let showingSaved: Bool
    let hasTarget: Bool
    let canEmphasize: Bool
    let selectedColor: Int?
    let hasText: Bool
    let deleteLabel: String
    let documentOnly: Bool
    let largeTargets: Bool
    let hasNoteMenu: Bool
  }
  private var buttons: UIView?
  private var rows: [CommandKey: UIView] = [:]
  private let maxCachedRows = 24
  private var isSettingDragSelection = false
  private let inset = PDFPassageStyle.horizontalPadding - PDFPassageStyle.itemSpacing / 2
  private var hasSelectedCard = false
  private var canEmphasize = false
  private var saved: SavedPDFHighlight?
  private var showingSaved = false
  private var savedAction: ((SavedPDFHighlight, PDFSelectionCommand) -> Void)?
  var noteMenu: ((SavedPDFHighlight, CGPoint) -> Void)?
  var documentOnly = false {
    didSet {
      guard oldValue != documentOnly else { return }
      strip.layer.cornerRadius = documentOnly ? 9 : PDFPassageStyle.radius
      setNeedsLayout()
    }
  }
  private var pageBounds: [(PDFPage, CGRect)] = []
  private var isFindMatch = false
  private var perform: ((PDFSelectionCommand) -> Void)?
  private var covers: (([HighlightRect]) -> Bool)?
  private var selectionLines: [HighlightRect] = []
  private let handles: HighlightHandles
  private var passage: HighlightPassage?
  private var draggedLines: [HighlightRect] { (pdf as? NotebookPDFView)?.draggedLines ?? [] }
  private let touchObserver = SelectionTouchObserver()
  private weak var observedWindow: UIWindow?
  private var isAdjustingSelection = false
  private var handleAdjusting = false
  private var suppressToolbarForCurrentTouch = false
  private var isClearingSuppressedSelection = false
  private var isSnappingTrailingPunctuation = false
  private var lastSelectionChangeTime: TimeInterval = 0
  private var lastMenuDismissTime: TimeInterval = 0
  private var settleTask: Task<Void, Never>?

  // Ask before PDFKit resizes. A selected card may be several pages away
  // after manual scrolling, so only preserve a passage actually in view.
  // A note menu hides the strip without hiding the passage it targets.
  var visiblePassage: (page: PDFPage, rect: CGRect)? {
    for (page, rect) in pageBounds.reversed() where page.document === pdf.document {
      let visible = pdf.convert(rect, from: page).intersection(pdf.bounds)
      if !visible.isEmpty { return (page, pdf.convert(visible, to: page)) }
    }
    return nil
  }

  // PDFKit can publish a programmatic selection without painting it on
  // iOS. Keep this tint tied to the passage, separate from Find's markers.
  func setDragSelection(_ selection: PDFSelection) {
    guard let reader = pdf as? NotebookPDFView, let document = pdf.document,
          selection.pages.allSatisfy({ $0.document === document }) else { return }
    let lines = PDFHighlightResolver.lineRects(from: selection, document: document)
    guard !lines.isEmpty else { return }
    settleTask?.cancel()
    settleTask = nil
    isAdjustingSelection = false
    suppressToolbarForCurrentTouch = false
    reader.draggedLines = lines
    isSettingDragSelection = true
    reader.setCurrentSelection(selection, animate: false)
    isSettingDragSelection = false
    refreshSelection(force: false)
    layoutIfNeeded()
  }

  init(pdf: PDFView, handles: HighlightHandles) {
    self.pdf = pdf
    self.handles = handles
    super.init(frame: .zero)
    handles.selectionBar = self
    isHidden = true
    clipsToBounds = true
    let blue = UIColor(MarginNoteTheme.cursorBlue)
    endpoints.strokeColor = blue.cgColor
    endpoints.lineWidth = 2
    endpoints.fillColor = blue.cgColor
    layer.addSublayer(tint)
    layer.addSublayer(endpoints)
    // Keep the Mac pill and its shadow independent of the scroll view's
    // clipping and the taller touch targets.
    pill.fillColor = UIColor(PDFPassageStyle.background).cgColor
    pill.shadowColor = UIColor.black.cgColor
    pill.shadowOpacity = 0.35
    pill.shadowRadius = PDFPassageStyle.shadowRadius
    pill.shadowOffset = CGSize(width: 0, height: PDFPassageStyle.shadowY)
    pill.actions = ["path": NSNull(), "shadowPath": NSNull(), "hidden": NSNull()]
    layer.addSublayer(pill)
    strip.layer.cornerRadius = PDFPassageStyle.radius
    strip.contentInsetAdjustmentBehavior = .never
    strip.indicatorStyle = .white
    strip.showsVerticalScrollIndicator = false
    strip.accessibilityIdentifier = "PDF selection actions"
    addSubview(strip)
    registerForTraitChanges([UITraitPreferredContentSizeCategory.self]) { (bar: PDFSelectionBar, _) in
      bar.accessibilityChanged()
    }
    for name in [UIAccessibility.voiceOverStatusDidChangeNotification,
                 UIAccessibility.switchControlStatusDidChangeNotification,
                 UIAccessibility.assistiveTouchStatusDidChangeNotification] {
      NotificationCenter.default.addObserver(self, selector: #selector(accessibilityChanged), name: name, object: nil)
    }
    NotificationCenter.default.addObserver(self, selector: #selector(selectionChanged),
                                           name: .PDFViewSelectionChanged, object: pdf)
    NotificationCenter.default.addObserver(self, selector: #selector(selectionChanged),
                                           name: .PDFViewDocumentChanged, object: pdf)
    touchObserver.shouldIgnoreTouch = { [weak self] touch in
      guard let self else { return false }
      if !self.strip.isHidden && self.strip.bounds.contains(touch.location(in: self.strip)) {
        return true
      }
      return !self.pdf.bounds.contains(touch.location(in: self.pdf))
    }
    touchObserver.onTouchesBegan = { [weak self] in
      self?.suppressToolbarForCurrentTouch = false
    }
    touchObserver.onTouchesMoved = { [weak self] in
      self?.handleTouchesMoved()
    }
    touchObserver.onTouchesEnded = { [weak self] in
      self?.handleTouchesEnded()
    }
  }

  private var lastReportedToolbarFrame: CGRect = .null

  private func reportToolbarFrame(_ body: CGRect?) {
    let globalRect: CGRect
    if let body, let window, !body.isEmpty, !body.isNull {
      globalRect = convert(body, to: window)
    } else {
      globalRect = .null
    }
    guard globalRect != lastReportedToolbarFrame else { return }
    lastReportedToolbarFrame = globalRect
    NotebookDivider.FloatingToolbarOverlay.post(
      source: "pdf",
      frame: globalRect,
      cornerRadius: PDFPassageStyle.radius
    )
  }

  override func didMoveToWindow() {
    super.didMoveToWindow()
    if observedWindow !== window {
      observedWindow?.removeGestureRecognizer(touchObserver)
      observedWindow = window
      window?.addGestureRecognizer(touchObserver)
    }
    if window == nil {
      settleTask?.cancel()
      settleTask = nil
      isAdjustingSelection = false
      suppressToolbarForCurrentTouch = false
      reportToolbarFrame(nil)
    }
  }

  var isVisible: Bool { !isHidden }
  var isSuppressedForTesting: Bool { suppressToolbarForCurrentTouch }

  func suppressCurrentTouch() {
    suppressToolbarForCurrentTouch = true
    dismissImmediately()
  }

  func clearSuppression() {
    suppressToolbarForCurrentTouch = false
  }

  func dismissImmediately() {
    settleTask?.cancel()
    settleTask = nil
    isAdjustingSelection = false
    strip.isHidden = true
    pill.isHidden = true
    isHidden = true
    tint.path = nil
    endpoints.path = nil
    handles.setTargetBrackets(nil)
    handles.update(nil)
    reportToolbarFrame(nil)
  }

  func setAdjustingSelection(_ adjusting: Bool) {
    handleAdjusting = adjusting
    if adjusting {
      settleTask?.cancel()
      settleTask = nil
      isAdjustingSelection = true
      strip.isHidden = true
      pill.isHidden = true
      reportToolbarFrame(nil)
    } else {
      isAdjustingSelection = false
      setNeedsLayout()
    }
  }

  private func hasActiveSelectionGesture() -> Bool {
    hasActiveSelectionGesture(in: pdf)
  }

  private func hasActiveSelectionGesture(in view: UIView) -> Bool {
    if view === self || view === strip { return false }
    let touchesActive = touchObserver.hasActiveTouches
    if let recognizers = view.gestureRecognizers {
      for recognizer in recognizers where recognizer !== touchObserver {
        guard recognizer.state == .began || recognizer.state == .changed else { continue }
        if recognizer is UIPinchGestureRecognizer { continue }
        if let scroll = view as? UIScrollView, recognizer === scroll.panGestureRecognizer { continue }
        // Ignore phantom long-press or pan recognizers that remain stuck after all fingers lift.
        if !touchesActive && recognizer.numberOfTouches == 0 {
          if recognizer is UILongPressGestureRecognizer || recognizer is UIPanGestureRecognizer { continue }
        }
        return true
      }
    }
    for subview in view.subviews {
      if hasActiveSelectionGesture(in: subview) { return true }
    }
    return false
  }

  private func dismissSystemEditMenuIfNeeded(force: Bool = false) {
    let now = ProcessInfo.processInfo.systemUptime
    guard force || now - lastMenuDismissTime >= 0.15 else { return }
    lastMenuDismissTime = now
    (pdf as? NotebookPDFView)?.dismissSystemEditMenu()
  }

  private func handleTouchesMoved() {
    guard !suppressToolbarForCurrentTouch,
          !showingSaved, !selectionLines.isEmpty, !isAdjustingSelection,
          touchObserver.hasActiveTouches else { return }
    if hasActiveSelectionGesture() {
      isAdjustingSelection = true
      strip.isHidden = true
      pill.isHidden = true
      reportToolbarFrame(nil)
      scheduleSelectionSettle()
    }
  }

  private func handleTouchesEnded() {
    guard !suppressToolbarForCurrentTouch else { return }
    guard isAdjustingSelection, !handleAdjusting else { return }
    if !hasActiveSelectionGesture() {
      settleTask?.cancel()
      settleTask = nil
      isAdjustingSelection = false
      if !snapTrailingPunctuationIfNeeded() {
        refreshSelection(force: false)
      }
      dismissSystemEditMenuIfNeeded(force: true)
      setNeedsLayout()
      layoutIfNeeded()
    } else {
      scheduleSelectionSettle()
    }
  }

  @discardableResult
  private func snapTrailingPunctuationIfNeeded() -> Bool {
    guard !showingSaved, draggedLines.isEmpty, !isFindMatch,
          let reader = pdf as? NotebookPDFView,
          let current = reader.readableSelection(reader.currentSelection),
          let extended = PDFHighlightResolver.includingTrailingSentencePunctuation(current) else {
      return false
    }
    isSnappingTrailingPunctuation = true
    reader.setCurrentSelection(extended, animate: false)
    isSnappingTrailingPunctuation = false
    refreshSelection(force: false)
    return true
  }

  private func scheduleSelectionSettle() {
    guard settleTask == nil else { return }
    let startedAt = ProcessInfo.processInfo.systemUptime
    settleTask = Task { @MainActor [weak self] in
      defer { self?.settleTask = nil }
      while !Task.isCancelled {
        try? await Task.sleep(nanoseconds: 25_000_000)
        guard !Task.isCancelled, let self else { return }
        let now = ProcessInfo.processInfo.systemUptime
        let touchesActive = self.touchObserver.hasActiveTouches
        let busy = self.handleAdjusting || touchesActive || self.hasActiveSelectionGesture()
        let quiet = now - self.lastSelectionChangeTime >= 0.03
        // Safety valve: never stay stuck waiting on a phantom recognizer after all fingers lift.
        let timedOutWithoutTouches = !self.handleAdjusting && !touchesActive && now - max(startedAt, self.lastSelectionChangeTime) >= 0.25
        if (!busy && quiet) || timedOutWithoutTouches {
          self.isAdjustingSelection = false
          if !self.snapTrailingPunctuationIfNeeded() {
            self.refreshSelection(force: false)
          }
          self.dismissSystemEditMenuIfNeeded(force: true)
          self.setNeedsLayout()
          self.layoutIfNeeded()
          return
        }
      }
    }
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError() }

  func configure(hasSelectedCard: Bool, covers: (([HighlightRect]) -> Bool)?, perform: ((PDFSelectionCommand) -> Void)?,
                 passage: HighlightPassage? = nil,
                 saved: SavedPDFHighlight? = nil, savedAction: ((SavedPDFHighlight, PDFSelectionCommand) -> Void)? = nil) {
    let changed = self.hasSelectedCard != hasSelectedCard || self.saved != saved || (self.perform == nil) != (perform == nil)
    let targetChanged = self.saved?.card.id != saved?.card.id || self.saved?.segment != saved?.segment
    // Saved command callbacks read the current target at invocation. Keep
    // their measured arrangements while only the target and anchors change.
    // Emphasis actions capture the mark itself and must be rebuilt.
    let reuseCommands = showingSaved && self.saved?.emphasis == nil && saved?.emphasis == nil
      && self.saved?.card.colorIndex == saved?.card.colorIndex
      && self.saved?.deleteLabel == saved?.deleteLabel && self.saved?.text.isEmpty == saved?.text.isEmpty
    self.perform = perform
    self.passage = passage
    self.covers = covers
    self.saved = saved
    self.savedAction = savedAction
    self.hasSelectedCard = hasSelectedCard
    if changed { refreshSelection(force: !reuseCommands, resetScroll: targetChanged) }
    else {
      updateHandles()
      if !pageBounds.isEmpty { updateButtons(force: false) }
    }
  }

  private func updateHandles() {
    // Keep crisp target brackets around the previously selected card while
    // selecting new text (matching macOS), so "As title" / "Add note" /
    // "Merge" clearly target that card.
    if perform == nil {
      handles.setTargetBrackets(nil)
      handles.update(nil)
    } else if selectionLines.isEmpty {
      handles.setTargetBrackets(nil)
      handles.update(passage.map(HighlightHandles.Target.saved))
    } else if selectionLines == draggedLines {
      handles.setTargetBrackets(hasSelectedCard ? passage?.lines : nil)
      handles.update(.draft(selectionLines))
    } else {
      handles.setTargetBrackets(hasSelectedCard ? passage?.lines : nil)
      handles.update(nil)
    }
  }

  @objc private func selectionChanged() {
    if isSnappingTrailingPunctuation || isSettingDragSelection { return }
    if suppressToolbarForCurrentTouch {
      settleTask?.cancel()
      settleTask = nil
      isAdjustingSelection = false
      strip.isHidden = true
      pill.isHidden = true
      isHidden = true
      reportToolbarFrame(nil)
      if !isClearingSuppressedSelection, let reader = pdf as? NotebookPDFView, reader.currentSelection != nil {
        isClearingSuppressedSelection = true
        reader.clearSelectionImmediately()
        isClearingSuppressedSelection = false
      }
      return
    }
    let activeGesture = touchObserver.hasActiveTouches || hasActiveSelectionGesture()
    if activeGesture {
      isAdjustingSelection = true
      strip.isHidden = true
      pill.isHidden = true
      reportToolbarFrame(nil)
      lastSelectionChangeTime = ProcessInfo.processInfo.systemUptime
      // Defer expensive line-rect extraction & footer filtering until the finger lifts,
      // avoiding main-thread drag lag on iOS. Keep selection cleared cleanly if empty.
      if pdf.currentSelection == nil && draggedLines.isEmpty {
        refreshSelection(force: false)
        return
      }
      dismissSystemEditMenuIfNeeded()
      scheduleSelectionSettle()
      return
    }
    refreshSelection(force: false)
    guard !showingSaved, !selectionLines.isEmpty else {
      settleTask?.cancel()
      settleTask = nil
      isAdjustingSelection = false
      return
    }
    dismissSystemEditMenuIfNeeded(force: true)
  }

  private func refreshSelection(force: Bool, resetScroll: Bool = false) {
    let wasSaved = showingSaved
    pageBounds = []
    isFindMatch = false
    selectionLines = []
    if perform != nil, let document = pdf.document, let selection = pdf.readableSelection(pdf.currentSelection) {
      pageBounds = selection.pages.compactMap { page in
        guard page.document === document else { return nil }
        let rect = selection.bounds(for: page)
        return rect.isEmpty || rect.isInfinite || rect.isNull ? nil : (page, rect)
      }
      if !pageBounds.isEmpty {
        selectionLines = PDFHighlightResolver.lineRects(from: selection, document: document)
        if let marker = pdf.highlightedSelections?.first, marker.pages == selection.pages {
          isFindMatch = pageBounds.allSatisfy { marker.bounds(for: $0.0) == $0.1 }
        }
      }
    }
    if perform != nil && !handleAdjusting && draggedLines != selectionLines { (pdf as? NotebookPDFView)?.draggedLines = [] }
    updateHandles()
    showingSaved = selectionLines.isEmpty && saved != nil && savedAction != nil
    if showingSaved, let saved, let document = pdf.document {
      let expandCrop = saved.emphasis == nil && saved.card.highlightPicHash != nil && passage == nil
      let lines = expandCrop ? PDFHighlightResolver.expandBlockRectsIfNeeded(saved.lines, in: document) : saved.lines
      pageBounds = lines.compactMap { line in document.page(at: line.page).map { ($0, line.bounds) } }
    }
    guard perform != nil, !pageBounds.isEmpty else {
      settleTask?.cancel()
      settleTask = nil
      isAdjustingSelection = false
      isHidden = true
      reportToolbarFrame(nil)
      observations = []
      documentScroll = nil
      return
    }
    // The action view has stable identity while the selection moves or the reader redraws.
    strip.accessibilityValue = showingSaved ? saved?.card.heading : nil
    strip.accessibilityIdentifier = showingSaved
      ? (saved?.emphasis == nil ? "Saved PDF highlight actions" : "PDF emphasis actions")
      : "PDF selection actions"
    if !isAdjustingSelection {
      updateButtons(force: force || wasSaved != showingSaved)
    }
    if resetScroll || !showingSaved || !wasSaved { strip.contentOffset = .zero }
    setNeedsLayout()
    isHidden = false
  }

  @objc private func accessibilityChanged() {
    rows.removeAll()
    if !pageBounds.isEmpty { updateButtons(force: true) }
  }

  private func updateButtons(force: Bool) {
    let emphasis = showingSaved || covers?(selectionLines) == true
    guard force || buttons == nil || canEmphasize != emphasis else { return }
    canEmphasize = emphasis
    setNeedsLayout()
  }

  // Measure and cache command rows by state key. Closures read live selection
  // and saved-highlight state at tap time so switching highlights, colors, or
  // panes avoids rebuilding UIHostingConfiguration synchronously.
  private func controls(_ arrangement: PDFSelectionCommands.Arrangement) -> UIView {
    let emphasis = canEmphasize
    let largeTargets = traitCollection.preferredContentSizeCategory.isAccessibilityCategory
      || UIAccessibility.isVoiceOverRunning || UIAccessibility.isSwitchControlRunning || UIAccessibility.isAssistiveTouchRunning
    let isEmphasis = showingSaved && saved?.emphasis != nil
    let key = CommandKey(
      arrangement: arrangement,
      showingSaved: showingSaved,
      hasTarget: hasSelectedCard || emphasis,
      canEmphasize: emphasis,
      selectedColor: showingSaved ? saved?.card.colorIndex : nil,
      hasText: !showingSaved || saved?.text.isEmpty == false,
      deleteLabel: saved?.deleteLabel ?? "Delete Note",
      documentOnly: documentOnly,
      largeTargets: largeTargets,
      hasNoteMenu: showingSaved && noteMenu != nil
    )
    if !isEmphasis, let cached = rows[key] {
      return cached
    }
    let view = UIHostingConfiguration {
      if showingSaved, let saved, let mark = saved.emphasis {
        PDFEmphasisCommands(phrase: mark.phrase,
                            lookUp: { [weak self] in self?.savedAction?(saved, .lookUp) },
                            speak: { [weak self] in self?.savedAction?(saved, .speak) },
                            research: { [weak self] in self?.savedAction?(saved, .research) },
                            delete: { [weak self] in self?.savedAction?(saved, .delete) },
                            documentOnly: documentOnly)
      } else {
        PDFSelectionCommands(hasTarget: key.hasTarget, canEmphasize: key.canEmphasize,
          selectedColor: key.selectedColor, hasText: key.hasText,
          deleteLabel: key.deleteLabel, arrangement: arrangement, largeTargets: largeTargets,
          documentOnly: documentOnly,
          showNoteMenu: key.hasNoteMenu ? { [weak self] in
            guard let self, self.showingSaved, let saved = self.saved else { return }
            self.noteMenu?(saved, CGPoint(x: self.strip.frame.maxX, y: self.strip.frame.midY))
          } : nil) { [weak self] action in
          guard let self else { return }
          if self.showingSaved, let saved = self.saved { self.savedAction?(saved, action) }
          else { self.perform?(action) }
        }
      }
    }.margins(.all, 0).makeContentView()
    let size = view.systemLayoutSizeFitting(UIView.layoutFittingCompressedSize)
    view.frame = CGRect(origin: CGPoint(x: inset, y: 0), size: size)
    if !isEmphasis {
      if rows.count >= maxCachedRows { rows.removeAll() }
      rows[key] = view
    }
    return view
  }

  override func layoutSubviews() {
    super.layoutSubviews()
    guard !isHidden, !pageBounds.isEmpty else { return }
    if let scroll = pdf.documentView?.enclosingScroll, documentScroll !== scroll {
      documentScroll = scroll
      observations = [scroll.observe(\.contentOffset) { [weak self] _, _ in
        MainActor.assumeIsolated { self?.setNeedsLayout() }
      }, scroll.observe(\.zoomScale) { [weak self] _, _ in
        MainActor.assumeIsolated { self?.setNeedsLayout() }
      }]
    }
    drawPassage(showingSaved ? saved?.emphasis : nil)
    if isAdjustingSelection || handleAdjusting {
      strip.isHidden = true
      pill.isHidden = true
      reportToolbarFrame(nil)
      return
    }
    let visible = pageBounds.compactMap { page, rect -> CGRect? in
      guard page.document === pdf.document else { return nil }
      let part = convert(pdf.convert(rect, from: page), from: pdf).intersection(bounds)
      return part.isEmpty ? nil : part
    }
    func knob(_ first: Bool) -> CGPoint? {
      guard let center = handles.knobGeometry(first: first)?.center else { return nil }
      let point = convert(center, from: handles)
      return bounds.contains(point) ? point : nil
    }
    let start = knob(true), end = knob(false)
    let obstacle = grip?.frame(in: bounds) ?? .null
    func place(_ size: CGSize) -> Placement? {
      guard let first = visible.first, let last = visible.last else { return nil }
      return Self.placement(in: bounds, first: first, last: last, size: size,
                            underline: showingSaved && saved?.emphasis != nil, startKnob: start, endKnob: end,
                            avoiding: obstacle, isFindMatch: isFindMatch)
    }
    func size(_ view: UIView) -> CGSize {
      CGSize(width: view.bounds.width + 2 * inset, height: view.bounds.height)
    }
    var view = controls(.inline)
    guard var placement = place(size(view)) else {
      strip.isHidden = true
      pill.isHidden = true
      reportToolbarFrame(nil)
      return
    }
    // Keep the Mac row whenever possible. Multirow actions must fit beside
    // the passage, never over the selection or its drag handles. In a short
    // viewport retain the scrolling row, as for saved highlights.
    if !showingSaved, size(view).width > placement.frame.width {
      for arrangement in PDFSelectionCommands.Arrangement.allCases.dropFirst() {
        let candidate = controls(arrangement)
        let measured = size(candidate)
        guard let wrapped = place(measured), arrangement == .compact || wrapped.edge != nil else { break }
        if measured.width <= wrapped.frame.width {
          view = candidate
          placement = wrapped
          break
        }
      }
    }
    if buttons !== view {
      buttons?.removeFromSuperview()
      buttons = view
      strip.addSubview(view)
      strip.contentSize = size(view)
    }
    strip.frame = placement.frame
    strip.isHidden = false
    // A wider pane may fit the entire row after a horizontal swipe.
    let maxOffset = max(0, strip.contentSize.width - strip.bounds.width)
    if !strip.isDragging && !strip.isDecelerating && strip.contentOffset.x > maxOffset {
      strip.contentOffset.x = maxOffset
    }
    let rowHeight: CGFloat = documentOnly ? 48 : 44
    let visualPillHeight: CGFloat = documentOnly ? 46 : PDFPassageStyle.pillHeight
    let cornerRadius: CGFloat = documentOnly ? 9 : PDFPassageStyle.radius
    let body = strip.frame.insetBy(dx: 0, dy: max(0, (rowHeight - visualPillHeight) / 2))
    let path = UIBezierPath(roundedRect: body, cornerRadius: cornerRadius)
    if let edge = placement.edge {
      let below = edge == placement.frame.minY
      let y = below ? body.minY : body.maxY
      let height = PDFPassageStyle.arrowHeight
      let x = placement.anchor
      path.move(to: CGPoint(x: x - height, y: y))
      path.addLine(to: CGPoint(x: x, y: y + (below ? -height : height)))
      path.addLine(to: CGPoint(x: x + height, y: y))
      path.close()
    }
    pill.path = path.cgPath
    pill.shadowPath = path.cgPath
    pill.isHidden = false
    reportToolbarFrame(body)
  }

  private func drawPassage(_ edit: PassageEmphasisEdit?) {
    CATransaction.begin()
    CATransaction.setDisableActions(true)
    defer { CATransaction.commit() }
    let lines = edit?.phraseLines ?? draggedLines
    guard !lines.isEmpty, let document = pdf.document else {
      tint.path = nil
      endpoints.path = nil
      return
    }
    tint.fillColor = UIColor(edit == nil ? MarginNoteTheme.pdfDraftColor : MarginNoteTheme.cursorBlue.opacity(0.35)).cgColor
    let fill = CGMutablePath()
    let markers = CGMutablePath()
    for (index, line) in lines.enumerated() {
      guard let page = document.page(at: line.page) else { continue }
      let rect = convert(pdf.convert(line.bounds, from: page), from: pdf)
      if rect.intersects(bounds) { fill.addRect(rect) }
      guard edit != nil else { continue }
      for first in [true, false] where first ? index == 0 : index == lines.count - 1 {
        let x = first ? line.bounds.minX : line.bounds.maxX
        func point(_ y: CGFloat) -> CGPoint {
          convert(pdf.convert(CGPoint(x: x, y: y), from: page), from: pdf)
        }
        let tip = point(first ? line.bounds.maxY : line.bounds.minY)
        markers.move(to: tip)
        markers.addLine(to: point(first ? line.bounds.minY : line.bounds.maxY))
        markers.addEllipse(in: CGRect(x: tip.x - 2, y: tip.y - 2, width: 4, height: 4))
      }
    }
    tint.path = fill
    endpoints.path = markers
  }

  typealias Placement = (frame: CGRect, edge: CGFloat?, anchor: CGFloat)

  static func placement(in bounds: CGRect, first: CGRect, last: CGRect, size: CGSize,
                        underline: Bool = false, startKnob: CGPoint? = nil, endKnob: CGPoint? = nil,
                        avoiding grip: CGRect = .null, isFindMatch: Bool = false)
    -> Placement? {
    let safe = bounds.insetBy(dx: 4, dy: 4)
    let width = min(safe.width, size.width)
    let height = size.height
    guard width >= 44, height > 0, height <= safe.height else { return nil }
    // Keep the scrolling hit area clear of each knob's full touch target.
    // Native selections have their own menu and handles. Dotted emphasis
    // prefers the space above the marked phrase.
    let gap: CGFloat = underline ? 8 : 23
    let below = max(last.maxY, endKnob.map { $0.y + 22 } ?? (last.maxY + gap))
    let above = min(first.minY, startKnob.map { $0.y - 22 } ?? (first.minY - gap)) - height
    // Use the Mac margins where they fit, then spend that space on actions.
    let left = min(10, (bounds.width - width) / 2)
    let right = min(18, bounds.width - width - left)
    let blocked = grip.isNull ? CGRect.null : grip.insetBy(dx: -4, dy: -1)
    enum Side { case above, below, docked }
    func row(_ side: Side, allowScroll: Bool) -> Placement? {
      let y: CGFloat, anchor: CGFloat
      switch side {
      case .above: y = above; anchor = startKnob?.x ?? first.midX
      case .below: y = below; anchor = endKnob?.x ?? last.midX
      case .docked: y = safe.maxY - height; anchor = safe.midX
      }
      guard y >= safe.minY, y + height <= safe.maxY else { return nil }
      let x = min(max(bounds.minX + left, anchor - width / 2), bounds.maxX - right - width)
      var frame = CGRect(x: x, y: y, width: width, height: height)
      if frame.intersects(blocked) {
        // Slide beside the grip first. If the row needs the whole width,
        // move away from the passage, never across its handles.
        let before = blocked.minX - safe.minX
        let after = safe.maxX - blocked.maxX
        let room = max(before, after)
        let shifted = side == .below ? blocked.maxY : blocked.minY - height
        // Find has no drag knobs. Spend its extra gap before detaching
        // the row from the text, keeping space for the arrow itself.
        let tight = side == .below ? blocked.minY - height : blocked.maxY
        let clearsMatch = side == .below ? tight >= last.maxY + PDFPassageStyle.arrowHeight
          : tight + height <= first.minY - PDFPassageStyle.arrowHeight
        if room < width && isFindMatch && startKnob == nil && endKnob == nil && side != .docked && clearsMatch {
          frame.origin.y = tight
        } else if room < width && shifted >= safe.minY && shifted + height <= safe.maxY {
          frame.origin.y = shifted
        } else {
          guard room >= width || (allowScroll && room >= 44) else { return nil }
          frame.size.width = min(width, room)
          frame.origin.x = before >= after ? blocked.minX - frame.width : blocked.maxX
        }
      }
      let clearance = 3 * PDFPassageStyle.arrowHeight
      let tip = min(max(frame.minX + clearance, anchor), frame.maxX - clearance)
      let edge = side == .docked ? nil : (side == .below ? frame.minY : frame.maxY)
      return (frame, edge, tip)
    }
    for allowScroll in [false, true] {
      if let result = row(underline ? .above : .below, allowScroll: allowScroll)
        ?? row(underline ? .below : .above, allowScroll: allowScroll) { return result }
    }
    // When the selection spans the viewport, dock a scrollable row.
    return row(.docked, allowScroll: true)
  }

  override func hitTest(_ point: CGPoint, with event: UIEvent?) -> UIView? {
    guard !isHidden, alpha > 0, !strip.isHidden, strip.frame.contains(point) else { return nil }
    return strip.hitTest(convert(point, to: strip), with: event)
  }
}
