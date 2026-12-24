import SwiftUI

// Store the same anchor and ordered root IDs used by imported desktop maps.
// Never persist the temporary parent IDs inferred for drawing a layer.
struct LayerDraft {
  let original: NoteCard?
  var name: String
  var roots: [UUID]

  init(_ anchor: NoteCard? = nil) {
    original = anchor
    name = anchor.map { String($0.title.dropFirst("Child Map ".count)) } ?? ""
    roots = anchor?.mindLinks ?? []
  }

  var title: String { name.trimmingCharacters(in: .whitespacesAndNewlines) }
  var valid: Bool { !title.isEmpty && !roots.isEmpty }

  func save(topic: UUID, db: Database, dissolve: Bool = false) throws -> UUID? {
    try db.transaction {
      guard try db.getTopic(id: topic) != nil else {
        throw DatabaseError.open("Notebook unavailable.")
      }
      var anchor = NoteCard(topicId: topic)
      if let original {
        guard let stored = try db.getCard(id: original.id), stored.topicId == topic,
          MindMapLayers.isAnchor(stored), stored.title == original.title,
          stored.mindLinks == original.mindLinks
        else { throw DatabaseError.open("This map changed. Reopen it before editing.") }
        anchor = stored
      }
      if dissolve {
        guard original != nil else { throw DatabaseError.open("Choose a child map first.") }
        // Retain the anchor, its notes, references and identity as an ordinary card.
        anchor.mindLinks = []
      } else {
        guard valid else {
          throw DatabaseError.open("Name the map and choose at least one starting card.")
        }
        let existing = Set(anchor.mindLinks)
        for id in roots where !existing.contains(id) {
          guard let card = try db.getCard(id: id), card.topicId == topic,
            !MindMapLayers.isAnchor(card)
          else {
            throw DatabaseError.open("A starting card is no longer available in this notebook.")
          }
        }
        anchor.title = "Child Map " + title
        anchor.mindLinks = roots
      }
      anchor.updatedAt = Date()
      try db.updateCard(anchor)
      return dissolve ? nil : anchor.id
    }
  }

  // Deleting a starting card promotes its branches at the same position.
  // Ordinary references to the deleted card must not inherit those branches.
  static func detach(_ id: UUID, topic: UUID, db: Database) throws -> (NoteCard, [UUID: MapNoteDeletion.Neighbor]) {
    let cards = try db.cardsForTopic(id: topic)
    guard let removed = cards.first(where: { $0.id == id }) else {
      throw DatabaseError.open("This card is no longer in the notebook.")
    }
    let eligible = Set(cards.filter { $0.id != id && !MindMapLayers.isAnchor($0) }.map(\.id))
    let branches = removed.mindLinks + cards.filter { $0.groupNoteId == id }.map(\.id)
    var changes: [UUID: MapNoteDeletion.Neighbor] = [:]
    for var neighbor in cards where neighbor.id != id && (neighbor.groupNoteId == id || neighbor.mindLinks.contains(id)) {
      let before = MapNoteDeletion.Edges(neighbor)
      if neighbor.groupNoteId == id { neighbor.groupNoteId = removed.groupNoteId }
      if MindMapLayers.isAnchor(neighbor), let index = neighbor.mindLinks.firstIndex(of: id) {
        var seen = Set(neighbor.mindLinks)
        let promoted = branches.filter { eligible.contains($0) && seen.insert($0).inserted }
        neighbor.mindLinks.insert(contentsOf: promoted, at: index)
      }
      neighbor.mindLinks.removeAll { $0 == id }
      changes[neighbor.id] = .init(before: before, after: .init(neighbor))
      neighbor.updatedAt = Date()
      try db.updateCard(neighbor)
    }
    return (removed, changes)
  }

  // Called inside the same transaction as a newly created card.
  static func include(_ card: NoteCard, in layer: UUID?, db: Database) throws {
    guard let layer else { return }
    guard var anchor = try db.getCard(id: layer), anchor.topicId == card.topicId,
      MindMapLayers.isAnchor(anchor), anchor.id != card.id
    else { throw DatabaseError.open("This map is unavailable. Reopen the notebook.") }
    if let parent = card.groupNoteId,
      MindMapLayers.members(of: anchor, cards: try db.cardsForTopic(id: card.topicId)).contains(
        parent)
    {
      return
    }
    guard !anchor.mindLinks.contains(card.id) else { return }
    anchor.mindLinks.append(card.id)
    anchor.updatedAt = Date()
    try db.updateCard(anchor)
  }
}

enum LayerSheet: Identifiable {
  case manage, create, edit(NoteCard)

  var id: String {
    switch self {
    case .manage: "manage"
    case .create: "create"
    case .edit(let card): card.id.uuidString
    }
  }
}

struct MapLayerMenu: View {
  struct Editing {
    let canCreate: Bool
    let present: (LayerSheet) -> Void
    let freeform: Bool
    let toggleLayout: () -> Void
    let moveCards: () -> Void
  }

  let compact: Bool
  let anchors: [NoteCard]
  let current: UUID?
  let choose: (UUID?) -> Void
  var editing: Editing? = nil
  @State private var expanded = false

