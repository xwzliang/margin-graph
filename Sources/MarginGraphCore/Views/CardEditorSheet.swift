import SwiftUI

enum CardEditorLayout {
    static let plainSize = CGSize(width: 440, height: 520)
    static let richCommentHeight: CGFloat = 330
    static let richSize = CGSize(width: 640, height: 610)
}

public struct CardEditorSheet: View {
    @Environment(\.dismiss) private var dismiss

    @State private var title: String
    @State private var notesText: String
    @State private var richComments: [RichNoteComment]?
    @State private var colorIndex: Int
    @State private var tags: [String]
    @State private var saveError: String?
    @State private var newTagText: String = ""

    public var card: NoteCard
    public var isNewNote: Bool
    public var onSave: (NoteCard) throws -> Void
    public var onDelete: ((UUID) -> Void)?

    public init(
        card: NoteCard,
        isNewNote: Bool = false,
        onSave: @escaping (NoteCard) throws -> Void,
        onDelete: ((UUID) -> Void)? = nil
    ) {
        self.card = card
        self.isNewNote = isNewNote
        self.onSave = onSave
        self.onDelete = onDelete
        _title = State(initialValue: card.title)
        _notesText = State(initialValue: card.notesText)
        _richComments = State(initialValue: RichNoteComment.matching(card.richComments ?? [], in: card.notesText))
        _colorIndex = State(initialValue: card.colorIndex)
        _tags = State(initialValue: card.tags)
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
                    dismiss()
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
                .disabled(isNewNote && title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                    && notesText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 12)
            .background(Color(white: 0.96))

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
                    }

                    // Excerpt (Read-only preview from PDF)
                    if !card.highlightText.isEmpty {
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
                            .overlay(RoundedRectangle(cornerRadius: 6).stroke(Color(white: 0.82), lineWidth: 1))
                        } else {
                            plainNotes
                        }
                        #else
                        plainNotes
                        #endif
                    }

                    CardEditorTags(tags: $tags, input: $newTagText)

                    // Delete Button
                    if let onDelete {
                        Divider()
                            .padding(.top, 10)

                        Button(role: .destructive) {
                            onDelete(card.id)
                            dismiss()
                        } label: {
                            HStack {
                                Image(systemName: "trash")
                                Text("Delete Note Card")
                            }
                            .foregroundStyle(.red)
                        }
                        .buttonStyle(.plain)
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
        .environment(\.colorScheme, .light)
        #endif
        .background(MarginNoteTheme.shelfBackground)
        .alert("Could not save", isPresented: Binding(get: { saveError != nil }, set: { if !$0 { saveError = nil } })) {
            Button("OK") { saveError = nil }
        } message: { Text(saveError ?? "") }
    }

    private var plainNotes: some View {
        TextEditor(text: $notesText)
            .accessibilityLabel("Comments & Notes")
            .font(.system(size: 12))
            .frame(minHeight: 110)
            .padding(4)
            .background(Color.white)
            .overlay(RoundedRectangle(cornerRadius: 6).stroke(Color(white: 0.82), lineWidth: 1))
    }

    private func saveAndDismiss() {
        var updated = card
        updated.title = title
        updated.notesText = notesText
        updated.richComments = richComments
        updated.colorIndex = colorIndex
        updated.tags = CardEditorTags.adding(newTagText, to: tags, commaSeparated: false)
        updated.updatedAt = Date()
        do {
            try onSave(updated)
            dismiss()
        } catch {
            saveError = error.localizedDescription
        }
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
        .accessibilityLabel(MapCardToolbar.colorNames[index])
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

struct CardEditorTags: View {
    @Binding var tags: [String]
    @Binding var input: String
    var acceptsCommaSeparated = false

    static func adding(_ input: String, to tags: [String], commaSeparated: Bool) -> [String] {
        var result = tags
        for raw in commaSeparated ? input.components(separatedBy: ",") : [input] {
            let value = raw.replacingOccurrences(of: "#", with: "").trimmingCharacters(in: .whitespacesAndNewlines)
            if !value.isEmpty && !result.contains(value) { result.append(value) }
        }
        return result
    }

    private func add() {
        tags = Self.adding(input, to: tags, commaSeparated: acceptsCommaSeparated)
        input = ""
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
                            }.buttonStyle(.plain).accessibilityLabel("Remove tag " + tag)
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
        }
    }
}
