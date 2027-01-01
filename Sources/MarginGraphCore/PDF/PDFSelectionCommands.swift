import SwiftUI

public enum MarginNotePDFTool: String, CaseIterable, Identifiable {
    case hand = "Hand"
    case text = "Text"
    case marquee = "Marquee"
    case lasso = "Lasso"
    case crop = "Crop"
    case pen = "Pen"
    case highlighter = "Highlighter"
    case eraser = "Eraser"
    case textbox = "TextBox"
    case list = "List"

    public var id: String { rawValue }

    public var icon: String {
        switch self {
        case .hand: return "hand.draw"
        case .text: return "character.cursor.ibeam"
        case .marquee: return "rectangle.dashed"
        case .lasso: return "point.topleft.down.to.point.bottomright.curvepath"
        case .crop: return "bolt.fill"
        case .pen: return "pencil.tip"
        case .highlighter: return "highlighter"
        case .eraser: return "eraser"
        case .textbox: return "t.square"
        case .list: return "list.bullet.rectangle"
        }
    }

    public var tooltipTitle: String {
        switch self {
        case .hand: return "Hand / Drag"
        case .text: return "Text Excerpt"
        case .marquee: return "Rect Excerpt"
        case .lasso: return "Lasso Excerpt"
        case .crop: return "Crop Excerpt"
        case .pen: return "Pen"
        case .highlighter: return "Highlighter"
        case .eraser: return "Eraser"
        case .textbox: return "Text Box"
        case .list: return "Select Area"
        }
    }
}

/// The contextual menu belongs to a saved note, independently of any text selection.
enum PDFNoteAction: String, CaseIterable {
    case copyContent = "Copy Note Content"
    case copyTitle = "Copy Note Title"
    case edit = "Edit Note"
    case deleteSegment = "Delete Excerpt Segment"
    case deleteNote = "Delete Note"

    static func actions(for card: NoteCard, segment: UUID?) -> [Self] {
        let parts = card.excerptSegments
        let canRemove = parts.count > 1 && parts.contains { $0.id == segment }
        return allCases.filter { $0 != .deleteSegment || canRemove }
    }
}

enum PDFSelectionCommand: Equatable {
    case copy, emphasize, asTitle, addNote, merge, comment, tag, lookUp, speak, research
    case highlight(Int), edit, splitView, delete
    #if os(iOS)
    case excerpt, reuse
    #endif
}

enum PDFPassageStyle {
    static let radius: CGFloat = 7
    static let arrowHeight: CGFloat = 7
    static let horizontalPadding: CGFloat = 10
    static let verticalPadding: CGFloat = 6
    static let buttonHeight: CGFloat = 28
    static let itemSpacing: CGFloat = 5
    static let iconWidth: CGFloat = 26
    static let labelPadding: CGFloat = 3
    static let pillHeight = buttonHeight + 2 * verticalPadding
    static let fontSize: CGFloat = 11.5
    static let shadowRadius: CGFloat = 6
    static let shadowY: CGFloat = 3
    static let background = Color(white: 0.17).opacity(0.96)
}

/// The action order, labels and palette follow the passage from Mac to touch.
struct PDFSelectionCommands: View {
    let hasTarget: Bool
    let canEmphasize: Bool
    var isEmphasized = false
    var selectedColor: Int? = nil
    var hasText = true
    var deleteLabel = "Delete Note"
    #if os(iOS)
    enum Arrangement: CaseIterable { case inline, compact, paired, stacked }
    var arrangement: Arrangement = .inline
    var largeTargets = false
    var documentOnly = false
    var showNoteMenu: (() -> Void)? = nil
    // Include the space between symbols in the touchable button labels.
    private var minimum: CGFloat { largeTargets ? 44 : PDFPassageStyle.buttonHeight }
    private var height: CGFloat { documentOnly ? 48 : 44 }
    private let spacing: CGFloat = 0
    private let paletteSpacing: CGFloat = 0
    private var gap: CGFloat { arrangement == .compact ? 0 : (documentOnly ? PDFPassageStyle.itemSpacing + 2 : PDFPassageStyle.itemSpacing) }
    private var iconWidth: CGFloat { PDFPassageStyle.iconWidth + gap + (documentOnly ? 3 : 0) }
    private var textPadding: CGFloat { PDFPassageStyle.labelPadding + gap / 2 + (documentOnly ? 1.5 : 0) }
    private var labelSize: CGFloat { largeTargets ? 15 : (documentOnly ? 13.5 : PDFPassageStyle.fontSize) }
    private var iconSize: CGFloat { documentOnly ? 14.5 : 12 }
    private var paletteDotSize: CGFloat { documentOnly ? 15.5 : 13 }
    private var paletteSlotWidth: CGFloat { documentOnly ? 26 : 20 }
    private var separatorHeight: CGFloat { documentOnly ? 17 : 14 }
    #else
    private let minimum: CGFloat = 0
    private let height = PDFPassageStyle.buttonHeight
    private let spacing = PDFPassageStyle.itemSpacing
    private let paletteSpacing: CGFloat = 4
    private let iconWidth = PDFPassageStyle.iconWidth
    private let textPadding = PDFPassageStyle.labelPadding
    private let labelSize = PDFPassageStyle.fontSize
    private let iconSize: CGFloat = 12
    private let paletteDotSize: CGFloat = 13
    private let paletteSlotWidth: CGFloat = 20
    private let separatorHeight: CGFloat = 14
    #endif
    let perform: (PDFSelectionCommand) -> Void

