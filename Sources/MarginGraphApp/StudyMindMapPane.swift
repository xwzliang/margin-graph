import SwiftUI
import AppKit
import MarginGraphCore

struct StudyMindMapPane<Content: View>: View {
    @ObservedObject var model: AppModel
    @ViewBuilder var content: () -> Content

    @State private var menu: ToolbarMenu?

    private enum ToolbarMenu {
        case share
        case settings
    }

    private let selectionColor = MarginNoteTheme.Toolbar.selection
    private let buttonWidth = MarginNoteTheme.Toolbar.toolWidth

    var body: some View {
        VStack(spacing: 0) {
            toolbar
            content()
        }
        .overlayPreferenceValue(StudyToolbarMenuAnchor.self) { anchor in
            if let menu, let anchor {
                GeometryReader { geometry in
                    InWindowPopoverContainer(
                        anchorFrame: geometry[anchor],
                        containerWidth: geometry.size.width,
                        popoverWidth: StudyToolbarMenu.width,
                        onDismiss: { self.menu = nil }
                    ) {
                        menuContents(menu)
                    }
                }
            }
        }
        .onChange(of: model.workspaceMode) {
            menu = nil
        }
    }

    private var toolbar: some View {
        GeometryReader { geometry in
            // Keep nine full-size hit targets and eight gaps even at the minimum split width.
            let spacing = MarginNoteTheme.Toolbar.studySpacing(available: geometry.size.width)
            toolbarButtons(spacing: spacing)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .padding(.horizontal, MarginNoteTheme.Toolbar.studyInset)
        .frame(height: MarginNoteTheme.topToolbarHeight)
        .background(MarginNoteTheme.headerBarBackground)
        .overlay(alignment: .bottom) {
            Rectangle()
                .frame(height: 0.5)
                .foregroundStyle(MarginNoteTheme.separatorColor)
        }
        .tooltipContainer()
        .zIndex(100)
    }

    private func toolbarButtons(spacing: CGFloat) -> some View {
        HStack(spacing: spacing) {
            toolbarButton(model.selectedMainTab == .reference ? "Back to Reference" : "Back to Notebooks", icon: "chevron.left", color: .primary, weight: .semibold) {
                model.exitStudyWorkspace()
            }
            toolbarButton(
                "Undo", icon: "arrow.uturn.backward", color: model.canUndo ? .primary : .secondary.opacity(0.35),
                tooltip: "Undo (⌘Z)"
            ) {
                model.undo()
            }
            .disabled(!model.canUndo)

            toolbarButton(
                "Redo", icon: "arrow.uturn.forward", color: model.canRedo ? .primary : .secondary.opacity(0.35),
                tooltip: "Redo (⇧⌘Z)"
            ) {
                model.redo()
            }
            .disabled(!model.canRedo)

            toolbarButton("Toggle Outline", icon: "list.bullet", isSelected: model.isOutlineVisible) {
                model.isOutlineVisible.toggle()
            }
            toolbarButton("Edit Card", icon: "square.and.pencil") {
                model.editingCard = model.mindMapCards.first { $0.id == model.selectedCardID } ?? model.mindMapCards.first
            }
            menuTrigger("Share / Export", icon: "square.and.arrow.up", menu: .share, iconSize: 12, iconOffsetY: -0.5)
            toolbarButton("Export to Emacs Org", icon: "arrow.down.document", action: model.exportOrg)
                .disabled(model.selectedTopic == nil)

            HStack(spacing: spacing) {
                toolbarButton(
                    "Search MindMap", icon: "magnifyingglass", isSelected: model.isMindMapSearchPresented,
                    tooltip: "Search MindMap (⌘F)", action: model.toggleMindMapSearch
                )
                menuTrigger("Notebook Settings", icon: "ellipsis", menu: .settings)
            }
            .frame(maxWidth: .infinity, alignment: .trailing)
        }
    }

    private func toolbarButton(
        _ title: String,
        icon: String,
        iconSize: CGFloat? = nil,
        iconOffsetY: CGFloat = 0,
        color: Color = .secondary,
        weight: Font.Weight = .regular,
        isSelected: Bool = false,
        tooltip: String? = nil,
        action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            Image(systemName: icon)
                .font(.system(size: iconSize ?? MarginNoteTheme.Toolbar.iconSize, weight: isSelected ? .bold : weight))
                .foregroundStyle(isSelected ? selectionColor : color)
                .offset(y: iconOffsetY)
                .frame(width: 26, height: 26)
                .background(
                    isSelected ? selectionColor.opacity(0.15) : .clear,
                    in: RoundedRectangle(cornerRadius: 4)
                )
                .enlargedHitTarget(width: buttonWidth, height: 32)
        }
        .buttonStyle(.plain)
        .accessibilityLabel(title)
        .marginNoteTooltip(tooltip ?? title)
    }

    private func menuTrigger(
        _ title: String, icon: String, menu: ToolbarMenu, iconSize: CGFloat? = nil, iconOffsetY: CGFloat = 0
    ) -> some View {
        toolbarButton(title, icon: icon, iconSize: iconSize, iconOffsetY: iconOffsetY, isSelected: self.menu == menu) {
            self.menu = self.menu == menu ? nil : menu
        }
        .anchorPreference(key: StudyToolbarMenuAnchor.self, value: .bounds) {
            self.menu == menu ? $0 : nil
        }
    }

    private func menuContents(_ menu: ToolbarMenu) -> some View {
        let mode: NotebookViewMode = switch model.workspaceMode {
        case .readerOnly: .document
        case .splitView: .split
        case .threeView: .three
        case .mindMapOnly: .map
        }
        let contents: StudyToolbarMenu.Contents = menu == .share
            ? .share : .settings(current: mode, hasDocument: true)
        return StudyToolbarMenu(contents) { action in
            self.menu = nil
            switch action {
            case .mode(let selected):
                model.workspaceMode = switch selected {
                case .document: .readerOnly
                case .split: .splitView
                case .three: .threeView
                case .map: .mindMapOnly
                }
            case .review: model.startReview()
            case .markdown: model.exportMarkdown()
            case .opml: model.exportOPML()
            case .anki: model.exportAnki()
            case .importMarginNote: model.importMarginNote()
            }
        }
    }
}

private struct StudyToolbarMenuAnchor: PreferenceKey {
    static var defaultValue: Anchor<CGRect>? { nil }

    static func reduce(value: inout Anchor<CGRect>?, nextValue: () -> Anchor<CGRect>?) {
        value = nextValue() ?? value
    }
}
