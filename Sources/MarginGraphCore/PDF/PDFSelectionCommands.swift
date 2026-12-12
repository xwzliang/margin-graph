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

enum PDFSelectionCommand: Equatable {
    case copy, emphasize, asTitle, addNote, merge, comment, tag, research
    case highlight(Int), edit, delete
    #if os(iOS)
    case excerpt, reuse
    #endif
}

/// The action order, labels and palette follow the passage from Mac to touch.
struct PDFSelectionCommands: View {
    let hasTarget: Bool
    let canEmphasize: Bool
    var selectedColor: Int? = nil
    var hasText = true
    var deleteLabel = "Delete Note"
    let perform: (PDFSelectionCommand) -> Void

    #if os(iOS)
    private let minimum: CGFloat = 44
    #else
    private let minimum: CGFloat = 0
    #endif

    var body: some View {
        HStack(spacing: 5) {
            textButton("Copy", .copy)
            if canEmphasize { textButton("Emphasize", .emphasize).disabled(!hasText) }
            if hasTarget {
                textButton("As title", .asTitle).disabled(!hasText)
                textButton("Add note", .addNote).disabled(!hasText)
                textButton("Merge", .merge).disabled(selectedColor != nil)
            }
            separator
            HStack(spacing: 4) {
                ForEach(0..<5) { index in
                    let names = ["Yellow", "Green", "Blue", "Red", "Purple"]
                    Button {
                        perform(.highlight(index))
                    } label: {
                        Circle().fill(MarginNoteTheme.cardColors(for: index).accent)
                            .frame(width: 13, height: 13)
                            .overlay { if selectedColor == index { Circle().stroke(.white, lineWidth: 2) } }
                            .frame(width: max(20, minimum), height: max(26, minimum))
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
            separator
            iconButton("Add Comment", "text.bubble", .comment)
            iconButton("Add Tag", "tag", .tag)
            iconButton("Research", "sparkles", .research).disabled(!hasText)
            if selectedColor != nil {
                iconButton("Edit Card", "textformat", .edit)
                separator
                iconButton(deleteLabel, "trash", .delete)
            } else {
                #if os(iOS)
                separator
                textButton("Excerpt", .excerpt)
                iconButton("Use selection in card", "rectangle.stack.badge.plus", .reuse)
                #else
                Image(systemName: "textformat").font(.system(size: 11)).accessibilityHidden(true)
                #endif
            }
        }
        .buttonStyle(.plain)
        .foregroundStyle(.white)
        .fixedSize()
    }

    private var separator: some View {
        Rectangle().fill(.white.opacity(0.25)).frame(width: 1, height: 14)
    }

    private func textButton(_ name: String, _ action: PDFSelectionCommand) -> some View {
        Button { perform(action) } label: {
            Text(name).font(.system(size: minimum > 0 ? 13 : 11.5, weight: .medium))
                .padding(.horizontal, 3)
                .frame(minWidth: minimum, minHeight: max(28, minimum)).contentShape(Rectangle())
        }
        #if os(macOS)
        .toolbarHitTarget()
        #endif
        .accessibilityIdentifier("pdf-selection-" + name)
    }

    private func iconButton(_ name: String, _ icon: String, _ action: PDFSelectionCommand) -> some View {
        Button { perform(action) } label: {
            Image(systemName: icon).font(.system(size: 12)).foregroundStyle(action == .delete ? Color(red: 0.95, green: 0.40, blue: 0.40) : .white.opacity(0.9))
                .frame(width: max(26, minimum), height: max(28, minimum)).contentShape(Rectangle())
        }
        .accessibilityLabel(name).help(name)
        #if os(macOS)
        .toolbarHitTarget()
        #endif
        .accessibilityIdentifier("pdf-selection-" + name)
    }
}

struct PDFEmphasisCommands: View {
    let phrase: String
    let research: () -> Void
    let delete: () -> Void

    var body: some View {
        HStack(spacing: 5) {
            Button(action: research) { Text("Research").padding(.horizontal, 4).emphasisButtonTarget() }
                .disabled(phrase.isEmpty)
                .help("Research")
                .accessibilityValue(phrase)
            Rectangle().fill(.white.opacity(0.25)).frame(width: 1, height: 14)
            Button(action: delete) {
                Image(systemName: "trash").padding(.horizontal, 4).emphasisButtonTarget(minWidth: 26)
            }
            .accessibilityLabel("Delete Emphasis")
            .help("Delete Emphasis")
        }
        .font(.system(size: 11.5, weight: .medium)).foregroundStyle(.white)
        .buttonStyle(.plain).fixedSize()
    }
}

private extension View {
    @ViewBuilder func emphasisButtonTarget(minWidth: CGFloat? = nil) -> some View {
        #if os(macOS)
        toolbarHitTarget(minWidth: minWidth)
        #else
        frame(minWidth: 44, minHeight: 44).contentShape(Rectangle())
        #endif
    }
}
