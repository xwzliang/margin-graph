import Foundation
import Observation
import Combine

enum ZettelMode: String, CaseIterable {
    case fleeting = "Fleeting", literature = "Literature", permanent = "Permanent", projects = "Projects", all = "All"

    var icon: String {
        switch self {
        case .fleeting: "bolt.fill"
        case .literature: "book.closed"
        case .permanent: "globe"
        case .projects: "folder"
        case .all: "tray.full"
        }
    }
}

// Only the editor observes the mutable text. The session survives a split/stack change.
@MainActor @Observable
final class ZettelDraft: Identifiable {
    let id: UUID
    var note: ZettelNote
    var saved: ZettelNote?
    var study: FleetingExcerptItem?
    var newTag = ""
    var previewing = false
    var canSyncTitle = false
    var sourceTitle: String?
    var syncUntitledCardTitle = true
    var citation: String? {
        guard study != nil || note.kind == .literature, let key = note.citationKey?.trimmingCharacters(in: .whitespacesAndNewlines),
              !key.isEmpty else { return nil }
        return key
    }
    var hasChanges: Bool {
        if let saved { return saved != note || !newTag.isEmpty }
        return !note.title.isEmpty || !note.body.isEmpty || !note.tags.isEmpty || !newTag.isEmpty
            || !note.excerpt.isEmpty || note.pageOrLocation != nil || note.citationKey != nil
    }

    init(_ note: ZettelNote, saved: Bool) {
        self.id = note.id
        self.note = note
        self.saved = saved ? note : nil
    }

    func replaceStudy(_ item: FleetingExcerptItem, card: NoteCard) {
        let updated = FleetingExcerptItem(card: card, topicTitle: item.topicTitle,
                                          documentTitle: item.documentTitle, citationKey: item.citationKey)
        study = updated
        note = updated.note
        saved = note
    }

    func addTag() {
        let tag = VaultTag.clean(newTag)
        if !tag.isEmpty, !note.tags.contains(where: { VaultTag.clean($0).lowercased() == tag.lowercased() }) {
            note.tags.append(tag)
        }
        newTag = ""
    }

    func append(_ text: String) {
        if let last = note.body.last, !last.isWhitespace { note.body += "\n" }
        note.body += text
    }
}

extension FleetingExcerptItem {
    var preview: String {
        if !card.highlightText.isEmpty { return card.highlightText }
        let text = card.excerptSegments.map(\.text).joined(separator: "\n")
        if !text.isEmpty { return text }
        if card.highlightPicHash != nil { return "Image excerpt" }
        if card.videoStartTime != nil || card.mediaType == "video" || card.mediaType == "audio" { return "Media excerpt" }
        return card.notesText
    }
}

struct ZettelRowPreview: Sendable {
    let title: String
    let detail: String

    static func source(_ item: ZettelListItem) -> String {
        let note = item.note
        if let study = item.study { return study.preview }
        return note.kind == .literature && !note.excerpt.isEmpty ? note.excerpt : note.body
    }

