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
                Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction)
                Button("Save") {
                    do { try store.capture(text); dismiss() }
                    catch { self.error = error.localizedDescription }
                }.keyboardShortcut(.return, modifiers: .command)
                    .buttonStyle(.borderedProminent).appTooltip("Save", shortcut: "⌘↩")
                    .disabled(text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }
            if let error { Text(error).foregroundStyle(.red) }
            TextEditor(text: $text).font(.body).scrollContentBackground(.hidden)
                .focused($focused).accessibilityLabel("Fleeting thought")
                .padding(8).background(MarginNoteTheme.raised.opacity(0.65), in: RoundedRectangle(cornerRadius: 8))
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
    @State private var completion = InlineCompletion()
    @State private var enrolled: Bool?
    @State private var scanning = false
    @State private var editingCitation = false
    @State private var deleting = false
    @State private var linking = false
    @State private var insertingURL = false
    @FocusState private var focus: Field?
    private enum Field { case title, body, citation, location, excerpt }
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
        return NoteAbstractValidator.validateMindMapCardTitle(draft.note.title, hasExcerpt: false,
                                                               original: draft.study?.card)
    }

    @State private var menuHeight: CGFloat = 0
    @Binding var menu: NotesMenu?
    @ScaledMetric(relativeTo: .body) private var proseSize: CGFloat = 15.5
    let filterTag: (String) -> Void
    @State private var attemptedSave = false
    @State private var editedTitle = false
    private var pendingSave: Bool {
        draft.saved == nil || draft.hasChanges || (draft.canSyncTitle && draft.syncUntitledCardTitle)
    }

    var body: some View {
        VStack(spacing: 0) {
            toolbar
            MarginNoteTheme.separatorColor.frame(height: 1)
            ScrollView {
                VStack(alignment: .leading, spacing: 18) {
                    if untitled {
                        quote
                        Label("Write an abstract to turn this highlight into a Literature note", systemImage: "pencil.line")
                            .font(.callout).foregroundStyle(MarginNoteTheme.Notes.teal)
                    }
                    if !fleeting { abstract }
                    if draft.note.kind == .literature { quote }
                    prose
                    ZettelAttachments(store: store, text: draft.previewing ? draft.note.excerpt : draft.note.body + "\n" + draft.note.excerpt)
                    if !fleeting || !draft.note.tags.isEmpty { tags }
                }
                .frame(maxWidth: 740, alignment: .leading)
                .padding(.horizontal, compact ? 16 : 32).padding(.vertical, compact ? 18 : 28)
                .frame(maxWidth: .infinity)
            }
            .scrollDismissesKeyboard(.interactively)
        }
        .background(MarginNoteTheme.Notes.paper)
        .foregroundStyle(MarginNoteTheme.Notes.ink)
        .tint(MarginNoteTheme.Notes.teal)
        .completionPanel(completion)
        .overlayPreferenceValue(MoreAnchor.self) { anchor in
            if store.showingActions, let anchor {
                GeometryReader { proxy in
                    let size = proxy.size
                    InWindowPopoverContainer(anchorFrame: proxy[anchor], containerWidth: size.width,
                                             containerHeight: size.height, popoverWidth: 278,
                                             onDismiss: { store.showingActions = false }) {
                        ScrollView {
                            actions.onGeometryChange(for: CGFloat.self, of: { $0.size.height }) { menuHeight = $0 }
                        }
                        .scrollBounceBehavior(.basedOnSize)
                        .frame(height: min(menuHeight, max(0, size.height - 76)))
                        .accessibilityAddTraits(.isModal)
                    }
                }
            }
        }
        .onDisappear { store.showingActions = false }
        .task(id: "\(draft.saved?.id.uuidString ?? "")-\(store.graphRevision)") {
            guard draft.saved?.canReview == true, draft.study == nil else { return }
            do {
                enrolled = try await store.database.zettelRead { [id = draft.id] db in
                    try !db.zettelReviews(id: id).isEmpty
                }
            } catch { if !Task.isCancelled { store.error = error.localizedDescription } }
        }
        .task(id: ObjectIdentifier(draft)) { await store.checkSource(for: draft) }
        .task(id: draft.id) {
            guard draft.saved == nil else { return }
            await Task.yield()
            focus = fleeting ? .body : .title
        }
        .task(id: fleeting ? draft.note.body : "") {
            guard fleeting, !draft.note.body.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return }
            try? await Task.sleep(for: .milliseconds(650))
            if !Task.isCancelled { store.flushFleeting() }
        }
        .alert(draft.study == nil ? "Delete this note?" : "Delete this Study card and its links?", isPresented: $deleting) {
            Button("Cancel", role: .cancel) {}
            Button("Delete", role: .destructive) { store.run { try store.deleteNote() } }
        }
        .sheet(isPresented: $linking) {
            ZettelLinkPicker(database: store.database, owner: draft.note) { draft.append($0.orgLink) }
        }
        .sheet(isPresented: $insertingURL) { URLForm(draft: draft) }
    }

    private struct MoreAnchor: PreferenceKey {
        static var defaultValue: Anchor<CGRect>? { nil }
        static func reduce(value: inout Anchor<CGRect>?, nextValue: () -> Anchor<CGRect>?) {
            value = nextValue() ?? value
        }
    }

    private var toolbar: some View {
        HStack(spacing: 0) {
            if compact { ZettelTool("Note list", "chevron.left", action: close) }
            if !compact || store.canGoBack || store.canGoForward {
                ZettelTool("Back", "arrow.left") { store.travel(back: true) }.disabled(!store.canGoBack)
                ZettelTool("Forward", "arrow.right") { store.travel(back: false) }.disabled(!store.canGoForward)
            }
            Text(draft.note.kind.rawValue.capitalized)
                .font(.system(size: 12, weight: .medium)).lineLimit(1).minimumScaleFactor(0.76)
                .foregroundStyle(MarginNoteTheme.Notes.teal).zettelBadge().padding(.horizontal, 4)
            Spacer(minLength: 0)
            if !fleeting {
                ZettelTool("Links Inspector", store.inspector ? "sidebar.right.fill" : "sidebar.right") {
                    store.inspector.toggle()
                }
            }
            if pendingSave {
                Button {
                    attemptedSave = true
                    guard canSave else { focus = fleeting ? .body : .title; return }
                    store.run {
                        try store.save(draft)
                        editingCitation = false
                        attemptedSave = false
                        editedTitle = false
                        focus = nil
                    }
                } label: {
                    Text("Save").font(.system(size: 13, weight: .semibold))
                        .padding(.horizontal, 14).frame(height: 28)
                        .background(MarginNoteTheme.sidebarActiveIndicator.opacity(0.16), in: Capsule())
                        .frame(height: 44).contentShape(Rectangle())
                }.buttonStyle(.plain).foregroundStyle(MarginNoteTheme.Notes.teal)
                    .keyboardShortcut(.return, modifiers: .command).appTooltip("Save", shortcut: "⌘↩")
                    .disabled(!canSave && (editedTitle || attemptedSave || fleeting))
            } else {
                Label("Saved", systemImage: "checkmark").font(.system(size: 12, weight: .medium))
                    .foregroundStyle(.secondary).fixedSize().padding(.horizontal, 5)
            }
            ZettelTool("More Actions", "ellipsis") {
                focus = nil
                store.showingActions.toggle()
            }.anchorPreference(key: MoreAnchor.self, value: .bounds) { $0 }
        }
        .padding(.horizontal, compact ? 2 : 12)
        .frame(height: MarginNoteTheme.topToolbarHeight)
    }

    private var actions: some View {
        VStack(spacing: 0) {
            if draft.study == nil, draft.saved?.canReview == true, let enrolled {
                action(enrolled ? "Remove from Review" : "Add to Review", "rectangle.stack") {
                    store.run {
                        if enrolled { try store.database.removeZettelReview(draft.id) }
                        else { try store.database.enrollZettel(draft.id) }
                        self.enrolled = !enrolled
                    }
                }
            }
            if let saved = draft.saved {
                action("Open in Split View", "rectangle.split.2x1") {
                    store.pin(draft.study.map(ZettelListItem.study) ?? .note(saved))
                }
            }
            if draft.saved?.canReview == true || draft.study != nil {
                action("Focus in Graph", "point.3.connected.trianglepath.dotted") { store.focusInGraph(draft.id) }
            }
            if let id = draft.note.sourceCardId {
                action("Jump to Source Card", "arrow.up.right.square") { openCard(id) }
            }
            if draft.citation != nil && store.onOpenReference != nil {
                action("Open Reference", "book.closed") { store.openReference(for: draft) }
            }
            if let item = draft.study {
                if item.card.highlightPicHash?.isEmpty == false {
                    action(scanning ? "Cancel OCR" : "Recognize Text (OCR)", "text.viewfinder") {
                        scanning.toggle()
                        focus = .excerpt
                    }
                }
                action(item.card.isFleetingExcerpt ? "Convert to Permanent" : "Promote to Permanent", "globe") {
                    store.show(.promote(item.card))
                }
            } else if fleeting {
                action("Convert to Permanent", "globe") { convert(.permanent) }
            }
            if fleeting || untitled {
                action("Convert to Literature", "book.closed") { convert(.literature) }
            }
            if draft.study == nil && draft.note.kind == .literature {
                action("Edit Citation Key", "pencil") { editingCitation = true; focus = .citation }
                if draft.canSyncTitle {
                    Toggle("Also set MindMap card title", isOn: $draft.syncUntitledCardTitle)
                        .font(.callout).padding(.horizontal, 10).frame(minHeight: 44)
                }
            }
            if compact {
                action(store.undoTitle, "arrow.uturn.backward", store.undo).disabled(!store.canUndo)
                action(store.redoTitle, "arrow.uturn.forward", store.redo).disabled(!store.canRedo)
            }
            if draft.saved == nil || draft.hasChanges {
                action("Cancel", "xmark", store.cancelEditing)
            }
            if draft.saved != nil {
                action(draft.study == nil ? "Delete Note" : "Delete Study Card", "trash") { deleting = true }
                    .foregroundStyle(MarginNoteTheme.destructive)
            }
        }.padding(6)
    }

    private func action(_ title: String, _ symbol: String, _ perform: @escaping () -> Void) -> some View {
        Button {
            store.showingActions = false
            perform()
        } label: {
            HStack(spacing: 10) {
                Image(systemName: symbol).frame(width: 18)
                Text(title).lineLimit(2)
            }.font(.system(size: 14, weight: .medium)).padding(.horizontal, 10)
                .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading).contentShape(Rectangle())
        }.buttonStyle(.plain)
    }

    private func convert(_ kind: ZettelNoteKind) {
        store.convert(to: kind)
        focus = .title
    }

    private var abstract: some View {
        let result = validation
        let shape = RoundedRectangle(cornerRadius: 13, style: .continuous)
        return VStack(alignment: .leading, spacing: 8) {
            VStack(alignment: .leading, spacing: 10) {
                HStack {
                    Text(project ? "Title" : "Abstract").notesEyebrow()
                    Spacer(minLength: 4)
                    if !project && result.isValid && result.characterCount > 0 {
                        (result.exceedsLimit
                            ? (result.isCJK
                                ? Text("\(result.characterCount)").foregroundColor(.red) + Text(" / 6–140 chars").foregroundColor(.secondary)
                                : Text("\(result.wordCount) \(result.wordCount == 1 ? "word" : "words") · ").foregroundColor(.secondary)
                                    + Text("\(result.characterCount)").foregroundColor(.red) + Text(" / 250 chars").foregroundColor(.secondary))
                            : Text(result.counterText).foregroundColor(.secondary))
                            .font(.system(size: 11)).monospacedDigit()
                            .lineLimit(1).minimumScaleFactor(0.8)
                    }
                }
                TextField(project ? "Optional title" : "One idea in your own words", text: $draft.note.title, axis: .vertical)
                    .font(.system(size: 21, weight: .semibold)).lineSpacing(5)
                    .textFieldStyle(.plain).focused($focus, equals: .title)
                    .accessibilityLabel(project ? "Title" : "Abstract")
                    .onChange(of: draft.note.title) { if focus == .title { editedTitle = true } }
            }
            .padding(compact ? 16 : 20)
            .background(MarginNoteTheme.raised, in: shape)
            .overlay(shape.strokeBorder(focus == .title ? MarginNoteTheme.sidebarActiveIndicator.opacity(0.7)
                                        : MarginNoteTheme.separatorColor.opacity(0.8), lineWidth: 1))
            .shadow(color: .brown.opacity(0.07), radius: 6, y: 3)
            if let error = result.errorMessage, editedTitle || attemptedSave {
                Text(error).font(.caption).foregroundStyle(MarginNoteTheme.warning)
                    .padding(.horizontal, 6)
            }
        }
    }

    private var quote: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 7) {
                source
                Text("·").foregroundStyle(.secondary)
                TextField("Page / Location", text: Binding(get: { draft.note.pageOrLocation ?? "" },
                    set: { draft.note.pageOrLocation = $0.isEmpty ? nil : $0 }))
                    .textFieldStyle(.plain).multilineTextAlignment(.center)
                    .accessibilityLabel("Page / Location")
                    .frame(width: 98).padding(.vertical, 5).padding(.horizontal, 4)
                    .background(MarginNoteTheme.raised.opacity(0.7), in: Capsule())
                    .focused($focus, equals: .location)
            }.font(.system(size: 12, weight: .medium))
            if let card = draft.study?.card, card.highlightPicHash?.isEmpty == false {
                ExcerptRecognition(card: card, media: store.media, database: store.database,
                                   text: $draft.note.excerpt, scanning: $scanning)
            }
            TextField("Excerpt", text: $draft.note.excerpt, axis: .vertical)
                .textFieldStyle(.plain).font(.system(size: proseSize, design: .serif)).lineSpacing(5)
                .foregroundStyle(MarginNoteTheme.Notes.ink)
                .focused($focus, equals: .excerpt).accessibilityLabel("Excerpt")
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(.leading, 20).padding(.trailing, 14).padding(.top, 8).padding(.bottom, 18)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(MarginNoteTheme.quote, in: RoundedRectangle(cornerRadius: 10))
        .overlay(alignment: .leading) {
            Capsule().fill(Color(red: 0.75, green: 0.55, blue: 0.27)).frame(width: 3.5).padding(.vertical, 5)
        }
    }

    @ViewBuilder private var source: some View {
        if draft.study == nil && (editingCitation || (draft.citation == nil && draft.note.sourceCardId == nil)) {
            HStack(spacing: 4) {
                Image(systemName: "book.closed")
                TextField("Citation key", text: Binding(get: { draft.note.citationKey ?? "" }, set: {
                    editingCitation = true
                    draft.note.citationKey = $0.isEmpty ? nil : $0
                })).textFieldStyle(.plain).focused($focus, equals: .citation)
                    .onSubmit { editingCitation = false }
                if editingCitation {
                    ZettelTool("Done editing citation", "checkmark") { editingCitation = false; focus = nil }
                }
            }.frame(minHeight: 44)
        } else {
            let name = draft.citation ?? draft.study?.documentTitle ?? draft.study?.topicTitle ?? draft.sourceTitle ?? "Source card"
            let reference = draft.citation != nil && store.onOpenReference != nil
            let hint = reference ? "Open Reference " + name : "Open in Study " + name
            Button {
                if reference { store.openReference(for: draft) }
                else if let id = draft.note.sourceCardId { openCard(id) }
                else { editingCitation = true; focus = .citation }
            } label: {
                Label(name, systemImage: "book.closed").lineLimit(1).truncationMode(.middle)
                    .padding(.horizontal, 9).padding(.vertical, 5)
                    .background(MarginNoteTheme.raised.opacity(0.56), in: Capsule())
                    .frame(minHeight: 44).contentShape(Rectangle())
            }.buttonStyle(.plain).foregroundStyle(MarginNoteTheme.Notes.teal)
                .appTooltip(!reference && draft.note.sourceCardId == nil ? "Edit Citation Key" : hint)
        }
    }

    private var prose: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 0) {
                Text(project ? "Content" : fleeting || draft.study != nil ? "Notes" : "Detail").notesEyebrow()
                Spacer(minLength: 0)
                ZettelTool(draft.previewing ? "Edit Note" : "Preview Formatted Note",
                           draft.previewing ? "pencil" : "eye", shortcut: "⇧⌘P") {
                    focus = nil
                    draft.previewing.toggle()
                }.keyboardShortcut("p", modifiers: [.command, .shift])
                if !fleeting && !draft.previewing {
                    ZettelTool("Insert Note Link", "link") { linking = true }
                    ZettelTool("Insert URL", "globe") { insertingURL = true }
                    ZettelTool("Insert Image", "photo", action: pickImage)
                }
            }.padding(.leading, 4).frame(minHeight: 36)
            if draft.previewing {
                ZettelPreview(store: store, text: draft.note.body)
            } else {
                // Measure wrapping in the available column. TextEditor has no intrinsic scroll height.
                Text(draft.note.body + "\n ").hidden().accessibilityHidden(true)
                    .padding(.horizontal, 6).padding(.vertical, 10)
                    .frame(maxWidth: .infinity, minHeight: 200, alignment: .topLeading)
                    .overlay {
                        let label = fleeting ? "Quick Note" : project ? "Content" : "Detail"
                        #if os(macOS)
                        TextEditor(text: $draft.note.body)
                            .scrollContentBackground(.hidden).scrollDisabled(true)
                            .focused($focus, equals: .body)
                            .accessibilityLabel(label)
                            .background(CompletionProbe(state: completion, database: store.database, owner: draft.id))
                            .completionSource()
                        #else
                        InlineTextEditor(text: $draft.note.body, label: label, size: proseSize, scrolls: false,
                                         state: completion, database: store.database, owner: draft.id)
                            .focused($focus, equals: .body)
                            .completionSource()
                        #endif
                    }
                    .font(.system(size: proseSize)).lineSpacing(5)
                    .padding(10).background(MarginNoteTheme.raised.opacity(0.55), in: RoundedRectangle(cornerRadius: 10))
            }
        }
    }

    private var tags: some View {
        HStack(spacing: 6) {
            if !draft.note.tags.isEmpty {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 6) {
                        ForEach(draft.note.tags, id: \.self) { tag in
                            HStack(spacing: 0) {
                                Button { filterTag(tag) } label: {
                                    Text("#" + VaultTag.clean(tag)).frame(minWidth: 44, minHeight: 44)
                                        .contentShape(Rectangle())
                                }.buttonStyle(.plain).accessibilityHint("Filter notes by this tag")
                                ZettelTool("Remove tag " + tag, "xmark") {
                                    draft.note.tags.removeAll { $0 == tag }
                                }
                            }.zettelBadge()
                        }
                    }
                }.fixedSize(horizontal: false, vertical: true)
            }
            Button { focus = nil; menu = .addTag } label: {
                Label("tag", systemImage: "plus").zettelBadge().frame(minHeight: 44).contentShape(Rectangle())
            }.buttonStyle(.plain).accessibilityLabel("Add tag")
                .anchorPreference(key: NotesMenuAnchor.self, value: .bounds) { menu == .addTag ? $0 : nil }
            Spacer(minLength: 0)
        }.font(.caption.weight(.medium)).foregroundStyle(MarginNoteTheme.Notes.teal)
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
                Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction)
                Spacer()
                Button("Insert URL") {
                    draft.append("[[\(address)][\(label.isEmpty ? address : label)]]")
                    dismiss()
                }.keyboardShortcut(.defaultAction).disabled(!valid)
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
