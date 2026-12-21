import SwiftUI

public extension View {
    func referenceLookupAlert(isPresented: Binding<Bool>, input: Binding<String>,
                              submit: @escaping (String) -> Void) -> some View {
        alert("Look up a reference", isPresented: isPresented) {
            TextField("DOI, arXiv ID or ISBN", text: input)
                #if os(iOS)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
                #endif
            Button("Cancel", role: .cancel) {}
            Button("Look Up") { submit(input.wrappedValue) }
                .disabled(input.wrappedValue.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
        } message: {
            Text("If no local entry matches, MarginGraph sends the identifier to Crossref, arXiv or Open Library.")
        }
    }

    func isbnLookupAlert(isPresented: Binding<Bool>, isbn: Binding<String>,
                         submit: @escaping (String) -> Void) -> some View {
        alert("Look up a book by ISBN", isPresented: isPresented) {
            TextField("ISBN-10 or ISBN-13", text: isbn)
            Button("Cancel", role: .cancel) {}
            Button("Look Up") { submit(isbn.wrappedValue) }
        } message: {
            Text("MarginGraph sends the ISBN to Open Library to fetch citation details.")
        }
    }
}

public enum ReferenceLayout {
    public static let listFraction: CGFloat = 0.48
    public static let headerInset: CGFloat = 16
    public static let tabSpacing: CGFloat = 6
    public static let searchInset: CGFloat = 12
    public static let actionSpacing: CGFloat = 8
    public static let searchHeight: CGFloat = 22
    public static let searchPrompt = "Search title, author, citation key, or ISBN"
    public static let defaultFilename = "references.bib"

    public static func countLabel(_ count: Int) -> String {
        count == 1 ? "1 reference" : "\(count) references"
    }

    @MainActor public static func emptyWorkspace(showCitations: (() -> Void)? = nil) -> some View {
        ReferencePrompt(title: "No bibliography open", icon: "books.vertical",
                        detail: "Open the .bib files you use in Ebib, or create a bibliography.",
                        showCitations: showCitations)
    }

    @MainActor public static var selectionPrompt: some View {
        ReferencePrompt(title: "Select a reference", icon: "doc.text",
                        detail: "View its BibTeX entry, PDF, mind map, and Org-roam literature note.")
    }
}

private struct ReferencePrompt: View {
    let title: String
    let icon: String
    let detail: String
    var showCitations: (() -> Void)?
    #if os(iOS)
    @ScaledMetric(relativeTo: .title) private var titleSize: CGFloat = 26
    @ScaledMetric(relativeTo: .body) private var detailSize: CGFloat = 13
    #endif

    var body: some View {
        #if os(iOS)
        // UIKit centers ContentUnavailableView across the whole window. Match
        // the Mac prompt's top-leading column, including in split windows.
        ScrollView {
            VStack(spacing: 0) {
                Image(systemName: icon)
                    .font(.system(size: 36))
                    .foregroundStyle(.tertiary)
                    .frame(height: 44)
                    .padding(.bottom, 22)
                    .accessibilityHidden(true)
                Text(title)
                    .font(.system(size: titleSize, weight: .bold))
                    .accessibilityAddTraits(.isHeader)
                Text(detail)
                    .font(.system(size: detailSize))
                    .padding(.top, 10)
                if let showCitations {
                    Button("Notebook citations", action: showCitations)
                        .buttonStyle(ShelfButtonStyle())
                        .padding(.top, 8)
                }
            }
            .foregroundStyle(.secondary)
            .multilineTextAlignment(.center)
            .padding(20)
            .frame(maxWidth: 400)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .scrollBounceBehavior(.basedOnSize)
        #else
        ContentUnavailableView(title, systemImage: icon, description: Text(detail))
        #endif
    }
}

extension BibTeXEntry {
    public func matchesReferenceSearch(_ search: String) -> Bool {
        let query = search.trimmingCharacters(in: .whitespacesAndNewlines)
        return query.isEmpty || [title, author, year, type, key, fields["isbn"] ?? "", fields["doi"] ?? "", fields["eprint"] ?? ""]
            .contains { $0.localizedCaseInsensitiveContains(query) }
    }
}

public struct ReferenceTabLabel: View {
    let name: String
    let selected: Bool

