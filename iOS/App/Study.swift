import SwiftUI

private let colors: [UIColor] = [
  .systemYellow, .systemGreen, .systemBlue, .systemPink, .systemOrange, .systemPurple,
]
func palette(_ index: Int) -> UIColor { colors.indices.contains(index) ? colors[index] : colors[0] }
extension NoteCard {
  var heading: String {
    [title, highlightText, notesText].first { !$0.isEmpty } ?? "Untitled card"
  }
  var searchableText: String {
    ([title, highlightText, notesText] + tags + excerptSegments.map(\.text)).joined(separator: " ")
  }
}

// Normalize missing parents and cycles exactly as the desktop outline exports do.
private struct Branch: Identifiable {
  let card: NoteCard
  let depth: Int
  var id: UUID { card.id }
  static func rows(_ cards: [NoteCard], expanded: Bool) -> [Branch] {
    let groups = OutlineHierarchy.group(cards)
    var rows: [Branch] = []
    func visit(_ parent: UUID?, depth: Int) {
      for var card in groups[parent] ?? [] {
        card.groupNoteId = parent
        rows.append(Branch(card: card, depth: depth))
        if expanded || !card.isFolded { visit(card.id, depth: depth + 1) }
      }
    }
    visit(nil, depth: 0)
    return rows
  }
}

// Keep imported coordinates in database space. Only the displayed frames
// are translated to make negative coordinates reachable in a ScrollView.
struct MobileMapLayout {
  var tree: TreeLayoutResult
  var inset = CGPoint.zero

  init(_ cards: [NoteCard], freeform: Bool) {
    tree = TreeLayout.layout(cards: cards)
    guard freeform else { return }
    let pins = Dictionary(
      uniqueKeysWithValues: cards.compactMap { card -> (UUID, CGPoint)? in
        guard tree.frames[card.id] != nil, let p = card.mindPos,
          abs(p.x) <= 100_000, abs(p.y) <= 100_000
        else { return nil }
        return (card.id, p)
      })
    guard !pins.isEmpty else { return }
    inset = CGPoint(
      x: max(0, 20 - (pins.values.map(\.x).min() ?? 20)),
      y: max(0, 20 - (pins.values.map(\.y).min() ?? 20)))
    // Reserve saved positions first. Imported cards can share coordinates.
    // Pack collisions downward without rewriting any other card.
    // Index occupied tiles so distant cards need no pairwise comparisons.
    var occupied: [Int: [Int: [CGRect]]] = [:]
    func tiles(_ start: CGFloat, _ end: CGFloat) -> ClosedRange<Int> {
      Int(start / 256)...Int((end + 12) / 256)
    }
    for card in cards.sorted(by: { (pins[$0.id] != nil) && (pins[$1.id] == nil) }) {
      guard var frame = tree.frames[card.id] else { continue }
      frame.origin = pins[card.id] ?? frame.origin
      frame = frame.offsetBy(dx: inset.x, dy: inset.y)
      let columns = tiles(frame.minX, frame.maxX)
      while true {
        var nextY = frame.minY
        for x in columns {
          for y in tiles(frame.minY, frame.maxY) {
            for other in occupied[x]?[y] ?? []
            where frame.intersects(other.insetBy(dx: -12, dy: -12)) {
              nextY = max(nextY, other.maxY + 12)
            }
          }
        }
        guard nextY > frame.minY else { break }
        frame.origin.y = nextY
      }
      for x in columns {
        for y in tiles(frame.minY, frame.maxY) {
          occupied[x, default: [:]][y, default: []].append(frame)
        }
      }
      tree.frames[card.id] = frame
    }
  }

  func destination(from origin: CGPoint, drag: CGSize, scale: CGFloat) -> CGPoint {
    CGPoint(
      x: max(20, origin.x + drag.width / scale) - inset.x,
      y: max(20, origin.y + drag.height / scale) - inset.y)
  }
}

