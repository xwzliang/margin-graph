import SwiftUI
import ImageIO

struct ZettelLinkPicker: View {
    let database: Database
    let owner: ZettelNote
    let select: (ZettelNote) -> Void
    @State private var query = ""
    @State private var previews: [String: ZettelRowPreview] = [:]
    @State private var candidates: [ZettelNote] = []
    @State private var error: String?
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        VStack(spacing: 10) {
            HStack {
                Text("Insert Note Link").font(.headline)
                Spacer()
                Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction)
            }
            TextField("Search notes · regex", text: $query).textFieldStyle(.roundedBorder)
            if let error { Text(error).foregroundStyle(.red) }
            ScrollView {
                LazyVStack(spacing: 0) {
                    if candidates.isEmpty { Text("No matching notes").foregroundStyle(.secondary).padding() }
                    ForEach(candidates) { note in
                        let preview = previews[ZettelListItem.note(note).id] ?? ZettelRowPreview(.note(note))
                        Button {
                            select(note)
                            dismiss()
                        } label: { ZettelRow(note: note, preview: preview) }.buttonStyle(.plain)
                            .accessibilityLabel(preview.title).accessibilityValue(preview.detail)
                        Divider()
                    }
                }
            }
        }.padding(18).zettelSheet(height: 420)
            .task(id: query) {
                do {
                    if !query.isEmpty { try await Task.sleep(for: .milliseconds(150)) }
                    error = nil
                    let (notes, rows) = try await database.zettelRead { [owner, query] db in
                        let notes = try db.filteredCandidates(for: owner, query: query)
                        return (notes, try db.rowPreviews(notes.map(ZettelListItem.note)))
                    }
                    guard !Task.isCancelled else { return }
                    previews = rows
                    candidates = notes
                } catch { if !Task.isCancelled { self.error = error.localizedDescription } }
            }
    }
}

struct ZettelInspector: View {
    @Bindable var store: ZettelWorkspaceStore
    let draft: ZettelDraft
    var drawer = false
    @State private var rows: [ZettelConnection] = []
    @State private var mentions: [UnlinkedMention] = []

    var body: some View {
        VStack(spacing: 0) {
            if draft.saved?.canReview == true || draft.study != nil {
                Button { store.focusInGraph(draft.id) } label: {
                    Label("Focus in Graph", systemImage: "point.3.connected.trianglepath.dotted")
                        .font(.callout.weight(.medium)).frame(maxWidth: .infinity, minHeight: 44)
                        .contentShape(Rectangle())
                }.buttonStyle(.plain).foregroundStyle(MarginNoteTheme.Notes.teal)
            }
            Picker("Links", selection: $store.backwards) {
                Text("Forward Links").tag(false)
                Text("Backlinks").tag(true)
            }.labelsHidden().pickerStyle(.segmented).padding(.horizontal, 10).frame(height: 44)
            Divider()
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 0) {
                    if rows.isEmpty {
                        Text(store.backwards ? "No backlinks" : "No forward links")
                            .foregroundStyle(.secondary).padding()
                    }
                    ForEach(rows) { row in
                        Button {
                            if drawer { store.inspector = false }
                            store.follow(row.id)
                        } label: {
                            VStack(alignment: .leading, spacing: 5) {
                                Label(row.title, systemImage: row.icon)
                                    .font(.system(size: 14, weight: .medium)).lineLimit(2)
                                    .foregroundStyle(MarginNoteTheme.Notes.ink)
                                if let source = row.source {
                                    Text(source).lineLimit(1).font(.caption)
                                        .foregroundStyle(MarginNoteTheme.Notes.teal).zettelBadge()
                                }
                                if !row.snippet.isEmpty {
                                    Text(row.snippet).font(.system(size: 13)).lineSpacing(2)
                                        .lineLimit(2).foregroundStyle(MarginNoteTheme.Notes.muted)
                                }
                            }
                            .multilineTextAlignment(.leading).padding(12)
                            .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
                            .contentShape(Rectangle())
                        }.buttonStyle(.plain)
                            .accessibilityLabel([row.title, row.source, row.snippet].compactMap { $0 }.joined(separator: ", "))
                            .accessibilityIdentifier("noteConnection." + row.id.uuidString)
                        Divider()
                    }
                    if !mentions.isEmpty {
                        Text("Unlinked Mentions").notesEyebrow().padding(12)
                        ForEach(mentions, id: \.rowID) { mention in
                            VStack(alignment: .leading, spacing: 5) {
                                Label(mention.title, systemImage: mention.study ? "arrow.triangle.branch" : "note.text")
                                    .font(.system(size: 14, weight: .medium)).lineLimit(2)
                                Text(verbatim: mention.snippet).font(.system(size: 13)).lineSpacing(2)
                                    .lineLimit(4).foregroundStyle(MarginNoteTheme.Notes.muted)
                                Button { store.linkMention(mention) } label: {
                                    Label("Link", systemImage: "link").font(.callout.weight(.medium))
                                        .frame(minHeight: 44).contentShape(Rectangle())
                                }.buttonStyle(.plain).foregroundStyle(MarginNoteTheme.Notes.teal)
                                    .accessibilityLabel("Link " + mention.title)
                            }.padding(.horizontal, 12).padding(.top, 8)
                            Divider()
                        }
                    }
                }
            }
        }
        .task(id: MentionRequest(id: draft.id, updated: draft.saved?.updatedAt, revision: store.graphRevision)) {
            mentions = []
            guard draft.study == nil, let saved = draft.saved, saved.canReview else { return }
            do {
                let result = try await store.database.zettelRead { try $0.unlinkedMentions(of: saved) }
                if !Task.isCancelled { mentions = result }
            } catch { if !Task.isCancelled { store.error = error.localizedDescription } }
        }
        .task(id: Request(id: draft.id, updated: draft.saved?.updatedAt, backwards: store.backwards,
                          body: draft.study == nil ? nil : draft.note.body, revision: store.graphRevision)) {
            rows = []
            do {
                let study = draft.study != nil
                if study { try await Task.sleep(for: .milliseconds(150)) }
                let result = try await store.database.zettelRead { [note = draft.note, back = store.backwards] db in
                    try db.zettelConnections(for: note, study: study, backwards: back)
                }
                if !Task.isCancelled { rows = result }
            } catch { if !Task.isCancelled { store.error = error.localizedDescription } }
        }
    }

    private struct MentionRequest: Equatable {
        let id: UUID
        let updated: Date?
        let revision: Int
    }

    private struct Request: Equatable {
        let id: UUID
        let updated: Date?
        let backwards: Bool
        let body: String?
        let revision: Int
    }
}

