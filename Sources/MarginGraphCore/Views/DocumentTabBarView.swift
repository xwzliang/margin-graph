import SwiftUI
import AppKit

public struct DocumentTabBarView: View {
    public var documents: [Document]
    public var activeDocument: Document?
    var activeProgress: ReadingProgress?

    func showingProgress(position: Int, total: Int) -> Self {
        var bar = self
        bar.activeProgress = activeDocument.flatMap { ReadingProgress($0, position: position, total: total) }
        return bar
    }
    public var onSelectDocument: (Document) -> Void
    public var onCloseDocument: ((Document) -> Void)?
    public var onAddDocument: (() -> Void)?
    public var onManageDocuments: (() -> Void)?

    @State private var showingDocuments = false
    @State private var hoveredDocID: UUID? = nil

    public init(
        documents: [Document],
        activeDocument: Document?,
        onSelectDocument: @escaping (Document) -> Void,
        onCloseDocument: ((Document) -> Void)? = nil,
        onAddDocument: (() -> Void)? = nil,
        onManageDocuments: (() -> Void)? = nil
    ) {
        self.documents = documents
        self.activeDocument = activeDocument
        self.onSelectDocument = onSelectDocument
        self.onCloseDocument = onCloseDocument
        self.onAddDocument = onAddDocument
        self.onManageDocuments = onManageDocuments
    }

    private func scrollToActiveTab(proxy: ScrollViewProxy) {
        let matchingDoc = documents.first(where: { $0.id == activeDocument?.id || $0.md5 == activeDocument?.md5 })
        if let targetID = matchingDoc?.id {
            withAnimation(.easeInOut(duration: 0.2)) {
                proxy.scrollTo(targetID, anchor: .center)
            }
        }
    }

    public var body: some View {
        HStack(spacing: 0) {
            // Horizontal scrollable tabs with auto-scrolling
            ScrollViewReader { proxy in
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 2) {
                        ForEach(documents, id: \.id) { doc in
                            tabItem(for: doc)
                                .id(doc.id)
                        }

                        // Add Document (+) button
                        if let onAddDocument {
                            Button(action: onAddDocument) {
                                Image(systemName: "plus")
                                    .font(.system(size: 11, weight: .semibold))
                                    .foregroundStyle(Color.secondary)
                                    .frame(width: 26, height: 26)
                                    .background(Color.secondary.opacity(0.1), in: RoundedRectangle(cornerRadius: 4))
                                    .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                            .padding(.leading, 4)
                            .appTooltip("Add Document to Notebook…")
                        }

                        // Tab switcher dropdown menu for quick access to all documents
                        if documents.count > 1 {
                            Button { showingDocuments = true } label: {
                                Image(systemName: "chevron.down")
                                    .font(.system(size: 9.5, weight: .semibold))
                                    .foregroundStyle(Color.secondary)
                                    .frame(width: 22, height: 26)
                                    .background(Color.secondary.opacity(0.08), in: RoundedRectangle(cornerRadius: 4))
                                    .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                            .padding(.leading, 2)
                            .appTooltip("All Study Documents")
                            .anchorPreference(key: DocumentChooser.self, value: .bounds) { anchor in
                                guard showingDocuments else { return nil }
                                return DocumentChooser.Request(anchor: anchor, documents: documents, active: activeDocument,
                                                               select: onSelectDocument, dismiss: { showingDocuments = false })
                            }
                        }
                    }
                    .padding(.horizontal, 8)
                    .padding(.top, 4)
                }
                .onAppear {
                    scrollToActiveTab(proxy: proxy)
                }
                .onChange(of: activeDocument?.id) {
                    scrollToActiveTab(proxy: proxy)
                }
                .onChange(of: activeDocument?.md5) {
                    scrollToActiveTab(proxy: proxy)
                }
            }

            Spacer(minLength: 8)

            // Trailing "Manage" button
            if let onManageDocuments {
                Button(action: onManageDocuments) {
                    ManageDocumentsLabel()
                }
                .buttonStyle(.plain)
                .padding(.trailing, 10)
                .accessibilityLabel("Manage Notebook Documents")
            }
        }
        .frame(height: MarginNoteTheme.documentTabHeight)
        .background(MarginNoteTheme.documentTabBarBackground)
        .overlay(
            Rectangle()
                .frame(height: 0.5)
                .foregroundStyle(MarginNoteTheme.separatorColor),
            alignment: .bottom
        )
    }

    fileprivate static func format(for doc: Document) -> DocumentFormatStyle {
        let docType = doc.documentType.isEmpty ? MediaDocumentHelper.documentType(for: URL(fileURLWithPath: doc.filePath)) : doc.documentType
        return DocumentFormatStyle(docType)
    }

