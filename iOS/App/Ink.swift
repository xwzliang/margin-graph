import PDFKit
import SwiftUI
import UIKit.UIGestureRecognizerSubclass

enum InkTool { case move, pen, marker, erase, textBox }

enum InkColor: String, CaseIterable, Sendable {
  case black, blue, red, green, yellow
  var value: UIColor {
    switch self {
    case .black: .black
    case .blue: .blue
    case .red: .red
    case .green: UIColor(red: 0, green: 0.55, blue: 0.24, alpha: 1)
    case .yellow: .yellow
    }
  }
}

struct InkStroke: Sendable {
  let id = UUID()
  let points: [CGPoint]
  let width: CGFloat
  let color: InkColor
  let marker: Bool
  var tint: UIColor { color.value.withAlphaComponent(marker ? 0.35 : 1) }
  static let prefix = "MarginGraph Ink "

  static func identifier(_ annotation: PDFAnnotation) -> UUID? {
    guard annotation.type == "Ink", let name = annotation.userName, name.hasPrefix(prefix) else {
      return nil
    }
    return UUID(uuidString: String(name.dropFirst(prefix.count)))
  }

  func annotation() throws -> PDFAnnotation {
    guard let first = points.first, width.isFinite, width > 0,
      points.allSatisfy({ $0.x.isFinite && $0.y.isFinite })
    else {
      throw DatabaseError.open("Invalid drawing coordinates.")
    }
    let path = UIBezierPath()
    path.move(to: first)
    for point in points.dropFirst() { path.addLine(to: point) }
    if path.bounds.size == .zero { path.addLine(to: CGPoint(x: first.x + 0.1, y: first.y + 0.1)) }
    let margin = width / 2 + 2
    let bounds = path.bounds.insetBy(dx: -margin, dy: -margin)
    path.apply(CGAffineTransform(translationX: -bounds.minX, y: -bounds.minY))
    let mark = PDFAnnotation(bounds: bounds, forType: .ink, withProperties: nil)
    mark.userName = Self.prefix + id.uuidString
    mark.color = tint
    let border = PDFBorder()
    border.lineWidth = width
    mark.border = border
    mark.add(path)
    return mark
  }

  static func hit(_ mark: PDFAnnotation, at point: CGPoint, tolerance: CGFloat) -> Bool {
    guard identifier(mark) != nil,
      mark.bounds.insetBy(dx: -tolerance, dy: -tolerance).contains(point)
    else { return false }
    let local = CGPoint(x: point.x - mark.bounds.minX, y: point.y - mark.bounds.minY)
    let width = (mark.border?.lineWidth ?? 1) + 2 * tolerance
    return (mark.paths ?? []).contains {
      $0.cgPath.copy(strokingWithWidth: width, lineCap: .round, lineJoin: .round, miterLimit: 1)
        .contains(local)
    }
  }
}

// Replay only deliberate ink changes on a fresh document. The preview also
// contains temporary notebook highlights, which must never enter the source.
enum InkEdit: Sendable {
  case add(Int, InkStroke)
  case remove(Int, UUID)
  case text(Int, UUID, PDFTextBox?)

