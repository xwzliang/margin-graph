import SwiftUI

public enum MindMapSearchScope: String, CaseIterable, Identifiable, Sendable {
    case all = "All"
    case title = "Title"
    case content = "Content"

    public var id: String { rawValue }
}

public enum MindMapSearchMatcher {
    public static func matches(card: NoteCard, query: String, scope: MindMapSearchScope = .all) -> Bool {
        let clean = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !clean.isEmpty else { return true }

        let inTitle = card.title.localizedCaseInsensitiveContains(clean)
            || (card.title.isEmpty && card.highlightText.localizedCaseInsensitiveContains(clean))

        let inNotes = card.notesText.localizedCaseInsensitiveContains(clean)
        let inHighlight = card.highlightText.localizedCaseInsensitiveContains(clean)
        let inSegments = card.excerptSegments.contains { $0.text.localizedCaseInsensitiveContains(clean) }
        let inTags = card.tags.contains { $0.localizedCaseInsensitiveContains(clean) }
        let inContent = inNotes || inHighlight || inSegments || inTags

        switch scope {
        case .all:
            return inTitle || inContent
        case .title:
            return inTitle
        case .content:
            return inContent
        }
    }
}

public struct MindMapMatchRing: View {
    public let current: Bool
    public init(current: Bool) { self.current = current }

    public var body: some View {
        if current {
            RoundedRectangle(cornerRadius: 6)
                .stroke(Color(red: 0.95, green: 0.55, blue: 0.10), lineWidth: 3.5)
                .shadow(color: Color.orange.opacity(0.6), radius: 5)
        } else {
            RoundedRectangle(cornerRadius: 6)
                .stroke(Color(red: 0.15, green: 0.50, blue: 0.95), lineWidth: 2.2)
        }
    }
}

public struct MindMapResultRow: View {
    let card: NoteCard
    let query: String
    let isSelected: Bool

    public init(card: NoteCard, query: String, isSelected: Bool) {
        self.card = card
        self.query = query
        self.isSelected = isSelected
    }

    public var body: some View {
        HStack(alignment: .top, spacing: 8) {
            Circle()
                .fill(MarginNoteTheme.cardColors(for: card.colorIndex).accent)
                .frame(width: 8, height: 8)
                .padding(.top, 4)

            VStack(alignment: .leading, spacing: 3) {
                Text(NoteTextLinks.displayText(cardDisplayTitle(card)))
                    .font(.system(size: 12, weight: .medium))
                    .foregroundStyle(.primary)
                    .lineLimit(1)

                if let snippet = cardSnippet(card) {
                    Text(NoteTextLinks.displayText(snippet))
                        .font(.system(size: 11))
                        .foregroundStyle(.secondary)
                        .lineLimit(2)
                }
            }

            Spacer()

            if let page = card.startPage {
                Text("p. \(page + 1)")
                    .font(.system(size: 10, weight: .medium))
                    .foregroundStyle(Color.secondary.opacity(0.8))
                    .padding(.horizontal, 5)
                    .padding(.vertical, 2)
                    .background(Color.black.opacity(0.04), in: RoundedRectangle(cornerRadius: 3))
            }
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 6)
        .background(
            RoundedRectangle(cornerRadius: 5)
                .fill(isSelected ? Color(red: 0.15, green: 0.45, blue: 0.85).opacity(0.12) : Color.clear)
        )
    }

    private func cardDisplayTitle(_ card: NoteCard) -> String {
        if !card.title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            return card.title
        }
        if !card.highlightText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            return card.highlightText
        }
        return "Untitled Note"
    }

    private func cardSnippet(_ card: NoteCard) -> String? {
        let clean = query.trimmingCharacters(in: .whitespacesAndNewlines)
        if !clean.isEmpty {
            if card.notesText.localizedCaseInsensitiveContains(clean) {
                return card.notesText
            }
            if card.highlightText.localizedCaseInsensitiveContains(clean) && !card.title.isEmpty {
                return card.highlightText
            }
            for seg in card.excerptSegments where seg.text.localizedCaseInsensitiveContains(clean) {
                return seg.text
            }
        }
        if !card.notesText.isEmpty {
            return card.notesText
        }
        if !card.highlightText.isEmpty && !card.title.isEmpty {
            return card.highlightText
        }
        return nil
    }
}

