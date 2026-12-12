import SwiftUI

extension EnvironmentValues {
  @Entry var mapDividerEdge: Edge?
}

// Measure the actual notebook window, including Split View and Stage Manager.
struct PaneSplit {
  static let gap: CGFloat = 1
  let across: Bool
  let available: CGFloat
  let minimum: CGFloat
  let documentMinimum: CGFloat
  let document: CGFloat
  let reversed: Bool

  static func initialMode(size: CGSize, hasSource: Bool) -> String {
    guard hasSource else { return "Outline" }
    return fits(size, across: true) ? "Map" : "Read"
  }

  static func fits(_ size: CGSize, across: Bool) -> Bool {
    across ? size.width >= 2 * 320 + gap : size.height >= 2 * 230 + gap
  }

  init(size: CGSize, across: Bool, fraction: Double, reversed: Bool = false, minimumDocumentWidth: CGFloat = 320) {
    self.reversed = reversed
    self.across = across
    available = max(0, (across ? size.width : size.height) - Self.gap)
    minimum = min(available / 2, across ? 320 : 230)
    documentMinimum = min(available - minimum, across ? max(minimum, minimumDocumentWidth) : minimum)
    document = min(
      available - minimum, max(documentMinimum, available * (fraction.isFinite ? fraction : 0.5)))
  }

  var divider: CGFloat { reversed ? available - document : document }
  var documentStart: CGFloat { reversed ? divider + Self.gap : 0 }
  var cardsStart: CGFloat { reversed ? 0 : divider + Self.gap }

  func documentDelta(_ translation: CGFloat) -> CGFloat { reversed ? -translation : translation }

  func moved(_ delta: CGFloat) -> CGFloat {
    min(available - minimum, max(documentMinimum, document + delta))
  }

  func fraction(after delta: CGFloat) -> Double {
    available > 0 ? moved(delta) / available : 0.5
  }
}

// Only the grip reads the live drag. PDFKit and the map resize once on release.
private struct PaneHandle: View {
  let split: PaneSplit
  @Binding var fraction: Double
  let hideDocument: () -> Void
  let hideCards: () -> Void

  private func collapse(leading: Bool) -> some View {
    let document = leading != split.reversed
    let icon =
      split.across
      ? (leading ? "chevron.left" : "chevron.right")
      : (leading ? "chevron.up" : "chevron.down")
    return Button(action: document ? hideDocument : hideCards) {
      Image(systemName: icon).font(.system(size: 10, weight: .bold))
        .foregroundStyle(.secondary)
        .frame(width: 44, height: 44).contentShape(Rectangle())
    }.accessibilityLabel(document ? "Collapse document" : "Collapse study pane")
      .offset(
        x: split.across ? 0 : (leading ? -44 : 44),
        y: split.across ? (leading ? -44 : 44) : 0)
  }
  @GestureState private var translation: CGFloat?

  var body: some View {
    let across = split.across
    let center = split.divider + PaneSplit.gap / 2
    let preview = split.documentDelta(
      split.moved(split.documentDelta(translation ?? 0)) - split.document)
    ZStack {
      Rectangle().fill(.separator)
        .frame(width: across ? 1 : nil, height: across ? nil : 1)
        .allowsHitTesting(false)
      if translation != nil {
        Rectangle().fill(Color.accentColor)
          .frame(width: across ? 2 : nil, height: across ? nil : 2)
          .offset(x: across ? preview : 0, y: across ? 0 : preview)
          .allowsHitTesting(false)
      }
      Capsule()
        .fill(.regularMaterial)
        .overlay(Capsule().strokeBorder(Color.secondary.opacity(0.25), lineWidth: 0.75))
        .frame(width: across ? 15 : 102, height: across ? 102 : 15)
        .opacity(translation == nil ? 1 : 0)
        .allowsHitTesting(false)
      Capsule().fill(translation == nil ? Color.secondary : Color.accentColor)
        .frame(width: across ? 4 : 18, height: across ? 18 : 4)
        .offset(x: across ? preview : 0, y: across ? 0 : preview)
        .frame(width: 44, height: 44)
        .contentShape(Rectangle())
        .gesture(
          DragGesture(minimumDistance: 3, coordinateSpace: .global)
            .updating($translation) { value, state, _ in
              state = across ? value.translation.width : value.translation.height
            }.onEnded { value in
              fraction = split.fraction(after: split.documentDelta(
                across ? value.translation.width : value.translation.height))
            }
        )
        .simultaneousGesture(TapGesture(count: 2).onEnded { fraction = 0.5 })
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Resize panes")
        .accessibilityValue("Document \(Int((split.fraction(after: 0) * 100).rounded())) percent")
        .accessibilityHint("Drag to resize or double-tap to make both panes equal.")
        .accessibilityAdjustableAction { direction in
          switch direction {
          case .increment: fraction = split.fraction(after: split.available * 0.05)
          case .decrement: fraction = split.fraction(after: -split.available * 0.05)
          @unknown default: break
          }
        }
        .accessibilityAction { fraction = 0.5 }
        .accessibilityAction(named: "Equal panes") { fraction = 0.5 }
      if translation == nil && (across || split.available >= 460) {
        collapse(leading: true)
        collapse(leading: false)
      }
    }
    .frame(width: across ? 44 : nil, height: across ? nil : 44)
    .offset(x: across ? center - 22 : 0, y: across ? 0 : center - 22)
  }
}

