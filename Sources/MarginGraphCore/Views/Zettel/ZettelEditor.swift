import SwiftUI
import ImageIO

public struct QuickFleetingCapture: View {
    let store: ZettelWorkspaceStore
    @State private var text = ""
    @State private var error: String?
    @FocusState private var focused: Bool
    @Environment(\.dismiss) private var dismiss

    public init(store: ZettelWorkspaceStore) { self.store = store }

    public var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Label("Quick Fleeting Capture", systemImage: "bolt.fill").font(.headline)
                Spacer()
                Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction).appTooltip("Cancel")
                Button("Save") {
                    do { try store.capture(text); dismiss() }
                    catch { self.error = error.localizedDescription }
                }.keyboardShortcut(.return, modifiers: .command)
                    .buttonStyle(.borderedProminent).appTooltip("Save")
                    .disabled(text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }
            if let error { Text(error).foregroundStyle(.red) }
            TextEditor(text: $text).font(.body).scrollContentBackground(.hidden)
                .focused($focused).accessibilityLabel("Fleeting thought")
                .padding(8).background(.white.opacity(0.65), in: RoundedRectangle(cornerRadius: 8))
        }.padding(16).zettelSheet(height: 260)
            .interactiveDismissDisabled(!text.isEmpty)
            .onAppear { focused = true }
    }
}

