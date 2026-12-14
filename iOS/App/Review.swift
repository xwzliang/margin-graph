import AVKit
import PDFKit
import SQLite3
import SwiftUI

extension NoteCard {
  func reviewSource(in books: [Document]) -> Document? {
    guard let hash = bookMD5, !hash.isEmpty else { return nil }
    let matches = books.filter { Database.bookHashesMatch($0.md5, hash) }
    return matches.first { $0.md5 == hash } ?? (matches.count == 1 ? matches[0] : nil)
  }
}

// Keep only IDs and dates across notebooks. Decode the current card on demand.
enum StudyGroup: Hashable, Sendable {
  case deck(UUID)
  case notebook(UUID)
}

struct StudySchedule: Sendable {
  var ids: [UUID] = []
  var dates: [UUID: Date] = [:]
  var groups: [StudyGroup: [UUID]] = [:]
  var last: [UUID: Date] = [:]
  var dueCounts: [StudyGroup: Int] = [:]
  var previouslyReviewedDue = 0
  let now: Date

  func counts(for group: StudyGroup) -> (total: Int, due: Int) {
    (groups[group]?.count ?? 0, dueCounts[group, default: 0])
  }

  func due(_ cards: [UUID]) -> [UUID] {
    cards.filter { (dates[$0] ?? .distantPast) <= now }
  }
  var upcoming: [Date: Int] {
    dates.values.reduce(into: [:]) { counts, date in
      if date > now { counts[Calendar.current.startOfDay(for: date), default: 0] += 1 }
    }
  }

  static func load(_ db: Database, topic: UUID? = nil, deck: UUID? = nil, now: Date = Date()) throws
    -> Self
  {
    var result = Self(now: now)
    let topics: [UUID]
    if let topic {
      topics = [topic]
    } else if let deck {
      topics = try db.withStatement(
        "SELECT DISTINCT c.topic_id FROM cards c JOIN deck_cards d ON d.card_id = c.id WHERE d.deck_id = ?"
      ) { stmt in
        db.bind(deck.uuidString, to: 1, in: stmt)
        var ids: [UUID] = []
        while true {
          switch sqlite3_step(stmt) {
          case SQLITE_ROW:
            if let id = db.text(stmt, 0).flatMap(UUID.init(uuidString:)) { ids.append(id) }
          case SQLITE_DONE: return ids
          default: throw DatabaseError.sqlite("Could not read deck notebooks.")
          }
        }
      }
    } else {
      topics = try db.allTopics().map(\.id)
    }
    for id in topics {
      try Task.checkCancellation()
      let cards = NoteCard.filterMarginNoteDocumentRootCard(from: try db.cardsForTopic(id: id))
      // A map navigation card alone is not a new study prompt. Preserve
      // explicit deck enrollment, existing schedules and annotated anchors.
      let ids = try cards.compactMap { card -> UUID? in
        if MindMapLayers.isAnchor(card), card.notesText.isEmpty, card.startPage == nil,
          card.videoStartTime == nil, try db.reviewItem(cardId: card.id) == nil { return nil }
        return card.id
      }
      result.groups[.notebook(id)] = ids
      result.ids += ids
    }
    let visible = Set(result.ids)
    if topic == nil {
      let filter = deck == nil ? "" : " WHERE deck_id = ?"
      try db.withStatement(
        "SELECT deck_id,card_id FROM deck_cards" + filter + " ORDER BY created_at"
      ) { stmt in
        if let deck { db.bind(deck.uuidString, to: 1, in: stmt) }
        while true {
          switch sqlite3_step(stmt) {
          case SQLITE_ROW:
            guard let group = db.text(stmt, 0).flatMap(UUID.init(uuidString:)),
              let card = db.text(stmt, 1).flatMap(UUID.init(uuidString:)), visible.contains(card)
            else { continue }
            result.groups[.deck(group), default: []].append(card)
          case SQLITE_DONE: return
          default: throw DatabaseError.sqlite("Could not read deck membership.")
          }
        }
      }
    }
    if let deck { result.ids = result.groups[.deck(deck)] ?? [] }
    let selected = Set(result.ids)
    let filter: String
    if topic != nil {
      filter = " JOIN cards c ON c.id = r.card_id WHERE c.topic_id = ?"
    } else if deck != nil {
      filter = " JOIN deck_cards d ON d.card_id = r.card_id WHERE d.deck_id = ?"
    } else {
      filter = ""
    }
    try db.withStatement("SELECT r.card_id,r.due_date,r.last_reviewed FROM review_items r" + filter)
    { stmt in
      if let group = topic ?? deck { db.bind(group.uuidString, to: 1, in: stmt) }
      while true {
        switch sqlite3_step(stmt) {
        case SQLITE_ROW:
          if let id = db.text(stmt, 0).flatMap(UUID.init(uuidString:)), selected.contains(id),
            let seconds = db.double(stmt, 1)
          {
            let date = Date(timeIntervalSince1970: seconds)
            result.dates[id] = date
            if date <= now && db.double(stmt, 2) != nil { result.previouslyReviewedDue += 1 }
          }
        case SQLITE_DONE: return
        default: throw DatabaseError.sqlite("Could not read scheduled dates.")
        }
      }
    }
    if topic == nil && deck == nil {
      result.last = try db.allDeckReviews()
      for (id, cards) in result.groups { result.dueCounts[id] = result.due(cards).count }
    }
    return result
  }
}