// Give UIKit and SwiftUI the same final pane origins for drawing, touch
// delivery and accessibility when a pane moves across the divider.
private struct NotebookPanes: Layout {
  let split: PaneSplit

  func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
    proposal.replacingUnspecifiedDimensions()
  }

  func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
    guard subviews.count == 2 else {
      subviews.first?.place(at: bounds.origin, anchor: .topLeading, proposal: ProposedViewSize(bounds.size))
      return
    }
    for (index, pane) in subviews.enumerated() {
      let start = index == 0 ? split.documentStart : split.cardsStart
      let length = index == 0 ? split.document : split.available - split.document
      let origin = CGPoint(x: bounds.minX + (split.across ? start : 0),
                           y: bounds.minY + (split.across ? 0 : start))
      let size = CGSize(width: split.across ? length : bounds.width,
                        height: split.across ? bounds.height : length)
      pane.place(at: origin, anchor: .topLeading, proposal: ProposedViewSize(size))
    }
  }
}

enum NotebookViewMode: String, CaseIterable {
  case document = "Document Only (1-View)"
  case split = "Split View (2-View)"
  case three = "Three View (3-View)"
  case map = "MindMap Only"
}

struct OutlineSplit {
  let maximum: CGFloat
  init(width: CGFloat) {
    // Leave room for the Mac map and document minima plus both separators.
    maximum = min(340, width - 320 - 360 - 2 * PaneSplit.gap)
  }
  func width(_ preferred: CGFloat) -> CGFloat {
    maximum < 220 ? 0 : min(maximum, max(220, preferred))
  }
}

private struct OutlineHandle: View {
  let split: OutlineSplit
  @Binding var preferred: Double
  @GestureState private var drag: CGFloat?
  var body: some View {
    let width = split.width(preferred)
    ZStack {
      Rectangle().fill(.separator).frame(width: 1).allowsHitTesting(false)
      if let drag {
        Rectangle().fill(Color.accentColor).frame(width: 2)
          .offset(x: split.width(width + drag) - width).allowsHitTesting(false)
      }
      Color.clear.frame(width: 44, height: 44).contentShape(Rectangle())
        .gesture(DragGesture(minimumDistance: 3, coordinateSpace: .global)
          .updating($drag) { value, state, _ in state = value.translation.width }
          .onEnded { preferred = split.width(width + $0.translation.width) })
        .onTapGesture(count: 2) { preferred = 240 }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Resize outline")
        .accessibilityValue("\(Int(width)) points")
        .accessibilityAdjustableAction { direction in
          switch direction {
          case .increment: preferred = split.width(width + 20)
          case .decrement: preferred = split.width(width - 20)
          @unknown default: break
          }
        }
    }.frame(width: 1)
  }
}

struct NotebookLayoutActions {
  let current: String
  let both: Bool
  let across: Bool
  let canSplit: Bool
  let canStack: Bool
  let viewMode: NotebookViewMode
  let outlineVisible: Bool
  let toggleOutline: () -> Void
  let selectViewMode: (NotebookViewMode) -> Void
  let choose: (String) -> Void
  let restoreStudy: () -> Void
  let toggleDocument: () -> Void
  let swap: () -> Void
  let stack: () -> Void
}