struct ZettelLinkPreview: Identifiable, Sendable {
    let reference: ZettelLinkSyntax.Reference
    var id: Int { reference.range.location }
    let title: String
    let icon: String

    static func resolve(_ references: [ZettelLinkSyntax.Reference], in db: Database) throws -> [Self] {
        let targets = try db.linkLabels(Set(references.compactMap(\.targetId))) { title, body in
            title.isEmpty ? String(body.prefix(120)) : title
        }
        return try references.map { reference in
            try Task.checkCancellation()
            let fallback = reference.label.isEmpty ? reference.url.absoluteString : reference.label
            guard let id = reference.targetId else {
                return Self(reference: reference, title: fallback, icon: "globe")
            }
            let target = targets[id]
            return Self(reference: reference, title: target?.0 ?? fallback, icon: target?.1 ?? "link")
        }
    }
}

struct ZettelAttachments: View {
    let store: ZettelWorkspaceStore
    let text: String
    @Environment(\.openURL) private var openURL
    @State private var links: [ZettelLinkPreview] = []
    @State private var images: [String] = []
    @State private var preview: Attachment?

    private struct Attachment: Identifiable { let id: String }
    private struct Request: Equatable { let text: String; let revision: Int }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            ForEach(links) { link in
                Button {
                    if let id = link.reference.targetId { store.follow(id) }
                    else { openURL(link.reference.url) }
                } label: {
                    HStack(spacing: 10) {
                        Image(systemName: link.icon).frame(width: 22)
                        VStack(alignment: .leading, spacing: 3) {
                            Text(link.title).font(.system(size: 14, weight: .medium)).lineLimit(2)
                                .multilineTextAlignment(.leading)
                            if link.reference.targetId == nil, let host = link.reference.url.host {
                                Text(host).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                            }
                        }
                        Spacer(minLength: 4)
                        Image(systemName: link.reference.targetId == nil ? "arrow.up.right" : "chevron.right")
                            .font(.caption)
                    }.padding(.horizontal, 12).padding(.vertical, 8).frame(minHeight: 44)
                        .background(MarginNoteTheme.raised.opacity(0.7), in: RoundedRectangle(cornerRadius: 9))
                        .overlay(RoundedRectangle(cornerRadius: 9).strokeBorder(MarginNoteTheme.separatorColor))
                        .contentShape(Rectangle())
                }.buttonStyle(.plain).foregroundStyle(MarginNoteTheme.Notes.teal)
                    .accessibilityLabel(link.title)
                    .accessibilityHint(link.reference.targetId == nil ? link.reference.url.host ?? "" : "")
            }
            if !images.isEmpty {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 8) {
                        ForEach(images, id: \.self) { name in
                            Button { preview = Attachment(id: name) } label: {
                                ZettelThumbnail(media: store.media, name: name, pixels: 540)
                                    .frame(width: 144, height: 108)
                                    .background(MarginNoteTheme.raised).clipShape(RoundedRectangle(cornerRadius: 9))
                                    .overlay(RoundedRectangle(cornerRadius: 9).strokeBorder(MarginNoteTheme.separatorColor))
                            }.buttonStyle(.plain).appTooltip("Preview Image")
                        }
                    }
                }
            }
        }
        .sheet(item: $preview) { item in
            VStack {
                Button("Done") { preview = nil }.keyboardShortcut(.cancelAction)
                    .frame(maxWidth: .infinity, minHeight: 44, alignment: .trailing)
                ZettelThumbnail(media: store.media, name: item.id, pixels: 2400)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            }.padding().background(MarginNoteTheme.Notes.paper)
            #if os(macOS)
            .frame(width: 660, height: 520)
            #endif
        }
        .task(id: Request(text: text, revision: store.graphRevision)) {
            do {
                try await Task.sleep(for: .milliseconds(150))
                let (references, names) = await Task.detached { [text] in
                    let names = text.matches(of: /\bmedia\/([a-fA-F0-9]{64}\.[a-zA-Z0-9]+)[\]\)]/)
                        .map { String($0.1) }
                    return (ZettelLinkSyntax.references(in: text), Array(Set(names)).sorted())
                }.value
                try Task.checkCancellation()
                images = names
                links = references.isEmpty ? [] : try await store.database.zettelRead {
                    try ZettelLinkPreview.resolve(references, in: $0)
                }
            } catch {
                if !Task.isCancelled { store.error = error.localizedDescription }
            }
        }
    }
}

