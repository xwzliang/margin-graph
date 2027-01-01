import SwiftUI
import AppKit
import UniformTypeIdentifiers
import PDFKit
import SQLite3
import CryptoKit
import MarginGraphCore

typealias Document = MarginGraphCore.Document

public enum WorkspaceViewMode: String, CaseIterable, Identifiable {
    case readerOnly = "1-View"
    case splitView = "2-View"
    case threeView = "3-View"
    case mindMapOnly = "MindMap"

    init(_ mode: NotebookViewMode) {
        self = switch mode {
        case .document: .readerOnly
        case .split: .splitView
        case .three: .threeView
        case .map: .mindMapOnly
        }
    }

    var notebookMode: NotebookViewMode {
        switch self {
        case .readerOnly: .document
        case .splitView: .split
        case .threeView: .three
        case .mindMapOnly: .map
        }
    }

    public var id: String { rawValue }
}

@MainActor
final class AppModel: ObservableObject {
    @Published var selectedMainTab: MainNavigationTab = .document {
        didSet { if oldValue != selectedMainTab { cancelOpening() } }
    }
    private var openingID = UUID()
    private var opening: Task<PreparedReader, Error>?
    private var reviewOpening: Task<[NoteCard], Error>?
    private func cancelOpening() {
        openingID = UUID()
        opening?.cancel()
        opening = nil
        reviewOpening?.cancel()
        reviewOpening = nil
    }
    let referenceWorkspace = ReferenceWorkspace()
    @Published var isExportingOrg = false
    @Published private(set) var pdfUpdateStatus: String?
    @Published var isInStudyWorkspace: Bool = false
    @Published var workspaceMode: WorkspaceViewMode = .splitView
    var isOutlineVisible: Bool { workspaceMode == .threeView }

    func selectWorkspaceMode(_ mode: WorkspaceViewMode) {
        workspaceMode = mode
        if isInStudyWorkspace { mode.notebookMode.remember() }
    }

    func toggleOutline() {
        selectWorkspaceMode(isOutlineVisible ? .splitView : .threeView)
    }

    private func presentWorkspace() {
        let preferred = NotebookViewMode.lastSelection() ?? .split
        // A notebook without an attachment still needs the map and Attach action.
        workspaceMode = preferred == .document && activeDocument == nil ? .splitView : WorkspaceViewMode(preferred)
        if let book = activeDocument {
            readingHistory.select(book, page: documentCurrentPage[book.md5] ?? book.lastPageIndex,
                                  offset: documentPageOffsets[book.md5] ?? book.lastPageOffsetY, replay: true)
        }
        isInStudyWorkspace = true
    }

    @Published var isShelfSearchPresented: Bool = false
    @Published var shelfSearchQuery: String = ""

    // MindMap Search State
    @Published var isMindMapSearchPresented: Bool = false
    @Published var mindMapSearchQuery: String = "" {
        didSet {
            guard mindMapSearchQuery != oldValue else { return }
            scheduleMindMapSearchJump()
        }
    }
    @Published var mindMapSearchScope: MindMapSearchScope = .all {
        didSet {
            guard mindMapSearchScope != oldValue else { return }
            scheduleMindMapSearchJump()
        }
    }
    @Published var currentMindMapMatchIndex: Int = 0
    private var mindMapSearchDebounceTask: Task<Void, Never>? = nil

    var matchingMindMapCards: [NoteCard] {
        let q = mindMapSearchQuery.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !q.isEmpty else { return [] }
        return displayedMapCards.filter { MindMapSearchMatcher.matches(card: $0, query: q, scope: mindMapSearchScope) }
    }