public enum MindMapSearchPanel {
    case scope, results
}

private struct SearchAnchors: PreferenceKey {
    enum Part { case button, pane }
    static var defaultValue: [Part: Anchor<CGRect>] { [:] }
    static func reduce(value: inout [Part: Anchor<CGRect>], nextValue: () -> [Part: Anchor<CGRect>]) {
        value.merge(nextValue(), uniquingKeysWith: { _, new in new })
    }
}

// Move only the match controls to a second line. The field stays mounted
// when typing, changing scope, rotating or resizing a split window.
struct MindMapSearchLayout: Layout {
    #if os(iOS)
    static let target: CGFloat = 44
    static let rowHeight: CGFloat = 44
    static let spacing: CGFloat = 0
    #else
    static let target: CGFloat = 18
    static let rowHeight: CGFloat = 32
    static let spacing: CGFloat = 8
    #endif
    static let inset: CGFloat = 14
    static let trailing = inset - (target - 18) / 2
    static let minimumField: CGFloat = 90

    static func wraps(width: CGFloat, scope: CGFloat, navigation: CGFloat) -> Bool {
        navigation > 0 && width < inset + minimumField + scope + navigation + target + trailing + 3 * spacing
    }

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let width = proposal.width ?? 0
        let wrap = Self.wraps(width: width, scope: subviews[1].sizeThatFits(.unspecified).width,
                             navigation: subviews[2].sizeThatFits(.unspecified).width)
        return CGSize(width: width, height: Self.rowHeight * (wrap ? 2 : 1))
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        let scope = subviews[1].sizeThatFits(.unspecified).width
        let navigation = subviews[2].sizeThatFits(.unspecified).width
        let wrap = Self.wraps(width: bounds.width, scope: scope, navigation: navigation)
        let closeX = bounds.maxX - Self.trailing - Self.target
        let navX = wrap ? bounds.midX - navigation / 2 : closeX - Self.spacing - navigation
        let scopeX = (wrap || navigation == 0 ? closeX : navX) - Self.spacing - scope
        let start = bounds.minX + Self.inset
        let y = bounds.minY + Self.rowHeight / 2
        subviews[0].place(at: CGPoint(x: start, y: y), anchor: .leading,
                          proposal: ProposedViewSize(width: max(0, scopeX - start - Self.spacing), height: Self.rowHeight))
        subviews[1].place(at: CGPoint(x: scopeX, y: y), anchor: .leading, proposal: .unspecified)
        subviews[2].place(at: CGPoint(x: navX, y: wrap ? y + Self.rowHeight : y),
                          anchor: .leading, proposal: .unspecified)
        subviews[3].place(at: CGPoint(x: closeX, y: y), anchor: .leading, proposal: .unspecified)
    }
}

public struct MindMapSearchControls<Field: View>: View {
    let query: String
    let scope: MindMapSearchScope
    let index: Int
    let count: Int
    let panel: MindMapSearchPanel?
    let toggle: (MindMapSearchPanel) -> Void
    let step: (Int) -> Void
    let close: () -> Void
    let field: Field
    @Environment(\.colorScheme) private var scheme
    private let accent = MarginNoteTheme.Toolbar.selection
    private let target = MindMapSearchLayout.target

    public init(query: String, scope: MindMapSearchScope, index: Int, count: Int, panel: MindMapSearchPanel?,
                toggle: @escaping (MindMapSearchPanel) -> Void, step: @escaping (Int) -> Void,
                close: @escaping () -> Void, @ViewBuilder field: () -> Field) {
        self.query = query
        self.scope = scope
        self.index = index
        self.count = count
        self.panel = panel
        self.toggle = toggle
        self.step = step
        self.close = close
        self.field = field()
    }

