import SwiftUI

enum PDFSelectionCommand: Equatable {
    case copy, emphasize, asTitle, addNote, merge, comment, tag, research
    case highlight(Int)
}

/// The action order, labels and palette follow the passage from Mac to touch.
struct PDFSelectionCommands: View {
    let hasTarget: Bool
    let canEmphasize: Bool
    let perform: (PDFSelectionCommand) -> Void

    #if os(iOS)
    private let minimum: CGFloat = 44
    #else
    private let minimum: CGFloat = 0
    #endif

    var body: some View {
        HStack(spacing: 5) {
            textButton("Copy", .copy)
            if canEmphasize { textButton("Emphasize", .emphasize) }
            if hasTarget {
                textButton("As title", .asTitle)
                textButton("Add note", .addNote)
                textButton("Merge", .merge)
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
                            .frame(width: max(20, minimum), height: max(26, minimum))
                            .contentShape(Rectangle())
                    }
                    .accessibilityLabel(names[index] + " highlight")
                    .accessibilityIdentifier("pdf-selection-color-\(index)")
                }
            }
            separator
            iconButton("Add Comment", "text.bubble", .comment)
            iconButton("Add Tag", "tag", .tag)
            iconButton("Research", "sparkles", .research)
            #if os(macOS)
            Image(systemName: "textformat").font(.system(size: 11)).accessibilityHidden(true)
            #endif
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
        .accessibilityIdentifier("pdf-selection-" + name)
    }

    private func iconButton(_ name: String, _ icon: String, _ action: PDFSelectionCommand) -> some View {
        Button { perform(action) } label: {
            Image(systemName: icon).font(.system(size: 12)).foregroundStyle(.white.opacity(0.9))
                .frame(width: max(26, minimum), height: max(28, minimum)).contentShape(Rectangle())
        }
        .accessibilityLabel(name).help(name)
        .accessibilityIdentifier("pdf-selection-" + name)
    }
}
