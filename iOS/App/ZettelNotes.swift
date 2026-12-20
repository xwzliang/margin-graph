import SwiftUI
import UniformTypeIdentifiers

extension EnvironmentValues {
  @Entry var showFleetingCapture: Binding<Bool> = .constant(false)
}

struct ZettelNotes: View {
  let workspace: ZettelWorkspaceStore
  let references: @MainActor () async -> [BibTeXEntry]
  let openCard: (NotebookLink) -> Void
  @State private var requestedCard: UUID?
  @State private var searching = false
  @State private var query = ""
  @State private var picking = false
  @State private var vault = false

  var body: some View {
    ZettelWorkspace(store: workspace, isSearchPresented: $searching, searchQuery: $query,
                    references: references, openCard: { requestedCard = $0 }) { folder in
      vault = folder
      picking = true
    }
    .task(id: requestedCard) {
      guard let id = requestedCard else { return }
      defer { if requestedCard == id { requestedCard = nil } }
      do {
        let link = try await workspace.database.zettelRead {
          try NotebookLink(DeepLinkHandler.url(forCard: id), db: $0)
        }
        if !Task.isCancelled { openCard(link) }
      } catch { if !Task.isCancelled { workspace.error = error.localizedDescription } }
    }
    .fileImporter(isPresented: $picking, allowedContentTypes: vault ? [.folder] : [.image]) { result in
      do {
        let url = try result.get()
        Task {
          if vault { await workspace.importVault(url) }
          else { await workspace.insertImage(url) }
        }
      } catch { workspace.error = error.localizedDescription }
    }
    .navigationTitle("Notes")
  }
}
