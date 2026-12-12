import PDFKit
import UIKit

/// A rectangle is anchored to the page where the gesture began, even if a
/// neighboring page is visible. Persist the PDF coordinates, not screen pixels.
struct PDFCaptureRegion {
  let page: PDFPage
  let bounds: CGRect

  init?(page: PDFPage, from start: CGPoint, to end: CGPoint) {
    let box = page.bounds(for: .cropBox)
    guard box.contains(start) else { return nil }
    let rect = CGRect(x: min(start.x, end.x), y: min(start.y, end.y),
                      width: abs(start.x - end.x), height: abs(start.y - end.y)).intersection(box)
    guard rect.width > 2, rect.height > 2 else { return nil }
    self.page = page
    bounds = rect
  }

  @MainActor func excerpt(in view: NotebookPDFView, book: Document, topic: UUID,
                          library: Library) throws -> NoteCard {
    guard let document = view.document, page.document === document else {
      throw DatabaseError.open("The document changed. Draw the rectangle again.")
    }
    let displayed = view.convert(bounds, from: page)
    guard !displayed.isEmpty else { throw DatabaseError.open("Could not capture the PDF region.") }
    // Render only the selected region at two pixels per PDF point. Cap the
    // output bitmap for poster-size pages, independently of device density.
    let scale = min(2 / max(view.scaleFactor, 0.001), 3072 / max(displayed.width, displayed.height))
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
    format.opaque = true
    let data = UIGraphicsImageRenderer(size: size, format: format).pngData { renderer in
      let context = renderer.cgContext
      UIColor.white.setFill()
      renderer.fill(CGRect(origin: .zero, size: size))
      context.concatenate(transform)
      context.clip(to: bounds)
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
    let text = view.readableSelection(page.selection(for: bounds)).map(PDFHighlightResolver.normalizeExcerptParagraphs) ?? ""
    let index = document.index(for: page)
    let rect = HighlightRect(page: index, x: bounds.minX, y: bounds.minY, width: bounds.width, height: bounds.height)
    return NoteCard(topicId: topic, bookMD5: book.md5, title: text.isEmpty ? "Image · Page " + String(index + 1) : "",
      highlightText: text, startPage: index, endPage: index, startPos: bounds.origin,
      endPos: CGPoint(x: bounds.maxX, y: bounds.maxY), highlightPicHash: try library.saveImage(data), highlightRects: [rect])
  }
}

@MainActor final class PDFRectangleOverlay: UIView, UIGestureRecognizerDelegate {
  private weak var pdf: PDFView?
  private var start: (page: PDFPage, point: CGPoint)?
  private let marquee = CAShapeLayer()
  private lazy var pan: UIPanGestureRecognizer = {
    let pan = UIPanGestureRecognizer(target: self, action: #selector(drag(_:)))
    pan.maximumNumberOfTouches = 1
    pan.delegate = self
    return pan
  }()
  var save: ((PDFCaptureRegion) -> Void)? {
    didSet {
      guard (save == nil) != (oldValue == nil) else { return }
      if save != nil {
        pdf?.addGestureRecognizer(pan)
        isHidden = false
      } else {
        pan.view?.removeGestureRecognizer(pan)
        isHidden = true
        clear()
      }
    }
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
    layer.addSublayer(marquee)
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError() }

  private func clear() { start = nil; marquee.path = nil }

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
    let point = pan.location(in: pdf)
    if pan.state == .began {
      let delta = pan.translation(in: pdf)
      let origin = CGPoint(x: point.x - delta.x, y: point.y - delta.y)
      guard let page = pdf.page(for: origin, nearest: false) else { return }
      start = (page, pdf.convert(origin, to: page))
    }
    guard let start, start.page.document === pdf.document,
          pan.state == .began || pan.state == .changed || pan.state == .ended else { clear(); return }
    let region = PDFCaptureRegion(page: start.page, from: start.point, to: pdf.convert(point, to: start.page))
    if pan.state == .ended {
      clear()
      if let region { save?(region) }
    } else {
      marquee.path = region.map { UIBezierPath(rect: convert(pdf.convert($0.bounds, from: $0.page), from: pdf)).cgPath }
    }
  }
}
