import PDFKit
import SwiftUI
import UIKit

/// Tracks the actual initial touch point before UIPanGestureRecognizer consumes
/// its ~10pt movement hysteresis, so short vertical handle drags (e.g. pulling
/// the end knob down one line onto a short final line) are never lost.
private final class KnobPanGestureRecognizer: UIPanGestureRecognizer {
  var initialLocation = CGPoint.zero

  override func touchesBegan(_ touches: Set<UITouch>, with event: UIEvent) {
    if let touch = touches.first, let view {
      initialLocation = touch.location(in: view.superview ?? view)
    }
    super.touchesBegan(touches, with: event)
  }
}

/// One independently editable PDF passage. Imported endpoint-only cards
/// acquire rectangles in memory when opened and persisted geometry on edit.
struct HighlightPassage: Identifiable, Equatable {
  let card: NoteCard
  let id: UUID
  let lines: [HighlightRect]

  /// A capture starts with a crop box. After a drag it has ordinary text
  /// lines. Only offer a destructive text edit if PDFKit can reproduce the
  /// stored wording, including the reader's printed page number filter.
  @MainActor static func imageTextLines(for card: NoteCard, anchors: [HighlightRect],
                                        in view: NotebookPDFView, book: Document) -> [HighlightRect]? {
    guard let pdf = view.document, !card.highlightText.isEmpty, card.excerptSegments.isEmpty,
          card.videoStartTime == nil, card.videoEndTime == nil, card.mediaType == "pdf",
          !anchors.contains(where: { $0.lassoPoints != nil }) else { return nil }
    let range: PDFSelection?
    if card.highlightRects.isEmpty, card.startPos != nil || card.endPos != nil {
      guard book.documentType == "pdf", book.md5 == card.bookMD5 else { return nil }
      range = PDFHighlightResolver.selectionFromEndpoints(for: card, in: pdf)
    } else if anchors.count == 1, let first = anchors.first {
      range = pdf.page(at: first.page)?.selection(for: first.bounds)
    } else if let first = anchors.first, let last = anchors.last {
      range = PDFHighlightResolver.selection(in: pdf, startPage: first.page, startPoint: first.handlePoint(start: true),
                                             endPage: last.page, endPoint: last.handlePoint(start: false))
    } else { return nil }
    guard let selection = view.readableSelection(range),
          PDFHighlightResolver.normalizeExcerptParagraphs(selection) == card.highlightText else { return nil }
    // A whole-page OCR card is a page link. Even a perfect transcription
    // must not intercept taps across every line of the page.
    if card.highlightRects.isEmpty, card.startPos == nil, let page = selection.pages.first,
       selection.string?.trimmingCharacters(in: .whitespacesAndNewlines)
        == page.string?.trimmingCharacters(in: .whitespacesAndNewlines) { return nil }
    let lines = PDFHighlightResolver.lineRects(from: selection, document: pdf)
    return lines.isEmpty ? nil : PDFHighlightResolver.sortInReadingOrder(lines)
  }

  static func passages(for card: NoteCard, in pdf: PDFDocument, resolvedTextLines: [HighlightRect]? = nil) -> [Self] {
    guard card.videoStartTime == nil, card.mediaType != "video" else { return [] }
    if !(card.highlightPicHash ?? "").isEmpty {
      guard let resolvedTextLines, !resolvedTextLines.isEmpty else { return [] }
      return [Self(card: card, id: card.id, lines: resolvedTextLines)]
    }
    let parts = card.excerptSegments
    if parts.count < 2 {
      let lines = PDFHighlightResolver.sortInReadingOrder(resolvedTextLines ?? card.lines(in: pdf))
      return lines.isEmpty ? [] : [Self(card: card, id: parts.first?.id ?? card.id, lines: lines)]
    }
    return parts.compactMap { part in
      let lines = part.rects.filter {
        (0..<pdf.pageCount).contains($0.page) && $0.width > 0 && $0.height > 0
          && $0.x.isFinite && $0.y.isFinite && ($0.x + $0.width).isFinite && ($0.y + $0.height).isFinite
      }
      return lines.isEmpty ? nil : Self(card: card, id: part.id, lines: PDFHighlightResolver.sortInReadingOrder(lines))
    }
  }

  var text: String { card.excerptSegments.first { $0.id == id }?.text ?? card.highlightText }

