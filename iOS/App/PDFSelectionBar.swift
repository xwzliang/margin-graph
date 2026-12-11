import PDFKit
import SwiftUI

/// Owns only the action strip. The rest of the viewport passes hits to PDFKit.
@MainActor final class PDFSelectionBar: UIView {
  private let pdf: PDFView
  private let strip = UIScrollView()
  private let arrow = CAShapeLayer()
  private weak var documentScroll: UIScrollView?
  private var observations: [NSKeyValueObservation] = []
  private var buttons: UIView?
  private var hasSelectedCard = false
  private var canEmphasize = false
  private var size = CGSize.zero
  private var pageBounds: [(PDFPage, CGRect)] = []
  private var perform: ((PDFSelectionCommand) -> Void)?
  private var covers: (([HighlightRect]) -> Bool)?
  private var selectionLines: [HighlightRect] = []

  init(pdf: PDFView) {
    self.pdf = pdf
    super.init(frame: .zero)
    isHidden = true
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

  func configure(hasSelectedCard: Bool, covers: (([HighlightRect]) -> Bool)?, perform: ((PDFSelectionCommand) -> Void)?) {
    let activating = self.perform == nil && perform != nil
    self.perform = perform
    self.covers = covers
    let changed = self.hasSelectedCard != hasSelectedCard
    self.hasSelectedCard = hasSelectedCard
    if activating || perform == nil { selectionChanged() }
    else if changed || !pageBounds.isEmpty { updateButtons(force: changed) }
  }

  @objc private func selectionChanged() {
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
    guard !selectionLines.isEmpty else {
      pageBounds = []
      isHidden = true
      observations = []
      documentScroll = nil
      return
    }
    // The action view has stable identity while the selection moves or the reader redraws.
    updateButtons(force: false)
    strip.contentOffset = .zero
    setNeedsLayout()
    isHidden = false
  }

  private func updateButtons(force: Bool) {
    let emphasis = covers?(selectionLines) == true
    guard force || buttons == nil || canEmphasize != emphasis else { return }
    canEmphasize = emphasis
    buttons?.removeFromSuperview()
    let view = UIHostingConfiguration {
      PDFSelectionCommands(hasTarget: hasSelectedCard || emphasis, canEmphasize: emphasis) { [weak self] action in
        self?.perform?(action)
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
    let visible = pageBounds.compactMap { page, rect -> CGRect? in
      guard page.document === pdf.document else { return nil }
      let part = convert(pdf.convert(rect, from: page), from: pdf).intersection(bounds)
      return part.isEmpty ? nil : part
    }
    // Prefer below the last visible portion, away from the native text menu
    // and selection knobs. Flip above the first portion near the bottom.
    guard let first = visible.first, let last = visible.last,
          let placement = Self.placement(in: bounds, first: first, last: last, size: strip.contentSize) else {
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

  static func placement(in bounds: CGRect, first: CGRect, last: CGRect,
                        size: CGSize) -> (frame: CGRect, edge: CGFloat?)? {
    let safe = bounds.insetBy(dx: 4, dy: 4)
    let width = min(safe.width, size.width)
    let height = size.height
    guard width >= 44, height > 0, height <= safe.height else { return nil }
    let below = last.maxY + 23
    let above = first.minY - 23 - height
    let anchor: CGFloat, y: CGFloat, edge: CGFloat?
    if below + height <= safe.maxY {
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
    guard !isHidden, !strip.isHidden, strip.frame.contains(point) else { return nil }
    return strip.hitTest(convert(point, to: strip), with: event)
  }
}
