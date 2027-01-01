import SwiftUI

enum CardEditorLayout {
    // Reserve two lines for validation without pushing Delete below the fitted form.
    static let plainSize = CGSize(width: 440, height: 556)
    static let richCommentHeight: CGFloat = 330
    static let richSize = CGSize(width: 640, height: 610)
}

struct TitleValidationHint: View {
    let result: NoteAbstractValidator.ValidationResult
    var compact = false
    var showError = true

    private var counterLabel: Text {
        if result.exceedsLimit {
            let count = Text("\(result.characterCount)").foregroundColor(.red)
            if result.isCJK {
                return count + Text(" / 6–140 chars").foregroundColor(.secondary)
            }
            let wordLabel = result.wordCount == 1 ? "word" : "words"
            return Text("\(result.wordCount) \(wordLabel) · ").foregroundColor(.secondary)
                + count + Text(" / 250 chars").foregroundColor(.secondary)
        }
        return Text(result.counterText).foregroundColor(.secondary)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            if !compact || !showError || result.isValid {
                counterLabel
            }
            if showError, let message = result.errorMessage {
                Text(message).foregroundStyle(.red)
            }
        }
        .font(.system(size: compact ? 10 : 11))
        .monospacedDigit()
        .fixedSize(horizontal: false, vertical: true)
        .allowsHitTesting(false)
    }
}

public struct CardEditorSheet: View {
    @Environment(\.dismiss) private var dismiss

    #if os(iOS)
    @State private var formattedDraft: NoteDraft?
    #endif
    @State private var completion = InlineCompletion()
    private let database: Database?
    private let media: MediaStorage?
    @State private var excerpt: String
    @State private var scanning = false
    @State private var title: String
    @State private var notesText: String
    @State private var richComments: [RichNoteComment]?
    @State private var colorIndex: Int
    @State private var tags: [String]
    @State private var saveError: String?
    @State private var newTagText: String = ""
    @State private var topicCards: [NoteCard] = []
    @FocusState private var isTitleFocused: Bool
    #if os(macOS)
    @State private var titleReturnMonitor: Any?
    #endif

    public var card: NoteCard
    public var isNewNote: Bool
    public var onSave: (NoteCard) throws -> Void
    public var onDelete: ((UUID) -> Void)?
    public var onClose: (() -> Void)?

    public init(
        card: NoteCard,
        database: Database? = nil,
        media: MediaStorage? = nil,
        isNewNote: Bool = false,
        onSave: @escaping (NoteCard) throws -> Void,
        onDelete: ((UUID) -> Void)? = nil,
        onClose: (() -> Void)? = nil
    ) {
        self.database = database
        self.media = media
        _excerpt = State(initialValue: card.highlightText)
        self.card = card
        self.isNewNote = isNewNote
        self.onSave = onSave
        self.onDelete = onDelete
        self.onClose = onClose
        _title = State(initialValue: card.title)
        _notesText = State(initialValue: card.notesText)
        _richComments = State(initialValue: RichNoteComment.matching(card.richComments ?? [], in: card.notesText))
        _colorIndex = State(initialValue: card.colorIndex)
        _tags = State(initialValue: card.tags)
    }

    private var titleValidation: NoteAbstractValidator.ValidationResult {
        NoteAbstractValidator.validateMindMapCardTitle(title, hasExcerpt: card.isFleetingExcerpt, original: isNewNote ? nil : card)
    }