  static func save(_ edits: [Self], book: Document, library: Library, db: Database) throws
    -> Document
  {
    guard !edits.isEmpty, let pdf = PDFDocument(url: library.source(book)), !pdf.isEncrypted,
      pdf.allowsCommenting
    else { throw DatabaseError.open("This PDF cannot be marked up.") }
    var expected: [Int: Set<UUID>] = [:]
    var boxes: [Int: [UUID: PDFTextBox]] = [:]
    for edit in edits {
      let index: Int
      switch edit {
      case .add(let i, _), .remove(let i, _), .text(let i, _, _): index = i
      }
      guard let page = pdf.page(at: index) else { throw ReplacementError.documentChanged }
      if expected[index] == nil {
        expected[index] = Set(page.annotations.compactMap(InkStroke.identifier))
        boxes[index] = [:]
        for box in page.annotations.compactMap(PDFTextBox.read) {
          guard boxes[index]?[box.id] == nil else { throw ReplacementError.documentChanged }
          boxes[index]?[box.id] = box
        }
      }
      switch edit {
      case .add(_, let stroke):
        page.addAnnotation(try stroke.annotation())
        expected[index]?.insert(stroke.id)
      case .remove(_, let id):
        guard let annotation = page.annotations.first(where: { InkStroke.identifier($0) == id })
        else { throw ReplacementError.documentChanged }
        page.removeAnnotation(annotation)
        expected[index]?.remove(id)
      case .text(_, let id, let box):
        if let old = page.annotations.first(where: { PDFTextBox.identifier($0) == id }) {
          page.removeAnnotation(old)
        } else if box == nil {
          throw ReplacementError.documentChanged
        }
        if let box {
          guard box.id == id, page.bounds(for: .cropBox).insetBy(dx: -0.01, dy: -0.01).contains(box.bounds)
          else { throw ReplacementError.documentChanged }
          page.addAnnotation(box.annotation())
        }
        boxes[index]?[id] = box
      }
    }
    let url = try SharedFile("Drawing.pdf").url
    defer { try? FileManager.default.removeItem(at: url.deletingLastPathComponent()) }
    guard pdf.write(to: url), let check = PDFDocument(url: url) else {
      throw DatabaseError.open("Could not write the marked PDF. Check available storage.")
    }
    for (index, ids) in expected {
      guard let page = check.page(at: index),
        Set(page.annotations.compactMap(InkStroke.identifier)) == ids
      else {
        throw DatabaseError.open("Could not verify saved ink. The current PDF is unchanged.")
      }
      let reopened = page.annotations.compactMap(PDFTextBox.read)
      guard let saved = boxes[index], reopened.count == saved.count,
            reopened.allSatisfy({ box in
              guard let original = saved[box.id] else { return false }
              return original.text == box.text && original.color == box.color && original.size == box.size
                && abs(original.bounds.minX - box.bounds.minX) < 0.1
                && abs(original.bounds.minY - box.bounds.minY) < 0.1
                && abs(original.bounds.maxX - box.bounds.maxX) < 0.1
                && abs(original.bounds.maxY - box.bounds.maxY) < 0.1
            }) else { throw DatabaseError.open("Could not verify saved text boxes. The current PDF is unchanged.") }
    }
    return try PendingPDF(book: book, library: library, annotatedPDF: url).apply(db: db)
  }
}

@MainActor final class InkSession: ObservableObject {
  let pages: Pages
  private weak var editedPDF: PDFDocument?
  @Published private(set) var tool: InkTool
  @Published private(set) var showsPalette = true
  @Published var pencilOnly = false
  @Published var boxDraft: PDFBoxDraft?
  var textColor = InkColor.black
  var textSize: CGFloat = 16
  @Published var pen = InkColor.blue
  @Published var marker = InkColor.yellow
  @Published var size = 1
  @Published var problem = ""
  var page: Int { pages.page }
  @Published var saving = false
  @Published private(set) var history: [Change] = []
  @Published private(set) var future: [Change] = []

  init(pages: Pages, tool: InkTool) {
    self.pages = pages
    editedPDF = pages.view.document
    self.tool = tool
    if tool == .marker { drawingTool = tool }
  }

  // InkEdit.save verifies the same edits already applied to the live pages.
  // Replacing those pages under a pending PDFKit accessibility notification
  // can leave it reading a released tagged node. Only advance the file used
  // for future saves and opens if this session still owns the live revision.
  func adoptSavedVersion(_ saved: Document, current: Document) -> Bool {
    guard let editedPDF, pages.view.document === editedPDF, let source = pages.book,
          source.id == saved.id, source.md5 == saved.md5, source.filePath != saved.filePath,
          current.id == saved.id, current.filePath == saved.filePath,
          editedPDF.pageCount == saved.totalPages else { return false }
    pages.book = current
    return true
  }

  private var previousTool: InkTool = .pen
  private var drawingTool: InkTool = .pen

  static func supports(_ preference: UIPencilPreferredAction) -> Bool {
    if #available(iOS 17.5, *), preference == .showContextualPalette { return true }
    return [.switchEraser, .switchPrevious, .showColorPalette, .showInkAttributes].contains(preference)
  }

  func pencil(_ preference: UIPencilPreferredAction) {
    guard !saving, boxDraft == nil, Self.supports(preference) else { return }
    switch preference {
    case .switchEraser: select(tool == .erase ? drawingTool : .erase)
    case .switchPrevious: select(previousTool == tool ? .erase : previousTool)
    default:
      if tool == .move || tool == .erase { select(drawingTool) }
      else { showsPalette.toggle() }
    }
  }

