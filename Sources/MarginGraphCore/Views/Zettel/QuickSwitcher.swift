import SwiftUI

public enum QuickDestination: Hashable, Sendable {
    case document(Document), notebook(Topic), note(UUID), citation(String)
    case fleeting, permanent, graph, sync, libraries
}

struct QuickMatch: Identifiable, Sendable {
    let id: QuickDestination
    let title: String
    let kind: String
    let subtitle: String

    init(_ id: QuickDestination, _ title: String, _ kind: String = "Action", _ subtitle: String = "") {
        self.id = id
        self.title = title
        self.kind = kind
        self.subtitle = subtitle
    }

    static let actions = [
        QuickMatch(.fleeting, "New Fleeting Note"), QuickMatch(.permanent, "New Permanent Note"),
        QuickMatch(.graph, "Open Knowledge Graph"), QuickMatch(.sync, "Sync OpenCloud"),
        QuickMatch(.libraries, "Switch Library…")
    ]

    static func references(_ entries: [BibTeXEntry]) -> [Self] {
        var seen = Set<String>()
        return entries.compactMap { entry in
            guard !Task.isCancelled, seen.insert(entry.key).inserted else { return nil }
            let title = entry.title
            return Self(.citation(entry.key), title.isEmpty ? entry.key : title, "Reference",
                        [entry.key, entry.author, entry.year].filter { !$0.isEmpty }.joined(separator: " · "))
        }
    }

    static func search(_ query: String, database: Database, references: [Self] = []) async throws -> [Self] {
        let term = query.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if term.isEmpty { return actions }
        return try await database.zettelRead { db in
            // Stable buckets put exact titles ahead of prefixes, substrings and body matches.
            var ranked = [[Self]](repeating: [], count: 4)
            func add(_ match: Self, bodyMatch: Bool = false) throws {
                try Task.checkCancellation()
                let title = match.title.lowercased()
                let rank: Int
                if title == term { rank = 0 }
                else if title.hasPrefix(term) { rank = 1 }
                else if title.contains(term) { rank = 2 }
                else if bodyMatch || match.subtitle.lowercased().contains(term) { rank = 3 }
                else { return }
                if ranked[rank].count < 40 { ranked[rank].append(match) }
            }
            for action in actions { try add(action) }
            for book in try db.allDocuments() {
                try add(Self(.document(book), book.title, "Document", book.documentType.uppercased()))
            }
            for topic in try db.allTopics() where !topic.isBackup { try add(Self(.notebook(topic), topic.title, "Study")) }
            let items = try db.notesPage(.zettels, offset: 0, limit: 100, query: term).items
            let previews = try db.rowPreviews(items)
            for item in items {
                let preview = previews[item.id] ?? ZettelRowPreview(item)
                try add(Self(.note(item.note.id), preview.title, item.note.kind.rawValue.capitalized,
                             preview.detail), bodyMatch: true)
            }
            for entry in references { try add(entry) }
            return Array(ranked.joined().prefix(40))
        }
    }
}

extension ZettelWorkspaceStore {
    public func quickOpen(_ destination: QuickDestination) {
        showingGraph = destination == .graph
        switch destination {
        case .note(let id): open(id)
        case .permanent, .fleeting:
            presentNew(destination == .fleeting ? .fleeting : .permanent)
        default: break
        }
    }
}

public extension View {
    func quickSwitcher(_ presented: Binding<Bool>, database: Database?,
                       references: @escaping @MainActor () async -> [BibTeXEntry],
                       perform: @escaping (QuickDestination) -> Void) -> some View {
        disabled(presented.wrappedValue)
            .accessibilityHidden(presented.wrappedValue)
            .overlay {
                if presented.wrappedValue, let database {
                    QuickSwitcher(database: database, presented: presented, references: references, perform: perform)
                        .id(ObjectIdentifier(database))
                }
            }
            .onChange(of: database.map(ObjectIdentifier.init)) { presented.wrappedValue = false }
    }
}

private struct QuickSwitcher: View {
    let database: Database
    @Binding var presented: Bool
    let references: @MainActor () async -> [BibTeXEntry]
    let perform: (QuickDestination) -> Void
    @Environment(\.marginCloud) private var cloud
    @Environment(\.dynamicTypeSize) private var textSize
    @FocusState private var focused: Bool
    @State private var query = ""
    @State private var loadedQuery = ""
    @State private var matches = QuickMatch.actions
    @State private var citations: [QuickMatch] = []
    @State private var selected = 0
    @State private var error: String?

    private func choose(_ match: QuickMatch) {
        guard loadedQuery == query else { return }
        presented = false
        if match.id == .sync {
            cloud?.show()
            Task { await cloud?.run() }
        } else { perform(match.id) }
    }

