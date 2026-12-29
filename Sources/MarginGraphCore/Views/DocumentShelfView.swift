import SwiftUI
import AppKit
import PDFKit

private enum ShelfMenu: Equatable, Hashable {
    case selection, folders, currentFolder
    case document(UUID)
    case folder(UUID)

    var width: CGFloat {
        if self == .folders || self == .currentFolder { return 284 }
        if case .folder = self { return ShelfMenuLayout.folderWidth }
        return ShelfMenuLayout.documentWidth
    }
}

private struct LibraryMoveRequest: Identifiable {
    let id = UUID()
    let documents: [Document]
}

@MainActor
private var libraryMoveLabel: some View {
    HStack(spacing: 8) {
        Image(systemName: "externaldrive")
            .font(.system(size: 12))
            .frame(width: 16)
        Text("Move to Library…")
            .font(.system(size: 12.5, weight: .medium))
        Spacer()
    }
    .foregroundStyle(.primary)
}

private nonisolated(unsafe) let coverThumbnailCache = NSCache<NSString, NSImage>()

public struct DocumentShelfView: View {
    public var documents: [Document]
    public var folders: [DocumentFolder]
    public var topics: [Topic]
    public var documentCardCounts: [UUID: Int]
    public var onOpenDocument: (Document) -> Void
    public var onImportDocument: () -> Void
    public var onImportURLs: (([URL]) -> Void)?
    public var onDeleteDocument: (Document) -> Void
    public var onRenameDocument: ((Document, String) -> Void)?
    public var onCreateFolder: ((String, UUID?) -> Void)?
    public var onRenameFolder: ((UUID, String) -> Void)?
    public var onDeleteFolder: ((UUID) -> Void)?
    public var onDeleteItems: (([Document], [UUID], @escaping @MainActor () async -> Void) -> Void)?
    public var onMoveDocument: ((Document, UUID?) -> Void)?
    public var moveLibraries: [LibraryEntry]
    public var onMoveToLibrary: ((Set<UUID>, LibraryEntry) async throws -> [DocumentLibraryMove.RetainedPDF])?
    public var onMoveFolder: ((DocumentFolder, UUID?) -> Void)?
    public var onAddToStudy: (([Document], UUID?, String?) -> Void)?
    public var onExportDocumentMarginPkg: ((Document) -> Void)?
    public var onExportFolderMarginPkg: ((DocumentFolder) -> Void)?
    public var onManageLibraries: (() -> Void)?
    public var onImportHighlights: ((Document) -> Void)?
    @Binding public var isSearchPresented: Bool
    @Binding public var searchQuery: String

    @State private var currentFolderID: UUID? = nil
    @State private var sortMode: Int = 0 // 0: Recent, 1: Name
    @State private var isDropTargeted: Bool = false

    // Selection Mode
    @AppStorage("documentShelfListMode") private var isListMode: Bool = false
    @State private var isSelectionMode: Bool = false
    @State private var selectedDocumentIDs: Set<UUID> = []
    @State private var selectedFolderIDs: Set<UUID> = []
    @State private var isShowingAddToStudySheet: Bool = false
    @State private var isShowingBatchDeleteAlert: Bool = false
    @State private var shelfMenu: ShelfMenu?
    @State private var libraryMove: LibraryMoveRequest?
    @State private var hoveredBatchMoveItem: String? = nil

    // Folder & Document Sheets & Dialogs
    @State private var naming: ShelfNameRequest?
    @State private var folderToDelete: DocumentFolder? = nil
    @State private var documentToDelete: Document? = nil
    @Environment(\.marginCloud) private var cloud
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @FocusState private var isSearchFieldFocused: Bool

    public init(
        documents: [Document],
        folders: [DocumentFolder] = [],
        topics: [Topic] = [],
        documentCardCounts: [UUID: Int] = [:],
        isSearchPresented: Binding<Bool> = .constant(false),
        searchQuery: Binding<String> = .constant(""),
        onOpenDocument: @escaping (Document) -> Void,
        onImportDocument: @escaping () -> Void,
        onImportURLs: (([URL]) -> Void)? = nil,
        onDeleteDocument: @escaping (Document) -> Void,
        onRenameDocument: ((Document, String) -> Void)? = nil,
        onCreateFolder: ((String, UUID?) -> Void)? = nil,
        onRenameFolder: ((UUID, String) -> Void)? = nil,
        onDeleteFolder: ((UUID) -> Void)? = nil,
        onDeleteItems: (([Document], [UUID], @escaping @MainActor () async -> Void) -> Void)? = nil,
        onMoveDocument: ((Document, UUID?) -> Void)? = nil,
        moveLibraries: [LibraryEntry] = [],
        onMoveToLibrary: ((Set<UUID>, LibraryEntry) async throws -> [DocumentLibraryMove.RetainedPDF])? = nil,
        onMoveFolder: ((DocumentFolder, UUID?) -> Void)? = nil,
        onAddToStudy: (([Document], UUID?, String?) -> Void)? = nil,
        onExportDocumentMarginPkg: ((Document) -> Void)? = nil,
        onExportFolderMarginPkg: ((DocumentFolder) -> Void)? = nil,
        onManageLibraries: (() -> Void)? = nil,
        onImportHighlights: ((Document) -> Void)? = nil
    ) {
        self.documents = documents
        self.folders = folders
        self.topics = topics
        self.documentCardCounts = documentCardCounts
        self._isSearchPresented = isSearchPresented
        self._searchQuery = searchQuery
        self.onOpenDocument = onOpenDocument
        self.onImportDocument = onImportDocument
        self.onImportURLs = onImportURLs
        self.onDeleteDocument = onDeleteDocument
        self.onRenameDocument = onRenameDocument
        self.onCreateFolder = onCreateFolder
        self.onRenameFolder = onRenameFolder
        self.onDeleteFolder = onDeleteFolder
        self.onDeleteItems = onDeleteItems
        self.onMoveDocument = onMoveDocument
        self.moveLibraries = moveLibraries
        self.onMoveToLibrary = onMoveToLibrary
        self.onMoveFolder = onMoveFolder
        self.onAddToStudy = onAddToStudy
        self.onExportDocumentMarginPkg = onExportDocumentMarginPkg
        self.onExportFolderMarginPkg = onExportFolderMarginPkg
        self.onManageLibraries = onManageLibraries
        self.onImportHighlights = onImportHighlights
    }

    public init(
        documents: [Document],
        folders: [DocumentFolder] = [],
        topics: [Topic] = [],
        documentCardCounts: [UUID: Int] = [:],
        isSearchPresented: Binding<Bool> = .constant(false),
        searchQuery: Binding<String> = .constant(""),
        onOpenDocument: @escaping (Document) -> Void,
        onImportDocument: @escaping () -> Void,
        onImportURLs: (([URL]) -> Void)? = nil,
        onDeleteDocument: @escaping (Document) -> Void,
        onRenameDocument: ((Document, String) -> Void)? = nil,
        onCreateFolder: ((String) -> Void)?,
        onRenameFolder: ((UUID, String) -> Void)? = nil,
        onDeleteFolder: ((UUID) -> Void)? = nil,
        onDeleteItems: (([Document], [UUID], @escaping @MainActor () async -> Void) -> Void)? = nil,
        onMoveDocument: ((Document, UUID?) -> Void)? = nil,
        onMoveFolder: ((DocumentFolder, UUID?) -> Void)? = nil,
        onAddToStudy: (([Document], UUID?, String?) -> Void)? = nil,
        onExportDocumentMarginPkg: ((Document) -> Void)? = nil,
        onExportFolderMarginPkg: ((DocumentFolder) -> Void)? = nil,
        onManageLibraries: (() -> Void)? = nil,
        onImportHighlights: ((Document) -> Void)? = nil
    ) {
        self.init(
            documents: documents,
            folders: folders,
            topics: topics,
            documentCardCounts: documentCardCounts,
            isSearchPresented: isSearchPresented,
            searchQuery: searchQuery,
            onOpenDocument: onOpenDocument,
            onImportDocument: onImportDocument,
            onImportURLs: onImportURLs,
            onDeleteDocument: onDeleteDocument,
            onRenameDocument: onRenameDocument,
            onCreateFolder: onCreateFolder.map { fn in { name, _ in fn(name) } },
            onRenameFolder: onRenameFolder,
            onDeleteFolder: onDeleteFolder,
            onMoveDocument: onMoveDocument,
            onMoveFolder: onMoveFolder,
            onAddToStudy: onAddToStudy,
            onExportDocumentMarginPkg: onExportDocumentMarginPkg,
            onExportFolderMarginPkg: onExportFolderMarginPkg,
            onManageLibraries: onManageLibraries,
            onImportHighlights: onImportHighlights
        )
    }

    private var currentFolder: DocumentFolder? {
        guard let currentFolderID else { return nil }
        return folders.first { $0.id == currentFolderID }
    }

    private var foldersInCurrentView: [DocumentFolder] {
        let query = searchQuery.trimmingCharacters(in: .whitespacesAndNewlines)
        if !query.isEmpty {
            return folders.filter { $0.name.localizedCaseInsensitiveContains(query) }
        }
        if let currentFolderID {
            return folders.filter { $0.parentId == currentFolderID }
        } else {
            return folders.filter { $0.parentId == nil }
        }
    }

    private var sortedFolders: [DocumentFolder] {
        foldersInCurrentView.sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
    }

