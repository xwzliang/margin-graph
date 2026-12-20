import SwiftUI

extension ZettelNote {
    var canReview: Bool { kind == .permanent || kind == .literature }
}

extension Database {
    func zettelReviews(id: UUID? = nil) throws -> [ReviewItem] {
        // A read-only batch upload may open a snapshot predating enrollment.
        if immutableReviewSchemaMissing { return [] }
        let decoder = JSONDecoder()
        let predicate = id == nil ? "" : " WHERE note_id=?"
        return try zettelRows("SELECT schedule FROM zettel_reviews" + predicate, id.map { [$0.uuidString] } ?? []) {
            try decoder.decode(ReviewItem.self, from: Data((text($0, 0) ?? "").utf8))
        }
    }

    private var immutableReviewSchemaMissing: Bool {
        (try? zettelRows("SELECT 1 FROM sqlite_master WHERE name='zettel_reviews'") { _ in true }.isEmpty) == true
    }

    func writeZettelReview(_ item: ReviewItem) throws {
        guard item.easeFactor.isFinite, (1...100).contains(item.easeFactor),
              (0...1_000_000).contains(item.intervalDays), (0...1_000_000).contains(item.repetitions) else {
            throw ZettelValidationError(message: "Invalid review schedule.")
        }
        try withStatement("INSERT OR REPLACE INTO zettel_reviews(note_id,schedule) VALUES(?,?)") { statement in
            bind(item.cardId.uuidString, to: 1, in: statement)
            bind(String(decoding: try CloudRecord.encode(item), as: UTF8.self), to: 2, in: statement)
            try requireDone(statement)
        }
    }

    func removeZettelReview(_ id: UUID) throws {
        try zettelDelete("DELETE FROM zettel_reviews WHERE note_id=?", id: id)
    }

    func enrollZettel(_ id: UUID, at date: Date = Date()) throws {
        try transaction(immediate: true) {
            guard try getZettelNote(id: id)?.canReview == true else {
                throw ZettelValidationError(message: "Save a Permanent or Literature note before adding it to Review.")
            }
            if try zettelReviews(id: id).isEmpty { try writeZettelReview(ReviewItem(cardId: id, dueDate: date)) }
        }
    }

    @discardableResult
    func rateZettel(_ item: ReviewItem, grade: ReviewGrade, at date: Date = Date()) throws -> ReviewItem {
        try transaction(immediate: true) {
            guard try zettelReviews(id: item.cardId).first == item else {
                throw ZettelValidationError(message: "The review changed on another device. Reopen Zettel Notes.")
            }
            let result = SRSEngine.review(item, grade: grade.rawValue, at: date)
            try writeZettelReview(result)
            return result
        }
    }
}

public extension EnvironmentValues {
    @Entry var reviewWorkspace: ZettelWorkspaceStore? = nil
}

struct ZettelReviewDeck: View {
    let store: ZettelWorkspaceStore
    @Environment(\.zettelNavigation) private var navigation
    @State private var reviews: [ReviewItem] = []
    @State private var presented = false
    @State private var target: UUID?
    @State private var failure: String?
    @Environment(\.scenePhase) private var phase

    var body: some View {
        VStack(spacing: 0) {
            if !reviews.isEmpty {
                TimelineView(.everyMinute) { context in
                    let due = reviews.filter { $0.dueDate <= context.date }
                    Button { presented = true } label: {
                        HStack {
                            Label("Zettel Notes", systemImage: "square.stack.3d.up").font(.headline)
                            Spacer()
                            Text("\(due.count) due · \(reviews.count) \(reviews.count == 1 ? "note" : "notes")").font(.callout)
                            Image(systemName: "chevron.right")
                        }.padding(.horizontal).frame(minHeight: 52).contentShape(Rectangle())
                    }.buttonStyle(.plain).foregroundStyle(MarginNoteTheme.Notes.teal)
                        .background(MarginNoteTheme.Notes.paper).accessibilityIdentifier("review.zettel")
                }
            }
        }
        .task(id: store.graphRevision) { await reload() }
        .onChange(of: phase) { if phase == .active { Task { await reload() } } }
        .sheet(isPresented: $presented, onDismiss: {
            if let target { navigation?.open(.linked(target)); self.target = nil }
            Task { await reload() }
        }) {
            ZettelFlashcardReviewView(store: store, queue: reviews.filter { $0.dueDate <= Date() }) {
                target = $0
                presented = false
            }
        }
        .alert("Zettel Notes", isPresented: Binding(get: { failure != nil }, set: { if !$0 { failure = nil } })) {
            Button("Done") {}
        } message: { Text(failure ?? "") }
    }

