import PDFKit
import SwiftUI

enum InkTool: String, CaseIterable {
  case move = "Pan"
  case pen = "Pen"
  case marker = "Marker"
  case erase = "Erase"
}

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

  static func save(_ edits: [Self], book: Document, library: Library, db: Database) throws
    -> Document
  {
    guard !edits.isEmpty, let pdf = PDFDocument(url: library.source(book)), !pdf.isEncrypted,
      pdf.allowsCommenting
    else { throw DatabaseError.open("This PDF cannot be marked up.") }
    var expected: [Int: Set<UUID>] = [:]
    for edit in edits {
      let index: Int
      switch edit {
      case .add(let i, _), .remove(let i, _): index = i
      }
      guard let page = pdf.page(at: index) else { throw ReplacementError.documentChanged }
      if expected[index] == nil {
        expected[index] = Set(page.annotations.compactMap(InkStroke.identifier))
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
    }
    return try PendingPDF(book: book, library: library, action: .replace, url: url).apply(db: db)
  }
}

@MainActor final class InkSession: ObservableObject {
  let pages = Pages()
  @Published var tool = InkTool.pen
  @Published var pencilOnly = false
  @Published var pen = InkColor.blue
  @Published var marker = InkColor.yellow
  @Published var size = 1
  @Published var problem = ""
  @Published var page = 0
  @Published var saving = false
  @Published private(set) var history: [Change] = []
  @Published private(set) var future: [Change] = []
  // Adding and erasing the same draft stroke is a no-op. Keep its undo
  // history, but do not create a PDF revision or invalidate redo for it.
  private var changed = Set<UUID>()
  var hasChanges: Bool { !changed.isEmpty }
  var edits: [InkEdit] { history.filter { changed.contains($0.id) }.map(\.edit) }
  var color: InkColor { tool == .marker ? marker : pen }
  var width: CGFloat { tool == .marker ? [8, 16, 26][size] : [1, 2.5, 5][size] }
  struct Change {
    let edit: InkEdit
    let page: Int
    let annotation: PDFAnnotation
    var id: UUID {
      switch edit {
      case .add(_, let stroke): return stroke.id
      case .remove(_, let id): return id
      }
    }
    var adds: Bool {
      if case .add = edit { return true }
      return false
    }
  }
  func go(_ index: Int) {
    guard let pdf = pages.view.document, (0..<pdf.pageCount).contains(index) else { return }
    pages.go(index)
    page = index
  }
  func apply(_ change: Change, reversing: Bool) {
    guard let target = pages.view.document?.page(at: change.page) else { return }
    changed.formSymmetricDifference([change.id])
    if page != change.page { go(change.page) }
    if change.adds != reversing {
      target.addAnnotation(change.annotation)
    } else {
      target.removeAnnotation(change.annotation)
    }
    pages.view.annotationsChanged(on: target)
  }
  func record(_ change: Change) {
    apply(change, reversing: false)
    history.append(change)
    future.removeAll()
  }
  func draw(_ points: [CGPoint]) {
    let stroke = InkStroke(points: points, width: width, color: color, marker: tool == .marker)
    do {
      record(Change(edit: .add(page, stroke), page: page, annotation: try stroke.annotation()))
    } catch { problem = error.localizedDescription }
  }
  func erase(at point: CGPoint) {
    guard let target = pages.view.document?.page(at: page),
      let mark = target.annotations.reversed().first(where: {
        InkStroke.hit($0, at: point, tolerance: 10 / max(pages.view.scaleFactor, 0.01))
      }), let id = InkStroke.identifier(mark)
    else { return }
    record(Change(edit: .remove(page, id), page: page, annotation: mark))
  }
  func undo() {
    guard let last = history.popLast() else { return }
    apply(last, reversing: true)
    future.append(last)
  }
  func redo() {
    guard let next = future.popLast() else { return }
    apply(next, reversing: false)
    history.append(next)
  }
}

// Keep high-frequency input in one shape layer. PDFKit handles crop origins,
// rotation and zoom when converting a completed touch into page coordinates.
private final class InkInput: UIView {
  weak var session: InkSession?
  private let preview = CAShapeLayer()
  private var path = UIBezierPath()
  private var points: [CGPoint] = []
  private weak var active: UITouch?
  private var startPage = -1

  override init(frame: CGRect) {
    super.init(frame: frame)
    backgroundColor = .clear
    isMultipleTouchEnabled = true
    isAccessibilityElement = true
    accessibilityLabel = "Drawing surface"
    accessibilityTraits = .allowsDirectInteraction
    preview.fillColor = nil
    preview.lineCap = .round
    preview.lineJoin = .round
    layer.addSublayer(preview)
  }
  required init?(coder: NSCoder) { fatalError() }

