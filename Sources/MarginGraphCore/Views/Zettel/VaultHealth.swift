import SwiftUI
import SQLite3

struct VaultHealth: Sendable {
    struct Day: Identifiable, Sendable {
        let id: Date
        var created = 0
        var distilled = 0
    }
    struct Hub: Identifiable, Sendable {
        let note: ZettelNote
        let count: Int
        var id: UUID { note.id }
    }
    struct Orphan: Identifiable, Sendable {
        let note: ZettelNote
        let suggestions: [ZettelNote]
        var id: UUID { note.id }
    }
    struct Broken: Identifiable, Sendable {
        let source: UUID
        let study: Bool
        let title: String
        let updated: Date
        let missing: UUID
        let label: String
        var id: String { "\(study)-\(source)-\(missing)" }

        func repair(_ text: String, with target: InlineChoice?) -> String {
            let edits = ZettelLinkSyntax.references(in: text).compactMap { ref -> (NSRange, String)? in
                guard ref.targetId == missing else { return nil }
                guard let target, let id = target.target else { return (ref.range, ref.label) }
                let label = ref.label.isEmpty ? target.title : ref.label
                return (ref.range, ZettelLinkSyntax.orgLink(id: id, label: label))
            }
            return NoteTextLinks.replacing(in: text, edits: edits)
        }
    }

    var counts: [ZettelNoteKind: Int] = [:]
    var inbox: [ZettelNote] = []
    var orphans: [Orphan] = []
    var broken: [Broken] = []
    var hubs: [Hub] = []
    var days: [Day] = []

    static func keys(_ note: ZettelNote) -> Set<String> {
        var result = Set(note.tags.map { VaultTag.clean($0).lowercased() }.filter { !$0.isEmpty }.map { "#" + $0 })
        if let key = note.citationKey, !key.isEmpty { result.insert("@" + key.lowercased()) }
        for word in note.title.lowercased().split(whereSeparator: { !$0.isLetter && !$0.isNumber }) where word.count >= 3 {
            if !["and", "the", "for", "are", "with", "from", "that", "this"].contains(word) { result.insert(String(word)) }
        }
        return result
    }
}

extension Database {
    func vaultHealth(now: Date = Date(), calendar: Calendar = .current) throws -> VaultHealth {
        let notes = try allZettelNotes()
        let noteIDs = Set(notes.map(\.id))
        // Only pull identifiers for Study. Geometry, rich comments and media never
        // enter the snapshot returned to the UI.
        let targets = try noteIDs.union(zettelRows("SELECT id FROM cards") { try zettelID($0, 0) })
        var report = VaultHealth()
        let today = calendar.startOfDay(for: now)
        report.days = (-13...0).compactMap { calendar.date(byAdding: .day, value: $0, to: today).map { .init(id: $0) } }
        var inbound = [UUID: Set<UUID>]()
        var connected = Set<UUID>()
        var index = [String: [ZettelNote]]()
        func scan(_ id: UUID, study: Bool, title: String, body: String, quote: String, updated: Date) {
            var missing = Set<UUID>()
            for field in [title, body, quote] where field.contains("[[") || field.contains("://") {
                for ref in ZettelLinkSyntax.references(in: field) {
                    guard let target = ref.targetId, target != id else { continue }
                    if targets.contains(target) {
                        connected.insert(id)
                        inbound[target, default: []].insert(id)
                    } else if missing.insert(target).inserted {
                        let fallback = study ? "Study card" : "Untitled note"
                        report.broken.append(.init(source: id, study: study,
                            title: title.isEmpty ? fallback : title, updated: updated,
                            missing: target, label: ref.label))
                    }
                }
            }
        }
        for note in notes {
            try Task.checkCancellation()
            report.counts[note.kind, default: 0] += 1
            if note.kind == .fleeting { report.inbox.append(note) }
            if let source = note.sourceCardId, targets.contains(source) { connected.insert(note.id) }
            if note.canReview {
                for key in VaultHealth.keys(note) { index[key, default: []].append(note) }
            }
            let day = calendar.startOfDay(for: note.createdAt)
            if let i = report.days.firstIndex(where: { $0.id == day }) {
                report.days[i].created += 1
                if note.canReview && note.sourceCardId != nil { report.days[i].distilled += 1 }
            }
            scan(note.id, study: false, title: note.title, body: note.body, quote: note.excerpt, updated: note.updatedAt)
        }
        let _: [Bool] = try zettelRows("""
            SELECT id,title,notes_text,highlight_text,updated_at FROM cards WHERE rowid IN
            (SELECT rowid FROM study_notes_fts WHERE study_notes_fts MATCH
             '{title notes_text highlight_text} : ("[[id:" OR "margin-graph://")') ORDER BY id
            """) { row in
            try Task.checkCancellation()
            try scan(zettelID(row, 0), study: true, title: text(row, 1) ?? "", body: text(row, 2) ?? "",
                     quote: text(row, 3) ?? "", updated: Date(timeIntervalSince1970: sqlite3_column_double(row, 4)))
            return nil
        }
        report.inbox.sort { $0.createdAt == $1.createdAt ? $0.id.uuidString < $1.id.uuidString : $0.createdAt < $1.createdAt }
        for note in notes {
            try Task.checkCancellation()
            if let sources = inbound[note.id] {
                report.hubs.append(.init(note: note, count: sources.count))
            } else if note.kind == .permanent && !connected.contains(note.id) {
                var scores = [UUID: Int]()
                var candidates = [UUID: ZettelNote]()
                for key in VaultHealth.keys(note) {
                    let weight = key.hasPrefix("@") ? 5 : key.hasPrefix("#") ? 3 : 1
                    for other in index[key, default: []] where other.id != note.id {
                        scores[other.id, default: 0] += weight
                        candidates[other.id] = other
                    }
                }
                let choices = scores.sorted {
                    $0.value == $1.value ? $0.key.uuidString < $1.key.uuidString : $0.value > $1.value
                }.prefix(3).compactMap { candidates[$0.key] }
                report.orphans.append(.init(note: note, suggestions: choices))
            }
        }
        report.hubs = Array(report.hubs.sorted {
            $0.count == $1.count ? $0.note.title < $1.note.title : $0.count > $1.count
        }.prefix(5))
        return report
    }

