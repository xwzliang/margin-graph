import SwiftUI
import SQLite3

extension CardLink {
  func neighbor(of id: UUID) -> UUID? {
    if sourceCardId == id { return targetCardId }
    if targetCardId == id { return sourceCardId }
    return nil
  }
}

// Only explicit references belong here. Imported mindLinks can encode
// hierarchy and child maps, and must survive edits to ordinary references.
struct LinkDraft {
  let owner: UUID
  let topic: UUID
  private let original: [CardLink]
  var hasChanges: Bool { links != original }
  var links: [CardLink]

  init(card: NoteCard, links: [CardLink]) {
    owner = card.id
    topic = card.topicId
    original = links.filter { $0.topicId == card.topicId && $0.neighbor(of: card.id) != nil }
    self.links = original
  }

  mutating func add(_ target: NoteCard) {
    guard target.topicId == topic, target.id != owner,
      !links.contains(where: { $0.neighbor(of: owner) == target.id })
    else { return }
    links.append(
      CardLink(topicId: topic, sourceCardId: owner, targetCardId: target.id, label: "Related"))
  }

  struct Change {
    let owner: UUID
    let topic: UUID
    let removed: Set<CardLink>
    let added: Set<CardLink>

    // Only compare and replace the edited references. Other links may
    // have been added outside this editor since the save.
    func apply(in db: Database, forward: Bool) throws {
      let expected = forward ? removed : added
      let replacement = forward ? added : removed
      let conflict = DatabaseError.open("The card’s links changed. Reopen it to review them.")
      if !expected.isEmpty, try !expected.isSubset(of: Set(db.linksForTopic(id: topic))) { throw conflict }
      for link in expected { try db.deleteLink(id: link.id) }
      for link in replacement {
        guard link.topicId == topic, let other = link.neighbor(of: owner), other != owner,
              try db.getCard(id: other)?.topicId == topic else { throw conflict }
        try db.restoreLink(link)
      }
    }
  }

  // Called inside the editor transaction, after the owner has been saved.
  @discardableResult func apply(to db: Database) throws -> Change? {
    guard links != original else { return nil }
    let current = try db.linksForTopic(id: topic).filter { $0.neighbor(of: owner) != nil }
    guard Set(current) == Set(original), try db.getCard(id: owner)?.topicId == topic else {
      throw DatabaseError.open(
        "Links changed while this card was open. Reopen the card to edit them.")
    }
    let unchanged = Set(original)
    var saved = Set<CardLink>()
    for var link in links {
      // Empty strings are ordinary desktop references. A nil one-way
      // label can identify a legacy hierarchy edge during notebook recovery.
      if !unchanged.contains(link) {
        link.label = (link.label ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
      }
      saved.insert(link)
    }
    guard saved != unchanged else { return nil }
    let change = Change(owner: owner, topic: topic, removed: unchanged.subtracting(saved),
                        added: saved.subtracting(unchanged))
    try change.apply(in: db, forward: true)
    return change
  }
}

struct CardLinks: View {
  @Binding var draft: LinkDraft
  let cards: [NoteCard]
  let canSave: Bool
  let open: (UUID) -> Void
  @State private var adding = false
  @Environment(\.dismiss) private var dismiss