    public init(name: String, selected: Bool) {
        self.name = name
        self.selected = selected
    }

    #if os(iOS)
    private let accent = Color(uiColor: .systemBlue)
    #else
    private let accent = Color.accentColor
    #endif

    public var body: some View {
        Text(name)
            .foregroundStyle(selected ? accent : Color.primary)
            .padding(.horizontal, 9)
            .padding(.vertical, 4)
            .background(selected ? accent.opacity(0.13) : Color.secondary.opacity(0.10),
                        in: RoundedRectangle(cornerRadius: 5))
    }
}

public struct ReferenceEntryDetail<Edits: View, Study: View>: View {
    let entry: BibTeXEntry
    let back: (() -> Void)?
    let edits: Edits
    let study: Study

    public init(entry: BibTeXEntry, back: (() -> Void)? = nil,
                @ViewBuilder edits: () -> Edits, @ViewBuilder study: () -> Study) {
        self.entry = entry
        self.back = back
        self.edits = edits()
        self.study = study()
    }

    public var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 12) {
                #if os(iOS)
                if let back {
                    Button(action: back) { Label("References", systemImage: "chevron.left").frame(minHeight: 44) }
                        .padding(.bottom, -12)
                }
                #endif
                Text(entry.title.isEmpty ? entry.key : entry.title)
                    #if os(iOS)
                    .font(.subheadline.bold())
                    #else
                    .font(.title3.bold())
                    #endif
                Text(entry.key)
                    #if os(iOS)
                    .font(.caption.monospaced())
                    #else
                    .font(.callout.monospaced())
                    #endif
                    .foregroundStyle(.secondary)
                ViewThatFits(in: .horizontal) {
                    HStack(spacing: 8) { edits }.fixedSize()
                    VStack(alignment: .leading) { edits }
                }
                #if os(iOS)
                // The 44 pt target already includes 12 pt above and below
                // the visible button. Keep it clear of the adjacent rows.
                .buttonStyle(ShelfButtonStyle())
                .padding(.vertical, -12)
                #endif
                CitationCopy(entry: entry).id(entry.source)
                study
                Divider()
                Text(entry.source)
                    #if os(iOS)
                    .font(.footnote.monospaced())
                    #else
                    .font(.system(.body, design: .monospaced))
                    #endif
                    .textSelection(.enabled)
            }
            .padding(16)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }
}

public struct ReferenceStudyControls: View {
    let target: ReferenceStudyTarget
    let canLink: Bool
    let open: (ReferenceStudyTarget.Action) -> Void
    let link: () -> Void
    let locate: () -> Void
    let copy: (() -> Void)?

    public init(target: ReferenceStudyTarget, canLink: Bool,
                open: @escaping (ReferenceStudyTarget.Action) -> Void,
                link: @escaping () -> Void, locate: @escaping () -> Void,
                copy: (() -> Void)? = nil) {
        self.target = target
        self.canLink = canLink
        self.open = open
        self.link = link
        self.locate = locate
        self.copy = copy
    }

    @ViewBuilder private var links: some View {
        Button(target.isSaved ? "Change Link…" : "Link Notebook…", action: link)
            .disabled(!canLink)
        if target.document == nil { Button("Locate PDF…", action: locate) }
    }

    @ViewBuilder private var copyButton: some View {
        if let copy { Button("Copy to notebook…", action: copy) }
    }

