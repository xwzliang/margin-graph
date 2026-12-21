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
            RelatedZettelNotes(navigation: navigation, source: .citation(
                entry.key, book: document?.md5, epub: document?.documentType == "epub"
            )) { count in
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
        case citation(String, book: String?, epub: Bool)
        case card(UUID)
    }
    let navigation: ZettelNavigation
    let source: Source
    @ViewBuilder let header: (Int) -> Header
    @State private var literature = ReferenceLiterature()
    @State private var failure: String?
    @State private var loading = true

    private struct Request: Equatable {
        let source: Source
        let library: ObjectIdentifier
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            header(literature.count)
            if loading { ProgressView().controlSize(.small) }
            if let failure { Text(failure).foregroundStyle(.secondary).font(.caption) }
            if !literature.cards.isEmpty {
                LazyVStack(alignment: .leading, spacing: 6) {
                    ForEach(literature.cards) { card in
                        row(card.title, location: card.location, updated: card.updated, tags: card.tags,
                            identifier: "referenceCard." + card.id.uuidString, destination: .studyCard(card.id))
                    }
                }
                if !literature.notes.isEmpty {
                    Text("Citation Notes (\(literature.notes.count))").font(.headline).padding(.top, 6)
                }
            }
            ForEach(literature.notes) { note in
                let title = ReferenceLiterature.title(note.title, excerpt: note.excerpt, body: note.body)
                row(title ?? note.pageOrLocation ?? "Note", location: note.pageOrLocation, updated: note.updatedAt,
                    tags: note.tags, identifier: "relatedZettel." + note.id.uuidString, destination: .existing(note))
            }
        }
        .task(id: Request(source: source, library: ObjectIdentifier(navigation.database))) {
            loading = true
            failure = nil
            literature = ReferenceLiterature()
            do {
                let result = try await navigation.database.zettelRead { [source] db in
                    switch source {
                    case .citation(let key, let book, let epub):
                        try db.referenceLiterature(key: key, book: book, epub: epub)
                    case .card(let id):
                        ReferenceLiterature(notes: try db.zettelNotesLinkedToCard(cardId: id))
                    }
                }
                if !Task.isCancelled { literature = result }
            } catch { if !Task.isCancelled { failure = error.localizedDescription } }
            if !Task.isCancelled { loading = false }
        }
    }

    private func row(_ title: String, location: String?, updated: Date, tags: [String],
                     identifier: String, destination: ZettelDestination) -> some View {
        Button { navigation.open(destination) } label: {
            VStack(alignment: .leading, spacing: 4) {
                Text(title)
                    .font(.body.weight(.medium)).lineLimit(3).multilineTextAlignment(.leading)
                HStack {
                    if case .card = source, case .existing(let note) = destination {
                        Text(note.kind.rawValue.capitalized).zettelBadge()
                    }
                    if let location, !location.isEmpty {
                        Text(location).lineLimit(1).zettelBadge()
                    }
                    Text(updated, style: .date).foregroundStyle(.secondary)
                }.font(.caption)
                if !tags.isEmpty {
                    Text(tags.map { "#" + $0 }.joined(separator: "  ")).font(.caption)
                        .foregroundStyle(.secondary).lineLimit(2)
                }
            }.frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
                .padding(.horizontal, 12).padding(.vertical, 8)
                .background(MarginNoteTheme.Notes.teal.opacity(0.07), in: RoundedRectangle(cornerRadius: 8))
                .contentShape(Rectangle())
        }.buttonStyle(.plain)
            .accessibilityLabel(title)
            .accessibilityIdentifier(identifier)
    }
}