struct NotebookWorkspace<Source: View, Cards: View, Panel: View, Sidebar: View>: View {
  @Binding var mode: String
  let hasSource: Bool
  var findingText: FocusState<Bool>.Binding
  var editingPage: Bool
  var drawing = false
  let revealSource: Int
  let willSwapMap: () -> Void
  @State var showWide = true
  @State var showNarrow = false
  let menuAnchor: NotebookMenuAnchor?
  @ViewBuilder let panel: (NotebookLayoutActions, CGRect, CGSize, CGRect) -> Panel
  @ViewBuilder let source: (Bool, NotebookLayoutActions) -> Source
  @ViewBuilder let cards: (Bool, NotebookLayoutActions) -> Cards
  @ViewBuilder let sidebar: () -> Sidebar
  @State private var outlineWidth = 240.0
  @State private var compactOutline = false
  @AppStorage("documentRight") private var documentRight = true
  @AppStorage("documentBelow") private var documentBelow = false
  @State private var swapRevision = 0
  @State private var lastStudy = "Map"
  @AppStorage("stackNotebookPanes") private var preferStack = false
  @AppStorage("notebookWidthFraction") private var widthFraction = 0.5
  @AppStorage("notebookHeightFraction") private var heightFraction = 0.5

  var body: some View {
    // Read the stored values here so a reset invalidates the layout even
    // when the GeometryReader's size hasn't changed. The grip writes the
    // binding only when the gesture ends.
    let widthRatio = widthFraction
    let heightRatio = heightFraction
    GeometryReader { geometry in
      let size = geometry.size
      let wide = PaneSplit.fits(size, across: true)
      let tall = PaneSplit.fits(size, across: false)
      let three = mode == "Three" && hasSource
      let outlineSplit = OutlineSplit(width: size.width)
      let sidebarWidth = three ? outlineSplit.width(outlineWidth) : 0
      let across = wide && (three || !preferStack || !tall)
      let fraction = across ? $widthFraction : $heightFraction
      let visible = wide ? $showWide : $showNarrow
      let current =
        mode == "Automatic" ? PaneSplit.initialMode(size: size, hasSource: hasSource) : mode
      let reversed = across ? $documentRight : $documentBelow
      let canSplit = hasSource && current != "Read" && (wide || tall)
      let both = canSplit && (visible.wrappedValue || sidebarWidth > 0)
      let showOutline = current == "Outline" || (three && sidebarWidth == 0 && compactOutline)
      // A software keyboard can temporarily leave too little height for
      // stacked panes. Keep the active PDF search visible until submission.
      let reading = current == "Read" || (drawing && !both) || (!canSplit && (findingText.wrappedValue || editingPage))
      let split = PaneSplit(
        size: CGSize(width: size.width - sidebarWidth - (sidebarWidth > 0 ? PaneSplit.gap : 0), height: size.height),
        across: across, fraction: across ? widthRatio : heightRatio, reversed: reversed.wrappedValue,
        minimumDocumentWidth: sidebarWidth > 0 ? 360 : 320
      )
      let actions = NotebookLayoutActions(
        current: current, both: both, across: across, canSplit: canSplit, canStack: both && wide && tall && !three,
        viewMode: reading ? .document : (three ? .three : (both ? .split : .map)),
        outlineVisible: showOutline || sidebarWidth > 0,
        toggleOutline: {
          if three && sidebarWidth == 0 { compactOutline.toggle() }
          else if three || showOutline { mode = "Map" }
          else if both && outlineSplit.width(outlineWidth) > 0 { mode = "Three" }
          else { mode = "Outline" }
        },
        selectViewMode: { choice in
          switch choice {
          case .document: mode = "Read"
          case .split: showWide = true; showNarrow = true; mode = "Map"
          case .three: showWide = true; showNarrow = false; compactOutline = false; mode = "Three"
          case .map: showWide = false; showNarrow = false; mode = "Map"
          }
        },
        choose: { choice in
          if three && choice == "Map" { compactOutline = false } else { mode = choice }
        },
        restoreStudy: { visible.wrappedValue = wide; mode = lastStudy },
        toggleDocument: {
          findingText.wrappedValue = false
          if three && both { mode = showOutline ? "Outline" : "Map" }
          visible.wrappedValue = !both
        },
        swap: {
          if !showOutline { willSwapMap() }
          reversed.wrappedValue.toggle()
          swapRevision += 1
        }, stack: { preferStack.toggle() })
      HStack(spacing: 0) {
        if sidebarWidth > 0 {
          sidebar().frame(width: sidebarWidth).clipped()
          OutlineHandle(split: outlineSplit, preferred: $outlineWidth).zIndex(1)
        }
        NotebookPanes(split: split) {
          if reading || both {
            source(wide, actions).frame(maxWidth: .infinity, maxHeight: .infinity)
              .clipped().contentShape(Rectangle())
              .transformAnchorPreference(key: OptionsAnchor.self, value: .bounds) { $0[.documentPane] = $1 }
          }
          if !reading {
            cards(!showOutline, actions).frame(maxWidth: .infinity, maxHeight: .infinity)
              .environment(\.mapDividerEdge, both && split.reversed ? (across ? .trailing : .bottom) : nil)
              .clipped().contentShape(Rectangle())
          }
        }
        // A pane swap moves the hosted controls to the other side of the
        // window. Refresh their hit regions only on that explicit action.
        .id(swapRevision)
        .overlay(alignment: .topLeading) {
          if both {
            PaneHandle(
              split: split, fraction: fraction,
              hideDocument: {
                findingText.wrappedValue = false
                if three { mode = showOutline ? "Outline" : "Map" }
                visible.wrappedValue = false
              },
              hideCards: {
                lastStudy = current
                mode = "Read"
              }
            ).id(across).allowsHitTesting(!drawing).accessibilityHidden(drawing)
          }
        }
      }.frame(width: size.width, height: size.height, alignment: .topLeading)
      .accessibilityHidden(menuAnchor?.isDocumentPanel == true || (menuAnchor == .document ? (reading || both) : (menuAnchor != nil && !reading)))
      .overlayPreferenceValue(OptionsAnchor.self) { anchors in
        Group {
          if let menuAnchor, let anchor = anchors[menuAnchor] ?? (menuAnchor.isDocumentPanel ? anchors[.settings] : nil) {
            GeometryReader { proxy in
              let document = anchors[.documentPane].map { proxy[$0] } ?? CGRect(origin: .zero, size: proxy.size)
              panel(actions, proxy[anchor], proxy.size, document)
            }
          }
        }
        .allowsHitTesting(menuAnchor != nil)
      }
      .onChange(of: current) { _, value in
        if value != "Read" { lastStudy = value }
      }
      .onChange(of: revealSource) { _, _ in
        if canSplit && wide { visible.wrappedValue = true } else { mode = "Read" }
      }
    }
    .onChange(of: mode) { findingText.wrappedValue = false }
  }
}

