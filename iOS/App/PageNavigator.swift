import PDFKit
import SwiftUI

struct PDFPageTrail {
  private(set) var visits: [Int] = []
  private(set) var index = 0
  var canGoBack: Bool { index > 0 }
  var canGoForward: Bool { index + 1 < visits.count }

  mutating func visit(from origin: Int, to destination: Int) {
    guard destination != origin else { return }
    visits = Array(visits.prefix(index + 1))
    if visits.last != origin { visits.append(origin) }
    visits.append(destination)
    index = visits.count - 1
  }

  mutating func step(forward: Bool) -> Int? {
    guard forward ? canGoForward : canGoBack else { return nil }
    index += forward ? 1 : -1
    return visits[index]
  }
}

extension Notification.Name {
  static let readerPageActivity = Notification.Name("MarginGraph.readerPageActivity")
}

/// Overlays the PDF viewport. Only the visible controls accept touches.
struct PageNavigator: View {
  @ObservedObject var pages: Pages
  let count: Int
  let showingPassage: Bool
  @Binding var jumping: Bool
  @State private var banner = true
  @State private var activity = 0
  @AccessibilityFocusState private var badgeFocused: Bool

  private func revealBadge() {
    banner = true
    activity += 1
  }

  var body: some View {
    GeometryReader { geometry in
      ZStack(alignment: .bottom) {
        let visible = (banner || badgeFocused) && !showingPassage && !jumping
        if visible {
          Button { jumping = true } label: {
            PDFPageBadge(page: pages.page, count: count)
              .frame(minWidth: 44, minHeight: 44).contentShape(Rectangle())
          }
          .buttonStyle(.plain)
          .accessibilityIdentifier("pdf.pageBadge")
          .accessibilityHint("Go to Page")
          .accessibilityFocused($badgeFocused)
          .padding(.bottom, 15)
          .transition(.opacity)
        }

        if !jumping && !showingPassage && (pages.trail.canGoBack || pages.trail.canGoForward) {
          HStack(spacing: 0) {
            historyButton(forward: false)
            Divider().frame(height: 14)
            historyButton(forward: true)
          }
          .background(.regularMaterial, in: Capsule())
          .overlay(Capsule().strokeBorder(.secondary.opacity(0.35), lineWidth: 0.75))
          .shadow(color: .black.opacity(0.15), radius: 3, y: 1)
          .padding(.leading, 10)
          .padding(.bottom, geometry.size.width < 285 && visible ? 61 : 15)
          .frame(maxWidth: .infinity, alignment: .leading)
        }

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
      Button("Go to Page…") { jumping = true }
        .keyboardShortcut("g", modifiers: .command)
        .frame(width: 0, height: 0).clipped().opacity(0)
        .allowsHitTesting(false).accessibilityHidden(true)
    }
    .task(id: activity) {
      do { try await Task.sleep(for: .seconds(3)) } catch { return }
      withAnimation(.easeOut(duration: 0.3)) { banner = false }
    }
    .onChange(of: pages.page) { revealBadge() }
    .onChange(of: jumping) { if !jumping { revealBadge() } }
    .onReceive(NotificationCenter.default.publisher(for: .readerPageActivity, object: pages.view)) { _ in revealBadge() }
  }

  private func historyButton(forward: Bool) -> some View {
    Button { pages.stepHistory(forward: forward) } label: {
      Image(systemName: forward ? "chevron.right" : "chevron.left")
        .font(.system(size: 10, weight: .bold))
        .frame(width: 44, height: 44).contentShape(Rectangle())
    }.buttonStyle(.plain)
      .accessibilityLabel(forward ? "Forward in page history" : "Back in page history")
      .disabled(forward ? !pages.trail.canGoForward : !pages.trail.canGoBack)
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
