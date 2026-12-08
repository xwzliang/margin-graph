import SwiftUI

enum SelectionUse: String, CaseIterable {
  case passage = "Passage"
  case title = "Title"
  case notes = "Notes"

  func accepts(_ card: NoteCard, selection: NoteCard, books: [Document]) -> Bool {
    guard card.topicId == selection.topicId else { return false }
    guard self == .passage else { return true }
    guard (card.highlightPicHash ?? "").isEmpty, card.videoStartTime == nil,
      let hash = selection.bookMD5, !selection.highlightRects.isEmpty
    else { return false }
    if let owner = card.bookMD5, !owner.isEmpty {
      let matches = books.filter { Database.bookHashesMatch($0.md5, owner) }
      guard
        (matches.first { $0.md5 == owner } ?? (matches.count == 1 ? matches.first : nil))?.md5
          == hash
      else { return false }
    } else if card.startPage != nil || !card.highlightRects.isEmpty || !card.excerptSegments.isEmpty
    {
      return false
    }
    // A page-only note has no rectangle to carry its old location into a
    // different page. Keep that anchor intact.
    if card.highlightRects.isEmpty, card.excerptSegments.allSatisfy({ $0.rects.isEmpty }),
      let page = card.startPage
    {
      return page == selection.startPage && (card.endPage ?? page) == page
    }
    return true
  }

  func draft(_ card: NoteCard, selection: NoteCard, books: [Document]) throws -> NoteCard {
    guard accepts(card, selection: selection, books: books) else {
      throw DatabaseError.open("Choose a compatible card in this notebook.")
    }
    var result = card
    let text = ExcerptSegment.normalizedText(selection.highlightText)
    guard !text.isEmpty else { throw DatabaseError.open("Select some PDF text first.") }
    switch self {
    case .title: result.title = text
    case .notes:
      result.notesText += (result.notesText.isEmpty ? "" : "\n\n") + text
    case .passage:
      var parts = card.effectiveSegments
      let lines = Set(selection.highlightRects)
      guard !parts.contains(where: { Set($0.rects) == lines }) else {
        throw DatabaseError.open("This passage is already on the card.")
      }
      // Some imported cards retain only aggregate geometry. Keep those
      // highlights separate instead of assigning them to an arbitrary quote.
      if !card.highlightRects.isEmpty && parts.allSatisfy({ $0.rects.isEmpty }) {
        parts.append(ExcerptSegment(rects: card.highlightRects))
      }
      parts.append(ExcerptSegment(text: text, rects: selection.highlightRects))
      if (result.bookMD5 ?? "").isEmpty { result.bookMD5 = selection.bookMD5 }
      result.setPassages(parts)
      if card.hasCustomExcerpt {
        result.highlightText = card.highlightText + "\n\n" + text
      }
    }
    return result
  }
}

extension NoteCard {
  var usesPassageEditor: Bool {
    !excerptSegments.isEmpty || Set(highlightRects.map(\.page)).count > 1
  }

  var passageText: String {
    excerptSegments.map(\.text).filter { !$0.isEmpty }.joined(separator: "\n\n")
  }

  var hasCustomExcerpt: Bool {
    !excerptSegments.isEmpty && !highlightText.isEmpty && highlightText != passageText
  }

  mutating func setPassages(_ parts: [ExcerptSegment]) {
    let custom = hasCustomExcerpt
    let previous = effectiveSegments
    excerptSegments = parts
    if !custom { highlightText = passageText }
    guard previous.map(\.rects) != parts.map(\.rects) else { return }
    // If no passage has individual coordinates, retain the legacy anchor.
    guard
      previous.contains(where: { !$0.rects.isEmpty })
        || parts.contains(where: { !$0.rects.isEmpty })
    else { return }
    var seen = Set<HighlightRect>()
    highlightRects = parts.flatMap(\.rects).filter { seen.insert($0).inserted }
    startPage = highlightRects.map(\.page).min()
    endPage = highlightRects.map(\.page).max()
    startPos = nil
    endPos = nil
    if parts.count < previous.count {
      emphasisRects.removeAll { mark in
        !highlightRects.contains {
          $0.page == mark.page && $0.bounds.insetBy(dx: -4, dy: -4).intersects(mark.bounds)
        }
      }
    }
  }
}

struct SelectionPicker: View {
  let selection: NoteCard
  let cards: [NoteCard]
  let books: [Document]
  let selected: UUID?
  let choose: (NoteCard) -> Void
  @Environment(\.dismiss) private var dismiss
  @State private var use = SelectionUse.passage
  @State private var query = ""
  @State private var error: String?

