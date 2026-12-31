import PDFKit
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
      (card.startPos == nil || card.endPos == nil), let page = card.startPage
    {
      return page == selection.startPage && (card.endPage ?? page) == page
    }
    return true
  }

  func draft(_ card: NoteCard, selection: NoteCard, books: [Document], pdf: PDFDocument? = nil) throws -> NoteCard {
    guard accepts(card, selection: selection, books: books) else {
      throw DatabaseError.open("Choose a compatible card in this notebook.")
    }
    var result = card
    let text = ExcerptSegment.normalizedText(selection.highlightText)
    guard !text.isEmpty else { throw DatabaseError.open("Select some PDF text first.") }
    switch self {
    case .title: result.title = NoteAbstractValidator.normalizeCardTitle(text)
    case .notes:
      result.notesText += (result.notesText.isEmpty ? "" : "\n\n") + text
    case .passage:
      // Keep the old passage when an edit adds the first stored rectangles.
      if result.highlightRects.isEmpty, result.excerptSegments.allSatisfy({ $0.rects.isEmpty }) {
        let lines = pdf.map { result.lines(in: $0) } ?? []
        if lines.isEmpty, result.startPos != nil, result.endPos != nil {
          throw DatabaseError.open("The original passage could not be located in this PDF.")
        }
        result.highlightRects = lines
      }
      var parts = result.effectiveSegments
      let lines = Set(selection.highlightRects)
      guard !parts.contains(where: { Set($0.rects) == lines }) else {
        throw DatabaseError.open("This passage is already on the card.")
      }
      // Some imported cards retain only aggregate geometry. Keep those
      // highlights separate instead of assigning them to an arbitrary quote.
      if !result.highlightRects.isEmpty && parts.allSatisfy({ $0.rects.isEmpty }) {
        parts.append(ExcerptSegment(rects: result.highlightRects))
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

/// A contextual command changes only the field owned by that command. Undo
/// reads the current card so a later comment, rename or move survives.
struct PDFSelectionEdit {
  let use: SelectionUse
  let before: NoteCard
  let after: NoteCard

  var name: String {
    switch use {
    case .title: return "Set Card Title"
    case .notes: return "Add Note"
    case .passage: return "Merge Passage"
    }
  }

  func apply(in db: Database, forward: Bool) throws {
    switch use {
    case .title:
      try MapTitleEdit(id: before.id, topic: before.topicId, original: before.title,
                       replacement: after.title).apply(in: db, forward: forward)
    case .notes:
      let expected = forward ? before : after
      try db.transaction(immediate: true) {
        guard var card = try db.getCard(id: before.id), card.topicId == before.topicId,
              card.notesText == expected.notesText, card.richComments == expected.richComments else {
          throw DatabaseError.open("This note changed. Reopen the card to review it.")
        }
        card.notesText = forward ? after.notesText : before.notesText
        card.updatedAt = Date()
        try db.updateCard(card)
      }
    case .passage:
      try HighlightResize(before: before, after: after).apply(in: db, forward: forward)
    }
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
    let removed = previous.filter { old in !parts.contains { $0.id == old.id } }
    if !removed.isEmpty {
      emphasisList.removeAll { phrase in
        removed.contains { !ExcerptSegment.rangesOfPhrase(phrase, in: $0.text).isEmpty }
          && !parts.contains { !ExcerptSegment.rangesOfPhrase(phrase, in: $0.text).isEmpty }
      }
    }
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
  let pdf: PDFDocument?
  @Environment(\.dismiss) private var dismiss
  @State var use = SelectionUse.passage
  let choose: (NoteCard) -> Void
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
                choose(try use.draft(card, selection: selection, books: books, pdf: pdf))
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

extension HighlightRect {
  func matchesMark(_ other: HighlightRect) -> Bool {
    page == other.page && abs(y - other.y) < 1 && abs(x - other.x) < 2 && abs(width - other.width) < 2
  }

  func fits(in lines: [HighlightRect]) -> Bool {
    lines.contains { $0.page == page && $0.bounds.insetBy(dx: -2, dy: -2).contains(bounds) }
  }
}

struct PassageMarks: Equatable {
  var phrases: [String]
  var rects: [HighlightRect]

  init(_ card: NoteCard) {
    phrases = card.emphasisList
    rects = card.emphasisRects
  }

  mutating func include(_ lines: [HighlightRect]) {
    for line in lines where !rects.contains(where: { $0.matchesMark(line) }) { rects.append(line) }
  }
}

/// Map phrase-only imports to the card's PDF passages. Use native text ranges
/// to preserve partial lines and UTF-16 offsets across a page boundary.
struct EmphasisPassage {
  let anchors: [HighlightRect]
  private let text: String
  private let pages: [(number: Int, page: PDFPage, range: NSRange)]

  init(anchors: [HighlightRect], pdf: PDFDocument) {
    self.anchors = anchors
    var text = ""
    var offset = 0
    var pages: [(Int, PDFPage, NSRange)] = []
    for number in Set(anchors.map(\.page)).sorted() {
      guard let page = pdf.page(at: number), let value = page.string else { continue }
      let length = (value as NSString).length
      pages.append((number, page, NSRange(location: offset, length: length)))
      text += value + "\n"
      offset += length + 1
    }
    self.text = text
    self.pages = pages
  }

  func lines(for phrase: String) -> [HighlightRect] {
    var result: [HighlightRect] = []
    for match in ExcerptSegment.rangesOfPhrase(phrase, in: text) {
      let range = NSRange(match, in: text)
      var lines: [HighlightRect] = []
      var previous: Int?
      var valid = true
      for entry in pages {
        let part = NSIntersectionRange(range, entry.range)
        guard part.length > 0 else { continue }
        let local = NSRange(location: part.location - entry.range.location, length: part.length)
        guard previous.map({ $0 + 1 == entry.number }) ?? true,
              let selection = entry.page.selection(for: local) else { valid = false; break }
        previous = entry.number
        for line in selection.selectionsByLine() {
          let r = line.bounds(for: entry.page)
          lines.append(HighlightRect(page: entry.number, x: r.minX, y: r.minY, width: r.width, height: r.height))
        }
      }
      if valid && lines.allSatisfy({ $0.fits(in: anchors) }) { result += lines }
    }
    return result
  }

  static func contains(_ selection: NoteCard, in card: NoteCard, books: [Document], pdf: PDFDocument) -> Bool {
    guard SelectionUse.passage.accepts(card, selection: selection, books: books),
          let owner = card.bookMD5, !owner.isEmpty, !selection.highlightRects.isEmpty else { return false }
    let anchors = card.lines(in: pdf)
    return selection.highlightRects.allSatisfy { $0.fits(in: anchors) }
  }
}

struct PassageEmphasisEdit: Identifiable, Equatable {
  let id = UUID()
  let card: NoteCard
  let phrase: String
  let removing: Bool
  let selection: [HighlightRect]
  let phraseLines: [HighlightRect]
  let after: PassageMarks

  init?(card: NoteCard, phrase: String, selection: [HighlightRect], pdf: PDFDocument, removing: Bool) {
    let clean = ExcerptSegment.normalizedText(phrase)
    guard !selection.isEmpty else { return nil }
    func same(_ value: String) -> Bool {
      ExcerptSegment.emphasisMatches(value, clean)
    }
    let original = PassageMarks(card)
    var marks = original
    lazy var passage = EmphasisPassage(anchors: card.lines(in: pdf), pdf: pdf)
    if marks.rects.isEmpty {
      for existing in marks.phrases { marks.include(passage.lines(for: existing)) }
    }
    if removing {
      guard clean.isEmpty || marks.phrases.contains(where: same) else { return nil }
      let removed = selection + (clean.isEmpty ? [] : passage.lines(for: clean))
      phraseLines = PDFHighlightResolver.sortInReadingOrder(Array(Set(removed)))
      marks.phrases.removeAll(where: same)
      if marks.phrases.isEmpty {
        marks.rects = []
      } else {
        let keep = marks.phrases.flatMap { passage.lines(for: $0) }
        marks.rects.removeAll { rect in
          removed.contains(where: { $0.matchesMark(rect) }) && !keep.contains(where: { $0.matchesMark(rect) })
        }
      }
    } else {
      phraseLines = selection
      guard !clean.isEmpty else { return nil }
      if !marks.phrases.contains(where: same) { marks.phrases.append(clean) }
      else if selection.allSatisfy({ line in marks.rects.contains(where: { $0.matchesMark(line) }) }) { return nil }
      marks.include(selection)
    }
    guard marks != original else { return nil }
    self.card = card
    self.selection = selection
    self.phrase = clean
    self.after = marks
    self.removing = removing
  }

  func apply(in db: Database, forward: Bool) throws {
    try db.transaction(immediate: true) {
      let before = PassageMarks(card)
      guard var current = try db.getCard(id: card.id), current.topicId == card.topicId,
            current.bookMD5 == card.bookMD5, current.highlightRects == card.highlightRects,
            current.startPage == card.startPage, current.endPage == card.endPage,
            current.startPos == card.startPos, current.endPos == card.endPos,
            current.excerptSegments == card.excerptSegments, current.highlightText == card.highlightText,
            PassageMarks(current) == (forward ? before : after) else {
        throw DatabaseError.open("This passage changed. Reopen the notebook and select the text again.")
      }
      let result = forward ? after : before
      current.emphasisList = result.phrases
      current.emphasisRects = result.rects
      current.updatedAt = Date()
      try db.updateCard(current)
    }
  }
}

struct EmphasisChoices: Identifiable {
  let id = UUID()
  let edits: [PassageEmphasisEdit]
  var tappedUnderline = false
}

extension Pages {
  func emphasisEdits(topic: UUID, selected: UUID?, cards: [NoteCard], books: [Document]) throws -> [PassageEmphasisEdit] {
    guard let pdf = view.document, let book else { throw DatabaseError.open("Open a PDF first.") }
    let passage: NoteCard
    let candidates: [NoteCard]
    if view.readableSelection(view.currentSelection)?.string?.isEmpty == false {
      passage = try excerpt(topic: topic)
      candidates = cards
    } else if let selected, let card = cards.first(where: { $0.id == selected }) {
      passage = NoteCard(topicId: topic, bookMD5: book.md5, highlightText: card.highlightText,
                         highlightRects: card.lines(in: pdf))
      candidates = [card]
    } else { throw DatabaseError.open("Select text inside an existing PDF highlight first.") }
    let edits = candidates.compactMap { card -> PassageEmphasisEdit? in
      guard EmphasisPassage.contains(passage, in: card, books: books, pdf: pdf) else { return nil }
      let phrase = passage.highlightText
      let lines = passage.highlightRects
      return PassageEmphasisEdit(card: card, phrase: phrase, selection: lines, pdf: pdf, removing: false)
        ?? PassageEmphasisEdit(card: card, phrase: phrase, selection: lines, pdf: pdf, removing: true)
    }
    guard !edits.isEmpty else { throw DatabaseError.open("Select text inside an existing highlight from this PDF.") }
    return edits
  }

  func removalEdits(at point: CGPoint, cards: [NoteCard], books: [Document]) -> [PassageEmphasisEdit] {
    guard let pdf = view.document, let book, let page = view.page(for: point, nearest: false) else { return [] }
    let location = view.convert(point, to: page)
    let pageNumber = pdf.index(for: page)
    let tolerance = min(6, 4 / max(view.scaleFactor, 0.01))
    var result: [PassageEmphasisEdit] = []
    for hit in emphasisAnchors[pageNumber] ?? [] {
      let r = hit.line.bounds
      guard abs(location.y - (r.minY - 1)) <= tolerance,
            ((r.minX - tolerance)...(r.maxX + tolerance)).contains(location.x),
            let card = cards.first(where: { $0.id == hit.id }) else { continue }
      let selection = NoteCard(topicId: card.topicId, bookMD5: book.md5, highlightRects: [hit.line])
      guard SelectionUse.passage.accepts(card, selection: selection, books: books),
            card.bookMD5?.isEmpty == false else { continue }
      let passage = EmphasisPassage(anchors: card.lines(in: pdf), pdf: pdf)
      let matches = card.emphasisList.filter {
        passage.lines(for: $0).contains(where: { $0.matchesMark(hit.line) })
      }
      for phrase in (matches.isEmpty ? [""] : matches) where !result.contains(where: { $0.card.id == hit.id && $0.phrase == phrase && !phrase.isEmpty }) {
        if let edit = PassageEmphasisEdit(card: card, phrase: phrase, selection: [hit.line], pdf: pdf, removing: true) {
          result.append(edit)
        }
      }
    }
    return result
  }
}