    private var documentsInCurrentView: [Document] {
        let query = searchQuery.trimmingCharacters(in: .whitespacesAndNewlines)
        if !query.isEmpty {
            return documents.filter {
                $0.title.localizedCaseInsensitiveContains(query) ||
                ($0.filePath as NSString).lastPathComponent.localizedCaseInsensitiveContains(query)
            }
        }
        if let currentFolderID {
            return documents.filter { $0.folderId == currentFolderID }
        } else {
            return documents.filter { $0.folderId == nil }
        }
    }

    private var sortedDocuments: [Document] {
        let docs = documentsInCurrentView
        if sortMode == 0 {
            return docs.sorted {
                let d0 = $0.lastVisited ?? .distantPast
                let d1 = $1.lastVisited ?? .distantPast
                if d0 != d1 {
                    return d0 > d1
                }
                return $0.title.localizedCaseInsensitiveCompare($1.title) == .orderedAscending
            }
        } else {
            return docs.sorted { $0.title.localizedCaseInsensitiveCompare($1.title) == .orderedAscending }
        }
    }

    private func itemCount(for folder: DocumentFolder) -> Int {
        let docCount = documents.filter { $0.folderId == folder.id }.count
        let subfolderCount = folders.filter { $0.parentId == folder.id }.count
        return docCount + subfolderCount
    }

    private func folderBreadcrumbs(for folderID: UUID?) -> [DocumentFolder] {
        var crumbs: [DocumentFolder] = []
        var cur = folderID
        var visited = Set<UUID>()
        while let fid = cur, !visited.contains(fid), let f = folders.first(where: { $0.id == fid }) {
            visited.insert(fid)
            crumbs.append(f)
            cur = f.parentId
        }
        return crumbs.reversed()
    }

    private func isDescendant(candidateChildID: UUID, of ancestorID: UUID) -> Bool {
        var nextParentID: UUID? = candidateChildID
        var visited = Set<UUID>()
        while let pid = nextParentID, !visited.contains(pid) {
            if pid == ancestorID { return true }
            visited.insert(pid)
            nextParentID = folders.first(where: { $0.id == pid })?.parentId
        }
        return false
    }

    private var hierarchicallySortedFolders: [DocumentFolder] {
        var result: [DocumentFolder] = []
        func appendChildren(of parentID: UUID?) {
            let children = folders
                .filter { $0.parentId == parentID }
                .sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
            for child in children {
                result.append(child)
                appendChildren(of: child.id)
            }
        }
        appendChildren(of: nil)
        return result
    }

    private func folderDepth(_ folder: DocumentFolder) -> Int {
        var depth = 0
        var currentParent = folder.parentId
        var visited = Set<UUID>()
        while let pid = currentParent, !visited.contains(pid), let parent = folders.first(where: { $0.id == pid }) {
            visited.insert(pid)
            depth += 1
            currentParent = parent.parentId
        }
        return depth
    }

    static func studyDocuments(in folderID: UUID, folders: [DocumentFolder], documents: [Document]) -> [Document] {
        let children = Dictionary(grouping: folders, by: \.parentId)
        let books = Dictionary(grouping: documents, by: \.folderId)
        var result: [Document] = []
        var pending = [folderID]
        var visited = Set<UUID>()
        while let id = pending.popLast() {
            guard visited.insert(id).inserted else { continue }
            result.append(contentsOf: books[id, default: []])
            pending.append(contentsOf: children[id, default: []].reversed().map(\.id))
        }
        return result
    }

    private func collectDocuments(in folderID: UUID) -> [Document] {
        Self.studyDocuments(in: folderID, folders: folders, documents: documents)
    }

    private var totalSelectedCount: Int {
        selectedDocumentIDs.count + selectedFolderIDs.count
    }

    private var isAllSelected: Bool {
        let totalPossible = sortedDocuments.count + sortedFolders.count
        return totalPossible > 0 && selectedDocumentIDs.count == sortedDocuments.count && selectedFolderIDs.count == sortedFolders.count
    }

    private var documentsForStudySelection: [Document] {
        var result: [Document] = []
        var seenIDs = Set<UUID>()

        for doc in documents where selectedDocumentIDs.contains(doc.id) {
            if seenIDs.insert(doc.id).inserted {
                result.append(doc)
            }
        }

        for folderID in selectedFolderIDs {
            for doc in collectDocuments(in: folderID) {
                if seenIDs.insert(doc.id).inserted {
                    result.append(doc)
                }
            }
        }

        return result
    }

    private var searchBar: some View {
        ShelfSearchBar(
            text: $searchQuery,
            placeholder: "Search documents…",
            focus: $isSearchFieldFocused,
            onClose: { isSearchPresented = false }
        )
        .padding(.horizontal, 24)
        .padding(.bottom, 8)
    }