struct ReviewChange {
  let grade: ReviewGrade
  let before: ReviewItem?
  let after: ReviewItem
  let group: UUID
  let previousVisit: Date?

  private static func visit(_ group: UUID, db: Database) throws -> Date? {
    try db.withStatement("SELECT last_reviewed FROM deck_reviews WHERE deck_id = ?") { stmt in
      db.bind(group.uuidString, to: 1, in: stmt)
      switch sqlite3_step(stmt) {
      case SQLITE_DONE: return nil
      case SQLITE_ROW: return db.double(stmt, 0).map(Date.init(timeIntervalSince1970:))
      default: throw DatabaseError.sqlite("Could not read the last review date.")
      }
    }
  }

  static func apply(_ grade: ReviewGrade, card: UUID, group: UUID, db: Database) throws -> Self {
    try db.transaction {
      let before = try db.reviewItem(cardId: card)
      let previous = try Self.visit(group, db: db)
      let updated = try db.recordCardReview(id: card, quality: grade.rawValue)
      try db.recordDeckReview(id: group, date: updated.lastReviewed ?? Date())
      guard let after = try db.reviewItem(cardId: card) else {
        throw DatabaseError.sqlite("Grade was not saved.")
      }
      return Self(grade: grade, before: before, after: after, group: group, previousVisit: previous)
    }
  }

  func undo(_ db: Database) throws {
    try db.transaction {
      guard try db.reviewItem(cardId: after.cardId) == after,
        try Self.visit(group, db: db) == after.lastReviewed
      else {
        throw DatabaseError.sqlite(
          "This schedule changed in another review. Reopen Review to refresh.")
      }
      if let before {
        try db.insertReviewItem(before)
      } else {
        try db.withStatement("DELETE FROM review_items WHERE card_id = ?") { stmt in
          db.bind(after.cardId.uuidString, to: 1, in: stmt)
          try db.requireDone(stmt)
        }
      }
      if let previousVisit {
        try db.recordDeckReview(id: group, date: previousVisit)
      } else {
        try db.withStatement("DELETE FROM deck_reviews WHERE deck_id = ?") { stmt in
          db.bind(group.uuidString, to: 1, in: stmt)
          try db.requireDone(stmt)
        }
      }
    }
  }
}

struct ReviewLibrary: View {
  @EnvironmentObject var store: Store
  @Environment(\.scenePhase) private var phase
  @State private var schedule: StudySchedule?
  @State private var query = ""
  @State private var failure = ""
  @State private var refresh = UUID()
  @AppStorage("reviewSortByName") private var byName = false
  @State private var onlyDue = false

  private func ordered<T: Identifiable>(
    _ groups: [T], title: KeyPath<T, String>, key: (UUID) -> StudyGroup, schedule: StudySchedule
  ) -> [T] where T.ID == UUID {
    let search = query.trimmingCharacters(in: .whitespacesAndNewlines)
    return groups.filter {
      (!onlyDue || schedule.dueCounts[key($0.id), default: 0] > 0)
        && (search.isEmpty || $0[keyPath: title].localizedCaseInsensitiveContains(search))
    }.sorted {
      let a = schedule.last[$0.id] ?? .distantPast
      let b = schedule.last[$1.id] ?? .distantPast
      if !byName && a != b { return a > b }
      return $0[keyPath: title].localizedStandardCompare($1[keyPath: title]) == .orderedAscending
    }
  }

