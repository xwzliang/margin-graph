import SwiftUI

struct MapBatchActions {
    let db: Database
    let layer: UUID?
    let complete: (MapBatchChange) -> Void
}

struct MapBatchSheet: View {
    let ids: [UUID]
    let actions: MapBatchActions
    let finish: () -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var cards: [NoteCard] = []
    @State private var decks: [CardDeck] = []
    @State private var links: [CardLink] = []
    @State private var original: CardLink?
    @State private var mode: Mode?
    @State private var input = ""
    @State private var note = ""
    @State private var direction = 0
    @State private var stroke = CardLink.Stroke.solid
    @State private var error: String?

    enum Mode: String, CaseIterable {
        case color = "Change Color", tag = "Add Tags", deck = "Add to Deck"
        case group = "Group Under New Parent", distill = "Distill Selection to Permanent Note"
        case link = "Cross-Link"
    }

    var body: some View {
        VStack(spacing: 12) {
            HStack {
                Button(mode == nil ? "Cancel" : "Back") {
                    if mode == nil { dismiss() }
                    else { mode = nil; input = ""; error = nil }
                }.keyboardShortcut(.cancelAction)
                Spacer()
                Text("\(ids.count) selected").font(.headline)
            }
            Divider()
            if let error { Text(error).font(.callout).foregroundStyle(.red) }
            ScrollView {
                VStack(alignment: .leading, spacing: 12) {
                    if cards.isEmpty {
                        if error == nil { ProgressView() }
                    } else if let mode {
                        Text(mode.rawValue).font(.headline)
                        editor(mode)
                    } else {
                        ForEach(Mode.allCases, id: \.self) { choice in
                            if choice != .link || cards.count == 2 {
                                row(choice.rawValue) {
                                    if choice == .link { loadLink(links.first) }
                                    mode = choice
                                }
                            }
                        }
                        if cards.count != 2 {
                            Text("Select two cards to create or edit a cross-link.").font(.callout).foregroundStyle(.secondary)
                        }
                    }
                }.frame(maxWidth: .infinity, alignment: .leading).padding(2)
            }
        }
        .textFieldStyle(.roundedBorder)
        .padding(20).zettelSheet(height: 420, sized: true)
        .task {
            do {
                let ids = ids
                let snapshot = try await actions.db.zettelRead { db in
                    let rows = try ids.compactMap { try db.getCard(id: $0) }
                    guard rows.count == ids.count, let topic = rows.first?.topicId else { throw ZettelChange.conflict }
                    let pair = Set(ids)
                    let links = ids.count == 2 ? try db.linksForTopic(id: topic).filter {
                        pair == [$0.sourceCardId, $0.targetCardId]
                    } : []
                    return (rows, try db.allDecks(), links)
                }
                (cards, decks, links) = snapshot
            } catch is CancellationError {} catch { self.error = error.localizedDescription }
        }
    }

    private func row(_ title: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack {
                Text(title).multilineTextAlignment(.leading)
                Spacer()
                Image(systemName: "chevron.right").foregroundStyle(.secondary).font(.caption)
            }
            .frame(minHeight: 44).padding(.horizontal, 12)
            .background(.quaternary.opacity(0.6), in: RoundedRectangle(cornerRadius: 9))
            .contentShape(Rectangle())
        }.buttonStyle(.plain)
    }

    @ViewBuilder private func editor(_ mode: Mode) -> some View {
        switch mode {
        case .color:
            LazyVGrid(columns: [GridItem(.adaptive(minimum: 100))]) {
                ForEach(Array(["Yellow", "Green", "Blue", "Red", "Purple", "Orange"].enumerated()), id: \.offset) { index, name in
                    Button { save(.color(index)) } label: {
                        HStack {
                            Circle().fill(MarginNoteTheme.cardColors(for: index).accent).frame(width: 18, height: 18)
                            Text(name)
                        }.frame(minHeight: 44)
                    }.buttonStyle(.plain)
                }
            }
        case .deck:
            TextField("New deck name", text: $input)
            submit("Create and Add", .deck(nil, input))
            ForEach(decks) { deck in row(deck.title) { save(.deck(deck.id, "")) } }
        case .tag:
            TextField("Tags separated by commas", text: $input)
            submit("Add Tags", .tag(input))
        case .group, .distill:
            TextField("Title", text: $input)
            if mode == .distill {
                TextField("What connects these cards?", text: $note, axis: .vertical).lineLimit(3...6)
                Text("The note will include links to all selected cards.").font(.callout).foregroundStyle(.secondary)
                submit("Create Permanent Note", .distill(input, note))
            } else {
                submit("Group Cards", .group(input))
            }
        case .link:
            if links.count > 1 {
                ForEach(links, id: \.id) { link in
                    Button(link.label?.isEmpty == false ? link.label! : "Unlabeled link") { loadLink(link) }
                }
            }
            Text("A · " + NoteTextLinks.displayText(cards[0].heading)).lineLimit(2)
            Text("B · " + NoteTextLinks.displayText(cards[1].heading)).lineLimit(2)
            TextField("Link label", text: $input)
            Picker("Line", selection: $stroke) {
                Text("Solid").tag(CardLink.Stroke.solid)
                Text("Dashed").tag(CardLink.Stroke.dashed)
            }.pickerStyle(.segmented)
            Picker("Direction", selection: $direction) {
                Text("A → B").tag(0)
                Text("B → A").tag(1)
                Text("Both ways").tag(2)
            }.pickerStyle(.segmented)
            Button("Save Cross-Link") {
                var link = original ?? CardLink(topicId: cards[0].topicId, sourceCardId: cards[0].id, targetCardId: cards[1].id)
                link.sourceCardId = cards[direction == 1 ? 1 : 0].id
                link.targetCardId = cards[direction == 1 ? 0 : 1].id
                link.isBidirectional = direction == 2
                link.label = input.trimmingCharacters(in: .whitespacesAndNewlines)
                link.stroke = stroke
                save(.link(original, link))
            }.buttonStyle(.borderedProminent)
        }
    }

    private func loadLink(_ link: CardLink?) {
        original = link
        direction = link.map { $0.isBidirectional ? 2 : ($0.sourceCardId == cards[0].id ? 0 : 1) } ?? 0
        input = link?.label ?? ""
        stroke = link?.stroke ?? (link == nil ? .solid : .dashed)
    }

    private func submit(_ title: String, _ action: MapBatch) -> some View {
        Button(title) { save(action) }.buttonStyle(.borderedProminent)
            .disabled(input.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
    }

    private func save(_ action: MapBatch) {
        do {
            let change = try actions.db.mapBatch(action, cards: cards, layer: actions.layer)
            dismiss()
            finish()
            actions.complete(change)
        } catch { self.error = error.localizedDescription }
    }
}