    private func scheduleMindMapSearchJump() {
        mindMapSearchDebounceTask?.cancel()
        currentMindMapMatchIndex = 0
        let q = mindMapSearchQuery.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !q.isEmpty else { return }
        mindMapSearchDebounceTask = Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: 200_000_000)
            guard !Task.isCancelled, let self = self else { return }
            self.jumpToCurrentMindMapMatch()
        }
    }

    func nextMindMapSearchResult() {
        let matches = matchingMindMapCards
        guard !matches.isEmpty else { return }
        currentMindMapMatchIndex = (currentMindMapMatchIndex + 1) % matches.count
        jumpToCurrentMindMapMatch()
    }

    func previousMindMapSearchResult() {
        let matches = matchingMindMapCards
        guard !matches.isEmpty else { return }
        currentMindMapMatchIndex = (currentMindMapMatchIndex - 1 + matches.count) % matches.count
        jumpToCurrentMindMapMatch()
    }

    func jumpToCurrentMindMapMatch() {
        let matches = matchingMindMapCards
        guard !matches.isEmpty else { return }
        if currentMindMapMatchIndex < 0 || currentMindMapMatchIndex >= matches.count {
            currentMindMapMatchIndex = 0
        }
        let target = matches[currentMindMapMatchIndex]
        select(card: target)
        cardIDToCenter = target.id
    }

    func toggleMindMapSearch() {
        if isMindMapSearchPresented {
            closeMindMapSearch()
        } else {
            isMindMapSearchPresented = true
            if !mindMapSearchQuery.isEmpty { jumpToCurrentMindMapMatch() }
        }
    }

    func closeMindMapSearch() {
        mindMapSearchDebounceTask?.cancel()
        isMindMapSearchPresented = false
        mindMapSearchQuery = ""
        currentMindMapMatchIndex = 0
    }

    @Published var topics: [Topic] = []
    @Published var documents: [Document] = []
    @Published var documentFolders: [DocumentFolder] = []
    @Published var documentCardCounts: [UUID: Int] = [:]
    lazy var readingHistory = PDFReaderHistory { [weak self] md5, page, offset in
        guard let self, let book = studyDocuments.first(where: { $0.md5 == md5 }) else { return false }
        switchToDocument(book, restoring: (page, offset))
        return activeDocument?.md5 == md5
    }

    @Published var selectedTopicID: UUID? {
        didSet { if selectedTopicID != oldValue { readingHistory.reset() } }
    }
    @Published var studyDocuments: [Document] = []
    private let bookReader = EBookReader()
    private var editionTask: Task<Void, Never>?
    @Published var activeDocument: Document? {
        didSet {
            if oldValue?.id != activeDocument?.id || oldValue?.filePath != activeDocument?.filePath {
                editionTask?.cancel()
                editionTask = nil
            }
        }
    }
    private let epub = EPUBPassages()
    @Published var manager: PDFDocumentManager? {
        didSet {
            // A pending click may arrive before initial conversion finishes.
            if oldValue != nil && manager !== oldValue { epub.reset() }
        }
    }
    @Published var documentCards: [NoteCard] = []
    @Published var mindMapCards: [NoteCard] = []
    private var bookOnly = false
    var displayedMapCards: [NoteCard] {
        guard bookOnly, let book = activeDocument else { return mindMapCards }
        return NoteCard.forBook(book.md5, in: mindMapCards)
    }
    @Published var links: [CardLink] = []
    @Published var selectedCardID: UUID? {
        didSet { if selectedCardID != selectedPDFCard?.id { selectedPDFCard = nil } }
    }
    private var selectedPDFCard: NoteCard?
    @Published var cardIDToCenter: UUID? = nil
    @Published var activeToolbarOwner: ToolbarOwner = .none
    @Published var jumpTarget: PDFJumpTarget?
    @Published var dueFlashcards: [NoteCard] = []
    @Published var cardCounts: [UUID: Int] = [:]
    @Published var reviewDecks: [ReviewDeckItem] = []
    @Published var customDecks: [CardDeck] = []
    @Published var deckCardCounts: [UUID: Int] = [:]
    @Published var dueDeckCounts: [UUID: Int] = [:]
    @Published var cardForAddToDeck: NoteCard? = nil
    var activeReviewDeckID: UUID?
    @Published var activeReviewCards: [NoteCard] = []
    @Published var activeReviewDocuments: [Document] = []
    @Published var isReviewPresented = false
    @Published var linkedMindMapCard: NoteCard? = nil
    @Published var editingCard: NoteCard? = nil {
        didSet {
            if editingCard != nil {
                activeToolbarOwner = .none
            } else if oldValue != nil {
                // Deselect after closing Edit Card (saved or canceled) to
                // match iOS and avoid lingering highlight handles.
                deselect()
            }
        }
    }
    @Published var freeNoteDraft: NoteCard? = nil
    @Published var editingCardTitleID: UUID? = nil
    @Published var documentBookmarks: Set<Int> = []
    @Published var isManagingDocuments = false
    @Published var studyDocumentSheetMode: StudyDocumentSheetMode = .manage
    @Published var handledHighlightImportMD5s: Set<String> = []
    var documentCurrentPage: [String: Int] = [:]
    var documentPageOffsets: [String: Double] = [:]
    var documentMindPan: [String: CGPoint] = [:]
    var documentMindZoom: [String: CGFloat] = [:]
    var topicMindPan: [UUID: CGPoint] = [:]
    var topicMindZoom: [UUID: CGFloat] = [:]

    private let positionWriter = DispatchQueue(label: "MarginGraph.readingPositions", qos: .utility)
    private var positionSaveWorkItem: DispatchWorkItem? = nil
    private var pendingDocPositions: [String: (page: Int, offset: Double)] = [:]
    private var pendingDocMindMaps: [String: (pan: CGPoint, zoom: CGFloat)] = [:]
    private var pendingTopicMindMaps: [UUID: (pan: CGPoint, zoom: CGFloat)] = [:]

    var currentMindPan: CGPoint? {
        if let md5 = activeDocument?.md5, let pan = documentMindPan[md5] {
            return pan
        }
        if let topicID = selectedTopicID, let pan = topicMindPan[topicID] {
            return pan
        }
        return nil
    }

    var currentMindZoom: CGFloat? {
        if let md5 = activeDocument?.md5, let zoom = documentMindZoom[md5] {
            return zoom
        }
        if let topicID = selectedTopicID, let zoom = topicMindZoom[topicID] {
            return zoom
        }
        return nil
    }

    func updatePDFPosition(md5: String, pageIndex: Int, pageOffsetY: Double) {
        guard documentCurrentPage[md5] != pageIndex || documentPageOffsets[md5] != pageOffsetY else { return }
        documentCurrentPage[md5] = pageIndex
        documentPageOffsets[md5] = pageOffsetY
        pendingDocPositions[md5] = (pageIndex, pageOffsetY)
        schedulePositionSave()
    }

    func updateMindMapPosition(pan: CGPoint, zoom: CGFloat) {
        var changed = false
        if let md5 = activeDocument?.md5, documentMindPan[md5] != pan || documentMindZoom[md5] != zoom {
            changed = true
            documentMindPan[md5] = pan
            documentMindZoom[md5] = zoom
            pendingDocMindMaps[md5] = (pan, zoom)
        }
        if let topicID = selectedTopicID, topicMindPan[topicID] != pan || topicMindZoom[topicID] != zoom {
            changed = true
            topicMindPan[topicID] = pan
            topicMindZoom[topicID] = zoom
            pendingTopicMindMaps[topicID] = (pan, zoom)
        }
        if changed { schedulePositionSave() }
    }

    private func schedulePositionSave(after delay: TimeInterval = 0.4) {
        positionSaveWorkItem?.cancel()
        let item = DispatchWorkItem { [weak self] in
            self?.flushPendingPositions()
        }
        positionSaveWorkItem = item
        DispatchQueue.main.asyncAfter(deadline: .now() + delay, execute: item)
    }

    func flushPendingPositions() {
        positionSaveWorkItem?.cancel()
        positionSaveWorkItem = nil

        guard !pendingDocPositions.isEmpty || !pendingDocMindMaps.isEmpty || !pendingTopicMindMaps.isEmpty else { return }
        let positions = pendingDocPositions, maps = pendingDocMindMaps, notebooks = pendingTopicMindMaps
        pendingDocPositions.removeAll()
        pendingDocMindMaps.removeAll()
        pendingTopicMindMaps.removeAll()
        for (md5, pos) in positions {
            // Only republish a shelf or tab when its displayed progress changed.
            if let i = documents.firstIndex(where: { $0.md5 == md5 }), documents[i].lastPageIndex != pos.page {
                documents[i].lastPageIndex = pos.page
            }
            if let i = studyDocuments.firstIndex(where: { $0.md5 == md5 }), studyDocuments[i].lastPageIndex != pos.page {
                studyDocuments[i].lastPageIndex = pos.page
            }
        }
        // Preserve write order across tab changes and retain the original library.
        positionWriter.async { [weak self, database] in
            do {
                let saved = try database.readerTransaction(allowSnapshot: true) {
                    for (md5, pos) in positions {
                        try database.updateDocumentPosition(md5: md5, pageIndex: pos.page, pageOffsetY: pos.offset)
                    }
                    for (md5, mm) in maps {
                        try database.updateDocumentMindMapPosition(md5: md5, panX: mm.pan.x, panY: mm.pan.y, zoomScale: mm.zoom)
                    }
                    for (id, mm) in notebooks {
                        try database.updateTopicMindMapPosition(id: id, panX: mm.pan.x, panY: mm.pan.y, zoomScale: mm.zoom)
                    }
                    return true
                } snapshot: { _ in false }
                if !saved {
                    // Retry only the latest viewport for each book. A newer save
                    // can already be enqueued while this batch waits on SQLite.
                    Task { @MainActor [weak self] in
                        guard let self, self.database === database else { return }
                        for (key, value) in positions where self.documentCurrentPage[key] == value.page
                            && self.documentPageOffsets[key] == value.offset {
                            self.pendingDocPositions[key] = value
                        }
                        for (key, value) in maps where self.documentMindPan[key] == value.pan
                            && self.documentMindZoom[key] == value.zoom {
                            self.pendingDocMindMaps[key] = value
                        }
                        for (key, value) in notebooks where self.topicMindPan[key] == value.pan
                            && self.topicMindZoom[key] == value.zoom {
                            self.pendingTopicMindMaps[key] = value
                        }
                        self.schedulePositionSave(after: 2)
                    }
                }
            } catch {
                Task { @MainActor [weak self] in
                    if self?.database === database { self?.databaseErrorMessage = error.localizedDescription }
                }
            }
        }
    }

    @Published var capturingThought = false
    private var pendingZettel: URL?
    private var notesStore: ZettelWorkspaceStore?
    var zettel: ZettelWorkspaceStore {
        if let notesStore, notesStore.database === database { return notesStore }
        let store = ZettelWorkspaceStore(database: database, media: mediaStorage)
        store.onOpenReference = { [weak self] key in
            guard let self else { return }
            shelfSearchQuery = ""
            selectedMainTab = .reference
            referenceWorkspace.execute { [referenceWorkspace] in try await referenceWorkspace.openCitation(key) }
        }
        store.onCardDeleted = { [weak self, weak database] card in
            guard let self, self.database === database, selectedTopicID == card.topicId else { return }
            if selectedCardID == card.id { selectedCardID = nil; activeToolbarOwner = .none }
            reloadStudySet()
        }
        store.onCardUpdated = { [weak self, weak database] card in
            guard let self, self.database === database, selectedTopicID == card.topicId else { return }
            guard let index = mindMapCards.firstIndex(where: { $0.id == card.id }) else {
                reloadStudySet()
                return
            }
            mindMapCards[index] = card
            if let index = documentCards.firstIndex(where: { $0.id == card.id }) { documentCards[index] = card }
            if let index = dueFlashcards.firstIndex(where: { $0.id == card.id }) { dueFlashcards[index] = card }
        }
        notesStore = store
        return store
    }
    var zettelNavigation: ZettelNavigation {
        ZettelNavigation(database: database) { [weak self, weak database] destination in
            guard let self, self.database === database else { return }
            if isInStudyWorkspace { exitStudyWorkspace() }
            selectedMainTab = .notes
            zettel.show(destination)
        }
    }

    let orgMirror = ZettelOrgMirrorController()
    var database: Database {
        didSet {
            cancelOpening()
            notesStore = nil
            orgMirror.connect(database)
        }
    }
    var mediaStorage: MediaStorage
    let undoManager = UndoManager()

    @Published var activeDatabaseName: String = "Default Library"
    @Published var activeDatabaseURL: URL? = nil
    private var externalLibraryDirectory: URL?
    @Published var isExternalDatabase: Bool = false
    @Published var isOpeningDatabase: Bool = false
    @Published private(set) var isProbingDatabase: Bool = false
    @Published private(set) var openingLibraryPath: String? = nil
    var isLoadingLibrary: Bool { isOpeningDatabase || isProbingDatabase }
    @Published private(set) var isImportingMarginNote = false
    @Published var isExportingDocument: Bool = false
    @Published var databaseOpeningStatus: String = ""
    @Published var databaseErrorMessage: String? = nil
    @Published var recentDatabasePaths: [String] = []
    @Published var isShowingManageLibraries: Bool = false

    var canUndo: Bool { undoManager.canUndo }
    var canRedo: Bool { undoManager.canRedo }

    func undo() {
        guard undoManager.canUndo else { return }
        undoManager.undo()
        objectWillChange.send()
    }

    func redo() {
        guard undoManager.canRedo else { return }
        undoManager.redo()
        objectWillChange.send()
    }

    init() {
        #if DEBUG
        let started = ContinuousClock.now
        defer {
            if UserDefaults.standard.bool(forKey: "TraceStartup") {
                NSLog("AppModel.init elapsed %@", String(describing: started.duration(to: .now)))
            }
        }
        #endif
        database = try! Database()
        mediaStorage = try! MediaStorage()
        orgMirror.connect(database)
        recentDatabasePaths = UserDefaults.standard.stringArray(forKey: "MarginGraph.RecentDatabases") ?? []
        // Launch should load catalog metadata, not probe every stored file path.
        // Inaccessible files are not missing files; sync can also delete them.

        if let backupArgIndex = CommandLine.arguments.firstIndex(of: "--open-backup"),
           backupArgIndex + 1 < CommandLine.arguments.count {
            let backupPath = CommandLine.arguments[backupArgIndex + 1]
            isOpeningDatabase = true
            databaseOpeningStatus = "Loading library..."
            Task { @MainActor in
                await self.openMarginNoteBackup(at: URL(fileURLWithPath: backupPath), alreadyOpening: true)
            }
        } else if let importDocIndex = CommandLine.arguments.firstIndex(of: "--import-document"),
                  importDocIndex + 1 < CommandLine.arguments.count {
            reloadLibrary()
            let docPath = CommandLine.arguments[importDocIndex + 1]
            Task { @MainActor in
                await self.openOrImportFile(url: URL(fileURLWithPath: docPath), attachToTopic: false)
            }
        } else if let defaultLib = LibraryManager.shared.defaultLibrary, !defaultLib.isBuiltIn {
            isOpeningDatabase = true
            databaseOpeningStatus = "Loading library..."
            Task { @MainActor in
                await self.openMarginNoteBackup(at: URL(fileURLWithPath: defaultLib.path), startupLibrary: defaultLib, alreadyOpening: true)
            }
        } else {
            reloadLibrary()
        }

        let center = NotificationCenter.default
        let undoNotifications: [Notification.Name] = [
            .NSUndoManagerDidCloseUndoGroup,
            .NSUndoManagerDidUndoChange,
            .NSUndoManagerDidRedoChange
        ]
        for name in undoNotifications {
            center.addObserver(forName: name, object: undoManager, queue: .main) { [weak self] _ in
                self?.objectWillChange.send()
            }
        }
        center.addObserver(forName: NSApplication.willTerminateNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.flushPendingPositions()
                self?.positionWriter.sync {}
                self?.notesStore?.flushFleeting()
            }
        }
    }

    var selectedTopic: Topic? {
        topics.first(where: { $0.id == selectedTopicID })
    }

    var activePDFCards: [NoteCard] {
        guard activeDocument?.documentType == "epub", let pdf = manager?.document else { return matchingPDFCards }
        return matchingPDFCards.compactMap { epub.located($0, in: pdf) }
    }

    private var matchingPDFCards: [NoteCard] {
        if selectedTopicID != nil {
            // When inside a notebook / study workspace, cards shown on documents MUST strictly
            // belong to the active topic. Notes from other notebooks are isolated.
            guard let book = activeDocument else { return mindMapCards }
            return NoteCard.forBook(book.md5, in: mindMapCards)
        }
        var cardMap = [UUID: NoteCard]()
        for card in mindMapCards {
            cardMap[card.id] = card
        }
        for card in documentCards {
            cardMap[card.id] = card
        }
        // Selection can arrive by deep link before the document list does.
        // Use the resolved snapshot instead of reading SQLite on every redraw.
        if let card = selectedPDFCard, cardMap[card.id] == nil { cardMap[card.id] = card }
        return Array(cardMap.values)
    }

    func autoImportLiveMarginNoteIfEmpty() {
        let existingTopics = (try? database.allTopics()) ?? []
        let totalCards = (try? database.totalCardCount()) ?? 0
        let needsImport = existingTopics.isEmpty || totalCards == 0
        guard needsImport else { return }

        let liveCandidates = [
            FileManager.default.homeDirectoryForCurrentUser
                .appendingPathComponent("Library/Containers/QReader.MarginStudyMac/Data/Library/Application Support/QReader.MarginNoteMac/MarginNotes.sqlite"),
            FileManager.default.homeDirectoryForCurrentUser
                .appendingPathComponent("Library/Application Support/QReader.MarginStudyMac/MarginNotes.sqlite")
        ]

        for url in liveCandidates where FileManager.default.fileExists(atPath: url.path) {
            if let result = try? MarginNoteImporter(url: url).importInto(database) {
                print("Auto-imported live MarginNote 3 database: \(result.topics.count) topics, \(result.documents.count) docs, \(result.cards.count) cards")
                break
            }
        }
    }

    private struct LibraryCatalog: Sendable {
        let topics: [Topic]
        let documents: [Document]
        let folders: [DocumentFolder]
        let decks: [CardDeck]
        let deckCounts: [UUID: Int]
        let dueDeckCounts: [UUID: Int]
        let topicCounts: [UUID: Int]
        let dueTopicCounts: [UUID: Int]
        let deckReviews: [UUID: Date]
        let documentCounts: [String: Int]

        init(database: Database) {
            topics = (try? database.allTopics()) ?? []
            documents = (try? database.allDocuments()) ?? []
            folders = (try? database.allFolders()) ?? []
            decks = (try? database.allDecks()) ?? []
            deckCounts = (try? database.deckCardCounts()) ?? [:]
            dueDeckCounts = (try? database.dueDeckCardCounts()) ?? [:]
            let counts = try? database.cardCountsAndDueCountsByTopic()
            let hidden = documents.contains { $0.documentType == "epub" } ? try? database.epubShelfExclusions() : nil
            topicCounts = (counts?.total ?? [:]).subtractingHiddenHeadings(hidden?.topics ?? [:])
            dueTopicCounts = (counts?.due ?? [:]).subtractingHiddenHeadings(hidden?.due ?? [:])
            deckReviews = (try? database.allDeckReviews()) ?? [:]
            documentCounts = ((try? database.cardCountsByDocument()) ?? [:]).subtractingHiddenHeadings(hidden?.books ?? [:])
        }
    }

    func reloadLibrary() {
        updateLibrary(from: LibraryCatalog(database: database))
    }

    private var pendingLibraryReloadTask: Task<Void, Never>?
    private var pendingDocumentWrites = 0
    private var needsActiveDocumentSyncAfterManage = false

    func reloadLibraryInBackground() {
        let db = self.database
        Task.detached(priority: .utility) { [weak self] in
            let catalog = LibraryCatalog(database: db)
            await MainActor.run { [weak self] in
                guard let self, self.database === db, self.pendingDocumentWrites == 0 else { return }
                self.updateLibrary(from: catalog)
            }
        }
    }

    private func scheduleLibraryReloadInBackground(delayNanoseconds: UInt64 = 350_000_000) {
        pendingLibraryReloadTask?.cancel()
        let db = self.database
        pendingLibraryReloadTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: delayNanoseconds)
            guard !Task.isCancelled, let self, self.database === db else { return }
            let writeTask = self.pendingCardWrite
            await writeTask?.value
            guard !Task.isCancelled, self.database === db, self.pendingDocumentWrites == 0 else { return }
            let catalog = await Task.detached(priority: .utility) {
                LibraryCatalog(database: db)
            }.value
            guard !Task.isCancelled, self.database === db, self.pendingDocumentWrites == 0 else { return }
            self.updateLibrary(from: catalog)
        }
    }

    private func updateLibrary(from catalog: LibraryCatalog) {
        reviewRevision += 1
        topics = catalog.topics
        documents = catalog.documents
        documentFolders = catalog.folders
        customDecks = catalog.decks
        deckCardCounts = catalog.deckCounts
        dueDeckCounts = catalog.dueDeckCounts
        let counts = catalog.topicCounts
        let dueCounts = catalog.dueTopicCounts
        let deckReviews = catalog.deckReviews
        let rawDocCounts = catalog.documentCounts
        var docCounts: [UUID: Int] = [:]
        for doc in documents {
            if let direct = rawDocCounts[doc.md5] {
                docCounts[doc.id] = direct
            } else {
                var found = 0
                for (k, v) in rawDocCounts {
                    if k.hasPrefix(doc.md5) || doc.md5.hasPrefix(k) {
                        found += v
                    }
                }
                docCounts[doc.id] = found
            }
        }
        documentCardCounts = docCounts

        cardCounts = counts
        reviewDecks = ReviewDeckItem.shelf(
            decks: customDecks, notebooks: topics, lastReviewed: deckReviews,
            deckCounts: { (catalog.deckCounts[$0, default: 0], catalog.dueDeckCounts[$0, default: 0]) },
            notebookCounts: { (counts[$0, default: 0], dueCounts[$0, default: 0]) })

        for doc in documents {
            if documentCurrentPage[doc.md5] == nil {
                documentCurrentPage[doc.md5] = doc.lastPageIndex
            }
            if documentPageOffsets[doc.md5] == nil {
                documentPageOffsets[doc.md5] = doc.lastPageOffsetY
            }
            if documentMindPan[doc.md5] == nil, let px = doc.mindPanX, let py = doc.mindPanY {
                documentMindPan[doc.md5] = CGPoint(x: px, y: py)
            }
            if documentMindZoom[doc.md5] == nil, let z = doc.mindZoomScale {
                documentMindZoom[doc.md5] = CGFloat(z)
            }
        }

        for topic in topics {
            if topicMindPan[topic.id] == nil, let px = topic.mindPanX, let py = topic.mindPanY {
                topicMindPan[topic.id] = CGPoint(x: px, y: py)
            }
            if topicMindZoom[topic.id] == nil, let z = topic.mindZoomScale {
                topicMindZoom[topic.id] = CGFloat(z)
            }
        }

        if isInStudyWorkspace {
            if selectedTopicID == nil || !topics.contains(where: { $0.id == selectedTopicID }) {
                selectedTopicID = topics.first?.id
            }
        }
    }

    func selectTopic(_ topic: Topic) {
        cancelOpening()
        bookOnly = false
        selectedTopicID = topic.id
        selectedCardID = nil
        activeToolbarOwner = .none
        jumpTarget = nil
        closeMindMapSearch()
        reloadStudySet()
    }

    func enterStudyWorkspace(topic: Topic) {
        openFromShelf(topic: topic)
    }

    private func openFromShelf(topic: Topic? = nil, document: Document? = nil) {
        Task {
            do { try await openReader(topic: topic, document: document, focusBook: topic == nil) }
            catch is CancellationError {}
            catch { databaseErrorMessage = error.localizedDescription }
        }
    }

    private struct PreparedReader: Sendable {
        var topic: Topic
        var data: StudySetData
        var book: Document?
        var pdf: PDFDocumentManager?
        var needsEdition: Bool
        var bookmarks: Set<Int>
        var deferredVisitWrite: Bool = false
    }

    // Do not visit every tab, reload the shelf, or open the saved tab first
    // when Reference already identified a specific document.
    func openReader(topic requested: Topic?, document requestedBook: Document?, focusBook: Bool,
                    reference: ReferenceStudyCitation? = nil, pinned: Bool = false, requirePDF: Bool = false) async throws {
        cancelOpening()
        let token = openingID
        flushPendingPositions()
        let worker = Task.detached(priority: .userInitiated) { [database, topics, documents] in
            try Task.checkCancellation()
            var topic: Topic
            if let requested {
                guard let current = try database.getTopic(id: requested.id) else { throw ReferenceStudyError.cannotOpenNotebook }
                topic = current
            } else if let book = requestedBook {
                let liveTopics = (try? database.allTopics()) ?? topics
                topic = try database.preferredTopic(for: book, topics: liveTopics)
                    ?? Topic(title: book.title, bookMD5List: [book.md5])
            } else { throw ReferenceStudyError.cannotOpenNotebook }
            var tabs = try database.documentsForTopic(topic, catalog: documents)
            var book = requestedBook ?? tabs.first { $0.md5 == topic.lastDocumentMD5 } ?? tabs.first
            let now = Date()
            // Never fall back for a new notebook, attachment or explicit link.
            let existing = topics.contains { $0.id == topic.id }
            let attached = requestedBook.map { source in
                !topic.bookMD5List.contains(source.md5) ? false : (!topic.bookMD5List.isEmpty && tabs.contains { $0.id == source.id })
            } ?? true
            let canFastRead = existing && attached && reference == nil

            // Load PDF (from local SSD cache when on NAS) concurrently with SQLite reads.
            let sourceBook = book
            async let pdfTask: (PDFDocumentManager?, Bool) = {
                guard let source = sourceBook else { return (nil, false) }
                let url = URL(fileURLWithPath: source.filePath, isDirectory: false)
                let type = source.documentType.isEmpty ? MediaDocumentHelper.documentType(for: url) : source.documentType
                if type == "pdf" && !MediaDocumentHelper.isEBook(url: url) {
                    return (Self.loadPDFManager(for: source), false)
                }
                return (nil, type != "video" && type != "audio")
            }()

            if canFastRead {
                // Fast read-only open path: zero BEGIN IMMEDIATE / SMB fsync before displaying the document.
                let originalTabs = tabs
                let readTopicID = topic.id
                let readBookMD5 = book?.md5
                let (savedTopic, cards, links, due, marks) = try database.fastRead { reader in
                    guard let saved = try reader.getTopic(id: readTopicID) else {
                        throw ReferenceStudyError.cannotOpenNotebook
                    }
                    let cards = try reader.cardsForTopic(id: saved.id)
                    let links = try reader.linksForTopic(id: saved.id)
                    let due = try reader.dueCardIDsForTopic(id: saved.id)
                    let marks = try readBookMD5.map { try reader.getBookmarks(for: $0) } ?? []
                    return (saved, cards, links, due, marks)
                }
                let (pdf, needsEdition) = await pdfTask
                if pdf == nil && requirePDF && !needsEdition { throw ReferenceStudyError.cannotOpenPDF }
                try Task.checkCancellation()
                var updatedTopic = savedTopic
                var updatedBook = book
                var updatedTabs = originalTabs
                if let source = updatedBook {
                    if let count = pdf?.pageCount, count > 0, count != source.totalPages {
                        updatedBook?.totalPages = count
                    }
                    updatedTopic.lastDocumentMD5 = source.md5
                    updatedBook?.lastVisited = now
                    if let i = updatedTabs.firstIndex(where: { $0.id == source.id }), let updatedBook {
                        updatedTabs[i] = updatedBook
                    }
                }
                updatedTopic.updatedAt = now
                let data = StudySetData(documents: updatedTabs, cards: cards, links: links, dueCardIDs: due)
                return PreparedReader(topic: updatedTopic, data: data, book: updatedBook, pdf: pdf,
                                      needsEdition: needsEdition, bookmarks: marks, deferredVisitWrite: true)
            }

            let (pdf, needsEdition) = await pdfTask
            if pdf == nil && requirePDF && !needsEdition { throw ReferenceStudyError.cannotOpenPDF }
            try Task.checkCancellation()
            let canRead = existing && attached && !(pinned && reference != nil)
            let originalBook = book, originalTabs = tabs
            let result = try database.readerTransaction(allowSnapshot: canRead) {
                try Task.checkCancellation()
                if requested == nil && !topics.contains(where: { $0.id == topic.id }) {
                    try database.insertTopic(topic)
                } else if try database.getTopic(id: topic.id) == nil {
                    throw ReferenceStudyError.cannotOpenNotebook
                }
                if let source = requestedBook {
                    if !topic.bookMD5List.contains(source.md5) && (topic.bookMD5List.isEmpty || !tabs.contains(where: { $0.id == source.id })) {
                        try database.addDocument(to: topic.id, md5: source.md5)
                        topic.bookMD5List.append(source.md5)
                    }
                    if !tabs.contains(where: { $0.id == source.id }) { tabs.append(source) }
                }
                let graph = try database.restoreMarginNoteHierarchy(in: topic.id)
                let due = try database.dueCardIDsForTopic(id: topic.id)
                var bookmarks = Set<Int>()
                if let source = book {
                    if let count = pdf?.pageCount, count > 0, count != source.totalPages {
                        try database.updateDocumentPages(id: source.id, pages: count)
                        book?.totalPages = count
                    }
                    bookmarks = try database.getBookmarks(for: source.md5)
                    try Self.saveDocumentVisit(source, topicID: topic.id, at: now, in: database)
                    topic.lastDocumentMD5 = source.md5
                    book?.lastVisited = now
                    if let i = tabs.firstIndex(where: { $0.id == source.id }), let book { tabs[i] = book }
                } else {
                    try database.updateTopicUpdatedAt(id: topic.id, date: now)
                }
                topic.updatedAt = now
                if let reference {
                    try database.saveReferenceStudyLink(.init(topicID: topic.id, bookMD5: book?.md5),
                        bibliography: reference.bibliography, key: reference.key, pinned: pinned)
                }
                try Task.checkCancellation()
                let data = StudySetData(documents: tabs, cards: graph.cards, links: graph.links, dueCardIDs: due)
                return PreparedReader(topic: topic, data: data, book: book, pdf: pdf, needsEdition: needsEdition, bookmarks: bookmarks)
            } snapshot: { reader in
                guard let saved = try reader.getTopic(id: topic.id),
                      saved.bookMD5List == topic.bookMD5List else { throw ReferenceStudyError.cannotOpenNotebook }
                let data = try StudySetData(documents: originalTabs, cards: reader.cardsForTopic(id: saved.id),
                                            links: reader.linksForTopic(id: saved.id),
                                            dueCardIDs: reader.dueCardIDsForTopic(id: saved.id))
                let marks = try originalBook.map { try reader.getBookmarks(for: $0.md5) } ?? []
                return PreparedReader(topic: saved, data: data, book: originalBook, pdf: pdf,
                                      needsEdition: needsEdition, bookmarks: marks)
            }
            return result
        }
        opening = worker
        defer { if token == openingID { opening = nil } }
        let result = try await withTaskCancellationHandler { try await worker.value } onCancel: { worker.cancel() }
        guard token == openingID, !Task.isCancelled else { throw CancellationError() }
        if let i = topics.firstIndex(where: { $0.id == result.topic.id }) { topics[i] = result.topic }
        else { topics.append(result.topic) }
        selectedTopicID = result.topic.id
        selectedCardID = nil
        activeToolbarOwner = .none
        jumpTarget = nil
        closeMindMapSearch()
        bookOnly = focusBook
        editionTask?.cancel()
        editionTask = nil
        epub.reset()
        var book = result.book
        if var current = book {
            current.lastPageIndex = documentCurrentPage[current.md5] ?? current.lastPageIndex
            current.lastPageOffsetY = documentPageOffsets[current.md5] ?? current.lastPageOffsetY
            if let i = documents.firstIndex(where: { $0.id == current.id }) { documents[i] = current }
            book = current
        }
        activeDocument = book
        manager = result.pdf
        documentBookmarks = result.bookmarks
        updateStudySet(from: result.data)
        reloadDocumentCards()
        presentWorkspace()
        if result.deferredVisitWrite {
            let db = database
            let visitedTopicID = result.topic.id
            let visitedBook = book
            let pageCount = result.pdf?.pageCount
            let initialCards = result.data.cards
            let initialLinks = result.data.links
            let visitedAt = result.topic.updatedAt
            Task.detached(priority: .utility) { [weak self] in
                let repaired: (cards: [NoteCard], links: [CardLink])? = try? db.transaction(immediate: true) {
                    if let source = visitedBook {
                        if let count = pageCount, count > 0, count != source.totalPages {
                            try db.updateDocumentPages(id: source.id, pages: count)
                        }
                        try Self.saveDocumentVisit(source, topicID: visitedTopicID, at: visitedAt, in: db)
                    } else {
                        try db.updateTopicUpdatedAt(id: visitedTopicID, date: visitedAt)
                    }
                    let graph = try db.restoreMarginNoteHierarchy(in: visitedTopicID)
                    if graph.cards != initialCards || graph.links != initialLinks {
                        return graph
                    }
                    return nil
                }
                if let repaired {
                    await MainActor.run { [weak self] in
                        guard let self, self.database === db, self.selectedTopicID == visitedTopicID else { return }
                        let due = (try? db.dueCardIDsForTopic(id: visitedTopicID)) ?? []
                        self.updateStudySet(from: StudySetData(documents: self.studyDocuments,
                                                               cards: repaired.cards, links: repaired.links, dueCardIDs: due))
                        self.reloadDocumentCards()
                    }
                }
            }
        }
        if let book, result.needsEdition {
            prepareEdition(book, url: URL(fileURLWithPath: book.filePath, isDirectory: false))
        }
    }

    func exitStudyWorkspace() {
        cancelOpening()
        bookOnly = false
        readingHistory.reset()
        flushPendingPositions()
        closeMindMapSearch()
        isInStudyWorkspace = false
    }

    func openDocumentInReader(document: Document) {
        openFromShelf(document: document)
    }

    func createTopic() {
        let newTopic = Topic(title: "New Notebook \(topics.count + 1)")
        try? database.insertTopic(newTopic)
        reloadLibrary()
        enterStudyWorkspace(topic: newTopic)
    }

    func deleteNotebooks(_ request: NotebookRemoval) throws {
        try request.apply(to: database)
        if request.topics.contains(where: { $0.id == selectedTopicID }) { selectedTopicID = nil }
        reloadLibrary()
    }

    func renameTopic(_ topic: Topic, newTitle: String) {
        let trimmed = newTitle.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        do { try database.renameShelfNotebook(topic, title: trimmed) }
        catch { databaseErrorMessage = error.localizedDescription }
        reloadLibrary()
    }

    func renameDocument(_ document: Document, newTitle: String) {
        let trimmed = newTitle.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        try? database.renameDocument(id: document.id, newTitle: trimmed)
        reloadLibrary()
    }

    private var pendingShelfDelete: Task<Void, Never>?
    private var pendingCardWrite: Task<Void, Never>?

    func deleteDocument(_ document: Document) {
        deleteShelfItemsInBackground(documents: [document], folders: [], afterLocalDelete: {})
    }

    func deleteShelfItemsInBackground(
        documents docsToDelete: [Document],
        folders folderIDsToDelete: [UUID],
        afterLocalDelete: @escaping @MainActor () async -> Void
    ) {
        let docIDs = Set(docsToDelete.map(\.id))
        let docMD5s = Set(docsToDelete.map(\.md5))
        let folderIDs = Set(folderIDsToDelete)

        // Apply optimistic in-memory removal immediately so the alert dismisses
        // and the UI stays responsive without blocking the main thread on SQLite/SMB.
        handledHighlightImportMD5s.subtract(docMD5s)
        if !docIDs.isEmpty {
            documents.removeAll { docIDs.contains($0.id) }
            for id in docIDs { documentCardCounts.removeValue(forKey: id) }
            studyDocuments.removeAll { docIDs.contains($0.id) }
            if let active = activeDocument, docIDs.contains(active.id) {
                activeDocument = nil
                manager = nil
                documentCards = []
            }
        }
        if !folderIDs.isEmpty {
            let parentMap = Dictionary(uniqueKeysWithValues: documentFolders.map { ($0.id, $0.parentId) })
            func survivingParent(_ start: UUID?) -> UUID? {
                var cursor = start
                var visited = Set<UUID>()
                while let id = cursor, folderIDs.contains(id), visited.insert(id).inserted {
                    cursor = parentMap[id] ?? nil
                }
                return cursor
            }
            documentFolders.removeAll { folderIDs.contains($0.id) }
            for i in documentFolders.indices {
                if let pid = documentFolders[i].parentId, folderIDs.contains(pid) {
                    documentFolders[i].parentId = survivingParent(pid)
                }
            }
            for i in documents.indices {
                if let fid = documents[i].folderId, folderIDs.contains(fid) {
                    documents[i].folderId = survivingParent(fid)
                }
            }
        }

        let db = self.database
        let topicID = self.selectedTopicID
        let prior = pendingShelfDelete

        pendingShelfDelete = Task { [weak self] in
            // Serialize rapid back-to-back deletes so SQLite never hits lock contention.
            await prior?.value

            let worker = Task.detached(priority: .userInitiated) { () -> (LibraryCatalog, StudySetData?) in
                try? db.transaction(immediate: true) {
                    for docID in docIDs {
                        try db.deleteDocument(id: docID)
                    }
                    for folderID in folderIDs {
                        try db.deleteFolder(id: folderID)
                    }
                }
                let catalog = LibraryCatalog(database: db)
                let studyData: StudySetData? = topicID.map { id in
                    let graph = try? db.notebookGraph(id: id)
                    return StudySetData(database: db, topicID: id, graph: graph)
                }
                return (catalog, studyData)
            }
            let (catalog, studyData) = await worker.value

            await MainActor.run { [weak self] in
                guard let self, self.database === db else { return }
                self.updateLibrary(from: catalog)
                if let studyData, self.selectedTopicID == topicID {
                    self.updateStudySet(from: studyData)
                    if let active = self.activeDocument,
                       !self.studyDocuments.contains(where: { $0.md5 == active.md5 }) {
                        if let first = self.studyDocuments.first {
                            self.switchToDocument(first)
                        } else {
                            self.activeDocument = nil
                            self.manager = nil
                            self.documentCards = []
                        }
                    }
                }
            }

            await afterLocalDelete()
        }
    }

    func createFolder(name: String, parentId: UUID? = nil) {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        let folder = DocumentFolder(parentId: parentId, name: trimmed)
        try? database.insertFolder(folder)
        reloadLibrary()
    }

    func renameFolder(id: UUID, newName: String) {
        let trimmed = newName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        try? database.renameFolder(id: id, newName: trimmed)
        reloadLibrary()
    }

    func deleteFolder(id: UUID) {
        deleteShelfItemsInBackground(documents: [], folders: [id], afterLocalDelete: {})
    }

    func moveFolder(_ folder: DocumentFolder, to parentID: UUID?) {
        guard folder.id != parentID else { return }
        try? database.updateFolderParent(folderID: folder.id, parentID: parentID)
        reloadLibrary()
    }

    func moveDocument(_ document: Document, to folderID: UUID?) {
        try? database.updateDocumentFolder(documentID: document.id, folderID: folderID)
        reloadLibrary()
    }

    func moveDocuments(_ ids: Set<UUID>, to library: LibraryEntry) async throws -> [DocumentLibraryMove.RetainedPDF] {
        flushPendingPositions()
        await withCheckedContinuation { continuation in positionWriter.async { continuation.resume() } }
        let source = database
        let sourceFolders = [externalLibraryDirectory, activeDatabaseURL].compactMap { $0 }
        let registeredLibraries = LibraryManager.shared.libraries
        let mediaDirectory = mediaStorage.directoryURL
        let mediaFallbacks = mediaStorage.fallbackDirectories
        let mediaDatabase = mediaStorage.fallbackDatabaseURL
        let mediaResolver = mediaStorage.mediaBlobResolver

        let (catalog, retainedPDFs) = try await Task.detached(priority: .userInitiated) {
            let target = try Self.openMoveDestination(library)
            let otherDatabases = registeredLibraries.flatMap(Self.moveCatalogCandidates)
                .filter { FileManager.default.fileExists(atPath: $0.path) }
            let media = try MediaStorage(directoryURL: mediaDirectory)
            media.fallbackDirectories = mediaFallbacks
            media.fallbackDatabaseURL = mediaDatabase
            media.mediaBlobResolver = mediaResolver
            let retained = try DocumentLibraryMove.move(
                documentIDs: ids, from: source, to: target, sourceFolders: sourceFolders,
                otherLibraryDatabases: otherDatabases, mediaStorage: media
            )
            return (LibraryCatalog(database: source), retained)
        }.value

        if database === source {
            undoManager.removeAllActions()
            updateLibrary(from: catalog)
        }
        return retainedPDFs
    }

    private nonisolated static func moveCatalogCandidates(_ library: LibraryEntry) -> [URL] {
        if library.isBuiltIn {
            return [URL.applicationSupportDirectory.appendingPathComponent("MarginGraph/MarginGraph.sqlite")]
        }

        let path = URL(fileURLWithPath: library.path)
        var candidates: [URL] = []
        if let workingFolder = library.workingFolderPath {
            let folder = URL(fileURLWithPath: workingFolder, isDirectory: true)
            candidates.append(folder.appendingPathComponent("MarginGraph.sqlite"))
            let cacheName = path.lastPathComponent
                .components(separatedBy: CharacterSet.alphanumerics.inverted).joined()
            if !cacheName.isEmpty, folder.lastPathComponent == "ExternalDatabases" {
                candidates.append(folder.appendingPathComponent(cacheName + ".sqlite"))
            }
        }
        if path.pathExtension.lowercased() == "sqlite" {
            candidates.append(path)
        } else if path.pathExtension.isEmpty {
            candidates.append(path.appendingPathComponent("MarginGraph.sqlite"))
        }
        candidates.append(LibraryManager.resolveSidecarFolderURL(for: path, alias: library.alias)
            .appendingPathComponent("MarginGraph.sqlite"))

        return candidates
    }

    private nonisolated static func openMoveDestination(_ library: LibraryEntry) throws -> Database {
        if library.isBuiltIn { return try Database() }
        for candidate in moveCatalogCandidates(library) where FileManager.default.fileExists(atPath: candidate.path) {
            // Only open an existing working catalog. A registered backup can point at a raw MarginNote database.
            var reader: OpaquePointer?
            defer { sqlite3_close(reader) }
            guard sqlite3_open_v2(candidate.path, &reader, SQLITE_OPEN_READONLY | SQLITE_OPEN_FULLMUTEX, nil) == SQLITE_OK else { continue }
            var statement: OpaquePointer?
            defer { sqlite3_finalize(statement) }
            if sqlite3_prepare_v2(reader, "SELECT 1 FROM documents LIMIT 0", -1, &statement, nil) == SQLITE_OK,
               sqlite3_step(statement) == SQLITE_DONE {
                sqlite3_finalize(statement)
                statement = nil
                sqlite3_close(reader)
                reader = nil
                return try Database(url: candidate)
            }
        }
        throw DatabaseError.open("Open “\(library.displayName)” from Manage Libraries first so its working database is available.")
    }

    func addDocumentsToStudy(documents selectedDocs: [Document], targetTopicID: UUID?, newTopicTitle: String?) {
        guard let first = selectedDocs.first else { return }
        do {
            let topic = try database.addShelfBooks(selectedDocs, to: targetTopicID, newTitle: newTopicTitle)
            openFromShelf(topic: topic, document: first)
        } catch {
            databaseErrorMessage = error.localizedDescription
        }
    }

    private struct StudySetData: Sendable {
        var documents: [Document]
        let cards: [NoteCard]
        let links: [CardLink]
        let dueCardIDs: Set<UUID>

        init(documents: [Document], cards: [NoteCard], links: [CardLink], dueCardIDs: Set<UUID>) {
            self.documents = documents
            self.cards = cards
            self.links = links
            self.dueCardIDs = dueCardIDs
        }

        init(database: Database, topicID: UUID, graph: (cards: [NoteCard], links: [CardLink])? = nil) {
            documents = (try? database.documentsForTopic(id: topicID)) ?? []
            cards = graph?.cards ?? (try? database.cardsForTopic(id: topicID)) ?? []
            links = graph?.links ?? (try? database.linksForTopic(id: topicID)) ?? []
            dueCardIDs = (try? database.dueCardIDsForTopic(id: topicID)) ?? []
        }
    }

    private func updateStudySet(from data: StudySetData) {
        let cards = NoteCard.filterMarginNoteDocumentRootCard(from: data.cards)
        var topicLinks = data.links
        if cards.count < data.cards.count {
            let removed = Set(data.cards.map(\.id)).subtracting(cards.map(\.id))
            topicLinks.removeAll { removed.contains($0.sourceCardId) || removed.contains($0.targetCardId) }
        }
        studyDocuments = data.documents
        readingHistory.retain(studyDocuments)
        scheduleHighlightBackfill(cards, documents: studyDocuments.isEmpty ? documents : studyDocuments)
        mindMapCards = cards
        links = topicLinks
        dueFlashcards = cards.filter { data.dueCardIDs.contains($0.id) }
    }

    func reloadStudySet() {
        guard let topicID = selectedTopicID else {
            studyDocuments = []
            mindMapCards = []
            links = []
            dueFlashcards = []
            return
        }
        let graph = try? database.notebookGraph(id: topicID)
        updateStudySet(from: StudySetData(database: database, topicID: topicID, graph: graph))

        if let activeDocument, studyDocuments.contains(where: { $0.md5 == activeDocument.md5 }) {
            reloadDocumentCards()
        } else if let lastMD5 = selectedTopic?.lastDocumentMD5, let lastDoc = studyDocuments.first(where: { $0.md5 == lastMD5 }) {
            switchToDocument(lastDoc)
        } else if let first = studyDocuments.first {
            switchToDocument(first)
        } else {
            activeDocument = nil
            manager = nil
            documentCards = []
        }
    }

    private var backfill: Task<Void, Never>?
    private func scheduleHighlightBackfill(_ cards: [NoteCard], documents: [Document]) {
        backfill?.cancel()
        let missing = cards.filter { !$0.highlightRects.isEmpty && $0.highlightText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
        guard !missing.isEmpty, let id = selectedTopicID else { return }
        backfill = Task { [weak self, database] in
            let worker = Task.detached(priority: .utility) {
                Self.backfillHighlightTextsFromDocuments(cards: missing, documents: documents, database: database)
            }
            let changes = await withTaskCancellationHandler { await worker.value } onCancel: { worker.cancel() }
            guard !Task.isCancelled, !changes.isEmpty, let self, self.database === database, selectedTopicID == id else { return }
            mindMapCards = mindMapCards.map { changes[$0.id]?.original == $0 ? changes[$0.id]!.updated : $0 }
            dueFlashcards = dueFlashcards.map { changes[$0.id]?.original == $0 ? changes[$0.id]!.updated : $0 }
            reloadDocumentCards()
        }
    }

    private nonisolated static func backfillHighlightTextsFromDocuments(cards: [NoteCard], documents: [Document],
        database: Database) -> [UUID: (original: NoteCard, updated: NoteCard)] {
        guard !documents.isEmpty else { return [:] }
        var docCache: [String: PDFDocument] = [:]
        var changes = [UUID: (original: NoteCard, updated: NoteCard)]()
        for i in cards.indices {
            if Task.isCancelled { return [:] }

            let cardMD5 = cards[i].bookMD5
            let matchingDoc = documents.first(where: {
                if let cardMD5 {
                    return $0.md5 == cardMD5 || cardMD5.hasPrefix($0.md5) || $0.md5.hasPrefix(cardMD5)
                }
                return true
            })
            guard let matchingDoc, FileManager.default.fileExists(atPath: matchingDoc.filePath) else { continue }

            let pdfDoc: PDFDocument
            if let cached = docCache[matchingDoc.md5] {
                pdfDoc = cached
            } else if let loaded = PDFDocument(url: URL(fileURLWithPath: matchingDoc.filePath)) {
                docCache[matchingDoc.md5] = loaded
                pdfDoc = loaded
            } else {
                continue
            }

            var pieces: [String] = []
            for r in cards[i].highlightRects {
                guard let page = pdfDoc.page(at: r.page) else { continue }
                let rect = CGRect(x: r.x, y: r.y, width: r.width, height: r.height)
                if let sel = page.selection(for: rect),
                   let str = sel.string?.trimmingCharacters(in: .whitespacesAndNewlines),
                   !str.isEmpty {
                    pieces.append(str)
                }
            }
            let extracted = pieces.joined(separator: "\n")
            if !extracted.isEmpty {
                var updated = cards[i]
                updated.highlightText = extracted
                changes[updated.id] = (cards[i], updated)
            }
        }
        guard !changes.isEmpty, !Task.isCancelled else { return [:] }
        // Never overwrite a note edited or synced while PDFKit was extracting text.
        return (try? database.transaction(immediate: true) {
            var saved = [UUID: (original: NoteCard, updated: NoteCard)]()
            for (id, change) in changes {
                try Task.checkCancellation()
                guard try database.getCard(id: id) == change.original else { continue }
                try database.updateCard(change.updated)
                saved[id] = change
            }
            return saved
        }) ?? [:]
    }

    func promptNotebookConflict(existing: Topic, imported: Topic) -> NotebookConflictResolution {
        let alert = NSAlert()
        alert.messageText = "Notebook Already Exists"
        alert.informativeText = "A notebook named \"\(existing.title)\" already exists. Would you like to merge the imported notes with the existing notebook, replace it completely, or cancel the import?"
        alert.alertStyle = .warning
        alert.addButton(withTitle: "Merge")
        alert.addButton(withTitle: "Replace")
        alert.addButton(withTitle: "Cancel")
        alert.buttons.last?.keyEquivalent = "\u{1b}"

        let response = alert.runModal()
        switch response {
        case .alertFirstButtonReturn:
            return .merge
        case .alertSecondButtonReturn:
            return .replace
        default:
            return .cancel
        }
    }

    func openDocumentPicker(attachToTopic: Bool = false) {
        guard !isImportingMarginNote else { return }
        let panel = NSOpenPanel()
        let extensions = [
            "mp4", "mov", "m4v", "mkv", "avi", "webm",
            "mp3", "m4a", "wav", "aac", "flac", "aiff", "caf",
            "pdf", "epub", "cbz", "cbr", "cbt", "fb2", "zfb2", "txt", "text", "md", "markdown", "rtf", "rtfd", "html", "htm", "xhtml", "webarchive",
            "mobi", "prc", "azw", "azw3", "kf8", "pdb",
            "docx", "doc", "odt",
            "chm", "djvu", "djv",
            "tex", "latex", "adoc", "asciidoc", "org", "rst",
            "marginpkg", "marginnotes", "sqlite"
        ]
        var types: [UTType] = [.pdf, .movie, .video, .audio, .mpeg4Movie, .quickTimeMovie, .mp3, .wav, .aiff, .epub, .zip, .plainText, .rtf, .rtfd, .html]
        for ext in extensions {
            if let t = UTType(filenameExtension: ext), !types.contains(t) {
                types.append(t)
            }
        }
        panel.allowedContentTypes = types
        panel.allowsMultipleSelection = true
        panel.canChooseDirectories = false
        panel.canChooseFiles = true
        guard panel.runModal() == .OK else { return }
        openOrImportFiles(urls: panel.urls, attachToTopic: attachToTopic)
    }

    func openOrImportFiles(urls: [URL], attachToTopic: Bool = false) {
        Task {
            for url in urls {
                await openOrImportFile(url: url, attachToTopic: attachToTopic)
            }
        }
    }

    func openOrImportFile(url: URL, attachToTopic: Bool = false) async {
        guard !isImportingMarginNote else { return }
        var isDir: ObjCBool = false
        let fileManager = FileManager.default
        let exists = fileManager.fileExists(atPath: url.path, isDirectory: &isDir)
        let ext = url.pathExtension.lowercased()

        if exists && isDir.boolValue {
            let sqliteCand = url.appendingPathComponent("MarginNotes.sqlite")
            if fileManager.fileExists(atPath: sqliteCand.path) || ext == "marginbackupall" || ext == "marginbackup" {
                await openMarginNoteBackup(at: url)
                return
            }
        }

        if ext == "marginbackupall" || ext == "marginbackup" {
            await openMarginNoteBackup(at: url)
        } else if ext == "marginpkg" || ext == "marginnotes" || ext == "sqlite" {
            let filename = url.lastPathComponent.lowercased()
            if filename == "marginnotes.sqlite" || filename.contains("backup") {
                await openMarginNoteBackup(at: url)
            } else {
                await importMarginNoteOrPackage(url: url)
            }
        } else if MediaDocumentHelper.isEBook(url: url) || MediaDocumentHelper.isMedia(url: url) {
            // Keep the main queue free for WebKit callbacks and during large recording copies and hashes.
            guard pdfUpdateStatus == nil else { return }
            pdfUpdateStatus = "Preparing " + url.lastPathComponent + "…"
            defer { pdfUpdateStatus = nil }
            let destination = importedDocumentsDirectory
            let intendedLibrary = database
            let intendedTopic = selectedTopicID
            do {
                let (copy, manager, media) = try await Task.detached(priority: .userInitiated) { () -> (URL, PDFDocumentManager?, (String, Int)?) in
                    let copy = try ManagedDocumentImport.copySource(url, into: destination)
                    if MediaDocumentHelper.isMedia(url: copy) {
                        let hash = MediaDocumentHelper.computeFileMD5(url: copy)
                        let seconds = await MediaDocumentHelper.mediaDuration(url: copy)
                        return (copy, nil, (hash, Int(min(seconds.rounded(), Double(Int32.max)))))
                    }
                    return (copy, try PDFDocumentManager(url: copy), nil)
                }.value
                guard database === intendedLibrary, !attachToTopic || selectedTopicID == intendedTopic else { return }
                openDocument(url: copy, attachToTopic: attachToTopic, preparedPDF: manager, preparedMedia: media)
            } catch {
                NSAlert(error: error).runModal()
            }
        } else {
            await importPlainPDFInBackground(url: url, attachToTopic: attachToTopic)
        }
    }

    private struct ImportedPDFPayload: @unchecked Sendable {
        let document: Document
        let isNewDocument: Bool
        let hasHighlights: Bool
        let localPDF: PDFDocument
        let preparedManager: PDFDocumentManager?
    }

    private func importPlainPDFInBackground(url: URL, attachToTopic: Bool) async {
        let destination = importedDocumentsDirectory
        let db = self.database
        let intendedTopic = selectedTopicID
        pdfUpdateStatus = "Importing " + url.lastPathComponent + "…"
        defer { pdfUpdateStatus = nil }

        let outcome: Result<ImportedPDFPayload, Error> = await Task.detached(priority: .userInitiated) {
            do {
                // Read, hash, and inspect annotations from the local source file before
                // copying to the managed library (often on SMB/NAS), avoiding a round-trip copy.
                let sidecarMD5: String? = [
                    url.appendingPathExtension("md5"),
                    url.deletingPathExtension().appendingPathExtension("md5")
                ].lazy.compactMap { candidate in
                    guard FileManager.default.fileExists(atPath: candidate.path),
                          let value = try? String(contentsOf: candidate, encoding: .utf8)
                            .trimmingCharacters(in: .whitespacesAndNewlines),
                          !value.isEmpty else { return nil }
                    return value
                }.first
                let md5 = try sidecarMD5 ?? Insecure.MD5.hash(data: Data(contentsOf: url))
                    .map { String(format: "%02x", $0) }.joined()
                guard let localPDF = PDFDocument(url: url) else {
                    throw CocoaError(.fileReadCorruptFile)
                }
                let pageCount = localPDF.pageCount
                let hasHighlights = PDFHighlightImporter.hasHighlights(in: localPDF)
                let copy = try ManagedDocumentImport.copySource(url, into: destination)
                let title = url.deletingPathExtension().lastPathComponent
                var existing = try db.getDocumentByMD5(md5: md5)
                existing?.filePath = copy.path
                let isNew = (existing == nil)
                var document = existing ?? Document(
                    id: Document.stableUUID(md5),
                    title: title,
                    filePath: copy.path,
                    md5: md5,
                    totalPages: pageCount,
                    lastVisited: Date(),
                    documentType: "pdf"
                )
                try db.insertDocument(document)
                document = (try? db.getDocumentByPath(filePath: document.filePath)) ?? document
                let manager = attachToTopic
                    ? try? PDFDocumentManager(url: copy, md5: md5, knownPlainPDF: true)
                    : nil
                return .success(ImportedPDFPayload(
                    document: document,
                    isNewDocument: isNew,
                    hasHighlights: hasHighlights,
                    localPDF: localPDF,
                    preparedManager: manager
                ))
            } catch {
                return .failure(error)
            }
        }.value

        switch outcome {
        case .failure(let error):
            NSAlert(error: error).runModal()
        case .success(let payload):
            guard database === db, !attachToTopic || selectedTopicID == intendedTopic else { return }
            let doc = payload.document
            if let existingIndex = documents.firstIndex(where: { $0.id == doc.id }) {
                documents[existingIndex] = doc
            } else {
                documents.insert(doc, at: 0)
            }
            if attachToTopic, selectedTopicID != nil {
                attachExistingDocument(doc, switchAfterAttach: false)
                switchToDocument(doc, prepared: payload.preparedManager)
            }
            scheduleLibraryReloadInBackground()
            if payload.isNewDocument && payload.hasHighlights && !handledHighlightImportMD5s.contains(doc.md5) {
                handledHighlightImportMD5s.insert(doc.md5)
                handlePDFHighlightImport(for: doc, pdfDocument: payload.localPDF, attachToTopic: attachToTopic)
            }
        }
    }

    func openMarginNoteBackupPicker(completion: ((URL) -> Void)? = nil) {
        let panel = NSOpenPanel()
        panel.title = "Open MarginNote Database or Backup"
        panel.prompt = "Open"
        panel.canChooseFiles = true
        panel.canChooseDirectories = true
        panel.allowsMultipleSelection = false
        panel.allowsOtherFileTypes = true

        var types: [UTType] = [.folder, .package, .database]
        if let mnBackupAll = UTType("com.qreader.marginnote.marginbackupall") {
            types.append(mnBackupAll)
        }
        if let mnBackup = UTType("com.qreader.marginnote.marginbackup") {
            types.append(mnBackup)
        }
        if let mnPkg = UTType("com.qreader.marginnote.marginpkg") {
            types.append(mnPkg)
        }
        for ext in ["marginbackupall", "marginbackup", "marginpkg", "sqlite", "marginnotes"] {
            if let t = UTType(filenameExtension: ext), !types.contains(t) {
                types.append(t)
            }
        }
        panel.allowedContentTypes = types

        if panel.runModal() == .OK, let selectedURL = panel.url {
            if let completion {
                completion(selectedURL)
            } else {
                Task { @MainActor in
                    await self.openMarginNoteBackup(at: selectedURL)
                }
            }
        }
    }

    func saveRecentDatabase(path: String) {
        let recents = RecentLibraries.recording(path, in: recentDatabasePaths)
        UserDefaults.standard.set(recents, forKey: "MarginGraph.RecentDatabases")
        recentDatabasePaths = recents
    }

    // A first open may build indexes or read thousands of rows over SMB.
    // Publish the database and its shelf together after both are ready.
    private static func openCatalog(at url: URL) async throws -> (Database, LibraryCatalog) {
        try await Task.detached(priority: .userInitiated) {
            let db = try Database(url: url)
            return (db, LibraryCatalog(database: db))
        }.value
    }

    private enum BackupProbeResult: Sendable {
        case notFound
        case noSQLiteFound(String)
        case plainMarginGraphSQLite(URL)
        case backup(backupDir: URL, sqliteURL: URL, isRestoredLibrary: Bool, useURLAsSidecar: Bool, sourceURL: URL)
    }

    private nonisolated static func probeBackupLocation(requestedURL: URL, fallbackWorkingFolderPath: String?) -> BackupProbeResult {
        let fileManager = FileManager.default
        var isDirectoryObjC: ObjCBool = false
        let url: URL
        if fileManager.fileExists(atPath: requestedURL.path, isDirectory: &isDirectoryObjC) {
            url = requestedURL
        } else if let fallback = fallbackWorkingFolderPath, !fallback.isEmpty,
                  fileManager.fileExists(atPath: fallback, isDirectory: &isDirectoryObjC) {
            url = URL(fileURLWithPath: fallback)
        } else {
            return .notFound
        }
        let isDirectory = isDirectoryObjC.boolValue

        if isDirectory {
            let companion1 = url.deletingLastPathComponent().appendingPathComponent(url.lastPathComponent + ".marginbackupall")
            let companion2 = url.deletingLastPathComponent().appendingPathComponent(url.lastPathComponent + ".marginpkg")
            let companion = fileManager.fileExists(atPath: companion1.path) ? companion1 : (fileManager.fileExists(atPath: companion2.path) ? companion2 : nil)

            if let companion {
                let cand1 = companion.appendingPathComponent("MarginNotes.sqlite")
                let cand2 = companion.appendingPathComponent("MarginNotes.marginnotes")
                let sqliteURL: URL
                if fileManager.fileExists(atPath: cand1.path) {
                    sqliteURL = cand1
                } else if fileManager.fileExists(atPath: cand2.path) {
                    sqliteURL = cand2
                } else if let items = try? fileManager.contentsOfDirectory(at: companion, includingPropertiesForKeys: nil),
                          let found = items.first(where: {
                              let name = $0.lastPathComponent
                              return !name.hasPrefix(".") && ["sqlite", "marginnotes"].contains($0.pathExtension.lowercased())
                          }) {
                    sqliteURL = found
                } else {
                    sqliteURL = companion.appendingPathComponent("MarginNotes.sqlite")
                }
                return .backup(backupDir: companion, sqliteURL: sqliteURL, isRestoredLibrary: false,
                               useURLAsSidecar: url.pathExtension.isEmpty, sourceURL: url)
            }

            let cand1 = url.appendingPathComponent("MarginNotes.sqlite")
            let cand2 = url.appendingPathComponent("MarginNotes.marginnotes")
            if let catalog = LibraryManager.restoredCatalog(in: url) {
                return .backup(backupDir: url, sqliteURL: catalog, isRestoredLibrary: true,
                               useURLAsSidecar: true, sourceURL: url)
            }
            let sqliteURL: URL
            if fileManager.fileExists(atPath: cand1.path) {
                sqliteURL = cand1
            } else if fileManager.fileExists(atPath: cand2.path) {
                sqliteURL = cand2
            } else if let items = try? fileManager.contentsOfDirectory(at: url, includingPropertiesForKeys: nil),
                      let found = items.first(where: {
                          let name = $0.lastPathComponent
                          return !name.hasPrefix(".") && ["sqlite", "marginnotes"].contains($0.pathExtension.lowercased())
                      }) {
                sqliteURL = found
            } else {
                return .noSQLiteFound(url.lastPathComponent)
            }
            return .backup(backupDir: url, sqliteURL: sqliteURL, isRestoredLibrary: false,
                           useURLAsSidecar: false, sourceURL: url)
        }

        if url.lastPathComponent.lowercased().contains("marginnotes") {
            return .backup(backupDir: url.deletingLastPathComponent(), sqliteURL: url, isRestoredLibrary: false,
                           useURLAsSidecar: false, sourceURL: url)
        }
        if url.pathExtension.lowercased() == "sqlite" {
            var handle: OpaquePointer?
            defer { sqlite3_close(handle) }
            let uri = url.absoluteString + "?immutable=1"
            let isMN: Bool
            if sqlite3_open_v2(uri, &handle, SQLITE_OPEN_READONLY | SQLITE_OPEN_URI, nil) == SQLITE_OK {
                var statement: OpaquePointer?
                defer { sqlite3_finalize(statement) }
                isMN = sqlite3_prepare_v2(handle, "SELECT 1 FROM ZTOPIC LIMIT 1", -1, &statement, nil) == SQLITE_OK
            } else {
                isMN = false
            }
            if !isMN { return .plainMarginGraphSQLite(url) }
        }
        return .backup(backupDir: url.deletingLastPathComponent(), sqliteURL: url, isRestoredLibrary: false,
                       useURLAsSidecar: false, sourceURL: url)
    }

    private struct ResolvedStorageTarget: Sendable {
        let sidecarFolderURL: URL
        let targetDbURL: URL
        let legacyCacheDbURL: URL
        let mediaDir: URL
        let targetExists: Bool
        let legacyExists: Bool
        let mediaDirExists: Bool
    }

    private nonisolated static func prepareStorageTarget(
        backupDir: URL,
        sourceURL: URL,
        alias: String?,
        useURLAsSidecar: Bool
    ) -> ResolvedStorageTarget {
        let fileManager = FileManager.default
        let sidecarFolderURL = useURLAsSidecar
            ? sourceURL
            : LibraryManager.resolveSidecarFolderURL(for: backupDir, alias: alias)
        try? fileManager.createDirectory(at: sidecarFolderURL, withIntermediateDirectories: true)

        let workingDbURL = sidecarFolderURL.appendingPathComponent("MarginGraph.sqlite")
        let appSupport = fileManager.urls(for: .applicationSupportDirectory, in: .userDomainMask).first!
        let extDatabasesDir = appSupport.appendingPathComponent("MarginGraph/ExternalDatabases", isDirectory: true)
        try? fileManager.createDirectory(at: extDatabasesDir, withIntermediateDirectories: true)

        let safeBaseName = backupDir.lastPathComponent
            .components(separatedBy: CharacterSet.alphanumerics.inverted)
            .filter { !$0.isEmpty }
            .joined(separator: "_")
        let cacheName = safeBaseName.isEmpty ? "backup_\(UUID().uuidString.prefix(8))" : safeBaseName
        let legacyCacheDbURL = extDatabasesDir.appendingPathComponent("\(cacheName).sqlite")

        let targetDbURL: URL
        if fileManager.fileExists(atPath: workingDbURL.path) || fileManager.isWritableFile(atPath: sidecarFolderURL.path) {
            targetDbURL = workingDbURL
            if !fileManager.fileExists(atPath: workingDbURL.path) && fileManager.fileExists(atPath: legacyCacheDbURL.path) {
                if Database.isNetworkVolume(url: sidecarFolderURL) {
                    if let localDb = try? Database(url: legacyCacheDbURL) {
                        try? localDb.execute("PRAGMA wal_checkpoint(TRUNCATE);")
                        try? localDb.execute("PRAGMA journal_mode = DELETE;")
                    }
                }
                try? fileManager.copyItem(at: legacyCacheDbURL, to: workingDbURL)
            }
        } else {
            targetDbURL = legacyCacheDbURL
        }

        let mediaDir = backupDir.appendingPathComponent("MarginNotes.sqlite.files")
        return ResolvedStorageTarget(
            sidecarFolderURL: sidecarFolderURL,
            targetDbURL: targetDbURL,
            legacyCacheDbURL: legacyCacheDbURL,
            mediaDir: mediaDir,
            targetExists: fileManager.fileExists(atPath: targetDbURL.path),
            legacyExists: fileManager.fileExists(atPath: legacyCacheDbURL.path),
            mediaDirExists: fileManager.fileExists(atPath: mediaDir.path)
        )
    }

    func openMarginNoteBackup(at requestedURL: URL, startupLibrary: LibraryEntry? = nil, alreadyOpening: Bool = false) async {
        guard !isImportingMarginNote, alreadyOpening || (!isOpeningDatabase && !isProbingDatabase) else { return }
        isProbingDatabase = true
        openingLibraryPath = requestedURL.path
        if databaseOpeningStatus.isEmpty {
            databaseOpeningStatus = "Loading library..."
        }
        var openedExternal = false
        defer {
            isProbingDatabase = false
            isOpeningDatabase = false
            openingLibraryPath = nil
            databaseOpeningStatus = ""
            if alreadyOpening && !openedExternal && !isExternalDatabase {
                reloadLibrary()
            }
            if let link = pendingZettel {
                pendingZettel = nil
                handleDeepLink(link)
            }
        }

        flushPendingPositions()

        let fallbackWorkingFolderPath = startupLibrary?.workingFolderPath
        let probe = await Task.detached(priority: .userInitiated) {
            Self.probeBackupLocation(requestedURL: requestedURL, fallbackWorkingFolderPath: fallbackWorkingFolderPath)
        }.value

        let backupDir: URL
        let sqliteURL: URL
        let isRestoredLibrary: Bool
        let useURLAsSidecar: Bool
        let sourceURL: URL

        switch probe {
        case .notFound:
            if startupLibrary == nil {
                databaseErrorMessage = LibraryManager.missingPathMessage(for: requestedURL)
            }
            return
        case .noSQLiteFound(let folderName):
            databaseErrorMessage = "No SQLite database found inside \(folderName)"
            return
        case .plainMarginGraphSQLite(let url):
            isOpeningDatabase = true
            databaseOpeningStatus = "Loading library..."
            do {
                let (newDb, catalog) = try await Self.openCatalog(at: url)
                self.database = newDb
                self.mediaStorage.configureFallbacks(workingDatabase: url, documents: catalog.documents)
                self.activeDatabaseName = url.lastPathComponent
                self.activeDatabaseURL = url
                self.externalLibraryDirectory = url.deletingLastPathComponent()
                self.isExternalDatabase = true
                openedExternal = true
                saveRecentDatabase(path: url.path)
                resetWorkspaceForNewDatabase()
                updateLibrary(from: catalog)
            } catch {
                databaseErrorMessage = "Failed to open SQLite database: \(error.localizedDescription)"
            }
            return
        case .backup(let dir, let dbURL, let restored, let urlAsSidecar, let resolvedURL):
            isOpeningDatabase = true
            databaseOpeningStatus = "Loading library..."
            backupDir = dir
            sqliteURL = dbURL
            isRestoredLibrary = restored
            useURLAsSidecar = urlAsSidecar
            sourceURL = resolvedURL
        }

        let libManager = LibraryManager.shared
        let entry = libManager.addOrUpdateLibrary(path: backupDir.path)
        let alias = entry.alias

        let storage = await Task.detached(priority: .userInitiated) {
            Self.prepareStorageTarget(backupDir: backupDir, sourceURL: sourceURL, alias: alias, useURLAsSidecar: useURLAsSidecar)
        }.value

        let sidecarFolderURL = storage.sidecarFolderURL
        let targetDbURL = storage.targetDbURL
        let legacyCacheDbURL = storage.legacyCacheDbURL
        let mediaDir = storage.mediaDir

        do {
            let newDb: Database
            var actualDbURL = targetDbURL
            if storage.targetExists {
                let catalog: LibraryCatalog
                do {
                    (newDb, catalog) = try await Self.openCatalog(at: targetDbURL)
                } catch {
                    // Fallback to local cache if opening sidecar on external/network volume fails
                    if !isRestoredLibrary && targetDbURL != legacyCacheDbURL && storage.legacyExists {
                        print("Warning: failed to open sidecar database at \(targetDbURL.path): \(error). Falling back to local cache.")
                        actualDbURL = legacyCacheDbURL
                        (newDb, catalog) = try await Self.openCatalog(at: legacyCacheDbURL)
                    } else {
                        throw error
                    }
                }

                self.mediaStorage.configureFallbacks(workingDatabase: actualDbURL,
                    backupDirectories: storage.mediaDirExists ? [mediaDir] : [],
                    backupDatabase: sqliteURL)

                self.database = newDb
                self.activeDatabaseName = entry.displayName
                self.activeDatabaseURL = backupDir
                self.externalLibraryDirectory = sidecarFolderURL
                self.isExternalDatabase = true
                openedExternal = true
                libManager.updateWorkingFolderPath(id: entry.id, workingFolderPath: actualDbURL.deletingLastPathComponent().path)
                libManager.touchLastOpened(path: backupDir.path)
                saveRecentDatabase(path: backupDir.path)

                resetWorkspaceForNewDatabase()
                updateLibrary(from: catalog)

                isOpeningDatabase = false

                // Opening a restored folder must preserve the same catalog as
                // opening its SQLite file, including books awaiting relinking.
                if isRestoredLibrary { return }

                // Asynchronously sync any new documents in the background without blocking the UI
                Task.detached(priority: .utility) { [weak self] in
                    try? newDb.syncAvailableDocuments(libraryRoot: backupDir)
                    await MainActor.run { [weak self] in
                        guard let self, self.activeDatabaseURL == backupDir else { return }
                        self.reloadLibrary()
                    }
                }
                return
            } else {
                databaseOpeningStatus = "Reading MarginNote database..."
                var createdDb: Database?
                var initError: Error?
                do {
                    createdDb = try await Task.detached(priority: .userInitiated) {
                        try Database(url: targetDbURL)
                    }.value
                } catch {
                    initError = error
                    if targetDbURL != legacyCacheDbURL && storage.legacyExists {
                        print("Warning: failed to create sidecar database at \(targetDbURL.path): \(error). Falling back to local cache.")
                        actualDbURL = legacyCacheDbURL
                        createdDb = try? await Task.detached(priority: .userInitiated) {
                            try Database(url: legacyCacheDbURL)
                        }.value
                    }
                }
                guard let validDb = createdDb else {
                    throw initError ?? DatabaseError.open("Failed to initialize database")
                }
                newDb = validDb

                let importer = MarginNoteImporter(
                    url: sqliteURL,
                    documentsDestinationDirectory: backupDir,
                    copyDocuments: false,
                    copyMedia: false
                )
                databaseOpeningStatus = "Importing notebooks and documents in-place..."
                _ = try await Task.detached(priority: .userInitiated) {
                    try importer.importInto(newDb)
                }.value
                _ = try await Task.detached(priority: .userInitiated) {
                    try newDb.syncAvailableDocuments(libraryRoot: backupDir)
                }.value
            }

            self.mediaStorage.configureFallbacks(workingDatabase: actualDbURL,
                backupDirectories: storage.mediaDirExists ? [mediaDir] : [],
                backupDatabase: sqliteURL)

            self.database = newDb
            self.activeDatabaseName = entry.displayName
            self.activeDatabaseURL = backupDir
            self.externalLibraryDirectory = sidecarFolderURL
            self.isExternalDatabase = true
            openedExternal = true
            libManager.updateWorkingFolderPath(id: entry.id, workingFolderPath: actualDbURL.deletingLastPathComponent().path)
            libManager.touchLastOpened(path: backupDir.path)
            saveRecentDatabase(path: backupDir.path)

            resetWorkspaceForNewDatabase()
            reloadLibrary()
        } catch {
            databaseErrorMessage = "Failed to load backup: \(error.localizedDescription)"
            print("Error loading MarginNote backup: \(error)")
        }
    }

    func exportDocumentAsMarginPkg(document: Document) {
        let panel = NSSavePanel()
        panel.title = "Export to MarginNote Package"
        panel.prompt = "Export"
        let dateFormatter = DateFormatter()
        dateFormatter.dateFormat = "yyyy-MM-dd-HH-mm-ss"
        dateFormatter.locale = Locale(identifier: "en_US_POSIX")
        let timestamp = dateFormatter.string(from: Date())
        panel.nameFieldStringValue = "\(MarginPackageExporter.sanitizeFilename(document.title))(\(timestamp)).marginpkg"
        if let type = UTType(filenameExtension: "marginpkg") {
            panel.allowedContentTypes = [type]
        }
        guard panel.runModal() == .OK, let destinationURL = panel.url else { return }

        let database = self.database, mediaStorage = self.mediaStorage
        let hideNumbers = PDFPageNumberPreferences.isHidden(for: document.md5)
        runPackageExport(to: destinationURL) {
            try MarginPackageExporter.exportDocument(
                document: document, database: database, mediaStorage: mediaStorage,
                destinationURL: destinationURL, hidesPageNumbers: hideNumbers
            )
        }
    }

    func exportFolderAsMarginPkg(folder: DocumentFolder) {
        let panel = NSSavePanel()
        panel.title = "Export Folder to MarginNote Package"
        panel.prompt = "Export"
        let dateFormatter = DateFormatter()
        dateFormatter.dateFormat = "yyyy-MM-dd-HH-mm-ss"
        dateFormatter.locale = Locale(identifier: "en_US_POSIX")
        let timestamp = dateFormatter.string(from: Date())
        panel.nameFieldStringValue = "\(MarginPackageExporter.sanitizeFilename(folder.name))(\(timestamp)).marginpkg"
        if let type = UTType(filenameExtension: "marginpkg") {
            panel.allowedContentTypes = [type]
        }
        guard panel.runModal() == .OK, let destinationURL = panel.url else { return }

        let database = self.database, mediaStorage = self.mediaStorage
        let folders = documentFolders, documents = self.documents
        let hidden = Set(documents.filter { PDFPageNumberPreferences.isHidden(for: $0.md5) }.map(\.md5))
        runPackageExport(to: destinationURL) {
            try MarginPackageExporter.exportFolder(
                folder: folder, allFolders: folders, allDocuments: documents,
                database: database, mediaStorage: mediaStorage, destinationURL: destinationURL,
                hiddenPageNumberDocumentMD5s: hidden
            )
        }
    }

    private func runPackageExport(to destination: URL, operation: @escaping @Sendable () throws -> Void) {
        guard !isExportingDocument else { return }
        isExportingDocument = true
        Task {
            defer { isExportingDocument = false }
            do {
                try await Task.detached(priority: .userInitiated, operation: operation).value
                NSWorkspace.shared.activateFileViewerSelecting([destination])
            } catch {
                let alert = NSAlert()
                alert.messageText = "Export Failed"
                alert.informativeText = error.localizedDescription
                alert.alertStyle = .critical
                alert.runModal()
            }
        }
    }

    func switchToDefaultDatabase() {
        flushPendingPositions()
        guard let defaultLib = LibraryManager.shared.defaultLibrary else {
            switchToBuiltInDatabase()
            return
        }
        if defaultLib.isBuiltIn {
            switchToBuiltInDatabase()
        } else {
            let currentPath = activeDatabaseURL?.path ?? ""
            if isExternalDatabase && LibraryManager.shared.isLibrary(entry: defaultLib, matchesPath: currentPath) {
                return
            }
            Task { @MainActor in
                await self.openMarginNoteBackup(at: URL(fileURLWithPath: defaultLib.path))
            }
        }
    }

    func switchToBuiltInDatabase() {
        guard isExternalDatabase, !isImportingMarginNote else { return }
        flushPendingPositions()
        do {
            let defaultDb = try Database()
            self.database = defaultDb
            self.mediaStorage.fallbackDirectories.removeAll()
            self.mediaStorage.clearFallbackDatabase()
            self.activeDatabaseName = "Default Library"
            self.activeDatabaseURL = nil
            self.externalLibraryDirectory = nil
            self.isExternalDatabase = false
            resetWorkspaceForNewDatabase()
            reloadLibrary()
        } catch {
            databaseErrorMessage = "Failed to switch to built-in database: \(error.localizedDescription)"
        }
    }

    private func resetWorkspaceForNewDatabase() {
        self.selectedTopicID = nil
        self.activeDocument = nil
        self.manager = nil
        self.selectedCardID = nil
        self.cardIDToCenter = nil
        self.mindMapCards.removeAll()
        self.documentCards.removeAll()
        self.links.removeAll()
        self.isInStudyWorkspace = false
        self.selectedMainTab = .document
        self.activeReviewCards.removeAll()
        self.activeReviewDocuments.removeAll()
        self.isReviewPresented = false
        self.documentCurrentPage.removeAll()
        self.documentPageOffsets.removeAll()
        self.documentMindPan.removeAll()
        self.documentMindZoom.removeAll()
        self.topicMindPan.removeAll()
        self.topicMindZoom.removeAll()
    }

    private struct ImportedWorkspace: Sendable {
        let topicID: UUID
        var studySet: StudySetData
        var document: Document?
        let bookmarks: Set<Int>
        let catalog: LibraryCatalog

        init?(result: MarginNoteImportResult, database: Database) throws {
            let importedDocument = result.documents.first { !$0.filePath.isEmpty }
            let matchingTopic = importedDocument.flatMap { document in
                result.topics.first { topic in
                    topic.bookMD5List.contains { Database.bookHashesMatch($0, document.md5) }
                }
            }
            guard let topic = matchingTopic ?? result.topics.first else { return nil }
            topicID = topic.id
            studySet = StudySetData(database: database, topicID: topic.id)
            document = studySet.documents.first { $0.id == importedDocument?.id }
                ?? studySet.documents.first { $0.md5 == topic.lastDocumentMD5 }
                ?? studySet.documents.first

            let visitedAt = Date()
            if var opened = document {
                try AppModel.saveDocumentVisit(opened, topicID: topicID, at: visitedAt, in: database)
                opened.lastVisited = visitedAt
                document = opened
                if let index = studySet.documents.firstIndex(where: { $0.id == opened.id }) {
                    studySet.documents[index] = opened
                }
                bookmarks = (try? database.getBookmarks(for: opened.md5)) ?? []
            } else {
                try database.updateTopicUpdatedAt(id: topicID, date: visitedAt)
                bookmarks = []
            }
            // Capture the catalog and workspace before SQLite releases its write
            // lock and SMB may invalidate the pages the transaction just touched.
            catalog = LibraryCatalog(database: database)
        }
    }

    func importMarginNoteOrPackage(url: URL) async {
        guard !isImportingMarginNote, !isOpeningDatabase else { return }
        flushPendingPositions()
        let database = self.database
        let destination = externalLibraryDirectory.map { _ in importedDocumentsDirectory }
        isImportingMarginNote = true
        defer { isImportingMarginNote = false }
        let prompt: @MainActor @Sendable (Topic, Topic) -> NotebookConflictResolution = { [weak self] existing, imported in
            self?.promptNotebookConflict(existing: existing, imported: imported) ?? .cancel
        }

        do {
            let imported = try await Task.detached(priority: .userInitiated) {
                var workspace: ImportedWorkspace?
                _ = try MarginNoteImporter(url: url, documentsDestinationDirectory: destination)
                    .importInto(database, beforeCommit: { result in
                    workspace = try ImportedWorkspace(result: result, database: database)
                }) { existing, imported in
                    // The importer asks before its write transaction holds the database lock.
                    DispatchQueue.main.sync { prompt(existing, imported) }
                }
                return workspace.map { workspace in
                    (workspace, workspace.document.flatMap(Self.loadPDFManager))
                }
            }.value
            guard let (workspace, loadedPDF) = imported else { return }
            updateLibrary(from: workspace.catalog)
            selectedTopicID = workspace.topicID
            selectedCardID = nil
            jumpTarget = nil
            activeToolbarOwner = .none
            closeMindMapSearch()
            activeDocument = workspace.document
            manager = loadedPDF
            documentBookmarks = workspace.bookmarks
            updateStudySet(from: workspace.studySet)
            reloadDocumentCards()
            presentWorkspace()
        } catch {
            let alert = NSAlert(error: error)
            alert.runModal()
        }
    }

    func openPDFPicker(attachToTopic: Bool = false) {
        openDocumentPicker(attachToTopic: attachToTopic)
    }

    private var importedDocumentsDirectory: URL {
        let libraryDirectory = externalLibraryDirectory
            ?? FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0].appendingPathComponent("MarginGraph", isDirectory: true)
        return libraryDirectory.appendingPathComponent("ImportedDocuments", isDirectory: true)
    }

    @discardableResult
    func openDocument(url: URL, attachToTopic: Bool = false, preparedPDF: PDFDocumentManager? = nil,
                      preparedMedia: (hash: String, seconds: Int)? = nil) -> Document? {
        let importedURL: URL
        do {
            importedURL = try ManagedDocumentImport.copySource(url, into: importedDocumentsDirectory)
        } catch {
            NSAlert(error: error).runModal()
            return nil
        }
        let url = importedURL
        let docType = MediaDocumentHelper.documentType(for: url)

        var loadedPDFManager: PDFDocumentManager? = nil
        var isNewDocument = false
        var document: Document
        if docType == "video" || docType == "audio" {
            let md5 = preparedMedia?.hash ?? MediaDocumentHelper.computeFileMD5(url: url)
            var existing = try? database.getDocumentByMD5(md5: md5)
            existing?.filePath = url.path
            isNewDocument = (existing == nil)
            let title = url.deletingPathExtension().lastPathComponent
            document = existing ?? Document(
                id: Document.stableUUID(md5),
                title: title,
                filePath: url.path,
                md5: md5,
                totalPages: preparedMedia?.seconds ?? 0,
                lastVisited: Date(),
                documentType: docType
            )
        } else if let manager = preparedPDF ?? (try? PDFDocumentManager(url: url)) {
            loadedPDFManager = manager
            var existing = try? database.getDocumentByMD5(md5: manager.md5)
            existing?.filePath = manager.url.path
            isNewDocument = (existing == nil)
            document = existing ?? Document(
                id: Document.stableUUID(manager.md5),
                title: manager.title,
                filePath: manager.url.path,
                md5: manager.md5,
                totalPages: manager.pageCount,
                lastVisited: Date(),
                documentType: docType
            )
        } else {
            return nil
        }

        do {
            try database.insertDocument(document)
            document = try database.getDocumentByPath(filePath: document.filePath) ?? document
        } catch {
            NSAlert(error: error).runModal()
            return nil
        }

        if attachToTopic, let topicID = selectedTopicID {
            try? database.addDocument(to: topicID, md5: document.md5)
            reloadLibrary()
            reloadStudySet()
            switchToDocument(document, prepared: loadedPDFManager)
        } else {
            // Standalone imports from the shelf/sidebar must not switch into or
            // record a visit against whichever unrelated notebook was last open.
            reloadLibrary()
        }

        if let pdfDoc = loadedPDFManager?.document {
            if isNewDocument && !handledHighlightImportMD5s.contains(document.md5) {
                handledHighlightImportMD5s.insert(document.md5)
                if PDFHighlightImporter.hasHighlights(in: pdfDoc) {
                    handlePDFHighlightImport(for: document, pdfDocument: pdfDoc, attachToTopic: attachToTopic)
                }
            }
        }
        return document
    }

    /// Handles detecting and importing PDF highlights as notebook cards, presenting the two sequential alerts requested.
    @MainActor
    func handlePDFHighlightImport(
        for document: Document,
        pdfDocument: PDFDocument,
        attachToTopic: Bool
    ) {
        let highlightCount = PDFHighlightImporter.countHighlights(in: pdfDocument)
        guard highlightCount > 0 else { return }

        // Alert 1: Ask whether to turn highlights into notebook cards
        let alert1 = NSAlert()
        alert1.messageText = "Import PDF Highlights as Cards?"
        alert1.informativeText = "Found \(highlightCount) highlighted note\(highlightCount == 1 ? "" : "s") in \"\(document.title)\". Would you like to turn these highlights into study notebook cards?"
        alert1.addButton(withTitle: "Turn into Cards")
        alert1.addButton(withTitle: "Skip")
        alert1.alertStyle = .informational

        let response1 = alert1.runModal()
        guard response1 == .alertFirstButtonReturn else {
            return
        }

        // Alert 2: Ask whether to merge consecutive notes
        let alert2 = NSAlert()
        alert2.messageText = "Merge Consecutive Notes?"
        alert2.informativeText = "Would you like to merge consecutive notes (two adjacent highlights with no text between them and sharing the same color) into one card?"
        alert2.addButton(withTitle: "Merge Consecutive Notes")
        alert2.addButton(withTitle: "Keep Separate Cards")
        alert2.addButton(withTitle: "Cancel")
        alert2.alertStyle = .informational

        let response2 = alert2.runModal()
        guard response2 != .alertThirdButtonReturn else {
            return
        }
        let shouldMerge = (response2 == .alertFirstButtonReturn)

        var singleNativeHighlight = true
        if shouldMerge {
            // Alert 3: Ask whether to merge into one native note (one highlighted area)
            let alert3 = NSAlert()
            alert3.messageText = "Merge into One Native Note?"
            alert3.informativeText = "Would you like to merge consecutive highlights into one native note (one highlighted area for the merged note, not several highlighted areas merged together into one note)?"
            alert3.addButton(withTitle: "One Native Note")
            alert3.addButton(withTitle: "Several Highlighted Areas")
            alert3.addButton(withTitle: "Cancel")
            alert3.alertStyle = .informational

            let response3 = alert3.runModal()
            guard response3 != .alertThirdButtonReturn else {
                return
            }
            singleNativeHighlight = (response3 == .alertFirstButtonReturn)
        }

        // Find or create matching topic
        let targetTopic: Topic
        if attachToTopic, let selectedTopicID, let existing = topics.first(where: { $0.id == selectedTopicID }) {
            targetTopic = existing
            if !targetTopic.bookMD5List.contains(document.md5) {
                try? database.addDocument(to: targetTopic.id, md5: document.md5)
            }
        } else if let matching = topics.first(where: { $0.bookMD5List.contains(document.md5) }) {
            let cleanDocTitle = document.title.trimmingCharacters(in: .whitespacesAndNewlines)
            let cleanTopicTitle = matching.title.trimmingCharacters(in: .whitespacesAndNewlines)
            if matching.bookMD5List.count == 1 && !cleanDocTitle.isEmpty &&
                !cleanTopicTitle.localizedCaseInsensitiveContains(cleanDocTitle) &&
                !cleanDocTitle.localizedCaseInsensitiveContains(cleanTopicTitle) {
                try? database.renameTopic(id: matching.id, newTitle: cleanDocTitle)
                var updated = matching
                updated.title = cleanDocTitle
                targetTopic = updated
            } else {
                targetTopic = matching
            }
        } else if let matchingByTitle = topics.first(where: {
            let cleanTopicTitle = $0.title.trimmingCharacters(in: .whitespacesAndNewlines)
            let cleanDocTitle = document.title.trimmingCharacters(in: .whitespacesAndNewlines)
            let docFileName = URL(fileURLWithPath: document.filePath).deletingPathExtension().lastPathComponent
            return !cleanTopicTitle.isEmpty && (
                cleanTopicTitle.localizedCaseInsensitiveCompare(cleanDocTitle) == .orderedSame ||
                cleanTopicTitle.localizedCaseInsensitiveCompare(docFileName) == .orderedSame
            )
        }) {
            if !matchingByTitle.bookMD5List.contains(document.md5) {
                try? database.addDocument(to: matchingByTitle.id, md5: document.md5)
            }
            targetTopic = matchingByTitle
        } else {
            let now = Date()
            let title = !document.title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                ? document.title.trimmingCharacters(in: .whitespacesAndNewlines)
                : URL(fileURLWithPath: document.filePath).deletingPathExtension().lastPathComponent
            let newTopic = Topic(title: title, bookMD5List: [document.md5], createdAt: now, updatedAt: now)
            try? database.insertTopic(newTopic)
            targetTopic = newTopic
        }

        do {
            var workingDocument = document
            let copyURL = try ManagedDocumentImport.copySource(URL(fileURLWithPath: document.filePath), into: importedDocumentsDirectory)
            workingDocument.filePath = copyURL.path
            // Reload the copy so annotation removal cannot mutate the source PDF object.
            guard let workingPDF = PDFDocument(url: copyURL) else {
                throw CocoaError(.fileReadCorruptFile)
            }
            try database.insertDocument(workingDocument)
            _ = try PDFHighlightImporter.importHighlights(
                from: workingPDF,
                for: workingDocument,
                topicId: targetTopic.id,
                shouldMerge: shouldMerge,
                singleNativeHighlight: singleNativeHighlight,
                database: database
            )
            reloadLibrary()
            reloadStudySet()

            // Open document in reader/study workspace so imported cards are immediately visible
            openFromShelf(topic: targetTopic, document: workingDocument)
        } catch {
            NSAlert(error: error).runModal()
        }
    }

    /// Manually triggers highlight import for a document from context menus or toolbar options.
    @MainActor
    func importPDFHighlightsManually(for document: Document) {
        guard let pdfDoc = PDFDocument(url: URL(fileURLWithPath: document.filePath)) else {
            let alert = NSAlert()
            alert.messageText = "Unable to Open PDF"
            alert.informativeText = "Could not load the PDF document from: \(document.filePath)"
            alert.runModal()
            return
        }
        let count = PDFHighlightImporter.countHighlights(in: pdfDoc)
        if count == 0 {
            let alert = NSAlert()
            alert.messageText = "No Highlights Found"
            alert.informativeText = "No highlight annotations or notes were found in \"\(document.title)\"."
            alert.alertStyle = .informational
            alert.runModal()
            return
        }
        handlePDFHighlightImport(for: document, pdfDocument: pdfDoc, attachToTopic: false)
    }

    func openPDF(url: URL, attachToTopic: Bool = false) {
        openDocument(url: url, attachToTopic: attachToTopic)
    }

    func chooseReplacementPDF() {
        guard let document = activeDocument, document.supportsPDFReplacement,
              pdfUpdateStatus == nil, let window = NSApp.keyWindow ?? NSApp.mainWindow else { return }
        let sourceDatabase = database
        let destination = importedDocumentsDirectory
        let panel = NSOpenPanel()
        panel.title = "Replace PDF"
        panel.message = "Choose a PDF with the same pages in the same order so your notes and highlights stay aligned."
        panel.prompt = "Replace PDF"
        panel.allowedContentTypes = [.pdf]
        panel.beginSheetModal(for: window) { [weak self] response in
            guard response == .OK, let source = panel.url else { return }
            Task {
                await self?.updatePDF(for: document, in: sourceDatabase, window: window, status: "Replacing PDF…") {
                    try PDFDocumentReplacement.replace(document, with: source, in: sourceDatabase, managedDirectory: destination)
                }
            }
        }
    }

    func findPDFReplacementHistory() async -> PDFDocumentReplacement.History? {
        guard let document = activeDocument, document.documentType == "pdf" else { return nil }
        let sourceDatabase = database
        return await Task.detached {
            try? PDFDocumentReplacement.history(for: document, in: sourceDatabase)
        }.value
    }

    func restorePreviousPDF(_ previous: URL) {
        updatePDFVersion(status: "Restoring PDF…") { document, database in
            try PDFDocumentReplacement.restore(document, to: previous, in: database)
        }
    }

    func redoPDFReplacement(_ next: URL) {
        updatePDFVersion(status: "Redoing PDF replacement…") { document, database in
            try PDFDocumentReplacement.redo(document, to: next, in: database)
        }
    }

    private func updatePDFVersion(
        status: String,
        apply: @escaping @Sendable (Document, Database) throws -> (document: Document, manager: PDFDocumentManager)
    ) {
        guard let document = activeDocument, document.documentType == "pdf", pdfUpdateStatus == nil else { return }
        let sourceDatabase = database
        let window = NSApp.keyWindow ?? NSApp.mainWindow
        Task {
            await updatePDF(for: document, in: sourceDatabase, window: window, status: status) {
                try apply(document, sourceDatabase)
            }
        }
    }

    private func updatePDF(
        for document: Document, in database: Database, window: NSWindow?, status: String,
        apply: @escaping @Sendable () throws -> (document: Document, manager: PDFDocumentManager)
    ) async {
        guard pdfUpdateStatus == nil, self.database === database,
              activeDocument?.id == document.id, activeDocument?.filePath == document.filePath else { return }
        pdfUpdateStatus = status
        defer { pdfUpdateStatus = nil }
        do {
            let result = try await Task.detached(priority: .userInitiated, operation: apply).value
            guard self.database === database else { return }
            if let index = documents.firstIndex(where: { $0.id == document.id }) {
                documents[index].filePath = result.document.filePath
                documents[index].totalPages = result.document.totalPages
            }
            if let index = studyDocuments.firstIndex(where: { $0.id == document.id }) {
                studyDocuments[index].filePath = result.document.filePath
                studyDocuments[index].totalPages = result.document.totalPages
            }
            if activeDocument?.id == document.id {
                activeDocument?.filePath = result.document.filePath
                activeDocument?.totalPages = result.document.totalPages
                manager = result.manager
            }
        } catch {
            let alert = NSAlert(error: error)
            alert.messageText = "Unable to Update PDF"
            alert.informativeText = error.localizedDescription
            if let window {
                alert.beginSheetModal(for: window, completionHandler: nil)
            } else {
                alert.runModal()
            }
        }
    }

    private func cacheLength(_ length: Int, for book: Document) {
        guard length > 0, let i = documents.firstIndex(where: { $0.id == book.id }),
              documents[i].totalPages != length else { return }
        try? database.updateDocumentPages(id: book.id, pages: length)
        documents[i].totalPages = length
        if let j = studyDocuments.firstIndex(where: { $0.id == book.id }) {
            studyDocuments[j].totalPages = length
        }
    }

    func savePlayback(_ book: Document, seconds: Int, duration: Int) {
        cacheLength(duration, for: book)
        updatePDFPosition(md5: book.md5, pageIndex: seconds, pageOffsetY: 0)
    }

    func switchToDocument(_ document: Document, clearSelection: Bool = true,
                          prepared: PDFDocumentManager? = nil, restoring: (Int, Double)? = nil,
                          linkedJump: UUID? = nil) {
        flushPendingPositions()
        if clearSelection && activeDocument?.id != document.id {
            selectedCardID = nil
            jumpTarget = nil
        }
        let url = URL(fileURLWithPath: document.filePath, isDirectory: false)
        let type = document.documentType.isEmpty ? MediaDocumentHelper.documentType(for: url) : document.documentType
        let media = type == "video" || type == "audio"
        let needsEdition = !media && prepared == nil && (type != "pdf" || MediaDocumentHelper.isEBook(url: url))
        let loaded = prepared ?? (media || needsEdition ? nil : Self.loadPDFManager(for: document))
        guard media || needsEdition || loaded != nil else { return }

        editionTask?.cancel()
        editionTask = nil
        epub.reset()
        var book = document
        book.lastPageIndex = restoring?.0 ?? documentCurrentPage[book.md5] ?? book.lastPageIndex
        book.lastPageOffsetY = restoring?.1 ?? documentPageOffsets[book.md5] ?? book.lastPageOffsetY
        if let restoring {
            updatePDFPosition(md5: book.md5, pageIndex: restoring.0, pageOffsetY: restoring.1)
        }
        readingHistory.select(book, page: book.lastPageIndex, offset: book.lastPageOffsetY,
                              replay: restoring != nil, linkedJump: linkedJump)
        activeDocument = book
        manager = loaded
        if let loaded { cacheLength(loaded.pageCount, for: book) }
        recordDocumentVisit(document)
        loadBookmarks()
        reloadDocumentCards()
        if needsEdition { prepareEdition(document, url: url) }
    }

    // Select the document immediately so card jumps, bookmarks and tab changes
    // still refer to the requested book while its pages are being prepared.
    private func prepareEdition(_ document: Document, url: URL, options: TypographyOptions? = nil) {
        editionTask?.cancel()
        editionTask = Task { [weak self, bookReader, database] in
            do {
                if options != nil { try await Task.sleep(for: .milliseconds(180)) }
                let loaded = try await bookReader.open(url: url, md5: document.md5, options: options)
                guard !Task.isCancelled, let self, self.database === database,
                      self.activeDocument?.id == document.id, self.activeDocument?.filePath == document.filePath else { return }
                if options != nil {
                    // The user can keep scrolling during conversion. Use the latest position.
                    let oldPage = self.documentCurrentPage[document.md5] ?? document.lastPageIndex
                    let oldCount = max(1, self.manager?.pageCount ?? document.totalPages)
                    let page = min(max(0, loaded.pageCount - 1),
                                   max(0, Int((Double(oldPage) * Double(loaded.pageCount) / Double(oldCount)).rounded())))
                    self.updatePDFPosition(md5: document.md5, pageIndex: page, pageOffsetY: 0)
                    self.activeDocument?.lastPageIndex = page
                    self.activeDocument?.lastPageOffsetY = 0
                    self.activeDocument?.totalPages = loaded.pageCount
                }
                self.cacheLength(loaded.pageCount, for: document)
                self.manager = loaded
                self.editionTask = nil
                self.reloadDocumentCards()
            } catch {
                guard !Task.isCancelled, let self, self.database === database,
                      self.activeDocument?.id == document.id else { return }
                self.editionTask = nil
                self.databaseErrorMessage = error.localizedDescription
            }
        }
    }

    var preparingEdition: Bool { editionTask != nil }

    private nonisolated static func loadPDFManager(for document: Document) -> PDFDocumentManager? {
        let url = URL(fileURLWithPath: document.filePath, isDirectory: false)
        let type = document.documentType.isEmpty ? MediaDocumentHelper.documentType(for: url) : document.documentType
        guard type != "video", type != "audio" else { return nil }
        let plainPDF = document.documentType == "pdf" && !MediaDocumentHelper.isEBook(url: url)
        return try? PDFDocumentManager(url: url, md5: document.md5, knownPlainPDF: plainPDF)
    }

    private nonisolated static func saveDocumentVisit(_ document: Document, topicID: UUID?, at date: Date, in database: Database) throws {
        try database.updateDocumentLastVisited(id: document.id, date: date)
        if let topicID,
           let topic = try database.getTopic(id: topicID),
           topic.bookMD5List.contains(where: { Database.bookHashesMatch($0, document.md5) }) {
            try database.updateTopicUpdatedAt(id: topicID, date: date)
            try database.updateTopicLastDocument(id: topicID, md5: document.md5)
        }
    }

    // Opening a document changes recency, not library membership or review counts.
    // Keep the loaded library snapshot current without scanning the network database.
    private func recordDocumentVisit(_ document: Document) {
        let now = Date()
        let matchingTopicID: UUID? = selectedTopicID.flatMap { id in
            guard let topic = topics.first(where: { $0.id == id }),
                  topic.bookMD5List.contains(where: { Database.bookHashesMatch($0, document.md5) }) else {
                return nil
            }
            return id
        }
        try? database.transaction {
            try Self.saveDocumentVisit(document, topicID: matchingTopicID, at: now, in: database)
        }
        if let index = documents.firstIndex(where: { $0.id == document.id }) {
            documents[index].lastVisited = now
        }
        if let index = studyDocuments.firstIndex(where: { $0.id == document.id }) {
            studyDocuments[index].lastVisited = now
        }
        activeDocument?.lastVisited = now
        if let matchingTopicID, let index = topics.firstIndex(where: { $0.id == matchingTopicID }) {
            topics[index].updatedAt = now
            topics[index].lastDocumentMD5 = document.md5
        }
    }

    func updateTypography(options: TypographyOptions) {
        guard let doc = activeDocument, let manager else { return }
        let original = manager.originalURL ?? URL(fileURLWithPath: doc.filePath, isDirectory: false)
        TypographyPreferences.shared.setOptions(options, forDocumentMD5: doc.md5)
        prepareEdition(doc, url: original, options: options)
    }

    func createVideoExcerptCard(_ range: MediaExcerpt) {
        guard let book = activeDocument, let topicID = selectedTopicID else { return }
        let storage = mediaStorage, db = database
        Task {
            let poster = book.documentType == "audio" ? nil : await Task.detached(priority: .userInitiated) {
                try? storage.generateVideoPosterFrame(url: URL(fileURLWithPath: book.filePath), timestampSeconds: range.start)
            }.value
            guard database === db else { return }
            do {
                let card = range.card(for: book, topic: topicID, after: try db.cardsForTopic(id: topicID), poster: poster)
                try db.insertCard(card)
                guard selectedTopicID == topicID else { return }
                reloadStudySet()
                if activeDocument?.id == book.id { selectedCardID = card.id }
                objectWillChange.send()
            } catch { databaseErrorMessage = error.localizedDescription }
        }
    }

    func loadBookmarks() {
        guard let md5 = activeDocument?.md5 else {
            documentBookmarks = []
            return
        }
        documentBookmarks = (try? database.getBookmarks(for: md5)) ?? []
    }

    func toggleBookmark(pageIndex: Int, isBookmarked: Bool) {
        guard let md5 = activeDocument?.md5 else { return }
        try? database.setBookmark(md5: md5, pageIndex: pageIndex, isBookmarked: isBookmarked)
        if isBookmarked {
            documentBookmarks.insert(pageIndex)
        } else {
            documentBookmarks.remove(pageIndex)
        }
        objectWillChange.send()
    }

    func addCardLink(from sourceID: UUID, to targetID: UUID, label: String = "") {
        guard let topicID = selectedTopicID else { return }
        let link = CardLink(topicId: topicID, sourceCardId: sourceID, targetCardId: targetID, label: label)
        try? database.insertLink(link)
        links = (try? database.linksForTopic(id: topicID)) ?? []
        objectWillChange.send()
    }

    func mergeCards(sourceID: UUID, into targetID: UUID) {
        guard let source = try? database.getCard(id: sourceID),
              let target = try? database.getCard(id: targetID) else { return }
        var merged = target
        if !source.highlightText.isEmpty {
            if merged.highlightText.isEmpty {
                merged.highlightText = source.highlightText
            } else {
                merged.highlightText += "\n\n" + source.highlightText
            }
        }
        if !source.notesText.isEmpty {
            if merged.notesText.isEmpty {
                merged.notesText = source.notesText
            } else {
                merged.notesText += "\n" + source.notesText
            }
        }
        for seg in source.effectiveSegments {
            if !merged.excerptSegments.contains(where: { $0.id == seg.id }) {
                merged.excerptSegments.append(seg)
            }
        }
        for emp in source.emphasisList {
            if !merged.emphasisList.contains(emp) {
                merged.emphasisList.append(emp)
            }
        }
        for r in source.emphasisRects {
            merged.emphasisRects.append(r)
        }
        merged.updatedAt = Date()
        registerCardUndo(oldCard: target, newCard: merged, actionName: "Merge Cards")
        try? database.updateCard(merged)
        try? database.deleteCard(id: sourceID)
        reloadStudySet()
        selectedCardID = targetID
        objectWillChange.send()
    }

    func addComment(to cardID: UUID, comment: String) {
        guard let oldCard = try? database.getCard(id: cardID) else { return }
        let trimmed = comment.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        var card = oldCard
        if card.notesText.isEmpty {
            card.notesText = trimmed
        } else {
            card.notesText += "\n" + trimmed
        }
        card.updatedAt = Date()
        registerCardUndo(oldCard: oldCard, newCard: card, actionName: "Add Comment")
        try? database.updateCard(card)
        reloadStudySet()
        selectedCardID = cardID
        objectWillChange.send()
    }

    func attachExistingDocument(_ document: Document, switchAfterAttach: Bool = true) {
        guard let topicID = selectedTopicID else { return }
        let db = self.database
        let wasInStudyDocuments = studyDocuments.contains(where: { Database.bookHashesMatch($0.md5, document.md5) })
        let hadMD5InTopic = topics.first(where: { $0.id == topicID })?.bookMD5List
            .contains(where: { Database.bookHashesMatch($0, document.md5) }) ?? false

        if !wasInStudyDocuments {
            studyDocuments.append(document)
        }
        if let i = topics.firstIndex(where: { $0.id == topicID }), !hadMD5InTopic {
            topics[i].bookMD5List.append(document.md5)
            topics[i].updatedAt = Date()
        }
        if switchAfterAttach {
            switchToDocument(document)
        }

        pendingDocumentWrites += 1
        let prior = pendingCardWrite
        pendingCardWrite = Task { [weak self] in
            await prior?.value
            let error: Error? = await Task.detached(priority: .userInitiated) {
                do {
                    try db.addDocument(to: topicID, md5: document.md5)
                    return nil
                } catch {
                    return error
                }
            }.value
            await MainActor.run { [weak self] in
                guard let self else { return }
                self.pendingDocumentWrites = max(0, self.pendingDocumentWrites - 1)
                guard self.database === db else { return }
                if let error {
                    if self.selectedTopicID == topicID {
                        if !wasInStudyDocuments {
                            self.studyDocuments.removeAll { Database.bookHashesMatch($0.md5, document.md5) }
                        }
                        if !hadMD5InTopic, let i = self.topics.firstIndex(where: { $0.id == topicID }) {
                            self.topics[i].bookMD5List.removeAll { Database.bookHashesMatch($0, document.md5) }
                        }
                    }
                    self.databaseErrorMessage = error.localizedDescription
                } else {
                    self.scheduleLibraryReloadInBackground()
                }
            }
        }
    }

    func detachDocument(_ document: Document) {
        guard let topicID = selectedTopicID else { return }
        let db = self.database
        let removedIndex = studyDocuments.firstIndex(where: { Database.bookHashesMatch($0.md5, document.md5) })
        let removedMD5Index = topics.first(where: { $0.id == topicID })?.bookMD5List
            .firstIndex(where: { Database.bookHashesMatch($0, document.md5) })
        let previousLastMD5 = topics.first(where: { $0.id == topicID })?.lastDocumentMD5

        studyDocuments.removeAll { Database.bookHashesMatch($0.md5, document.md5) }
        if let i = topics.firstIndex(where: { $0.id == topicID }) {
            topics[i].bookMD5List.removeAll { Database.bookHashesMatch($0, document.md5) }
            if let last = topics[i].lastDocumentMD5, Database.bookHashesMatch(last, document.md5) {
                topics[i].lastDocumentMD5 = nil
            }
            topics[i].updatedAt = Date()
        }
        if let active = activeDocument, Database.bookHashesMatch(active.md5, document.md5) {
            let next = selectedTopic?.lastDocumentMD5.flatMap { lastMD5 in
                studyDocuments.first(where: { $0.md5 == lastMD5 })
            } ?? studyDocuments.first
            if isManagingDocuments {
                // Defer PDF loading until the Manage sheet closes so removing
                // multiple documents in a row never stalls mid-cleanup.
                activeDocument = next
                needsActiveDocumentSyncAfterManage = true
            } else if let next {
                switchToDocument(next)
            } else {
                activeDocument = nil
                manager = nil
                documentCards = []
            }
        }

        pendingDocumentWrites += 1
        let prior = pendingCardWrite
        pendingCardWrite = Task { [weak self] in
            await prior?.value
            let error: Error? = await Task.detached(priority: .userInitiated) {
                do {
                    try db.removeDocument(from: topicID, md5: document.md5)
                    return nil
                } catch {
                    return error
                }
            }.value
            await MainActor.run { [weak self] in
                guard let self else { return }
                self.pendingDocumentWrites = max(0, self.pendingDocumentWrites - 1)
                guard self.database === db else { return }
                if let error {
                    if self.selectedTopicID == topicID {
                        if let removedIndex, !self.studyDocuments.contains(where: { Database.bookHashesMatch($0.md5, document.md5) }) {
                            self.studyDocuments.insert(document, at: min(removedIndex, self.studyDocuments.count))
                        }
                        if let i = self.topics.firstIndex(where: { $0.id == topicID }) {
                            if let removedMD5Index, !self.topics[i].bookMD5List.contains(where: { Database.bookHashesMatch($0, document.md5) }) {
                                self.topics[i].bookMD5List.insert(document.md5, at: min(removedMD5Index, self.topics[i].bookMD5List.count))
                            }
                            if self.topics[i].lastDocumentMD5 == nil {
                                self.topics[i].lastDocumentMD5 = previousLastMD5
                            }
                        }
                    }
                    self.databaseErrorMessage = error.localizedDescription
                } else {
                    self.scheduleLibraryReloadInBackground()
                }
            }
        }
    }

    func finishManagingDocuments() {
        isManagingDocuments = false
        guard needsActiveDocumentSyncAfterManage else { return }
        needsActiveDocumentSyncAfterManage = false
        if let next = activeDocument ?? studyDocuments.first {
            switchToDocument(next)
        } else {
            activeDocument = nil
            manager = nil
            documentCards = []
        }
    }

    func createExcerpt(_ excerpt: PDFExcerpt, colorIndex: Int = 0) {
        let topicID = selectedTopicID ?? ensureTopic().id
        guard !excerpt.recognizeText || excerpt.croppedImageData != nil else {
            databaseErrorMessage = "Could not render this selection. Select a smaller area."
            return
        }

        let db = self.database
        let media = self.mediaStorage
        let prior = pendingCardWrite

        if excerpt.croppedImageData == nil {
            // Fast path for text highlights: display the highlight immediately on @MainActor
            // and persist to SQLite on the serialized background write queue.
            let card = ExcerptCoordinator.makeCard(from: excerpt, topicId: topicID, colorIndex: colorIndex)
            mindMapCards.append(card)
            if let active = activeDocument, Database.bookHashesMatch(active.md5, excerpt.bookMD5) {
                documentCards.append(card)
            }
            selectedCardID = card.id
            selectedPDFCard = card
            activeToolbarOwner = .pdf
            jumpTarget = nil

            pendingCardWrite = Task { [weak self] in
                await prior?.value
                let error: Error? = await Task.detached(priority: .userInitiated) {
                    do {
                        try db.insertCard(card)
                        return nil
                    } catch {
                        return error
                    }
                }.value
                await MainActor.run { [weak self] in
                    guard let self, self.database === db else { return }
                    if let error {
                        self.mindMapCards.removeAll { $0.id == card.id }
                        self.documentCards.removeAll { $0.id == card.id }
                        self.dueFlashcards.removeAll { $0.id == card.id }
                        if self.selectedCardID == card.id {
                            self.selectedCardID = nil
                            self.selectedPDFCard = nil
                        }
                        self.databaseErrorMessage = error.localizedDescription
                    }
                }
            }
            return
        }

        // Image / OCR capture path: save image bytes and insert card off the main thread.
        pendingCardWrite = Task { [weak self] in
            await prior?.value
            let outcome: Result<NoteCard, Error> = await Task.detached(priority: .userInitiated) {
                do {
                    let coordinator = ExcerptCoordinator(database: db, mediaStorage: media)
                    return .success(try coordinator.createCard(from: excerpt, topicId: topicID, colorIndex: colorIndex))
                } catch {
                    return .failure(error)
                }
            }.value
            await MainActor.run { [weak self] in
                guard let self, self.database === db else { return }
                switch outcome {
                case .success(let card):
                    if self.selectedTopicID == topicID {
                        self.mindMapCards.append(card)
                        if let active = self.activeDocument, Database.bookHashesMatch(active.md5, excerpt.bookMD5) {
                            self.documentCards.append(card)
                        }
                    }
                    self.selectedCardID = card.id
                    self.selectedPDFCard = card
                    self.activeToolbarOwner = .pdf
                    self.jumpTarget = nil
                    if excerpt.recognizeText, let data = excerpt.croppedImageData {
                        self.registerCaptureUndo(card, removing: true)
                        self.recognizeCapture(card, data: data)
                    }
                case .failure(let error):
                    self.databaseErrorMessage = error.localizedDescription
                }
            }
        }
    }

    // A capture is an app-owned image card. Undo must never remove a native
    // PDF annotation that happens to cover the same region.
    private func registerCaptureUndo(_ card: NoteCard, removing: Bool) {
        undoManager.registerUndo(withTarget: self) { [weak database] target in
            MainActor.assumeIsolated {
                guard let database, database === target.database else { return }
                do {
                    try database.transaction {
                        let current = try database.getCard(id: card.id)
                        guard current == (removing ? card : nil) else {
                            throw DatabaseError.open("This image card changed in another window.")
                        }
                        if removing { try database.deleteCard(id: card.id) }
                        else { try database.insertCard(card) }
                    }
                    if removing && target.selectedCardID == card.id { target.selectedCardID = nil }
                    target.registerCaptureUndo(card, removing: !removing)
                    target.reloadStudySet()
                } catch { target.databaseErrorMessage = error.localizedDescription }
            }
        }
        undoManager.setActionName("Capture Image + OCR")
        objectWillChange.send()
    }

    private func recognizeCapture(_ card: NoteCard, data: Data) {
        Task { [weak self, database] in
            do {
                let text = try await ImageTextRecognizer.shared.read(data: data)
                guard let self, self.database === database, editingCard?.id != card.id else { return }
                let result = try database.transaction { () -> NoteCard? in
                    guard let next = card.applyingCaptureOCR(text, to: try database.getCard(id: card.id)) else { return nil }
                    try database.updateCard(next)
                    return next
                }
                if let result {
                    registerCardUndo(oldCard: card, newCard: result, actionName: "Recognize Text")
                    if selectedTopicID == card.topicId { reloadStudySet() }
                }
            } catch {
                guard let self, self.database === database else { return }
                databaseErrorMessage = "Image saved. Recognition failed. " + error.localizedDescription
            }
        }
    }

    func select(card: NoteCard) {
        print("[App] select card: id=\(card.id) title='\(card.title)' page=\(card.startPage ?? -1)")
        selectedCardID = card.id
        selectedPDFCard = card
        activeToolbarOwner = .mindMap
        navigateToCard(card)
    }

    func select(cardID: UUID) {
        if let card = mindMapCards.first(where: { $0.id == cardID })
            ?? documentCards.first(where: { $0.id == cardID })
            ?? (try? database.getCard(id: cardID)) {
            select(card: card)
        }
    }

    func selectCardFromPDF(cardID: UUID?) {
        guard let cardID else {
            Swift.print("[App] selectCardFromPDF: deselected")
            selectedCardID = nil
            activeToolbarOwner = .none
            jumpTarget = nil
            return
        }
        if let card = mindMapCards.first(where: { $0.id == cardID })
            ?? documentCards.first(where: { $0.id == cardID })
            ?? (try? database.getCard(id: cardID)) {
            Swift.print("[App] selectCardFromPDF: id=\(card.id) title='\(card.title)' page=\(card.startPage ?? -1)")
            selectedCardID = card.id
            selectedPDFCard = card
            activeToolbarOwner = .pdf
        }
    }

    private var cleaningPageNumberDocuments = Set<String>()

    func cleanExistingNotePageNumbers() {
        guard let manager, cleaningPageNumberDocuments.insert(manager.md5).inserted else { return }
        let md5 = manager.md5, url = manager.url, database = self.database
        Task {
            defer { cleaningPageNumberDocuments.remove(md5) }
            do {
                let changes = try await Task.detached(priority: .userInitiated) {
                    guard let pdf = PDFDocument(url: url) else { throw CocoaError(.fileReadCorruptFile) }
                    let cleaner = PDFNotePageNumberCleaner(document: pdf)
                    return try database.cardsForDocument(md5: md5).compactMap { old -> (NoteCard, NoteCard)? in
                        let new = cleaner.clean(old)
                        return old == new ? nil : (old, new)
                    }
                }.value
                guard self.database === database, PDFPageNumberPreferences.isHidden(for: md5) else { return }
                // Do not overwrite notes edited while the PDF was being scanned.
                let current = try changes.filter { try database.getCard(id: $0.0.id) == $0.0 }
                try applyPageNumberCleanup(current.map { $0.1 }, opposite: current.map { $0.0 })
            } catch {
                let alert = NSAlert()
                alert.messageText = "Could Not Clean Existing Notes"
                alert.informativeText = error.localizedDescription
                alert.runModal()
            }
        }
    }

    private func applyPageNumberCleanup(_ cards: [NoteCard], opposite: [NoteCard]) throws {
        guard !cards.isEmpty else { return }
        try database.transaction {
            for var card in cards {
                card.updatedAt = Date()
                try database.updateCard(card)
                PDFHighlightResolver.invalidateLineRectsCache(for: card.id)
            }
        }
        undoManager.registerUndo(withTarget: self) { target in
            MainActor.assumeIsolated {
                do { try target.applyPageNumberCleanup(opposite, opposite: cards) }
                catch {
                    let alert = NSAlert(); alert.messageText = "Could Not Restore Notes"
                    alert.informativeText = error.localizedDescription; alert.runModal()
                }
            }
        }
        undoManager.setActionName("Remove Page Numbers from Notes")
        reloadStudySet()
        objectWillChange.send()
    }

    private func registerCardUndo(oldCard: NoteCard, newCard: NoteCard, actionName: String) {
        undoManager.registerUndo(withTarget: self) { target in
            MainActor.assumeIsolated {
                target.restoreCard(cardToRestore: oldCard, oppositeCard: newCard, actionName: actionName)
            }
        }
        undoManager.setActionName(actionName)
        objectWillChange.send()
    }

    private func restoreCard(cardToRestore: NoteCard, oppositeCard: NoteCard, actionName: String) {
        undoManager.registerUndo(withTarget: self) { target in
            MainActor.assumeIsolated {
                target.restoreCard(cardToRestore: oppositeCard, oppositeCard: cardToRestore, actionName: actionName)
            }
        }
        undoManager.setActionName(actionName)
        try? database.updateCard(cardToRestore)
        reloadStudySet()
        selectedCardID = cardToRestore.id
        activeToolbarOwner = .mindMap
        navigateToCard(cardToRestore)
        objectWillChange.send()
    }

    private func restoreDeletedCard(_ card: NoteCard) {
        undoManager.registerUndo(withTarget: self) { target in
            MainActor.assumeIsolated {
                target.delete(cardID: card.id)
            }
        }
        undoManager.setActionName("Delete Note")
        if selectedTopicID == card.topicId, !mindMapCards.contains(where: { $0.id == card.id }) {
            mindMapCards.append(card)
            if let active = activeDocument,
               let md5 = card.bookMD5,
               Database.bookHashesMatch(active.md5, md5),
               !documentCards.contains(where: { $0.id == card.id }) {
                documentCards.append(card)
            }
        }
        selectedCardID = card.id
        activeToolbarOwner = .mindMap
        navigateToCard(card)

        let db = self.database
        let prior = pendingCardWrite
        pendingCardWrite = Task { [weak self] in
            await prior?.value
            let error: Error? = await Task.detached(priority: .userInitiated) {
                do {
                    try db.insertCard(card)
                    return nil
                } catch {
                    return error
                }
            }.value
            await MainActor.run { [weak self] in
                guard let self, self.database === db, let error else { return }
                self.mindMapCards.removeAll { $0.id == card.id }
                self.documentCards.removeAll { $0.id == card.id }
                self.dueFlashcards.removeAll { $0.id == card.id }
                self.databaseErrorMessage = error.localizedDescription
            }
        }
    }

    func registerBatchUndo(_ change: MapBatchChange, forward: Bool = false) {
        undoManager.registerUndo(withTarget: self) { target in
            MainActor.assumeIsolated {
                do {
                    try change.replay(in: target.database, forward: forward)
                    target.registerBatchUndo(change, forward: !forward)
                    target.reloadStudySet()
                } catch { NSAlert(error: error).runModal() }
            }
        }
        undoManager.setActionName(change.name)
    }

    private func registerMapUndo(_ move: MapMove) {
        undoManager.registerUndo(withTarget: self) { target in
            MainActor.assumeIsolated {
                do {
                    try target.database.applyMapMove(move)
                    target.registerMapUndo(move.reversed)
                    target.reloadStudySet()
                    target.cardIDToCenter = move.card
                    target.select(cardID: move.card)
                } catch { NSAlert(error: error).runModal() }
            }
        }
        undoManager.setActionName("Move Notes")
    }

    func updateHighlight(
        cardID: UUID,
        segmentID: UUID?,
        newText: String,
        rects: [HighlightRect],
        startPos: CGPoint,
        endPos: CGPoint
    ) {
        guard let oldCard = try? database.getCard(id: cardID) else { return }
        var card = oldCard
        let normalized = PDFHighlightResolver.normalizeExcerptParagraphs(newText)
        if !card.excerptSegments.isEmpty || segmentID != nil {
            var segments = card.effectiveSegments
            if let segmentID, let idx = segments.firstIndex(where: { $0.id == segmentID }) {
                segments[idx].text = normalized
                segments[idx].rects = rects
            } else if let firstIdx = segments.indices.first {
                segments[firstIdx].text = normalized
                segments[firstIdx].rects = rects
            }
            card.excerptSegments = segments
            card.highlightText = segments.map(\.text).joined(separator: "\n\n")
            card.highlightRects = PDFHighlightResolver.deduplicate(segments.flatMap(\.rects))
        } else {
            card.highlightText = normalized
            card.highlightRects = rects
        }
        card.startPage = rects.first?.page ?? card.startPage
        card.endPage = rects.last?.page ?? card.endPage
        card.startPos = startPos
        card.endPos = endPos
        card.updatedAt = Date()
        registerCardUndo(oldCard: oldCard, newCard: card, actionName: "Update Highlight")
        try? database.updateCard(card)
        reloadStudySet()
        selectedCardID = cardID
        activeToolbarOwner = .pdf
        objectWillChange.send()
        Swift.print("[App] updateHighlight completed cardID=\(cardID) segmentID=\(String(describing: segmentID)) newTitle='\(card.title.prefix(30))...' newTextLength=\(card.highlightText.count) rects=\(rects.count)")
    }

    func setCardTitleFromSelection(cardID: UUID, text: String) {
        guard let oldCard = try? database.getCard(id: cardID) else { return }
        let normalized = NoteAbstractValidator.normalizeCardTitle(text)
        if let message = NoteAbstractValidator.validateMindMapCardTitle(normalized, hasExcerpt: oldCard.isFleetingExcerpt).errorMessage {
            NSAlert(error: ZettelValidationError(message: message)).runModal()
            return
        }
        var card = oldCard
        card.title = normalized
        card.updatedAt = Date()
        registerCardUndo(oldCard: oldCard, newCard: card, actionName: "Set Card Title")
        try? database.updateCard(card)
        reloadStudySet()
        selectedCardID = cardID
        activeToolbarOwner = .pdf
        objectWillChange.send()
        Swift.print("[App] setCardTitleFromSelection cardID=\(cardID) newTitle='\(normalized)'")
    }

    func addCommentFromSelection(cardID: UUID, text: String) {
        guard let oldCard = try? database.getCard(id: cardID) else { return }
        var card = oldCard
        if card.notesText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            card.notesText = text
        } else {
            card.notesText = card.notesText + "\n\n" + text
        }
        card.updatedAt = Date()
        registerCardUndo(oldCard: oldCard, newCard: card, actionName: "Add Comment")
        try? database.updateCard(card)
        reloadStudySet()
        selectedCardID = cardID
        activeToolbarOwner = .pdf
        objectWillChange.send()
        Swift.print("[App] addCommentFromSelection cardID=\(cardID) appendedText='\(text)'")
    }

    func updateCardTags(cardID: UUID, tags: [String]) {
        let cached = mindMapCards.first(where: { $0.id == cardID })
            ?? documentCards.first(where: { $0.id == cardID })
        guard let oldCard = cached ?? (try? database.getCard(id: cardID)) else { return }
        guard oldCard.tags != tags else { return }
        var card = oldCard
        card.tags = tags
        card.updatedAt = Date()
        updateCard(card)
    }

    func createExcerptWithComment(_ excerpt: PDFExcerpt, comment: String) {
        let topicID = selectedTopicID ?? ensureTopic().id
        var card = ExcerptCoordinator.makeCard(from: excerpt, topicId: topicID, colorIndex: 0)
        card.notesText = comment
        persistFastTextExcerpt(card, excerpt: excerpt)
    }

    func createExcerptWithTags(_ excerpt: PDFExcerpt, tags: [String]) -> UUID {
        let topicID = selectedTopicID ?? ensureTopic().id
        var card = ExcerptCoordinator.makeCard(from: excerpt, topicId: topicID, colorIndex: 0)
        card.tags = tags
        persistFastTextExcerpt(card, excerpt: excerpt)
        return card.id
    }

    private func persistFastTextExcerpt(_ card: NoteCard, excerpt: PDFExcerpt) {
        let db = self.database
        let prior = pendingCardWrite
        mindMapCards.append(card)
        if let active = activeDocument, Database.bookHashesMatch(active.md5, excerpt.bookMD5) {
            documentCards.append(card)
        }
        selectedCardID = card.id
        selectedPDFCard = card
        activeToolbarOwner = .pdf
        jumpTarget = nil
        pendingCardWrite = Task { [weak self] in
            await prior?.value
            let error: Error? = await Task.detached(priority: .userInitiated) {
                do {
                    try db.insertCard(card)
                    return nil
                } catch {
                    return error
                }
            }.value
            await MainActor.run { [weak self] in
                guard let self, self.database === db else { return }
                if let error {
                    self.mindMapCards.removeAll { $0.id == card.id }
                    self.documentCards.removeAll { $0.id == card.id }
                    self.dueFlashcards.removeAll { $0.id == card.id }
                    if self.selectedCardID == card.id {
                        self.selectedCardID = nil
                        self.selectedPDFCard = nil
                    }
                    self.databaseErrorMessage = error.localizedDescription
                }
            }
        }
    }

    func mergeSelectionIntoCard(cardID: UUID, text: String, rects: [HighlightRect]) {
        guard let oldCard = try? database.getCard(id: cardID) else { return }
        var card = oldCard
        let normalized = PDFHighlightResolver.normalizeExcerptParagraphs(text)
        var segments = card.effectiveSegments
        if segments.isEmpty {
            if !card.highlightText.isEmpty || !card.highlightRects.isEmpty {
                segments.append(ExcerptSegment(id: UUID(), text: card.highlightText, rects: card.highlightRects))
            }
        }
        let newSegment = ExcerptSegment(id: UUID(), text: normalized, rects: rects)
        segments.append(newSegment)
        card.excerptSegments = segments
        card.highlightText = segments.map(\.text).joined(separator: "\n\n")
        let combinedRects = segments.flatMap(\.rects)
        card.highlightRects = PDFHighlightResolver.deduplicate(combinedRects)
        let sortedPages = card.highlightRects.map { $0.page }.sorted()
        if let minP = sortedPages.first { card.startPage = minP }
        if let maxP = sortedPages.last { card.endPage = maxP }
        card.updatedAt = Date()
        registerCardUndo(oldCard: oldCard, newCard: card, actionName: "Merge Highlight")
        try? database.updateCard(card)
        reloadStudySet()
        selectedCardID = cardID
        activeToolbarOwner = .pdf
        objectWillChange.send()
        Swift.print("[App] mergeSelectionIntoCard cardID=\(cardID) totalSegments=\(card.excerptSegments.count) totalRects=\(card.highlightRects.count)")
    }

    func deleteSegment(cardID: UUID, segmentID: UUID) {
        let cachedOld = mindMapCards.first(where: { $0.id == cardID })
            ?? documentCards.first(where: { $0.id == cardID })
        guard let oldCard = cachedOld ?? (try? database.getCard(id: cardID)) else { return }
        var card = oldCard
        var segments = card.effectiveSegments
        let removedSegment = segments.first(where: { $0.id == segmentID })
        segments.removeAll(where: { $0.id == segmentID })
        if segments.isEmpty {
            delete(cardID: cardID)
            return
        }
        if let removed = removedSegment, let mgr = self.manager {
            let dummyCard = NoteCard(
                id: UUID(),
                topicId: card.topicId,
                highlightText: removed.text,
                startPage: removed.rects.first?.page,
                highlightRects: removed.rects
            )
            removeOriginalAnnotations(for: dummyCard, in: mgr.document, fileURL: mgr.url, bookMD5: mgr.md5)
        }
        card.excerptSegments = segments
        card.highlightText = segments.map(\.text).joined(separator: "\n\n")
        card.highlightRects = PDFHighlightResolver.deduplicate(segments.flatMap(\.rects))
        let sortedPages = card.highlightRects.map { $0.page }.sorted()
        card.startPage = sortedPages.first
        card.endPage = sortedPages.last
        let remainingRects = card.highlightRects
        card.emphasisRects.removeAll { emp in
            !remainingRects.contains { r in
                r.page == emp.page && CGRect(x: r.x, y: r.y, width: r.width, height: r.height).insetBy(dx: -4, dy: -4).intersects(CGRect(x: emp.x, y: emp.y, width: emp.width, height: emp.height))
            }
        }
        card.updatedAt = Date()
        registerCardUndo(oldCard: oldCard, newCard: card, actionName: "Delete Excerpt Segment")

        // Apply immediately in memory so the highlight segment disappears right away.
        if let i = mindMapCards.firstIndex(where: { $0.id == cardID }) { mindMapCards[i] = card }
        if let i = dueFlashcards.firstIndex(where: { $0.id == cardID }) { dueFlashcards[i] = card }
        if let i = documentCards.firstIndex(where: { $0.id == cardID }) { documentCards[i] = card }
        if selectedPDFCard?.id == cardID { selectedPDFCard = card }
        selectedCardID = cardID
        activeToolbarOwner = .pdf

        let db = self.database
        let updated = card
        let prior = pendingCardWrite
        pendingCardWrite = Task { [weak self] in
            await prior?.value
            let error: Error? = await Task.detached(priority: .userInitiated) {
                do {
                    try db.updateCard(updated)
                    return nil
                } catch {
                    return error
                }
            }.value
            await MainActor.run { [weak self] in
                guard let self, self.database === db, let error else { return }
                if let i = self.mindMapCards.firstIndex(where: { $0.id == cardID }) { self.mindMapCards[i] = oldCard }
                if let i = self.dueFlashcards.firstIndex(where: { $0.id == cardID }) { self.dueFlashcards[i] = oldCard }
                if let i = self.documentCards.firstIndex(where: { $0.id == cardID }) { self.documentCards[i] = oldCard }
                if self.selectedPDFCard?.id == cardID { self.selectedPDFCard = oldCard }
                self.databaseErrorMessage = error.localizedDescription
            }
        }
    }

    func emphasizeTextInCard(cardID: UUID, text: String, rects: [HighlightRect] = []) {
        guard let oldCard = try? database.getCard(id: cardID) else { return }
        var card = oldCard
        let clean = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !clean.isEmpty else { return }
        if !card.emphasisList.contains(where: { ExcerptSegment.emphasisMatches($0, clean) }) {
            card.emphasisList.append(clean)
        }
        var resolvedRects = rects
        if resolvedRects.isEmpty, let path = activeDocument?.filePath, let doc = PDFDocument(url: URL(fileURLWithPath: path)) {
            var lookupCard = card
            lookupCard.emphasisRects = []
            resolvedRects = PDFHighlightResolver.lineRects(forPhrase: clean, in: lookupCard, in: doc)
        }
        for r in resolvedRects {
            if !card.emphasisRects.contains(where: { $0.page == r.page && abs($0.y - r.y) < 1.0 && abs($0.x - r.x) < 2.0 && abs($0.width - r.width) < 2.0 }) {
                card.emphasisRects.append(r)
            }
        }
        card.updatedAt = Date()
        registerCardUndo(oldCard: oldCard, newCard: card, actionName: "Emphasize Text")
        try? database.updateCard(card)
        reloadStudySet()
        selectedCardID = cardID
        activeToolbarOwner = .pdf
        objectWillChange.send()
        Swift.print("[App] emphasizeTextInCard cardID=\(cardID) emphasisList=\(card.emphasisList) emphasisRects=\(card.emphasisRects.count)")
    }

    func deleteEmphasisInCard(cardID: UUID, text: String, rects: [HighlightRect] = []) {
        guard let oldCard = try? database.getCard(id: cardID) else { return }
        var card = oldCard
        let clean = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if !clean.isEmpty {
            card.emphasisList.removeAll { ExcerptSegment.emphasisMatches($0, clean) }
        } else if !rects.isEmpty && card.emphasisList.count <= 1 {
            card.emphasisList.removeAll()
        } else {
            return
        }

        if card.emphasisList.isEmpty {
            card.emphasisRects = []
        } else if let path = activeDocument?.filePath, let doc = PDFDocument(url: URL(fileURLWithPath: path)) {
            var lookupCard = card
            lookupCard.emphasisRects = []
            var newEmpRects: [HighlightRect] = []
            for phrase in card.emphasisList {
                let pRects = PDFHighlightResolver.lineRects(forPhrase: phrase, in: lookupCard, in: doc)
                for r in pRects {
                    if !newEmpRects.contains(where: { $0.page == r.page && abs($0.y - r.y) < 1.0 && abs($0.x - r.x) < 2.0 && abs($0.width - r.width) < 2.0 }) {
                        newEmpRects.append(r)
                    }
                }
            }
            card.emphasisRects = newEmpRects
        } else if !rects.isEmpty {
            card.emphasisRects.removeAll { emp in
                rects.contains { r in
                    r.page == emp.page &&
                    abs(r.y - emp.y) < 2.0 &&
                    abs(r.x - emp.x) < 4.0
                }
            }
        }

        card.updatedAt = Date()
        registerCardUndo(oldCard: oldCard, newCard: card, actionName: "Delete Emphasis")
        try? database.updateCard(card)
        reloadStudySet()
        selectedCardID = cardID
        activeToolbarOwner = .pdf
        objectWillChange.send()
        Swift.print("[App] deleteEmphasisInCard cardID=\(cardID) text=\(text) remainingEmphasis=\(card.emphasisList)")
    }

    func unfoldAncestors(of cardID: UUID) {
        var current = mindMapCards.first(where: { $0.id == cardID })
            ?? (try? database.getCard(id: cardID))
        var visited = Set<UUID>()
        while let parentID = current?.groupNoteId, !visited.contains(parentID) {
            visited.insert(parentID)
            if let parent = mindMapCards.first(where: { $0.id == parentID }) ?? (try? database.getCard(id: parentID)) {
                if parent.isFolded {
                    toggleFold(cardID: parent.id, folded: false)
                }
                current = parent
            } else {
                break
            }
        }
    }

    func jumpToPDFFromReview(card: NoteCard) {
        isReviewPresented = false
        isInStudyWorkspace = true

        if workspaceMode == .mindMapOnly {
            workspaceMode = .splitView
        }

        if selectedTopicID != card.topicId {
            if let topic = topics.first(where: { $0.id == card.topicId }) ?? (try? database.getTopic(id: card.topicId)) {
                selectTopic(topic)
            }
        }

        if let md5 = card.bookMD5 {
            let doc = studyDocuments.first(where: { $0.md5 == md5 || md5.hasPrefix($0.md5) || $0.md5.hasPrefix(md5) })
                ?? documents.first(where: { $0.md5 == md5 || md5.hasPrefix($0.md5) || $0.md5.hasPrefix(md5) })
                ?? (try? database.document(byMD5: md5))
            if let doc, activeDocument?.md5 != doc.md5 {
                switchToDocument(doc, clearSelection: false)
            }
        }

        unfoldAncestors(of: card.id)

        selectedCardID = card.id
        activeToolbarOwner = .pdf
        cardIDToCenter = card.id
        navigateToCard(card)

        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            self.selectedCardID = card.id
            self.activeToolbarOwner = .pdf
            self.cardIDToCenter = card.id
            self.navigateToCard(card)
        }
    }

    func navigateToCard(_ card: NoteCard) {
        let jumpID = UUID()
        if let md5 = card.bookMD5,
           let document = studyDocuments.first(where: { $0.md5 == md5 || md5.hasPrefix($0.md5) || $0.md5.hasPrefix(md5) }) ?? documents.first(where: { $0.md5 == md5 || md5.hasPrefix($0.md5) || $0.md5.hasPrefix(md5) }) {
            if !studyDocuments.contains(where: { $0.id == document.id }), let topicID = selectedTopicID {
                try? database.addDocument(to: topicID, md5: document.md5)
                reloadStudySet()
            }
            if activeDocument?.md5 != document.md5 {
                switchToDocument(document, clearSelection: false, linkedJump: jumpID)
                guard activeDocument?.id == document.id else { return }
            }
        }

        selectedCardID = card.id

        if card.videoStartTime != nil {
            return
        }

        var card = card
        epub.pending = nil
        if activeDocument?.documentType == "epub" {
            guard let pdf = manager?.document, let located = epub.located(card, in: pdf) else {
                epub.pending = card.id
                jumpTarget = nil
                return
            }
            card = located
        }

        let allRects = !card.effectiveSegments.flatMap(\.rects).isEmpty
            ? card.effectiveSegments.flatMap(\.rects)
            : card.highlightRects

        let targetPage: Int
        if let sp = card.startPage {
            targetPage = sp
        } else if let hp = allRects.first?.page {
            targetPage = hp
        } else {
            return
        }

        let bounds: CGRect
        let pageLines = allRects.filter { $0.page == targetPage }
        if let first = pageLines.first {
            bounds = pageLines.dropFirst().reduce(
                CGRect(x: first.x, y: first.y, width: first.width, height: first.height)
            ) { $0.union(CGRect(x: $1.x, y: $1.y, width: $1.width, height: $1.height)) }
        } else if let firstLine = allRects.first {
            bounds = CGRect(x: firstLine.x, y: firstLine.y, width: firstLine.width, height: firstLine.height)
        } else if let start = card.startPos, let end = card.endPos {
            bounds = CGRect(
                x: min(start.x, end.x),
                y: min(start.y, end.y),
                width: abs(end.x - start.x),
                height: abs(end.y - start.y)
            )
        } else {
            bounds = CGRect(x: 0, y: 0, width: 1, height: 1)
        }
        jumpTarget = PDFJumpTarget(id: jumpID, pageIndex: targetPage, bounds: bounds)
    }

    func deselect() {
        print("[App] deselect called")
        selectedCardID = nil
        activeToolbarOwner = .none
        jumpTarget = nil
    }

    func dropBranch(_ id: UUID, _ drop: MapDrop, _ layer: UUID?, _ frames: [UUID: CGRect]) {
        do {
            guard let move = try database.moveBranch(id, to: drop, layer: layer,
                                                     snapshot: mindMapCards, frames: frames) else { return }
            registerMapUndo(move.reversed)
            cardIDToCenter = id
            reloadStudySet()
            select(cardID: id)
        } catch { NSAlert(error: error).runModal() }
    }

    func toggleFold(cardID: UUID, folded: Bool) {
        try? database.setCardFolded(id: cardID, folded: folded)
        reloadStudySet()
    }

    func moveOutlineCard(_ id: UUID, _ command: OutlineMove) {
        do {
            let layer = MindMapLayers.layer(for: id, cards: mindMapCards)
            guard let move = try database.moveOutlineBranch(id, command, layer: layer,
                                                            snapshot: mindMapCards) else { return }
            registerMapUndo(move.reversed)
            cardIDToCenter = id
            reloadStudySet()
            select(cardID: id)
        } catch { NSAlert(error: error).runModal() }
    }

    func delete(cardID: UUID) {
        let cachedOld = mindMapCards.first(where: { $0.id == cardID })
            ?? documentCards.first(where: { $0.id == cardID })
        let removedLinks = links.filter { $0.sourceCardId == cardID || $0.targetCardId == cardID }
        if let oldCard = cachedOld {
            undoManager.registerUndo(withTarget: self) { target in
                MainActor.assumeIsolated {
                    target.restoreDeletedCard(oldCard)
                }
            }
            undoManager.setActionName("Delete Note")

            // Remove any lingering original highlight annotations on the PDF for this card
            if let mgr = self.manager {
                removeOriginalAnnotations(for: oldCard, in: mgr.document, fileURL: mgr.url, bookMD5: mgr.md5)
            }
        }

        // Remove immediately in memory so deleting a highlight feels instant.
        let removedDue = dueFlashcards.filter { $0.id == cardID }
        mindMapCards.removeAll { $0.id == cardID }
        documentCards.removeAll { $0.id == cardID }
        dueFlashcards.removeAll { $0.id == cardID }
        links.removeAll { $0.sourceCardId == cardID || $0.targetCardId == cardID }
        if selectedCardID == cardID {
            selectedCardID = nil
            activeToolbarOwner = .none
        }
        if selectedPDFCard?.id == cardID {
            selectedPDFCard = nil
        }

        let db = self.database
        let prior = pendingCardWrite
        pendingCardWrite = Task { [weak self] in
            await prior?.value
            let outcome: (fetchedOld: NoteCard?, error: Error?) = await Task.detached(priority: .userInitiated) {
                let fetched = cachedOld == nil ? (try? db.getCard(id: cardID)) : nil
                do {
                    try db.deleteCard(id: cardID)
                    return (fetched, nil)
                } catch {
                    return (fetched, error)
                }
            }.value
            await MainActor.run { [weak self] in
                guard let self, self.database === db else { return }
                if let error = outcome.error {
                    if let rollback = cachedOld ?? outcome.fetchedOld {
                        self.mindMapCards.append(rollback)
                        if let active = self.activeDocument,
                           let md5 = rollback.bookMD5,
                           Database.bookHashesMatch(active.md5, md5) {
                            self.documentCards.append(rollback)
                        }
                        self.dueFlashcards.append(contentsOf: removedDue)
                        self.links.append(contentsOf: removedLinks)
                    }
                    self.databaseErrorMessage = error.localizedDescription
                    return
                }
                if cachedOld == nil, let oldCard = outcome.fetchedOld {
                    self.undoManager.registerUndo(withTarget: self) { target in
                        MainActor.assumeIsolated {
                            target.restoreDeletedCard(oldCard)
                        }
                    }
                    self.undoManager.setActionName("Delete Note")
                }
            }
        }
    }

    private func removeOriginalAnnotations(for card: NoteCard, in document: PDFDocument, fileURL: URL, bookMD5: String) {
        var didRemove = false
        let cardRects = card.effectiveSegments.flatMap(\.rects).isEmpty ? card.highlightRects : card.effectiveSegments.flatMap(\.rects)
        let pagesToCheck = Set(cardRects.map(\.page) + [card.startPage, card.endPage].compactMap { $0 })

        for pageIdx in pagesToCheck {
            guard pageIdx >= 0 && pageIdx < document.pageCount,
                  let page = document.page(at: pageIdx) else { continue }

            let pageRects = cardRects.filter { $0.page == pageIdx }.map { CGRect(x: $0.x, y: $0.y, width: $0.width, height: $0.height) }

            let annotsToRemove = page.annotations.filter { annot in
                guard annot.contents?.hasPrefix("MarginGraph-") != true else { return false }
                let type = annot.type ?? ""
                guard type == "Highlight" || type == "Underline" || type == "StrikeOut" else { return false }

                if pageRects.isEmpty {
                    if let start = card.startPos, let end = card.endPos {
                        let spanBox = CGRect(
                            x: min(start.x, end.x),
                            y: min(start.y, end.y),
                            width: max(abs(end.x - start.x), 10),
                            height: max(abs(end.y - start.y), 10)
                        )
                        return annot.bounds.intersects(spanBox.insetBy(dx: -5, dy: -5))
                    }
                    return false
                }

                return pageRects.contains { r in
                    annot.bounds.intersects(r.insetBy(dx: -4, dy: -4))
                }
            }

            for annot in annotsToRemove {
                page.removeAnnotation(annot)
                didRemove = true
            }
        }

        if didRemove {
            let sidecar1 = fileURL.appendingPathExtension("md5")
            let sidecar2 = fileURL.deletingPathExtension().appendingPathExtension("md5")
            let needsSidecar = !FileManager.default.fileExists(atPath: sidecar1.path)
                && !FileManager.default.fileExists(atPath: sidecar2.path)
            let pdfData = document.dataRepresentation()
            Task.detached(priority: .utility) {
                if needsSidecar {
                    try? bookMD5.write(to: sidecar1, atomically: true, encoding: .utf8)
                }
                if let pdfData {
                    try? pdfData.write(to: fileURL, options: .atomic)
                }
            }
        }
    }

    func changeCardColor(cardID: UUID, colorIndex: Int) {
        let cachedOld = mindMapCards.first(where: { $0.id == cardID })
            ?? documentCards.first(where: { $0.id == cardID })
        if let oldCard = cachedOld {
            var updated = oldCard
            updated.colorIndex = colorIndex
            registerCardUndo(oldCard: oldCard, newCard: updated, actionName: "Change Color")
        }

        if let i = mindMapCards.firstIndex(where: { $0.id == cardID }) { mindMapCards[i].colorIndex = colorIndex }
        if let i = dueFlashcards.firstIndex(where: { $0.id == cardID }) { dueFlashcards[i].colorIndex = colorIndex }
        if let i = documentCards.firstIndex(where: { $0.id == cardID }) { documentCards[i].colorIndex = colorIndex }
        if selectedPDFCard?.id == cardID { selectedPDFCard?.colorIndex = colorIndex }

        let db = self.database
        let prior = pendingCardWrite
        pendingCardWrite = Task { [weak self] in
            await prior?.value
            let outcome: (fetchedOld: NoteCard?, error: Error?) = await Task.detached(priority: .userInitiated) {
                let fetched = cachedOld == nil ? (try? db.getCard(id: cardID)) : nil
                do {
                    try db.setCardColor(id: cardID, colorIndex: colorIndex)
                    return (fetched, nil)
                } catch {
                    return (fetched, error)
                }
            }.value
            await MainActor.run { [weak self] in
                guard let self, self.database === db else { return }
                if let error = outcome.error {
                    if let rollback = cachedOld ?? outcome.fetchedOld {
                        if let i = self.mindMapCards.firstIndex(where: { $0.id == cardID }) { self.mindMapCards[i].colorIndex = rollback.colorIndex }
                        if let i = self.dueFlashcards.firstIndex(where: { $0.id == cardID }) { self.dueFlashcards[i].colorIndex = rollback.colorIndex }
                        if let i = self.documentCards.firstIndex(where: { $0.id == cardID }) { self.documentCards[i].colorIndex = rollback.colorIndex }
                        if self.selectedPDFCard?.id == cardID { self.selectedPDFCard?.colorIndex = rollback.colorIndex }
                    }
                    self.databaseErrorMessage = error.localizedDescription
                    return
                }
                if cachedOld == nil, var oldCard = outcome.fetchedOld {
                    let prev = oldCard
                    oldCard.colorIndex = colorIndex
                    self.registerCardUndo(oldCard: prev, newCard: oldCard, actionName: "Change Color")
                }
            }
        }
    }

    func updateCard(_ card: NoteCard) {
        let existing = mindMapCards.first(where: { $0.id == card.id })
        if let oldCard = existing {
            registerCardUndo(oldCard: oldCard, newCard: card, actionName: "Edit Card")
        }

        // Update in-memory state immediately so closing CardEditorSheet on Return
        // never blocks the main thread on SQLite/SMB writes or a full notebook reload.
        if let index = mindMapCards.firstIndex(where: { $0.id == card.id }) {
            mindMapCards[index] = card
        }
        if let index = dueFlashcards.firstIndex(where: { $0.id == card.id }) {
            dueFlashcards[index] = card
        }
        if let index = documentCards.firstIndex(where: { $0.id == card.id }) {
            documentCards[index] = card
        }
        selectedCardID = card.id
        activeToolbarOwner = .mindMap

        let db = self.database
        let topicID = card.topicId
        let prior = pendingCardWrite
        let needsTagRefresh = existing == nil || existing?.tags != card.tags

        pendingCardWrite = Task { [weak self] in
            await prior?.value
            let worker = Task.detached(priority: .userInitiated) { () -> (old: NoteCard?, error: Error?, dueIDs: Set<UUID>?) in
                let fetchedOld = existing == nil ? (try? db.getCard(id: card.id)) : nil
                do {
                    try db.updateCard(card)
                } catch {
                    return (fetchedOld, error, nil)
                }
                let dueIDs = needsTagRefresh ? (try? db.dueCardIDsForTopic(id: topicID)) : nil
                return (fetchedOld, nil, dueIDs)
            }
            let outcome = await worker.value
            await MainActor.run { [weak self] in
                guard let self, self.database === db else { return }
                if let error = outcome.error {
                    if let rollback = existing ?? outcome.old {
                        if let i = self.mindMapCards.firstIndex(where: { $0.id == card.id }) { self.mindMapCards[i] = rollback }
                        if let i = self.dueFlashcards.firstIndex(where: { $0.id == card.id }) { self.dueFlashcards[i] = rollback }
                        if let i = self.documentCards.firstIndex(where: { $0.id == card.id }) { self.documentCards[i] = rollback }
                    }
                    NSAlert(error: error).runModal()
                    return
                }
                if existing == nil, let oldCard = outcome.old {
                    self.registerCardUndo(oldCard: oldCard, newCard: card, actionName: "Edit Card")
                }
                if let dueIDs = outcome.dueIDs, self.selectedTopicID == topicID {
                    self.dueFlashcards = self.mindMapCards.filter { dueIDs.contains($0.id) }
                    self.reloadLibraryInBackground()
                }
            }
        }
    }

    func createChildCard(under parentID: UUID) {
        _ = ensureTopic()
        if var parent = mindMapCards.first(where: { $0.id == parentID }) ?? (try? database.getCard(id: parentID)), parent.isFolded {
            parent.isFolded = false
            try? database.updateCard(parent)
        }
        guard let parent = mindMapCards.first(where: { $0.id == parentID }) ?? (try? database.getCard(id: parentID)) else { return }

        var allCardsInTopic = (try? database.cardsForTopic(id: parent.topicId)) ?? mindMapCards
        allCardsInTopic = NoteCard.filterMarginNoteDocumentRootCard(from: allCardsInTopic)
        let newCard = MindMapBranch.makeCard(relativeTo: parent, child: true, cards: allCardsInTopic)

        try? database.insertCard(newCard)
        undoManager.registerUndo(withTarget: self) { target in
            MainActor.assumeIsolated {
                target.delete(cardID: newCard.id)
            }
        }
        undoManager.setActionName("Create Child Note")
        selectedCardID = newCard.id
        editingCardTitleID = newCard.id
        activeToolbarOwner = .mindMap
        reloadStudySet()
        objectWillChange.send()
    }

    func createSiblingCard(after siblingID: UUID) {
        _ = ensureTopic()
        guard let sibling = mindMapCards.first(where: { $0.id == siblingID })
            ?? (try? database.getCard(id: siblingID)) else { return }

        var allCardsInTopic = (try? database.cardsForTopic(id: sibling.topicId)) ?? mindMapCards
        allCardsInTopic = NoteCard.filterMarginNoteDocumentRootCard(from: allCardsInTopic)
        let newCard = MindMapBranch.makeCard(relativeTo: sibling, child: false, cards: allCardsInTopic)

        try? database.insertCard(newCard)
        undoManager.registerUndo(withTarget: self) { target in
            MainActor.assumeIsolated {
                target.delete(cardID: newCard.id)
            }
        }
        undoManager.setActionName("Create Sibling Note")
        selectedCardID = newCard.id
        editingCardTitleID = newCard.id
        activeToolbarOwner = .mindMap
        reloadStudySet()
        objectWillChange.send()
    }

    func createFreeNote(at canvasPos: CGPoint) {
        freeNoteDraft = NoteCard(topicId: selectedTopicID ?? UUID(), mindPos: canvasPos)
    }

    func saveFreeNote(_ draft: NoteCard) {
        var newCard = draft
        newCard.title = NoteAbstractValidator.normalizeCardTitle(draft.title)
        guard NoteAbstractValidator.validateMindMapCardTitle(newCard.title, hasExcerpt: newCard.hasExcerptContent).isValid else { return }
        newCard.topicId = selectedTopicID ?? ensureTopic().id
        let newID = newCard.id
        let topicID = newCard.topicId
        let savedCard = newCard

        mindMapCards.append(savedCard)
        undoManager.registerUndo(withTarget: self) { target in
            MainActor.assumeIsolated {
                target.delete(cardID: newID)
            }
        }
        undoManager.setActionName("Create Note")
        selectedCardID = newID
        activeToolbarOwner = .mindMap

        let db = self.database
        let prior = pendingCardWrite
        pendingCardWrite = Task { [weak self] in
            await prior?.value
            let worker = Task.detached(priority: .userInitiated) { () -> (Error?, Set<UUID>?) in
                do {
                    try db.insertCard(savedCard)
                } catch {
                    return (error, nil)
                }
                let dueIDs = try? db.dueCardIDsForTopic(id: topicID)
                return (nil, dueIDs)
            }
            let (error, dueIDs) = await worker.value
            await MainActor.run { [weak self] in
                guard let self, self.database === db else { return }
                if let error {
                    self.mindMapCards.removeAll { $0.id == newID }
                    self.dueFlashcards.removeAll { $0.id == newID }
                    NSAlert(error: error).runModal()
                    return
                }
                if let dueIDs, self.selectedTopicID == topicID {
                    self.dueFlashcards = self.mindMapCards.filter { dueIDs.contains($0.id) }
                }
                self.reloadLibraryInBackground()
            }
        }
    }

    func updateCardTitle(cardID: UUID, title: String) {
        guard var card = mindMapCards.first(where: { $0.id == cardID }) ?? (try? database.getCard(id: cardID)) else { return }
        let normalized = NoteAbstractValidator.normalizeCardTitle(title)
        guard card.title != normalized,
              NoteAbstractValidator.validateMindMapCardTitle(normalized, hasExcerpt: card.isFleetingExcerpt).isValid else { return }
        card.title = normalized
        updateCard(card)
    }

    func importMarginNote() {
        guard !isImportingMarginNote else { return }
        let panel = NSOpenPanel()
        let marginpkgType = UTType(filenameExtension: "marginpkg")
        let marginnotesType = UTType(filenameExtension: "marginnotes")
        let sqliteType = UTType(filenameExtension: "sqlite")
        panel.allowedContentTypes = [marginpkgType, marginnotesType, sqliteType].compactMap { $0 }
        panel.canChooseFiles = true
        panel.canChooseDirectories = true
        panel.allowsMultipleSelection = false

        guard panel.runModal() == .OK, let selected = panel.url else { return }
        var isDirectory: ObjCBool = false
        FileManager.default.fileExists(atPath: selected.path, isDirectory: &isDirectory)
        let sourceURL = isDirectory.boolValue
            ? selected.appendingPathComponent("MarginNotes.sqlite")
            : selected
        Task { await importMarginNoteOrPackage(url: sourceURL) }
    }

    func exportMarkdown() {
        guard let topic = selectedTopic else { return }
        saveExport(
            content: MarkdownExporter.export(topic: topic, cards: mindMapCards),
            suggestedName: "\(topic.exportBasename).md",
            type: UTType(filenameExtension: "md") ?? .plainText
        )
    }

    func exportOPML() {
        guard let topic = selectedTopic else { return }
        saveExport(
            content: OPMLExporter.export(topic: topic, cards: mindMapCards),
            suggestedName: "\(topic.exportBasename).opml",
            type: UTType(filenameExtension: "opml") ?? .xml
        )
    }

    func exportOrg() {
        guard let topic = selectedTopic, !isExportingOrg else { return }
        let cards = mindMapCards
        let documents = studyDocuments
        let sourceDatabase = database
        let destination = externalLibraryDirectory.map { _ in importedDocumentsDirectory }
        isExportingOrg = true
        Task {
            defer { isExportingOrg = false }
            do {
                let legacyDirectory = MarginNoteImporter.defaultDocumentsDirectory
                let exportDocuments: [Document]
                var replacementPaths: [String: String] = [:]
                if let destination {
                    exportDocuments = try await Task.detached(priority: .userInitiated) {
                        try documents.map {
                            try sourceDatabase.relocateLegacyPackageDocument($0, from: legacyDirectory, into: destination)
                        }
                    }.value
                    let managedPath = destination.resolvingSymlinksInPath().standardizedFileURL.path + "/"
                    for document in exportDocuments where document.filePath.hasPrefix(managedPath) {
                        let name = (document.filePath as NSString).lastPathComponent
                        replacementPaths[legacyDirectory.appendingPathComponent(name).path] = document.filePath
                        if let previous = documents.first(where: { $0.id == document.id }),
                           previous.filePath != document.filePath {
                            replacementPaths[previous.filePath] = document.filePath
                        }
                        if exportDocuments.count == 1 { replacementPaths[legacyDirectory.path] = document.filePath }
                    }
                    if database === sourceDatabase {
                        updateRelocatedStudyDocuments(exportDocuments)
                    }
                } else {
                    exportDocuments = documents
                }
                if let result = try await referenceWorkspace.export(topic: topic, cards: cards, documents: exportDocuments,
                                                                     replacementDocumentPaths: replacementPaths) {
                    try sourceDatabase.saveReferenceStudyLink(
                        ReferenceStudyLink(topicID: topic.id, bookMD5: result.bookMD5),
                        bibliography: result.bibliography, key: result.key
                    )
                    showOrgExportResult(url: result.note, key: result.key)
                }
            } catch {
                let alert = NSAlert(error: error)
                if let window = NSApp.keyWindow ?? NSApp.mainWindow {
                    alert.beginSheetModal(for: window, completionHandler: nil)
                } else { alert.runModal() }
            }
        }
    }

    private func updateRelocatedStudyDocuments(_ relocated: [Document]) {
        for document in relocated {
            if let index = documents.firstIndex(where: { $0.id == document.id }), documents[index].filePath != document.filePath {
                documents[index].filePath = document.filePath
            }
            if let index = studyDocuments.firstIndex(where: { $0.id == document.id }), studyDocuments[index].filePath != document.filePath {
                studyDocuments[index].filePath = document.filePath
            }
            if let activeDocument, activeDocument.id == document.id, activeDocument.filePath != document.filePath {
                switchToDocument(document, clearSelection: false)
            }
        }
    }

    private func showOrgExportResult(url: URL, key: String) {
        let alert = NSAlert()
        alert.messageText = "Literature Note Saved"
        alert.informativeText = "\(key)\n\(url.path)"
        alert.addButton(withTitle: "Done")
        alert.addButton(withTitle: "Show in Finder")
        let respond: (NSApplication.ModalResponse) -> Void = { result in
            if result == .alertSecondButtonReturn { NSWorkspace.shared.activateFileViewerSelecting([url]) }
        }
        if let window = NSApp.keyWindow ?? NSApp.mainWindow {
            alert.beginSheetModal(for: window, completionHandler: respond)
        } else { respond(alert.runModal()) }
    }

    func exportAnki() {
        guard let topic = selectedTopic else { return }
        saveExport(
            content: AnkiExporter.export(topic: topic, cards: mindMapCards),
            suggestedName: "\(topic.exportBasename)-anki.tsv",
            type: .tabSeparatedText
        )
    }

    private var reviewRevision = 0

    func refreshReviewShelf() async {
        reviewRevision += 1
        let revision = reviewRevision
        let source = database
        let hasEPUB = documents.contains { $0.documentType == "epub" }
        do {
            let (decks, totals, due, counts, items) = try await source.readSnapshot { [topics] db in
                let decks = try db.allDecks()
                let totals = try db.deckCardCounts()
                let due = try db.dueDeckCardCounts()
                let raw = try db.cardCountsAndDueCountsByTopic()
                let hidden = hasEPUB ? try db.epubShelfExclusions() : nil
                let counts = raw.total.subtractingHiddenHeadings(hidden?.topics ?? [:])
                let scheduled = raw.due.subtractingHiddenHeadings(hidden?.due ?? [:])
                let items = ReviewDeckItem.shelf(
                    decks: decks, notebooks: topics, lastReviewed: try db.allDeckReviews(),
                    deckCounts: { (totals[$0, default: 0], due[$0, default: 0]) },
                    notebookCounts: { (counts[$0, default: 0], scheduled[$0, default: 0]) })
                return (decks, totals, due, counts, items)
            }
            guard source === database, revision == reviewRevision, !Task.isCancelled else { return }
            if customDecks != decks { customDecks = decks }
            if deckCardCounts != totals { deckCardCounts = totals }
            if dueDeckCounts != due { dueDeckCounts = due }
            if cardCounts != counts { cardCounts = counts }
            if reviewDecks != items { reviewDecks = items }
        } catch {
            if !Task.isCancelled, source === database, revision == reviewRevision {
                databaseErrorMessage = error.localizedDescription
            }
        }
    }

    func startReview() {
        guard !dueFlashcards.isEmpty else { return }
        if let topicID = selectedTopicID {
            try? database.recordDeckReview(id: topicID, date: Date())
        }
        activeReviewDeckID = nil
        activeReviewCards = dueFlashcards
        activeReviewDocuments = studyDocuments
        isReviewPresented = true
    }

    func startReviewForDeck(_ deck: ReviewDeckItem) {
        cancelOpening()
        let token = openingID
        let worker = Task.detached(priority: .userInitiated) { [database] in
            try database.transaction(immediate: true) {
                try Task.checkCancellation()
                let now = Date()
                if let id = deck.deckId {
                    return try deck.beginShelfReview(due: database.dueCardsForDeck(deckId: id, date: now),
                                                     all: database.availableForEarlyReview(database.cardsForDeck(deckId: id), now: now),
                                                     database: database, now: now)
                }
                guard let id = deck.topicId else { throw DatabaseError.sqlite("Missing review notebook.") }
                return try deck.beginShelfReview(due: database.dueCardsForTopic(id: id, date: now),
                                                 all: database.availableForEarlyReview(database.cardsForTopic(id: id), now: now),
                                                     database: database, now: now)
            }
        }
        reviewOpening = worker
        Task {
            defer { if token == openingID { reviewOpening = nil } }
            do {
                let queue = try await worker.value
                guard token == openingID, !queue.isEmpty else { return }
                let hashes = Set(queue.compactMap(\.bookMD5))
                activeReviewDocuments = documents.filter { hashes.contains($0.md5) }
                activeReviewDeckID = deck.deckId
                activeReviewCards = queue
                isReviewPresented = true
            } catch {
                if token == openingID { databaseErrorMessage = error.localizedDescription }
            }
        }
    }

    func availableDecksForAddToSheet() -> [ReviewDeckItem] {
        ReviewDeckItem.choices(decks: customDecks, counts: deckCardCounts,
                               notebooks: topics, notebookCounts: cardCounts)
    }

    func addCardsToDeck(topic: UUID, deckId: UUID?, newTitle: String?, cardIds: [UUID]) throws {
        let notebook = deckId.flatMap { id in reviewDecks.first { $0.id == id }?.topicId }
        try database.addBranch(cardIds, topic: topic, deck: deckId, title: newTitle, allowsNotebook: notebook != nil)
        reloadLibrary()
        reloadStudySet()
    }

    func previewNoteLink(_ url: URL) {
        if case .openZettel = DeepLinkHandler.parse(url) { handleDeepLink(url); return }
        guard case .openCard(let id) = DeepLinkHandler.parse(url) else { return }
        guard let card = try? database.cardForNoteLink(id: id) else {
            let alert = NSAlert()
            alert.messageText = "Linked Note Unavailable"
            alert.informativeText = "This note is not in the current library. Import its notebook or switch libraries."
            alert.runModal()
            return
        }
        linkedMindMapCard = card
    }

    func handleDeepLink(_ url: URL) {
        guard let destination = DeepLinkHandler.parse(url) else { return }

        switch destination {
        case .openZettel(let id):
            if isOpeningDatabase { pendingZettel = url; return }
            if isInStudyWorkspace { exitStudyWorkspace() }
            selectedMainTab = .notes
            zettel.open(id)
        case .openTopic(let topicId):
            guard let topic = topics.first(where: { $0.id == topicId }) else { return }
            enterStudyWorkspace(topic: topic)

        case .openCard(let cardId):
            guard let card = try? database.cardForNoteLink(id: cardId) else {
                let alert = NSAlert()
                alert.messageText = "Linked Note Unavailable"
                alert.informativeText = "This note is not in the current library. Import its notebook or switch to the library containing it."
                alert.runModal()
                return
            }
            if selectedTopicID != card.topicId,
               let topic = topics.first(where: { $0.id == card.topicId }) {
                selectTopic(topic)
            } else {
                reloadStudySet()
            }
            if !isInStudyWorkspace { workspaceMode = .splitView }
            isInStudyWorkspace = true
            let visibleCard = (try? database.cardForNoteLink(id: cardId)) ?? card
            select(card: visibleCard)
            cardIDToCenter = visibleCard.id
        }
    }

    private func saveExport(content: String, suggestedName: String, type: UTType) {
        let panel = NSSavePanel()
        panel.allowedContentTypes = [type]
        panel.nameFieldStringValue = suggestedName
        let window = NSApp.keyWindow ?? NSApp.mainWindow
            ?? NSApp.windows.first { $0.canBecomeMain && $0.isVisible && !$0.isMiniaturized }
        let save: (NSApplication.ModalResponse) -> Void = { response in
            guard response == .OK, let url = panel.url else { return }
            do {
                try content.write(to: url, atomically: true, encoding: .utf8)
            } catch {
                let alert = NSAlert(error: error)
                if let window {
                    alert.beginSheetModal(for: window)
                } else {
                    alert.runModal()
                }
            }
        }
        if let window {
            panel.beginSheetModal(for: window, completionHandler: save)
        } else {
            save(panel.runModal())
        }
    }

    private func ensureTopic() -> Topic {
        if let topic = selectedTopic { return topic }
        let topic = Topic(title: "Inbox")
        try? database.insertTopic(topic)
        reloadLibrary()
        selectedTopicID = topic.id
        reloadStudySet()
        return topic
    }

    func createNewTopic(title: String = "MindMap Layer") -> Topic {
        let topic = Topic(title: "\(title) \(topics.count + 1)")
        try? database.insertTopic(topic)
        reloadLibrary()
        selectTopic(topic)
        return topic
    }

    private func resumeEPUBJump(in pdf: PDFDocument) {
        guard let id = epub.pending, id == selectedCardID,
              let card = matchingPDFCards.first(where: { $0.id == id }),
              epub.located(card, in: pdf) != nil else { return }
        navigateToCard(card)
    }

    private func reloadDocumentCards() {
        guard let md5 = manager?.md5 else {
            documentCards = []
            return
        }
        if let book = activeDocument, book.documentType == "epub", let pdf = manager?.document {
            let visible = EPUBPassages.visibleCards(mindMapCards, links: links, book: book, pdf: pdf)
            if visible.count != mindMapCards.count {
                mindMapCards = visible
                let ids = Set(visible.map(\.id))
                dueFlashcards.removeAll { !ids.contains($0.id) }
            }
        }
        // Notebook rendering already owns the topic's cards. Do not fetch every
        // matching card from every notebook again (twice during shelf opening).
        if selectedTopicID != nil {
            documentCards = mindMapCards.filter {
                guard let bookMD5 = $0.bookMD5 else { return false }
                return bookMD5 == md5 || bookMD5.hasPrefix(md5) || md5.hasPrefix(bookMD5)
            }
        } else {
            let rawCards = (try? database.cardsForDocument(md5: md5)) ?? []
            documentCards = NoteCard.filterMarginNoteDocumentRootCard(from: rawCards)
        }
        if activeDocument?.documentType == "epub", let pdf = manager?.document {
            epub.prepare(matchingPDFCards, in: pdf) { [weak self, weak pdf] in
                guard let self, let pdf, self.manager?.document === pdf else { return }
                self.objectWillChange.send()
                self.resumeEPUBJump(in: pdf)
            }
            resumeEPUBJump(in: pdf)
        }
    }
}

