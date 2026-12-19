import Foundation
import Observation
import Combine

enum ZettelMode: String, CaseIterable {
    case fleeting = "Fleeting", permanent = "Permanent", projects = "Projects"

    var icon: String {
        switch self {
        case .fleeting: "bolt.fill"
        case .permanent: "globe"
        case .projects: "square.grid.2x2"
        }
    }
}

// Only the editor observes the mutable text. The session survives a split/stack change.
@MainActor @Observable
final class ZettelDraft: Identifiable {
    let id: UUID
    var note: ZettelNote
    var saved: ZettelNote?
    var newTag = ""
    var canSyncTitle = false
    var syncUntitledCardTitle = true
    var citation: String? {
        guard note.kind == .literature, let key = note.citationKey?.trimmingCharacters(in: .whitespacesAndNewlines),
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

    func addTag() {
        let tag = newTag.trimmingCharacters(in: .whitespacesAndNewlines)
        if !tag.isEmpty, !note.tags.contains(tag) { note.tags.append(tag) }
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
        return card.highlightPicHash == nil ? "Media excerpt" : "Image excerpt"
    }
}

public enum ZettelDestination: Sendable {
    case existing(ZettelNote)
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
    private(set) var notes: [ZettelNote] = []
    private(set) var excerpts: [FleetingExcerptItem] = []
    private(set) var nextExcerpt: Int?
    private(set) var loadingExcerpts = false
    private(set) var projects: [ZettelProject] = []
    private(set) var counts: [UUID: Int] = [:]
    private(set) var projectID: UUID?
    private(set) var showLiteratureInPermanent = true
    private(set) var query = ""
    private(set) var loaded = false
    private(set) var importing = false
    var report: RomanticNoteImporter.ImportReport?
    var error: String?
    var inspector = false
    var backwards = false
    private var past: [UUID] = []
    private var future: [UUID] = []
    var canGoBack: Bool { !past.isEmpty }
    var canGoForward: Bool { !future.isEmpty }
    @ObservationIgnored private var loading: Task<Void, Never>?
    @ObservationIgnored private var excerptTask: Task<Void, Never>?
    @ObservationIgnored private var excerptRead: Task<(items: [FleetingExcerptItem], next: Int?), Error>?
    @ObservationIgnored private var pending: (() -> Void)?
    var confirmingDiscard = false

    @ObservationIgnored private var preparing: Task<Void, Never>?
    public var onCardUpdated: ((NoteCard) -> Void)?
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

    // Capture a single list scope. Never publish a result from an earlier keystroke or mode.
    @discardableResult
    func refresh(debounce: Bool = false, afterSync: Bool = false) -> Task<Void, Never> {
        loading?.cancel()
        stopExcerptRead()
        nextExcerpt = nil
        let savedID = afterSync ? draft?.saved?.id : nil
        let task = Task { [weak self, database, mode, query, projectID, showLiteratureInPermanent] in
            do {
                if debounce { try await Task.sleep(for: .milliseconds(150)) }
                try Task.checkCancellation()
                let list = try await Task.detached(priority: .userInitiated) {
                    var list = Snapshot()
                    if let savedID { list.saved = try database.getZettelNote(id: savedID) }
                    switch mode {
                    case .fleeting:
                        list.notes = try database.zettelNotes(kind: .fleeting)
                    case .permanent:
                        list.notes = try query.isEmpty
                            ? database.permanentAndLiteratureZettelNotes(includeLiterature: showLiteratureInPermanent)
                            : database.searchZettelNotes(query: query, scope: .permanent(includeLiterature: showLiteratureInPermanent))
                    case .projects:
                        if let projectID {
                            list.notes = try query.isEmpty ? database.zettelNotes(projectId: projectID)
                                : database.searchZettelNotes(query: query, scope: .project(projectID))
                        } else {
                            list.projects = try database.zettelProjects()
                            list.counts = try database.zettelProjectCounts()
                        }
                    }
                    return list
                }.value
                guard !Task.isCancelled, let self else { return }
                if let savedID, let draft = self.draft, draft.id == savedID, !draft.hasChanges {
                    if let saved = list.saved {
                        draft.note = saved
                        draft.saved = saved
                    } else {
                        self.draft = nil
                        self.inspector = false
                    }
                }
                self.notes = list.notes
                self.loading = nil
                if mode == .projects, projectID == nil {
                    self.projects = list.projects
                    self.counts = list.counts
                }
                self.loaded = true
                if mode == .fleeting { await self.loadExcerpts(offset: 0).value }
            } catch {
                if !Task.isCancelled { self?.error = error.localizedDescription }
            }
        }
        loading = task
        return task
    }