  func edit(selection: PDFSelection, in pdf: PDFDocument) -> HighlightResize? {
    let rects = PDFHighlightResolver.lineRects(from: selection, document: pdf)
    let text = PDFHighlightResolver.normalizeExcerptParagraphs(selection)
    guard let first = rects.first, let last = rects.last, !text.isEmpty, rects != lines else { return nil }
    var result = card
    if result.excerptSegments.isEmpty {
      result.highlightText = text
      result.highlightRects = rects
      result.startPage = first.page
      result.endPage = last.page
    } else {
      var parts = card.excerptSegments
      guard let index = parts.firstIndex(where: { $0.id == id }) else { return nil }
      parts[index].rects = rects
      parts[index].text = text
      result.setPassages(parts)
    }
    if result.excerptSegments.count <= 1 {
      result.startPos = first.handlePoint(start: true)
      result.endPos = last.handlePoint(start: false)
    }
    let remaining = result.lines(in: pdf)
    let passages = result.effectiveSegments.map(\.text)
    result.emphasisList.removeAll { phrase in
      !ExcerptSegment.rangesOfPhrase(phrase, in: self.text).isEmpty
        && !passages.contains { !ExcerptSegment.rangesOfPhrase(phrase, in: $0).isEmpty }
    }
    if !result.emphasisRects.isEmpty {
      // A shortened multiline phrase can leave a whole line inside the new
      // bounds. Keep that line only if a surviving phrase still owns it.
      lazy var original = EmphasisPassage(anchors: lines, pdf: pdf)
      lazy var updated = EmphasisPassage(anchors: remaining, pdf: pdf)
      let oldMarks = card.emphasisList.flatMap { original.lines(for: $0) }
      let newMarks = oldMarks.isEmpty ? [] : result.emphasisList.flatMap { updated.lines(for: $0) }
      result.emphasisRects.removeAll { mark in
        if mark.fits(in: lines) && !mark.fits(in: remaining) { return true }
        return oldMarks.contains { $0.matchesMark(mark) } && !newMarks.contains { $0.matchesMark(mark) }
      }
    }
    return HighlightResize(before: card, after: result)
  }
}

struct HighlightResize {
  let before: NoteCard
  let after: NoteCard

  func apply(in db: Database, forward: Bool) throws {
    try db.transaction(immediate: true) { try applyInTransaction(in: db, forward: forward) }
  }

  func applyInTransaction(in db: Database, forward: Bool) throws {
    guard var current = try db.getCard(id: before.id) else {
      throw DatabaseError.open("This highlight is no longer in the notebook.")
    }
    try replacePassage(in: &current, forward: forward)
    current.updatedAt = Date()
    try db.updateCard(current)
  }

  func replacePassage(in current: inout NoteCard, forward: Bool) throws {
    let expected = forward ? before : after
    let replacement = forward ? after : before
    guard current.id == expected.id, current.topicId == expected.topicId,
          current.bookMD5 == expected.bookMD5, current.highlightPicHash == expected.highlightPicHash,
          current.mediaType == expected.mediaType, current.videoStartTime == expected.videoStartTime,
          current.highlightText == expected.highlightText, current.highlightRects == expected.highlightRects,
          current.startPage == expected.startPage, current.endPage == expected.endPage,
          current.startPos == expected.startPos, current.endPos == expected.endPos,
          current.excerptSegments == expected.excerptSegments,
          PassageMarks(current) == PassageMarks(expected) else {
      throw DatabaseError.open("This highlight changed. Select it again to adjust its boundaries.")
    }
    current.bookMD5 = replacement.bookMD5
    current.highlightText = replacement.highlightText
    current.highlightRects = replacement.highlightRects
    current.startPage = replacement.startPage
    current.endPage = replacement.endPage
    current.startPos = replacement.startPos
    current.endPos = replacement.endPos
    current.excerptSegments = replacement.excerptSegments
    current.emphasisList = replacement.emphasisList
    current.emphasisRects = replacement.emphasisRects
  }
}

/// A viewport overlay receives touches only on its two knobs. The PDF view
/// continues to own scrolling, zoom, word selection and annotation taps.
@MainActor final class HighlightHandles: UIView {
  private let pdf: PDFView
  private weak var document: PDFDocument?
  enum Target: Equatable {
    case draft([HighlightRect])
    case saved(HighlightPassage)

