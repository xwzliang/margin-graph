#if os(macOS)
import MarginGraphCore
#endif
import SwiftUI

struct ReferenceEntryEditor: View {
    @Environment(\.dismiss) private var dismiss
    @FocusState private var focus: EditorFocus?
    @State var draft: BibTeXEntryDraft
    let isEditing: Bool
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

    private let nameWidth: CGFloat = 132
    #if os(iOS)
    @State private var preview: BibTeXEntry?
    private let removeHeight: CGFloat = 44
    private let removeWidth: CGFloat = 44
    private var locksKey: Bool { false } // A notebook stores an independent copy.
    #else
    private let removeHeight: CGFloat = 22
    private let removeWidth: CGFloat = 28
    private var locksKey: Bool { isEditing }
    #endif

    var body: some View {
        #if os(iOS)
        GeometryReader { space in
            editor(short: space.size.height < 290 && space.size.width >= 500)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        #else
        editor(short: false)
        #endif
    }

    private func editor(short: Bool) -> some View {
        VStack(alignment: .leading, spacing: short ? 4 : 14) {
            #if os(macOS)
            Text(isEditing ? "Edit Reference" : "Add Reference")
                .font(.headline)
            header
            #endif
            fieldList(short: short)
            if let error {
                Label(error, systemImage: "exclamationmark.circle")
                    .font(.callout)
                    .foregroundStyle(.red)
            }
            Divider()
            HStack {
                #if os(iOS)
                if short { addButton }
                Button("BibTeX preview") {
                    do {
                        preview = try draft.entry()
                        error = nil
                    } catch { self.error = error.localizedDescription }
                }
                #endif
                Spacer()
                Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction)
                Button("Save Entry", action: saveDraft)
                    .keyboardShortcut(.defaultAction)
            }
        }
        .textFieldStyle(.roundedBorder)
        .padding(short ? 6 : 20)
        #if os(iOS)
        .frame(maxWidth: 630)
        .navigationTitle(isEditing ? "Edit Reference" : "Add Reference")
        .navigationBarTitleDisplayMode(.inline)
        .navigationBarBackButtonHidden()
        .textInputAutocapitalization(.never)
        .autocorrectionDisabled()
        .buttonStyle(.bordered)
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
                    ReferenceFieldPicker(draft: draft, short: short, add: addField) {
                        isChoosingField = false
                        focus = .addField
                    }
                    .frame(maxWidth: short ? 610 : 470, maxHeight: 390)
                    .background(.background, in: RoundedRectangle(cornerRadius: 12))
                    .overlay {
                        RoundedRectangle(cornerRadius: 12)
                            .strokeBorder(Color.secondary.opacity(0.25))
                            .allowsHitTesting(false)
                    }
                    .shadow(radius: 8, y: 3)
                    .padding(8)
                }
            }
        }
        .disabled(busy)
        .interactiveDismissDisabled(busy || isChoosingField)
    }

    private var header: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(alignment: .top, spacing: 14) {
                VStack(alignment: .leading, spacing: 5) {
                    Text("Entry type").font(.caption.weight(.medium))
                    TextField("book", text: $draft.type)
                        .accessibilityLabel("Entry type")
                }
                .frame(width: nameWidth)
                VStack(alignment: .leading, spacing: 5) {
                    Text("Citation key").font(.caption.weight(.medium))
                    if locksKey {
                        Text(draft.key)
                            .font(.system(.body, design: .monospaced))
                            .textSelection(.enabled)
                            .lineLimit(1)
                            .truncationMode(.middle)
                            .padding(.vertical, 3)
                            .accessibilityLabel("Citation key, \(draft.key)")
                    } else {
                        TextField("e.g. Snyder_2005_SaveTheCat", text: $draft.key)
                            .accessibilityLabel("Citation key")
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            Divider()
            HStack(spacing: 10) {
                Text("Field").frame(width: nameWidth, alignment: .leading)
                Text("Value")
                Spacer()
            }
            .font(.caption.weight(.medium))
            .foregroundStyle(.secondary)
        }
    }

    private func fieldList(short: Bool) -> some View {
        ScrollViewReader { scroll in
            VStack(alignment: .leading, spacing: 10) {
                ScrollView {
                    VStack(spacing: 9) {
                        #if os(iOS)
                        header
                        #endif
                        ForEach($draft.fields) { $field in
                            HStack(alignment: .top, spacing: 10) {
                                TextField("Field name", text: $field.name)
                                    .accessibilityLabel("Field name")
                                    .focused($focus, equals: .fieldName(field.id))
                                    .frame(width: nameWidth)
                                valueEditor($field)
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
                    .padding(.trailing, 8)
                    .padding(.vertical, 2)
                }
                #if os(iOS)
                .scrollDismissesKeyboard(.interactively)
                #endif
                .onChange(of: addedFieldID) { _, id in
                    if let id { scroll.scrollTo(id, anchor: .bottom) }
                }

                if !short {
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
                    #if os(macOS)
                    dismiss()
                    #endif
                } catch {
                    self.error = error.localizedDescription
                }
            }
        } catch {
            self.error = error.localizedDescription
        }
    }
}
