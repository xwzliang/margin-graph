import PDFKit
import UIKit
import UIKit.UIGestureRecognizerSubclass

/// A capture is anchored to the page where the gesture began, even if a
/// neighboring page is visible. Persist the PDF coordinates, not screen pixels.
struct PDFCaptureRegion {
  let page: PDFPage
  let bounds: CGRect
  let lasso: [CGPoint]?

  init?(page: PDFPage, from start: CGPoint, to end: CGPoint) {
    let box = page.bounds(for: .cropBox)
    guard box.contains(start) else { return nil }
    let rect = CGRect(x: min(start.x, end.x), y: min(start.y, end.y),
                      width: abs(start.x - end.x), height: abs(start.y - end.y)).intersection(box)
    guard rect.width > 2, rect.height > 2 else { return nil }
    self.page = page
    bounds = rect
    lasso = nil
  }

  init?(page: PDFPage, lasso points: [CGPoint]) {
    let box = page.bounds(for: .cropBox)
    guard (3...4096).contains(points.count), let first = points.first, box.contains(first),
          points.allSatisfy({ $0.x.isFinite && $0.y.isFinite }) else { return nil }
    let clipped = points.map { CGPoint(x: min(box.maxX, max(box.minX, $0.x)),
                                       y: min(box.maxY, max(box.minY, $0.y))) }
    var twiceArea: CGFloat = 0
    var perimeter: CGFloat = 0
    var previous = clipped[clipped.count - 1]
    for point in clipped {
      twiceArea += previous.x * point.y - previous.y * point.x
      perimeter += hypot(point.x - previous.x, point.y - previous.y)
      previous = point
    }
    // A straight drag can have a large bounding rectangle but no interior.
    guard abs(twiceArea) > max(8, perimeter) else { return nil }
    let path = CGMutablePath()
    path.addLines(between: clipped)
    self.page = page
    bounds = path.boundingBoxOfPath
    lasso = clipped
  }

  /// PDFKit selects a rectangle. Keep only runs whose glyph centers are
  /// inside the loop, including disjoint runs on the same line.
  private func excerptText(_ selection: PDFSelection?, path: CGPath?) -> String {
    guard let selection else { return "" }
    guard let path else { return PDFHighlightResolver.normalizeExcerptParagraphs(selection) }
    var lines: [String] = []
    for line in selection.selectionsByLine() {
      var runs: [String] = []
      for index in 0..<line.numberOfTextRanges(on: page) {
        let range = line.range(at: index, on: page)
        guard range.location != NSNotFound, NSMaxRange(range) <= page.numberOfCharacters else { continue }
        var start: Int?
        for i in range.location...NSMaxRange(range) {
          if i < NSMaxRange(range) {
            let glyph = page.characterBounds(at: i)
            if path.contains(CGPoint(x: glyph.midX, y: glyph.midY), using: .evenOdd) {
              if start == nil { start = i }
              continue
            }
          }
          if let from = start, let part = page.selection(for: NSRange(location: from, length: i - from))?.string {
            runs.append(part)
          }
          start = nil
        }
      }
      if !runs.isEmpty { lines.append(runs.joined(separator: " ")) }
    }
    return PDFHighlightResolver.normalizeExcerptParagraphs(lines.joined(separator: "\n"))
  }

  /// The editor keeps a unit rectangle in the upright preview. Use the
  /// reader's transform for rotation, crop offsets and PDF's bottom origin.
  @MainActor init?(page: PDFPage, selection: CGRect, in view: PDFView) {
    guard page.document != nil, page.document === view.document,
          selection.width > 0, selection.height > 0,
          CGRect(x: 0, y: 0, width: 1, height: 1).contains(selection) else { return nil }
    let box = page.bounds(for: .cropBox)
    let frame = view.convert(box, from: page)
    let rect = CGRect(x: frame.minX + selection.minX * frame.width,
                      y: frame.minY + selection.minY * frame.height,
                      width: selection.width * frame.width, height: selection.height * frame.height)
    let local = view.convert(rect, to: page).intersection(box)
    guard local.width > 2, local.height > 2 else { return nil }
    self.page = page
    bounds = local
    lasso = nil
  }

