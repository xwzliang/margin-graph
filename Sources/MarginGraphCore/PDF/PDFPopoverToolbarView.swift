import SwiftUI
import AppKit

public enum PDFPopoverMode: Equatable {
    case create
    case edit(colorIndex: Int)
    case emphasisSelection(phrase: String)
}

public struct PDFPopoverToolbarView: View {
    public var mode: PDFPopoverMode
    public var arrowOffset: CGFloat
    public var isArrowFlipped: Bool // true = arrow points down (toolbar above selection)
    public var onCopy: () -> Void
    public var onSelectColor: (Int) -> Void
    public var onEdit: () -> Void
    public var onSplitView: () -> Void
    public var onDelete: () -> Void
    public var onEmphasize: () -> Void
    public var onAsTitle: () -> Void
    public var onAddToComments: () -> Void
    public var onMerge: () -> Void
    public var onLookUp: () -> Void
    public var onSpeak: () -> Void
    public var onResearch: () -> Void
    public var onComment: () -> Void
    public var onTag: () -> Void
    public var onDeleteEmphasis: () -> Void
    public var hasTargetCard: Bool
    public var isWithinTargetHighlight: Bool
    public var isEmphasized: Bool
    public var maxWidth: CGFloat?

    public init(
        mode: PDFPopoverMode,
        arrowOffset: CGFloat = 0,
        isArrowFlipped: Bool = false,
        onCopy: @escaping () -> Void = {},
        onSelectColor: @escaping (Int) -> Void = { _ in },
        onEdit: @escaping () -> Void = {},
        onSplitView: @escaping () -> Void = {},
        onDelete: @escaping () -> Void = {},
        onEmphasize: @escaping () -> Void = {},
        onAsTitle: @escaping () -> Void = {},
        onAddToComments: @escaping () -> Void = {},
        onMerge: @escaping () -> Void = {},
        onLookUp: @escaping () -> Void = {},
        onSpeak: @escaping () -> Void = {},
        onResearch: @escaping () -> Void = {},
        onComment: @escaping () -> Void = {},
        onTag: @escaping () -> Void = {},
        onDeleteEmphasis: @escaping () -> Void = {},
        hasTargetCard: Bool = false,
        isWithinTargetHighlight: Bool = false,
        isEmphasized: Bool = false,
        maxWidth: CGFloat? = nil
    ) {
        self.mode = mode
        self.arrowOffset = arrowOffset
        self.isArrowFlipped = isArrowFlipped
        self.onCopy = onCopy
        self.onSelectColor = onSelectColor
        self.onEdit = onEdit
        self.onSplitView = onSplitView
        self.onDelete = onDelete
        self.onEmphasize = onEmphasize
        self.onAsTitle = onAsTitle
        self.onAddToComments = onAddToComments
        self.onMerge = onMerge
        self.onLookUp = onLookUp
        self.onSpeak = onSpeak
        self.onResearch = onResearch
        self.onComment = onComment
        self.onTag = onTag
        self.onDeleteEmphasis = onDeleteEmphasis
        self.hasTargetCard = hasTargetCard
        self.isWithinTargetHighlight = isWithinTargetHighlight
        self.isEmphasized = isEmphasized
        self.maxWidth = maxWidth
    }