  var body: some View {
    let byID = Dictionary(uniqueKeysWithValues: cards.map { ($0.id, $0) })
    Form {
      Section {
        Button("Add link", systemImage: "plus") { adding = true }
      } footer: {
        Text("Changes are saved with the card. Removing a link keeps both cards.")
      }
      if draft.links.isEmpty {
        Text("No linked cards").foregroundStyle(.secondary)
      }
      ForEach($draft.links, id: \.id) { $link in
        let other = link.neighbor(of: draft.owner).flatMap { byID[$0] }
        Section {
          if let other {
            Text(other.heading).font(.headline).lineLimit(4)
            if !other.notesText.isEmpty && other.heading != other.notesText {
              Text(other.notesText).foregroundStyle(.secondary).lineLimit(3)
            }
            LabeledContent("Label") {
              TextField(
                "Link label", text: Binding(get: { link.label ?? "" }, set: { link.label = $0 })
              )
              .multilineTextAlignment(.trailing)
              .accessibilityLabel("Link label").accessibilityIdentifier("Link label")
            }
            Picker("Line", selection: Binding(get: { link.stroke ?? .dashed }, set: { link.stroke = $0 })) {
              Text("Solid").tag(CardLink.Stroke.solid)
              Text("Dashed").tag(CardLink.Stroke.dashed)
            }.pickerStyle(.segmented)
            Picker(
              "Direction",
              selection: Binding(
                get: { link.isBidirectional ? 2 : (link.sourceCardId == draft.owner ? 0 : 1) },
                set: { direction in
                  var updated = link
                  updated.isBidirectional = direction == 2
                  if direction != 2 {
                    updated.sourceCardId = direction == 0 ? draft.owner : other.id
                    updated.targetCardId = direction == 0 ? other.id : draft.owner
                  }
                  link = updated
                })
            ) {
              Text("Outgoing").tag(0)
              Text("Incoming").tag(1)
              Text("Both ways").tag(2)
            }.pickerStyle(.inline)
            Button("Save and open card", systemImage: "arrow.right.circle") { open(other.id) }
              .disabled(!canSave)
          } else {
            Text("Linked card unavailable").foregroundStyle(.secondary)
          }
          Button("Remove link", role: .destructive) {
            let id = link.id
            draft.links.removeAll { $0.id == id }
          }
        }
      }
    }
    .navigationTitle("Card links").navigationBarTitleDisplayMode(.inline)
    .toolbar { Button("Done") { dismiss() } }
    .sheet(isPresented: $adding) {
      LinkPicker(cards: cards, draft: $draft)
    }
  }
}

private struct LinkPicker: View {
  let cards: [NoteCard]
  @Binding var draft: LinkDraft
  @State private var query = ""
  @Environment(\.dismiss) private var dismiss
  var body: some View {
    let linked = Set(draft.links.compactMap { $0.neighbor(of: draft.owner) })
    let matches = cards.filter {
      $0.id != draft.owner && $0.topicId == draft.topic && !linked.contains($0.id)
        && (query.isEmpty || $0.searchableText.localizedCaseInsensitiveContains(query))
    }
    NavigationStack {
      List(matches) { card in
        Button {
          draft.add(card)
          dismiss()
        } label: {
          VStack(alignment: .leading, spacing: 4) {
            Text(card.heading).lineLimit(3)
            if !card.tags.isEmpty {
              Text(card.tags.joined(separator: " · ")).font(.caption).foregroundStyle(.secondary)
            }
          }.frame(maxWidth: .infinity, minHeight: 44, alignment: .leading).contentShape(Rectangle())
        }.buttonStyle(.plain).accessibilityLabel(card.heading)
      }
      .overlay {
        if matches.isEmpty {
          ContentUnavailableView(
            "No matching cards", systemImage: "link",
            description: Text(
              "Choose another card in this notebook. Already linked cards are hidden."))
        }
      }
      .searchable(text: $query, prompt: "Search cards and tags")
      .navigationTitle("Add link").navigationBarTitleDisplayMode(.inline)
      .toolbar { Button("Cancel") { dismiss() } }
    }
  }
}

// Text references travel in the card itself. Never add their derived map
// lines to LinkDraft, which owns only persisted database relationships.
enum LinkField: String, CaseIterable, Identifiable {
  case notes = "Notes"
  case excerpt = "Excerpt"
  var id: Self { self }
  var path: WritableKeyPath<NoteCard, String> {
    self == .notes ? \.notesText : \.highlightText
  }
  func editable(_ card: NoteCard) -> Bool {
    self == .notes ? (card.richComments ?? []).isEmpty : !MindMapLayers.isAnchor(card)
  }
  func references(_ card: NoteCard) -> [NoteTextLinks.Reference] {
    NoteTextLinks.references(in: card[keyPath: path])
  }
  func append(_ target: NoteCard, to card: inout NoteCard) {
    guard editable(card), target.id != card.id else { return }
    let text = card[keyPath: path]
    let label = String(NoteTextLinks.displayText(target.heading).prefix(100))
    // A bare legacy URL consumes a following line as its label. Give it
    // an explicit label before appending another reference.
    var prefix = text
    if let last = references(card).last,
      (text as NSString).substring(from: NSMaxRange(last.range)).trimmingCharacters(
        in: .whitespacesAndNewlines
      ).isEmpty,
      !(text as NSString).substring(with: last.range).hasPrefix("["),
      last.label == "Open linked note"
    {
      prefix = NoteTextLinks.replacing(
        in: text,
        edits: [
          (last.range, NoteTextLinks.markup(label: last.label, target: last.target))
        ])
    }
    card[keyPath: path] =
      prefix + (prefix.isEmpty || prefix.hasSuffix("\n") ? "" : "\n")
      + NoteTextLinks.markup(label: label, target: target.id)
  }
  func replace(
    _ reference: NoteTextLinks.Reference, label: String?, target: UUID? = nil,
    in card: inout NoteCard
  ) {
    guard editable(card), references(card).contains(reference) else { return }
    let value =
      label.map { NoteTextLinks.markup(label: $0, target: target ?? reference.target) } ?? ""
    card[keyPath: path] = NoteTextLinks.replacing(
      in: card[keyPath: path], edits: [(reference.range, value)])
  }
}

struct LinkedDestination: Identifiable {
  var id: UUID { cardID }
  let topic: Topic
  let cardID: UUID