  override func touchesBegan(_ touches: Set<UITouch>, with event: UIEvent?) {
    guard let session, !session.saving,
      let touch = touches.first(where: { $0.type == .pencil }) ?? touches.first,
      !session.pencilOnly || touch.type == .pencil
    else { return }
    if active != nil {
      guard touch.type == .pencil else { return }
      reset()
    }
    active = touch
    startPage = session.page
    preview.strokeColor =
      session.color.value.withAlphaComponent(session.tool == .marker ? 0.35 : 1).cgColor
    preview.lineWidth = session.width * session.pages.view.scaleFactor
    append(touch)
  }
  private func append(_ touch: UITouch) {
    guard let session, session.page == startPage,
      let page = session.pages.view.document?.page(at: startPage)
    else { return }
    let view = session.pages.view
    let local = touch.location(in: self)
    let point = view.convert(convert(local, to: view), to: page)
    guard page.bounds(for: .cropBox).contains(point) else {
      finishSegment()
      return
    }
    if session.tool == .erase {
      if let last = points.last {
        let distance = hypot(point.x - last.x, point.y - last.y)
        let steps = min(512, Int(distance * view.scaleFactor / 6))
        for i in 1..<max(1, steps) {
          let t = CGFloat(i) / CGFloat(steps)
          session.erase(
            at: CGPoint(x: last.x + (point.x - last.x) * t, y: last.y + (point.y - last.y) * t))
        }
      }
      session.erase(at: point)
    } else if points.isEmpty {
      path.move(to: local)
    } else {
      path.addLine(to: local)
    }
    points.append(point)
  }
  override func touchesMoved(_ touches: Set<UITouch>, with event: UIEvent?) {
    guard let active, touches.contains(active) else { return }
    for touch in event?.coalescedTouches(for: active) ?? [active] { append(touch) }
    preview.path = path.cgPath
  }
  override func touchesEnded(_ touches: Set<UITouch>, with event: UIEvent?) {
    guard let active, touches.contains(active) else { return }
    defer { reset() }
    guard session?.page == startPage else { return }
    append(active)
    finishSegment()
  }
  override func touchesCancelled(_ touches: Set<UITouch>, with event: UIEvent?) {
    if let active, touches.contains(active) { reset() }
  }
  private func finishSegment() {
    guard !points.isEmpty, let session else { return }
    if session.tool != .erase { session.draw(points) }
    points.removeAll()
    path = UIBezierPath()
    preview.path = nil
  }
  private func reset() {
    active = nil
    points.removeAll()
    path = UIBezierPath()
    preview.path = nil
  }
}

private struct InkSurface: UIViewRepresentable {
  @ObservedObject var session: InkSession
  func makeUIView(context: Context) -> UIView {
    let container = UIView()
    let view = session.pages.view
    let input = InkInput()
    input.session = session
    for child in [view as UIView, input] {
      child.frame = container.bounds
      child.autoresizingMask = [.flexibleWidth, .flexibleHeight]
      container.addSubview(child)
    }
    return container
  }
  func updateUIView(_ container: UIView, context: Context) {
    container.isUserInteractionEnabled = !session.saving
    container.subviews.last?.isHidden = session.tool == .move
  }
}

