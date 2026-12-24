import SwiftUI
#if os(macOS)
import AppKit
#endif

public enum PDFReaderDisplayMode: String, CaseIterable, Identifiable, Sendable {
    case singlePage
    case continuous

    public var id: String { rawValue }
}

public struct DocumentOptionsMenuView: View {
    public static let width = StudyToolbarMenu.width
    #if os(iOS)
    @ScaledMetric(relativeTo: .caption) private var textSize: CGFloat = 12
    #else
    private let textSize: CGFloat = 12
    #endif

    public var isReflowable: Bool
    public var displayMode: PDFReaderDisplayMode
    public var onSelectDisplayMode: (PDFReaderDisplayMode) -> Void
    public var onOpenReadingAppearance: () -> Void
    private let captureOCR: Bool
    private let onCaptureOCR: (() -> Void)?
    public var onExportPDF: (() -> Void)?
    public var onImportHighlights: (() -> Void)?
    public var onReplacePDF: (() -> Void)?
    public var onRestorePreviousPDF: (() -> Void)?
    public var onRedoPDFReplacement: (() -> Void)?
    private let onMoreActions: (() -> Void)?
    private let onNotebookSettings: (() -> Void)?
    private let currentViewMode: NotebookViewMode
    private let onSelectViewMode: ((NotebookViewMode) -> Void)?
    private let showsDocumentTabs: Bool
    private let onToggleDocumentTabs: (() -> Void)?

    private var hoverColor: Color {
        #if os(macOS)
        Color(NSColor.selectedContentBackgroundColor)
        #else
        Color.accentColor
        #endif
    }

    @State private var hoveredItem: String? = nil

    public init(
        isReflowable: Bool,
        displayMode: PDFReaderDisplayMode,
        onSelectDisplayMode: @escaping (PDFReaderDisplayMode) -> Void,
        onOpenReadingAppearance: @escaping () -> Void,
        captureOCR: Bool = false,
        onCaptureOCR: (() -> Void)? = nil,
        onExportPDF: (() -> Void)? = nil,
        onImportHighlights: (() -> Void)? = nil,
        onReplacePDF: (() -> Void)? = nil,
        onRestorePreviousPDF: (() -> Void)? = nil,
        onRedoPDFReplacement: (() -> Void)? = nil,
        onMoreActions: (() -> Void)? = nil,
        onNotebookSettings: (() -> Void)? = nil,
        currentViewMode: NotebookViewMode = .document,
        onSelectViewMode: ((NotebookViewMode) -> Void)? = nil,
        showsDocumentTabs: Bool = true,
        onToggleDocumentTabs: (() -> Void)? = nil
    ) {
        self.isReflowable = isReflowable
        self.displayMode = displayMode
        self.onSelectDisplayMode = onSelectDisplayMode
        self.onOpenReadingAppearance = onOpenReadingAppearance
        self.captureOCR = captureOCR
        self.onCaptureOCR = onCaptureOCR
        self.onExportPDF = onExportPDF
        self.onImportHighlights = onImportHighlights
        self.onReplacePDF = onReplacePDF
        self.onRestorePreviousPDF = onRestorePreviousPDF
        self.onRedoPDFReplacement = onRedoPDFReplacement
        self.onMoreActions = onMoreActions
        self.onNotebookSettings = onNotebookSettings
        self.currentViewMode = currentViewMode
        self.onSelectViewMode = onSelectViewMode
        self.showsDocumentTabs = showsDocumentTabs
        self.onToggleDocumentTabs = onToggleDocumentTabs
    }

    public var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            if let onSelectViewMode {
                NotebookViewModeSection(current: currentViewMode, hasDocument: true, select: onSelectViewMode)
                Divider().padding(.vertical, 3).padding(.horizontal, 4)
            }
            if isReflowable {
                menuRow(
                    id: "reading_appearance",
                    title: "Reading Appearance…",
                    icon: "textformat.size",
                    isSelected: false
                ) {
                    onOpenReadingAppearance()
                }

                Divider()
                    .padding(.vertical, 3)
                    .padding(.horizontal, 4)
            }

            menuRow(
                id: "continuous",
                title: "Continuous Scroll",
                icon: "doc.text",
                isSelected: displayMode == .continuous
            ) {
                onSelectDisplayMode(.continuous)
            }