// MARK: - Study Workspace Views

struct WorkspaceDocumentTabs: View {
    @ObservedObject var model: AppModel

    var body: some View {
        HStack(spacing: 6) {
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 4) {
                    ForEach(model.studyDocuments, id: \.id) { document in
                        Button {
                            model.switchToDocument(document)
                        } label: {
                            HStack(spacing: 5) {
                                Image(systemName: "doc.fill")
                                    .font(.system(size: 11))
                                Text(document.title)
                                    .font(.system(size: 12))
                                    .lineLimit(1)
                            }
                            .padding(.horizontal, 9)
                            .padding(.vertical, 4)
                            .background(
                                model.activeDocument?.md5 == document.md5
                                    ? Color(red: 0.18, green: 0.65, blue: 0.65).opacity(0.18)
                                    : Color.secondary.opacity(0.08),
                                in: RoundedRectangle(cornerRadius: 4)
                            )
                        }
                        .buttonStyle(.plain)
                        .contextMenu {
                            Button("Detach from Study Set") {
                                model.detachDocument(document)
                            }
                        }
                    }
                }
            }

            Menu {
                if !model.documents.isEmpty {
                    Section("Existing Documents") {
                        ForEach(model.documents, id: \.id) { document in
                            Button(document.title) {
                                model.attachExistingDocument(document)
                            }
                        }
                    }
                }
                Button("Open New Document…") {
                    model.openDocumentPicker(attachToTopic: true)
                }
            } label: {
                HStack(spacing: 2) {
                    Image(systemName: "plus")
                        .font(.system(size: 11))
                    Text("Manage")
                        .font(.system(size: 12))
                }
                .foregroundStyle(.secondary)
            }
            .menuStyle(.borderlessButton)
        }
    }
}

