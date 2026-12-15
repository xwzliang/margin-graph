import CryptoKit
import PDFKit
import SQLite3
import SwiftUI

// Keep the scan's PDFKit objects confined to this actor. The reader has its
// own live document with temporary highlights that must never be imported.
actor PDFImport {
  enum Merge: Sendable { case separate, native, areas }

  fileprivate struct Scan: Sendable {
    var cards: [NoteCard] = []
    var passages: [UUID: PDFHighlightImporter.Passage] = [:]
    var joinsPrevious = Set<UUID>()
  }

  // A shelf scan may need a new notebook. Keep that notebook provisional until
  // Import so Cancel, unreadable files and empty scans leave no catalog changes.
  struct Preview: Sendable {
    let book: Document
    let topic: Topic
    let create: Bool
    let fromShelf: Bool
    fileprivate let scan: Scan
    var candidates: [NoteCard] { scan.cards }
    fileprivate let existing: Set<NoteCard>

    func canMerge(_ selected: Set<UUID>) -> Bool {
      zip(candidates, candidates.dropFirst()).contains { left, right in
        scan.joinsPrevious.contains(right.id) && selected.contains(left.id) && selected.contains(right.id)
      }
    }

    func cards(_ selected: Set<UUID>, merge: Merge) throws -> [NoteCard] {
      var result = [NoteCard]()
      var run = [NoteCard]()
      func flush() throws {
        guard let first = run.first else { return }
        defer { run.removeAll(keepingCapacity: true) }
        let parts = run.compactMap { scan.passages[$0.id] }
        guard run.count > 1, parts.count == run.count,
              var card = PDFHighlightImporter.buildCards(passages: [parts], topicId: topic.id,
                bookMD5: book.md5, singleNativeHighlight: merge == .native).first else {
          result.append(contentsOf: run)
          return
        }
        card.createdAt = first.createdAt
        card.importedPDFMarks = run.flatMap { $0.importedPDFMarks ?? [] }
        result.append(card)
      }
      for candidate in candidates {
        let included = selected.contains(candidate.id)
        if !included || merge == .separate || !scan.joinsPrevious.contains(candidate.id) {
          try flush()
        }
        if included { run.append(candidate) }
      }
      try flush()
      return result
    }

    func save(_ selected: Set<UUID>, to db: Database, merge: Merge = .separate) throws {
      let items = try cards(selected, merge: merge)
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
    let found = try Self.read(url: url, topic: topic.id, hash: book.md5, cards: Array(existing))
    return Preview(book: book, topic: topic, create: target == nil, fromShelf: topicID == nil,
                   scan: found, existing: existing)
  }

  func scan(url: URL, topic: UUID, hash: String, cards: [NoteCard]) throws -> [NoteCard] {
    try Self.read(url: url, topic: topic, hash: hash, cards: cards).cards
  }

  private static func read(url: URL, topic: UUID, hash: String, cards: [NoteCard]) throws -> Scan {
    guard let pdf = PDFDocument(url: url), !pdf.isLocked else {
      throw DatabaseError.open("Could not read this PDF.")
    }
    return try collect(pdf, topic: topic, hash: hash, cards: cards)
  }

  private struct Mark: Hashable {
    let lines: Set<HighlightRect>
    let note: String
  }

  // Older merged cards stored just the digest. Include the original page
  // on new imports so a moved passage never requires a whole-book search.
  private static func signature(_ lines: [HighlightRect], note: String) throws -> String {
    let encoder = JSONEncoder()
    encoder.outputFormatting = .sortedKeys
    var data = try encoder.encode(lines)
    data.append(contentsOf: note.utf8)
    return Data(SHA256.hash(data: data)).base64EncodedString()
  }

  private static let markup: Set<String> = ["Highlight", "Underline", "StrikeOut", "Squiggly"]

  private static func isReaderMark(_ note: String) -> Bool {
    let prefix = "MarginGraph-"
    return note.hasPrefix(prefix) && UUID(uuidString: String(note.dropFirst(prefix.count))) != nil
  }

  private static func enclosingMark(_ annotation: PDFAnnotation, index: Int, note: String) -> Mark {
    let r = annotation.bounds
    let box = HighlightRect(page: index, x: r.minX, y: r.minY, width: r.width, height: r.height)
    return Mark(lines: [box], note: note)
  }

  private static func sourceLines(_ annotation: PDFAnnotation, page: PDFPage, index: Int) -> [HighlightRect] {
    regions(annotation, page: page).map {
      HighlightRect(page: index, x: $0.minX, y: $0.minY, width: $0.width, height: $0.height)
    }
  }

  private struct RevisionMark {
    let type: String
    let note: String
    let lines: [HighlightRect]
    let digest: String

    // PDFKit can preserve the width of a quad when a writer rounds its
    // origin. Comparing edges directly avoids rounding-bin boundaries.
    func matches(_ other: Self) -> Bool {
      type == other.type && note == other.note && lines.count == other.lines.count
        && zip(lines, other.lines).allSatisfy { a, b in
          let r = a.bounds, s = b.bounds
          return abs(r.minX - s.minX) <= 0.01 && abs(r.maxX - s.maxX) <= 0.01
            && abs(r.minY - s.minY) <= 0.01 && abs(r.maxY - s.maxY) <= 0.01
        }
    }
  }

  private static func revisionMarks(_ pdf: PDFDocument, page index: Int) throws -> [RevisionMark] {
    guard let page = pdf.page(at: index) else { return [] }
    return try page.annotations.compactMap { annotation in
      guard let type = annotation.type, markup.contains(type) else { return nil }
      let note = (annotation.contents ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
      guard !isReaderMark(note) else { return nil }
      let lines = sourceLines(annotation, page: page, index: index)
      guard !lines.isEmpty else { return nil }
      return RevisionMark(type: type, note: note, lines: lines, digest: try signature(lines, note: note))
    }
  }

  // A merged card may no longer have the original lines or comments. Match
  // the two source PDFs before switching versions, without changing card
  // text, coordinates, color or edit timestamps. Only visit imported pages.
  static func reconcileMarks(from before: PDFDocument, to after: PDFDocument, hash: String, db: Database) throws {
    var pages = Set<Int>()
    var cards = [(id: String, marks: [String])]()
    let decoder = JSONDecoder()
    try db.withStatement("""
      SELECT id, book_md5, pdf_import_marks, highlight_rects FROM cards
      WHERE pdf_import_marks IS NOT NULL AND (book_md5 LIKE ? OR ? LIKE (book_md5 || '%'))
      """) { stmt in
      db.bind(hash + "%", to: 1, in: stmt)
      db.bind(hash, to: 2, in: stmt)
      while true {
        let step = sqlite3_step(stmt)
        if step == SQLITE_DONE { break }
        guard step == SQLITE_ROW else { throw DatabaseError.sqlite("Could not read imported PDF marks.") }
        guard let id = db.text(stmt, 0), Database.bookHashesMatch(db.text(stmt, 1) ?? "", hash),
              let json = db.text(stmt, 2), let marks = try? decoder.decode([String].self, from: Data(json.utf8))
        else { continue }
        cards.append((id, marks))
        var legacy = false
        for mark in marks {
          if let separator = mark.firstIndex(of: ":"), let page = Int(mark[..<separator]) { pages.insert(page) }
          else { legacy = true }
        }
        if legacy, let rects = db.text(stmt, 3),
           let lines = try? decoder.decode([HighlightRect].self, from: Data(rects.utf8)) {
          pages.formUnion(lines.map(\.page))
        }
      }
    }
    var changes = [String: String]()
    for index in pages where (0..<before.pageCount).contains(index) {
      try autoreleasepool {
        let old = try revisionMarks(before, page: index)
        let next = try revisionMarks(after, page: index)
        let exact = Set(next.map(\.digest))
        for mark in old where !exact.contains(mark.digest) {
          let matches = next.filter(mark.matches)
          guard matches.count == 1, let match = matches.first,
                old.filter(match.matches).count == 1 else { continue }
          let prefix = String(index) + ":"
          changes[mark.digest] = prefix + match.digest
          changes[prefix + mark.digest] = prefix + match.digest
        }
      }
    }
    guard !changes.isEmpty else { return }
    for card in cards {
      let updated = card.marks.map { changes[$0] ?? $0 }
      guard updated != card.marks else { continue }
      let json = String(decoding: try JSONEncoder().encode(updated), as: UTF8.self)
      try db.withStatement("UPDATE cards SET pdf_import_marks = ? WHERE id = ?") { stmt in
        db.bind(json, to: 1, in: stmt)
        db.bind(card.id, to: 2, in: stmt)
        try db.requireDone(stmt)
      }
    }
  }

  // Only the reader's private PDF changes. Keep source annotations in the
  // file, including comments, and leave unrelated marks on the same page alone.
  @MainActor final class SourceMarkup {
    private struct Original {
      let annotation: PDFAnnotation
      let digest: String
      let regions: Mark
      let enclosing: Mark
      let printable: Bool
    }

    private var originals: [Int: [Original]] = [:]
    private var hidden = Set<ObjectIdentifier>()

    private func load(_ page: PDFPage, index: Int) -> [Original] {
      page.annotations.compactMap { annotation in
        guard annotation.shouldDisplay, markup.contains(annotation.type ?? "") else { return nil }
        let note = (annotation.contents ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        guard !isReaderMark(note) else { return nil }
        let lines = sourceLines(annotation, page: page, index: index)
        guard !lines.isEmpty, let digest = try? signature(lines, note: note) else { return nil }
        return Original(annotation: annotation, digest: digest, regions: Mark(lines: Set(lines), note: note),
                        enclosing: enclosingMark(annotation, index: index, note: note), printable: annotation.shouldPrint)
      }
    }

    func update(_ cards: [NoteCard], in view: PDFView) {
      guard let pdf = view.document else { return }
      var pages = Set<Int>()
      var imported = Set<String>()
      var legacy = Set<Mark>()
      for card in cards {
        if let marks = card.importedPDFMarks, !marks.isEmpty {
          for mark in marks {
            if let separator = mark.firstIndex(of: ":"), let index = Int(mark[..<separator]) {
              pages.insert(index)
              imported.insert(String(mark[mark.index(after: separator)...]))
            } else {
              pages.formUnion(card.highlightRects.map(\.page))
              imported.insert(mark)
            }
          }
        } else if !card.highlightRects.isEmpty, card.highlightPicHash == nil {
          // Match pre-digest single imports by the same exact rectangles
          // and comment as the scanner. Overlap alone is not a match.
          pages.formUnion(card.highlightRects.map(\.page))
          legacy.insert(Mark(lines: Set(card.highlightRects),
                             note: card.notesText.trimmingCharacters(in: .whitespacesAndNewlines)))
        }
      }
      for index in pages where originals[index] == nil && (0..<pdf.pageCount).contains(index) {
        if let page = pdf.page(at: index) { originals[index] = load(page, index: index) }
      }
      for originalsOnPage in originals.values {
        var changed: PDFPage?
        for source in originalsOnPage {
          let hide = imported.contains(source.digest) || legacy.contains(source.regions) || legacy.contains(source.enclosing)
          let id = ObjectIdentifier(source.annotation)
          guard hide != hidden.contains(id) else { continue }
          if hide { hidden.insert(id) } else { hidden.remove(id) }
          source.annotation.shouldDisplay = !hide
          source.annotation.shouldPrint = !hide && source.printable
          changed = source.annotation.page
        }
        if let changed { view.annotationsChanged(on: changed) }
      }
    }

    func reset(in view: PDFView) {
      if !hidden.isEmpty { update([], in: view) }
      originals.removeAll()
      hidden.removeAll()
    }
  }

  static func extract(_ pdf: PDFDocument, topic: UUID, hash: String, cards: [NoteCard]) throws
    -> [NoteCard]
  {
    try collect(pdf, topic: topic, hash: hash, cards: cards).cards
  }

  private static func collect(_ pdf: PDFDocument, topic: UUID, hash: String, cards: [NoteCard]) throws -> Scan {
    let cleaner = PDFPageNumberPreferences.isHidden(for: hash) ? PDFNotePageNumberCleaner(document: pdf) : nil
    var known = Set<Mark>()
    var imported = Set<String>()
    var notes = [Int: Set<String>]()
    let matching = cards.filter { $0.topicId == topic && Database.bookHashesMatch($0.bookMD5 ?? "", hash) }
    let quotes = NoteCard.resolvePageQuotes(matching, in: pdf)
    for card in matching {
      imported.formUnion(card.importedPDFMarks ?? [])
      let lines = Set(quotes[card.id] ?? card.lines(in: pdf))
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
    // A plain PDF (including links and widgets) needs only one pass.
    lazy var colorIndex = PDFHighlightImporter.buildDocumentColorMapping(for: pdf)
    var result = Scan()
    var previous: PDFHighlightImporter.ExtractedHighlight?
    for index in 0..<pdf.pageCount {
      try Task.checkCancellation()
      try autoreleasepool {
        guard let page = pdf.page(at: index) else { return }
        let ordered = page.annotations.sorted {
          if abs($0.bounds.maxY - $1.bounds.maxY) > 5 { return $0.bounds.maxY > $1.bounds.maxY }
          return $0.bounds.minX < $1.bounds.minX
        }
        for annotation in ordered {
          try Task.checkCancellation()
          let note = (annotation.contents ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
          if isReaderMark(note) { continue }
          let type = annotation.type ?? ""
          if ["Text", "FreeText"].contains(type) {
            previous = nil
            guard !note.isEmpty, notes[index, default: []].insert(note).inserted else { continue }
            result.cards.append(
              NoteCard(
                topicId: topic, bookMD5: hash, title: "Note · Page " + String(index + 1),
                notesText: note, startPage: index, endPage: index, colorIndex: colorIndex(annotation.color)))
            continue
          }
          guard markup.contains(type) else { continue }
          // An excluded or previously imported mark interrupts the run.
          let prior = previous
          previous = nil
          let lines = sourceLines(annotation, page: page, index: index)
          guard !lines.isEmpty else { continue }
          let digest = try signature(lines, note: note)
          let identity = String(index) + ":" + digest
          guard !imported.contains(identity), !imported.contains(digest) else { continue }
          // Earlier mobile versions stored one enclosing rectangle.
          guard !known.contains(enclosingMark(annotation, index: index, note: note)) else { continue }
          let text = lines.compactMap {
            page.selection(for: $0.bounds)?.string?.trimmingCharacters(in: .whitespacesAndNewlines)
          }
          .filter { !$0.isEmpty }.joined(separator: "\n")
          let color = colorIndex(annotation.color)
          var card = NoteCard(topicId: topic, bookMD5: hash,
            title: text.isEmpty && note.isEmpty ? "Page " + String(index + 1) : "",
            highlightText: text, notesText: note, startPage: index, endPage: index,
            colorIndex: color, highlightRects: lines)
          if let cleaner { card = cleaner.clean(card) }
          if card.highlightRects.isEmpty {
            guard !note.isEmpty, notes[index, default: []].insert(note).inserted else { continue }
          } else {
            if card.highlightRects != lines, imported.contains(try signature(card.highlightRects, note: note)) { continue }
            guard known.insert(Mark(lines: Set(card.highlightRects), note: note)).inserted else { continue }
            card.importedPDFMarks = [identity]
            if !card.highlightText.isEmpty {
              let mark = PDFHighlightImporter.ExtractedHighlight(pageIndex: index, bounds: annotation.bounds,
                text: card.highlightText, note: note, color: annotation.color, colorIndex: color,
                lineRects: card.highlightRects, annotation: annotation)
              if let prior, PDFHighlightImporter.areConsecutive(h1: prior, h2: mark, in: pdf) {
                result.joinsPrevious.insert(card.id)
              }
              result.passages[card.id] = mark.passage
              previous = mark
            }
          }
          result.cards.append(card)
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
}

// Only user-initiated additions should offer conversion. Reopening, locating
// an existing copy, replacing a PDF and restoring a library are separate flows.
struct NewPDFs: Hashable {
  let library: UUID
  var books: [Document]

  init?(library: UUID, added: [Document]) {
    self.library = library
    books = added.filter { $0.documentType == "pdf" }
    if books.isEmpty { return nil }
  }
}

extension Store {
  func importDocument(_ url: URL, replacing: Document? = nil, topic: UUID? = nil, folder: UUID? = nil,
                      done: @escaping (Document, Bool) throws -> Void) {
    let known = Set(books.map(\.id))
    let target = library.id
    load(url, book: replacing, topic: topic, folder: folder) { book in
      guard self.library.id == target else { return }
      try done(book, replacing == nil && !known.contains(book.id))
    }
  }
}

private struct PDFMergeQuestions: ViewModifier {
  @Binding var askMerge: Bool
  @State private var askNative = false
  let save: (PDFImport.Merge) -> Void
  let cancel: () -> Void

  func body(content: Content) -> some View {
    content
      .alert("Merge Consecutive Notes?", isPresented: $askMerge) {
        Button("Merge Consecutive Notes") { askNative = true }
        Button("Keep Separate Cards") { save(.separate) }
        Button("Cancel", role: .cancel, action: cancel)
      } message: {
        Text("Merge adjacent highlights of the same color with no text between them into one card?")
      }
      .alert("Merge into One Native Note?", isPresented: $askNative) {
        Button("One Native Note") { save(.native) }
        Button("Several Highlighted Areas") { save(.areas) }
        Button("Cancel", role: .cancel, action: cancel)
      } message: {
        Text("Combine the highlights into one continuous passage or keep each highlighted area on the same card.")
      }
  }
}

// SwiftUI writes false to an alert binding as it dismisses. A quick scan of
// the next file must not reuse the previous question's presentation state.
private struct HighlightQuestion: View {
  let book: String
  let count: Int
  let accept: () -> Void
  let skip: () -> Void
  @State private var presented = false

  var body: some View {
    Color.clear.frame(width: 0, height: 0)
      .onAppear { presented = true }
      .alert("Import PDF Highlights as Cards?", isPresented: $presented) {
        Button("Turn into Cards", action: accept)
        Button("Skip", role: .cancel, action: skip)
      } message: {
        Text("Found \(count) highlighted note\(count == 1 ? "" : "s") in “\(book)”. Would you like to turn these highlights into study notebook cards?")
      }
  }
}

// Scan one managed PDF at a time. A shelf batch may also have a partial
// failure alert, and the picker or a preceding question may still be leaving.
struct OfferPDFHighlights: ViewModifier {
  @Binding var batch: NewPDFs?
  var topicID: UUID? = nil
  let completed: (UUID) -> Void
  @EnvironmentObject private var store: Store
  @State private var probe = PresentationWindow.Probe()
  @State private var preview: PDFImport.Preview?
  @State private var askMerge = false
  @State private var saving = false
  @State private var lastTopic: UUID?
  @State private var checking: UUID?

  private func advance() {
    guard batch?.books.isEmpty == false else { return }
    checking = nil
    preview = nil
    batch?.books.removeFirst()
  }

  private func save(_ mode: PDFImport.Merge) {
    guard let preview, !saving, let db = store.db, batch?.library == store.library.id else { return }
    saving = true
    Task {
      defer { saving = false }
      do {
        try await Task.detached(priority: .userInitiated) {
          try preview.save(Set(preview.candidates.map(\.id)), to: db, merge: mode)
        }.value
        guard store.db === db else { return }
        try store.refresh()
        lastTopic = preview.topic.id
      } catch {
        guard store.db === db else { return }
        store.error = error.localizedDescription
      }
      advance()
    }
  }

  private func scan() async {
    guard let batch else { return }
    while !Task.isCancelled {
      guard batch.library == store.library.id, let db = store.db else { return }
      if !store.busy, store.error == nil, let root = probe.view?.window?.rootViewController,
         root.presentedViewController == nil, root.transitionCoordinator == nil {
        guard let book = batch.books.first else {
          self.batch = nil
          if let lastTopic {
            self.lastTopic = nil
            completed(lastTopic)
          }
          return
        }
        // Avoid flashing a progress panel on short scans or between alerts.
        let indicator = Task {
          try await Task.sleep(for: .milliseconds(400))
          checking = book.id
        }
        defer {
          indicator.cancel()
          if checking == book.id { checking = nil }
        }
        do {
          #if DEBUG
          // Keep a scan pending for the cancellation test without a giant fixture.
          if CommandLine.arguments.contains("-isolatedStudyTest"), CommandLine.arguments.contains("-slowPDFScan") {
            try await Task.sleep(for: .seconds(12))
          }
          #endif
          let found = try await PDFImport().preview(url: store.library.source(book), book: book,
                                                   db: db, topicID: topicID)
          guard !Task.isCancelled, store.db === db, self.batch?.books.first?.id == book.id else { return }
          if found.candidates.isEmpty { advance() }
          else { preview = found }
        } catch {
          guard !Task.isCancelled, store.db === db, self.batch?.books.first?.id == book.id else { return }
          store.error = "Could not check “" + book.title + "” for annotations. " + error.localizedDescription
          advance()
        }
        return
      }
      do { try await Task.sleep(for: .milliseconds(100)) } catch { return }
    }
  }

  func body(content: Content) -> some View {
    content
      .background(PresentationWindow(probe: probe).frame(width: 0, height: 0).allowsHitTesting(false))
      .disabled(batch != nil)
      .transformPreference(CheckingAnnotations.self) { if batch != nil { $0 = true } }
      .overlay {
        if saving || checking != nil {
          VStack {
            ProgressView(saving ? "Importing…" : "Reading PDF annotations…")
            if let checking {
              Button {
                if batch?.books.first?.id == checking { advance() }
              } label: {
                Text("Skip scan").frame(minHeight: 44).contentShape(Rectangle())
              }
            }
          }.padding().background(.regularMaterial, in: RoundedRectangle(cornerRadius: 14))
        }
      }
      .onChange(of: store.library.id) { _, _ in
        batch = nil
        checking = nil
        preview = nil
        lastTopic = nil
        askMerge = false
      }
      .task(id: batch?.books.first?.id) { await scan() }
      .background {
        if let preview {
          HighlightQuestion(book: preview.book.title, count: preview.candidates.count, accept: {
            if preview.canMerge(Set(preview.candidates.map(\.id))) { askMerge = true }
            else { save(.separate) }
          }, skip: advance)
          .id(preview.book.id)
        }
      }
      .modifier(PDFMergeQuestions(askMerge: $askMerge, save: save, cancel: advance))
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
  @State private var askMerge = false

  private func save(_ merge: PDFImport.Merge) {
    guard let preview, !saving else { return }
    let selection = selected
    saving = true
    Task {
      defer { saving = false }
      do {
        let database = db
        try await Task.detached(priority: .userInitiated) {
          try preview.save(selection, to: database, merge: merge)
        }.value
        onImport(preview.topic.id)
        dismiss()
      } catch { self.error = error.localizedDescription }
    }
  }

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
            if preview?.canMerge(selected) == true { askMerge = true }
            else { save(.separate) }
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
      .modifier(PDFMergeQuestions(askMerge: $askMerge, save: save, cancel: {}))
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
  // Simulate another PDF writer serializing corners at hundredth-point precision.
  func roundedSample(_ source: URL, in folder: URL) throws -> URL {
    guard let pdf = PDFDocument(url: source), let page = pdf.page(at: 0) else {
      throw DatabaseError.open("Missing sample")
    }
    func rounded(_ value: CGFloat) -> CGFloat { (value * 100).rounded() / 100 }
    for mark in page.annotations {
      let r = mark.bounds
      mark.bounds = CGRect(x: rounded(r.minX), y: rounded(r.minY),
                           width: rounded(r.maxX) - rounded(r.minX), height: rounded(r.maxY) - rounded(r.minY))
    }
    let url = folder.appending(path: "Rounded.pdf")
    guard pdf.write(to: url) else { throw DatabaseError.open("Cannot write sample") }
    return url
  }

  func annotatedSample(_ source: URL, in folder: URL, consecutive: Bool = false, name: String = "Annotated sample") throws -> URL {
    let url = folder.appending(path: name + ".pdf")
    guard let pdf = PDFDocument(url: source) else { throw DatabaseError.open("Missing sample") }
    let words = consecutive ? ["Field", "notes"] : ["Field notes", "Active recall"]
    for (index, text) in words.enumerated() {
      guard let page = pdf.page(at: consecutive ? 0 : index),
        let selection = pdf.findString(text, withOptions: []).first
      else {
        throw DatabaseError.open("Missing sample text")
      }
      let mark = PDFAnnotation(
        bounds: selection.bounds(for: page), forType: .underline, withProperties: nil)
      mark.contents = index == 0 ? "First comment" : "Second comment"
      mark.color = consecutive || index == 0 ? .green : .blue
      page.addAnnotation(mark)
    }
    guard pdf.write(to: url) else { throw DatabaseError.open("Cannot write sample") }
    return url
  }
#endif