  private func row(_ title: String, id: UUID, group: StudyGroup, schedule: StudySchedule) -> some View {
    let ids = schedule.groups[group] ?? []
    return VStack(alignment: .leading, spacing: 4) {
      Text(title).font(.headline)
      Text("\(schedule.dueCounts[group,default:0]) due · \(ids.count) total")
      if let date = schedule.last[id] {
        Text("Last reviewed \(date.formatted())").font(.caption).foregroundStyle(.secondary)
      }
    }
  }
  var body: some View {
    List {
      if !failure.isEmpty {
        Text(failure).foregroundStyle(.red)
      } else if let schedule {
        let due = schedule.due(schedule.ids)
        Section {
          NavigationLink {
            Review()
          } label: {
            Label("Review library (\(due.count))", systemImage: "rectangle.stack")
          }
          LabeledContent("New and due", value: String(due.count - schedule.previouslyReviewedDue))
          LabeledContent(
            "Previously reviewed and due",
            value: String(schedule.previouslyReviewedDue))
        } footer: {
          Text("Each card counts once, even when it belongs to several decks.")
        }
        let upcoming = schedule.upcoming
        if !upcoming.isEmpty {
          DisclosureGroup("Next scheduled days") {
            ForEach(upcoming.keys.sorted().prefix(7), id: \.self) { day in
              LabeledContent(
                day.formatted(date: .abbreviated, time: .omitted), value: String(upcoming[day] ?? 0)
              )
            }
          }
        }
        Section {
          Picker("Sort", selection: $byName) {
            Text("Recent").tag(false)
            Text("Name").tag(true)
          }.pickerStyle(.segmented)
          Toggle("Only show groups with due cards", isOn: $onlyDue)
        }
        let decks = ordered(store.decks, title: \.title, key: StudyGroup.deck, schedule: schedule)
        let topics = ordered(store.topics, title: \.title, key: StudyGroup.notebook, schedule: schedule)
        if !decks.isEmpty {
          Section("Decks") {
            ForEach(decks) { deck in
              NavigationLink {
                Review(deck: deck.id)
              } label: {
                row(deck.title, id: deck.id, group: .deck(deck.id), schedule: schedule)
              }
            }
          }
        }
        if !topics.isEmpty {
          Section("Notebooks") {
            ForEach(topics) { topic in
              NavigationLink {
                Review(topic: topic.id)
              } label: {
                row(topic.title, id: topic.id, group: .notebook(topic.id), schedule: schedule)
              }
            }
          }
        }
        if decks.isEmpty && topics.isEmpty {
          Text(
            onlyDue && query.isEmpty
              ? "No groups have cards due." : "No matching decks or notebooks."
          )
          .foregroundStyle(.secondary)
        }
      } else {
        ProgressView("Loading schedule…")
      }
    }.navigationTitle("Study schedule").searchable(text: $query, prompt: "Find a deck or notebook")
      .onChange(of: phase) { _, state in if state == .active { refresh = UUID() } }
      .refreshable { refresh = UUID() }
      .task(id: refresh) {
        guard let db = store.db else { return }
        let work = Task.detached(priority: .userInitiated) { try StudySchedule.load(db) }
        do {
          let value = try await withTaskCancellationHandler {
            try await work.value
          } onCancel: {
            work.cancel()
          }
          guard !Task.isCancelled else { return }
          schedule = value
          failure = ""
        } catch { if !Task.isCancelled { failure = error.localizedDescription } }
      }
  }
}

struct Review: View {
  let topic: UUID?
  let deck: UUID?
  let shelf: ReviewDeckItem?

  init(topic: UUID? = nil, deck: UUID? = nil) {
    self.topic = topic
    self.deck = deck
    shelf = nil
  }

  init(shelf item: ReviewDeckItem) {
    topic = item.topicId
    deck = item.deckId
    shelf = item
  }