struct StudyWorkspaceView: View {
    @ObservedObject var model: AppModel

    @State private var pdfWidth: CGFloat? = nil
    @State private var savedSplitPDFWidth: CGFloat? = nil
    @State private var dragStartPDFWidth: CGFloat? = nil
    @State private var isDraggingSplitDivider: Bool = false
    @State private var liveDividerX: CGFloat? = nil
    @State private var commitDebounceTask: Task<Void, Never>? = nil
    @State private var outlineWidth: CGFloat = 240
    @State private var outlineFilter = OutlineFilter()
    @State private var dragStartOutlineWidth: CGFloat? = nil
    @State private var bibliographyDocument: Document?
    @State private var mapSearchPanel: MindMapSearchPanel?
    @State private var readerControlsRevealed = false
    @State private var pillGlobalFrame: CGRect = .null
    @State private var toolbarCutouts: [String: NotebookDivider.FloatingToolbarCutout] = [:]
    @State private var pomodoroSessionID = UUID()
    @AppStorage("MarginGraph.showsSplitDocumentTabs") private var showsSplitDocumentTabs = true
    @Environment(\.accessibilityVoiceOverEnabled) private var voiceOverEnabled

    private var showsReaderControls: Bool {
        model.workspaceMode != .readerOnly || model.manager == nil || readerControlsRevealed || voiceOverEnabled
    }