    var lines: [HighlightRect] {
      switch self {
      case .draft(let lines): return lines
      case .saved(let passage): return passage.lines
      }
    }
  }
  private(set) var target: Target?
  var hasPreview: Bool { preview.path != nil }
  var previewFillColor: CGColor? { preview.fillColor }
  var hiddenAnnotationCount: Int { hiddenAnnotations.count }
  weak var selectionBar: PDFSelectionBar?
  var save: ((HighlightResize) -> Void)?
  private final class Knob: UIView {
    override class var layerClass: AnyClass { CAShapeLayer.self }
  }
  private let start = Knob()
  private let end = Knob()
  private let footerMasks = CAShapeLayer()
  private let preview = CAShapeLayer()
  private let targetBrackets = CAShapeLayer()
  private var targetBracketLines: [HighlightRect] = []
  private weak var scroll: UIScrollView?
  private var observations: [NSKeyValueObservation] = []
  private var moving: UIView?
  private var offset = CGPoint.zero
  private var verticalDotGrabOffset: CGFloat = 0
  private var startFinger = CGPoint.zero
  private var startBase = CGPoint.zero
  private var engagedVertical = false
  private var finger = CGPoint.zero
  private var displayLink: CADisplayLink?
  private var lastPoint: CGPoint?
  private var lastDragSelection: PDFSelection?
  private var hiddenAnnotations: [(page: PDFPage, annotation: PDFAnnotation)] = []

