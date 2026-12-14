import SwiftUI
import AppKit
import PDFKit

// Cache successes and failures, including when several notebooks share a book.
private final class NotebookCoverResult: @unchecked Sendable {
    let image: NSImage?
    init(image: NSImage?) { self.image = image }
}
// NSCache synchronizes its own lookups and insertions across queues.
private nonisolated(unsafe) let notebookCoverCache: NSCache<NSString, NotebookCoverResult> = {
    let cache = NSCache<NSString, NotebookCoverResult>()
    cache.countLimit = 256
    return cache
}()
private let notebookCoverQueue = DispatchQueue(label: "MarginGraph.NotebookCovers", qos: .utility)

public struct StudyNotebooksView: View {
    public var topics: [Topic]
    public var documents: [Document]
    public var cardCounts: [UUID: Int]
    public var onOpenTopic: (Topic) -> Void
    public var onCreateTopic: () -> Void
    public var onDeleteTopic: (Topic) -> Void
    public var onRenameTopic: ((Topic, String) -> Void)?
    @Binding public var isSearchPresented: Bool
    @Binding public var searchQuery: String

    @State private var recent = true
    @State private var menu: NotebookShelfMenu?
    private let onDeleteSelection: ((NotebookRemoval) throws -> Void)?

    public init(
        topics: [Topic],
        documents: [Document] = [],
        cardCounts: [UUID: Int] = [:],
        isSearchPresented: Binding<Bool> = .constant(false),
        searchQuery: Binding<String> = .constant(""),
        onOpenTopic: @escaping (Topic) -> Void,
        onCreateTopic: @escaping () -> Void,
        onDeleteTopic: @escaping (Topic) -> Void,
        onRenameTopic: ((Topic, String) -> Void)? = nil,
        onDeleteSelection: ((NotebookRemoval) throws -> Void)? = nil
    ) {
        self.topics = topics
        self.documents = documents
        self.cardCounts = cardCounts
        self._isSearchPresented = isSearchPresented
        self._searchQuery = searchQuery
        self.onOpenTopic = onOpenTopic
        self.onCreateTopic = onCreateTopic
        self.onDeleteTopic = onDeleteTopic
        self.onRenameTopic = onRenameTopic
        self.onDeleteSelection = onDeleteSelection
    }

    static func matchingDocument(for topic: Topic, documents: [Document]) -> Document? {
        // Rendering must not probe every candidate path on a network volume.
        // Missing/unavailable covers are handled by the background loader.
        documents.first { doc in
            guard !doc.filePath.isEmpty else { return false }
            let cleanTopicTitle = topic.title.trimmingCharacters(in: .whitespacesAndNewlines)
            let cleanDocTitle = doc.title.trimmingCharacters(in: .whitespacesAndNewlines)
            let dFileName = URL(fileURLWithPath: doc.filePath).deletingPathExtension().lastPathComponent
            return topic.bookMD5List.contains { bmd5 in
                bmd5 == doc.md5 || bmd5.hasPrefix(doc.md5) || doc.md5.hasPrefix(bmd5)
            } || cleanDocTitle.localizedCaseInsensitiveCompare(cleanTopicTitle) == .orderedSame
              || cleanTopicTitle.localizedCaseInsensitiveContains(cleanDocTitle)
              || cleanDocTitle.localizedCaseInsensitiveContains(cleanTopicTitle)
              || dFileName.localizedCaseInsensitiveCompare(cleanTopicTitle) == .orderedSame
              || cleanTopicTitle.localizedCaseInsensitiveContains(dFileName)
              || dFileName.localizedCaseInsensitiveContains(cleanTopicTitle)
        }
    }

    public var body: some View {
        NotebookBrowser(topics: topics, counts: cardCounts, query: $searchQuery, searching: $isSearchPresented,
                        recent: $recent, menu: $menu, create: onCreateTopic, open: onOpenTopic,
                        rename: { onRenameTopic?($0, $1) }, remove: { request in
            if let onDeleteSelection { try onDeleteSelection(request) }
            else { request.topics.forEach(onDeleteTopic) }
        }) { topic, count in
            NotebookArtwork(document: Self.matchingDocument(for: topic, documents: documents), cardCount: count)
        } tools: {
            EmptyView()
        }
        .background(MarginNoteTheme.shelfBackground)
        .accessibilityHidden(menu != nil)
        .notebookMenu($menu)
    }
}

public struct NotebookCardView: View {
    public var topic: Topic
    public var document: Document?
    public var cardCount: Int
    public var onOpen: () -> Void
    public var onRename: (() -> Void)?
    public var onDelete: (() -> Void)?

    @State private var menu: NotebookShelfMenu?

    public init(
        topic: Topic,
        document: Document? = nil,
        cardCount: Int,
        onOpen: @escaping () -> Void,
        onRename: (() -> Void)? = nil,
        onDelete: (() -> Void)? = nil
    ) {
        self.topic = topic
        self.document = document
        self.cardCount = cardCount
        self.onOpen = onOpen
        self.onRename = onRename
        self.onDelete = onDelete
    }

    public var body: some View {
        NotebookTile(topic: topic, count: cardCount, list: false, selecting: false, selected: false,
                     menu: $menu, open: onOpen, rename: { onRename?() }, delete: { onDelete?() }) {
            NotebookArtwork(document: document, cardCount: cardCount)
        }
        .notebookMenu($menu)
    }
}

private struct NotebookArtwork: View {
    let document: Document?
    let cardCount: Int
    @State private var loadedThumbnail: NSImage?
    @State private var thumbnailPath: String?

    var body: some View {
        ShelfNotebookCover(thumbnail: loadedThumbnail.map { Image(nsImage: $0) }, cardCount: cardCount)
            .onAppear { loadThumbnailAsync() }
            .onChange(of: document?.filePath) { _, _ in loadThumbnailAsync() }
            .onDisappear { thumbnailPath = nil }
    }

    private func loadThumbnailAsync() {
        let path = document?.filePath ?? ""
        thumbnailPath = path
        loadedThumbnail = nil
        guard !path.isEmpty else { return }
        if let cached = notebookCoverCache.object(forKey: path as NSString) {
            loadedThumbnail = cached.image
            return
        }
        // Serialize PDF work so a large grid cannot flood the network share.
        notebookCoverQueue.async {
            let cached = notebookCoverCache.object(forKey: path as NSString)
            let result = cached ?? NotebookCoverResult(image: Self.loadMiniCoverThumbnail(path: path))
            notebookCoverCache.setObject(result, forKey: path as NSString)
            DispatchQueue.main.async {
                guard thumbnailPath == path else { return }
                loadedThumbnail = result.image
            }
        }
    }

    private nonisolated static func loadMiniCoverThumbnail(path: String) -> NSImage? {
        if let saved = DocumentCoverStore.load(path: path, variant: "notebook-v1") { return saved }
        if let shelf = DocumentCoverStore.load(path: path, variant: "shelf-v1") { return shelf }
        guard !path.isEmpty,
              FileManager.default.fileExists(atPath: path),
              let pdfDoc = PDFDocument(url: URL(fileURLWithPath: path)),
              let page = pdfDoc.page(at: 0) else {
            return nil
        }
        let thumbSize = NSSize(width: 44, height: 60)
        let image = page.thumbnail(of: thumbSize, for: .mediaBox)
        DocumentCoverStore.save(image, path: path, variant: "notebook-v1")
        return image
    }
}