    public var body: some View {
        #if os(macOS)
        let hasRichEditor = RichNoteComment.matching(card.richComments ?? [], in: card.notesText) != nil
        let size = hasRichEditor ? CardEditorLayout.richSize : CardEditorLayout.plainSize
        #endif
        VStack(spacing: 0) {
            // Header
            HStack {
                Button("Cancel") {
                    closeEditor()
                }
                .keyboardShortcut(.cancelAction)

                Spacer()

                Text(isNewNote ? "New Note" : "Edit Card")
                    .font(.system(size: 14, weight: .semibold))

                Spacer()

                Button("Save") {
                    saveAndDismiss()
                }
                .buttonStyle(.borderedProminent)
                .keyboardShortcut(.defaultAction)
                .disabled(!titleValidation.isValid)
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 12)
            .background(MarginNoteTheme.control)

            Divider()

            ScrollView {
                VStack(alignment: .leading, spacing: 18) {
                    CardEditorPalette(selection: $colorIndex)

                    // Title
                    CardEditorSection("Title") {
                        TextEditor(text: $title)
                            .accessibilityLabel("Title")
                            .font(.system(size: 13))
                            .lineSpacing(2)
                            .padding(4)
                            .frame(minHeight: 64, maxHeight: 130)
                            .background(Color.white)
                            .overlay(RoundedRectangle(cornerRadius: 6).stroke(Color(white: 0.82), lineWidth: 1))
                            .focused($isTitleFocused)
                            #if os(macOS)
                            .onAppear {
                                guard titleReturnMonitor == nil else { return }
                                titleReturnMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { event in
                                    guard isTitleFocused,
                                          event.keyCode == 36 || event.keyCode == 76,
                                          event.modifierFlags.intersection([.shift, .option, .command, .control]).isEmpty,
                                          let editor = event.window?.firstResponder as? NSTextView,
                                          editor.window?.isKeyWindow == true,
                                          !editor.hasMarkedText() else { return event }
                                    title = editor.string
                                    if titleValidation.isValid {
                                        saveAndDismiss()
                                    }
                                    return nil
                                }
                            }
                            .onDisappear {
                                if let titleReturnMonitor { NSEvent.removeMonitor(titleReturnMonitor) }
                                titleReturnMonitor = nil
                            }
                            #endif
                        TitleValidationHint(result: titleValidation)
                    }

                    if let media, let database, card.highlightPicHash?.isEmpty == false {
                        CardEditorSection("Excerpt") {
                            ExcerptRecognition(card: card, media: media, database: database,
                                               text: $excerpt, scanning: $scanning)
                            TextField("Excerpt", text: $excerpt, axis: .vertical)
                                .textFieldStyle(.roundedBorder).lineLimit(2...8).accessibilityLabel("Excerpt")
                        }
                    } else if !card.highlightText.isEmpty {
                        CardEditorSection("Excerpt") {
                            CardExcerptPreview(text: card.highlightText)
                        }
                    }

                    // Comments / Markdown Notes
                    CardEditorSection("Comments & Notes") {
                        #if os(macOS)
                        if hasRichEditor {
                            RichNoteCommentView(text: notesText, comments: richComments ?? []) { text, comments in
                                notesText = text
                                richComments = comments
                            }
                            .frame(height: CardEditorLayout.richCommentHeight)
                            .background(CompletionProbe(state: completion, database: database, owner: card.id))
                            .completionSource()
                            .overlay(RoundedRectangle(cornerRadius: 6).stroke(Color(white: 0.82), lineWidth: 1))
                        } else {
                            plainNotes
                        }
                        #else
                        if let database, richComments != nil {
                            if let draft = formattedDraft, !draft.readOnly {
                                NoteSurface(draft: draft, completion: completion, database: database) { notesText = $0 }
                                    .frame(height: CardEditorLayout.richCommentHeight)
                                    .completionSource()
                            } else {
                                NotePreview(card: card).onAppear {
                                    if formattedDraft == nil { formattedDraft = NoteDraft(card: card) }
                                }
                            }
                        } else {
                            plainNotes
                        }
                        #endif
                        TechnicalCommentPreview(source: notesText)
                    }

                    CardEditorTags(tags: $tags, input: $newTagText, recentCards: topicCards)

                    // Delete Button
                    if let onDelete {
                        Divider()
                            .padding(.top, 10)

                        Button(role: .destructive) {
                            onDelete(card.id)
                            closeEditor()
                        } label: {
                            HStack {
                                Image(systemName: "trash")
                                Text("Delete Note Card")
                            }
                            .foregroundStyle(.red)
                        }
                        .buttonStyle(.plain)
                    }
                    if !isNewNote {
                        CardZettelSection(card: card) {
                            title != card.title || notesText != card.notesText || colorIndex != card.colorIndex ||
                                tags != card.tags || !newTagText.isEmpty ||
                                richComments != RichNoteComment.matching(card.richComments ?? [], in: card.notesText)
                        }
                    }
                }
                .padding(20)
                #if os(iOS)
                // A short sheet can leave only one line above the keyboard.
                // Reveal the active input inside the scrollable form, keeping
                // the fixed Cancel and Save controls in place.
                .background { CardWritingViewport() }
                #endif
            }
        }
        #if os(macOS)
        .frame(width: size.width, height: size.height)
        #else
        .frame(idealWidth: CardEditorLayout.plainSize.width, maxWidth: .infinity,
               idealHeight: CardEditorLayout.plainSize.height, maxHeight: .infinity)
        #endif
        .background(MarginNoteTheme.shelfBackground)
        .completionPanel(completion)
        .alert("Could not save", isPresented: Binding(get: { saveError != nil }, set: { if !$0 { saveError = nil } })) {
            Button("OK") { saveError = nil }
        } message: { Text(saveError ?? "") }
        .task(id: card.topicId) {
            guard let database else { return }
            let topicId = card.topicId
            let loaded = await Task.detached(priority: .userInitiated) {
                (try? database.cardsForTopic(id: topicId)) ?? []
            }.value
            if !Task.isCancelled { topicCards = loaded }
        }
    }

