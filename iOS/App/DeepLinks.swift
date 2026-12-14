import SwiftUI

extension EnvironmentValues {
  @Entry var openReviewPassage: (@MainActor (NoteCard, Document) -> Void)?
}

struct NotebookLinkError: LocalizedError {
  let errorDescription: String?
}

// Each delivery is a new navigation, even when the user follows the same
// link twice after panning away or opening a different child map.
struct NotebookLink: Hashable {
  let delivery = UUID()
  let topic: UUID
  let card: UUID?

  let sourceDocument: UUID?

  init(_ url: URL, db: Database, sourceDocument: UUID? = nil) throws {
    self.sourceDocument = sourceDocument
    guard url.scheme?.lowercased() == "margin-graph", url.user == nil, url.password == nil,
          url.port == nil, url.pathComponents.filter({ $0 != "/" }).count == 1,
          let destination = DeepLinkHandler.parse(url) else {
      throw NotebookLinkError(errorDescription: "This MarginGraph link is invalid.")
    }
    switch destination {
    case .openTopic(let id):
      guard try db.getTopic(id: id) != nil else {
        throw NotebookLinkError(errorDescription: "This notebook is unavailable in the current library. Switch libraries or import the notebook.")
      }
      topic = id
      card = nil
    case .openCard(let id):
      let linked = try LinkedDestination(id, db: db)
      topic = linked.topic.id
      card = linked.cardID
    }
  }
}

struct CopyDeepLink: View {
  let url: URL
  var title = "Copy Deep Link"

  var body: some View {
    Button(title, systemImage: "link") {
      UIPasteboard.general.items = [["public.url": url, "public.utf8-plain-text": url.absoluteString]]
      UIAccessibility.post(notification: .announcement, argument: "Link copied")
    }
  }
}

// Scope delivery to the receiving window. Replacing a navigation path while
// a sheet is editing a card, drawing or import can discard unsaved changes.
struct PresentationWindow: UIViewRepresentable {
  final class Probe {
    weak var view: UIView?
  }
  let probe: Probe
  func makeUIView(context: Context) -> UIView {
    let view = UIView()
    probe.view = view
    return view
  }
  func updateUIView(_ view: UIView, context: Context) {}
}

struct NotebookNavigation: ViewModifier {
  @EnvironmentObject private var store: Store
  @State private var probe = PresentationWindow.Probe()
  @State private var pending: Request?
  @Binding var createdTopic: UUID?
  let mountedLibrary: UUID?
  let open: (NavigationPath) -> Void

  private var ready: UUID? {
    guard mountedLibrary == store.library.id, store.db != nil, !store.busy else { return nil }
    return pending?.id ?? createdTopic.flatMap { id in
      store.topics.contains(where: { $0.id == id }) ? id : nil
    }
  }

  private struct Request: Identifiable {
    let id = UUID()
    let url: URL
    var sourceDocument: UUID?
    var library: UUID?
  }

  func body(content: Content) -> some View {
    content
      .background(PresentationWindow(probe: probe).frame(width: 0, height: 0).allowsHitTesting(false))
      .environment(\.openReviewPassage) { card, book in
        pending = Request(url: card.deepLinkURL, sourceDocument: book.id, library: store.library.id)
      }
      .onOpenURL { url in
        if url.scheme?.lowercased() == "margin-graph" { pending = Request(url: url) }
      }
      .task(id: ready) {
        guard let delivery = ready else { return }
        // Pushing from the Create alert can leave the shelf visible on
        // iPad. Wait for dismissal just as we do for incoming links.
        while !Task.isCancelled {
          if let root = probe.view?.window?.rootViewController, root.presentedViewController == nil,
             root.transitionCoordinator == nil, !store.busy, let db = store.db {
            guard ready == delivery else { return }
            if let request = pending {
              pending = nil
              guard request.library == nil || request.library == store.library.id else { return }
              store.run {
                let link = try NotebookLink(request.url, db: db, sourceDocument: request.sourceDocument)
                createdTopic = nil
                open(NavigationPath([link]))
              }
            } else if let topic = createdTopic {
              createdTopic = nil
              open(NavigationPath([topic]))
            }
            return
          }
          do { try await Task.sleep(for: .milliseconds(200)) } catch { return }
        }
      }
  }
}