struct InkEditor: View {
  let book: Document
  let library: Library
  let db: Database
  let cards: [NoteCard]
  let initialPage: Int
  var initialTool: InkTool = .pen
  let saved: (Document, Int) -> Void
  @Environment(\.dismiss) private var dismiss
  @StateObject private var session = InkSession()
  @State private var discard = false
  @State private var confirm = false
  @State private var opened = false
  @State private var ready = false
  @State private var jump = false
  @State private var number = ""
  var body: some View {
    NavigationStack {
      if ready, let pdf = session.pages.view.document {
        VStack(spacing: 8) {
          Picker("Tool", selection: $session.tool) {
            ForEach(InkTool.allCases, id: \.self) { Text($0.rawValue).tag($0) }
          }.pickerStyle(.segmented).padding(.horizontal)
          if session.tool == .pen || session.tool == .marker {
            HStack {
              ForEach(InkColor.allCases, id: \.self) { color in
                Button {
                  if session.tool == .marker { session.marker = color } else { session.pen = color }
                } label: {
                  Circle().fill(Color(uiColor: color.value)).frame(width: 24, height: 24)
                    .overlay(Circle().stroke(.secondary, lineWidth: 1))
                    .overlay {
                      if session.color == color {
                        Image(systemName: "checkmark").foregroundStyle(
                          color == .yellow ? .black : .white)
                      }
                    }
                    .frame(minWidth: 34, minHeight: 40)
                }.accessibilityLabel(color.rawValue.capitalized).accessibilityAddTraits(
                  session.color == color ? .isSelected : [])
              }
              Picker("Width", selection: $session.size) {
                Text("S").tag(0)
                Text("M").tag(1)
                Text("L").tag(2)
              }.pickerStyle(.segmented).frame(maxWidth: 155)
            }.padding(.horizontal)
          } else {
            Text(
              session.tool == .move
                ? "Pinch to zoom and drag to move the page."
                : "Touch a MarginGraph stroke to erase it."
            )
            .font(.caption).frame(minHeight: 40)
          }
          if session.pencilOnly && session.tool != .move {
            Text("Only Apple Pencil can draw or erase.").font(.caption)
          }
          InkSurface(session: session)
            .onReceive(
              NotificationCenter.default.publisher(
                for: .PDFViewPageChanged, object: session.pages.view)
            ) { _ in
              guard let page = session.pages.view.currentPage else { return }
              let index = pdf.index(for: page)
              if index < pdf.pageCount { session.page = index }
            }
            .task {
              await Task.yield()
              session.pages.view.layoutIfNeeded()
              session.go(initialPage)
            }
          HStack {
            Button("Undo", systemImage: "arrow.uturn.backward", action: session.undo).disabled(
              session.history.isEmpty)
            Button("Redo", systemImage: "arrow.uturn.forward", action: session.redo).disabled(
              session.future.isEmpty)
            Spacer()
            if UIDevice.current.userInterfaceIdiom == .pad {
              Toggle("Pencil only", isOn: $session.pencilOnly)
                .toggleStyle(.button).labelStyle(.titleOnly)
            }
            Button("Previous drawing page", systemImage: "chevron.left") {
              session.go(session.page - 1)
            }.disabled(session.page == 0)
            Button("\(session.page+1) / \(pdf.pageCount)") {
              number = String(session.page + 1)
              jump = true
            }
            Button("Next drawing page", systemImage: "chevron.right") {
              session.go(session.page + 1)
            }.disabled(session.page + 1 >= pdf.pageCount)
          }.labelStyle(.iconOnly).buttonStyle(.bordered).padding(.horizontal)
        }.navigationTitle("Draw on PDF").navigationBarTitleDisplayMode(.inline)
          .toolbar {
            ToolbarItem(placement: .cancellationAction) {
              Button("Cancel") { if !session.hasChanges { dismiss() } else { discard = true } }
                .disabled(session.saving)
            }
            ToolbarItem(placement: .confirmationAction) {
              Button("Save") { confirm = true }.disabled(!session.hasChanges || session.saving)
            }
          }
          .disabled(session.saving)
          .overlay {
            if session.saving {
              ProgressView("Saving PDF…").padding().background(
                .regularMaterial, in: RoundedRectangle(cornerRadius: 12))
            }
          }
      } else if opened {
        ContentUnavailableView(
          "Markup unavailable", systemImage: "lock.doc",
          description: Text("Open an unencrypted PDF that allows comments.")
        )
        .toolbar { Button("Done") { dismiss() } }
      } else {
        ProgressView()
      }
    }
    .task {
      guard !opened else { return }
      session.tool = initialTool
      let view = session.pages.view
      view.displayMode = .singlePage
      session.pages.show(book, library: library, cards: cards, page: initialPage)
      ready = view.document.map { !$0.isEncrypted && $0.allowsCommenting } ?? false
      opened = true
    }
    .alert("Keep drawing?", isPresented: $discard) {
      Button("Discard changes", role: .destructive) { dismiss() }
      Button("Keep drawing", role: .cancel) {}
    }
    .alert("Save marked PDF?", isPresented: $confirm) {
      Button("Save version") { save() }
      Button("Cancel", role: .cancel) {}
    } message: {
      Text(
        "All notebooks using this book will show the marks. You can restore the previous PDF from More. Saving a new version replaces any redo history."
      )
    }
    .alert("Go to page", isPresented: $jump) {
      TextField("Page", text: $number).keyboardType(.numberPad)
      Button("Go") { if let n = Int(number) { session.go(n - 1) } }
      Button("Cancel", role: .cancel) {}
    }
    .alert(
      "Drawing",
      isPresented: Binding(
        get: { !session.problem.isEmpty }, set: { if !$0 { session.problem = "" } })
    ) {
      Button("OK") {}
    } message: {
      Text(session.problem)
    }
  }
  private func save() {
    guard !session.saving else { return }
    session.saving = true
    let edits = session.edits
    Task {
      defer { session.saving = false }
      do {
        let updated = try await Task.detached(priority: .userInitiated) { [book, library, db] in
          try InkEdit.save(edits, book: book, library: library, db: db)
        }.value
        saved(updated, session.page)
        dismiss()
      } catch { session.problem = error.localizedDescription }
    }
  }
}
