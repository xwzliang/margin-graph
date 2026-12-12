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

/// Owns only the action strip. The rest of the viewport passes hits to PDFKit.
@MainActor final class PDFSelectionBar: UIView {
  private let pdf: PDFView
  private let strip = UIScrollView()
  private let arrow = CAShapeLayer()
  private let tint = CAShapeLayer()
  private let endpoints = CAShapeLayer()
  private weak var documentScroll: UIScrollView?
  private var observations: [NSKeyValueObservation] = []
  private var buttons: UIView?
  private var hasSelectedCard = false
  private var canEmphasize = false
  private var saved: SavedPDFHighlight?
  private var showingSaved = false
  private var savedAction: ((SavedPDFHighlight, PDFSelectionCommand) -> Void)?
  private var size = CGSize.zero
  private var pageBounds: [(PDFPage, CGRect)] = []
  private var perform: ((PDFSelectionCommand) -> Void)?
  private var covers: (([HighlightRect]) -> Bool)?
  private var selectionLines: [HighlightRect] = []
  private let handles: HighlightHandles
  private var passage: HighlightPassage?
  private var draggedLines: [HighlightRect] { (pdf as? NotebookPDFView)?.draggedLines ?? [] }

  // PDFKit can publish a programmatic selection without painting it on
  // iOS. Keep this tint tied to the passage, separate from Find's markers.
  func setDragSelection(_ selection: PDFSelection) {
    guard let reader = pdf as? NotebookPDFView, let document = pdf.document,
          selection.pages.allSatisfy({ $0.document === document }) else { return }
    let lines = PDFHighlightResolver.lineRects(from: selection, document: document)
    guard !lines.isEmpty else { return }
    reader.setCurrentSelection(selection, animate: false)
    reader.draggedLines = lines
    refreshSelection(force: false)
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
    strip.backgroundColor = UIColor(white: 0.17, alpha: 0.96)
    strip.layer.cornerRadius = 7
    strip.indicatorStyle = .white
    strip.showsVerticalScrollIndicator = false
    strip.accessibilityIdentifier = "PDF selection actions"
    arrow.fillColor = strip.backgroundColor?.cgColor
    layer.addSublayer(arrow)
    addSubview(strip)
    NotificationCenter.default.addObserver(self, selector: #selector(selectionChanged),
                                           name: .PDFViewSelectionChanged, object: pdf)
    NotificationCenter.default.addObserver(self, selector: #selector(selectionChanged),
                                           name: .PDFViewDocumentChanged, object: pdf)
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError() }

  func configure(hasSelectedCard: Bool, covers: (([HighlightRect]) -> Bool)?, perform: ((PDFSelectionCommand) -> Void)?,
                 passage: HighlightPassage? = nil,
                 saved: SavedPDFHighlight? = nil, savedAction: ((SavedPDFHighlight, PDFSelectionCommand) -> Void)? = nil) {
    let changed = self.hasSelectedCard != hasSelectedCard || self.saved != saved || (self.perform == nil) != (perform == nil)
    let targetChanged = self.saved?.card.id != saved?.card.id || self.saved?.segment != saved?.segment
    self.perform = perform
    self.passage = passage
    self.covers = covers
    self.saved = saved
    self.savedAction = savedAction
    self.hasSelectedCard = hasSelectedCard
    if changed { refreshSelection(force: true, resetScroll: targetChanged) }
    else {
      updateHandles()
      if !pageBounds.isEmpty { updateButtons(force: false) }
    }
  }

  private func updateHandles() {
    // A native long press owns its own handles. Neither it nor a Find
    // result should leave a saved card's endpoints active underneath.
    if perform == nil { handles.update(nil) }
    else if selectionLines.isEmpty { handles.update(passage.map(HighlightHandles.Target.saved)) }
    else if selectionLines == draggedLines { handles.update(.draft(selectionLines)) }
    else { handles.update(nil) }
  }

  @objc private func selectionChanged() { refreshSelection(force: false) }

  private func refreshSelection(force: Bool, resetScroll: Bool = false) {
    let wasSaved = showingSaved
    pageBounds = []
    selectionLines = []
    if perform != nil, let document = pdf.document, let selection = pdf.readableSelection(pdf.currentSelection) {
      pageBounds = selection.pages.compactMap { page in
        guard page.document === document else { return nil }
        let rect = selection.bounds(for: page)
        return rect.isEmpty || rect.isInfinite || rect.isNull ? nil : (page, rect)
      }
      if !pageBounds.isEmpty {
        selectionLines = PDFHighlightResolver.lineRects(from: selection, document: document)
      }
    }
    if perform != nil && draggedLines != selectionLines { (pdf as? NotebookPDFView)?.draggedLines = [] }
    updateHandles()
    showingSaved = selectionLines.isEmpty && saved != nil && savedAction != nil
    if showingSaved, let saved, let document = pdf.document {
      let lines = saved.emphasis != nil || saved.card.highlightPicHash == nil ? saved.lines : PDFHighlightResolver.expandBlockRectsIfNeeded(saved.lines, in: document)
      pageBounds = lines.compactMap { line in document.page(at: line.page).map { ($0, line.bounds) } }
    }
    guard !pageBounds.isEmpty else {
      pageBounds = []
      isHidden = true
      observations = []
      documentScroll = nil
      return
    }
    // The action view has stable identity while the selection moves or the reader redraws.
    strip.accessibilityIdentifier = showingSaved
      ? (saved?.emphasis == nil ? "Saved PDF highlight actions" : "PDF emphasis actions")
      : "PDF selection actions"
    updateButtons(force: force || wasSaved != showingSaved)
    if resetScroll || !showingSaved || !wasSaved { strip.contentOffset = .zero }
    setNeedsLayout()
    isHidden = false
  }

