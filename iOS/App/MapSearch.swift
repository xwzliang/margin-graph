import SwiftUI

// Keep search independent of outline filtering and the PDF find field.
// StateObject defers allocation until SwiftUI installs the reader destination.
// Observation still tracks individual fields so typing only updates the bar.
@Observable final class MapSearch: ObservableObject {
  var presented = false
  var input = ""
  var query = ""
  var scope = MindMapSearchScope.all
  var panel: MindMapSearchPanel?
  var current: UUID?
  var jump = 0
  var canvasHeight: CGFloat = .infinity
  var typing = false
  var matchHeight: CGFloat = 0
  var shortCanvas: Bool { canvasHeight < MapCornerLayout.searchHeight }
  var compactMatch: Bool {
    presented && current != nil && matchHeight > 0 && canvasHeight < MapCornerLayout.searchHeight(for: matchHeight)
  }
  var previewOnly: Bool { presented && (shortCanvas || (typing && compactMatch)) }
  var hidesLayer: Bool { compactMatch && canvasHeight < MapCornerLayout.searchStart + matchHeight + 12 }

  func close() {
    presented = false
    typing = false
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

  var body: some View {
    MindMapSearchControls(query: search.query, scope: search.scope,
                          index: matches.firstIndex { $0.id == search.current } ?? 0, count: matches.count,
                          panel: search.panel, toggle: { panel in
                            focused = false
                            search.panel = search.panel == panel ? nil : panel
                          }, step: {
                            if search.previewOnly { focused = false }
                            search.step($0, in: matches)
                          }, close: search.close, focusInput: { focused = true }) {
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
    }
    .onKeyPress(.escape) { search.close(); return .handled }
    .onAppear { focused = true }
    .onChange(of: focused) { search.typing = $1 }
    .onDisappear { search.typing = false }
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
