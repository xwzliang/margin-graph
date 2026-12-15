import SwiftUI

// Move only the match controls to a second line. The field stays mounted
// when typing, changing scope, rotating or resizing a split window.
struct SearchBarLayout: Layout {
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
        navigation > 0 && width < inset + minimumField + scope + navigation + target + trailing + (scope > 0 ? 3 : 2) * spacing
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
                          proposal: ProposedViewSize(width: max(0, scopeX - start - (scope > 0 ? Self.spacing : 0)), height: Self.rowHeight))
        subviews[1].place(at: CGPoint(x: scopeX, y: y), anchor: .leading, proposal: .unspecified)
        subviews[2].place(at: CGPoint(x: navX, y: wrap ? y + Self.rowHeight : y),
                          anchor: .leading, proposal: .unspecified)
        subviews[3].place(at: CGPoint(x: closeX, y: y), anchor: .leading, proposal: .unspecified)
    }
}

struct NotebookSearchBar<Field: View, Scope: View, ListButton: View>: View {
    enum Pane: String { case pdf, map }

    let pane: Pane
    let query: String
    let index: Int
    let count: Int
    var finding = false
    let step: (Int) -> Void
    let close: () -> Void
    let focusInput: (() -> Void)?
    let field: Field
    let scope: Scope
    let list: ListButton
    @Environment(\.colorScheme) private var scheme
    private var target: CGFloat { SearchBarLayout.target }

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

    var body: some View {
        SearchBarLayout {
            HStack(spacing: 8) {
                Image(systemName: "magnifyingglass").font(.system(size: 11))
                    .foregroundStyle(.secondary).accessibilityHidden(true)
                field.font(.system(size: 12)).frame(maxWidth: .infinity, minHeight: target)
            }
            #if os(iOS)
            // The native text field is only as tall as its text. Let the
            // rest of the entry focus it without covering the caret or
            // extending the target over the neighboring toolbar buttons.
            .background {
                if let focusInput {
                    Color.clear.contentShape(Rectangle()).onTapGesture(perform: focusInput)
                        .padding(.leading, -SearchBarLayout.inset)
                        .accessibilityHidden(true)
                }
            }
            #endif
            // Keep four layout slots even when the PDF has no scope button.
            HStack(spacing: 0) { scope }
            HStack(spacing: SearchBarLayout.spacing) {
                if !query.isEmpty {
                    if count == 0 {
                        Text(finding ? "Searching…" : "No matches")
                            .font(.system(size: 11)).foregroundStyle(.secondary)
                    } else {
                        Text("\(index + 1) of \(count)")
                            .font(.system(size: 11, weight: pane == .pdf ? .regular : .medium))
                            .monospacedDigit().foregroundStyle(.secondary)
                            .accessibilityIdentifier(pane.rawValue + ".find.count")
                        matchButton(true)
                            #if os(iOS)
                            .keyboardShortcut(.return, modifiers: .shift)
                            #endif
                        matchButton(false)
                        list
                    }
                }
            }
            .fixedSize()
            Button(action: close) {
                Image(systemName: "xmark.circle.fill").font(.system(size: 12)).foregroundStyle(.secondary)
                    .frame(width: target, height: target).contentShape(Rectangle())
            }
            .accessibilityLabel(pane == .pdf ? "Close PDF Find" : "Close Search")
            #if os(macOS)
            .marginNoteTooltip("Close Search (Esc)")
            #else
            .keyboardShortcut(pane == .pdf ? .escape : "f", modifiers: pane == .pdf ? [] : .command)
            #endif
        }
        .buttonStyle(.plain)
        .background(Color(white: scheme == .dark ? 0.16 : (pane == .pdf ? 0.93 : 0.96)))
        .overlay(alignment: .bottom) {
            let line = pane == .pdf && scheme == .light ? Color(white: 0.85) : MarginNoteTheme.separatorColor
            Rectangle().fill(line.opacity(scheme == .dark ? 0.25 : 1)).frame(height: 0.5)
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier(pane.rawValue + ".find.bar")
    }
}

extension NotebookSearchBar where Scope == EmptyView, ListButton == EmptyView {
    init(pdfQuery: String, index: Int, count: Int, finding: Bool = false,
         step: @escaping (Int) -> Void, close: @escaping () -> Void,
         focusInput: (() -> Void)? = nil, @ViewBuilder field: () -> Field) {
        self.init(pane: .pdf, query: pdfQuery, index: index, count: count, finding: finding,
                  step: step, close: close, focusInput: focusInput, field: field(), scope: EmptyView(), list: EmptyView())
    }
}
