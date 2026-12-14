import SwiftUI

public enum ReferenceLayout {
    public static let listFraction: CGFloat = 0.48

    @MainActor public static var selectionPrompt: some View {
        ContentUnavailableView("Select a reference", systemImage: "doc.text",
            description: Text("View its BibTeX entry, PDF, mind map, and Org-roam literature note."))
    }
}

extension BibTeXEntry {
    public func matchesReferenceSearch(_ search: String) -> Bool {
        let query = search.trimmingCharacters(in: .whitespacesAndNewlines)
        return query.isEmpty || [title, author, year, type, key, fields["isbn"] ?? ""]
            .contains { $0.localizedCaseInsensitiveContains(query) }
    }
}

public struct ReferenceTabLabel: View {
    let name: String
    let selected: Bool

    public init(name: String, selected: Bool) {
        self.name = name
        self.selected = selected
    }

    #if os(iOS)
    private let accent = Color(uiColor: .systemBlue)
    #else
    private let accent = Color.accentColor
    #endif

    public var body: some View {
        Text(name)
            .foregroundStyle(selected ? accent : Color.primary)
            .padding(.horizontal, 9)
            .padding(.vertical, 4)
            .background(selected ? accent.opacity(0.13) : Color.secondary.opacity(0.10),
                        in: RoundedRectangle(cornerRadius: 5))
    }
}

public struct ReferenceRow: View {
    let entry: BibTeXEntry
    let selected: Bool

    public init(entry: BibTeXEntry, selected: Bool = false) {
        self.entry = entry
        self.selected = selected
    }

    #if os(iOS)
    private let titleFont = Font.footnote
    private let metadataFont = Font.caption2
    #else
    private let titleFont = Font.body
    private let metadataFont = Font.caption
    #endif

    public var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(entry.title.isEmpty ? entry.key : entry.title)
                .font(titleFont.weight(.medium)).lineLimit(2)
            Text([entry.author, entry.year, entry.key].filter { !$0.isEmpty }.joined(separator: " · "))
                .font(metadataFont).foregroundStyle(selected ? Color.white.opacity(0.9) : .secondary).lineLimit(1)
        }
        .padding(.vertical, 4)
    }
}

public struct ReferenceNotebookPicker: View {
    let topics: [Topic]
    let cardCounts: [UUID: Int]
    let canReset: Bool
    let save: (Topic?) throws -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var selectedID: UUID?
    @State private var search = ""
    @State private var errorMessage: String?

    public init(topics: [Topic], cardCounts: [UUID: Int], selectedID: UUID?, canReset: Bool,
         save: @escaping (Topic?) throws -> Void) {
        self.topics = topics
        self.cardCounts = cardCounts
        self.canReset = canReset
        self.save = save
        _selectedID = State(initialValue: selectedID)
    }

    private var matchingTopics: [Topic] {
        let query = search.trimmingCharacters(in: .whitespacesAndNewlines)
        return topics.filter { query.isEmpty || $0.title.localizedCaseInsensitiveContains(query) }
            .sorted { lhs, rhs in
                let titleOrder = lhs.title.localizedStandardCompare(rhs.title)
                if titleOrder != .orderedSame { return titleOrder == .orderedAscending }
                return lhs.createdAt < rhs.createdAt
            }
    }

    public var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Link Study Notebook").font(.headline)
            TextField("Search notebooks", text: $search)
            #if os(iOS)
                .textFieldStyle(.roundedBorder)
            #endif
            List(selection: $selectedID) {
                ForEach(matchingTopics) { topic in
                    VStack(alignment: .leading, spacing: 3) {
                        Text(topic.title)
                        Text("Cards: \(cardCounts[topic.id, default: 0]) · Created \(topic.createdAt.formatted(date: .abbreviated, time: .omitted))")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    .padding(.vertical, 3)
                    #if os(iOS)
                    .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
                    .contentShape(Rectangle())
                    #endif
                    .tag(topic.id)
                    .accessibilityIdentifier("link-notebook-" + topic.title)
                }
            }
            if let errorMessage {
                Text(errorMessage).font(.callout).foregroundStyle(.secondary)
            }
            ViewThatFits(in: .horizontal) {
                HStack { resetButton; Spacer(); confirmation }
                VStack(alignment: .leading) {
                    resetButton
                    HStack { Spacer(); confirmation }
                }
            }
        }
        .padding(20)
        #if os(macOS)
        .frame(width: 480, height: 420)
        #else
        .buttonStyle(.bordered)
        .controlSize(.large)
        #endif
    }

    @ViewBuilder private var resetButton: some View {
        if canReset { Button("Use Automatic Match") { finish(nil) } }
    }

    @ViewBuilder private var confirmation: some View {
        Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction)
        Button("Save Link") {
            if let topic = topics.first(where: { $0.id == selectedID }) { finish(topic) }
        }
        .keyboardShortcut(.defaultAction)
        .disabled(selectedID == nil)
    }

    private func finish(_ topic: Topic?) {
        do { try save(topic) }
        catch { errorMessage = error.localizedDescription }
    }
}

public struct LiteratureNoteChoice: View {
    let entry: BibTeXEntry
    let cancel: () -> Void
    let choose: (OrgExporter.ReferenceKind) -> Void

    public init(entry: BibTeXEntry, cancel: @escaping () -> Void,
                choose: @escaping (OrgExporter.ReferenceKind) -> Void) {
        self.entry = entry
        self.cancel = cancel
        self.choose = choose
    }

    public var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("Open Literature Note").font(.headline)
            Text(entry.title.isEmpty ? entry.key : entry.title)
                .foregroundStyle(.secondary).lineLimit(2)
            ViewThatFits(in: .horizontal) {
                HStack {
                    cancelButton
                    Spacer()
                    choices
                }
                VStack(alignment: .leading) {
                    cancelButton
                    choices
                }
            }
        }
        .padding(20)
        #if os(macOS)
        .frame(minWidth: 420)
        #else
        .buttonStyle(.bordered)
        .controlSize(.large)
        #endif
    }

    private var cancelButton: some View {
        Button("Cancel", action: cancel).keyboardShortcut(.cancelAction)
    }

    @ViewBuilder private var choices: some View {
        Button("Book / PDF Note") { choose(.book) }
        Button("Video Note") { choose(.video) }
    }
}