extension Database {
  func setMapPosition(_ point: CGPoint?, for card: NoteCard) throws {
    try transaction {
      guard let current = try getCard(id: card.id), current.topicId == card.topicId,
        current.mindPos == card.mindPos
      else {
        throw DatabaseError.open("The card moved or changed. Reopen the notebook and try again.")
      }
      if let point, !(abs(point.x) <= 100_000 && abs(point.y) <= 100_000) {
        throw DatabaseError.open("Move the card closer to the map origin.")
      }
      try withStatement("UPDATE cards SET mind_x = ?, mind_y = ?, updated_at = ? WHERE id = ?") {
        statement in
        bind(point.map { Double($0.x) }, to: 1, in: statement)
        bind(point.map { Double($0.y) }, to: 2, in: statement)
        bind(Date().timeIntervalSince1970, to: 3, in: statement)
        bind(card.id.uuidString, to: 4, in: statement)
        try requireDone(statement)
      }
    }
  }
}

struct Study: View {
  let cards: [NoteCard]
  let links: [CardLink]
  let map: Bool
  let selected: UUID?
  let select: (NoteCard) -> Void
  let move: (NoteCard, CGPoint?) -> Void
  let fold: (NoteCard) -> Void
  @AppStorage("freeformMap") private var freeform = false
  @Binding var zoom: CGFloat
  @Binding var query: String
  @State private var arranging = false
  var body: some View {
    let rows = Branch.rows(cards, expanded: !map && !query.isEmpty)
    let parents = Set(cards.compactMap(\.groupNoteId))
    if cards.isEmpty {
      ContentUnavailableView(
        "No cards yet", systemImage: "rectangle.stack",
        description: Text("Tap + to write a card, or select PDF text and tap Excerpt."))
    } else if map {
      let placement = MobileMapLayout(rows.map(\.card), freeform: freeform)
      let layout = placement.tree
      let width = (layout.frames.values.map(\.maxX).max() ?? 0) + 40
      let height = (layout.frames.values.map(\.maxY).max() ?? 0) + 40
      let focus = selected.flatMap { layout.frames[$0] == nil ? nil : $0 } ?? rows.first?.id
      ZoomCanvas(
        width: width, height: height, focus: focus, zoom: $zoom, freeform: $freeform, arranging: $arranging
      ) {
        scale in
        ZStack(alignment: .topLeading) {
          Canvas { context, _ in
            for row in rows {
              if let parent = row.card.groupNoteId,
                let path = layout.connectorPath(parentID: parent, childID: row.id)
              {
                context.stroke(Path(path), with: .color(.secondary), lineWidth: 2)
              }
            }
            for link in links {
              if let path = layout.relationPath(
                sourceID: link.sourceCardId, targetID: link.targetCardId)
              {
                context.stroke(
                  Path(path), with: .color(.teal), style: StrokeStyle(lineWidth: 2, dash: [5, 4]))
              }
            }
          }
          ForEach(rows) { row in
            if let r = layout.frames[row.id] {
              Group {
                if freeform && arranging {
                  MovableCard(
                    card: row.card,
                    move: { delta in
                      move(
                        row.card,
                        delta.map { placement.destination(from: r.origin, drag: $0, scale: scale) })
                    }, scale: scale)
                } else {
                  node(row.card, branch: parents.contains(row.id))
                    .frame(width: r.width - 12, height: r.height - 12).clipped().contentShape(
                      Rectangle())
                }
              }
              .padding(6).frame(width: r.width, height: r.height, alignment: .leading)
              .background(
                Color(uiColor: palette(row.card.colorIndex)).opacity(0.18),
                in: RoundedRectangle(cornerRadius: 10)
              )
              .overlay(
                RoundedRectangle(cornerRadius: 10).stroke(
                  selected == row.id ? Color.teal : Color.secondary.opacity(0.4))
              )
              .offset(x: r.minX, y: r.minY).id(row.id)
            }
          }
        }
      }
    } else {
      VStack {
        TextField("Search cards and tags", text: $query).textFieldStyle(.roundedBorder).padding(
          .horizontal)
        List(
          rows.filter {
            query.isEmpty || $0.card.searchableText.localizedCaseInsensitiveContains(query)
          }
        ) { row in
          node(row.card, branch: parents.contains(row.id)).padding(
            .leading, CGFloat(min(row.depth, 6)) * 14)
        }.listStyle(.plain)
      }
    }
  }
  func node(_ card: NoteCard, branch: Bool) -> some View {
    HStack(spacing: 5) {
      if branch {
        Button(
          card.isFolded ? "Expand" : "Collapse",
          systemImage: card.isFolded ? "chevron.right" : "chevron.down"
        ) { fold(card) }.labelStyle(.iconOnly)
      }
      Button {
        select(card)
      } label: {
        VStack(alignment: .leading, spacing: 3) {
          CardImage(key: card.highlightPicHash, limit: 100)
          if card.heading == card.notesText, !(card.richComments ?? []).isEmpty {
            NotePreview(card: card, compact: true).lineLimit(3)
          } else {
            Text(card.heading).font(map ? .caption.bold() : .headline).lineLimit(2)
          }
          if !map, card.highlightPicHash != nil, !card.highlightText.isEmpty,
            card.highlightText != card.heading
          {
            Text(card.highlightText).font(.subheadline).lineLimit(3)
          }
          if !card.notesText.isEmpty && card.notesText != card.heading {
            NotePreview(card: card, compact: true).font(.caption).lineLimit(3)
          }
          if !card.tags.isEmpty {
            Text(card.tags.joined(separator: " · ")).font(.caption2).foregroundStyle(.secondary)
          }
        }.frame(maxWidth: .infinity, alignment: .leading).contentShape(Rectangle())
      }.accessibilityLabel(card.heading)
    }.buttonStyle(.plain)
  }
}