  init(_ id: UUID, db: Database) throws {
    guard let card = try db.cardForNoteLink(id: id), let topic = try db.getTopic(id: card.topicId)
    else {
      throw NotebookLinkError(errorDescription: "This linked card is unavailable in the current library. Switch libraries or import the notebook.")
    }
    self.topic = topic
    cardID = card.id
  }
}

struct TextLinksEditor: View {
  @Binding var card: NoteCard
  let db: Database
  var showsDone = true
  let openNote: (ZettelNote) -> Void
  let open: (UUID) -> Void
  @Environment(\.dismiss) private var dismiss
  @State private var picking: Selection?
  @State private var copied = false
  @State private var rename: Rename?
  @State private var label = ""
  private struct Selection: Identifiable {
    let id = UUID()
    let field: LinkField
    let reference: NoteTextLinks.Reference?
  }
  private struct Rename {
    let field: LinkField
    let reference: NoteTextLinks.Reference
  }

  var body: some View {
    Form {
      Section("Zettelkasten") {
        StudyZettelLinks(card: card, add: { ZettelStudyBridge.append($0, to: &card) }, open: openNote)
      }
      if !LinkField.notes.editable(card) {
        Text(
          "Use Formatted notes to change links inside styled text. You can still open them here.")
      }
      ForEach(LinkField.allCases) { field in
        Section(field.rawValue) {
          if field.editable(card) {
            Button("Add link to " + field.rawValue.lowercased(), systemImage: "plus") {
              picking = Selection(field: field, reference: nil)
            }
          }
          ForEach(field.references(card)) { reference in
            VStack(alignment: .leading, spacing: 8) {
              Text(reference.label).font(.headline)
              Button("Save and open linked card", systemImage: "arrow.right.circle") {
                open(reference.target)
              }
              if field.editable(card) {
                Button("Change destination", systemImage: "arrow.triangle.swap") {
                  picking = Selection(field: field, reference: reference)
                }
                HStack {
                  Button("Rename") {
                    label = reference.label
                    rename = Rename(field: field, reference: reference)
                  }
                  Spacer()
                  Button("Remove", role: .destructive) {
                    field.replace(reference, label: nil, in: &card)
                  }
                }
              }
            }.buttonStyle(.borderless).padding(.vertical, 4)
          }
        }
      }
      Section {
        Button(copied ? "Copied card link" : "Copy card link", systemImage: "doc.on.doc") {
          UIPasteboard.general.string = NoteTextLinks.markup(
            label: String(NoteTextLinks.displayText(card.heading).prefix(100)), target: card.id)
          copied = true
        }
      } footer: {
        Text(
          "Paste the link into another card’s notes or excerpt. Both cards must be in the same library. Save the card to keep changes and make new links available."
        )
      }
    }
    .navigationTitle("Text links").navigationBarTitleDisplayMode(.inline)
    .toolbar { if showsDone { Button("Done") { dismiss() } } }
    .sheet(item: $picking) { selection in
      TextLinkPicker(db: db, owner: card.id) { target in
        if let reference = selection.reference {
          selection.field.replace(reference, label: reference.label, target: target.id, in: &card)
        } else {
          selection.field.append(target, to: &card)
        }
        picking = nil
      }
    }
    .alert(
      "Rename link", isPresented: Binding(get: { rename != nil }, set: { if !$0 { rename = nil } }),
      presenting: rename
    ) { edit in
      TextField("Label", text: $label)
      Button("Apply") { edit.field.replace(edit.reference, label: label, in: &card) }
      Button("Cancel", role: .cancel) {}
    }
  }
}

private struct TextLinkPicker: View {
  let db: Database
  let owner: UUID
  let choose: (NoteCard) -> Void
  @EnvironmentObject private var store: Store
  @Environment(\.dismiss) private var dismiss
  @State private var query = ""
  var body: some View {
    NavigationStack {
      List(
        store.topics.filter { !$0.isBackup && (query.isEmpty || $0.title.localizedCaseInsensitiveContains(query)) }
      ) { topic in
        NavigationLink(topic.title) {
          TextLinkTargets(topic: topic, db: db, owner: owner, choose: choose)
        }
      }
      .navigationTitle("Choose notebook").navigationBarTitleDisplayMode(.inline)
      .searchable(text: $query, prompt: "Find notebook")
      .toolbar { Button("Cancel") { dismiss() } }
    }
  }
}

private struct TextLinkTargets: View {
  let topic: Topic
  let db: Database
  let owner: UUID
  let choose: (NoteCard) -> Void
  @State private var query = ""
  @State private var cards: [NoteCard]?
  @State private var problem: String?
  var body: some View {
    let matches = (cards ?? []).filter {
      query.isEmpty || $0.searchableText.localizedCaseInsensitiveContains(query)
    }
    List(matches) { target in
      Button {
        choose(target)
      } label: {
        VStack(alignment: .leading) {
          Text(NoteTextLinks.displayText(target.heading)).lineLimit(4)
          if let page = target.startPage {
            Text("Page \(page + 1)").font(.caption).foregroundStyle(.secondary)
          }
        }.frame(maxWidth: .infinity, minHeight: 44, alignment: .leading).contentShape(Rectangle())
      }.buttonStyle(.plain).accessibilityLabel(NoteTextLinks.displayText(target.heading))
    }
    .navigationTitle(topic.title).navigationBarTitleDisplayMode(.inline)
    .searchable(text: $query, prompt: "Find card or tag")
    .overlay {
      if let problem {
        Text(problem).padding()
      } else if cards == nil {
        ProgressView()
      } else if matches.isEmpty {
        ContentUnavailableView("No matching cards", systemImage: "rectangle.stack")
      }
    }
    .task(id: topic.id) {
      do {
        let visible = try await Task.detached(priority: .userInitiated) { [topic, db, owner] in
          NoteCard.filterMarginNoteDocumentRootCard(from: try db.notebookGraph(id: topic.id).cards)
            .filter { $0.id != owner }
        }.value
        if !Task.isCancelled { cards = visible }
      } catch { problem = error.localizedDescription }
    }
  }
}

/// Only the projected layer has the parents inferred from imported mind links.
/// Keep local folds by ID so visiting another layer never writes those parents back.
struct LinkedMapLayers {
  private let notes: [NoteCard]
  private let maps: MindMapLayers.Index
  private var folds: [UUID: Bool] = [:]
  private(set) var current: UUID?
  private(set) var displayed: [NoteCard]
  var anchors: [NoteCard] { maps.anchors }

