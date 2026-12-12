import SwiftUI

struct DocumentBibliographyButton: View {
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Image(systemName: MarginNoteTheme.Toolbar.bibliographyIcon)
                .font(.system(size: 14))
                .foregroundStyle(Color(white: 0.35))
                .frame(width: 24, height: 24)
                .enlargedHitTarget(width: MarginNoteTheme.Toolbar.utilityWidth, height: 28)
        }
        .buttonStyle(.plain)
        .accessibilityLabel("Linked BibTeX")
        .marginNoteTooltip("Linked BibTeX")
    }
}