    func repairLink(_ issue: VaultHealth.Broken, with choice: InlineChoice?) throws -> ZettelChange {
        try transaction(immediate: true) {
            guard try getZettelNote(id: issue.missing) == nil, try getCard(id: issue.missing) == nil else {
                throw ZettelChange.conflict
            }
            if let choice {
                guard let id = choice.target, id != issue.source,
                      try getZettelNote(id: id) != nil || getCard(id: id) != nil else { throw ZettelChange.conflict }
            }
            var change = ZettelChange(name: choice == nil ? "Strip Broken Link" : "Relink")
            if issue.study {
                guard var card = try getCard(id: issue.source), card.updatedAt == issue.updated,
                      !MindMapLayers.isAnchor(card) else { throw ZettelChange.conflict }
                change.before.card = try .init(card, in: self)
                card.notesText = issue.repair(card.notesText, with: choice)
                card.richComments = RichNoteComment.matching(card.richComments ?? [], in: card.notesText)
                card.highlightText = issue.repair(card.highlightText, with: choice)
                card.title = issue.repair(card.title, with: choice)
                guard card != change.before.card?.card else { throw ZettelChange.conflict }
                card.updatedAt = Date()
                try updateCard(card)
                guard let saved = try getCard(id: card.id) else { throw ZettelChange.conflict }
                change.after.card = try .init(saved, in: self)
            } else {
                guard var note = try getZettelNote(id: issue.source), note.updatedAt == issue.updated else {
                    throw ZettelChange.conflict
                }
                change.before.notes = [note]
                note.title = issue.repair(note.title, with: choice)
                note.body = issue.repair(note.body, with: choice)
                note.excerpt = issue.repair(note.excerpt, with: choice)
                guard note != change.before.notes.first else { throw ZettelChange.conflict }
                note.updatedAt = Date()
                try writeZettelNote(note, validate: false)
                guard let saved = try getZettelNote(id: note.id) else { throw ZettelChange.conflict }
                change.after.notes = [saved]
            }
            return change
        }
    }
}