    private func move(_ delta: Int) -> KeyPress.Result {
        guard !matches.isEmpty else { return .handled }
        selected = (selected + delta + matches.count) % matches.count
        return .handled
    }

    var body: some View {
        GeometryReader { geometry in
            ZStack {
                Color.black.opacity(0.23).ignoresSafeArea().onTapGesture { presented = false }
                VStack(spacing: 0) {
                    HStack {
                        Image(systemName: "magnifyingglass").foregroundStyle(MarginNoteTheme.Notes.teal)
                        TextField("Search library and actions", text: $query)
                            .textFieldStyle(.plain).font(.title3).focused($focused)
                            .onSubmit { if matches.indices.contains(selected) { choose(matches[selected]) } }
                            .onKeyPress(.upArrow) { move(-1) }
                            .onKeyPress(.downArrow) { move(1) }
                        Button { presented = false } label: {
                            Image(systemName: "xmark.circle.fill").foregroundStyle(.secondary)
                                .frame(width: 44, height: 44).contentShape(Rectangle())
                        }.buttonStyle(.plain).appTooltip("Close Quick Switcher", shortcut: "Esc").keyboardShortcut(.cancelAction)
                    }.padding(.leading, 16).padding(.trailing, 4).padding(.vertical, 5)
                    Divider()
                    results
                }
                .frame(width: min(590, max(1, geometry.size.width - 24)),
                       height: min(425, max(1, geometry.size.height - 28)))
                .background(MarginNoteTheme.Notes.paper)
                .clipShape(RoundedRectangle(cornerRadius: 15)).shadow(color: .black.opacity(0.2), radius: 12)
                .accessibilityAddTraits(.isModal)
                .accessibilityAction(.escape) { presented = false }
            }.frame(width: geometry.size.width, height: geometry.size.height)
        }
        .onAppear { focused = true }
        .task {
            let entries = await references()
            guard !Task.isCancelled else { return }
            let work = Task.detached { QuickMatch.references(entries) }
            citations = await withTaskCancellationHandler { await work.value } onCancel: { work.cancel() }
        }
        .task(id: Search(query: query, count: citations.count)) {
            do {
                let found = try await QuickMatch.search(query, database: database, references: citations)
                try Task.checkCancellation()
                matches = found
                loadedQuery = query
                selected = 0
                error = nil
            } catch {
                if !Task.isCancelled { self.error = error.localizedDescription; matches = [] }
            }
        }
    }

    private struct Search: Equatable { let query: String; let count: Int }

    private var results: some View {
        let stacked = textSize.isAccessibilitySize
        let layout = stacked ? AnyLayout(VStackLayout(alignment: .leading, spacing: 4)) : AnyLayout(HStackLayout())
        return ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(spacing: 2) {
                    if matches.isEmpty {
                        Text(error ?? "No matches").foregroundStyle(.secondary).padding()
                    }
                    ForEach(matches.indices, id: \.self) { index in
                        let match = matches[index]
                        Button { choose(match) } label: {
                            layout {
                                VStack(alignment: .leading, spacing: 3) {
                                    Text(match.title).font(.body.weight(.medium)).lineLimit(stacked ? 2 : 1)
                                    if !match.subtitle.isEmpty {
                                        Text(match.subtitle).font(.callout).lineLimit(1)
                                            .foregroundStyle(MarginNoteTheme.Notes.muted)
                                    }
                                }
                                if !stacked { Spacer(minLength: 4) }
                                Text(match.kind).font(.caption.weight(.medium))
                                    .foregroundStyle(MarginNoteTheme.Notes.teal)
                                    .padding(.horizontal, 8).padding(.vertical, 3)
                                    .background(MarginNoteTheme.Notes.teal.opacity(0.1), in: Capsule())
                            }
                            .multilineTextAlignment(.leading).frame(maxWidth: .infinity, alignment: .leading)
                            .padding(.horizontal, 12).padding(.vertical, 6).frame(minHeight: 44)
                            .background(MarginNoteTheme.Notes.teal.opacity(selected == index ? 0.15 : 0),
                                        in: RoundedRectangle(cornerRadius: 8))
                            .contentShape(Rectangle())
                        }.buttonStyle(.plain)
                            .accessibilityLabel(match.title + ", " + match.kind)
                            .accessibilityValue(match.subtitle)
                            .accessibilityAddTraits(selected == index ? .isSelected : [])
                    }
                }.padding(7)
            }
            .onChange(of: selected) { proxy.scrollTo(selected) }
            .onChange(of: loadedQuery) { proxy.scrollTo(0, anchor: .top) }
        }
    }
}
