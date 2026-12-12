import PDFKit
import simd
import SwiftUI
import UIKit.UIGestureRecognizerSubclass

/// A value snapshot can be replayed on a clean PDF without copying any
/// temporary notebook highlights from the reader's live document.
struct PDFTextBox: Equatable, Sendable {
  let id: UUID
  let text: String
  let color: InkColor
  let size: CGFloat
  let bounds: CGRect
  static let sizes: [CGFloat] = [12, 16, 22, 30]
  private static let prefix = "MarginGraph Text "

  static func identifier(_ mark: PDFAnnotation) -> UUID? {
    guard mark.type == "FreeText", let name = mark.userName, name.hasPrefix(prefix) else { return nil }
    return UUID(uuidString: String(name.dropFirst(prefix.count)))
  }

  static func read(_ mark: PDFAnnotation) -> Self? {
    guard let id = identifier(mark), let text = mark.contents else { return nil }
    // PDFKit converts the default appearance to another color space even
    // before writing. Recover the closest swatch for our own annotations.
    func rgb(_ color: UIColor?) -> SIMD3<Double> {
      var r: CGFloat = 0, g: CGFloat = 0, b: CGFloat = 0, a: CGFloat = 0
      guard color?.getRed(&r, green: &g, blue: &b, alpha: &a) == true else { return .zero }
      return SIMD3(Double(r), Double(g), Double(b))
    }
    let actual = rgb(mark.fontColor)
    let color = InkColor.allCases.min {
      simd_distance_squared(actual, rgb($0.value)) < simd_distance_squared(actual, rgb($1.value))
    } ?? .black
    return Self(id: id, text: text, color: color, size: mark.font?.pointSize ?? 16, bounds: mark.bounds)
  }

  private static func font(_ size: CGFloat) -> UIFont {
    UIFont(name: "Helvetica", size: size) ?? UIFont.systemFont(ofSize: size)
  }

  static func make(id: UUID, text: String, color: InkColor, size: CGFloat,
                   center: CGPoint, page: CGRect) throws -> Self {
    let value = text.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !value.isEmpty, sizes.contains(size), page.width > 16, page.height > 16,
          center.x.isFinite, center.y.isFinite else {
      throw DatabaseError.open("Enter text and choose a size that fits this page.")
    }
    let width = min(320, page.width)
    let measured = (value as NSString).boundingRect(
      with: CGSize(width: width - 12, height: CGFloat.greatestFiniteMagnitude),
      options: [.usesLineFragmentOrigin, .usesFontLeading], attributes: [.font: font(size)], context: nil)
    let height = ceil(measured.height) + 10
    guard height <= page.height else {
      throw DatabaseError.open("The text is too tall for this page. Shorten it or use a smaller size.")
    }
    let bounds = CGRect(x: 0, y: 0, width: min(width, max(44, ceil(measured.width) + 12)), height: height)
    return Self(id: id, text: value, color: color, size: size, bounds: bounds).placed(at: center, in: page)
  }

  func placed(at center: CGPoint, in page: CGRect) -> Self {
    let x = min(page.maxX - bounds.width, max(page.minX, center.x - bounds.width / 2))
    let y = min(page.maxY - bounds.height, max(page.minY, center.y - bounds.height / 2))
    return Self(id: id, text: text, color: color, size: size,
                bounds: CGRect(origin: CGPoint(x: x, y: y), size: bounds.size))
  }

  func annotation() -> PDFAnnotation {
    let mark = PDFAnnotation(bounds: bounds, forType: .freeText, withProperties: nil)
    mark.userName = Self.prefix + id.uuidString
    mark.font = Self.font(size)
    mark.fontColor = color.value
    mark.color = .clear
    let border = PDFBorder()
    border.lineWidth = 0
    mark.border = border
    mark.alignment = .left
    mark.contents = text
    return mark
  }
}

struct PDFBoxDraft: Identifiable {
  let id = UUID()
  let page: Int
  let center: CGPoint
  let original: PDFTextBox?
}

struct PDFBoxEditor: View {
  let session: InkSession
  let draft: PDFBoxDraft
  @Environment(\.dismiss) private var dismiss
  @FocusState private var focused: Bool
  @State private var text: String
  @State private var color: InkColor
  @State private var size: CGFloat
  @State private var error: String?

  init(session: InkSession, draft: PDFBoxDraft) {
    self.session = session
    self.draft = draft
    _text = State(initialValue: draft.original?.text ?? "")
    _color = State(initialValue: draft.original?.color ?? session.textColor)
    _size = State(initialValue: draft.original?.size ?? session.textSize)
  }

