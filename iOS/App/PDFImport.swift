import PDFKit
import SwiftUI

// Keep the scan's PDFKit objects confined to this actor. The reader has its
// own live document with temporary highlights that must never be imported.
actor PDFImport {
  // A shelf scan may need a new notebook. Keep that notebook provisional until
  // Import so Cancel, unreadable files and empty scans leave no catalog changes.
  struct Preview: Sendable {
    let book: Document
    let topic: Topic
    let create: Bool
    let fromShelf: Bool
    let candidates: [NoteCard]
    fileprivate let existing: Set<NoteCard>

    func save(_ selected: Set<UUID>, to db: Database) throws {
      let items = candidates.filter { selected.contains($0.id) }
      guard !items.isEmpty else { return }
      try db.transaction(immediate: true) {
        let current = try PDFImport.destination(for: book, in: db, topicID: fromShelf ? nil : topic.id)
        guard current?.id == (create ? nil : topic.id),
              try PDFImport.existingCards(in: db, topic: topic.id, hash: book.md5) == existing
        else { throw DatabaseError.open("The notebook changed. Reopen the import preview and try again.") }
        if create {
          try db.insertTopic(topic)
        } else if fromShelf {
          try db.addDocument(to: topic.id, md5: book.md5)
        }
        for card in items { try db.insertCard(card) }
        if fromShelf { try db.updateTopicLastDocument(id: topic.id, md5: book.md5) }
      }
    }
  }

  private static func destination(for book: Document, in db: Database, topicID: UUID?) throws -> Topic? {
    guard !book.isMedia, let current = try db.getDocument(id: book.id),
          current.md5 == book.md5, current.filePath == book.filePath else {
      throw DatabaseError.open("The document changed or was removed. Reopen it and try again.")
    }
    if let topicID {
      guard let topic = try db.getTopic(id: topicID) else {
        throw DatabaseError.open("The study notebook was removed.")
      }
      return topic
    }
    return try db.preferredTopic(for: current, topics: db.allTopics())
  }

  private static func existingCards(in db: Database, topic: UUID, hash: String) throws -> Set<NoteCard> {
    Set(try db.cardsForTopic(id: topic).filter { Database.bookHashesMatch($0.bookMD5 ?? "", hash) })
  }

  func preview(url: URL, book: Document, db: Database, topicID: UUID? = nil) throws -> Preview {
    let target = try Self.destination(for: book, in: db, topicID: topicID)
    let topic = target ?? Topic(title: book.title, bookMD5List: [book.md5])
    let existing = try Self.existingCards(in: db, topic: topic.id, hash: book.md5)
    let found = try scan(url: url, topic: topic.id, hash: book.md5, cards: Array(existing))
    return Preview(book: book, topic: topic, create: target == nil, fromShelf: topicID == nil,
                   candidates: found, existing: existing)
  }

  func scan(url: URL, topic: UUID, hash: String, cards: [NoteCard]) throws -> [NoteCard] {
    guard let pdf = PDFDocument(url: url), !pdf.isLocked else {
      throw DatabaseError.open("Could not read this PDF.")
    }
    return try Self.extract(pdf, topic: topic, hash: hash, cards: cards)
  }

  private struct Mark: Hashable {
    let lines: Set<HighlightRect>
    let note: String
  }

  static func extract(_ pdf: PDFDocument, topic: UUID, hash: String, cards: [NoteCard]) throws
    -> [NoteCard]
  {
    let cleaner = PDFPageNumberPreferences.isHidden(for: hash) ? PDFNotePageNumberCleaner(document: pdf) : nil
    var known = Set<Mark>()
    var notes = [Int: Set<String>]()
    for card in cards
    where card.topicId == topic && Database.bookHashesMatch(card.bookMD5 ?? "", hash) {
      let lines = Set(card.lines(in: pdf))
      if lines.isEmpty, let page = card.startPage {
        notes[page, default: []].insert(
          card.notesText.trimmingCharacters(in: .whitespacesAndNewlines))
      } else {
        let note = card.notesText.trimmingCharacters(in: .whitespacesAndNewlines)
        known.insert(Mark(lines: lines, note: note))
        for part in card.excerptSegments where !part.rects.isEmpty {
          known.insert(Mark(lines: Set(part.rects), note: note))
        }
      }
    }
    var result: [NoteCard] = []
    for index in 0..<pdf.pageCount {
      try Task.checkCancellation()
      try autoreleasepool {
        guard let page = pdf.page(at: index) else { return }
        for annotation in page.annotations.sorted(by: { $0.bounds.maxY > $1.bounds.maxY }) {
          try Task.checkCancellation()
          let note = (annotation.contents ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
          if note.hasPrefix("MarginGraph-"),
            UUID(uuidString: String(note.dropFirst("MarginGraph-".count))) != nil
          {
            continue
          }
          let type = annotation.type ?? ""
          let color = colorIndex(annotation.color)
          if ["Text", "FreeText"].contains(type) {
            guard !note.isEmpty, notes[index, default: []].insert(note).inserted else { continue }
            result.append(
              NoteCard(
                topicId: topic, bookMD5: hash, title: "Note · Page " + String(index + 1),
                notesText: note, startPage: index, endPage: index, colorIndex: color))
            continue
          }
          guard ["Highlight", "Underline", "StrikeOut", "Squiggly"].contains(type) else { continue }
          let boxes = regions(annotation, page: page)
          guard !boxes.isEmpty else { continue }
          func rect(_ r: CGRect) -> HighlightRect {
            HighlightRect(page: index, x: r.minX, y: r.minY, width: r.width, height: r.height)
          }
          let lines = boxes.map(rect)
          // Earlier mobile versions stored one enclosing rectangle.
          let legacy = Mark(lines: [rect(annotation.bounds)], note: note)
          guard !known.contains(legacy) else { continue }
          let text = boxes.compactMap {
            page.selection(for: $0)?.string?.trimmingCharacters(in: .whitespacesAndNewlines)
          }
          .filter { !$0.isEmpty }.joined(separator: "\n")
          var card = NoteCard(topicId: topic, bookMD5: hash,
            title: text.isEmpty && note.isEmpty ? "Page " + String(index + 1) : "",
            highlightText: text, notesText: note, startPage: index, endPage: index,
            colorIndex: color, highlightRects: lines)
          if let cleaner { card = cleaner.clean(card) }
          if card.highlightRects.isEmpty {
            guard !note.isEmpty, notes[index, default: []].insert(note).inserted else { continue }
          } else {
            guard known.insert(Mark(lines: Set(card.highlightRects), note: note)).inserted else { continue }
          }
          result.append(card)
        }
      }
    }
    return result
  }

  private static func regions(_ annotation: PDFAnnotation, page: PDFPage) -> [CGRect] {
    let bounds = annotation.bounds
    let visible = page.bounds(for: .cropBox)
    let points = annotation.quadrilateralPoints ?? []
    var boxes: [CGRect] = []
    for i in stride(from: 0, to: points.count - 3, by: 4) {
      let quad = points[i..<(i + 4)].map(\.cgPointValue)
      guard quad.allSatisfy({ $0.x.isFinite && $0.y.isFinite }) else { continue }
      let xs = quad.map(\.x)
      let ys = quad.map(\.y)
      let box = CGRect(
        x: xs.min()!, y: ys.min()!, width: xs.max()! - xs.min()!, height: ys.max()! - ys.min()!)
      // PDFKit specifies annotation-local coordinates. Accept page-space
      // points from producers that already applied the origin.
      let local = box.offsetBy(dx: bounds.minX, dy: bounds.minY)
      let padded = bounds.insetBy(dx: -2, dy: -2)
      let absolute = !padded.contains(local) && padded.contains(box) ? box : local
      let clipped = absolute.intersection(visible).intersection(padded)
      if !clipped.isEmpty && !boxes.contains(clipped) { boxes.append(clipped) }
    }
    let fallback = bounds.intersection(visible)
    if boxes.isEmpty && !fallback.isEmpty { boxes.append(fallback) }
    return boxes.sorted {
      $0.maxY == $1.maxY ? $0.minX < $1.minX : $0.maxY > $1.maxY
    }
  }

  private static func colorIndex(_ color: UIColor) -> Int {
    var hue: CGFloat = 0
    var saturation: CGFloat = 0
    guard color.getHue(&hue, saturation: &saturation, brightness: nil, alpha: nil),
      saturation > 0.08
    else { return 0 }
    // Match hue even for pale, translucent highlighter colors.
    let hues: [CGFloat] = [52, 130, 210, 350, 278, 28]
    func distance(_ degrees: CGFloat) -> CGFloat {
      let delta = abs(hue * 360 - degrees)
      return min(delta, 360 - delta)
    }
    return hues.indices.min { distance(hues[$0]) < distance(hues[$1]) } ?? 0
  }
}

struct PDFImportSheet: View {
  let url: URL
  let book: Document
  let db: Database
  var topicID: UUID? = nil
  let onImport: (UUID) -> Void
  @Environment(\.dismiss) private var dismiss
  @State private var preview: PDFImport.Preview?
  @State private var selected = Set<UUID>()
  @State private var error: String?
  @State private var saving = false

  var body: some View {
    NavigationStack {
      Group {
        if let preview {
          let candidates = preview.candidates
          if candidates.isEmpty {
            ContentUnavailableView(
              "No new annotations", systemImage: "checkmark.circle",
              description: Text("This PDF has no additional supported highlights or notes."))
          } else {
            List {
              Section {
                Button(selected.count == candidates.count ? "Deselect all" : "Select all") {
                  selected = selected.count == candidates.count ? [] : Set(candidates.map(\.id))
                }
              } header: {
                Text("\(selected.count) of \(candidates.count) selected")
              } footer: {
                if preview.fromShelf {
                  Text(preview.create ? "Create notebook “\(preview.topic.title)”" : "Import into “\(preview.topic.title)”")
                }
              }
              ForEach(candidates) { card in
                Button {
                  if !selected.insert(card.id).inserted { selected.remove(card.id) }
                } label: {
                  HStack(spacing: 12) {
                    Image(
                      systemName: selected.contains(card.id) ? "checkmark.circle.fill" : "circle"
                    )
                    .foregroundStyle(Color.accentColor).accessibilityHidden(true)
                    VStack(alignment: .leading, spacing: 5) {
                      HStack {
                        Circle().fill(Color(uiColor: palette(card.colorIndex))).frame(
                          width: 10, height: 10)
                        Text("Page \((card.startPage ?? 0) + 1)").font(.caption).foregroundStyle(
                          .secondary)
                      }
                      if !card.highlightText.isEmpty { Text(card.highlightText) }
                      if !card.notesText.isEmpty {
                        Text(card.notesText).foregroundStyle(.secondary)
                      }
                      if card.highlightText.isEmpty && card.notesText.isEmpty {
                        Text("Image-only markup")
                      }
                    }
                    Spacer(minLength: 0)
                  }.frame(minHeight: 44).contentShape(Rectangle())
                }.buttonStyle(.plain)
                  .accessibilityValue(selected.contains(card.id) ? "Selected" : "Not selected")
              }
            }
          }
        } else if let error {
          ContentUnavailableView(
            "Cannot scan PDF", systemImage: "exclamationmark.triangle", description: Text(error))
        } else {
          ProgressView("Reading PDF annotations…")
        }
      }
      .navigationTitle("PDF annotations").navigationBarTitleDisplayMode(.inline)
      .toolbar {
        ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
        ToolbarItem(placement: .confirmationAction) {
          Button("Import") {
            guard let preview, !saving else { return }
            let selection = selected
            saving = true
            Task {
              defer { saving = false }
              do {
                let database = db
                try await Task.detached(priority: .userInitiated) {
                  try preview.save(selection, to: database)
                }.value
                onImport(preview.topic.id)
                dismiss()
              } catch { self.error = error.localizedDescription }
            }
          }.disabled(selected.isEmpty)
        }
      }
      .disabled(saving)
      .interactiveDismissDisabled(saving)
      .overlay { if saving { ProgressView("Importing…").padding().background(.regularMaterial, in: RoundedRectangle(cornerRadius: 12)) } }
      .task {
        guard preview == nil else { return }
        do {
          let found = try await PDFImport().preview(url: url, book: book, db: db, topicID: topicID)
          try Task.checkCancellation()
          selected = Set(found.candidates.map(\.id))
          preview = found
        } catch is CancellationError {} catch { self.error = error.localizedDescription }
      }
      .alert(
        "Could not import",
        isPresented: Binding(
          get: { preview != nil && error != nil },
          set: { if !$0 { error = nil } })
      ) {
        Button("OK") {}
      } message: {
        Text(error ?? "")
      }
    }
  }
}

#if DEBUG
  func annotatedSample(_ source: URL, in folder: URL) throws -> URL {
    let url = folder.appending(path: "Annotated sample.pdf")
    guard let pdf = PDFDocument(url: source) else { throw DatabaseError.open("Missing sample") }
    for (index, text) in ["Field notes", "Active recall"].enumerated() {
      guard let page = pdf.page(at: index),
        let selection = pdf.findString(text, withOptions: []).first
      else {
        throw DatabaseError.open("Missing sample text")
      }
      let mark = PDFAnnotation(
        bounds: selection.bounds(for: page), forType: .underline, withProperties: nil)
      mark.contents = index == 0 ? "First comment" : "Second comment"
      mark.color = index == 0 ? .green : .blue
      page.addAnnotation(mark)
    }
    guard pdf.write(to: url) else { throw DatabaseError.open("Cannot write sample") }
    return url
  }
#endif