    @ViewBuilder
    private func tabItem(for doc: Document) -> some View {
        let isActive = (activeDocument?.id == doc.id || activeDocument?.md5 == doc.md5)
        let isHovered = (hoveredDocID == doc.id)
        HStack(spacing: 6) {
            DocumentTabLabel(format: Self.format(for: doc), title: doc.title, active: isActive, count: documents.count,
                             progress: isActive ? activeProgress ?? ReadingProgress(doc) : ReadingProgress(doc))

            // Close (x) button
            if documents.count > 1, let onCloseDocument {
                Button {
                    onCloseDocument(doc)
                } label: {
                    Image(systemName: "xmark")
                        .font(.system(size: 8, weight: .bold))
                        .foregroundStyle((isHovered || isActive) ? Color.secondary : Color.clear)
                        .frame(width: 18, height: 18)
                        .background(
                            Circle()
                                .fill(isHovered ? Color.secondary.opacity(0.18) : Color.clear)
                        )
                }
                .buttonStyle(.plain)
                .appTooltip("Close Document Tab")
            }
        }
        .padding(.horizontal, 8)
        .frame(height: 28)
        .background(
            ZStack(alignment: .top) {
                UnevenRoundedRectangle(
                    topLeadingRadius: 5,
                    bottomLeadingRadius: 0,
                    bottomTrailingRadius: 0,
                    topTrailingRadius: 5
                )
                .fill(isActive ? MarginNoteTheme.documentPaper : (isHovered ? MarginNoteTheme.separatorColor : Color.clear))

                // Active tab top indicator accent line
                if isActive {
                    UnevenRoundedRectangle(
                        topLeadingRadius: 5,
                        bottomLeadingRadius: 0,
                        bottomTrailingRadius: 0,
                        topTrailingRadius: 5
                    )
                    .fill(Color.accentColor)
                    .frame(height: 2)
                }
            }
        )
        .overlay(
            UnevenRoundedRectangle(
                topLeadingRadius: 5,
                bottomLeadingRadius: 0,
                bottomTrailingRadius: 0,
                topTrailingRadius: 5
            )
            .stroke(isActive ? MarginNoteTheme.separatorColor : Color.clear, lineWidth: 0.5)
        )
        .contentShape(Rectangle())
        .onTapGesture {
            onSelectDocument(doc)
        }
        .onHover { inside in
            if inside {
                hoveredDocID = doc.id
            } else if hoveredDocID == doc.id {
                hoveredDocID = nil
            }
        }
    }
}

// The scrolling tab strip is too short to own a chooser. Resolve the
// button anchor in the enclosing PDF or media pane as it resizes.
enum DocumentChooser: PreferenceKey {
    struct Request {
        let anchor: Anchor<CGRect>
        let documents: [Document]
        let active: Document?
        let select: (Document) -> Void
        let dismiss: () -> Void
        var manage: (() -> Void)? = nil
        var rowCount: Int { documents.count + (manage == nil ? 0 : 1) }
    }
    static var defaultValue: Request? { nil }
    static func reduce(value: inout Request?, nextValue: () -> Request?) { value = nextValue() ?? value }
}

extension View {
    func documentChooser() -> some View {
        overlayPreferenceValue(DocumentChooser.self) { request in
            if let request {
                GeometryReader { pane in
                    InWindowPopoverContainer(anchorFrame: pane[request.anchor], containerWidth: pane.size.width,
                                             containerHeight: pane.size.height, popoverWidth: 290,
                                             onDismiss: request.dismiss) {
                        ScrollView {
                            LazyVStack(spacing: 0) {
                                ForEach(request.documents, id: \.id) { document in
                                    let active = request.active?.id == document.id || request.active?.md5 == document.md5
                                    Button {
                                        request.dismiss()
                                        request.select(document)
                                    } label: {
                                        ShelfMenuLabel(title: document.title, icon: active ? "checkmark" :
                                            DocumentTabBarView.format(for: document).symbol)
                                    }
                                    .accessibilityAddTraits(active ? .isSelected : [])
                                }
                                if let manage = request.manage {
                                    Button {
                                        request.dismiss()
                                        manage()
                                    } label: {
                                        ShelfMenuLabel(title: "Manage Documents…", icon: "doc.on.doc")
                                    }
                                }
                            }.buttonStyle(.plain)
                        }
                        .scrollBounceBehavior(.basedOnSize)
                        .frame(height: min(CGFloat(request.rowCount) * 30, 320, max(0, pane.size.height - 48)))
                        .padding(6)
                    }
                }
            }
        }
    }
}