  init(_ notes: [NoteCard] = []) {
    self.notes = notes
    maps = MindMapLayers.Index(notes)
    displayed = maps.cards(in: nil)
  }

  func match(_ term: String) -> UUID? {
    notes.first { $0.title.localizedCaseInsensitiveContains(term) }?.id
  }

  mutating func choose(_ layer: UUID?) {
    guard current != layer else { return }
    current = layer
    displayed = maps.cards(in: layer)
    if !folds.isEmpty {
      for i in displayed.indices {
        if let folded = folds[displayed[i].id] { displayed[i].isFolded = folded }
      }
    }
  }

  mutating func reveal(_ id: UUID) {
    choose(maps.layer(for: id, preferring: current))
    let ancestors = OutlineHierarchy.foldedAncestors(of: id, in: displayed)
    for i in displayed.indices where ancestors.contains(displayed[i].id) {
      displayed[i].isFolded = false
      folds[displayed[i].id] = false
    }
  }

  mutating func toggleFold(_ id: UUID) {
    guard let i = displayed.firstIndex(where: { $0.id == id }) else { return }
    displayed[i].isFolded.toggle()
    folds[id] = displayed[i].isFolded
  }
}

/// Browsing follows references on a separate canvas. Folds, zoom and selection
/// belong to this presentation until the reader explicitly opens a card.
struct LinkedMapPreview: View {
  let source: LinkedDestination
  let db: Database
  let openMain: (UUID) -> Void
  @EnvironmentObject private var store: Store
  @Environment(\.dismiss) private var dismiss
  @State private var topic: Topic?
  @State private var layers = LinkedMapLayers()
  @State private var links: [CardLink] = []
  @State private var textLinks: [CardLink] = []
  @State private var selected: UUID?
  @State private var position = MapScrollPosition()
  @StateObject private var focus = MapSearch()
  @State private var query = ""
  @State private var zoom = CanvasViewport().zoomScale
  @State private var overview: Bool?
  @FocusState private var searching: Bool
  @State private var request: Request?
  @State private var error: String?