    public var body: some View {
        ZStack(alignment: .bottom) {
            VStack(spacing: 0) {
                // Top Bar + Unified Search Bar
                VStack(spacing: 0) {
                    headerBar

                    ZStack {
                        if isSearchPresented {
                            searchBar
                                .transition(reduceMotion ? .opacity : .opacity.combined(with: .move(edge: .top)))
                        }
                    }
                    .allowsHitTesting(isSearchPresented)
                }
                .background(MarginNoteTheme.headerBarBackground)
                .motionAnimation(MotionTokens.micro, value: isSearchPresented, reduceMotionFallback: MotionTokens.reduceMotionCrossfade)
                .onChange(of: isSearchPresented) { _, presented in
                    if !presented {
                        searchQuery = ""
                        isSearchFieldFocused = false
                    }
                }

                Divider()
                    .background(MarginNoteTheme.separatorColor)

                // Main Content Area
                ScrollView {
                    let visibleFolders = sortedFolders
                    let visibleDocuments = sortedDocuments
                    if visibleFolders.isEmpty && visibleDocuments.isEmpty {
                        EmptyDocumentShelf(
                            folderName: currentFolder?.name, hasParent: currentFolder?.parentId != nil,
                            searching: !searchQuery.isEmpty, onImport: onImportDocument,
                            onCreate: { naming = .create(parent: currentFolder, folderCount: folders.count) },
                            onBack: { currentFolderID = currentFolder?.parentId }
                        )
                    } else if isListMode {
                        LazyVStack(spacing: 0) {
                            ForEach(visibleFolders) { folder in
                                folderListRow(folder)
                            }
                            ForEach(visibleDocuments, id: \.id) { doc in
                                documentListRow(doc)
                            }
                        }
                        .padding(.horizontal, 24)
                        .padding(.bottom, (isSelectionMode && totalSelectedCount > 0) ? 60 : 24)
                    } else {
                        LazyVGrid(columns: ShelfLayout.columns, spacing: ShelfLayout.rowSpacing) {
                            // Display folders in current scope (both at root and inside nested folders)
                            ForEach(visibleFolders) { folder in
                                folderCard(folder)
                            }

                            // Display documents in the current scope
                            ForEach(visibleDocuments, id: \.id) { doc in
                                let isSelected = selectedDocumentIDs.contains(doc.id)
                                DocumentCardView(
                                    document: doc,
                                    folders: folders,
                                    cardCount: documentCardCounts[doc.id] ?? 0,
                                    isSelectionMode: isSelectionMode,
                                    isSelected: isSelected,
                                    isShowingActions: shelfMenu == .document(doc.id),
                                    onShowActions: { shelfMenu = .document(doc.id) },
                                    onOpen: { onOpenDocument(doc) },
                                    onToggleSelect: {
                                        if isSelected {
                                            selectedDocumentIDs.remove(doc.id)
                                        } else {
                                            selectedDocumentIDs.insert(doc.id)
                                        }
                                    },
                                    onMoveToFolder: { targetFolderID in
                                        onMoveDocument?(doc, targetFolderID)
                                    },
                                    onDelete: { documentToDelete = doc },
                                    onRename: {
                                        naming = .document(doc)
                                    },
                                    onAddToStudy: {
                                        selectedDocumentIDs = [doc.id]
                                        selectedFolderIDs = []
                                        isShowingAddToStudySheet = true
                                    },
                                    onExportMarginPkg: onExportDocumentMarginPkg.map { fn in { fn(doc) } },
                                    onImportHighlights: doc.isMedia ? nil : onImportHighlights.map { fn in { fn(doc) } }
                                )
                            }
                        }
                        .padding(ShelfLayout.padding)
                        .padding(.bottom, (isSelectionMode && totalSelectedCount > 0) ? 60 : 0)
                    }
                }
            }

            // Floating Selection Toolbar
            let showsSelectionToolbar = isSelectionMode && totalSelectedCount > 0
            ZStack {
                if showsSelectionToolbar {
                    selectionFloatingToolbar
                        .transition(reduceMotion ? .opacity : .move(edge: .bottom).combined(with: .opacity))
                }
            }
            .allowsHitTesting(showsSelectionToolbar)
        }
        .background(MarginNoteTheme.shelfBackground)
        .overlay(ShelfDropOutline(targeted: isDropTargeted))
        .overlayPreferenceValue(ShelfMenuAnchor.self) { anchor in
            TransientOverlay(presented: shelfMenu != nil && anchor != nil) {
                if let shelfMenu, let anchor {
                    GeometryReader { geometry in
                        InWindowPopoverContainer(
                            anchorFrame: geometry[anchor],
                            containerWidth: geometry.size.width,
                            containerHeight: geometry.size.height,
                            popoverWidth: shelfMenu.width,
                            onDismiss: { self.shelfMenu = nil }
                        ) {
                            switch shelfMenu {
                            case .folders:
                                folderPicker
                            case .currentFolder:
                                if let currentFolder { folderOptions(currentFolder) }
                            case .selection:
                                selectionMoveMenu
                            case .folder(let id):
                                if let folder = folders.first(where: { $0.id == id }) {
                                    folderCard(folder).actionMenu(bookCount: collectDocuments(in: id).count)
                                }
                            case .document(let id):
                                if let document = documents.first(where: { $0.id == id }) {
                                    documentActions(for: document)
                                }
                            }
                        }
                        .id(shelfMenu)
                    }
                }
            }
        }
        .onDrop(of: [.fileURL], isTargeted: $isDropTargeted) { providers in
            let collector = URLCollector()
            let group = DispatchGroup()
            for provider in providers {
                group.enter()
                _ = provider.loadObject(ofClass: URL.self) { url, _ in
                    if let url {
                        collector.add(url)
                    }
                    group.leave()
                }
            }
            group.notify(queue: .main) {
                if !collector.urls.isEmpty {
                    onImportURLs?(collector.urls)
                }
            }
            return true
        }
        .sheet(item: $libraryMove) { request in
            if let onMoveToLibrary {
                MoveDocumentsToLibrarySheet(documents: request.documents, libraries: moveLibraries, label: { library in
                    Label(library.displayName, systemImage: library.isBuiltIn ? "house" : "externaldrive")
                }) { library in
                    let ids = Set(request.documents.map(\.id))
                    let retained = try await onMoveToLibrary(ids, library)
                    selectedDocumentIDs.subtract(ids)
                    if totalSelectedCount == 0 { isSelectionMode = false }
                    return retained
                }
            }
        }
        .sheet(item: $naming) { request in
            ShelfNameSheet(request) { value in
                switch request {
                case .create(let parent, _): onCreateFolder?(value, parent?.id)
                case .folder(let folder): onRenameFolder?(folder.id, value)
                case .document(let document): onRenameDocument?(document, value)
                }
            }
        }
        .sheet(isPresented: $isShowingAddToStudySheet) {
            let selectedDocs = documentsForStudySelection
            AddToStudyNotebookSheet(
                topics: topics,
                selectedDocuments: selectedDocs,
                onConfirm: { targetTopicID, newTopicTitle in
                    onAddToStudy?(selectedDocs, targetTopicID, newTopicTitle)
                    selectedDocumentIDs.removeAll()
                    selectedFolderIDs.removeAll()
                    isSelectionMode = false
                    isShowingAddToStudySheet = false
                },
                onCancel: {
                    isShowingAddToStudySheet = false
                }
            )
        }
        .alert("Delete Document?", isPresented: Binding(
            get: { documentToDelete != nil },
            set: { if !$0 { documentToDelete = nil } }
        )) {
            if let document = documentToDelete, cloud?.isSynced(CloudID.book(document)) == true {
                Button("Delete Locally Only", role: .destructive) {
                    let id = CloudID.book(document)
                    let cloudController = cloud
                    documentToDelete = nil
                    if let onDeleteItems {
                        onDeleteItems([document], []) { await cloudController?.finishLocalDelete([id], alsoDeleteFromCloud: false) }
                    } else {
                        onDeleteDocument(document)
                        Task { await cloudController?.finishLocalDelete([id], alsoDeleteFromCloud: false) }
                    }
                }
                Button("Delete Locally and from Cloud", role: .destructive) {
                    let id = CloudID.book(document)
                    let cloudController = cloud
                    documentToDelete = nil
                    if let onDeleteItems {
                        onDeleteItems([document], []) { await cloudController?.finishLocalDelete([id], alsoDeleteFromCloud: true) }
                    } else {
                        onDeleteDocument(document)
                        Task { await cloudController?.finishLocalDelete([id], alsoDeleteFromCloud: true) }
                    }
                }
                Button("Cancel", role: .cancel) { documentToDelete = nil }
                    .keyboardShortcut(.defaultAction)
            } else {
                Button("Cancel", role: .cancel) { documentToDelete = nil }
                    .keyboardShortcut(.defaultAction)
                Button("Delete", role: .destructive) {
                    if let document = documentToDelete {
                        if let onDeleteItems {
                            onDeleteItems([document], []) {}
                        } else {
                            onDeleteDocument(document)
                        }
                    }
                    documentToDelete = nil
                }
            }
        } message: {
            if let document = documentToDelete, cloud?.isSynced(CloudID.book(document)) == true {
                let service = cloud?.serviceName ?? "the cloud"
                Text("\"\(document.title)\" is synced with \(service).\n\nDelete Locally Only removes it from this library and stops syncing it on this Mac. Delete Locally and from Cloud removes it from this library and \(service).")
            } else {
                Text("Remove \"\(documentToDelete?.title ?? "")\" from this library? Its notebook notes will also be removed. This cannot be undone.")
            }
        }
        .alert("Delete Folder?", isPresented: Binding(
            get: { folderToDelete != nil },
            set: { if !$0 { folderToDelete = nil } }
        )) {
            if let folder = folderToDelete, cloud?.isSynced(CloudID(.folder, folder.id)) == true {
                Button("Delete Locally Only", role: .destructive) {
                    let id = CloudID(.folder, folder.id)
                    let parentID = folder.parentId
                    let cloudController = cloud
                    if currentFolderID == folder.id { currentFolderID = parentID }
                    folderToDelete = nil
                    if let onDeleteItems {
                        onDeleteItems([], [folder.id]) { await cloudController?.finishLocalDelete([id], alsoDeleteFromCloud: false) }
                    } else {
                        onDeleteFolder?(folder.id)
                        Task { await cloudController?.finishLocalDelete([id], alsoDeleteFromCloud: false) }
                    }
                }
                Button("Delete Locally and from Cloud", role: .destructive) {
                    let id = CloudID(.folder, folder.id)
                    let parentID = folder.parentId
                    let cloudController = cloud
                    if currentFolderID == folder.id { currentFolderID = parentID }
                    folderToDelete = nil
                    if let onDeleteItems {
                        onDeleteItems([], [folder.id]) { await cloudController?.finishLocalDelete([id], alsoDeleteFromCloud: true) }
                    } else {
                        onDeleteFolder?(folder.id)
                        Task { await cloudController?.finishLocalDelete([id], alsoDeleteFromCloud: true) }
                    }
                }
                Button("Cancel", role: .cancel) { folderToDelete = nil }
                    .keyboardShortcut(.defaultAction)
            } else {
                Button("Cancel", role: .cancel) { folderToDelete = nil }
                    .keyboardShortcut(.defaultAction)
                Button("Delete Folder", role: .destructive) {
                    if let id = folderToDelete?.id {
                        let parentID = folderToDelete?.parentId
                        if currentFolderID == id {
                            currentFolderID = parentID
                        }
                        if let onDeleteItems {
                            onDeleteItems([], [id]) {}
                        } else {
                            onDeleteFolder?(id)
                        }
                    }
                    folderToDelete = nil
                }
            }
        } message: {
            if let folder = folderToDelete, cloud?.isSynced(CloudID(.folder, folder.id)) == true {
                let service = cloud?.serviceName ?? "the cloud"
                Text("\"\(folder.name)\" is synced with \(service). Items inside will be moved to \(folder.parentId == nil ? "Root" : "parent folder").\n\nDelete Locally Only removes this folder from this library and stops syncing it on this Mac. Delete Locally and from Cloud removes this folder from this library and \(service).")
            } else {
                Text("Delete folder \"\(folderToDelete?.name ?? "")\"? Items inside will be moved to \(folderToDelete?.parentId == nil ? "Root" : "parent folder").")
            }
        }
        .confirmationDialog(
            "Delete \(totalSelectedCount) Item\(totalSelectedCount == 1 ? "" : "s")? This action cannot be undone.",
            isPresented: $isShowingBatchDeleteAlert,
            titleVisibility: .visible
        ) {
            let syncedIDs = selectedSyncedItemIDs
            if !syncedIDs.isEmpty {
                Button("Delete Locally Only", role: .destructive) {
                    deleteSelectedItems(alsoDeleteFromCloud: false)
                }
                Button("Delete Locally and from Cloud", role: .destructive) {
                    deleteSelectedItems(alsoDeleteFromCloud: true)
                }
            } else {
                Button("Delete \(totalSelectedCount) Item\(totalSelectedCount == 1 ? "" : "s")", role: .destructive) {
                    deleteSelectedItems(alsoDeleteFromCloud: false)
                }
            }
            Button("Cancel", role: .cancel) {}
        }
    }

    // MARK: - Header Bar

    private var folderPicker: some View {
        VStack(spacing: 2) {
            Button { shelfMenu = nil; currentFolderID = nil } label: {
                ShelfMenuLabel(title: "All Documents (Root)", icon: "checkmark")
            }
            if !folders.isEmpty {
                Divider()
                ScrollView {
                    LazyVStack(spacing: 0) {
                        ForEach(hierarchicallySortedFolders) { folder in
                            Button { shelfMenu = nil; currentFolderID = folder.id } label: {
                                ShelfMenuLabel(title: "\(folder.name) (\(itemCount(for: folder)))", icon: "folder")
                                    .padding(.leading, CGFloat(min(6, folderDepth(folder))) * 12)
                            }
                        }
                    }
                }
                .frame(height: min(ShelfMenuLayout.listHeight, CGFloat(folders.count) * 30))
                .scrollBounceBehavior(.basedOnSize)
            }
            Divider()
            Button { shelfMenu = nil; naming = .create(parent: nil, folderCount: folders.count) } label: {
                ShelfMenuLabel(title: "New Folder…", icon: "folder.badge.plus")
            }
        }.padding(6).buttonStyle(.plain)
    }

