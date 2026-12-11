import SwiftUI

// Measure the actual notebook window, including Split View and Stage Manager.
struct PaneSplit {
  static let gap: CGFloat = 12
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
        .frame(width: across ? 28 : 116, height: across ? 116 : 28)
        .shadow(color: .black.opacity(0.12), radius: 3, y: 1)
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

struct NotebookWorkspace<Source: View, Cards: View, Tools: View>: View {
  @Binding var mode: String
  let hasSource: Bool
  var findingText: FocusState<Bool>.Binding
  let revealSource: Int
  @State var showWide = true
  @State var showNarrow = false
  @ViewBuilder let tools: () -> Tools
  @ViewBuilder let source: (Bool, Bool) -> Source
  @ViewBuilder let cards: (Bool, Bool) -> Cards
  @AppStorage("documentRight") private var documentRight = true
  @AppStorage("documentBelow") private var documentBelow = false
  @State private var lastStudy = "Map"
  @Environment(\.colorScheme) private var scheme

  private func choice(_ name: String, _ icon: String, current: String) -> some View {
    Button {
      mode = name
    } label: {
      Image(systemName: icon).frame(width: 44, height: 44)
        .background(
          current == name ? Color.accentColor.opacity(0.14) : .clear,
          in: RoundedRectangle(cornerRadius: 7)
        )
        .contentShape(Rectangle())
    }.accessibilityLabel(name).accessibilityAddTraits(current == name ? .isSelected : [])
      .help(name)
  }
  @AppStorage("stackNotebookPanes") private var preferStack = false
  @AppStorage("notebookWidthFraction") private var widthFraction = 0.5
  @AppStorage("notebookHeightFraction") private var heightFraction = 0.5

  var body: some View {
    GeometryReader { geometry in
      let barHeight = MarginNoteTheme.topToolbarHeight
      let size = CGSize(width: geometry.size.width, height: max(0, geometry.size.height - barHeight))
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
      let documentOnLeft = both && across && !reversed.wrappedValue
      let split = PaneSplit(
        size: size, across: across, fraction: fraction.wrappedValue, reversed: reversed.wrappedValue
      )
      VStack(spacing: 0) {
        HStack(spacing: 4) {
          if documentOnLeft {
            tools()
            Spacer(minLength: 0)
          }
          if wide {
            choice("Outline", "list.bullet.indent", current: current)
            choice("Map", "network", current: current)
            choice("Read", "doc.richtext", current: current)
            Divider().frame(height: 24)
          } else {
            Picker("Workspace", selection: Binding(get: { current }, set: { mode = $0 })) {
              ForEach(["Read", "Map", "Outline"], id: \.self) { Text($0) }
            }.pickerStyle(.segmented)
          }
          if canSplit {
            if both {
              Button {
                reversed.wrappedValue.toggle()
              } label: {
                Image(systemName: across ? "arrow.left.arrow.right" : "arrow.up.arrow.down")
                  .frame(width: 44, height: 44).contentShape(Rectangle())
              }.accessibilityLabel("Swap panes")
            }
            if both && wide && tall {
              Button {
                preferStack.toggle()
              } label: {
                Image(systemName: across ? "rectangle.split.1x2" : "rectangle.split.2x1")
                  .frame(width: 44, height: 44).contentShape(Rectangle())
              }.accessibilityLabel(across ? "Stack panes" : "Place panes side by side")
            }
            Button {
              findingText.wrappedValue = false
              visible.wrappedValue.toggle()
            } label: {
              Image(
                systemName: both
                  ? "arrow.up.left.and.arrow.down.right"
                  : (across ? "rectangle.split.2x1" : "rectangle.split.1x2")
              )
              .frame(width: 44, height: 44).contentShape(Rectangle())
            }.accessibilityLabel(both ? "Hide document" : "Show document")
          }
          if wide {
            if reading && hasSource {
              Button {
                visible.wrappedValue = true
                mode = lastStudy
              } label: {
                Image(systemName: "rectangle.split.2x1").frame(width: 44, height: 44)
              }.accessibilityLabel("Restore study pane")
            }
            if !documentOnLeft {
              Spacer(minLength: 0)
              if reading || both { tools() }
            }
          }
        }.padding(.horizontal, 8).frame(height: barHeight)
          .background(
            scheme == .dark
              ? Color(uiColor: .secondarySystemBackground) : MarginNoteTheme.headerBarBackground
          )
          .overlay(alignment: .bottom) { Divider() }
        ZStack(alignment: .topLeading) {
          // Pages owns the PDFView and player. Detaching their wrapper keeps
          // the source position and removes hidden UIKit controls from focus.
          if reading || both {
            source(wide, both)
              .frame(
                width: both && across ? split.document : size.width,
                height: both && !across ? split.document : size.height
              )
              .clipped().contentShape(Rectangle())
              .offset(
                x: both && across ? split.documentStart : 0,
                y: both && !across ? split.documentStart : 0
              )
          }
          if !reading {
            let reserved = both ? split.document + PaneSplit.gap : 0
            let start = both ? split.cardsStart : 0
            cards(current == "Map", both)
              .frame(
                width: size.width - (across ? reserved : 0),
                height: size.height - (across ? 0 : reserved)
              )
              .clipped().contentShape(Rectangle()).offset(
                x: across ? start : 0, y: across ? 0 : start
              )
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