    private static let media = try! NSRegularExpression(
        pattern: #"\[\[file:(?:\./)?media/[^\]\n]+\](?:\[[^\]\n]*\])?\]"#, options: .caseInsensitive)

    // Resolve whole tokens before taking a display prefix, including in untitled captures.
    static func prose(_ text: String, titles: [UUID: String] = [:]) -> String {
        var value = text
        if text.contains("[[") || text.contains("://") {
            value = media.stringByReplacingMatches(in: text, range: NSRange(text.startIndex..., in: text),
                                                   withTemplate: "[image]")
            let edits = ZettelLinkSyntax.references(in: value).compactMap { ref -> (NSRange, String)? in
                let label = ref.label.trimmingCharacters(in: .whitespacesAndNewlines)
                if !label.isEmpty { return (ref.range, label) }
                guard let id = ref.targetId else { return nil }
                return (ref.range, titles[id] ?? "Linked note")
            }
            value = NoteTextLinks.replacing(in: value, edits: edits)
        }
        return value.prefix(180).split(whereSeparator: \.isWhitespace).joined(separator: " ")
    }

    init(_ item: ZettelListItem, titles: [UUID: String] = [:]) {
        let note = item.note
        let text = Self.prose(Self.source(item), titles: titles)
        title = note.title.isEmpty ? text : Self.prose(note.title, titles: titles)
        detail = note.title.isEmpty ? "" : text
    }
}

public enum ZettelDestination: Sendable {
    case existing(ZettelNote)
    case linked(UUID)
    case studyCard(UUID)
    case reference(BibTeXEntry, Document?)
    case distill(NoteCard, document: Document? = nil)
    case promote(NoteCard)
}

@MainActor @Observable
public final class ZettelWorkspaceStore {
    public let database: Database
    let media: MediaStorage
    private(set) var mode = ZettelMode.fleeting
    private(set) var draft: ZettelDraft?
    private(set) var reference: ZettelListItem?
    var referenceFraction: CGFloat = 0.43
    @ObservationIgnored private var pinning: Task<Void, Never>?
    private(set) var notes: [ZettelNote] = []
    private(set) var excerpts: [FleetingExcerptItem] = []
    private(set) var nextExcerpt: Int?
    private(set) var loadingExcerpts = false
    private(set) var projects: [ZettelProject] = []
    private(set) var counts: [UUID: Int] = [:]
    private(set) var projectID: UUID?
    private(set) var showLiteratureInPermanent = true
    private(set) var query = ""
    private(set) var globalQuery = ""
    private(set) var results: [ZettelListItem] = []
    var searching: Bool { !globalQuery.isEmpty || mode == .all }
    private(set) var tag: String?
    private(set) var sort = NotesSort.updated

    @discardableResult
    func filter(tag: String?) -> Task<Void, Never> {
        self.tag = tag.map(VaultTag.clean)
        return refresh()
    }

    @discardableResult
    func order(by sort: NotesSort) -> Task<Void, Never> {
        self.sort = sort
        return refresh()
    }

    private var pageScope: Database.NotesList? {
        if searching { return .all }
        switch mode {
        case .all: return .all
        case .literature: return .literature
        case .fleeting: return .quick
        case .permanent: return .permanent(showLiteratureInPermanent)
        case .projects: return projectID.map(Database.NotesList.project)
        }
    }
    private var listQuery: String { searching ? globalQuery : query }

    var mixedList: Bool { searching || mode == .literature }
    var supportsInspector: Bool { draft?.study != nil || draft?.note.kind != .fleeting }
    private var history = ZettelUndoStack()
    private(set) var undoRevision = UUID()

    func undo(ifCurrent revision: UUID) {
        guard revision == undoRevision else { return }
        undo()
    }

    var canUndo: Bool { !history.undo.isEmpty }
    var canRedo: Bool { !history.redo.isEmpty }
    var undoTitle: String { history.undo.last.map { "Undo " + $0.name } ?? "Undo" }
    var redoTitle: String { history.redo.last.map { "Redo " + $0.name } ?? "Redo" }
    private(set) var previews: [String: ZettelRowPreview] = [:]
    private(set) var loaded = false
    private(set) var importing = false
    var report: RomanticNoteImporter.ImportReport?
    var error: String?
    var showingActions = false
    var inspector = false
    var backwards = false
    private struct Visit {
        let id: UUID
        let study: Bool
    }
    private var past: [Visit] = []
    private var future: [Visit] = []
    var canGoBack: Bool { !past.isEmpty }
    var canGoForward: Bool { !future.isEmpty }
    @ObservationIgnored private var loading: Task<Void, Never>?
    @ObservationIgnored private var excerptTask: Task<Void, Never>?
    @ObservationIgnored private var pending: (() -> Void)?
    var confirmingDiscard = false

    @ObservationIgnored private var preparing: Task<Void, Never>?
    public var onCardUpdated: ((NoteCard) -> Void)?
    public var onCardDeleted: ((NoteCard) -> Void)?
    public var onOpenReference: ((String) -> Void)?

    @ObservationIgnored private var cloudRefresh: AnyCancellable?
    private(set) var graphRevision = 0

    public init(database: Database, media: MediaStorage) {
        self.database = database
        self.media = media
        cloudRefresh = NotificationCenter.default.publisher(for: .zettelVaultDidRefresh)
            .sink { [weak self] event in
                guard let self, event.object as? Database === self.database else { return }
                self.graphRevision += 1
                self.refresh(afterSync: true)
            }
    }