    public var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Study")
                #if os(iOS)
                .font(.footnote.bold())
                #else
                .font(.headline)
                #endif
            Text(target.title ?? "Link a notebook or locate this reference’s PDF.")
                #if os(iOS)
                .font(.caption)
                #else
                .font(.callout)
                #endif
                .foregroundStyle(.secondary)
            if let action = target.primaryAction {
                Button(action.label) { open(action) }
                    #if os(iOS)
                    .buttonStyle(ShelfButtonStyle(kind: .prominent, compact: true))
                    .padding(.top, -8)
                    #else
                    .buttonStyle(.borderedProminent)
                    #endif
            }
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 8) { links; copyButton }.fixedSize()
                #if os(iOS)
                // Wrap the mobile-only action before splitting the Mac pair.
                VStack(alignment: .leading, spacing: 0) {
                    HStack(spacing: 8) { links }.fixedSize()
                    copyButton
                }
                #endif
                VStack(alignment: .leading) { links; copyButton }
            }
            #if os(iOS)
            .buttonStyle(ShelfButtonStyle())
            .padding(.top, -8)
            .padding(.bottom, -12)
            #endif
        }
    }
}

public struct ReferenceRow: View {
    let entry: BibTeXEntry
    let selected: Bool

    public init(entry: BibTeXEntry, selected: Bool = false) {
        self.entry = entry
        self.selected = selected
    }

    #if os(iOS)
    private let titleFont = Font.footnote
    @ScaledMetric(relativeTo: .caption2) private var metadataSize: CGFloat = 10
    private var metadataFont: Font { .system(size: metadataSize) }
    #else
    private let titleFont = Font.body
    private let metadataFont = Font.caption
    #endif

    public var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(entry.title.isEmpty ? entry.key : entry.title)
                .font(titleFont.weight(.medium)).lineLimit(2)
            Text([entry.author, entry.year, entry.title.isEmpty ? "" : entry.key].filter { !$0.isEmpty }.joined(separator: " · "))
                .font(metadataFont).foregroundStyle(selected ? Color.white.opacity(0.9) : .secondary).lineLimit(1)
        }
        .padding(.vertical, 5)
        .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
        .contentShape(Rectangle())
    }
}

#if os(iOS)
extension View {
    func referencePanel() -> some View {
        background {
            RoundedRectangle(cornerRadius: 14).fill(Color(uiColor: .systemBackground))
                .shadow(color: .black.opacity(0.18), radius: 20, y: 8)
        }
    }

    func referenceBackdrop(cancel: @escaping () -> Void) -> some View {
        background(.black.opacity(0.3), ignoresSafeAreaEdges: .all)
            .presentationBackground(.clear)
            .accessibilityAction(.escape, cancel)
    }
}
#endif

public struct ReferenceNotebookPicker: View {
    let topics: [Topic]
    let cardCounts: [UUID: Int]
    let canReset: Bool
    let save: (Topic?) throws -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var selectedID: UUID?
    @State private var search = ""
    @State private var errorMessage: String?

    public init(topics: [Topic], cardCounts: [UUID: Int], selectedID: UUID?, canReset: Bool,
         save: @escaping (Topic?) throws -> Void) {
        self.topics = topics
        self.cardCounts = cardCounts
        self.canReset = canReset
        self.save = save
        _selectedID = State(initialValue: selectedID)
    }

    private var matchingTopics: [Topic] {
        let query = search.trimmingCharacters(in: .whitespacesAndNewlines)
        return topics.filter { !$0.isBackup && (query.isEmpty || $0.title.localizedCaseInsensitiveContains(query)) }
            .sorted { lhs, rhs in
                let titleOrder = lhs.title.localizedStandardCompare(rhs.title)
                if titleOrder != .orderedSame { return titleOrder == .orderedAscending }
                return lhs.createdAt < rhs.createdAt
            }
    }

    static let panelSize = CGSize(width: 480, height: 420)
    static let inset: CGFloat = 20

    private var title: some View {
        Text("Link Study Notebook")
            #if os(iOS)
            .font(.system(size: textSize, weight: .bold))
            #else
            .font(.headline)
            #endif
            .accessibilityAddTraits(.isHeader)
    }

