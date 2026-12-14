#if os(macOS)
import MarginGraphCore
#endif
import SwiftUI

struct ReferenceFieldPicker: View {
    let draft: BibTeXEntryDraft
    let short: Bool
    let notebookCopy: Bool
    let add: (String) -> Void
    let cancel: () -> Void

    @State private var query = ""
    @State private var selection: String?
    @FocusState private var isSearchFocused: Bool
    #if os(iOS)
    @ScaledMetric(relativeTo: .body) private var textSize: CGFloat = 13
    private let spacing: CGFloat = 0
    #else
    private let spacing: CGFloat = 10
    #endif

    var body: some View {
        let suggestions = draft.fieldSuggestions(matching: query).filter { accepts($0.name) }
        let customName = customChoice(excluding: suggestions)
        let choices = suggestions.map(\.name) + [customName].compactMap { $0 }
        let entryType = draft.type.trimmingCharacters(in: .whitespacesAndNewlines)
        let selected = selection.flatMap { choices.contains($0) ? $0 : nil }
            ?? preferredChoice(suggestions: suggestions, customName: customName)

        let actions = HStack {
            if !short { Spacer() }
            Button("Cancel", action: cancel).keyboardShortcut(.cancelAction)
            Button("Add Field") { if let selected { add(selected) } }
                #if os(iOS)
                .buttonStyle(ShelfButtonStyle(kind: .prominent, compact: true))
                #endif
                .accessibilityIdentifier("confirm-reference-field")
                .keyboardShortcut(.defaultAction)
                .disabled(selected == nil)
        }

        return VStack(alignment: .leading, spacing: short ? 3 : spacing) {
            if !short {
                Text(entryType.isEmpty ? "Add Field" : "Add Field to @\(entryType)")
                    #if os(iOS)
                    .bold()
                    #else
                    .font(.headline)
                    #endif
                    .lineLimit(1)
            }
            HStack {
                ReferenceSearchBar(text: $query, focus: $isSearchFocused, compactBorder: true) {
                    TextField("Search fields or enter a custom name", text: $query)
                        .onKeyPress(.downArrow) { moveSelection(from: selected, by: 1, choices: choices) }
                        .onKeyPress(.upArrow) { moveSelection(from: selected, by: -1, choices: choices) }
                        .onSubmit { if let selected { add(selected) } }
                }
                if short { actions }
            }

            if choices.isEmpty {
                Text(emptyMessage)
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                ScrollViewReader { scroll in
                    List(selection: Binding(get: { selected }, set: { selection = $0 })) {
                        ForEach(suggestions) { field in
                            suggestion(field)
                            .tag(field.name)
                            .id(field.name)
                        }
                        if let customName {
                            Label("Add custom field “\(customName)”", systemImage: "plus")
                                .tag(customName)
                                .id(customName)
                        }
                    }
                    #if os(macOS)
                    .listStyle(.bordered)
                    #else
                    .listStyle(.plain)
                    .overlay { Rectangle().strokeBorder(Color(uiColor: .separator), lineWidth: 0.5).allowsHitTesting(false) }
                    .scrollDismissesKeyboard(.interactively)
                    #endif
                    .onChange(of: selected) { _, name in
                        if let name { scroll.scrollTo(name) }
                    }
                }
            }

            if !short { actions }
        }
        #if os(iOS)
        .padding([.horizontal, .top], short ? 4 : 18)
        .padding(.bottom, short ? 4 : 6)
        .textInputAutocapitalization(.never)
        .autocorrectionDisabled()
        .font(.system(size: textSize))
        .buttonStyle(ShelfButtonStyle())
        #else
        .padding(short ? 4 : 18)
        .defaultFocus($isSearchFocused, true, priority: .userInitiated)
        #endif
        .task {
            await Task.yield()
            if !Task.isCancelled { isSearchFocused = true }
        }
        .onChange(of: query) { selection = nil }
    }

    private func suggestion(_ field: BibTeXFieldSuggestion) -> some View {
        #if os(iOS)
        let name = Text(field.name).font(.system(size: textSize, design: .monospaced))
        let detail = field.label.map { Text($0).font(.system(size: textSize)).foregroundStyle(.secondary) }
        return ViewThatFits(in: .horizontal) {
            HStack(spacing: 10) { name; detail }
            VStack(alignment: .leading, spacing: 3) { name; detail }
        }
        .accessibilityElement(children: .combine)
        .listRowInsets(EdgeInsets(top: 4, leading: 7, bottom: 4, trailing: 7))
        #else
        return HStack(spacing: 10) {
            Text(field.name).font(.system(.body, design: .monospaced))
            if let label = field.label { Text(label).foregroundStyle(.secondary) }
        }
        #endif
    }

    private func preferredChoice(suggestions: [BibTeXFieldSuggestion], customName: String?) -> String? {
        let name = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty else { return nil }
        // A native list can clear its selection when search changes the set of rows.
        return suggestions.first { $0.name.caseInsensitiveCompare(name) == .orderedSame }?.name
            ?? suggestions.first?.name ?? customName
    }

    private func accepts(_ name: String) -> Bool {
        !notebookCopy || name.lowercased() != "file"
    }

    private func customChoice(excluding suggestions: [BibTeXFieldSuggestion]) -> String? {
        guard let name = try? draft.fieldNameForAddition(query), accepts(name),
              !suggestions.contains(where: { $0.name.caseInsensitiveCompare(name) == .orderedSame }) else { return nil }
        return name
    }

    private var emptyMessage: String {
        if query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            return "All suggested fields are already in this entry."
        }
        do {
            let name = try draft.fieldNameForAddition(query)
            if !accepts(name) { return "Notebook citations omit attachment paths." }
            return "No matching fields."
        } catch {
            return error.localizedDescription
        }
    }

    private func moveSelection(from selected: String?, by offset: Int, choices: [String]) -> KeyPress.Result {
        guard !choices.isEmpty else { return .ignored }
        if let selected, let index = choices.firstIndex(of: selected) {
            self.selection = choices[min(max(index + offset, 0), choices.count - 1)]
        } else {
            selection = offset > 0 ? choices.first : choices.last
        }
        return .handled
    }
}
