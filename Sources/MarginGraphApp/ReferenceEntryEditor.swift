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
        case type
        case key
        case fieldName(UUID)
        case fieldValue(UUID)
        case addField
    }

    static let panelSize = CGSize(width: 630, height: 530)

    struct Layout {
        var short = false
        var stacked = false
        var nameWidth: CGFloat = 132
        var inlineLabels = false
        var typeWidth: CGFloat = 132
        var inset: CGFloat = 20
        #if os(iOS)
        var pinHeader = false
        var keyExample: String
        let sectionSpacing: CGFloat = 3
        let labelSpacing: CGFloat = -5
        let removeSpacing: CGFloat = 2
        var top: CGFloat { short ? 4 : 20 }
        var bottom: CGFloat { short ? 4 : 8 }

        init(size: CGSize, font: CGFloat) {
            short = size.height < 310
            // Leave 10 points between columns and another 46 for the minus
            // button. Its 44-point tap area extends into the Mac trailing gap.
            inset = size.width >= 132 + 10 * font + 56 + 40 ? 20 : 12
            let available = max(0, size.width - 2 * inset - 56)
            nameWidth = min(132, max(0, available - 10 * font))
            stacked = nameWidth < 6 * font
            pinHeader = !stacked && size.height >= 450
            // A landscape keyboard can leave just 99 points for the form.
            // Fit the metadata and the first field into two 44-point rows.
            let labelWidth = 6 * font
            let columns = size.width - 2 * inset - 14
            inlineLabels = short && !stacked && columns >= nameWidth + 2 * labelWidth + 8 * font
            typeWidth = nameWidth + (inlineLabels ? labelWidth : 0)
            let keyWidth = stacked ? size.width - 2 * inset : columns - typeWidth - (inlineLabels ? labelWidth : 0)
            keyExample = keyWidth >= 15 * font ? "e.g. Snyder_2005_SaveTheCat" : "e.g. Snyder_2005"
        }
        #else
        let keyExample = "e.g. Snyder_2005_SaveTheCat"
        let sectionSpacing: CGFloat = 14
        let labelSpacing: CGFloat = 5
        let removeSpacing: CGFloat = 10
        var top: CGFloat { inset }
        var bottom: CGFloat { inset }
        #endif

        func labeledInput<Content: View>(@ViewBuilder content: () -> Content) -> some View {
            let layout = inlineLabels ? AnyLayout(HStackLayout(spacing: 6))
                                      : AnyLayout(VStackLayout(alignment: .leading, spacing: labelSpacing))
            return layout(content)
        }

        func columns<Content: View>(spacing: CGFloat, @ViewBuilder content: () -> Content) -> some View {
            let layout = stacked ? AnyLayout(VStackLayout(alignment: .leading, spacing: 4))
                                 : AnyLayout(HStackLayout(alignment: .top, spacing: spacing))
            return layout(content)
        }
    }
    #if os(iOS)
    @ScaledMetric(relativeTo: .body) private var fieldSize: CGFloat = 13
    @ScaledMetric(relativeTo: .caption) private var captionSize: CGFloat = 10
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
        if notebookCopy {
            // Independent notebook copies already have a navigation container.
            mobileForm.toolbar(.hidden, for: .navigationBar).background(.background)
        } else {
            mobileForm
                .clipShape(RoundedRectangle(cornerRadius: 14))
                .referencePanel()
                .padding(8)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .referenceBackdrop {
                    if isChoosingField { isChoosingField = false }
                    else if !busy { dismiss() }
                }
        }
        #else
        editor(Layout())
        #endif
    }

    #if os(iOS)
    private var mobileForm: some View {
        GeometryReader { bounds in
            editor(Layout(size: bounds.size, font: fieldSize))
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .frame(maxWidth: Self.panelSize.width, maxHeight: Self.panelSize.height)
    }
    private var captionFont: Font { .system(size: captionSize, weight: .medium) }
    #else
    private var captionFont: Font { .caption.weight(.medium) }
    #endif

    private func editor(_ layout: Layout) -> some View {
        let short = layout.short
        return VStack(alignment: .leading, spacing: layout.sectionSpacing) {
            if !short {
                Text(isEditing ? "Edit Reference" : "Add Reference")
                    #if os(iOS)
                    .bold()
                    .padding(.bottom, 11)
                    #else
                    .font(.headline)
                    #endif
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
        .padding(.horizontal, layout.inset)
        .padding(.top, layout.top)
        .padding(.bottom, layout.bottom)
        #if os(iOS)
        .font(.system(size: fieldSize))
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
        .frame(width: Self.panelSize.width, height: Self.panelSize.height)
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
        VStack(alignment: .leading, spacing: layout.sectionSpacing) {
            layout.columns(spacing: 14) {
                layout.labeledInput {
                    Text("Entry type").font(captionFont)
                    TextField("book", text: $draft.type)
                        .accessibilityLabel("Entry type")
                        #if os(iOS)
                        .referenceInput(focus: $focus, target: .type)
                        #endif
                }
                .frame(width: layout.stacked ? nil : layout.typeWidth)
                layout.labeledInput {
                    Text("Citation key").font(captionFont)
                    if isEditing && !notebookCopy {
                        Text(draft.key)
                            #if os(iOS)
                            .font(.system(size: fieldSize, design: .monospaced))
                            #else
                            .font(.system(.body, design: .monospaced))
                            #endif
                            .textSelection(.enabled)
                            .lineLimit(1)
                            .truncationMode(.middle)
                            .frame(minHeight: removeHeight)
                            .accessibilityLabel("Citation key, \(draft.key)")
                    } else {
                        TextField(layout.keyExample, text: $draft.key)
                            .accessibilityLabel("Citation key")
                            #if os(iOS)
                            .referenceInput(focus: $focus, target: .key)
                            #endif
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            Divider()
            if !layout.stacked && !layout.short {
                HStack(spacing: 10) {
                    Text("Field").frame(width: layout.nameWidth, alignment: .leading)
                    Text("Value")
                    Spacer()
                }
                .font(captionFont)
                .foregroundStyle(.secondary)
                #if os(iOS)
                .padding(.top, 11)
                #endif
            }
        }
    }

    private func fieldList(_ layout: Layout) -> some View {
        ScrollViewReader { scroll in
            VStack(alignment: .leading, spacing: 10) {
                ScrollView {
                    #if os(iOS)
                    // A taller stacked header can push the active row out of
                    // a lazy section during rotation. Keep the inputs mounted.
                    VStack(spacing: 0) {
                        header(layout)
                            .padding(.bottom, layout.inlineLabels ? 3 : 6)
                            .background(Color(uiColor: .systemBackground))
                            .visualEffect { content, geometry in
                                let top = geometry.frame(in: .scrollView).minY
                                return content.offset(y: layout.pinHeader ? max(0, -top) : 0)
                            }
                            .zIndex(1)
                            .id("reference-header")
                        fieldRows(layout)
                    }
                    #else
                    fieldRows(layout)
                    #endif
                }
                #if os(iOS)
                .scrollDismissesKeyboard(.interactively)
                .accessibilityIdentifier("reference-fields")
                .onGeometryChange(for: CGSize.self) { $0.size } action: { _ in
                    revealFocus(in: scroll, layout: layout)
                }
                // UIKit may finish changing the keyboard inset after SwiftUI
                // has resized the form, without sending another focus event.
                .onReceive(NotificationCenter.default.publisher(for: UIResponder.keyboardDidChangeFrameNotification)) { _ in
                    revealFocus(in: scroll, layout: layout)
                }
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

    #if os(iOS)
    private func revealFocus(in scroll: ScrollViewProxy, layout: Layout) {
        switch focus {
        case .fieldName, .fieldValue:
            if let focus { scroll.scrollTo(focus, anchor: layout.pinHeader ? .bottom : .center) }
        case .type, .key:
            scroll.scrollTo("reference-header", anchor: .top)
        default: break
        }
    }
    #endif

    private func fieldRows(_ layout: Layout) -> some View {
        VStack(spacing: rowSpacing) {
            ForEach($draft.fields) { $field in
                HStack(alignment: .top, spacing: layout.removeSpacing) {
                    layout.columns(spacing: 10) {
                        TextField("Field name", text: $field.name)
                            .accessibilityLabel("Field name")
                            #if os(iOS)
                            .referenceInput(focus: $focus, target: .fieldName(field.id))
                            #else
                            .focused($focus, equals: .fieldName(field.id))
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
                    .hoverHint(field.name.isEmpty ? "Remove field" : "Remove \(field.name)")
                }
                .id(field.id)
            }
        }
        #if os(macOS)
        .padding(.trailing, 8)
        #endif
        .padding(.vertical, 2)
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
        return TextField("", text: field.value, axis: .vertical)
            .lineLimit(1...5)
            .referenceInput(focus: $focus, target: .fieldValue(id), multiline: true)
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
    func referenceInput<T: Hashable>(focus: FocusState<T?>.Binding, target: T, multiline: Bool = false) -> some View {
        let active = focus.wrappedValue == target
        return textFieldStyle(.plain)
            .focused(focus, equals: target)
            .padding(.horizontal, multiline ? 6 : 10)
            .padding(.vertical, multiline ? 4 : 3)
            .frame(minHeight: multiline ? 24 : 22)
            .overlay {
                RoundedRectangle(cornerRadius: 5)
                    .strokeBorder(active ? ShelfButtonStyle.blue : Color.secondary.opacity(0.28),
                                  lineWidth: active ? 2 : 0.75)
                    .allowsHitTesting(false)
            }
            .frame(minHeight: 44)
            .contentShape(Rectangle())
            .onTapGesture { focus.wrappedValue = target }
            .id(target)
    }
}
#endif