  private func anchor(_ index: Int) -> HighlightRect {
    var rect = HighlightRect(page: index, x: bounds.minX, y: bounds.minY, width: bounds.width, height: bounds.height)
    rect.lassoPoints = lasso
    return rect
  }

  @MainActor func rendered(in view: NotebookPDFView, density: CGFloat = 2) throws -> Data {
    guard let document = view.document, page.document === document else {
      throw DatabaseError.open("The document changed. Select the area again.")
    }
    let path = anchor(document.index(for: page)).lassoPath
    let displayed = view.convert(bounds, from: page)
    guard !displayed.isEmpty else { throw DatabaseError.open("Could not capture the PDF region.") }
    // Render only the selected region at the requested pixel density. Cap the
    // output bitmap for poster-size pages, independently of device density.
    let scale = min(density / max(view.scaleFactor, 0.001), 3072 / max(displayed.width, displayed.height))
    let size = CGSize(width: max(1, ceil(displayed.width * scale)), height: max(1, ceil(displayed.height * scale)))
    func pixel(_ point: CGPoint) -> CGPoint {
      let p = view.convert(point, from: page)
      return CGPoint(x: (p.x - displayed.minX) * scale, y: (p.y - displayed.minY) * scale)
    }
    let origin = pixel(.zero), x = pixel(CGPoint(x: 1, y: 0)), y = pixel(CGPoint(x: 0, y: 1))
    let transform = CGAffineTransform(a: x.x - origin.x, b: x.y - origin.y,
      c: y.x - origin.x, d: y.y - origin.y, tx: origin.x, ty: origin.y)
    let format = UIGraphicsImageRendererFormat()
    format.scale = 1
    format.opaque = path == nil
    return UIGraphicsImageRenderer(size: size, format: format).pngData { renderer in
      let context = renderer.cgContext
      if path == nil {
        context.setFillColor(UIColor.white.cgColor)
        context.fill(CGRect(origin: .zero, size: size))
      }
      context.concatenate(transform)
      context.clip(to: bounds)
      if let path {
        context.addPath(path)
        context.clip(using: .evenOdd)
        context.setFillColor(UIColor.white.cgColor)
        context.fill(bounds)
      }
      context.saveGState()
      // PDFKit applies the crop box and rotation when drawing the page,
      // including its annotations. The viewport transform already includes both.
      context.concatenate(page.transform(for: .cropBox).inverted())
      page.draw(with: .cropBox, to: context)
      context.restoreGState()
      if view.hidesPageNumbers {
        context.setFillColor(UIColor.white.cgColor)
        for footer in view.pageNumbers.footers(on: page) {
          context.fill(footer.bounds.insetBy(dx: -1, dy: -1))
        }
      }
    }
  }

  @MainActor func excerpt(in view: NotebookPDFView, book: Document, topic: UUID, library: Library,
                          reviewed: (image: Data, text: String)? = nil) throws -> NoteCard {
    guard let document = view.document, page.document === document else {
      throw DatabaseError.open("The document changed. Select the area again.")
    }
    let index = document.index(for: page)
    let rect = anchor(index)
    let data = try reviewed?.image ?? rendered(in: view)
    let text = reviewed?.text ?? excerptText(view.readableSelection(page.selection(for: bounds)), path: rect.lassoPath)
    let title = reviewed != nil || text.isEmpty ? "Image · Page " + String(index + 1) : ""
    // A whole-page scan links to its page without making every tap a card hit.
    let whole = reviewed != nil && bounds.insetBy(dx: -0.01, dy: -0.01).contains(page.bounds(for: .cropBox))
    return NoteCard(topicId: topic, bookMD5: book.md5, title: title,
      highlightText: text, startPage: index, endPage: index, startPos: whole ? nil : bounds.origin,
      endPos: whole ? nil : CGPoint(x: bounds.maxX, y: bounds.maxY),
      highlightPicHash: try library.saveImage(data), highlightRects: whole ? [] : [rect])
  }
}

// Handle corners and strokes as one input stream. Waiting on PDFKit's
// double-tap recognizer can swallow the next corner. Stay possible until
// lift-off so a second finger can still hand the gesture to PDFKit.
private final class LassoInput: UIGestureRecognizer, UIGestureRecognizerDelegate {
  weak var overlay: PDFCaptureOverlay?
  private weak var active: UITouch?
  private var origin = CGPoint.zero
  private var tracing = false

