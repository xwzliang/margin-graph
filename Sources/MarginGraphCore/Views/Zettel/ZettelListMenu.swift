import SwiftUI

enum NotesMenu { case tags, sort, addTag }

struct NotesMenuAnchor: PreferenceKey {
    static var defaultValue: Anchor<CGRect>? { nil }
    static func reduce(value: inout Anchor<CGRect>?, nextValue: () -> Anchor<CGRect>?) {
        value = nextValue() ?? value
    }
}

struct ZettelListMenu: View {
    let store: ZettelWorkspaceStore
    let menu: NotesMenu
    let height: CGFloat
    let dismiss: () -> Void
    @State private var catalog: [VaultTag]?
    @State private var query = ""
    @ScaledMetric(relativeTo: .callout) private var fieldHeight: CGFloat = 44
    @FocusState private var focused: Bool

    var body: some View {
        Group {
            if menu == .sort {
                ScrollView {
                    VStack(spacing: 0) {
                        ForEach(NotesSort.allCases, id: \.self) { order in
                            Button {
                                store.order(by: order)
                                dismiss()
                            } label: {
                                HStack {
                                    Text(order.rawValue)
                                    Spacer()
                                    if store.sort == order { Image(systemName: "checkmark") }
                                }.padding(.horizontal, 12).frame(minHeight: 44).contentShape(Rectangle())
                            }.buttonStyle(.plain).accessibilityAddTraits(store.sort == order ? .isSelected : [])
                        }
                    }
                }.frame(height: min(CGFloat(NotesSort.allCases.count) * 44, max(0, height - 12)))
            } else {
                tagPicker
            }
        }
        .scrollBounceBehavior(.basedOnSize)
        .padding(6)
        .font(.callout.weight(.medium))
        .foregroundStyle(MarginNoteTheme.Notes.teal)
        .accessibilityAddTraits(.isModal)
        .accessibilityAction(.escape, dismiss)
        .task(id: store.graphRevision) {
            guard menu != .sort else { return }
            #if os(macOS)
            focused = true
            #else
            focused = menu == .addTag
            #endif
            do { catalog = try await store.database.zettelRead { try $0.vaultTags() } }
            catch { if !Task.isCancelled { dismiss(); store.error = error.localizedDescription } }
        }
    }

    private var tagPicker: some View {
        let adding = menu == .addTag
        let matches = VaultTag.matching(catalog ?? [], query: query,
                                        excluding: adding ? store.draft?.note.tags ?? [] : nil)
        return VStack(spacing: 0) {
            HStack(spacing: 5) {
                Image(systemName: adding ? "number" : "magnifyingglass").foregroundStyle(.secondary)
                TextField(adding ? "Add tag" : "Find tag", text: $query)
                    .textFieldStyle(.plain).focused($focused)
                    .autocorrectionDisabled()
                    #if os(iOS)
                    .textInputAutocapitalization(.never)
                    #endif
                    #if os(macOS)
                    .onExitCommand(perform: dismiss)
                    #endif
                    .onSubmit {
                        if adding { choose(query) }
                        else if let first = matches.first { choose(first.name) }
                    }
                if adding {
                    ZettelTool("Apply Tag", "checkmark") { choose(query) }
                        .disabled(VaultTag.clean(query).isEmpty)
                }
            }.padding(.horizontal, 10).frame(height: max(44, fieldHeight))
            Divider()
            ScrollView {
                LazyVStack(spacing: 0) {
                    if catalog == nil { ProgressView().padding(8) }
                    else if matches.isEmpty {
                        Text(adding ? "Enter a new tag" : "No matching tags").foregroundStyle(.secondary)
                            .font(.callout).frame(minHeight: 44)
                    }
                    ForEach(matches) { tag in
                        Button { choose(tag.name) } label: {
                            HStack {
                                Text("#" + tag.name).lineLimit(1)
                                Spacer()
                                if !adding && store.tag == tag.name { Image(systemName: "checkmark") }
                                Text("\(tag.count)").font(.caption.monospacedDigit()).foregroundStyle(.secondary)
                            }.padding(.horizontal, 10).frame(minHeight: 44).contentShape(Rectangle())
                        }.buttonStyle(.plain)
                            .accessibilityLabel("#" + tag.name)
                            .accessibilityValue(tag.count == 1 ? "1 note" : "\(tag.count) notes")
                            .accessibilityAddTraits(!adding && store.tag == tag.name ? .isSelected : [])
                            .accessibilityIdentifier((adding ? "suggest." : "filter.") + tag.name)
                    }
                }
            }.frame(height: min(max(0, height - max(44, fieldHeight) - 14), 44 * CGFloat(min(7, max(matches.count, 1)))))
        }
    }

    private func choose(_ value: String) {
        let name = VaultTag.clean(value)
        guard !name.isEmpty else { return }
        if menu == .addTag, let draft = store.draft {
            draft.newTag = catalog?.first { $0.name.caseInsensitiveCompare(name) == .orderedSame }?.name ?? name
            draft.addTag()
        } else if menu == .tags {
            store.filter(tag: name)
        }
        dismiss()
    }
}