  var body: some View {
    NavigationStack {
      Form {
        Section {
          TextField("Text on the page", text: $text, axis: .vertical)
            .lineLimit(3...8).focused($focused).accessibilityIdentifier("pdf-box-text")
          Picker("Font size", selection: $size) {
            ForEach(PDFTextBox.sizes, id: \.self) { n in Text("\(Int(n)) pt").tag(n) }
          }.pickerStyle(.segmented)
          HStack(spacing: 0) {
            ForEach(InkColor.allCases, id: \.self) { choice in
              Button { color = choice } label: {
                Circle().fill(Color(uiColor: choice.value))
                  .frame(width: 26, height: 26)
                  .overlay(Circle().strokeBorder(.gray.opacity(0.5)))
                  .overlay {
                    if color == choice {
                      Image(systemName: "checkmark").font(.caption.bold())
                        .foregroundStyle(choice == .yellow ? .black : .white)
                    }
                  }
                  .frame(minWidth: 44, maxWidth: .infinity, minHeight: 44)
                  .contentShape(Rectangle())
              }.buttonStyle(.plain)
                .accessibilityLabel(choice.rawValue.capitalized)
                .accessibilityAddTraits(color == choice ? .isSelected : [])
            }
          }
        } footer: {
          Text("Drag a text box to move it. Save the draft to keep your changes in a new PDF version.")
        }
        if draft.original != nil {
          Button("Delete text box", role: .destructive) { apply(delete: true) }
        }
        if let error { Text(error).foregroundStyle(.red) }
      }
      .navigationTitle("Text Box").navigationBarTitleDisplayMode(.inline)
      .toolbar {
        ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
        ToolbarItem(placement: .confirmationAction) {
          Button("Apply") { apply(delete: false) }
            .disabled(text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
        }
      }
      .onAppear { focused = draft.original == nil }
    }
  }

  private func apply(delete: Bool) {
    do {
      try session.applyText(draft, text: delete ? nil : text, color: color, size: size)
      dismiss()
    } catch { self.error = error.localizedDescription }
  }
}

struct PDFBoxSurface: UIViewRepresentable {
  let session: InkSession
  func makeCoordinator() -> Input { Input(session: session) }
  func makeUIView(context: Context) -> UIView {
    let surface = UIView()
    surface.isUserInteractionEnabled = false
    surface.isAccessibilityElement = true
    surface.accessibilityLabel = "Text box surface"
    surface.accessibilityHint = "Tap to add or edit a text box. Drag a box to move it."
    surface.accessibilityTraits = .allowsDirectInteraction
    surface.clipsToBounds = true
    surface.layer.addSublayer(context.coordinator.preview)
    session.pages.view.addGestureRecognizer(context.coordinator)
    return surface
  }
  func updateUIView(_ surface: UIView, context: Context) {}
  static func dismantleUIView(_ surface: UIView, coordinator: Input) {
    coordinator.view?.removeGestureRecognizer(coordinator)
  }

  // Let empty-paper drags navigate immediately. Keep the original annotation
  // unchanged until a single-finger move ends so a pinch can still cancel it.
  final class Input: UIGestureRecognizer, UIGestureRecognizerDelegate {
    weak var session: InkSession?
    let preview = CAShapeLayer()
    private weak var active: UITouch?
    private weak var page: PDFPage?
    private var start = CGPoint.zero
    private var original: PDFTextBox?
    private var moved: PDFTextBox?

    init(session: InkSession) {
      self.session = session
      super.init(target: nil, action: nil)
      delegate = self
      preview.actions = ["path": NSNull()]
      preview.strokeColor = UIColor.systemBlue.cgColor
      preview.fillColor = UIColor.systemBlue.withAlphaComponent(0.12).cgColor
      preview.lineWidth = 2
      preview.lineDashPattern = [5, 3]
    }

    func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer,
                           shouldBeRequiredToFailBy other: UIGestureRecognizer) -> Bool {
      guard let view else { return false }
      return other.view?.isDescendant(of: view) == true
    }

    override func touchesBegan(_ touches: Set<UITouch>, with event: UIEvent) {
      guard active == nil, touches.count == 1, let touch = touches.first,
            let session, !session.saving, !session.pencilOnly || touch.type == .pencil,
            let pdf = view as? PDFView,
            let page = pdf.page(for: touch.location(in: pdf), nearest: false) else { state = .failed; return }
      active = touch
      self.page = page
      start = pdf.convert(touch.location(in: pdf), to: page)
      original = page.annotations.reversed().first {
        $0.shouldDisplay && $0.bounds.contains(start) && PDFTextBox.identifier($0) != nil
      }.flatMap(PDFTextBox.read)
    }

    override func touchesMoved(_ touches: Set<UITouch>, with event: UIEvent) {
      guard let active, touches.contains(active), let pdf = view as? PDFView, let page else { return }
      let point = pdf.convert(active.location(in: pdf), to: page)
      let dx = point.x - start.x, dy = point.y - start.y
      guard moved != nil || hypot(dx, dy) * pdf.scaleFactor > 5 else { return }
      guard let original else { state = .failed; return }
      let center = CGPoint(x: original.bounds.midX + dx, y: original.bounds.midY + dy)
      let next = original.placed(at: center, in: page.bounds(for: .cropBox))
      moved = next
      preview.path = UIBezierPath(rect: pdf.convert(next.bounds, from: page)).cgPath
    }

    override func touchesEnded(_ touches: Set<UITouch>, with event: UIEvent) {
      guard let active, touches.contains(active), let session, !session.saving,
            let page, let pdf = session.pages.view.document, page.document === pdf else { state = .failed; return }
      let index = pdf.index(for: page)
      if let moved {
        do { try session.setBox(on: index, from: original, to: moved) }
        catch { session.problem = error.localizedDescription }
      } else {
        let center = original.map { CGPoint(x: $0.bounds.midX, y: $0.bounds.midY) } ?? start
        session.boxDraft = PDFBoxDraft(page: index, center: center, original: original)
      }
      state = .recognized
    }

    override func touchesCancelled(_ touches: Set<UITouch>, with event: UIEvent) { state = .failed }
    override func reset() {
      super.reset()
      active = nil
      page = nil
      original = nil
      moved = nil
      preview.path = nil
    }
  }
}