  private struct Request: Equatable {
    let load = UUID()
    let topic: Topic
    let target: UUID?
  }

  private func show(_ id: UUID?) {
    position.selecting = false
    position.fitRequested = false
    if let id { layers.reveal(id) }
    selected = id
    focus.choose(id)
  }

  private func chooseLayer(_ id: UUID?) {
    searching = false
    show(nil)
    layers.choose(id)
    position.fitRequested = true
  }

  private func find() {
    searching = false
    let term = query.trimmingCharacters(in: .whitespacesAndNewlines)
    if !term.isEmpty, let id = layers.match(term) { show(id) }
  }

  private var heading: some View {
    Menu {
      ForEach(store.topics.filter { !$0.isBackup }) { item in
        Button(item.title) { request = Request(topic: item, target: nil) }
      }
    } label: {
      VStack(alignment: .leading, spacing: 3) {
        Text(topic?.title ?? source.topic.title).font(.headline).lineLimit(1)
        Text("Browse linked notes").font(.caption).foregroundStyle(.secondary)
      }
    }.frame(minHeight: 44)
  }

  private var openButton: some View {
    Button { openMain(selected ?? source.cardID) } label: {
      Text("Open in Main MindMap").frame(minHeight: 44).contentShape(Rectangle())
    }
  }