    private func reload() async {
        do {
            reviews = try await store.database.zettelRead { db in
                try db.zettelReviews().sorted { $0.dueDate < $1.dueDate }
            }
        } catch { if !Task.isCancelled { failure = error.localizedDescription } }
    }
}

// The Study flashcard view is AppKit-only. Use the same SM-2 grades in
// a shared note session, with no synthetic Study card or notebook.
struct ZettelFlashcardReviewView: View {
    let store: ZettelWorkspaceStore
    let queue: [ReviewItem]
    let open: (UUID) -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var index = 0
    @State private var note: ZettelNote?
    @State private var links: [ZettelConnection] = []
    @State private var revealed = false
    @State private var failure: String?

    var body: some View {
        VStack(spacing: 12) {
            HStack {
                Text("Zettel Notes").font(.headline).accessibilityAddTraits(.isHeader)
                Spacer()
                Text("\(index) / \(queue.count)").monospacedDigit()
                    .accessibilityLabel("\(index) of \(queue.count) reviewed")
                Button("Done") { dismiss() }.keyboardShortcut(.cancelAction).frame(minHeight: 44)
            }
            Divider()
            if let failure { Text(failure).foregroundStyle(.red); Spacer() }
            else if index == queue.count {
                ContentUnavailableView("No notes due", systemImage: "checkmark.circle")
            } else if let note {
                ScrollView {
                    VStack(alignment: .leading, spacing: 15) {
                        HStack {
                            Text(note.kind.rawValue.capitalized).zettelBadge()
                            if let key = note.citationKey { Text(key).lineLimit(1) }
                        }.font(.subheadline).foregroundStyle(MarginNoteTheme.Notes.teal)
                        TechnicalText(note.title).font(.title2.weight(.semibold)).lineSpacing(4).accessibilityAddTraits(.isHeader)
                        if revealed {
                            if !note.excerpt.isEmpty {
                                TechnicalText(note.excerpt).font(.system(.body, design: .serif)).lineSpacing(5)
                                    .padding().background(.brown.opacity(0.1), in: RoundedRectangle(cornerRadius: 12))
                            }
                            ZettelPreview(store: store, text: note.body, navigate: open)
                            if !links.isEmpty { Text("Linked Notes").notesEyebrow() }
                            ForEach(links) { link in
                                Button { open(link.id) } label: {
                                    Label(link.title, systemImage: link.icon).multilineTextAlignment(.leading)
                                        .frame(minHeight: 44)
                                }.buttonStyle(.plain).foregroundStyle(MarginNoteTheme.Notes.teal)
                            }
                        }
                    }.frame(maxWidth: .infinity, alignment: .leading)
                }.id(note.id)
                Button("Open in Notes") { open(note.id) }.frame(minHeight: 44)
                if revealed {
                    ViewThatFits(in: .horizontal) {
                        HStack { grades }
                        LazyVGrid(columns: [GridItem(.flexible()), GridItem(.flexible())]) { grades }
                    }
                } else {
                    Button("Show Answer") { revealed = true }.buttonStyle(.borderedProminent)
                        .keyboardShortcut(.defaultAction).frame(minHeight: 44)
                }
            } else { ProgressView().frame(maxHeight: .infinity) }
        }
        .padding(20).background(MarginNoteTheme.Notes.paper)
        .foregroundStyle(MarginNoteTheme.Notes.ink).tint(MarginNoteTheme.Notes.teal)
        #if os(macOS)
        .frame(width: 560, height: 540)
        #endif
        .task(id: index) {
            guard index < queue.count else { return }
            let id = queue[index].cardId
            do {
                (note, links) = try await store.database.zettelRead { db in
                    guard let note = try db.getZettelNote(id: id) else { throw CloudError.changed }
                    return (note, try db.zettelConnections(for: note, study: false, backwards: false))
                }
            } catch { if !Task.isCancelled { failure = error.localizedDescription } }
        }
    }

    private var grades: some View {
        ForEach(ReviewGrade.allCases, id: \.rawValue) { grade in
            Button {
                do {
                    try store.database.rateZettel(queue[index], grade: grade)
                    revealed = false
                    note = nil
                    index += 1
                } catch { failure = error.localizedDescription }
            } label: {
                Text(grade.title).frame(minWidth: 44, minHeight: 44)
            }.buttonStyle(.bordered).tint(grade == .again ? .red : MarginNoteTheme.Notes.teal)
        }
    }
}
