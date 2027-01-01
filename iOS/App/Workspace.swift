import SwiftUI

extension EnvironmentValues {
  @Entry var mapScrollbarClearance = MapScrollbars.Clearance()
  @Entry var mapGripFrame = CGRect.null
  @Entry var pdfGrip: PDFPaneGrip? = nil
}

// The PDF fills the pane below the tabs. Resolve the grip in that viewport
// at layout time so scrolling the document never changes SwiftUI state.
enum PDFPaneGrip: Equatable {
  case side(height: CGFloat, leading: Bool, restore: Bool)
  case bottom

  func frame(in bounds: CGRect) -> CGRect {
    let size = NotebookDivider.touchSize
    switch self {
    case .side(let height, let leading, let restore):
      let header = height - bounds.height
      guard let center = NotebookDivider.gripCenter(height: height, below: header) else { return .null }
      let width = restore ? size : NotebookDivider.reach
      return CGRect(x: leading ? bounds.minX : bounds.maxX - width,
                    y: bounds.minY + center - header - size / 2, width: width, height: size)
    case .bottom:
      return CGRect(x: bounds.midX - NotebookDivider.reach, y: bounds.maxY - size / 2,
                    width: 2 * NotebookDivider.reach, height: size / 2)
    }
  }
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

  func pdfGrip(height: CGFloat, both: Bool, restore: Bool) -> PDFPaneGrip? {
    guard both || restore else { return nil }
    // In a lower document pane the header already separates the PDF from the divider.
    if !across { return reversed ? nil : .bottom }
    return .side(height: height, leading: reversed, restore: restore)
  }

  func documentDelta(_ translation: CGFloat) -> CGFloat { reversed ? -translation : translation }

  func moved(_ delta: CGFloat) -> CGFloat {
    min(available - minimum, max(documentMinimum, document + delta))
  }

  func fraction(after delta: CGFloat) -> Double {
    available > 0 ? moved(delta) / available : 0.5
  }
}

// Resolve the real tab edge after Find wraps or the keyboard resizes the panes.
struct DocumentTabBottom: PreferenceKey {
  static var defaultValue: Anchor<CGPoint>? { nil }
  static func reduce(value: inout Anchor<CGPoint>?, nextValue: () -> Anchor<CGPoint>?) {
    value = nextValue() ?? value
  }
}

extension NotebookDivider {
  // Leave the lower corner of a short landscape canvas free for its overview.
  static func centerY(height: CGFloat) -> CGFloat {
    let clearance = MapControlMetrics.leading + OverviewProjection.size.height + touchSize / 2 + MapCornerLayout.gap
    return min(height * heightFraction, max(height / 2, height - clearance))
  }

  static func gripCenter(height: CGFloat, below header: CGFloat) -> CGFloat? {
    guard height - header >= touchSize else { return nil }
    return min(height - touchSize / 2, max(centerY(height: height), header + touchSize / 2))
  }

  static func scrollClearance(height: CGFloat, across: Bool) -> MapScrollbars.Clearance {
    if !across { return .init(belowHorizontal: 56) }
    return .init(belowVertical: height - centerY(height: height) + touchSize / 2 + MapCornerLayout.gap)
  }

  static func tappedSide(x: CGFloat) -> Bool? {
    if x < touchSize { return true }
    if x >= touchSize + 2 * halfGap { return false }
    return nil
  }
}

// Only the grip reads the live drag. PDFKit and the map resize once on release.
private struct PaneHandle: View {
  let split: PaneSplit
  let tabs: Anchor<CGPoint>?
  @Binding var gripFrame: CGRect
  @Binding var fraction: Double
  @State private var toolbarCutouts: [String: NotebookDivider.FloatingToolbarCutout] = [:]
  let hideDocument: () -> Void
  let hideCards: () -> Void
  @GestureState private var translation: CGFloat?
  @Environment(\.colorScheme) private var scheme

  private func collapse(_ leading: Bool) {
    if leading != split.reversed { hideDocument() } else { hideCards() }
  }

  private func arrowTarget(_ leading: Bool) -> some View {
    Color.clear
      .frame(width: NotebookDivider.touchSize, height: NotebookDivider.touchSize)
      .accessibilityElement(children: .ignore)
      .accessibilityLabel(leading != split.reversed ? "Collapse document" : "Collapse study pane")
      .accessibilityAddTraits(.isButton)
      .accessibilityAction { collapse(leading) }
      .offset(x: (leading ? -1 : 1) * (NotebookDivider.touchSize / 2 + NotebookDivider.halfGap))
  }