struct VaultHealthView: View {
    let store: ZettelWorkspaceStore
    private enum Section: String, CaseIterable { case pulse = "Pulse", inbox = "Inbox", orphans = "Orphans", links = "Links" }
    @Environment(\.dismiss) private var dismiss
    @State private var page = Section.pulse
    @State private var report: VaultHealth?
    @State private var kept = Set<UUID>()
    @State private var current: UUID?
    @State private var issue: String?
    @State private var relinking: VaultHealth.Broken?
    private let teal = MarginNoteTheme.Notes.teal

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 6) {
                Text("Vault Health").font(.title3.bold())
                Spacer(minLength: 0)
                ZettelHistoryTools(store: store)
                Button("Done") { dismiss() }.keyboardShortcut(.cancelAction).frame(minHeight: 44)
            }.padding(.horizontal, 14)
            HStack(spacing: 0) {
                ForEach(Section.allCases, id: \.self) { section in
                    Button {
                        page = section
                        issue = nil
                    } label: {
                        Text(section.rawValue).font(.callout.weight(.medium)).lineLimit(1).minimumScaleFactor(0.75)
                            .frame(maxWidth: .infinity, minHeight: 44)
                            .foregroundStyle(page == section ? teal : MarginNoteTheme.Notes.muted)
                            .overlay(alignment: .bottom) { if page == section { teal.frame(height: 2) } }
                            .contentShape(Rectangle())
                    }.buttonStyle(.plain).accessibilityAddTraits(page == section ? .isSelected : [])
                }
            }.padding(.horizontal, 12)
            Divider()
            if let issue { Text(issue).font(.callout).foregroundStyle(MarginNoteTheme.destructive).padding(10) }
            if let report {
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 16) {
                        switch page {
                        case .pulse: pulse(report)
                        case .inbox: inbox(report.inbox.filter { !kept.contains($0.id) })
                        case .orphans: orphans(report.orphans)
                        case .links: broken(report.broken)
                        }
                    }.padding(18)
                }.id(page)
            } else {
                ProgressView().frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .foregroundStyle(MarginNoteTheme.Notes.ink).tint(teal).background(MarginNoteTheme.Notes.paper)
        .zettelSheet(height: 540, sized: true)
        .task(id: store.graphRevision) {
            do { report = try await store.database.zettelRead { try $0.vaultHealth() } }
            catch { if !Task.isCancelled { issue = error.localizedDescription } }
        }
        .sheet(item: $relinking) { link in
            RepairPicker(database: store.database, link: link) { choice in
                perform { try store.repairLink(link, with: choice) }
            }
        }
    }

    private func perform(_ action: () throws -> Void) {
        issue = nil
        do { try action() }
        catch { issue = error.localizedDescription }
    }

    private func open(_ id: UUID) {
        dismiss()
        store.open(id)
    }

    @ViewBuilder private func pulse(_ report: VaultHealth) -> some View {
        Text("Notes by kind").notesEyebrow()
        HStack(alignment: .top, spacing: 4) {
            ForEach(ZettelNoteKind.allCases, id: \.self) { kind in
                VStack(alignment: .leading, spacing: 3) {
                    Text("\(report.counts[kind, default: 0])").font(.title2.weight(.medium)).monospacedDigit()
                    Text(kind.rawValue.capitalized).font(.caption).foregroundStyle(.secondary)
                        .lineLimit(1).minimumScaleFactor(0.72)
                }.frame(maxWidth: .infinity, alignment: .leading)
            }
        }
        Divider()
        Text("Last 14 days").notesEyebrow()
        let peak = CGFloat(max(1, report.days.map(\.created).max() ?? 0))
        HStack(alignment: .bottom, spacing: 6) {
            ForEach(report.days) { day in
                RoundedRectangle(cornerRadius: 3).fill(teal.opacity(0.25))
                    .frame(height: max(2, 56 * CGFloat(day.created) / peak))
                    .overlay(alignment: .bottom) {
                        RoundedRectangle(cornerRadius: 3).fill(teal).frame(height: 56 * CGFloat(day.distilled) / peak)
                    }.accessibilityElement()
                    .accessibilityLabel("\(day.id.formatted(date: .abbreviated, time: .omitted)), \(day.created) created, \(day.distilled) from Study")
            }
        }.frame(height: 56, alignment: .bottom)
        HStack {
            Text("\(report.days.reduce(0) { $0 + $1.created }) created")
            Spacer()
            Text("\(report.days.reduce(0) { $0 + $1.distilled }) distilled from Study").foregroundStyle(teal)
        }.font(.caption)
        Divider()
        Text("Most backlinked").notesEyebrow()
        if report.hubs.isEmpty { Text("No incoming links yet.").foregroundStyle(.secondary) }
        ForEach(report.hubs) { hub in
            Button { open(hub.id) } label: {
                HStack {
                    Text(ZettelRowPreview(.note(hub.note)).title).lineLimit(2).multilineTextAlignment(.leading)
                    Spacer()
                    Text("\(hub.count)").monospacedDigit().foregroundStyle(teal).zettelBadge()
                }.frame(minHeight: 44).contentShape(Rectangle())
            }.buttonStyle(.plain)
        }
    }

    private func control(_ title: String) -> some View {
        Text(title).lineLimit(1).minimumScaleFactor(0.8)
            .frame(minWidth: 44, minHeight: 44).contentShape(Rectangle())
    }

    @ViewBuilder private func inbox(_ queue: [ZettelNote]) -> some View {
        Text("Fleeting inbox · \(queue.count)").notesEyebrow()
        if !queue.isEmpty {
            let index = queue.firstIndex { $0.id == current } ?? 0
            let next = queue[(index + 1) % queue.count].id
            let note = queue[index]
            Text(note.createdAt, style: .date).font(.caption).foregroundStyle(.secondary)
            if !note.title.isEmpty { Text(note.title).font(.headline) }
            Text(verbatim: note.body).font(.system(.body, design: .serif)).lineSpacing(5).textSelection(.enabled)
            HStack(spacing: 10) {
                Button { dismiss(); store.promoteInbox(note) } label: { control("Promote") }
                    .keyboardShortcut("p", modifiers: [])
                Button { kept.insert(note.id); current = next } label: { control("Keep") }
                    .keyboardShortcut("k", modifiers: [])
                Button(role: .destructive) {
                    perform { try store.performBatch(.delete, items: [.note(note)]); current = next }
                } label: { control("Delete") }
                    .keyboardShortcut("d", modifiers: .command).foregroundStyle(MarginNoteTheme.destructive)
                Spacer(minLength: 0)
                Button { current = next } label: { control("Next") }
                    .keyboardShortcut(.rightArrow, modifiers: []).disabled(queue.count < 2)
            }.buttonStyle(.plain).font(.callout.weight(.medium)).foregroundStyle(teal).frame(minHeight: 44)
            Text("Keep sets a note aside until you close Vault Health.").font(.caption).foregroundStyle(.secondary)
        } else { Text("Inbox cleared for this session.").foregroundStyle(.secondary) }
        if !kept.isEmpty {
            Button { kept.removeAll(); current = nil } label: { control("Show kept notes") }.buttonStyle(.plain)
        }
    }

    @ViewBuilder private func orphans(_ rows: [VaultHealth.Orphan]) -> some View {
        Text("Unconnected permanent notes · \(rows.count)").notesEyebrow()
        if rows.isEmpty { Text("Every Permanent note has a connection.").foregroundStyle(.secondary) }
        ForEach(rows) { row in
            VStack(alignment: .leading, spacing: 4) {
                Button { open(row.id) } label: {
                    Text(row.note.title).font(.headline).multilineTextAlignment(.leading).frame(minHeight: 44)
                }.buttonStyle(.plain)
                if row.suggestions.isEmpty { Text("No close matches.").font(.caption).foregroundStyle(.secondary) }
                ForEach(row.suggestions) { suggestion in
                    Button {
                        perform { try store.connectOrphan(row.note, to: suggestion) }
                    } label: {
                        Label(suggestion.title, systemImage: "link").lineLimit(2)
                            .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading).contentShape(Rectangle())
                    }.buttonStyle(.plain).multilineTextAlignment(.leading).foregroundStyle(teal)
                        .accessibilityLabel("Connect to " + suggestion.title)
                }
            }
            Divider()
        }
    }

    @ViewBuilder private func broken(_ rows: [VaultHealth.Broken]) -> some View {
        Text("Broken links · \(rows.count)").notesEyebrow()
        if rows.isEmpty { Text("All internal links resolve.").foregroundStyle(.secondary) }
        ForEach(rows) { link in
            VStack(alignment: .leading, spacing: 6) {
                Button { open(link.source) } label: {
                    Text(link.title).font(.headline).frame(minHeight: 44)
                }.buttonStyle(.plain).multilineTextAlignment(.leading)
                if !link.label.isEmpty { Text(link.label).lineLimit(2) }
                Text(link.missing.uuidString).font(.caption.monospaced()).foregroundStyle(.secondary).textSelection(.enabled)
                HStack(spacing: 18) {
                    Button { relinking = link } label: { control("Relink…") }
                    Button { perform { try store.repairLink(link, with: nil) } } label: { control("Strip Broken Link") }
                }.buttonStyle(.plain).foregroundStyle(teal).frame(minHeight: 44)
            }
            Divider()
        }
    }
}