  @EnvironmentObject var store: Store
  @State private var schedule: StudySchedule?
  @State private var queue: [UUID] = []
  @State private var changes: [ReviewChange] = []
  @State private var card: NoteCard?
  @State private var current: ReviewItem?
  @State private var revealed = false
  @State private var source: Document?
  @State private var error = ""
  @State private var early = false
  @State private var loadFailed = false
  @Environment(\.dynamicTypeSize) private var typeSize
  @Environment(\.colorScheme) private var scheme

  private func loadCard(_ id: UUID?, db: Database) throws {
    guard let id else {
      card = nil
      current = nil
      return
    }
    guard let next = try db.getCard(id: id) else {
      throw DatabaseError.sqlite("Card unavailable. Reopen Review.")
    }
    current = try db.reviewItem(cardId: id) ?? ReviewItem(cardId: id)
    card = next
  }
  private func start(_ ids: [UUID], db: Database) {
    do {
      queue = ids
      changes = []
      try loadCard(ids.first, db: db)
      revealed = false
    } catch { self.error = error.localizedDescription }
  }
  private func grade(_ rating: ReviewGrade) {
    guard let db = store.db, let card, revealed, source == nil else { return }
    do {
      let change = try ReviewChange.apply(
        rating, card: card.id, group: deck ?? card.topicId, db: db)
      changes.append(change)
      schedule?.dates[card.id] = change.after.dueDate
      revealed = false
      self.card = nil
      try loadCard(queue.dropFirst(changes.count).first, db: db)
    } catch { self.error = error.localizedDescription }
  }
  private func undo() {
    guard let db = store.db, let change = changes.last else { return }
    do {
      try change.undo(db)
      changes.removeLast()
      schedule?.dates[change.after.cardId] = change.before?.dueDate
      try loadCard(change.after.cardId, db: db)
      revealed = true
    } catch { self.error = error.localizedDescription }
  }
  @Environment(\.dismiss) private var dismiss
  @Environment(\.openReviewPassage) private var openPassage

  @ViewBuilder var sheetContent: some View {
    let session = self.frame(idealWidth: 692, idealHeight: 600)
    if #available(iOS 18, *) { session.presentationSizing(.fitted) }
    else { session }
  }

  @ViewBuilder private func face(_ card: NoteCard) -> some View {
    let title = NoteTextLinks.displayText(card.title)
    let excerpt = NoteTextLinks.displayText(card.highlightText)
    let prompt = !revealed && title.isEmpty && excerpt.isEmpty
      ? NoteTextLinks.displayText(card.notesText) : excerpt
    ReviewCardFace(title: revealed ? ClozeParser.revealed(title) : ClozeParser.masked(title),
                   passage: revealed ? ClozeParser.revealed(prompt) : ClozeParser.masked(prompt)) {
      if let key = card.highlightPicHash, !key.isEmpty {
        CardImage(key: key, limit: 190).frame(maxWidth: 520).clipShape(RoundedRectangle(cornerRadius: 8))
      }
    } answer: {
      if revealed {
        if !card.notesText.isEmpty {
          Group {
            if ClozeParser.revealed(card.notesText) == card.notesText { NotePreview(card: card) }
            else { Text(ClozeParser.revealed(NoteTextLinks.displayText(card.notesText))) }
          }.foregroundStyle(.secondary).frame(maxWidth: 620, alignment: .leading)
        }
        if !card.tags.isEmpty {
          Text(card.tags.map { "#" + $0 }.joined(separator: "  ")).font(.caption).foregroundStyle(.secondary)
        }
        let book = card.reviewSource(in: store.books)
        let notebook = store.topics.first { $0.id == card.topicId }?.title
        let location = [notebook == book?.title ? nil : notebook, book?.title,
                        card.startPage.map { "Page \($0 + 1)" },
                        card.videoStartTime.map { "At \($0.formatted()) seconds" }].compactMap { $0 }
        if !location.isEmpty { Text(location.joined(separator: " · ")).font(.caption).foregroundStyle(.tertiary) }
        if let book {
          ViewThatFits(in: .horizontal) {
            HStack(spacing: 12) { sourceActions(card, book) }
            VStack(spacing: 8) { sourceActions(card, book) }
          }
        }
      }
    }
  }