struct Editor: View {
  @State var card: NoteCard
  let cards: [NoteCard]
  let db: Database
  @State var relations: LinkDraft
  let follow: (UUID) -> Void
  let changed: () throws -> Void
  let read: (NoteCard, HighlightRect?) -> Void
  @EnvironmentObject var store: Store
  @Environment(\.dismiss) private var dismiss
  @State private var deck: UUID?
  @State private var formatting = false
  @State private var deleting = false
  @State private var error: String?
  private var original: NoteCard? { cards.first { $0.id == card.id } }
  private var parents: [NoteCard] {
    let excluded = Set(card.allDescendants(in: cards).map(\.id) + [card.id])
    return cards.filter { !excluded.contains($0.id) }
  }
  private var canSave: Bool {
    !card.searchableText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
  }
  func commit(delete: Bool = false, opening: UUID? = nil) {
    do {
      try db.transaction {
        if delete {
          let storedParent = try db.getCard(id: card.id)?.groupNoteId
          for var neighbor in try db.cardsForTopic(id: card.topicId)
          where neighbor.groupNoteId == card.id || neighbor.mindLinks.contains(card.id) {
            if neighbor.groupNoteId == card.id { neighbor.groupNoteId = storedParent }
            neighbor.mindLinks.removeAll { $0 == card.id }
            try db.updateCard(neighbor)
          }
          for link in try db.linksForTopic(id: card.topicId)
          where link.sourceCardId == card.id || link.targetCardId == card.id {
            try db.deleteLink(id: link.id)
          }
          try db.deleteCard(id: card.id)
        } else {
          var saved = card
          saved.tags = saved.tags.map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.filter
          { !$0.isEmpty }
          // A hidden synthetic root can make a stored child appear top-level.
          if let original {
            guard let stored = try db.getCard(id: card.id), stored.topicId == card.topicId else {
              throw DatabaseError.open("This card is no longer in the notebook.")
            }
            guard stored.updatedAt == original.updatedAt,
              stored.excerptSegments == original.excerptSegments,
              stored.highlightText == original.highlightText,
              stored.highlightRects == original.highlightRects,
              stored.notesText == original.notesText, stored.title == original.title
            else { throw DatabaseError.open("This card changed. Reopen it before editing.") }
            if original.groupNoteId == card.groupNoteId { saved.groupNoteId = stored.groupNoteId }
            saved.mindLinks = stored.mindLinks
            saved.mindPos = stored.mindPos
            saved.isFolded = stored.isFolded
          }
          if let opening, try db.getCard(id: opening)?.topicId != card.topicId {
            throw DatabaseError.open("The linked card is no longer in this notebook.")
          }
          saved.updatedAt = Date()
          try db.updateCard(saved)
          try relations.apply(to: db)
          if let deck { try db.addCardsToDeck(cardIds: [card.id], deckId: deck) }
        }
      }
      try changed()
      if let opening { follow(opening) }
      dismiss()
    } catch { self.error = error.localizedDescription }
  }
  var body: some View {
    NavigationStack {
      Form {
        Section("Card") {
          if let key = card.highlightPicHash, !key.isEmpty {
            NavigationLink("Recognize text") {
              if let url = store.library.imageURL(key) {
                ImageTextReview(source: .saved(url), existing: card.highlightText, savingImage: false) {
                  card.highlightText = $0
                }
              } else {
                ContentUnavailableView("Image unavailable", systemImage: "photo",
                  description: Text("Import a library folder that includes this card’s image."))
              }
            }
          }
          CardImage(key: card.highlightPicHash, limit: 520)
          TextField("Title", text: $card.title, axis: .vertical)
            .accessibilityLabel("Title").accessibilityIdentifier("Title")
          if !card.usesPassageEditor {
            TextField("Excerpt", text: $card.highlightText, axis: .vertical)
          } else {
            NavigationLink {
              PassageEditor(card: $card, canSave: canSave) { line in
                commit()
                if error == nil { read(card, line) }
              }
            } label: {
              VStack(alignment: .leading, spacing: 4) {
                Text("Passages (\(card.effectiveSegments.count))")
                Text(card.highlightText.isEmpty ? card.passageText : card.highlightText)
                  .font(.subheadline).foregroundStyle(.secondary).lineLimit(4)
              }
            }.accessibilityLabel("Passages")
          }
          if (card.richComments ?? []).isEmpty {
            TextField("Notes or answer", text: $card.notesText, axis: .vertical).lineLimit(3...12)
          } else {
            NotePreview(card: card).lineLimit(12)
          }
          Button("Formatted notes", systemImage: "textformat") { formatting = true }
          TextField(
            "Tags, separated by commas",
            text: Binding(
              get: { card.tags.joined(separator: ",") },
              set: { card.tags = $0.components(separatedBy: ",") }))
        }
        Section("Organize") {
          Picker("Parent", selection: $card.groupNoteId) {
            Text("Top level").tag(UUID?.none)
            ForEach(parents) { Text(String($0.heading.prefix(60))).tag(Optional($0.id)) }
          }
          NavigationLink {
            CardLinks(draft: $relations, cards: cards, canSave: canSave) { commit(opening: $0) }
          } label: {
            LabeledContent("Card links", value: String(relations.links.count))
          }.accessibilityLabel("Card links")
          Picker("Highlight", selection: $card.colorIndex) {
            ForEach(colors.indices, id: \.self) { i in
              Text(["Yellow", "Green", "Blue", "Pink", "Orange", "Purple"][i]).tag(i)
            }
          }
          Picker("Add to deck", selection: $deck) {
            Text("No change").tag(UUID?.none)
            ForEach(store.decks) { Text($0.title).tag(Optional($0.id)) }
          }
        }
        if let time = card.videoStartTime, original != nil {
          Button("Save and open at " + time.formatted() + " seconds") {
            commit()
            if error == nil { read(card, nil) }
          }
        }
        if let page = card.startPage, original != nil,
          !card.usesPassageEditor || card.effectiveSegments.allSatisfy({ $0.rects.isEmpty })
        {
          Button("Save and read page \(page+1)") {
            commit()
            if error == nil { read(card, nil) }
          }
        }
        if original != nil { Button("Delete card", role: .destructive) { deleting = true } }
      }
      .navigationTitle(original == nil ? "New card" : "Edit card").navigationBarTitleDisplayMode(
        .inline
      )
      .toolbar {
        ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
        ToolbarItem(placement: .confirmationAction) {
          Button("Save") { commit() }.disabled(!canSave)
        }
      }
      .sheet(isPresented: $formatting) { FormattedEditor(card: $card) }
      .confirmationDialog("Delete this card?", isPresented: $deleting) {
        Button("Delete card", role: .destructive) { commit(delete: true) }
      }
    }
    .alert(
      "Could not save", isPresented: Binding(get: { error != nil }, set: { _ in error = nil })
    ) {
      Button("OK") {}
    } message: {
      Text(error ?? "")
    }
  }
}