// Keep both tabs complete when possible. Longer lists scroll, but even
// their longest tab must leave its title and close button in the viewport.
struct DocumentTabLayout {
  static let target: CGFloat = 44
  static let spacing: CGFloat = 2
  let compact: Bool
  let inset: CGFloat
  let manageWidth: CGFloat
  let labelLimit: CGFloat
  let visibleWidth: CGFloat

  init(width: CGFloat, count: Int) {
    let multiple = count > 1
    let actions = Self.target * (multiple ? 2 : 1)
    let fullManage: CGFloat = 80
    let normalTab = 96 + Self.target
    compact = multiple && width < 2 * normalTab + Self.spacing + actions + fullManage + 16
    inset = compact ? 2 : 8
    manageWidth = compact ? Self.target : fullManage
    visibleWidth = max(0, width - actions - manageWidth - 2 * inset)
    let perTab = count == 2 ? floor((visibleWidth - Self.spacing) / 2) : visibleWidth
    labelLimit = max(Self.target, perTab - (multiple ? Self.target : 0))
  }

  var showsFormat: Bool { labelLimit >= 88 }
  var labelInset: CGFloat { labelLimit >= 96 ? 8 : 2 }
}

// System menus truncate common title prefixes before the volume number.
struct DocumentTabPicker: View {
  let books: [Document]
  let selected: UUID
  let select: (Document) -> Void

  var body: some View {
    VStack(alignment: .leading, spacing: 0) {
      Text("Study Documents (\(books.count))").font(.caption.weight(.semibold))
        .foregroundStyle(.secondary).padding(.horizontal, 12).padding(.vertical, 8)
      Divider()
      ViewThatFits(in: .vertical) {
        rows.fixedSize(horizontal: false, vertical: true)
        ScrollViewReader { proxy in
          ScrollView { rows }
            .onAppear { proxy.scrollTo(selected, anchor: .center) }
        }
      }
    }.font(.subheadline).buttonStyle(.plain)
  }

  private var rows: some View {
    VStack(spacing: 0) {
      ForEach(books) { book in
        let active = book.id == selected
        Button { select(book) } label: {
          HStack(spacing: 10) {
            Image(systemName: active ? "checkmark" : DocumentFormatStyle(book.documentType).symbol)
              .frame(width: 18).foregroundStyle(active ? Color.accentColor : .secondary)
            Text(book.title).multilineTextAlignment(.leading).fixedSize(horizontal: false, vertical: true)
          }
          .padding(.horizontal, 12).padding(.vertical, 6)
          .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
          .background(active ? Color.accentColor.opacity(0.1) : Color.clear)
          .contentShape(Rectangle())
        }
        .accessibilityLabel(book.title).accessibilityAddTraits(active ? .isSelected : [])
        .id(book.id)
      }
    }
  }
}