  func select(_ tool: InkTool) {
    if self.tool != tool { previousTool = self.tool }
    if tool == .pen || tool == .marker { drawingTool = tool }
    showsPalette = self.tool != tool || !showsPalette
    self.tool = tool
    pages.view.clearSelection()
  }
  // Adding and erasing the same draft stroke is a no-op. Keep its undo
  // history, but do not create a PDF revision or invalidate redo for it.
  private var changed = Set<UUID>()
  private var originalBoxes: [UUID: PDFTextBox] = [:]
  var hasChanges: Bool { !changed.isEmpty }
  var edits: [InkEdit] { history.filter { changed.contains($0.id) }.map(\.edit) }
  var color: InkColor { tool == .marker ? marker : pen }
  var width: CGFloat { tool == .marker ? [8, 16, 26][size] : [1, 2.5, 5][size] }
  struct Change {
    let edit: InkEdit
    let page: Int
    let before: PDFAnnotation?
    let after: PDFAnnotation?
    var id: UUID {
      switch edit {
      case .add(_, let stroke): return stroke.id
      case .remove(_, let id), .text(_, let id, _): return id
      }
    }
  }
  func go(_ index: Int) {
    guard let pdf = pages.view.document, (0..<pdf.pageCount).contains(index) else { return }
    pages.go(index)
  }
  private func apply(_ change: Change, reversing: Bool, reveal: Bool = false) {
    guard let target = pages.view.document?.page(at: change.page) else { return }
    let removed = reversing ? change.after : change.before
    let added = reversing ? change.before : change.after
    if case .text = change.edit {
      if added.flatMap(PDFTextBox.read) == originalBoxes[change.id] { changed.remove(change.id) }
      else { changed.insert(change.id) }
    } else {
      changed.formSymmetricDifference([change.id])
    }
    if reveal && !pages.view.visiblePages.contains(target) { go(change.page) }
    if let removed { target.removeAnnotation(removed) }
    if let added { target.addAnnotation(added) }
    pages.view.annotationsChanged(on: target)
  }
  private func record(_ change: Change) {
    apply(change, reversing: false)
    history.append(change)
    future.removeAll()
  }
  func draw(_ points: [CGPoint], on page: Int) {
    let stroke = InkStroke(points: points, width: width, color: color, marker: tool == .marker)
    do {
      record(Change(edit: .add(page, stroke), page: page, before: nil, after: try stroke.annotation()))
    } catch { problem = error.localizedDescription }
  }
  func applyText(_ draft: PDFBoxDraft, text: String?, color: InkColor, size: CGFloat) throws {
    guard let page = pages.view.document?.page(at: draft.page) else { throw ReplacementError.documentChanged }
    let box = try text.map {
      try PDFTextBox.make(id: draft.original?.id ?? draft.id, text: $0, color: color, size: size,
                          center: draft.center, page: page.bounds(for: .cropBox))
    }
    try setBox(on: draft.page, from: draft.original, to: box)
    if box != nil { textColor = color; textSize = size }
  }

  func setBox(on index: Int, from old: PDFTextBox?, to new: PDFTextBox?) throws {
    guard let page = pages.view.document?.page(at: index), let id = old?.id ?? new?.id,
          !saving, new == nil || new?.id == id else { throw ReplacementError.documentChanged }
    let existing = page.annotations.first { PDFTextBox.identifier($0) == id }
    guard existing.flatMap(PDFTextBox.read) == old else { throw ReplacementError.documentChanged }
    guard old != new else { return }
    // Unlike a stroke, a box can be edited repeatedly. Compare each undo
    // and redo against its pre-draft value, including a newly deleted box.
    if !changed.contains(id) { originalBoxes[id] = old }
    record(Change(edit: .text(index, id, new), page: index, before: existing, after: new?.annotation()))
  }

  // A second finger can turn an eraser touch into a pinch. Hide hits
  // immediately, but leave history (including Redo) alone until lift.
  private var erasing: [Change] = []