struct Review: View {
  var topic: UUID? = nil
  var deck: UUID? = nil
  @EnvironmentObject var store: Store
  @State private var queue: [NoteCard] = []
  @State private var revealed = false
  @State private var error: String?
  var body: some View {
    VStack {
      if let card = queue.first {
        Text("\(queue.count) remaining").foregroundStyle(.secondary)
        ScrollView {
          VStack(spacing: 18) {
            Text(
              card.title.isEmpty && card.highlightText.isEmpty
                ? ClozeParser.masked(card.notesText)
                : ClozeParser.masked(card.title + "\n" + card.highlightText)
            ).font(.title2)
            CardImage(key: card.highlightPicHash, limit: 440)
            if revealed {
              Divider()
              let prompt = [card.title, card.highlightText].filter { !$0.isEmpty }.joined(
                separator: "\n\n")
              if !prompt.isEmpty { Text(ClozeParser.revealed(prompt)) }
              if !card.notesText.isEmpty {
                if ClozeParser.revealed(card.notesText) == card.notesText {
                  NotePreview(card: card)
                } else {
                  Text(ClozeParser.revealed(card.notesText))
                }
              }
            }
          }.textSelection(.enabled).padding()
        }
        if revealed {
          HStack {
            ForEach([1, 3, 4, 5], id: \.self) { grade in
              Button(["", "Again", "", "Hard", "Good", "Easy"][grade]) {
                do {
                  guard let db = store.db else { return }
                  try db.transaction {
                    _ = try db.recordCardReview(id: card.id, quality: grade)
                    if let id = deck ?? topic { try db.recordDeckReview(id: id) }
                  }
                  queue.removeFirst()
                  revealed = false
                } catch { self.error = error.localizedDescription }
              }
            }
          }.buttonStyle(.bordered)
        } else {
          Button("Show answer") { revealed = true }.buttonStyle(.borderedProminent)
        }
      } else {
        ContentUnavailableView("No cards due", systemImage: "checkmark.circle")
      }
      if let error { Text(error).foregroundStyle(.red) }
    }.padding().navigationTitle("Review").navigationBarTitleDisplayMode(.inline)
      .task {
        do {
          if let topic, let db = store.db {
            let ids = Set(
              NoteCard.filterMarginNoteDocumentRootCard(from: try db.cardsForTopic(id: topic)).map(
                \.id))
            queue = try db.dueCardsForTopic(id: topic).filter { ids.contains($0.id) }
          } else if let deck {
            queue = try store.db?.dueCardsForDeck(deckId: deck) ?? []
          }
        } catch { self.error = error.localizedDescription }
      }
  }
}