    var body: some View {
        commands
            .buttonStyle(.plain)
            .foregroundStyle(.white)
            .fixedSize()
    }

    @ViewBuilder private var commands: some View {
        #if os(iOS)
        switch arrangement {
        case .inline, .compact:
            inline
        case .paired:
            VStack(spacing: 0) {
                HStack(spacing: 0) { savedLeadActions; copyActions; targetActions; separator; palette }
                annotationRows
            }
        case .stacked:
            VStack(spacing: 0) {
                if largeTargets && hasTarget {
                    if selectedColor != nil { HStack(spacing: 0) { savedLeadActions } }
                    HStack(spacing: 0) { copyActions }
                    HStack(spacing: 0) { targetActions }
                } else {
                    HStack(spacing: 0) { savedLeadActions; copyActions; targetActions }
                }
                palette
                annotationRows
            }
        }
        #else
        inline
        #endif
    }

    private var inline: some View {
        HStack(spacing: spacing) {
            savedLeadActions
            copyActions
            targetActions
            separator
            palette
            separator
            annotations
        }
    }

    @ViewBuilder private var savedLeadActions: some View {
        if selectedColor != nil {
            iconButton("Edit Note", "pencil", .edit)
            textButton("Split View", .splitView)
            iconButton(deleteLabel, "trash", .delete)
            separator
        }
    }

    @ViewBuilder private var copyActions: some View {
        textButton("Copy", .copy)
        if canEmphasize {
            textButton(isEmphasized ? "Unemphasize" : "Emphasize", .emphasize).disabled(!hasText)
        }
    }

    @ViewBuilder private var targetActions: some View {
        if hasTarget {
            textButton("As title", .asTitle).disabled(!hasText)
            if selectedColor == nil {
                textButton("Add to comments", .addNote).disabled(!hasText)
            }
            textButton("Merge", .merge).disabled(selectedColor != nil)
        }
    }

    private var palette: some View {
        HStack(spacing: paletteSpacing) {
            ForEach(0..<5) { index in
                let names = ["Yellow", "Green", "Blue", "Red", "Purple"]
                Button {
                    perform(.highlight(index))
                } label: {
                    Circle().fill(MarginNoteTheme.cardColors(for: index).accent)
                        .frame(width: paletteDotSize, height: paletteDotSize)
                        .overlay { if selectedColor == index { Circle().stroke(.white, lineWidth: 2) } }
                        .frame(width: max(paletteSlotWidth, minimum), height: height)
                        .contentShape(Rectangle())
                }
                #if os(macOS)
                .toolbarHitTarget()
                #endif
                .accessibilityAddTraits(selectedColor == index ? .isSelected : [])
                .accessibilityLabel(names[index] + " highlight")
                .accessibilityIdentifier("pdf-selection-color-\(index)")
            }
        }
    }

    @ViewBuilder private var annotationIcons: some View {
        iconButton("Look Up", "book", .lookUp).disabled(!hasText)
        iconButton("Speak", "speaker.wave.2", .speak).disabled(!hasText)
        iconButton("Add Comment", "text.bubble", .comment)
        iconButton("Add Tag", "tag", .tag)
        iconButton("Research", "sparkles", .research).disabled(!hasText)
    }

    #if os(iOS)
    @ViewBuilder private var excerptActions: some View {
        textButton("Excerpt", .excerpt)
        iconButton("Use selection in card", "rectangle.stack.badge.plus", .reuse)
    }

    @ViewBuilder private var annotationRows: some View {
        if largeTargets && selectedColor == nil {
            HStack(spacing: 0) { annotationIcons }
            HStack(spacing: 0) { excerptActions }
        } else {
            HStack(spacing: 0) { annotations }
        }
    }
    #endif