  func previewErase(at point: CGPoint, on page: Int) {
    guard let target = pages.view.document?.page(at: page),
      let mark = target.annotations.reversed().first(where: {
        $0.shouldDisplay && InkStroke.hit($0, at: point, tolerance: 10 / max(pages.view.scaleFactor, 0.01))
      }), let id = InkStroke.identifier(mark)
    else { return }
    erasing.append(Change(edit: .remove(page, id), page: page, before: mark, after: nil))
    mark.shouldDisplay = false
    pages.view.annotationsChanged(on: target)
  }
  func finishErase(commit: Bool) {
    for change in erasing {
      change.before?.shouldDisplay = true
      if commit { record(change) }
      else if let page = change.before?.page { pages.view.annotationsChanged(on: page) }
    }
    erasing.removeAll()
  }
  func undo() {
    guard let last = history.popLast() else { return }
    apply(last, reversing: true, reveal: true)
    future.append(last)
  }
  func redo() {
    guard let next = future.popLast() else { return }
    apply(next, reversing: false, reveal: true)
    history.append(next)
  }

  func discard() {
    finishErase(commit: false)
    // The reader owns the PDF. Reverse only this draft's annotations
    // without navigating through its pages or resetting the viewport.
    for change in history.reversed() { apply(change, reversing: true) }
    history.removeAll()
    future.removeAll()
  }
}

// Keep the recognizer possible until lift-off. A second finger can then
// hand the original touches to PDFKit's scroll and pinch recognizers.
private final class InkInput: UIGestureRecognizer, UIGestureRecognizerDelegate {
  weak var session: InkSession?
  let preview = CAShapeLayer()
  private var path = UIBezierPath()
  private var segments: [[CGPoint]] = []
  private var points: [CGPoint] = []
  private weak var active: UITouch?
  var drawing: Bool { active != nil }
  private weak var startPage: PDFPage?
  private var index = -1

  init(session: InkSession) {
    self.session = session
    super.init(target: nil, action: nil)
    delegate = self
    requiresExclusiveTouchType = true
    preview.actions = ["path": NSNull()]
    preview.fillColor = nil
    preview.lineCap = .round
    preview.lineJoin = .round
  }

  func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer,
                         shouldBeRequiredToFailBy other: UIGestureRecognizer) -> Bool {
    guard let view else { return false }
    return other.view?.isDescendant(of: view) == true
  }

  override func touchesBegan(_ touches: Set<UITouch>, with event: UIEvent) {
    guard active == nil, touches.count == 1, let touch = touches.first,
          let session, !session.saving, !session.pencilOnly || touch.type == .pencil,
          let view = view as? PDFView, let pdf = view.document,
          let page = view.page(for: touch.location(in: view), nearest: false),
          page.document === pdf else { state = .failed; return }
    active = touch
    startPage = page
    index = pdf.index(for: page)
    preview.strokeColor =
      session.color.value.withAlphaComponent(session.tool == .marker ? 0.35 : 1).cgColor
    preview.lineWidth = session.width * session.pages.view.scaleFactor
    append(touch)
  }
  private func append(_ touch: UITouch) {
    guard let session, let page = startPage, page.document === session.pages.view.document else { return }
    let view = session.pages.view
    let local = touch.location(in: view)
    let point = view.convert(local, to: page)
    guard page.bounds(for: .cropBox).contains(point) else {
      if !points.isEmpty { segments.append(points); points.removeAll() }
      return
    }
    if session.tool == .erase {
      if let last = points.last {
        let distance = hypot(point.x - last.x, point.y - last.y)
        let steps = min(512, Int(distance * view.scaleFactor / 6))
        for i in 1..<max(1, steps) {
          let t = CGFloat(i) / CGFloat(steps)
          session.previewErase(
            at: CGPoint(x: last.x + (point.x - last.x) * t, y: last.y + (point.y - last.y) * t), on: index)
        }
      }
      session.previewErase(at: point, on: index)
    } else if points.isEmpty {
      path.move(to: local)
    } else {
      path.addLine(to: local)
    }
    points.append(point)
  }
  override func touchesMoved(_ touches: Set<UITouch>, with event: UIEvent) {
    guard let active, touches.contains(active) else { return }
    for touch in event.coalescedTouches(for: active) ?? [active] { append(touch) }
    preview.path = path.cgPath
  }
  override func touchesEnded(_ touches: Set<UITouch>, with event: UIEvent) {
    guard let active, touches.contains(active), let session, !session.saving,
          let page = startPage, page.document === session.pages.view.document else { state = .failed; return }
    append(active)
    if session.tool == .erase {
      session.finishErase(commit: true)
    } else {
      if !points.isEmpty { segments.append(points) }
      for segment in segments { session.draw(segment, on: index) }
    }
    state = .recognized
  }

  override func touchesCancelled(_ touches: Set<UITouch>, with event: UIEvent) { state = .failed }

  override func reset() {
    super.reset()
    session?.finishErase(commit: false)
    active = nil
    startPage = nil
    segments.removeAll()
    points.removeAll()
    path = UIBezierPath()
    preview.path = nil
  }
}