private struct RepairPicker: View {
    let database: Database
    let link: VaultHealth.Broken
    let select: (InlineChoice) -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var query = ""
    @State private var choices: [InlineChoice] = []
    @State private var error: String?

    var body: some View {
        VStack {
            HStack {
                Text("Relink").font(.headline)
                Spacer()
                Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction).frame(minHeight: 44)
            }
            TextField("Find a note or Study card", text: $query).textFieldStyle(.roundedBorder)
            if let error { Text(error).foregroundStyle(MarginNoteTheme.destructive) }
            ScrollView {
                ForEach(choices) { item in
                    Button {
                        dismiss()
                        select(item)
                    } label: {
                        VStack(alignment: .leading, spacing: 3) {
                            Text(item.title).lineLimit(2)
                            Text(item.detail).font(.caption).foregroundStyle(.secondary)
                        }.frame(maxWidth: .infinity, minHeight: 48, alignment: .leading).contentShape(Rectangle())
                    }.buttonStyle(.plain).multilineTextAlignment(.leading)
                }
            }
        }.padding(16).zettelSheet(height: 410, sized: true)
            .task(id: query) {
                choices = []
                error = nil
                do {
                    try await Task.sleep(for: .milliseconds(120))
                    let request = InlineTrigger(kind: .link, query: query, range: NSRange(location: 0, length: 0))
                    choices = try await request.matches(in: database, excluding: link.source)
                } catch { if !Task.isCancelled { self.error = error.localizedDescription } }
            }
    }
}