    public var body: some View {
        VStack(spacing: 0) {
            if !isArrowFlipped {
                // Arrow pointing UP to knob
                HStack {
                    Spacer()
                        .frame(width: max(14, arrowOffset))
                    TriangleUp()
                        .fill(PDFPassageStyle.background)
                        .frame(width: 2 * PDFPassageStyle.arrowHeight, height: PDFPassageStyle.arrowHeight)
                    Spacer()
                }
            }

            // Main Toolbar Pill
            Group {
                if let maxWidth {
                    ScrollView(.horizontal, showsIndicators: false) {
                        pillRow
                            .padding(.horizontal, PDFPassageStyle.horizontalPadding)
                            .padding(.vertical, PDFPassageStyle.verticalPadding)
                    }
                    .frame(maxWidth: maxWidth)
                } else {
                    pillRow
                        .padding(.horizontal, PDFPassageStyle.horizontalPadding)
                        .padding(.vertical, PDFPassageStyle.verticalPadding)
                }
            }
            .background(
                RoundedRectangle(cornerRadius: PDFPassageStyle.radius)
                    .fill(PDFPassageStyle.background)
            )
            .shadow(color: .black.opacity(0.35), radius: PDFPassageStyle.shadowRadius, y: PDFPassageStyle.shadowY)
            .contentShape(RoundedRectangle(cornerRadius: PDFPassageStyle.radius))
            .onHover { hovering in
                if hovering {
                    NSCursor.arrow.set()
                }
            }

            if isArrowFlipped {
                // Arrow pointing DOWN
                HStack {
                    Spacer()
                        .frame(width: max(14, arrowOffset))
                    TriangleDown()
                        .fill(PDFPassageStyle.background)
                        .frame(width: 2 * PDFPassageStyle.arrowHeight, height: PDFPassageStyle.arrowHeight)
                    Spacer()
                }
            }
        }
    }

    private var pillRow: some View {
        HStack(spacing: 5) {
            switch mode {
            case .create:
                PDFSelectionCommands(hasTarget: hasTargetCard,
                    canEmphasize: hasTargetCard && isWithinTargetHighlight,
                    isEmphasized: isEmphasized, perform: perform)
            case .edit(let color):
                PDFSelectionCommands(hasTarget: true, canEmphasize: true,
                    isEmphasized: isEmphasized, selectedColor: color, perform: perform)
            case .emphasisSelection(let phrase):
                PDFEmphasisCommands(phrase: phrase, lookUp: onLookUp, speak: onSpeak, research: onResearch, delete: onDeleteEmphasis)
            }
        }
    }

    private func perform(_ command: PDFSelectionCommand) {
        switch command {
        case .copy: onCopy()
        case .emphasize: onEmphasize()
        case .asTitle: onAsTitle()
        case .addNote: onAddToComments()
        case .merge: onMerge()
        case .highlight(let index): onSelectColor(index)
        case .comment: onComment()
        case .tag: onTag()
        case .lookUp: onLookUp()
        case .speak: onSpeak()
        case .research: onResearch()
        case .edit: onEdit()
        case .splitView: onSplitView()
        case .delete: onDelete()
        }
    }

}

private struct ToolbarButtonHitTarget: ViewModifier {
    var minWidth: CGFloat? = nil

    func body(content: Content) -> some View {
        content
            .frame(minWidth: minWidth, minHeight: PDFPassageStyle.buttonHeight)
            .contentShape(Rectangle())
            .onHover { hovering in
                if hovering {
                    NSCursor.pointingHand.set()
                } else {
                    NSCursor.arrow.set()
                }
            }
    }
}

extension View {
    func toolbarHitTarget(minWidth: CGFloat? = nil) -> some View {
        modifier(ToolbarButtonHitTarget(minWidth: minWidth))
    }
}

private struct TriangleUp: Shape {
    func path(in rect: CGRect) -> Path {
        var path = Path()
        path.move(to: CGPoint(x: rect.midX, y: rect.minY))
        path.addLine(to: CGPoint(x: rect.maxX, y: rect.maxY))
        path.addLine(to: CGPoint(x: rect.minX, y: rect.maxY))
        path.closeSubpath()
        return path
    }
}

private struct TriangleDown: Shape {
    func path(in rect: CGRect) -> Path {
        var path = Path()
        path.move(to: CGPoint(x: rect.minX, y: rect.minY))
        path.addLine(to: CGPoint(x: rect.maxX, y: rect.minY))
        path.addLine(to: CGPoint(x: rect.midX, y: rect.maxY))
        path.closeSubpath()
        return path
    }
}
