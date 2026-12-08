import SwiftUI

// Measure the actual notebook window, including Split View and Stage Manager.
struct PaneSplit {
  static let gap: CGFloat = 12
  let across: Bool
  let available: CGFloat
  let minimum: CGFloat
  let document: CGFloat
  let reversed: Bool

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
      Capsule().fill(translation == nil ? Color.secondary : Color.accentColor)
        .frame(width: across ? 6 : 48, height: across ? 48 : 6)
        .offset(x: across ? preview : 0, y: across ? 0 : preview)
        .frame(width: across ? 44 : 72, height: across ? 72 : 44)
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
    }
    .frame(width: across ? 44 : nil, height: across ? nil : 44)
    .offset(x: across ? center - 22 : 0, y: across ? 0 : center - 22)
  }
}

struct NotebookWorkspace<Source: View, Cards: View>: View {
  @Binding var mode: String
  let hasSource: Bool
  var findingText: FocusState<Bool>.Binding
  @ViewBuilder let source: () -> Source
  @ViewBuilder let cards: (Bool) -> Cards
  @State private var showWide = true
  @State private var showNarrow = false
  @AppStorage("documentAfterCards") private var reversed = false
  @AppStorage("stackNotebookPanes") private var preferStack = false
  @AppStorage("notebookWidthFraction") private var widthFraction = 0.5
  @AppStorage("notebookHeightFraction") private var heightFraction = 0.5

  var body: some View {
    GeometryReader { geometry in
      let size = CGSize(width: geometry.size.width, height: max(0, geometry.size.height - 52))
      let wide = PaneSplit.fits(size, across: true)
      let tall = PaneSplit.fits(size, across: false)
      let across = wide && (!preferStack || !tall)
      let fraction = across ? $widthFraction : $heightFraction
      let visible = wide ? $showWide : $showNarrow
      let canSplit = hasSource && mode != "Read" && (wide || tall)
      let both = canSplit && visible.wrappedValue
      // A software keyboard can temporarily leave too little height for
      // stacked panes. Keep the active PDF search visible until submission.
      let reading = mode == "Read" || (!canSplit && findingText.wrappedValue)
      let split = PaneSplit(
        size: size, across: across, fraction: fraction.wrappedValue, reversed: reversed)
      VStack(spacing: 0) {
        HStack(spacing: 4) {
          Picker("Workspace", selection: $mode) {
            ForEach(["Read", "Map", "Outline"], id: \.self) { Text($0) }
          }.pickerStyle(.segmented)
          if canSplit {
            if both {
              Button {
                reversed.toggle()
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
        }.padding(.horizontal, 10).frame(height: 52)
        ZStack(alignment: .topLeading) {
          // Pages owns the PDFView and player. Detaching their wrapper keeps
          // the source position and removes hidden UIKit controls from focus.
          if reading || both {
            source()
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
            cards(mode == "Map")
              .frame(
                width: size.width - (across ? reserved : 0),
                height: size.height - (across ? 0 : reserved)
              )
              .clipped().contentShape(Rectangle()).offset(
                x: across ? start : 0, y: across ? 0 : start
              )
          }
          if both {
            PaneHandle(split: split, fraction: fraction).id(across)
          }
        }.frame(width: size.width, height: size.height, alignment: .topLeading)
      }
    }
    .onChange(of: mode) { findingText.wrappedValue = false }
  }
}