    var body: some View {
        GeometryReader { workspaceGeo in
            let totalWidth = workspaceGeo.size.width
            let totalHeight = workspaceGeo.size.height

            let isReaderOnly = model.workspaceMode == .readerOnly
            let isMindMapOnly = model.workspaceMode == .mindMapOnly
            let showOutline = model.isOutlineVisible
            let currentOutlineWidth = showOutline ? outlineWidth : 0
            let availableMainWidth = max(680, totalWidth - currentOutlineWidth)

            let minPDF: CGFloat = 360
            let minMindMap: CGFloat = 320
            let maxPDF: CGFloat = max(minPDF, availableMainWidth - minMindMap)

            let currentPDFWidth: CGFloat = {
                let base = pdfWidth ?? (availableMainWidth * 0.5)
                return min(max(minPDF, base), maxPDF)
            }()

            let currentMindMapWidth = max(minMindMap, availableMainWidth - currentPDFWidth)
            let committedDividerX = currentOutlineWidth + currentMindMapWidth
            let activeDividerX = (isDraggingSplitDivider && liveDividerX != nil) ? liveDividerX! : committedDividerX

            ZStack(alignment: .topLeading) {
                // 1. Outline Pane (if shown)
                if showOutline {
                    outlinePane
                        .frame(width: outlineWidth, height: totalHeight)
                        .offset(x: 0, y: 0)

                    // Outline separator line
                    Rectangle()
                        .fill(MarginNoteTheme.separatorColor)
                        .frame(width: 1, height: totalHeight)
                        .background(
                            Rectangle()
                                .fill(Color.clear)
                                .frame(width: 7)
                                .contentShape(Rectangle())
                        )
                        .offset(x: outlineWidth, y: 0)
                        .onHover { inside in
                            if inside {
                                NSCursor.resizeLeftRight.set()
                            } else if dragStartOutlineWidth == nil {
                                NSCursor.arrow.set()
                                NSApp.keyWindow?.resetCursorRects()
                            }
                        }
                        .gesture(
                            DragGesture(minimumDistance: 1)
                                .onChanged { gesture in
                                    if dragStartOutlineWidth == nil {
                                        dragStartOutlineWidth = outlineWidth
                                    }
                                    NSCursor.resizeLeftRight.set()
                                    guard let start = dragStartOutlineWidth else { return }
                                    let newW = start + gesture.translation.width
                                    outlineWidth = min(max(180, newW), 340)
                                }
                                .onEnded { _ in
                                    dragStartOutlineWidth = nil
                                    NSCursor.arrow.set()
                                    NSApp.keyWindow?.resetCursorRects()
                                }
                        )
                }

                // 2. MindMap Pane (always kept mounted, offset offscreen when readerOnly)
                mindMapPane
                    .frame(
                        width: isMindMapOnly ? totalWidth : currentMindMapWidth,
                        height: totalHeight
                    )
                    .offset(
                        x: isReaderOnly ? -currentMindMapWidth - 100 : currentOutlineWidth,
                        y: 0
                    )
                    .opacity(isReaderOnly ? 0 : 1)
                    .allowsHitTesting(!isReaderOnly)
                    .zIndex((model.activeToolbarOwner == .mindMap && !isDraggingSplitDivider) ? 250 : 0)

                // 3. Keep the document mounted when the other panes collapse.
                pdfPane
                .frame(
                    width: isReaderOnly ? totalWidth : currentPDFWidth,
                    height: totalHeight
                )
                .offset(
                    x: isReaderOnly ? 0 : (isMindMapOnly ? totalWidth + 100 : currentOutlineWidth + currentMindMapWidth),
                    y: 0
                )
                .opacity(isMindMapOnly ? 0 : 1)
                .allowsHitTesting(!isMindMapOnly)
                .zIndex((model.activeToolbarOwner == .pdf && !isDraggingSplitDivider) ? 250 : 0)

                // 4. Split Divider Line & Pill (only in split / three view)
                if !isReaderOnly && !isMindMapOnly {
                    if isDraggingSplitDivider {
                        Rectangle()
                            .fill(Color.accentColor.opacity(0.85))
                            .frame(width: 2, height: totalHeight)
                            .shadow(color: Color.black.opacity(0.18), radius: 2)
                            .offset(x: activeDividerX - 1, y: 0)
                            .allowsHitTesting(false)
                            .zIndex(350)
                    }

                    Rectangle()
                        .fill(MarginNoteTheme.separatorColor)
                        .frame(width: 1, height: totalHeight)
                        .frame(width: 9, height: totalHeight)
                        .contentShape(Rectangle())
                        .onHover { inside in
                            if inside {
                                NSCursor.resizeLeftRight.set()
                            } else if !isDraggingSplitDivider {
                                NSCursor.arrow.set()
                                NSApp.keyWindow?.resetCursorRects()
                            }
                        }
                        .gesture(
                            makeSplitDragGesture(
                                totalWidth: totalWidth,
                                currentPDFWidth: currentPDFWidth,
                                minPDF: minPDF,
                                maxPDF: maxPDF
                            )
                        )
                        .offset(x: activeDividerX - 4.5, y: 0)
                        .zIndex(150)

                    let localCutouts: [NotebookDivider.FloatingToolbarCutout] = pillGlobalFrame.isNull ? [] : toolbarCutouts.values.map {
                        NotebookDivider.FloatingToolbarCutout(
                            rect: $0.rect.offsetBy(dx: -pillGlobalFrame.minX, dy: -pillGlobalFrame.minY),
                            cornerRadius: $0.cornerRadius
                        )
                    }
                    let pillMask = NotebookDivider.FloatingToolbarCutoutShape(cutouts: localCutouts)
                    splitDividerPill(
                        totalWidth: totalWidth,
                        currentPDFWidth: currentPDFWidth,
                        minPDF: minPDF,
                        maxPDF: maxPDF,
                        hitMask: pillMask
                    )
                    .frame(width: 52, height: 28)
                    .onGeometryChange(for: CGRect.self) { $0.frame(in: .global) } action: {
                        if !isDraggingSplitDivider { pillGlobalFrame = $0 }
                    }
                    .offset(x: activeDividerX - 26, y: totalHeight * NotebookDivider.heightFraction - 14)
                    .zIndex(300)
                }

                // 5. Right edge restore handle (MindMap-only mode; hidden in Document-only mode)
                if isMindMapOnly {
                    edgeRestoreHandle(side: .trailing)
                        .frame(width: 26, height: 28)
                        .offset(x: totalWidth - 26, y: totalHeight * NotebookDivider.heightFraction - 14)
                        .zIndex(300)
                }
            }
            .frame(width: totalWidth, height: totalHeight, alignment: .topLeading)
            .clipped()
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .onChange(of: model.workspaceMode) {
            readerControlsRevealed = false
        }
        .onChange(of: model.selectedTopicID) { outlineFilter = OutlineFilter() }
        .onReceive(NotificationCenter.default.publisher(for: NotebookDivider.FloatingToolbarOverlay.frameDidChange)) { note in
            guard let source = note.userInfo?["source"] as? String,
                  let frame = note.userInfo?["frame"] as? CGRect else { return }
            let radius = (note.userInfo?["radius"] as? CGFloat) ?? 10
            let overlaps = !pillGlobalFrame.isNull && !frame.isNull && !frame.isEmpty
                && pillGlobalFrame.insetBy(dx: -8, dy: -8).intersects(frame)
            if overlaps {
                let next = NotebookDivider.FloatingToolbarCutout(rect: frame, cornerRadius: radius)
                if toolbarCutouts[source] != next {
                    toolbarCutouts[source] = next
                }
            } else if toolbarCutouts[source] != nil {
                toolbarCutouts.removeValue(forKey: source)
            }
        }
        .sheet(item: $model.linkedMindMapCard) { card in
            LinkedMindMapPreview(model: model, destination: card)
        }
        .floatingEditorPanel(item: $model.editingCard) { card, close in
            CardEditorSheet(
                card: card, database: model.database, media: model.mediaStorage,
                onSave: { updated in
                    model.updateCard(updated)
                },
                onDelete: { id in
                    model.delete(cardID: id)
                },
                onClose: close
            )
        }
        .floatingEditorPanel(item: $model.freeNoteDraft) { draft, close in
            CardEditorSheet(card: draft, database: model.database, isNewNote: true, onSave: model.saveFreeNote, onClose: close)
        }
        .sheet(item: $model.cardForAddToDeck) { card in
            AddToDeckSheet(
                card: card,
                allCards: model.mindMapCards,
                existingDecks: model.availableDecksForAddToSheet(),
                onAdd: { deckId, newTitle, cardIds in
                    try model.addCardsToDeck(topic: card.topicId, deckId: deckId, newTitle: newTitle, cardIds: cardIds)
                },
                onDismiss: {
                    model.cardForAddToDeck = nil
                }
            )
        }
        .sheet(isPresented: $model.isManagingDocuments, onDismiss: {
            model.finishManagingDocuments()
        }) {
            StudyDocumentManagementSheet(
                documents: model.studyDocuments,
                allDocuments: model.documents,
                activeDocument: model.activeDocument,
                initialMode: model.studyDocumentSheetMode,
                onSwitchDocument: { doc in
                    model.switchToDocument(doc)
                },
                onDetachDocument: { doc in
                    model.detachDocument(doc)
                },
                onAddExistingDocument: { doc in
                    model.attachExistingDocument(doc, switchAfterAttach: false)
                },
                onImportDocument: {
                    model.isManagingDocuments = false
                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.15) {
                        model.openDocumentPicker(attachToTopic: true)
                    }
                },
                onDismiss: {
                    model.finishManagingDocuments()
                }
            )
        }
        .sheet(item: $bibliographyDocument) { document in
            let database = model.database
            let topicID = model.selectedTopicID
            let includesNotebookLink = model.studyDocuments.count == 1 && model.studyDocuments.first?.id == document.id
            DocumentBibliographySheet(link: { match in
                guard database === model.database else { throw ReferenceStudyError.cannotOpenNotebook }
                try database.linkSuggestedPDF(document, bibliography: match.bibliography,
                                              key: match.entry.key, topicID: topicID)
            }, generate: {
                guard database === model.database else { throw ReferenceStudyError.cannotOpenNotebook }
                return try await model.referenceWorkspace.generateBibliography(
                    for: document, database: database, topicID: topicID
                )
            }) {
                try await model.referenceWorkspace.bibliography(for: document, database: database, topicID: topicID,
                                                                includesNotebookLink: includesNotebookLink)
            }
        }
        .onAppear {
            PomodoroManager.shared.startObservingSystemLifecycle()
            PomodoroManager.shared.beginReadingSession(id: pomodoroSessionID)
        }
        .onDisappear {
            PomodoroManager.shared.endReadingSession(id: pomodoroSessionID)
            commitDebounceTask?.cancel()
            commitDebounceTask = nil
            NSCursor.arrow.set()
            NSApp.keyWindow?.resetCursorRects()
        }
    }