  @ViewBuilder private func sourceActions(_ card: NoteCard, _ book: Document) -> some View {
    if let openPassage {
      Button(book.isMedia ? "Jump to Media" : "Jump to PDF") {
        openPassage(card, book)
        dismiss()
      }.buttonStyle(.bordered)
    }
    Button("Preview source") { source = book }.buttonStyle(.borderless)
  }

  private func grades(_ current: ReviewItem, width: CGFloat) -> some View {
    let count = typeSize.isAccessibilitySize ? (width < 320 ? 1 : 2) : (width < 280 ? 2 : 4)
    return LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 12), count: count), spacing: 12) {
      ForEach(Array(ReviewGrade.allCases.enumerated()), id: \.element) { index, rating in
        let days = SRSEngine.calculate(item: current, quality: rating.rawValue).intervalDays
        let interval = days == 1 ? "1 day" : "\(days) days"
        Button { grade(rating) } label: {
          VStack(spacing: 2) {
            Text(rating.title)
            Text(interval).font(.caption)
          }.frame(maxWidth: .infinity, minHeight: 36)
        }.buttonStyle(.borderedProminent).accessibilityLabel(rating.title).accessibilityValue(interval)
          .keyboardShortcut(KeyEquivalent(Character(String(index + 1))), modifiers: [])
      }
    }.frame(maxWidth: 436)
      .background {
        Button("Grade good") { grade(.good) }.keyboardShortcut(.space, modifiers: [])
          .frame(width: 0, height: 0).clipped().accessibilityHidden(true).allowsHitTesting(false)
      }
  }

  @ViewBuilder private func session(width: CGFloat, height: CGFloat) -> some View {
    if let card {
      VStack(spacing: 22) {
        HStack {
          Text("Card \(changes.count + 1) of \(queue.count)").font(.headline)
          Spacer()
          if !changes.isEmpty { undoButton.labelStyle(.iconOnly) }
          Button("Close") { dismiss() }.buttonStyle(.bordered).frame(minHeight: 44)
        }
        ProgressView(value: Double(changes.count), total: Double(max(1, queue.count)))
        Spacer(minLength: 8)
        face(card).textSelection(.enabled)
        Spacer(minLength: 8)
        if revealed, let current { grades(current, width: width) }
        else {
          Button("Show Answer") { revealed = true }.buttonStyle(.borderedProminent)
            .controlSize(.large).keyboardShortcut(.space, modifiers: [])
        }
      }.frame(minHeight: height)
    } else if changes.count < queue.count {
      ContentUnavailableView("Review interrupted", systemImage: "exclamationmark.circle",
        description: Text("Reopen Review to load the remaining cards. Saved grades are kept."))
      closeButton
    } else if let schedule {
      VStack(spacing: 16) {
        if changes.isEmpty {
          Image(systemName: "checkmark.circle.fill").font(.largeTitle).foregroundStyle(.tint)
          Text("No cards due").font(.largeTitle.bold())
          if let next = schedule.dates.values.min() { Text("Next due \(next.formatted())").foregroundStyle(.secondary) }
          closeButton
        } else {
          ReviewCompletion(reviewed: changes.count, successful: changes.filter { $0.grade.successful }.count,
                           next: schedule.dates.values.min()) { dismiss() }
          DisclosureGroup("Grade details") {
            ForEach(ReviewGrade.allCases, id: \.self) { rating in
              LabeledContent(rating.title, value: String(changes.filter { $0.grade == rating }.count))
            }
            Text("Good and Easy count as recalled.").font(.caption)
          }.frame(maxWidth: 300)
          undoButton
        }
        if !schedule.ids.isEmpty { Button("Review all cards early") { early = true } }
      }.frame(minHeight: height)
    } else {
      if loadFailed {
        ContentUnavailableView("Review unavailable", systemImage: "exclamationmark.circle",
          description: Text("Reopen Review to try again."))
      } else { ProgressView("Loading cards…") }
      closeButton
    }
  }

  private var undoButton: some View {
    Button("Undo last grade", systemImage: "arrow.uturn.backward", action: undo)
  }

  private var closeButton: some View { Button("Close") { dismiss() }.buttonStyle(.bordered) }

  var body: some View {
    GeometryReader { geometry in
      let inset: CGFloat = geometry.size.width >= 600 ? 36 : 16
      let height = max(0, geometry.size.height - 2 * inset)
      ScrollView {
        VStack(spacing: 16) {
          session(width: geometry.size.width - 2 * inset, height: min(height, 560))
        }.frame(maxWidth: 620).frame(maxWidth: .infinity, minHeight: height)
          .padding(inset)
      }.scrollBounceBehavior(.basedOnSize).id(card?.id)
    }.background(scheme == .dark ? Color(uiColor: .secondarySystemBackground) : Color(white: 0.925))
      .tint(Color(uiColor: .systemBlue))
      .toolbar(.hidden, for: .navigationBar)
      .sheet(item: $source) { book in
        if let card { ReviewSource(book: book, card: card) }
      }
      .alert("Review all cards?", isPresented: $early) {
        Button("Start review") {
          if let schedule, let db = store.db { start(schedule.ids, db: db) }
        }
        Button("Cancel", role: .cancel) {}
      } message: {
        Text("Starting a new session ends undo for this one. Grading a card changes its schedule.")
      }
      .alert(
        "Review", isPresented: Binding(get: { !error.isEmpty }, set: { if !$0 { error = "" } })
      ) {
        Button("OK") {}
      } message: {
        Text(error)
      }
      .task {
        guard schedule == nil, let db = store.db else { return }
        do {
          let value = try await Task.detached(priority: .userInitiated) { [topic, deck] in
            try db.transaction { try StudySchedule.load(db, topic: topic, deck: deck) }
          }.value
          guard !Task.isCancelled else { return }
          let due = value.due(value.ids)
          let initial = try shelf?.beginShelfReview(due: due, all: value.ids, database: db) ?? due
          schedule = value
          start(initial, db: db)
        } catch {
          loadFailed = true
          self.error = error.localizedDescription
        }
      }
  }
}