struct ZettelEditor: View {
    let store: ZettelWorkspaceStore
    @Bindable var draft: ZettelDraft
    let compact: Bool
    let close: () -> Void
    let openCard: (UUID) -> Void
    let pickImage: () -> Void
    @State private var editingCitation = false
    @State private var deleting = false
    @State private var linking = false
    @State private var insertingURL = false
    @FocusState private var focus: Field?
    private enum Field { case title, body }
    private var fleeting: Bool { draft.study == nil && draft.note.kind == .fleeting }
    private var untitled: Bool { draft.study != nil && draft.note.kind == .fleeting }
    private var canSave: Bool {
        if fleeting { return !draft.note.body.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
        return validation.isValid
    }
    private var project: Bool { draft.note.kind == .project }
    private var validation: NoteAbstractValidator.ValidationResult {
        if project { return NoteAbstractValidator.validateProjectNote(title: draft.note.title, body: draft.note.body) }
        if untitled, var card = draft.study?.card {
            card.highlightText = draft.note.excerpt
            return NoteAbstractValidator.validateMindMapCardTitle(draft.note.title, hasExcerpt: card.hasExcerptContent)
        }
        return NoteAbstractValidator.validateAbstract(draft.note.title)
    }

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 0) {
                if compact {
                    ZettelTool("Note list", "chevron.left", action: close)
                    if draft.saved != nil && !draft.hasChanges { ZettelHistoryTools(store: store) }
                }
                if !compact && !fleeting { history }
                Spacer(minLength: 0)
                if compact && !fleeting {
                    ZettelTool("Links Inspector", "sidebar.right") { store.inspector.toggle() }
                }
                if draft.saved != nil {
                    ZettelTool(draft.study == nil ? "Delete Note" : "Delete Study Card", "trash") { deleting = true }
                }
                if draft.saved == nil || draft.hasChanges {
                    Button("Cancel", action: store.cancelEditing).appTooltip("Cancel")
                        .buttonStyle(.plain).padding(.horizontal, 6)
                }
                Button("Save") {
                    store.run {
                        try store.save(draft)
                        editingCitation = false
                    }
                }
                    .buttonStyle(.borderedProminent).appTooltip("Save")
                    .keyboardShortcut(.return, modifiers: .command)
                    .disabled(!canSave)
                    .padding(.horizontal, 8)
            }.frame(height: MarginNoteTheme.topToolbarHeight)
            MarginNoteTheme.separatorColor.frame(height: 1)
            if fleeting {
                HStack {
                    Button { convert(.permanent) } label: { Text("Convert to Permanent").frame(minHeight: 32) }.appTooltip("Convert to Permanent")
                    Button { convert(.literature) } label: { Text("Convert to Literature").frame(minHeight: 32) }.appTooltip("Convert to Literature")
                }.font(.system(size: 13, weight: .medium)).lineLimit(1).minimumScaleFactor(0.8)
                    .frame(minHeight: 44)
                writingArea.padding([.horizontal, .bottom], 16)
                    .task(id: draft.note.body) {
                        guard !draft.note.body.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return }
                        try? await Task.sleep(for: .milliseconds(650))
                        if !Task.isCancelled { store.flushFleeting() }
                    }
            } else {
                ScrollView {
                    VStack(alignment: .leading, spacing: 12) {
                        HStack(spacing: 0) {
                            Text(project ? "Title" : untitled ? "Abstract (optional)" : "Abstract").font(.headline)
                            if compact && (store.canGoBack || store.canGoForward) {
                                Spacer()
                                history
                            }
                        }
                        TextField(project ? "Optional title" : "One idea in your own words", text: $draft.note.title, axis: .vertical)
                            .font(.title3.weight(.medium)).textFieldStyle(.plain).focused($focus, equals: .title)
                            .accessibilityLabel(project ? "Title" : "Abstract")
                        if let error = validation.errorMessage {
                            Text(error).font(.caption).foregroundStyle(.red).padding(6)
                                .background(.red.opacity(0.07), in: RoundedRectangle(cornerRadius: 5))
                        } else if !project && !(untitled && draft.note.title.isEmpty) {
                            Text(validation.counterText).font(.caption).foregroundStyle(.secondary)
                        }
                        if !project { tags }
                        if let item = draft.study {
                            studySource(item)
                        } else {
                            if draft.note.kind == .literature { literature }
                            if let id = draft.note.sourceCardId {
                                Button("Jump to Source Card", systemImage: "arrow.up.right.square") { openCard(id) }
                                    .appTooltip("Jump to Source Card")
                            }
                        }
                        Divider()
                        HStack(spacing: 0) {
                            Text(project ? "Content" : "Detail").font(.headline)
                            Spacer()
                            ZettelTool("Insert Note Link", "link") { linking = true }
                            ZettelTool("Insert URL", "globe") { insertingURL = true }
                            ZettelTool("Insert Image", "photo", action: pickImage)
                        }
                        writingArea.frame(minHeight: 220)
                        ZettelAttachments(store: store, text: draft.note.body + "\n" + draft.note.excerpt, openCard: openCard)
                    }.padding(.horizontal, compact ? 16 : 24).padding(.vertical, 18)
                }
            }
        }
        .background(Color.white.opacity(0.6))
        .task(id: ObjectIdentifier(draft)) { await store.checkSource(for: draft) }
        .task(id: draft.id) {
            guard draft.saved == nil else { return }
            await Task.yield()
            focus = fleeting ? .body : .title
        }
        .alert(draft.study == nil ? "Delete this note?" : "Delete this Study card and its links?", isPresented: $deleting) {
            Button("Cancel", role: .cancel) {}.appTooltip("Cancel")
            Button("Delete", role: .destructive) { store.run { try store.deleteNote() } }.appTooltip("Delete")
        }
        .sheet(isPresented: $linking) { ZettelLinkPicker(store: store, draft: draft) }
        .sheet(isPresented: $insertingURL) { URLForm(draft: draft) }
    }

    @ViewBuilder private var history: some View {
        ZettelTool("Back", "arrow.left") { store.travel(back: true) }.disabled(!store.canGoBack)
        ZettelTool("Forward", "arrow.right") { store.travel(back: false) }.disabled(!store.canGoForward)
    }

    private func convert(_ kind: ZettelNoteKind) {
        store.convert(to: kind)
        focus = .title
    }

    private var writingArea: some View {
        TextEditor(text: $draft.note.body)
            .font(.system(size: 16)).lineSpacing(4).scrollContentBackground(.hidden)
            .focused($focus, equals: .body).accessibilityLabel(fleeting ? "Quick Note" : project ? "Content" : "Detail")
            .padding(8).background(.white.opacity(0.5), in: RoundedRectangle(cornerRadius: 8))
    }

    private var tags: some View {
        HStack(spacing: 4) {
            if !draft.note.tags.isEmpty {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack {
                        ForEach(draft.note.tags, id: \.self) { tag in
                            Button { draft.note.tags.removeAll { $0 == tag } } label: {
                                HStack { Text("#" + tag); Image(systemName: "xmark").font(.caption2) }.zettelBadge()
                            }.buttonStyle(.plain).appTooltip("Remove tag \(tag)")
                        }
                    }
                }
            }
            TextField("Add tag", text: $draft.newTag).textFieldStyle(.roundedBorder)
                .frame(minWidth: 80, maxWidth: 130).onSubmit(draft.addTag)
            ZettelTool("Add tag", "plus.circle", action: draft.addTag)
        }
    }

    @ViewBuilder private var excerpt: some View {
        Text("Excerpt").font(.headline)
        TextEditor(text: $draft.note.excerpt).scrollContentBackground(.hidden).frame(height: 100)
            .accessibilityLabel("Excerpt").padding(6).background(.white.opacity(0.6), in: RoundedRectangle(cornerRadius: 6))
    }

    @ViewBuilder private func studySource(_ item: FleetingExcerptItem) -> some View {
        HStack {
            if let key = draft.citation, store.onOpenReference != nil {
                Button { store.openReference(for: draft) } label: {
                    Label(key, systemImage: "book.closed").lineLimit(1).zettelBadge()
                }.buttonStyle(.plain).foregroundStyle(MarginNoteTheme.Toolbar.selection)
                    .appTooltip("Open Reference " + key)
            } else {
                Label(draft.citation ?? item.documentTitle ?? item.topicTitle, systemImage: "book.closed")
                    .lineLimit(1).zettelBadge()
            }
            if let location = draft.note.pageOrLocation {
                Text(location).lineLimit(1).zettelBadge().layoutPriority(1)
            }
        }.font(.callout)
        ViewThatFits(in: .horizontal) {
            HStack { studyActions(item) }.fixedSize()
            VStack(alignment: .leading, spacing: 4) { studyActions(item) }
        }
        excerpt
    }

    @ViewBuilder private func studyActions(_ item: FleetingExcerptItem) -> some View {
        Button("Jump to Study Card", systemImage: "arrow.up.right.square") { openCard(item.id) }
            .frame(minHeight: 44).appTooltip("Jump to Study Card")
        if untitled {
            Button("Convert to Literature", systemImage: "book.closed") { convert(.literature) }
                .frame(minHeight: 44).appTooltip("Convert to Literature")
        }
        let title = item.card.isFleetingExcerpt ? "Convert to Permanent" : "Promote to Permanent"
        Button(title, systemImage: "globe") { store.show(.promote(item.card)) }
            .frame(minHeight: 44).appTooltip(title)
    }

    private var literature: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                if let key = draft.citation, store.onOpenReference != nil, !editingCitation {
                    Button { store.openReference(for: draft) } label: {
                        Label(key, systemImage: "book.closed").lineLimit(1).zettelBadge()
                            .frame(minHeight: 44).contentShape(Rectangle())
                    }.buttonStyle(.plain).foregroundStyle(MarginNoteTheme.Toolbar.selection)
                        .appTooltip("Open Reference " + key)
                    ZettelTool("Edit citation key", "pencil") { editingCitation = true }
                } else {
                    TextField("Citation key", text: Binding(get: { draft.note.citationKey ?? "" },
                                                          set: {
                                                              editingCitation = true
                                                              draft.note.citationKey = $0.isEmpty ? nil : $0
                                                          }))
                        .textFieldStyle(.roundedBorder).onSubmit { editingCitation = false }
                    if editingCitation { ZettelTool("Done editing citation", "checkmark") { editingCitation = false } }
                }
            }
            if draft.canSyncTitle {
                Toggle("Also set MindMap card title", isOn: $draft.syncUntitledCardTitle)
            }
            TextField("Page / Location", text: Binding(get: { draft.note.pageOrLocation ?? "" },
                                                       set: { draft.note.pageOrLocation = $0.isEmpty ? nil : $0 }))
                .textFieldStyle(.roundedBorder)
            excerpt
        }
    }
}