    private func makeSplitDragGesture(
        totalWidth: CGFloat,
        currentPDFWidth: CGFloat,
        minPDF: CGFloat,
        maxPDF: CGFloat
    ) -> some Gesture {
        DragGesture(minimumDistance: 2, coordinateSpace: .global)
            .onChanged { gesture in
                if dragStartPDFWidth == nil {
                    dragStartPDFWidth = currentPDFWidth
                    isDraggingSplitDivider = true
                    NotificationCenter.default.post(name: .marginGraphClearTooltips, object: nil)
                }
                NSCursor.resizeLeftRight.set()
                guard let start = dragStartPDFWidth else { return }
                let candidatePDF = min(max(minPDF, start - gesture.translation.width), maxPDF)
                liveDividerX = totalWidth - candidatePDF
            }
            .onEnded { _ in
                commitDebounceTask?.cancel()
                commitDebounceTask = nil

                if let liveX = liveDividerX {
                    let finalPDF = min(max(minPDF, totalWidth - liveX), maxPDF)
                    self.pdfWidth = finalPDF
                }

                dragStartPDFWidth = nil
                liveDividerX = nil
                isDraggingSplitDivider = false

                NSCursor.arrow.set()
                NSApp.keyWindow?.resetCursorRects()
            }
    }

    private func splitDividerPill(
        totalWidth: CGFloat,
        currentPDFWidth: CGFloat,
        minPDF: CGFloat,
        maxPDF: CGFloat,
        hitMask: NotebookDivider.FloatingToolbarCutoutShape
    ) -> some View {
        NotebookDivider.pill {
            Button {
                guard !isDraggingSplitDivider else { return }
                savedSplitPDFWidth = currentPDFWidth
                model.selectWorkspaceMode(.readerOnly)
            } label: {
                NotebookDivider.arrow("chevron.left")
                    .enlargedHitTarget(width: 20, height: 26)
            }
            .buttonStyle(.plain)
            .hoverHint(isDraggingSplitDivider ? "" : "Collapse MindMap (⌘1)")
            .accessibilityLabel("Collapse MindMap")
        } trailing: {
            Button {
                guard !isDraggingSplitDivider else { return }
                savedSplitPDFWidth = currentPDFWidth
                model.selectWorkspaceMode(.mindMapOnly)
            } label: {
                NotebookDivider.arrow("chevron.right")
                    .enlargedHitTarget(width: 20, height: 26)
            }
            .buttonStyle(.plain)
            .hoverHint(isDraggingSplitDivider ? "" : "Collapse Document (⌘4)")
            .accessibilityLabel("Collapse Document")
        }
        .contentShape(hitMask, eoFill: true)
        .onHover { inside in
            if inside {
                NSCursor.resizeLeftRight.set()
            } else if !isDraggingSplitDivider {
                NSCursor.arrow.set()
                NSApp.keyWindow?.resetCursorRects()
            }
        }
        .simultaneousGesture(
            makeSplitDragGesture(
                totalWidth: totalWidth,
                currentPDFWidth: currentPDFWidth,
                minPDF: minPDF,
                maxPDF: maxPDF
            )
        )
    }