            menuRow(
                id: "singlePage",
                title: "Single Page",
                icon: "doc",
                isSelected: displayMode == .singlePage
            ) {
                onSelectDisplayMode(.singlePage)
            }

            if let onToggleDocumentTabs {
                menuRow(
                    id: "document_tabs",
                    title: showsDocumentTabs ? "Hide Document Tabs" : "Show Document Tabs",
                    icon: showsDocumentTabs ? "eye.slash" : "rectangle.topthird.inset.filled",
                    isSelected: false,
                    action: onToggleDocumentTabs
                )
            }

            if onImportHighlights != nil || onReplacePDF != nil || onRestorePreviousPDF != nil || onRedoPDFReplacement != nil {
                Divider()
                    .padding(.vertical, 3)
                    .padding(.horizontal, 4)
            }

            if let onCaptureOCR {
                menuRow(id: "capture_ocr", title: "Capture Image + OCR", icon: "text.viewfinder",
                        isSelected: captureOCR, action: onCaptureOCR)
            }

            if let onExportPDF {
                menuRow(id: "export_pdf", title: "Export Annotated PDF…", icon: "square.and.arrow.up",
                        isSelected: false, action: onExportPDF)
            }
            if let onImportHighlights {
                menuRow(
                    id: "import_highlights",
                    title: "Import PDF Highlights…",
                    icon: "highlighter",
                    isSelected: false
                ) {
                    onImportHighlights()
                }
            }

            if let onReplacePDF {
                menuRow(
                    id: "replace_pdf",
                    title: "Replace PDF…",
                    icon: "arrow.clockwise",
                    isSelected: false,
                    action: onReplacePDF
                )
            }

            if let onRestorePreviousPDF {
                menuRow(
                    id: "restore_pdf",
                    title: "Restore Previous PDF",
                    icon: "arrow.uturn.backward",
                    isSelected: false,
                    action: onRestorePreviousPDF
                )
            }

            if let onRedoPDFReplacement {
                menuRow(
                    id: "redo_pdf_replacement",
                    title: "Redo PDF Replacement",
                    icon: "arrow.uturn.forward",
                    isSelected: false,
                    action: onRedoPDFReplacement
                )
            }

            if onMoreActions != nil || onNotebookSettings != nil {
                Divider().padding(.vertical, 3).padding(.horizontal, 4)
            }
            if let onMoreActions {
                menuRow(id: "more", title: "More document actions", icon: "ellipsis",
                        isSelected: false, submenu: true, action: onMoreActions)
            }
            if let onNotebookSettings {
                menuRow(id: "notebook", title: "Notebook Settings", icon: "slider.horizontal.3",
                        isSelected: false, submenu: true, action: onNotebookSettings)
            }
        }
        .padding(6)
        .frame(maxWidth: Self.width)
    }

    @ViewBuilder
    private func menuRow(
        id: String,
        title: String,
        icon: String,
        isSelected: Bool,
        submenu: Bool = false,
        action: @escaping () -> Void
    ) -> some View {
        let isHovered = hoveredItem == id
        Button(action: action) {
            HStack(spacing: 8) {
                if isSelected {
                    Image(systemName: "checkmark")
                        .font(.system(size: 11, weight: .bold))
                        .foregroundStyle(MarginNoteTheme.Toolbar.selection)
                        .frame(width: 14)
                } else {
                    Image(systemName: icon)
                        .font(.system(size: 11))
                        .foregroundStyle(Color.secondary)
                        .frame(width: 14)
                }

                Text(title)
                    .font(.system(size: textSize, weight: isSelected ? .medium : .regular))
                    .foregroundStyle(isSelected ? Color.primary : Color.primary.opacity(0.9))
                    .multilineTextAlignment(.leading)
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(maxWidth: .infinity, alignment: .leading)
                if submenu {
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
                RoundedRectangle(cornerRadius: 5)
                    .fill(isHovered ? hoverColor.opacity(0.15) : Color.clear)
            )
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(title)
        .accessibilityAddTraits(isSelected ? .isSelected : [])
        .onHover { hovering in
            if hovering {
                hoveredItem = id
            } else if hoveredItem == id {
                hoveredItem = nil
            }
        }
    }
}