  private var closeButton: some View {
    Button { dismiss() } label: {
      Text("Close").frame(minWidth: 44, minHeight: 44).contentShape(Rectangle())
    }.keyboardShortcut(.cancelAction)
  }

  var body: some View {
    VStack(spacing: 0) {
      ViewThatFits(in: .horizontal) {
        HStack {
          heading.fixedSize(horizontal: true, vertical: false)
          Spacer()
          openButton.fixedSize(horizontal: true, vertical: false)
          closeButton
        }
        VStack(alignment: .leading, spacing: 0) {
          HStack {
            heading
            Spacer()
            closeButton
          }
          openButton
        }
      }.padding(.horizontal, 12)
      HStack {
        TextField("Find a note", text: $query).textFieldStyle(.roundedBorder).frame(minWidth: 100)
          .focused($searching).onSubmit(find)
        Button(action: find) {
          Text("Find").frame(minWidth: 44, minHeight: 44).contentShape(Rectangle())
        }.disabled(query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
        Button {
          searching = false
          request = Request(topic: source.topic, target: source.cardID)
        } label: {
          ViewThatFits(in: .horizontal) {
            Text("Center Linked Note").fixedSize()
            Image(systemName: "scope")
          }.frame(minWidth: 44, minHeight: 44)
        }.accessibilityLabel("Center Linked Note")
      }.padding(.horizontal, 12)
      Divider()
      Study(position: position, cards: layers.displayed,
            links: ReferenceLinkGeometry.displayed(explicit: links, text: textLinks, selected: selected),
            map: true, selected: $selected, matchIDs: [], search: focus, select: { card in
              if MindMapLayers.isAnchor(card) { chooseLayer(card.id) } else { show(card.id) }
            }, toolbarID: .constant(nil), edits: nil, fold: { layers.toggleFold($0.id) },
            zoom: $zoom, overviewExpanded: $overview, outlineFilter: .constant(OutlineFilter()))
        .id(layers.current)
        .background { MapPaper(position: position) }
        .overlay {
          if !position.selecting && !searching {
            MapLayerMenu(compact: false, anchors: layers.anchors, current: layers.current, choose: chooseLayer)
              .id(topic?.id)
              .padding(.top, MapCornerLayout.layerInset)
          }
        }
        .environment(\.openURL, OpenURLAction { url in
          guard case let .openCard(id) = DeepLinkHandler.parse(url) else { return .discarded }
          do {
            let next = try LinkedDestination(id, db: db)
            request = Request(topic: next.topic, target: next.cardID)
          } catch { self.error = error.localizedDescription }
          return .handled
        })
    }
    .accessibilityElement(children: .contain)
    .accessibilityIdentifier("Linked map preview")
    .onAppear { request = Request(topic: source.topic, target: source.cardID) }
    .task(id: request) {
      guard let request else { return }
      do {
        let (preview, connections, inline) = try await Task.detached(priority: .userInitiated) { [db] in
          let graph = try db.notebookGraph(id: request.topic.id)
          let notes = NoteCard.filterMarginNoteDocumentRootCard(from: graph.cards)
          return (LinkedMapLayers(notes), graph.links, NoteTextLinks.connections(in: notes))
        }.value
        guard !Task.isCancelled else { return }
        topic = request.topic
        layers = preview
        links = connections
        textLinks = inline
        zoom = CanvasViewport().zoomScale
        if let id = request.target { show(id) } else { chooseLayer(nil) }
      } catch { if !Task.isCancelled { self.error = error.localizedDescription } }
    }
    .alert("MarginGraph", isPresented: Binding(get: { error != nil }, set: { if !$0 { error = nil } })) {
      Button("OK") { error = nil }
    } message: { Text(error ?? "") }
  }
}
