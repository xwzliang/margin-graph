import SwiftUI
import AppKit
import PDFKit

private struct PDFToolbarButtonFrameKey: PreferenceKey {
    static let defaultValue: [String: CGRect] = [:]
    static func reduce(value: inout [String: CGRect], nextValue: () -> [String: CGRect]) {
        value.merge(nextValue()) { $1 }
    }
}

public struct MarginNotePDFContainerView: View {
    public var manager: PDFDocumentManager
    public var cards: [NoteCard]
    public var selectedCardID: UUID?
    public var activeToolbarOwner: ToolbarOwner
    public var jumpTarget: PDFJumpTarget?
    public var studyDocuments: [Document]
    public var activeDocument: Document?
    public var showsDocumentTabBar: Bool
    public var isDocumentTabBarVisible: Bool
    public var onToggleDocumentTabBar: (() -> Void)?
    public var showsReaderControls: Bool
    private let navigation: ReaderNavigation?
    public var onPageClick: (() -> Void)?
    public var currentViewMode: NotebookViewMode
    public var onSelectViewMode: ((NotebookViewMode) -> Void)?
    public var onSwitchDocument: ((Document) -> Void)?
    public var onCloseDocument: ((Document) -> Void)?
    public var onAddDocument: (() -> Void)?
    public var onManageDocuments: (() -> Void)?
    public var onExcerpt: (PDFExcerpt) -> Void
    public var onCreateCardWithColor: ((PDFExcerpt, Int) -> Void)?
    public var onCleanPageNumbers: (() -> Void)?
    public var onEditCard: ((UUID) -> Void)?
    public var onShowInSplitView: ((UUID) -> Void)?
    public var onChangeCardColor: ((UUID, Int) -> Void)?
    public var onDeleteCard: ((UUID) -> Void)?
    public var onDeleteSegment: ((UUID, UUID) -> Void)?
    public var onSelectCard: ((UUID?) -> Void)?
    public var onUpdateCardHighlight: ((UUID, UUID?, String, [HighlightRect], CGPoint, CGPoint) -> Void)?
    public var onAsTitle: ((UUID, String) -> Void)?
    public var onAddToComments: ((UUID, String) -> Void)?
    public var onUpdateCardTags: ((UUID, [String]) -> Void)?
    public var onCreateCardWithComment: ((PDFExcerpt, String) -> Void)?
    public var onCreateCardWithTags: ((PDFExcerpt, [String]) -> UUID?)?
    public var onMerge: ((UUID, String, [HighlightRect]) -> Void)?
    public var onEmphasize: ((UUID, String, [HighlightRect]) -> Void)?
    public var onDeleteEmphasis: ((UUID, String, [HighlightRect]) -> Void)?
    public var bookmarks: Set<Int>
    public var onToggleBookmark: ((Int, Bool) -> Void)?
    public var initialPageIndex: Int
    public var initialPageOffsetY: CGFloat
    public var onPageChanged: ((Int) -> Void)?
    public var onPositionChanged: ((Int, CGFloat) -> Void)?
    public var onUpdateTypography: ((TypographyOptions) -> Void)?
    public var onImportHighlights: (() -> Void)?
    public var onReplacePDF: (() -> Void)?
    public var onFindPDFReplacementHistory: (() async -> PDFDocumentReplacement.History?)?
    public var onRestorePreviousPDF: ((URL) -> Void)?
    public var onRedoPDFReplacement: ((URL) -> Void)?
    public var onOpenBibliography: (() -> Void)?

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var hidesPageNumbers = false
    @State private var captureOCR = false
    @State private var activeTool: MarginNotePDFTool = .hand
    @State private var highlightColor: Color = .yellow
    @State private var currentPageIndex: Int = 0
    @State private var totalPageCount: Int = 1
    @State private var isSearching: Bool = false
    @State private var searchQuery: String = ""
    @State private var currentMatchIndex: Int = 0
    @State private var totalMatches: Int = 0
    @State private var bookmarkedPages: Set<Int> = []
    @State private var showBookmarksPopover: Bool = false
    @State private var showTableOfContentsPopover: Bool = false
    @State private var showTypographyPopover: Bool = false
    @State private var exportPDF = false
    @State private var showMoreOptionsPopover: Bool = false
    @State private var lookupRequest: DictionaryLookupRequest? = nil
    @State private var quickCommentRequest: QuickCommentRequest? = nil
    @State private var quickTagRequest: QuickTagRequest? = nil
    @State private var dismissToolbarToken: Int = 0

    private struct QuickCommentRequest: Identifiable {
        let id = UUID()
        let cardID: UUID?
        let excerpt: PDFExcerpt?
        let existingNotes: String
        let anchorFrame: CGRect
    }

    private struct QuickTagRequest: Identifiable {
        let id = UUID()
        var cardID: UUID?
        let excerpt: PDFExcerpt?
        let initialTags: [String]
        let anchorFrame: CGRect
    }
    @State private var showDictionarySettings: Bool = false
    @State private var pdfCanvasOrigin: CGPoint = .zero
    @State private var pdfReplacementHistory: (current: URL, history: PDFDocumentReplacement.History)?
    @State private var tocButtonFrame: CGRect? = nil
    @State private var bookmarksButtonFrame: CGRect? = nil
    @State private var typographyButtonFrame: CGRect? = nil
    @State private var moreOptionsButtonFrame: CGRect? = nil
    @State private var displayMode: PDFReaderDisplayMode = .continuous
    @StateObject private var history: PDFReaderHistory
    @State private var showPageBanner: Bool = false
    @State private var hideBannerTask: Task<Void, Never>? = nil
    @State private var showGoToPageDialog: Bool = false
    @State private var goToPageText: String = ""

