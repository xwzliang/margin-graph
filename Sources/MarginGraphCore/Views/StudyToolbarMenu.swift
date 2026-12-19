import SwiftUI
#if os(macOS)
import AppKit
#endif

public enum NotebookViewMode: String, CaseIterable {
    case document = "Document Only (1-View)"
    case split = "Split View (2-View)"
    case three = "Three View (3-View)"
    case map = "MindMap Only"

    private static let preferenceKey = "MarginGraph.lastNotebookViewMode"

    // Keep the preference independent of the menu labels and their order.
    private var preferenceValue: String {
        switch self {
        case .document: "document"
        case .split: "split"
        case .three: "three"
        case .map: "map"
        }
    }

    public static func lastSelection(in defaults: UserDefaults = .standard) -> Self? {
        let value = defaults.string(forKey: preferenceKey)
        return allCases.first { $0.preferenceValue == value }
    }

    public func remember(in defaults: UserDefaults = .standard) {
        defaults.set(preferenceValue, forKey: Self.preferenceKey)
    }

    public static func available(hasDocument: Bool) -> [Self] {
        hasDocument ? allCases : [.map]
    }

    public var shortcut: KeyboardShortcut {
        switch self {
        case .document: KeyboardShortcut("1")
        case .split: KeyboardShortcut("2")
        case .three: KeyboardShortcut("3")
        case .map: KeyboardShortcut("4")
        }
    }

    public static let outlineShortcut = KeyboardShortcut("o", modifiers: [.command, .option])
}

#if os(macOS)
public struct ReaderNavigation: View {
    let backTitle: String
    let back: () -> Void
    let restore: () -> Void

    public init(backTitle: String, back: @escaping () -> Void, restore: @escaping () -> Void) {
        self.backTitle = backTitle
        self.back = back
        self.restore = restore
    }

    public var body: some View {
        HStack(spacing: MarginNoteTheme.topToolbarButtonSpacing) {
            Button(action: back) {
                Image(systemName: "chevron.left")
                    .font(.system(size: 13, weight: .semibold))
                    .enlargedHitTarget(width: 36, height: 32)
            }
            .accessibilityLabel(backTitle)
            .marginNoteTooltip(backTitle)
            Button(action: restore) {
                Image(systemName: "sidebar.left")
                    .font(.system(size: 13))
                    .enlargedHitTarget(width: 34, height: 32)
            }
            .accessibilityLabel("Restore Split View")
            .marginNoteTooltip("Restore Split View (⌘2)")
            Divider().frame(height: 16)
        }
        .foregroundStyle(.secondary)
        .buttonStyle(.plain)
    }
}
#endif

/// Keep the primary notebook commands in the same order on both platforms.
/// A touch host can append a single entry for actions from other Mac menus.
public struct StudyToolbarMenu: View {
    public static let width: CGFloat = 218
    public enum Contents {
        case settings(current: NotebookViewMode?, hasDocument: Bool)
        case share
    }
    public enum Action {
        case mode(NotebookViewMode), capture, review, markdown, opml, anki, importMarginNote
    }

    private let contents: Contents
    private let more: (() -> Void)?
    private let perform: (Action) -> Void

    public init(_ contents: Contents, more: (() -> Void)? = nil, perform: @escaping (Action) -> Void) {
        self.contents = contents
        self.more = more
        self.perform = perform
    }

    public var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            switch contents {
            case .share:
                item("Export to Markdown…", .markdown)
                item("Export to OPML…", .opml)
                item("Export to Anki (TSV)…", .anki)
                Divider().padding(.vertical, 3)
                item("Import MarginNote 3…", .importMarginNote)
                if let more { StudyToolbarMenuButton(title: "More export options", forward: true, action: more) }
            case .settings(let current, let hasDocument):
                NotebookViewModeSection(current: current, hasDocument: hasDocument) { perform(.mode($0)) }
                Divider().padding(.vertical, 3)
                item("Review Flashcards", .review)
                item("Quick Fleeting Capture", .capture)
                if let more { StudyToolbarMenuButton(title: "More notebook actions", forward: true, action: more) }
            }
        }
        .padding(6)
    }

    private func item(_ title: String, _ action: Action) -> some View {
        StudyToolbarMenuButton(title: title) { perform(action) }
    }
}

struct NotebookViewModeSection: View {
    let current: NotebookViewMode?
    let hasDocument: Bool
    let select: (NotebookViewMode) -> Void

    var body: some View {
        Text("View Mode")
            .font(.system(size: 11, weight: .medium))
            .foregroundStyle(.secondary)
            .padding(.horizontal, 8)
            .padding(.top, 4)
            .accessibilityAddTraits(.isHeader)
        ForEach(NotebookViewMode.available(hasDocument: hasDocument), id: \.self) { mode in
            StudyToolbarMenuButton(title: mode.rawValue, isSelected: current == mode) { select(mode) }
        }
    }
}

private struct StudyToolbarMenuButton: View {
    let title: String
    let isSelected: Bool?
    let forward: Bool
    let action: () -> Void
    #if os(iOS)
    private let hoverColor = Color.accentColor
    @ScaledMetric(relativeTo: .caption) private var textSize: CGFloat = 12
    #else
    private let textSize: CGFloat = 12
    private let hoverColor = Color(nsColor: .selectedContentBackgroundColor)
    #endif

    @State private var isHovered = false

    init(title: String, isSelected: Bool? = nil, forward: Bool = false, action: @escaping () -> Void) {
        self.title = title
        self.isSelected = isSelected
        self.forward = forward
        self.action = action
    }

    var body: some View {
        Button(action: action) {
            HStack(spacing: 8) {
                if let isSelected {
                    Image(systemName: "checkmark")
                        .font(.system(size: 11, weight: .bold))
                        .foregroundStyle(Color.accentColor)
                        .opacity(isSelected ? 1 : 0)
                        .frame(width: 14)
                        .accessibilityHidden(true)
                }
                Text(title)
                    .font(.system(size: textSize))
                    .multilineTextAlignment(.leading)
                    .fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: 0)
                if forward {
                    Image(systemName: "chevron.right").font(.system(size: 10, weight: .semibold))
                        .foregroundStyle(.secondary).accessibilityHidden(true)
                }
            }
            .padding(.horizontal, 8)
            .padding(.vertical, 6)
            #if os(iOS)
            .frame(minHeight: 32)
            #endif
            .background(
                isHovered ? hoverColor.opacity(0.15) : .clear,
                in: RoundedRectangle(cornerRadius: 5)
            )
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(isSelected == true ? .isSelected : [])
        .onHover { isHovered = $0 }
    }
}