    private var plainNotes: some View {
        TextEditor(text: $notesText)
            .accessibilityLabel("Comments & Notes")
            #if os(macOS)
            .background(CompletionProbe(state: completion, database: database, owner: card.id))
            .completionSource()
            #endif
            .font(.system(size: 12))
            .frame(minHeight: 110)
            .padding(4)
            .background(Color.white)
            .overlay(RoundedRectangle(cornerRadius: 6).stroke(Color(white: 0.82), lineWidth: 1))
    }

    private func saveAndDismiss() {
        guard titleValidation.isValid else {
            saveError = titleValidation.errorMessage
            return
        }
        var updated = card
        updated.title = NoteAbstractValidator.normalizeCardTitle(title)
        updated.highlightText = excerpt
        updated.notesText = notesText
        updated.richComments = richComments
        updated.colorIndex = colorIndex
        let addedTags = CardEditorTags.adding(newTagText, to: tags, commaSeparated: false)
            .filter { !tags.contains($0) }
        updated.tags = CardEditorTags.adding(newTagText, to: tags, commaSeparated: false)
        if !addedTags.isEmpty { RecentTagStore.record(addedTags) }
        updated.updatedAt = Date()
        do {
            #if os(iOS)
            try formattedDraft?.apply(to: &updated)
            #endif
            try onSave(updated)
            closeEditor()
        } catch {
            saveError = error.localizedDescription
        }
    }

    private func closeEditor() {
        if let onClose { onClose() } else { dismiss() }
    }
}

struct CardExcerptBox: ViewModifier {
    @Environment(\.colorScheme) private var scheme

    func body(content: Content) -> some View {
        content
            .font(.system(size: 12))
            .foregroundStyle(.secondary)
            .padding(10)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(Color(white: scheme == .dark ? 0.16 : 0.95), in: RoundedRectangle(cornerRadius: 6))
    }
}

struct CardExcerptPreview: View {
    let text: String

    var body: some View {
        Text(text)
            .fixedSize(horizontal: false, vertical: true)
            .accessibilityIdentifier("cardEditor.excerpt")
            .modifier(CardExcerptBox())
    }
}

