import SwiftUI
import MarginGraphCore

struct MindMapSearchBarView: View {
    @ObservedObject var model: AppModel
    @Binding var panel: MindMapSearchPanel?

    var body: some View {
        let query = model.mindMapSearchQuery.trimmingCharacters(in: .whitespacesAndNewlines)
        MindMapSearchControls(query: query, scope: model.mindMapSearchScope,
                              index: model.currentMindMapMatchIndex, count: model.matchingMindMapCards.count,
                              panel: panel, toggle: { panel = panel == $0 ? nil : $0 },
                              step: { delta in
                                  if delta < 0 { model.previousMindMapSearchResult() }
                                  else { model.nextMindMapSearchResult() }
                              }, close: model.closeMindMapSearch) {
            FocusableSearchField(text: $model.mindMapSearchQuery,
                                 placeholder: "Search notes by title or content…",
                                 onSubmit: model.nextMindMapSearchResult,
                                 onPrevious: model.previousMindMapSearchResult,
                                 onCancel: model.closeMindMapSearch)
                .frame(height: 20)
        }
        .onChange(of: query) { panel = nil }
        .onDisappear { panel = nil }
    }
}