    @ViewBuilder private var annotations: some View {
        annotationIcons
        if selectedColor != nil {
            #if os(iOS)
            if let showNoteMenu {
                Button(action: showNoteMenu) {
                    Image(systemName: "ellipsis").font(.system(size: 13, weight: .semibold))
                        .frame(width: max(iconWidth, minimum), height: height)
                        .contentShape(Rectangle())
                }
                .accessibilityLabel("More Note Actions")
                .accessibilityIdentifier("pdf-selection-More Note Actions")
            }
            #endif
        } else {
            #if os(iOS)
            separator
            excerptActions
            #else
            Image(systemName: "textformat").font(.system(size: 11)).accessibilityHidden(true)
            #endif
        }
    }

    private var separator: some View {
        Rectangle().fill(.white.opacity(0.25)).frame(width: 1, height: separatorHeight)
    }

    private func textButton(_ name: String, _ action: PDFSelectionCommand) -> some View {
        Button { perform(action) } label: {
            Text(name).font(.system(size: labelSize, weight: .medium))
                .padding(.horizontal, textPadding)
                .frame(minWidth: minimum, minHeight: height).contentShape(Rectangle())
        }
        #if os(macOS)
        .toolbarHitTarget()
        #endif
        .accessibilityIdentifier("pdf-selection-" + name)
    }

    private func iconButton(_ name: String, _ icon: String, _ action: PDFSelectionCommand) -> some View {
        Button { perform(action) } label: {
            Image(systemName: icon).font(.system(size: iconSize)).foregroundStyle(action == .delete ? Color(red: 0.95, green: 0.40, blue: 0.40) : .white.opacity(0.9))
                .frame(width: max(iconWidth, minimum), height: height).contentShape(Rectangle())
        }
        .accessibilityLabel(name).hoverHint(name)
        #if os(macOS)
        .toolbarHitTarget()
        #endif
        .accessibilityIdentifier("pdf-selection-" + name)
    }
}

struct PDFEmphasisCommands: View {
    let phrase: String
    var lookUp: (() -> Void)? = nil
    var speak: (() -> Void)? = nil
    let research: () -> Void
    let delete: () -> Void
    #if os(iOS)
    var documentOnly = false
    private var fontSize: CGFloat { documentOnly ? 13.5 : PDFPassageStyle.fontSize }
    private var separatorHeight: CGFloat { documentOnly ? 17 : 14 }
    private var targetHeight: CGFloat { documentOnly ? 48 : 44 }
    #else
    private let fontSize: CGFloat = PDFPassageStyle.fontSize
    private let separatorHeight: CGFloat = 14
    private let targetHeight: CGFloat = 44
    #endif

    var body: some View {
        HStack(spacing: 5) {
            if let lookUp {
                Button(action: lookUp) { Text("Look Up").padding(.horizontal, 4).emphasisButtonTarget(height: targetHeight) }
                    .disabled(phrase.isEmpty)
                    .accessibilityValue(phrase)
                Rectangle().fill(.white.opacity(0.25)).frame(width: 1, height: separatorHeight)
            }
            if let speak {
                Button(action: speak) {
                    Image(systemName: "speaker.wave.2").padding(.horizontal, 4).emphasisButtonTarget(minWidth: 26, height: targetHeight)
                }
                .disabled(phrase.isEmpty)
                .accessibilityLabel("Speak")
                .accessibilityValue(phrase)
                .hoverHint("Speak")
                Rectangle().fill(.white.opacity(0.25)).frame(width: 1, height: separatorHeight)
            }
            Button(action: research) { Text("Research").padding(.horizontal, 4).emphasisButtonTarget(height: targetHeight) }
                .disabled(phrase.isEmpty)
                .accessibilityValue(phrase)
            Rectangle().fill(.white.opacity(0.25)).frame(width: 1, height: separatorHeight)
            Button(action: delete) {
                Image(systemName: "trash").padding(.horizontal, 4).emphasisButtonTarget(minWidth: 26, height: targetHeight)
            }
            .accessibilityLabel("Delete Emphasis")
            .hoverHint("Delete Emphasis")
        }
        .font(.system(size: fontSize, weight: .medium)).foregroundStyle(.white)
        .buttonStyle(.plain).fixedSize()
    }
}

private extension View {
    @ViewBuilder func emphasisButtonTarget(minWidth: CGFloat? = nil, height: CGFloat = 44) -> some View {
        #if os(macOS)
        toolbarHitTarget(minWidth: minWidth)
        #else
        frame(minWidth: 44, minHeight: height).contentShape(Rectangle())
        #endif
    }
}