  private func grip(hitMask: NotebookDivider.FloatingToolbarCutoutShape) -> some View {
    let across = split.across
    let drag = DragGesture(minimumDistance: 3, coordinateSpace: .global)
      .updating($translation) { value, state, _ in
        state = across ? value.translation.width : value.translation.height
      }.onEnded { value in
        fraction = split.fraction(after: split.documentDelta(
          across ? value.translation.width : value.translation.height))
      }
    let equal = TapGesture(count: 2).onEnded { fraction = 0.5 }
    let tap = SpatialTapGesture().onEnded { value in
      if let leading = NotebookDivider.tappedSide(x: value.location.x) { collapse(leading) }
    }
    return ZStack {
      NotebookDivider.pill {
        NotebookDivider.arrow(across ? "chevron.left" : "chevron.up").frame(width: 20, height: 26)
      } trailing: {
        NotebookDivider.arrow(across ? "chevron.right" : "chevron.down").frame(width: 20, height: 26)
      }
      .accessibilityHidden(true)
      arrowTarget(true)
      arrowTarget(false)
      Color.clear.frame(width: NotebookDivider.touchSize, height: NotebookDivider.touchSize)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Resize panes")
        .accessibilityIdentifier(across ? "divider.sideBySide" : "divider.stacked")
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
    }
    .frame(width: 2 * NotebookDivider.reach, height: NotebookDivider.touchSize)
    // Apply the cutout only to hit-testing before the gesture so the pill
    // artwork stays completely intact while nearby floating toolbar buttons
    // (such as Edit Note) receive every tap.
    .contentShape(hitMask, eoFill: true)
    // Every point on the pill can begin a resize. A double tap must win
    // over either single-tap action, even if it lands on a chevron.
    .gesture(drag.exclusively(before: equal.exclusively(before: tap)))
  }

  var body: some View {
    let across = split.across
    let center = split.divider + PaneSplit.gap / 2
    let preview = split.documentDelta(
      split.moved(split.documentDelta(translation ?? 0)) - split.document)
    GeometryReader { proxy in
      let x = across ? center : proxy.size.width / 2
      let y = across ? NotebookDivider.gripCenter(height: proxy.size.height, below: tabs.map { proxy[$0].y } ?? 0) : center
      ZStack(alignment: .topLeading) {
        Rectangle().fill(scheme == .dark ? Color(uiColor: .separator) : MarginNoteTheme.separatorColor)
          .frame(width: across ? PaneSplit.gap : proxy.size.width, height: across ? proxy.size.height : PaneSplit.gap)
          .offset(x: across ? split.divider : 0, y: across ? 0 : split.divider)
          .allowsHitTesting(false)
        if translation != nil {
          Rectangle().fill(Color.accentColor.opacity(0.85))
            .frame(width: across ? 2 : proxy.size.width, height: across ? proxy.size.height : 2)
            .shadow(color: .black.opacity(0.18), radius: 2)
            .offset(x: across ? center + preview - 1 : 0, y: across ? 0 : center + preview - 1)
            .allowsHitTesting(false)
        }
        if let y {
          // Measure the settled hit area. Only the inner preview moves
          // while dragging, so neither pane observes the live translation.
          let cutoutPadding: CGFloat = 18
          let localCutouts: [NotebookDivider.FloatingToolbarCutout] = gripFrame.isNull ? [] : toolbarCutouts.values.map {
            NotebookDivider.FloatingToolbarCutout(
              rect: $0.rect.offsetBy(dx: -gripFrame.minX, dy: -gripFrame.minY)
                .insetBy(dx: -cutoutPadding, dy: -cutoutPadding),
              cornerRadius: $0.cornerRadius + 14
            )
          }
          let gripMask = NotebookDivider.FloatingToolbarCutoutShape(cutouts: localCutouts)
          grip(hitMask: gripMask)
            .offset(x: across ? preview : 0, y: across ? 0 : preview)
            .frame(width: 2 * NotebookDivider.reach, height: NotebookDivider.touchSize)
            .onGeometryChange(for: CGRect.self) { $0.frame(in: .global) } action: { gripFrame = $0 }
            .offset(x: x - NotebookDivider.reach, y: y - NotebookDivider.touchSize / 2)
        } else {
          Color.clear.allowsHitTesting(false).onAppear { gripFrame = .null }
        }
      }
    }
    .onReceive(NotificationCenter.default.publisher(for: NotebookDivider.FloatingToolbarOverlay.frameDidChange)) { note in
      guard let source = note.userInfo?["source"] as? String,
            let frame = note.userInfo?["frame"] as? CGRect else { return }
      let radius = (note.userInfo?["radius"] as? CGFloat) ?? 10
      let overlaps = !gripFrame.isNull && !frame.isNull && !frame.isEmpty
        && gripFrame.insetBy(dx: -24, dy: -24).intersects(frame)
      if overlaps {
        let next = NotebookDivider.FloatingToolbarCutout(rect: frame, cornerRadius: radius)
        if toolbarCutouts[source] != next {
          toolbarCutouts[source] = next
        }
      } else if toolbarCutouts[source] != nil {
        toolbarCutouts.removeValue(forKey: source)
      }
    }
  }
}