    private enum EdgeSide {
        case leading  // Document-only mode: mindmap is collapsed to the left edge
        case trailing // MindMap-only mode: document is collapsed to the right edge
    }

    private func edgeRestoreHandle(side: EdgeSide) -> some View {
        let isLeading = (side == .leading)
        return Button(action: restoreSplit) {
            NotebookDivider.restore(leading: isLeading)
        }
        .buttonStyle(.plain)
        .enlargedHitTarget(width: 32, height: 34)
        .appTooltip("Restore Split View", shortcut: "⌘2")
        .onHover { inside in
            if inside {
                NSCursor.pointingHand.set()
            } else {
                NSCursor.arrow.set()
                NSApp.keyWindow?.resetCursorRects()
            }
        }
        .gesture(
            DragGesture(minimumDistance: 4)
                .onChanged { gesture in
                    let triggered = isLeading ? (gesture.translation.width > 8) : (gesture.translation.width < -8)
                    if triggered { restoreSplit() }
                }
                .onEnded { _ in
                    NSCursor.arrow.set()
                    NSApp.keyWindow?.resetCursorRects()
                }
        )
    }

    private var readerNavigation: ReaderNavigation? {
        guard model.workspaceMode == .readerOnly else { return nil }
        return ReaderNavigation(
            backTitle: model.selectedMainTab == .reference ? "Back to Reference" : "Back to Notebooks",
            back: model.exitStudyWorkspace,
            restore: restoreSplit
        )
    }

    private func restoreSplit() {
        model.selectWorkspaceMode(.splitView)
        if let savedSplitPDFWidth { pdfWidth = savedSplitPDFWidth }
    }

    private var mindMapPane: some View {
        StudyMindMapPane(model: model) {
            ZStack {
                if model.isMindMapSearchPresented {
                    MindMapSearchBarView(model: model, panel: $mapSearchPanel)
                        .transition(.opacity)
                }
            }
            .allowsHitTesting(model.isMindMapSearchPresented)
            .motionAnimation(MotionTokens.micro, value: model.isMindMapSearchPresented)
            MindMapCanvasView(
                cards: model.displayedMapCards,
                links: model.links,
                batchDatabase: model.database,
                onBatch: { change in
                    model.registerBatchUndo(change)
                    model.reloadStudySet()
                },
                selectedCardID: model.selectedCardID,
                cardIDToCenter: $model.cardIDToCenter,
                editingCardTitleID: $model.editingCardTitleID,
                initialPanOffset: model.currentMindPan,
                initialZoomScale: model.currentMindZoom,
                onViewportChanged: { [weak model] pan, zoom in
                    model?.updateMindMapPosition(pan: pan, zoom: zoom)
                },
                activeToolbarOwner: model.activeToolbarOwner,
                mediaStorage: model.mediaStorage,
                topics: model.topics,
                selectedTopic: model.selectedTopic,
                onSelectTopic: { topic in
                    model.selectTopic(topic)
                },
                onNewTopic: {
                    _ = model.createNewTopic()
                },
                onSelect: { card in
                    if let card { model.select(card: card) } else { model.deselect() }
                },
                onDropBranch: model.dropBranch,
                onToggleFold: { id, folded in
                    if folded, outlineFilter.collapseOnMap(id) { return }
                    model.toggleFold(cardID: id, folded: folded)
                },
                onChangeColor: { cardID, colorIdx in
                    model.changeCardColor(cardID: cardID, colorIndex: colorIdx)
                },
                onDeleteCard: { cardID in
                    model.delete(cardID: cardID)
                },
                onEditCard: { card in
                    model.editingCard = card
                },
                onNewSibling: { cardID in
                    model.createSiblingCard(after: cardID)
                },
                onNewChild: { cardID in
                    model.createChildCard(under: cardID)
                },
                onNewNote: { pos in
                    model.createFreeNote(at: pos)
                },
                onUpdateTitle: { cardID, title in
                    model.updateCardTitle(cardID: cardID, title: title)
                },
                onAddToDeck: { card in
                    model.cardForAddToDeck = card
                },
                onOpenNoteLink: model.previewNoteLink,
                onSaveNoteLinks: model.updateCard,
                searchQuery: model.mindMapSearchQuery,
                searchScope: model.mindMapSearchScope,
                currentSearchMatchID: model.matchingMindMapCards.indices.contains(model.currentMindMapMatchIndex) ? model.matchingMindMapCards[model.currentMindMapMatchIndex].id : nil,
                isSearchActive: model.isMindMapSearchPresented,
                expandedOnMap: outlineFilter.expandedOnMap
            )
        }
        .mindMapSearchPanel(mapSearchPanel, scope: $model.mindMapSearchScope,
                            matches: mapSearchPanel == .results ? model.matchingMindMapCards : [],
                            query: model.mindMapSearchQuery, current: model.selectedCardID,
                            dismiss: { mapSearchPanel = nil }) { card in
            mapSearchPanel = nil
            guard let index = model.matchingMindMapCards.firstIndex(where: { $0.id == card.id }) else { return }
            model.currentMindMapMatchIndex = index
            model.jumpToCurrentMindMapMatch()
        }
    }

    private var outlinePane: some View {
        OutlineSidebarView(
            cards: model.displayedMapCards,
            selectedCardID: model.selectedCardID,
            filter: $outlineFilter,
            onSelect: { card in
                if model.mindMapCards.contains(where: \.isFolded) {
                    let maps = MindMapLayers.Index(model.mindMapCards)
                    outlineFilter.revealOnMap(card.id, in: maps.cards(in: maps.layer(for: card.id)))
                } else {
                    outlineFilter.closeMapPath()
                }
                model.select(card: card)
                model.cardIDToCenter = card.id
            },
            onToggleFold: model.toggleFold,
            onMove: model.moveOutlineCard,
            onDelete: model.delete
        )
    }

