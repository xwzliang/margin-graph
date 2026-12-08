import SwiftUI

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

  // Called inside the editor transaction, after the owner has been saved.
  func apply(to db: Database) throws {
    guard links != original else { return }
    let current = try db.linksForTopic(id: topic).filter { $0.neighbor(of: owner) != nil }
    guard Set(current) == Set(original), try db.getCard(id: owner)?.topicId == topic else {
      throw DatabaseError.open(
        "Links changed while this card was open. Reopen the card to edit them.")
    }
    let kept = Set(links.map(\.id))
    let unchanged = Set(original)
    for link in original where !kept.contains(link.id) { try db.deleteLink(id: link.id) }
    for var link in links where !unchanged.contains(link) {
      guard link.topicId == topic, let other = link.neighbor(of: owner), other != owner,
        try db.getCard(id: other)?.topicId == topic
      else {
        throw DatabaseError.open("The linked card is no longer in this notebook.")
      }
      // Empty strings are ordinary desktop references. A nil one-way
      // label can identify a legacy hierarchy edge during notebook recovery.
      link.label = (link.label ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
      try db.insertLink(link)
    }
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