private struct MovableCard: View {
  let card: NoteCard
  let move: (CGSize?) -> Void
  let scale: CGFloat
  @GestureState private var delta = CGSize.zero
  var body: some View {
    VStack(spacing: 0) {
      Label(card.heading, systemImage: "arrow.up.and.down.and.arrow.left.and.right")
        .font(.caption.bold()).lineLimit(2)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .contentShape(Rectangle())
        .accessibilityIdentifier("Move " + card.heading)
        .accessibilityAction(named: "Move left") { move(CGSize(width: -20 * scale, height: 0)) }
        .accessibilityAction(named: "Move right") { move(CGSize(width: 20 * scale, height: 0)) }
        .accessibilityAction(named: "Move up") { move(CGSize(width: 0, height: -20 * scale)) }
        .accessibilityAction(named: "Move down") { move(CGSize(width: 0, height: 20 * scale)) }
        .gesture(
          DragGesture(minimumDistance: 3, coordinateSpace: .global)
            .updating($delta) { value, state, _ in state = value.translation }
            .onEnded { move($0.translation) })
      if card.mindPos != nil {
        Button("Reset position") { move(nil) }.font(.caption).frame(minHeight: 36)
      }
    }
    .overlay {
      if delta != .zero {
        Text(card.heading).lineLimit(1).padding(8).background(.regularMaterial, in: Capsule())
          .offset(x: delta.width / scale, y: delta.height / scale).allowsHitTesting(false)
      }
    }
  }
}