    private struct Snapshot: Sendable {
        var saved: ZettelNote?
        var notes: [ZettelNote] = []
        var projects: [ZettelProject] = []
        var counts: [UUID: Int] = [:]
    }

    @discardableResult
    func loadExcerpts(offset: Int) -> Task<Void, Never> {
        stopExcerptRead()
        loadingExcerpts = true
        let read = Task.detached(priority: .utility) { [database] in
            try Task.checkCancellation()
            return try database.withReadSnapshot(cancellable: true) {
                try $0.fleetingMindMapExcerpts(offset: offset, limit: 64)
            }
        }
        excerptRead = read
        let task = Task { [weak self] in
            do {
                let page = try await read.value
                guard !Task.isCancelled, let self else { return }
                if offset == 0 { excerpts = page.items } else { excerpts += page.items }
                nextExcerpt = page.next
            } catch {
                if !Task.isCancelled { self?.error = error.localizedDescription }
            }
            if !Task.isCancelled {
                self?.loadingExcerpts = false
                self?.excerptRead = nil
            }
        }
        excerptTask = task
        return task
    }

    func stopExcerptRead() {
        excerptRead?.cancel()
        excerptTask?.cancel()
        excerptRead = nil
        excerptTask = nil
        loadingExcerpts = false
    }

    private func writeNote(_ note: ZettelNote, expected: ZettelNote? = nil) throws {
        let resume = loadingExcerpts
        if resume { stopExcerptRead() }
        defer { if resume { loadExcerpts(offset: nextExcerpt ?? 0) } }
        try database.saveZettelNote(note, validate: true, expected: expected, alongside: {})
    }

    @discardableResult
    func search(_ value: String) -> Task<Void, Never>? {
        guard mode == .permanent || projectID != nil else { return nil }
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
            if draft.note.kind == .fleeting, !draft.note.body.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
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
            excerpts = []
            loaded = false
        }
        if mode == .fleeting || draft == nil { inspector = false }
        self.mode = mode
        projectID = project
        query = ""
    }

    func newNote() {
        let kind: ZettelNoteKind = mode == .fleeting ? .fleeting : mode == .projects ? .project : .permanent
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
        case .existing(let note):
            if draft?.id != note.id { present(note, saved: true) }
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
        guard draft.note.kind == .literature, let id = draft.note.sourceCardId else { return }
        do {
            let eligible = try await database.zettelRead { try $0.getCard(id: id)?.isFleetingExcerpt == true }
            if draft === self.draft && !Task.isCancelled { draft.canSyncTitle = eligible }
        } catch { if !Task.isCancelled { self.error = error.localizedDescription } }
    }

    func convert(to kind: ZettelNoteKind) {
        guard let draft, draft.note.kind == .fleeting, kind == .permanent || kind == .literature else { return }
        draft.note.kind = kind
        if kind == .literature { showLiteratureInPermanent = true }
        setScope(.permanent, project: nil)
        refresh()
    }

    public func open(_ id: UUID) {
        guard id != draft?.id else { return }
        run {
            guard let note = try database.getZettelNote(id: id) else {
                throw ZettelValidationError(message: "This note is unavailable in the current library.")
            }
            present(note, saved: true)
        }
    }

    private enum Direction { case back, forward }