    private func matchButton(_ previous: Bool) -> some View {
        Button { step(previous ? -1 : 1) } label: {
            Image(systemName: previous ? "chevron.up" : "chevron.down")
                .font(.system(size: 10, weight: .semibold))
                .foregroundStyle(scheme == .dark ? Color.primary : Color(white: 0.3))
                .frame(width: target, height: target).contentShape(Rectangle())
        }
        .accessibilityLabel(previous ? "Previous Match" : "Next Match")
        #if os(macOS)
        .marginNoteTooltip(previous ? "Previous Match (⇧Enter)" : "Next Match (Enter)")
        #endif
    }

    public var body: some View {
        MindMapSearchLayout {
            HStack(spacing: 8) {
                Image(systemName: "magnifyingglass").font(.system(size: 11)).foregroundStyle(.secondary)
                field.font(.system(size: 12)).frame(maxWidth: .infinity, minHeight: target)
            }
            Button { toggle(.scope) } label: {
                HStack(spacing: 3) {
                    Image(systemName: scope == .all ? "line.3.horizontal.decrease.circle" : "line.3.horizontal.decrease.circle.fill")
                        .font(.system(size: 11))
                    Text(scope.rawValue).font(.system(size: 11, weight: .medium))
                }
                .foregroundStyle(scope == .all ? Color.secondary : accent)
                .padding(.horizontal, 6).padding(.vertical, 2)
                .background(scope == .all ? Color.clear : accent.opacity(0.12), in: RoundedRectangle(cornerRadius: 4))
                .frame(minWidth: target, minHeight: target).contentShape(Rectangle())
            }
            .accessibilityLabel("Search Scope").accessibilityValue(scope.rawValue)
            .anchorPreference(key: SearchAnchors.self, value: .bounds) { panel == .scope ? [.button: $0] : [:] }
            #if os(macOS)
            .marginNoteTooltip("Filter by Title or Note Content")
            #endif

            HStack(spacing: MindMapSearchLayout.spacing) {
                if !query.isEmpty {
                    if count == 0 {
                        Text("No matches").font(.system(size: 11)).foregroundStyle(.secondary)
                    } else {
                        Text("\(index + 1) of \(count)").font(.system(size: 11, weight: .medium))
                            .monospacedDigit().foregroundStyle(.secondary).accessibilityIdentifier("map.find.count")
                        matchButton(true)
                            #if os(iOS)
                            .keyboardShortcut(.return, modifiers: .shift)
                            #endif
                        matchButton(false)
                        Button { toggle(.results) } label: {
                            Image(systemName: "list.bullet").font(.system(size: 11, weight: panel == .results ? .bold : .regular))
                                .foregroundStyle(panel == .results ? accent : Color.secondary)
                                .frame(width: target, height: target).contentShape(Rectangle())
                        }
                        .accessibilityLabel("Matching Notes List")
                        .anchorPreference(key: SearchAnchors.self, value: .bounds) { panel == .results ? [.button: $0] : [:] }
                        #if os(macOS)
                        .marginNoteTooltip("Matching Notes List")
                        #endif
                    }
                }
            }
            .fixedSize()

            Button(action: close) {
                Image(systemName: "xmark.circle.fill").font(.system(size: 12)).foregroundStyle(.secondary)
                    .frame(width: target, height: target).contentShape(Rectangle())
            }
            .accessibilityLabel("Close Search")
            #if os(macOS)
            .marginNoteTooltip("Close Search (Esc)")
            #else
            .keyboardShortcut("f", modifiers: .command)
            #endif
        }
        .buttonStyle(.plain)
        .background(Color(white: scheme == .dark ? 0.16 : 0.96))
        .overlay(alignment: .bottom) {
            Rectangle().fill(MarginNoteTheme.separatorColor.opacity(scheme == .dark ? 0.25 : 1)).frame(height: 0.5)
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("map.find.bar")
    }
}

// Resolve the active control in the pane, including after a split swap.
// The popover already clamps its width and arrow to the container.
public extension View {
    // A split workspace can host the menu above its divider while still
    // constraining the entire bubble to the MindMap.
    func mindMapSearchPane() -> some View {
        transformAnchorPreference(key: SearchAnchors.self, value: .bounds) { $0[.pane] = $1 }
    }

