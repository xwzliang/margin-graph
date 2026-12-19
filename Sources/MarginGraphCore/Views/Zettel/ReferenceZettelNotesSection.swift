import SwiftUI

// Route through the owning window so a sheet or a second reader cannot switch a different library.
public struct ZettelNavigation: Sendable {
    public let database: Database
    public let open: @MainActor @Sendable (ZettelDestination) -> Void

    public init(database: Database, open: @escaping @MainActor @Sendable (ZettelDestination) -> Void) {
        self.database = database
        self.open = open
    }
}

public extension EnvironmentValues {
    @Entry var zettelSourceDocument: Document? = nil
    @Entry var zettelNavigation: ZettelNavigation? = nil
}

public struct ReferenceZettelNotesSection: View {
    let entry: BibTeXEntry
    let document: Document?
    @Environment(\.zettelNavigation) private var navigation

    public init(entry: BibTeXEntry, document: Document?) {
        self.entry = entry
        self.document = document
    }

    public var body: some View {
        if let navigation {
            Divider()
            RelatedZettelNotes(navigation: navigation, source: .citation(entry.key)) { count in
                ViewThatFits(in: .horizontal) {
                    HStack { header(count) }.fixedSize()
                    VStack(alignment: .leading) { header(count) }
                }
            }
        }
    }

    @ViewBuilder private func header(_ count: Int) -> some View {
        Text("Literature Notes (\(count))").font(.headline)
        Button("New Literature Note", systemImage: "plus") { navigation?.open(.reference(entry, document)) }
            #if os(iOS)
            .buttonStyle(ShelfButtonStyle())
            #endif
    }
}

struct RelatedZettelNotes<Header: View>: View {
    enum Source: Hashable, Sendable {
        case citation(String)
        case card(UUID)
    }
    let navigation: ZettelNavigation
    let source: Source
    @ViewBuilder let header: (Int) -> Header
    @State private var notes: [ZettelNote] = []
    @State private var failure: String?
    @State private var loading = true

    private struct Request: Equatable {
        let source: Source
        let library: ObjectIdentifier
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            header(notes.count)
            if loading { ProgressView().controlSize(.small) }
            if let failure { Text(failure).foregroundStyle(.secondary).font(.caption) }
            ForEach(notes) { note in
                let title = ZettelRowPreview.prose(note.title.isEmpty ? note.body : note.title)
                Button { navigation.open(.existing(note)) } label: {
                    VStack(alignment: .leading, spacing: 4) {
                        Text(title)
                            .font(.body.weight(.medium)).lineLimit(3).multilineTextAlignment(.leading)
                        HStack {
                            if case .card = source { Text(note.kind.rawValue.capitalized).zettelBadge() }
                            if let location = note.pageOrLocation, !location.isEmpty {
                                Text(location).lineLimit(1).zettelBadge()
                            }
                            Text(note.updatedAt, style: .date).foregroundStyle(.secondary)
                        }.font(.caption)
                        if !note.tags.isEmpty {
                            Text(note.tags.map { "#" + $0 }.joined(separator: "  ")).font(.caption)
                                .foregroundStyle(.secondary).lineLimit(2)
                        }
                    }.frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
                        .padding(.horizontal, 12).padding(.vertical, 8)
                        .background(MarginNoteTheme.Notes.teal.opacity(0.07), in: RoundedRectangle(cornerRadius: 8))
                        .contentShape(Rectangle())
                }.buttonStyle(.plain)
                    .accessibilityLabel(title)
                    .accessibilityIdentifier("relatedZettel." + note.id.uuidString)
            }
        }
        .task(id: Request(source: source, library: ObjectIdentifier(navigation.database))) {
            loading = true
            failure = nil
            notes = []
            do {
                let result = try await navigation.database.zettelRead { [source] db in
                    switch source {
                    case .citation(let key): try db.zettelNotes(citationKey: key).filter { $0.kind == .literature }
                    case .card(let id): try db.zettelNotesLinkedToCard(cardId: id).filter { $0.kind != .fleeting }
                    }
                }
                if !Task.isCancelled { notes = result }
            } catch { if !Task.isCancelled { failure = error.localizedDescription } }
            if !Task.isCancelled { loading = false }
        }
    }
}