private struct URLForm: View {
    let draft: ZettelDraft
    @State private var address = ""
    @State private var label = ""
    @Environment(\.dismiss) private var dismiss
    private var valid: Bool {
        guard let url = URL(string: address), ["http", "https"].contains(url.scheme?.lowercased()),
              url.host?.isEmpty == false else { return false }
        return !address.contains("]") && !address.contains(where: \.isWhitespace) && !label.contains("]")
    }

    var body: some View {
        VStack(spacing: 16) {
            TextField("https://example.com", text: $address)
                #if os(iOS)
                .keyboardType(.URL).textInputAutocapitalization(.never)
                #endif
            TextField("Label (optional)", text: $label)
            HStack {
                Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction).appTooltip("Cancel")
                Spacer()
                Button("Insert URL") {
                    draft.append("[[\(address)][\(label.isEmpty ? address : label)]]")
                    dismiss()
                }.keyboardShortcut(.defaultAction).appTooltip("Insert URL").disabled(!valid)
            }
        }.textFieldStyle(.roundedBorder).padding(20).zettelSheet(height: 200)
    }
}

extension ZettelWorkspaceStore {
    public func insertImage(_ url: URL) async {
        guard let draft else { return }
        do {
            let name = try await Task.detached(priority: .userInitiated) { [media] in
                let scoped = url.startAccessingSecurityScopedResource()
                defer { if scoped { url.stopAccessingSecurityScopedResource() } }
                let data = try Data(contentsOf: url)
                guard CGImageSourceCreateWithData(data as CFData, nil) != nil else {
                    throw CocoaError(.fileReadCorruptFile)
                }
                return try media.saveImportedImage(data)
            }.value
            guard !Task.isCancelled, draft === self.draft else { return }
            draft.append("[[file:media/\(name)]]")
        } catch { self.error = error.localizedDescription }
    }
}