    func mindMapSearchPanel(_ panel: MindMapSearchPanel?, scope: Binding<MindMapSearchScope>,
                            matches: [NoteCard], query: String, current: UUID?,
                            dismiss: @escaping () -> Void, select: @escaping (NoteCard) -> Void) -> some View {
        overlayPreferenceValue(SearchAnchors.self) { anchors in
            if let panel, let anchor = anchors[.button] {
                GeometryReader { workspace in
                    let pane = anchors[.pane].map { workspace[$0] } ?? CGRect(origin: .zero, size: workspace.size)
                    let button = workspace[anchor].offsetBy(dx: -pane.minX, dy: -pane.minY)
                    // Allow for the anchor gap, arrow and bottom margin.
                    let available = max(0, pane.size.height - button.maxY - 22)
                    InWindowPopoverContainer(anchorFrame: button, containerWidth: pane.size.width,
                                             containerHeight: pane.size.height,
                                             popoverWidth: panel == .scope ? 180 : 320, onDismiss: dismiss) {
                        SearchPanelContent(panel: panel, scope: scope, matches: matches, query: query,
                                           current: current, available: available, dismiss: dismiss, select: select)
                            .id(panel)
                    }
                    .frame(width: pane.width, height: pane.height)
                    .offset(x: pane.minX, y: pane.minY)
                }
            }
        }
    }
}

private struct SearchPanelContent: View {
    let panel: MindMapSearchPanel
    @Binding var scope: MindMapSearchScope
    let matches: [NoteCard]
    let query: String
    let current: UUID?
    let available: CGFloat
    let dismiss: () -> Void
    let select: (NoteCard) -> Void
    @State private var contentHeight: CGFloat = 280
    @Environment(\.colorScheme) private var scheme
    #if os(iOS)
    private let rowHeight: CGFloat = 44
    #else
    private let rowHeight: CGFloat = 26
    #endif

    var body: some View {
        Group {
            if panel == .scope {
                ScrollView {
                    VStack(spacing: 0) {
                        option("Title & Content", .all)
                        option("Title Only", .title)
                        option("Content Only", .content)
                    }
                }.frame(height: min(available, 3 * rowHeight))
            } else {
                results
            }
        }
        .scrollBounceBehavior(.basedOnSize)
        .buttonStyle(.plain)
        .font(.system(size: 12))
        .background(scheme == .dark ? Color(white: 0.13) : Color.white)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier(panel == .scope ? "map.find.scope" : "map.find.results")
    }

    private func option(_ title: String, _ value: MindMapSearchScope) -> some View {
        Button {
            scope = value
            dismiss()
        } label: {
            HStack {
                Text(title)
                Spacer()
                if scope == value { Image(systemName: "checkmark").foregroundStyle(MarginNoteTheme.Toolbar.selection) }
            }.padding(.horizontal, 12).frame(height: rowHeight).contentShape(Rectangle())
        }.accessibilityAddTraits(scope == value ? .isSelected : [])
    }

    private var results: some View {
        VStack(spacing: 0) {
            Text("Matching Cards (\(matches.count))")
                .font(.system(size: 12, weight: .semibold))
                .padding(.horizontal, 12).frame(maxWidth: .infinity, alignment: .leading)
                .frame(height: 31)
                .background(Color(white: scheme == .dark ? 0.17 : 0.97))
                .overlay(alignment: .bottom) {
                    Rectangle().fill(MarginNoteTheme.separatorColor.opacity(scheme == .dark ? 0.25 : 1)).frame(height: 0.5)
                }
            ScrollViewReader { proxy in
                ScrollView {
                    LazyVStack(spacing: 2) {
                        ForEach(matches) { card in
                            Button { select(card) } label: {
                                MindMapResultRow(card: card, query: query, isSelected: current == card.id)
                                    .frame(minHeight: rowHeight).contentShape(Rectangle())
                            }
                            .accessibilityIdentifier("map.result." + card.id.uuidString)
                            .accessibilityAddTraits(current == card.id ? .isSelected : [])
                            .id(card.id)
                        }
                    }
                    .padding(6)
                    .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { contentHeight = $0 }
                }
                .frame(height: min(280, contentHeight, max(0, available - 31)))
                .onAppear { if let current { proxy.scrollTo(current, anchor: .center) } }
            }
        }
    }
}