    public init(
        manager: PDFDocumentManager,
        history: PDFReaderHistory? = nil,
        cards: [NoteCard],
        selectedCardID: UUID? = nil,
        activeToolbarOwner: ToolbarOwner = .none,
        jumpTarget: PDFJumpTarget? = nil,
        studyDocuments: [Document] = [],
        activeDocument: Document? = nil,
        showsDocumentTabBar: Bool = false,
        isDocumentTabBarVisible: Bool = true,
        onToggleDocumentTabBar: (() -> Void)? = nil,
        showsReaderControls: Bool = true,
        navigation: ReaderNavigation? = nil,
        onPageClick: (() -> Void)? = nil,
        currentViewMode: NotebookViewMode = .document,
        onSelectViewMode: ((NotebookViewMode) -> Void)? = nil,
        bookmarks: Set<Int> = [],
        initialPageIndex: Int = 0,
        initialPageOffsetY: CGFloat = 0,
        onPageChanged: ((Int) -> Void)? = nil,
        onPositionChanged: ((Int, CGFloat) -> Void)? = nil,
        onSwitchDocument: ((Document) -> Void)? = nil,
        onCloseDocument: ((Document) -> Void)? = nil,
        onAddDocument: (() -> Void)? = nil,
        onManageDocuments: (() -> Void)? = nil,
        onToggleBookmark: ((Int, Bool) -> Void)? = nil,
        onExcerpt: @escaping (PDFExcerpt) -> Void,
        onCreateCardWithColor: ((PDFExcerpt, Int) -> Void)? = nil,
        onEditCard: ((UUID) -> Void)? = nil,
        onShowInSplitView: ((UUID) -> Void)? = nil,
        onChangeCardColor: ((UUID, Int) -> Void)? = nil,
        onDeleteCard: ((UUID) -> Void)? = nil,
        onDeleteSegment: ((UUID, UUID) -> Void)? = nil,
        onSelectCard: ((UUID?) -> Void)? = nil,
        onUpdateCardHighlight: ((UUID, UUID?, String, [HighlightRect], CGPoint, CGPoint) -> Void)? = nil,
        onAsTitle: ((UUID, String) -> Void)? = nil,
        onAddToComments: ((UUID, String) -> Void)? = nil,
        onUpdateCardTags: ((UUID, [String]) -> Void)? = nil,
        onCreateCardWithComment: ((PDFExcerpt, String) -> Void)? = nil,
        onCreateCardWithTags: ((PDFExcerpt, [String]) -> UUID?)? = nil,
        onMerge: ((UUID, String, [HighlightRect]) -> Void)? = nil,
        onEmphasize: ((UUID, String, [HighlightRect]) -> Void)? = nil,
        onDeleteEmphasis: ((UUID, String, [HighlightRect]) -> Void)? = nil,
        onUpdateTypography: ((TypographyOptions) -> Void)? = nil,
        onImportHighlights: (() -> Void)? = nil,
        onReplacePDF: (() -> Void)? = nil,
        onFindPDFReplacementHistory: (() async -> PDFDocumentReplacement.History?)? = nil,
        onRestorePreviousPDF: ((URL) -> Void)? = nil,
        onRedoPDFReplacement: ((URL) -> Void)? = nil,
        onCleanPageNumbers: (() -> Void)? = nil,
        onOpenBibliography: (() -> Void)? = nil
    ) {
        self.onCleanPageNumbers = onCleanPageNumbers
        self._history = StateObject(wrappedValue: history ?? PDFReaderHistory())
        self.manager = manager
        self.cards = cards
        self.selectedCardID = selectedCardID
        self.activeToolbarOwner = activeToolbarOwner
        self.jumpTarget = jumpTarget
        self.studyDocuments = studyDocuments
        self.activeDocument = activeDocument
        self.showsDocumentTabBar = showsDocumentTabBar
        self.isDocumentTabBarVisible = isDocumentTabBarVisible
        self.onToggleDocumentTabBar = onToggleDocumentTabBar
        self.showsReaderControls = showsReaderControls
        self.navigation = navigation
        self.onPageClick = onPageClick
        self.currentViewMode = currentViewMode
        self.onSelectViewMode = onSelectViewMode
        self.bookmarks = bookmarks
        self.initialPageIndex = initialPageIndex
        self.initialPageOffsetY = initialPageOffsetY
        self.onPageChanged = onPageChanged
        self.onPositionChanged = onPositionChanged
        self.onSwitchDocument = onSwitchDocument
        self.onCloseDocument = onCloseDocument
        self.onAddDocument = onAddDocument
        self.onManageDocuments = onManageDocuments
        self.onToggleBookmark = onToggleBookmark
        self.onExcerpt = onExcerpt
        self.onCreateCardWithColor = onCreateCardWithColor
        self.onEditCard = onEditCard
        self.onShowInSplitView = onShowInSplitView
        self.onChangeCardColor = onChangeCardColor
        self.onDeleteCard = onDeleteCard
        self.onDeleteSegment = onDeleteSegment
        self.onSelectCard = onSelectCard
        self.onUpdateCardHighlight = onUpdateCardHighlight
        self.onAsTitle = onAsTitle
        self.onAddToComments = onAddToComments
        self.onUpdateCardTags = onUpdateCardTags
        self.onCreateCardWithComment = onCreateCardWithComment
        self.onCreateCardWithTags = onCreateCardWithTags
        self.onMerge = onMerge
        self.onEmphasize = onEmphasize
        self.onDeleteEmphasis = onDeleteEmphasis
        self.onUpdateTypography = onUpdateTypography
        self.onImportHighlights = onImportHighlights
        self.onReplacePDF = onReplacePDF
        self.onFindPDFReplacementHistory = onFindPDFReplacementHistory
        self.onRestorePreviousPDF = onRestorePreviousPDF
        self.onRedoPDFReplacement = onRedoPDFReplacement
        self.onOpenBibliography = onOpenBibliography
        self.initialPageIndex = initialPageIndex
        self.onPageChanged = onPageChanged
        self._currentPageIndex = State(initialValue: initialPageIndex)
        self._bookmarkedPages = State(initialValue: bookmarks)
    }

    private func closeSearch() {
        isSearching = false
        searchQuery = ""
        currentMatchIndex = 0
        totalMatches = 0
    }

    private func stepMatch(_ direction: Int) {
        guard totalMatches > 0 else { return }
        currentMatchIndex = (currentMatchIndex + direction + totalMatches) % totalMatches
    }

