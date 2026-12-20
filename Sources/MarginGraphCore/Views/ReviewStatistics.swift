import SwiftUI

struct ReviewStatistics: Sendable {
    struct Retention: Sendable {
        var total = 0
        var recalled = 0
        var rate: String {
            total == 0 ? "—" : (Double(recalled) / Double(total)).formatted(.percent.precision(.fractionLength(0)))
        }
    }

    struct Held: Identifiable, Sendable {
        let item: ReviewItem
        let zettel: Bool
        let title: String
        var id: String { (zettel ? "note" : "card") + item.cardId.uuidString }
    }

    let dates: [Date]
    let days: [Date]
    var history = [Int]()
    var due = [Int]()
    var streak = 0
    var study = Retention()
    var notes = Retention()
    var held = [Held]()
    var preferences = [String: ReviewScheduler]()

    init(_ db: Database, now: Date = Date(), calendar: Calendar = .current) throws {
        let today = calendar.startOfDay(for: now)
        func day(_ offset: Int) -> Date { calendar.date(byAdding: .day, value: offset, to: today) ?? today }
        dates = (-83...0).map(day)
        days = (0..<30).map(day)
        var activity = [Date: Int]()
        var forecast = [Date: Int]()
        let horizon = day(30)
        let cards = try db.zettelRows("SELECT r.* FROM review_items r JOIN cards c ON c.id=r.card_id") {
            try db.decodeReviewItem($0)
        }
        for (zettel, items) in [(false, cards), (true, try db.zettelReviews())] {
            var rate = Retention()
            for item in items {
                try Task.checkCancellation()
                if item.paused(at: now) {
                    let title = try zettel ? db.getZettelNote(id: item.cardId)?.title : db.getCard(id: item.cardId)?.title
                    held.append(Held(item: item, zettel: zettel, title: title.flatMap { $0.isEmpty ? nil : $0 } ?? "Untitled"))
                }
                if item.dueDate < horizon {
                    forecast[max(today, calendar.startOfDay(for: item.dueDate)), default: 0] += 1
                }
                for attempt in item.memory?.attempts ?? [] where attempt.date <= now {
                    activity[calendar.startOfDay(for: attempt.date), default: 0] += 1
                    rate.total += 1
                    if attempt.quality >= 3 { rate.recalled += 1 }
                }
            }
            if zettel { notes = rate } else { study = rate }
        }
        held.sort { $0.title.localizedStandardCompare($1.title) == .orderedAscending }
        history = dates.map { activity[$0, default: 0] }
        due = days.map { forecast[$0, default: 0] }
        let start = activity[today] == nil ? -1 : 0
        while streak < activity.count, activity[day(start - streak)] != nil { streak += 1 }
        guard try db.hasReviewSettings() else { return }
        let rows: [(String, ReviewPreference)] = try db.zettelRows("SELECT scope, preference FROM review_settings") {
            guard let key = db.text($0, 0), let raw = db.text($0, 1) else { throw CloudError.changed }
            return (key, try JSONDecoder().decode(ReviewPreference.self, from: Data(raw.utf8)))
        }
        for (key, value) in rows { preferences[key] = value.scheduler }
    }
}