private struct PaneRestore: View {
  let leading: Bool
  let tabs: Anchor<CGPoint>?
  @Binding var gripFrame: CGRect
  let restore: () -> Void

  var body: some View {
    GeometryReader { proxy in
      let size = NotebookDivider.touchSize
      if let y = NotebookDivider.gripCenter(height: proxy.size.height, below: tabs.map { proxy[$0].y } ?? 0) {
        Button(action: restore) {
          NotebookDivider.restore(leading: leading)
            .frame(width: size, height: size, alignment: leading ? .leading : .trailing)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel("Restore Split View")
        .simultaneousGesture(DragGesture(minimumDistance: 8).onEnded { value in
          if (leading ? value.translation.width : -value.translation.width) >= 8 { restore() }
        })
        .onGeometryChange(for: CGRect.self) { $0.frame(in: .global) } action: { gripFrame = $0 }
        .offset(x: leading ? 0 : proxy.size.width - size, y: y - size / 2)
      } else {
        Color.clear.allowsHitTesting(false).onAppear { gripFrame = .null }
      }
    }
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

extension NotebookViewMode {
  // Map is the study pane for both Split and MindMap Only. The visible
  // pane flags distinguish them independently of the window's current size.
  var paneMode: String {
    switch self {
    case .document: "Read"
    case .three: "Three"
    case .map, .split: "Map"
    }
  }
}

struct NotebookLayoutActions {
  enum OutlineAction { case toggleCompact, returnToMap, showSidebar, showList }
  let current: String
  let both: Bool
  let across: Bool
  let canSplit: Bool
  let canStack: Bool
  let viewMode: NotebookViewMode
  let outlineVisible: Bool
  let outlineAction: OutlineAction
  let toggleOutline: () -> Void
  let selectViewMode: (NotebookViewMode) -> Void
  let choose: (String) -> Void
  let restoreStudy: () -> Void
  let toggleDocument: () -> Void
  let swapRevision: Int
  let swap: () -> Void
  let stack: () -> Void
}

// Register once on the workspace. Either toolbar can disappear, including
// while an iPad changes size or an iPhone switches to a single pane.
private struct NotebookViewShortcuts: View {
  let layout: NotebookLayoutActions
  let hasSource: Bool

  var body: some View {
    VStack {
      ForEach(NotebookViewMode.available(hasDocument: hasSource), id: \.self) { choice in
        Button(choice.rawValue) { layout.selectViewMode(choice) }
          .keyboardShortcut(choice.shortcut)
      }
      Button(layout.outlineVisible ? "Hide Outline" : "Show Outline", action: layout.toggleOutline)
        .keyboardShortcut(NotebookViewMode.outlineShortcut)
        // The label stays "Show Outline" when entering compact Three View.
        // Refresh the registered command when its destination changes.
        .id(layout.outlineAction)
    }
    .frame(width: 0, height: 0).clipped().opacity(0)
    .allowsHitTesting(false).accessibilityHidden(true)
  }
}

struct NotebookWorkspace<Source: View, Cards: View, Panel: View, Sidebar: View>: View {
  @Binding var mode: String
  let hasSource: Bool
  var findingText: FocusState<Bool>.Binding
  var editingPage: Bool
  var drawing = false
  let closeTransientMenu: () -> Void
  var allowViewShortcuts = true
  let revealSource: Int
  var revealSplit: Int = 0
  @State var showWide = true
  @State var showNarrow = false
  let menuAnchor: NotebookMenuAnchor?
  @ViewBuilder let panel: (NotebookLayoutActions, CGRect, CGRect) -> Panel
  @ViewBuilder let source: (Bool, NotebookLayoutActions) -> Source
  @ViewBuilder let cards: (Bool, NotebookLayoutActions) -> Cards
  @ViewBuilder let sidebar: () -> Sidebar
  @State private var outlineWidth = 240.0
  @State private var compactOutline = false
  @State private var gripFrame = CGRect.null
  @AppStorage("documentRight") private var documentRight = true
  @AppStorage("documentBelow") private var documentBelow = false
  @State private var swapRevision = 0
  @State private var lastStudy = "Map"
  @AppStorage("stackNotebookPanes") private var preferStack = false
  @AppStorage("notebookWidthFraction") private var widthFraction = 0.5
  @AppStorage("notebookHeightFraction") private var heightFraction = 0.5

  private func remember(_ choice: NotebookViewMode) {
    choice.remember(in: LibraryStorage.current.defaults)
  }

  private func selectViewMode(_ choice: NotebookViewMode) {
    remember(choice)
    if choice != .document {
      showWide = choice != .map
      showNarrow = choice == .split
      compactOutline = false
    }
    mode = choice.paneMode
  }

  var body: some View {
    // Read the stored values here so a reset invalidates the layout even
    // when the GeometryReader's size hasn't changed. The grip writes the
    // binding only when the gesture ends.
    let widthRatio = widthFraction
    let heightRatio = heightFraction
    let shortcutsEnabled = allowViewShortcuts && !drawing && !editingPage && !findingText.wrappedValue && menuAnchor == nil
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
      let outlineAction: NotebookLayoutActions.OutlineAction =
        if three && sidebarWidth == 0 { .toggleCompact }
        else if three || showOutline { .returnToMap }
        else if both && outlineSplit.width(outlineWidth) > 0 { .showSidebar }
        else { .showList }
      // A software keyboard can temporarily leave too little height for
      // stacked panes. Keep the active PDF search visible until submission.
      let reading = current == "Read" || (drawing && !both) || (!canSplit && (findingText.wrappedValue || editingPage))
      let split = PaneSplit(
        size: CGSize(width: size.width - sidebarWidth - (sidebarWidth > 0 ? PaneSplit.gap : 0), height: size.height),
        across: across, fraction: across ? widthRatio : heightRatio, reversed: reversed.wrappedValue,
        minimumDocumentWidth: sidebarWidth > 0 ? 360 : 320
      )
      let showRestore = !reading && !both && across && hasSource && !drawing && !findingText.wrappedValue && !editingPage
      let pdfGrip = split.pdfGrip(height: size.height, both: both, restore: showRestore)
      let clearance = (both || showRestore) && split.reversed
        ? NotebookDivider.scrollClearance(height: size.height, across: across) : MapScrollbars.Clearance()
      let actions = NotebookLayoutActions(
        current: current, both: both, across: across, canSplit: canSplit, canStack: both && wide && tall && !three,
        viewMode: reading ? .document : (three ? .three : (both ? .split : .map)),
        outlineVisible: showOutline || sidebarWidth > 0,
        outlineAction: outlineAction,
        toggleOutline: {
          switch outlineAction {
          case .toggleCompact: compactOutline.toggle()
          case .returnToMap:
            if three { remember(both ? .split : .map) }
            mode = "Map"
          case .showSidebar:
            remember(.three)
            mode = "Three"
          case .showList: mode = "Outline"
          }
        },
        selectViewMode: selectViewMode,
        choose: { choice in
          if three && choice == "Map" { compactOutline = false } else { mode = choice }
        },
        restoreStudy: {
          visible.wrappedValue = wide
          mode = lastStudy
          remember(lastStudy == "Three" ? .three : (wide ? .split : .map))
        },
        toggleDocument: {
          findingText.wrappedValue = false
          if three && both { mode = showOutline ? "Outline" : "Map" }
          visible.wrappedValue = !both
          remember(both ? .map : (three ? .three : .split))
        },
        swapRevision: swapRevision,
        swap: {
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
              .environment(\.pdfGrip, pdfGrip)
              .clipped().contentShape(Rectangle())
              .transformAnchorPreference(key: OptionsAnchor.self, value: .bounds) { $0[.documentPane] = $1 }
          }
          if !reading {
            cards(!showOutline, actions).frame(maxWidth: .infinity, maxHeight: .infinity)
              .transformAnchorPreference(key: OptionsAnchor.self, value: .bounds) { $0[.studyPane] = $1 }
              .environment(\.mapScrollbarClearance, clearance)
              .environment(\.mapGripFrame, both || showRestore ? gripFrame : .null)
              .clipped().contentShape(Rectangle())
          }
        }
        .overlayPreferenceValue(DocumentTabBottom.self) { tabs in
          if both {
            PaneHandle(
              split: split, tabs: tabs, gripFrame: $gripFrame, fraction: fraction,
              hideDocument: {
                findingText.wrappedValue = false
                if three { mode = showOutline ? "Outline" : "Map" }
                visible.wrappedValue = false
                remember(.map)
              },
              hideCards: {
                lastStudy = current
                selectViewMode(.document)
              }
            ).id(across).id(swapRevision)
              .allowsHitTesting(!drawing).accessibilityHidden(drawing)
          } else if showRestore {
            PaneRestore(leading: reading == split.reversed, tabs: tabs, gripFrame: $gripFrame) {
              visible.wrappedValue = true
              if reading { mode = lastStudy }
              remember(reading && lastStudy == "Three" ? .three : .split)
            }
          }
        }
      }.frame(width: size.width, height: size.height, alignment: .topLeading)
      .background {
        if shortcutsEnabled {
          NotebookViewShortcuts(layout: actions, hasSource: hasSource)
        }
      }
      .disabled(menuAnchor == .pdfNote)
      .accessibilityHidden(menuAnchor == .pdfNote || menuAnchor?.isDocumentPanel == true || (menuAnchor?.isDocumentMenu == true ? (reading || both) : (menuAnchor != nil && !reading)))
      .overlayPreferenceValue(OptionsAnchor.self) { anchors in
        let anchor = menuAnchor.flatMap { anchors[$0] ?? ($0.isDocumentPanel ? anchors[.settings] : nil) }
        TransientOverlay(presented: menuAnchor != nil && anchor != nil) {
          if let menuAnchor, let anchor {
            GeometryReader { proxy in
              let pane: NotebookMenuAnchor = menuAnchor == .settings || menuAnchor == .share ? .studyPane : .documentPane
              let bounds = anchors[pane].map { proxy[$0] } ?? CGRect(origin: .zero, size: proxy.size)
              panel(actions, proxy[anchor], bounds)
                .environment(\.pdfGrip, pdfGrip)
            }
          }
        }
      }
      // When shrinking hides a pane, its menu can lose its anchor while
      // continuing to disable input. Keep the mode and preferred sizes intact.
      .onChange(of: [wide, tall, outlineSplit.width(outlineWidth) > 0]) { _, _ in
        if menuAnchor != nil { closeTransientMenu() }
        if sidebarWidth > 0 { compactOutline = false }
      }
      .onChange(of: current) { _, value in
        if value != "Read" { lastStudy = value }
      }
      .onChange(of: revealSource) { _, _ in
        // A stacked split already shows the source. Keep its selected
        // card and viewport visible just as in the side-by-side layout.
        guard !both else { return }
        if canSplit && wide { visible.wrappedValue = true } else { mode = "Read" }
      }
      .onChange(of: revealSplit) { _, _ in
        selectViewMode(.split)
      }
    }
    .preference(key: LibraryCommandsSuspended.self, value: !shortcutsEnabled)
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
  let availableHeight: CGFloat
  let select: (Document) -> Void
  let manage: (() -> Void)?
  @State private var contentHeight: CGFloat = 0
  @State private var headerHeight: CGFloat = 0

  var body: some View {
    VStack(alignment: .leading, spacing: 0) {
      if manage == nil {
        Text("Study Documents (\(books.count))").font(.caption.weight(.semibold))
          .foregroundStyle(.secondary).padding(.horizontal, 12).padding(.vertical, 8)
          .frame(maxWidth: .infinity, alignment: .leading)
          .overlay(alignment: .bottom) { Divider() }
          .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { headerHeight = $0 }
      }
      ScrollViewReader { proxy in
        ScrollView {
          rows.onGeometryChange(for: CGFloat.self) { $0.size.height } action: { contentHeight = $0 }
        }
        .scrollBounceBehavior(.basedOnSize)
        .frame(height: min(contentHeight, max(0, availableHeight - headerHeight)))
        .task(id: contentHeight) {
          guard contentHeight > availableHeight - headerHeight else { return }
          await Task.yield()
          if !Task.isCancelled { proxy.scrollTo(selected, anchor: .center) }
        }
      }
    }.font(.subheadline).buttonStyle(.plain)
  }

  private var rows: some View {
    VStack(spacing: 0) {
      ForEach(books) { book in
        let active = book.id == selected
        Button { select(book) } label: {
          HStack(spacing: manage == nil ? 10 : 4) {
            if manage == nil || active {
              Image(systemName: active ? "checkmark" : DocumentFormatStyle(book.documentType).symbol)
                .frame(width: 18).foregroundStyle(active ? Color.accentColor : .secondary)
            }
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
      if let manage {
        Divider()
        Button(action: manage) {
          Text("Manage Documents…")
            .padding(.horizontal, 12).padding(.vertical, 6)
            .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
            .contentShape(Rectangle())
        }
      }
    }
  }
}

// Split each gap between the adjacent buttons so the entire row is
// comfortably tappable on touch screens.
struct NotebookToolbarLayout {
  static let compactInset: CGFloat = 6
  static let barHeight: CGFloat = 48
  static let maxButtonWidth: CGFloat = 44
  let inset: CGFloat
  let available: CGFloat
  let width: CGFloat

  init(pane: CGFloat, slots: Int, study: Bool) {
    inset = Self.compactInset
    available = max(0, pane - 2 * inset)
    width = min(Self.maxButtonWidth, available / CGFloat(max(1, slots)))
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
    .frame(height: NotebookToolbarLayout.barHeight)
    // The system multitasking control can intercept taps on the adjacent
    // Settings and Hand controls at the split, even with status bars hidden.
    .padding(.top, UIDevice.current.userInterfaceIdiom == .pad ? 12 : 0)
    .background(scheme == .dark ? Color(uiColor: .secondarySystemBackground) : MarginNoteTheme.headerBarBackground)
    .overlay(alignment: .bottom) {
      Rectangle().fill(scheme == .dark ? Color(uiColor: .separator) : MarginNoteTheme.separatorColor).frame(height: 0.5)
    }
  }
}

struct PaneTool: View {
  enum Style {
    case annotation, back, history, study, share, pageNumber, search, contents
    case bibliography, bookmark, disclosure, appearance, viewMode, options

    var size: CGFloat {
      switch self {
      case .share: 16
      case .pageNumber: 18
      case .bibliography: 17
      case .disclosure: 11
      default: 17
      }
    }

    var box: CGFloat {
      switch self {
      case .disclosure: 24
      default: 34
      }
    }

    func weight(selected: Bool) -> Font.Weight {
      switch self {
      case .back: .semibold
      case .study, .share, .search: selected ? .bold : .regular
      case .annotation, .contents: selected ? .semibold : .regular
      case .disclosure: .bold
      case .appearance, .viewMode: .medium
      default: .regular
      }
    }
  }

  let title: String
  let icon: String
  let width: CGFloat
  var style: Style = .annotation
  var selected = false
  var menuBadge = false
  let action: () -> Void
  @Environment(\.isEnabled) private var enabled
  @Environment(\.colorScheme) private var scheme
  private var tint: Color {
    if !enabled { return Color.secondary.opacity(0.35) }
    if selected { return style == .pageNumber ? .accentColor : MarginNoteTheme.Toolbar.selection }
    switch style {
    case .back, .history: return .primary
    case .study, .share: return .secondary
    default: return scheme == .dark ? Color.primary.opacity(0.82) : Color(white: style == .disclosure ? 0.42 : 0.30)
    }
  }
  private var highlight: Color {
    guard selected, style != .bookmark, style != .disclosure else { return .clear }
    return tint.opacity(style == .annotation || style == .study || style == .share ? 0.15 : 0.12)
  }
  var body: some View {
    Button(action: action) {
      ZStack(alignment: .bottomTrailing) {
        Image(systemName: icon)
          .font(.system(size: style.size, weight: style.weight(selected: selected)))
          .foregroundStyle(tint)
          .offset(y: style == .share ? -0.5 : 0)
          .frame(width: min(width, style.box), height: style.box)
        if menuBadge {
          Image(systemName: "chevron.down")
            .font(.system(size: 7, weight: .bold))
            .foregroundStyle(tint.opacity(0.85))
            .padding(.trailing, 2)
            .padding(.bottom, 2)
        }
      }
      .background(highlight, in: RoundedRectangle(cornerRadius: 7))
      .motionAnimation(MotionTokens.micro, value: selected)
      .frame(width: width, height: NotebookToolbarLayout.barHeight)
      .contentShape(Rectangle())
    }.hoverEffect(.highlight)
      .accessibilityLabel(title).accessibilityIdentifier(title)
      .accessibilityAddTraits(selected ? .isSelected : []).help(title)
  }
}