struct CardEditorSection<Accessory: View, Content: View>: View {
    let title: String
    let accessory: () -> Accessory
    @ViewBuilder let content: () -> Content

    init(_ title: String, @ViewBuilder accessory: @escaping () -> Accessory = { EmptyView() },
         @ViewBuilder content: @escaping () -> Content) {
        self.title = title
        self.accessory = accessory
        self.content = content
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text(title).font(.caption.weight(.medium)).foregroundStyle(.secondary)
                accessory()
            }
            content()
        }
    }
}

struct CardEditorPalette: View {
    @Binding var selection: Int
    var extended = false
    @State private var expanded = false

    private func swatch(_ index: Int) -> some View {
        Button { selection = index } label: {
            Circle().fill(MarginNoteTheme.cardColors(for: index).accent)
                .frame(width: 22, height: 22)
                .overlay {
                    if selection == index { Circle().stroke(.primary.opacity(0.6), lineWidth: 2.5).padding(-2) }
                }
                #if os(iOS)
                .frame(width: 44, height: 44)
                #endif
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .appTooltip(MapCardToolbar.colorNames[index])
        .accessibilityAddTraits(selection == index ? .isSelected : [])
    }

    var body: some View {
        CardEditorSection("Card Color") {
            #if os(iOS)
            let currentIsExtended = (6..<MapCardToolbar.colorNames.count).contains(selection)
            ScrollView(.horizontal) {
                HStack(spacing: 0) {
                    ForEach(0..<6, id: \.self) { swatch($0) }
                    if extended {
                        Button { expanded.toggle() } label: {
                            Image(systemName: expanded ? "chevron.up" : "ellipsis")
                                .frame(width: 22, height: 22)
                                .background(currentIsExtended ? MarginNoteTheme.cardColors(for: selection).accent : .clear, in: Circle())
                                .foregroundStyle(currentIsExtended ? Color.black : .primary)
                                .frame(width: 44, height: 44).contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel(expanded ? "Fewer colors" : "More colors")
                        .accessibilityValue(currentIsExtended ? MapCardToolbar.colorNames[selection] : "")
                    }
                }
            }.scrollIndicators(.hidden).scrollBounceBehavior(.basedOnSize)
            if extended && expanded {
                LazyVGrid(columns: [GridItem(.adaptive(minimum: 44, maximum: 44), spacing: 0)],
                          alignment: .leading, spacing: 0) {
                    ForEach(6..<MapCardToolbar.colorNames.count, id: \.self) { swatch($0) }
                }
            }
            #else
            HStack(spacing: 10) { ForEach(0..<6, id: \.self) { swatch($0) } }
            #endif
        }
    }
}

public enum RecentTagStore {
    private static let key = "marginGraph.recentTags"
    private static let maxStored = 20

    public static func load(defaults: UserDefaults = .standard) -> [String] {
        defaults.stringArray(forKey: key) ?? []
    }

    public static func record(_ tag: String, defaults: UserDefaults = .standard) {
        record([tag], defaults: defaults)
    }

    public static func record(_ tags: [String], defaults: UserDefaults = .standard) {
        let cleaned = tags.map {
            $0.replacingOccurrences(of: "#", with: "").trimmingCharacters(in: .whitespacesAndNewlines)
        }.filter { !$0.isEmpty }
        guard !cleaned.isEmpty else { return }
        var list = load(defaults: defaults)
        for tag in cleaned.reversed() {
            list.removeAll { $0 == tag }
            list.insert(tag, at: 0)
        }
        if list.count > maxStored { list = Array(list.prefix(maxStored)) }
        defaults.set(list, forKey: key)
    }

    public static func suggestions(
        excluding current: [String],
        cards: [NoteCard] = [],
        limit: Int = 12,
        defaults: UserDefaults = .standard
    ) -> [String] {
        let excluded = Set(current)
        var seen = Set<String>()
        var result: [String] = []
        func append(_ raw: String) {
            let tag = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !tag.isEmpty, !excluded.contains(tag), seen.insert(tag).inserted else { return }
            result.append(tag)
        }
        for tag in load(defaults: defaults) {
            append(tag)
            if result.count >= limit { return result }
        }
        for card in cards.sorted(by: { $0.updatedAt > $1.updatedAt }) {
            for tag in card.tags {
                append(tag)
                if result.count >= limit { return result }
            }
        }
        return result
    }
}

struct CardEditorTags: View {
    @Binding var tags: [String]
    @Binding var input: String
    var acceptsCommaSeparated = false
    var recentCards: [NoteCard] = []

    static func adding(_ input: String, to tags: [String], commaSeparated: Bool) -> [String] {
        var result = tags
        for raw in commaSeparated ? input.components(separatedBy: ",") : [input] {
            let value = raw.replacingOccurrences(of: "#", with: "").trimmingCharacters(in: .whitespacesAndNewlines)
            if !value.isEmpty && !result.contains(value) { result.append(value) }
        }
        return result
    }

    private var recentSuggestions: [String] {
        RecentTagStore.suggestions(excluding: tags, cards: recentCards, limit: 10)
    }

    private func add() {
        let previous = Set(tags)
        let updated = Self.adding(input, to: tags, commaSeparated: acceptsCommaSeparated)
        let added = updated.filter { !previous.contains($0) }
        tags = updated
        if !added.isEmpty { RecentTagStore.record(added) }
        input = ""
    }

    private func pick(_ tag: String) {
        if !tags.contains(tag) {
            tags.append(tag)
        }
        RecentTagStore.record(tag)
    }

    var body: some View {
        CardEditorSection("Tags") {
            if !tags.isEmpty {
                ScrollView(.horizontal) {
                    HStack(spacing: 6) {
                        ForEach(Array(tags.enumerated()), id: \.offset) { _, tag in
                            Button { tags.removeAll { $0 == tag } } label: {
                                HStack(spacing: 4) {
                                    Text("#" + tag).font(.system(size: 11, weight: .medium))
                                    Image(systemName: "xmark").font(.system(size: 8, weight: .bold))
                                }
                                .padding(.horizontal, 8).padding(.vertical, 3)
                                .background(Color.blue.opacity(0.12), in: RoundedRectangle(cornerRadius: 4))
                                .foregroundStyle(.blue)
                                #if os(iOS)
                                .frame(minWidth: 44, minHeight: 44)
                                #endif
                                .contentShape(Rectangle())
                            }.buttonStyle(.plain).appTooltip("Remove tag " + tag)
                        }
                    }
                }.scrollIndicators(.hidden)
            }
            HStack {
                TextField("Add tag...", text: $input)
                    .textFieldStyle(.roundedBorder).font(.system(size: 12))
                    .onSubmit(add)
                Button("Add", action: add)
                    .buttonStyle(.bordered)
                    .disabled(input.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }
            let suggestions = recentSuggestions
            if !suggestions.isEmpty {
                VStack(alignment: .leading, spacing: 5) {
                    Text("Recent")
                        .font(.system(size: 10.5, weight: .semibold))
                        .foregroundStyle(.secondary)
                    ScrollView(.horizontal) {
                        HStack(spacing: 6) {
                            ForEach(suggestions, id: \.self) { tag in
                                Button { pick(tag) } label: {
                                    HStack(spacing: 3) {
                                        Image(systemName: "plus")
                                            .font(.system(size: 8, weight: .bold))
                                        Text("#" + tag)
                                            .font(.system(size: 11, weight: .medium))
                                    }
                                    .padding(.horizontal, 8)
                                    .padding(.vertical, 4)
                                    .background(Color.secondary.opacity(0.12), in: RoundedRectangle(cornerRadius: 5))
                                    .foregroundStyle(.primary)
                                    #if os(iOS)
                                    .frame(minHeight: 34)
                                    #endif
                                    .contentShape(Rectangle())
                                }
                                .buttonStyle(.plain)
                                .accessibilityLabel("Add recent tag " + tag)
                                .accessibilityIdentifier("cardEditor.recentTag." + tag)
                            }
                        }
                    }
                    .scrollIndicators(.hidden)
                }
                .padding(.top, 2)
            }
        }
    }
}

public struct QuickCardTagPopover: View {
    public var initialTags: [String]
    public var recentCards: [NoteCard]
    public var onSaveTags: ([String]) -> Void
    public var onClose: () -> Void

    @State private var currentTags: [String]
    @State private var input: String = ""
    @FocusState private var isInputFocused: Bool

    public init(
        initialTags: [String],
        recentCards: [NoteCard] = [],
        onSaveTags: @escaping ([String]) -> Void,
        onClose: @escaping () -> Void
    ) {
        self.initialTags = initialTags
        self.recentCards = recentCards
        self.onSaveTags = onSaveTags
        self.onClose = onClose
        _currentTags = State(initialValue: initialTags)
    }

    private var suggestions: [String] {
        RecentTagStore.suggestions(excluding: currentTags, cards: recentCards, limit: 12)
    }

    private func addInput() {
        let previous = Set(currentTags)
        let updated = CardEditorTags.adding(input, to: currentTags, commaSeparated: true)
        let added = updated.filter { !previous.contains($0) }
        guard !added.isEmpty else {
            input = ""
            return
        }
        currentTags = updated
        RecentTagStore.record(added)
        input = ""
        onSaveTags(updated)
    }

    private func toggleRecent(_ tag: String) {
        guard !currentTags.contains(tag) else { return }
        currentTags.append(tag)
        RecentTagStore.record(tag)
        onSaveTags(currentTags)
    }

    private func remove(_ tag: String) {
        currentTags.removeAll { $0 == tag }
        onSaveTags(currentTags)
    }

    public var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Label("Tags", systemImage: "tag")
                    .font(.system(size: 13, weight: .semibold))
                Spacer()
                Button(action: onClose) {
                    Image(systemName: "xmark")
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(.secondary)
                        .frame(width: 24, height: 24)
                        .contentShape(Circle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Close Tags")
                .keyboardShortcut(.cancelAction)
            }

            if !currentTags.isEmpty {
                ScrollView(.horizontal) {
                    HStack(spacing: 6) {
                        ForEach(currentTags, id: \.self) { tag in
                            Button { remove(tag) } label: {
                                HStack(spacing: 4) {
                                    Text("#" + tag).font(.system(size: 11.5, weight: .medium))
                                    Image(systemName: "xmark").font(.system(size: 8, weight: .bold))
                                }
                                .padding(.horizontal, 8)
                                .padding(.vertical, 4)
                                .background(Color.blue.opacity(0.14), in: RoundedRectangle(cornerRadius: 5))
                                .foregroundStyle(.blue)
                                #if os(iOS)
                                .frame(minHeight: 34)
                                #endif
                                .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                            .accessibilityLabel("Remove tag " + tag)
                        }
                    }
                }
                .scrollIndicators(.hidden)
            }

            HStack(spacing: 6) {
                TextField("New tag...", text: $input)
                    .textFieldStyle(.roundedBorder)
                    .font(.system(size: 12.5))
                    .focused($isInputFocused)
                    .onSubmit(addInput)
                    .accessibilityIdentifier("quickTag.input")
                Button("Add", action: addInput)
                    .buttonStyle(.borderedProminent)
                    .controlSize(.small)
                    .disabled(input.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                    .accessibilityIdentifier("quickTag.add")
            }

            let recent = suggestions
            if !recent.isEmpty {
                VStack(alignment: .leading, spacing: 6) {
                    Text("Recent")
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(.secondary)
                    LazyVGrid(columns: [GridItem(.adaptive(minimum: 72), spacing: 6)], alignment: .leading, spacing: 6) {
                        ForEach(recent, id: \.self) { tag in
                            Button { toggleRecent(tag) } label: {
                                HStack(spacing: 3) {
                                    Image(systemName: "plus")
                                        .font(.system(size: 8, weight: .bold))
                                    Text("#" + tag)
                                        .font(.system(size: 11.5, weight: .medium))
                                        .lineLimit(1)
                                }
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .padding(.horizontal, 8)
                                .padding(.vertical, 5)
                                .background(Color.secondary.opacity(0.12), in: RoundedRectangle(cornerRadius: 5))
                                .foregroundStyle(.primary)
                                #if os(iOS)
                                .frame(minHeight: 34)
                                #endif
                                .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                            .accessibilityLabel("Add recent tag " + tag)
                            .accessibilityIdentifier("quickTag.recent." + tag)
                        }
                    }
                }
            }

            HStack {
                Spacer()
                Button("Done", action: onClose)
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                    .accessibilityIdentifier("quickTag.done")
            }
        }
        .padding(12)
        .onAppear {
            isInputFocused = true
        }
    }
}

public struct QuickCardCommentPopover: View {
    public var existingNotes: String
    public var onAddComment: (String) -> Void
    public var onClose: () -> Void

    @State private var draft: String = ""
    @FocusState private var isEditorFocused: Bool

    public init(
        existingNotes: String = "",
        onAddComment: @escaping (String) -> Void,
        onClose: @escaping () -> Void
    ) {
        self.existingNotes = existingNotes
        self.onAddComment = onAddComment
        self.onClose = onClose
    }

    private var trimmed: String {
        draft.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private func submit() {
        let value = trimmed
        guard !value.isEmpty else { return }
        onAddComment(value)
        onClose()
    }

    public var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Label("Add Comment", systemImage: "text.bubble")
                    .font(.system(size: 13, weight: .semibold))
                Spacer()
                Button(action: onClose) {
                    Image(systemName: "xmark")
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(.secondary)
                        .frame(width: 24, height: 24)
                        .contentShape(Circle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Close Add Comment")
                .keyboardShortcut(.cancelAction)
            }

            let existing = existingNotes.trimmingCharacters(in: .whitespacesAndNewlines)
            if !existing.isEmpty {
                Text(existing)
                    .font(.system(size: 11.5))
                    .foregroundStyle(.secondary)
                    .lineLimit(3)
                    .padding(8)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(Color.secondary.opacity(0.08), in: RoundedRectangle(cornerRadius: 6))
            }

            ZStack(alignment: .topLeading) {
                if draft.isEmpty {
                    Text("Write a comment...")
                        .font(.system(size: 12.5))
                        .foregroundStyle(.tertiary)
                        .padding(.horizontal, 8)
                        .padding(.vertical, 8)
                        .allowsHitTesting(false)
                }
                TextEditor(text: $draft)
                    .font(.system(size: 12.5))
                    .padding(4)
                    .frame(minHeight: 72, maxHeight: 130)
                    .scrollContentBackground(.hidden)
                    .focused($isEditorFocused)
                    .accessibilityLabel("Comment text")
                    .accessibilityIdentifier("quickComment.input")
            }
            #if os(macOS)
            .background(Color(nsColor: .textBackgroundColor), in: RoundedRectangle(cornerRadius: 6))
            #else
            .background(Color(uiColor: .systemBackground), in: RoundedRectangle(cornerRadius: 6))
            #endif
            .overlay(RoundedRectangle(cornerRadius: 6).stroke(Color.secondary.opacity(0.35), lineWidth: 1))

            HStack {
                Button("Cancel", action: onClose)
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                Spacer()
                Button("Add Comment", action: submit)
                    .buttonStyle(.borderedProminent)
                    .controlSize(.small)
                    .disabled(trimmed.isEmpty)
                    .keyboardShortcut(.return, modifiers: .command)
                    .accessibilityIdentifier("quickComment.save")
            }
        }
        .padding(12)
        .onAppear {
            isEditorFocused = true
        }
    }
}

struct StudyCardContextMenu: View {
    var focusBranch: (() -> Void)? = nil
    let card: NoteCard
    let editable: Bool
    let maxHeight: CGFloat
    let editTitle: () -> Void
    let perform: (MapCardAction) -> Void
    let dismiss: () -> Void
    @Environment(\.zettelNavigation) private var navigation
    @State private var colors = false
    @State private var height: CGFloat = 0

    private struct Row: ButtonStyle {
        #if os(macOS)
        private let rowHeight: CGFloat = 30
        #else
        private let rowHeight: CGFloat = 44
        #endif

        func makeBody(configuration: Configuration) -> some View {
            configuration.label
                .foregroundStyle(configuration.role == .destructive ? Color.red : Color.primary)
                .padding(.horizontal, 12)
                .frame(maxWidth: .infinity, minHeight: rowHeight, alignment: .leading)
                .contentShape(Rectangle()).opacity(configuration.isPressed ? 0.6 : 1)
        }
    }

    var body: some View {
        ScrollView {
            VStack(spacing: 0) {
                if colors {
                    Button("Back") { colors = false }
                    Divider()
                    MapCardContextColors(card: card, perform: perform)
                } else {
                    if let focusBranch {
                        Button("Focus Branch", systemImage: "scope") { dismiss(); focusBranch() }
                    }
                    MapCardContextActions(card: card, editable: editable, editTitle: editTitle, perform: perform,
                                          showColors: { colors = true }, copied: dismiss)
                    if editable, let navigation {
                        Divider()
                        ZettelCardActions(card: card) { target in
                            dismiss()
                            navigation.open(target)
                        }
                    }
                }
            }
            .buttonStyle(Row()).onGeometryChange(for: CGFloat.self) { $0.size.height } action: { height = $0 }
        }
        .scrollBounceBehavior(.basedOnSize)
        .frame(height: height > 0 ? min(maxHeight, height) : maxHeight)
    }
}

private struct ZettelCardActions: View {
    let card: NoteCard
    let open: (ZettelDestination) -> Void
    @Environment(\.zettelSourceDocument) private var document

    var body: some View {
        Button("Distill to Literature Note") { open(.distill(card, document: document)) }
        Button("Promote to Permanent Note") { open(.promote(card)) }
    }
}

struct CardZettelSection: View {
    let card: NoteCard
    let hasEdits: () -> Bool
    @Environment(\.zettelNavigation) private var navigation
    @Environment(\.dismiss) private var dismiss
    @State private var pending: ZettelDestination?

    private func open(_ target: ZettelDestination) {
        dismiss()
        navigation?.open(target)
    }

    var body: some View {
        if let navigation {
            CardEditorSection("Zettelkasten") {
                ViewThatFits(in: .horizontal) {
                    HStack { ZettelCardActions(card: card, open: request) }.fixedSize()
                    VStack(alignment: .leading) { ZettelCardActions(card: card, open: request) }
                }
                #if os(iOS)
                .buttonStyle(ShelfButtonStyle())
                #else
                .controlSize(.small)
                #endif
                StudyZettelLinks(card: card) { request(.existing($0)) }
                RelatedZettelNotes(navigation: ZettelNavigation(database: navigation.database) { request($0) },
                                   source: .card(card.id)) { count in
                    Text("Linked Zettel Notes (\(count))").font(.subheadline.weight(.medium))
                }
            }
            .alert("Discard unsaved card changes?", isPresented: Binding(
                get: { pending != nil }, set: { if !$0 { pending = nil } }), presenting: pending
            ) { destination in
                Button("Keep Editing", role: .cancel) {}
                Button("Discard and Open Notes", role: .destructive) { open(destination) }
            }
        }
    }

    private func request(_ destination: ZettelDestination) {
        if hasEdits() { pending = destination } else { open(destination) }
    }
}