    private var documentSearch: some View {
        NotebookSearchBar(pdfQuery: searchQuery, index: currentMatchIndex, count: totalMatches,
                          step: stepMatch, close: closeSearch) {
            FocusableSearchField(text: Binding(get: { searchQuery }, set: { value in
                guard value != searchQuery else { return }
                currentMatchIndex = 0
                totalMatches = 0
                searchQuery = value
            }), onSubmit: { stepMatch(1) }, onPrevious: { stepMatch(-1) }, onCancel: closeSearch)
                .frame(height: 20)
        }
    }

    @ViewBuilder private var readerControls: some View {
        HStack(spacing: MarginNoteTheme.Toolbar.groupSpacing) {
            navigation
            ScrollView(.horizontal) {
                HStack(spacing: MarginNoteTheme.Toolbar.groupSpacing) {
                    // Main Tools Group
                HStack(spacing: MarginNoteTheme.topToolbarButtonSpacing) {
                    toolButton(.hand)
                    toolButton(.text)
                    toolButton(.marquee)
                    toolButton(.lasso)
                    toolButton(.crop)
                }

                Divider()
                    .frame(height: 16)

                // Pens & Drawing Tools
                HStack(spacing: MarginNoteTheme.topToolbarButtonSpacing) {
                    toolButton(.pen)
                    toolButton(.highlighter)
                    toolButton(.eraser)
                    toolButton(.textbox)
                    toolButton(.list)
                }

                    }
                }
                .scrollIndicators(.hidden)
                .frame(maxWidth: .infinity, alignment: .leading)

                // Right Utility Icons
                HStack(spacing: MarginNoteTheme.Toolbar.utilitySpacing) {
                    Button {
                        hidesPageNumbers.toggle()
                        UserDefaults.standard.set(hidesPageNumbers, forKey: PDFPageNumberPreferences.key(for: manager.md5))
                        if hidesPageNumbers { onCleanPageNumbers?() }
                    } label: {
                        Image(systemName: hidesPageNumbers ? "number.circle.fill" : "number.circle")
                            .font(.system(size: 15))
                            .foregroundStyle(hidesPageNumbers ? Color.accentColor : MarginNoteTheme.subtleInk)
                            .frame(width: MarginNoteTheme.Toolbar.pageNumberWidth, height: 28)
                            .background(RoundedRectangle(cornerRadius: 4)
                                .fill(hidesPageNumbers ? Color.accentColor.opacity(0.12) : Color.clear))
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(hidesPageNumbers ? "Show Page Numbers" : "Hide Page Numbers")
                    .accessibilityValue(hidesPageNumbers ? "Hidden" : "Visible")
                    .marginNoteTooltip(hidesPageNumbers
                        ? "Show Page Numbers"
                        : "Hide Page Numbers from View, Highlights and Exports")

                    // Search button
                    Button {
                        if isSearching { closeSearch() }
                        else {
                            isSearching = true
                            NSApp.activate(ignoringOtherApps: true)
                        }
                    } label: {
                        Image(systemName: "magnifyingglass")
                            .font(.system(size: 13, weight: isSearching ? .bold : .regular))
                            .foregroundStyle(isSearching ? MarginNoteTheme.Toolbar.selection : MarginNoteTheme.subtleInk)
                            .frame(width: 24, height: 24)
                            .background(
                                RoundedRectangle(cornerRadius: 4)
                                    .fill(isSearching ? MarginNoteTheme.Toolbar.selection.opacity(0.12) : Color.clear)
                            )
                            .enlargedHitTarget(width: MarginNoteTheme.Toolbar.utilityWidth, height: 28)
                    }
                    .buttonStyle(.plain)
                    .marginNoteTooltip("Search")

                    if let onOpenBibliography {
                        DocumentBibliographyButton(action: onOpenBibliography)
                    }

                    // Bookmarks: Direct toggle + Dropdown for listing and deleting
                    HStack(spacing: MarginNoteTheme.Toolbar.bookmarkSpacing) {
                        Button {
                            let isBookmarked = bookmarkedPages.contains(currentPageIndex)
                            let newBookmarked = !isBookmarked
                            if newBookmarked {
                                bookmarkedPages.insert(currentPageIndex)
                            } else {
                                bookmarkedPages.remove(currentPageIndex)
                            }
                            onToggleBookmark?(currentPageIndex, newBookmarked)
                        } label: {
                            Image(systemName: bookmarkedPages.contains(currentPageIndex) ? "bookmark.fill" : "bookmark")
                                .font(.system(size: 13))
                                .foregroundStyle(bookmarkedPages.contains(currentPageIndex) ? MarginNoteTheme.Toolbar.selection : MarginNoteTheme.subtleInk)
                                .frame(width: 20, height: 24)
                                .enlargedHitTarget(width: MarginNoteTheme.Toolbar.bookmarkWidth, height: 28)
                        }
                        .buttonStyle(.plain)
                        .marginNoteTooltip(bookmarkedPages.contains(currentPageIndex) ? "Remove Bookmark" : "Bookmark")

                        Button {
                            showBookmarksPopover.toggle()
                            if showBookmarksPopover {
                                showTableOfContentsPopover = false
                                showTypographyPopover = false
                                showMoreOptionsPopover = false
                            }
                        } label: {
                            Image(systemName: "chevron.down")
                                .font(.system(size: 8, weight: .bold))
                                .foregroundStyle(MarginNoteTheme.subtleInk)
                                .frame(width: 12, height: 24)
                                .enlargedHitTarget(width: MarginNoteTheme.Toolbar.disclosureWidth, height: 28)
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel("Bookmarks List")
                        .marginNoteTooltip("Bookmarks List")
                        .background(
                            GeometryReader { geo in
                                Color.clear.preference(
                                    key: PDFToolbarButtonFrameKey.self,
                                    value: ["bookmarks": geo.frame(in: .named("PDFContainerSpace"))]
                                )
                            }
                        )
                    }

                    // Reading Typography (Font Size, Style, Spacing)
                    if manager.isReflowable {
                        Button {
                            showTypographyPopover.toggle()
                            if showTypographyPopover {
                                showBookmarksPopover = false
                                showTableOfContentsPopover = false
                                showMoreOptionsPopover = false
                            }
                        } label: {
                            Image(systemName: "textformat.size")
                                .font(.system(size: 13, weight: .medium))
                                .foregroundStyle(showTypographyPopover ? MarginNoteTheme.Toolbar.selection : MarginNoteTheme.subtleInk)
                                .frame(width: 26, height: 26)
                                .background(
                                    RoundedRectangle(cornerRadius: 4)
                                        .fill(showTypographyPopover ? MarginNoteTheme.Toolbar.selection.opacity(0.12) : Color.clear)
                                )
                                .enlargedHitTarget(width: MarginNoteTheme.Toolbar.utilityWidth, height: 28)
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel("Reading Appearance")
                        .marginNoteTooltip("Reading Appearance")
                        .background(
                            GeometryReader { geo in
                                Color.clear.preference(
                                    key: PDFToolbarButtonFrameKey.self,
                                    value: ["typography": geo.frame(in: .named("PDFContainerSpace"))]
                                )
                            }
                        )
                    }

                    // Table of Contents button
                    Button {
                        showTableOfContentsPopover.toggle()
                        if showTableOfContentsPopover {
                            showBookmarksPopover = false
                            showTypographyPopover = false
                            showMoreOptionsPopover = false
                        }
                    } label: {
                        Image(systemName: "list.bullet.rectangle")
                            .font(.system(size: 13, weight: showTableOfContentsPopover ? .semibold : .regular))
                            .foregroundStyle(showTableOfContentsPopover ? MarginNoteTheme.Toolbar.selection : MarginNoteTheme.subtleInk)
                            .frame(width: 24, height: 24)
                            .background(
                                RoundedRectangle(cornerRadius: 4)
                                    .fill(showTableOfContentsPopover ? MarginNoteTheme.Toolbar.selection.opacity(0.12) : Color.clear)
                            )
                            .enlargedHitTarget(width: MarginNoteTheme.Toolbar.utilityWidth, height: 28)
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("Table of Contents")
                    .marginNoteTooltip("Table of Contents")
                    .background(
                        GeometryReader { geo in
                            Color.clear.preference(
                                key: PDFToolbarButtonFrameKey.self,
                                value: ["toc": geo.frame(in: .named("PDFContainerSpace"))]
                            )
                        }
                    )

                    // Toggle between Document Only (1-View) and Split View (2-View)
                    if let onSelectViewMode {
                        let toSplit = currentViewMode == .document
                        Button {
                            showBookmarksPopover = false
                            showTableOfContentsPopover = false
                            showTypographyPopover = false
                            showMoreOptionsPopover = false
                            onSelectViewMode(toSplit ? .split : .document)
                        } label: {
                            Image(systemName: toSplit ? "rectangle.split.2x1" : "arrow.up.left.and.arrow.down.right")
                                .font(.system(size: 13))
                                .foregroundStyle(MarginNoteTheme.subtleInk)
                                .frame(width: 26, height: 26)
                                .enlargedHitTarget(width: MarginNoteTheme.Toolbar.utilityWidth, height: 28)
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel(toSplit ? "Switch to Split View" : "Switch to Document Only")
                        .marginNoteTooltip(toSplit ? "Switch to Split View (⌘2)" : "Switch to Document Only (⌘1)")
                    }

                    // Document Options button (In-Window Popover strictly confined within window boundaries)
                    Button {
                        showMoreOptionsPopover.toggle()
                        if showMoreOptionsPopover {
                            showBookmarksPopover = false
                            showTableOfContentsPopover = false
                            showTypographyPopover = false
                        }
                    } label: {
                        Image(systemName: "ellipsis")
                            .font(.system(size: 13))
                            .foregroundStyle(showMoreOptionsPopover ? MarginNoteTheme.Toolbar.selection : MarginNoteTheme.subtleInk)
                            .frame(width: 26, height: 26)
                            .background(
                                RoundedRectangle(cornerRadius: 4)
                                    .fill(showMoreOptionsPopover ? MarginNoteTheme.Toolbar.selection.opacity(0.12) : Color.clear)
                            )
                            .enlargedHitTarget(width: MarginNoteTheme.Toolbar.utilityWidth, height: 28)
                    }
                    .buttonStyle(.plain)
                    .marginNoteTooltip("Document Options")
                    .background(
                        GeometryReader { geo in
                            Color.clear.preference(
                                key: PDFToolbarButtonFrameKey.self,
                                value: ["moreOptions": geo.frame(in: .named("PDFContainerSpace"))]
                            )
                        }
                    )
                }
            }
            .padding(.horizontal, MarginNoteTheme.Toolbar.documentInset)
            .frame(height: MarginNoteTheme.topToolbarHeight)
            .background(MarginNoteTheme.headerBarBackground)
            .overlay(
                Rectangle()
                    .frame(height: 0.5)
                    .foregroundStyle(MarginNoteTheme.separatorColor),
                alignment: .bottom
            )
            .tooltipContainer()
            .zIndex(100)

            if isSearching {
                documentSearch
            }

            // Row 2: Document Tab Bar (MarginNote 3 signature)
            if showsDocumentTabBar && !studyDocuments.isEmpty {
                DocumentTabBarView(
                    documents: studyDocuments,
                    activeDocument: activeDocument,
                    onSelectDocument: { doc in
                        onSwitchDocument?(doc)
                    },
                    onCloseDocument: { doc in
                        onCloseDocument?(doc)
                    },
                    onAddDocument: {
                        onAddDocument?()
                    },
                    onManageDocuments: {
                        onManageDocuments?()
                    }
                )
                .showingProgress(position: currentPageIndex, total: manager.pageCount)
            }
    }

    @ViewBuilder
    private var pageIndicatorOverlay: some View {
        let trail = history.trail(for: manager)
        let showsBadge = showsReaderControls && showPageBanner
        ZStack {
            if showsBadge {
                let totalCount = max(manager.pageCount, totalPageCount)
                PDFPageBadge(
                    page: currentPageIndex,
                    count: totalCount,
                    trail: trail,
                    step: { forward in
                        history.step(forward: forward)
                        triggerPageBanner()
                    },
                    onTapPage: {
                        goToPageText = "\(currentPageIndex + 1)"
                        animatePopover {
                            showGoToPageDialog = true
                        }
                    }
                )
                .padding(.bottom, 24)
                .transition(.opacity)
            }
        }
        .allowsHitTesting(showsBadge)
    }

    @ViewBuilder
    private var pageHistoryShortcuts: some View {
        let shortcutTrail = history.trail(for: manager)
        HStack {
            Button("Back in page history") {
                history.step(forward: false)
                triggerPageBanner()
            }
                .keyboardShortcut("[", modifiers: .command)
                .disabled(!shortcutTrail.canGoBack)
            Button("Forward in page history") {
                history.step(forward: true)
                triggerPageBanner()
            }
                .keyboardShortcut("]", modifiers: .command)
                .disabled(!shortcutTrail.canGoForward)
        }
        .frame(width: 0, height: 0).clipped().opacity(0)
        .allowsHitTesting(false).accessibilityHidden(true)
    }

    public var body: some View {
        GeometryReader { containerGeometry in
            ZStack(alignment: .topLeading) {
                VStack(spacing: 0) {
                    if showsReaderControls { readerControls }

            // PDF Reader Canvas
            ZStack(alignment: .bottom) {
                let selectionTool: PDFSelectionTool = (activeTool == .marquee) ? .rectMarquee : .textSelection
                PDFReaderView(
                    manager: manager,
                    displayMode: displayMode,
                    tool: selectionTool,
                    highlightColor: NSColor(highlightColor),
                    hidesPageNumbers: hidesPageNumbers,
                    cards: cards,
                    selectedCardID: selectedCardID,
                    activeToolbarOwner: activeToolbarOwner,
                    jumpTarget: jumpTarget,
                    currentPageIndex: $currentPageIndex,
                    initialPageIndex: initialPageIndex,
                    initialPageOffsetY: initialPageOffsetY,
                    searchQuery: searchQuery,
                    searchMatchIndex: currentMatchIndex,
                    onSearchResultCount: { count in
                        totalMatches = count
                        currentMatchIndex = min(currentMatchIndex, max(0, count - 1))
                    },
                    onPositionChanged: { page, offset in
                        onPageChanged?(page)
                        onPositionChanged?(page, offset)
                    },
                    onExcerpt: { source in
                        var excerpt = source
                        excerpt.recognizeText = captureOCR && activeTool == .marquee
                        onExcerpt(excerpt)
                    },
                    onCreateCardWithColor: onCreateCardWithColor,
                    onEditCard: onEditCard,
                    onShowInSplitView: onShowInSplitView,
                    onChangeCardColor: onChangeCardColor,
                    onDeleteCard: onDeleteCard,
                    onDeleteSegment: onDeleteSegment,
                    onSelectCard: onSelectCard,
                    onUpdateCardHighlight: onUpdateCardHighlight,
                    onAsTitle: onAsTitle,
                    onAddToComments: onAddToComments,
                    onMerge: onMerge,
                    onEmphasize: onEmphasize,
                    onDeleteEmphasis: onDeleteEmphasis,
                    onLookUp: { term, localRect in
                        let shifted = localRect.offsetBy(dx: pdfCanvasOrigin.x, dy: pdfCanvasOrigin.y)
                        showTableOfContentsPopover = false
                        showBookmarksPopover = false
                        showTypographyPopover = false
                        showMoreOptionsPopover = false
                        quickCommentRequest = nil
                        quickTagRequest = nil
                        lookupRequest = DictionaryLookupRequest(term: term, anchorFrame: shifted)
                        dismissToolbarToken += 1
                        onSelectCard?(nil)
                    },
                    onComment: { cardID, excerpt, localRect in
                        let shifted = localRect.offsetBy(dx: pdfCanvasOrigin.x, dy: pdfCanvasOrigin.y)
                        showTableOfContentsPopover = false
                        showBookmarksPopover = false
                        showTypographyPopover = false
                        showMoreOptionsPopover = false
                        lookupRequest = nil
                        quickTagRequest = nil
                        let existing = cardID.flatMap { id in cards.first(where: { $0.id == id })?.notesText } ?? ""
                        quickCommentRequest = QuickCommentRequest(
                            cardID: cardID,
                            excerpt: excerpt,
                            existingNotes: existing,
                            anchorFrame: shifted
                        )
                        dismissToolbarToken += 1
                    },
                    onTag: { cardID, excerpt, localRect in
                        let shifted = localRect.offsetBy(dx: pdfCanvasOrigin.x, dy: pdfCanvasOrigin.y)
                        showTableOfContentsPopover = false
                        showBookmarksPopover = false
                        showTypographyPopover = false
                        showMoreOptionsPopover = false
                        lookupRequest = nil
                        quickCommentRequest = nil
                        let existingTags = cardID.flatMap { id in cards.first(where: { $0.id == id })?.tags } ?? []
                        quickTagRequest = QuickTagRequest(
                            cardID: cardID,
                            excerpt: excerpt,
                            initialTags: existingTags,
                            anchorFrame: shifted
                        )
                        dismissToolbarToken += 1
                    },
                    dismissToolbarToken: dismissToolbarToken,
                    onPageClick: onPageClick,
                    onScroll: {
                        triggerPageBanner()
                    }
                )
                .trackingHistory(history)
                .background(Color.white)

                pageIndicatorOverlay
                }
                .onGeometryChange(for: CGPoint.self, of: { $0.frame(in: .named("MarginNotePDFContainer")).origin }) { origin in
                    pdfCanvasOrigin = origin
                }
                .background { pageHistoryShortcuts }
            }
            .frame(width: containerGeometry.size.width, height: containerGeometry.size.height)
            .documentChooser()

                // In-Window Popovers (strictly contained within window boundaries)
                TransientOverlay(presented: showTableOfContentsPopover) {
                    if showTableOfContentsPopover {
                        InWindowPopoverContainer(
                            anchorFrame: tocButtonFrame ?? CGRect(x: containerGeometry.size.width - 100, y: 7, width: 24, height: 24),
                            containerWidth: containerGeometry.size.width,
                            containerHeight: containerGeometry.size.height,
                            popoverWidth: 320,
                            backgroundColor: MarginNoteTheme.documentPaper,
                            onDismiss: { showTableOfContentsPopover = false }
                        ) {
                            TableOfContentsPopoverView(
                                items: manager.outline,
                                currentPageIndex: currentPageIndex,
                                cards: cards,
                                totalPageCount: max(manager.pageCount, totalPageCount),
                                listHeight: min(380, max(44, containerGeometry.size.height - 166)),
                                pageTopY: history.contentsTopY(on: currentPageIndex),
                                onSelect: { section in
                                    history.go(to: section)
                                    showTableOfContentsPopover = false
                                }
                            )
                        }
                    }
                }
                .zIndex(200)

                TransientOverlay(presented: showBookmarksPopover) {
                    if showBookmarksPopover {
                        InWindowPopoverContainer(
                            anchorFrame: bookmarksButtonFrame ?? CGRect(x: containerGeometry.size.width - 60, y: 7, width: 24, height: 24),
                            containerWidth: containerGeometry.size.width,
                            containerHeight: containerGeometry.size.height,
                            popoverWidth: 280,
                            onDismiss: { showBookmarksPopover = false }
                        ) {
                            BookmarksPopoverView(
                                bookmarkedPages: $bookmarkedPages,
                                listHeight: min(220, max(44, containerGeometry.size.height - 176)),
                                currentPageIndex: currentPageIndex,
                                manager: manager,
                                onJumpToPage: { page in
                                    history.go(to: page)
                                    showBookmarksPopover = false
                                },
                                onToggleBookmark: { page, isBookmarked in
                                    onToggleBookmark?(page, isBookmarked)
                                },
                                onDeleteBookmark: { page in
                                    onToggleBookmark?(page, false)
                                }
                            )
                        }
                    }
                }
                .zIndex(200)

                TransientOverlay(presented: showTypographyPopover) {
                    if showTypographyPopover {
                        InWindowPopoverContainer(
                            anchorFrame: typographyButtonFrame ?? CGRect(x: containerGeometry.size.width - 40, y: 7, width: 24, height: 24),
                            containerWidth: containerGeometry.size.width,
                            containerHeight: containerGeometry.size.height,
                            popoverWidth: 280,
                            onDismiss: { showTypographyPopover = false }
                        ) {
                            TypographySettingsPopoverView(
                                documentMD5: manager.md5,
                                onApply: { options in
                                    onUpdateTypography?(options)
                                }
                            )
                        }
                    }
                }
                .zIndex(200)

                TransientOverlay(presented: showMoreOptionsPopover) {
                    if showMoreOptionsPopover {
                        InWindowPopoverContainer(
                            anchorFrame: moreOptionsButtonFrame ?? CGRect(x: containerGeometry.size.width - 36, y: 7, width: 24, height: 24),
                            containerWidth: containerGeometry.size.width,
                            containerHeight: containerGeometry.size.height,
                            popoverWidth: DocumentOptionsMenuView.width,
                            onDismiss: { showMoreOptionsPopover = false }
                        ) {
                            DocumentOptionsMenuView(
                                isReflowable: manager.isReflowable,
                                displayMode: displayMode,
                                onSelectDisplayMode: { mode in
                                    displayMode = mode
                                    showMoreOptionsPopover = false
                                },
                                onOpenReadingAppearance: {
                                    showMoreOptionsPopover = false
                                    showBookmarksPopover = false
                                    showTableOfContentsPopover = false
                                    showTypographyPopover = true
                                },
                                captureOCR: captureOCR,
                                onCaptureOCR: {
                                    captureOCR.toggle()
                                    activeTool = captureOCR ? .marquee : .hand
                                    showMoreOptionsPopover = false
                                },
                                onExportPDF: manager.isReflowable ? nil : {
                                    showMoreOptionsPopover = false
                                    exportPDF = true
                                },
                                onImportHighlights: onImportHighlights.map { fn in
                                    {
                                        showMoreOptionsPopover = false
                                        fn()
                                    }
                                },
                                onReplacePDF: onReplacePDF.map { replace in
                                    {
                                        showMoreOptionsPopover = false
                                        DispatchQueue.main.async { replace() }
                                    }
                                },
                                onRestorePreviousPDF: pdfHistoryAction(at: \PDFDocumentReplacement.History.previous, perform: onRestorePreviousPDF),
                                onRedoPDFReplacement: pdfHistoryAction(at: \PDFDocumentReplacement.History.next, perform: onRedoPDFReplacement),
                                currentViewMode: currentViewMode,
                                onSelectViewMode: onSelectViewMode.map { select in
                                    { mode in
                                        showMoreOptionsPopover = false
                                        select(mode)
                                    }
                                },
                                showsDocumentTabs: isDocumentTabBarVisible,
                                onToggleDocumentTabs: onToggleDocumentTabBar.map { toggle in
                                    {
                                        showMoreOptionsPopover = false
                                        toggle()
                                    }
                                }
                            )
                            .task(id: manager.url) {
                                pdfReplacementHistory = nil
                                let current = manager.url
                                if let history = await onFindPDFReplacementHistory?(), !Task.isCancelled {
                                    pdfReplacementHistory = (current, history)
                                }
                            }
                        }
                    }
                }
                .zIndex(200)

                TransientOverlay(presented: lookupRequest != nil) {
                    if let lookup = lookupRequest {
                        InWindowPopoverContainer(
                            anchorFrame: lookup.anchorFrame,
                            containerWidth: containerGeometry.size.width,
                            containerHeight: containerGeometry.size.height,
                            popoverWidth: 340,
                            onDismiss: dismissLookupAndToolbar
                        ) {
                            DictionaryLookupPopoverView(
                                term: lookup.term,
                                maxBodyHeight: max(120, min(340, containerGeometry.size.height - 180)),
                                onOpenSettings: {
                                    lookupRequest = nil
                                    showDictionarySettings = true
                                },
                                onClose: dismissLookupAndToolbar,
                                onSearchWeb: { query in
                                    lookupRequest = nil
                                    if let encoded = query.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed),
                                       let url = URL(string: "https://www.google.com/search?q=\(encoded)") {
                                        NSWorkspace.shared.open(url)
                                    }
                                }
                            )
                        }
                    }
                }
                .zIndex(210)

                TransientOverlay(presented: quickCommentRequest != nil) {
                    if let request = quickCommentRequest {
                        InWindowPopoverContainer(
                            anchorFrame: request.anchorFrame,
                            containerWidth: containerGeometry.size.width,
                            containerHeight: containerGeometry.size.height,
                            popoverWidth: min(320, max(240, containerGeometry.size.width - 24)),
                            backgroundColor: MarginNoteTheme.shelfBackground,
                            onDismiss: { quickCommentRequest = nil }
                        ) {
                            QuickCardCommentPopover(
                                existingNotes: request.existingNotes,
                                onAddComment: { comment in
                                    if let id = request.cardID {
                                        onAddToComments?(id, comment)
                                    } else if let excerpt = request.excerpt {
                                        onCreateCardWithComment?(excerpt, comment)
                                    }
                                },
                                onClose: { quickCommentRequest = nil }
                            )
                        }
                    }
                }
                .zIndex(211)

                TransientOverlay(presented: quickTagRequest != nil) {
                    if let request = quickTagRequest {
                        InWindowPopoverContainer(
                            anchorFrame: request.anchorFrame,
                            containerWidth: containerGeometry.size.width,
                            containerHeight: containerGeometry.size.height,
                            popoverWidth: min(300, max(240, containerGeometry.size.width - 24)),
                            backgroundColor: MarginNoteTheme.shelfBackground,
                            onDismiss: { quickTagRequest = nil }
                        ) {
                            QuickCardTagPopover(
                                initialTags: request.initialTags,
                                recentCards: cards,
                                onSaveTags: { updatedTags in
                                    if let id = quickTagRequest?.cardID ?? request.cardID {
                                        onUpdateCardTags?(id, updatedTags)
                                    } else if let excerpt = request.excerpt,
                                              let createdID = onCreateCardWithTags?(excerpt, updatedTags) {
                                        quickTagRequest?.cardID = createdID
                                    }
                                },
                                onClose: { quickTagRequest = nil }
                            )
                        }
                    }
                }
                .zIndex(212)

                ZStack(alignment: .bottom) {
                    if showGoToPageDialog {
                        let totalCount = max(manager.pageCount, totalPageCount)
                        Color.black.opacity(0.12)
                            .ignoresSafeArea()
                            .onTapGesture {
                                animatePopover(dismissing: true) {
                                    showGoToPageDialog = false
                                }
                            }

                        HStack(spacing: 8) {
                            Text("Go to Page:")
                                .font(.system(size: 12, weight: .medium))
                                .foregroundStyle(Color.primary)

                            FocusableSearchField(
                                text: $goToPageText,
                                placeholder: "1 - \(totalCount)",
                                onSubmit: {
                                    if let index = PDFPageBadge.destination(goToPageText, count: totalCount) {
                                        history.go(to: index)
                                        triggerPageBanner()
                                        animatePopover(dismissing: true) {
                                            showGoToPageDialog = false
                                        }
                                    }
                                },
                                onCancel: {
                                    animatePopover(dismissing: true) {
                                        showGoToPageDialog = false
                                    }
                                }
                            )
                            .frame(width: 65, height: 22)
                            .padding(.horizontal, 6)
                            .padding(.vertical, 2)
                            .background(MarginNoteTheme.control, in: RoundedRectangle(cornerRadius: 4))
                            .overlay(RoundedRectangle(cornerRadius: 4).stroke(MarginNoteTheme.separatorColor, lineWidth: 0.75))

                            Text("/ \(totalCount)")
                                .font(.system(size: 11.5))
                                .foregroundStyle(Color.secondary)

                            Button("Go") {
                                if let index = PDFPageBadge.destination(goToPageText, count: totalCount) {
                                    history.go(to: index)
                                    triggerPageBanner()
                                    animatePopover(dismissing: true) {
                                        showGoToPageDialog = false
                                    }
                                }
                            }
                            .buttonStyle(.borderedProminent)
                            .controlSize(.small)

                            Button {
                                animatePopover(dismissing: true) {
                                    showGoToPageDialog = false
                                }
                            } label: {
                                Image(systemName: "xmark")
                                    .font(.system(size: 10, weight: .bold))
                                    .foregroundStyle(Color.secondary)
                                    .frame(width: 18, height: 18)
                            }
                            .buttonStyle(.plain)
                        }
                        .padding(.horizontal, 14)
                        .padding(.vertical, 9)
                        .background(
                            RoundedRectangle(cornerRadius: 8)
                                .fill(MarginNoteTheme.control)
                                .shadow(color: Color.black.opacity(0.20), radius: 8, y: 3)
                                .overlay(RoundedRectangle(cornerRadius: 8).stroke(Color.black.opacity(0.12), lineWidth: 0.8))
                        )
                        .padding(.bottom, 36)
                        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottom)
                        .transition(reduceMotion ? .opacity : .scale(scale: 0.96).combined(with: .opacity))
                    }
                }
                .allowsHitTesting(showGoToPageDialog)
                .zIndex(300)
            }
            .coordinateSpace(name: "PDFContainerSpace")
            .onKeyPress { press in
                if press.modifiers.contains(.command) && (press.characters == "g" || press.characters == "G") {
                    goToPageText = "\(currentPageIndex + 1)"
                    animatePopover {
                        showGoToPageDialog = true
                    }
                    return .handled
                }
                return .ignored
            }
            .onPreferenceChange(PDFToolbarButtonFrameKey.self) { frames in
                if let f = frames["toc"] {
                    tocButtonFrame = f
                }
                if let f = frames["bookmarks"] {
                    bookmarksButtonFrame = f
                }
                if let f = frames["typography"] {
                    typographyButtonFrame = f
                }
                if let f = frames["moreOptions"] {
                    moreOptionsButtonFrame = f
                }
            }
        }
        .onChange(of: manager.md5, initial: true) { _, md5 in
            hidesPageNumbers = PDFPageNumberPreferences.isHidden(for: md5)
            if hidesPageNumbers { onCleanPageNumbers?() }
        }
        .sheet(isPresented: $exportPDF) {
            PortableExportSheet(source: .pdf(manager.url, book: activeDocument?.md5 ?? manager.md5,
                title: activeDocument?.title ?? manager.url.deletingPathExtension().lastPathComponent,
                cards: cards, hideNumbers: hidesPageNumbers))
        }
        .onAppear {
            bookmarkedPages = bookmarks
        }
        .onChange(of: manager.pageCount, initial: true) { _, pageCount in
            totalPageCount = pageCount
        }
        .onChange(of: showsReaderControls) {
            if !showsReaderControls {
                hideBannerTask?.cancel()
                showPageBanner = false
                showMoreOptionsPopover = false
                showBookmarksPopover = false
                showTableOfContentsPopover = false
                showTypographyPopover = false
            } else {
                triggerPageBanner()
            }
        }
        .onChange(of: bookmarks) { _, newBookmarks in
            bookmarkedPages = newBookmarks
        }
        .onChange(of: currentPageIndex) { _, newPage in
            onPageChanged?(newPage)
        }
        .onDisappear {
            hideBannerTask?.cancel()
        }
        .onReceive(NotificationCenter.default.publisher(for: .marginGraphGoToPage)) { _ in
            goToPageText = "\(currentPageIndex + 1)"
            animatePopover {
                showGoToPageDialog = true
            }
        }
        .coordinateSpace(name: "MarginNotePDFContainer")
        .sheet(isPresented: $showDictionarySettings) {
            DictionarySettingsView(onDismiss: { showDictionarySettings = false })
        }
    }

    private func animatePopover(dismissing: Bool = false, _ body: () -> Void) {
        MotionTokens.withMotion(
            dismissing ? MotionTokens.popoverExit : MotionTokens.popover,
            reduceMotion: reduceMotion,
            fallback: MotionTokens.reduceMotionCrossfade,
            body
        )
    }

    private func pdfHistoryAction(
        at path: KeyPath<PDFDocumentReplacement.History, URL?>, perform: ((URL) -> Void)?
    ) -> (() -> Void)? {
        guard let pdfReplacementHistory, pdfReplacementHistory.current == manager.url,
              let destination = pdfReplacementHistory.history[keyPath: path], let perform else { return nil }
        return {
            showMoreOptionsPopover = false
            DispatchQueue.main.async { perform(destination) }
        }
    }

    private func dismissLookupAndToolbar() {
        lookupRequest = nil
        dismissToolbarToken += 1
        onSelectCard?(nil)
    }

    private func triggerPageBanner() {
        guard showsReaderControls else {
            hideBannerTask?.cancel()
            showPageBanner = false
            return
        }
        if !showPageBanner {
            MotionTokens.withMotion(
                MotionTokens.micro,
                reduceMotion: reduceMotion,
                fallback: MotionTokens.reduceMotionCrossfade
            ) {
                showPageBanner = true
            }
        }
        hideBannerTask?.cancel()
        hideBannerTask = Task { @MainActor in
            try? await Task.sleep(nanoseconds: 3_000_000_000)
            if !Task.isCancelled {
                MotionTokens.withMotion(
                    MotionTokens.popoverExit,
                    reduceMotion: reduceMotion,
                    fallback: MotionTokens.reduceMotionCrossfade
                ) {
                    showPageBanner = false
                }
            }
        }
    }

    private func toolButton(_ tool: MarginNotePDFTool) -> some View {
        let isSelected = activeTool == tool
        let recognizing = tool == .marquee && captureOCR
        let label = recognizing ? "Capture Image + OCR" : tool.tooltipTitle
        return Button {
            captureOCR = false
            activeTool = tool
        } label: {
            ZStack(alignment: .bottom) {
                Image(systemName: recognizing ? "text.viewfinder" : tool.icon)
                    .font(.system(size: MarginNoteTheme.Toolbar.iconSize, weight: isSelected ? .semibold : .regular))
                    .foregroundStyle(isSelected ? MarginNoteTheme.Toolbar.selection : MarginNoteTheme.subtleInk)
                    .frame(width: 26, height: 26)

                if tool == .highlighter {
                    Circle()
                        .fill(highlightColor)
                        .frame(width: 4, height: 4)
                        .offset(y: -2.5)
                }
            }
            .background(
                RoundedRectangle(cornerRadius: 4)
                    .fill(isSelected ? MarginNoteTheme.Toolbar.selection.opacity(0.15) : Color.clear)
            )
            .enlargedHitTarget(width: MarginNoteTheme.Toolbar.toolWidth, height: 28)
        }
        .buttonStyle(.plain)
        .accessibilityLabel(label)
        .marginNoteTooltip(label)
    }
}

public struct BookmarksPopoverView: View {
    @Binding public var bookmarkedPages: Set<Int>
    private let listHeight: CGFloat
    public var currentPageIndex: Int
    public var manager: PDFDocumentManager
    public var onJumpToPage: (Int) -> Void
    public var onToggleBookmark: (Int, Bool) -> Void
    public var onDeleteBookmark: (Int) -> Void

    public init(
        bookmarkedPages: Binding<Set<Int>>,
        listHeight: CGFloat = 220,
        currentPageIndex: Int,
        manager: PDFDocumentManager,
        onJumpToPage: @escaping (Int) -> Void,
        onToggleBookmark: @escaping (Int, Bool) -> Void,
        onDeleteBookmark: @escaping (Int) -> Void
    ) {
        self._bookmarkedPages = bookmarkedPages
        self.listHeight = listHeight
        self.currentPageIndex = currentPageIndex
        self.manager = manager
        self.onJumpToPage = onJumpToPage
        self.onToggleBookmark = onToggleBookmark
        self.onDeleteBookmark = onDeleteBookmark
    }

    public var body: some View {
        PDFBookmarksPanel(pages: bookmarkedPages, current: currentPageIndex, document: manager.document,
                          listHeight: listHeight, jump: onJumpToPage, toggle: { page, add in
            if add { bookmarkedPages.insert(page) } else { bookmarkedPages.remove(page) }
            onToggleBookmark(page, add)
        }, remove: { page in
            bookmarkedPages.remove(page)
            onDeleteBookmark(page)
        }, removeAll: {
            let previous = bookmarkedPages
            bookmarkedPages.removeAll()
            previous.forEach(onDeleteBookmark)
        })
    }
}