// Pinching changes the transform only. Keep hierarchy traversal and text measurement outside it.
private struct ZoomCanvas<Content: View>: View {
  let width: CGFloat
  let height: CGFloat
  let focus: UUID?
  @Binding var zoom: CGFloat
  @Binding var freeform: Bool
  @Binding var arranging: Bool
  @ViewBuilder let content: (CGFloat) -> Content
  @GestureState private var pinch: CGFloat = 1
  var body: some View {
    let scale = min(2, max(0.3, zoom * pinch))
    VStack {
      ScrollViewReader { proxy in
        GeometryReader { viewport in
          ScrollView([.horizontal, .vertical]) {
            content(scale).frame(width: width, height: height).scaleEffect(
              scale, anchor: .topLeading
            )
            .frame(width: width * scale, height: height * scale, alignment: .topLeading)
            .frame(
              minWidth: viewport.size.width, minHeight: viewport.size.height, alignment: .topLeading
            )
          }
        }
        .onChange(of: freeform, initial: true) { _, _ in
          if let focus { proxy.scrollTo(focus, anchor: .center) }
        }
        .onChange(of: focus) { _, id in
          if let id { proxy.scrollTo(id, anchor: .center) }
        }
      }.scrollDisabled(freeform && arranging).clipped().contentShape(Rectangle())
        .simultaneousGesture(
          MagnifyGesture().updating($pinch) { value, state, _ in state = value.magnification }
            .onEnded { zoom = min(2, max(0.3, zoom * $0.magnification)) })
      if freeform && arranging {
        Text("Drag a card by its title. Tap Done to pan.").font(.caption).foregroundStyle(
          .secondary)
      }
      ViewThatFits(in: .horizontal) {
        HStack(spacing: 16) {
          layoutControls
          zoomControls(scale)
        }
        VStack(spacing: 0) {
          layoutControls
          zoomControls(scale)
        }
      }.padding(.horizontal, 8)
    }
  }

  private var layoutControls: some View {
    HStack {
      Button(freeform ? "Tree" : "Freeform") {
        arranging = false
        freeform.toggle()
      }.accessibilityLabel(freeform ? "Use tree layout" : "Use freeform layout")
      if freeform {
        Button(arranging ? "Done" : "Move cards") { arranging.toggle() }
      }
    }.font(.subheadline).frame(minHeight: 44)
  }