  private func updateButtons(force: Bool) {
    let emphasis = showingSaved || covers?(selectionLines) == true
    guard force || buttons == nil || canEmphasize != emphasis else { return }
    canEmphasize = emphasis
    buttons?.removeFromSuperview()
    let view = UIHostingConfiguration {
      if showingSaved, let saved, let mark = saved.emphasis {
        PDFEmphasisCommands(phrase: mark.phrase, research: { [weak self] in self?.savedAction?(saved, .research) },
                            delete: { [weak self] in self?.savedAction?(saved, .delete) })
      } else {
        PDFSelectionCommands(hasTarget: hasSelectedCard || emphasis, canEmphasize: emphasis,
          selectedColor: showingSaved ? saved?.card.colorIndex : nil, hasText: !showingSaved || saved?.text.isEmpty == false,
          deleteLabel: saved?.deleteLabel ?? "Delete Note") { [weak self] action in
          guard let self else { return }
          if showingSaved, let saved { savedAction?(saved, action) }
          else { perform?(action) }
        }
      }
    }.margins(.all, 0).makeContentView()
    size = view.systemLayoutSizeFitting(UIView.layoutFittingCompressedSize)
    view.frame = CGRect(origin: CGPoint(x: 6, y: 0), size: size)
    buttons = view
    strip.addSubview(view)
    strip.contentSize = CGSize(width: size.width + 12, height: size.height)
    setNeedsLayout()
  }

  override func layoutSubviews() {
    super.layoutSubviews()
    guard !pageBounds.isEmpty else { return }
    if let scroll = pdf.documentView?.enclosingScroll, documentScroll !== scroll {
      documentScroll = scroll
      observations = [scroll.observe(\.contentOffset) { [weak self] _, _ in
        MainActor.assumeIsolated { self?.setNeedsLayout() }
      }, scroll.observe(\.zoomScale) { [weak self] _, _ in
        MainActor.assumeIsolated { self?.setNeedsLayout() }
      }]
    }
    drawPassage(showingSaved ? saved?.emphasis : nil)
    let visible = pageBounds.compactMap { page, rect -> CGRect? in
      guard page.document === pdf.document else { return nil }
      let part = convert(pdf.convert(rect, from: page), from: pdf).intersection(bounds)
      return part.isEmpty ? nil : part
    }
    // Prefer below the last visible portion, away from the native text menu
    // and selection knobs. Flip above the first portion near the bottom.
    guard let first = visible.first, let last = visible.last,
          let placement = Self.placement(in: bounds, first: first, last: last, size: strip.contentSize,
                                         underline: showingSaved && saved?.emphasis != nil) else {
      strip.isHidden = true
      arrow.isHidden = true
      return
    }
    strip.frame = placement.frame
    strip.isHidden = false
    guard let edge = placement.edge else { arrow.isHidden = true; return }
    let below = edge == strip.frame.minY
    let anchor = below ? last.midX : first.midX
    let tip = min(max(strip.frame.minX + 10, anchor), strip.frame.maxX - 10)
    let triangle = UIBezierPath()
    triangle.move(to: CGPoint(x: tip - 7, y: edge))
    triangle.addLine(to: CGPoint(x: tip, y: edge + (below ? -7 : 7)))
    triangle.addLine(to: CGPoint(x: tip + 7, y: edge))
    triangle.close()
    CATransaction.begin()
    CATransaction.setDisableActions(true)
    arrow.path = triangle.cgPath
    arrow.isHidden = false
    CATransaction.commit()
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

  static func placement(in bounds: CGRect, first: CGRect, last: CGRect,
                        size: CGSize, underline: Bool = false) -> (frame: CGRect, edge: CGFloat?)? {
    let safe = bounds.insetBy(dx: 4, dy: 4)
    let width = min(safe.width, size.width)
    let height = size.height
    guard width >= 44, height > 0, height <= safe.height else { return nil }
    let gap: CGFloat = underline ? 8 : 23
    let below = last.maxY + gap
    let above = first.minY - gap - height
    let anchor: CGFloat, y: CGFloat, edge: CGFloat?
    if underline && above >= safe.minY {
      anchor = first.midX; y = above; edge = y + height
    } else if below + height <= safe.maxY {
      anchor = last.midX; y = below; edge = y
    } else if above >= safe.minY {
      anchor = first.midX; y = above; edge = y + height
    } else {
      // A selection can span every visible page. Dock inside the viewport
      // so all actions remain reachable, even with both endpoints offscreen.
      anchor = safe.midX; y = safe.maxY - height; edge = nil
    }
    let x = min(max(safe.minX, anchor - width / 2), safe.maxX - width)
    return (CGRect(x: x, y: y, width: width, height: height), edge)
  }

  override func hitTest(_ point: CGPoint, with event: UIEvent?) -> UIView? {
    guard !isHidden, alpha > 0, !strip.isHidden, strip.frame.contains(point) else { return nil }
    return strip.hitTest(convert(point, to: strip), with: event)
  }
}