struct ZettelThumbnail: View {
    let media: MediaStorage
    let name: String
    let pixels: Int
    @State private var thumbnail: CGImage?
    @State private var failed = false

    var body: some View {
        Group {
            if let thumbnail {
                Image(decorative: thumbnail, scale: 1).resizable().scaledToFit()
            } else if failed { Text("Image unavailable").font(.caption).foregroundStyle(.secondary) }
            else { ProgressView() }
        }.task(id: name) {
            let result = await Task.detached { [name, media, pixels] () -> CGImage? in
                guard let data = media.loadImage(hash: name),
                      let source = CGImageSourceCreateWithData(data as CFData, nil) else { return nil }
                return CGImageSourceCreateThumbnailAtIndex(source, 0, [
                    kCGImageSourceCreateThumbnailFromImageAlways: true,
                    kCGImageSourceCreateThumbnailWithTransform: true,
                    kCGImageSourceThumbnailMaxPixelSize: pixels
                ] as CFDictionary)
            }.value
            if !Task.isCancelled { thumbnail = result; failed = result == nil }
        }
    }
}

// Only mounted inside an editor. Map layout and selection never fetch notes.
struct StudyZettelLinks: View {
    let card: NoteCard
    var add: ((ZettelNote) -> Void)?
    let open: (ZettelNote) -> Void
    @Environment(\.zettelNavigation) private var navigation
    @State private var picking = false
    @State private var notes: [ZettelNote] = []
    @State private var failure: String?

    private struct Request: Equatable {
        let library: ObjectIdentifier
        let notes: String
        let excerpt: String
    }

    var body: some View {
        if let navigation {
            VStack(alignment: .leading, spacing: 4) {
                if let add {
                    Button("Link to Zettel Note", systemImage: "link.badge.plus") { picking = true }
                        .buttonStyle(.borderless).foregroundStyle(MarginNoteTheme.Notes.teal).frame(minHeight: 44)
                        .sheet(isPresented: $picking) {
                            ZettelLinkPicker(database: navigation.database,
                                             owner: ZettelNote(id: card.id, kind: .literature), select: add)
                        }
                }
                if let failure { Text(failure).font(.caption).foregroundStyle(.secondary) }
                ForEach(notes) { note in
                    Button { open(note) } label: {
                        Label(note.title.isEmpty ? "Untitled" : note.title, systemImage: note.kind.symbol)
                            .lineLimit(2).multilineTextAlignment(.leading)
                            .font(.system(size: 13, weight: .medium))
                            .padding(.horizontal, 12).padding(.vertical, 7)
                            .background(MarginNoteTheme.Notes.teal.opacity(0.1), in: RoundedRectangle(cornerRadius: 12))
                            .frame(minHeight: 44).contentShape(Rectangle())
                    }.buttonStyle(.plain).foregroundStyle(MarginNoteTheme.Notes.teal)
                        .accessibilityIdentifier("studyZettel." + note.id.uuidString)
                }
            }
            .task(id: Request(library: ObjectIdentifier(navigation.database), notes: card.notesText, excerpt: card.highlightText)) {
                notes = []
                failure = nil
                do {
                    notes = try await navigation.database.zettelRead { [card] in
                        try ZettelStudyBridge.linkedNotes(in: card, database: $0)
                    }
                } catch { if !Task.isCancelled { failure = error.localizedDescription } }
            }
        }
    }
}