  var body: some View {
    GeometryReader { pane in
      let canExpand = pane.size.width >= MapLayerLabel.menuWidth + 16 &&
        pane.size.height >= (editing == nil ? 104 : 150)
      ZStack(alignment: .top) {
        if expanded && canExpand {
          Color.clear.contentShape(Rectangle()).onTapGesture { expanded = false }
            .accessibilityHidden(true)
        }
        VStack(spacing: 0) {
          HStack(spacing: 0) {
            if current != nil && !compact {
              Button { expanded = false; choose(nil) } label: {
                Image(systemName: "arrow.up.left").frame(width: 44, height: 44).contentShape(Rectangle())
              }.accessibilityLabel("Main map")
            }
            Button {
              if canExpand { expanded.toggle() } else { editing?.present(.manage) }
            } label: {
              if compact {
                Image(systemName: "square.3.layers.3d")
                  .frame(width: MapCornerLayout.target, height: MapCornerLayout.target)
                  .contentShape(Rectangle())
              } else {
                MapLayerLabel(title: anchors.first { $0.id == current }?.title ?? MapLayerLabel.mainTitle)
                  .frame(minHeight: 44).contentShape(Rectangle())
              }
            }
            .accessibilityLabel("Mind maps")
            .accessibilityValue(anchors.first { $0.id == current }?.title ?? "Main map")
            if current != nil && !compact { Color.clear.frame(width: 44, height: 1).accessibilityHidden(true) }
          }
          .padding(.horizontal, MapCornerLayout.layerPadding)
          .frame(maxWidth: .infinity, alignment: compact ? .leading : .center)
          if expanded && canExpand {
            ViewThatFits(in: .vertical) {
              rows.fixedSize(horizontal: false, vertical: true)
              ScrollView { rows }
            }
            .frame(width: MapLayerLabel.menuWidth)
            .background(MarginNoteTheme.documentPaper, in: RoundedRectangle(cornerRadius: 8))
            .shadow(color: .black.opacity(0.15), radius: 3, y: 1)
            .accessibilityElement(children: .contain)
            .accessibilityIdentifier("Map layer choices")
            .accessibilityAction(.escape) { expanded = false }
          }
        }
        .frame(maxWidth: .infinity)
        .padding(.bottom, 8)
      }
      .buttonStyle(.plain)
      .opacity(canExpand || editing != nil ? 1 : 0)
      .allowsHitTesting(canExpand || editing != nil)
      .onChange(of: canExpand) { if !canExpand { expanded = false } }
    }
  }

  private var rows: some View {
    VStack(spacing: 0) {
      choice(MapLayerLabel.mainTitle, id: nil)
      ForEach(anchors) { anchor in
        HStack(spacing: 0) {
          choice(anchor.title, id: anchor.id)
          if editing != nil {
            Button { show(.edit(anchor)) } label: {
              Image(systemName: "pencil").frame(width: 44, height: 44).contentShape(Rectangle())
            }.accessibilityLabel("Edit " + anchor.title)
          }
        }
      }
      if let editing {
        Divider()
        Button { show(.create) } label: {
          Text(MapLayerLabel.newTitle).frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
            .contentShape(Rectangle())
        }.disabled(!editing.canCreate)
        Divider()
        layoutAction(editing.freeform ? "Use tree layout" : "Use freeform layout", action: editing.toggleLayout)
        if editing.freeform { layoutAction("Move cards", action: editing.moveCards) }
      }
    }
    .font(.subheadline)
    .padding(.horizontal, 10)
  }

  private func layoutAction(_ title: String, action: @escaping () -> Void) -> some View {
    Button {
      expanded = false
      action()
    } label: {
      Text(title).frame(maxWidth: .infinity, minHeight: 44, alignment: .leading).contentShape(Rectangle())
    }
  }

  private func choice(_ title: String, id: UUID?) -> some View {
    Button {
      expanded = false
      choose(id)
    } label: {
      HStack(spacing: 4) {
        Text(title).lineLimit(2)
        Spacer(minLength: 0)
        if id == current { Image(systemName: "checkmark").font(.caption) }
      }.frame(minHeight: 44).contentShape(Rectangle())
    }
    .accessibilityLabel(title)
    .accessibilityAddTraits(current == id ? .isSelected : [])
  }

  private func show(_ sheet: LayerSheet) {
    expanded = false
    editing?.present(sheet)
  }
}

struct LayerPicker: View {
  let topic: UUID
  let db: Database
  let cards: [NoteCard]
  let current: UUID?
  let choose: (UUID?) throws -> Void
  @Environment(\.dismiss) private var dismiss
  @State private var problem: String?
  @State private var query = ""
  @State private var editing: NoteCard?

  private func open(_ id: UUID?) {
    do {
      try choose(id)
      dismiss()
    } catch { problem = error.localizedDescription }
  }