    private func label(_ topic: Topic) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(topic.title)
            Text("Cards: \(cardCounts[topic.id, default: 0]) · Created \(topic.createdAt.formatted(date: .abbreviated, time: .omitted))")
                #if os(iOS)
                .font(.system(size: detailSize))
                .foregroundStyle(topic.id == selectedID && !searching ? Color.white.opacity(0.85) : .secondary)
                #else
                .font(.caption)
                .foregroundStyle(.secondary)
                #endif
        }
        .padding(.vertical, 3)
    }

    public var body: some View {
        #if os(iOS)
        GeometryReader { bounds in
            let size = Self.panelSize
            let height = min(size.height, max(0, bounds.size.height - 16))
            panel(height: height)
                .frame(width: min(size.width, max(0, bounds.size.width - 16)), height: height)
                .referencePanel()
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .referenceBackdrop { dismiss() }
        #else
        VStack(alignment: .leading, spacing: 12) {
            title
            TextField("Search notebooks", text: $search)
            List(selection: $selectedID) {
                ForEach(matchingTopics) { topic in
                    label(topic).tag(topic.id)
                        .accessibilityIdentifier("link-notebook-" + topic.title)
                }
            }
            if let errorMessage {
                Text(errorMessage).font(.callout).foregroundStyle(.secondary)
            }
            footer
        }
        .padding(Self.inset)
        .frame(width: Self.panelSize.width, height: Self.panelSize.height)
        #endif
    }

    #if os(iOS)
    @ScaledMetric(relativeTo: .body) private var textSize: CGFloat = 13
    @ScaledMetric(relativeTo: .caption) private var detailSize: CGFloat = 10
    @Environment(\.accessibilityDifferentiateWithoutColor) private var differentiate
    @FocusState private var searching: Bool

    private func panel(height: CGFloat) -> some View {
        // Keep the same field mounted while the keyboard moves the panel.
        // On a landscape phone leave room for a result and a way to finish typing.
        let compact = height < 240
        let editingInShortWindow = compact && searching
        return VStack(alignment: .leading, spacing: 0) {
            if !editingInShortWindow { title }
            HStack(spacing: 8) {
                TextField("Search notebooks", text: $search)
                    .textFieldStyle(.plain)
                    .autocorrectionDisabled()
                    .textInputAutocapitalization(.never)
                    .focused($searching)
                    .submitLabel(.done)
                    .onSubmit { searching = false }
                    .padding(.horizontal, 4).padding(.vertical, 2)
                    .overlay {
                        RoundedRectangle(cornerRadius: 2)
                            .stroke(searching ? ShelfButtonStyle.blue.opacity(0.5) : Color(uiColor: .separator),
                                    lineWidth: searching ? 3 : 0.5)
                            .allowsHitTesting(false)
                    }
                    .frame(minHeight: 44)
                    .contentShape(Rectangle())
                    .onTapGesture { searching = true }
                if editingInShortWindow {
                    Button("Done") { searching = false }
                        .accessibilityIdentifier("finish-notebook-search")
                }
            }
            notebookList(compact: compact)
            if !editingInShortWindow { footer }
        }
        .padding(.horizontal, Self.inset)
        .padding(.top, compact ? 4 : Self.inset)
        .padding(.bottom, compact ? 4 : 8)
        .font(.system(size: textSize))
        .buttonStyle(ShelfButtonStyle())
    }

    private func notebookList(compact: Bool) -> some View {
        ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(spacing: 2) {
                    if let errorMessage {
                        Text(errorMessage).foregroundStyle(.secondary).id("link.error")
                    }
                    ForEach(matchingTopics) { topic in
                        let selected = topic.id == selectedID
                        let highlight = searching ? Color(uiColor: .systemGray4) : Color(red: 0.16, green: 0.35, blue: 0.83)
                        Button {
                            selectedID = topic.id
                            searching = false
                        } label: {
                            HStack {
                                label(topic)
                                if selected && differentiate { Image(systemName: "checkmark").accessibilityHidden(true) }
                            }
                            .foregroundStyle(selected && !searching ? Color.white : .primary)
                            .padding(.horizontal, 6)
                            .frame(maxWidth: .infinity, minHeight: 46, alignment: .leading)
                            .background(selected ? highlight : .clear, in: RoundedRectangle(cornerRadius: 5))
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .accessibilityAddTraits(selected ? .isSelected : [])
                        .accessibilityIdentifier("link-notebook-" + topic.title)
                    }
                }
                .padding(.horizontal, 10)
                .padding(.vertical, compact ? 0 : 10)
            }
            .scrollBounceBehavior(.basedOnSize)
            .onGeometryChange(for: CGSize.self) { $0.size } action: { _ in
                if let selectedID { proxy.scrollTo(selectedID, anchor: .center) }
            }
            .onChange(of: errorMessage) { _, message in
                if message != nil { proxy.scrollTo("link.error") }
            }
        }
    }
    #endif

    private var footer: some View {
        ViewThatFits(in: .horizontal) {
            HStack { resetButton; Spacer(); confirmation }
            VStack(alignment: .leading, spacing: 0) {
                resetButton
                HStack { Spacer(); confirmation }
            }
        }
    }

    @ViewBuilder private var resetButton: some View {
        if canReset { Button("Use Automatic Match") { finish(nil) } }
    }

    @ViewBuilder private var confirmation: some View {
        Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction)
        Button("Save Link") {
            if let topic = topics.first(where: { $0.id == selectedID }) { finish(topic) }
        }
        .keyboardShortcut(.defaultAction)
        .disabled(selectedID == nil)
        #if os(iOS)
        .buttonStyle(ShelfButtonStyle(kind: .prominent, compact: true))
        #endif
    }

    private func finish(_ topic: Topic?) {
        do { try save(topic) }
        catch { errorMessage = error.localizedDescription }
    }
}