    @ViewBuilder
    private var pdfPane: some View {
        if let manager = model.manager {
            let onReplacePDF: (() -> Void)? = model.activeDocument?.supportsPDFReplacement == true
                ? { model.chooseReplacementPDF() }
                : nil
            MarginNotePDFContainerView(
                manager: manager,
                history: model.readingHistory,
                cards: model.activePDFCards,
                selectedCardID: model.selectedCardID,
                activeToolbarOwner: model.activeToolbarOwner,
                jumpTarget: model.jumpTarget,
                studyDocuments: model.studyDocuments,
                activeDocument: model.activeDocument,
                showsDocumentTabBar: !model.studyDocuments.isEmpty && showsSplitDocumentTabs,
                isDocumentTabBarVisible: showsSplitDocumentTabs,
                onToggleDocumentTabBar: !model.studyDocuments.isEmpty ? {
                    showsSplitDocumentTabs.toggle()
                } : nil,
                showsReaderControls: showsReaderControls,
                navigation: readerNavigation,
                onPageClick: model.workspaceMode == .readerOnly ? { readerControlsRevealed.toggle() } : nil,
                currentViewMode: model.workspaceMode.notebookMode,
                onSelectViewMode: { model.selectWorkspaceMode(WorkspaceViewMode($0)) },
                bookmarks: model.documentBookmarks,
                initialPageIndex: model.documentCurrentPage[manager.md5] ?? model.activeDocument?.lastPageIndex ?? 0,
                initialPageOffsetY: model.documentPageOffsets[manager.md5] ?? model.activeDocument?.lastPageOffsetY ?? 0.0,
                // The badge page can differ from the page at the top edge.
                // Save the page and its offset together.
                onPositionChanged: { [weak model] page, offset in
                    model?.updatePDFPosition(md5: manager.md5, pageIndex: page, pageOffsetY: offset)
                },
                onSwitchDocument: { doc in
                    model.switchToDocument(doc)
                },
                onCloseDocument: { doc in
                    if model.studyDocuments.count > 1 {
                        model.detachDocument(doc)
                    }
                },
                onAddDocument: {
                    model.studyDocumentSheetMode = .addExisting
                    model.isManagingDocuments = true
                },
                onManageDocuments: {
                    model.studyDocumentSheetMode = .manage
                    model.isManagingDocuments = true
                },
                onToggleBookmark: { page, isBookmarked in
                    model.toggleBookmark(pageIndex: page, isBookmarked: isBookmarked)
                },
                onExcerpt: { excerpt in
                    model.createExcerpt(excerpt)
                },
                onCreateCardWithColor: { excerpt, colorIdx in
                    model.createExcerpt(excerpt, colorIndex: colorIdx)
                },
                onEditCard: { cardID in
                    if let card = model.mindMapCards.first(where: { $0.id == cardID })
                        ?? (try? model.database.getCard(id: cardID)) {
                        model.editingCard = card
                    }
                },
                onShowInSplitView: { cardID in
                    model.selectWorkspaceMode(.splitView)
                    model.selectCardFromPDF(cardID: cardID)
                    model.cardIDToCenter = cardID
                },
                onChangeCardColor: { cardID, colorIdx in
                    model.changeCardColor(cardID: cardID, colorIndex: colorIdx)
                },
                onDeleteCard: { cardID in
                    model.delete(cardID: cardID)
                },
                onDeleteSegment: { cardID, segmentID in
                    model.deleteSegment(cardID: cardID, segmentID: segmentID)
                },
                onSelectCard: { cardID in
                    model.selectCardFromPDF(cardID: cardID)
                },
                onUpdateCardHighlight: { cardID, segmentID, newText, rects, startPos, endPos in
                    model.updateHighlight(
                        cardID: cardID,
                        segmentID: segmentID,
                        newText: newText,
                        rects: rects,
                        startPos: startPos,
                        endPos: endPos
                    )
                },
                onAsTitle: { cardID, text in
                    model.setCardTitleFromSelection(cardID: cardID, text: text)
                },
                onAddToComments: { cardID, text in
                    model.addCommentFromSelection(cardID: cardID, text: text)
                },
                onUpdateCardTags: { cardID, tags in
                    model.updateCardTags(cardID: cardID, tags: tags)
                },
                onCreateCardWithComment: { excerpt, comment in
                    model.createExcerptWithComment(excerpt, comment: comment)
                },
                onCreateCardWithTags: { excerpt, tags in
                    model.createExcerptWithTags(excerpt, tags: tags)
                },
                onMerge: { cardID, text, rects in
                    model.mergeSelectionIntoCard(cardID: cardID, text: text, rects: rects)
                },
                onEmphasize: { cardID, text, rects in
                    model.emphasizeTextInCard(cardID: cardID, text: text, rects: rects)
                },
                onDeleteEmphasis: { cardID, text, rects in
                    model.deleteEmphasisInCard(cardID: cardID, text: text, rects: rects)
                },
                onUpdateTypography: { [weak model] options in
                    model?.updateTypography(options: options)
                },
                onImportHighlights: { [weak model] in
                    if let doc = model?.activeDocument {
                        model?.importPDFHighlightsManually(for: doc)
                    }
                },
                onReplacePDF: onReplacePDF,
                onFindPDFReplacementHistory: { await model.findPDFReplacementHistory() },
                onRestorePreviousPDF: { model.restorePreviousPDF($0) },
                onRedoPDFReplacement: { model.redoPDFReplacement($0) },
                onCleanPageNumbers: { [weak model] in model?.cleanExistingNotePageNumbers() },
                onOpenBibliography: { bibliographyDocument = model.activeDocument }
            )
        } else if let doc = model.activeDocument, !doc.isMedia {
            VStack(spacing: 12) {
                readerNavigation
                if model.preparingEdition {
                    ProgressView("Opening “\(doc.title)”…")
                } else {
                    Text("Couldn’t open “\(doc.title)”")
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(MarginNoteTheme.control)
        } else if let doc = model.activeDocument, doc.documentType == "video" || doc.documentType == "audio" {
            MediaPlaybackContainerView(
                document: doc,
                history: model.readingHistory,
                savePosition: model.savePlayback,
                cards: model.displayedMapCards,
                selectedCardID: model.selectedCardID,
                studyDocuments: model.studyDocuments,
                mediaStorage: model.mediaStorage,
                showsHeader: true,
                navigation: readerNavigation,
                onSwitchDocument: { doc in
                    model.switchToDocument(doc)
                },
                onCloseDocument: { doc in
                    if model.studyDocuments.count > 1 {
                        model.detachDocument(doc)
                    }
                },
                onAddDocument: {
                    model.studyDocumentSheetMode = .addExisting
                    model.isManagingDocuments = true
                },
                onManageDocuments: {
                    model.studyDocumentSheetMode = .manage
                    model.isManagingDocuments = true
                },
                onSaveExcerpt: model.createVideoExcerptCard,
                onSelectCard: { cardID in model.select(cardID: cardID) },
                onOpenBibliography: { bibliographyDocument = doc }
            )
            .id(doc.id)
        } else {
            VStack(spacing: 12) {
                readerNavigation
                Image(systemName: "doc.richtext")
                    .font(.system(size: 40))
                    .foregroundStyle(.secondary)
                Text("No Document Attached")
                    .font(.headline)
                    .foregroundStyle(.secondary)
                Button("Attach Document…") {
                    model.studyDocumentSheetMode = .addExisting
                    model.isManagingDocuments = true
                }
                .buttonStyle(.borderedProminent)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(MarginNoteTheme.control)
        }
    }
}

// MARK: - Main Application Shell

@main
struct MarginGraphApp: App {
    @StateObject private var model = AppModel()
    @ObservedObject private var libraryManager = LibraryManager.shared
    @State private var isShowingSidebarMenu = false
    @State private var switching = false
    @State private var guide = false
    @State private var settings = false

    private func quickOpen(_ destination: QuickDestination) {
        model.isShelfSearchPresented = false
        model.shelfSearchQuery = ""
        if model.isInStudyWorkspace { model.exitStudyWorkspace() }
        switch destination {
        case .document(let book): model.openDocumentInReader(document: book)
        case .notebook(let topic): model.enterStudyWorkspace(topic: topic)
        case .libraries: model.isShowingManageLibraries = true
        case .citation(let key): model.zettel.onOpenReference?(key)
        case .sync: break // Handled by the shared cloud presenter.
        default:
            model.selectedMainTab = .notes
            model.zettel.quickOpen(destination)
        }
    }

    init() {
        NSScrollView.installFloatingOverlayScrollers()
        NSApplication.shared.setActivationPolicy(.regular)
        MainActor.assumeIsolated {
            BeachballWatchdog.shared.start()
        }
    }

    private func updateWatchdogContext() {
        let doc = model.activeDocument?.title ?? "-"
        let topic = model.selectedTopic?.title ?? "-"
        let summary = "tab=\(model.selectedMainTab.rawValue) study=\(model.isInStudyWorkspace) mode=\(model.workspaceMode.rawValue) topic=\(topic) doc=\(doc) db=\(model.activeDatabaseName) loading=\(model.isOpeningDatabase)"
        BeachballWatchdog.shared.setContext(summary)
    }

    var body: some Scene {
        WindowGroup {
            ZStack {
                HStack(spacing: 0) {
                    // Left MarginNote 3 Sidebar (shelves only, hidden inside Study Workspace)
                    if !model.isInStudyWorkspace {
                        MarginNoteSidebar(
                            selectedTab: $model.selectedMainTab,
                            isMenuPresented: $isShowingSidebarMenu,
                            isSearchActive: model.isShelfSearchPresented,
                            recentBackupPaths: model.recentDatabasePaths,
                            libraries: LibraryManager.shared.libraries,
                            isExternalDatabase: model.isExternalDatabase,
                            activeDatabaseName: model.activeDatabaseName,
                            onCapture: { model.capturingThought = true },
                            onSearch: {
                                MotionTokens.withMotion(MotionTokens.micro, reduceMotion: NSWorkspace.shared.accessibilityDisplayShouldReduceMotion) {
                                    model.isShelfSearchPresented.toggle()
                                }
                            },
                            onHelp: { guide = true },
                            onOpenMarginNoteBackup: {
                                model.openMarginNoteBackupPicker()
                            },
                            onSelectRecentBackup: { path in
                                Task { @MainActor in
                                    await model.openMarginNoteBackup(at: URL(fileURLWithPath: path))
                                }
                            },
                            onSelectLibrary: { entry in
                                if entry.isBuiltIn {
                                    model.switchToDefaultDatabase()
                                } else {
                                    Task { @MainActor in
                                        await model.openMarginNoteBackup(at: URL(fileURLWithPath: entry.path))
                                    }
                                }
                            },
                            onManageLibraries: {
                                model.isShowingManageLibraries = true
                            },
                            onSwitchToDefaultDatabase: {
                                model.switchToDefaultDatabase()
                            },
                            onImportDocument: {
                                model.openDocumentPicker(attachToTopic: false)
                            },
                            onSettings: { settings = true }
                        )
                        .onChange(of: model.selectedMainTab) { _, _ in
                            isShowingSidebarMenu = false
                            model.flushPendingPositions()
                            model.isInStudyWorkspace = false
                            model.isShelfSearchPresented = false
                            model.shelfSearchQuery = ""
                        }
                        .transition(.move(edge: .leading))
                    }

                    // Main Content View
                    Group {
                        if model.isInStudyWorkspace {
                            StudyWorkspaceView(model: model)
                                .environment(\.zettelNavigation, model.zettelNavigation)
                                .environment(\.zettelSourceDocument, model.activeDocument)
                        } else {
                            switch model.selectedMainTab {
                            case .document:
                                DocumentShelfView(
                                    documents: model.documents,
                                    folders: model.documentFolders,
                                    topics: model.topics,
                                    documentCardCounts: model.documentCardCounts,
                                    isSearchPresented: $model.isShelfSearchPresented,
                                    searchQuery: $model.shelfSearchQuery,
                                    onOpenDocument: { doc in
                                        model.openDocumentInReader(document: doc)
                                    },
                                    onImportDocument: {
                                        model.openDocumentPicker(attachToTopic: false)
                                    },
                                    onImportURLs: { urls in model.openOrImportFiles(urls: urls) },
                                    onDeleteDocument: { doc in
                                        model.deleteDocument(doc)
                                    },
                                    onRenameDocument: { doc, newTitle in
                                        model.renameDocument(doc, newTitle: newTitle)
                                    },
                                    onCreateFolder: { name, parentID in
                                        model.createFolder(name: name, parentId: parentID)
                                    },
                                    onRenameFolder: { id, name in
                                        model.renameFolder(id: id, newName: name)
                                    },
                                    onDeleteFolder: { id in
                                        model.deleteFolder(id: id)
                                    },
                                    onDeleteItems: { docs, folderIDs, afterLocalDelete in
                                        model.deleteShelfItemsInBackground(
                                            documents: docs,
                                            folders: folderIDs,
                                            afterLocalDelete: afterLocalDelete
                                        )
                                    },
                                    onMoveDocument: { doc, folderID in
                                        model.moveDocument(doc, to: folderID)
                                    },
                                    moveLibraries: libraryManager.libraries.filter {
                                        !libraryManager.isLibrary(entry: $0, matchesPath: model.activeDatabaseURL?.path ?? "")
                                    },
                                    onMoveToLibrary: { ids, library in
                                        try await model.moveDocuments(ids, to: library)
                                    },
                                    onMoveFolder: { folder, parentID in
                                        model.moveFolder(folder, to: parentID)
                                    },
                                    onAddToStudy: { docs, topicID, newTitle in
                                        model.addDocumentsToStudy(documents: docs, targetTopicID: topicID, newTopicTitle: newTitle)
                                    },
                                    onExportDocumentMarginPkg: { doc in
                                        model.exportDocumentAsMarginPkg(document: doc)
                                    },
                                    onExportFolderMarginPkg: { folder in
                                        model.exportFolderAsMarginPkg(folder: folder)
                                    },
                                    onManageLibraries: {
                                        model.isShowingManageLibraries = true
                                    },
                                    onImportHighlights: { doc in
                                        model.importPDFHighlightsManually(for: doc)
                                    }
                                )
                            case .study:
                                StudyNotebooksView(
                                    topics: model.topics,
                                    documents: model.documents,
                                    database: model.database,
                                    cardCounts: model.cardCounts,
                                    isSearchPresented: $model.isShelfSearchPresented,
                                    searchQuery: $model.shelfSearchQuery,
                                    onOpenTopic: { topic in
                                        model.enterStudyWorkspace(topic: topic)
                                    },
                                    onCreateTopic: {
                                        model.createTopic()
                                    },
                                    onDeleteTopic: { topic in
                                        do { try model.deleteNotebooks(NotebookRemoval(topics: [topic], counts: model.cardCounts)) }
                                        catch { model.databaseErrorMessage = error.localizedDescription }
                                    },
                                    onRenameTopic: { topic, newTitle in
                                        model.renameTopic(topic, newTitle: newTitle)
                                    },
                                    onDeleteSelection: model.deleteNotebooks
                                )
                            case .notes:
                                ZettelPage(model: model, isSearchPresented: $model.isShelfSearchPresented,
                                           searchQuery: $model.shelfSearchQuery)
                            case .review:
                                ReviewDecksView(
                                    decks: model.reviewDecks, customDecks: model.customDecks,
                                    topics: model.topics, database: model.database,
                                    isSearchPresented: $model.isShelfSearchPresented,
                                    searchQuery: $model.shelfSearchQuery,
                                    onStartReview: model.startReviewForDeck,
                                    onOpenTopic: model.enterStudyWorkspace,
                                    onChange: model.reloadLibrary
                                )
                                .environment(\.reviewWorkspace, model.zettel)
                                .environment(\.zettelNavigation, model.zettelNavigation)
                                .task(id: ObjectIdentifier(model.database)) { await model.refreshReviewShelf() }
                            case .reference:
                                ReferencePage(
                                    workspace: model.referenceWorkspace,
                                    model: model,
                                    isSearchPresented: $model.isShelfSearchPresented,
                                    search: $model.shelfSearchQuery
                                )
                                    .environment(\.zettelNavigation, model.zettelNavigation)
                            }
                        }
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                }

                if model.isLoadingLibrary || model.isImportingMarginNote || model.isExportingDocument || model.isExportingOrg || model.pdfUpdateStatus != nil {
                    LibraryLoadingOverlay(
                        message: model.pdfUpdateStatus ?? (model.isExportingOrg ? "Preparing literature note…" :
                                 model.isExportingDocument ? "Exporting PDF and notes…" :
                                 model.isImportingMarginNote ? "Importing MarginNote notes…" :
                                 (model.databaseOpeningStatus.isEmpty ? "Loading library..." : model.databaseOpeningStatus))
                    )
                    .zIndex(999)
                }

                // In-window floating popup menu for sidebar ellipsis button (guaranteed inside window boundary)
                if isShowingSidebarMenu && !model.isInStudyWorkspace {
                    Color.black.opacity(0.001)
                        .ignoresSafeArea()
                        .onTapGesture {
                            MotionTokens.withMotion(MotionTokens.popoverExit, reduceMotion: NSWorkspace.shared.accessibilityDisplayShouldReduceMotion) {
                                isShowingSidebarMenu = false
                            }
                        }

                    VStack {
                        Spacer()
                        HStack(alignment: .bottom, spacing: 0) {
                            SidebarActionCardView(
                                onOpenMarginNoteBackup: {
                                    isShowingSidebarMenu = false
                                    DispatchQueue.main.async {
                                        model.openMarginNoteBackupPicker()
                                    }
                                },
                                recentBackupPaths: model.recentDatabasePaths,
                                isExternalDatabase: model.isExternalDatabase,
                                activeDatabaseName: model.activeDatabaseName,
                                onSelectRecentBackup: { path in
                                    isShowingSidebarMenu = false
                                    Task { @MainActor in
                                        await model.openMarginNoteBackup(at: URL(fileURLWithPath: path))
                                    }
                                },
                                onSwitchToDefaultDatabase: {
                                    isShowingSidebarMenu = false
                                    model.switchToDefaultDatabase()
                                },
                                onImportDocument: {
                                    isShowingSidebarMenu = false
                                    model.openDocumentPicker(attachToTopic: false)
                                },
                                onCreateFolder: nil,
                                onHelp: {
                                    isShowingSidebarMenu = false
                                    guide = true
                                },
                                onDismiss: {
                                    MotionTokens.withMotion(MotionTokens.popoverExit, reduceMotion: NSWorkspace.shared.accessibilityDisplayShouldReduceMotion) {
                                        isShowingSidebarMenu = false
                                    }
                                }
                            )
                            .shelfMenuBackground(Color(NSColor.windowBackgroundColor))
                            .padding(.leading, ShelfMenuLayout.sidebarInset)
                            .padding(.bottom, ShelfMenuLayout.bottomInset)

                            Spacer()
                        }
                    }
                    .zIndex(600)
                    .transition(MotionTokens.popoverTransition(
                        anchor: .bottomLeading,
                        reduceMotion: NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
                    ))
                    .onExitCommand {
                        MotionTokens.withMotion(MotionTokens.popoverExit, reduceMotion: NSWorkspace.shared.accessibilityDisplayShouldReduceMotion) {
                            isShowingSidebarMenu = false
                        }
                    }
                }
            }
            .frame(minWidth: 1050, maxWidth: .infinity, minHeight: 680, maxHeight: .infinity)
            .tooltipContainer()
            .quickSwitcher($switching, database: model.database,
                           references: model.referenceWorkspace.quickEntries, perform: quickOpen)
            .cloudLibrary(model.database, libraryName: libraryManager.libraries.first {
                guard let path = model.activeDatabaseURL?.path else { return $0.isBuiltIn }
                return $0.path == path || $0.workingFolderPath == path
            }?.displayName ?? model.activeDatabaseName, media: model.mediaStorage.directoryURL,
                          paused: model.isOpeningDatabase || model.isImportingMarginNote,
                          image: { [media = model.mediaStorage] in media.loadImage(hash: $0) },
                          onOpen: { id in
                let db = model.database
                switch id.kind {
                case .document:
                    if let book = try? db.allDocuments().first(where: { CloudID.book($0) == id }) {
                        quickOpen(.document(book))
                    }
                case .notebook:
                    if let topic = try? db.allTopics().first(where: { $0.id == id.uuid }) {
                        quickOpen(.notebook(topic))
                    }
                default:
                    break
                }
            }) { url, notebooks in
                model.reloadLibraryInBackground()
                if model.isInStudyWorkspace, let id = model.selectedTopicID, notebooks.contains(id) {
                    model.reloadStudySet()
                }
                model.referenceWorkspace.refreshCloud(url)
            }
            .modifier(AppSettings(presented: $settings))
            .pomodoroBreakReminder()
            .alert("Database Error", isPresented: Binding(
                get: { model.databaseErrorMessage != nil && !model.isShowingManageLibraries },
                set: { if !$0 { model.databaseErrorMessage = nil } }
            )) {
                Button("OK") { model.databaseErrorMessage = nil }
            } message: {
                Text(model.databaseErrorMessage ?? "")
            }
            .navigationTitle("MarginGraph" + (model.isExternalDatabase ? " — \(model.activeDatabaseName) [External Backup]" : ""))
            .sheet(isPresented: $guide) { WorkflowGuide() }
            .sheet(isPresented: $model.capturingThought) {
                QuickFleetingCapture(store: model.zettel)
            }
            .sheet(isPresented: $model.isShowingManageLibraries) {
                LibraryManagementView(model: model)
            }
            .sheet(isPresented: $model.isReviewPresented) {
                FlashcardReviewView(
                    cards: model.activeReviewCards, deck: model.activeReviewDeckID,
                    documents: model.activeReviewDocuments.isEmpty ? model.studyDocuments : model.activeReviewDocuments,
                    database: model.database,
                    mediaStorage: model.mediaStorage,
                    onJumpToPDF: { card in
                        model.jumpToPDFFromReview(card: card)
                    },
                    onDismiss: {
                        model.isReviewPresented = false
                        if model.isInStudyWorkspace { model.reloadStudySet() }
                        Task { await model.refreshReviewShelf() }
                    }
                )
            }
            .onOpenURL { url in
                if url.isFileURL {
                    model.openOrImportFiles(urls: [url])
                } else {
                    model.handleDeepLink(url)
                }
            }
            .onChange(of: model.selectedMainTab) { updateWatchdogContext() }
            .onChange(of: model.isInStudyWorkspace) { updateWatchdogContext() }
            .onChange(of: model.workspaceMode) { updateWatchdogContext() }
            .onChange(of: model.activeDocument?.id) { updateWatchdogContext() }
            .onChange(of: model.selectedTopic?.id) { updateWatchdogContext() }
            .onAppear {
                PomodoroManager.shared.startObservingSystemLifecycle()
                updateWatchdogContext()
                DispatchQueue.main.async {
                    NSApp.setActivationPolicy(.regular)
                    // The Dock can retain the previous tile after an in-place app update.
                    // Read the signed resource directly, bypassing the system icon cache.
                    if let name = Bundle.main.object(forInfoDictionaryKey: "CFBundleIconFile") as? String,
                       let url = Bundle.main.url(forResource: name, withExtension: nil),
                       let icon = NSImage(contentsOf: url) {
                        NSApp.applicationIconImage = icon
                    }
                    NSApp.activate(ignoringOtherApps: true)
                    if let window = NSApp.windows.first(where: { $0.canBecomeMain }) {
                        window.makeKeyAndOrderFront(nil)
                        if let screen = window.screen ?? NSScreen.main {
                            let screenRect = screen.visibleFrame
                            let targetWidth = min(1440, screenRect.width * 0.92)
                            let targetHeight = min(920, screenRect.height * 0.90)
                            if window.frame.width < 1250 || window.frame.height < 780 {
                                let x = screenRect.midX - targetWidth / 2
                                let y = screenRect.midY - targetHeight / 2
                                window.setFrame(NSRect(x: x, y: y, width: targetWidth, height: targetHeight), display: true, animate: false)
                            }
                        }
                    }
                }
            }
        }
        .windowStyle(.hiddenTitleBar)
        .defaultSize(width: 1440, height: 920)
        .commands {
            CommandGroup(replacing: .appSettings) {
                Button("Settings…") { settings = true }.keyboardShortcut(",", modifiers: .command)
            }
            CommandGroup(replacing: .help) {
                Button("Shortcuts & Workflows") { guide = true }
                    .keyboardShortcut("/", modifiers: [.command, .shift])
            }
            CommandGroup(replacing: .newItem) {
                Button("Quick Switcher") { switching.toggle() }
                    .keyboardShortcut("k", modifiers: .command)
                    .disabled(model.isOpeningDatabase || model.capturingThought)
                if model.selectedMainTab == .notes && !model.isInStudyWorkspace {
                    Button("New Note") { NotificationCenter.default.post(name: .notesNew, object: nil) }
                        .keyboardShortcut("n", modifiers: .command)
                        .disabled(model.isOpeningDatabase || model.capturingThought)
                }
                Button("Quick Fleeting Capture") { model.capturingThought = true }
                    .keyboardShortcut("n", modifiers: [.command, .shift])
                    .disabled(model.isOpeningDatabase || model.capturingThought)

                Button(LibraryCommand.open.rawValue) {
                    model.openDocumentPicker(attachToTopic: false)
                }
                .keyboardShortcut(LibraryCommand.open.shortcut)

                Button(LibraryCommand.backup.rawValue) {
                    model.openMarginNoteBackupPicker()
                }
                .keyboardShortcut(LibraryCommand.backup.shortcut)

                Divider()

                let isAlreadyInDefault = model.isExternalDatabase
                    ? (LibraryManager.shared.defaultLibrary != nil && LibraryManager.shared.isLibrary(entry: LibraryManager.shared.defaultLibrary!, matchesPath: model.activeDatabaseURL?.path ?? ""))
                    : (LibraryManager.shared.defaultLibrary?.isBuiltIn ?? true)

                Button("Switch to Default Library") {
                    model.switchToDefaultDatabase()
                }
                .disabled(isAlreadyInDefault)

                Divider()

                Button(LibraryCommand.manage.rawValue) {
                    model.isShowingManageLibraries = true
                }
                .keyboardShortcut(LibraryCommand.manage.shortcut)

                if !model.recentDatabasePaths.isEmpty {
                    Menu(RecentLibraries.title) {
                        ForEach(model.recentDatabasePaths, id: \.self) { path in
                            Button(URL(fileURLWithPath: path).lastPathComponent) {
                                Task { @MainActor in
                                    await model.openMarginNoteBackup(at: URL(fileURLWithPath: path))
                                }
                            }
                        }
                    }
                }
            }

            CommandGroup(replacing: .undoRedo) {
                Button("Undo") {
                    let responder = NSApp.keyWindow?.firstResponder ?? NSApp.mainWindow?.firstResponder
                    if let editor = responder as? NSTextView,
                       let um = editor.undoManager,
                       um !== model.undoManager,
                       um.canUndo {
                        um.undo()
                        editor.didChangeText()
                    } else if model.selectedMainTab == .notes && !model.isInStudyWorkspace {
                        model.zettel.undo()
                    } else if model.canUndo {
                        model.undo()
                    }
                }
                .keyboardShortcut("z", modifiers: .command)

                Button("Redo") {
                    let responder = NSApp.keyWindow?.firstResponder ?? NSApp.mainWindow?.firstResponder
                    if let editor = responder as? NSTextView,
                       let um = editor.undoManager,
                       um !== model.undoManager,
                       um.canRedo {
                        um.redo()
                        editor.didChangeText()
                    } else if model.selectedMainTab == .notes && !model.isInStudyWorkspace {
                        model.zettel.redo()
                    } else if model.canRedo {
                        model.redo()
                    }
                }
                .keyboardShortcut("z", modifiers: [.command, .shift])
            }

            CommandMenu("Workspace") {
                if !model.isInStudyWorkspace {
                    ForEach(MainNavigationTab.allCases) { tab in
                        Button(tab.rawValue) {
                            guard let window = NSApp.keyWindow, window.attachedSheet == nil,
                                  window.sheetParent == nil,
                                  (window.firstResponder as? NSTextInputClient)?.hasMarkedText() != true else { return }
                            isShowingSidebarMenu = false
                            model.isShelfSearchPresented = false
                            model.selectedMainTab = tab
                        }.keyboardShortcut(tab.shortcut)
                    }
                } else {
                    Button(NotebookViewMode.document.rawValue) {
                        model.selectWorkspaceMode(.readerOnly)
                    }
                    .keyboardShortcut(NotebookViewMode.document.shortcut)

                    Button(NotebookViewMode.split.rawValue) {
                        model.selectWorkspaceMode(.splitView)
                    }
                    .keyboardShortcut(NotebookViewMode.split.shortcut)

                    Button(NotebookViewMode.three.rawValue) {
                        model.selectWorkspaceMode(.threeView)
                    }
                    .keyboardShortcut(NotebookViewMode.three.shortcut)

                    Button(NotebookViewMode.map.rawValue) {
                        model.selectWorkspaceMode(.mindMapOnly)
                    }
                    .keyboardShortcut(NotebookViewMode.map.shortcut)

                    Divider()

                    Button(model.isOutlineVisible ? "Hide Outline" : "Show Outline") {
                        model.toggleOutline()
                    }
                    .keyboardShortcut(NotebookViewMode.outlineShortcut)
                }

                Divider()

                Button("Zoom In") {
                    NotificationCenter.default.post(name: .marginGraphZoomIn, object: nil)
                }
                .keyboardShortcut("+", modifiers: .command)

                Button("Zoom Out") {
                    NotificationCenter.default.post(name: .marginGraphZoomOut, object: nil)
                }
                .keyboardShortcut("-", modifiers: .command)

                Button("Actual Size") {
                    NotificationCenter.default.post(name: .marginGraphZoomReset, object: nil)
                }
                .keyboardShortcut("0", modifiers: .command)
            }

            CommandMenu("Go") {
                Button("Go to Page...") {
                    NotificationCenter.default.post(name: .marginGraphGoToPage, object: nil)
                }
                .keyboardShortcut("g", modifiers: .command)
            }

            CommandMenu("Find") {
                let notes = model.selectedMainTab == .notes && !model.isInStudyWorkspace
                Button(notes ? "Search All Notes" : model.isInStudyWorkspace ? "Find in MindMap" : "Search") {
                    if notes { NotificationCenter.default.post(name: .notesFind, object: nil) }
                    else if !model.isInStudyWorkspace { model.isShelfSearchPresented = true }
                    else { model.toggleMindMapSearch() }
                }
                .keyboardShortcut("f", modifiers: .command)
            }
        }
    }
}

// MARK: - Movable Floating Card Editor Panel (macOS)

private extension View {
    func floatingEditorPanel<Item: Identifiable & Equatable, PanelContent: View>(
        item: Binding<Item?>,
        @ViewBuilder content: @escaping (Item, @escaping () -> Void) -> PanelContent
    ) -> some View {
        background(
            FloatingEditorPanelAnchor(item: item, content: content)
                .frame(width: 0, height: 0)
        )
    }
}

private struct FloatingEditorPanelAnchor<Item: Identifiable & Equatable, PanelContent: View>: NSViewRepresentable {
    @Binding var item: Item?
    let content: (Item, @escaping () -> Void) -> PanelContent
    @Environment(\.colorScheme) private var colorScheme

    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeNSView(context: Context) -> NSView {
        let view = NSView(frame: .zero)
        context.coordinator.hostView = view
        return view
    }

    func updateNSView(_ nsView: NSView, context: Context) {
        context.coordinator.hostView = nsView
        context.coordinator.sync(item: item, colorScheme: colorScheme, clear: { item = nil }, content: content)
    }

    static func dismantleNSView(_ nsView: NSView, coordinator: Coordinator) {
        coordinator.closePanel()
    }

    @MainActor final class Coordinator: NSObject, NSWindowDelegate {
        weak var hostView: NSView?
        private var panel: NSPanel?
        private var currentID: Item.ID?
        private var onClear: (() -> Void)?

        private func resolvedAppearance(for colorScheme: ColorScheme) -> NSAppearance? {
            NSAppearance(named: colorScheme == .dark ? .darkAqua : .aqua)
        }

        func sync(
            item: Item?,
            colorScheme: ColorScheme,
            clear: @escaping () -> Void,
            content: @escaping (Item, @escaping () -> Void) -> PanelContent
        ) {
            onClear = clear
            guard let item else {
                closePanel()
                return
            }
            let appearance = resolvedAppearance(for: colorScheme)
            let root = AnyView(
                content(item) { [weak self] in
                    self?.closePanel()
                    self?.onClear?()
                }
                .tooltipContainer()
                .environment(\.colorScheme, colorScheme)
                .preferredColorScheme(colorScheme)
            )
            if let panel, currentID == item.id {
                panel.appearance = appearance
                if let hosting = panel.contentViewController as? NSHostingController<AnyView> {
                    hosting.rootView = root
                }
                return
            }
            currentID = item.id
            let hosting = NSHostingController(rootView: root)
            let targetSize = hosting.sizeThatFits(in: CGSize(width: 720, height: 760))
            let panelSize = CGSize(
                width: max(460, targetSize.width),
                height: max(500, targetSize.height)
            )
            if let existing = panel {
                existing.appearance = appearance
                existing.contentViewController = hosting
                existing.setContentSize(panelSize)
                existing.makeKeyAndOrderFront(nil)
                return
            }
            let newPanel = NSPanel(
                contentRect: NSRect(origin: .zero, size: panelSize),
                styleMask: [.titled, .fullSizeContentView, .resizable],
                backing: .buffered,
                defer: false
            )
            newPanel.appearance = appearance
            newPanel.titleVisibility = .hidden
            newPanel.titlebarAppearsTransparent = true
            newPanel.standardWindowButton(.closeButton)?.isHidden = true
            newPanel.standardWindowButton(.miniaturizeButton)?.isHidden = true
            newPanel.standardWindowButton(.zoomButton)?.isHidden = true
            newPanel.isMovableByWindowBackground = true
            newPanel.isReleasedWhenClosed = false
            newPanel.hidesOnDeactivate = false
            newPanel.level = .floating
            newPanel.collectionBehavior = [.moveToActiveSpace, .fullScreenAuxiliary]
            newPanel.minSize = NSSize(width: 440, height: 420)
            newPanel.delegate = self
            newPanel.contentViewController = hosting
            if let parent = hostView?.window ?? NSApp.mainWindow {
                let origin = NSPoint(
                    x: parent.frame.midX - panelSize.width / 2,
                    y: parent.frame.midY - panelSize.height / 2
                )
                newPanel.setFrameOrigin(origin)
            } else {
                newPanel.center()
            }
            newPanel.makeKeyAndOrderFront(nil)
            panel = newPanel
        }

        func closePanel() {
            currentID = nil
            panel?.delegate = nil
            panel?.orderOut(nil)
            panel?.close()
            panel = nil
        }

        func windowWillClose(_ notification: Notification) {
            currentID = nil
            panel = nil
            onClear?()
        }
    }
}