  var body: some View {
    let anchors = MindMapLayers.anchors(in: cards)
    NavigationStack {
      List {
        Section {
          row("Main map", nil)
          NavigationLink {
            LayerEditor(topic: topic, db: db, cards: cards, draft: LayerDraft(), saved: open)
          } label: {
            Label("New child map", systemImage: "plus")
          }
          .disabled(!cards.contains { !MindMapLayers.isAnchor($0) })
        } footer: {
          Text(
            "A child map shows selected branches separately. The outline still lists the entire notebook. Create a card first if the notebook is empty."
          )
        }
        Section("Child maps") {
          ForEach(
            anchors.filter { query.isEmpty || $0.title.localizedCaseInsensitiveContains(query) }
          ) { anchor in
            HStack {
              row(anchor.title, anchor.id).buttonStyle(.borderless)
              Button {
                editing = anchor
              } label: {
                Image(systemName: "pencil").frame(width: 44, height: 44)
              }.buttonStyle(.borderless).accessibilityLabel("Edit " + anchor.title)
            }
          }
        }
      }
      .navigationDestination(item: $editing) { anchor in
        LayerEditor(topic: topic, db: db, cards: cards, draft: LayerDraft(anchor), saved: open)
      }
      .searchable(text: $query, prompt: "Find map")
      .navigationTitle("Mind maps").navigationBarTitleDisplayMode(.inline)
      .toolbar { Button("Close") { dismiss() } }
      .alert(
        "Cannot open map",
        isPresented: Binding(get: { problem != nil }, set: { if !$0 { problem = nil } })
      ) {
        Button("OK") {}
      } message: {
        Text(problem ?? "")
      }
    }
  }

  private func row(_ title: String, _ id: UUID?) -> some View {
    Button {
      open(id)
    } label: {
      HStack {
        Text(title).multilineTextAlignment(.leading)
        Spacer()
        if current == id { Image(systemName: "checkmark") }
      }.frame(minHeight: 44).contentShape(Rectangle())
    }.accessibilityLabel(title).accessibilityAddTraits(current == id ? .isSelected : [])
  }
}

struct LayerEditor: View {
  let topic: UUID
  let db: Database
  let cards: [NoteCard]
  @State var draft: LayerDraft
  let saved: (UUID?) -> Void
  @State private var query = ""
  @State private var confirming = false
  @State private var problem: String?

  private func save(_ dissolve: Bool = false) {
    do { saved(try draft.save(topic: topic, db: db, dissolve: dissolve)) } catch {
      problem = error.localizedDescription
    }
  }

  var body: some View {
    let byID = Dictionary(uniqueKeysWithValues: cards.map { ($0.id, $0) })
    let chosen = Set(draft.roots)
    Form {
      Section {
        TextField("Map name", text: $draft.name).accessibilityIdentifier("Map name")
      } footer: {
        Text("The Mac recognizes the “Child Map ” prefix. It is added automatically.")
      }
      Section {
        ForEach(Array(draft.roots.enumerated()), id: \.offset) { index, id in
          HStack {
            Text(byID[id].map { NoteTextLinks.displayText($0.heading) } ?? "Unavailable card")
              .lineLimit(3)
            Spacer()
            Button("Move up", systemImage: "arrow.up") {
              draft.roots.swapAt(index, index - 1)
            }.disabled(index == 0).frame(width: 44, height: 44)
            Button("Remove starting card", systemImage: "minus.circle") {
              draft.roots.remove(at: index)
            }.frame(width: 44, height: 44)
          }.buttonStyle(.borderless).labelStyle(.iconOnly)
        }
      } header: {
        Text("Starting cards (\(draft.roots.count))")
      } footer: {
        Text(
          "Each starting card brings its descendants and imported branches. A branch can appear in several maps. Removing it here keeps its cards."
        )
      }
      if draft.original != nil {
        Section {
          Button("Dissolve map", role: .destructive) { confirming = true }
        }
      }
      Section("Add branches") {
        TextField("Find a card or tag", text: $query)
        ForEach(
          cards.filter {
            !chosen.contains($0.id) && !MindMapLayers.isAnchor($0)
              && (query.isEmpty || $0.searchableText.localizedCaseInsensitiveContains(query))
          }
        ) { card in
          let title = NoteTextLinks.displayText(card.heading)
          Button {
            draft.roots.append(card.id)
          } label: {
            Label(title, systemImage: "plus.circle").lineLimit(3).frame(minHeight: 44)
          }.accessibilityLabel("Include " + title)
        }
      }

    }
    .navigationTitle(draft.original == nil ? "New child map" : "Edit child map")
    .navigationBarTitleDisplayMode(.inline)
    .toolbar { Button("Save map") { save() }.disabled(!draft.valid) }
    .alert("Dissolve this map?", isPresented: $confirming) {
      Button("Dissolve", role: .destructive) { save(true) }
      Button("Cancel", role: .cancel) {}
    } message: {
      Text(
        "This removes the map’s starting links. Its title card and all branches stay in the notebook. Cards outside other child maps return to the main map."
      )
    }
    .alert(
      "Cannot save map",
      isPresented: Binding(get: { problem != nil }, set: { if !$0 { problem = nil } })
    ) {
      Button("OK") {}
    } message: {
      Text(problem ?? "")
    }
  }
}