private struct InkSurface: UIViewRepresentable {
  let session: InkSession
  func makeCoordinator() -> InkInput { InkInput(session: session) }
  func makeUIView(context: Context) -> UIView {
    let surface = UIView()
    surface.isUserInteractionEnabled = false
    surface.isAccessibilityElement = true
    surface.accessibilityLabel = "Drawing surface"
    surface.accessibilityTraits = .allowsDirectInteraction
    surface.layer.addSublayer(context.coordinator.preview)
    session.pages.view.addGestureRecognizer(context.coordinator)
    return surface
  }
  func updateUIView(_ surface: UIView, context: Context) {
    surface.accessibilityHint = session.pencilOnly
      ? "Draw with Apple Pencil. Drag to scroll or pinch to zoom."
      : "Draw with one finger. Use two fingers to scroll or zoom."
  }
  static func dismantleUIView(_ surface: UIView, coordinator: InkInput) {
    coordinator.view?.removeGestureRecognizer(coordinator)
    coordinator.session?.finishErase(commit: false)
  }
}

/// Overlay the existing PDF host. Hand mode removes only the input layer,
/// leaving PDFKit's scrolling and pinch gestures on the same document.
struct InkOverlay: View {
  @ObservedObject var session: InkSession
  @ObservedObject var pages: Pages
  @State private var jump = false
  @State private var number = ""

  var body: some View {
    ZStack(alignment: .bottom) {
      if session.saving {
        Color.black.opacity(0.08)
        ProgressView("Saving PDF…").padding().background(.regularMaterial, in: RoundedRectangle(cornerRadius: 12))
          .frame(maxHeight: .infinity)
      } else if session.tool == .move {
        if let pdf = pages.view.document {
          HStack(spacing: 0) {
            Button { session.go(pages.page - 1) } label: {
              Image(systemName: "chevron.left").frame(width: 44, height: 44).contentShape(Rectangle())
            }.accessibilityLabel("Previous drawing page").disabled(pages.page == 0)
            Button {
              number = String(pages.page + 1)
              jump = true
            } label: {
              Text("\(pages.page + 1) / \(pdf.pageCount)").monospacedDigit()
                .frame(minWidth: 44, minHeight: 44).contentShape(Rectangle())
            }
            Button { session.go(pages.page + 1) } label: {
              Image(systemName: "chevron.right").frame(width: 44, height: 44).contentShape(Rectangle())
            }.accessibilityLabel("Next drawing page").disabled(pages.page + 1 >= pdf.pageCount)
          }
          .buttonStyle(.borderless)
          .background(.regularMaterial, in: Capsule()).padding(.bottom, 10)
        }
      } else if session.tool == .textBox {
        PDFBoxSurface(session: session)
        Text("Tap to add or edit text. Drag a box to move it.")
          .font(.footnote).multilineTextAlignment(.center)
          .padding(.horizontal, 12).padding(.vertical, 8)
          .background(.regularMaterial, in: Capsule())
          .padding(8).allowsHitTesting(false)
      } else {
        InkSurface(session: session).id(session.tool)
        if session.showsPalette && session.tool != .erase {
          palette.padding(.horizontal, 6).padding(.bottom, 8)
        }
      }
    }
    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottom)
    .sheet(item: $session.boxDraft) { draft in PDFBoxEditor(session: session, draft: draft) }
    .alert("Go to page", isPresented: $jump) {
      TextField("Page", text: $number).keyboardType(.numberPad)
      Button("Go") { if let n = Int(number) { session.go(n - 1) } }
      Button("Cancel", role: .cancel) {}
    }
  }

  private var palette: some View {
    HStack(spacing: 0) {
      ForEach(InkColor.allCases, id: \.self) { color in
        Button {
          if session.tool == .marker { session.marker = color } else { session.pen = color }
        } label: {
          Circle().fill(Color(uiColor: color.value)).frame(width: 23, height: 23)
            .overlay(Circle().stroke(.secondary, lineWidth: 1))
            .overlay {
              if session.color == color {
                Image(systemName: "checkmark").font(.caption.bold())
                  .foregroundStyle(color == .yellow ? .black : .white)
              }
            }
            .frame(minWidth: 28, maxWidth: 40, minHeight: 44).contentShape(Rectangle())
        }.accessibilityLabel(color.rawValue.capitalized)
          .accessibilityAddTraits(session.color == color ? .isSelected : [])
      }
      Picker("Width", selection: $session.size) {
        Text("S").tag(0)
        Text("M").tag(1)
        Text("L").tag(2)
      }.pickerStyle(.segmented).frame(minWidth: 96, maxWidth: 138)
    }
    .buttonStyle(.plain).padding(.horizontal, 8)
    .background(.regularMaterial, in: Capsule())
    .overlay(Capsule().strokeBorder(.secondary.opacity(0.35), lineWidth: 0.75))
    .shadow(color: .black.opacity(0.15), radius: 3, y: 1)
  }
}