  init(_ overlay: PDFCaptureOverlay) {
    self.overlay = overlay
    super.init(target: nil, action: nil)
    delegate = self
  }

  func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer,
                         shouldBeRequiredToFailBy other: UIGestureRecognizer) -> Bool {
    guard let view else { return false }
    return other.view?.isDescendant(of: view) == true
  }

  override func touchesBegan(_ touches: Set<UITouch>, with event: UIEvent) {
    guard active == nil, touches.count == 1, let touch = touches.first else {
      state = .failed
      return
    }
    active = touch
    origin = touch.location(in: view)
  }

  override func touchesMoved(_ touches: Set<UITouch>, with event: UIEvent) {
    guard let active, touches.contains(active) else { return }
    for touch in event.coalescedTouches(for: active) ?? [active] {
      let point = touch.location(in: view)
      let delta = CGPoint(x: point.x - origin.x, y: point.y - origin.y)
      guard tracing || hypot(delta.x, delta.y) >= 5 else { continue }
      overlay?.drag(tracing ? .changed : .began, at: point, translation: delta)
      tracing = true
    }
  }

  override func touchesEnded(_ touches: Set<UITouch>, with event: UIEvent) {
    guard let active, touches.contains(active) else { state = .failed; return }
    if tracing {
      overlay?.drag(.ended, at: active.location(in: view), translation: .zero)
    } else {
      overlay?.tapVertex(origin)
    }
    state = .recognized
  }

  override func touchesCancelled(_ touches: Set<UITouch>, with event: UIEvent) { state = .failed }

  override func reset() {
    super.reset()
    if tracing { overlay?.clear() }
    active = nil
    tracing = false
  }
}