private struct ZettelAttachments: View {
    let store: ZettelWorkspaceStore
    let text: String
    let openCard: (UUID) -> Void
    @Environment(\.openURL) private var openURL
    @State private var links: [ZettelLinkSyntax.Reference] = []
    @State private var images: [String] = []

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            ForEach(links, id: \.range.location) { link in
                Button {
                    switch DeepLinkHandler.parse(link.url) {
                    case .openCard(let id): openCard(id)
                    case .openZettel(let id): store.open(id)
                    default: openURL(link.url)
                    }
                } label: {
                    Label(link.label.isEmpty ? link.url.absoluteString : link.label,
                          systemImage: link.targetKind == nil ? "arrow.up.right.square" : "link")
                        .lineLimit(2).multilineTextAlignment(.leading)
                }.buttonStyle(.plain).foregroundStyle(MarginNoteTheme.Toolbar.selection)
                    .appTooltip("Open " + (link.label.isEmpty ? link.url.absoluteString : link.label))
            }
            ForEach(images, id: \.self) { name in
                ZettelThumbnail(media: store.media, name: name)
            }
        }
        .task(id: text) {
            try? await Task.sleep(for: .milliseconds(150))
            guard !Task.isCancelled else { return }
            let result = await Task.detached { [text] in
                let names = text.matches(of: /\bmedia\/([a-fA-F0-9]{64}\.[a-zA-Z0-9]+)[\]\)]/)
                    .map { String($0.1) }
                return (ZettelLinkSyntax.references(in: text), Array(Set(names)).sorted())
            }.value
            guard !Task.isCancelled else { return }
            (links, images) = result
        }
    }
}

private struct ZettelThumbnail: View {
    let media: MediaStorage
    let name: String
    @State private var thumbnail: CGImage?

    var body: some View {
        Group {
            if let thumbnail {
                Image(decorative: thumbnail, scale: 1).resizable().scaledToFit().frame(maxHeight: 180)
                    .clipShape(RoundedRectangle(cornerRadius: 8))
            } else { Text("Image unavailable").font(.caption).foregroundStyle(.secondary) }
        }.task(id: name) {
            let result = await Task.detached { [name, media] () -> CGImage? in
                guard let data = media.loadImage(hash: name),
                      let source = CGImageSourceCreateWithData(data as CFData, nil) else { return nil }
                return CGImageSourceCreateThumbnailAtIndex(source, 0, [
                    kCGImageSourceCreateThumbnailFromImageAlways: true,
                    kCGImageSourceCreateThumbnailWithTransform: true,
                    kCGImageSourceThumbnailMaxPixelSize: 540
                ] as CFDictionary)
            }.value
            if !Task.isCancelled { thumbnail = result }
        }
    }
}
