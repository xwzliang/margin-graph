#if os(macOS)
import MarginGraphCore
#endif
import SwiftUI

struct ReferenceEntryEditor: View {
    @Environment(\.dismiss) private var dismiss
    @FocusState private var focus: EditorFocus?
    @State var draft: BibTeXEntryDraft
    let isEditing: Bool
    var notebookCopy = false
    let save: (BibTeXEntry) async throws -> Void
    @State private var error: String?
    @State private var busy = false
    @State private var isChoosingField = false
    @State private var addedFieldID: UUID?
    private enum EditorFocus: Hashable {
        case fieldName(UUID)
        case fieldValue(UUID)
        case addField
    }

    private struct Layout {
        var short = false
        var stacked = false
        var nameWidth: CGFloat = 132
        var inset: CGFloat = 20
        func columns<Content: View>(spacing: CGFloat, @ViewBuilder content: () -> Content) -> some View {
            let layout = stacked ? AnyLayout(VStackLayout(alignment: .leading, spacing: 4))
                                 : AnyLayout(HStackLayout(alignment: .top, spacing: spacing))
            return layout(content)
        }
    }
    #if os(iOS)
    @ScaledMetric(relativeTo: .footnote) private var fieldSize: CGFloat = 13
    @State private var preview: BibTeXEntry?
    private let rowSpacing: CGFloat = 0
    private let removeHeight: CGFloat = 44
    private let removeWidth: CGFloat = 44
    #else
    private let rowSpacing: CGFloat = 9
    private let removeHeight: CGFloat = 22
    private let removeWidth: CGFloat = 28
    #endif

    var body: some View {
        #if os(iOS)
        GeometryReader { space in
            let width = min(space.size.width, 630)
            let short = space.size.height < 310
            let inset: CGFloat = short ? 6 : width < 420 ? 12 : 20
            let available = max(0, width - 2 * inset - removeWidth - 20)
            // Keep the Mac name column when a useful value column fits beside it.
            // AnyLayout preserves the field and its focus as the columns stack.
            let nameWidth = min(132, available * 0.4)
            let layout = Layout(short: short, stacked: nameWidth < 6 * fieldSize ||
                                available - nameWidth < 10 * fieldSize, nameWidth: nameWidth, inset: inset)
            editor(layout)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .toolbar(.hidden, for: .navigationBar)
        .background(.background)
        #else
        editor(Layout())
        #endif
    }

    private func editor(_ layout: Layout) -> some View {
        let short = layout.short
        return VStack(alignment: .leading, spacing: short ? 4 : 14) {
            if !short {
                Text(isEditing ? "Edit Reference" : "Add Reference")
                    .font(.headline)
                    .accessibilityAddTraits(.isHeader)
            }
            #if os(macOS)
            header(layout)
            #endif
            fieldList(layout)
            if let error {
                Label(error, systemImage: "exclamationmark.circle")
                    .font(.callout)
                    .foregroundStyle(.red)
            }
            Divider()
            #if os(iOS)
            ViewThatFits(in: .horizontal) {
                footer(short: short).labelStyle(.titleOnly)
                footer(short: short).labelStyle(.iconOnly)
            }
            #else
            HStack {
                Spacer()
                Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction)
                Button("Save Entry", action: saveDraft)
                    .keyboardShortcut(.defaultAction)
            }
            #endif
        }
        #if os(macOS)
        .textFieldStyle(.roundedBorder)
        #endif
        .padding(layout.inset)
        #if os(iOS)
        .frame(maxWidth: 630)
        .font(.footnote)
        .textInputAutocapitalization(.never)
        .autocorrectionDisabled()
        .buttonStyle(ShelfButtonStyle())
        .sheet(item: $preview) { entry in
            NavigationStack {
                ScrollView {
                    Text(entry.source)
                        .font(.system(.footnote, design: .monospaced))
                        .textSelection(.enabled).padding()
                }
                .navigationTitle("BibTeX preview")
                .navigationBarTitleDisplayMode(.inline)
                .toolbar { Button("Done") { preview = nil } }
            }
        }
        #else
        .frame(width: 630, height: 530)
        #endif
        .disabled(isChoosingField)
        .accessibilityHidden(isChoosingField)
        .overlay {
            if isChoosingField {
                ZStack {
                    Rectangle().fill(.black.opacity(0.14))
                        .accessibilityHidden(true)
                    ReferenceFieldPicker(draft: draft, short: short, notebookCopy: notebookCopy, add: addField) {
                        isChoosingField = false
                        focus = .addField
                    }
                    .frame(maxWidth: short ? 610 : 470, maxHeight: 390)
                    .background {
                        RoundedRectangle(cornerRadius: 12).fill(.background).shadow(radius: 8, y: 3)
                    }
                    .overlay {
                        RoundedRectangle(cornerRadius: 12)
                            .strokeBorder(Color.secondary.opacity(0.25))
                            .allowsHitTesting(false)
                    }
                    .padding(8)
                }
            }
        }
        .disabled(busy)
        .interactiveDismissDisabled(busy || isChoosingField)
    }

