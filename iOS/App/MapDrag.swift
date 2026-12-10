import SwiftUI
import UniformTypeIdentifiers

struct MapHistory {
  var undo: [MapMove] = []
  var redo: [MapMove] = []
  var revision = 0

  mutating func record(_ move: MapMove) {
    undo.append(move.reversed)
    redo.removeAll()
    revision += 1
  }

  mutating func reverse(redoing: Bool, db: Database) throws -> UUID? {
    guard let move = redoing ? redo.last : undo.last else { return nil }
    try db.applyMapMove(move)
    if redoing {
      redo.removeLast()
      undo.append(move.reversed)
    } else {
      undo.removeLast()
      redo.append(move.reversed)
    }
    revision += 1
    return move.card
  }
}

// The system owns the drag preview, edge scrolling and cancellation. Only the
// marker observes pointer movement. Never rebuild the tree on a hover update.
@Observable final class MapDrag {
  static let type = UTType(exportedAs: "com.broliang.MarginGraph.map-branch")
  private var token = Data()
  private var source: UUID?
  private var targets: MindMapDragTargets?
  var marker: MapDrop?

  func begin(_ id: UUID, cards: [NoteCard], frames: [UUID: CGRect]) -> NSItemProvider {
    let key = Data(UUID().uuidString.utf8)
    token = key
    source = id
    targets = MindMapDragTargets(draggedID: id, cards: cards, frames: frames, visible: Set(frames.keys))
    marker = nil
    let provider = NSItemProvider()
    provider.registerDataRepresentation(forTypeIdentifier: Self.type.identifier, visibility: .ownProcess) {
      completion in
      completion(key, nil)
      return nil
    }
    return provider
  }

  func destination(_ point: CGPoint, frames: [UUID: CGRect], scale: CGFloat) -> MapDrop? {
    targets?.drop(at: CGPoint(x: point.x / scale, y: point.y / scale), frames: frames, scale: scale)
  }

  func finish(_ provider: NSItemProvider, drop: MapDrop, commit: @escaping (UUID, MapDrop) -> Void) -> Bool {
    guard let source else { return false }
    let key = token
    self.source = nil
    targets = nil
    provider.loadDataRepresentation(forTypeIdentifier: Self.type.identifier) { data, _ in
      guard data == key else { return }
      DispatchQueue.main.async { commit(source, drop) }
    }
    return true
  }
}

struct MapDropDelegate: DropDelegate {
  let drag: MapDrag
  let frames: [UUID: CGRect]
  let scale: CGFloat
  let commit: (UUID, MapDrop) -> Void

  func dropUpdated(info: DropInfo) -> DropProposal? {
    let next = drag.destination(info.location, frames: frames, scale: scale)
    if drag.marker != next { drag.marker = next }
    return DropProposal(operation: next == nil ? .forbidden : .move)
  }

  func dropExited(info: DropInfo) { drag.marker = nil }

  func performDrop(info: DropInfo) -> Bool {
    drag.marker = nil
    let providers = info.itemProviders(for: [MapDrag.type])
    guard providers.count == 1, let provider = providers.first,
      let drop = drag.destination(info.location, frames: frames, scale: scale)
    else { return false }
    return drag.finish(provider, drop: drop, commit: commit)
  }
}

struct MapDropMarker: View {
  let drag: MapDrag
  let frames: [UUID: CGRect]
  let scale: CGFloat

  var body: some View {
    ZStack(alignment: .topLeading) {
      Color.clear
      switch drag.marker {
      case .child(let id):
        if let r = frames[id] {
          RoundedRectangle(cornerRadius: 8).strokeBorder(Color.blue, lineWidth: 3)
            .frame(width: r.width * scale, height: r.height * scale)
            .overlay { MapChildBanner().scaleEffect(min(1, scale)) }
            .offset(x: r.minX * scale, y: r.minY * scale)
        }
      case .beside(let id, let after):
        if let r = frames[id] {
          Capsule().fill(Color.blue).frame(width: r.width * scale, height: 4)
            .offset(x: r.minX * scale, y: (after ? r.maxY : r.minY) * scale - 2)
        }
      case .root(let point):
        Circle().fill(Color.blue).frame(width: 12, height: 12)
          .offset(x: point.x * scale - 6, y: point.y * scale - 6)
      case nil: EmptyView()
      }
    }.clipped().allowsHitTesting(false).accessibilityHidden(true)
  }
}

struct BranchDragSource: ViewModifier {
  let enabled: Bool
  let card: NoteCard
  let cards: [NoteCard]
  let frames: [UUID: CGRect]
  let drag: MapDrag
  let commit: (UUID, MapDrop) -> Void

  @ViewBuilder func body(content: Content) -> some View {
    if enabled {
      content.onDrag { drag.begin(card.id, cards: cards, frames: frames) } preview: {
        Text(card.heading).font(.caption.bold()).lineLimit(2).padding(10)
          .frame(maxWidth: 220).background(.regularMaterial, in: RoundedRectangle(cornerRadius: 7))
      }
      .accessibilityHint("Drag onto a card to nest, near its edge to reorder, or onto paper for the top level.")
      .accessibilityActions {
        let siblings = cards.filter { $0.groupNoteId == card.groupNoteId }.sorted(by: TreeLayout.cardOrder)
        if let i = siblings.firstIndex(where: { $0.id == card.id }) {
          if i > 0 {
            Button("Move up") { commit(card.id, .beside(siblings[i - 1].id, after: false)) }
            Button("Indent") { commit(card.id, .child(siblings[i - 1].id)) }
          }
          if i + 1 < siblings.count {
            Button("Move down") { commit(card.id, .beside(siblings[i + 1].id, after: true)) }
          }
        }
        if let parent = card.groupNoteId {
          Button("Outdent") { commit(card.id, .beside(parent, after: true)) }
        }
      }
    } else { content }
  }
}