  init(pdf: PDFView) {
    self.pdf = pdf
    super.init(frame: .zero)
    clipsToBounds = true
    footerMasks.actions = ["path": NSNull()]
    footerMasks.fillColor = MarginNoteTheme.documentPaperUIColor.cgColor
    layer.addSublayer(footerMasks)
    preview.actions = ["path": NSNull()]
    preview.fillColor = UIColor(MarginNoteTheme.pdfDraftColor).cgColor
    layer.addSublayer(preview)
    targetBrackets.actions = ["path": NSNull()]
    targetBrackets.fillColor = UIColor(MarginNoteTheme.cursorBlue).cgColor
    layer.addSublayer(targetBrackets)
    for knob in [start, end] {
      knob.isExclusiveTouch = true
      knob.bounds.size = CGSize(width: 44, height: 44)
      (knob.layer as? CAShapeLayer)?.fillColor = UIColor(MarginNoteTheme.cursorBlue).cgColor
      knob.isAccessibilityElement = true
      knob.accessibilityHint = "Drag to change the passage."
      knob.isHidden = true
      addSubview(knob)
      knob.addGestureRecognizer(KnobPanGestureRecognizer(target: self, action: #selector(pan(_:))))
    }
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError() }

  func update(_ next: Target?) {
    if document !== pdf.document || next != target {
      finish()
      document = pdf.document
      target = next
      if case .draft = next {
        start.accessibilityLabel = "Start of selection"
        end.accessibilityLabel = "End of selection"
      } else {
        start.accessibilityLabel = "Start of highlight"
        end.accessibilityLabel = "End of highlight"
      }
    }
    let tracking = next != nil || !targetBracketLines.isEmpty || (pdf as? NotebookPDFView)?.hidesPageNumbers == true
    if tracking, let inner = pdf.documentView?.enclosingScroll, scroll !== inner {
      scroll = inner
      observations = [inner.observe(\.contentOffset) { [weak self] _, _ in
                        MainActor.assumeIsolated { self?.setNeedsLayout() }
                       },
                      inner.observe(\.zoomScale) { [weak self] _, _ in
                        MainActor.assumeIsolated { self?.setNeedsLayout() }
                       }]
    } else if !tracking {
      observations.removeAll()
      scroll = nil
    }
    setNeedsLayout()
  }

  override func didMoveToWindow() {
    super.didMoveToWindow()
    if window == nil { finish() }
  }

  override func hitTest(_ point: CGPoint, with event: UIEvent?) -> UIView? {
    guard bounds.contains(point) else { return nil }
    return [start, end].filter { !$0.isHidden && $0.frame.contains(point) }.min {
      hypot($0.center.x-point.x, $0.center.y-point.y) < hypot($1.center.x-point.x, $1.center.y-point.y)
    }
  }

  private func anchor(_ line: HighlightRect, first: Bool) -> CGPoint? {
    guard let page = document?.page(at: line.page) else { return nil }
    return convert(pdf.convert(line.handlePoint(start: first), from: page), from: pdf)
  }

  // Use the painted endpoint for the toolbar arrow. The 44-point hit
  // target can be shifted inward when the knob is near a pane edge.
  func knobGeometry(first: Bool) -> (center: CGPoint, height: CGFloat, width: CGFloat, radius: CGFloat)? {
    guard document === pdf.document, let line = first ? target?.lines.first : target?.lines.last,
          let base = anchor(line, first: first) else { return nil }
    let dimensions = PDFHighlightResolver.handleDimensions(for: line.height)
    let height = dimensions.stemHeight * pdf.scaleFactor
    let point: CGPoint
    if moving === (first ? start : end) {
      let dotY = (engagedVertical || abs(finger.y - startFinger.y) >= 4.0)
        ? finger.y - verticalDotGrabOffset
        : startBase.y + (first ? -1 : 1) * height / 2
      point = CGPoint(x: finger.x - offset.x, y: dotY)
    } else {
      point = CGPoint(x: base.x, y: base.y + (first ? -1 : 1) * height / 2)
    }
    return (point, height, dimensions.stemWidth, dimensions.knobRadius)
  }

  func setTargetBrackets(_ lines: [HighlightRect]?) {
    let next = lines ?? []
    guard next != targetBracketLines else { return }
    targetBracketLines = next
    if !next.isEmpty, let inner = pdf.documentView?.enclosingScroll, scroll !== inner {
      scroll = inner
      observations = [inner.observe(\.contentOffset) { [weak self] _, _ in
                        MainActor.assumeIsolated { self?.setNeedsLayout() }
                       },
                      inner.observe(\.zoomScale) { [weak self] _, _ in
                        MainActor.assumeIsolated { self?.setNeedsLayout() }
                       }]
    }
    setNeedsLayout()
  }

  override func layoutSubviews() {
    super.layoutSubviews()
    if !targetBracketLines.isEmpty, let doc = pdf.document,
       let first = targetBracketLines.first, let last = targetBracketLines.last,
       let firstPage = doc.page(at: first.page), let lastPage = doc.page(at: last.page) {
      let fRect = convert(pdf.convert(first.bounds, from: firstPage), from: pdf)
      let lRect = convert(pdf.convert(last.bounds, from: lastPage), from: pdf)
      let t: CGFloat = 2.0
      let arm: CGFloat = 8.0
      let path = CGMutablePath()
      // Opening bracket (top-left of first line)
      path.addRect(CGRect(x: fRect.minX - t, y: fRect.minY - t, width: arm, height: t))
      path.addRect(CGRect(x: fRect.minX - t, y: fRect.minY - t, width: t, height: arm))
      // Closing bracket (bottom-right of last line)
      path.addRect(CGRect(x: lRect.maxX - arm + t, y: lRect.maxY, width: arm, height: t))
      path.addRect(CGRect(x: lRect.maxX, y: lRect.maxY - arm + t, width: t, height: arm))
      targetBrackets.path = path
    } else {
      targetBrackets.path = nil
    }
    if let reader = pdf as? NotebookPDFView, reader.hidesPageNumbers {
      let path = CGMutablePath()
      for page in reader.visiblePages {
        let crop = page.bounds(for: reader.displayBox)
        for footer in reader.pageNumbers.footers(on: page) {
          let box = footer.bounds.insetBy(dx: -1, dy: -1).intersection(crop)
          path.addRect(convert(reader.convert(box, from: page), from: reader))
        }
      }
      footerMasks.path = path
    } else { footerMasks.path = nil }
    for knob in [start, end] {
      let first = knob === start
      guard let (point, height, width, radius) = knobGeometry(first: first) else { knob.isHidden = true; continue }
      knob.isHidden = knob !== moving && !bounds.contains(point)
      knob.center = CGPoint(x: min(max(22, point.x), max(22, bounds.width - 22)),
                            y: min(max(22, point.y), max(22, bounds.height - 22)))
      // The hit target stays inside the viewport. Draw at the real PDF edge
      // even when the target must shift inward to remain reachable.
      let x = point.x - knob.frame.minX, y = point.y - knob.frame.minY
      let path = CGMutablePath()
      path.addEllipse(in: CGRect(x: x - radius, y: y - radius, width: 2 * radius, height: 2 * radius))
      path.addRect(CGRect(x: x - width / 2, y: first ? y : y - height, width: width, height: height))
      (knob.layer as? CAShapeLayer)?.path = path
    }
  }

  @objc private func pan(_ recognizer: UIPanGestureRecognizer) {
    guard let knob = recognizer.view, let target, let doc = document, pdf.document === doc else { finish(); return }
    finger = recognizer.location(in: self)
    switch recognizer.state {
    case .began:
      let first = knob === start
      guard let line = first ? target.lines.first : target.lines.last,
            let base = anchor(line, first: first),
            let dotCenter = knobGeometry(first: first)?.center else { return }
      // Use the true touch-down location captured before UIPanGestureRecognizer's
      // hysteresis threshold rather than `translation(in:)` (which is ~0 at `.began`).
      let initialFinger = (recognizer as? KnobPanGestureRecognizer)?.initialLocation ?? finger
      startFinger = initialFinger
      startBase = base
      engagedVertical = abs(finger.y - initialFinger.y) >= 4.0
      offset = CGPoint(x: initialFinger.x - base.x, y: initialFinger.y - base.y)
      verticalDotGrabOffset = initialFinger.y - dotCenter.y
      moving = knob
      beginPreview(for: target, in: doc)
      selectionBar?.setAdjustingSelection(true)
      let link = CADisplayLink(target: self, selector: #selector(tick))
      link.preferredFramesPerSecond = 30
      link.add(to: .main, forMode: .common)
      displayLink = link
    case .changed:
      updatePreview()
      setNeedsLayout()
    case .ended:
      guard moving === knob else { return }
      let result = selection(at: finger, snap: true)
      if case .draft = target, let result {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        finish()
        selectionBar?.setDragSelection(result)
        CATransaction.commit()
        return
      }
      finish()
      if case .saved(let passage) = target, let result, let edit = passage.edit(selection: result, in: doc) {
        save?(edit)
      }
    case .cancelled, .failed: finish()
    default: break
    }
  }

  @objc private func tick() {
    if let scroll {
      let inset = scroll.adjustedContentInset
      let limit = max(-inset.top, scroll.contentSize.height - scroll.bounds.height + inset.bottom)
      let edge: CGFloat = 32
      let below = max(0, finger.y - (bounds.height - edge))
      let above = max(0, edge - finger.y)
      let speed = min(14, max(-14, (below - above) / 2))
      if speed != 0 {
        var position = scroll.contentOffset
        position.y = min(limit, max(-inset.top, position.y + speed))
        if position != scroll.contentOffset { scroll.setContentOffset(position, animated: false); lastPoint = nil }
      }
    }
    updatePreview()
  }

  func beginPreview(for target: Target, in doc: PDFDocument) {
    // Take over the highlight with a single preview layer in the matching color
    // so shrinking or expanding never double-blends or shows draft blue over saved colors.
    switch target {
    case .draft(let lines):
      preview.fillColor = UIColor(MarginNoteTheme.pdfDraftColor).cgColor
      setPreviewPath(for: lines, in: doc)
    case .saved(let passage):
      preview.fillColor = MarginNoteTheme.pdfHighlightOverlayUIColor(
        for: palette(passage.card.colorIndex), alpha: 0.65
      ).cgColor
      setPreviewPath(for: passage.lines, in: doc)
      hideAnnotations(for: passage, in: doc)
    }
  }

  private func hideAnnotations(for passage: HighlightPassage, in doc: PDFDocument) {
    restoreHiddenAnnotations()
    let key = "MarginGraph-" + passage.card.id.uuidString
    for pageIndex in Set(passage.lines.map(\.page)) {
      guard let page = doc.page(at: pageIndex) else { continue }
      let targetRects = passage.lines.filter { $0.page == pageIndex }.map(\.bounds)
      let matches = page.annotations.filter { annotation in
        guard annotation.contents == key else { return false }
        let b = annotation.bounds
        return targetRects.contains { r in
          abs(b.minX - r.minX) < 2 && abs(b.minY - r.minY) < 2
            && abs(b.width - r.width) < 4 && abs(b.height - r.height) < 4
        }
      }
      for annotation in matches {
        page.removeAnnotation(annotation)
        hiddenAnnotations.append((page, annotation))
      }
    }
  }

  private func restoreHiddenAnnotations() {
    guard !hiddenAnnotations.isEmpty else { return }
    for (page, annotation) in hiddenAnnotations {
      page.addAnnotation(annotation)
    }
    hiddenAnnotations.removeAll()
  }

  private func setPreviewPath(for lines: [HighlightRect], in doc: PDFDocument) {
    let path = CGMutablePath()
    let visible = Set(pdf.visiblePages)
    for line in lines {
      guard let page = doc.page(at: line.page), visible.contains(page) else { continue }
      path.addRect(convert(pdf.convert(line.bounds, from: page), from: pdf))
    }
    CATransaction.begin()
    CATransaction.setDisableActions(true)
    preview.path = path
    CATransaction.commit()
  }

  private func updatePreview() {
    let point = CGPoint(x: finger.x-offset.x, y: finger.y-offset.y)
    guard point != lastPoint else { return }
    lastPoint = point
    guard let selection = selection(at: finger, snap: false) else { preview.path = nil; return }
    let path = UIBezierPath()
    let visible = Set(pdf.visiblePages)
    for line in selection.selectionsByLine() {
      guard let page = line.pages.first, visible.contains(page) else { continue }
      path.append(UIBezierPath(rect: convert(pdf.convert(line.bounds(for: page), from: page), from: pdf)))
    }
    CATransaction.begin()
    CATransaction.setDisableActions(true)
    preview.path = path.cgPath
    CATransaction.commit()
    setNeedsLayout()
  }

  private func dragTargetPoint(for touch: CGPoint) -> CGPoint {
    if engagedVertical || abs(touch.y - startFinger.y) >= 4.0 {
      engagedVertical = true
      return CGPoint(x: touch.x - offset.x, y: touch.y - verticalDotGrabOffset)
    }
    return CGPoint(x: touch.x - offset.x, y: startBase.y)
  }

  private func selection(at touch: CGPoint, snap: Bool) -> PDFSelection? {
    guard let doc = document, pdf.document === doc, let moving, let target else { return nil }
    let first = moving === start
    let point = pdf.convert(dragTargetPoint(for: touch), from: self)
    guard let fixed = first ? target.lines.last : target.lines.first,
          let fixedPage = doc.page(at: fixed.page) else { return nil }
    let reader = pdf as? NotebookPDFView
    guard let page = reader?.selectionTargetPage(for: point, startingOn: fixedPage)
            ?? pdf.page(for: point, nearest: true) else { return lastDragSelection }
    let rawPos = pdf.convert(point, to: page)
    let pos = reader?.clampedTextPoint(on: page, at: rawPos) ?? rawPos
    let a = first ? page : fixedPage, b = first ? fixedPage : page
    let from = first ? pos : fixed.handlePoint(start: true)
    let to = first ? fixed.handlePoint(start: false) : pos
    let result: PDFSelection?
    if snap {
      let snapped = pdf.readableSelection(PDFHighlightResolver.selection(in: doc, startPage: doc.index(for: a), startPoint: from,
                                            endPage: doc.index(for: b), endPoint: to))
      result = snapped.flatMap {
        first ? $0 : (pdf.readableSelection(PDFHighlightResolver.includingTrailingSentencePunctuation($0)) ?? $0)
      }
    } else {
      result = pdf.readableSelection(doc.selection(from: a, at: from, to: b, at: to))
    }
    if let result, let text = result.string, !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
      lastDragSelection = result
      return result
    }
    return lastDragSelection
  }

  func endPreviewForTesting() { finish() }

  private func finish() {
    displayLink?.invalidate()
    displayLink = nil
    restoreHiddenAnnotations()
    if moving != nil { selectionBar?.setAdjustingSelection(false) }
    moving = nil
    engagedVertical = false
    verticalDotGrabOffset = 0
    startFinger = .zero
    startBase = .zero
    lastPoint = nil
    lastDragSelection = nil
    CATransaction.begin()
    CATransaction.setDisableActions(true)
    preview.path = nil
    CATransaction.commit()
    setNeedsLayout()
  }
}

extension UIView {
  var enclosingScroll: UIScrollView? {
    var parent = superview
    while let view = parent {
      if let scroll = view as? UIScrollView { return scroll }
      parent = view.superview
    }
    return nil
  }
}
