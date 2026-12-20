import SwiftUI

struct GuideTopic: Identifiable, Sendable {
    let id: String
    let icon: String
    let steps: [Step]

    struct Step: Identifiable, Sendable {
        let id: String
        let detail: String
        let keys: String

        init(_ title: String, _ detail: String, _ keys: String = "") {
            id = title
            self.detail = detail
            self.keys = keys
        }
    }

    static let topics = [
        GuideTopic(id: "Document", icon: "doc.text", steps: [
            Step("Switch anywhere", "Search books, notebooks, notes, references or actions. Use ↑ and ↓ to select, Return to open and Escape to close. On touch screens, open Search library and tap Quick Switcher.", "⌘K"),
            Step("Move between shelves", "From the shelf, switch between Document, Study, Notes, Review and Reference in that order.", "⌘1–⌘5"),
            Step("Find your place", "Open a PDF and search Table of Contents by chapter. Select the bookmark to save the current page. The arrow beside it opens the list of saved pages.")
        ]),
        GuideTopic(id: "Study & MindMap", icon: "point.3.connected.trianglepath.dotted", steps: [
            Step("Turn a highlight into a note", "Open the shortcut menu on a highlight’s Study card and choose Distill to Literature Note. Write a one-sentence abstract, check the excerpt and save. Jump to Source Card returns to the passage."),
            Step("Navigate the map", "Use + and − to zoom, the percentage to reset and the diagonal arrows to fit the map. Drag in the overview to center a region.", "⌘+  ⌘−  ⌘0"),
            Step("Focus Branch", "Choose Focus Branch on a card to see its subtree. Select the parent above it to move up, or use Notebook or Escape to restore the previous view.", "⌘."),
            Step("Select cards together", "Command-click cards or choose Select and drag a rectangle. Open Selection actions to change colors, add tags, add cards to a deck, create a parent, or distill a permanent note with links to the cards."),
            Step("Label a cross-link", "Select two cards and open Selection actions, then Cross-Link. Choose the arrow direction and line style. Select the same pair to edit the label."),
            Step("Work on a branch", "Select a card to add a child or sibling. On a narrow pane, scroll the card toolbar to reach more actions. Fold a branch to keep nearby ideas visible.")
        ]),
        GuideTopic(id: "Notes & Zettelkasten", icon: "rectangle.stack", steps: [
            Step("Capture a thought", "Use the lightning bolt to save a fleeting note. In Notes, turn it into a literature note for a source or a permanent note for your own idea."),
            Step("Filter and sort", "Select a tag on a note or use Filter by Tag. Combine it with search, then sort by title, date or Most Linked. Clear the chip with ×."),
            Step("Preview your draft", "Use the eye to read headings, lists, quotes, images and links. Follow a linked title to its note. The pencil returns to editing.", "⇧⌘P"),
            Step("Write from a project", "Open Project Outline beside a project. Link notes with +, reorder them with the arrows, then use Project Actions to export Markdown or Org. Removing a card keeps its source.")
        ]),
        GuideTopic(id: "Knowledge Graph", icon: "network", steps: [
            Step("Explore connections", "Open Graph in Notes. Search for an idea, narrow the visible kinds or connectivity, then point to or tap a node to preview it. Open a note and inspect its backlinks to see the surrounding text.", "⌘F")
        ]),
        GuideTopic(id: "Review", icon: "rectangle.on.rectangle", steps: [
            Step("Review a Zettel", "Save a permanent or literature note. Choose Add to Review in More Actions, then open Zettel Notes in Review. Recall the content before choosing Show Answer."),
            Step("Rate recall", "Choose Again if you missed it, Hard if recall took effort, Good for a correct answer or Easy for effortless recall. Open in Notes takes you back to the original.")
        ]),
        GuideTopic(id: "Reference", icon: "books.vertical", steps: [
            Step("Connect a source", "Open a BibTeX file, choose a reference and select New Literature Note. Its citation key travels with the note into project exports. Use Open Reference to return to the entry.")
        ]),
        GuideTopic(id: "Emacs Org-roam", icon: "text.alignleft", steps: [
            Step("Set up a mirror on Mac", "In Notes, open Org-roam and choose a dedicated mirror folder inside your Org-roam directory. Keep the original import folder separate. Preserve note IDs when editing in Emacs."),
            Step("Sync edits", "Save the Org file before syncing. Review conflicts in the mirror panel before editing the same note again. On iPhone and iPad, use OpenCloud for the Notes vault.")
        ]),
        GuideTopic(id: "OpenCloud Multi-Library Sync", icon: "icloud", steps: [
            Step("Choose the right library", "Check the active local library, open OpenCloud and confirm its Cloud Library. Switch selects the remote folder for that library. Keep personal and test libraries separate."),
            Step("Sync a folder or vault", "Select a folder to include nested books and related notebooks. Select Zettelkasten Notes for notes, projects and review progress. Use Sync Now to check pending changes."),
            Step("Recover a missing image", "Sync can recover a verified copy from the same cloud library. If the error names an image, restore it from the source or a backup before retrying.")
        ])
    ]

