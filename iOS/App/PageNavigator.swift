import PDFKit
import SwiftUI

extension Notification.Name {
  static let readerPageActivity = Notification.Name("MarginGraph.readerPageActivity")
}

/// Overlays the PDF viewport. Only the visible controls accept touches.
struct PageNavigator: View {
  @ObservedObject var pages: Pages
  let count: Int
  let step: (Bool) -> Void
  let showsControls: Bool
  let showingPassage: Bool
  @Binding var jumping: Bool
  @State private var banner = true
  @State private var activity = 0
  @AccessibilityFocusState private var badgeFocused: Bool
  @Environment(\.accessibilityReduceMotion) private var reduceMotion

  private func revealBadge() {
    guard showsControls else {
      banner = false
      return
    }
    banner = true
    activity += 1
  }

  var body: some View {
    GeometryReader { geometry in
      ZStack(alignment: .bottom) {
        let hasHistory = pages.trail.canGoBack || pages.trail.canGoForward
        let visible = showsControls && (banner || badgeFocused || hasHistory) && !showingPassage && !jumping
        ZStack {
          if visible {
            PDFPageBadge(page: pages.page, count: count, trail: pages.trail, step: step,
                         onTapPage: { jumping = true })
              .accessibilityFocused($badgeFocused)
              .padding(.bottom, 15)
              .transition(.opacity)
          }
        }
        .allowsHitTesting(visible)

        if jumping {
          Color.black.opacity(0.12).onTapGesture { jumping = false }.accessibilityHidden(true)
          PageJumpPanel(page: pages.page, count: count, go: { destination in
            pages.go(destination)
            jumping = false
          }, cancel: { jumping = false })
          .padding(.horizontal, 6)
          .padding(.bottom, geometry.size.height > 160 ? 36 : 2)
        }
      }
      .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottom)
    }
    .background {
      VStack {
        Button("Go to Page…") { jumping = true }
          .keyboardShortcut("g", modifiers: .command)
          .accessibilityHidden(true)
        if !jumping && !showingPassage {
          Button("Back in page history") { step(false) }
            .keyboardShortcut("[", modifiers: .command)
            .disabled(!pages.trail.canGoBack)
            .accessibilityHidden(true)
          Button("Forward in page history") { step(true) }
            .keyboardShortcut("]", modifiers: .command)
            .disabled(!pages.trail.canGoForward)
            .accessibilityHidden(true)
        }
      }
      .frame(width: 0, height: 0).clipped().opacity(0)
      .allowsHitTesting(false).accessibilityHidden(true)
    }
    .task(id: activity) {
      guard showsControls else { banner = false; return }
      do { try await Task.sleep(for: .seconds(3)) } catch { return }
      MotionTokens.withMotion(
        MotionTokens.popoverExit,
        reduceMotion: reduceMotion,
        fallback: MotionTokens.reduceMotionCrossfade
      ) { banner = false }
    }
    .onChange(of: showsControls, initial: true) { _, shown in
      if shown { revealBadge() } else { banner = false }
    }
    .onChange(of: pages.page) { revealBadge() }
    .onChange(of: jumping) { if !jumping { revealBadge() } }
    .onReceive(NotificationCenter.default.publisher(for: .readerPageActivity, object: pages.view)) { _ in revealBadge() }
  }
}

private struct PageJumpPanel: View {
  let count: Int
  let go: (Int) -> Void
  let cancel: () -> Void
  @State private var input: String
  @FocusState private var focused: Bool

  init(page: Int, count: Int, go: @escaping (Int) -> Void, cancel: @escaping () -> Void) {
    self.count = count
    self.go = go
    self.cancel = cancel
    _input = State(initialValue: String(page + 1))
  }

  var body: some View {
    ViewThatFits(in: .horizontal) {
      HStack(spacing: 8) { Text("Go to Page:"); entry; actions }
      VStack(spacing: 0) {
        HStack { Text("Go to Page:"); entry }
        actions
      }
    }
    .font(.system(size: 13))
    .padding(.horizontal, 10).padding(.vertical, 3)
    .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 8))
    .shadow(color: .black.opacity(0.20), radius: 8, y: 3)
    .accessibilityElement(children: .contain).accessibilityAddTraits(.isModal)
    .accessibilityAction(.escape, cancel)
    .onAppear { focused = true }
  }

  private var entry: some View {
    HStack(spacing: 4) {
      TextField("Page", text: $input).accessibilityLabel("Page")
        .keyboardType(.numberPad).textFieldStyle(.roundedBorder).focused($focused)
        .frame(width: 62).onSubmit(submit)
      Text("/ \(count)").foregroundStyle(.secondary)
    }
  }

  private var actions: some View {
    HStack(spacing: 2) {
      Button("Go", action: submit).buttonStyle(.borderedProminent)
        .disabled(PDFPageBadge.destination(input, count: count) == nil)
      Button(action: cancel) {
        Image(systemName: "xmark").frame(width: 44, height: 44).contentShape(Rectangle())
      }.accessibilityLabel("Cancel").accessibilityIdentifier("pdf.cancelPageJump")
        .buttonStyle(.plain).keyboardShortcut(.cancelAction)
    }
  }

  private func submit() {
    if let destination = PDFPageBadge.destination(input, count: count) { go(destination) }
  }
}
