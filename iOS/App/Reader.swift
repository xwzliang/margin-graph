import AVKit
import Combine
import Observation
import PDFKit
import SwiftUI
import UIKit.UIGestureRecognizerSubclass

// PDFKit selects words on a stationary hold. Do not also open a card on release.
private final class HighlightTap: UITapGestureRecognizer {
  private var beganAt: TimeInterval = 0
  override func touchesBegan(_ touches: Set<UITouch>, with event: UIEvent) {
    beganAt = event.timestamp
    super.touchesBegan(touches, with: event)
  }
  override func touchesEnded(_ touches: Set<UITouch>, with event: UIEvent) {
    guard event.timestamp - beganAt < 0.35 else {
      state = .failed
      return
    }
    super.touchesEnded(touches, with: event)
  }
}

final class ReaderPDFOverlayHost: UIView {
  weak var host: ReaderPDFHost?

  override func hitTest(_ point: CGPoint, with event: UIEvent?) -> UIView? {
    guard let hit = super.hitTest(point, with: event), hit !== self else { return nil }
    return hit
  }

  override func layoutSubviews() {
    super.layoutSubviews()
    for subview in subviews where subview.frame != bounds {
      subview.frame = bounds
    }
  }
}

private final class ReaderPDFOverlayBox: ObservableObject {
  let view = ReaderPDFOverlayHost()
}

// SwiftUI can resize both axes at once when rotating a split notebook. Capture
// the reading position before PDFKit sees the new bounds and repaginates.
final class ReaderPDFHost: UIView, UIGestureRecognizerDelegate {
  let pdf: NotebookPDFView
  let handles: HighlightHandles
  let selectionBar: PDFSelectionBar
  let captureOverlay: PDFCaptureOverlay
  weak var externalOverlays: ReaderPDFOverlayHost?
  private weak var observedScroll: UIScrollView?
  private var lastScrollSignal: TimeInterval = 0
  private var pendingModeRefit = false
  private var lastSafeHorizontal: CGFloat = -1
  var documentOnly: Bool? {
    didSet {
      guard let oldValue, let documentOnly, oldValue != documentOnly else { return }
      pendingModeRefit = true
      setNeedsLayout()
    }
  }

  private lazy var textPan: UIPanGestureRecognizer = {
    let pan = UIPanGestureRecognizer(target: self, action: #selector(selectText))
    pan.maximumNumberOfTouches = 1
    pan.delegate = self
    return pan
  }()
  private var textStart: (PDFPage, CGPoint)?
  private var lastDragSelection: PDFSelection?
  private var lastPreviewKey: (Int, CGPoint)?
  private let preview = CAShapeLayer()
  var textTool: MarginNotePDFTool? {
    didSet {
      guard oldValue != textTool else { return }
      if oldValue != nil { pdf.removeGestureRecognizer(textPan) }
      clearPreview()
      if textTool != nil { pdf.addGestureRecognizer(textPan) }
    }
  }

  // PDFKit can return the nearest word for a point well outside the line.
  // Give the scroll view all drags starting on empty paper.
  func textAnchor(at point: CGPoint) -> (PDFPage, CGPoint)? {
    guard let page = pdf.page(for: point, nearest: false) else { return nil }
    let location = pdf.convert(point, to: page)
    guard let word = pdf.readableSelection(page.selectionForWord(at: location)),
          pdf.convert(word.bounds(for: page), from: page).insetBy(dx: -4, dy: -6).contains(point) else { return nil }
    // Select Area follows the Mac reader's word anchor. Text Excerpt
    // retains the exact starting character for partial-word selections.
    if textTool == .list, let document = pdf.document,
       let anchor = PDFHighlightResolver.wordSelectionForDragStart(
         on: page, at: location, initialWord: word, filter: { pdf.readableSelection($0) }
       ) ?? Optional(word),
       let first = PDFHighlightResolver.lineRects(from: anchor, document: document).first {
      return (page, first.handlePoint(start: true))
    }
    return (page, location)
  }

  func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer, shouldReceive touch: UITouch) -> Bool {
    // Let a second finger exceed maximumNumberOfTouches so pinch can win,
    // even when that finger lands on blank paper.
    if gestureRecognizer.numberOfTouches > 0 { return true }
    textStart = textAnchor(at: touch.location(in: pdf))
    return textStart != nil
  }