    deinit {
        pinning?.cancel()
        loading?.cancel()
        excerptTask?.cancel()
        preparing?.cancel()
    }

    // Capture a single list scope. Never publish a result from an earlier keystroke or mode.
    @discardableResult
    func refresh(debounce: Bool = false, afterSync: Bool = false) -> Task<Void, Never> {
        loading?.cancel()
        stopExcerptRead()
        nextExcerpt = nil
        let savedID = afterSync ? draft?.saved?.id : nil
        let isStudy = draft?.study != nil
        let task = Task { [weak self, database, scope = pageScope, query = listQuery, tag, sort, projectScope = projectID != nil] in
            do {
                if debounce { try await Task.sleep(for: .milliseconds(150)) }
                try Task.checkCancellation()
                let list = try await database.zettelRead { database in
                    var list = Snapshot()
                    if let savedID {
                        if isStudy { list.study = try database.studyItems(ids: [savedID.uuidString]).first }
                        else { list.saved = try database.getZettelNote(id: savedID) }
                    }
                    if scope == .all || scope == nil || projectScope {
                        var projects = try database.zettelProjects()
                        if scope == nil, !query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                            let matcher = ZettelSearchMatcher(query: query)
                            projects = projects.filter { matcher.matches($0.name) }
                        }
                        list.projects = projects
                    }
                    if let scope {
                        let page = try database.notesPage(scope, offset: 0, limit: scope == .quick ? -1 : 64,
                                                          query: query, tag: tag, sort: sort)
                        list.results = page.items
                        list.next = page.next
                        if scope == .quick {
                            // The first screen combines captures with a bounded excerpt page.
                            // Resolve both in one snapshot and publish only once.
                            let excerpts = try database.notesPage(.excerpts, offset: 0, limit: 64,
                                                                  query: query, tag: tag, sort: sort)
                            list.results += excerpts.items
                            list.next = excerpts.next
                        }
                        list.previews = try database.rowPreviews(list.results)
                    } else {
                        list.counts = try database.zettelProjectCounts(tag: tag)
                        if tag != nil { list.projects.removeAll { list.counts[$0.id] == nil } }
                    }
                    return list
                }
                guard !Task.isCancelled, let self else { return }
                if let savedID, let draft = self.draft, draft.id == savedID, !draft.hasChanges {
                    if let study = list.study {
                        draft.replaceStudy(study, card: study.card)
                    } else if let saved = list.saved {
                        draft.note = saved
                        draft.saved = saved
                    } else {
                        self.draft = nil
                        self.inspector = false
                    }
                }
                self.previews = list.previews
                self.results = self.mixedList ? list.results : []
                self.nextExcerpt = list.next
                self.notes = list.results.compactMap { $0.study == nil ? $0.note : nil }
                self.excerpts = list.results.compactMap(\.study)
                self.loading = nil
                if scope == .all || scope == nil || projectScope {
                    self.projects = list.projects
                    self.counts = list.counts
                }
                self.loaded = true
            } catch {
                if !Task.isCancelled { self?.error = error.localizedDescription }
            }
        }
        loading = task
        return task
    }

    private struct Snapshot: Sendable {
        var previews: [String: ZettelRowPreview] = [:]
        var saved: ZettelNote?
        var study: FleetingExcerptItem?
        var results: [ZettelListItem] = []
        var next: Int?
        var projects: [ZettelProject] = []
        var counts: [UUID: Int] = [:]
    }

    @discardableResult
    func loadExcerpts(offset: Int) -> Task<Void, Never> {
        stopExcerptRead()
        loadingExcerpts = true
        let scope = pageScope == .quick ? .excerpts : pageScope ?? .excerpts
        let task = Task { [weak self, database, query = listQuery, tag, sort] in
            do {
                let (page, previews) = try await database.zettelRead {
                    let page = try $0.notesPage(scope, offset: offset, limit: 64, query: query, tag: tag, sort: sort)
                    return (page, try $0.rowPreviews(page.items))
                }
                guard !Task.isCancelled, let self else { return }
                self.previews.merge(previews) { _, new in new }
                let cards = page.items.compactMap(\.study)
                if offset == 0 { excerpts = cards } else { excerpts += cards }
                if scope != .excerpts {
                    if mixedList { results += page.items }
                    notes += page.items.compactMap { $0.study == nil ? $0.note : nil }
                }
                nextExcerpt = page.next
            } catch {
                if !Task.isCancelled { self?.error = error.localizedDescription }
            }
            if !Task.isCancelled { self?.loadingExcerpts = false }
        }
        excerptTask = task
        return task
    }