  var body: some View {
    let matches = cards.filter {
      use.accepts($0, selection: selection, books: books)
        && (query.isEmpty || $0.searchableText.localizedCaseInsensitiveContains(query))
    }.sorted { $0.id == selected && $1.id != selected }
    NavigationStack {
      List {
        Section {
          Text(selection.highlightText).lineLimit(4)
          Picker("Use selection as", selection: $use) {
            ForEach(SelectionUse.allCases, id: \.self) { Text($0.rawValue).tag($0) }
          }.pickerStyle(.segmented)
        } footer: {
          switch use {
          case .passage:
            Text(
              "Add a highlighted passage to a card from this PDF or an unassigned card. Page notes must be on the same page."
            )
          case .title: Text("Replace the card title. You can review the change before saving.")
          case .notes: Text("Append the selection to the card’s notes.")
          }
        }
        Section("Choose a card") {
          if matches.isEmpty { Text("No matching cards").foregroundStyle(.secondary) }
          ForEach(matches) { card in
            Button {
              do {
                choose(try use.draft(card, selection: selection, books: books))
                dismiss()
              } catch { self.error = error.localizedDescription }
            } label: {
              VStack(alignment: .leading) {
                Text(card.heading).lineLimit(2)
                if let page = card.startPage {
                  Text("Page \(page + 1)").font(.caption).foregroundStyle(.secondary)
                }
              }
            }.accessibilityLabel(card.heading)
          }
        }
      }
      .searchable(text: $query, prompt: "Search cards and tags")
      .navigationTitle("Use selection").navigationBarTitleDisplayMode(.inline)
      .toolbar { ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } } }
      .alert(
        "Cannot add selection",
        isPresented: Binding(get: { error != nil }, set: { if !$0 { error = nil } })
      ) {
        Button("OK") {}
      } message: {
        Text(error ?? "")
      }
    }
  }
}

struct PassageEditor: View {
  @Binding var card: NoteCard
  let canSave: Bool
  let read: (HighlightRect) -> Void
  @Environment(\.dismiss) private var dismiss
  @State private var replacingText = false
  @FocusState private var editingCustom: Bool

  private func update(_ change: (inout [ExcerptSegment]) -> Void) {
    var parts = card.effectiveSegments
    change(&parts)
    card.setPassages(parts)
  }

  private func move(_ id: UUID, by distance: Int) {
    update { parts in
      guard let index = parts.firstIndex(where: { $0.id == id }),
        parts.indices.contains(index + distance)
      else { return }
      parts.swapAt(index, index + distance)
    }
  }

  var body: some View {
    Form {
      if card.hasCustomExcerpt || editingCustom {
        Section {
          TextField("Custom excerpt", text: $card.highlightText, axis: .vertical).focused(
            $editingCustom)
          Button("Use passage text instead") { replacingText = true }
        } header: {
          Text("Custom excerpt")
        } footer: {
          Text(
            "This card has separate excerpt wording. Editing passages keeps that wording until you replace it."
          )
        }
      }
      Section {
        Text(
          "Done returns to the card. Save or cancel there, or save and jump directly to a page below."
        )
        .font(.footnote).foregroundStyle(.secondary)
      }
      ForEach(card.effectiveSegments) { part in
        Section {
          TextField(
            "Passage text",
            text: Binding(
              get: {
                card.effectiveSegments.first { $0.id == part.id }?.text ?? ""
              },
              set: { text in
                update { parts in
                  if let index = parts.firstIndex(where: { $0.id == part.id }) {
                    parts[index].text = text
                  }
                }
              }), axis: .vertical)
          let pages = Set(part.rects.map(\.page).filter { $0 >= 0 && $0 < Int.max }).sorted()
          ForEach(pages, id: \.self) { page in
            Button("Save and read page \(page + 1)") {
              if let line = part.rects.first(where: { $0.page == page }) { read(line) }
            }.disabled(!canSave)
          }
          if card.effectiveSegments.count > 1 {
            HStack {
              Button {
                move(part.id, by: -1)
              } label: {
                Image(systemName: "arrow.up").frame(width: 44, height: 44).contentShape(Rectangle())
              }.accessibilityLabel("Move up")
                .disabled(part.id == card.effectiveSegments.first?.id)
              Button {
                move(part.id, by: 1)
              } label: {
                Image(systemName: "arrow.down").frame(width: 44, height: 44).contentShape(
                  Rectangle())
              }.accessibilityLabel("Move down")
                .disabled(part.id == card.effectiveSegments.last?.id)
              Spacer()
              Button(role: .destructive) {
                update { $0.removeAll { $0.id == part.id } }
              } label: {
                Image(systemName: "trash").frame(width: 44, height: 44).contentShape(Rectangle())
              }.accessibilityLabel("Remove passage")
            }.buttonStyle(.borderless)
          }
        } header: {
          Text("Passage \((card.effectiveSegments.firstIndex { $0.id == part.id } ?? 0) + 1)")
        }
      }
    }
    .navigationTitle("Passages").navigationBarTitleDisplayMode(.inline)
    .toolbar { Button("Done") { dismiss() } }
    .confirmationDialog(
      "Replace the custom excerpt with the passage text?", isPresented: $replacingText
    ) {
      Button("Replace excerpt", role: .destructive) { card.highlightText = card.passageText }
    }
  }
}