    private func folderOptions(_ folder: DocumentFolder) -> some View {
        VStack(spacing: 2) {
            if let onExportFolderMarginPkg {
                Button { shelfMenu = nil; onExportFolderMarginPkg(folder) } label: {
                    ShelfMenuLabel(title: "Export Folder to MarginNote Package (.marginpkg)…",
                                   icon: "square.and.arrow.up", multiline: true)
                }
                Divider()
            }
            Button { shelfMenu = nil; naming = .folder(folder) } label: {
                ShelfMenuLabel(title: "Rename Folder…", icon: "pencil")
            }
            Divider()
            Button { shelfMenu = nil; folderToDelete = folder } label: {
                ShelfMenuLabel(title: "Delete Folder", icon: "trash", tint: .red, textColor: .red)
            }
        }.padding(6).buttonStyle(.plain)
    }

    private var headerBar: some View {
        HStack(spacing: 12) {
            // Import Button
            Button(action: onImportDocument) {
                ShelfHeaderLabel(action: .importDocument)
            }
            .buttonStyle(.plain)

            // New Folder Button
            Button {
                naming = .create(parent: currentFolder, folderCount: folders.count)
            } label: {
                ShelfHeaderLabel(action: .newFolder(nested: currentFolderID != nil))
            }
            .buttonStyle(.plain)

            // Manage Libraries Button (Always available in document view)
            if let onManageLibraries {
                Button(action: onManageLibraries) {
                    ShelfHeaderLabel(action: .manageLibraries)
                }
                .buttonStyle(.plain)
            }

            CloudToolbarButton()
            Spacer()

            // Breadcrumb or Folder Selector
            if let current = currentFolder {
                let crumbs = folderBreadcrumbs(for: currentFolderID)
                HStack(spacing: 8) {
                    Button {
                        currentFolderID = current.parentId
                    } label: {
                        HStack(spacing: 4) {
                            Image(systemName: "chevron.left")
                                .font(.system(size: 11, weight: .bold))
                            Text(current.parentId == nil ? "All Documents" : (folders.first(where: { $0.id == current.parentId })?.name ?? "Back"))
                                .font(.system(size: 13, weight: .medium))
                                .lineLimit(1)
                        }
                        .padding(.horizontal, 8)
                        .padding(.vertical, 4)
                        .background(Color.secondary.opacity(0.08), in: RoundedRectangle(cornerRadius: 6))
                        .foregroundStyle(Color.accentColor)
                    }
                    .buttonStyle(.plain)

                    Button {
                        currentFolderID = nil
                    } label: {
                        Text("All Documents")
                            .font(.system(size: 13, weight: .medium))
                            .foregroundStyle(Color.accentColor)
                    }
                    .buttonStyle(.plain)

                    ForEach(crumbs) { crumb in
                        Text("/")
                            .font(.system(size: 13))
                            .foregroundStyle(.secondary)

                        if crumb.id == current.id {
                            HStack(spacing: 5) {
                                Image(systemName: "folder.fill")
                                    .font(.system(size: 12))
                                    .foregroundStyle(Color.accentColor)
                                Text(crumb.name)
                                    .font(.system(size: 13, weight: .semibold))
                                    .foregroundStyle(.primary)
                            }
                            .padding(.horizontal, 8)
                            .padding(.vertical, 4)
                            .background(Color.secondary.opacity(0.06), in: RoundedRectangle(cornerRadius: 6))
                        } else {
                            Button {
                                currentFolderID = crumb.id
                            } label: {
                                Text(crumb.name)
                                    .font(.system(size: 13, weight: .medium))
                                    .foregroundStyle(Color.accentColor)
                            }
                            .buttonStyle(.plain)
                        }
                    }

                    Button { shelfMenu = .currentFolder } label: {
                        Image(systemName: "ellipsis.circle").font(.system(size: 14))
                            .frame(width: 28, height: 28).contentShape(Rectangle())
                    }
                    .buttonStyle(.plain).appTooltip("Folder Actions")
                    .anchorPreference(key: ShelfMenuAnchor.self, value: .bounds) { shelfMenu == .currentFolder ? $0 : nil }
                }
                .lineLimit(1)
            } else {
                Button { shelfMenu = .folders } label: {
                    HStack(spacing: 5) {
                        Image(systemName: "folder")
                            .font(.system(size: 12))
                        Text("Folder: All Documents")
                            .font(.system(size: 13, weight: .medium))
                        Image(systemName: "chevron.down")
                            .font(.system(size: 8, weight: .semibold))
                    }
                    .padding(.horizontal, 10)
                    .padding(.vertical, 5)
                    .background(Color.secondary.opacity(0.1), in: RoundedRectangle(cornerRadius: 6))
                    .foregroundStyle(.primary)
                }
                .buttonStyle(.plain)
                .anchorPreference(key: ShelfMenuAnchor.self, value: .bounds) { shelfMenu == .folders ? $0 : nil }
                .fixedSize()
            }

            Spacer()

            ShelfTrailingControls(
                sortLabel: "Sort documents",
                kind: "document",
                recent: Binding(get: { sortMode == 0 }, set: { sortMode = $0 ? 0 : 1 }),
                list: $isListMode,
                selecting: isSelectionMode,
                onToggleSelecting: {
                    MotionTokens.withMotion(
                        isSelectionMode ? MotionTokens.popoverExit : MotionTokens.micro,
                        reduceMotion: reduceMotion,
                        fallback: MotionTokens.reduceMotionCrossfade
                    ) {
                        isSelectionMode.toggle()
                        if !isSelectionMode {
                            selectedDocumentIDs.removeAll()
                            selectedFolderIDs.removeAll()
                        }
                    }
                },
                allSelected: isAllSelected,
                canSelectAll: !sortedDocuments.isEmpty || !sortedFolders.isEmpty,
                onToggleSelectAll: {
                    MotionTokens.withMotion(
                        MotionTokens.micro,
                        reduceMotion: reduceMotion,
                        fallback: MotionTokens.reduceMotionCrossfade
                    ) {
                        if isAllSelected {
                            selectedDocumentIDs.removeAll()
                            selectedFolderIDs.removeAll()
                        } else {
                            selectedDocumentIDs = Set(sortedDocuments.map(\.id))
                            if currentFolderID == nil {
                                selectedFolderIDs = Set(sortedFolders.map(\.id))
                            }
                        }
                    }
                }
            )
        }
        .padding(.horizontal, 24)
        .frame(height: ShelfLayout.toolbarHeight)
    }