  private func zoomControls(_ scale: CGFloat) -> some View {
    HStack(spacing: 0) {
      Button("Zoom out", systemImage: "minus.magnifyingglass") { zoom = max(0.3, zoom - 0.2) }
        .frame(minWidth: 44, minHeight: 44)
      Button("\(Int((scale * 100).rounded()))%") { zoom = 1 }.monospacedDigit()
      Button("Zoom in", systemImage: "plus.magnifyingglass") { zoom = min(2, zoom + 0.2) }
        .frame(minWidth: 44, minHeight: 44)
    }.labelStyle(.iconOnly)
  }
}

private struct CardImage: View {
  @EnvironmentObject var store: Store
  let key: String?
  let limit: CGFloat
  @State private var image: UIImage?
  var body: some View {
    if let key {
      Group {
        if let image {
          Image(uiImage: image).resizable().scaledToFit().frame(maxHeight: limit)
            .accessibilityLabel("Image excerpt")
        } else {
          Text("Image unavailable").font(.caption).foregroundStyle(.secondary)
        }
      }.task(id: key) {
        image = nil
        let library = store.library
        let pixels = Int(limit * 3)
        let preview = await Task.detached(priority: .utility) { () -> UIImage? in
          guard let url = library.imageURL(key),
            let cg = try? ExcerptImage.saved(url).pixels(limit: pixels)
          else { return nil }
          return UIImage(cgImage: cg)
        }.value
        if !Task.isCancelled { image = preview }
      }
    }
  }
}

struct DeckDetail: View {
  let id: UUID
  @EnvironmentObject var store: Store
  @Environment(\.dismiss) private var dismiss
  @State private var cards: [NoteCard] = []
  @State private var due: Set<UUID> = []
  @State private var lastReview: Date?
  @State private var query = ""
  @State private var adding = false
  @State private var renaming = false
  @State private var deleting = false
  @State private var name = ""
  @State private var share: SharedFile?
  private var deck: CardDeck? { store.decks.first { $0.id == id } }

  private func reload() throws {
    guard let db = store.db else { return }
    cards = try db.cardsForDeck(deckId: id)
    due = Set(try db.dueCardsForDeck(deckId: id).map(\.id))
    lastReview = try db.allDeckReviews()[id]
  }