    #if os(iOS)
    private func footer(short: Bool) -> some View {
        HStack(spacing: 8) {
            if short { addButton }
            Button("BibTeX preview", systemImage: "doc.text.magnifyingglass") {
                do {
                    preview = try draft.entry()
                    error = nil
                } catch { self.error = error.localizedDescription }
            }
            Spacer(minLength: 0)
            Button("Cancel", systemImage: "xmark") { dismiss() }.keyboardShortcut(.cancelAction)
            Button("Save Entry", systemImage: "checkmark", action: saveDraft)
                .buttonStyle(ShelfButtonStyle(kind: .prominent, compact: true))
                .keyboardShortcut(.defaultAction)
        }
    }
    #endif

    private func header(_ layout: Layout) -> some View {
        VStack(alignment: .leading, spacing: 14) {
            layout.columns(spacing: 14) {
                VStack(alignment: .leading, spacing: 5) {
                    Text("Entry type").font(.caption.weight(.medium))
                    TextField("book", text: $draft.type)
                        .accessibilityLabel("Entry type")
                        #if os(iOS)
                        .referenceInput()
                        #endif
                }
                .frame(width: layout.stacked ? nil : layout.nameWidth)
                VStack(alignment: .leading, spacing: 5) {
                    Text("Citation key").font(.caption.weight(.medium))
                    if isEditing && !notebookCopy {
                        Text(draft.key)
                            .font(.system(.body, design: .monospaced))
                            .textSelection(.enabled)
                            .lineLimit(1)
                            .truncationMode(.middle)
                            .frame(minHeight: removeHeight)
                            .accessibilityLabel("Citation key, \(draft.key)")
                    } else {
                        TextField("e.g. Snyder_2005_SaveTheCat", text: $draft.key)
                            .accessibilityLabel("Citation key")
                            #if os(iOS)
                            .referenceInput()
                            #endif
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            Divider()
            if !layout.stacked {
                HStack(spacing: 10) {
                    Text("Field").frame(width: layout.nameWidth, alignment: .leading)
                    Text("Value")
                    Spacer()
                }
                .font(.caption.weight(.medium))
                .foregroundStyle(.secondary)
            }
        }
    }

    private func fieldList(_ layout: Layout) -> some View {
        ScrollViewReader { scroll in
            VStack(alignment: .leading, spacing: 10) {
                ScrollView {
                    VStack(spacing: rowSpacing) {
                        #if os(iOS)
                        header(layout).padding(.bottom, 6)
                        #endif
                        ForEach($draft.fields) { $field in
                            HStack(alignment: .top, spacing: 10) {
                                layout.columns(spacing: 10) {
                                    TextField("Field name", text: $field.name)
                                        .accessibilityLabel("Field name")
                                        .focused($focus, equals: .fieldName(field.id))
                                        #if os(iOS)
                                        .referenceInput()
                                        #endif
                                        .frame(width: layout.stacked ? nil : layout.nameWidth)
                                    valueEditor($field)
                                }
                                Button {
                                    let id = field.id
                                    draft.fields.removeAll { $0.id == id }
                                } label: {
                                    Image(systemName: "minus.circle")
                                        .frame(width: removeWidth, height: removeHeight)
                                        .contentShape(Rectangle())
                                }
                                .buttonStyle(.plain)
                                .foregroundStyle(.secondary)
                                .accessibilityLabel(field.name.isEmpty ? "Remove field" : "Remove \(field.name)")
                                .help(field.name.isEmpty ? "Remove field" : "Remove \(field.name)")
                            }
                            .id(field.id)
                        }
                    }
                    #if os(macOS)
                    .padding(.trailing, 8)
                    #endif
                    .padding(.vertical, 2)
                }
                #if os(iOS)
                .scrollDismissesKeyboard(.interactively)
                .accessibilityIdentifier("reference-fields")
                #endif
                .onChange(of: addedFieldID) { _, id in
                    if let id { scroll.scrollTo(id, anchor: .bottom) }
                }

                if !layout.short {
                    addButton.frame(maxWidth: .infinity, alignment: .leading)
                }
            }
        }
        .frame(maxHeight: .infinity)
    }

    private var addButton: some View {
        Button {
            focus = nil
            isChoosingField = true
        } label: {
            Label("Add Field", systemImage: "plus")
        }
        .focusable()
        .focused($focus, equals: .addField)
    }

    private func addField(_ name: String) {
        guard isChoosingField else { return }
        let field = BibTeXEntryDraft.Field(name: name)
        draft.fields.append(field)
        addedFieldID = field.id
        isChoosingField = false
        #if os(iOS)
        focus = .fieldValue(field.id)
        #endif
        error = nil
    }

    private func valueEditor(_ field: Binding<BibTeXEntryDraft.Field>) -> some View {
        let id = field.wrappedValue.id
        let label = field.wrappedValue.name
        #if os(iOS)
        return TextField("Optional", text: field.value, axis: .vertical)
            .lineLimit(1...5)
            .focused($focus, equals: .fieldValue(id))
            .referenceInput()
            .accessibilityIdentifier("citation-field-" + label)
            .accessibilityLabel(label.isEmpty ? "Field value" : label + " value")
        #else
        let focused = focus == .fieldValue(id)

        // Measure wrapped text without letting the editor grow beyond five lines.
        return Text(field.wrappedValue.value + "\u{200B}")
            .lineLimit(1...5)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, 6)
            .padding(.vertical, 4)
            .hidden()
            .accessibilityHidden(true)
            .overlay {
                TextEditor(text: field.value)
                    .scrollContentBackground(.hidden)
                    .padding(.vertical, 1)
                    .focused($focus, equals: .fieldValue(id))
                    .task {
                        guard addedFieldID == id else { return }
                        await Task.yield()
                        guard !Task.isCancelled, addedFieldID == id else { return }
                        focus = .fieldValue(id)
                        addedFieldID = nil
                    }
                    .accessibilityLabel(label.isEmpty ? "Field value" : "\(label) value")
                    .onKeyPress(.tab, phases: .down) { press in
                        if press.modifiers.contains(.shift) {
                            focus = .fieldName(id)
                        } else if let next = draft.fields.drop(while: { $0.id != id }).dropFirst().first {
                            focus = .fieldName(next.id)
                        } else {
                            focus = .addField
                        }
                        return .handled
                    }
            }
            .background(.background, in: RoundedRectangle(cornerRadius: 5))
            .overlay {
                RoundedRectangle(cornerRadius: 5)
                    .strokeBorder(focused ? Color.accentColor : Color.secondary.opacity(0.25), lineWidth: focused ? 2 : 1)
                    .allowsHitTesting(false)
            }
            .font(.body)
        #endif
    }

    private func saveDraft() {
        do {
            let entry = try draft.entry()
            error = nil
            busy = true
            Task {
                defer { busy = false }
                do {
                    try await save(entry)
                    if !notebookCopy { dismiss() }
                } catch {
                    self.error = error.localizedDescription
                }
            }
        } catch {
            self.error = error.localizedDescription
        }
    }
}

#if os(iOS)
private extension View {
    // UIKit gives single-line and expanding fields different rounded border heights.
    func referenceInput() -> some View {
        textFieldStyle(.plain)
            .padding(.horizontal, 6)
            .padding(.vertical, 4)
            .frame(minHeight: 32)
            .overlay {
                RoundedRectangle(cornerRadius: 5)
                    .strokeBorder(Color.secondary.opacity(0.32))
                    .allowsHitTesting(false)
            }
            .frame(minHeight: 44)
    }
}
#endif