@MainActor final class PDFCaptureOverlay: UIView, UIGestureRecognizerDelegate {
  private weak var pdf: PDFView?
  private var start: (page: PDFPage, point: CGPoint)?
  private let marquee = CAShapeLayer()
  private let originDot = CAShapeLayer()
  private var vertices: [CGPoint] = []
  private var trace = CGMutablePath()
  var isLasso = false {
    didSet {
      guard oldValue != isLasso else { return }
      clear()
      updateInput()
      accessibilityLabel = isLasso ? "Page lasso" : "Page crop"
      accessibilityHint = isLasso
        ? "Trace an area, or tap corners and tap the first point to finish."
        : "Drag to excerpt. Use two fingers to scroll or zoom."
      marquee.strokeColor = (isLasso ? UIColor.systemBlue : .systemYellow).cgColor
    }
  }
  private lazy var lassoInput = LassoInput(self)
  private lazy var pan: UIPanGestureRecognizer = {
    let pan = UIPanGestureRecognizer(target: self, action: #selector(drag(_:)))
    pan.maximumNumberOfTouches = 1
    pan.delegate = self
    return pan
  }()
  var save: ((PDFCaptureRegion) -> Void)? {
    didSet {
      guard (save == nil) != (oldValue == nil) else { return }
      updateInput()
      isHidden = save == nil
      if isHidden { clear() }
    }
  }

  private func updateInput() {
    pan.view?.removeGestureRecognizer(pan)
    lassoInput.view?.removeGestureRecognizer(lassoInput)
    if save != nil { pdf?.addGestureRecognizer(isLasso ? lassoInput : pan) }
  }

  init(pdf: PDFView) {
    self.pdf = pdf
    super.init(frame: .zero)
    isHidden = true
    // Paint above PDFKit without intercepting its taps, two-finger
    // scrolls or pinches. The single-finger drag lives on the PDF itself.
    isUserInteractionEnabled = false
    clipsToBounds = true
    isAccessibilityElement = true
    accessibilityLabel = "Page crop"
    accessibilityHint = "Drag to excerpt. Use two fingers to scroll or zoom."
    marquee.actions = ["path": NSNull()]
    marquee.fillColor = UIColor.systemYellow.withAlphaComponent(0.15).cgColor
    marquee.strokeColor = UIColor.systemYellow.cgColor
    marquee.lineWidth = 2
    marquee.fillRule = .evenOdd
    layer.addSublayer(marquee)
    originDot.actions = ["path": NSNull()]
    originDot.fillColor = UIColor.systemBlue.cgColor
    originDot.strokeColor = UIColor.white.cgColor
    originDot.lineWidth = 1.5
    layer.addSublayer(originDot)
    NotificationCenter.default.addObserver(self, selector: #selector(zoomed(_:)),
      name: .PDFViewScaleChanged, object: pdf)
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError() }

  @objc private func zoomed(_ notification: Notification) { clear() }

  func clear() {
    guard start != nil else { return }
    start = nil
    accessibilityValue = nil
    vertices.removeAll()
    trace = CGMutablePath()
    marquee.path = nil
    originDot.path = nil
  }

  private func begin(at origin: CGPoint, in pdf: PDFView) {
    clear()
    guard let page = pdf.page(for: origin, nearest: false) else { return }
    let point = pdf.convert(origin, to: page)
    start = (page, point)
    if isLasso {
      vertices = [point]
      accessibilityValue = "1 point"
      let local = convert(origin, from: pdf)
      trace.move(to: local)
      originDot.path = CGPath(ellipseIn: CGRect(x: local.x - 6, y: local.y - 6, width: 12, height: 12), transform: nil)
    }
  }

  private func append(_ point: CGPoint, in pdf: PDFView) {
    guard let start, let last = vertices.last else { return }
    let page = start.page
    let box = page.bounds(for: .cropBox)
    let raw = pdf.convert(point, to: page)
    let next = CGPoint(x: min(box.maxX, max(box.minX, raw.x)), y: min(box.maxY, max(box.minY, raw.y)))
    guard hypot(next.x - last.x, next.y - last.y) * pdf.scaleFactor >= 1 else { return }
    if vertices.count == 4096 {
      vertices = stride(from: 0, to: vertices.count, by: 2).map { vertices[$0] }
      trace = CGMutablePath()
      trace.addLines(between: vertices.map { convert(pdf.convert($0, from: page), from: pdf) })
    }
    vertices.append(next)
    trace.addLine(to: convert(pdf.convert(next, from: page), from: pdf))
    marquee.path = trace.copy()
  }

  private func finishLasso(on page: PDFPage) {
    let region = PDFCaptureRegion(page: page, lasso: vertices)
    clear()
    if let region { save?(region) }
  }

  func tapVertex(_ point: CGPoint) {
    guard isLasso, let pdf, save != nil else { return }
    guard let start, start.page.document === pdf.document else { begin(at: point, in: pdf); return }
    let first = pdf.convert(start.point, from: start.page)
    if hypot(point.x - first.x, point.y - first.y) <= 16 {
      finishLasso(on: start.page)
    } else {
      append(point, in: pdf)
      accessibilityValue = "\(vertices.count) points"
    }
  }

  func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer,
                         shouldBeRequiredToFailBy other: UIGestureRecognizer) -> Bool {
    other === pdf?.documentView?.enclosingScroll?.panGestureRecognizer
  }

  override func didMoveToWindow() {
    super.didMoveToWindow()
    if window == nil { clear() }
  }

  override var bounds: CGRect { didSet { if bounds.size != oldValue.size { clear() } } }

  @objc private func drag(_ pan: UIPanGestureRecognizer) {
    guard let pdf, pan.numberOfTouches <= 1 else { clear(); return }
    drag(pan.state, at: pan.location(in: pdf), translation: pan.translation(in: pdf))
  }

  func drag(_ state: UIGestureRecognizer.State, at point: CGPoint, translation delta: CGPoint) {
    guard let pdf, save != nil else { clear(); return }
    if state == .began {
      let origin = CGPoint(x: point.x - delta.x, y: point.y - delta.y)
      begin(at: origin, in: pdf)
    }
    guard let start, start.page.document === pdf.document,
          state == .began || state == .changed || state == .ended else { clear(); return }
    if isLasso {
      append(point, in: pdf)
      if state == .ended { finishLasso(on: start.page) }
      return
    }
    let region = PDFCaptureRegion(page: start.page, from: start.point, to: pdf.convert(point, to: start.page))
    if state == .ended {
      clear()
      if let region { save?(region) }
    } else {
      marquee.path = region.map { UIBezierPath(rect: convert(pdf.convert($0.bounds, from: $0.page), from: pdf)).cgPath }
    }
  }
}
