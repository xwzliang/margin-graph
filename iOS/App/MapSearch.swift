import SwiftUI

// Keep search independent of outline filtering and the PDF find field.
// StateObject defers allocation until SwiftUI installs the reader destination.
// Observation still tracks individual fields so typing only updates the bar.
@Observable final class MapSearch: ObservableObject {
  var presented = false
  var input = ""
  var query = ""
  var scope = MindMapSearchScope.all
  enum Panel { case results, scope }
  var panel: Panel?
  var current: UUID?
  var jump = 0

  func close() {
    presented = false
    input = ""
    query = ""
    current = nil
    panel = nil
  }

  func matches(in cards: [NoteCard]) -> [NoteCard] {
    guard presented, !query.isEmpty else { return [] }
    return cards.filter { MindMapSearchMatcher.matches(card: $0, query: query, scope: scope) }
  }

  func choose(_ id: UUID?) {
    current = id
    panel = nil
    if id != nil { jump += 1 }
  }

  func step(_ delta: Int, in matches: [NoteCard]) {
    guard !matches.isEmpty else { return }
    let index = matches.firstIndex { $0.id == current } ?? 0
    choose(matches[(index + delta + matches.count) % matches.count].id)
  }
}

private struct SearchResultsKey: Equatable {
  let query: String
  let scope: MindMapSearchScope
  let ids: [UUID]
}

struct MapSearchBar: View {
  @Bindable var search: MapSearch
  let matches: [NoteCard]
  @FocusState private var focused: Bool
  @State private var width: CGFloat = 0

  private func button(_ label: String, _ icon: String, _ action: @escaping () -> Void) -> some View {
    Button(action: action) {
      Image(systemName: icon).frame(width: 44, height: 44).contentShape(Rectangle())
    }.accessibilityLabel(label)
  }

  private var navigation: some View {
    HStack(spacing: 0) {
      if !search.query.isEmpty {
        if matches.isEmpty {
          Text("No matches").foregroundStyle(.secondary)
        } else {
          let index = matches.firstIndex { $0.id == search.current } ?? 0
          Text("\(index + 1) of \(matches.count)").monospacedDigit().foregroundStyle(.secondary)
            .accessibilityIdentifier("map.find.count")
          button("Previous Match", "chevron.up") { search.step(-1, in: matches) }
            .keyboardShortcut(.return, modifiers: .shift)
          button("Next Match", "chevron.down") { search.step(1, in: matches) }
          button("Matching Notes List", "list.bullet") {
            focused = false
            search.panel = search.panel == .results ? nil : .results
          }
        }
      }
    }
  }

  var body: some View {
    let compact = width < 490 && !search.query.isEmpty
    VStack(spacing: 0) {
      HStack(spacing: 4) {
        Image(systemName: "magnifyingglass").foregroundStyle(.secondary)
        TextField("Search notes by title or content…", text: $search.input)
          .accessibilityIdentifier("map.find.query")
          .autocorrectionDisabled().textInputAutocapitalization(.never)
          .focused($focused).submitLabel(.next)
          .onSubmit {
            let pending = search.input.trimmingCharacters(in: .whitespacesAndNewlines)
            if pending == search.query { search.step(1, in: matches) }
            else { search.query = pending }
            focused = true
          }
        Button {
          focused = false
          search.panel = search.panel == .scope ? nil : .scope
        } label: {
          Label(search.scope.rawValue, systemImage: search.scope == .all
            ? "line.3.horizontal.decrease.circle" : "line.3.horizontal.decrease.circle.fill")
            .fixedSize().frame(minWidth: 44, minHeight: 44).contentShape(Rectangle())
        }.accessibilityLabel("Search Scope").accessibilityValue(search.scope.rawValue)
        if !compact { navigation }
        button("Close Search", "xmark.circle.fill") { search.close() }
          .keyboardShortcut("f", modifiers: .command)
      }
      if compact { navigation.frame(minHeight: 32) }
      Divider()
    }
    .font(.system(size: 13)).padding(.horizontal, 10)
    .background(Color(uiColor: .secondarySystemBackground))
    .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { width = $0 }
    .onKeyPress(.escape) { search.close(); return .handled }
    .onAppear { focused = true }
    .task(id: search.input) {
      let value = search.input.trimmingCharacters(in: .whitespacesAndNewlines)
      if !value.isEmpty { try? await Task.sleep(for: .milliseconds(200)) }
      guard !Task.isCancelled else { return }
      search.query = value
    }
    .onChange(of: SearchResultsKey(query: search.query, scope: search.scope, ids: matches.map(\.id)),
              initial: true) { old, new in
      if old.query != new.query || old.scope != new.scope || !new.ids.contains(where: { $0 == search.current }) {
        search.choose(new.ids.first)
      }
    }
  }
}

struct MapSearchPanel: View {
  let search: MapSearch
  let matches: [NoteCard]

  private func option(_ title: String, _ scope: MindMapSearchScope) -> some View {
    Button {
      search.scope = scope
      search.panel = nil
    } label: {
      HStack {
        Text(title)
        Spacer()
        if search.scope == scope { Image(systemName: "checkmark") }
      }.padding(.horizontal, 12).frame(minHeight: 44).contentShape(Rectangle())
    }.accessibilityAddTraits(search.scope == scope ? .isSelected : [])
  }

  var body: some View {
    GeometryReader { pane in
      ZStack(alignment: .topTrailing) {
        Color.clear.contentShape(Rectangle()).onTapGesture { search.panel = nil }
        if search.panel == .scope {
          ScrollView {
            VStack(spacing: 0) {
              option("Title & Content", .all)
              option("Title Only", .title)
              option("Content Only", .content)
            }
          }
          .scrollBounceBehavior(.basedOnSize)
          .frame(width: min(224, max(0, pane.size.width - 16)), height: min(132, max(0, pane.size.height - 16)))
          .background(.background, in: RoundedRectangle(cornerRadius: 10))
          .clipShape(RoundedRectangle(cornerRadius: 10)).shadow(radius: 5).padding(8)
        } else {
          results(in: pane.size)
        }
      }
    }
  }

  private func results(in size: CGSize) -> some View {
    VStack(alignment: .leading, spacing: 0) {
      Text("Matching Cards (\(matches.count))").font(.system(size: 12, weight: .semibold))
        .padding(.horizontal, 12).padding(.vertical, 8)
      Divider()
      ScrollViewReader { proxy in
        ScrollView {
          LazyVStack(spacing: 2) {
            ForEach(matches) { card in
              Button { search.choose(card.id) } label: {
                MindMapResultRow(card: card, query: search.query, isSelected: search.current == card.id)
                  .frame(minHeight: 44).contentShape(Rectangle())
              }.buttonStyle(.plain).accessibilityIdentifier("map.result." + card.id.uuidString).id(card.id)
            }
          }.padding(6)
        }.onAppear { if let id = search.current { proxy.scrollTo(id, anchor: .center) } }
      }
    }
    .frame(width: min(320, max(0, size.width - 16)), height: min(316, max(0, size.height - 16), 48 + CGFloat(matches.count) * 76))
    .background(.background, in: RoundedRectangle(cornerRadius: 10))
    .clipShape(RoundedRectangle(cornerRadius: 10)).shadow(radius: 5).padding(8)
  }
}