    static func matching(_ query: String) -> [Self] {
        let terms = query.split(whereSeparator: \.isWhitespace).map(String.init)
        return topics.compactMap { topic in
            let steps = topic.steps.filter { step in
                let text = [topic.id, step.id, step.detail, step.keys].joined(separator: " ")
                return terms.allSatisfy { text.localizedCaseInsensitiveContains($0) }
            }
            return steps.isEmpty ? nil : Self(id: topic.id, icon: topic.icon, steps: steps)
        }
    }
}

public struct WorkflowGuide: View {
    @State private var compact = false
    @State private var query = ""
    @FocusState private var focused: Bool
    @Environment(\.dynamicTypeSize) private var textSize
    @Environment(\.dismiss) private var dismiss

    public init() {}

    public var body: some View {
        let results = GuideTopic.matching(query)
        let stepLayout = textSize.isAccessibilitySize
            ? AnyLayout(VStackLayout(alignment: .leading))
            : AnyLayout(HStackLayout(alignment: .firstTextBaseline))
        VStack(spacing: 0) {
            if !compact {
                HStack {
                    Text("Shortcuts & Workflows").font(.system(.title2, design: .serif).weight(.semibold))
                        .accessibilityAddTraits(.isHeader)
                    Spacer()
                    #if os(macOS)
                    Button("Done") { dismiss() }.keyboardShortcut(.cancelAction)
                    #endif
                }.padding()
            }
            TextField("Search the guide", text: $query).focused($focused)
                .textFieldStyle(.roundedBorder).padding(.horizontal).padding(.bottom, compact ? 4 : 12)
                #if os(iOS)
                .submitLabel(.search).onSubmit { focused = false }
                #endif
            Divider()
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 18) {
                    if results.isEmpty {
                        ContentUnavailableView.search(text: query)
                    }
                    ForEach(results) { topic in
                        VStack(alignment: .leading, spacing: 12) {
                            Label(topic.id, systemImage: topic.icon)
                                .font(.headline).foregroundStyle(MarginNoteTheme.Notes.teal)
                                .accessibilityAddTraits(.isHeader)
                            ForEach(topic.steps) { step in
                                VStack(alignment: .leading, spacing: 5) {
                                    stepLayout {
                                        Text(step.id).font(.body.weight(.semibold))
                                        if !textSize.isAccessibilitySize { Spacer() }
                                        if !step.keys.isEmpty {
                                            Text(step.keys).font(.callout.monospaced())
                                                .padding(5).background(MarginNoteTheme.control, in: RoundedRectangle(cornerRadius: 5))
                                        }
                                    }
                                    Text(step.detail).font(.body).foregroundStyle(MarginNoteTheme.Notes.muted)
                                        .lineSpacing(3).fixedSize(horizontal: false, vertical: true)
                                }.accessibilityElement(children: .combine)
                            }
                        }.padding(compact ? 6 : 16).background(MarginNoteTheme.raised, in: RoundedRectangle(cornerRadius: 12))
                    }
                }.padding(.horizontal).padding(.vertical, compact ? 4 : 16)
            }.id(query)
        }.foregroundStyle(MarginNoteTheme.Notes.ink).background(MarginNoteTheme.Notes.paper)
        #if os(macOS)
        .frame(width: 600, height: 570)
        .onAppear { focused = true }
        #else
        .onGeometryChange(for: Bool.self) { $0.size.height < 260 } action: { compact = $0 }
        .scrollDismissesKeyboard(.interactively)
        #endif
    }
}
