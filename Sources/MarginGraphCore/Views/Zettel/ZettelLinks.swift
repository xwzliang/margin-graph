import SwiftUI
import ImageIO

struct ZettelLinkPicker: View {
    let store: ZettelWorkspaceStore
    let draft: ZettelDraft
    @State private var query = ""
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
                        Button {
                            let title = note.title.isEmpty ? String(note.body.prefix(64)) : note.title
                            let label = title.replacingOccurrences(of: "]", with: "）")
                                .split(whereSeparator: \.isNewline).joined(separator: " ")
                            draft.append(ZettelLinkSyntax.orgLink(id: note.id, label: label))
                            dismiss()
                        } label: { ZettelRow(note: note) }.buttonStyle(.plain)
                            .accessibilityLabel(note.title.isEmpty ? note.body : note.title)
                        Divider()
                    }
                }
            }
        }.padding(18).zettelSheet(height: 420)
            .task(id: query) {
                do {
                    if !query.isEmpty { try await Task.sleep(for: .milliseconds(150)) }
                    candidates = try await store.candidates(for: draft.note, query: query)
                } catch { if !Task.isCancelled { self.error = error.localizedDescription } }
            }
    }
}

struct ZettelInspector: View {
    @Bindable var store: ZettelWorkspaceStore
    let draft: ZettelDraft
    var drawer = false
    @State private var rows: [Row] = []

    private struct Row: Identifiable, Sendable {
        let id: UUID
        let title: String
        let card: Bool
    }

    var body: some View {
        VStack(spacing: 0) {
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
                            store.open(row.id)
                        } label: {
                            Label(row.title, systemImage: row.card ? "arrow.triangle.branch" : "note.text")
                                .multilineTextAlignment(.leading).lineLimit(3).padding(12)
                                .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading).contentShape(Rectangle())
                        }.buttonStyle(.plain).accessibilityLabel(row.title)
                        Divider()
                    }
                }
            }
        }
        .task(id: Request(id: draft.id, updated: draft.saved?.updatedAt, backwards: store.backwards,
                          body: draft.study == nil ? nil : draft.note.body, revision: store.graphRevision)) {
            rows = []
            do {
                let study = draft.study != nil
                if study { try await Task.sleep(for: .milliseconds(150)) }
                let result = try await store.database.zettelRead { [id = draft.id, note = draft.note, back = store.backwards] db in
                    if study && back {
                        return try db.zettelNotesLinkedToCard(cardId: id).map {
                            Row(id: $0.id, title: $0.title.isEmpty ? String($0.body.prefix(100)) : $0.title, card: false)
                        }
                    }
                    let links = try study ? ZettelLinkSyntax.links(in: note) :
                        back ? db.backlinks(forZettelId: id) : db.forwardLinks(forZettelId: id)
                    var seen = Set<UUID>()
                    return try links.compactMap { link -> Row? in
                        let target = back ? link.sourceId : link.targetId
                        guard seen.insert(target).inserted else { return nil }
                        let note = try db.getZettelNote(id: target)
                        if note == nil, let card = try db.studyGraphNodes(ids: [target.uuidString]).first {
                            return Row(id: target, title: card.label, card: true)
                        }
                        let title = note?.title ?? link.label
                        return Row(id: target, title: title.isEmpty ? String((note?.body ?? "").prefix(100)) : title, card: false)
                    }
                }
                if !Task.isCancelled { rows = result }
            } catch { if !Task.isCancelled { store.error = error.localizedDescription } }
        }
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
        var targets: [UUID: (String, String)] = [:]
        return try references.map { reference in
            try Task.checkCancellation()
            let fallback = reference.label.isEmpty ? reference.url.absoluteString : reference.label
            guard let id = reference.targetId else {
                return Self(reference: reference, title: fallback, icon: "globe")
            }
            if targets[id] == nil {
                if let note = try db.getZettelNote(id: id) {
                    targets[id] = (note.title.isEmpty ? String(note.body.prefix(120)) : note.title, note.kind.symbol)
                } else if let card = try db.studyGraphNodes(ids: [id.uuidString]).first {
                    targets[id] = (card.label, "arrow.triangle.branch")
                }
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
                    if let id = link.reference.targetId { store.open(id) }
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
                        .background(.white.opacity(0.7), in: RoundedRectangle(cornerRadius: 9))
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
                                    .background(.white).clipShape(RoundedRectangle(cornerRadius: 9))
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

private struct ZettelThumbnail: View {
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
