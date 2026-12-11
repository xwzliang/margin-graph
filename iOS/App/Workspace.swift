import SwiftUI

// Measure the actual notebook window, including Split View and Stage Manager.
struct PaneSplit {
  static let gap: CGFloat = 1
  let across: Bool
  let available: CGFloat
  let minimum: CGFloat
  let document: CGFloat
  let reversed: Bool

  static func initialMode(size: CGSize, hasSource: Bool) -> String {
    guard hasSource else { return "Outline" }
    return fits(size, across: true) ? "Map" : "Read"
  }

  static func fits(_ size: CGSize, across: Bool) -> Bool {
    across ? size.width >= 2 * 320 + gap : size.height >= 2 * 230 + gap
  }

  init(size: CGSize, across: Bool, fraction: Double, reversed: Bool = false) {
    self.reversed = reversed
    self.across = across
    available = max(0, (across ? size.width : size.height) - Self.gap)
    minimum = min(available / 2, across ? 320 : 230)
    document = min(
      available - minimum, max(minimum, available * (fraction.isFinite ? fraction : 0.5)))
  }

  var divider: CGFloat { reversed ? available - document : document }
  var documentStart: CGFloat { reversed ? divider + Self.gap : 0 }
  var cardsStart: CGFloat { reversed ? 0 : divider + Self.gap }

  func documentDelta(_ translation: CGFloat) -> CGFloat { reversed ? -translation : translation }

  func moved(_ delta: CGFloat) -> CGFloat {
    min(available - minimum, max(minimum, document + delta))
  }

  func fraction(after delta: CGFloat) -> Double {
    available > 0 ? moved(delta) / available : 0.5
  }
}

// Only this overlay reads the live drag. PDFKit and the map receive new
// dimensions once on release. GestureState also clears on cancellation.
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
              fraction = split.fraction(
                after: split.documentDelta(
                  across ? value.translation.width : value.translation.height))
            }
        )
        .onTapGesture(count: 2) { fraction = 0.5 }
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

struct NotebookLayoutActions {
  let current: String
  let both: Bool
  let across: Bool
  let canSplit: Bool
  let canStack: Bool
  let choose: (String) -> Void
  let restoreStudy: () -> Void
  let toggleDocument: () -> Void
  let swap: () -> Void
  let stack: () -> Void
}

struct NotebookWorkspace<Source: View, Cards: View, Panel: View>: View {
  @Binding var mode: String
  let hasSource: Bool
  var findingText: FocusState<Bool>.Binding
  let revealSource: Int
  @State var showWide = true
  @State var showNarrow = false
  let menuAnchor: NotebookMenuAnchor?
  @ViewBuilder let panel: (NotebookLayoutActions, CGRect, CGSize) -> Panel
  @ViewBuilder let source: (Bool, NotebookLayoutActions) -> Source
  @ViewBuilder let cards: (Bool, NotebookLayoutActions) -> Cards
  @AppStorage("documentRight") private var documentRight = true
  @AppStorage("documentBelow") private var documentBelow = false
  @State private var lastStudy = "Map"
  @AppStorage("stackNotebookPanes") private var preferStack = false
  @AppStorage("notebookWidthFraction") private var widthFraction = 0.5
  @AppStorage("notebookHeightFraction") private var heightFraction = 0.5

  var body: some View {
    GeometryReader { geometry in
      let size = geometry.size
      let wide = PaneSplit.fits(size, across: true)
      let tall = PaneSplit.fits(size, across: false)
      let across = wide && (!preferStack || !tall)
      let fraction = across ? $widthFraction : $heightFraction
      let visible = wide ? $showWide : $showNarrow
      let current =
        mode == "Automatic" ? PaneSplit.initialMode(size: size, hasSource: hasSource) : mode
      let reversed = across ? $documentRight : $documentBelow
      let canSplit = hasSource && current != "Read" && (wide || tall)
      let both = canSplit && visible.wrappedValue
      // A software keyboard can temporarily leave too little height for
      // stacked panes. Keep the active PDF search visible until submission.
      let reading = current == "Read" || (!canSplit && findingText.wrappedValue)
      let split = PaneSplit(
        size: size, across: across, fraction: fraction.wrappedValue, reversed: reversed.wrappedValue
      )
      let actions = NotebookLayoutActions(
        current: current, both: both, across: across, canSplit: canSplit, canStack: both && wide && tall,
        choose: { mode = $0 },
        restoreStudy: { visible.wrappedValue = wide; mode = lastStudy },
        toggleDocument: { findingText.wrappedValue = false; visible.wrappedValue.toggle() },
        swap: { reversed.wrappedValue.toggle() }, stack: { preferStack.toggle() })
      ZStack(alignment: .topLeading) {
        NotebookPanes(split: split) {
          if reading || both {
            source(wide, actions).frame(maxWidth: .infinity, maxHeight: .infinity)
              .clipped().contentShape(Rectangle())
          }
          if !reading {
            cards(current == "Map", actions).frame(maxWidth: .infinity, maxHeight: .infinity)
              .clipped().contentShape(Rectangle())
          }
        }
        if both {
          PaneHandle(
            split: split, fraction: fraction,
            hideDocument: {
              findingText.wrappedValue = false
              visible.wrappedValue = false
            },
            hideCards: {
              lastStudy = current
              mode = "Read"
            }
          ).id(across)
        }
      }.frame(width: size.width, height: size.height, alignment: .topLeading)
      .accessibilityHidden(menuAnchor == .document ? (reading || both) : (menuAnchor != nil && !reading))
      .overlayPreferenceValue(OptionsAnchor.self) { anchors in
        if let menuAnchor, let anchor = anchors[menuAnchor] {
          GeometryReader { proxy in panel(actions, proxy[anchor], proxy.size) }
        }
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

// One row per pane. Use Mac icon spacing when it fits and give adjacent
// controls the available width in the smallest supported split.
struct NotebookToolbar<Content: View>: View {
  let slots: Int
  @ViewBuilder let content: (_ buttonWidth: CGFloat, _ available: CGFloat) -> Content
  @Environment(\.colorScheme) private var scheme

  var body: some View {
    GeometryReader { geometry in
      let width = max(0, geometry.size.width - 12)
      HStack(spacing: 0) { content(min(36, width / CGFloat(max(1, slots))), width) }
        .buttonStyle(.plain)
        .padding(.horizontal, 6)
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
  let title: String
  let icon: String
  let width: CGFloat
  var selected = false
  let action: () -> Void
  @Environment(\.isEnabled) private var enabled
  var body: some View {
    Button(action: action) {
      Image(systemName: icon)
        .font(.system(size: 14, weight: selected ? .semibold : .regular))
        .foregroundStyle(selected ? MarginNoteTheme.cursorBlue : Color.primary.opacity(enabled ? 0.72 : 0.25))
        .frame(width: min(width, 26), height: 26)
        .background(selected ? MarginNoteTheme.cursorBlue.opacity(0.14) : .clear, in: RoundedRectangle(cornerRadius: 4))
        .frame(width: width, height: MarginNoteTheme.topToolbarHeight)
        .contentShape(Rectangle())
    }.accessibilityLabel(title).accessibilityIdentifier(title)
      .accessibilityAddTraits(selected ? .isSelected : []).help(title)
  }
}