  func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer,
                         shouldBeRequiredToFailBy other: UIGestureRecognizer) -> Bool {
    other === observedScroll?.panGestureRecognizer
  }

  private func clearPreview() {
    preview.removeFromSuperlayer()
    textStart = nil
    lastDragSelection = nil
    lastPreviewKey = nil
  }

  @objc private func selectText(_ pan: UIPanGestureRecognizer) {
    let point = pan.location(in: pdf)
    guard pan.state == .began || pan.state == .changed || pan.state == .ended,
          let (page, start) = textStart, let document = pdf.document, page.document === document,
          let end = pdf.selectionTargetPage(for: point, startingOn: page) else {
      if pan.state == .ended, let fallback = lastDragSelection {
        clearPreview()
        selectionBar.setDragSelection(fallback)
      } else {
        clearPreview()
      }
      return
    }
    let rawEndPoint = pdf.convert(point, to: end)
    let endPoint = pdf.clampedTextPoint(on: end, at: rawEndPoint)
    let endPageIndex = document.index(for: end)
    if pan.state == .changed,
       let lastPreviewKey,
       lastPreviewKey.0 == endPageIndex,
       abs(lastPreviewKey.1.x - endPoint.x) < 1.0,
       abs(lastPreviewKey.1.y - endPoint.y) < 1.0 {
      return
    }
    lastPreviewKey = (endPageIndex, endPoint)
    // Snap on release only. Looking up every line on both pages while
    // dragging is expensive, especially in long, multi-column papers.
    let selection: PDFSelection?
    if textTool == .list && pan.state == .ended {
      selection = pdf.readableSelection(PDFHighlightResolver.selection(
        in: document, startPage: document.index(for: page), startPoint: start,
        endPage: endPageIndex, endPoint: endPoint))
    } else if pan.state == .ended {
      let forward = document.index(for: page) < endPageIndex
        || (page === end && (start.y > endPoint.y + 6 || (abs(start.y - endPoint.y) <= 6 && start.x <= endPoint.x)))
      let startAnchor = forward ? start : endPoint
      selection = pdf.readableSelection(document.selection(from: page, at: start, to: end, at: endPoint))
        .map { PDFHighlightResolver.trimmingLeadingBoundary($0, startPoint: startAnchor) }
    } else {
      selection = pdf.readableSelection(document.selection(from: page, at: start, to: end, at: endPoint))
    }
    if let selection, let text = selection.string, !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
      lastDragSelection = selection
    }
    if pan.state == .ended {
      let rawFinal = selection ?? lastDragSelection
      let finalSelection = rawFinal.flatMap {
        pdf.readableSelection(PDFHighlightResolver.includingTrailingSentencePunctuation($0)) ?? $0
      }
      clearPreview()
      if let finalSelection { selectionBar.setDragSelection(finalSelection) }
      return
    }
    // Publish a selection only at lift-off. Rebuilding the passage toolbar
    // on every pointer update would also put it under the moving finger.
    if pan.state == .began {
      pdf.clearSelection()
      preview.fillColor = UIColor(MarginNoteTheme.pdfDraftColor).cgColor
      pdf.layer.addSublayer(preview)
    }
    let activeSelection = selection ?? lastDragSelection
    let path = CGMutablePath()
    for line in activeSelection?.selectionsByLine() ?? [] {
      for page in line.pages { path.addRect(pdf.convert(line.bounds(for: page), from: page)) }
    }
    CATransaction.begin()
    CATransaction.setDisableActions(true)
    preview.path = path
    CATransaction.commit()
  }

  @objc private func readerScrolled(_ pan: UIPanGestureRecognizer) {
    if pan.state == .began {
      pdf.cancelSmoothScroll()
      captureOverlay.clear()
    }
    let now = ProcessInfo.processInfo.systemUptime
    guard pan.state == .began || pan.state == .ended || now - lastScrollSignal >= 0.4 else { return }
    lastScrollSignal = now
    NotificationCenter.default.post(name: .readerPageActivity, object: pdf)
  }

  init(_ pdf: NotebookPDFView, externalOverlays: ReaderPDFOverlayHost? = nil) {
    self.pdf = pdf
    self.externalOverlays = externalOverlays
    captureOverlay = PDFCaptureOverlay(pdf: pdf)
    handles = HighlightHandles(pdf: pdf)
    selectionBar = PDFSelectionBar(pdf: pdf, handles: handles)
    super.init(frame: .zero)
    backgroundColor = .white
    clipsToBounds = true
    insetsLayoutMarginsFromSafeArea = false
    layoutMargins = .zero
    pdf.insetsLayoutMarginsFromSafeArea = false
    pdf.layoutMargins = .zero
    addSubview(pdf)
    let overlayParent: UIView = externalOverlays ?? self
    externalOverlays?.host = self
    overlayParent.addSubview(handles)
    handles.autoresizingMask = [.flexibleWidth, .flexibleHeight]
    handles.frame = overlayParent.bounds
    for overlay in [captureOverlay as UIView, selectionBar] {
      overlayParent.addSubview(overlay)
      overlay.autoresizingMask = [.flexibleWidth, .flexibleHeight]
      overlay.frame = overlayParent.bounds
    }
    NotificationCenter.default.addObserver(self, selector: #selector(documentChanged),
                                           name: .PDFViewDocumentChanged, object: pdf)
    attachScrollObserverIfNeeded()
  }

  @objc private func documentChanged() {
    attachScrollObserverIfNeeded()
  }

  func attachScrollObserverIfNeeded() {
    pdf.configureScrollView()
    guard let scroll = pdf.documentView?.enclosingScroll, scroll !== observedScroll else { return }
    observedScroll?.panGestureRecognizer.removeTarget(self, action: #selector(readerScrolled))
    observedScroll = scroll
    scroll.panGestureRecognizer.addTarget(self, action: #selector(readerScrolled))
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError() }

  private func isCurrentlyFitted() -> Bool {
    if pdf.autoScales { return true }
    if let scroll = pdf.documentView?.enclosingScroll,
       scroll.minimumZoomScale.isFinite, scroll.minimumZoomScale > 0,
       scroll.zoomScale <= scroll.minimumZoomScale * 1.05 {
      return true
    }
    let fit = pdf.scaleFactorForSizeToFit
    if fit.isFinite, fit > 0, pdf.scaleFactor <= fit * 1.05 {
      return true
    }
    return false
  }

  private func applyFitScale() {
    guard pdf.document != nil else { return }
    // PDFKit can keep a stale scale or cached scaleFactorForSizeToFit after
    // the split grip moves, when toggling between Split View and Document
    // View, or after a safe-area transition during rotation. Toggling
    // autoScales off then on forces PDFKit to drop any stale cached inset.
    let wasAuto = pdf.autoScales
    if wasAuto { pdf.autoScales = false }
    pdf.autoScales = true
    pdf.layoutDocumentView()
    let fit = pdf.scaleFactorForSizeToFit
    if fit.isFinite, fit > 0, abs(pdf.scaleFactor - fit) > 0.001 {
      pdf.scaleFactor = fit
      pdf.autoScales = true
    }
  }

  override func safeAreaInsetsDidChange() {
    super.safeAreaInsetsDidChange()
    let horizontal = safeAreaInsets.left + safeAreaInsets.right
    guard pdf.superview === self, !bounds.isEmpty, pdf.document != nil,
          abs(horizontal - lastSafeHorizontal) > 0.5 else { return }
    lastSafeHorizontal = horizontal
    guard isCurrentlyFitted() else { return }
    // Wait until UIKit finishes propagating the new bounds and safeAreaInsets
    // onto `pdf` before refitting; otherwise PDFKit computes scaleFactor using
    // the previous orientation's insets.
    DispatchQueue.main.async { [weak self] in
      guard let self, self.pdf.superview === self, !self.bounds.isEmpty,
            self.pdf.document != nil, self.isCurrentlyFitted() else { return }
      self.pdf.cancelSmoothScroll(notify: false)
      let previous = self.pdf.preservedAnchor
      let page = previous?.page ?? self.pdf.currentPage
      let destination = previous?.destination ?? self.readingPosition()
      self.pdf.isRestoringPosition = destination != nil
      defer { self.pdf.isRestoringPosition = false }
      self.applyFitScale()
      if let destination, destination.page?.document === self.pdf.document {
        self.pdf.layoutIfNeeded()
        self.pdf.go(to: destination)
        self.pdf.rememberAnchor(destination, page: page)
      }
    }
  }

  override func layoutSubviews() {
    super.layoutSubviews()
    attachScrollObserverIfNeeded()
    guard pdf.superview === self, !bounds.isEmpty else { return }
    defer { pdf.restoreReadingOffsetIfReady() }
    let modeChanged = pendingModeRefit
    guard pdf.frame != bounds || modeChanged else { return }
    pendingModeRefit = false
    pdf.cancelSmoothScroll(notify: false)
    let previous = pdf.preservedAnchor
    let page = previous?.page ?? pdf.currentPage
    let destination = previous?.destination ?? readingPosition()
    let passage = selectionBar.visiblePassage
    pdf.isRestoringPosition = destination != nil
    defer { pdf.isRestoringPosition = false }
    // A horizontal divider drag changes just the width; switching between
    // Split View and Document View also moves topBars between the VStack and
    // an overlay, changing height alongside width. Also treat a PDF that has
    // returned to fit scale (even if PDFKit left autoScales = false after
    // zooming) as fitted so rotation adapts cleanly. Preserve an active
    // zoomed-in pinch through same-mode rotation and keyboard transitions.
    let wasFitted = isCurrentlyFitted()
    let resize = modeChanged || (
      !pdf.bounds.isEmpty && abs(pdf.bounds.width - bounds.width) > 0.5
        && (wasFitted || abs(pdf.bounds.height - bounds.height) < 0.5)
    )
    lastSafeHorizontal = safeAreaInsets.left + safeAreaInsets.right
    pdf.frame = bounds
    if resize, pdf.document != nil {
      applyFitScale()
    }
    guard let destination, destination.page?.document === pdf.document else { return }
    pdf.layoutIfNeeded()
    pdf.go(to: destination)
    // A tall pane can show almost two complete pages. After rotation,
    // keeping the previous page's tail can push the reading page offscreen.
    if let page, page !== destination.page, page.document === pdf.document,
       pdf.convert(page.bounds(for: pdf.displayBox), from: page).minY >= pdf.bounds.maxY {
      pdf.go(to: page)
    }
    // The page itself can still be visible while its selected line and
    // toolbar have fallen outside the shorter viewport. Scroll only enough
    // to recover that line, leaving room for the endpoint touch targets.
    if let passage, passage.page.document === pdf.document, let scroll = observedScroll {
      let rect = pdf.convert(passage.rect, from: passage.page)
      if !pdf.bounds.intersects(rect) {
        scroll.scrollRectToVisible(scroll.convert(rect, from: pdf).insetBy(dx: -22, dy: -44), animated: false)
      }
    }
    pdf.layoutIfNeeded()
    pdf.rememberAnchor(destination, page: page)
  }

  private func readingPosition() -> PDFDestination? {
    guard !pdf.bounds.isEmpty, pdf.displayMode == .singlePageContinuous,
          let page = pdf.topVisiblePage else { return nil }
    let visible = pdf.convert(page.bounds(for: pdf.displayBox), from: page).intersection(pdf.bounds)
    guard !visible.isEmpty else { return nil }
    let point = pdf.convert(visible.origin, to: page)
    return PDFDestination(page: page, at: point)
  }
}

struct PDFSurface: View {
  let view: NotebookPDFView
  var passage: HighlightPassage? = nil
  var save: ((HighlightResize) -> Void)? = nil
  var textTool: MarginNotePDFTool?
  var isLasso = false
  var capture: ((PDFCaptureRegion) -> Void)?
  var hasSelectedCard = false
  var covers: (([HighlightRect]) -> Bool)?
  var savedHighlight: SavedPDFHighlight?
  var savedAction: ((SavedPDFHighlight, PDFSelectionCommand) -> Void)?
  var noteMenu: ((SavedPDFHighlight, CGPoint) -> Void)?
  var hasNoteAt: ((CGPoint) -> Bool)?
  var anticipate: ((CGPoint) -> Void)?
  var secondaryClick: ((CGPoint) -> Void)?
  var longPressLookup: ((String, [HighlightRect]) -> Void)?
  var documentOnly = false
  var selectionAction: ((PDFSelectionCommand) -> Void)?
  let tapped: (CGPoint, Bool) -> Void
  @StateObject private var overlayBox = ReaderPDFOverlayBox()

  var body: some View {
    ZStack {
      ReaderPDFPaperSurface(
        view: view, passage: passage, save: save, textTool: textTool, isLasso: isLasso,
        capture: capture, hasSelectedCard: hasSelectedCard, covers: covers,
        savedHighlight: savedHighlight, savedAction: savedAction, noteMenu: noteMenu,
        hasNoteAt: hasNoteAt, anticipate: anticipate, secondaryClick: secondaryClick,
        longPressLookup: longPressLookup,
        documentOnly: documentOnly,
        selectionAction: selectionAction, overlayHost: overlayBox.view, tapped: tapped
      )
      .overlay {
        MarginNoteTheme.documentPaperSurface
          .blendMode(.multiply)
          .allowsHitTesting(false)
      }
      ReaderPDFOverlaySurface(overlayHost: overlayBox.view)
    }
  }
}

private struct ReaderPDFOverlaySurface: UIViewRepresentable {
  let overlayHost: ReaderPDFOverlayHost
  func makeUIView(context: Context) -> ReaderPDFOverlayHost { overlayHost }
  func updateUIView(_ uiView: ReaderPDFOverlayHost, context: Context) {}
}

private struct ReaderPDFPaperSurface: UIViewRepresentable {
  @Environment(\.pdfGrip) private var grip
  @Environment(\.accessibilityReduceMotion) private var reduceMotion
  let view: NotebookPDFView
  var passage: HighlightPassage? = nil
  var save: ((HighlightResize) -> Void)? = nil
  var textTool: MarginNotePDFTool?
  var isLasso = false
  var capture: ((PDFCaptureRegion) -> Void)?
  var hasSelectedCard = false
  var covers: (([HighlightRect]) -> Bool)?
  var savedHighlight: SavedPDFHighlight?
  var savedAction: ((SavedPDFHighlight, PDFSelectionCommand) -> Void)?
  var noteMenu: ((SavedPDFHighlight, CGPoint) -> Void)?
  var hasNoteAt: ((CGPoint) -> Bool)?
  var anticipate: ((CGPoint) -> Void)?
  var secondaryClick: ((CGPoint) -> Void)?
  var longPressLookup: ((String, [HighlightRect]) -> Void)?
  var documentOnly = false
  var selectionAction: ((PDFSelectionCommand) -> Void)?
  let overlayHost: ReaderPDFOverlayHost
  let tapped: (CGPoint, Bool) -> Void
  func makeCoordinator() -> Coordinator { Coordinator(tapped) }
  func makeUIView(context: Context) -> ReaderPDFHost {
    let tap = context.coordinator.tap
    view.addGestureRecognizer(tap)
    view.addGestureRecognizer(context.coordinator.zoom)
    view.addGestureRecognizer(context.coordinator.lookupLongPress)
    if secondaryClick != nil { view.addGestureRecognizer(context.coordinator.secondary) }
    return ReaderPDFHost(view, externalOverlays: overlayHost)
  }
  func updateUIView(_ uiView: ReaderPDFHost, context: Context) {
    uiView.captureOverlay.isLasso = isLasso
    context.coordinator.tap.isEnabled = !isLasso
    context.coordinator.zoom.isEnabled = !isLasso && selectionAction != nil
    context.coordinator.lookupLongPress.isEnabled = !isLasso && textTool == nil && longPressLookup != nil
    context.coordinator.action = tapped
    context.coordinator.reduceMotion = reduceMotion
    context.coordinator.hasNoteAt = hasNoteAt
    context.coordinator.anticipate = anticipate
    context.coordinator.hasSavedHighlight = savedHighlight != nil
    context.coordinator.secondaryAction = secondaryClick
    context.coordinator.longPressLookup = longPressLookup
    context.coordinator.secondary.isEnabled = !isLasso && selectionAction != nil && secondaryClick != nil
    uiView.textTool = textTool
    uiView.captureOverlay.save = capture
    uiView.handles.save = save
    uiView.attachScrollObserverIfNeeded()
    uiView.selectionBar.grip = grip
    uiView.selectionBar.noteMenu = noteMenu
    uiView.documentOnly = documentOnly
    uiView.selectionBar.documentOnly = documentOnly
    uiView.selectionBar.configure(hasSelectedCard: hasSelectedCard, covers: covers, perform: selectionAction,
                                 passage: passage, saved: savedHighlight, savedAction: savedAction)
  }
  static func dismantleUIView(_ host: ReaderPDFHost, coordinator: Coordinator) {
    host.selectionBar.configure(hasSelectedCard: false, covers: nil, perform: nil)
    host.handles.save = nil
    host.textTool = nil
    host.captureOverlay.save = nil
    if let external = host.externalOverlays {
      for overlay in [host.handles as UIView, host.captureOverlay, host.selectionBar] where overlay.superview === external {
        overlay.removeFromSuperview()
      }
      if external.host === host { external.host = nil }
    }
    host.pdf.removeGestureRecognizer(coordinator.tap)
    host.pdf.removeGestureRecognizer(coordinator.zoom)
    host.pdf.removeGestureRecognizer(coordinator.lookupLongPress)
    host.pdf.removeGestureRecognizer(coordinator.secondary)
    host.selectionBar.noteMenu = nil
    coordinator.hasNoteAt = nil
    coordinator.anticipate = nil
    coordinator.secondaryAction = nil
    coordinator.longPressLookup = nil
    coordinator.action = { _, _ in }
  }
  @MainActor final class Coordinator: NSObject, UIGestureRecognizerDelegate {
    var action: (CGPoint, Bool) -> Void
    var hasNoteAt: ((CGPoint) -> Bool)?
    var anticipate: ((CGPoint) -> Void)?
    var secondaryAction: ((CGPoint) -> Void)?
    var longPressLookup: ((String, [HighlightRect]) -> Void)?
    var reduceMotion = false
    private var hadSelection = false
    init(_ action: @escaping (CGPoint, Bool) -> Void) { self.action = action }
    lazy var tap: UITapGestureRecognizer = {
      let gesture = HighlightTap(target: self, action: #selector(openCard(_:)))
      gesture.cancelsTouchesInView = false
      gesture.delegate = self
      return gesture
    }()
    @objc private func openCard(_ sender: UITapGestureRecognizer) {
      let wasSelecting = hadSelection
      hadSelection = false
      action(sender.location(in: sender.view), wasSelecting)
    }
    lazy var zoom: UITapGestureRecognizer = {
      let gesture = UITapGestureRecognizer(target: self, action: #selector(zoomPassage(_:)))
      gesture.numberOfTapsRequired = 2
      gesture.delegate = self
      return gesture
    }()

    // PDFKit can treat a double tap on text as word selection. Zoom around
    // the passage instead, using the PDF scroll view's own zoom limits.
    @objc private func zoomPassage(_ sender: UITapGestureRecognizer) {
      guard let pdf = sender.view as? NotebookPDFView, let paper = pdf.documentView,
            let scroll = paper.enclosingScroll, pdf.scaleFactor > 0 else { return }
      let fit = pdf.scaleFactorForSizeToFit
      guard fit.isFinite, fit > 0 else { return }
      let target = pdf.scaleFactor > fit * 1.05 ? fit : fit * 2
      let scale = min(scroll.maximumZoomScale, max(scroll.minimumZoomScale,
                      scroll.zoomScale * target / pdf.scaleFactor))
      let point = sender.location(in: paper)
      let size = CGSize(width: scroll.bounds.width / scale, height: scroll.bounds.height / scale)
      pdf.clearSelection()
      scroll.zoom(to: CGRect(x: point.x - size.width / 2, y: point.y - size.height / 2,
                             width: size.width, height: size.height),
                  animated: !reduceMotion && !UIAccessibility.isReduceMotionEnabled)
    }
    lazy var lookupLongPress: UILongPressGestureRecognizer = {
      let gesture = UILongPressGestureRecognizer(target: self, action: #selector(lookupWord(_:)))
      gesture.minimumPressDuration = 0.75
      gesture.allowableMovement = 10
      gesture.cancelsTouchesInView = false
      gesture.delegate = self
      return gesture
    }()
    @objc private func lookupWord(_ sender: UILongPressGestureRecognizer) {
      guard sender.state == .began,
            let pdf = sender.view as? NotebookPDFView,
            let document = pdf.document else { return }
      // Never abort an active multi-word/paragraph selection or handle drag to open single-word lookup.
      if let active = pdf.readableSelection(pdf.currentSelection),
         let activeText = active.string?.trimmingCharacters(in: .whitespacesAndNewlines),
         activeText.contains(where: { $0.isWhitespace }) {
        return
      }
      if (pdf.superview as? ReaderPDFHost)?.selectionBar.shouldBlockLongPressLookup == true {
        return
      }
      let point = sender.location(in: pdf)
      guard let page = pdf.page(for: point, nearest: false) else { return }
      let pagePoint = pdf.convert(point, to: page)
      guard let word = pdf.readableSelection(page.selectionForWord(at: pagePoint)),
            pdf.convert(word.bounds(for: page), from: page).insetBy(dx: -4, dy: -4).contains(point),
            let raw = word.string?.trimmingCharacters(in: .whitespacesAndNewlines),
            !raw.isEmpty else { return }
      let term = DictionaryTextNormalizer.normalize(raw)
      guard !term.isEmpty else { return }
      let rects = PDFHighlightResolver.lineRects(from: word, document: document)
      (pdf.superview as? ReaderPDFHost)?.selectionBar.suppressCurrentTouch()
      pdf.cancelActiveSelectionGestures(except: sender)
      pdf.clearSelectionImmediately()
      UIImpactFeedbackGenerator(style: .light).impactOccurred()
      longPressLookup?(term, rects)
    }
    lazy var secondary: UITapGestureRecognizer = {
      let gesture = UITapGestureRecognizer(target: self, action: #selector(openMenu(_:)))
      gesture.delegate = self
      gesture.allowedTouchTypes = [NSNumber(value: UITouch.TouchType.indirectPointer.rawValue)]
      gesture.buttonMaskRequired = .secondary
      return gesture
    }()
    @objc private func openMenu(_ sender: UITapGestureRecognizer) {
      secondaryAction?(sender.location(in: sender.view))
    }
    private var tappingNote = false
    private var hadToolbar = false
    var hasSavedHighlight = false

    // PDFKit can place its text edit menu across the tapped highlight,
    // intercepting the next tap near the top edge of a compact reader.
    private func competingTap(_ other: UIGestureRecognizer) -> Bool {
      tappingNote && other !== secondary && (other as? UITapGestureRecognizer)?.numberOfTapsRequired == 1
    }

    // PDFKit also recognizes a secondary click to open its text menu.
    // Give saved notes priority, leaving other clicks to PDFKit.
    func gestureRecognizer(_ gesture: UIGestureRecognizer, shouldReceive touch: UITouch) -> Bool {
      if touch.phase == .began, let pdf = gesture.view as? NotebookPDFView {
        pdf.cancelSmoothScroll()
      }
      if gesture === lookupLongPress { return true }
      // Start zoom only on a saved note. Once tracking, accept the second
      // touch even if the line or its hit bounds have moved slightly.
      if gesture === zoom && touch.tapCount == 2 { return true }
      let hit = hasNoteAt?(touch.location(in: gesture.view)) == true
      if gesture === secondary { return hit || hasSavedHighlight }
      if gesture === zoom { return hit }
      if hit, touch.tapCount == 1 { anticipate?(touch.location(in: gesture.view)) }
      tappingNote = hit
      hadSelection = (gesture.view as? NotebookPDFView)?.hasTextSelection == true
      let barVisible = (gesture.view?.superview as? ReaderPDFHost)?.selectionBar.isVisible == true
      hadToolbar = hasSavedHighlight || hadSelection || barVisible
      return !hit || touch.tapCount == 1
    }
    func gestureRecognizer(_ gesture: UIGestureRecognizer,
                           shouldBeRequiredToFailBy other: UIGestureRecognizer) -> Bool {
      if gesture === zoom {
        if let press = other as? UILongPressGestureRecognizer { return press.numberOfTapsRequired > 0 }
        return (other as? UITapGestureRecognizer)?.numberOfTapsRequired == 2
      }
      return gesture === secondary || (gesture === tap && competingTap(other))
    }
    func gestureRecognizer(
      _ gestureRecognizer: UIGestureRecognizer,
      shouldRecognizeSimultaneouslyWith other: UIGestureRecognizer
    ) -> Bool {
      if gestureRecognizer === lookupLongPress || other === lookupLongPress { return true }
      if gestureRecognizer === zoom { return other !== secondary }
      return gestureRecognizer !== secondary && other !== secondary && !competingTap(other)
    }
    func gestureRecognizer(
      _ gestureRecognizer: UIGestureRecognizer,
      shouldRequireFailureOf other: UIGestureRecognizer
    ) -> Bool {
      // Do not wait for the double-tap failure timeout (~300ms) when dismissing
      // an active selection or saved-highlight floating toolbar.
      gestureRecognizer === tap && !tappingNote && !hadToolbar
        && (other as? UITapGestureRecognizer)?.numberOfTapsRequired == 2
    }
  }
}

extension NoteCard {
  // Only the reader can verify image text against the active PDF. Never
  // treat a candidate as a saved crop or an already imported PDF mark.
  private func quotePage(imageSource: Document? = nil) -> Int? {
    guard let startPage, endPage == nil || endPage == startPage,
          startPos == nil, endPos == nil, highlightRects.isEmpty, excerptSegments.isEmpty,
          !highlightText.isEmpty, !(bookMD5 ?? "").isEmpty,
          mediaType == "pdf", videoStartTime == nil, videoEndTime == nil else { return nil }
    if !(highlightPicHash ?? "").isEmpty {
      guard let imageSource, imageSource.documentType == "pdf", imageSource.md5 == bookMD5 else { return nil }
    }
    return startPage
  }

  static func resolvePageQuotes(_ cards: [NoteCard], in pdf: PDFDocument,
                                imageSource: Document? = nil) -> [UUID: [HighlightRect]] {
    var groups: [Int: [NoteCard]] = [:]
    for card in cards {
      if let index = card.quotePage(imageSource: imageSource) { groups[index, default: []].append(card) }
    }
    var result: [UUID: [HighlightRect]] = [:]
    for (index, group) in groups {
      let matches = try? PDFHighlightResolver.uniquePassages(Set(group.map(\.highlightText)), in: pdf, onPage: index)
      // Keep misses too, so a SwiftUI update never triggers a second search.
      for card in group { result[card.id] = matches?[card.highlightText] ?? [] }
    }
    return result
  }

  func lines(in pdf: PDFDocument) -> [HighlightRect] {
    if quotePage() != nil { return Self.resolvePageQuotes([self], in: pdf)[id] ?? [] }
    func valid(_ r: HighlightRect) -> Bool {
      (0..<pdf.pageCount).contains(r.page) && r.width > 0 && r.height > 0
        && (r.x + r.width).isFinite && (r.y + r.height).isFinite && r.x.isFinite && r.y.isFinite
    }
    let segments = excerptSegments.flatMap(\.rects).filter(valid)
    var seen = Set<HighlightRect>()
    let stored = segments.isEmpty ? highlightRects.filter(valid) : segments
    if stored.isEmpty, (highlightPicHash ?? "").isEmpty, videoStartTime == nil, mediaType != "video" {
      return PDFHighlightResolver.lineRectsFromEndpoints(for: self, in: pdf).filter(valid)
    }
    return stored.filter {
      seen.insert($0).inserted
    }
  }
}

extension HighlightRect {
  var bounds: CGRect { CGRect(x: x, y: y, width: width, height: height) }
}

enum NotebookMenuAnchor: String {
  case settings, share, document, bookmarks, contents, appearance, documents, media, documentPane, studyPane, pdfNote
  case excerptTools, markupTools, readingTools
  var isDocumentPanel: Bool {
    self == .bookmarks || self == .contents || self == .appearance || self == .documents || self == .media
  }
  var isDocumentMenu: Bool {
    self == .document || self == .excerptTools || self == .markupTools || self == .readingTools
  }
}

struct OptionsAnchor: PreferenceKey {
  static var defaultValue: [NotebookMenuAnchor: Anchor<CGRect>] { [:] }
  static func reduce(value: inout [NotebookMenuAnchor: Anchor<CGRect>], nextValue: () -> [NotebookMenuAnchor: Anchor<CGRect>]) {
    value.merge(nextValue(), uniquingKeysWith: { _, next in next })
  }
}

struct MenuScroll<Content: View>: View {
  let availableHeight: CGFloat
  let identifier: String
  @ViewBuilder let content: () -> Content
  @State private var height: CGFloat = 0

  var body: some View {
    ScrollView {
      content()
        .onGeometryChange(for: CGFloat.self, of: { $0.size.height }) { height = $0 }
    }
    .scrollBounceBehavior(.basedOnSize)
    .frame(height: min(height, availableHeight))
    .accessibilityIdentifier(identifier)
    .accessibilityAddTraits(.isModal)
  }
}

private struct VersionRequest: Identifiable {
  let book: Document
  var action: PDFRevision.Action?
  var id: UUID { book.id }
}

private struct DocumentOptions {
  let book: Document
  let restore: Bool
  let redo: Bool
}

private struct PageCards: Identifiable {
  let id = UUID()
  let title: String
  let cards: [NoteCard]
}

// Pages supplies exact hits (or its touch-tolerance fallback). Walk them
// in notebook and passage order, independent of Set iteration or line count.
struct PDFNoteHit {
  let card: NoteCard
  let segment: UUID?

  static func pick(cards: [NoteCard], ids: Set<UUID>, page: Int, point: CGPoint,
                   tolerance: CGFloat, selected: UUID?, passage: UUID?, advance: Bool) -> Self? {
    var matches: [Self] = []
    for card in cards where ids.contains(card.id) {
      let start = matches.count
      for inset in [CGFloat.zero, -tolerance] {
        for part in card.excerptSegments where part.rects.contains(where: { line in
          guard line.page == page else { return false }
          if let path = line.lassoPath { return path.contains(point, using: .evenOdd) }
          return line.bounds.insetBy(dx: inset, dy: inset).contains(point)
        }) {
          matches.append(Self(card: card, segment: part.id))
        }
        if matches.count > start { break }
      }
      if matches.count == start { matches.append(Self(card: card, segment: nil)) }
    }
    guard let index = matches.firstIndex(where: { $0.card.id == selected && $0.segment == passage })
    else { return matches.first }
    return matches[advance ? (index + 1) % matches.count : index]
  }
}

@MainActor final class NotebookPDFView: PDFView {
  // A pane swap can replace the host while this PDF and its selection survive.
  var draggedLines: [HighlightRect] = []
  private(set) var isProgrammaticClearInProgress = false
  let pageNumbers = PDFPageNumberFilter()
  var hidesPageNumbers = false
  private weak var cachedLineBoundsDocument: PDFDocument?
  private var cachedLineBoundsHidesPageNumbers = false
  private var cachedLineBounds: [Int: [CGRect]] = [:]

  /// Cached readable line rectangles for `page`, excluding detected page-number
  /// footers when `hidesPageNumbers` is enabled.
  func readableLineBounds(on page: PDFPage) -> [CGRect] {
    guard let document, page.document === document else { return [] }
    if cachedLineBoundsDocument !== document || cachedLineBoundsHidesPageNumbers != hidesPageNumbers {
      cachedLineBoundsDocument = document
      cachedLineBoundsHidesPageNumbers = hidesPageNumbers
      cachedLineBounds.removeAll()
    }
    let index = document.index(for: page)
    guard index != NSNotFound else { return [] }
    if let cached = cachedLineBounds[index] { return cached }
    let crop = page.bounds(for: displayBox)
    guard let full = page.selection(for: crop) else {
      cachedLineBounds[index] = []
      return []
    }
    let filtered = hidesPageNumbers ? pageNumbers.excludingPageNumbers(from: full) : full
    let lines = (filtered?.selectionsByLine() ?? []).compactMap { line -> CGRect? in
      let rect = line.bounds(for: page)
      return (!rect.isNull && !rect.isEmpty && rect.width > 0 && rect.height > 0) ? rect : nil
    }
    cachedLineBounds[index] = lines
    return lines
  }

  /// Clamps a page-space drag point onto the nearest readable line on `page` so
  /// selections dragged into the bottom blank margin stay snapped to the last line.
  func clampedTextPoint(on page: PDFPage, at point: CGPoint, bottomMarginSnapToEnd: Bool = true) -> CGPoint {
    let lines = readableLineBounds(on: page)
    guard !lines.isEmpty else { return point }
    return PDFHighlightResolver.clampPoint(point, toLineBounds: lines, bottomMarginSnapToEnd: bottomMarginSnapToEnd)
  }

  /// Resolves the target page for a drag point while staying on `anchorPage`
  /// when the finger is in the bottom/top blank margin or gap before the next
  /// page's first readable text line.
  func selectionTargetPage(for point: CGPoint, startingOn anchorPage: PDFPage) -> PDFPage? {
    guard let document, anchorPage.document === document else { return page(for: point, nearest: true) }
    guard let candidate = page(for: point, nearest: false) ?? page(for: point, nearest: true) else {
      return anchorPage
    }
    guard candidate !== anchorPage else { return anchorPage }
    let anchorIdx = document.index(for: anchorPage)
    let candidateIdx = document.index(for: candidate)
    let lines = readableLineBounds(on: candidate)
    if candidateIdx > anchorIdx, let firstLine = lines.max(by: { $0.maxY < $1.maxY }) {
      let topTextRect = convert(firstLine, from: candidate)
      if point.y < topTextRect.minY { return anchorPage }
    } else if candidateIdx < anchorIdx, let lastLine = lines.min(by: { $0.minY < $1.minY }) {
      let bottomTextRect = convert(lastLine, from: candidate)
      if point.y > bottomTextRect.maxY { return anchorPage }
    }
    return candidate
  }
  var pendingReadingOffset: PDFDestination?
  fileprivate var didRestorePage: ((Int) -> Void)?
  fileprivate var onScrollOffsetChange: (() -> Void)?
  fileprivate var onPerformDestination: ((PDFDestination) -> Bool)? {
    didSet {
      guard onPerformDestination != nil else {
        annotationWillHit = nil
        pendingLinkDestination = nil
        return
      }
      if annotationWillHit == nil {
        annotationWillHit = NotificationCenter.default
          .publisher(for: .PDFViewAnnotationWillHit, object: self)
          .sink { [weak self] notification in
            MainActor.assumeIsolated {
              self?.recordPendingLinkAnnotation(notification)
            }
          }
      }
    }
  }
  private var annotationWillHit: AnyCancellable?
  private var pendingLinkDestination: PDFDestination?
  private var pendingLinkToken = 0
  private var isPerformingDestination = false
  private weak var observedScroll: UIScrollView?
  private var scrollOffsetObservation: NSKeyValueObservation?
  private let pageSeparatorLayer: CAShapeLayer = {
    let layer = CAShapeLayer()
    layer.fillColor = CGColor(gray: 0.90, alpha: 1.0)
    layer.zPosition = 5
    return layer
  }()
  private var lastSeparatorState: (frame: CGRect, rects: [CGRect])?

  // A tall pane can fit the whole document. PDFKit then clamps the scroll
  // offset and may pick a different current page. Retain the requested
  // corner across resizes only while the resulting viewport is unchanged.
  fileprivate struct ReadingAnchor {
    let destination: PDFDestination
    let page: PDFPage?
    let offset: CGPoint
    let scale: CGFloat
  }
  private var anchor: ReadingAnchor?
  fileprivate var modeReturnPoint: PDFModeReturnPoint?
  fileprivate var isRestoringPosition = false

  fileprivate var preservedAnchor: ReadingAnchor? {
    guard let anchor, anchor.destination.page?.document === document,
          displayMode == .singlePageContinuous, let scroll = documentView?.enclosingScroll,
          abs(scroll.contentOffset.x - anchor.offset.x) < 1,
          abs(scroll.contentOffset.y - anchor.offset.y) < 1,
          scaleFactor == anchor.scale else {
      self.anchor = nil
      return nil
    }
    return anchor
  }

  fileprivate func rememberAnchor(_ destination: PDFDestination, page: PDFPage?) {
    guard let scroll = documentView?.enclosingScroll else { return }
    anchor = ReadingAnchor(destination: destination, page: page, offset: scroll.contentOffset, scale: scaleFactor)
  }

  @MainActor
  private final class SmoothScrollDriver: NSObject {
    weak var owner: NotebookPDFView?
    weak var scroll: UIScrollView?
    var displayLink: CADisplayLink?
    let startOffset: CGPoint
    let targetOffset: CGPoint
    let startTime: CFTimeInterval
    let duration: TimeInterval
    var lastWrittenOffset: CGPoint
    var isApplyingStep = false
    let onFinish: (Bool) -> Void

    init(
      owner: NotebookPDFView,
      scroll: UIScrollView,
      startOffset: CGPoint,
      targetOffset: CGPoint,
      duration: TimeInterval,
      onFinish: @escaping (Bool) -> Void
    ) {
      self.owner = owner
      self.scroll = scroll
      self.startOffset = startOffset
      self.targetOffset = targetOffset
      self.startTime = CACurrentMediaTime()
      self.duration = duration
      self.lastWrittenOffset = startOffset
      self.onFinish = onFinish
    }

    func start() -> Bool {
      guard scroll?.window != nil else { return false }
      let link = CADisplayLink(target: self, selector: #selector(tick(_:)))
      displayLink = link
      link.add(to: .main, forMode: .common)
      return true
    }

    func cancel() {
      displayLink?.invalidate()
      displayLink = nil
    }

    func hasExternalDrift(in scroll: UIScrollView) -> Bool {
      abs(scroll.contentOffset.x - lastWrittenOffset.x) > 1.0
        || abs(scroll.contentOffset.y - lastWrittenOffset.y) > 1.0
    }

    @objc private func tick(_ link: CADisplayLink) {
      guard let owner, owner.smoothScroll === self else {
        cancel()
        return
      }
      guard let scroll, scroll.window != nil else {
        owner.cancelSmoothScroll(notify: false)
        return
      }
      let panState = scroll.panGestureRecognizer.state
      let pinchState = scroll.pinchGestureRecognizer?.state
      if scroll.isDragging || scroll.isZooming
          || panState == .began || panState == .changed
          || pinchState == .began || pinchState == .changed
          || hasExternalDrift(in: scroll) {
        owner.cancelSmoothScroll()
        return
      }
      let elapsed = CACurrentMediaTime() - startTime
      if !(duration > 0 && duration.isFinite && elapsed.isFinite && elapsed < duration) {
        owner.finishSmoothScroll(self, completed: true)
        return
      }
      let p = PDFNearbyScroll.progress(elapsed: elapsed, duration: duration)
      let next = PDFNearbyScroll.interpolate(from: startOffset, to: targetOffset, progress: p)
      isApplyingStep = true
      scroll.setContentOffset(next, animated: false)
      lastWrittenOffset = scroll.contentOffset
      isApplyingStep = false
    }
  }

  private var smoothScroll: SmoothScrollDriver?
  fileprivate var isSmoothScrolling: Bool { smoothScroll != nil }

  fileprivate func cancelSmoothScroll(notify: Bool = true) {
    guard let active = smoothScroll else { return }
    smoothScroll = nil
    active.cancel()
    if notify {
      active.onFinish(false)
    }
  }

  private func finishSmoothScroll(_ driver: SmoothScrollDriver, completed: Bool) {
    guard smoothScroll === driver else { return }
    smoothScroll = nil
    driver.cancel()
    if completed, let scroll = driver.scroll {
      driver.isApplyingStep = true
      scroll.setContentOffset(driver.targetOffset, animated: false)
      driver.lastWrittenOffset = scroll.contentOffset
      driver.isApplyingStep = false
    }
    driver.onFinish(completed)
  }

  fileprivate func scrollSmoothly(
    to targetOffset: CGPoint,
    in scroll: UIScrollView,
    duration: TimeInterval,
    onFinish: @escaping (Bool) -> Void
  ) {
    cancelSmoothScroll(notify: false)
    if scroll.isDecelerating {
      scroll.setContentOffset(scroll.contentOffset, animated: false)
    }
    let driver = SmoothScrollDriver(
      owner: self,
      scroll: scroll,
      startOffset: scroll.contentOffset,
      targetOffset: targetOffset,
      duration: duration,
      onFinish: onFinish
    )
    smoothScroll = driver
    if !driver.start() {
      smoothScroll = nil
    }
  }

  fileprivate func beginNavigation() {
    cancelSmoothScroll(notify: false)
    pendingReadingOffset = nil
    anchor = nil
    modeReturnPoint = nil
  }

  var readingPage: PDFPage? {
    if isRestoringPosition { return nil }
    return preservedAnchor?.page ?? currentPage
  }

  /// Resolve the page at the viewport center directly from the current scroll
  /// position so the page badge updates without lag while dragging or flinging.
  var liveReadingPage: PDFPage? {
    if isRestoringPosition { return nil }
    if let anchored = preservedAnchor?.page { return anchored }
    if displayMode == .singlePageContinuous, !bounds.isEmpty {
      let center = CGPoint(x: bounds.midX, y: bounds.midY)
      if let page = page(for: center, nearest: true) { return page }
    }
    return currentPage
  }

  func restoreReadingOffsetIfReady() {
    guard let destination = pendingReadingOffset, let edge = destination.page,
          let document, edge.document === document,
          superview != nil, !bounds.isEmpty else { return }
    beginNavigation()
    isRestoringPosition = true
    defer { isRestoringPosition = false }
    layoutIfNeeded()
    go(to: destination)
    layoutIfNeeded()
    // On iPadOS, currentPage can still point to the previous page's tail
    // even when the next page occupies the center of the restored pane.
    // A tall pane may clamp the scroll before reaching the requested
    // point. Keep that point's page so shrinking can restore it later.
    let aligned = abs(convert(destination.point, from: edge).y - bounds.minY) < 1
    let center = CGPoint(x: bounds.midX, y: bounds.midY)
    let active = aligned ? (page(for: center, nearest: false) ?? currentPage ?? edge) : edge
    rememberAnchor(destination, page: active)
    // Initial layout can report page one before PDFKit restores the saved
    // edge. Reconcile the badge even if the active page is the edge itself.
    // Ignore a delayed update after navigation, a scroll or a tab change.
    DispatchQueue.main.async { [weak self] in
      guard let self, self.preservedAnchor?.destination === destination,
            self.document === document, active.document === document else { return }
      self.didRestorePage?(document.index(for: active))
    }
  }

  fileprivate func positionForSaving() -> (index: Int, offset: CGFloat)? {
    if let destination = preservedAnchor?.destination, let page = destination.page, let document {
      let box = page.bounds(for: .cropBox)
      return (document.index(for: page), min(box.height, max(0, box.maxY - destination.point.y)))
    }
    return visibleReadingPosition()
  }

  func visibleReadingPosition() -> (index: Int, offset: CGFloat)? {
    guard pendingReadingOffset == nil else { return nil }
    return readingPositionAtTop()
  }

  var hasTextSelection: Bool {
    if !draggedLines.isEmpty { return true }
    guard let selection = currentSelection, let document else { return false }
    return selection.pages.contains { page in
      guard page.document === document else { return false }
      let rect = selection.bounds(for: page)
      return !rect.isEmpty && !rect.isInfinite && !rect.isNull
    }
  }

  override func clearSelection() {
    let hadDragged = !draggedLines.isEmpty
    draggedLines = []
    isProgrammaticClearInProgress = true
    super.clearSelection()
    setNativeSelectionDisplayActive(true)
    if hadDragged && currentSelection == nil {
      NotificationCenter.default.post(name: .PDFViewSelectionChanged, object: self)
    }
    isProgrammaticClearInProgress = false
  }

  func clearSelectionImmediately() {
    let hadDragged = !draggedLines.isEmpty
    draggedLines = []
    isProgrammaticClearInProgress = true
    CATransaction.begin()
    CATransaction.setDisableActions(true)
    UIView.performWithoutAnimation {
      setCurrentSelection(nil, animate: false)
    }
    CATransaction.commit()
    setNativeSelectionDisplayActive(true)
    if hadDragged && currentSelection == nil {
      NotificationCenter.default.post(name: .PDFViewSelectionChanged, object: self)
    }
    isProgrammaticClearInProgress = false
  }

  func cancelActiveSelectionGestures(except excluded: UIGestureRecognizer? = nil) {
    func cancel(in view: UIView) {
      for recognizer in view.gestureRecognizers ?? [] {
        guard recognizer !== excluded,
              recognizer.state == .began || recognizer.state == .changed else { continue }
        if recognizer is UIPinchGestureRecognizer { continue }
        if let scroll = view as? UIScrollView, recognizer === scroll.panGestureRecognizer { continue }
        recognizer.isEnabled = false
        recognizer.isEnabled = true
      }
      for subview in view.subviews { cancel(in: subview) }
    }
    cancel(in: self)
  }

  /// Toggles PDFKit's internal `UITextSelectionDisplayInteraction` so promoted
  /// draft selections render exclusively through `PDFSelectionBar` + `HighlightHandles`
  /// without duplicate native lollipop grabbers or double-tinted selection rects.
  func setNativeSelectionDisplayActive(_ active: Bool) {
    func visit(_ view: UIView) {
      for interaction in view.interactions {
        if let display = interaction as? UITextSelectionDisplayInteraction,
           display.isActivated != active {
          display.isActivated = active
        }
        if !active, let editMenu = interaction as? UIEditMenuInteraction {
          editMenu.dismissMenu()
        }
      }
      for child in view.subviews { visit(child) }
    }
    visit(self)
  }

  func updatePageSeparators() {
    if pageSeparatorLayer.superlayer !== layer {
      layer.addSublayer(pageSeparatorLayer)
    }
    let rects = horizontalPageDividerRects()
    if let last = lastSeparatorState, last.frame == bounds, last.rects == rects {
      return
    }
    lastSeparatorState = (bounds, rects)
    let path: CGMutablePath?
    if rects.isEmpty {
      path = nil
    } else {
      let mutable = CGMutablePath()
      for rect in rects { mutable.addRect(rect) }
      path = mutable
    }
    CATransaction.begin()
    CATransaction.setDisableActions(true)
    pageSeparatorLayer.frame = bounds
    pageSeparatorLayer.path = path
    CATransaction.commit()
  }

  func configureScrollView() {
    guard let scroll = documentView?.enclosingScroll else { return }
    // SwiftUI already sizes the pane around visible controls and cutouts.
    // Keep indicators floating with zero extra vertical/horizontal channel.
    if scroll.contentInsetAdjustmentBehavior != .never {
      scroll.contentInsetAdjustmentBehavior = .never
    }
    if scroll.automaticallyAdjustsScrollIndicatorInsets {
      scroll.automaticallyAdjustsScrollIndicatorInsets = false
    }
    if scroll.verticalScrollIndicatorInsets != .zero {
      scroll.verticalScrollIndicatorInsets = .zero
    }
    if scroll.horizontalScrollIndicatorInsets != .zero {
      scroll.horizontalScrollIndicatorInsets = .zero
    }
    guard scroll !== observedScroll else { return }
    cancelSmoothScroll(notify: false)
    observedScroll = scroll
    scrollOffsetObservation = scroll.observe(\.contentOffset) { [weak self, weak scroll] _, _ in
      MainActor.assumeIsolated {
        guard let self else { return }
        if let scroll, let active = self.smoothScroll, !active.isApplyingStep,
           active.hasExternalDrift(in: scroll) {
          self.cancelSmoothScroll()
        }
        self.updatePageSeparators()
        self.onScrollOffsetChange?()
      }
    }
  }

  override func layoutSubviews() {
    super.layoutSubviews()
    configureScrollView()
    updatePageSeparators()
  }

  override func didMoveToWindow() {
    super.didMoveToWindow()
    if window == nil {
      cancelSmoothScroll(notify: false)
    }
    configureScrollView()
    updatePageSeparators()
  }

  override func buildMenu(with builder: UIMenuBuilder) {
    super.buildMenu(with: builder)
    // Suppress the native white iOS edit callout menu (Copy / Select All /
    // Translate / Share...) because PDFSelectionBar provides our own floating
    // toolbar; keep `.main` menu bar commands intact for hardware keyboards.
    guard builder.system == .context else { return }
    builder.remove(menu: .standardEdit)
    builder.remove(menu: .lookup)
    builder.remove(menu: .share)
    builder.remove(menu: .replace)
    builder.remove(menu: .speech)
    builder.remove(menu: .format)
    builder.remove(menu: .textStyle)
    builder.remove(menu: .spelling)
    builder.remove(menu: .edit)
    builder.remove(menu: .autoFill)
  }

  func dismissSystemEditMenu() {
    func dismiss(in view: UIView) {
      for interaction in view.interactions {
        if let editMenu = interaction as? UIEditMenuInteraction {
          editMenu.dismissMenu()
        }
      }
      for child in view.subviews { dismiss(in: child) }
    }
    dismiss(in: self)
  }

  private func recordPendingLinkAnnotation(_ notification: Notification) {
    pendingLinkDestination = nil
    guard let annotation = notification.userInfo?["PDFAnnotationHit"] as? PDFAnnotation,
          annotation.type == "Link",
          annotation.action == nil,
          let destination = annotation.destination else { return }
    pendingLinkDestination = destination
    pendingLinkToken &+= 1
    let token = pendingLinkToken
    DispatchQueue.main.async { [weak self] in
      guard let self, self.pendingLinkToken == token else { return }
      self.pendingLinkDestination = nil
    }
  }

  fileprivate func goDirectly(to destination: PDFDestination) {
    let wasPerforming = isPerformingDestination
    isPerformingDestination = true
    defer { isPerformingDestination = wasPerforming }
    super.go(to: destination)
  }

  override func go(to destination: PDFDestination) {
    if !isPerformingDestination, !isRestoringPosition,
       let pending = pendingLinkDestination,
       let page = pending.page, page === destination.page,
       let onPerformDestination {
      pendingLinkDestination = nil
      _ = onPerformDestination(destination)
      return
    }
    super.go(to: destination)
  }

  override func perform(_ action: PDFAction) {
    pendingLinkDestination = nil
    guard let goTo = action as? PDFActionGoTo,
          !isPerformingDestination,
          let onPerformDestination else {
      super.perform(action)
      return
    }
    _ = onPerformDestination(goTo.destination)
  }

  func isLinkAnnotation(at point: CGPoint) -> Bool {
    guard let page = page(for: point, nearest: false) else { return false }
    let pagePoint = convert(point, to: page)
    return page.annotations.contains { annotation in
      annotation.shouldDisplay
        && annotation.type == "Link"
        && (annotation.action != nil || annotation.destination != nil)
        && annotation.bounds.contains(pagePoint)
    }
  }

  override func copy(_ sender: Any?) {
    if let selection = readableSelection(currentSelection) {
      let text = PDFHighlightResolver.normalizeExcerptParagraphs(selection)
      if !text.isEmpty {
        UIPasteboard.general.string = text
        return
      }
    }
    super.copy(sender)
  }
}

extension PDFView {
  func readableSelection(_ selection: PDFSelection?) -> PDFSelection? {
    guard let selection, let reader = self as? NotebookPDFView, reader.hidesPageNumbers else { return selection }
    return reader.pageNumbers.excludingPageNumbers(from: selection)
  }
}

@MainActor final class Pages: ObservableObject {
  private let epub = EPUBPassages()
  private var markedCards: [NoteCard] = []
  let view = NotebookPDFView()
  @Published private(set) var hidesPageNumbers = false
  func setPageNumbersHidden(_ hidden: Bool) {
    guard let book, view.document != nil else { return }
    UserDefaults.standard.set(hidden, forKey: PDFPageNumberPreferences.key(for: book.md5))
    view.hidesPageNumbers = hidden
    view.clearSelection()
    hidesPageNumbers = hidden
    if !query.isEmpty { restartFind() }
  }

  @Published private(set) var player: AVPlayer?
  @Published private(set) var mediaDuration: Double = 0
  private var mediaEvents = Set<AnyCancellable>()
  private(set) var passageStart: Task<Void, Never>?

  deinit { passageStart?.cancel() }

  func cancelPassageStart() {
    guard let passageStart else { return }
    passageStart.cancel()
    self.passageStart = nil
    player?.currentItem?.cancelPendingSeeks()
  }

  func pauseMedia() {
    cancelPassageStart()
    player?.pause()
  }

  let lecture = LectureSession()

  func playPassage(from start: Double, to end: Double?) {
    guard let player, let item = player.currentItem, start.isFinite, start >= 0 else { return }
    let stop = end ?? (start + 5)
    guard stop.isFinite, stop > start else { return }
    lecture.clear()
    pauseMedia()
    item.forwardPlaybackEndTime = .invalid
    // A cold item can accept a requested rate before its initial seek completes.
    // Only the latest successful seek may arm the excerpt and start playback.
    passageStart = Task { @MainActor [weak self] in
      defer { if !Task.isCancelled { self?.passageStart = nil } }
      guard !Task.isCancelled else { return }
      // Filter before bridging to async. Consuming the initial .unknown
      // asynchronously can miss a fast transition to .readyToPlay.
      var readiness = item.publisher(for: \.status, options: [.initial, .new])
        .first { $0 != .unknown }.values.makeAsyncIterator()
      guard await readiness.next() == .readyToPlay, !Task.isCancelled,
            self?.player === player, player.currentItem === item else { return }
      let positioned = await player.seek(to: CMTime(seconds: start, preferredTimescale: 600),
                                         toleranceBefore: .zero, toleranceAfter: .zero)
      guard positioned, !Task.isCancelled, self?.player === player,
            player.currentItem === item, item.status == .readyToPlay else { return }
      item.forwardPlaybackEndTime = CMTime(seconds: stop, preferredTimescale: 600)
      player.play()
    }
  }
  @Published var book: Document?
  @Observable fileprivate final class PageState {
    var index = 0
  }
  private let pageState = PageState()
  // PDFKit, history and position saves need the new values synchronously.
  // Page labels observe the index directly. During a map tap only the
  // full notebook refresh waits for the controls.
  private var presentingMapCard = false
  var page: Int {
    get { pageState.index }
    set { setPage(newValue, broadcast: true) }
  }
  private func setPage(_ newValue: Int, broadcast: Bool) {
    guard newValue != pageState.index else { return }
    if broadcast && !presentingMapCard { objectWillChange.send() }
    pageState.index = newValue
  }
  private(set) var trail = PDFPageTrail() {
    willSet { if !presentingMapCard { objectWillChange.send() } }
  }

  func presentMapCard(_ id: UUID, on position: MapScrollPosition, then select: @escaping () -> Void) {
    position.present(id) { [weak self] in
      self?.presentingMapCard = false
      self?.objectWillChange.send()
      select()
    }
    presentingMapCard = true
  }

  lazy var pageChanges = NotificationCenter.default.publisher(for: .PDFViewPageChanged, object: view)
    .eraseToAnyPublisher()

  var reduceMotion = false

  // A valid page notification can also require saving the viewport
  // even when the offset observer has already updated the page index.
  @discardableResult func syncVisiblePage() -> Bool {
    guard view.pendingReadingOffset == nil,
          let pdf = view.document, let p = view.liveReadingPage,
          p.document === pdf, book != nil else { return false }
    let index = pdf.index(for: p)
    guard index != NSNotFound, index < pdf.pageCount else { return false }
    if !view.isSmoothScrolling { setPage(index, broadcast: !notebookHistory) }
    return true
  }
  private var positionSave: Task<Void, Never>?

  func schedulePositionSave(_ save: @escaping @MainActor (String, Int, Double) -> Void) {
    guard positionSave == nil else { return }
    positionSave = Task { [weak self] in
      repeat {
        do { try await Task.sleep(for: .milliseconds(400)) } catch { return }
      } while self?.view.documentView?.enclosingScroll.map({ $0.isDecelerating || $0.isDragging }) == true
      self?.flushPosition(save)
    }
  }

  func flushPosition(_ save: (String, Int, Double) -> Void) {
    if let book, let player, let seconds = player.currentTime().seconds.finiteTime, mediaDuration > 0 {
      save(book.md5, ReadingProgress.seconds(seconds), 0)
      return
    }
    // Switching to Single Page can keep the badge on page two without
    // a page-change event, even when the saved top edge was on page one.
    guard positionSave != nil || displayMode == .singlePage else { return }
    positionSave?.cancel()
    positionSave = nil
    guard let book else { return }
    if displayMode == .singlePage, view.document?.page(at: page) != nil {
      save(book.md5, page, 0)
    } else if let position = view.positionForSaving() {
      save(book.md5, position.index, position.offset)
    }
  }
  private var trails: [UUID: PDFPageTrail] = [:]
  private let notebookHistory: Bool
  private var coalescingJump = false

  func retainHistory(_ books: [Document]) {
    trail.retain(Set(books.map(\.md5)))
  }

  func switchToExcerpt(_ action: () -> Void) {
    coalescingJump = true
    defer { coalescingJump = false }
    action()
  }
  @Published var query = "" { didSet { if query != oldValue { restartFind() } } }
  @Published private(set) var finding = false
  @Published private(set) var matchCount = 0
  @Published private(set) var matchIndex = 0
  private var matches: [PDFSelection] = []
  private var findEvents = Set<AnyCancellable>()
  private var findDelay: Task<Void, Never>?
  private var findInFlight = false
  private var acceptsMatches = false
  private var findReady = false
  private var anchors: [Int: [(id: UUID, bounds: CGRect, path: CGPath?)]] = [:]
  private(set) var resolvedTextLines: [UUID: [HighlightRect]] = [:]
  private(set) var emphasisAnchors: [Int: [(id: UUID, line: HighlightRect)]] = [:]
  private var marks: [PDFAnnotation] = []
  private let sourceMarkup = PDFImport.SourceMarkup()
  var displayMode: PDFReaderDisplayMode {
    view.displayMode == .singlePage ? .singlePage : .continuous
  }

  func setDisplayMode(_ mode: PDFReaderDisplayMode) {
    guard mode != displayMode else { return }
    view.cancelSmoothScroll(notify: false)
    // PDFKit may publish a different current page while rebuilding its layout.
    let target = page
    let active = view.document?.page(at: target)
    let saved = mode == .singlePage
      ? PDFModeReturnPoint(activePage: active, edge: view.positionForSaving()) : nil
    let destination = view.modeReturnPoint?.destination(for: active)
    let selection = view.currentSelection
    view.isRestoringPosition = true
    defer { view.isRestoringPosition = false }
    if !presentingMapCard { objectWillChange.send() }
    view.displayMode = mode == .continuous ? .singlePageContinuous : .singlePage
    view.applySubtlePageSeparators()
    view.configureScrollView()
    view.autoScales = true
    view.layoutDocumentView()
    displayPage(target)
    view.updatePageSeparators()
    view.modeReturnPoint = saved
    if mode == .continuous, let destination {
      view.go(to: destination)
      view.layoutIfNeeded()
      view.rememberAnchor(destination, page: active)
      NotificationCenter.default.post(name: .readerPageActivity, object: view)
    }
    if let selection { view.setCurrentSelection(selection, animate: false) }
  }

  init(notebookHistory: Bool = false) {
    self.notebookHistory = notebookHistory
    view.didRestorePage = { [weak self] index in self?.page = index }
    view.onScrollOffsetChange = { [weak self] in
      guard let self, !self.view.isSmoothScrolling else { return }
      self.syncVisiblePage()
    }
    view.onPerformDestination = { [weak self] destination in
      self?.goToValidatedDestination(destination) ?? false
    }
    view.autoScales = true
    view.displayMode = .singlePageContinuous
    view.displayDirection = .vertical
    view.applySubtlePageSeparators()
    view.configureScrollView()
  }

  func show(_ book: Document?, library: Library, cards: [NoteCard], page target: Int? = nil,
            continuingFind: Bool = false, replay: Bool = false) {
    let origin = notebookHistory && !replay && self.book != nil && self.book?.id != book?.id
      && (view.document != nil || player != nil) ? historyPosition : nil
    view.beginNavigation()
    if !notebookHistory, let previous = self.book { trails[previous.id] = trail }
    self.book = book
    // Keep the field and requested index, never PDFSelections from the old PDF.
    let resumeFind = continuingFind && target == nil && !query.isEmpty
    if resumeFind { clearFindResults() } else { query = "" }
    findEvents.removeAll()
    findInFlight = false
    mediaEvents.removeAll()
    mediaDuration = 0
    lecture.clear()
    lecture.showing = false
    pauseMedia()
    player = nil
    if let book, book.isMedia, FileManager.default.fileExists(atPath: library.source(book).path) {
      let item = AVPlayerItem(url: library.source(book))
      player = AVPlayer(playerItem: item)
      if book.lastPageIndex > 0, book.totalPages == 0 || book.lastPageIndex < book.totalPages {
        player?.seek(to: CMTime(seconds: Double(book.lastPageIndex), preferredTimescale: 600))
      }
      item.publisher(for: \.duration).receive(on: DispatchQueue.main).sink { [weak self, weak item] value in
        guard let self, let item, item === self.player?.currentItem else { return }
        self.mediaDuration = value.seconds.isFinite ? max(0, value.seconds) : 0
      }.store(in: &mediaEvents)
      NotificationCenter.default.publisher(for: .AVPlayerItemDidPlayToEndTime, object: item)
        .receive(on: DispatchQueue.main).sink { [weak item] _ in
          item?.forwardPlaybackEndTime = .invalid
        }.store(in: &mediaEvents)
    }
    hidesPageNumbers = book.map { !$0.isMedia && PDFPageNumberPreferences.isHidden(for: $0.md5) } ?? false
    view.hidesPageNumbers = hidesPageNumbers
    view.draggedLines = []
    sourceMarkup.reset(in: view)
    epub.reset()
    view.document = book.flatMap { $0.isMedia ? nil : PDFDocument(url: library.source($0)) }
    observeFind()
    view.applySubtlePageSeparators()
    view.configureScrollView()
    view.autoScales = true
    mark(cards)
    let count = view.document?.pageCount ?? 0
    if !notebookHistory {
      let prior = book.flatMap { trails[$0.id] } ?? PDFPageTrail()
      trail = prior.fits(count) ? prior : PDFPageTrail()
    } else if book == nil || (count > 0 && !trail.fits(count, document: book?.md5)) {
      trail = PDFPageTrail()
    }
    displayPage(target ?? book?.lastPageIndex ?? 0)
    view.updatePageSeparators()
    // PDFKit can lose a pre-layout page jump even at the top of a later page.
    if target == nil, let book, book.lastPageOffsetY.isFinite,
       page > 0 || book.lastPageOffsetY > 1,
       let savedPage = view.document?.page(at: page), displayMode == .continuous {
      let bounds = savedPage.bounds(for: .cropBox)
      let point = CGPoint(x: bounds.minX, y: max(bounds.minY, bounds.maxY - max(0, book.lastPageOffsetY)))
      view.pendingReadingOffset = PDFDestination(page: savedPage, at: point)
      view.restoreReadingOffsetIfReady()
    }
    if let origin, let book, view.document != nil || player != nil {
      let destination = book.isMedia ? book.lastPageIndex : page
      trail.visit(from: origin, to: PDFPageVisit(destination, document: book.md5))
    }
    if resumeFind {
      guard view.document != nil else { query = ""; return }
      finding = true
      findReady = true
      startFindIfReady()
    }
  }
  private var historyPosition: PDFPageVisit {
    let key = notebookHistory ? book?.md5 : nil
    if let player { return PDFPageVisit(ReadingProgress.seconds(player.currentTime().seconds), document: key) }
    return PDFPageVisit(page, edge: displayMode == .continuous ? view.positionForSaving() : nil, document: key)
  }

  private func recordJump(from origin: PDFPageVisit, to destination: PDFPageVisit? = nil) {
    let resolved = destination ?? historyPosition
    if coalescingJump { trail.resolveExcerpt(resolved) }
    else { trail.visit(from: origin, to: resolved) }
    // A jump inside one long page can scroll without a PDFViewPageChanged.
    NotificationCenter.default.post(name: .readerPageActivity, object: view)
  }

  func go(_ index: Int) {
    guard let count = view.document?.pageCount, count > 0 else { return }
    let origin = historyPosition
    displayPage(max(0, min(index, count - 1)))
    recordJump(from: origin)
  }

  @discardableResult
  private func goToValidatedDestination(_ destination: PDFDestination) -> Bool {
    guard let pdf = view.document, let target = destination.page, target.document === pdf else { return false }
    let index = pdf.index(for: target)
    guard index != NSNotFound, (0..<pdf.pageCount).contains(index) else { return false }
    if view.isSmoothScrolling {
      view.cancelSmoothScroll()
      syncVisiblePage()
    }
    let origin = historyPosition
    view.beginNavigation()
    view.goDirectly(to: destination)
    page = index
    recordJump(from: origin)
    return true
  }

  func go(to destination: PDFDestination) {
    goToValidatedDestination(destination)
  }

  func stepHistory(forward: Bool, open: (PDFPageVisit) -> Bool = { _ in false }) {
    var path = trail
    let current = historyPosition
    guard let visit = path.step(forward: forward, leaving: current) else { return }
    if visit.document != current.document {
      if open(visit) { trail = path }
      return
    }
    guard let pdf = view.document, let active = pdf.page(at: visit.page) else { return }
    trail = path
    view.isRestoringPosition = true
    defer { view.isRestoringPosition = false }
    if displayMode == .continuous, let destination = visit.destination(in: pdf) {
      view.beginNavigation()
      view.go(to: destination)
      view.layoutIfNeeded()
      view.rememberAnchor(destination, page: active)
      page = visit.page
    } else {
      displayPage(visit.page)
    }
    NotificationCenter.default.post(name: .readerPageActivity, object: view)
  }

  private func displayPage(_ index: Int) {
    view.beginNavigation()
    guard let pdf = view.document, let p = pdf.page(at: max(0, min(index, pdf.pageCount - 1)))
    else { return }
    view.go(to: p)
    page = pdf.index(for: p)
    // A jump before the host attaches supersedes any saved offset. PDFKit
    // can show page one during its first layout even after go(to:) succeeds.
    if page > 0, displayMode == .continuous, view.superview == nil || view.bounds.isEmpty {
      let bounds = p.bounds(for: .cropBox)
      view.pendingReadingOffset = PDFDestination(page: p, at: CGPoint(x: bounds.minX, y: bounds.maxY))
    }
  }
  private func observeFind() {
    guard let pdf = view.document else { return }
    let center = NotificationCenter.default
    center.publisher(for: .PDFDocumentDidFindMatch, object: pdf)
      .receive(on: DispatchQueue.main).sink { [weak self] event in
        guard let self, event.object as? PDFDocument === view.document, acceptsMatches,
              let match = event.userInfo?[PDFDocumentFoundSelectionKey] as? PDFSelection,
              let readable = view.readableSelection(match) else { return }
        matches.append(readable)
      }.store(in: &findEvents)
    center.publisher(for: .PDFDocumentDidEndFind, object: pdf)
      .receive(on: DispatchQueue.main).sink { [weak self] event in
        guard let self, event.object as? PDFDocument === view.document else { return }
        findInFlight = false
        if acceptsMatches {
          acceptsMatches = false
          matchCount = matches.count
          matchIndex = min(matchIndex, max(0, matchCount - 1))
          finding = false
          showMatch()
        }
        startFindIfReady()
      }.store(in: &findEvents)
  }

  private func clearFindResults() {
    findDelay?.cancel()
    findReady = false
    if acceptsMatches {
      acceptsMatches = false
      view.document?.cancelFindString()
    }
    matches.removeAll()
    matchCount = 0
    view.highlightedSelections = nil
    // Find temporarily suspends the passage bar and can match exactly
    // the range that was selected before the search.
    view.draggedLines = []
    view.clearSelection()
  }

  private func restartFind() {
    clearFindResults()
    matchIndex = 0
    finding = !query.isEmpty && view.document != nil
    guard finding else { return }
    findDelay = Task { [weak self] in
      do { try await Task.sleep(for: .milliseconds(180)) } catch { return }
      self?.findReady = true
      self?.startFindIfReady()
    }
  }

  // PDFKit sends an end notification even for a cancelled search. Drain
  // that run before accepting matches for a new query on the same PDF.
  private func startFindIfReady() {
    guard findReady, !findInFlight, let pdf = view.document else { return }
    findReady = false
    findInFlight = true
    acceptsMatches = true
    pdf.beginFindString(query, withOptions: .caseInsensitive)
  }

  func stepMatch(forward: Bool) {
    guard matchCount > 0 else { return }
    matchIndex = (matchIndex + (forward ? 1 : matchCount - 1)) % matchCount
    showMatch()
  }

  private func showMatch() {
    guard let pdf = view.document, matches.indices.contains(matchIndex) else { return }
    let match = matches[matchIndex]
    // The text field owns keyboard focus. PDFKit can suppress its native
    // selection tint then; highlightedSelections stays visible in the PDF.
    if let marker = match.copy() as? PDFSelection {
      marker.color = UIColor.systemBlue.withAlphaComponent(0.30)
      view.highlightedSelections = [marker]
    }
    let origin = historyPosition
    view.beginNavigation()
    view.setCurrentSelection(match, animate: !reduceMotion && !UIAccessibility.isReduceMotionEnabled)
    view.go(to: match)
    // In a tall split pane both pages may already be visible. PDFKit can
    // scroll to the match without changing its currentPage or notifying us.
    if let first = match.pages.first {
      let index = pdf.index(for: first)
      if index != NSNotFound {
        page = index
        recordJump(from: origin)
      }
    }
  }
  func mark(_ cards: [NoteCard]) {
    for a in marks { a.page?.removeAnnotation(a) }
    marks = []
    anchors.removeAll()
    resolvedTextLines.removeAll()
    emphasisAnchors.removeAll()
    markedCards = []
    guard let pdf = view.document, let book else { return }
    let matching = cards.filter { Database.bookHashesMatch($0.bookMD5 ?? "", book.md5) }
    sourceMarkup.update(matching, in: view)
    if book.documentType == "epub" {
      markedCards = matching
      epub.prepare(matching, in: pdf) { [weak self, weak pdf] in
        guard let self, let pdf, self.view.document === pdf else { return }
        self.mark(self.markedCards)
        if let id = self.epub.pending, let card = self.markedCards.first(where: { $0.id == id }),
           self.resolvedTextLines[id]?.first != nil {
          self.reveal(card)
        }
      }
      resolvedTextLines = epub.lines
    } else {
      resolvedTextLines = NoteCard.resolvePageQuotes(matching, in: pdf, imageSource: book)
    }
    for card in matching {
      addMark(for: card, in: pdf, book: book)
    }
  }

  private func addMark(for card: NoteCard, in pdf: PDFDocument, book: Document) {
    var lines = resolvedTextLines[card.id] ?? card.lines(in: pdf)
    // Resolve once per annotation refresh, never during scrolling or
    // SwiftUI layout. Keep the full crop as the tap target until edited.
    var visible = lines
    if !(card.highlightPicHash ?? "").isEmpty {
      let text = HighlightPassage.imageTextLines(for: card, anchors: lines, in: view, book: book)
      // A case-folded search hit or nearby endpoint is only a candidate.
      // Require the actual readable selection to reproduce the stored text.
      if card.highlightRects.isEmpty && card.excerptSegments.isEmpty { lines = text ?? [] }
      resolvedTextLines[card.id] = text
      visible = text ?? PDFHighlightResolver.expandBlockRectsIfNeeded(lines, in: pdf)
    }
    for r in lines { anchors[r.page, default: []].append((card.id, r.bounds, r.lassoPath)) }
    for r in visible {
      let a = r.lassoAnnotation() ?? PDFAnnotation(
        bounds: r.bounds, forType: .highlight,
        withProperties: nil)
      a.contents = "MarginGraph-" + card.id.uuidString
      a.color = palette(card.colorIndex).withAlphaComponent(0.65)
      pdf.page(at: r.page)?.addAnnotation(a)
      marks.append(a)
    }
    var emphasized = card.emphasisRects
    if emphasized.isEmpty && !card.emphasisList.isEmpty {
      let passage = EmphasisPassage(anchors: lines, pdf: pdf)
      emphasized = card.emphasisList.flatMap { passage.lines(for: $0) }
    }
    var drawn = Set<HighlightRect>()
    let emphasisKey = "MarginGraph-Emphasis-" + card.id.uuidString
    for line in emphasized where drawn.insert(line).inserted {
      guard (0..<pdf.pageCount).contains(line.page), let page = pdf.page(at: line.page),
            line.width > 0, line.height > 0, line.x.isFinite, line.y.isFinite,
            (line.x + line.width).isFinite, (line.y + line.height).isFinite,
            page.bounds(for: .mediaBox).intersects(line.bounds) else { continue }
      let annotation = DottedLineAnnotation(line: line)
      annotation.contents = emphasisKey
      page.addAnnotation(annotation)
      marks.append(annotation)
      emphasisAnchors[line.page, default: []].append((card.id, line))
    }
  }

  /// Incrementally add or replace annotations for a single card so floating
  /// toolbar actions (highlight, emphasize, merge, resize) respond instantly
  /// without rebuilding every annotation in the document.
  func updateMark(for card: NoteCard) {
    guard let pdf = view.document, let book else { return }
    let key = "MarginGraph-" + card.id.uuidString
    let emphasisKey = "MarginGraph-Emphasis-" + card.id.uuidString
    marks.removeAll { mark in
      guard mark.contents == key || mark.contents == emphasisKey else { return false }
      mark.page?.removeAnnotation(mark)
      return true
    }
    for page in anchors.keys { anchors[page]?.removeAll { $0.id == card.id } }
    for page in emphasisAnchors.keys { emphasisAnchors[page]?.removeAll { $0.id == card.id } }
    resolvedTextLines.removeValue(forKey: card.id)
    markedCards.removeAll { $0.id == card.id }
    guard Database.bookHashesMatch(card.bookMD5 ?? "", book.md5) else { return }
    markedCards.append(card)
    addMark(for: card, in: pdf, book: book)
  }
  func recolor(_ id: UUID, index: Int) {
    let key = "MarginGraph-" + id.uuidString
    for mark in marks where mark.contents == key {
      guard let page = mark.page else { continue }
      page.removeAnnotation(mark)
      mark.color = palette(index).withAlphaComponent(0.65)
      page.addAnnotation(mark)
    }
  }
  private var preparation: Task<Void, Never>?

  func prepareDestinations(on position: MapScrollPosition) {
    preparation?.cancel()
    preparation = Task { [weak self, weak position] in
      do { try await Task.sleep(for: .milliseconds(240)) } catch { return }
      guard let self, let position, let paper = position.paper, paper.window != nil,
            let scroll = paper.enclosingScroll, let pdf = view.document,
            !scroll.isDragging, !scroll.isDecelerating,
            view.documentView?.enclosingScroll.map({ $0.isDragging || $0.isDecelerating }) != true else { return }
      var ids: [UUID] = []
      for page in view.visiblePages where page.document === pdf {
        let visible = view.convert(view.bounds, to: page)
        for line in anchors[pdf.index(for: page)] ?? [] where visible.intersects(line.bounds) {
          if !ids.contains(line.id) { ids.append(line.id) }
        }
      }
      while position.buffer.heldViewport == nil, position.paper === paper, paper.window != nil,
            !position.buffer.prepare(ids, frames: paper.frames, viewport: scroll.bounds.size,
                                     scale: paper.mapScale, batch: 3) {
        do { try await Task.sleep(for: .milliseconds(48)) } catch { return }
        guard !scroll.isDragging, !scroll.isDecelerating, view.document === pdf,
              view.documentView?.enclosingScroll.map({ $0.isDragging || $0.isDecelerating }) != true else { return }
      }
    }
  }

  func hits(at point: CGPoint) -> Set<UUID> {
    guard let pdf = view.document, let page = view.page(for: point, nearest: false) else {
      return []
    }
    let local = view.convert(point, to: page)
    let lines = anchors[pdf.index(for: page)] ?? []
    let exact = lines.filter {
      $0.bounds.contains(local) && ($0.path?.contains(local, using: .evenOdd) ?? true)
    }
    if !exact.isEmpty { return Set(exact.map(\.id)) }
    let tolerance = 5 / max(view.scaleFactor, 0.01)
    return Set(
      lines.filter { $0.path == nil && $0.bounds.insetBy(dx: -tolerance, dy: -tolerance).contains(local) }.map(\.id))
  }

  func owners(of lines: [HighlightRect]) -> Set<UUID> {
    var owners: Set<UUID>?
    for line in lines {
      let matches = Set((anchors[line.page] ?? []).filter {
        $0.path == nil && $0.bounds.insetBy(dx: -2, dy: -2).contains(line.bounds)
      }.map(\.id))
      owners = owners?.intersection(matches) ?? matches
      if owners?.isEmpty == true { return [] }
    }
    return owners ?? []
  }

  func cardsOnPage(_ index: Int, cards: [NoteCard]) -> [NoteCard] {
    guard let book, let pdf = view.document, (0..<pdf.pageCount).contains(index) else { return [] }
    let lines = anchors[index] ?? []
    var first: [UUID: CGRect] = [:]
    for line in lines where first[line.id] == nil { first[line.id] = line.bounds }
    return cards.filter { card in
      guard Database.bookHashesMatch(card.bookMD5 ?? "", book.md5) else { return false }
      if first[card.id] != nil { return true }
      if book.documentType == "epub" {
        if EPUBPassages.needsSearch(card) { return false }
        if let chapter = EPUBPassages.chapterPage(card, in: pdf) { return chapter == index }
      }
      guard let start = card.startPage else { return false }
      return start == index
        || (card.highlightRects.isEmpty && card.excerptSegments.isEmpty
          && start < index && index <= (card.endPage ?? start))
    }.sorted {
      let a = first[$0.id]
      let b = first[$1.id]
      if a?.maxY != b?.maxY { return (a?.maxY ?? -.infinity) > (b?.maxY ?? -.infinity) }
      if a?.minX != b?.minX { return (a?.minX ?? 0) < (b?.minX ?? 0) }
      return $0.heading.localizedStandardCompare($1.heading) == .orderedAscending
    }
  }

  private func predictedVisit(at targetOffset: CGPoint, in scroll: UIScrollView, fallbackPage: Int) -> PDFPageVisit {
    let key = notebookHistory ? book?.md5 : nil
    guard displayMode == .continuous, !view.bounds.isEmpty else {
      return PDFPageVisit(fallbackPage, document: key)
    }
    let currentOffset = scroll.contentOffset
    let currentEdgeInScroll = view.convert(view.readingEdge, to: scroll)
    let futureEdgeInScroll = CGPoint(
      x: currentEdgeInScroll.x + (targetOffset.x - currentOffset.x),
      y: currentEdgeInScroll.y + (targetOffset.y - currentOffset.y)
    )
    let futureEdgeInView = view.convert(futureEdgeInScroll, from: scroll)
    guard let pdf = view.document,
          let edgePage = view.page(for: futureEdgeInView, nearest: true),
          edgePage.document === pdf else {
      return PDFPageVisit(fallbackPage, document: key)
    }
    let edgeIndex = pdf.index(for: edgePage)
    let box = edgePage.bounds(for: .cropBox)
    let offset = box.maxY - view.convert(futureEdgeInView, to: edgePage).y
    guard edgeIndex != NSNotFound, offset.isFinite else {
      return PDFPageVisit(fallbackPage, document: key)
    }
    return PDFPageVisit(fallbackPage, edge: (edgeIndex, min(box.height, max(0, offset))), document: key)
  }

  func reveal(_ card: NoteCard, at target: HighlightRect? = nil) {
    guard let pdf = view.document else { return }
    epub.pending = nil
    if book?.documentType == "epub", EPUBPassages.needsSearch(card), resolvedTextLines[card.id]?.first == nil {
      epub.pending = card.id
      return
    }
    let lines = resolvedTextLines[card.id] ?? card.lines(in: pdf)
    if let line = target.flatMap({ lines.contains($0) ? $0 : nil }) ?? lines.first,
      let page = pdf.page(at: line.page) {
      let origin = historyPosition
      view.beginNavigation()
      // PDFKit's go(to:on:) first visits the page and refreshes annotations
      // at the intermediate offset. In a laid-out continuous document we
      // can scroll directly to the passage, just as the user would.
      var smoothContinuousTarget: (UIScrollView, CGPoint, TimeInterval)?
      var predictedDestination: PDFPageVisit?
      UIView.performWithoutAnimation {
        let targetRect = line.bounds.insetBy(dx: -12, dy: -16)
        if displayMode == .continuous, let scroll = view.documentView?.enclosingScroll,
           !scroll.bounds.isEmpty, !scroll.isZooming {
          let content = CGRect(origin: .zero, size: scroll.contentSize)
          var rect = view.convert(view.convert(targetRect, from: page), to: scroll)
          if !rect.isEmpty, content.intersects(rect) {
            // Leave reading room below the first line. Scrolling just its
            // bounds can put the excerpt behind the page badge at the foot.
            rect.size.height = max(rect.height, scroll.bounds.height * 0.78)
            let clamped = rect.intersection(content)
            let minX = -scroll.adjustedContentInset.left
            let maxX = max(minX, scroll.contentSize.width - scroll.bounds.width + scroll.adjustedContentInset.right)
            let currentX = scroll.contentOffset.x
            let desiredX: CGFloat
            if clamped.minX < currentX || clamped.width >= scroll.bounds.width {
              desiredX = clamped.minX
            } else if clamped.maxX > currentX + scroll.bounds.width {
              desiredX = clamped.maxX - scroll.bounds.width
            } else {
              desiredX = currentX
            }
            let targetX = min(maxX, max(minX, desiredX))
            let minY = -scroll.adjustedContentInset.top
            let maxY = max(minY, scroll.contentSize.height - scroll.bounds.height + scroll.adjustedContentInset.bottom)
            let currentY = scroll.contentOffset.y
            let desiredY: CGFloat
            if clamped.minY < currentY || clamped.height >= scroll.bounds.height {
              desiredY = clamped.minY
            } else if clamped.maxY > currentY + scroll.bounds.height {
              desiredY = clamped.maxY - scroll.bounds.height
            } else {
              desiredY = currentY
            }
            let targetY = min(maxY, max(minY, desiredY))
            let targetOffset = CGPoint(x: targetX, y: targetY)
            let distance = hypot(targetX - currentX, targetY - currentY)
            let shouldAnimate = PDFNearbyScroll.shouldAnimate(
              distance: distance,
              viewportHeight: scroll.bounds.height,
              requestedAnimated: !scroll.isDragging && scroll.contentSize.height > PDFNearbyScroll.minViewportHeight,
              reduceMotion: reduceMotion || UIAccessibility.isReduceMotionEnabled,
              isWindowReady: view.window != nil && !view.bounds.isEmpty,
              isRestoring: view.isRestoringPosition
            )
            if shouldAnimate {
              let duration = PDFNearbyScroll.duration(distance: distance, viewportHeight: scroll.bounds.height)
              predictedDestination = predictedVisit(at: targetOffset, in: scroll, fallbackPage: line.page)
              smoothContinuousTarget = (scroll, targetOffset, duration)
            } else {
              if scroll.isDecelerating {
                scroll.setContentOffset(scroll.contentOffset, animated: false)
              }
              if distance > PDFNearbyScroll.settleEpsilon {
                scroll.setContentOffset(targetOffset, animated: false)
              }
            }
            return
          }
        }
        if view.currentPage !== page { view.go(to: page) }
        view.go(to: targetRect, on: page)
      }
      if let (scroll, offset, duration) = smoothContinuousTarget {
        view.scrollSmoothly(to: offset, in: scroll, duration: duration) { [weak self] completed in
          guard let self, !completed else { return }
          self.view.updatePageSeparators()
          self.syncVisiblePage()
        }
      }
      if self.page != line.page { self.page = line.page }
      MapSelectionSample.navigate(card.id, view: view, page: page, rect: line.bounds)
      recordJump(from: origin, to: predictedDestination)
    } else if book?.documentType == "epub", let page = EPUBPassages.chapterPage(card, in: pdf) {
      go(page)
    } else if let index = card.startPage {
      go(index)
    }
  }

  func excerpt(topic: UUID) throws -> NoteCard {
    guard let pdf = view.document, let selection = view.readableSelection(view.currentSelection)
    else {
      throw DatabaseError.open("Touch and hold PDF text, adjust the selection, then tap Excerpt.")
    }
    let text = PDFHighlightResolver.normalizeExcerptParagraphs(selection)
    guard !text.isEmpty else {
      throw DatabaseError.open("Touch and hold PDF text, adjust the selection, then tap Excerpt.")
    }
    let rects = selection.selectionsByLine().flatMap { line in
      line.pages.map { p in
        let r = line.bounds(for: p)
        return HighlightRect(
          page: pdf.index(for: p), x: r.minX, y: r.minY, width: r.width, height: r.height)
      }
    }
    var card = NoteCard(
      topicId: topic, bookMD5: book?.md5, highlightText: text, startPage: rects.first?.page,
      endPage: rects.last?.page, highlightRects: rects)
    if card.startPage != card.endPage { card.excerptSegments = card.effectiveSegments }
    return card
  }
}

// Keep Observation tracking for live page changes off Reader and NotebookWorkspace.
private struct ObservedPageView<Content: View>: View {
  let pages: Pages
  @ViewBuilder let content: (Int) -> Content
  var body: some View { content(pages.page) }
}

// Keep every document toolbar touch target large enough to tap comfortably.
// When the pane is narrower than the full row, progressively fold related tools
// into grouped menus instead of shrinking buttons down to tiny slivers.
struct PDFToolLayout {
  static let minimumButtonWidth: CGFloat = 38
  static let tierButtonWidth: CGFloat = 40
  static let idealButtonWidth: CGFloat = 44
  static let compactDivider: CGFloat = 10

  let width: CGFloat
  let utility: CGFloat
  let pageNumber: CGFloat
  let bookmark: CGFloat
  let disclosure: CGFloat
  let leading: CGFloat
  let trailing: CGFloat
  let beforeBookmark: CGFloat
  let afterDisclosure: CGFloat
  let divider: CGFloat

  let foldUtilities: Bool
  let foldMarkup: Bool
  let foldExcerpt: Bool
  let foldFind: Bool
  let foldText: Bool

  var foldsAny: Bool { foldUtilities || foldMarkup || foldExcerpt || foldFind || foldText }
  var showsPageNumbers: Bool { !foldUtilities }

  init(available: CGFloat, split: Bool, reflow: Bool) {
    let navSlots = split ? 0 : 3 // Back, Undo, Redo
    // Full right utilities: PageNum, Find, TOC, Bibliography, Bookmark (1) + Disclosure (0.7),
    // [Reading Appearance], ViewToggle, Document Options.
    let fullUtilitySlots: CGFloat = (reflow ? 8 : 7) + 0.7
    let fullSlots = CGFloat(navSlots + 10) + fullUtilitySlots
    let foldUtilitiesSlots = CGFloat(navSlots + 10 + 4) // + Find, ReadingTools, ViewToggle, Options
    let foldMarkupSlots = CGFloat(navSlots + 7 + 4)     // 6 excerpt + MarkupTools + 4 right
    let foldExcerptSlots = CGFloat(navSlots + 4 + 4)    // Hand, Text, ExcerptTools, MarkupTools + 4 right
    let foldFindSlots = CGFloat(navSlots + 4 + 3)       // Hand, Text, ExcerptTools, MarkupTools + ReadingTools(w/Find), ViewToggle, Options
    let compactSlots = CGFloat(navSlots + 3 + 3)        // Hand, ExcerptTools(w/Text), MarkupTools + ReadingTools(w/Find), ViewToggle, Options

    let divW = Self.compactDivider
    let tierW = Self.tierButtonWidth
    let minW = Self.minimumButtonWidth

    if available >= fullSlots * tierW + divW {
      foldUtilities = false; foldMarkup = false; foldExcerpt = false; foldFind = false; foldText = false
    } else if available >= foldUtilitiesSlots * tierW + divW {
      foldUtilities = true; foldMarkup = false; foldExcerpt = false; foldFind = false; foldText = false
    } else if available >= foldMarkupSlots * tierW {
      foldUtilities = true; foldMarkup = true; foldExcerpt = false; foldFind = false; foldText = false
    } else if available >= foldExcerptSlots * tierW {
      foldUtilities = true; foldMarkup = true; foldExcerpt = true; foldFind = false; foldText = false
    } else if available >= foldFindSlots * minW {
      foldUtilities = true; foldMarkup = true; foldExcerpt = true; foldFind = true; foldText = false
    } else {
      foldUtilities = true; foldMarkup = true; foldExcerpt = true; foldFind = true; foldText = true
    }

    let hasDivider = !foldMarkup
    let usedSlots: CGFloat =
      if !foldUtilities { fullSlots }
      else if !foldMarkup { foldUtilitiesSlots }
      else if !foldExcerpt { foldMarkupSlots }
      else if !foldFind { foldExcerptSlots }
      else if !foldText { foldFindSlots }
      else { compactSlots }

    let reservedDivider: CGFloat = hasDivider ? divW : 0
    let slotWidth = usedSlots > 0
      ? min(Self.idealButtonWidth, max(0, available - reservedDivider) / usedSlots)
      : 0

    width = slotWidth
    utility = slotWidth
    pageNumber = slotWidth
    bookmark = slotWidth
    disclosure = slotWidth * 0.7
    divider = hasDivider ? min(divW, max(0, available - usedSlots * slotWidth)) : 0
    leading = 0
    trailing = 0
    beforeBookmark = 0
    afterDisclosure = 0
  }
}

struct Reader: View {
  @Environment(\.zettelNavigation) private var zettelNavigation
  let topic: Topic
  let db: Database
  var initialCard: UUID? = nil
  var initialStudySplit: Bool? = nil
  var bookOnly = false
  var initialViewMode: NotebookViewMode? = nil
  var openingLink = false
  var initialSourceDocument: UUID? = nil
  var initialWindow: NotebookWindow? = nil
  @Environment(\.supportsMultipleWindows) private var supportsMultipleWindows
  @Environment(\.openWindow) private var openWindow
  @Environment(\.dismissWindow) private var dismissWindow
  @State private var pendingNotebookRefresh = false
  @State var newPDFs: NewPDFs? = nil
  @State private var revealedParents = Set<UUID>()
  private struct PassageJump: Equatable {
    let card: UUID
    let sourceDocument: UUID?
  }
  @State private var linkedPassage: PassageJump?
  @State private var appliedStudyLayout = false
  @State private var loadedTopic: UUID?

  // Snapshot the last choice when entering from either shelf. Existing
  // windows, links and jumps to a specific passage keep their own layout.
  static func fromShelf(topic: Topic, db: Database, bookOnly: Bool = false) -> Reader {
    Reader(topic: topic, db: db, bookOnly: bookOnly, initialViewMode: NotebookViewMode.lastSelection(in: LibraryStorage.current.defaults))
  }
  @State private var openedInitialCard = false
  @State private var pendingInitialPassage: UUID?
  @Environment(\.dismiss) private var leaveNotebook
  @Environment(\.showFleetingCapture) private var showFleetingCapture
  @Environment(\.showMarginNoteImport) private var showMarginNoteImport
  private enum PaneMenu: Hashable {
    case settings, notebookActions, share, exportOptions, documentActions, bookmarks, contents, appearance, documents, media
    case excerptTools(includesText: Bool), markupTools, readingTools(includesFind: Bool)

    var isExcerptTools: Bool {
      if case .excerptTools = self { return true }
      return false
    }

    var isReadingTools: Bool {
      if case .readingTools = self { return true }
      return false
    }
  }
  @State private var paneMenu: PaneMenu?
  @State private var fromDocument = false
  @State private var savedPages: Set<Int> = []
  @EnvironmentObject var store: Store
  @StateObject private var pages = Pages(notebookHistory: true)
  @State private var books: [Document] = []
  @State private var cards: [NoteCard] = []
  @State private var links: [CardLink] = []
  @State private var maps = MindMapLayers.Index([])
  @State private var layer: UUID?
  @State private var displayed: [NoteCard] = []
  @State private var branch: MapFocus?
  @State private var branchFolds: Set<UUID> = []
  @State private var originalZoom: CGFloat?
  @State private var layerSheet: LayerSheet?
  @State private var textLines: [CardLink] = []
  @State private var destination: (card: LinkedDestination, showMap: Bool)?
  @State private var preview: LinkedDestination?
  @State private var previewMainID: UUID?
  @State private var mode = "Automatic"
  @State private var readerControlsRevealed = false
  @Environment(\.dynamicTypeSize) private var dynamicTypeSize
  @Environment(\.accessibilityVoiceOverEnabled) private var voiceOverEnabled
  @Environment(\.accessibilityReduceMotion) private var reduceMotion
  @State private var revealSource = 0
  @State private var revealSplit = 0
  @Environment(\.horizontalSizeClass) private var horizontalSizeClass
  @Environment(\.colorScheme) private var scheme
  @Environment(\.scenePhase) private var scenePhase
  @State private var viewportMemory: NotebookMapViewport?
  @State private var mapPosition = MapScrollPosition()
  @State private var mapZoom: CGFloat = 1
  @State private var overviewExpanded: Bool?
  @State private var outlineFilter = OutlineFilter()
  @StateObject private var mapSearch = MapSearch()
  @State private var mapHistory = MapHistory()
  @State private var passageID: UUID?
  @State private var choosingHighlight = false
  @State private var freeNote: NoteCard?
  @State private var paperPlacement: MapPaperPlacement?
  @State private var editingLinksFor: UUID?
  @State private var editing: NoteCard?
  @State private var selection: NoteCard?
  @State private var selectionUse = SelectionUse.passage
  @State private var selectionDraft: NoteCard?
  @State private var followID: UUID?
  @State private var picking = false
  @State private var mediaMark: Double?
  @State private var fullScreenVideo = false
  @State private var savingMediaExcerpt = false
  @State private var documentManager: StudyDocumentSheetMode?
  @State private var importAfterManager = false
  @State private var closing: Document?
  @State private var tabContentWidth: CGFloat?
  @State private var tabViewportWidth: CGFloat = 0
  @State private var reconnect: Document?
  @State private var epubFailure: String?
  @State private var epubRetry = 0
  @State private var review = false
  @State private var exportPDF = false
  @State private var share: SharedFile?
  @State private var search = false
  @FocusState private var findingText: Bool
  @State private var captureOCR = false
  @State private var pdfTool: MarginNotePDFTool = .hand
  private var capturingImage: Bool { pdfTool == .marquee || pdfTool == .lasso }
  @State private var crop: CropSource?
  @State private var appearanceRender: Task<Void, Never>?
  @State private var appearancePreview: PreparedBookLayout?
  @State private var appearancePosition = BookReadingPosition()
  @State private var ink: InkSession?
  @State private var versions: VersionRequest?
  @State private var options: DocumentOptions?
  @State private var importing: Document?
  @State private var outline: [PDFOutlineItem] = []
  @State private var contentsTopY: CGFloat?
  @State private var pageCards: PageCards?
  @State private var emphasisChoices: EmphasisChoices?
  @State private var selectingPDFText = false
  @State private var pickedCard: NoteCard?
  @State private var choosingCitation = false
  @State private var bibliographyDocument: Document?
  @State private var reference: BibTeXEntry?
  @State private var jump = false
  @State private var rename = false
  @State private var title = ""
  @State private var selected: UUID?
  @State private var tappedEmphasis: PassageEmphasisEdit?
  @State private var pdfToolbarID: UUID?
  @State private var pdfNoteMenu: PDFNoteMenu.Target?
  @State private var deletingPassage: SavedPDFHighlight?
  @State private var lookupRequest: DictionaryLookupRequest?
  @State private var quickCommentRequest: QuickCommentRequest?
  @State private var quickTagRequest: QuickTagRequest?

  private struct QuickCommentRequest: Identifiable {
    let id = UUID()
    let targetCard: NoteCard?
    let excerpt: NoteCard?
    let anchorFrame: CGRect
  }

  private struct QuickTagRequest: Identifiable {
    let id = UUID()
    var targetCard: NoteCard?
    let excerpt: NoteCard?
    let anchorFrame: CGRect
  }
  @State private var showDictionarySettings = false
  @State private var appleDictionaryTerm: AppleDictionaryTerm?
  @State private var pomodoroSessionID = UUID()
  // PDF selections and new media excerpts show the card row without
  // a second floating toolbar. Tapping a map card opens both.
  private struct MapActions {
    var rowID: UUID?
    private var showsToolbar = false
    init(rowID: UUID? = nil) { self.rowID = rowID }

    var toolbarID: UUID? {
      get { showsToolbar ? rowID : nil }
      set {
        rowID = newValue
        showsToolbar = newValue != nil
      }
    }
  }
  @State private var mapActions = MapActions()
  @State private var deletingCard: NoteCard?
  private struct DeckRequest: Identifiable {
    let card: NoteCard
    let choices: [ReviewDeckItem]
    var id: UUID { card.id }
  }
  @State private var deckRequest: DeckRequest?
  private func publishNotebookChange() {
    guard store.db === db else { return }
    store.notebookChanges.send((topic.id, ObjectIdentifier(pages)))
  }

  func refresh(notify: Bool = true) throws {
    try store.refresh()
    try reloadNotebook()
    pages.mark(cards)
    if notify { publishNotebookChange() }
  }

  private func receiveNotebookChange() {
    guard pendingNotebookRefresh, scenePhase == .active, ink == nil, store.db === db else { return }
    pendingNotebookRefresh = false
    store.run {
      // Keep this window's navigation, drafts and undo stack. Never echo
      // another reader's changes back through the shared catalog.
      try reloadNotebook()
      pages.mark(cards)
      if let selected, !cards.contains(where: { $0.id == selected }) {
        self.selected = nil
        mapActions.toolbarID = nil
        pdfToolbarID = nil
      }
    }
  }

  private func reloadNotebook() throws {
    books = try db.documentsForTopic(id: topic.id)
    let graph = try db.notebookGraph(id: topic.id)
    cards = NoteCard.filterMarginNoteDocumentRootCard(from: graph.cards)
    links = graph.links
    refreshMap()
  }

  private func refreshMap() {
    if let book = pages.book, let pdf = pages.view.document {
      cards = EPUBPassages.visibleCards(cards, links: links, book: book, pdf: pdf)
    }
    let visible = bookOnly
      ? pages.book.map { NoteCard.forBook($0.md5, in: cards) } ?? cards : cards
    maps = MindMapLayers.Index(visible)
    switchMap(layer)
    textLines = NoteTextLinks.connections(in: visible)
  }
  private func savePosition(_ hash: String, _ index: Int, _ offset: Double) {
    store.run { try db.updateDocumentPosition(md5: hash, pageIndex: index, pageOffsetY: offset) }
    if let i = books.firstIndex(where: { $0.md5 == hash }), books[i].lastPageIndex != index {
      books[i].lastPageIndex = index
    }
  }

  private func cacheLength(_ length: Int) {
    guard length > 0, let book = pages.book, let i = books.firstIndex(where: { $0.id == book.id }),
          books[i].totalPages != length else { return }
    store.run { try db.updateDocumentPages(id: book.id, pages: length) }
    books[i].totalPages = length
  }

  private func stepHistory(_ forward: Bool) {
    pages.stepHistory(forward: forward) { destination in
      guard let book = books.first(where: { $0.md5 == destination.document }) else { return false }
      show(book, restoring: destination)
      return pages.book?.id == book.id && (pages.view.document != nil || pages.player != nil)
    }
  }

  func show(_ book: Document?, page: Int? = nil, continuingFind: Bool = false,
            restoring: PDFPageVisit? = nil) {
    pages.flushPosition(savePosition)
    if pages.book?.id != book?.id { mediaMark = nil }
    if paneMenu == .contents || paneMenu == .appearance { closeMenu() }
    savedPages = book.flatMap { try? db.getBookmarks(for: $0.md5) } ?? []
    let saved = book.flatMap { try? db.getDocument(id: $0.id) }
    // A version switch can update the source marks in every notebook.
    // Also cover a background tab first reopened after a switch elsewhere.
    if let saved, books.contains(where: { $0.id == saved.id && $0.filePath != saved.filePath }) {
      do { try reloadNotebook() }
      catch { store.error = error.localizedDescription; return }
    }
    if viewportMemory == nil || viewportMemory?.documentMD5 != book?.md5 {
      viewportMemory?.close()
      let currentTopic = (try? db.getTopic(id: topic.id)) ?? topic
      let memory = NotebookMapViewport(topic: currentTopic, document: saved ?? book, db: db) { [store] error in
        store.run { throw error }
      }
      viewportMemory = memory
      if layer == nil { mapZoom = memory.location?.zoom ?? 1 }
    }
    if pages.book?.filePath != (saved ?? book)?.filePath { pdfTool = .hand }
    var destination = saved ?? book
    if let restoring {
      destination?.lastPageIndex = pages.displayMode == .continuous ? restoring.edgePage : restoring.page
      destination?.lastPageOffsetY = restoring.offset
    }
    pages.show(destination, library: store.library, cards: cards, page: page,
               continuingFind: search && continuingFind, replay: restoring != nil)
    if destination?.documentType == "epub" || bookOnly { refreshMap() }
    if let pdf = pages.view.document { cacheLength(pdf.pageCount) }
    if search && pages.view.document == nil { closeFind() }
    if let book {
      if let i = books.firstIndex(where: { $0.id == book.id }), books[i].lastVisited == nil,
         pages.view.document != nil || pages.player != nil { books[i].lastVisited = Date() }
      store.run {
        try db.updateTopicLastDocument(id: topic.id, md5: book.md5)
        if pages.view.document != nil || pages.player != nil {
          try db.updateDocumentLastVisited(id: book.id)
        }
      }
    }
  }
  func reveal(_ card: NoteCard, at line: HighlightRect? = nil, sourceDocument: Document? = nil) {
    pdfToolbarID = nil
    let source = sourceDocument ?? card.reviewSource(in: books)
    if card.videoStartTime == nil,
      card.startPage != nil || !card.highlightRects.isEmpty || !card.excerptSegments.isEmpty,
      let book = source
    {
      if pages.book?.id != book.id {
        mapPosition.requestedCard = card.id
        pages.switchToExcerpt {
          show(book)
          if pages.book?.id == book.id { pages.reveal(card, at: line) }
        }
      } else { pages.reveal(card, at: line) }
    }
    if let time = card.videoStartTime,
      let book = source
    {
      if pages.book?.id != book.id { mapPosition.requestedCard = card.id; show(book) }
      pages.playPassage(from: time, to: card.videoEndTime)
    }
  }

  private func switchMap(_ id: UUID?) {
    let next = maps.anchors.first { $0.id == id }?.id
    if next != layer {
      branch = nil
      originalZoom = nil
      mapPosition.savedOrigin = nil
      viewportMemory?.flush()
      mapZoom = next == nil ? viewportMemory?.location?.zoom ?? 1 : 1
      mapActions.toolbarID = nil
      mapSearch.close()
      revealedParents.removeAll()
      outlineFilter.closeMapPath()
    }
    layer = next
    displayed = maps.cards(in: next)
    if let id = branch?.path.last?.id {
      if let updated = MapFocus(id, in: displayed, folded: branchFolds) { branch = updated }
      else { focusBranch(nil) }
    }
  }

  private func focusBranch(_ id: UUID?) {
    branchFolds.removeAll()
    let next = MapFocus(id, in: displayed)
    if next != nil && branch == nil {
      viewportMemory?.flush()
      originalZoom = mapZoom
      mapPosition.savedOrigin = mapPosition.origin
    }
    if next == nil {
      if let originalZoom { mapZoom = originalZoom }
      originalZoom = nil
      mapPosition.restoreOrigin = mapPosition.savedOrigin
      mapPosition.savedOrigin = nil
    } else {
      mapZoom = 1
    }
    mapActions.toolbarID = nil
    mapPosition.arranging = false
    mapPosition.requestedCard = nil
    mapPosition.fitRequested = next != nil
    branch = next
  }

  private func locate(_ id: UUID) {
    let next = maps.layer(for: id, preferring: layer)
    if next != layer { switchMap(next) }
  }

  // Links and timeline ranges can target a folded card. Temporarily
  // reveal its projected ancestors and refocus even on repeated visits.
  private func focusMapCard(_ id: UUID, fromOutline: Bool = false) {
    locate(id)
    if fromOutline {
      revealedParents.removeAll()
      outlineFilter.revealOnMap(id, in: displayed)
    } else {
      outlineFilter.closeMapPath()
      revealedParents = OutlineHierarchy.foldedAncestors(of: id, in: displayed)
    }
    selected = id
    mapPosition.requestedCard = id
    mapPosition.focusRequest += 1
  }

  private func focusLink(_ card: NoteCard, sourceDocument: Document? = nil) {
    focusMapCard(card.id)
    // Locate the layer first. Switching maps clears the old card's controls.
    // A note link selects on the map, whereas Review opens the source.
    mapSearch.close()
    mapActions.toolbarID = sourceDocument == nil && !MindMapLayers.isAnchor(card) ? card.id : nil
    linkedPassage = sourceDocument?.isMedia == true ? nil : PassageJump(card: card.id, sourceDocument: sourceDocument?.id)
    if let sourceDocument {
      if pages.book?.id != sourceDocument.id && card.startPage == nil && card.highlightRects.isEmpty &&
          card.excerptSegments.isEmpty && card.videoStartTime == nil { show(sourceDocument) }
      revealSource += 1
    }
    reveal(card, sourceDocument: sourceDocument)
  }

  private func openLinkedCard(_ id: UUID, onMap: Bool) {
    store.run {
      let route = try LinkedDestination(id, db: db)
      if route.topic.id != topic.id {
        destination = (route, onMap)
      } else if let target = cards.first(where: { $0.id == route.cardID }) {
        if onMap {
          focusLink(target)
        } else { select(target) }
      } else { throw DatabaseError.open("The linked card is hidden in this notebook.") }
    }
  }

  private var visibleMapCards: [NoteCard] {
    branch?.cards ?? OutlineHierarchy.expanding(revealedParents.union(outlineFilter.expandedOnMap), in: displayed)
  }

  private func selectOutlineCard(_ card: NoteCard, showActions: Bool) {
    mapSearch.close()
    focusMapCard(card.id, fromOutline: true)
    mapActions.toolbarID = showActions && !MindMapLayers.isAnchor(card) ? card.id : nil
    reveal(card)
  }

  private func closeTemporaryFold(_ id: UUID) -> Bool {
    outlineFilter.collapseOnMap(id) || revealedParents.remove(id) != nil
  }

  private func finishMove(_ id: UUID) throws {
    mapActions.toolbarID = nil
    mapSearch.close()
    try refresh()
    guard let card = cards.first(where: { $0.id == id }) else {
      selected = nil
      return
    }
    selected = id
    locate(id)
    reveal(card)
  }

  private func layerEditor(_ draft: LayerDraft) -> some View {
    NavigationStack {
      LayerEditor(topic: topic.id, db: db, cards: cards, draft: draft) { id in
        store.run {
          try refresh()
          chooseMapLayer(id)
          layerSheet = nil
        }
      }
      .toolbar { ToolbarItem(placement: .cancellationAction) { Button("Cancel") { layerSheet = nil } } }
    }
  }

  private func mapHeader(compact: Bool) -> some View {
    MapLayerMenu(compact: compact, anchors: maps.anchors, current: layer, choose: chooseMapLayer,
      editing: .init(canCreate: cards.count > maps.anchors.count, present: { layerSheet = $0 },
        freeform: freeformMapEnabled, toggleLayout: {
          mapPosition.arranging = false
          mapActions.toolbarID = nil
          freeformMapEnabled.toggle()
        }, moveCards: {
          mapActions.toolbarID = selected
          mapPosition.arranging = true
        }))
  }

  private func chooseMapLayer(_ id: UUID?) {
    switchMap(id)
    mapPosition.fitRequested = true
  }

  @ViewBuilder private func studyHeader(map: Bool, matches: [NoteCard]) -> some View {
    if map && mapSearch.presented {
      MapSearchBar(search: mapSearch, matches: matches)
    } else if map {
      EmptyView()
    } else if let id = selected, let card = cards.first(where: { $0.id == id }) {
      HStack(spacing: 0) {
        Text(NoteTextLinks.displayText(card.heading)).font(.subheadline).lineLimit(1)
          .padding(.leading, 12)
        Spacer()
        tool("Edit selected card", "square.and.pencil") { editing = card }
        if !MindMapLayers.isAnchor(card) {
          tool("New child", "arrow.turn.down.right") { branch(from: card, child: true) }
          tool("New sibling", "plus.square.on.square") { branch(from: card, child: false) }
        }
      }
    }
  }

  private func mapAction(_ id: UUID, _ action: MapCardAction) {
    guard let card = cards.first(where: { $0.id == id }), !MindMapLayers.isAnchor(card) else { return }
    switch action {
    case .sibling: createMapBranch(from: id, child: false)
    case .child: createMapBranch(from: id, child: true)
    case .link: editingLinksFor = id; editing = card
    case .edit:
      pdfToolbarID = nil
      mapActions.toolbarID = nil
      editing = card
    case .delete: deletingCard = card
    case .color(let index):
      guard index != card.colorIndex else { return }
      store.run {
        let edit = MapColorEdit(id: id, topic: topic.id, before: card.colorIndex, after: index)
        let saved = try edit.apply(in: db, forward: true)
        mapHistory.record(.color(edit))
        // Keep the projected hierarchy and update only this card's PDF highlights.
        if let i = cards.firstIndex(where: { $0.id == id }) {
          cards[i].colorIndex = saved.colorIndex
          cards[i].updatedAt = saved.updatedAt
        }
        maps = MindMapLayers.Index(cards)
        switchMap(layer)
        pages.recolor(id, index: index)
        publishNotebookChange()
      }
    case .deck:
      store.run {
        let choices = ReviewDeckItem.choices(decks: try db.allDecks(), counts: try db.deckCardCounts(),
                                             notebooks: store.topics, notebookCounts: store.counts)
        deckRequest = DeckRequest(card: card, choices: choices)
      }
    }
  }

  private func createMapBranch(from id: UUID, child: Bool) {
    store.run {
      let creation = try MapNoteCreation.branch(from: id, topic: topic.id, child: child, layer: layer, db: db)
      mapHistory.record(creation)
      try refresh()
      selected = creation.card.id
      mapActions.toolbarID = creation.card.id
      mapPosition.titleCard = creation.card
    }
  }

  private func branch(from card: NoteCard, child: Bool) {
    var draft = NoteCard(topicId: topic.id)
    draft.groupNoteId = child ? card.id : card.groupNoteId
    draft.colorIndex = card.colorIndex
    editing = draft
  }

  func select(_ card: NoteCard) {
    mapActions.toolbarID = nil
    selected = card.id
    reveal(card)
    editing = card
  }
  private var menuAnchor: NotebookMenuAnchor? {
    if pdfNoteMenu != nil { return .pdfNote }
    guard options != nil || paneMenu != nil else { return nil }
    if paneMenu == .documents { return .documents }
    if paneMenu == .media { return .media }
    if paneMenu == .bookmarks { return .bookmarks }
    if paneMenu == .contents { return .contents }
    if paneMenu == .appearance { return .appearance }
    if paneMenu?.isExcerptTools == true { return .excerptTools }
    if paneMenu == .markupTools { return .markupTools }
    if paneMenu?.isReadingTools == true { return .readingTools }
    if fromDocument { return .document }
    return paneMenu == .share || paneMenu == .exportOptions ? .share : .settings
  }

  private var needsDocumentControls: Bool {
    pages.view.document == nil || readerControlsRevealed || ink != nil || capturingImage
      || search || voiceOverEnabled || options != nil || paneMenu != nil
  }

  private func workspace(safeArea: EdgeInsets) -> some View {
    @Bindable var filter = mapSearch
    let matches = filter.matches(in: displayed)
    return NotebookWorkspace(mode: $mode, hasSource: pages.book != nil, findingText: $findingText, editingPage: jump,
                      drawing: ink != nil, closeTransientMenu: closeMenu,
                      allowViewShortcuts: mapPosition.titleCard == nil && !mapPosition.selecting
                        && !mapPosition.arranging && mapSearch.panel == nil && editing == nil,
                      revealSource: revealSource,
                      revealSplit: revealSplit,
                      showWide: initialStudySplit ?? (initialViewMode != .map),
                      showNarrow: initialStudySplit ?? (initialViewMode == .split), menuAnchor: menuAnchor, panel: workspacePanel) { wide, layout in
      let documentOnly = layout.viewMode == .document
      let showControls = !documentOnly || needsDocumentControls
      let barLeading = documentOnly ? safeArea.leading : 0
      let barTrailing = documentOnly ? safeArea.trailing : 0
      let barTop = (documentOnly && UIDevice.current.userInterfaceIdiom != .pad) ? safeArea.top : 0
      let hasOverlayChrome = documentOnly && (showControls || ink != nil || (search && pages.view.document != nil))
      let topBars = VStack(spacing: 0) {
        if let ink, let book = pages.book {
          InkToolbar(session: ink, book: book, library: store.library, db: db, split: layout.both, finish: finishInk)
            .padding(.leading, barLeading).padding(.trailing, barTrailing)
        } else if showControls {
          // Refresh the toolbar hit regions after a swap. Keep the live
          // PDF and map mounted while the menu releases its pane anchors.
          documentTools(layout).id(layout.swapRevision)
            .padding(.leading, barLeading).padding(.trailing, barTrailing)
        }
        if search && pages.view.document != nil {
          findBar.padding(.leading, barLeading).padding(.trailing, barTrailing)
        }
        if showControls && !books.isEmpty && showsSplitDocumentTabs {
          documentTabs.disabled(ink != nil)
            .padding(.leading, barLeading).padding(.trailing, barTrailing)
        }
      }
      VStack(spacing: 0) {
        if !documentOnly {
          topBars
        }
        reader(wide: wide, split: layout.both, showsControls: showControls)
          .background {
            if pages.view.document != nil, UIDevice.current.userInterfaceIdiom == .pad {
              PencilTools(pdf: pages.view) { preference in
                guard InkSession.supports(preference), !capturingImage, !findingText,
                      menuAnchor == nil, !jump, !store.busy, !store.cloud.presented else { return }
                if let ink { ink.pencil(preference) }
                else { openInk(.pen) }
              }
            }
          }
          .overlay {
            if paneMenu == .appearance, let appearancePreview {
              BookLayoutPreview(edition: appearancePreview, original: pages.view, position: appearancePosition)
                .overlay {
                  MarginNoteTheme.documentPaperSurface
                    .blendMode(.multiply)
                    .allowsHitTesting(false)
                }
                .allowsHitTesting(false)
            }
          }
          .overlay(alignment: .top) {
            if hasOverlayChrome {
              topBars
                .padding(.top, barTop)
                .background(scheme == .dark ? Color(uiColor: .secondarySystemBackground) : MarginNoteTheme.headerBarBackground)
                .shadow(color: .black.opacity(0.10), radius: 6, y: 2)
            }
          }
      }
      .accessibilityElement(children: .contain)
      .accessibilityIdentifier(showControls ? "document.pane" : "document.reading")
      .onChange(of: documentOnly) { readerControlsRevealed = false }
      .onDisappear { readerControlsRevealed = false }
    } cards: { map, layout in
      let split = layout.both
      VStack(spacing: 0) {
        studyTools(layout).id(layout.swapRevision)
        if layout.viewMode == .three && !map {
          outlineSidebar { layout.choose("Map") }
        } else {
          studyContent(map: map, split: split, matches: map ? matches : [])
        }
      }.background { if map { MapPaper(position: mapPosition) } }
        .disabled(ink != nil).allowsHitTesting(ink == nil).accessibilityHidden(ink != nil)
        .mindMapSearchPane()
    } sidebar: { outlineSidebar().disabled(ink != nil).allowsHitTesting(ink == nil) }
    .onChange(of: findingText, initial: true) { mapPosition.findingPDFText = findingText }
    .mindMapSearchPanel(filter.panel, scope: $filter.scope, matches: matches,
                        query: filter.query, current: filter.current,
                        dismiss: { filter.panel = nil }, select: { filter.choose($0.id) })
  }

  @ViewBuilder private func studyContent(map: Bool, split: Bool, matches: [NoteCard]) -> some View {
    studyHeader(map: map, matches: matches)
      .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { mapPosition.headerHeight = $0 }
    Study(
      viewportMemory: layer == nil && branch == nil ? viewportMemory : nil, panelPresented: menuAnchor != nil, position: mapPosition,
      cards: map ? visibleMapCards : cards, links: ReferenceLinkGeometry.displayed(explicit: links, text: textLines, selected: selected), map: map, selected: $selected,
      matchIDs: Set(matches.map(\.id)), search: mapSearch,
      select: { projected in
        // Layout can infer a parent. Only the notebook card may enter the editor.
        guard let card = cards.first(where: { $0.id == projected.id }) else { return }
        if !map {
          selectOutlineCard(card, showActions: false)
          if !split { editing = card }
        } else if MindMapLayers.isAnchor(card) { switchMap(card.id) }
        else {
          if mapActions.toolbarID == card.id { editing = card; return }
          if split, !mapPosition.arranging, !mapPosition.selecting, mapPosition.titleCard == nil,
             !mapSearch.presented, !findingText, pdfToolbarID == nil, card.videoStartTime == nil,
             let book = pages.book, pages.view.document != nil, card.reviewSource(in: books)?.id == book.id {
            let previous = selected
            let previousRow = mapActions.rowID
            pages.presentMapCard(card.id, on: mapPosition) {
              // A keyboard or PDF selection can supersede the tap during this frame.
              guard selected == previous, mapActions.rowID == previousRow,
                    pages.book?.id == book.id, cards.contains(where: { $0.id == card.id }) else { return }
              selected = card.id
              mapActions.toolbarID = card.id
            }
            pages.reveal(card)
          } else {
            selected = card.id
            mapActions.toolbarID = card.id
            locate(card.id)
            reveal(card)
          }
        }
      },
      toolbarID: $mapActions.toolbarID, rowID: mapActions.rowID, passageRowID: pdfToolbarID,
      edits: MapEdits(batch: MapBatchActions(db: db, layer: layer) { change in
        mapHistory.record(.batch(change))
        store.run { try refresh() }
      }, focused: branch != nil, focusBranch: focusBranch, navigate: { card in
        selected = card.id
        mapActions.toolbarID = card.id
        reveal(card)
      }, action: mapAction,
      beginTitle: { card in
        mapActions.toolbarID = card.id
        selected = card.id
      }, rename: { card, title in
        store.run {
          let edit = MapTitleEdit(id: card.id, topic: card.topicId, original: card.title, replacement: title)
          try edit.apply(in: db, forward: true)
          mapHistory.record(edit)
          try refresh()
        }
      }, newCard: newCard, newNote: { point, location in
        guard abs(point.x) <= 100_000, abs(point.y) <= 100_000 else {
          store.error = "Create the note closer to the map origin."
          return
        }
        let draft = NoteCard(topicId: topic.id, mindPos: point)
        paperPlacement = MapPaperPlacement(card: draft.id, location: location)
        freeNote = draft
      },
      move: { card, point in
        store.run {
          if let move = try db.setMapPosition(point, for: card) {
            mapHistory.record(.position(move))
            try refreshPosition(card.id)
          }
        }
      },
      dropBranch: applyBranchMove, layer: layer, moveOutline: moveOutlineCard, history: mapHistory),
      fold: { card in
        if map, let root = branch?.path.last?.id {
          if !branchFolds.insert(card.id).inserted { branchFolds.remove(card.id) }
          branch = MapFocus(root, in: displayed, folded: branchFolds)
          return
        }
        if map, closeTemporaryFold(card.id) { return }
        revealedParents.remove(card.id)
        store.run {
          guard var c = try db.getCard(id: card.id) else { return }
          c.isFolded.toggle()
          try db.updateCard(c)
          try refresh()
        }
      }, freeform: branch == nil && freeformMapEnabled, zoom: $mapZoom, overviewExpanded: $overviewExpanded, outlineFilter: $outlineFilter
    ).id(map ? layer : nil)
      .id(map ? branch?.path.last?.id : nil)
      .onChange(of: selected) { _, id in
        if map, let id, let branch, !branch.cards.contains(where: { $0.id == id }) { focusBranch(nil) }
      }
      .environment(\.openURL, OpenURLAction { url in
        if map, case let .openZettel(id) = DeepLinkHandler.parse(url), let zettelNavigation {
          zettelNavigation.open(.linked(id))
          return .handled
        }
        guard map, case let .openCard(id) = DeepLinkHandler.parse(url) else { return .systemAction }
        store.run { preview = try LinkedDestination(id, db: db) }
        return .handled
      })
      .onGeometryChange(for: CGFloat.self) { $0.size.height } action: {
        if map { mapSearch.canvasHeight = $0 }
      }
      .overlayPreferenceValue(MapToolbarBesideLayer.self) { compact in
        if map && !mapPosition.hidesCardControls(in: mapSearch) && !mapSearch.hidesLayer {
          if let branch {
            MapBreadcrumbs(path: branch.path, focus: focusBranch).padding(.top, MapCornerLayout.layerInset)
              .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
          } else {
            mapHeader(compact: compact).padding(.top, MapCornerLayout.layerInset)
          }
        }
      }
      .onChange(of: mapSearch.jump) {
        guard map, let card = matches.first(where: { $0.id == mapSearch.current }) else { return }
        mapPosition.arranging = false
        mapActions.toolbarID = MindMapLayers.isAnchor(card) ? nil : card.id
        selected = card.id
        reveal(card)
      }
      .onChange(of: mapSearch.current) { old, current in
        if map, mapSearch.presented, current == nil, mapActions.toolbarID == old { mapActions.toolbarID = nil }
      }
  }

  private func outlineSidebar(showMap: @escaping () -> Void = {}) -> some View {
    OutlineSidebarView(cards: visibleMapCards, selectedCardID: selected, filter: $outlineFilter, onSelect: { card in
      selectOutlineCard(card, showActions: true)
      showMap()
    }, onToggleFold: { id, folded in
      if folded, closeTemporaryFold(id) { return }
      store.run { try db.setCardFolded(id: id, folded: folded); try refresh() }
    }, onMove: moveOutlineCard, onDelete: { id in mapAction(id, .delete) })
    .accessibilityElement(children: .contain).accessibilityIdentifier("notebook.outline")
  }

  @AppStorage("freeformMap") private var freeformMapEnabled = false
  @AppStorage("MarginGraph.showsSplitDocumentTabs") private var showsSplitDocumentTabs = true

  // Moving a pin should leave the open passage and the map viewport alone.
  private func refreshPosition(_ id: UUID) throws {
    guard let index = cards.firstIndex(where: { $0.id == id }),
          let stored = try db.getCard(id: id) else { return }
    cards[index] = stored
    maps = MindMapLayers.Index(cards)
    switchMap(layer)
    publishNotebookChange()
  }

  private func moveOutlineCard(_ id: UUID, _ command: OutlineMove) {
    store.run {
      let owner = maps.layer(for: id, preferring: layer)
      if let move = try db.moveOutlineBranch(id, command, layer: owner, snapshot: cards) {
        mapHistory.record(move)
        try finishMove(id)
      }
    }
  }

  private func applyBranchMove(_ id: UUID, drop: MapDrop, frames: [UUID: CGRect]) {
    store.run {
      if let move = try db.moveBranch(id, to: drop, layer: layer, snapshot: cards, frames: frames) {
        mapHistory.record(move)
        try finishMove(id)
      }
    }
  }

  private var notebookViewport: some View {
    GeometryReader { bounds in
      let current = mode == "Automatic"
        ? PaneSplit.initialMode(size: bounds.size, hasSource: pages.book != nil) : mode
      // Let paper reach the edges. In Document Only mode keep the full-screen
      // container invariant and overlay top controls so revealing/hiding the
      // toolbar never pushes or shifts the document.
      let fullBleedDocument = current == "Read"
      let edgeToEdge = UIDevice.current.userInterfaceIdiom == .pad || fullBleedDocument
      let ignoredEdges: Edge.Set = fullBleedDocument
        ? .all
        : (edgeToEdge ? .vertical : .bottom)
      Group {
        if loadedTopic == topic.id {
          workspace(safeArea: bounds.safeAreaInsets)
        } else {
          ProgressView("Opening notebook…")
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
      }
      .ignoresSafeArea(.container, edges: ignoredEdges)
      .background(scheme == .dark ? Color(uiColor: .secondarySystemBackground) : MarginNoteTheme.headerBarBackground)
    }
    .disabled(fullScreenVideo)
    .accessibilityHidden(fullScreenVideo)
    .fullScreenCover(isPresented: $fullScreenVideo) {
      if let player = pages.player {
        ExpandedVideo(player: player) { fullScreenVideo = false }
      }
    }
    .onChange(of: pages.player) { fullScreenVideo = false }
  }

  private var notebookContent: some View {
    notebookViewport
      .task(id: pages.hidesPageNumbers ? pages.book?.filePath : nil) {
        guard pages.hidesPageNumbers, let book = pages.book else { return }
        let url = store.library.source(book), database = db
        do {
          let changes = try await Task.detached(priority: .utility) {
            guard let pdf = PDFDocument(url: url) else { throw CocoaError(.fileReadCorruptFile) }
            let cleaner = PDFNotePageNumberCleaner(document: pdf)
            return try database.cardsForDocument(md5: book.md5).compactMap { card -> HighlightResize? in
              let clean = cleaner.clean(card)
              return clean == card ? nil : HighlightResize(before: card, after: clean)
            }
          }.value
          guard !Task.isCancelled, pages.hidesPageNumbers, pages.book?.id == book.id, !changes.isEmpty else { return }
          let applied = try database.transaction(immediate: true) {
            let current = try changes.filter { try database.getCard(id: $0.before.id) == $0.before }
            for edit in current { try edit.applyInTransaction(in: database, forward: true) }
            return current
          }
          mapHistory.recordPageNumberCleanup(applied)
          if !applied.isEmpty { try refresh() }
        } catch { if !Task.isCancelled { store.error = error.localizedDescription } }
      }
      .onAppear { pages.reduceMotion = reduceMotion }
      .onChange(of: reduceMotion) { _, value in pages.reduceMotion = value }
      .onChange(of: pages.book?.filePath) { jump = false; pdfToolbarID = nil; closeMenu() }
      .onChange(of: mode) { closeMenu() }
  }

  private var notebook: some View {
    notebookContent
      .onChange(of: outlineFilter.expandedOnMap) { previous, expanded in
        guard expanded.isEmpty, !previous.isEmpty, !mapSearch.presented else { return }
        // In compact Three View the map is unmounted while the filter changes.
        // Queue the same return to the folded branch for either layout.
        let visible = Branch.rows(visibleMapCards, expanded: false)
        if let selected, visible.contains(where: { $0.id == selected }) { return }
        guard let parent = visible.first(where: { $0.card.isFolded && previous.contains($0.id) }) else { return }
        mapPosition.requestedCard = parent.id
        mapPosition.focusRequest += 1
      }
      .onChange(of: pdfToolbarID) { if pdfToolbarID == nil { tappedEmphasis = nil } }
      .onChange(of: mapActions.toolbarID) { if mapActions.toolbarID != nil { pdfToolbarID = nil } }
      .onChange(of: editing?.id) { _, id in
        if let id {
          mapActions.toolbarID = nil
          pdfToolbarID = nil
          if cards.contains(where: { $0.id == id }) { locate(id) }
        }
      }
      .onChange(of: selected) { _, id in
        if let row = mapActions.rowID, row != id { mapActions.toolbarID = nil }
        if id != pdfToolbarID { pdfToolbarID = nil }
        if id != linkedPassage?.card { linkedPassage = nil }
      }
      .sheet(item: $deckRequest) { request in
        AddToDeckSheet(card: request.card, allCards: cards, existingDecks: request.choices) { deck, name, ids in
          let notebook = request.choices.first { $0.id == deck }?.topicId
          try db.addBranch(ids, topic: topic.id, deck: deck, title: name, allowsNotebook: notebook != nil)
          store.run { try store.refresh() }
        } onDismiss: { deckRequest = nil }
      }
      .alert("Delete this card?", isPresented: Binding(
        get: { deletingCard != nil }, set: { if !$0 { deletingCard = nil } }
      ), presenting: deletingCard) { card in
        Button("Delete card", role: .destructive) {
          store.run {
            let deletion = try db.transaction(immediate: true) {
              try MapCardEdit.checkUnchanged(card, stored: db.getCard(id: card.id))
              return try db.removeNotebookCard(card)
            }
            mapHistory.record(deletion)
            mapActions.toolbarID = nil
            selected = nil
            try refresh()
          }
        }
        Button("Cancel", role: .cancel) {}
      } message: { card in
        Text(String(card.heading.prefix(100)) + "\nChild cards will be kept.")
      }
  }

  var body: some View {
    notebook
    .alert("Delete this passage?", isPresented: Binding(
      get: { deletingPassage != nil }, set: { if !$0 { deletingPassage = nil } }
    ), presenting: deletingPassage) { highlight in
      Button("Delete passage", role: .destructive) {
        store.run {
          guard let edit = highlight.removal() else { return }
          try edit.apply(in: db, forward: true)
          mapHistory.record(edit)
          pdfToolbarID = nil
          passageID = nil
          try refresh()
        }
      }
      Button("Cancel", role: .cancel) {}
    } message: { Text(String($0.text.prefix(100))) }
    .sheet(item: $layerSheet) { sheet in
      switch sheet {
      case .manage:
        LayerPicker(topic: topic.id, db: db, cards: cards, current: layer) { id in
          try refresh()
          chooseMapLayer(id)
          mode = "Map"
        }
      case .create: layerEditor(LayerDraft())
      case .edit(let card): layerEditor(LayerDraft(card))
      }
    }
    .navigationTitle(topic.displayTitle).navigationBarTitleDisplayMode(.inline)
    .navigationBarBackButtonHidden(ink != nil)
    .toolbar(.hidden, for: .navigationBar)
    .sheet(item: $preview, onDismiss: {
      if let id = previewMainID {
        previewMainID = nil
        openLinkedCard(id, onMap: true)
      }
    }) { route in
      let browser = LinkedMapPreview(source: route, db: db) { id in
        previewMainID = id
        preview = nil
      }
      if #available(iOS 18, *) {
        browser.frame(idealWidth: 900, idealHeight: 620).presentationSizing(.fitted)
      } else { browser }
    }
    .navigationDestination(isPresented: Binding(
      get: { destination != nil }, set: { if !$0 { destination = nil } }
    )) {
      if let destination {
        LinkedReader(destination: destination.card, db: db, showMap: destination.showMap)
      }
    }
    .task(id: topic.id) {
      store.registerReader(pages, topic: topic.id)
      let opening = topic.id
      store.run {
        try refresh(notify: false)
        if pages.book == nil {
          if let initialWindow, let book = books.first(where: { $0.id == initialWindow.document }) {
            show(book, page: initialWindow.page)
          } else {
            show(books.first { $0.md5 == topic.lastDocumentMD5 } ?? books.first)
          }
        }
        if !appliedStudyLayout {
          if openingLink || initialStudySplit != nil {
            mode = "Map"
          } else if let initialViewMode, pages.book != nil || initialViewMode == .map {
            mode = initialViewMode.paneMode
          }
          appliedStudyLayout = true
        }
        reference = try db.citation(topic: topic.id)
        if !openedInitialCard, let initialCard {
          openedInitialCard = true
          // Opening a legacy notebook can merge fragments and create aliases.
          let current = try LinkedDestination(initialCard, db: db)
          guard let card = cards.first(where: { $0.id == current.cardID }) else {
            throw DatabaseError.open("The linked card is hidden in this notebook.")
          }
          if openingLink {
            let source = initialSourceDocument.flatMap { id in store.books.first { $0.id == id } }
            focusLink(card, sourceDocument: source)
          } else {
            pendingInitialPassage = card.id
            mapPosition.requestedCard = card.id
            select(card)
          }
        }
      }
      if mode == "Map", displayed.count > TreeLayout.preparationThreshold {
        await TreeLayout.prepareHeights(for: displayed)
      }
      if !Task.isCancelled { loadedTopic = opening }
    }
    .onChange(of: books.map(\.md5)) { pages.retainHistory(books) }
    .onChange(of: pages.mediaDuration) { cacheLength(ReadingProgress.seconds(pages.mediaDuration)) }
    .onChange(of: store.books) { _, catalog in
      // Another window can switch the PDF while this reader stays open.
      guard ink == nil, let current = pages.book, !current.isMedia,
        let updated = catalog.first(where: { $0.id == current.id }),
        updated.filePath != current.filePath else { return }
      show(updated, page: pages.page)
    }
    .task(id: mapZoom) { pages.prepareDestinations(on: mapPosition) }
    .onReceive(NotificationCenter.default.publisher(for: .PDFViewVisiblePagesChanged, object: pages.view)) { _ in
      pages.prepareDestinations(on: mapPosition)
    }
    .onReceive(pages.pageChanges) { _ in
      // Resolve the current page at delivery. A queued notification can
      // belong to a previous page, tab or an intermediate split layout.
      guard pages.syncVisiblePage() else { return }
      pages.prepareDestinations(on: mapPosition)
      pages.schedulePositionSave(savePosition)
    }
    .onReceive(NotificationCenter.default.publisher(for: .readerPageActivity, object: pages.view)) { _ in
      pages.prepareDestinations(on: mapPosition)
      pages.schedulePositionSave(savePosition)
    }
    .sheet(item: $selection, onDismiss: {
      if let selectionDraft {
        editing = selectionDraft
        self.selectionDraft = nil
      }
    }) { excerpt in
      SelectionPicker(selection: excerpt, cards: cards, books: books, selected: selected, pdf: pages.view.document, use: selectionUse) {
        selectionDraft = $0
      }
    }
    .sheet(isPresented: $choosingHighlight) {
      NavigationStack {
        let choices = cards.flatMap(editablePassages)
        List(choices) { passage in
          Button {
            choosingHighlight = false
            showSaved(passage.card)
            passageID = passage.id
            pages.reveal(passage.card, at: passage.lines.first)
            revealSource += 1
          } label: {
            VStack(alignment: .leading) {
              Text(passage.card.heading)
              Text(passage.text).font(.caption).lineLimit(2)
              if let line = passage.lines.first { Text("Page \(line.page + 1)").font(.caption) }
            }
          }
        }
        .overlay {
          if choices.isEmpty { ContentUnavailableView("No text highlights", systemImage: "highlighter") }
        }
        .navigationTitle("Adjust Highlight").navigationBarTitleDisplayMode(.inline)
        .toolbar { Button("Cancel") { choosingHighlight = false } }
      }.presentationDetents([.medium, .large])
    }
    .sheet(item: $emphasisChoices) { choices in
      NavigationStack {
        List(choices.edits) { edit in
          Button {
            emphasisChoices = nil
            if choices.tappedUnderline { showEmphasis(edit) } else { saveEmphasis(edit) }
          } label: {
            VStack(alignment: .leading, spacing: 4) {
              Text(choices.tappedUnderline ? "Emphasized passage" : (edit.removing ? "Delete Emphasis" : "Emphasize")).font(.headline)
              Text(edit.card.heading).lineLimit(2)
              if !edit.phrase.isEmpty { Text(edit.phrase).font(.caption).lineLimit(2) }
            }.frame(maxWidth: .infinity, alignment: .leading)
          }.accessibilityLabel(choices.tappedUnderline ? edit.card.heading + ", " + edit.phrase
                                  : (edit.removing ? "Delete Emphasis" : "Emphasize") + " in " + edit.card.heading)
        }
        .navigationTitle("Passage emphasis").navigationBarTitleDisplayMode(.inline)
        .toolbar { ToolbarItem(placement: .cancellationAction) { Button("Cancel") { emphasisChoices = nil } } }
      }.presentationDetents([.medium, .large])
    }
    .sheet(item: $freeNote, onDismiss: {
      // Restore the paper point once the editor and keyboard release the pane.
      if let paperPlacement, selected == paperPlacement.card { mapPosition.placement = paperPlacement }
      paperPlacement = nil
    }) { draft in
      let editor = CardEditorSheet(card: draft, isNewNote: true) { saved in
        let creation = try MapNoteCreation(card: saved, layer: layer).insert(in: db)
        mapHistory.record(creation)
        store.run {
          try refresh()
          selected = saved.id
          mapActions.toolbarID = saved.id
          locate(saved.id)
        }
      }
      .presentationDetents([.height(CardEditorLayout.plainSize.height)])
      if #available(iOS 18.0, *) {
        editor.presentationSizing(.fitted)
      } else {
        editor
      }
    }
    .sheet(
      item: Binding(
        get: { UIDevice.current.userInterfaceIdiom == .pad ? nil : editing },
        set: { editing = $0 }
      ),
      onDismiss: handleEditorDismiss
    ) { card in
      editorView(for: card)
    }
    .fullScreenCover(
      item: Binding(
        get: { UIDevice.current.userInterfaceIdiom == .pad ? editing : nil },
        set: { editing = $0 }
      ),
      onDismiss: handleEditorDismiss
    ) { card in
      DraggableCardEditorOverlay(onDismiss: { editing = nil }) {
        editorView(for: card, onClose: { editing = nil })
      }
      .presentationBackground(.clear)
    }
    .environment(\.zettelSourceDocument, pages.book)
    .pomodoroBreakReminder(sessionID: pomodoroSessionID)
    .onAppear {
      PomodoroManager.shared.startObservingSystemLifecycle()
      PomodoroManager.shared.setAppActive(scenePhase == .active)
      PomodoroManager.shared.beginReadingSession(id: pomodoroSessionID)
    }
    .onDisappear {
      PomodoroManager.shared.endReadingSession(id: pomodoroSessionID)
      mapPosition.finishPresentation()
      // A full-screen presentation temporarily hides this reader while
      // the same AVPlayer continues to own the current passage and rate.
      if !fullScreenVideo { pages.pauseMedia() }
      pages.flushPosition(savePosition)
      viewportMemory?.flush()
    }
    .onReceive(store.notebookChanges) { change in
      guard change.topic == topic.id, change.source != ObjectIdentifier(pages) else { return }
      pendingNotebookRefresh = true
      receiveNotebookChange()
    }
    .onChange(of: ink != nil) { receiveNotebookChange() }
    .onChange(of: scenePhase) {
      PomodoroManager.shared.setAppActive(scenePhase == .active)
      if scenePhase != .active {
        mapPosition.finishPresentation()
        pages.flushPosition(savePosition)
        viewportMemory?.flush()
      } else {
        receiveNotebookChange()
      }
    }
    .sheet(
      item: $pageCards,
      onDismiss: {
        if let card = pickedCard {
          pickedCard = nil
          selected = card.id
          editing = card
        }
      }
    ) { group in
      NavigationStack {
        List(group.cards) { card in
          Button {
            pickedCard = card
            pageCards = nil
          } label: {
            HStack {
              Circle().fill(Color(uiColor: palette(card.colorIndex))).frame(width: 12, height: 12)
              VStack(alignment: .leading) {
                Text(card.heading).foregroundStyle(.primary).lineLimit(4)
                if !card.notesText.isEmpty && card.notesText != card.heading {
                  Text(card.notesText).font(.caption).foregroundStyle(.secondary).lineLimit(2)
                }
              }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .contentShape(Rectangle())
          }.buttonStyle(.plain)
        }
        .overlay {
          if group.cards.isEmpty {
            ContentUnavailableView("No cards on this page", systemImage: "rectangle.stack")
          }
        }
        .navigationTitle(group.title).navigationBarTitleDisplayMode(.inline)
        .toolbar { Button("Done") { pageCards = nil } }
      }
    }
    .sheet(item: $crop) { source in
      ImageExcerpt(source: source, view: pages.view) { data, selection, text in
        guard let book = pages.book, book.id == source.book.id,
              try db.getDocument(id: book.id)?.filePath == source.book.filePath,
              let region = PDFCaptureRegion(page: source.page, selection: selection, in: pages.view)
        else { throw DatabaseError.open("The page changed or the crop is too small. Select the area again.") }
        let card = try region.excerpt(in: pages.view, book: book, topic: topic.id, library: store.library,
                                      reviewed: (data, text))
        try insertCapture(card)
        // Rotation can move the reader behind the sheet to a different
        // page. The saved actions need the original crop in the viewport.
        if pages.view.currentPage !== region.page ||
          !pages.view.bounds.intersects(pages.view.convert(region.bounds, from: region.page)) {
          pages.reveal(card)
        }
        if card.highlightRects.isEmpty {
          selected = card.id
          mode = "Outline"
        } else {
          showSaved(card)
        }
      }
    }
    .fullScreenCover(item: $bibliographyDocument) { document in
      DocumentBibliographySheet(link: { match in
        guard db === store.db else { throw ReferenceStudyError.cannotOpenNotebook }
        try db.linkSuggestedPDF(document, bibliography: match.bibliography, key: match.entry.key, topicID: topic.id)
      }, generate: {
        guard db === store.db else { throw ReferenceStudyError.cannotOpenNotebook }
        return try await store.bibliographies.generateBibliography(
          for: document, database: db, topicID: topic.id, localPDF: store.library.source(document)
        )
      }) {
        try await store.bibliographies.bibliography(for: document, database: db, topicID: topic.id,
          includesNotebookLink: books.count == 1 && books.first?.id == document.id,
          localPDF: store.library.source(document))
      }
    }
    .sheet(isPresented: $choosingCitation) {
      CitationPicker(notebook: LiteratureNotebook(topic: topic, cards: cards, books: books),
                     reference: reference, url: pages.book.map { store.library.source($0) },
                     title: pages.book?.title ?? topic.title) { entry in
        try db.saveCitation(entry, topic: topic.id)
        reference = entry
      }
    }
    .sheet(isPresented: $review) {
      Review(topic: topic.id).sheetContent
        .environment(\.openReviewPassage) { card, book in focusLink(card, sourceDocument: book) }
    }
    .sheet(isPresented: $exportPDF) {
      if let book = pages.book {
        PortableExportSheet(source: .pdf(store.library.source(book), book: book.md5,
            title: book.title, cards: cards, hideNumbers: pages.hidesPageNumbers))
      }
    }
    .sheet(item: $share) { ShareSheet(file: $0) }
    .sheet(isPresented: $showDictionarySettings) {
      DictionarySettingsView(onDismiss: { showDictionarySettings = false })
    }
    .sheet(item: $appleDictionaryTerm) { item in
      AppleDictionarySheet(term: item.term)
    }
    .sheet(item: $versions) { request in
      PDFVersions(book: request.book, library: store.library, db: db, initialPage: pages.page,
                  initialAction: request.action) { updated in
        let page = pages.page
        store.run { try store.refresh() }
        show(updated, page: page)
      }
    }
    .sheet(item: $documentManager, onDismiss: {
      if importAfterManager {
        importAfterManager = false
        reconnect = nil
        #if DEBUG
        if CommandLine.arguments.contains("-isolatedStudyTest"), CommandLine.arguments.contains("-pickAnnotatedPDF") {
          receiveDocument(Result { try annotatedSample(samplePDF(), in: LibraryStorage.current.temporaryDirectory) })
          return
        }
        #endif
        picking = true
      }
    }) { mode in
      let manager = StudyDocumentManagementSheet(
        documents: books, allDocuments: store.books, activeDocument: pages.book, initialMode: mode,
        onSwitchDocument: selectDocument, onDetachDocument: detach,
        onAddExistingDocument: attach, onImportDocument: {
          importAfterManager = true
          documentManager = nil
        }, onDismiss: { documentManager = nil }
      )
      .presentationDetents(horizontalSizeClass == .compact ? [.medium, .large] : [.large])
      if #available(iOS 18.0, *) { manager.presentationSizing(.fitted) }
      else { manager }
    }
    .sheet(item: $importing) { book in
      PDFImportSheet(url: store.library.source(book), book: book, db: db, topicID: topic.id) { _ in
        store.run { try refresh() }
      }
    }
    .alert("Remove document from notebook?", isPresented: Binding(
      get: { closing != nil }, set: { if !$0 { closing = nil } }), presenting: closing
    ) { book in
      Button("Remove from notebook") {
        detach(book)
      }
      Button("Cancel", role: .cancel) {}
    } message: { book in
      Text("“" + book.title + "” stays on the bookshelf. Its cards stay in this notebook. Add the document again to follow their source links.")
    }
    .alert("Rename notebook", isPresented: $rename) {
      TextField("Title", text: $title)
      Button("Save") {
        store.run {
          try db.renameTopic(id: topic.id, newTitle: title)
          try refresh()
        }
      }.disabled(title.isEmpty)
      Button("Cancel", role: .cancel) {}
    }
    .fileImporter(isPresented: $picking, allowedContentTypes: reconnect == nil ? MobileEBook.importTypes : [.pdf, .movie, .audio],
                  onCompletion: receiveDocument)
    .disabled(store.busy).overlay { if store.busy { ProgressView() } }
    .modifier(OfferPDFHighlights(batch: $newPDFs, topicID: topic.id) { _ in
      store.run { try refresh() }
    })
  }

  private func receiveDocument(_ result: Result<URL, Error>) {
    store.run {
      store.importDocument(try result.get(), replacing: reconnect, topic: topic.id) { imported, added in
        if added { newPDFs = NewPDFs(library: store.library.id, added: [imported]) }
        try refresh()
        show(imported)
        revealSource += 1
      }
    }
  }

  private func closeMenu() {
    pdfNoteMenu = nil
    appearanceRender?.cancel()
    appearanceRender = nil
    appearancePreview = nil
    paneMenu = nil
    options = nil
  }

  private func newCard() {
    pages.pauseMedia()
    editing = NoteCard(
      topicId: topic.id, bookMD5: pages.book?.md5,
      startPage: pages.view.document == nil ? nil : pages.page,
      mediaType: pages.book?.documentType ?? "pdf",
      videoStartTime: pages.player?.currentTime().seconds.finiteTime)
  }

  private func row(_ title: String, systemImage: String? = nil, action: @escaping () -> Void) -> some View {
    Button {
      closeMenu()
      action()
    } label: {
      HStack {
        if let systemImage { Image(systemName: systemImage).frame(width: 18) }
        Text(title).multilineTextAlignment(.leading)
        Spacer(minLength: 0)
      }.padding(.horizontal, 8).frame(minHeight: 44).contentShape(Rectangle())
    }.buttonStyle(.plain).accessibilityLabel(title)
  }

  private func exportOrg() {
    store.run {
      share = try SharedFile(
        OrgExporter.suggestedFilename(for: topic),
        text: OrgExporter.export(
          topic: topic, cards: cards, documents: books, reference: reference))
    }
  }

  private func performStudyAction(_ action: StudyToolbarMenu.Action, layout: NotebookLayoutActions) {
    closeMenu()
    switch action {
    case .mode(let choice): layout.selectViewMode(choice)
    case .capture: showFleetingCapture.wrappedValue = true
    case .review: review = true
    case .importMarginNote: showMarginNoteImport.wrappedValue = true
    case .markdown:
      store.run {
        share = try SharedFile(topic.exportBasename + ".md", text: MarkdownExporter.export(topic: topic, cards: cards))
      }
    case .opml:
      store.run {
        share = try SharedFile(topic.exportBasename + ".opml", text: OPMLExporter.export(topic: topic, cards: cards))
      }
    case .anki:
      store.run {
        share = try SharedFile(topic.exportBasename + "-anki.tsv", text: AnkiExporter.export(topic: topic, cards: cards))
      }
    }
  }

  @ViewBuilder private var exportItems: some View {
    row("Export to MarginNote Package (.marginpkg)…") {
      store.exportPackage(.notebook(topic.id)) { share = $0 }
    }
    row("Share Org", action: exportOrg)
    if let book = pages.book, pages.view.document != nil {
      if pages.hidesPageNumbers {
        row("Share PDF without page numbers") { sharePDF(highlighted: nil) }
      }
      ShareLink(item: store.library.source(book)) { Text("Share original PDF") }
    }
  }

  private func pageStep(forward: Bool, count: Int) -> some View {
    ObservedPageView(pages: pages) { page in
      Button {
        closeMenu()
        pages.go(pages.page + (forward ? 1 : -1))
      } label: {
        Image(systemName: forward ? "chevron.right" : "chevron.left")
          .frame(width: 44, height: 44).contentShape(Rectangle())
      }.buttonStyle(.plain)
        .accessibilityLabel(forward ? "Next page" : "Previous page")
        .disabled(forward ? page + 1 >= count : page == 0)
    }
  }

  @ViewBuilder private var documentItems: some View {
    if pages.player != nil {
      row("Add timestamp card", systemImage: "bookmark", action: newCard)
    }
    if let book = pages.book, store.library.hasEBook(book) {
      if store.library.canReflow(book) {
        row("Reading Appearance", systemImage: "textformat.size", action: openAppearance)
      }
      if let format = MobileBookFormat(rawValue: book.documentType) {
        ShareLink(item: store.library.ebookSource(book)) { Text("Share original " + (format == .text ? "text" : format.name)) }
      }
    }
    if let pdf = pages.view.document {
      row("Table of contents", systemImage: "list.bullet.rectangle", action: openContents)
      row(pages.displayMode == .singlePage ? "Continuous Scroll" : "Single Page") {
        pages.setDisplayMode(pages.displayMode == .singlePage ? .continuous : .singlePage)
      }
      HStack(spacing: 0) {
        row("Go to Page…", systemImage: "number") { jump = true }
        pageStep(forward: false, count: pdf.pageCount)
        pageStep(forward: true, count: pdf.pageCount)
      }
      row("Bookmarks", systemImage: "bookmark", action: openBookmarks)
      row(pageNumberTitle, systemImage: pages.hidesPageNumbers ? "number.circle.fill" : "number.circle", action: togglePageNumbers)
      row("Cards on this page", systemImage: "rectangle.stack") { showPageCards() }
      row("Adjust Highlight", systemImage: "text.cursor") { choosingHighlight = true }
      row("Emphasize", systemImage: "underline", action: emphasize)
      row("Excerpt", systemImage: "highlighter") { selectionAction(.excerpt) }
      row("Use selection in card") { store.run { selectionUse = .passage; selection = try pages.excerpt(topic: topic.id) } }
      row(MarginNotePDFTool.hand.tooltipTitle, systemImage: MarginNotePDFTool.hand.icon) { pdfTool = .hand }
      row(MarginNotePDFTool.text.tooltipTitle, systemImage: MarginNotePDFTool.text.icon) { pdfTool = .text }
      row(pdfTool == .marquee ? "Finish capture" : "Capture image excerpt",
          systemImage: MarginNotePDFTool.marquee.icon) { toggleCapture(.marquee) }
      row(pdfTool == .lasso ? "Finish lasso" : MarginNotePDFTool.lasso.tooltipTitle,
          systemImage: MarginNotePDFTool.lasso.icon) { toggleCapture(.lasso) }
      row(MarginNotePDFTool.crop.tooltipTitle, systemImage: MarginNotePDFTool.crop.icon) { openCrop() }
      row("Draw on PDF", systemImage: "pencil.tip") { openInk(.pen) }
      row(MarginNotePDFTool.textbox.tooltipTitle, systemImage: MarginNotePDFTool.textbox.icon) { openInk(.textBox) }
      row(MarginNotePDFTool.list.tooltipTitle, systemImage: MarginNotePDFTool.list.icon) { pdfTool = .list }
      row("Import PDF highlights") {
        importing = pages.book
      }
      if let book = pages.book, book.supportsPDFReplacement {
        row("Replace PDF or restore version") { versions = VersionRequest(book: book) }
      }
      row("Share highlighted PDF") { sharePDF(highlighted: pdf) }
    }

    row("Bibliography", systemImage: "book.closed") { bibliographyDocument = pages.book }
  }

  @ViewBuilder private func settingsItems(_ layout: NotebookLayoutActions) -> some View {
    row("New card", systemImage: "plus", action: newCard)
    row("Outline", systemImage: layout.current == "Outline" ? "checkmark" : nil) { layout.choose("Outline") }
    if layout.canSplit {
      row(layout.both ? "Hide document" : "Show document", action: layout.toggleDocument)
    }
    if layout.both { row("Swap panes", action: layout.swap) }
    if layout.canStack { row(layout.across ? "Stack panes" : "Place panes side by side", action: layout.stack) }
    if supportsMultipleWindows {
      row("Open in New Window", systemImage: "plus.rectangle.on.rectangle") {
        openWindow(value: NotebookWindow(library: store.library.id, topic: topic.id, document: pages.book?.id,
                                         page: pages.view.document == nil ? nil : pages.page))
      }
      if initialWindow != nil {
        row("Close Window", systemImage: "xmark.rectangle") { dismissWindow() }
      }
    }
    Divider()
    row("Mind maps", systemImage: "square.3.layers.3d") { layerSheet = .manage }
    row("Rename notebook") {
      title = topic.title
      rename = true
    }
    CopyDeepLink(url: DeepLinkHandler.url(forTopic: topic.id), title: "Copy Notebook Link")
    if let selected, let card = cards.first(where: { $0.id == selected }) {
      Menu("Copy from Card", systemImage: "doc.on.doc") { MapCardCopyActions(card: card) }
      CopyDeepLink(url: card.deepLinkURL)
    }
    DisclosureGroup("Documents") {
      Button("Manage Notebook Documents") { closeMenu(); documentManager = .manage }
      documentChoices
    }

    if pages.book != nil { row("Document actions") { paneMenu = .documentActions } }
    row(reference.map { "Citation · " + $0.key } ?? "Choose BibTeX citation", systemImage: "book.closed") { choosingCitation = true }
    row("Share / Export", systemImage: "square.and.arrow.up") { paneMenu = .share }
  }

  private func undoRedo(_ redo: Bool, width: CGFloat) -> some View {
    let label = mapHistory.label(redoing: redo)
    return PaneTool(title: redo ? "Redo" : "Undo", icon: redo ? "arrow.uturn.forward" : "arrow.uturn.backward",
                    width: width, style: .history) {
      store.run {
        let restoring = mapHistory.selectsCard(redoing: redo)
        let movingPin = mapHistory.changesPosition(redoing: redo)
        if let id = try mapHistory.reverse(redoing: redo, db: db) {
          if movingPin {
            try refreshPosition(id)
            locate(id)
            selected = id
            mapActions.toolbarID = mapPosition.arranging ? id : nil
            return
          }
          try finishMove(id)
          if restoring, selected == id {
            focusMapCard(id)
            mapActions.toolbarID = id
          }
        }
      }
    }.disabled(label == nil).accessibilityValue(label ?? "Unavailable")
      // Let the active text view own both shortcuts, including on an empty draft.
      .keyboardShortcut(mapPosition.titleCard == nil
        ? KeyboardShortcut("z", modifiers: redo ? [.command, .shift] : .command) : nil)
  }

  private func back(_ width: CGFloat) -> some View {
    PaneTool(title: "Back", icon: "chevron.left", width: width, style: .back) { leaveNotebook() }
  }

  private func studyTools(_ layout: NotebookLayoutActions) -> some View {
    NotebookToolbar(slots: 9, study: true) { width, _ in
      back(width)
      undoRedo(false, width: width)
      undoRedo(true, width: width)
      PaneTool(title: "Toggle Outline", icon: "list.bullet", width: width, style: .study,
               selected: layout.outlineVisible, action: layout.toggleOutline)
      PaneTool(title: "Edit Card", icon: "square.and.pencil", width: width, style: .study) {
        editing = cards.first(where: { $0.id == selected }) ?? displayed.first ?? cards.first
      }.disabled(cards.isEmpty)
      PaneTool(title: "Share / Export", icon: "square.and.arrow.up", width: width, style: .share, selected: paneMenu == .share || paneMenu == .exportOptions) {
        options = nil
        fromDocument = false
        paneMenu = .share
      }.anchorPreference(key: OptionsAnchor.self, value: .bounds) { [.share: $0] }
      PaneTool(title: "Export to Emacs Org", icon: "arrow.down.document", width: width, style: .study, action: exportOrg)
      Spacer(minLength: 0)
      PaneTool(title: "Search MindMap", icon: "magnifyingglass", width: width, style: .study, selected: mapSearch.presented) {
        layout.choose("Map")
        if mapSearch.presented { mapSearch.close() } else { mapSearch.presented = true }
      }.keyboardShortcut("f", modifiers: .command)
      PaneTool(title: "Notebook Settings", icon: "ellipsis", width: width, style: .study, selected: paneMenu == .settings || paneMenu == .notebookActions) {
        options = nil
        fromDocument = false
        paneMenu = .settings
      }.anchorPreference(key: OptionsAnchor.self, value: .bounds) { [.settings: $0] }
    }.accessibilityElement(children: .contain)
      .accessibilityIdentifier(initialWindow == nil ? "study.toolbar" : "study.toolbar.secondary")
  }

  private func showPageCards() {
    pageCards = PageCards(title: "Page " + String(pages.page + 1),
                          cards: pages.cardsOnPage(pages.page, cards: cards))
  }

  @ViewBuilder private var documentChoices: some View {
    openDocuments
    addDocuments
  }

  private func selectDocument(_ book: Document) {
    closeMenu()
    if pages.book?.id != book.id { show(book, continuingFind: true) }
    revealSource += 1
  }

  @ViewBuilder private var openDocuments: some View {
    ForEach(books) { book in
      Button { selectDocument(book) } label: {
        Label(book.title, systemImage: pages.book?.id == book.id ? "checkmark" : DocumentFormatStyle(book.documentType).symbol)
      }
    }
  }

  @ViewBuilder private var addDocuments: some View {
    Button("Import PDF, ebook or media") {
      closeMenu()
      reconnect = nil
      picking = true
    }
    ForEach(store.books.filter { !books.contains($0) }) { book in
      Button("Add " + book.title) {
        closeMenu()
        attach(book)
      }
    }
  }

  private func attach(_ book: Document) {
    store.run {
      try db.transaction { try db.addDocument(to: topic.id, md5: book.md5) }
      try refresh()
      show(book)
      revealSource += 1
    }
  }

  private func detach(_ book: Document) {
    store.run {
      try db.transaction { try db.removeDocument(from: topic.id, md5: book.md5) }
      try refresh()
      if pages.book?.id == book.id { show(books.first) }
    }
  }

  private func tool(_ title: String, _ icon: String, height: CGFloat = 44, action: @escaping () -> Void) -> some View {
    Button(action: action) {
      Image(systemName: icon).frame(width: 44, height: height).contentShape(Rectangle())
    }.accessibilityLabel(title).help(title)
  }

  private func viewModeButton(_ layout: NotebookLayoutActions, width: CGFloat) -> some View {
    let toSplit = layout.viewMode == .document
    return PaneTool(
      title: toSplit ? "Switch to Split View" : "Switch to Document Only",
      icon: toSplit ? "rectangle.split.2x1" : "arrow.up.left.and.arrow.down.right",
      width: width,
      style: .viewMode
    ) {
      closeMenu()
      layout.selectViewMode(toSplit ? .split : .document)
    }
  }

  private func toolMenuRow(
    _ title: String,
    systemImage: String,
    selected: Bool = false,
    closesMenu: Bool = true,
    accessibilityLabel: String? = nil,
    action: @escaping () -> Void
  ) -> some View {
    Button {
      if closesMenu { closeMenu() }
      action()
    } label: {
      HStack(spacing: 10) {
        Image(systemName: systemImage)
          .font(.system(size: 15, weight: selected ? .semibold : .regular))
          .frame(width: 22)
        Text(title).multilineTextAlignment(.leading)
        Spacer(minLength: 0)
        if selected {
          Image(systemName: "checkmark")
            .font(.system(size: 13, weight: .semibold))
        }
      }
      .foregroundStyle(selected ? MarginNoteTheme.Toolbar.selection : .primary)
      .padding(.horizontal, 10)
      .frame(minHeight: 44)
      .contentShape(Rectangle())
    }
    .buttonStyle(.plain)
    .accessibilityLabel(accessibilityLabel ?? title)
    .accessibilityAddTraits(selected ? .isSelected : [])
  }

  private func optionsButton(_ width: CGFloat) -> some View {
    PaneTool(title: "Document Options", icon: "ellipsis", width: width, style: .options, selected: options != nil) {
      findingText = false
      paneMenu = nil
      fromDocument = true
      if let book = pages.book, pages.view.document != nil {
        store.run {
          let history = try store.library.versions(book, db: db)
          options = DocumentOptions(book: book, restore: history.previous != nil, redo: history.next != nil)
        }
      } else { paneMenu = .settings }
    }
    .accessibilityValue(pages.displayMode == .continuous ? "Continuous Scroll" : "Single Page")
    .anchorPreference(key: OptionsAnchor.self, value: .bounds) { [.document: $0] }
  }

  @ViewBuilder private func toolbarMenuItems(_ layout: NotebookLayoutActions) -> some View {
    if case .excerptTools(let includesText) = paneMenu {
      VStack(alignment: .leading, spacing: 2) {
        if includesText {
          toolMenuRow(MarginNotePDFTool.text.tooltipTitle, systemImage: MarginNotePDFTool.text.icon,
                      selected: pdfTool == .text) { pdfTool = .text }
        }
        toolMenuRow(captureOCR ? "Capture Image + OCR" : "Capture area",
                    systemImage: captureOCR ? "text.viewfinder" : MarginNotePDFTool.marquee.icon,
                    selected: pdfTool == .marquee) { toggleCapture(.marquee) }
        toolMenuRow(MarginNotePDFTool.lasso.tooltipTitle, systemImage: MarginNotePDFTool.lasso.icon,
                    selected: pdfTool == .lasso) { toggleCapture(.lasso) }
        toolMenuRow(MarginNotePDFTool.crop.tooltipTitle, systemImage: MarginNotePDFTool.crop.icon,
                    selected: crop != nil, action: openCrop)
        toolMenuRow(MarginNotePDFTool.list.tooltipTitle, systemImage: MarginNotePDFTool.list.icon,
                    selected: pdfTool == .list) { pdfTool = .list }
      }.padding(6).font(.subheadline)
    } else if paneMenu == .markupTools {
      VStack(alignment: .leading, spacing: 2) {
        toolMenuRow("Pen and marker", systemImage: MarginNotePDFTool.pen.icon) { openInk(.pen) }
        toolMenuRow("Highlighter", systemImage: MarginNotePDFTool.highlighter.icon) { openInk(.marker) }
        toolMenuRow("Eraser", systemImage: MarginNotePDFTool.eraser.icon) { openInk(.erase) }
        toolMenuRow(MarginNotePDFTool.textbox.tooltipTitle, systemImage: MarginNotePDFTool.textbox.icon) {
          openInk(.textBox)
        }
      }.padding(6).font(.subheadline)
    } else if case .readingTools(let includesFind) = paneMenu {
      let reflow = pages.book.map(store.library.canReflow) == true
      VStack(alignment: .leading, spacing: 2) {
        if includesFind {
          toolMenuRow("Find", systemImage: "magnifyingglass", selected: search) {
            if search { closeFind() } else { search = true }
          }
          Divider()
        }
        toolMenuRow("Table of contents", systemImage: "list.bullet.rectangle",
                    closesMenu: false, action: openContents)
        ObservedPageView(pages: pages) { page in
          let bookmarked = savedPages.contains(page)
          toolMenuRow(bookmarked ? "Remove bookmark" : "Add bookmark",
                      systemImage: bookmarked ? "bookmark.fill" : "bookmark",
                      selected: bookmarked) {
            let current = pages.page
            setBookmark(current, !savedPages.contains(current))
          }
        }
        toolMenuRow(savedPages.isEmpty ? "Bookmarks" : "Bookmarks (\(savedPages.count))",
                    systemImage: "book", closesMenu: false,
                    accessibilityLabel: "Open bookmarks", action: openBookmarks)
        toolMenuRow("Bibliography", systemImage: MarginNoteTheme.Toolbar.bibliographyIcon) {
          bibliographyDocument = pages.book
        }
        if reflow {
          toolMenuRow("Reading Appearance", systemImage: "textformat.size",
                      closesMenu: false, action: openAppearance)
        }
        Divider()
        toolMenuRow(pageNumberTitle,
                    systemImage: pages.hidesPageNumbers ? "number.circle.fill" : "number.circle",
                    selected: pages.hidesPageNumbers, action: togglePageNumbers)
      }.padding(6).font(.subheadline)
    } else if paneMenu == .documentActions {
      VStack(alignment: .leading, spacing: 2) {
        if let menu = options {
          row("Document Options", systemImage: "chevron.left") { options = menu }
            .accessibilityLabel("Back to Document Options")
        } else {
          row("More notebook actions", systemImage: "chevron.left") { paneMenu = .notebookActions }
            .accessibilityLabel("Back to more notebook actions")
        }
        Divider()
        documentItems
      }.padding(6).font(.subheadline)
    } else if let menu = options {
      DocumentOptionsMenuView(
        isReflowable: store.library.canReflow(menu.book), displayMode: pages.displayMode,
        onSelectDisplayMode: { options = nil; pages.setDisplayMode($0) },
        onOpenReadingAppearance: openAppearance,
        captureOCR: captureOCR,
        onCaptureOCR: {
          options = nil
          captureOCR.toggle()
          pdfTool = captureOCR ? .marquee : .hand
          pdfToolbarID = nil
          pages.view.clearSelection()
        },
        onExportPDF: menu.book.supportsPDFReplacement ? { options = nil; exportPDF = true } : nil,
        onImportHighlights: { options = nil; importing = menu.book },
        onReplacePDF: menu.book.supportsPDFReplacement ? { openVersion(menu.book, .replace) } : nil,
        onRestorePreviousPDF: menu.restore ? { openVersion(menu.book, .restore) } : nil,
        onRedoPDFReplacement: menu.redo ? { openVersion(menu.book, .redo) } : nil,
        onMoreActions: { paneMenu = .documentActions },
        onNotebookSettings: layout.both ? nil : { options = nil; paneMenu = .settings },
        currentViewMode: layout.viewMode,
        onSelectViewMode: { performStudyAction(.mode($0), layout: layout) },
        showsDocumentTabs: showsSplitDocumentTabs,
        onToggleDocumentTabs: !books.isEmpty ? {
          options = nil
          showsSplitDocumentTabs.toggle()
        } : nil)
    } else if fromDocument, paneMenu == .settings, pages.player != nil,
              pages.book?.documentType != "audio" {
      VStack(spacing: 0) {
        row("Full Screen Video", systemImage: "arrow.up.left.and.arrow.down.right") {
          fullScreenVideo = true
        }
        .font(.subheadline).padding(.horizontal, 6)
        Divider()
        studyMenuItems(layout)
      }
    } else {
      studyMenuItems(layout)
    }
  }

  @ViewBuilder private func studyMenuItems(_ layout: NotebookLayoutActions) -> some View {
    if paneMenu == .notebookActions || paneMenu == .exportOptions {
      let notebook = paneMenu == .notebookActions
      VStack(alignment: .leading, spacing: 2) {
        row(notebook ? "Notebook Settings" : "Share / Export", systemImage: "chevron.left") {
          paneMenu = notebook ? .settings : .share
        }
        .accessibilityLabel(notebook ? "Back to Notebook Settings" : "Back to Share / Export")
        Divider()
        if notebook { settingsItems(layout) } else { exportItems }
      }.padding(6).font(.subheadline)
    } else {
      let settings = paneMenu == .settings
      let contents: StudyToolbarMenu.Contents = settings
        ? .settings(current: layout.current == "Outline" ? nil : layout.viewMode, hasDocument: pages.book != nil)
        : .share
      StudyToolbarMenu(contents, more: {
        paneMenu = settings ? .notebookActions : .exportOptions
      }) { action in performStudyAction(action, layout: layout) }
    }
  }

  private func toolbarPanel(_ layout: NotebookLayoutActions, button: CGRect, pane: CGRect) -> some View {
    let width: CGFloat = switch paneMenu {
    case .documentActions, .readingTools: 234
    case .excerptTools, .markupTools: 220
    default: StudyToolbarMenu.width
    }
    let anchor = button.offsetBy(dx: -pane.minX, dy: -pane.minY)
    let room = max(anchor.minY, pane.height - anchor.maxY)
    return ZStack(alignment: .topLeading) {
      Button(action: closeMenu) { Color.clear.contentShape(Rectangle()) }
        .buttonStyle(.plain).accessibilityLabel(options != nil || fromDocument ? "Close document menu" : "Close notebook menu")
        .keyboardShortcut(.cancelAction)
      InWindowPopoverContainer(anchorFrame: anchor, containerWidth: pane.width, containerHeight: pane.height,
                               popoverWidth: width, onDismiss: closeMenu) {
        MenuScroll(availableHeight: max(0, room - 24), identifier: "notebook.actionPanel") { toolbarMenuItems(layout) }
          .id(paneMenu)
          .accessibilityAction(.escape, closeMenu)
      }
      .frame(width: pane.width, height: pane.height)
      .offset(x: pane.minX, y: pane.minY)
    }
  }

  private func openAppearance() {
    guard let book = pages.book, store.library.canReflow(book) else { return }
    appearancePreview = nil
    appearancePosition = BookReadingPosition(view: pages.view, index: pages.page)
    findingText = false
    options = nil
    paneMenu = .appearance
  }

  private func openContents() {
    guard let pdf = pages.view.document else { return }
    outline = PDFOutlineItem.sections(in: pdf)
    contentsTopY = pages.view.contentsTopY(on: pages.page)
    findingText = false
    options = nil
    paneMenu = .contents
  }

  private func openBookmarks() {
    guard let book = pages.book else { return }
    store.run {
      savedPages = try db.getBookmarks(for: book.md5)
      findingText = false
      options = nil
      paneMenu = .bookmarks
    }
  }

  private func setBookmark(_ page: Int, _ add: Bool) {
    guard let book = pages.book else { return }
    store.run {
      try db.setBookmark(md5: book.md5, pageIndex: page, isBookmarked: add)
      savedPages = try db.getBookmarks(for: book.md5)
    }
  }

  @ViewBuilder private func workspacePanel(_ layout: NotebookLayoutActions, button: CGRect, pane: CGRect) -> some View {
    if let menu = pdfNoteMenu {
      PDFNoteMenu(target: menu, viewport: button, dismiss: { pdfNoteMenu = nil }) {
        performNoteAction($0, on: menu.highlight)
      }
    } else if let menuAnchor, menuAnchor.isDocumentPanel, let book = pages.book {
      let document = pane
      let panelName = menuAnchor.rawValue
      let panelWidth: CGFloat = switch menuAnchor {
      case .documents: 360
      case .media: MediaDocumentLabel.maximumWidth
      case .contents: 320
      default: 280
      }
      let anchor = button.offsetBy(dx: -document.minX, dy: -document.minY)
      let space = max(anchor.minY, document.height - anchor.maxY)
      let listHeight = min(220, max(44, space - (savedPages.count > 1 ? 112 : 68)))
      ZStack(alignment: .topLeading) {
        Button(action: closeMenu) { Color.clear.contentShape(Rectangle()) }
          .buttonStyle(.plain).accessibilityLabel("Close " + panelName)
          .keyboardShortcut(.cancelAction)
        InWindowPopoverContainer(anchorFrame: anchor, containerWidth: document.width,
                                 containerHeight: document.height, popoverWidth: panelWidth,
                                 backgroundColor: menuAnchor == .contents ? MarginNoteTheme.documentPaper : nil,
                                 onDismiss: closeMenu) {
          Group {
            if menuAnchor == .documents || menuAnchor == .media {
              DocumentTabPicker(books: books, selected: book.id, availableHeight: min(420, max(0, space - 24)),
                                select: selectDocument,
                                manage: menuAnchor == .media ? {
                                  closeMenu()
                                  documentManager = .manage
                                } : nil)
            } else if menuAnchor == .appearance {
              ReadingAppearance(library: store.library, book: book, topic: topic.id, db: db,
                                maxHeight: max(44, space - 24), preview: $appearancePreview,
                                rendering: $appearanceRender, cancel: closeMenu) { updated in
                store.run {
                  try refresh()
                  show(updated)
                  if let pdf = pages.view.document, let destination = appearancePosition.destination(in: pdf) {
                    pages.go(to: destination)
                  }
                  if !layout.both && layout.current != "Read" { revealSource += 1 }
                }
              }.id(book.id)
            } else if menuAnchor == .bookmarks, let pdf = pages.view.document {
              ObservedPageView(pages: pages) { page in
                PDFBookmarksPanel(pages: savedPages, current: page, document: pdf, listHeight: listHeight,
                                  jump: { destination in
                  closeMenu()
                  if !layout.both && layout.current != "Read" { revealSource += 1 }
                  pages.go(destination)
                }, toggle: setBookmark, remove: { setBookmark($0, false) }, removeAll: {
                  store.run {
                    try db.deleteAllBookmarks(for: book.md5)
                    savedPages = []
                  }
                })
              }
            } else if let pdf = pages.view.document {
              ObservedPageView(pages: pages) { page in
                TableOfContentsPopoverView(items: outline, currentPageIndex: page,
                  cards: cards.filter { Database.bookHashesMatch($0.bookMD5 ?? "", book.md5) },
                  totalPageCount: pdf.pageCount, listHeight: min(380, max(44, space - 112)),
                  pageTopY: contentsTopY) { item in
                    guard let destination = item.destination(in: pdf) else { return }
                    closeMenu()
                    if !layout.both && layout.current != "Read" { revealSource += 1 }
                    pages.go(to: destination)
                  }
              }
            }
          }
          .accessibilityElement(children: .contain).accessibilityAddTraits(.isModal)
          .accessibilityIdentifier(menuAnchor == .documents ? "document.picker" : menuAnchor == .media ? "media.picker" : "pdf." + panelName)
          .accessibilityAction(.escape, closeMenu)
        }
        .frame(width: document.width, height: document.height)
        .offset(x: document.minX, y: document.minY)
      }
    } else {
      toolbarPanel(layout, button: button, pane: pane)
    }
  }

  private func openVersion(_ book: Document, _ action: PDFRevision.Action) {
    options = nil
    versions = VersionRequest(book: book, action: action)
  }

  private func openInk(_ tool: InkTool) {
    guard let pdf = pages.view.document, !pdf.isEncrypted, pdf.allowsCommenting else {
      store.error = "Open an unencrypted PDF that allows comments."
      return
    }
    closeFind()
    jump = false
    pdfTool = .hand
    pdfToolbarID = nil
    pages.view.clearSelection()
    ink = InkSession(pages: pages, tool: tool)
  }

  private func finishInk(_ updated: Document?, then tool: MarginNotePDFTool) {
    guard let ink, let book = pages.book else { return }
    defer {
      if tool == .crop { openCrop() } else { pdfTool = tool }
    }
    if updated == nil { ink.discard() }
    self.ink = nil
    pages.view.clearSelection()
    // A different window may have switched versions during editing or save.
    guard let current = (try? db.getDocument(id: book.id)) ?? updated,
          updated != nil || current.filePath != book.filePath else { return }
    store.run { try store.refresh() }
    if let updated, ink.adoptSavedVersion(updated, current: current) {
      // Version reconciliation can update imported marks across notebooks.
      store.run {
        try reloadNotebook()
        pages.mark(cards)
      }
    } else {
      show(current, page: pages.page)
    }
  }

  private var pageNumberTitle: String { pages.hidesPageNumbers ? "Show Page Numbers" : "Hide Page Numbers" }

  private func sharePDF(highlighted: PDFDocument?) {
    guard let book = pages.book else { return }
    let original = store.library.source(book)
    let hide = pages.hidesPageNumbers
    Task {
      do {
        let file = try SharedFile(highlighted == nil ? "Reading copy.pdf" : "Highlighted.pdf")
        let input = file.url.deletingLastPathComponent().appendingPathComponent("Annotated source.pdf")
        defer { if highlighted != nil { try? FileManager.default.removeItem(at: input) } }
        if let highlighted, !highlighted.write(to: input) { throw DatabaseError.open("Could not write the highlighted PDF.") }
        let source = highlighted == nil ? original : input
        try await Task.detached(priority: .userInitiated) {
          try PDFPageNumberExport.write(source: source, destination: file.url, hidingPageNumbers: hide)
        }.value
        share = file
      } catch { store.error = error.localizedDescription }
    }
  }

  private func togglePageNumbers() {
    pages.setPageNumbersHidden(!pages.hidesPageNumbers)
    pages.mark(cards)
  }

  private func toggleCapture(_ tool: MarginNotePDFTool) {
    pdfTool = pdfTool == tool ? .hand : tool
    if capturingImage { pdfToolbarID = nil; pages.view.clearSelection() }
  }

  private func openCrop() {
    guard let book = pages.book, let page = pages.view.document?.page(at: pages.page) else { return }
    closeFind()
    jump = false
    pdfTool = .hand
    pdfToolbarID = nil
    pages.view.clearSelection()
    crop = CropSource(book: book, page: page)
  }

  @discardableResult private func insertCapture(_ card: NoteCard) throws -> NoteCard {
    let edit = try MapNoteCreation(card: card, layer: layer).insert(in: db)
    mapHistory.record(edit)
    MobileFeedback.saved()
    try refresh()
    return edit.card
  }

  private func recognizeCapture(_ saved: NoteCard) {
    let media = MediaStorage(library: store.library)
    Task {
      do {
        let text = try await ImageTextRecognizer.shared.read(card: saved, media: media, database: db)
        guard store.db === db, editing?.id != saved.id else { return }
        let edit: MapCardEdit? = try db.transaction(immediate: true) {
          guard let next = saved.applyingCaptureOCR(text, to: try db.getCard(id: saved.id)) else { return nil }
          return try MapCardEdit.save(next, replacing: saved, layer: nil,
                                      links: LinkDraft(card: saved, links: links), deck: nil, in: db)
        }
        if let edit {
          mapHistory.record(.editor(edit))
          try refresh()
        }
      } catch {
        if store.db === db { store.run { throw error } }
      }
    }
  }

  private func saveCapture(_ region: PDFCaptureRegion) {
    guard let book = pages.book else { return }
    store.run {
      let card = try region.excerpt(in: pages.view, book: book, topic: topic.id, library: store.library)
      let saved = try insertCapture(card)
      showSaved(saved)
      if captureOCR && pdfTool == .marquee { recognizeCapture(saved) }
      UIAccessibility.post(notification: .announcement, argument: "Excerpt saved")
    }
  }

  private func closeFind() {
    findingText = false
    search = false
    pages.query = ""
  }

  private var findBar: some View {
    NotebookSearchBar(pdfQuery: pages.query, index: pages.matchIndex, count: pages.matchCount,
                      finding: pages.finding, step: { pages.stepMatch(forward: $0 > 0) },
                      close: closeFind, focusInput: { findingText = true }) {
      TextField("Search in document…", text: $pages.query)
        .accessibilityLabel("Find in PDF").autocorrectionDisabled().textInputAutocapitalization(.never)
        .focused($findingText).submitLabel(.next).onSubmit {
          pages.stepMatch(forward: true)
          findingText = false
        }
        .onAppear { findingText = true }
    }
  }

  private func activeFoldedExcerptIcon(includesText: Bool) -> (icon: String, active: Bool) {
    if crop != nil { return (MarginNotePDFTool.crop.icon, true) }
    switch pdfTool {
    case .text where includesText: return (MarginNotePDFTool.text.icon, true)
    case .marquee: return (captureOCR ? "text.viewfinder" : MarginNotePDFTool.marquee.icon, true)
    case .lasso: return (MarginNotePDFTool.lasso.icon, true)
    case .list: return (MarginNotePDFTool.list.icon, true)
    default: return (captureOCR ? "text.viewfinder" : MarginNotePDFTool.marquee.icon, false)
    }
  }

  private func annotationTools(_ tools: PDFToolLayout) -> some View {
    let width = tools.width
    return HStack(spacing: 0) {
      PaneTool(title: MarginNotePDFTool.hand.tooltipTitle, icon: MarginNotePDFTool.hand.icon,
               width: width, selected: pdfTool == .hand) { pdfTool = .hand }
      if !tools.foldText {
        PaneTool(title: MarginNotePDFTool.text.tooltipTitle, icon: MarginNotePDFTool.text.icon,
                 width: width, selected: pdfTool == .text) { pdfTool = .text }
      }
      if tools.foldExcerpt {
        let excerptState = activeFoldedExcerptIcon(includesText: tools.foldText)
        PaneTool(title: "Excerpt Tools", icon: excerptState.icon, width: width,
                 selected: excerptState.active || paneMenu?.isExcerptTools == true, menuBadge: true) {
          if paneMenu?.isExcerptTools == true { closeMenu(); return }
          findingText = false
          options = nil
          fromDocument = true
          paneMenu = .excerptTools(includesText: tools.foldText)
        }
        .anchorPreference(key: OptionsAnchor.self, value: .bounds) { [.excerptTools: $0] }
      } else {
        PaneTool(title: captureOCR ? "Capture Image + OCR" : "Capture area",
                 icon: captureOCR ? "text.viewfinder" : MarginNotePDFTool.marquee.icon, width: width,
                 selected: pdfTool == .marquee) { toggleCapture(.marquee) }
          .accessibilityHint(pdfTool == .marquee ? "Finish capture" : "Drag a rectangle to save an image card")
        PaneTool(title: MarginNotePDFTool.lasso.tooltipTitle, icon: MarginNotePDFTool.lasso.icon,
                 width: width, selected: pdfTool == .lasso) { toggleCapture(.lasso) }
          .accessibilityHint("Trace an area, or tap corners and tap the first point to finish")
        PaneTool(title: MarginNotePDFTool.crop.tooltipTitle, icon: MarginNotePDFTool.crop.icon,
                 width: width, selected: crop != nil, action: openCrop)
          .accessibilityHint("Adjust a page crop or recognize text before saving")
        if tools.foldMarkup {
          PaneTool(title: MarginNotePDFTool.list.tooltipTitle, icon: MarginNotePDFTool.list.icon,
                   width: width, selected: pdfTool == .list) { pdfTool = .list }
            .accessibilityHint("Drag from a word to select a passage, then adjust its handles.")
        }
      }
      if tools.divider > 0 {
        Divider().frame(width: tools.divider, height: 18)
      }
      if tools.foldMarkup {
        PaneTool(title: "Markup Tools", icon: MarginNotePDFTool.pen.icon, width: width,
                 selected: paneMenu == .markupTools, menuBadge: true) {
          if paneMenu == .markupTools { closeMenu(); return }
          findingText = false
          options = nil
          fromDocument = true
          paneMenu = .markupTools
        }
        .anchorPreference(key: OptionsAnchor.self, value: .bounds) { [.markupTools: $0] }
      } else {
        PaneTool(title: "Pen and marker", icon: MarginNotePDFTool.pen.icon, width: width) { openInk(.pen) }
        PaneTool(title: "Highlighter", icon: MarginNotePDFTool.highlighter.icon, width: width) { openInk(.marker) }
          .overlay {
            Circle().fill(Color(uiColor: InkColor.yellow.value)).frame(width: 4, height: 4)
              .offset(y: 11).allowsHitTesting(false)
          }
        PaneTool(title: "Eraser", icon: MarginNotePDFTool.eraser.icon, width: width) { openInk(.erase) }
        PaneTool(title: MarginNotePDFTool.textbox.tooltipTitle, icon: MarginNotePDFTool.textbox.icon,
                 width: width) { openInk(.textBox) }
          .accessibilityHint("Tap the PDF to add or edit text, or drag a box to move it")
        PaneTool(title: MarginNotePDFTool.list.tooltipTitle, icon: MarginNotePDFTool.list.icon,
                 width: width, selected: pdfTool == .list) { pdfTool = .list }
          .accessibilityHint("Drag from a word to select a passage, then adjust its handles.")
      }
    }
    .accessibilityIdentifier("PDF annotation tools")
  }

  private func documentTools(_ layout: NotebookLayoutActions) -> some View {
    let reflow = pages.book.map(store.library.canReflow) == true
    let slots = (layout.both ? 0 : 3) + (pages.player == nil ? 11 : 6) + (reflow ? 1 : 0)
    return NotebookToolbar(slots: slots) { baseWidth, available in
      let tools = PDFToolLayout(available: available, split: layout.both, reflow: reflow)
      let width = pages.view.document == nil ? baseWidth : tools.width
      if !layout.both {
        back(width)
        undoRedo(false, width: width)
        undoRedo(true, width: width)
      }
      if pages.view.document != nil {
        annotationTools(tools).padding(.leading, tools.leading)
        Spacer(minLength: 0)
        if !tools.foldUtilities {
          PaneTool(title: pageNumberTitle, icon: pages.hidesPageNumbers ? "number.circle.fill" : "number.circle",
                   width: tools.pageNumber, style: .pageNumber, selected: pages.hidesPageNumbers, action: togglePageNumbers)
          PaneTool(title: "Find", icon: "magnifyingglass", width: tools.utility, style: .search, selected: search) {
            if search { closeFind() } else { search = true }
          }
          PaneTool(title: "Bibliography", icon: MarginNoteTheme.Toolbar.bibliographyIcon,
                   width: tools.utility, style: .bibliography) { bibliographyDocument = pages.book }
          ObservedPageView(pages: pages) { page in
            let bookmarked = savedPages.contains(page)
            PaneTool(title: bookmarked ? "Remove bookmark" : "Add bookmark",
                     icon: bookmarked ? "bookmark.fill" : "bookmark", width: tools.bookmark,
                     style: .bookmark, selected: bookmarked) {
              let current = pages.page
              setBookmark(current, !savedPages.contains(current))
            }
          }.padding(.leading, tools.beforeBookmark)
          PaneTool(title: "Open bookmarks", icon: "chevron.down", width: tools.disclosure, style: .disclosure,
                   selected: paneMenu == .bookmarks, action: openBookmarks)
            .anchorPreference(key: OptionsAnchor.self, value: .bounds) { [.bookmarks: $0] }
            .padding(.trailing, tools.afterDisclosure)
          if reflow {
            PaneTool(title: "Reading Appearance", icon: "textformat.size", width: tools.utility, style: .appearance,
                     selected: paneMenu == .appearance, action: openAppearance)
              .anchorPreference(key: OptionsAnchor.self, value: .bounds) { [.appearance: $0] }
          }
          PaneTool(title: "Table of contents", icon: "list.bullet.rectangle", width: tools.utility, style: .contents,
                   selected: paneMenu == .contents, action: openContents)
            .anchorPreference(key: OptionsAnchor.self, value: .bounds) { [.contents: $0] }
        } else {
          if !tools.foldFind {
            PaneTool(title: "Find", icon: "magnifyingglass", width: tools.utility, style: .search, selected: search) {
              if search { closeFind() } else { search = true }
            }
          }
          let readingSelected = paneMenu?.isReadingTools == true
            || paneMenu == .contents || paneMenu == .bookmarks || paneMenu == .appearance
          PaneTool(title: "Reading Tools", icon: "list.bullet.rectangle", width: tools.utility,
                   style: .contents, selected: readingSelected, menuBadge: true) {
            if paneMenu?.isReadingTools == true { closeMenu(); return }
            findingText = false
            options = nil
            fromDocument = true
            paneMenu = .readingTools(includesFind: tools.foldFind)
          }
          .anchorPreference(key: OptionsAnchor.self, value: .bounds) {
            [.readingTools: $0, .contents: $0, .bookmarks: $0, .appearance: $0]
          }
        }
      } else if let book = pages.book, pages.player != nil {
        // Share the space left by Bibliography, View Toggle, Options and the
        // three navigation buttons shown when the document fills the window.
        let labelSpace = available - width * (layout.both ? 3 : 6)
        let titleMinimum = min(96, max(44, labelSpace - 56))
        Button {
          findingText = false
          options = nil
          paneMenu = .media
        } label: {
          MediaDocumentLabel(document: book)
            .frame(minWidth: titleMinimum, maxWidth: MediaDocumentLabel.maximumWidth, minHeight: 44)
            .contentShape(Rectangle())
        }
        .accessibilityLabel("Switch media document").accessibilityValue(book.title)
        .anchorPreference(key: OptionsAnchor.self, value: .bounds) { [.media: $0] }
        Spacer(minLength: 0)
        PaneTool(title: "Bibliography", icon: MarginNoteTheme.Toolbar.bibliographyIcon,
                 width: width, style: .bibliography) { bibliographyDocument = pages.book }
        Button(action: excerptMedia) {
          ViewThatFits(in: .horizontal) {
            QuickMediaExcerptLabel()
            QuickMediaExcerptLabel(compact: true)
          }.frame(minHeight: 44).contentShape(Rectangle())
        }
        .accessibilityLabel("Excerpt 30s")
        .disabled(pages.mediaDuration <= 0 || savingMediaExcerpt)
      } else { Spacer(minLength: 0) }
      viewModeButton(layout, width: pages.view.document == nil ? width : tools.utility)
      optionsButton(pages.view.document == nil ? width : tools.utility)
        .padding(.trailing, pages.view.document == nil ? 0 : tools.trailing)
    }.accessibilityElement(children: .contain)
      .accessibilityIdentifier(initialWindow == nil ? "document.toolbar" : "document.toolbar.secondary")
  }

  private func excerptMedia() {
    guard let player = pages.player,
          let range = MediaExcerpt.nextThirtySeconds(at: player.currentTime().seconds, duration: pages.mediaDuration)
    else { return }
    saveMediaExcerpt(range)
  }

  private func saveMediaExcerpt(_ range: MediaExcerpt) {
    guard !savingMediaExcerpt, let book = pages.book else { return }
    let library = store.library, database = db, targetLayer = layer
    var card = range.card(for: book, topic: topic.id, after: displayed, poster: nil)
    savingMediaExcerpt = true
    Task {
      defer { savingMediaExcerpt = false }
      let poster = book.documentType == "video" ? await Task.detached(priority: .userInitiated) {
        try? MediaStorage(library: library).generateVideoPosterFrame(url: library.source(book), timestampSeconds: range.start)
      }.value : nil
      guard store.db === database else { return }
      store.run {
        card.highlightPicHash = poster
        let creation = try MapNoteCreation(card: card, layer: targetLayer).insert(in: database, attachedTo: book)
        mapHistory.record(creation)
        MobileFeedback.saved()
        try refresh()
        if pages.book?.id == book.id {
          focusMapCard(creation.card.id)
          mapActions.rowID = creation.card.id
          pages.playPassage(from: range.start, to: range.end)
        }
        UIAccessibility.post(notification: .announcement, argument: "Media excerpt saved")
      }
    }
  }

  private var tabHeight: CGFloat {
    dynamicTypeSize.isAccessibilitySize ? 44 : MarginNoteTheme.documentTabHeight
  }

  private var documentTabs: some View {
    GeometryReader { geometry in
      tabRow(DocumentTabLayout(width: geometry.size.width, count: books.count))
    }
    .frame(height: tabHeight)
    .background(MarginNoteTheme.documentTabBarBackground)
    .overlay(alignment: .bottom) {
      Rectangle()
        .fill(MarginNoteTheme.separatorColor)
        .frame(height: 0.5)
    }
    .anchorPreference(key: DocumentTabBottom.self, value: .bottom) { $0 }
  }

  // An earlier tab can disappear or the user can reselect the current
  // document while its ID stays the same. Leave manual scrolling alone.
  private struct TabTarget: Equatable {
    let selection: UUID?
    let order: [UUID]
    let width: CGFloat
    let reveal: Int
  }

  @ViewBuilder private func tabLabel(_ book: Document, active: Bool, layout: DocumentTabLayout,
                                     pdf: PDFDocument?, page: Int) -> some View {
    let label = DocumentTabLabel(format: DocumentFormatStyle(book.documentType), title: book.title,
                                 active: active, count: books.count, showsFormat: layout.showsFormat)
    if active, let player = pages.player {
      TimelineView(.periodic(from: .now, by: 1)) { _ in
        label.showing(ReadingProgress(book, position: ReadingProgress.seconds(player.currentTime().seconds),
                                      total: ReadingProgress.seconds(pages.mediaDuration)))
      }
    } else if let pdf {
      label.showing(ReadingProgress(book, position: page, total: pdf.pageCount))
    } else {
      label.showing(ReadingProgress(book))
    }
  }

  private func tabButton(_ book: Document, active: Bool, layout: DocumentTabLayout,
                         pdf: PDFDocument?, page: Int) -> some View {
    Button {
      if !active { show(book, continuingFind: true) }
    } label: {
      tabLabel(book, active: active, layout: layout, pdf: pdf, page: page)
        .padding(.horizontal, layout.labelInset)
        .frame(minWidth: 44, maxWidth: layout.labelLimit, minHeight: tabHeight)
        .contentShape(Rectangle())
    }.buttonStyle(.plain)
      .accessibilityLabel("Document tab " + book.title)
      .accessibilityValue(pdf.map { "\(page + 1) / \($0.pageCount)" } ?? "")
      .accessibilityAddTraits(active ? .isSelected : [])
      .accessibilityActions {
        if pdf != nil { Button("Go to Page…") { jump = true } }
      }
  }

  private func tabRow(_ layout: DocumentTabLayout) -> some View {
    let target = TabTarget(selection: pages.book?.id, order: books.map(\.id),
                           width: layout.visibleWidth, reveal: revealSource)
    let hasOverflow = tabViewportWidth > 0 && (tabContentWidth ?? 0) > tabViewportWidth + 1
    return HStack(spacing: 0) {
      ScrollViewReader { proxy in
        ScrollView(.horizontal, showsIndicators: false) {
          HStack(spacing: DocumentTabLayout.spacing) {
            ForEach(books) { book in
              let active = pages.book?.id == book.id
              HStack(spacing: 0) {
                if active, let pdf = pages.view.document {
                  ObservedPageView(pages: pages) { page in
                    tabButton(book, active: true, layout: layout, pdf: pdf, page: page)
                  }
                } else {
                  tabButton(book, active: active, layout: layout, pdf: nil, page: 0)
                }
                if books.count > 1 {
                  tool("Close tab " + book.title, "xmark", height: tabHeight) { closing = book }
                    .font(.system(size: 8, weight: .bold)).foregroundStyle(.secondary)
                }
              }
              .background {
                if active {
                  let shape = UnevenRoundedRectangle(topLeadingRadius: 5, topTrailingRadius: 5)
                  shape.fill(MarginNoteTheme.documentPaper)
                    .overlay(alignment: .top) { Color.accentColor.frame(height: 2) }
                    .clipShape(shape)
                    .overlay(shape.strokeBorder(MarginNoteTheme.separatorColor, lineWidth: 0.5))
                }
              }
              .id(book.id)
            }
          }
          .padding(.leading, layout.inset)
          .padding(.trailing, hasOverflow ? 16 : 0)
          .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { tabContentWidth = $0 }
        }
        .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { tabViewportWidth = $0 }
        .accessibilityIdentifier("document.tabs")
        .overlay(alignment: .trailing) {
          if hasOverflow {
            LinearGradient(
              colors: [
                MarginNoteTheme.documentTabBarBackground.opacity(0),
                MarginNoteTheme.documentTabBarBackground
              ],
              startPoint: .leading,
              endPoint: .trailing
            )
            .frame(width: 24)
            .allowsHitTesting(false)
          }
        }
        .onChange(of: target, initial: true) { _, target in
          if let id = target.selection { proxy.scrollTo(id, anchor: .center) }
        }
      }
      // Keep actions beside short tab lists and reachable when the tabs scroll.
      .frame(maxWidth: tabContentWidth)
      if books.count > 1 {
        Button {
          findingText = false
          options = nil
          paneMenu = .documents
        } label: {
          tabAction(hasOverflow ? "More study documents" : "All study documents",
                    hasOverflow ? "ellipsis" : "chevron.down")
        }
        .buttonStyle(.plain)
        .anchorPreference(key: OptionsAnchor.self, value: .bounds) { [.documents: $0] }
      }
      Button { documentManager = .addExisting } label: { tabAction("Add document", "plus") }
        .buttonStyle(.plain)
      Spacer(minLength: 0)
      Button { documentManager = .manage } label: {
        if layout.compact {
          tabAction("Manage Notebook Documents", "slider.horizontal.3")
        } else {
          ManageDocumentsLabel().fixedSize().frame(width: layout.manageWidth, height: tabHeight).contentShape(Rectangle())
        }
      }
      .buttonStyle(.plain).accessibilityLabel("Manage Notebook Documents")
      .padding(.trailing, layout.inset)
    }.frame(maxWidth: .infinity, alignment: .leading)
  }

  private func tabAction(_ title: String, _ symbol: String) -> some View {
    Label(title, systemImage: symbol).labelStyle(.iconOnly)
      .font(.system(size: 11, weight: .semibold))
      .foregroundStyle(.secondary)
      .frame(width: 26, height: 26)
      .background(Color.secondary.opacity(0.1), in: RoundedRectangle(cornerRadius: 4))
      .frame(width: 44, height: tabHeight).contentShape(Rectangle())
  }

  private func highlightSource(_ card: NoteCard) -> Document? {
    card.reviewSource(in: books) ?? card.reviewSource(in: store.books)
  }

  private func editablePassages(_ card: NoteCard) -> [HighlightPassage] {
    guard let book = pages.book, highlightSource(card)?.id == book.id,
          let pdf = pages.view.document else { return [] }
    return HighlightPassage.passages(for: card, in: pdf, resolvedTextLines: pages.resolvedTextLines[card.id])
  }

  private var activeHighlight: HighlightPassage? {
    guard let selected, !(selected == pdfToolbarID && tappedEmphasis != nil),
          let card = cards.first(where: { $0.id == selected }) else { return nil }
    let parts = editablePassages(card)
    return parts.first { $0.id == passageID } ?? parts.first
  }

  private func showSaved(_ card: NoteCard, segment: UUID? = nil) {
    tappedEmphasis = nil
    pages.view.clearSelection()
    // PDF jumps must also reveal a folded card or the first card, which
    // is already the map's navigation fallback even without a selection.
    focusMapCard(card.id)
    mapActions = MapActions(rowID: card.id)
    passageID = segment
    pdfToolbarID = card.id
  }

  private func showEmphasis(_ edit: PassageEmphasisEdit) {
    showSaved(edit.card)
    tappedEmphasis = edit
  }

  private var savedHighlight: SavedPDFHighlight? {
    guard editing == nil, let id = pdfToolbarID, id == selected, mapActions.toolbarID == nil,
          let card = cards.first(where: { $0.id == id }), let book = pages.book,
          highlightSource(card)?.id == book.id, let pdf = pages.view.document else { return nil }
    if let edit = tappedEmphasis, edit.card.id == id {
      guard PassageMarks(card) == PassageMarks(edit.card) else { return nil }
      return SavedPDFHighlight(card: card, segment: nil, lines: edit.selection, emphasis: edit)
    }
    return highlight(for: card, segment: passageID, in: pdf)
  }

  private func highlight(for card: NoteCard, segment: UUID?, in pdf: PDFDocument) -> SavedPDFHighlight? {
    let anchors = pages.resolvedTextLines[card.id] ?? card.lines(in: pdf)
    let part = card.excerptSegments.first { $0.id == segment } ?? card.excerptSegments.first { !$0.rects.isEmpty }
    let lines = part.map { passage in anchors.filter(Set(passage.rects).contains) } ?? anchors
    let resolved = lines.isEmpty && card.excerptSegments.count <= 1 ? anchors : lines
    return resolved.isEmpty ? nil : SavedPDFHighlight(card: card, segment: card.excerptSegments.count > 1 ? part?.id : nil, lines: resolved)
  }

  private func openNoteMenu(_ card: NoteCard, segment: UUID?, anchor: CGPoint) {
    guard let pdf = pages.view.document, let book = pages.book, highlightSource(card)?.id == book.id else { return }
    if let note = highlight(for: card, segment: segment, in: pdf) {
      pdfNoteMenu = .init(highlight: note, anchor: anchor)
    }
  }

  private func performNoteAction(_ action: PDFNoteAction, on note: SavedPDFHighlight) {
    guard let card = cards.first(where: { $0.id == note.card.id }), card == note.card,
          let book = pages.book, highlightSource(card)?.id == book.id else { return }
    switch action {
    case .copyContent: UIPasteboard.general.string = card.clipboardContent
    case .copyTitle: UIPasteboard.general.string = card.title
    case .edit:
      pdfToolbarID = nil
      mapActions.toolbarID = nil
      editing = card
    case .deleteSegment: deletingPassage = note
    case .deleteNote: deletingCard = card
    }
  }

  private func tapPDF(at point: CGPoint, secondary: Bool = false, documentOnly: Bool = false,
                      hadSelection: Bool = false) {
    guard ink == nil, let pdf = pages.view.document else { return }
    mapPosition.finishPresentation()
    let hadTextSelection = hadSelection || pages.view.hasTextSelection
    if !secondary {
      let edits = pages.removalEdits(at: point, cards: cards, books: books)
      if edits.count == 1, let edit = edits.first {
        if hadTextSelection {
          pages.view.clearSelection()
          selectingPDFText = false
        }
        showEmphasis(edit)
        return
      }
      if !edits.isEmpty {
        if hadTextSelection {
          pages.view.clearSelection()
          selectingPDFText = false
        }
        emphasisChoices = EmphasisChoices(edits: edits, tappedUnderline: true)
        return
      }
    }
    let ids = pages.hits(at: point)
    guard !ids.isEmpty, let page = pages.view.page(for: point, nearest: false) else {
      if secondary {
        if let card = cards.first(where: { $0.id == selected }) {
          openNoteMenu(card, segment: passageID, anchor: point)
        }
      } else {
        NotificationCenter.default.post(name: .readerPageActivity, object: pages.view)
        if hadTextSelection {
          pages.view.clearSelection()
          selectingPDFText = false
          // Keep the previously selected card active when dismissing a
          // secondary text selection (matching macOS).
          if selected != nil { return }
        }
        if pdfToolbarID != nil || activeHighlight != nil || (!documentOnly && (selected != nil || mapActions.toolbarID != nil)) {
          (pages.view.superview as? ReaderPDFHost)?.selectionBar.dismissImmediately()
          pdfToolbarID = nil
          mapActions.toolbarID = nil
          selected = nil
          passageID = nil
        } else if !hadTextSelection && documentOnly && !capturingImage && !search
                    && !pages.view.isLinkAnnotation(at: point) {
          readerControlsRevealed.toggle()
        }
      }
      return
    }
    guard let hit = PDFNoteHit.pick(
      cards: cards, ids: ids, page: pdf.index(for: page), point: pages.view.convert(point, to: page),
      tolerance: 5 / max(pages.view.scaleFactor, 0.01), selected: pdfToolbarID,
      passage: passageID, advance: !secondary
    ) else { return }
    if secondary {
      openNoteMenu(hit.card, segment: hit.segment, anchor: point)
      return
    }
    if hadTextSelection {
      pages.view.clearSelection()
      selectingPDFText = false
    }
    if !documentOnly, !mapSearch.presented, !mapPosition.selecting, !mapPosition.arranging,
       mapPosition.titleCard == nil, !findingText, revealedParents.isEmpty, outlineFilter.expandedOnMap.isEmpty {
      let prior = selected
      if let host = pages.view.superview as? ReaderPDFHost, pdfNoteMenu == nil,
         pages.view.currentSelection == nil, let saved = highlight(for: hit.card, segment: hit.segment, in: pdf) {
        mapPosition.jump(to: hit.card, commit: {
          guard selected == prior, pages.view.document === pdf,
                let current = cards.first(where: { $0.id == hit.card.id }) else { return }
          showSaved(current, segment: hit.segment)
        })
        if mapPosition.presentingPassage == hit.card.id {
          let passages = editablePassages(hit.card)
          let passage = passages.first { $0.id == hit.segment } ?? passages.first
          host.selectionBar.configure(hasSelectedCard: true, covers: { !pages.owners(of: $0).isEmpty },
                                      perform: selectionAction, passage: passage, saved: saved, savedAction: savedAction)
          host.selectionBar.layoutIfNeeded()
          return
        }
      } else {
        mapPosition.jump(to: hit.card)
      }
    }
    showSaved(hit.card, segment: hit.segment)
  }

  private func handleEditorDismiss() {
    editingLinksFor = nil
    // A pushed reader can present its editor before PDFKit has a viewport.
    // Replay once after dismissal, unless the user chose another passage.
    if let id = pendingInitialPassage {
      pendingInitialPassage = nil
      if followID == nil, let card = cards.first(where: { $0.id == id }),
        card.videoStartTime == nil
      {
        pages.view.layoutIfNeeded()
        reveal(card)
      }
      return
    }
    if let id = followID {
      followID = nil
      openLinkedCard(id, onMap: false)
      return
    }
    // Always deselect the edited note when returning from Edit Card
    // (whether saved or canceled) so blue selection handles don't linger.
    selected = nil
    passageID = nil
    pdfToolbarID = nil
    mapActions.toolbarID = nil
    tappedEmphasis = nil
  }

  private func editorView(for card: NoteCard, onClose: (() -> Void)? = nil) -> some View {
    Editor(
      card: card, original: cards.first { $0.id == card.id }, cards: cards, db: db, layer: layer,
      linksOnly: editingLinksFor == card.id,
      wideComments: horizontalSizeClass == .regular, relations: LinkDraft(card: card, links: links),
      follow: { followID = $0 },
      changed: { change in
        if let change { mapHistory.record(change) }
        try refresh()
        pages.view.clearSelection()
        selected = cards.contains(where: { $0.id == card.id }) ? card.id : nil
        locate(card.id)
        if mapActions.toolbarID != nil { mapActions.toolbarID = selected }
      }, read: { saved, line in
        pendingInitialPassage = nil
        reveal(saved, at: line)
        revealSource += 1
      }, onClose: onClose)
  }

  private func applyLocalCardChange(_ updated: NoteCard) {
    if let i = cards.firstIndex(where: { $0.id == updated.id }) {
      cards[i] = updated
    } else {
      cards.append(updated)
    }
    let visible = bookOnly
      ? pages.book.map { NoteCard.forBook($0.md5, in: cards) } ?? cards : cards
    maps = MindMapLayers.Index(visible)
    switchMap(layer)
    textLines = NoteTextLinks.connections(in: visible)
    pages.updateMark(for: updated)
    publishNotebookChange()
  }

  private func savedAction(_ highlight: SavedPDFHighlight, _ command: PDFSelectionCommand) {
    mapPosition.finishPresentation()
    guard highlight == savedHighlight, let pdf = pages.view.document else { return }
    if let edit = highlight.emphasis {
      switch command {
      case .lookUp: if !edit.phrase.isEmpty { openLookUp(edit.phrase, rects: highlight.lines) }
      case .speak: if !edit.phrase.isEmpty { DictionarySpeaker.shared.speak(edit.phrase, id: "toolbar:\(DictionaryTextNormalizer.normalize(edit.phrase))") }
      case .research: if !edit.phrase.isEmpty { research(edit.phrase) }
      case .delete:
        saveEmphasis(edit)
        (pages.view.superview as? ReaderPDFHost)?.selectionBar.dismissImmediately()
        tappedEmphasis = nil
        pdfToolbarID = nil
      default: break
      }
      return
    }
    let card = highlight.card
    store.run {
      switch command {
      case .copy: UIPasteboard.general.string = card.clipboardContent
      case .highlight(let index): mapAction(card.id, .color(index))
      case .edit:
        (pages.view.superview as? ReaderPDFHost)?.selectionBar.dismissImmediately()
        pdfToolbarID = nil
        mapActions.toolbarID = nil
        editing = card
      case .comment:
        let anchor = lookupAnchor(for: highlight.lines)
        (pages.view.superview as? ReaderPDFHost)?.selectionBar.dismissImmediately()
        pdfToolbarID = nil
        lookupRequest = nil
        quickTagRequest = nil
        quickCommentRequest = QuickCommentRequest(targetCard: card, excerpt: nil, anchorFrame: anchor)
      case .tag:
        let anchor = lookupAnchor(for: highlight.lines)
        (pages.view.superview as? ReaderPDFHost)?.selectionBar.dismissImmediately()
        pdfToolbarID = nil
        lookupRequest = nil
        quickCommentRequest = nil
        quickTagRequest = QuickTagRequest(targetCard: card, excerpt: nil, anchorFrame: anchor)
      case .splitView:
        (pages.view.superview as? ReaderPDFHost)?.selectionBar.dismissImmediately()
        pdfToolbarID = nil
        selected = card.id
        revealSplit += 1
        locate(card.id)
      case .delete:
        if highlight.segment != nil { deletingPassage = highlight } else { deletingCard = card }
      case .lookUp: openLookUp(highlight.text, rects: highlight.lines)
      case .speak: DictionarySpeaker.shared.speak(highlight.text, id: "toolbar:\(DictionaryTextNormalizer.normalize(highlight.text))")
      case .research: research(highlight.text)
      case .emphasize:
        let lines = PDFHighlightResolver.expandBlockRectsIfNeeded(highlight.lines, in: pdf)
        let matched = ExcerptSegment.matchingEmphasisPhrase(for: highlight.text, in: card.emphasisList)
        let targetPhrase = matched ?? highlight.text
        if let edit = PassageEmphasisEdit(card: card, phrase: targetPhrase, selection: lines, pdf: pdf, removing: matched != nil) {
          saveEmphasis(edit)
        }
        (pages.view.superview as? ReaderPDFHost)?.selectionBar.dismissImmediately()
        pdfToolbarID = nil
      case .asTitle, .addNote:
        let use: SelectionUse = command == .asTitle ? .title : .notes
        let passage = NoteCard(topicId: topic.id, highlightText: highlight.text)
        let updated = try use.draft(card, selection: passage, books: books)
        if updated != card {
          let edit = PDFSelectionEdit(use: use, before: card, after: updated)
          try edit.apply(in: db, forward: true)
          mapHistory.record(edit)
          applyLocalCardChange(try db.getCard(id: card.id) ?? updated)
        }
        (pages.view.superview as? ReaderPDFHost)?.selectionBar.dismissImmediately()
        pdfToolbarID = nil
      case .excerpt, .reuse: break // Actions on a fresh text selection.
      case .merge: break // Merge becomes available for a fresh PDF selection.
      }
    }
  }

  private func saveBoundary(_ edit: HighlightResize) {
    store.run {
      try edit.apply(in: db, forward: true)
      mapHistory.record(edit)
      if let saved = try db.getCard(id: edit.before.id) {
        applyLocalCardChange(saved)
      } else {
        try refresh()
      }
    }
  }

  private func emphasize() {
    store.run {
      let choices = try pages.emphasisEdits(topic: topic.id, selected: selected, cards: cards, books: books)
      if choices.count == 1, let edit = choices.first, !edit.removing { saveEmphasis(edit) }
      else { emphasisChoices = EmphasisChoices(edits: choices) }
    }
  }

  private func saveEmphasis(_ edit: PassageEmphasisEdit) {
    store.run {
      try edit.apply(in: db, forward: true)
      mapHistory.record(edit)
      pages.view.clearSelection()
      if let saved = try db.getCard(id: edit.card.id) {
        applyLocalCardChange(saved)
      } else {
        try refresh()
      }
      selected = edit.card.id
      locate(edit.card.id)
    }
  }

  @Environment(\.openURL) private var openURL

  private func research(_ text: String) {
    var url = URLComponents(string: "https://www.google.com/search")
    url?.queryItems = [URLQueryItem(name: "q", value: text)]
    if let address = url?.url { openURL(address) }
  }

  private func openLookUp(_ text: String, rects: [HighlightRect]) {
    let normalized = DictionaryTextNormalizer.normalize(text)
    guard !normalized.isEmpty else { return }
    let anchor = lookupAnchor(for: rects)
    let activeSavedID = pdfToolbarID
    (pages.view.superview as? ReaderPDFHost)?.selectionBar.dismissImmediately()
    pages.view.clearSelectionImmediately()
    let precomputed = DictionaryManager.shared.lookup(normalized)
    pdfNoteMenu = nil
    tappedEmphasis = nil
    pdfToolbarID = nil
    lookupRequest = DictionaryLookupRequest(
      term: normalized,
      anchorFrame: anchor,
      initialResult: precomputed
    )
    if let activeSavedID, selected == activeSavedID {
      selected = nil
    }
  }

  private func dismissLookupAndToolbar() {
    let activeSavedID = pdfToolbarID
    (pages.view.superview as? ReaderPDFHost)?.selectionBar.dismissImmediately()
    pages.view.clearSelectionImmediately()
    MotionTokens.withMotion(
      MotionTokens.popoverExit,
      reduceMotion: reduceMotion,
      fallback: MotionTokens.reduceMotionCrossfade
    ) {
      lookupRequest = nil
    }
    tappedEmphasis = nil
    pdfToolbarID = nil
    if let activeSavedID, selected == activeSavedID {
      selected = nil
    }
  }

  private func lookupAnchor(for rects: [HighlightRect]) -> CGRect {
    if let pdf = pages.view.document, let last = rects.last, let page = pdf.page(at: last.page) {
      let pageRect = CGRect(x: last.x, y: last.y, width: max(1, last.width), height: max(1, last.height))
      let converted = pages.view.convert(pageRect, from: page)
      if converted.width > 0, converted.height > 0 {
        return converted
      }
    }
    let bounds = pages.view.bounds
    return CGRect(x: bounds.midX - 10, y: bounds.midY - 10, width: 20, height: 20)
  }

  private func selectionAction(_ action: PDFSelectionCommand) {
    store.run {
      var excerpt = try pages.excerpt(topic: topic.id)
      let pdf = pages.view.document
      let owners = pages.owners(of: excerpt.highlightRects)
      let owner = owners.count == 1 ? cards.first {
        owners.contains($0.id) && $0.reviewSource(in: books)?.id == pages.book?.id
      } : nil
      let target = cards.first { $0.id == selected } ?? owner
      switch action {
      case .excerpt: editing = excerpt
      case .reuse: selectionUse = .passage; selection = excerpt
      case .copy:
        pages.view.copy(nil)
        pages.view.clearSelection()
      case .emphasize:
        emphasize()
      case .asTitle, .addNote, .merge:
        let use: SelectionUse = action == .asTitle ? .title : (action == .addNote ? .notes : .passage)
        if let target, use.accepts(target, selection: excerpt, books: books) {
          let changed = try use.draft(target, selection: excerpt, books: books, pdf: pdf)
          if changed != target {
            let edit = PDFSelectionEdit(use: use, before: target, after: changed)
            try edit.apply(in: db, forward: true)
            mapHistory.record(edit)
            applyLocalCardChange(try db.getCard(id: target.id) ?? changed)
            selected = target.id
            locate(target.id)
          }
        } else {
          selectionUse = use
          selection = excerpt
        }
        pages.view.clearSelection()
      case .highlight(let index):
        excerpt.colorIndex = index
        let creation = try MapNoteCreation(card: excerpt, layer: layer).insert(in: db)
        mapHistory.record(creation)
        MobileFeedback.saved()
        pages.view.clearSelection()
        applyLocalCardChange(creation.card)
        showSaved(creation.card)
      case .comment:
        let anchor = lookupAnchor(for: excerpt.highlightRects)
        pages.view.clearSelection()
        lookupRequest = nil
        quickTagRequest = nil
        quickCommentRequest = QuickCommentRequest(targetCard: target, excerpt: target == nil ? excerpt : nil, anchorFrame: anchor)
      case .tag:
        let anchor = lookupAnchor(for: excerpt.highlightRects)
        pages.view.clearSelection()
        lookupRequest = nil
        quickCommentRequest = nil
        quickTagRequest = QuickTagRequest(targetCard: target, excerpt: target == nil ? excerpt : nil, anchorFrame: anchor)
      case .lookUp: openLookUp(excerpt.highlightText, rects: excerpt.highlightRects)
      case .speak: DictionarySpeaker.shared.speak(excerpt.highlightText, id: "toolbar:\(DictionaryTextNormalizer.normalize(excerpt.highlightText))")
      case .research: research(excerpt.highlightText)
      case .edit, .splitView, .delete: break // Only saved highlights expose these commands.
      }
    }
  }

  @ViewBuilder private func reader(wide: Bool, split: Bool, showsControls: Bool) -> some View {
    if let player = pages.player, let book = pages.book {
      let sourceCards = displayed.filter { $0.videoStartTime != nil && $0.reviewSource(in: books)?.id == book.id }
      MediaReaderPlayback(player: player, book: book, url: store.library.source(book), storage: store.library.media,
                         lecture: pages.lecture, expanded: fullScreenVideo,
                         duration: pages.mediaDuration, cards: sourceCards, selected: selected,
                         mark: $mediaMark, save: saveMediaExcerpt, cancelPassageStart: pages.cancelPassageStart) { id in
        guard let card = sourceCards.first(where: { $0.id == id }) else { return }
        focusMapCard(id)
        mapActions.toolbarID = MindMapLayers.isAnchor(card) ? nil : id
        reveal(card)
      }
      .id(ObjectIdentifier(player))
    } else if let pdf = pages.view.document {
      VStack(spacing: 0) {
        PDFSurface(view: pages.view, passage: ink == nil ? activeHighlight : nil, save: saveBoundary,
                   textTool: pdfTool == .text || pdfTool == .list ? pdfTool : nil, isLasso: pdfTool == .lasso,
                   capture: capturingImage ? saveCapture : nil, hasSelectedCard: selected != nil,
                   covers: { !pages.owners(of: $0).isEmpty },
                   savedHighlight: findingText ? nil : (pdfNoteMenu?.highlight ?? savedHighlight), savedAction: savedAction,
                   noteMenu: { pdfNoteMenu = .init(highlight: $0, anchor: $1) },
                   hasNoteAt: { !pages.hits(at: $0).isEmpty },
                   anticipate: { point in
                     guard split, !mapSearch.presented, !mapPosition.selecting, !mapPosition.arranging,
                           mapPosition.titleCard == nil, !findingText else { return }
                     let hits = pages.hits(at: point)
                     if hits.count == 1, let id = hits.first { mapPosition.anticipatePassage(id, in: pages.view) }
                   },
                   secondaryClick: { tapPDF(at: $0, secondary: true) },
                   longPressLookup: findingText || ink != nil || capturingImage || pdfNoteMenu != nil || lookupRequest != nil
                     ? nil : { openLookUp($0, rects: $1) },
                   documentOnly: !split,
                   selectionAction: findingText || ink != nil || pdfNoteMenu != nil ? nil : selectionAction) {
          tapPDF(at: $0, documentOnly: !split, hadSelection: $1)
        }
        .onReceive(NotificationCenter.default.publisher(for: .PDFViewSelectionChanged, object: pages.view)) { _ in
          selectingPDFText = pages.view.readableSelection(pages.view.currentSelection)?.string?.isEmpty == false
        }
        .task(id: linkedPassage) {
          // SwiftUI can report the pane size before PDFKit has a viewport.
          // Wait for attachment and finish layout before consuming the jump.
          guard let jump = linkedPassage else { return }
          let view = pages.view
          while !Task.isCancelled {
            await Task.yield()
            guard !Task.isCancelled, linkedPassage == jump, selected == jump.card else { return }
            if let window = view.window {
              window.layoutIfNeeded()
              if !view.bounds.isEmpty {
                linkedPassage = nil
                if let card = cards.first(where: { $0.id == jump.card }), let current = pages.book,
                   (jump.sourceDocument ?? card.reviewSource(in: books)?.id) == current.id {
                  view.layoutIfNeeded()
                  pages.reveal(card)
                  if jump.sourceDocument != nil { showSaved(card) }
                }
                return
              }
            }
            do { try await Task.sleep(for: .milliseconds(50)) } catch { return }
          }
        }
        .overlay {
          if let ink {
            InkOverlay(session: ink, pages: pages)
          } else {
            PageNavigator(pages: pages, count: pdf.pageCount, step: stepHistory,
                          showsControls: showsControls,
                          showingPassage: capturingImage || selectingPDFText || pdfToolbarID != nil, jumping: $jump)
              .id(ObjectIdentifier(pdf))
          }
        }
        .overlay {
          if let lookup = lookupRequest {
            GeometryReader { geo in
              let isDocumentOnly = !split
              InWindowPopoverContainer(
                anchorFrame: lookup.anchorFrame,
                containerWidth: geo.size.width,
                containerHeight: geo.size.height,
                popoverWidth: isDocumentOnly
                  ? min(440, max(280, geo.size.width - 24))
                  : min(340, max(240, geo.size.width - 24)),
                fitsVertically: false,
                onDismiss: dismissLookupAndToolbar
              ) {
                DictionaryLookupPopoverView(
                  term: lookup.term,
                  initialResult: lookup.initialResult,
                  maxBodyHeight: isDocumentOnly
                    ? max(160, min(460, geo.size.height - 170))
                    : max(120, min(320, geo.size.height - 180)),
                  expanded: isDocumentOnly,
                  onOpenSettings: {
                    lookupRequest = nil
                    showDictionarySettings = true
                  },
                  onClose: dismissLookupAndToolbar,
                  onOpenAppleDictionary: { term in
                    appleDictionaryTerm = AppleDictionaryTerm(term: term)
                  },
                  onSearchWeb: { query in
                    lookupRequest = nil
                    research(query)
                  }
                )
              }
            }
          }
        }
        .overlay {
          if let request = quickCommentRequest {
            GeometryReader { geo in
              let centeredAnchor = CGRect(
                x: geo.size.width / 2 - 10,
                y: request.anchorFrame.minY,
                width: 20,
                height: request.anchorFrame.height
              )
              InWindowPopoverContainer(
                anchorFrame: centeredAnchor,
                containerWidth: geo.size.width,
                containerHeight: geo.size.height,
                popoverWidth: min(320, max(240, geo.size.width - 24)),
                backgroundColor: MarginNoteTheme.shelfBackground,
                onDismiss: { quickCommentRequest = nil }
              ) {
                QuickCardCommentPopover(
                  existingNotes: request.targetCard?.notesText ?? "",
                  onAddComment: { comment in
                    store.run {
                      if let existing = request.targetCard {
                        var updated = try db.getCard(id: existing.id) ?? existing
                        let prior = updated
                        let trimmedExisting = updated.notesText.trimmingCharacters(in: .whitespacesAndNewlines)
                        updated.notesText = trimmedExisting.isEmpty ? comment : updated.notesText + "\n\n" + comment
                        updated.updatedAt = Date()
                        let edit = PDFSelectionEdit(use: .notes, before: prior, after: updated)
                        try edit.apply(in: db, forward: true)
                        mapHistory.record(edit)
                        applyLocalCardChange(try db.getCard(id: existing.id) ?? updated)
                        selected = existing.id
                      } else if var draft = request.excerpt {
                        draft.notesText = comment
                        let creation = try MapNoteCreation(card: draft, layer: layer).insert(in: db)
                        mapHistory.record(creation)
                        MobileFeedback.saved()
                        applyLocalCardChange(creation.card)
                        selected = creation.card.id
                      }
                    }
                  },
                  onClose: { quickCommentRequest = nil }
                )
              }
            }
          }
        }
        .overlay {
          if let request = quickTagRequest {
            GeometryReader { geo in
              let centeredAnchor = CGRect(
                x: geo.size.width / 2 - 10,
                y: request.anchorFrame.minY,
                width: 20,
                height: request.anchorFrame.height
              )
              InWindowPopoverContainer(
                anchorFrame: centeredAnchor,
                containerWidth: geo.size.width,
                containerHeight: geo.size.height,
                popoverWidth: min(300, max(240, geo.size.width - 24)),
                backgroundColor: MarginNoteTheme.shelfBackground,
                onDismiss: { quickTagRequest = nil }
              ) {
                QuickCardTagPopover(
                  initialTags: request.targetCard?.tags ?? [],
                  recentCards: cards,
                  onSaveTags: { updatedTags in
                    store.run {
                      if let existing = quickTagRequest?.targetCard ?? request.targetCard {
                        var updated = try db.getCard(id: existing.id) ?? existing
                        updated.tags = updatedTags
                        updated.updatedAt = Date()
                        try db.updateCard(updated)
                        let saved = try db.getCard(id: existing.id) ?? updated
                        quickTagRequest?.targetCard = saved
                        applyLocalCardChange(saved)
                        selected = saved.id
                      } else if var draft = request.excerpt {
                        draft.tags = updatedTags
                        let creation = try MapNoteCreation(card: draft, layer: layer).insert(in: db)
                        mapHistory.record(creation)
                        MobileFeedback.saved()
                        quickTagRequest?.targetCard = creation.card
                        applyLocalCardChange(creation.card)
                        selected = creation.card.id
                      }
                    }
                  },
                  onClose: { quickTagRequest = nil }
                )
              }
            }
          }
        }
        .anchorPreference(key: OptionsAnchor.self, value: .bounds) { [.pdfNote: $0] }
        .onChange(of: ObjectIdentifier(pdf)) {
          pdfNoteMenu = nil
          quickCommentRequest = nil
          quickTagRequest = nil
        }
        .onChange(of: selected) { pdfNoteMenu = nil }
        .onChange(of: pdfTool) {
          pdfNoteMenu = nil
          if pdfTool != .marquee { captureOCR = false }
        }
        .onChange(of: findingText) {
          pdfNoteMenu = nil
          quickCommentRequest = nil
          quickTagRequest = nil
        }
        .onDisappear {
          pdfNoteMenu = nil
          quickCommentRequest = nil
          quickTagRequest = nil
        }
      }
    } else if let book = pages.book, book.isSourceEPUB || Library.isDisguisedEPUB(book, at: store.library.source(book)) {
      VStack(spacing: 12) {
        if let epubFailure {
          Text(epubFailure).multilineTextAlignment(.center)
          Button("Retry") { epubRetry += 1 }
        } else {
          ProgressView("Preparing EPUB…")
        }
      }
      .padding()
      .frame(maxWidth: .infinity, maxHeight: .infinity)
      .task(id: book.filePath + String(epubRetry)) {
        epubFailure = nil
        do {
          let updated = try await store.library.prepareCloudEPUB(book, db: db)
          guard !Task.isCancelled, pages.book?.id == book.id else { return }
          show(updated)
        } catch {
          if !Task.isCancelled { epubFailure = error.localizedDescription }
        }
      }
    } else {
      ContentUnavailableView {
        Label(pages.book?.title ?? "No document", systemImage: "doc.richtext")
      } description: {
        Text(
          pages.book == nil
            ? "Add a PDF or media file to study alongside your cards."
            : "Choose the original file to reconnect this book. Page numbers and highlights depend on the same edition."
        )
      } actions: {
        if pages.book == nil {
          Button("Attach Document…") { documentManager = .addExisting }
        }
        Button(pages.book == nil ? "Import PDF, ebook or media" : "Locate source") {
          reconnect = pages.book
          picking = true
        }
      }
    }
  }
}

extension Double {
  fileprivate var finiteTime: Double? { isFinite && self >= 0 ? self : nil }
}
// Select in the rendered page's coordinate system so rotated PDFs crop the visible pixels.
struct CropSource: Identifiable {
  let id = UUID()
  let book: Document
  let page: PDFPage
}

enum CropDrag {
  static let page = CGRect(x: 0, y: 0, width: 1, height: 1)

  static func corners(_ rect: CGRect) -> [CGPoint] {
    [CGPoint(x: rect.minX, y: rect.minY), CGPoint(x: rect.maxX, y: rect.minY),
     CGPoint(x: rect.minX, y: rect.maxY), CGPoint(x: rect.maxX, y: rect.maxY)]
  }

  // Resolve the handle against the original selection on every update.
  // Dragging through the opposite corner flips the rectangle naturally.
  static func selection(from initial: CGRect, start: CGPoint, end: CGPoint, size: CGSize) -> CGRect {
    guard size.width > 0, size.height > 0 else { return initial }
    let delta = CGPoint(x: (end.x - start.x) / size.width, y: (end.y - start.y) / size.height)
    let origin = CGPoint(x: start.x / size.width, y: start.y / size.height)
    var anchor = origin
    var moving = origin
    if !initial.isEmpty {
      let points = corners(initial)
      func distance(_ p: CGPoint) -> CGFloat {
        max(abs(p.x * size.width - start.x), abs(p.y * size.height - start.y))
      }
      if let i = points.indices.min(by: { distance(points[$0]) < distance(points[$1]) }),
         distance(points[i]) <= 22 {
        anchor = points[3 - i]
        moving = points[i]
      } else if initial.contains(origin) {
        return CGRect(x: min(1 - initial.width, max(0, initial.minX + delta.x)),
                      y: min(1 - initial.height, max(0, initial.minY + delta.y)),
                      width: initial.width, height: initial.height)
      }
    }
    let x = min(1, max(0, moving.x + delta.x))
    let y = min(1, max(0, moving.y + delta.y))
    return CGRect(x: min(anchor.x, x), y: min(anchor.y, y),
                  width: abs(x - anchor.x), height: abs(y - anchor.y)).intersection(page)
  }
}

private struct CropOverlay: View {
  @Binding var selection: CGRect
  @GestureState private var live: CGRect?

  var body: some View {
    GeometryReader { geo in
      let size = geo.size
      let rect = (live ?? selection).applying(CGAffineTransform(scaleX: size.width, y: size.height))
      ZStack(alignment: .topLeading) {
        Color.clear
        if !rect.isEmpty {
          Path { path in
            path.addRect(CGRect(origin: .zero, size: size))
            path.addRect(rect)
          }.fill(.black.opacity(0.36), style: FillStyle(eoFill: true))
          Rectangle().strokeBorder(.blue, lineWidth: 2)
            .frame(width: rect.width, height: rect.height)
            .offset(x: rect.minX, y: rect.minY)
          ForEach(Array(CropDrag.corners(rect).enumerated()), id: \.offset) { _, corner in
            Circle().fill(.blue).overlay(Circle().strokeBorder(.white, lineWidth: 2))
              .frame(width: 14, height: 14)
              .offset(x: corner.x - 7, y: corner.y - 7)
          }
        }
      }
      .contentShape(Rectangle())
      .accessibilityElement().accessibilityLabel("Page crop")
      .accessibilityValue(rect.isEmpty ? "No selection" : "\(Int(rect.width)) by \(Int(rect.height)) points")
      .gesture(DragGesture(minimumDistance: 2)
        .updating($live) { event, current, _ in
          current = CropDrag.selection(from: selection, start: event.startLocation, end: event.location, size: size)
        }
        .onEnded { event in
          selection = CropDrag.selection(from: selection, start: event.startLocation, end: event.location, size: size)
        })
    }
  }
}

struct ImageExcerpt: View {
  let source: CropSource
  let view: NotebookPDFView
  let save: (Data, CGRect, String) throws -> Void
  @State private var recognitionCrop: Data?
  @Environment(\.dismiss) private var dismiss
  @State private var preview: UIImage?
  @State private var selection = CGRect.zero
  @State private var error: String?

  static func cropped(_ image: CGImage, unitRect: CGRect) throws -> Data {
    let bounds = CGRect(x: 0, y: 0, width: image.width, height: image.height)
    let pixels = unitRect.applying(CGAffineTransform(scaleX: bounds.width, y: bounds.height))
      .integral.intersection(bounds)
    guard pixels.width >= 4, pixels.height >= 4, let crop = image.cropping(to: pixels),
      let data = UIImage(cgImage: crop).pngData()
    else {
      throw DatabaseError.open("Draw a larger rectangle on the page.")
    }
    return data
  }

  private var controls: some View {
    VStack(spacing: 8) {
      Text(selection.isEmpty ? "Drag to select an area." : "Drag inside to move or adjust a corner.")
        .font(.footnote).foregroundStyle(.secondary).multilineTextAlignment(.center)
      HStack {
        Button { selection = CropDrag.page } label: {
          Text("Select whole page").frame(minHeight: 44).contentShape(Rectangle())
        }
        Spacer()
        Button { selection = .zero } label: {
          Text("Clear").frame(minWidth: 44, minHeight: 44).contentShape(Rectangle())
        }.disabled(selection.isEmpty)
      }
      Button("Recognize text", systemImage: "text.viewfinder") {
        guard let image = preview?.cgImage else { return }
        do {
          error = nil
          recognitionCrop = try Self.cropped(image, unitRect: selection)
        } catch { self.error = error.localizedDescription }
      }
      .buttonStyle(.borderedProminent).controlSize(.large)
      .disabled(selection.isEmpty || preview?.cgImage == nil)
      if let error { Text(error).foregroundStyle(.red) }
    }
    .fixedSize(horizontal: false, vertical: true)
  }

  var body: some View {
    NavigationStack {
      GeometryReader { proxy in
        let beside = proxy.size.height < 400 && proxy.size.width >= 480
        let layout = beside ? AnyLayout(HStackLayout(spacing: 32)) : AnyLayout(VStackLayout(spacing: 12))
        layout {
          if let preview {
            Image(uiImage: preview).resizable().scaledToFit()
              .overlay { CropOverlay(selection: $selection) }
              .shadow(color: .black.opacity(0.12), radius: 4, y: 1)
          } else if error == nil {
            ProgressView()
          }
          controls.frame(maxWidth: beside ? min(300, proxy.size.width * 0.46) : 360)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
      }.padding().navigationTitle(MarginNotePDFTool.crop.tooltipTitle).navigationBarTitleDisplayMode(.inline)
        .toolbar {
          ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
          ToolbarItem(placement: .confirmationAction) {
            Button("Save") {
              guard let image = preview?.cgImage else { return }
              do {
                try save(Self.cropped(image, unitRect: selection), selection, "")
                dismiss()
              } catch { self.error = error.localizedDescription }
            }.disabled(selection.isEmpty || preview?.cgImage == nil)
          }
        }
        .navigationDestination(isPresented: Binding(
          get: { recognitionCrop != nil }, set: { if !$0 { recognitionCrop = nil } }
        )) {
          if let data = recognitionCrop {
            ImageTextReview(source: .crop(data), existing: "", savingImage: true) { text in
              try save(data, selection, text)
              dismiss()
            }
          }
        }
        .task {
          guard preview == nil else { return }
          do {
            guard let page = PDFCaptureRegion(page: source.page, selection: CropDrag.page, in: view),
                  let image = try UIImage(data: page.rendered(in: view, density: 3))
            else { throw DatabaseError.open("Could not preview the page.") }
            preview = image
          } catch { self.error = error.localizedDescription }
        }
    }
  }
}

private struct LinkedReader: View {
  let destination: LinkedDestination
  let db: Database
  let showMap: Bool
  var body: some View {
    Reader(topic: destination.topic, db: db, initialCard: destination.cardID, openingLink: showMap)
  }
}

// A backing layer follows the pane during rotation and divider moves.
// The surrounding button owns all interaction, including the letterbox.
private struct NotebookVideo: UIViewRepresentable {
  let player: AVPlayer

  // The standard pressed state briefly dims the entire picture.
  struct PictureStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View { configuration.label }
  }

  final class Surface: UIView {
    override class var layerClass: AnyClass { AVPlayerLayer.self }
    var video: AVPlayerLayer { layer as! AVPlayerLayer }
  }

  func makeUIView(context: Context) -> Surface {
    let view = Surface()
    view.backgroundColor = .black
    view.video.videoGravity = .resizeAspect
    view.isUserInteractionEnabled = false
    return view
  }

  func updateUIView(_ view: Surface, context: Context) {
    if view.video.player !== player { view.video.player = player }
  }

  static func dismantleUIView(_ view: Surface, coordinator: ()) {
    view.video.player = nil
  }
}

private struct ExpandedVideo: View {
  let player: AVPlayer
  let close: () -> Void

  var body: some View {
    VStack(spacing: 0) {
      HStack {
        Button(action: close) {
          Text("Done").frame(minWidth: 44, minHeight: 44).contentShape(Rectangle())
        }
        .keyboardShortcut(.cancelAction)
        .accessibilityIdentifier("media.closeVideo")
        Spacer()
      }.padding(.horizontal, 12)
      VideoPlayer(player: player)
    }
    .background(Color.black.ignoresSafeArea())
    .environment(\.colorScheme, .dark)
    .accessibilityAddTraits(.isModal)
    .accessibilityAction(.escape, close)
  }
}

private struct MediaReaderPlayback: View {
  let player: AVPlayer
  let book: Document
  let url: URL
  let storage: URL
  let lecture: LectureSession
  let expanded: Bool
  let duration: Double
  let cards: [NoteCard]
  let selected: UUID?
  @Binding var mark: Double?
  let save: (MediaExcerpt) -> Void
  let cancelPassageStart: () -> Void
  let select: (UUID) -> Void

  @State private var time: Double = 0
  @State private var playing = false
  @State private var rate: Float = 1
  @State private var observer: Any?
  @State private var scrubbing = false

  var body: some View {
    LectureSurface(session: lecture, player: player, url: url, storage: storage, hash: book.md5,
                   time: time, duration: duration, playing: playing, seek: seek, toggle: toggle, excerpt: save) {
      if book.documentType == "audio" {
        MediaAudioArtwork(title: book.title, time: time, duration: duration)
          .background(Color.black).contentShape(Rectangle()).onTapGesture(perform: toggle)
      } else if expanded {
        Color.black
      } else {
        Button(action: toggle) {
          NotebookVideo(player: player)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .contentShape(Rectangle())
        }
        .buttonStyle(NotebookVideo.PictureStyle())
        .accessibilityLabel(playing ? "Pause video" : "Play video")
        .accessibilityIdentifier("media.video")
      }
    } timeline: {
      MediaTimeline(url: url, isVideo: book.documentType != "audio", cards: cards, selectedCardID: selected,
                    currentTime: time, duration: duration, isPlaying: playing, playbackRate: rate,
                    loop: lecture.loop, markInTime: $mark, seek: seek, togglePlayPause: toggle, setRate: { speed in
                      player.defaultRate = speed
                      if player.rate != 0 { player.rate = speed }
                    }, save: save, select: select, scrubbingChanged: { active in
                      guard active != scrubbing else { return }
                      scrubbing = active
                      if active { player.pause() }
                    })
    }
    .onAppear {
      time = player.currentTime().seconds.finiteTime ?? 0
      guard observer == nil else { return }
      observer = player.addPeriodicTimeObserver(forInterval: CMTime(seconds: 0.1, preferredTimescale: 600),
                                                queue: .main) { _ in
        // A queued tick from before the last seek must not rewind the clock.
        if !scrubbing, let seconds = player.currentTime().seconds.finiteTime { time = seconds }
      }
    }
    .onReceive(player.publisher(for: \.rate).receive(on: DispatchQueue.main)) { playing = $0 != 0 }
    .onReceive(player.publisher(for: \.defaultRate).receive(on: DispatchQueue.main)) { rate = $0 }
    .onDisappear {
      if let observer { player.removeTimeObserver(observer) }
      observer = nil
    }
  }

  private func seek(_ seconds: Double) {
    lecture.willSeek(to: seconds)
    cancelPassageStart()
    player.currentItem?.forwardPlaybackEndTime = .invalid
    time = seconds
    player.seek(to: CMTime(seconds: seconds, preferredTimescale: 600), toleranceBefore: .zero, toleranceAfter: .zero)
  }

  private func toggle() {
    cancelPassageStart()
    player.currentItem?.forwardPlaybackEndTime = .invalid
    if player.rate != 0 {
      player.pause()
    } else {
      if duration > 0 && time >= duration - 0.05 { seek(0) }
      player.play()
    }
  }
}

private struct DraggableCardEditorOverlay<Content: View>: View {
  let onDismiss: () -> Void
  let content: Content
  @State private var committedOffset: CGSize = .zero
  @GestureState private var dragDelta: CGSize = .zero

  init(onDismiss: @escaping () -> Void, @ViewBuilder content: () -> Content) {
    self.onDismiss = onDismiss
    self.content = content()
  }

  var body: some View {
    GeometryReader { proxy in
      let available = proxy.size
      let cardWidth = min(560, max(320, available.width - 40))
      let cardHeight = min(680, max(360, available.height - 56))
      let baseX = (available.width - cardWidth) / 2
      let baseY = (available.height - cardHeight) / 2
      let minX = -cardWidth + 120
      let maxX = available.width - 120
      let minY: CGFloat = 8
      let maxY = available.height - 64
      let clampedX = min(max(minX, baseX + committedOffset.width + dragDelta.width), maxX)
      let clampedY = min(max(minY, baseY + committedOffset.height + dragDelta.height), maxY)

      let moveGesture = DragGesture(minimumDistance: 0, coordinateSpace: .global)
        .updating($dragDelta) { value, state, _ in
          state = value.translation
        }
        .onEnded { value in
          let finalX = min(max(minX, baseX + committedOffset.width + value.translation.width), maxX)
          let finalY = min(max(minY, baseY + committedOffset.height + value.translation.height), maxY)
          committedOffset = CGSize(width: finalX - baseX, height: finalY - baseY)
        }

      ZStack(alignment: .topLeading) {
        Color.black.opacity(0.14)
          .ignoresSafeArea()
          .allowsHitTesting(false)

        VStack(spacing: 0) {
          // Dedicated drag handle bar for moving the floating Edit Card window.
          // Uses `.global` coordinate space so offsetting this container never
          // feeds back into `DragGesture.translation` (which caused flickering).
          HStack {
            Spacer()
            Capsule()
              .fill(Color.secondary.opacity(0.45))
              .frame(width: 52, height: 5)
            Spacer()
          }
          .frame(height: 32)
          .background(MarginNoteTheme.control)
          .contentShape(Rectangle())
          .accessibilityLabel("Drag to move Edit Card")
          .highPriorityGesture(moveGesture)

          content
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .overlay(alignment: .top) {
              // Extend the draggable region across the navigation bar's center
              // ("Edit Card" title area) while keeping Cancel/Back and Save clear.
              HStack(spacing: 0) {
                Color.clear.frame(width: 112).allowsHitTesting(false)
                Color.clear
                  .frame(maxWidth: .infinity, maxHeight: .infinity)
                  .contentShape(Rectangle())
                  .highPriorityGesture(moveGesture)
                Color.clear.frame(width: 96).allowsHitTesting(false)
              }
              .frame(height: 54)
              .accessibilityHidden(true)
            }
        }
        .frame(width: cardWidth, height: cardHeight)
        .background(Color(uiColor: .systemBackground))
        .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
        .overlay(
          RoundedRectangle(cornerRadius: 14, style: .continuous)
            .stroke(Color.primary.opacity(0.14), lineWidth: 1)
        )
        .shadow(color: .black.opacity(0.24), radius: 18, y: 8)
        .offset(x: clampedX, y: clampedY)
        .transaction { $0.animation = nil }
      }
      .frame(width: available.width, height: available.height, alignment: .topLeading)
    }
  }
}

private struct AppleDictionaryTerm: Identifiable {
  let id = UUID()
  let term: String
}

private struct AppleDictionarySheet: UIViewControllerRepresentable {
  let term: String

  func makeUIViewController(context: Context) -> UIReferenceLibraryViewController {
    UIReferenceLibraryViewController(term: term)
  }

  func updateUIViewController(_ uiViewController: UIReferenceLibraryViewController, context: Context) {}
}