  var body: some View {
    List {
      Section {
        NavigationLink {
          Review(deck: id)
        } label: {
          Label("Review due cards (\(due.count))", systemImage: "rectangle.stack")
        }
        Button("Add cards", systemImage: "plus") { adding = true }
        Button("Share Anki TSV", systemImage: "square.and.arrow.up") {
          store.run { share = try SharedFile("Deck.tsv", text: AnkiExporter.export(cards: cards)) }
        }.disabled(cards.isEmpty)
      } footer: {
        if let lastReview { Text("Last reviewed \(lastReview.formatted())") }
      }
      Section("Cards (\(cards.count))") {
        ForEach(
          cards.filter {
            query.isEmpty || $0.searchableText.localizedCaseInsensitiveContains(query)
          }
        ) { card in
          let topic = store.topics.first { $0.id == card.topicId }
          NavigationLink {
            if let topic, let db = store.db {
              Reader(topic: topic, db: db, initialCard: card.id)
            } else {
              ContentUnavailableView("Notebook unavailable", systemImage: "book.closed")
            }
          } label: {
            VStack(alignment: .leading) {
              Text(card.heading).lineLimit(3)
              Text(
                [topic?.title, due.contains(card.id) ? "Due" : nil].compactMap { $0 }.joined(
                  separator: " · ")
              )
              .font(.caption).foregroundStyle(.secondary)
            }
          }.swipeActions {
            Button("Remove", role: .destructive) {
              store.run {
                try store.db?.removeCardsFromDeck(cardIds: [card.id], deckId: id)
                try reload()
              }
            }
          }
        }
      }
      Section {
        Button("Rename deck") {
          name = deck?.title ?? ""
          renaming = true
        }
        Button("Delete deck", role: .destructive) { deleting = true }
      }
    }
    .navigationTitle(deck?.title ?? "Deck")
    .searchable(text: $query, prompt: "Find a card")
    .onAppear { store.run { try reload() } }
    .sheet(item: $share) { ShareSheet(file: $0) }
    .sheet(isPresented: $adding) {
      DeckPicker(existing: Set(cards.map(\.id))) { ids in
        guard let db = store.db else { return }
        try db.transaction { try db.addCardsToDeck(cardIds: ids, deckId: id) }
        try reload()
      }
    }
    .alert("Rename deck", isPresented: $renaming) {
      TextField("Name", text: $name)
      Button("Save") {
        store.run {
          guard var updated = deck else { return }
          updated.title = name.trimmingCharacters(in: .whitespacesAndNewlines)
          updated.updatedAt = Date()
          try store.db?.updateDeck(updated)
          try store.refresh()
        }
      }.disabled(name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
      Button("Cancel", role: .cancel) {}
    }
    .alert("Delete this deck?", isPresented: $deleting) {
      Button("Delete", role: .destructive) {
        store.run {
          try store.db?.deleteDeck(id: id)
          try store.refresh()
          dismiss()
        }
      }
      Button("Cancel", role: .cancel) {}
    } message: {
      Text("Notebook cards and their review schedules will be kept.")
    }
  }
}

private struct DeckPicker: View {
  let existing: Set<UUID>
  let save: ([UUID]) throws -> Void
  @EnvironmentObject var store: Store
  @Environment(\.dismiss) private var dismiss
  @State private var selection: Set<UUID> = []
  @State private var error: String?
  var body: some View {
    NavigationStack {
      List(store.topics) { topic in
        NavigationLink(topic.title) {
          DeckCandidates(topic: topic, existing: existing, selection: $selection)
        }
      }
      .navigationTitle("Choose notebooks")
      .toolbar { ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } } }
    }
    .safeAreaInset(edge: .bottom) {
      Button("Add selected (\(selection.count))") {
        do {
          try save(Array(selection))
          dismiss()
        } catch { self.error = error.localizedDescription }
      }.buttonStyle(.borderedProminent).disabled(selection.isEmpty).padding()
    }
    .alert(
      "Could not add cards",
      isPresented: Binding(get: { error != nil }, set: { _ in error = nil })
    ) {
      Button("OK") {}
    } message: {
      Text(error ?? "")
    }
  }
}

private struct DeckCandidates: View {
  let topic: Topic
  let existing: Set<UUID>
  @Binding var selection: Set<UUID>
  @EnvironmentObject var store: Store
  @State private var cards: [NoteCard] = []
  @State private var query = ""
  @State private var error: String?
  var body: some View {
    let visible = cards.filter {
      query.isEmpty || $0.searchableText.localizedCaseInsensitiveContains(query)
    }
    let ids = Set(visible.map(\.id))
    let all = ids.isSubset(of: selection)
    List {
      if let error {
        Text(error).foregroundStyle(.red)
      } else if visible.isEmpty {
        Text("No matching cards left to add.")
      } else {
        Button(all ? "Clear visible" : "Select visible") {
          if all { selection.subtract(ids) } else { selection.formUnion(ids) }
        }
        ForEach(visible) { card in
          Button {
            if !selection.insert(card.id).inserted { selection.remove(card.id) }
          } label: {
            Label(
              card.heading,
              systemImage: selection.contains(card.id) ? "checkmark.circle.fill" : "circle"
            ).lineLimit(3)
          }.accessibilityValue(selection.contains(card.id) ? "Selected" : "Unselected")
        }
      }
    }
    .navigationTitle(topic.title)
    .searchable(text: $query, prompt: "Search cards and tags")
    .task {
      do {
        guard let db = store.db else { return }
        cards = NoteCard.filterMarginNoteDocumentRootCard(from: try db.cardsForTopic(id: topic.id))
          .filter { !existing.contains($0.id) }
      } catch { self.error = error.localizedDescription }
    }
  }
}