private struct ReviewSource: View {
  let book: Document
  let card: NoteCard
  @StateObject private var pages = Pages()
  @EnvironmentObject var store: Store
  @Environment(\.dismiss) private var dismiss
  private func returnToPassage() {
    guard let pdf = pages.view.document else { return }
    pages.go(card.lines(in: pdf).first?.page ?? card.startPage ?? 0)
    pages.reveal(card)
  }

  var body: some View {
    NavigationStack {
      Group {
        if let player = pages.player {
          VideoPlayer(player: player)
        } else if let pdf = pages.view.document {
          VStack {
            PDFSurface(view: pages.view, tapped: { _ in })
              .task {
                await Task.yield()
                pages.view.layoutIfNeeded()
                returnToPassage()
              }
              .onReceive(
                NotificationCenter.default.publisher(for: .PDFViewPageChanged, object: pages.view)
              ) { _ in
                guard let page = pages.view.readingPage else { return }
                let index = pdf.index(for: page)
                if index < pdf.pageCount { pages.page = index }
              }
            HStack {
              Button("Previous page", systemImage: "chevron.left") { pages.go(pages.page - 1) }
                .labelStyle(.iconOnly).accessibilityIdentifier("Review previous page").disabled(
                  pages.page == 0)
              Text("Page \(pages.page + 1) of \(pdf.pageCount)").monospacedDigit()
              Button("Next page", systemImage: "chevron.right") { pages.go(pages.page + 1) }
                .labelStyle(.iconOnly).accessibilityIdentifier("Review next page").disabled(
                  pages.page + 1 >= pdf.pageCount)
              Button("Return to passage", action: returnToPassage)
            }.buttonStyle(.bordered).padding(.bottom)
          }
        } else {
          ContentUnavailableView(
            "Source unavailable", systemImage: "doc",
            description: Text("Reconnect the source in its notebook."))
        }
      }.navigationTitle(book.title).navigationBarTitleDisplayMode(.inline)
        .toolbar { Button("Return to review") { dismiss() } }
    }.onAppear {
      pages.view.displayMode = .singlePage
      pages.show(book, library: store.library, cards: [card], page: card.startPage)
      if let time = card.videoStartTime {
        pages.player?.seek(to: CMTime(seconds: time, preferredTimescale: 600))
      }
    }.onDisappear { pages.player?.pause() }
  }
}