    private func folderListRow(_ folder: DocumentFolder) -> some View {
        let isSelected = selectedFolderIDs.contains(folder.id)
        let count = itemCount(for: folder)
        let detail = count == 1 ? "1 item" : "\(count) items"
        return HStack(spacing: 4) {
            Button {
                if isSelectionMode {
                    if isSelected { selectedFolderIDs.remove(folder.id) }
                    else { selectedFolderIDs.insert(folder.id) }
                } else {
                    currentFolderID = folder.id
                }
            } label: {
                HStack(spacing: 12) {
                    if isSelectionMode {
                        Image(systemName: isSelected ? "checkmark.circle.fill" : "circle")
                            .foregroundStyle(isSelected ? Color.accentColor : Color.secondary)
                    }
                    Image(systemName: "folder.fill")
                        .foregroundStyle(Color.accentColor)
                    Text(verbatim: folder.name)
                        .lineLimit(2)
                        .multilineTextAlignment(.leading)
                    Spacer()
                    Text(verbatim: detail)
                        .font(.caption)
                        .monospacedDigit()
                        .foregroundStyle(.secondary)
                        .fixedSize()
                }
                .frame(minHeight: 44)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            if !isSelectionMode {
                CloudItemButton(id: .init(.folder, folder.id), title: folder.name)
                Button { shelfMenu = .folder(folder.id) } label: {
                    Image(systemName: "ellipsis").frame(width: 44, height: 44).contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .appTooltip("Actions for folder " + folder.name)
                .anchorPreference(key: ShelfMenuAnchor.self, value: .bounds) { shelfMenu == .folder(folder.id) ? $0 : nil }
            }
        }
        .font(.system(size: 13))
        .overlay(alignment: .bottom) { Divider() }
    }

    private func documentListRow(_ doc: Document) -> some View {
        let isSelected = selectedDocumentIDs.contains(doc.id)
        let cards = documentCardCounts[doc.id] ?? 0
        let progress = ReadingProgress(doc)?.label
        let parts = [doc.documentType.uppercased(), progress, cards > 0 ? "\(cards) card\(cards == 1 ? "" : "s")" : nil].compactMap { $0 }
        let detail = parts.joined(separator: " · ")
        return HStack(spacing: 4) {
            Button {
                if isSelectionMode {
                    if isSelected { selectedDocumentIDs.remove(doc.id) }
                    else { selectedDocumentIDs.insert(doc.id) }
                } else {
                    onOpenDocument(doc)
                }
            } label: {
                HStack(spacing: 12) {
                    if isSelectionMode {
                        Image(systemName: isSelected ? "checkmark.circle.fill" : "circle")
                            .foregroundStyle(isSelected ? Color.accentColor : Color.secondary)
                    }
                    Image(systemName: doc.isMedia ? "play.rectangle" : "doc.text")
                        .foregroundStyle(.secondary)
                    Text(verbatim: doc.title)
                        .lineLimit(2)
                        .multilineTextAlignment(.leading)
                    Spacer()
                    Text(verbatim: detail)
                        .font(.caption)
                        .monospacedDigit()
                        .foregroundStyle(.secondary)
                        .fixedSize()
                }
                .frame(minHeight: 44)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .contextMenu {
                if !isSelectionMode { documentActions(for: doc) }
            }
            if !isSelectionMode {
                CloudItemButton(id: .book(doc), title: doc.title)
                Button { shelfMenu = .document(doc.id) } label: {
                    Image(systemName: "ellipsis").frame(width: 44, height: 44).contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .appTooltip("Actions for " + doc.title)
                .anchorPreference(key: ShelfMenuAnchor.self, value: .bounds) { shelfMenu == .document(doc.id) ? $0 : nil }
            }
        }
        .font(.system(size: 13))
        .overlay(alignment: .bottom) { Divider() }
    }

    // MARK: - Floating Selection Toolbar

    private var selectionFloatingToolbar: some View {
        HStack(spacing: 16) {
            Text("\(totalSelectedCount) Selected")
                .font(.system(size: 12.5, weight: .semibold))
                .foregroundStyle(.primary)

            Divider()
                .frame(height: 18)

            // 1. Add to Study Button
            Button {
                isShowingAddToStudySheet = true
            } label: {
                HStack(spacing: 5) {
                    Image(systemName: "book.fill")
                        .font(.system(size: 12))
                    Text("Add to Study…")
                        .font(.system(size: 12.5, weight: .medium))
                }
                .foregroundStyle(documentsForStudySelection.isEmpty ? Color.secondary : Color.accentColor)
            }
            .buttonStyle(.plain)
            .disabled(documentsForStudySelection.isEmpty)

            if let cloud {
                Divider()
                    .frame(height: 18)

                // 2. Sync Selected Documents & Folders to Cloud
                Button {
                    let docIDs = documents
                        .filter { selectedDocumentIDs.contains($0.id) }
                        .map(CloudID.book)
                    let folderIDs = selectedFolderIDs.map { CloudID(.folder, $0) }
                    let allIDs = docIDs + folderIDs
                    cloud.quickSyncMany(allIDs)
                    MotionTokens.withMotion(
                        MotionTokens.popoverExit,
                        reduceMotion: reduceMotion,
                        fallback: MotionTokens.reduceMotionCrossfade
                    ) {
                        shelfMenu = nil
                        selectedDocumentIDs.removeAll()
                        selectedFolderIDs.removeAll()
                        isSelectionMode = false
                    }
                } label: {
                    HStack(spacing: 5) {
                        Image(systemName: "icloud.and.arrow.up")
                            .font(.system(size: 12))
                        Text("Sync to Cloud")
                            .font(.system(size: 12.5, weight: .medium))
                    }
                    .foregroundStyle(totalSelectedCount == 0 ? Color.secondary : Color.accentColor)
                }
                .buttonStyle(.plain)
                .disabled(totalSelectedCount == 0)
            }

            Divider()
                .frame(height: 18)

            Button {
                shelfMenu = .selection
            } label: {
                HStack(spacing: 5) {
                    Image(systemName: "folder")
                        .font(.system(size: 12))
                    Text("Move to…")
                        .font(.system(size: 12.5, weight: .medium))
                    Image(systemName: "chevron.up")
                        .font(.system(size: 8, weight: .semibold))
                }
                .foregroundStyle(.primary)
                .padding(.horizontal, 8)
                .padding(.vertical, 4)
                .background(shelfMenu == .selection ? Color.secondary.opacity(0.16) : Color.secondary.opacity(0.08), in: RoundedRectangle(cornerRadius: 6))
            }
            .buttonStyle(.plain)
            .anchorPreference(key: ShelfMenuAnchor.self, value: .bounds) { shelfMenu == .selection ? $0 : nil }

            Divider()
                .frame(height: 18)

            // 3. Delete Selected Documents & Folders
            Button(role: .destructive) {
                isShowingBatchDeleteAlert = true
            } label: {
                HStack(spacing: 5) {
                    Image(systemName: "trash")
                        .font(.system(size: 12))
                    Text("Delete")
                        .font(.system(size: 12.5, weight: .medium))
                }
                .foregroundStyle(Color.red)
            }
            .buttonStyle(.plain)

            Divider()
                .frame(height: 18)

            // 4. Cancel Button
            Button {
                MotionTokens.withMotion(
                    MotionTokens.popoverExit,
                    reduceMotion: reduceMotion,
                    fallback: MotionTokens.reduceMotionCrossfade
                ) {
                    shelfMenu = nil
                    selectedDocumentIDs.removeAll()
                    selectedFolderIDs.removeAll()
                    isSelectionMode = false
                }
            } label: {
                HStack(spacing: 4) {
                    Image(systemName: "xmark")
                        .font(.system(size: 10, weight: .bold))
                    Text("Cancel")
                        .font(.system(size: 12.5, weight: .medium))
                }
                .foregroundStyle(.secondary)
            }
            .buttonStyle(.plain)
        }
        .padding(.horizontal, 20)
        .padding(.vertical, 10)
        .background(
            RoundedRectangle(cornerRadius: 10)
                .fill(MarginNoteTheme.control.opacity(0.96))
                .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 10))
                .shadow(color: .black.opacity(0.18), radius: 8, y: 3)
                .overlay(
                    RoundedRectangle(cornerRadius: 10)
                        .stroke(Color.black.opacity(0.1), lineWidth: 0.75)
                )
        )
        .padding(.bottom, 20)
    }

    private var selectionMoveMenu: some View {
        let availableFolders = hierarchicallySortedFolders.filter { folder in
            !selectedFolderIDs.contains(folder.id) &&
            !selectedFolderIDs.contains { isDescendant(candidateChildID: folder.id, of: $0) }
        }
        return VStack(alignment: .leading, spacing: 2) {
            Text("Move to Folder")
                .font(.system(size: 11, weight: .semibold))
                .foregroundStyle(.secondary)
                .padding(.horizontal, 10)
                .padding(.top, 6)
                .padding(.bottom, 4)

            Divider()

            ScrollView(.vertical, showsIndicators: false) {
                VStack(alignment: .leading, spacing: 2) {
                    Button {
                        moveSelectedItems(to: nil)
                        shelfMenu = nil
                    } label: {
                        HStack(spacing: 8) {
                            Image(systemName: "tray")
                                .font(.system(size: 12))
                                .foregroundStyle(Color.accentColor)
                                .frame(width: 16)
                            Text("All Documents (Root)")
                                .font(.system(size: 12, weight: .medium))
                                .foregroundStyle(.primary)
                            Spacer()
                        }
                        .padding(.horizontal, 10)
                        .padding(.vertical, 5)
                        .background(hoveredBatchMoveItem == "root" ? Color.secondary.opacity(0.12) : Color.clear, in: RoundedRectangle(cornerRadius: 5))
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .onHover { hoveredBatchMoveItem = $0 ? "root" : nil }

                    if !availableFolders.isEmpty {
                        Divider()
                            .padding(.vertical, 2)

                        ForEach(availableFolders) { f in
                            let depth = folderDepth(f)
                            let indent = String(repeating: "    ", count: depth)
                            Button {
                                moveSelectedItems(to: f.id)
                                shelfMenu = nil
                            } label: {
                                HStack(spacing: 8) {
                                    Image(systemName: "folder")
                                        .font(.system(size: 12))
                                        .foregroundStyle(Color.accentColor)
                                        .frame(width: 16)
                                    Text("\(indent)\(depth > 0 ? "↳ " : "")\(f.name)")
                                        .font(.system(size: 12, weight: .medium))
                                        .foregroundStyle(.primary)
                                        .lineLimit(1)
                                        .truncationMode(.tail)
                                    Spacer()
                                }
                                .padding(.horizontal, 10)
                                .padding(.vertical, 5)
                                .background(hoveredBatchMoveItem == f.id.uuidString ? Color.secondary.opacity(0.12) : Color.clear, in: RoundedRectangle(cornerRadius: 5))
                                .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                            .onHover { hoveredBatchMoveItem = $0 ? f.id.uuidString : nil }
                        }
                    }
                }
            }
            .frame(height: min(220, 28 + 28 * CGFloat(availableFolders.count)))
            if onMoveToLibrary != nil, !selectedDocumentIDs.isEmpty {
                Divider()
                Button {
                    beginLibraryMove(documents.filter { selectedDocumentIDs.contains($0.id) })
                } label: {
                    libraryMoveLabel
                        .padding(.horizontal, 10)
                        .padding(.vertical, 6)
                        .background(hoveredBatchMoveItem == "library" ? Color.secondary.opacity(0.12) : Color.clear, in: RoundedRectangle(cornerRadius: 5))
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .onHover { hoveredBatchMoveItem = $0 ? "library" : nil }
            }
        }
        .padding(6)
    }

    private func beginLibraryMove(_ documents: [Document]) {
        shelfMenu = nil
        guard !documents.isEmpty else { return }
        libraryMove = LibraryMoveRequest(documents: documents)
    }

    private func folderCard(_ folder: DocumentFolder) -> FolderCardView {
        let isFolderSelected = selectedFolderIDs.contains(folder.id)
        return FolderCardView(
            folder: folder,
            itemCount: itemCount(for: folder),
            allFolders: folders,
            isSelectionMode: isSelectionMode,
            isSelected: isFolderSelected,
            showingActions: Binding(
                get: { shelfMenu == .folder(folder.id) },
                set: { shelfMenu = $0 ? .folder(folder.id) : nil }
            ),
            onOpen: {
                if isSelectionMode {
                    if isFolderSelected {
                        selectedFolderIDs.remove(folder.id)
                    } else {
                        selectedFolderIDs.insert(folder.id)
                    }
                } else {
                    currentFolderID = folder.id
                }
            },
            onToggleSelect: {
                if isFolderSelected {
                    selectedFolderIDs.remove(folder.id)
                } else {
                    selectedFolderIDs.insert(folder.id)
                }
            },
            onRename: {
                naming = .folder(folder)
            },
            onDelete: {
                folderToDelete = folder
            },
            onMoveToFolder: { targetFolderID in
                if let onMoveFolder {
                    onMoveFolder(folder, targetFolderID)
                } else {
                    let folderDocs = documents.filter { $0.folderId == folder.id }
                    for doc in folderDocs {
                        onMoveDocument?(doc, targetFolderID)
                    }
                }
            },
            onAddToStudy: {
                let folderDocs = collectDocuments(in: folder.id)
                guard !folderDocs.isEmpty else { return }
                selectedFolderIDs = [folder.id]
                selectedDocumentIDs = []
                isShowingAddToStudySheet = true
            },
            onExportMarginPkg: onExportFolderMarginPkg.map { fn in { fn(folder) } }
        )
    }

    private func documentActions(for document: Document) -> some View {
        DocumentActionCardView(
            document: document, folders: folders,
            onAddToStudy: {
                shelfMenu = nil
                selectedDocumentIDs = [document.id]
                selectedFolderIDs = []
                isShowingAddToStudySheet = true
            },
            onMoveToFolder: {
                shelfMenu = nil
                onMoveDocument?(document, $0)
            },
            onRename: {
                shelfMenu = nil
                naming = .document(document)
            },
            onDelete: {
                shelfMenu = nil
                documentToDelete = document
            },
            onExportMarginPkg: onExportDocumentMarginPkg.map { action in
                {
                    shelfMenu = nil
                    action(document)
                }
            },
            onImportHighlights: document.isMedia ? nil : onImportHighlights.map { action in
                {
                    shelfMenu = nil
                    action(document)
                }
            },
            onMoveToLibrary: onMoveToLibrary.map { _ in { beginLibraryMove([document]) } }
        )
    }

    private func moveSelectedItems(to targetFolderID: UUID?) {
        let selectedDocs = documents.filter { selectedDocumentIDs.contains($0.id) }
        for doc in selectedDocs {
            onMoveDocument?(doc, targetFolderID)
        }
        for folderID in selectedFolderIDs {
            if let folder = folders.first(where: { $0.id == folderID }) {
                if targetFolderID != folder.id && (targetFolderID == nil || !isDescendant(candidateChildID: targetFolderID!, of: folder.id)) {
                    if let onMoveFolder {
                        onMoveFolder(folder, targetFolderID)
                    } else {
                        let folderDocs = documents.filter { $0.folderId == folderID }
                        for doc in folderDocs {
                            onMoveDocument?(doc, targetFolderID)
                        }
                    }
                }
            }
        }
        selectedDocumentIDs.removeAll()
        selectedFolderIDs.removeAll()
        isSelectionMode = false
    }

    private var selectedSyncedItemIDs: [CloudID] {
        guard let cloud else { return [] }
        let syncedDocs = documents
            .filter { selectedDocumentIDs.contains($0.id) }
            .map(CloudID.book)
            .filter { cloud.isSynced($0) }
        let syncedFolders = selectedFolderIDs
            .map { CloudID(.folder, $0) }
            .filter { cloud.isSynced($0) }
        return syncedDocs + syncedFolders
    }

    private func deleteSelectedItems(alsoDeleteFromCloud: Bool = false) {
        let selectedDocs = documents.filter { selectedDocumentIDs.contains($0.id) }
        let folderIDs = Array(selectedFolderIDs)
        let syncedIDs = selectedSyncedItemIDs
        for folderID in folderIDs {
            if currentFolderID == folderID {
                currentFolderID = folders.first(where: { $0.id == folderID })?.parentId
            }
        }
        selectedDocumentIDs.removeAll()
        selectedFolderIDs.removeAll()
        isSelectionMode = false
        if let onDeleteItems {
            let cloudController = cloud
            onDeleteItems(selectedDocs, folderIDs) {
                guard !syncedIDs.isEmpty else { return }
                await cloudController?.finishLocalDelete(syncedIDs, alsoDeleteFromCloud: alsoDeleteFromCloud)
            }
        } else {
            for doc in selectedDocs {
                onDeleteDocument(doc)
            }
            for folderID in folderIDs {
                onDeleteFolder?(folderID)
            }
            if !syncedIDs.isEmpty {
                Task { await cloud?.finishLocalDelete(syncedIDs, alsoDeleteFromCloud: alsoDeleteFromCloud) }
            }
        }
    }
}

// MARK: - URL Collector

private final class URLCollector: @unchecked Sendable {
    private let lock = NSLock()
    private(set) var urls: [URL] = []

    func add(_ url: URL) {
        lock.lock()
        defer { lock.unlock() }
        urls.append(url)
    }
}

// MARK: - Action Popover Cards

public struct DocumentActionCardView: View {
    public var document: Document
    public var folders: [DocumentFolder]
    public var onAddToStudy: () -> Void
    public var onMoveToFolder: (UUID?) -> Void
    public var onRename: (() -> Void)?
    public var onDelete: () -> Void
    public var onExportMarginPkg: (() -> Void)?
    public var onImportHighlights: (() -> Void)?
    public var onMoveToLibrary: (() -> Void)?

    @State private var hoveredItem: String? = nil
    @State private var showingMoveDestinations: Bool = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var hierarchicallySortedFolders: [DocumentFolder] {
        var result: [DocumentFolder] = []
        func appendChildren(of parentID: UUID?) {
            let direct = folders.filter { $0.parentId == parentID }.sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
            for f in direct {
                result.append(f)
                appendChildren(of: f.id)
            }
        }
        appendChildren(of: nil)
        return result
    }

    private func folderDepth(_ folder: DocumentFolder) -> Int {
        var depth = 0
        var cur = folder.parentId
        var visited = Set<UUID>()
        while let pid = cur, !visited.contains(pid) {
            visited.insert(pid)
            depth += 1
            cur = folders.first(where: { $0.id == pid })?.parentId
        }
        return depth
    }

    public init(
        document: Document,
        folders: [DocumentFolder],
        onAddToStudy: @escaping () -> Void,
        onMoveToFolder: @escaping (UUID?) -> Void,
        onRename: (() -> Void)? = nil,
        onDelete: @escaping () -> Void,
        onExportMarginPkg: (() -> Void)? = nil,
        onImportHighlights: (() -> Void)? = nil,
        onMoveToLibrary: (() -> Void)? = nil
    ) {
        self.document = document
        self.folders = folders
        self.onAddToStudy = onAddToStudy
        self.onMoveToFolder = onMoveToFolder
        self.onRename = onRename
        self.onDelete = onDelete
        self.onExportMarginPkg = onExportMarginPkg
        self.onImportHighlights = onImportHighlights
        self.onMoveToLibrary = onMoveToLibrary
    }

    public var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            if showingMoveDestinations {
                // Back button
                Button {
                    MotionTokens.withMotion(MotionTokens.micro, reduceMotion: reduceMotion) {
                        showingMoveDestinations = false
                    }
                } label: {
                    HStack(spacing: 6) {
                        Image(systemName: "chevron.left")
                            .font(.system(size: 11, weight: .semibold))
                            .frame(width: 16)
                        Text("Move to")
                            .font(.system(size: 12.5, weight: .semibold))
                        Spacer()
                    }
                    .foregroundStyle(.primary)
                    .padding(.horizontal, 10)
                    .padding(.vertical, 6)
                    .background(hoveredItem == "back" ? Color.secondary.opacity(0.12) : Color.clear, in: RoundedRectangle(cornerRadius: 5))
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .onHover { hoveredItem = $0 ? "back" : nil }

                Divider()
                    .padding(.vertical, 2)

                ScrollView(.vertical, showsIndicators: false) {
                    VStack(alignment: .leading, spacing: 2) {
                        // All Documents (Root)
                        let isAtRoot = (document.folderId == nil)
                        Button {
                            if !isAtRoot {
                                onMoveToFolder(nil)
                            }
                        } label: {
                            HStack(spacing: 8) {
                                Image(systemName: "tray")
                                    .font(.system(size: 12))
                                    .foregroundStyle(isAtRoot ? .secondary : Color.accentColor)
                                    .frame(width: 16)
                                Text("All Documents (Root)")
                                    .font(.system(size: 12, weight: isAtRoot ? .regular : .medium))
                                    .foregroundStyle(isAtRoot ? .secondary : .primary)
                                Spacer()
                                if isAtRoot {
                                    Image(systemName: "checkmark")
                                        .font(.system(size: 10, weight: .semibold))
                                        .foregroundStyle(.secondary)
                                }
                            }
                            .padding(.horizontal, 10)
                            .padding(.vertical, 5)
                            .background(hoveredItem == "dest_root" ? Color.secondary.opacity(0.12) : Color.clear, in: RoundedRectangle(cornerRadius: 5))
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .disabled(isAtRoot)
                        .onHover { hoveredItem = $0 ? "dest_root" : nil }

                        // Target Folders
                        ForEach(hierarchicallySortedFolders) { f in
                            let isCurrent = (f.id == document.folderId)
                            let depth = folderDepth(f)
                            let indent = String(repeating: "    ", count: depth)
                            Button {
                                if !isCurrent {
                                    onMoveToFolder(f.id)
                                }
                            } label: {
                                HStack(spacing: 8) {
                                    Image(systemName: "folder")
                                        .font(.system(size: 12))
                                        .foregroundStyle(isCurrent ? .secondary : Color.accentColor)
                                        .frame(width: 16)
                                    Text("\(indent)\(depth > 0 ? "↳ " : "")\(f.name)")
                                        .font(.system(size: 12, weight: isCurrent ? .regular : .medium))
                                        .foregroundStyle(isCurrent ? .secondary : .primary)
                                        .lineLimit(1)
                                        .truncationMode(.tail)
                                    Spacer()
                                    if isCurrent {
                                        Image(systemName: "checkmark")
                                            .font(.system(size: 10, weight: .semibold))
                                            .foregroundStyle(.secondary)
                                    }
                                }
                                .padding(.horizontal, 10)
                                .padding(.vertical, 5)
                                .background(hoveredItem == "dest_\(f.id)" ? Color.secondary.opacity(0.12) : Color.clear, in: RoundedRectangle(cornerRadius: 5))
                                .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                            .disabled(isCurrent)
                            .onHover { hoveredItem = $0 ? "dest_\(f.id)" : nil }
                        }
                    }
                }
                .frame(maxHeight: 180)
            } else {
                ShelfItemActions(
                    folder: false, canStudy: true, study: onAddToStudy,
                    move: {
                        MotionTokens.withMotion(MotionTokens.micro, reduceMotion: reduceMotion) {
                            showingMoveDestinations = true
                        }
                    },
                    library: onMoveToLibrary, rename: { onRename?() }, highlights: onImportHighlights,
                    export: onExportMarginPkg, delete: onDelete
                )
            }
        }
        .padding(6)
        .frame(maxWidth: ShelfMenuLayout.documentWidth)
    }
}

public struct FolderActionCardView: View {
    public var folder: DocumentFolder
    public var allFolders: [DocumentFolder]
    public var itemCount: Int
    public var onAddToStudy: () -> Void
    public var onMoveToFolder: (UUID?) -> Void
    public var onRename: () -> Void
    public var onDelete: () -> Void
    public var onExportMarginPkg: (() -> Void)?

    @State private var hoveredItem: String? = nil
    @State private var showingMoveDestinations: Bool = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    public init(
        folder: DocumentFolder,
        allFolders: [DocumentFolder],
        itemCount: Int,
        onAddToStudy: @escaping () -> Void,
        onMoveToFolder: @escaping (UUID?) -> Void,
        onRename: @escaping () -> Void,
        onDelete: @escaping () -> Void,
        onExportMarginPkg: (() -> Void)? = nil
    ) {
        self.folder = folder
        self.allFolders = allFolders
        self.itemCount = itemCount
        self.onAddToStudy = onAddToStudy
        self.onMoveToFolder = onMoveToFolder
        self.onRename = onRename
        self.onDelete = onDelete
        self.onExportMarginPkg = onExportMarginPkg
    }

    private func isDescendant(candidateChildID: UUID, of ancestorID: UUID) -> Bool {
        var nextParentID: UUID? = candidateChildID
        var visited = Set<UUID>()
        while let pid = nextParentID, !visited.contains(pid) {
            if pid == ancestorID { return true }
            visited.insert(pid)
            nextParentID = allFolders.first(where: { $0.id == pid })?.parentId
        }
        return false
    }

    private var hierarchicallySortedFolders: [DocumentFolder] {
        var result: [DocumentFolder] = []
        func appendChildren(of parentID: UUID?) {
            let direct = allFolders.filter { $0.parentId == parentID }.sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
            for f in direct {
                result.append(f)
                appendChildren(of: f.id)
            }
        }
        appendChildren(of: nil)
        return result
    }

    private func folderDepth(_ folder: DocumentFolder) -> Int {
        var depth = 0
        var cur = folder.parentId
        var visited = Set<UUID>()
        while let pid = cur, !visited.contains(pid) {
            visited.insert(pid)
            depth += 1
            cur = allFolders.first(where: { $0.id == pid })?.parentId
        }
        return depth
    }

    public var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            if showingMoveDestinations {
                // Back button
                Button {
                    MotionTokens.withMotion(MotionTokens.micro, reduceMotion: reduceMotion) {
                        showingMoveDestinations = false
                    }
                } label: {
                    HStack(spacing: 6) {
                        Image(systemName: "chevron.left")
                            .font(.system(size: 11, weight: .semibold))
                            .frame(width: 16)
                        Text("Move to")
                            .font(.system(size: 12.5, weight: .semibold))
                        Spacer()
                    }
                    .foregroundStyle(.primary)
                    .padding(.horizontal, 10)
                    .padding(.vertical, 6)
                    .background(hoveredItem == "back" ? Color.secondary.opacity(0.12) : Color.clear, in: RoundedRectangle(cornerRadius: 5))
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .onHover { hoveredItem = $0 ? "back" : nil }

                Divider()
                    .padding(.vertical, 2)

                ScrollView(.vertical, showsIndicators: false) {
                    VStack(alignment: .leading, spacing: 2) {
                        // All Documents (Root)
                        let isAtRoot = (folder.parentId == nil)
                        Button {
                            if !isAtRoot {
                                onMoveToFolder(nil)
                            }
                        } label: {
                            HStack(spacing: 8) {
                                Image(systemName: "tray")
                                    .font(.system(size: 12))
                                    .foregroundStyle(isAtRoot ? .secondary : Color.accentColor)
                                    .frame(width: 16)
                                Text("All Documents (Root)")
                                    .font(.system(size: 12, weight: isAtRoot ? .regular : .medium))
                                    .foregroundStyle(isAtRoot ? .secondary : .primary)
                                Spacer()
                                if isAtRoot {
                                    Image(systemName: "checkmark")
                                        .font(.system(size: 10, weight: .semibold))
                                        .foregroundStyle(.secondary)
                                }
                            }
                            .padding(.horizontal, 10)
                            .padding(.vertical, 5)
                            .background(hoveredItem == "dest_root" ? Color.secondary.opacity(0.12) : Color.clear, in: RoundedRectangle(cornerRadius: 5))
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .disabled(isAtRoot)
                        .onHover { hoveredItem = $0 ? "dest_root" : nil }

                        let validFolders = hierarchicallySortedFolders.filter { candidate in
                            candidate.id != folder.id && !isDescendant(candidateChildID: candidate.id, of: folder.id)
                        }
                        ForEach(validFolders) { f in
                            let isCurrentParent = (f.id == folder.parentId)
                            let depth = folderDepth(f)
                            let indent = String(repeating: "    ", count: depth)
                            Button {
                                if !isCurrentParent {
                                    onMoveToFolder(f.id)
                                }
                            } label: {
                                HStack(spacing: 8) {
                                    Image(systemName: "folder")
                                        .font(.system(size: 12))
                                        .foregroundStyle(isCurrentParent ? .secondary : Color.accentColor)
                                        .frame(width: 16)
                                    Text("\(indent)\(depth > 0 ? "↳ " : "")\(f.name)")
                                        .font(.system(size: 12, weight: isCurrentParent ? .regular : .medium))
                                        .foregroundStyle(isCurrentParent ? .secondary : .primary)
                                        .lineLimit(1)
                                        .truncationMode(.tail)
                                    Spacer()
                                    if isCurrentParent {
                                        Image(systemName: "checkmark")
                                            .font(.system(size: 10, weight: .semibold))
                                            .foregroundStyle(.secondary)
                                    }
                                }
                                .padding(.horizontal, 10)
                                .padding(.vertical, 5)
                                .background(hoveredItem == "dest_\(f.id)" ? Color.secondary.opacity(0.12) : Color.clear, in: RoundedRectangle(cornerRadius: 5))
                                .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                            .disabled(isCurrentParent)
                            .onHover { hoveredItem = $0 ? "dest_\(f.id)" : nil }
                        }
                    }
                }
                .frame(maxHeight: 180)
            } else {
                ShelfItemActions(
                    folder: true, canStudy: itemCount > 0, study: onAddToStudy,
                    move: {
                        MotionTokens.withMotion(MotionTokens.micro, reduceMotion: reduceMotion) {
                            showingMoveDestinations = true
                        }
                    },
                    library: nil, rename: onRename, highlights: nil,
                    export: onExportMarginPkg, delete: onDelete
                )
            }
        }
        .padding(6)
        .frame(width: ShelfMenuLayout.folderWidth)
    }
}

// MARK: - Folder Card View

public struct FolderCardView: View {
    public var folder: DocumentFolder
    public var itemCount: Int
    public var allFolders: [DocumentFolder]
    public var isSelectionMode: Bool
    public var isSelected: Bool
    public var onOpen: () -> Void
    public var onToggleSelect: (() -> Void)?
    public var onRename: () -> Void
    public var onDelete: () -> Void
    public var onMoveToFolder: ((UUID?) -> Void)?
    public var onAddToStudy: (() -> Void)?
    public var onExportMarginPkg: (() -> Void)?

    @Binding private var isShowingActionPopover: Bool

    public init(
        folder: DocumentFolder,
        itemCount: Int,
        allFolders: [DocumentFolder] = [],
        isSelectionMode: Bool = false,
        isSelected: Bool = false,
        showingActions: Binding<Bool>,
        onOpen: @escaping () -> Void,
        onToggleSelect: (() -> Void)? = nil,
        onRename: @escaping () -> Void,
        onDelete: @escaping () -> Void,
        onMoveToFolder: ((UUID?) -> Void)? = nil,
        onAddToStudy: (() -> Void)? = nil,
        onExportMarginPkg: (() -> Void)? = nil
    ) {
        self.folder = folder
        self.itemCount = itemCount
        self.allFolders = allFolders
        self.isSelectionMode = isSelectionMode
        self.isSelected = isSelected
        _isShowingActionPopover = showingActions
        self.onOpen = onOpen
        self.onToggleSelect = onToggleSelect
        self.onRename = onRename
        self.onDelete = onDelete
        self.onMoveToFolder = onMoveToFolder
        self.onAddToStudy = onAddToStudy
        self.onExportMarginPkg = onExportMarginPkg
    }

    fileprivate func actionMenu(bookCount: Int) -> some View {
        FolderActionCardView(
            folder: folder,
            allFolders: allFolders,
            itemCount: bookCount,
            onAddToStudy: {
                isShowingActionPopover = false
                onAddToStudy?()
            },
            onMoveToFolder: { targetFolderID in
                isShowingActionPopover = false
                onMoveToFolder?(targetFolderID)
            },
            onRename: {
                isShowingActionPopover = false
                onRename()
            },
            onDelete: {
                isShowingActionPopover = false
                onDelete()
            },
            onExportMarginPkg: onExportMarginPkg.map { fn in
                {
                    isShowingActionPopover = false
                    fn()
                }
            }
        )
    }

    public var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            // Main clickable folder card (toggles select or opens folder)
            Button {
                if isSelectionMode {
                    onToggleSelect?()
                } else {
                    onOpen()
                }
            } label: {
                VStack(alignment: .leading, spacing: 6) {
                    // Folder Cover Container
                    ShelfFolderCover(itemCount: itemCount)
                        .shelfSelection(enabled: isSelectionMode, selected: isSelected, cornerRadius: 6)

                    ShelfTitle(title: folder.name, folder: true)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)

            ShelfFooter(active: isShowingActionPopover, label: "More actions for folder " + folder.name,
                        action: { isShowingActionPopover.toggle() },
                        cloudID: .init(.folder, folder.id), cloudTitle: folder.name) { Spacer() }
        }
        .frame(width: ShelfLayout.coverWidth)
        .contextMenu {
            Button("Open Folder") { onOpen() }
            Divider()
            if let onExportMarginPkg {
                Button("Export to MarginNote Package (.marginpkg)…") { onExportMarginPkg() }
                Divider()
            }
            if let onAddToStudy {
                Button("Add to Study…") { onAddToStudy() }
            }
            Button("Rename Folder…") { onRename() }
            Divider()
            Button("Delete Folder", role: .destructive) { onDelete() }
        }
    }
}

// MARK: - Document Card View

public struct DocumentCardView: View {
    public var document: Document
    public var folders: [DocumentFolder]
    public var cardCount: Int
    public var isSelectionMode: Bool
    public var isSelected: Bool
    public var onOpen: () -> Void
    public var onToggleSelect: (() -> Void)?
    public var onMoveToFolder: ((UUID?) -> Void)?
    public var onDelete: (() -> Void)?
    public var onRename: (() -> Void)?
    public var onAddToStudy: (() -> Void)?
    public var onExportMarginPkg: (() -> Void)?
    public var onImportHighlights: (() -> Void)?

    public var isShowingActions: Bool
    public var onShowActions: () -> Void

    public init(
        document: Document,
        folders: [DocumentFolder] = [],
        cardCount: Int = 0,
        isSelectionMode: Bool = false,
        isSelected: Bool = false,
        isShowingActions: Bool = false,
        onShowActions: @escaping () -> Void,
        onOpen: @escaping () -> Void,
        onToggleSelect: (() -> Void)? = nil,
        onMoveToFolder: ((UUID?) -> Void)? = nil,
        onDelete: (() -> Void)? = nil,
        onRename: (() -> Void)? = nil,
        onAddToStudy: (() -> Void)? = nil,
        onExportMarginPkg: (() -> Void)? = nil,
        onImportHighlights: (() -> Void)? = nil
    ) {
        self.document = document
        self.folders = folders
        self.cardCount = cardCount
        self.isSelectionMode = isSelectionMode
        self.isSelected = isSelected
        self.isShowingActions = isShowingActions
        self.onShowActions = onShowActions
        self.onOpen = onOpen
        self.onToggleSelect = onToggleSelect
        self.onMoveToFolder = onMoveToFolder
        self.onDelete = onDelete
        self.onRename = onRename
        self.onAddToStudy = onAddToStudy
        self.onExportMarginPkg = onExportMarginPkg
        self.onImportHighlights = onImportHighlights
    }

    @State private var loadedThumbnail: NSImage? = nil

    private var docType: String {
        if !document.documentType.isEmpty {
            return document.documentType
        }
        return MediaDocumentHelper.documentType(for: URL(fileURLWithPath: document.filePath))
    }

    public var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            // Main clickable book cover + title button
            Button {
                if isSelectionMode {
                    onToggleSelect?()
                } else {
                    onOpen()
                }
            } label: {
                VStack(alignment: .leading, spacing: 6) {
                    let image = loadedThumbnail ?? coverThumbnailCache.object(forKey: document.filePath as NSString)
                    ShelfDocumentCover(title: document.title, format: DocumentFormatStyle(docType),
                                       cardCount: cardCount, thumbnail: image.map { Image(nsImage: $0) },
                                       progress: ReadingProgress(document))
                        .shelfSelection(enabled: isSelectionMode, selected: isSelected, cornerRadius: 4)
                    ShelfTitle(title: document.title)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)

            ShelfFooter(active: isShowingActions, label: "More actions for " + document.title,
                        action: onShowActions, selecting: isSelectionMode,
                        cloudID: .book(document), cloudTitle: document.title) { Spacer() }
        }
        .frame(width: ShelfLayout.coverWidth)
        .contextMenu {
            if !isSelectionMode {
                Button("Open") { onOpen() }
                Divider()
                if let onImportHighlights {
                    Button("Import PDF Highlights…") { onImportHighlights() }
                    Divider()
                }
                if let onExportMarginPkg {
                    Button("Export to MarginNote Package (.marginpkg)…") { onExportMarginPkg() }
                    Divider()
                }
                Button("Rename…") { onRename?() }
                if let onAddToStudy {
                    Button("Add to Study…") { onAddToStudy() }
                }
                Button("Show in Finder") {
                    NSWorkspace.shared.selectFile(document.filePath, inFileViewerRootedAtPath: "")
                }
                Divider()
                Menu("Move to…") {
                    if document.folderId != nil {
                        Button("All Documents (Root)") {
                            onMoveToFolder?(nil)
                        }
                        Divider()
                    }
                    ForEach(folders) { f in
                        Button {
                            onMoveToFolder?(f.id)
                        } label: {
                            HStack {
                                if document.folderId == f.id {
                                    Image(systemName: "checkmark")
                                }
                                Text(f.name)
                            }
                        }
                        .disabled(document.folderId == f.id)
                    }
                }
                Divider()
                if let onDelete {
                    Button("Delete", role: .destructive) {
                        onDelete()
                    }
                }
            }
        }
        .onAppear {
            loadThumbnailAsync()
        }
        .onChange(of: document.filePath) { _, _ in
            loadThumbnailAsync()
        }
    }

    private func loadThumbnailAsync() {
        let path = document.filePath
        let type = docType
        guard !path.isEmpty else { return }
        if let cached = coverThumbnailCache.object(forKey: path as NSString) {
            loadedThumbnail = cached
            return
        }
        DispatchQueue.global(qos: .utility).async {
            let img = Self.generateCoverThumbnail(path: path, docType: type)
            if let img {
                DispatchQueue.main.async {
                    self.loadedThumbnail = img
                }
            }
        }
    }

    private nonisolated static func generateCoverThumbnail(path: String, docType: String) -> NSImage? {
        let key = path as NSString
        if let cached = coverThumbnailCache.object(forKey: key) {
            return cached
        }
        if let saved = DocumentCoverStore.load(path: path, variant: "shelf-v1") {
            coverThumbnailCache.setObject(saved, forKey: key)
            return saved
        }
        guard FileManager.default.fileExists(atPath: path) else { return nil }
        let url = URL(fileURLWithPath: path)
        if docType == "video" {
            if let img = MediaDocumentHelper.generatePosterFrame(url: url) {
                DocumentCoverStore.save(img, path: path, variant: "shelf-v1")
                coverThumbnailCache.setObject(img, forKey: key)
                return img
            }
        } else if docType != "audio" {
            // For EPUB, extract native high-resolution cover image directly if available
            if url.pathExtension.lowercased() == "epub" {
                if let coverImg = MediaDocumentHelper.extractEPUBCoverImage(url: url) {
                    DocumentCoverStore.save(coverImg, path: path, variant: "shelf-v1")
                    coverThumbnailCache.setObject(coverImg, forKey: key)
                    return coverImg
                }
            }

            let pdfURL: URL?
            if url.pathExtension.lowercased() == "pdf" {
                pdfURL = url
            } else if MediaDocumentHelper.isEBook(url: url) {
                pdfURL = EBookConverter.existingConvertedPDFURL(for: url)
            } else {
                pdfURL = nil
            }
            if let validPDFURL = pdfURL,
               let pdfDoc = PDFDocument(url: validPDFURL),
               let page = pdfDoc.page(at: 0) {
                let thumbSize = NSSize(width: 148, height: 180)
                let cropBox = page.bounds(for: .cropBox)
                let box: PDFDisplayBox = (cropBox.width > 0 && cropBox.height > 0) ? .cropBox : .mediaBox
                let img = page.thumbnail(of: thumbSize, for: box)
                DocumentCoverStore.save(img, path: path, variant: "shelf-v1")
                coverThumbnailCache.setObject(img, forKey: key)
                return img
            }
        }
        return nil
    }
}