    private func present(_ note: ZettelNote, saved: Bool, canSyncTitle: Bool = false, history: Direction? = nil) {
        navigate { [weak self] in
            guard let self else { return }
            if let current = draft?.saved?.id {
                if history == .back { future.append(current) } else { past.append(current) }
            }
            if let history {
                if history == .back { past.removeLast() } else { future.removeLast() }
            } else { future.removeAll() }
            let mode: ZettelMode = note.kind == .fleeting ? .fleeting : note.kind == .project ? .projects : .permanent
            let reload = self.mode != mode || projectID != note.projectId || !loaded ||
                (note.kind == .literature && !showLiteratureInPermanent) || history != nil
            if note.kind == .literature { showLiteratureInPermanent = true }
            if reload {
                setScope(mode, project: note.projectId)
                refresh()
            }
            draft = ZettelDraft(note, saved: saved)
            draft?.canSyncTitle = canSyncTitle
        }
    }

    func travel(back: Bool) {
        run {
            while let id = back ? past.last : future.last {
                if let note = try database.getZettelNote(id: id) {
                    present(note, saved: true, history: back ? .back : .forward)
                    return
                }
                if back { past.removeLast() } else { future.removeLast() }
            }
        }
    }

    @discardableResult
    func capture(_ body: String) throws -> ZettelNote {
        guard !body.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            throw ZettelValidationError(message: "Write a thought first.")
        }
        let note = ZettelNote(kind: .fleeting, body: body)
        try writeNote(note)
        if mode == .fleeting {
            if loaded { notes.insert(note, at: 0) }
            if loading != nil { refresh() }
        }
        return note
    }

    public func flushFleeting() {
        guard let draft, draft.note.kind == .fleeting, draft.hasChanges,
              !draft.note.body.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return }
        run { try save(draft) }
    }

    func cancelEditing() {
        guard let saved = draft?.saved else { draft = nil; return }
        draft = ZettelDraft(saved, saved: true)
        if saved.kind == .fleeting && mode != .fleeting {
            setScope(.fleeting, project: nil)
            refresh()
        }
    }

    func save(_ draft: ZettelDraft) throws {
        guard draft === self.draft else { return }
        draft.addTag()
        var note = draft.note
        if note.kind == .fleeting && note.body.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            throw ZettelValidationError(message: "Write a thought first.")
        }
        note.updatedAt = Date()
        if note.kind == .literature, note.sourceCardId != nil {
            if let card = try ZettelStudyBridge.saveDistilledLiteratureNote(note,
                syncUntitledCardTitle: draft.canSyncTitle && draft.syncUntitledCardTitle, in: database, expected: draft.saved) {
                draft.canSyncTitle = false
                onCardUpdated?(card)
            }
        } else {
            try writeNote(note, expected: draft.saved)
        }
        draft.note = note
        draft.saved = note
        if mode == .fleeting {
            notes.removeAll { $0.id == note.id }
            notes.insert(note, at: 0)
            if !loaded || loading != nil { refresh() }
        } else { refresh() }
    }

    func deleteNote() throws {
        guard let draft else { return }
        if let saved = draft.saved { try database.deleteZettelNote(id: saved.id) }
        past.removeAll { $0 == draft.id }
        future.removeAll { $0 == draft.id }
        self.draft = nil
        if mode == .fleeting && loading == nil { notes.removeAll { $0.id == draft.id } }
        else { refresh() }
    }

    func saveProject(_ project: ZettelProject) throws {
        var value = project
        value.name = value.name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !value.name.isEmpty else { throw ZettelValidationError(message: "Enter a project name.") }
        value.updatedAt = Date()
        try database.saveZettelProject(value)
        refresh()
    }

    func deleteProject(_ project: ZettelProject) throws {
        try database.deleteZettelProject(id: project.id)
        refresh()
    }

    func candidates(for note: ZettelNote, query: String) async throws -> [ZettelNote] {
        let matches = try await Task.detached(priority: .userInitiated) { [database] in
            let notes = try database.linkableZettelNotes(for: note, projectId: note.projectId)
            return query.isEmpty ? notes : notes.filter(ZettelSearchMatcher(query: query).matches)
        }.value
        try Task.checkCancellation()
        return matches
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