struct InkToolbar: View {
  @ObservedObject var session: InkSession
  let book: Document
  let library: Library
  let db: Database
  let split: Bool
  let finish: (Document?, MarginNotePDFTool) -> Void
  @State private var nextTool: MarginNotePDFTool = .hand
  @State private var discard = false
  @State private var confirm = false

  private func tool(_ tool: InkTool, _ command: MarginNotePDFTool, width: CGFloat) -> some View {
    PaneTool(title: command.tooltipTitle, icon: command.icon, width: width,
             selected: session.tool == tool) { session.select(tool) }
  }

  private func leave(for tool: MarginNotePDFTool) {
    guard session.hasChanges else { finish(nil, tool); return }
    nextTool = tool
    discard = true
  }

  @ViewBuilder private func history(width: CGFloat) -> some View {
    PaneTool(title: "Undo", icon: "arrow.uturn.backward", width: width, action: session.undo)
      .disabled(session.history.isEmpty).keyboardShortcut("z", modifiers: .command)
    PaneTool(title: "Redo", icon: "arrow.uturn.forward", width: width, action: session.redo)
      .disabled(session.future.isEmpty).keyboardShortcut("z", modifiers: [.command, .shift])
  }

  private func cancel(width: CGFloat) -> some View {
    PaneTool(title: "Cancel", icon: "xmark", width: width) { leave(for: .hand) }
  }