// Split each gap between the adjacent buttons. This keeps Mac icon
// centers while making the entire row tappable on a touch screen.
struct NotebookToolbarLayout {
  static let compactInset: CGFloat = 6
  let inset: CGFloat
  let available: CGFloat
  let width: CGFloat

  init(pane: CGFloat, slots: Int, study: Bool) {
    let edge = MarginNoteTheme.Toolbar.studyInset
    let gap = MarginNoteTheme.Toolbar.studySpacing(available: pane - 2 * edge)
    inset = study ? edge - gap / 2 : Self.compactInset
    available = max(0, pane - 2 * inset)
    width = min(MarginNoteTheme.Toolbar.toolWidth + MarginNoteTheme.topToolbarButtonSpacing,
                available / CGFloat(max(1, slots)))
  }
}

struct NotebookToolbar<Content: View>: View {
  let slots: Int
  var study = false
  @ViewBuilder let content: (_ buttonWidth: CGFloat, _ available: CGFloat) -> Content
  @Environment(\.colorScheme) private var scheme

  var body: some View {
    GeometryReader { geometry in
      let row = NotebookToolbarLayout(pane: geometry.size.width, slots: slots, study: study)
      HStack(spacing: 0) { content(row.width, row.available) }
        .buttonStyle(.plain)
        .padding(.horizontal, row.inset)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
    .frame(height: MarginNoteTheme.topToolbarHeight)
    .background(scheme == .dark ? Color(uiColor: .secondarySystemBackground) : MarginNoteTheme.headerBarBackground)
    .overlay(alignment: .bottom) {
      Rectangle().fill(scheme == .dark ? Color(uiColor: .separator) : MarginNoteTheme.separatorColor).frame(height: 0.5)
    }
  }
}

struct PaneTool: View {
  enum Style {
    case annotation, back, history, study, share, pageNumber, search, contents
    case bibliography, bookmark, disclosure, appearance, options

    var size: CGFloat {
      switch self {
      case .share: 12
      case .pageNumber: 15
      case .bibliography: 14
      case .disclosure: 8
      default: MarginNoteTheme.Toolbar.iconSize
      }
    }

    var box: CGFloat {
      switch self {
      case .pageNumber: 28
      case .search, .contents, .bibliography, .bookmark, .disclosure: 24
      default: 26
      }
    }

    func weight(selected: Bool) -> Font.Weight {
      switch self {
      case .back: .semibold
      case .study, .share, .search: selected ? .bold : .regular
      case .annotation, .contents: selected ? .semibold : .regular
      case .disclosure: .bold
      case .appearance: .medium
      default: .regular
      }
    }
  }

  let title: String
  let icon: String
  let width: CGFloat
  var style: Style = .annotation
  var selected = false
  let action: () -> Void
  @Environment(\.isEnabled) private var enabled
  @Environment(\.colorScheme) private var scheme
  private var tint: Color {
    if !enabled { return Color.secondary.opacity(0.35) }
    if selected { return style == .pageNumber ? .accentColor : MarginNoteTheme.Toolbar.selection }
    switch style {
    case .back, .history: return .primary
    case .study, .share: return .secondary
    default: return scheme == .dark ? Color.primary.opacity(0.75) : Color(white: style == .disclosure ? 0.45 : 0.35)
    }
  }
  private var highlight: Color {
    guard selected, style != .bookmark, style != .disclosure else { return .clear }
    return tint.opacity(style == .annotation || style == .study || style == .share ? 0.15 : 0.12)
  }
  var body: some View {
    Button(action: action) {
      Image(systemName: icon)
        .font(.system(size: style.size, weight: style.weight(selected: selected)))
        .foregroundStyle(tint)
        .offset(y: style == .share ? -0.5 : 0)
        .frame(width: min(width, style.box), height: style.box)
        .background(highlight, in: RoundedRectangle(cornerRadius: 4))
        .frame(width: width, height: MarginNoteTheme.topToolbarHeight)
        .contentShape(Rectangle())
    }.accessibilityLabel(title).accessibilityIdentifier(title)
      .accessibilityAddTraits(selected ? .isSelected : []).help(title)
  }
}