public struct LiteratureNoteChoice: View {
    let entry: BibTeXEntry
    let cancel: () -> Void
    let choose: (OrgExporter.ReferenceKind) -> Void

    public init(entry: BibTeXEntry, cancel: @escaping () -> Void,
                choose: @escaping (OrgExporter.ReferenceKind) -> Void) {
        self.entry = entry
        self.cancel = cancel
        self.choose = choose
    }

    private static let inset: CGFloat = 20
    private static let spacing: CGFloat = 14
    #if os(iOS)
    @ScaledMetric(relativeTo: .body) private var textSize: CGFloat = 13
    #endif

    public var body: some View {
        #if os(iOS)
        GeometryReader { bounds in
            ScrollView {
                form
                    .font(.system(size: textSize))
                    .buttonStyle(ShelfButtonStyle())
                    .frame(maxWidth: 470, alignment: .leading)
                    .referencePanel()
                    .padding(8)
                    .frame(maxWidth: .infinity, minHeight: bounds.size.height)
            }
            .scrollBounceBehavior(.basedOnSize)
            .scrollClipDisabled()
        }
        .referenceBackdrop(cancel: cancel)
        #else
        form.frame(minWidth: 420)
        #endif
    }

    private var form: some View {
        // Each iOS button extends 12 points above and below its visible bezel.
        #if os(iOS)
        let extra: CGFloat = 12
        #else
        let extra: CGFloat = 0
        #endif
        return VStack(alignment: .leading, spacing: Self.spacing - extra) {
            VStack(alignment: .leading, spacing: Self.spacing) {
                Text("Open Literature Note")
                    #if os(iOS)
                    .bold()
                    #else
                    .font(.headline)
                    #endif
                    .accessibilityAddTraits(.isHeader)
                Text(entry.title.isEmpty ? entry.key : entry.title)
                    .foregroundStyle(.secondary).lineLimit(2)
            }
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 8) {
                    cancelButton
                    Spacer()
                    choices
                }
                #if os(iOS)
                VStack(alignment: .leading, spacing: 0) {
                    cancelButton
                    HStack(spacing: 8) { choices }
                }
                #endif
                VStack(alignment: .leading, spacing: 0) {
                    cancelButton
                    choices
                }
            }
        }
        .padding([.horizontal, .top], Self.inset)
        .padding(.bottom, Self.inset - extra)
    }

    private var cancelButton: some View {
        Button("Cancel", action: cancel).keyboardShortcut(.cancelAction)
    }

    @ViewBuilder private var choices: some View {
        Button("Book / PDF Note") { choose(.book) }
        Button("Video Note") { choose(.video) }
    }
}