    func stopExcerptRead() {
        excerptTask?.cancel()
        excerptTask = nil
        loadingExcerpts = false
    }

    func suspendReads() {
        pinning?.cancel()
        loading?.cancel()
        loading = nil
        stopExcerptRead()
    }

    @discardableResult
    func searchAll(_ value: String) -> Task<Void, Never> {
        globalQuery = value.trimmingCharacters(in: .whitespacesAndNewlines)
        results = []
        notes = []
        excerpts = []
        loaded = false
        return refresh(debounce: searching)
    }

    @discardableResult
    func search(_ value: String) -> Task<Void, Never>? {
        query = value
        return refresh(debounce: true)
    }

    func toggleLiterature() {
        showLiteratureInPermanent.toggle()
        refresh()
    }

    func run(_ action: () throws -> Void) {
        do { try action() } catch { self.error = error.localizedDescription }
    }

    private func navigate(_ action: @escaping () -> Void) {
        cancelPreparation()
        if let draft, draft.hasChanges {
            if draft.study == nil, draft.note.kind == .fleeting, !draft.note.body.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                do { try save(draft) } catch { self.error = error.localizedDescription; return }
            } else {
                pending = action
                confirmingDiscard = true
                return
            }
        }
        action()
    }

    func resolveDiscard(_ discard: Bool) {
        let action = pending
        pending = nil
        confirmingDiscard = false
        if discard { action?() }
    }

    func choose(_ mode: ZettelMode, project: UUID? = nil) {
        navigate { [weak self] in
            guard let self else { return }
            draft = nil
            setScope(mode, project: project)
            refresh()
        }
    }

    private func setScope(_ mode: ZettelMode, project: UUID?) {
        if self.mode != mode || projectID != project {
            notes = []
            results = []
            excerpts = []
            loaded = false
        }
        if mode == .fleeting || draft == nil { inspector = false }
        self.mode = mode
        projectID = project
        query = ""
    }

    // Read only the loaded page, preserving its mixed order and the disclosure state.
    func adjacentItem(step: Int, includeExcerpts: Bool) -> ZettelListItem? {
        let count = mixedList ? results.count : notes.count + (includeExcerpts ? excerpts.count : 0)
        guard count > 0 else { return nil }
        let current = draft.flatMap { draft -> Int? in
            if mixedList { return results.firstIndex { $0.note.id == draft.id } }
            if draft.study != nil {
                return includeExcerpts ? excerpts.firstIndex { $0.id == draft.id }.map { notes.count + $0 } : nil
            }
            return notes.firstIndex { $0.id == draft.id }
        }
        let index = current.map { $0 + step } ?? (step > 0 ? 0 : count - 1)
        guard (0..<count).contains(index) else { return nil }
        if mixedList { return results[index] }
        return index < notes.count ? .note(notes[index]) : .study(excerpts[index - notes.count])
    }

    var showingGraph = false {
        didSet { if !showingGraph { graphCenter = nil } }
    }
    private(set) var graphCenter: UUID?

    func focusInGraph(_ id: UUID) {
        inspector = false
        showingActions = false
        graphCenter = id
        showingGraph = true
    }

    func linkMention(_ mention: UnlinkedMention) {
        guard let current = draft, let saved = current.saved, current.study == nil,
              saved.id == mention.target else { return }
        run {
            _ = try record { try database.linkMention(mention, to: saved) }
            refresh()
        }
    }

    func pin(_ item: ZettelListItem) {
        pinning?.cancel()
        cancelPreparation()
        inspector = false
        showingActions = false
        reference = item
        if draft == nil || (draft?.id == item.note.id && draft?.hasChanges == false) {
            presentNew(.permanent)
        }
    }

    func closeReference() {
        pinning?.cancel()
        reference = nil
    }

    func follow(_ id: UUID) {
        if NoteSplitLayout.optionClick { pinLink(id) }
        else { open(id) }
    }

    @discardableResult
    func pinLink(_ id: UUID) -> Task<Void, Never> {
        pinning?.cancel()
        let task = Task { [weak self, database] in
            do {
                let item = try await database.zettelRead { try $0.workspaceItem(id) }
                guard !Task.isCancelled, let self else { return }
                if let item { pin(item) }
                else { self.error = "This note is unavailable in the current library." }
            } catch {
                if !Task.isCancelled { self?.error = error.localizedDescription }
            }
        }
        pinning = task
        return task
    }

    func refreshReference() async {
        guard let item = reference else { return }
        do {
            let updated = try await database.zettelRead { try $0.workspaceItem(item.note.id) }
            guard !Task.isCancelled, reference?.id == item.id else { return }
            reference = updated
        } catch {
            if !Task.isCancelled { self.error = error.localizedDescription }
        }
    }

    func insertReference() {
        guard let reference, let draft, draft.id != reference.note.id else { return }
        draft.previewing = false
        draft.append(reference.referenceLink)
    }

    func presentNew(_ kind: ZettelNoteKind) {
        present(ZettelNote(kind: kind), saved: false)
    }

    func newNote() {
        let kind: ZettelNoteKind = mode == .fleeting ? .fleeting : mode == .projects ? .project : mode == .literature ? .literature : .permanent
        present(ZettelNote(kind: kind, projectId: projectID), saved: false)
    }

    func cancelPreparation() {
        preparing?.cancel()
        preparing = nil
    }

    @discardableResult
    public func show(_ destination: ZettelDestination) -> Task<Void, Never>? {
        cancelPreparation()
        switch destination {
        case .linked(let id): return open(id)
        case .studyCard(let id): return open(id, studyOnly: true)
        case .existing(let note):
            if draft?.id != note.id || draft?.study != nil { present(note, saved: true) }
        case .reference(let entry, let book):
            present(ZettelNote(kind: .literature, citationKey: entry.key, sourceBookMD5: book?.md5), saved: false)
        case .distill(let card, _), .promote(let card):
            preparing = Task { [weak self, database] in
                do {
                    let note = try await database.zettelRead { reader in
                        if case .distill(_, let source) = destination {
                            return try ZettelStudyBridge.distillLiteratureDraft(from: card, database: reader, document: source)
                        }
                        return try ZettelStudyBridge.promoteToPermanentDraft(from: card, database: reader)
                    }
                    guard !Task.isCancelled, let self else { return }
                    preparing = nil
                    present(note, saved: false, canSyncTitle: note.kind == .literature && card.isFleetingExcerpt)
                } catch {
                    if !Task.isCancelled { self?.error = error.localizedDescription }
                }
            }
        }
        return preparing
    }

    func openReference(for draft: ZettelDraft) {
        if let key = draft.citation { onOpenReference?(key) }
    }

    func checkSource(for draft: ZettelDraft) async {
        guard draft.study == nil, draft.note.kind == .literature, let id = draft.note.sourceCardId else { return }
        do {
            let source = try await database.zettelRead { try $0.studyItems(ids: [id.uuidString]).first }
            guard draft === self.draft, !Task.isCancelled else { return }
            draft.canSyncTitle = source?.card.isFleetingExcerpt == true
            draft.sourceTitle = source?.documentTitle ?? source?.topicTitle
        } catch { if !Task.isCancelled { self.error = error.localizedDescription } }
    }

    func convert(to kind: ZettelNoteKind) {
        guard let draft, draft.note.kind == .fleeting, kind == .permanent || kind == .literature else { return }
        if let study = draft.study {
            if kind == .permanent { show(.promote(study.card)) }
            else { draft.note.kind = .literature }
            return
        }
        draft.note.kind = kind
        if kind == .literature { showLiteratureInPermanent = true }
        if !searching { setScope(.permanent, project: nil) }
        refresh()
    }

    @discardableResult
    public func open(_ id: UUID) -> Task<Void, Never>? {
        open(id, studyOnly: false)
    }

    private func open(_ id: UUID, studyOnly: Bool) -> Task<Void, Never>? {
        cancelPreparation()
        guard id != draft?.id || (studyOnly && draft?.study == nil) else { return nil }
        preparing = Task { [weak self, database] in
            do {
                let item = try await database.zettelRead { db -> ZettelListItem in
                    if let item = try db.workspaceItem(id, studyOnly: studyOnly) { return item }
                    throw ZettelValidationError(message: "This note is unavailable in the current library.")
                }
                guard !Task.isCancelled, let self else { return }
                preparing = nil
                present(item.note, saved: true, study: item.study)
            } catch {
                if !Task.isCancelled { self?.error = error.localizedDescription }
            }
        }
        return preparing
    }

    private enum Direction { case back, forward }

    func editStudy(_ item: FleetingExcerptItem) {
        guard draft?.study?.id != item.id else { return }
        present(item.note, saved: true, study: item)
    }

    private func present(_ note: ZettelNote, saved: Bool, canSyncTitle: Bool = false,
                         history: Direction? = nil, study: FleetingExcerptItem? = nil) {
        navigate { [weak self] in
            guard let self else { return }
            if let current = draft?.saved?.id {
                let visit = Visit(id: current, study: draft?.study != nil)
                if history == .back { future.append(visit) } else { past.append(visit) }
            }
            if let history {
                if history == .back { past.removeLast() } else { future.removeLast() }
            } else { future.removeAll() }
            let target: ZettelMode = switch note.kind {
            case .fleeting: .fleeting
            case .project: .projects
            case .permanent: .permanent
            case .literature: mode == .permanent && saved && study == nil && showLiteratureInPermanent ? .permanent : .literature
            }
            if !searching, mode != target || projectID != note.projectId || history != nil {
                setScope(target, project: note.projectId)
                refresh()
            }
            draft = ZettelDraft(note, saved: saved)
            draft?.study = study
            draft?.canSyncTitle = canSyncTitle
            if !supportsInspector { inspector = false }
        }
    }

    func travel(back: Bool) {
        run {
            while let visit = back ? past.last : future.last {
                if visit.study, let item = try database.studyItems(ids: [visit.id.uuidString]).first {
                    present(item.note, saved: true, history: back ? .back : .forward, study: item)
                    return
                }
                if !visit.study, let note = try database.getZettelNote(id: visit.id) {
                    present(note, saved: true, history: back ? .back : .forward)
                    return
                }
                if back { past.removeLast() } else { future.removeLast() }
            }
        }
    }

    func promoteInbox(_ note: ZettelNote) {
        guard draft?.hasChanges != true else {
            error = "Save or cancel your draft before promoting this note."
            return
        }
        present(note, saved: true)
        convert(to: .permanent)
    }

    func connectOrphan(_ note: ZettelNote, to target: ZettelNote) throws {
        if draft?.id == note.id && draft?.hasChanges == true {
            throw ZettelValidationError(message: "Save or cancel your draft before adding a connection.")
        }
        let mention = UnlinkedMention(id: note.id, study: false, title: note.title, snippet: "",
                                      updated: note.updatedAt, target: target.id)
        _ = try record { try database.linkMention(mention, to: target) }
        refresh(afterSync: true)
    }

    func repairLink(_ issue: VaultHealth.Broken, with choice: InlineChoice?) throws {
        if draft?.id == issue.source && draft?.hasChanges == true {
            throw ZettelValidationError(message: "Save or cancel your draft before repairing its links.")
        }
        _ = try record { try database.repairLink(issue, with: choice) }
        refresh(afterSync: true)
    }

    func synthesize(_ items: [ZettelListItem]) {
        guard !items.isEmpty else { return }
        present(NoteBatch.synthesis(items), saved: false)
    }

    func performBatch(_ action: NoteBatch, items: [ZettelListItem]) throws {
        if let draft, draft.hasChanges {
            let selected = items.contains { $0.note.id == draft.id }
            let rewritesLinks: Bool = if case .merge = action { true } else { false }
            if selected || rewritesLinks {
                throw ZettelValidationError(message: "Save or cancel your draft before changing these notes.")
            }
        }
        _ = try record { try database.batch(action, items: items) }
        refresh(afterSync: true)
    }

    private func record(_ operation: () throws -> ZettelChange) throws -> ZettelChange {
        let resume = loadingExcerpts
        let reload = loading != nil
        suspendReads()
        defer {
            if reload || searching { refresh() }
            else if resume { loadExcerpts(offset: nextExcerpt ?? 0) }
        }
        let change = try operation()
        history.record(change)
        publish(change, forward: true)
        return change
    }

    private func publish(_ change: ZettelChange, forward: Bool) {
        undoRevision = UUID()
        for entry in change.entries {
            let target = forward ? entry.after : entry.before
            if let card = target.card?.card { onCardUpdated?(card) }
            else if let card = entry.before.card?.card { onCardDeleted?(card) }
        }
        graphRevision += 1
        NotificationCenter.default.post(name: .zettelDidChange, object: database)
    }

    public func undo() { replay(forward: false) }
    public func redo() { replay(forward: true) }

    private func replay(forward: Bool) {
        guard let change = forward ? history.redo.last : history.undo.last else { return }
        let affected = change.entries.first { entry in
            guard let draft else { return false }
            let from = forward ? entry.before : entry.after
            return draft.study != nil ? from.card?.card.id == draft.id : from.notes.contains { $0.id == draft.id }
        } ?? change
        let from = forward ? affected.before : affected.after
        let to = forward ? affected.after : affected.before
        let affectsDraft = draft.map { draft in
            draft.study != nil ? from.card?.card.id == draft.id :
                from.notes.contains { $0.id == draft.id } || (from.project != nil && draft.note.projectId == from.project?.id && to.project == nil)
        } ?? false
        if affectsDraft, draft?.hasChanges == true {
            error = "Save or cancel your draft before changing its history."
            return
        }
        suspendReads()
        defer { refresh() }
        run {
            guard try history.replay(in: database, forward: forward) != nil else { return }
            if affectsDraft, let current = draft {
                let priorKind = current.saved?.kind
                if let item = current.study, let card = to.card?.card {
                    current.replaceStudy(item, card: card)
                } else if let note = to.notes.first(where: { $0.id == current.id }) {
                    draft = ZettelDraft(note, saved: true)
                } else { draft = nil; inspector = false }
                if !searching, let note = draft?.note, note.kind != priorKind {
                    setScope(note.kind == .fleeting ? .fleeting : note.kind == .literature ? .literature : .permanent, project: nil)
                }
            }
            if to.project == nil, let id = from.project?.id, projectID == id { setScope(.projects, project: nil) }
            publish(change, forward: forward)
        }
    }

    // Updating one capture must not reset already paged Reading Excerpts.
    private func refreshCapturePreview(_ note: ZettelNote) {
        let item = ZettelListItem.note(note)
        previews[item.id] = nil
        guard note.body.contains("[[") || note.body.contains("://") else { return }
        Task { [weak self, database] in
            do {
                let rows = try await database.zettelRead { try $0.rowPreviews([item]) }
                guard let self, mode == .fleeting, !searching,
                      notes.contains(where: { $0.id == note.id && $0.body == note.body }) else { return }
                previews[item.id] = rows[item.id]
            } catch { if !Task.isCancelled { self?.error = error.localizedDescription } }
        }
    }

    @discardableResult
    func capture(_ body: String) throws -> ZettelNote {
        guard !body.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            throw ZettelValidationError(message: "Write a thought first.")
        }
        let note = ZettelNote(kind: .fleeting, body: body)
        let change = try record { try database.editNote(note, expected: nil, syncTitle: false) }
        let saved = change.after.notes[0]
        if mode == .fleeting && !searching {
            guard tag == nil, sort == .updated || sort == .created else { refresh(); return saved }
            if loaded { notes.insert(saved, at: 0) }
            if loading != nil { refresh() }
            else if loaded { refreshCapturePreview(saved) }
        }
        return saved
    }

    public func flushFleeting() {
        guard let draft, draft.study == nil, draft.note.kind == .fleeting, draft.hasChanges,
              !draft.note.body.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return }
        run { try save(draft) }
    }

    func cancelEditing() {
        guard let saved = draft?.saved else { draft = nil; return }
        let study = draft?.study
        draft = ZettelDraft(saved, saved: true)
        draft?.study = study
        if !searching && saved.kind == .fleeting && mode != .fleeting {
            setScope(.fleeting, project: nil)
            refresh()
        }
    }

    func save(_ draft: ZettelDraft) throws {
        guard draft === self.draft else { return }
        draft.addTag()
        if draft.saved != nil && !draft.hasChanges && !(draft.canSyncTitle && draft.syncUntitledCardTitle) { return }
        var note = draft.note
        if let item = draft.study {
            note.title = NoteAbstractValidator.normalizeCardTitle(note.title)
            let change = try record { try database.editStudyCard(item.card, draft: note) }
            if let card = change.after.card?.card {
                draft.replaceStudy(item, card: card)
                if !searching { setScope(card.isFleetingExcerpt ? .fleeting : .literature, project: nil) }
            }
            refresh()
            return
        }
        if note.kind == .fleeting && note.body.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            throw ZettelValidationError(message: "Write a thought first.")
        }
        note.updatedAt = Date()
        let change = try record {
            try database.editNote(note, expected: draft.saved, syncTitle: draft.canSyncTitle && draft.syncUntitledCardTitle)
        }
        if change.after.card != nil { draft.canSyncTitle = false }
        draft.note = change.after.notes[0]
        draft.saved = draft.note
        if mode == .fleeting && !searching && note.kind == .fleeting && tag == nil && sort == .updated {
            notes.removeAll { $0.id == note.id }
            notes.insert(draft.note, at: 0)
            if !loaded || loading != nil { refresh() }
            else { refreshCapturePreview(draft.note) }
        } else { refresh() }
    }

    func deleteNote() throws {
        guard let draft else { return }
        if let item = draft.study { try delete(.study(item)) }
        else if let saved = draft.saved { try delete(.note(saved)) }
        else { self.draft = nil }
    }

    func delete(_ item: ZettelListItem) throws {
        _ = try record {
            switch item {
            case .study(let study): try database.editStudyCard(study.card, draft: nil)
            case .note(let note): try database.removeNote(note)
            }
        }
        if draft?.id == item.note.id, (draft?.study == nil) == (item.study == nil) {
            draft = nil
            inspector = false
        }
        refresh()
    }

    func updateOutline(_ project: ZettelProject, order: [UUID], removing id: UUID? = nil) throws {
        var value = project
        var outline = project.outline ?? .init()
        outline.order = order
        let members = Set(order)
        outline.omitted.removeAll { members.contains($0) }
        if let id { outline.omitted.append(id) }
        value.outline = outline
        value.updatedAt = Date()
        _ = try record { try database.editProject(value, deleting: false, expected: project) }
        refresh()
    }

    func saveProject(_ project: ZettelProject) throws {
        var value = project
        value.name = value.name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !value.name.isEmpty else { throw ZettelValidationError(message: "Enter a project name.") }
        value.updatedAt = Date()
        _ = try record { try database.editProject(value, deleting: false) }
        refresh()
    }

    func deleteProject(_ project: ZettelProject) throws {
        _ = try record { try database.editProject(project, deleting: true) }
        if draft?.note.projectId == project.id { draft = nil; inspector = false }
        if projectID == project.id { setScope(.projects, project: nil) }
        refresh()
    }

    func candidates(for note: ZettelNote, query: String) async throws -> [ZettelNote] {
        try await database.zettelCandidates(for: note, query: query)
    }

    public func importVault(_ url: URL) async {
        guard !importing else { return }
        importing = true
        defer { importing = false }
        let work = Task.detached(priority: .userInitiated) { [database, media] in
            let scoped = url.startAccessingSecurityScopedResource()
            defer { if scoped { url.stopAccessingSecurityScopedResource() } }
            return try RomanticNoteImporter(database: database, mediaStorage: media).importVault(at: url)
        }
        do {
            let result = try await withTaskCancellationHandler { try await work.value } onCancel: { work.cancel() }
            try Task.checkCancellation()
            graphRevision += 1
            report = result
            refresh()
        } catch {
            if !Task.isCancelled { self.error = error.localizedDescription; refresh() }
        }
    }
}

private extension Database {
    func workspaceItem(_ id: UUID, studyOnly: Bool = false) throws -> ZettelListItem? {
        if !studyOnly, let note = try getZettelNote(id: id) { return .note(note) }
        return try studyItems(ids: [id.uuidString]).first.map(ZettelListItem.study)
    }
}

extension ZettelListItem {
    var referenceLink: String {
        ZettelLinkSyntax.orgLink(id: note.id, label: ZettelRowPreview(self).title)
    }
}