  var body: some View {
    let pencil = UIDevice.current.userInterfaceIdiom == .pad
    NotebookToolbar(slots: MarginNotePDFTool.allCases.count + (pencil ? 5 : 4)) { compactWidth, available in
      let layout = PDFToolLayout(available: available, split: split, reflow: library.canReflow(book))
      // Keep the same annotation positions when the whole strip fits.
      // In a scrolled strip bring every tool into reach for the draft.
      let width = layout.scrolls ? compactWidth : layout.width
      if !split {
        cancel(width: width)
        history(width: width)
        if !layout.scrolls { Divider().frame(width: width, height: 16) }
      }
      tool(.move, .hand, width: width).padding(.leading, layout.leading)
      PaneTool(title: MarginNotePDFTool.text.tooltipTitle, icon: MarginNotePDFTool.text.icon,
               width: width) { leave(for: .text) }
      PaneTool(title: "Capture area", icon: MarginNotePDFTool.marquee.icon,
               width: width) { leave(for: .marquee) }
      PaneTool(title: MarginNotePDFTool.lasso.tooltipTitle, icon: MarginNotePDFTool.lasso.icon,
               width: width) { leave(for: .lasso) }
      PaneTool(title: MarginNotePDFTool.crop.tooltipTitle, icon: MarginNotePDFTool.crop.icon,
               width: width) { leave(for: .crop) }
      if layout.divider > 0 { Divider().frame(width: layout.divider, height: 16) }
      tool(.pen, .pen, width: width).accessibilityHint("Tap again to toggle the palette")
      tool(.marker, .highlighter, width: width)
        .accessibilityHint("Tap again to toggle the palette")
        .overlay {
          Circle().fill(Color(uiColor: session.marker.value)).frame(width: 4, height: 4)
            .offset(y: 9).allowsHitTesting(false)
        }
      tool(.erase, .eraser, width: width)
      tool(.textBox, .textbox, width: width)
      PaneTool(title: MarginNotePDFTool.list.tooltipTitle, icon: MarginNotePDFTool.list.icon,
               width: width) { leave(for: .list) }
      if pencil {
        PaneTool(title: "Pencil only", icon: "applepencil", width: width, selected: session.pencilOnly) {
          session.pencilOnly.toggle()
        }
      }
      Spacer(minLength: 0)
      if split {
        history(width: width)
        cancel(width: width)
      }
      PaneTool(title: "Save", icon: "checkmark", width: width) { confirm = true }
        .disabled(!session.hasChanges)
    }
    .disabled(session.saving)
    .alert(nextTool == .hand ? "Keep drawing?" : "Finish drawing?", isPresented: $discard) {
      if nextTool != .hand { Button("Save version") { save(then: nextTool) } }
      Button("Discard changes", role: .destructive) { finish(nil, nextTool) }
      Button("Keep drawing", role: .cancel) {}
    } message: {
      if nextTool != .hand { versionNotice }
    }
    .alert("Save marked PDF?", isPresented: $confirm) {
      Button("Save version") { save(then: .hand) }
      Button("Cancel", role: .cancel) {}
    } message: {
      versionNotice
    }
    .alert("Drawing", isPresented: Binding(
      get: { !session.problem.isEmpty }, set: { if !$0 { session.problem = "" } })
    ) { Button("OK") {} } message: { Text(session.problem) }
  }

  private var versionNotice: Text {
    Text("All notebooks using this book will show the marks. You can restore the previous PDF from More. Saving a new version replaces any redo history.")
  }

  private func save(then tool: MarginNotePDFTool) {
    guard !session.saving else { return }
    session.saving = true
    let edits = session.edits
    Task {
      defer { session.saving = false }
      do {
        let updated = try await Task.detached(priority: .userInitiated) { [book, library, db] in
          try InkEdit.save(edits, book: book, library: library, db: db)
        }.value
        finish(updated, tool)
      } catch { session.problem = error.localizedDescription }
    }
  }
}

// Install on the actual PDF view for this pane. A detached reader should
// never handle gestures intended for a second Stage Manager window.
struct PencilTools: UIViewRepresentable {
  let pdf: PDFView
  let perform: (UIPencilPreferredAction) -> Void

  final class Host: UIView, UIPencilInteractionDelegate {
    weak var pdf: PDFView?
    let pencil = UIPencilInteraction()
    var action: ((UIPencilPreferredAction) -> Void)?

    func deliver(_ preference: UIPencilPreferredAction) {
      guard let pdf, let window, pdf.window === window, window.isKeyWindow,
            window.rootViewController?.presentedViewController == nil,
            !(pdf.gestureRecognizers ?? []).contains(where: { ($0 as? InkInput)?.drawing == true }) else { return }
      action?(preference)
    }

    func pencilInteractionDidTap(_ interaction: UIPencilInteraction) {
      deliver(UIPencilInteraction.preferredTapAction)
    }

    @available(iOS 17.5, *)
    func pencilInteraction(_ interaction: UIPencilInteraction, didReceiveTap tap: UIPencilInteraction.Tap) {
      deliver(UIPencilInteraction.preferredTapAction)
    }

    @available(iOS 17.5, *)
    func pencilInteraction(_ interaction: UIPencilInteraction, didReceiveSqueeze squeeze: UIPencilInteraction.Squeeze) {
      if squeeze.phase == .ended { deliver(UIPencilInteraction.preferredSqueezeAction) }
    }
  }

  func makeUIView(context: Context) -> Host { Host() }

  func updateUIView(_ host: Host, context: Context) {
    host.action = perform
    if host.pdf !== pdf {
      host.pdf?.removeInteraction(host.pencil)
      host.pdf = pdf
      host.pencil.delegate = host
      pdf.addInteraction(host.pencil)
    }
  }

  static func dismantleUIView(_ host: Host, coordinator: ()) {
    host.pdf?.removeInteraction(host.pencil)
    host.action = nil
  }
}