struct ReviewStatisticsView: View {
    let database: Database
    let items: [ReviewDeckItem]
    let custom: [CardDeck]
    @Environment(\.dismiss) private var dismiss
    @State private var stats: ReviewStatistics?
    @State private var revision = 0
    @State private var failure: String?
    @State private var query = ""
    @State private var expanded = false
    private let accent = MarginNoteTheme.Notes.teal

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Text("Review statistics").font(.system(.title2, design: .serif).bold())
                Spacer()
                Button("Done") { dismiss() }.keyboardShortcut(.cancelAction).frame(minHeight: 44)
            }.padding(.horizontal, 20)
            Divider()
            if let stats {
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 16) {
                        charts(stats)
                        if !stats.held.isEmpty {
                            Divider()
                            Text("Paused · \(stats.held.count)").notesEyebrow()
                            ForEach(stats.held) { row in
                                HStack {
                                    VStack(alignment: .leading) {
                                        Text(row.title).lineLimit(2)
                                        Text(row.item.memory?.pausedUntil == .distantFuture ? "Suspended" : "Buried until tomorrow")
                                            .font(.caption).foregroundStyle(.secondary)
                                    }
                                    Spacer()
                                    Button("Resume") {
                                        do {
                                            try database.replaceSchedule(row.item, with: row.item.pausing(.resume), zettel: row.zettel)
                                            revision += 1
                                        } catch { failure = error.localizedDescription }
                                    }.frame(minHeight: 44)
                                }
                            }
                        }
                        Divider()
                        Text("Scheduling").notesEyebrow()
                        picker("Library", scope: nil)
                        Text("FSRS targets 90% recall. Changing the scheduler takes effect at the next grade.")
                            .font(.caption).foregroundStyle(.secondary)
                        DisclosureGroup("Deck settings", isExpanded: $expanded) {
                            TextField("Find a deck or notebook", text: $query).textFieldStyle(.roundedBorder)
                        }
                        if expanded {
                            picker("Zettel Notes", scope: .zettelVault)
                            ForEach(custom.filter { matches($0.title) }) { deck in
                                picker("Deck · " + deck.title, scope: CloudID(.deck, deck.id))
                            }
                            ForEach(items.filter { $0.topicId != nil && matches($0.title) }) { item in
                                if let topic = item.topicId {
                                    picker("Notebook · " + item.title, scope: CloudID(.notebook, topic))
                                }
                            }
                        }
                    }.padding(20)
                }.accessibilityIdentifier("Review charts")
            } else if failure == nil { ProgressView().frame(maxHeight: .infinity) }
        }
        .background(MarginNoteTheme.Notes.paper)
        .foregroundStyle(MarginNoteTheme.Notes.ink).tint(accent)
        #if os(macOS)
        .frame(width: 560, height: 580)
        #endif
        .task(id: revision) {
            do { stats = try await database.zettelRead { try ReviewStatistics($0) } }
            catch { if !Task.isCancelled { failure = error.localizedDescription } }
        }
        .alert("Review statistics", isPresented: Binding(get: { failure != nil }, set: { if !$0 { failure = nil } })) {
            Button("OK") { if stats == nil { dismiss() } }
        } message: { Text(failure ?? "") }
    }

    private func matches(_ title: String) -> Bool { query.isEmpty || title.localizedCaseInsensitiveContains(query) }

    private func picker(_ title: String, scope: CloudID?) -> some View {
        let key = scope?.id ?? "library"
        let binding = Binding<ReviewScheduler?>(get: {
            stats?.preferences[key] ?? (scope == nil ? .sm2 : nil)
        }, set: { scheduler in
            do {
                try database.saveReviewPreference(.init(scheduler: scheduler, updated: Date()), scope: scope)
                stats?.preferences[key] = scheduler
            } catch { failure = error.localizedDescription }
        })
        return VStack(alignment: .leading, spacing: 4) {
            Text(title).font(.callout).lineLimit(2)
            Picker(title, selection: binding) {
                if scope != nil { Text("Inherit").tag(ReviewScheduler?.none) }
                ForEach(ReviewScheduler.allCases, id: \.self) { scheduler in
                    Text(scheduler.rawValue).tag(Optional(scheduler))
                }
            }.labelsHidden().pickerStyle(.segmented).frame(minHeight: 44)
        }
    }

    @ViewBuilder private func charts(_ stats: ReviewStatistics) -> some View {
        let peak = max(1, stats.history.max() ?? 0)
        HStack(alignment: .firstTextBaseline) {
            Text("\(stats.streak)-day streak").font(.system(.title, design: .serif).bold()).foregroundStyle(accent)
            Spacer()
            let total = stats.history.reduce(0,+)
            Text(total == 1 ? "1 grade" : "\(total) grades").monospacedDigit()
        }
        Text("Last 12 weeks").notesEyebrow()
        HStack(spacing: 5) {
            ForEach(0..<12, id: \.self) { week in
                VStack(spacing: 4) {
                    ForEach(0..<7, id: \.self) { day in
                        let i = week * 7 + day
                        let n = stats.history[i]
                        RoundedRectangle(cornerRadius: 3)
                            .fill(n == 0 ? Color.secondary.opacity(0.13) : accent.opacity(0.3 + 0.7 * Double(n) / Double(peak)))
                            .frame(height: 13).accessibilityElement()
                            .accessibilityLabel("\(label(stats.dates[i])) · \(n) grades")
                    }
                }
            }
        }
        axis(stats.dates)
        Text("Next 30 days · \(stats.due.reduce(0,+)) scheduled").notesEyebrow()
        let highest = max(1, stats.due.max() ?? 0)
        HStack(alignment: .bottom, spacing: 3) {
            ForEach(stats.due.indices, id: \.self) { i in
                let n = stats.due[i]
                RoundedRectangle(cornerRadius: 2).fill(n == 0 ? Color.secondary.opacity(0.3) : accent)
                    .frame(height: max(2, 62 * CGFloat(n) / CGFloat(highest)))
                    .accessibilityElement().accessibilityLabel("\(label(stats.days[i])) · \(n) due")
            }
        }.frame(height: 62, alignment: .bottom)
        axis(stats.days)
        Text("Retention").notesEyebrow()
        HStack(spacing: 16) {
            retention("Study cards", stats.study)
            retention("Zettel notes", stats.notes)
        }
        Text("Good and Easy count as recalled. History starts with recorded grades. Today includes overdue items.")
            .font(.caption).foregroundStyle(.secondary)
    }

    private func label(_ date: Date) -> String { date.formatted(.dateTime.month(.abbreviated).day()) }

    private func axis(_ dates: [Date]) -> some View {
        HStack {
            Text(label(dates[0]))
            Spacer()
            Text(label(dates[dates.count - 1]))
        }.font(.caption).foregroundStyle(.secondary).padding(.top, -12)
    }

    private func retention(_ title: String, _ value: ReviewStatistics.Retention) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(title).font(.callout)
            Text(value.rate).font(.system(.title2, design: .serif).bold())
            Text("\(value.recalled) of \(value.total)").font(.caption).foregroundStyle(.secondary)
        }.frame(maxWidth: .infinity, alignment: .leading)
    }
}
