import Foundation

public struct CloudSyncProgress: Equatable, Sendable {
    public let completed: Int
    public let total: Int
    public let currentItem: String
    public let phase: String
}

struct CloudOverview: Sendable {
    var local: [CloudID: CloudEntry] = [:]
    var remote: [CloudID: CloudEntry] = [:]
    var selected: Set<CloudID> = []
    var active: Set<CloudID> = []
    var verified: Set<CloudID> = []
    var downloaded: Set<CloudID> = []
    var conflicts: [SyncConflict] = []
    var changed = false
    var refreshedZettel = false
    var refreshedNotebooks: Set<UUID> = []
    var refreshedBibliographies: [URL] = []

    var all: [CloudID: CloudEntry] {
        remote.merging(local) { there, here in
            var merged = here
            merged.uploadedAt = there.uploadedAt ?? here.uploadedAt
            merged.coverDigest = here.coverDigest ?? there.coverDigest
            return merged
        }
    }

    static func expand(_ roots: Set<CloudID>, in items: [CloudID: CloudEntry],
                       skipping excluded: Set<CloudID> = []) -> Set<CloudID> {
        var result = Set<CloudID>()
        var remaining = Array(roots)
        while let key = remaining.popLast() {
            guard !excluded.contains(key), result.insert(key).inserted else { continue }
            remaining.append(contentsOf: items[key]?.includes ?? [])
        }
        return result
    }
}

private struct Subscriptions: Codable {
    var conflicts: [SyncConflict]?
    var writer = UUID()
    var selected: Set<CloudID> = []
    var excluded: Set<CloudID> = []
    var downloaded: Set<CloudID> = []
    var verified: Set<CloudID> = []
    var references: [CloudID: URL] = [:]
    /// Filenames stored inside `library.storage` (independent of absolute container UUIDs).
    var managedReferences: [CloudID: String]?
    /// Security-scoped bookmarks for external `.bib` files (survives iOS relaunches / macOS sandbox).
    var referenceBookmarks: [CloudID: Data]?
    var remote: [CloudID: CloudEntry] = [:]
    var lastSeq: String?
    var dirtyCursor: Int64?
    var remoteRevs: [CloudID: String]?
    var pendingUploads: Set<CloudID>?
    var header: String { "mg1-" + writer.uuidString + ".json" }

    enum CodingKeys: CodingKey {
        case writer, selected, excluded, downloaded, verified, references, remote, conflicts
        case managedReferences, referenceBookmarks
        case lastSeq, dirtyCursor, remoteRevs, pendingUploads
    }
}

private struct MergeBase: Codable {
    var bytes: Data
    var baseline: CloudRecord
    var seen: Set<String>
    var pending: Bool
    var stamps: [String: CloudFileStamp]?
    var uploadRevision: String?
}

private extension CloudRecord {
    // Missing bytes are not an unlink. Both the live sync and read-only
    // uploader must preserve the register until the last reference is gone.
    mutating func retainLinkedImages(from baseline: CloudRecord, id: CloudID, missing: Set<String>) throws {
        let prefix = "asset.image-"
        if id.kind == .notebook {
            for hash in missing {
                fields[prefix + hash] = baseline.fields[prefix + hash]
            }
            return
        }
        guard id == .zettelVault else { return }
        let absentKeys = baseline.fields.keys.filter { $0.hasPrefix(prefix) && fields[$0] == nil }
        guard !absentKeys.isEmpty else { return }
        let images = CloudLibrary.zettelImages(try rows("zettelNote", as: ZettelNote.self))
        for key in absentKeys where images.contains(String(key.dropFirst(prefix.count))) {
            fields[key] = baseline.fields[key]
        }
    }

    func requireNotebookImages(_ missing: Set<String>, title: String) throws {
        guard !missing.isEmpty else { return }
        // A peer might have removed the last reference while we were offline.
        for card in try rows("card", as: NoteCard.self) {
            if let hash = card.highlightPicHash, missing.contains(hash), fields["asset.image-" + hash] == nil {
                throw CloudError.invalid("Notebook “\(title)” needs image “\(hash)”. Restore it or sync the device that has it first.")
            }
        }
    }
}

private struct Plan {
    let id: CloudID
    let local: CloudRecord?
    var base: MergeBase
    let merged: CloudRecord
    let assets: [String: CloudAssetSource]

    // A remote pan or zoom should neither rewrite hundreds of cards nor
    // move an active reader. Check deletions as well as inserted fields.
    var topicOnly: Bool {
        guard id.kind == .notebook, let before = local?.fields else { return false }
        let after = merged.fields
        return before.allSatisfy { $0.key.hasPrefix("topic.") || after[$0.key] == $0.value }
            && after.keys.allSatisfy { $0.hasPrefix("topic.") || before[$0] != nil }
    }
}

actor CloudSync {
    private var library: CloudLibrary
    private let transport: any CloudTransport
    private var state: Subscriptions
    private var baseCache: [CloudID: MergeBase] = [:]
    private var latestOverview: CloudOverview?
    private var referenceStamps: [CloudID: (size: Int64, modified: Date?)] = [:]
    private var scopedReferenceURLs: [CloudID: URL] = [:]
    private var attemptedCoverBackfills = Set<CloudID>()
    private var backfillingCovers = false
    private var running = false

    func isBackfillingCovers() -> Bool { backfillingCovers }
    private let stateURL: URL
    nonisolated var storage: URL { stateURL.deletingLastPathComponent() }
    /// Snapshot of previously persisted subscriptions and verified items loaded
    /// synchronously from disk so shelf sync icons stay accurate before the
    /// first background sync finishes.
    nonisolated let cachedOverview: CloudOverview

    init(library: CloudLibrary, transport: any CloudTransport) throws {
        var library = library
        self.transport = transport
        try FileManager.default.createDirectory(at: library.storage, withIntermediateDirectories: true)
        let url = library.storage.appendingPathComponent("subscriptions.json")
        stateURL = url
        let saved = FileManager.default.fileExists(atPath: url.path)
            ? try JSONDecoder().decode(Subscriptions.self, from: Data(contentsOf: url)) : Subscriptions()
        state = saved
        let cachedActive = CloudOverview.expand(saved.selected, in: saved.remote, skipping: saved.excluded)
            .union(saved.verified.subtracting(saved.excluded))
        cachedOverview = CloudOverview(
            remote: saved.remote,
            selected: saved.selected,
            active: cachedActive,
            verified: saved.verified,
            downloaded: saved.downloaded
        )
        var resolvedRefs: [CloudID: URL] = [:]
        var managed = saved.managedReferences ?? [:]
        var bookmarks = saved.referenceBookmarks ?? [:]
        var activeScopes: [CloudID: URL] = [:]
        var stateNeedsSave = false

        // 1. Resolve container-relative managed `.bib` files first (immune to container UUID shifts).
        for (id, filename) in managed where id.kind == .bibliography {
            let safeName = (filename as NSString).lastPathComponent
            guard !safeName.isEmpty, CloudID.bibliographyFile(safeName) == id else { continue }
            let target = library.storage.appendingPathComponent(safeName)
            resolvedRefs[id] = target
            if FileManager.default.fileExists(atPath: target.path) {
                try? library.db.reconcileReferenceStudyLinkPaths(for: target)
            }
            if saved.references[id]?.standardizedFileURL != target.standardizedFileURL {
                stateNeedsSave = true
            }
        }

        // 2. Resolve persistent security-scoped bookmarks for external `.bib` files.
        for (id, data) in bookmarks where id.kind == .bibliography && resolvedRefs[id] == nil {
            if let resolved = CloudLibrary.resolveReferenceBookmark(data) {
                if resolved.url.startAccessingSecurityScopedResource() {
                    activeScopes[id] = resolved.url
                }
                if let refreshed = resolved.refreshed {
                    bookmarks[id] = refreshed
                    stateNeedsSave = true
                }
                resolvedRefs[id] = resolved.url
                if FileManager.default.fileExists(atPath: resolved.url.path) {
                    try? library.db.reconcileReferenceStudyLinkPaths(for: resolved.url)
                }
                if saved.references[id]?.standardizedFileURL != resolved.url.standardizedFileURL {
                    stateNeedsSave = true
                }
            }
        }

        // 3. Migrate legacy raw `saved.references` entries transparently.
        for (id, url) in saved.references where resolvedRefs[id] == nil {
            if library.isBibliographyFile(id, url: url) {
                let fallback = library.storage.appendingPathComponent(url.lastPathComponent)
                let isInManagedLocation = library.isManagedReference(url)
                    || url.path.contains("/MarginGraph/Cloud/")
                if isInManagedLocation && FileManager.default.fileExists(atPath: fallback.path) {
                    managed[id] = fallback.lastPathComponent
                    resolvedRefs[id] = fallback
                    try? library.db.reconcileReferenceStudyLinkPaths(for: fallback)
                    stateNeedsSave = true
                    continue
                }
                let scoped = url.startAccessingSecurityScopedResource()
                let exists = FileManager.default.fileExists(atPath: url.path)
                if exists {
                    if scoped { activeScopes[id] = url }
                    resolvedRefs[id] = url
                    if let bookmark = CloudLibrary.makeReferenceBookmark(for: url) {
                        bookmarks[id] = bookmark
                        stateNeedsSave = true
                    }
                    continue
                }
                if scoped { url.stopAccessingSecurityScopedResource() }
                if FileManager.default.fileExists(atPath: fallback.path) {
                    managed[id] = fallback.lastPathComponent
                    resolvedRefs[id] = fallback
                    try? library.db.reconcileReferenceStudyLinkPaths(for: fallback)
                    stateNeedsSave = true
                } else {
                    resolvedRefs[id] = url
                }
            } else {
                resolvedRefs[id] = url
            }
        }

        state.references = resolvedRefs
        state.managedReferences = managed.isEmpty ? nil : managed
        state.referenceBookmarks = bookmarks.isEmpty ? nil : bookmarks
        library.references = resolvedRefs
        scopedReferenceURLs = activeScopes
        self.library = library
        if stateNeedsSave { try? CloudRecord.encode(state).write(to: url, options: .atomic) }
        try? library.db.ensureCloudDirtyTracking()
    }

    deinit {
        for url in scopedReferenceURLs.values {
            url.stopAccessingSecurityScopedResource()
        }
    }

    private func recordReferenceLocation(_ id: CloudID, url: URL) {
        guard id.kind == .bibliography else { return }
        if let old = scopedReferenceURLs.removeValue(forKey: id), old.standardizedFileURL != url.standardizedFileURL {
            old.stopAccessingSecurityScopedResource()
        }
        library.references[id] = url
        state.references[id] = url
        var managed = state.managedReferences ?? [:]
        var bookmarks = state.referenceBookmarks ?? [:]
        if library.isManagedReference(url) {
            managed[id] = url.lastPathComponent
            bookmarks.removeValue(forKey: id)
        } else {
            managed.removeValue(forKey: id)
            if url.startAccessingSecurityScopedResource() {
                scopedReferenceURLs[id] = url
            }
            if let data = CloudLibrary.makeReferenceBookmark(for: url) {
                bookmarks[id] = data
            }
        }
        state.managedReferences = managed.isEmpty ? nil : managed
        state.referenceBookmarks = bookmarks.isEmpty ? nil : bookmarks
    }

    var supportsLiveChanges: Bool { transport is any DeltaCloudTransport }

    func waitForRemoteChanges(timeoutSeconds: Int = 25) async throws -> Bool {
        guard let delta = transport as? any DeltaCloudTransport, let seq = state.lastSeq else {
            return false
        }
        return try await delta.waitForChanges(since: seq, timeoutSeconds: timeoutSeconds)
    }

    // An empty subscribed vault is a real snapshot (including deletion of
    // the last note). An empty device without a base still needs a download.
    private func localCatalog(remote: [CloudID: CloudEntry]) throws -> [CloudID: CloudEntry] {
        let localVault = state.selected.contains(.zettelVault) &&
            (remote[.zettelVault] == nil || FileManager.default.fileExists(atPath: baseURL(.zettelVault).path))
        var local = try library.catalog(includeEmptyVault: localVault)
        // Excluded children that have no cloud version (stopped or cloud-deleted)
        // must not stay attached to parent folders, documents, or decks.
        for id in local.keys where id.kind == .folder || id.kind == .document || id.kind == .deck {
            local[id]?.includes.removeAll { state.excluded.contains($0) && remote[$0] == nil }
        }
        return local
    }

    func overview() throws -> CloudOverview {
        try overview(local: localCatalog(remote: state.remote))
    }

    private func overview(local: [CloudID: CloudEntry]) throws -> CloudOverview {
        var result = CloudOverview(local: local, remote: state.remote, selected: state.selected,
                                   verified: state.verified, downloaded: state.downloaded)
        result.conflicts = try (state.conflicts ?? []).map(comparison)
        result.active = CloudOverview.expand(state.selected, in: result.all, skipping: state.excluded)
        latestOverview = result
        return result
    }

    private func bibliographyChangedOnDisk() -> Bool {
        guard !state.references.isEmpty else { return false }
        let fm = FileManager.default
        for (id, url) in state.references {
            guard !state.excluded.contains(id) else { continue }
            guard let attrs = try? fm.attributesOfItem(atPath: url.path) else { return true }
            let size = (attrs[.size] as? NSNumber)?.int64Value ?? -1
            let modified = attrs[.modificationDate] as? Date
            guard let cached = referenceStamps[id], cached.size == size, cached.modified == modified else {
                return true
            }
        }
        return false
    }

    private func recordReferenceStamps() {
        let fm = FileManager.default
        var stamps: [CloudID: (size: Int64, modified: Date?)] = [:]
        for (id, url) in state.references where !state.excluded.contains(id) {
            if let attrs = try? fm.attributesOfItem(atPath: url.path) {
                let size = (attrs[.size] as? NSNumber)?.int64Value ?? -1
                stamps[id] = (size, attrs[.modificationDate] as? Date)
            }
        }
        referenceStamps = stamps
    }

    // Local verification must not publish a header, mutate a base or trust
    // cached file stamps. Compare content changes separately from missing bytes.
    func verifyLocal() throws -> LocalIntegrity {
        guard !running else { throw CloudError.changedBecause("already-running") }
        let report = try library.db.withReadSnapshot(cancellable: true) { db in
            let check = try db.zettelRows("PRAGMA quick_check(5)") { db.text($0, 0) }
            var result = LocalIntegrity()
            if check != ["ok"] { result.issues += check }
            let violations = try db.zettelRows("PRAGMA foreign_key_check") { db.text($0, 0) }
            if !violations.isEmpty { result.issues.append("\(violations.count) broken database references") }
            return result
        }
        var result = report
        let info = try overview()
        let source = try library.indexedForCapture()
        for id in info.active.sorted() {
            try Task.checkCancellation()
            guard let entry = info.local[id] else {
                if info.verified.contains(id) { result.issues.append("Missing item · " + (info.remote[id]?.displayTitle ?? id.id)) }
                continue
            }
            result.checked += 1
            do {
                guard let snapshot = try source.capture(id, catalog: info.local) else { throw CloudError.changed }
                try snapshot.record.requireNotebookImages(snapshot.missingNotebookImages, title: entry.displayTitle)
                if id == .zettelVault {
                    let names = CloudLibrary.zettelImages(try snapshot.record.rows("zettelNote", as: ZettelNote.self))
                    if let missing = names.sorted().first(where: { snapshot.record.fields["asset.image-" + $0] == nil }) {
                        throw CloudError.invalid("Missing image " + missing)
                    }
                }
                if let saved = try base(id) {
                    if saved.baseline != snapshot.record { result.changed += 1 }
                    for (key, data) in saved.baseline.fields where key.hasPrefix("asset.") && data != snapshot.record.fields[key] {
                        if snapshot.record.fields[key] != nil {
                            result.issues.append(entry.displayTitle + " · file differs from the last sync")
                        } else if key == "asset.original" || key == "asset.book" {
                            result.issues.append(entry.displayTitle + " · original file unavailable")
                        }
                    }
                }
            } catch {
                try Task.checkCancellation()
                result.issues.append(entry.displayTitle + " · " + error.localizedDescription)
            }
        }
        return result
    }

    private func save() throws { try CloudRecord.encode(state).write(to: stateURL, options: .atomic) }

    private func baseURL(_ id: CloudID) -> URL { library.storage.appendingPathComponent(id.id + ".base") }

    private func base(_ id: CloudID) throws -> MergeBase? {
        if let cached = baseCache[id] { return cached }
        let url = baseURL(id)
        guard FileManager.default.fileExists(atPath: url.path) else { return nil }
        let decoded = try JSONDecoder().decode(MergeBase.self, from: Data(contentsOf: url))
        baseCache[id] = decoded
        return decoded
    }

    private func save(_ base: MergeBase, id: CloudID) throws {
        try CloudRecord.encode(base).write(to: baseURL(id), options: .atomic)
        baseCache[id] = base
    }

    private struct PrecheckedItem: Sendable {
        let id: CloudID
        let base: MergeBase?
        let snapshot: CloudSnapshot?
        let clean: Bool
        let refreshedBase: MergeBase?
    }

    // Run independent read-only captures (SQLite indexes already loaded in memory,
    // plus SMB/disk stat & SHA-256 hashing) concurrently across bounded workers so
    // checking 1,800+ items completes in a fraction of the sequential time.
    private func precheckItems(
        _ ids: [CloudID],
        source: CloudLibrary,
        local: [CloudID: CloudEntry],
        remote: [CloudID: CloudEntry],
        peers: [CloudID: [CloudEntry]],
        graph: [CloudID: CloudEntry],
        verify: Bool,
        report: @escaping @Sendable (String) -> Void
    ) async throws -> [CloudID: PrecheckedItem] {
        let cachedBases = baseCache
        let storage = library.storage
        let refKeys = Set(state.references.keys)
        return try await withThrowingTaskGroup(of: PrecheckedItem.self) { group in
            var iterator = ids.makeIterator()
            let maxWorkers = min(8, ids.count)

            func enqueue(_ id: CloudID) {
                let initialBase = cachedBases[id]
                let basePath = storage.appendingPathComponent(id.id + ".base")
                let item = graph[id]
                let versions = Set((peers[id] ?? []).map(\.digest))
                let localEntry = local[id]
                let hasRef = refKeys.contains(id)
                let title = item?.title ?? ""
                group.addTask {
                    try Task.checkCancellation()
                    let loadedBase: MergeBase?
                    if let initialBase {
                        loadedBase = initialBase
                    } else if FileManager.default.fileExists(atPath: basePath.path) {
                        loadedBase = try JSONDecoder().decode(MergeBase.self, from: Data(contentsOf: basePath))
                    } else {
                        loadedBase = nil
                    }
                    let snapshot = try source.capture(id, catalog: local, cached: verify ? [:] : loadedBase?.stamps ?? [:])
                    if snapshot == nil, hasRef {
                        throw CloudError.invalid("A selected bibliography entry is unavailable. Reopen its file or stop syncing the entry.")
                    }
                    var projection = snapshot?.record
                    let missing = snapshot?.missingNotebookImages ?? []
                    if let loadedBase {
                        try projection?.retainLinkedImages(from: loadedBase.baseline, id: id, missing: missing)
                    }
                    if let loadedBase, snapshot != nil {
                        for child in try loadedBase.baseline.values("include", as: CloudID.self)
                            where local[child] == nil && remote[child] != nil {
                            try projection?.set(child, "include." + child.id)
                        }
                    }
                    let known = loadedBase?.seen ?? []
                    let dirty = projection != nil && projection != loadedBase?.baseline
                    let backupID = item?.verifiedBackupID
                    let needsDesignation = backupID != nil && localEntry?.verifiedBackupID != backupID
                    let isClean = item != nil && loadedBase != nil && loadedBase?.pending == false && !dirty
                        && snapshot != nil && !verify && !versions.isEmpty && !needsDesignation
                        && missing.isEmpty && versions.isSubset(of: known)
                    var updatedBase: MergeBase? = nil
                    if isClean, let loadedBase, let snapshot, loadedBase.stamps != snapshot.stamps {
                        var refreshed = loadedBase
                        refreshed.stamps = snapshot.stamps
                        try CloudRecord.encode(refreshed).write(to: basePath, options: .atomic)
                        updatedBase = refreshed
                    }
                    report(title)
                    return PrecheckedItem(id: id, base: updatedBase ?? loadedBase, snapshot: snapshot,
                                          clean: isClean, refreshedBase: updatedBase)
                }
            }

            for _ in 0..<maxWorkers {
                if let next = iterator.next() { enqueue(next) }
            }
            var out: [CloudID: PrecheckedItem] = [:]
            out.reserveCapacity(ids.count)
            while let result = try await group.next() {
                out[result.id] = result
                if let next = iterator.next() { enqueue(next) }
            }
            return out
        }
    }

    private func comparison(_ saved: SyncConflict) throws -> SyncConflict {
        guard case .cloud(let owner, let key) = saved.source else { return saved }
        let parts = key.split(separator: ".")
        guard parts.count == 3, let id = UUID(uuidString: String(parts[1])) else { return saved }
        let field: String
        if owner == .zettelVault, let note = try library.db.getZettelNote(id: id) {
            switch parts[2] {
            case "title": field = note.title
            case "body": field = note.body
            case "excerpt": field = note.excerpt
            default: return saved
            }
        } else if owner.kind == .notebook, let card = try library.db.getCard(id: id), card.topicId == owner.uuid {
            switch parts[2] {
            case "title": field = card.title
            case "highlightText": field = card.highlightText
            case "notesText": field = card.notesText
            default: return saved
            }
        } else { return saved }
        var result = saved
        if field != saved.expected { result.newerDraft = field }
        return result
    }

    func resolve(_ conflict: SyncConflict, text: String) throws -> CloudOverview {
        var saved = conflict
        saved.newerDraft = nil
        guard !running, let pending = state.conflicts, pending.contains(saved),
              case .cloud(let owner, let key) = conflict.source else { throw CloudError.changed }
        let parts = key.split(separator: ".")
        guard parts.count == 3, let id = UUID(uuidString: String(parts[1])) else { throw CloudError.changed }
        let db = library.db
        func check(_ current: String) throws {
            guard current == (conflict.newerDraft ?? conflict.expected) || current == text else {
                throw CloudError.invalid("This field changed again. Reopen Cloud Sync to compare your latest edits.")
            }
        }
        try Task.checkCancellation()
        try db.transaction(immediate: true) {
            switch (owner.kind, parts[0]) {
            case (.zettel, "zettelNote"):
                guard owner == .zettelVault, var note = try db.getZettelNote(id: id) else { throw CloudError.changed }
                switch parts[2] {
                case "title": try check(note.title); note.title = text
                case "body": try check(note.body); note.body = text
                case "excerpt": try check(note.excerpt); note.excerpt = text
                default: throw CloudError.changed
                }
                note.updatedAt = Date()
                try db.writeZettelNote(note, validate: true)
            case (.notebook, "card"):
                guard var card = try db.getCard(id: id), card.topicId == owner.uuid else { throw CloudError.changed }
                switch parts[2] {
                case "title": try check(card.title); card.title = text
                case "highlightText": try check(card.highlightText); card.highlightText = text
                case "notesText":
                    try check(card.notesText)
                    if card.notesText != text { card.richComments = RichNoteComment.matching(card.richComments ?? [], in: text) }
                    card.notesText = text
                default: throw CloudError.changed
                }
                card.updatedAt = Date()
                try db.updateCard(card)
            default: throw CloudError.changed
            }
        }
        // Reassign a register even when the user chose the current winner.
        // Otherwise the competing title would return on the next peer merge.
        if key.hasSuffix(".title"), var saved = try base(owner) {
            saved.baseline.fields[key] = nil
            try save(saved, id: owner)
        }
        state.verified.remove(owner)
        state.conflicts = pending.filter { $0.id != conflict.id }
        do { try save() } catch { state.conflicts = pending; throw error }
        var result = try overview()
        result.changed = true
        result.refreshedZettel = owner == .zettelVault
        if owner.kind == .notebook { result.refreshedNotebooks = [owner.uuid] }
        return result
    }

    func select(_ id: CloudID, file: URL? = nil) throws {
        guard !running else { throw CloudError.changedBecause("already-running") }
        if let file, id.kind == .bibliography {
            recordReferenceLocation(id, url: file)
        }
        state.selected.insert(id)
        let included = CloudOverview.expand([id], in: state.remote, skipping: [])
        state.excluded.subtract(included)
        state.verified.subtract(included)
        try save()
    }

    func select(_ ids: Set<CloudID>, files: [CloudID: URL] = [:]) throws {
        guard !running else { throw CloudError.changedBecause("already-running") }
        let included = CloudOverview.expand(ids, in: state.remote, skipping: [])
        for id in ids {
            if let file = files[id], id.kind == .bibliography {
                recordReferenceLocation(id, url: file)
            }
            state.selected.insert(id)
        }
        state.excluded.subtract(included)
        state.verified.subtract(included)
        try save()
    }

    @discardableResult
    func stop(_ id: CloudID) throws -> CloudOverview {
        guard !running else { throw CloudError.changedBecause("already-running") }
        state.selected.remove(id)
        state.excluded.insert(id)
        try save()
        return try overview()
    }

    /// Stops syncing locally deleted items (and any exclusively linked notebooks
    /// that were removed alongside them) so future syncs never re-download them
    /// onto this device while leaving their cloud copies intact.
    @discardableResult
    func stopAfterLocalDelete(_ ids: Set<CloudID>) throws -> CloudOverview {
        guard !running else { throw CloudError.changedBecause("already-running") }
        let removed = try expandLocallyDeleted(ids, remote: state.remote)
        for id in removed {
            state.selected.remove(id)
            state.excluded.insert(id)
            state.downloaded.remove(id)
            state.verified.remove(id)
            baseCache.removeValue(forKey: id)
            try? FileManager.default.removeItem(at: baseURL(id))
        }
        try save()
        return try overview()
    }

    /// Publishes deletion tombstones to OpenCloud / CouchDB for locally deleted items
    /// (and any exclusively linked notebooks that were deleted with them),
    /// then stops syncing them on this device.
    @discardableResult
    func deleteFromCloud(_ ids: Set<CloudID>) async throws -> CloudOverview {
        guard !running else { throw CloudError.changedBecause("already-running") }
        running = true
        defer { running = false }
        try Task.checkCancellation()
        if let delta = transport as? any DeltaCloudTransport {
            var remote = state.remote
            var revs = state.remoteRevs ?? [:]
            let removed = try expandLocallyDeleted(ids, remote: remote)
            for id in removed {
                for _ in 0..<3 {
                    let current = try await delta.getDoc(id)
                    let maxGen = max(current?.entry.generation ?? 0, remote[id]?.generation ?? 0)
                    let tombstone = CloudEntry(id: id, title: "", includes: [], digest: "", generation: maxGen + 1, deleted: true)
                    do {
                        let nextRev = try await delta.deleteDoc(id, entry: tombstone, rev: current?.rev ?? revs[id])
                        revs[id] = nextRev
                        remote.removeValue(forKey: id)
                        break
                    } catch DeltaTransportError.conflict {
                        continue
                    }
                }
            }
            // Detach deleted entries from remaining remote parent include lists
            // so parent documents/folders stop listing them immediately.
            var affectedParents = Set<CloudID>()
            for key in remote.keys where !removed.contains(key) {
                if var entry = remote[key], entry.includes.contains(where: { removed.contains($0) }) {
                    entry.includes.removeAll { removed.contains($0) }
                    remote[key] = entry
                    affectedParents.insert(key)
                }
            }
            for id in removed {
                state.selected.remove(id)
                state.excluded.insert(id)
                state.downloaded.remove(id)
                state.verified.remove(id)
                state.pendingUploads?.remove(id)
                state.remote.removeValue(forKey: id)
                baseCache.removeValue(forKey: id)
                try? FileManager.default.removeItem(at: baseURL(id))
            }
            state.verified.subtract(affectedParents)
            state.remote = remote
            state.remoteRevs = revs
            try save()
            return try overview()
        }
        let (_, peers, previous, tombstones) = try await catalogs()
        var own = previous
        var remote = peers.compactMapValues(CloudEntry.latest)
        let removed = try expandLocallyDeleted(ids, remote: remote)
        for id in removed {
            let maxGen = max(remote[id]?.generation ?? 0, own[id]?.generation ?? 0, tombstones[id] ?? 0)
            own[id] = CloudEntry(id: id, title: "", includes: [], digest: "", generation: maxGen + 1, deleted: true)
            remote.removeValue(forKey: id)
        }
        // Detach deleted entries from our own folder/parent include lists.
        for key in own.keys where !removed.contains(key) {
            if var entry = own[key], entry.includes.contains(where: { removed.contains($0) }) {
                entry.includes.removeAll { removed.contains($0) }
                own[key] = entry
            }
        }
        if previous != own {
            let data = try CloudRecord.encode(own.values.sorted { $0.id < $1.id })
            try await verifiedPut(data, key: state.header)
        }
        for id in removed {
            state.selected.remove(id)
            state.excluded.insert(id)
            state.downloaded.remove(id)
            state.verified.remove(id)
            state.remote.removeValue(forKey: id)
            baseCache.removeValue(forKey: id)
            try? FileManager.default.removeItem(at: baseURL(id))
        }
        state.remote = remote
        try save()
        return try overview()
    }

    private func expandLocallyDeleted(_ ids: Set<CloudID>, remote: [CloudID: CloudEntry]) throws -> Set<CloudID> {
        var result = ids
        let survivingBooks = Set(try library.db.allDocuments().map(CloudID.book))
        var retainedNotebooks = Set<CloudID>()
        for (key, entry) in remote where key.kind == .document && !ids.contains(key) {
            if survivingBooks.contains(key) || state.selected.contains(key) {
                retainedNotebooks.formUnion(entry.includes.filter { $0.kind == .notebook })
            }
        }
        for id in ids where id.kind == .document {
            for child in remote[id]?.includes ?? [] where child.kind == .notebook {
                guard !retainedNotebooks.contains(child),
                      (try? library.db.getTopic(id: child.uuid)) == nil else { continue }
                result.insert(child)
            }
        }
        return result
    }

    private func verifiedPut(_ data: Data, key: String) async throws {
        try Task.checkCancellation()
        try await transport.put(data, at: key)
        guard try await transport.get(key) == data else { throw CloudError.invalid("Upload verification failed. Local files were kept.") }
    }

    func localDocumentSource(for id: CloudID) -> (url: URL, documentType: String)? {
        guard id.kind == .document,
              let books = try? library.db.allDocuments(),
              let book = books.first(where: { CloudID.book($0) == id }) else {
            return nil
        }
        return (library.source(book), book.documentType)
    }

    /// Backfills compact JPEG cover thumbnails onto already-synced remote documents
    /// that exist locally on this device so other devices (e.g. iPad/iPhone) show covers
    /// for cloud-only items without waiting for a note or PDF edit.
    func backfillMissingCovers(
        onProgress: (@Sendable (Int, Int) -> Void)? = nil
    ) async -> CloudOverview? {
        guard !running, !backfillingCovers else { return nil }
        backfillingCovers = true
        defer { backfillingCovers = false }

        let pendingUploads = state.pendingUploads ?? []
        let booksByID = ((try? library.db.allDocuments()) ?? [])
            .reduce(into: [CloudID: Document]()) { $0[CloudID.book($1)] = $1 }

        let candidates: [(id: CloudID, url: URL, documentType: String)] = state.remote.compactMap { id, entry in
            guard id.kind == .document,
                  entry.deleted != true,
                  entry.coverDigest == nil,
                  !pendingUploads.contains(id),
                  !attemptedCoverBackfills.contains(id),
                  let book = booksByID[id] else {
                return nil
            }
            return (id, library.source(book), book.documentType)
        }.sorted { $0.id < $1.id }
        guard !candidates.isEmpty else { return nil }

        let total = candidates.count
        var completed = 0
        var changedCount = 0
        let batchSize = 25

        if let deltaTransport = transport as? any DeltaCloudTransport {
            var revs = state.remoteRevs ?? [:]
            var batchStart = 0
            while batchStart < candidates.count {
                if Task.isCancelled || running { break }
                let batchEnd = min(batchStart + batchSize, candidates.count)
                let batch = Array(candidates[batchStart..<batchEnd])
                batchStart = batchEnd

                let generated = await generateCovers(for: batch)
                let currentRemote = state.remote
                var batchChanged = 0

                enum UploadOutcome: Sendable {
                    case skippedMissingCover(CloudID)
                    case updated(CloudID, CloudEntry, String)
                    case alreadyCovered(CloudID, CloudEntry, String)
                    case deleted(CloudID)
                    case failed(CloudID)
                }

                await withTaskGroup(of: UploadOutcome.self) { group in
                    let maxWorkers = 6
                    var nextIndex = 0
                    func submitNext() {
                        guard nextIndex < batch.count, !Task.isCancelled else { return }
                        let item = batch[nextIndex]
                        nextIndex += 1
                        let knownGen = currentRemote[item.id]?.generation ?? 0
                        let cover = generated[item.id]
                        group.addTask(priority: .utility) {
                            guard let (jpeg, digest) = cover else {
                                return .skippedMissingCover(item.id)
                            }
                            let key = "mg1-" + digest
                            CloudCoverStore.save(jpeg, key: digest)
                            do {
                                let exists = (try? await deltaTransport.assetExists(digest)) ?? false
                                if !exists {
                                    try await deltaTransport.put(jpeg, at: key)
                                }
                                guard let latest = try await deltaTransport.getDoc(item.id),
                                      latest.entry.deleted != true else {
                                    return .deleted(item.id)
                                }
                                if latest.entry.coverDigest != nil {
                                    return .alreadyCovered(item.id, latest.entry, latest.rev)
                                }
                                var updated = latest.entry
                                updated.coverDigest = digest
                                updated.generation = max(latest.entry.generation, knownGen) + 1
                                let newRev = try await deltaTransport.putDoc(
                                    item.id,
                                    entry: updated,
                                    automergeBytes: latest.automergeBytes,
                                    rev: latest.rev
                                )
                                return .updated(item.id, updated, newRev)
                            } catch {
                                Swift.print("[CloudCover] Backfill skipped \(item.id.id): \(error.localizedDescription)")
                                return .failed(item.id)
                            }
                        }
                    }

                    for _ in 0..<min(maxWorkers, batch.count) { submitNext() }
                    for await outcome in group {
                        completed += 1
                        onProgress?(completed, total)
                        switch outcome {
                        case .skippedMissingCover(let id), .deleted(let id):
                            attemptedCoverBackfills.insert(id)
                        case .updated(let id, let entry, let rev), .alreadyCovered(let id, let entry, let rev):
                            state.remote[id] = entry
                            revs[id] = rev
                            attemptedCoverBackfills.insert(id)
                            batchChanged += 1
                        case .failed:
                            // Do NOT poison attemptedCoverBackfills on transient errors or conflicts.
                            break
                        }
                        submitNext()
                    }
                }
                if batchChanged > 0 {
                    changedCount += batchChanged
                    state.remoteRevs = revs
                    try? save()
                }
            }
        } else {
            let names = (try? await transport.list()) ?? []
            var own = ((try? await transport.get(state.header))
                .flatMap { try? JSONDecoder().decode([CloudEntry].self, from: $0) } ?? [])
                .reduce(into: [CloudID: CloudEntry]()) { $0[$1.id] = $1 }
            var catalogDirty = false
            var batchStart = 0
            while batchStart < candidates.count {
                if Task.isCancelled || running { break }
                let batchEnd = min(batchStart + batchSize, candidates.count)
                let batch = Array(candidates[batchStart..<batchEnd])
                batchStart = batchEnd

                let generated = await generateCovers(for: batch)
                for item in batch {
                    if Task.isCancelled || running { break }
                    completed += 1
                    onProgress?(completed, total)
                    guard let entryData = generated[item.id] else {
                        attemptedCoverBackfills.insert(item.id)
                        continue
                    }
                    let (jpeg, digest) = entryData
                    let key = "mg1-" + digest
                    CloudCoverStore.save(jpeg, key: digest)
                    do {
                        if !names.contains(key) {
                            try await transport.put(jpeg, at: key)
                        }
                        if var existing = own[item.id], existing.deleted != true, existing.coverDigest == nil {
                            existing.coverDigest = digest
                            existing.generation = max(existing.generation, state.remote[item.id]?.generation ?? 0) + 1
                            own[item.id] = existing
                            state.remote[item.id] = existing
                            attemptedCoverBackfills.insert(item.id)
                            catalogDirty = true
                            changedCount += 1
                        }
                    } catch {
                        Swift.print("[CloudCover] WebDAV backfill skipped \(item.id.id): \(error.localizedDescription)")
                        continue
                    }
                }
                if catalogDirty {
                    if let data = try? CloudRecord.encode(own.values.sorted { $0.id < $1.id }) {
                        try? await verifiedPut(data, key: state.header)
                    }
                    try? save()
                    catalogDirty = false
                }
            }
        }

        if changedCount > 0 {
            Swift.print("[CloudCover] Backfilled \(changedCount) / \(total) cover thumbnails.")
        }
        guard changedCount > 0 else { return nil }
        let refreshed = try? overview()
        if let refreshed { latestOverview = refreshed }
        return refreshed
    }

    private func generateCovers(
        for batch: [(id: CloudID, url: URL, documentType: String)]
    ) async -> [CloudID: (Data, String)] {
        var generated: [CloudID: (Data, String)] = [:]
        await withTaskGroup(of: (CloudID, Data, String)?.self) { group in
            let maxWorkers = 4
            var nextIndex = 0
            func submitNext() {
                guard nextIndex < batch.count else { return }
                let item = batch[nextIndex]
                nextIndex += 1
                group.addTask(priority: .utility) {
                    let cacheKey = "local:\(item.id.id):\(item.url.path)"
                    guard let jpeg = CloudCoverStore.localCoverData(
                        for: item.url,
                        documentType: item.documentType,
                        cacheKey: cacheKey
                    ) else {
                        return nil
                    }
                    return (item.id, jpeg, jpeg.cloudDigest)
                }
            }
            for _ in 0..<min(maxWorkers, batch.count) { submitNext() }
            for await result in group {
                if let result { generated[result.0] = (result.1, result.2) }
                submitNext()
            }
        }
        return generated
    }

    func fetchCover(digest: String) async throws -> Data {
        guard digest.count == 64, digest.allSatisfy(\.isHexDigit) else {
            throw CloudError.invalid("Invalid cloud cover checksum.")
        }
        if let cached = CloudCoverStore.load(key: digest) {
            return cached
        }
        let bytes = try await transport.get("mg1-" + digest)
        guard bytes.cloudDigest == digest else {
            throw CloudError.invalid("Cloud cover checksum mismatch.")
        }
        CloudCoverStore.save(bytes, key: digest)
        return bytes
    }

    private func publishCoverIfNeeded(for id: CloudID, existingDigest: String?, known: Set<String>?) async -> String? {
        if let existingDigest, !existingDigest.isEmpty { return existingDigest }
        guard id.kind == .document, let source = localDocumentSource(for: id) else { return nil }
        let cacheKey = "local:\(id.id):\(source.url.path)"
        guard let jpeg = CloudCoverStore.localCoverData(
            for: source.url,
            documentType: source.documentType,
            cacheKey: cacheKey
        ) else { return nil }
        let digest = jpeg.cloudDigest
        let key = "mg1-" + digest
        CloudCoverStore.save(jpeg, key: digest)
        if let known, known.contains(key) {
            return digest
        }
        do {
            try await transport.put(jpeg, at: key)
            return digest
        } catch {
            // Never let an optional cover upload failure abort document sync.
            return nil
        }
    }

    private func fetch(_ digest: String) async throws -> Data {
        guard digest.count == 64, digest.allSatisfy(\.isHexDigit) else { throw CloudError.invalid("Invalid cloud checksum.") }
        let bytes = try await transport.get("mg1-" + digest)
        guard bytes.cloudDigest == digest else { throw CloudError.invalid("Cloud checksum mismatch. Local files were kept.") }
        return bytes
    }

    private func publish(_ source: CloudAssetSource, digest: String, known: Set<String>,
                         verifyExisting: Bool = false) async throws {
        let key = "mg1-" + digest
        if !known.contains(key) {
            try Task.checkCancellation()
            switch source {
            case .file(let url): try await transport.putFile(url, at: key)
            case .data(let data):
                guard data.cloudDigest == digest else { throw CloudError.changed }
                return try await verifiedPut(data, key: key)
            }
        } else if !verifyExisting { return }
        guard try await transport.verifyDigest(digest, at: key) else {
            throw CloudError.invalid("Upload verification failed. Local files were kept.")
        }
    }

    private func download(_ digest: String, to directory: URL) async throws -> CloudAssetSource {
        guard digest.count == 64, digest.allSatisfy(\.isHexDigit) else { throw CloudError.invalid("Invalid cloud checksum.") }
        let file = directory.appendingPathComponent(digest)
        if !FileManager.default.fileExists(atPath: file.path) {
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            try await transport.downloadFile(at: "mg1-" + digest, to: file)
            guard try CloudAssetSource.file(file).digest() == digest else {
                throw CloudError.invalid("Cloud checksum mismatch. Local files were kept.")
            }
        }
        return .file(file)
    }

    private func catalogs() async throws -> (Set<String>, [CloudID: [CloudEntry]], [CloudID: CloudEntry], [CloudID: Int]) {
        let names = try await transport.list()
        var allPeers: [CloudID: [CloudEntry]] = [:]
        var own: [CloudID: CloudEntry] = [:]
        for name in names.sorted() where name.hasPrefix("mg1-") && name.hasSuffix(".json")
            && UUID(uuidString: String(name.dropFirst(4).dropLast(5))) != nil {
            let entries = try JSONDecoder().decode([CloudEntry].self, from: await transport.get(name))
            for entry in entries {
                allPeers[entry.id, default: []].append(entry)
                if name == state.header { own[entry.id] = entry }
            }
        }
        var peers: [CloudID: [CloudEntry]] = [:]
        var tombstones: [CloudID: Int] = [:]
        for (id, entries) in allPeers {
            if let latest = CloudEntry.latest(entries), latest.deleted == true {
                tombstones[id] = latest.generation
            } else {
                peers[id] = entries.filter { $0.deleted != true }
            }
        }
        return (names, peers, own, tombstones)
    }

    // Each installation writes its own catalog. Immutable content is published
    // first. Losing a connection mid-upload leaves the previous catalog usable.
    // Pass `roots` to sync only a newly selected item and its direct subgraph
    // immediately without re-checking every other verified item in the library.
    func sync(verify: Bool = false, roots: Set<CloudID>? = nil,
              progress: (@Sendable (CloudSyncProgress) -> Void)? = nil) async throws -> CloudOverview {
        if let delta = transport as? any DeltaCloudTransport {
            return try await syncDelta(delta, verify: verify, roots: roots, progress: progress)
        }
        guard !running else { throw CloudError.changedBecause("already-running") }
        running = true
        defer { running = false }
        let staging = URL.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        defer { try? FileManager.default.removeItem(at: staging) }
        var completed = 0
        var total = 0
        func report(_ phase: String, _ item: String = "") {
            progress?(CloudSyncProgress(completed: completed, total: total, currentItem: item, phase: phase))
        }
        try Task.checkCancellation()
        report("Checking catalog…")
        try save()
        let (names, peers, previous, tombstones) = try await catalogs()
        var own = previous
        var remote = peers.compactMapValues(CloudEntry.latest)
        let local = try localCatalog(remote: remote)
        var graph = remote.merging(local) { there, here in
            var merged = here
            merged.includes = Array(Set(there.includes + here.includes)).sorted()
            merged.marginNoteBackupID = here.verifiedBackupID ?? there.verifiedBackupID
            return merged
        }
        let targetRoots = roots ?? state.selected
        if let explicit = roots {
            let explicitTree = CloudOverview.expand(explicit, in: graph, skipping: [])
            state.excluded.subtract(explicitTree)
        }
        let expanded = CloudOverview.expand(targetRoots, in: graph, skipping: state.excluded)
        total = expanded.count
        let source = expanded.count > 8 ? try library.indexedForCapture() : library
        var plans: [Plan] = []
        var processed = Set<CloudID>()
        var tombstonedLocally = Set<CloudID>()
        // Respect remote cloud deletions unless the user explicitly chose to re-sync this root.
        let tracked = expanded.union(state.selected).union(state.verified).union(state.downloaded)
        for id in tracked where tombstones[id] != nil && roots?.contains(id) != true {
            tombstonedLocally.insert(id)
        }
        let deletedLocally: Set<CloudID>
        if !tombstonedLocally.isEmpty {
            deletedLocally = try applyRemoteTombstones(tombstonedLocally, local: local)
            for id in tombstonedLocally { own.removeValue(forKey: id) }
            for key in remote.keys {
                remote[key]?.includes.removeAll { tombstonedLocally.contains($0) }
            }
            for key in graph.keys {
                graph[key]?.includes.removeAll { tombstonedLocally.contains($0) }
            }
        } else {
            deletedLocally = []
        }
        var prechecked: [CloudID: PrecheckedItem] = [:]
        if expanded.count > 8 {
            let parallelIDs = expanded.filter { $0 != .zettelVault && !state.excluded.contains($0) && !tombstonedLocally.contains($0) }.sorted()
            let progressCounter = LockedCounter()
            let totalCount = total
            let batchResults = try await precheckItems(
                parallelIDs, source: source, local: local, remote: remote, peers: peers,
                graph: graph, verify: verify
            ) { title in
                let done = progressCounter.increment()
                progress?(CloudSyncProgress(completed: done, total: totalCount, currentItem: title, phase: "Checking…"))
            }
            for (id, item) in batchResults {
                if let b = item.base { baseCache[id] = b }
                prechecked[id] = item
            }
        }
        // Put unverified roots at the end so popLast() syncs newly added or dirty items first.
        var pending = targetRoots.sorted { a, b in
            let av = state.verified.contains(a)
            let bv = state.verified.contains(b)
            if av != bv { return av && !bv }
            return a < b
        }
        while let id = pending.popLast() {
            try Task.checkCancellation()
            guard !state.excluded.contains(id), !tombstonedLocally.contains(id), processed.insert(id).inserted else { continue }
            total = max(total, processed.count)
            let title = graph[id]?.title ?? ""
            if let fast = prechecked[id], fast.clean, let item = graph[id] {
                if item.verifiedBackupID != nil, remote[id]?.verifiedBackupID == nil {
                    Self.backfill(item, own: &own, remote: &remote)
                }
                pending += item.includes
                completed += 1
                continue
            }
            report("Checking…", title)
            let base: MergeBase?
            let snapshot: CloudSnapshot?
            if let fast = prechecked[id] {
                base = fast.base
                snapshot = fast.snapshot
            } else {
                base = try self.base(id)
                snapshot = try source.capture(id, catalog: local, cached: verify ? [:] : base?.stamps ?? [:])
            }
            var projection = snapshot?.record
            if snapshot == nil, state.references[id] != nil,
               !(library.isBibliographyFile(id) && remote[id]?.digest.isEmpty == false) {
                throw CloudError.invalid("A selected bibliography entry is unavailable. Reopen its file or stop syncing the entry.")
            }
            let missing = snapshot?.missingNotebookImages ?? []
            if let base {
                try projection?.retainLinkedImages(from: base.baseline, id: id, missing: missing)
            }
                    // Evicting or excluding a child locally must not remove its link from the cloud folder.
            if let base, snapshot != nil {
                for child in try base.baseline.values("include", as: CloudID.self)
                    where local[child] == nil && remote[child] != nil {
                    try projection?.set(child, "include." + child.id)
                }
                if id.kind == .bibliography {
                    let existingTopics = Set(local.keys.compactMap { $0.kind == .notebook ? $0.uuid : nil })
                    try Self.preserveDeferredStudyLinks(in: &projection, from: base.baseline, existingTopics: existingTopics)
                }
            }
            guard let item = graph[id] else { throw CloudError.invalid("A selected item is missing. Stop syncing it or restore it first.") }
            let versions = Set((peers[id] ?? []).map(\.digest))
            guard snapshot != nil || !versions.isEmpty else {
                throw CloudError.invalid("A shared item has no published version. Sync its source device first.")
            }
            let known = base?.seen ?? []
            let dirty = projection != nil && projection != base?.baseline
            let backupID = item.verifiedBackupID
            // A catalog-only upgrade can arrive without a new object digest.
            let needsDesignation = backupID != nil && local[id]?.verifiedBackupID != backupID
            if let base, !base.pending, !dirty, let snapshot, !verify, !versions.isEmpty,
               !needsDesignation, missing.isEmpty, (id != .zettelVault || snapshot.record == projection),
               versions.isSubset(of: known) {
                if backupID != nil, remote[id]?.verifiedBackupID == nil {
                    Self.backfill(item, own: &own, remote: &remote)
                }
                if base.stamps != snapshot.stamps {
                    var refreshed = base
                    refreshed.stamps = snapshot.stamps
                    try save(refreshed, id: id)
                }
                pending += item.includes
                completed += 1
                continue
            }
            var changes: [Data] = []
            for digest in versions.sorted() where verify || !known.contains(digest) {
                report("Downloading…", title)
                let bytes = try await fetch(digest)
                if !known.contains(digest) { changes.append(bytes) }
            }
            let merged = try CloudMerge(base: base?.bytes, baseline: base?.baseline,
                                        local: projection, peers: changes, notebook: item)
            try merged.record.requireNotebookImages(missing, title: title)
            // Persist the alternatives before publishing or installing a
            // winner, including when the next DAV acknowledgement is lost.
            for (key, alternatives) in merged.alternatives.sorted(by: { $0.key < $1.key }) {
                let field = key.split(separator: ".").last.map(String.init) ?? "text"
                let prefix = String(key.dropLast(field.count))
                let name = (try? merged.record.read(prefix + "title", as: String.self)) ?? title
                let label = ["notesText": "Comment", "highlightText": "Highlight"][field] ?? field.capitalized
                let copy = SyncConflict(source: .cloud(id, key), title: (name.isEmpty ? title : name) + " · " + label,
                    mine: alternatives.mine, other: alternatives.other, expected: try merged.record.read(key))
                if state.conflicts?.contains(where: { $0.id == copy.id }) != true {
                    state.conflicts = (state.conflicts ?? []) + [copy]
                    try save()
                }
            }
            let priorAssets = Set(try base?.baseline.values("asset", as: CloudAsset.self).map(\.digest) ?? [])
            var assets: [String: CloudAssetSource] = [:]
            for asset in try merged.record.values("asset", as: CloudAsset.self) {
                if let data = snapshot?.files[asset.digest] {
                    let verifyExisting = verify || !priorAssets.contains(asset.digest)
                    if !names.contains("mg1-" + asset.digest) { report("Uploading…", title) }
                    else if verifyExisting { report("Verifying…", title) }
                    try await publish(data, digest: asset.digest, known: names, verifyExisting: verifyExisting)
                    assets[asset.digest] = data
                } else {
                    report("Downloading…", title)
                    assets[asset.digest] = try await download(asset.digest, to: staging)
                }
            }
            var entry = item
            entry.includes = try merged.record.values("include", as: CloudID.self).sorted()
            pending += entry.includes
            graph[id] = entry
            if id.kind == .document {
                entry.title = try merged.record.value("book", as: Document.self).title
            } else if id.kind == .notebook {
                let topic = try merged.record.value("topic", as: Topic.self)
                guard topic.id == id.uuid else { throw CloudError.changed }
                entry.title = topic.isBackup ? topic.displayTitle : topic.title
                entry.marginNoteBackupID = topic.isBackup ? topic.marginNoteBackupID : nil
            } else if id.kind == .deck {
                entry.title = try merged.record.value("deck", as: CardDeck.self).title
            } else if id.kind == .folder {
                entry.title = try merged.record.value("folder", as: DocumentFolder.self).name
            }
            let needsWrite = merged.upload || base?.pending == true || versions.isEmpty
            var next = MergeBase(bytes: merged.bytes, baseline: projection ?? merged.record,
                                 seen: versions, pending: needsWrite, stamps: snapshot?.stamps)
            if needsWrite {
                if id.kind == .document {
                    let existingCover = entry.coverDigest ?? remote[id]?.coverDigest
                    entry.coverDigest = await publishCoverIfNeeded(for: id, existingDigest: existingCover, known: names)
                }
                entry.digest = merged.bytes.cloudDigest
                entry.generation = max(remote[id]?.generation ?? 0, tombstones[id] ?? 0) + 1
                entry.uploadedAt = Date().timeIntervalSince1970
                entry.deleted = nil
                next.seen.insert(entry.digest)
                // Keep the precise Automerge operations across a lost acknowledgement.
                try Task.checkCancellation()
                try save(next, id: id)
                report("Uploading…", title)
                try await publish(.data(merged.bytes), digest: entry.digest, known: names, verifyExisting: true)
                own[id] = entry
                remote[id] = entry
            } else if entry.verifiedBackupID != nil, remote[id]?.verifiedBackupID == nil {
                Self.backfill(entry, own: &own, remote: &remote)
            }
            plans.append(Plan(id: id, local: snapshot?.record, base: next, merged: merged.record,
                              assets: snapshot?.record == merged.record ? [:] : assets))
            completed += 1
        }
        total = completed
        if previous != own {
            report("Publishing catalog…")
            let data = try CloudRecord.encode(own.values.sorted { $0.id < $1.id })
            try await verifiedPut(data, key: state.header)
        }
        try Task.checkCancellation()
        report("Applying changes…")
        let existingTopicsBeforeApply = plans.contains(where: { $0.id.kind == .bibliography })
            ? Set(local.keys.compactMap { $0.kind == .notebook ? $0.uuid : nil })
            : Set<UUID>()
        let updates = try plans.filter { try Self.hasApplicableUpdate($0, existingTopics: existingTopicsBeforeApply) }
        var observed: [CloudID: CloudRecord] = [:]
        var installed: [CloudID: [String: CloudFileStamp]] = [:]
        if !updates.isEmpty {
            try library.db.transaction(immediate: true) {
                try Task.checkCancellation()
                let now = try library.catalog(includeEmptyVault: local[.zettelVault] != nil)
                for plan in updates {
                    guard try library.capture(plan.id, catalog: now, inTransaction: true)?.record == plan.local else { throw CloudError.changed }
                }
                // Folders precede books, and cards precede deck membership.
                let folders = Set(now.keys.filter { $0.kind == .folder }.map(\.uuid))
                    .union(updates.filter { $0.id.kind == .folder }.map(\.id.uuid))
                for kind in CloudKind.allCases {
                    for plan in updates where plan.id.kind == kind {
                        try Task.checkCancellation()
                        if plan.topicOnly {
                            try library.applyTopic(plan.id, plan.merged)
                        } else {
                            try library.apply(plan.id, record: plan.merged, assets: plan.assets, folders: folders)
                            if plan.id.kind == .bibliography,
                               (try? plan.merged.read("mode") as String) == "file",
                               let filename: String = try? plan.merged.read("filename") {
                                let safeName = (filename as NSString).lastPathComponent
                                let targetURL = library.resolvedBibliographyTarget(plan.id, filename: safeName)
                                recordReferenceLocation(plan.id, url: targetURL)
                            }
                        }
                    }
                }
                // The vault can arrive before the notebook that owns an Org ID.
                if updates.contains(where: { $0.id.kind == .notebook && !$0.topicOnly || $0.id == .zettelVault }) {
                    try library.db.reconcileZettelLinkTargets()
                }
                if updates.contains(where: { $0.id.kind == .notebook && !$0.topicOnly }) {
                    let topicsNow = try library.db.allTopicIDs()
                    try reconcileDeferredStudyLinks(in: library, existingTopics: topicsNow, plans: plans)
                }
                // Reattach previously downloaded books when their cloud folder
                // arrives later. A local move to a different folder wins here.
                let newFolders = updates.filter { $0.id.kind == .folder && $0.local == nil }
                if !newFolders.isEmpty {
                    var destinations = [CloudID: UUID]()
                    for plan in newFolders {
                        for child in try plan.merged.values("include", as: CloudID.self)
                            where state.downloaded.contains(child) && destinations[child] == nil {
                            destinations[child] = plan.id.uuid
                        }
                    }
                    for book in try library.db.allDocuments() where book.folderId == nil {
                        if let folder = destinations[.book(book)] {
                            try library.db.updateDocumentFolder(documentID: book.id, folderID: folder)
                        }
                    }
                }
                // Local projections may intentionally omit a parent that is
                // cloud-only. Do not interpret that as a move on the next pass.
                let catalog = try library.catalog(includeEmptyVault: processed.contains(.zettelVault))
                let topicsAfterApply = updates.contains(where: { $0.id.kind == .bibliography })
                    ? try library.db.allTopicIDs()
                    : Set<UUID>()
                for plan in updates {
                    guard let saved = try library.capture(plan.id, catalog: catalog, inTransaction: true) else { throw CloudError.changed }
                    if plan.id.kind == .bibliography {
                        var record = saved.record
                        try Self.preserveDeferredStudyLinks(in: &record, from: plan.merged, existingTopics: topicsAfterApply)
                        observed[plan.id] = record
                    } else {
                        observed[plan.id] = saved.record
                    }
                    installed[plan.id] = saved.stamps
                }
            }
        }
        var final = updates.isEmpty ? local : try library.catalog(includeEmptyVault: processed.contains(.zettelVault))
        for plan in plans {
            var next = plan.base
            if plan.local == nil { state.downloaded.insert(plan.id) }
            next.baseline = observed[plan.id] ?? plan.merged
            next.stamps = installed[plan.id] ?? next.stamps
            next.pending = false
            try save(next, id: plan.id)
        }
        state.remote = remote
        if roots == nil {
            state.verified = processed.intersection(final.keys)
        } else {
            state.verified = state.verified.subtracting(processed).union(processed.intersection(final.keys))
        }
        try save()
        recordReferenceStamps()
        if !updates.isEmpty {
            for id in final.keys where id.kind == .folder || id.kind == .document || id.kind == .deck {
                final[id]?.includes.removeAll { state.excluded.contains($0) && state.remote[$0] == nil }
            }
        }
        var result = try overview(local: final)
        result.changed = !updates.isEmpty || !deletedLocally.isEmpty
        result.refreshedZettel = updates.contains { $0.id == .zettelVault }
        result.refreshedNotebooks = Set(updates.compactMap {
            $0.id.kind == .notebook && !$0.topicOnly ? $0.id.uuid : nil
        }).union(deletedLocally.compactMap { $0.kind == .notebook ? $0.uuid : nil })
        result.refreshedBibliographies = updates.compactMap { plan in
            guard plan.id.kind == .bibliography,
                  (try? plan.merged.read("mode") as String) == "file",
                  let filename: String = try? plan.merged.read("filename") else { return nil }
            let safeName = (filename as NSString).lastPathComponent
            return library.resolvedBibliographyTarget(plan.id, filename: safeName)
        }
        return result
    }

    // Upgrade a verified, subscribed notebook from a pre-marker catalog.
    // Keep the published digest, generation and relationships untouched.
    private static func backfill(_ item: CloudEntry, own: inout [CloudID: CloudEntry],
                                 remote: inout [CloudID: CloudEntry]) {
        let id = item.id
        guard let key = item.verifiedBackupID, var published = remote[id] else { return }
        published.marginNoteBackupID = key
        remote[id] = published
        var writer = own[id] ?? published
        writer.marginNoteBackupID = key
        own[id] = writer
    }

    private static func preserveDeferredStudyLinks(
        in record: inout CloudRecord?,
        from source: CloudRecord,
        existingTopics: Set<UUID>
    ) throws {
        guard var current = record else { return }
        try preserveDeferredStudyLinks(in: &current, from: source, existingTopics: existingTopics)
        record = current
    }

    private static func preserveDeferredStudyLinks(
        in record: inout CloudRecord,
        from source: CloudRecord,
        existingTopics: Set<UUID>
    ) throws {
        for link in try source.values("refLink", as: CloudLibrary.StudyLink.self)
            where !existingTopics.contains(link.topicID) {
            try record.set(link, CloudLibrary.studyLinkKey(link.citationKey))
        }
    }

    private static func hasApplicableUpdate(_ plan: Plan, existingTopics: Set<UUID>) throws -> Bool {
        guard let local = plan.local else { return true }
        guard plan.id.kind == .bibliography else { return local != plan.merged }
        var filteredMerged = plan.merged
        var filteredLocal = local
        for key in filteredMerged.fields.keys where key.hasPrefix("refLink.") {
            if let link: CloudLibrary.StudyLink = try? filteredMerged.read(key),
               !existingTopics.contains(link.topicID) {
                filteredMerged.fields.removeValue(forKey: key)
            }
        }
        for key in filteredLocal.fields.keys where key.hasPrefix("refLink.") {
            if let link: CloudLibrary.StudyLink = try? filteredLocal.read(key),
               !existingTopics.contains(link.topicID) {
                filteredLocal.fields.removeValue(forKey: key)
            }
        }
        return filteredLocal != filteredMerged
    }

    private func reconcileDeferredStudyLinks(
        in library: CloudLibrary,
        existingTopics: Set<UUID>,
        plans: [Plan] = []
    ) throws {
        let planned = Dictionary(uniqueKeysWithValues: plans.filter { $0.id.kind == .bibliography }.map { ($0.id, $0.merged) })
        for (id, url) in state.references where library.isBibliographyFile(id, url: url) {
            guard let source = try planned[id] ?? base(id)?.baseline else { continue }
            let existingKeys = Set(try library.db.referenceStudyLinks(bibliography: url).map(\.citationKey))
            for link in try source.values("refLink", as: CloudLibrary.StudyLink.self)
                where existingTopics.contains(link.topicID) && !existingKeys.contains(link.citationKey) {
                try library.db.saveReferenceStudyLink(
                    .init(topicID: link.topicID, bookMD5: link.bookMD5),
                    bibliography: url,
                    key: link.citationKey,
                    pinned: link.pinned
                )
            }
        }
    }

    // MARK: - Delta Sync (Apache CouchDB 3 + Garage S3 + Local cloud_dirty Outbox)

    private func recordConflicts(from merged: CloudMerge, id: CloudID, title: String) throws {
        for (key, alternatives) in merged.alternatives.sorted(by: { $0.key < $1.key }) {
            let field = key.split(separator: ".").last.map(String.init) ?? "text"
            let prefix = String(key.dropLast(field.count))
            let name = (try? merged.record.read(prefix + "title", as: String.self)) ?? title
            let label = ["notesText": "Comment", "highlightText": "Highlight"][field] ?? field.capitalized
            let copy = SyncConflict(
                source: .cloud(id, key),
                title: (name.isEmpty ? title : name) + " · " + label,
                mine: alternatives.mine,
                other: alternatives.other,
                expected: try merged.record.read(key)
            )
            if state.conflicts?.contains(where: { $0.id == copy.id }) != true {
                state.conflicts = (state.conflicts ?? []) + [copy]
                try save()
            }
        }
    }

    private func updatedEntry(from record: CloudRecord, base item: CloudEntry, id: CloudID) throws -> CloudEntry {
        var entry = item
        entry.includes = try record.values("include", as: CloudID.self).sorted()
        if id.kind == .document {
            entry.title = try record.value("book", as: Document.self).title
        } else if id.kind == .notebook {
            let topic = try record.value("topic", as: Topic.self)
            guard topic.id == id.uuid else { throw CloudError.changed }
            entry.title = topic.isBackup ? topic.displayTitle : topic.title
            entry.marginNoteBackupID = topic.isBackup ? topic.marginNoteBackupID : nil
        } else if id.kind == .deck {
            entry.title = try record.value("deck", as: CardDeck.self).title
        } else if id.kind == .folder {
            entry.title = try record.value("folder", as: DocumentFolder.self).name
        }
        return entry
    }

    private func publishDeltaAsset(
        _ source: CloudAssetSource,
        digest: String,
        deltaTransport: any DeltaCloudTransport,
        uploadedAssets: inout Set<String>,
        verifyExisting: Bool,
        onUpload: () -> Void,
        onVerify: () -> Void
    ) async throws {
        let key = "mg1-" + digest
        if !uploadedAssets.contains(digest) {
            let exists = try await deltaTransport.assetExists(digest)
            if !exists {
                onUpload()
                try Task.checkCancellation()
                switch source {
                case .file(let url):
                    try await deltaTransport.putFile(url, at: key)
                case .data(let data):
                    guard data.cloudDigest == digest else { throw CloudError.changed }
                    try await deltaTransport.put(data, at: key)
                }
                if verifyExisting {
                    guard try await deltaTransport.verifyDigest(digest, at: key) else {
                        throw CloudError.invalid("Upload verification failed. Local files were kept.")
                    }
                }
            } else if verifyExisting {
                onVerify()
                guard try await deltaTransport.verifyDigest(digest, at: key) else {
                    throw CloudError.invalid("Upload verification failed. Local files were kept.")
                }
            }
            uploadedAssets.insert(digest)
        } else if verifyExisting {
            onVerify()
            guard try await deltaTransport.verifyDigest(digest, at: key) else {
                throw CloudError.invalid("Upload verification failed. Local files were kept.")
            }
        }
    }

    private func syncDelta(
        _ deltaTransport: any DeltaCloudTransport,
        verify: Bool = false,
        roots: Set<CloudID>? = nil,
        progress: (@Sendable (CloudSyncProgress) -> Void)? = nil
    ) async throws -> CloudOverview {
        guard !running else { throw CloudError.changedBecause("already-running") }
        running = true
        defer { running = false }
        let staging = URL.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        defer { try? FileManager.default.removeItem(at: staging) }
        var completed = 0
        var total = 0
        func report(_ phase: String, _ item: String = "") {
            progress?(CloudSyncProgress(completed: completed, total: total, currentItem: item, phase: phase))
        }
        try Task.checkCancellation()
        report("Checking changes…")

        let delta = try await deltaTransport.fetchChanges(since: state.lastSeq)
        let dirty = try library.db.dirtyCloudIDs(since: state.dirtyCursor)
        let pendingUploadSet = state.pendingUploads ?? []
        let hasUnverifiedSelected = state.selected.contains { !state.excluded.contains($0) && !state.verified.contains($0) }

        // Zero-scan steady-state exit: when no remote deltas, local dirty rows,
        // pending uploads, or bibliography file changes occurred, skip save(),
        // localCatalog(), and full overview reconstruction so periodic background
        // checks never contend for the SQLite lock (especially on SMB/NAS libraries).
        if !verify, roots == nil, !delta.isFullSnapshot, delta.docs.isEmpty,
           !dirty.fullScan, dirty.ids.isEmpty, pendingUploadSet.isEmpty,
           state.dirtyCursor != nil, !hasUnverifiedSelected,
           !bibliographyChangedOnDisk(),
           var cached = latestOverview {
            let seqChanged = state.lastSeq != delta.lastSeq
            let cursorChanged = state.dirtyCursor != dirty.latestSeq
            if seqChanged || cursorChanged {
                state.lastSeq = delta.lastSeq
                state.dirtyCursor = dirty.latestSeq
                if dirty.latestSeq > 0 {
                    try? library.db.pruneCloudDirty(through: dirty.latestSeq)
                }
                try save()
            }
            cached.changed = false
            cached.refreshedZettel = false
            cached.refreshedNotebooks = []
            return cached
        }

        try save()
        var remote = delta.isFullSnapshot ? [:] : state.remote
        var revs = delta.isFullSnapshot ? [:] : (state.remoteRevs ?? [:])
        var tombstones: [CloudID: Int] = [:]
        var remoteChangedIDs = Set<CloudID>()
        for (id, doc) in delta.docs {
            revs[id] = doc.rev
            remoteChangedIDs.insert(id)
            if doc.entry.deleted == true {
                remote.removeValue(forKey: id)
                tombstones[id] = doc.entry.generation
            } else {
                remote[id] = doc.entry
            }
        }

        var local = try localCatalog(remote: remote)
        var graph = remote.merging(local) { there, here in
            var merged = here
            merged.includes = Array(Set(there.includes + here.includes)).sorted()
            merged.marginNoteBackupID = here.verifiedBackupID ?? there.verifiedBackupID
            return merged
        }

        let targetRoots = roots ?? state.selected
        if let explicit = roots {
            let explicitTree = CloudOverview.expand(explicit, in: graph, skipping: [])
            state.excluded.subtract(explicitTree)
        }
        let expanded = CloudOverview.expand(targetRoots, in: graph, skipping: state.excluded)

        var tombstonedLocally = Set<CloudID>()
        let tracked = expanded.union(state.selected).union(state.verified).union(state.downloaded)
        for id in tracked where tombstones[id] != nil && roots?.contains(id) != true {
            tombstonedLocally.insert(id)
        }
        var deletedLocally = Set<CloudID>()
        if !tombstonedLocally.isEmpty {
            deletedLocally = try applyRemoteTombstones(tombstonedLocally, local: local)
            for key in remote.keys {
                remote[key]?.includes.removeAll { tombstonedLocally.contains($0) }
            }
            if !deletedLocally.isEmpty {
                local = try localCatalog(remote: remote)
            } else {
                for key in local.keys where key.kind == .folder || key.kind == .document || key.kind == .deck {
                    local[key]?.includes.removeAll { tombstonedLocally.contains($0) && remote[$0] == nil }
                }
            }
            graph = remote.merging(local) { there, here in
                var merged = here
                merged.includes = Array(Set(there.includes + here.includes)).sorted()
                merged.marginNoteBackupID = here.verifiedBackupID ?? there.verifiedBackupID
                merged.coverDigest = here.coverDigest ?? there.coverDigest
                return merged
            }
        }

        let bibDirty = bibliographyChangedOnDisk()
        let workSet: Set<CloudID>
        if roots != nil {
            workSet = expanded.subtracting(tombstonedLocally)
        } else if verify || state.dirtyCursor == nil || dirty.fullScan || delta.isFullSnapshot {
            workSet = expanded.subtracting(tombstonedLocally)
        } else {
            workSet = expanded.filter { id in
                guard !tombstonedLocally.contains(id) else { return false }
                return dirty.ids.contains(id)
                    || remoteChangedIDs.contains(id)
                    || !state.verified.contains(id)
                    || pendingUploadSet.contains(id)
                    || (bibDirty && id.kind == .bibliography)
            }
        }

        // Fast steady-state exit: zero local dirty rows and zero remote delta changes.
        if workSet.isEmpty {
            let stateChanged = state.remote != remote
                || state.remoteRevs != revs
                || state.lastSeq != delta.lastSeq
                || (roots == nil && state.dirtyCursor != dirty.latestSeq)
            state.remote = remote
            state.remoteRevs = revs
            state.lastSeq = delta.lastSeq
            if roots == nil {
                state.dirtyCursor = dirty.latestSeq
                state.verified = state.verified.intersection(expanded).intersection(local.keys)
                try? library.db.pruneCloudDirty(through: dirty.latestSeq)
            }
            if stateChanged { try save() }
            recordReferenceStamps()
            var result = CloudOverview(local: local, remote: state.remote, selected: state.selected,
                                       verified: state.verified, downloaded: state.downloaded)
            result.conflicts = try (state.conflicts ?? []).map(comparison)
            result.active = CloudOverview.expand(state.selected, in: result.all, skipping: state.excluded)
            result.changed = !deletedLocally.isEmpty
            result.refreshedNotebooks = Set(deletedLocally.compactMap { $0.kind == .notebook ? $0.uuid : nil })
            latestOverview = result
            return result
        }

        total = workSet.count
        let source = workSet.count > 8 ? try library.indexedForCapture() : library
        var plans: [Plan] = []
        var processed = Set<CloudID>()
        var uploadedAssets = Set<String>()
        var writtenDigests: [CloudID: String] = [:]

        var pending = workSet.sorted { a, b in
            let av = state.verified.contains(a)
            let bv = state.verified.contains(b)
            if av != bv { return av && !bv }
            return a < b
        }

        while let id = pending.popLast() {
            try Task.checkCancellation()
            guard !state.excluded.contains(id), !tombstonedLocally.contains(id), processed.insert(id).inserted else { continue }
            total = max(total, processed.count)
            let title = graph[id]?.title ?? ""
            report("Checking…", title)

            let base = try self.base(id)
            let snapshot = try source.capture(id, catalog: local, cached: verify ? [:] : base?.stamps ?? [:])
            var projection = snapshot?.record
            if snapshot == nil, state.references[id] != nil,
               !(library.isBibliographyFile(id) && remote[id]?.digest.isEmpty == false) {
                throw CloudError.invalid("A selected bibliography entry is unavailable. Reopen its file or stop syncing the entry.")
            }
            let missing = snapshot?.missingNotebookImages ?? []
            if let base {
                try projection?.retainLinkedImages(from: base.baseline, id: id, missing: missing)
            }
            if let base, snapshot != nil {
                for child in try base.baseline.values("include", as: CloudID.self)
                    where local[child] == nil && remote[child] != nil {
                    try projection?.set(child, "include." + child.id)
                }
                if id.kind == .bibliography {
                    let existingTopics = Set(local.keys.compactMap { $0.kind == .notebook ? $0.uuid : nil })
                    try Self.preserveDeferredStudyLinks(in: &projection, from: base.baseline, existingTopics: existingTopics)
                }
            }
            guard let item = graph[id] else {
                throw CloudError.invalid("A selected item is missing. Stop syncing it or restore it first.")
            }

            let remoteEntry = remote[id]
            let known = base?.seen ?? []
            let remoteDigest = remoteEntry?.digest
            let hasRemoteVersion = remoteDigest != nil && !(remoteDigest?.isEmpty ?? true)
            guard snapshot != nil || hasRemoteVersion else {
                throw CloudError.invalid("A shared item has no published version. Sync its source device first.")
            }
            let localDirty = projection != nil && projection != base?.baseline
            let backupID = item.verifiedBackupID
            let needsDesignation = backupID != nil && local[id]?.verifiedBackupID != backupID
            let remoteAlreadySeen = hasRemoteVersion && remoteDigest.map { known.contains($0) } == true

            if let base, !base.pending, !localDirty, let snapshot, !verify,
               hasRemoteVersion, !needsDesignation, missing.isEmpty,
               (id != .zettelVault || snapshot.record == projection),
               remoteAlreadySeen {
                if base.stamps != snapshot.stamps {
                    var refreshed = base
                    refreshed.stamps = snapshot.stamps
                    try save(refreshed, id: id)
                }
                completed += 1
                continue
            }

            var remoteDoc = delta.docs[id]
            if remoteDoc == nil, hasRemoteVersion, verify || !remoteAlreadySeen || revs[id] == nil {
                report("Downloading…", title)
                remoteDoc = try await deltaTransport.getDoc(id)
                if let doc = remoteDoc {
                    revs[id] = doc.rev
                    if doc.entry.deleted == true {
                        remote.removeValue(forKey: id)
                        tombstones[id] = doc.entry.generation
                    } else {
                        remote[id] = doc.entry
                    }
                }
            }

            if remoteDoc?.entry.deleted == true && roots?.contains(id) != true {
                tombstonedLocally.insert(id)
                deletedLocally.formUnion(try applyRemoteTombstones([id], local: local))
                for key in remote.keys { remote[key]?.includes.removeAll { $0 == id } }
                for key in graph.keys { graph[key]?.includes.removeAll { $0 == id } }
                completed += 1
                continue
            }

            var peerChanges: [Data] = []
            var seen = known
            if let doc = remoteDoc, doc.entry.deleted != true, let bytes = doc.automergeBytes {
                if !seen.contains(doc.entry.digest) {
                    peerChanges.append(bytes)
                }
                seen.insert(doc.entry.digest)
            } else if let remoteDigest, !remoteDigest.isEmpty, !seen.contains(remoteDigest) {
                throw CloudError.invalid("A shared item has no published version. Sync its source device first.")
            }

            var merged = try CloudMerge(
                base: base?.bytes,
                baseline: base?.baseline,
                local: projection,
                peers: peerChanges,
                notebook: item
            )
            try merged.record.requireNotebookImages(missing, title: title)
            try recordConflicts(from: merged, id: id, title: title)

            let priorAssets = Set(try base?.baseline.values("asset", as: CloudAsset.self).map(\.digest) ?? [])
            var assets: [String: CloudAssetSource] = [:]
            for asset in try merged.record.values("asset", as: CloudAsset.self) {
                if let data = snapshot?.files[asset.digest] {
                    let verifyExisting = verify || !priorAssets.contains(asset.digest)
                    try await publishDeltaAsset(
                        data,
                        digest: asset.digest,
                        deltaTransport: deltaTransport,
                        uploadedAssets: &uploadedAssets,
                        verifyExisting: verifyExisting,
                        onUpload: { report("Uploading…", title) },
                        onVerify: { report("Verifying…", title) }
                    )
                    assets[asset.digest] = data
                } else {
                    report("Downloading…", title)
                    assets[asset.digest] = try await download(asset.digest, to: staging)
                }
            }

            var entry = try updatedEntry(from: merged.record, base: item, id: id)
            let revivingTombstone = remoteDoc?.entry.deleted == true && roots?.contains(id) == true
            let needsWrite = merged.upload || base?.pending == true || !hasRemoteVersion || revivingTombstone
            var next = MergeBase(
                bytes: merged.bytes,
                baseline: projection ?? merged.record,
                seen: seen,
                pending: needsWrite,
                stamps: snapshot?.stamps
            )

            var abortedByRemoteDelete = false
            if needsWrite {
                if id.kind == .document {
                    let existingCover = entry.coverDigest ?? remote[id]?.coverDigest
                    entry.coverDigest = await publishCoverIfNeeded(for: id, existingDigest: existingCover, known: nil)
                }
                var currentRev = revs[id] ?? remoteDoc?.rev
                var attempt = 0
                while true {
                    entry.digest = merged.bytes.cloudDigest
                    entry.generation = max(remote[id]?.generation ?? 0, tombstones[id] ?? 0, entry.generation) + 1
                    entry.uploadedAt = Date().timeIntervalSince1970
                    entry.deleted = nil
                    next.bytes = merged.bytes
                    next.seen.insert(entry.digest)
                    next.pending = true
                    state.pendingUploads = (state.pendingUploads ?? []).union([id])
                    try Task.checkCancellation()
                    try save(next, id: id)
                    try save()
                    report("Uploading…", title)
                    do {
                        let newRev = try await deltaTransport.putDoc(
                            id,
                            entry: entry,
                            automergeBytes: merged.bytes,
                            rev: currentRev
                        )
                        revs[id] = newRev
                        remote[id] = entry
                        writtenDigests[id] = entry.digest
                        break
                    } catch DeltaTransportError.conflict {
                        attempt += 1
                        guard attempt < 4, let latest = try await deltaTransport.getDoc(id) else {
                            throw CloudError.changedBecause("conflict-limit:\(id.id)")
                        }
                        currentRev = latest.rev
                        revs[id] = latest.rev
                        if latest.entry.deleted != true, let bytes = latest.automergeBytes {
                            if !next.seen.contains(latest.entry.digest) {
                                peerChanges.append(bytes)
                                next.seen.insert(latest.entry.digest)
                            }
                            remote[id] = latest.entry
                        } else {
                            tombstones[id] = latest.entry.generation
                            remote.removeValue(forKey: id)
                            if roots?.contains(id) != true {
                                tombstonedLocally.insert(id)
                                deletedLocally.formUnion(try applyRemoteTombstones([id], local: local))
                                for key in remote.keys { remote[key]?.includes.removeAll { $0 == id } }
                                for key in graph.keys { graph[key]?.includes.removeAll { $0 == id } }
                                abortedByRemoteDelete = true
                                break
                            }
                        }
                        var latestItem = entry
                        latestItem.includes = Array(Set(latest.entry.includes + entry.includes)).sorted()
                        latestItem.marginNoteBackupID = entry.verifiedBackupID ?? latest.entry.verifiedBackupID
                        merged = try CloudMerge(
                            base: base?.bytes,
                            baseline: base?.baseline,
                            local: projection,
                            peers: peerChanges,
                            notebook: latestItem
                        )
                        try merged.record.requireNotebookImages(missing, title: title)
                        try recordConflicts(from: merged, id: id, title: title)
                        for asset in try merged.record.values("asset", as: CloudAsset.self)
                            where assets[asset.digest] == nil && snapshot?.files[asset.digest] == nil {
                            report("Downloading…", title)
                            assets[asset.digest] = try await download(asset.digest, to: staging)
                        }
                        entry = try updatedEntry(from: merged.record, base: latestItem, id: id)
                    }
                }
            }

            if abortedByRemoteDelete {
                completed += 1
                continue
            }
            graph[id] = entry
            for child in entry.includes where !processed.contains(child) && !state.excluded.contains(child) && !tombstonedLocally.contains(child) {
                if !state.verified.contains(child) || remoteChangedIDs.contains(child) || dirty.ids.contains(child) || roots != nil {
                    pending.append(child)
                }
            }
            plans.append(Plan(
                id: id,
                local: snapshot?.record,
                base: next,
                merged: merged.record,
                assets: snapshot?.record == merged.record ? [:] : assets
            ))
            completed += 1
        }

        total = completed
        try Task.checkCancellation()
        report("Applying changes…")
        let existingTopicsBeforeApply = plans.contains(where: { $0.id.kind == .bibliography })
            ? Set(local.keys.compactMap { $0.kind == .notebook ? $0.uuid : nil })
            : Set<UUID>()
        let updates = try plans.filter { try Self.hasApplicableUpdate($0, existingTopics: existingTopicsBeforeApply) }
        var observed: [CloudID: CloudRecord] = [:]
        var installed: [CloudID: [String: CloudFileStamp]] = [:]
        var nextDirtyCursor: Int64 = dirty.latestSeq

        if !updates.isEmpty {
            try library.db.transaction(immediate: true) {
                try Task.checkCancellation()
                let preApplySeq = try library.db.currentDirtySeq()
                let now = try library.catalog(includeEmptyVault: local[.zettelVault] != nil)
                for plan in updates {
                    let current = try library.capture(plan.id, catalog: now, inTransaction: true)?.record
                    guard current == plan.local else {
                        let oldKeys = plan.local.map { Set($0.fields.keys) } ?? []
                        let newKeys = current.map { Set($0.fields.keys) } ?? []
                        let diff = Array(oldKeys.symmetricDifference(newKeys)).prefix(3)
                        let changed = Array(oldKeys.intersection(newKeys).filter { plan.local?.fields[$0] != current?.fields[$0] }).prefix(3)
                        let detail = (diff + changed).joined(separator: ",")
                        throw CloudError.changedBecause("pre-apply:\(plan.id.id):\(detail)")
                    }
                }
                let folders = Set(now.keys.filter { $0.kind == .folder }.map(\.uuid))
                    .union(updates.filter { $0.id.kind == .folder }.map(\.id.uuid))
                for kind in CloudKind.allCases {
                    for plan in updates where plan.id.kind == kind {
                        try Task.checkCancellation()
                        if plan.topicOnly {
                            try library.applyTopic(plan.id, plan.merged)
                        } else {
                            try library.apply(plan.id, record: plan.merged, assets: plan.assets, folders: folders)
                            if plan.id.kind == .bibliography,
                               (try? plan.merged.read("mode") as String) == "file",
                               let filename: String = try? plan.merged.read("filename") {
                                let safeName = (filename as NSString).lastPathComponent
                                let targetURL = library.resolvedBibliographyTarget(plan.id, filename: safeName)
                                recordReferenceLocation(plan.id, url: targetURL)
                            }
                        }
                    }
                }
                if updates.contains(where: { $0.id.kind == .notebook && !$0.topicOnly || $0.id == .zettelVault }) {
                    try library.db.reconcileZettelLinkTargets()
                }
                if updates.contains(where: { $0.id.kind == .notebook && !$0.topicOnly }) {
                    let topicsNow = try library.db.allTopicIDs()
                    try reconcileDeferredStudyLinks(in: library, existingTopics: topicsNow, plans: plans)
                }
                let newFolders = updates.filter { $0.id.kind == .folder && $0.local == nil }
                if !newFolders.isEmpty {
                    var destinations = [CloudID: UUID]()
                    for plan in newFolders {
                        for child in try plan.merged.values("include", as: CloudID.self)
                            where state.downloaded.contains(child) && destinations[child] == nil {
                            destinations[child] = plan.id.uuid
                        }
                    }
                    for book in try library.db.allDocuments() where book.folderId == nil {
                        if let folder = destinations[.book(book)] {
                            try library.db.updateDocumentFolder(documentID: book.id, folderID: folder)
                        }
                    }
                }
                let catalog = try library.catalog(includeEmptyVault: processed.contains(.zettelVault))
                let topicsAfterApply = updates.contains(where: { $0.id.kind == .bibliography })
                    ? try library.db.allTopicIDs()
                    : Set<UUID>()
                for plan in updates {
                    guard let saved = try library.capture(plan.id, catalog: catalog, inTransaction: true) else {
                        throw CloudError.changedBecause("post-apply-missing:\(plan.id.id)")
                    }
                    if plan.id.kind == .bibliography {
                        var record = saved.record
                        try Self.preserveDeferredStudyLinks(in: &record, from: plan.merged, existingTopics: topicsAfterApply)
                        observed[plan.id] = record
                    } else {
                        observed[plan.id] = saved.record
                    }
                    installed[plan.id] = saved.stamps
                }
                let postApplySeq = try library.db.currentDirtySeq()
                // Remove only the trigger rows emitted by our own apply writes so
                // concurrent local user edits between dirty.latestSeq and preApplySeq survive.
                try library.db.deleteCloudDirty(after: preApplySeq, through: postApplySeq)
                if preApplySeq == dirty.latestSeq {
                    nextDirtyCursor = postApplySeq
                }
            }
        }

        // Advance lastSeq cleanly past our own CouchDB writes unless a peer also wrote concurrently.
        var nextSeq = delta.lastSeq
        if !writtenDigests.isEmpty {
            if let tail = try? await deltaTransport.fetchChanges(since: delta.lastSeq) {
                for (id, doc) in tail.docs {
                    if writtenDigests[id] == doc.entry.digest {
                        revs[id] = doc.rev
                    }
                }
                if tail.docs.allSatisfy({ id, doc in writtenDigests[id] == doc.entry.digest }) {
                    nextSeq = tail.lastSeq
                }
            }
        }

        let final: [CloudID: CloudEntry]
        if updates.isEmpty {
            final = local
        } else {
            var reloaded = try library.catalog(includeEmptyVault: processed.contains(.zettelVault))
            for id in reloaded.keys where id.kind == .folder || id.kind == .document || id.kind == .deck {
                reloaded[id]?.includes.removeAll { state.excluded.contains($0) && remote[$0] == nil }
            }
            final = reloaded
        }
        for plan in plans {
            var next = plan.base
            if plan.local == nil { state.downloaded.insert(plan.id) }
            next.baseline = observed[plan.id] ?? plan.merged
            next.stamps = installed[plan.id] ?? next.stamps
            next.pending = false
            try save(next, id: plan.id)
        }
        state.pendingUploads?.subtract(processed)
        if state.pendingUploads?.isEmpty == true { state.pendingUploads = nil }
        state.remote = remote
        state.remoteRevs = revs
        state.lastSeq = nextSeq
        if roots == nil {
            let surviving = state.verified.subtracting(processed).union(processed.intersection(final.keys))
            state.verified = surviving.intersection(expanded).intersection(final.keys)
            state.dirtyCursor = nextDirtyCursor
            try? library.db.pruneCloudDirty(through: nextDirtyCursor)
        } else {
            state.verified = state.verified.subtracting(processed).union(processed.intersection(final.keys))
        }
        try save()
        recordReferenceStamps()
        var result = try overview(local: final)
        result.changed = !updates.isEmpty || !deletedLocally.isEmpty
        result.refreshedZettel = updates.contains { $0.id == .zettelVault }
        result.refreshedNotebooks = Set(updates.compactMap {
            $0.id.kind == .notebook && !$0.topicOnly ? $0.id.uuid : nil
        }).union(deletedLocally.compactMap { $0.kind == .notebook ? $0.uuid : nil })
        result.refreshedBibliographies = updates.compactMap { plan in
            guard plan.id.kind == .bibliography,
                  (try? plan.merged.read("mode") as String) == "file",
                  let filename: String = try? plan.merged.read("filename") else { return nil }
            let safeName = (filename as NSString).lastPathComponent
            return library.resolvedBibliographyTarget(plan.id, filename: safeName)
        }
        return result
    }

    /// Applies remote cloud deletions (`deleted: true` tombstones) safely:
    /// 1. Unsubscribes and excludes every tombstoned item so it can never be
    ///    re-expanded from a parent document or resurrected back to the cloud.
    /// 2. Deletes the local copy cleanly only when it was previously synced with
    ///    no unsynced local edits (`snapshot.record == base.baseline`), is not a
    ///    Zettel vault or bibliography, is not referenced by local Zettel notes,
    ///    and (for documents) has no surviving non-tombstoned local notebooks.
    private func applyRemoteTombstones(
        _ ids: Set<CloudID>,
        local: [CloudID: CloudEntry]
    ) throws -> Set<CloudID> {
        guard !ids.isEmpty else { return [] }
        let referencedNotebooks = ids.contains(where: { $0.kind == .notebook })
            ? ((try? library.notebooksReferencedByNotes()) ?? [])
            : []
        var cleanBases: [CloudID: MergeBase] = [:]
        var candidates = Set<CloudID>()
        for id in ids {
            guard id.kind != .zettel, id.kind != .bibliography else { continue }
            if id.kind == .notebook && referencedNotebooks.contains(id) { continue }
            guard local[id] != nil, let original = try? base(id) else { continue }
            if id.kind == .document {
                let survivingNotebooks = local[id]?.includes.filter {
                    $0.kind == .notebook && !ids.contains($0)
                } ?? []
                if !survivingNotebooks.isEmpty { continue }
            }
            guard let snapshot = try? library.capture(id, catalog: local),
                  snapshot.record == original.baseline else { continue }
            cleanBases[id] = original
            candidates.insert(id)
        }

        var deletedLocally = Set<CloudID>()
        var retired: [URL] = []
        if !candidates.isEmpty {
            try library.db.transaction(immediate: true) {
                let preSeq = try library.db.currentDirtySeq()
                let now = try localCatalog(remote: state.remote)
                let stillReferenced = candidates.contains(where: { $0.kind == .notebook })
                    ? ((try? library.notebooksReferencedByNotes()) ?? [])
                    : []
                let order: [CloudKind] = [.notebook, .deck, .document, .folder]
                for kind in order {
                    for key in candidates.filter({ $0.kind == kind }).sorted() {
                        if kind == .notebook && stillReferenced.contains(key) { continue }
                        guard let original = cleanBases[key],
                              let snapshot = try? library.capture(key, catalog: now, inTransaction: true),
                              snapshot.record == original.baseline else { continue }
                        switch kind {
                        case .notebook:
                            try library.db.deleteTopic(id: key.uuid)
                            deletedLocally.insert(key)
                        case .deck:
                            try library.db.deleteDeck(id: key.uuid)
                            deletedLocally.insert(key)
                        case .document:
                            guard let book = try library.db.allDocuments().first(where: { CloudID.book($0) == key }) else { continue }
                            let surviving = now[key]?.includes.filter {
                                $0.kind == .notebook && !deletedLocally.contains($0) && !candidates.contains($0)
                            } ?? []
                            guard surviving.isEmpty else { continue }
                            for path in library.downloadPaths(book) {
                                #if os(iOS)
                                guard path.deletingLastPathComponent().standardizedFileURL == library.root.standardizedFileURL,
                                      path.lastPathComponent.hasPrefix(book.id.uuidString) else { continue }
                                #else
                                let owned = library.storage.appendingPathComponent("Downloads").appendingPathComponent(book.id.uuidString)
                                guard path.resolvingSymlinksInPath().path.hasPrefix(owned.resolvingSymlinksInPath().path + "/") else { continue }
                                #endif
                                retired.append(path)
                            }
                            try library.db.deleteAllBookmarks(for: book.md5)
                            try library.db.withStatement("DELETE FROM documents WHERE id=?") { s in
                                library.db.bind(book.id.uuidString, to: 1, in: s)
                                try library.db.requireDone(s)
                            }
                            deletedLocally.insert(key)
                        case .folder:
                            try library.db.deleteFolder(id: key.uuid)
                            deletedLocally.insert(key)
                        case .zettel, .bibliography:
                            break
                        }
                    }
                }
                if !retired.isEmpty {
                    let retained = Set(try library.db.allDocuments().flatMap { book in
                        library.downloadPaths(book).map(\.standardizedFileURL)
                    })
                    retired = Array(Set(retired)).filter { !retained.contains($0.standardizedFileURL) }
                }
                let postSeq = try library.db.currentDirtySeq()
                try library.db.deleteCloudDirty(after: preSeq, through: postSeq)
            }
        }

        for id in ids {
            state.selected.remove(id)
            state.excluded.insert(id)
            state.verified.remove(id)
            state.downloaded.remove(id)
            state.pendingUploads?.remove(id)
            state.remote.removeValue(forKey: id)
            baseCache.removeValue(forKey: id)
            try? FileManager.default.removeItem(at: baseURL(id))
        }
        for url in retired { try? FileManager.default.removeItem(at: url) }
        return deletedLocally
    }
}

extension CloudSync {
    // An eviction never issues DAV DELETE. Protect other subscribed roots as
    // well as local-only notebooks, documents and decks sharing the same cards.
    func removeDownload(_ id: CloudID, progress: (@Sendable (CloudSyncProgress) -> Void)? = nil) async throws -> CloudOverview {
        guard state.downloaded.contains(id), !running else { throw CloudError.changed }
        let wasSelected = state.selected.contains(id)
        let wasExcluded = state.excluded.contains(id)
        state.selected.insert(id)
        state.excluded.remove(id)
        var committed = false
        defer {
            if !committed {
                if !wasSelected { state.selected.remove(id) }
                if wasExcluded { state.excluded.insert(id) }
                try? save()
            }
        }
        let current = try await sync(verify: true, progress: progress)
        guard current.verified.contains(id) else { throw CloudError.changed }
        let branch = CloudOverview.expand([id], in: current.local, skipping: state.excluded)
            .intersection(state.downloaded).intersection(current.verified)
        let remaining = CloudOverview.expand(state.selected.subtracting([id]), in: current.local,
                                             skipping: state.excluded.union([id]))
        var remove = branch.subtracting(remaining)
        for (key, item) in current.local where !remove.contains(key) && [.document, .deck].contains(key.kind) {
            remove.subtract(item.includes)
        }
        for conflict in current.conflicts {
            if case .cloud(let owner, _) = conflict.source, remove.contains(owner) {
                throw CloudError.invalid("Resolve conflicting edits before removing this download.")
            }
        }
        guard remove.contains(id) else { throw CloudError.invalid("Another local item still needs this download.") }
        var retired: [URL] = []
        try library.db.transaction(immediate: true) {
            let now = try localCatalog(remote: state.remote)
            guard now == current.local else { throw CloudError.changed }
            // Local notes can depend on a card without subscribing to its
            // notebook. Check under the writer lock, including late edits.
            if remove.contains(where: { $0.kind == .notebook }) {
                remove.subtract(try library.notebooksReferencedByNotes())
                guard remove.contains(id) else { throw CloudError.invalid("A local note still needs this notebook.") }
            }
            for key in remove {
                guard let original = try base(key), let snapshot = try library.capture(key, catalog: now, inTransaction: true),
                      snapshot.record == original.baseline else { throw CloudError.changed }
            }
            for key in remove {
                switch key.kind {
                case .document:
                    guard let book = try library.db.allDocuments().first(where: { CloudID.book($0) == key }) else {
                        throw CloudError.changed
                    }
                    for path in library.downloadPaths(book) {
                        #if os(iOS)
                        guard path.deletingLastPathComponent().standardizedFileURL == library.root.standardizedFileURL,
                              path.lastPathComponent.hasPrefix(book.id.uuidString) else { continue }
                        #else
                        let owned = library.storage.appendingPathComponent("Downloads").appendingPathComponent(book.id.uuidString)
                        guard path.resolvingSymlinksInPath().path.hasPrefix(owned.resolvingSymlinksInPath().path + "/") else { continue }
                        #endif
                        retired.append(path)
                    }
                    try library.db.deleteAllBookmarks(for: book.md5)
                    try library.db.withStatement("DELETE FROM documents WHERE id=?") { s in
                        library.db.bind(book.id.uuidString, to: 1, in: s)
                        try library.db.requireDone(s)
                    }
                case .notebook: try library.db.deleteTopic(id: key.uuid)
                case .folder: try library.db.deleteFolder(id: key.uuid)
                case .deck: try library.db.deleteDeck(id: key.uuid)
                case .zettel:
                    guard key == .zettelVault else { throw CloudError.changed }
                    // Images can be shared with notebook cards and other libraries.
                    try library.db.execute("DELETE FROM zettel_notes; DELETE FROM zettel_projects;")
                case .bibliography:
                    guard state.references[key] == nil else { throw CloudError.changed }
                    let file = library.bibliography(key)
                    if library.isBibliographyFile(key, url: file) {
                        if FileManager.default.fileExists(atPath: file.path) {
                            try FileManager.default.removeItem(at: file)
                        }
                        BibTeXLibrary.invalidateCache(for: file)
                    } else if let entry = try library.entries(at: file).first(where: { CloudID.citation($0.key) == key }) {
                        try BibTeXLibrary.delete(entry, from: file)
                    }
                }
            }
            if !retired.isEmpty {
                let retained = try library.db.allDocuments().flatMap { book in
                    library.downloadPaths(book).map(\.standardizedFileURL)
                }
                let shared = Set(retained)
                retired = Array(Set(retired)).filter { !shared.contains($0.standardizedFileURL) }
            }
        }
        state.selected.remove(id)
        state.excluded.insert(id)
        committed = true
        state.downloaded.subtract(remove)
        state.verified.subtract(remove)
        try save()
        for key in remove {
            baseCache.removeValue(forKey: key)
            try FileManager.default.removeItem(at: baseURL(key))
        }
        for url in retired { try FileManager.default.removeItem(at: url) }
        var result = try overview()
        result.changed = true
        result.refreshedNotebooks = current.refreshedNotebooks
        result.refreshedZettel = current.refreshedZettel || remove.contains(.zettelVault)
        return result
    }
}

private final class LockedCounter: @unchecked Sendable {
    private let lock = NSLock()
    private var value = 0
    func increment() -> Int {
        lock.lock()
        defer { lock.unlock() }
        value += 1
        return value
    }
}

#if os(macOS)
extension CloudSync {
    // Unlike a two-way sync, seed only explicit local rows. Expanding a folder
    // here could make a single batch include the whole library or a missing book.
    func uploadCatalog(_ local: [CloudID: CloudEntry], references: [CloudID: URL], missing: Set<CloudID>,
                       revision: String?, batchSize: Int, progress: (@Sendable (CloudSyncProgress) -> Void)?) async throws
        -> CloudBatchUploader.Summary {
        guard !running else { throw CloudError.changedBecause("already-running") }
        running = true
        defer { running = false }
        let (listed, peers, previous, tombstones) = try await catalogs()
        var names = listed
        var own = previous
        var remote = peers.compactMapValues(CloudEntry.latest)
        var local = local
        for id in local.keys where id.kind == .folder {
            local[id]?.includes.removeAll { missing.contains($0) && remote[$0] == nil }
        }
        for (id, url) in references {
            recordReferenceLocation(id, url: url)
        }
        state.selected.subtract(missing)
        state.excluded.formUnion(missing)
        state.verified.subtract(missing)
        try save() // Persist the writer UUID before a possibly lost first acknowledgement.

        // Publish dependencies first so a partially uploaded folder or deck can be opened.
        var order: [CloudID] = []
        var visited = Set<CloudID>()
        func visit(_ id: CloudID) {
            guard let item = local[id], visited.insert(id).inserted else { return }
            for child in item.includes { visit(child) }
            order.append(id)
        }
        for id in local.keys.sorted() { visit(id) }

        var result = CloudBatchUploader.Summary()
        var batch: [CloudID] = []
        var catalogChanged = false
        func report(_ id: CloudID, _ phase: String) {
            progress?(CloudSyncProgress(completed: result.uploaded + result.alreadyVerified,
                                        total: order.count, currentItem: local[id]?.title ?? "", phase: phase))
        }
        do {
            for (index, id) in order.enumerated() {
                try Task.checkCancellation()
                guard var entry = local[id] else { throw CloudError.changed }
                let prior = try base(id)
                entry.marginNoteBackupID = entry.verifiedBackupID ?? remote[id]?.verifiedBackupID
                let backupField = "topic." + id.uuid.uuidString + ".marginNoteBackupID"
                let backupBytes = try entry.verifiedBackupID.map { try CloudRecord.encode($0) }
                let versions = Set((peers[id] ?? []).map(\.digest))
                guard versions.isSubset(of: prior?.seen ?? []) else {
                    throw CloudError.invalid("Unmerged cloud changes for “" + entry.title + "”. Sync in the app before resuming.")
                }
                let assets = try prior?.baseline.values("asset", as: CloudAsset.self) ?? []
                let intact = prior?.pending == false && !versions.isEmpty &&
                    versions.allSatisfy { names.contains("mg1-" + $0) } &&
                    assets.allSatisfy { names.contains("mg1-" + $0.digest) }
                // A stable database and unchanged media avoid decoding every card
                // on restart. Files and external bibliographies can change independently.
                let canReuse = intact && revision != nil && prior?.uploadRevision == revision &&
                    (backupBytes == nil || prior?.baseline.fields[backupField] == backupBytes) &&
                    [.notebook, .deck, .zettel].contains(id.kind) &&
                    prior?.stamps?.values.allSatisfy { (try? CloudFileStamp(URL(fileURLWithPath: $0.path))) == $0 } == true
                var snapshot = canReuse ? nil : try library.capture(id, catalog: local, cached: prior?.stamps ?? [:])
                if let backupBytes {
                    snapshot?.record.fields[backupField] = backupBytes
                    entry.title = entry.displayTitle
                }
                let missing = snapshot?.missingNotebookImages ?? []
                if let prior {
                    try snapshot?.record.retainLinkedImages(from: prior.baseline, id: id, missing: missing)
                }
                try snapshot?.record.requireNotebookImages(missing, title: entry.title)
                if let snapshot, !missing.isEmpty || id == .zettelVault && (!intact || snapshot.record != prior?.baseline) {
                    for asset in try snapshot.record.values("asset", as: CloudAsset.self)
                        where snapshot.files[asset.digest] == nil {
                        guard names.contains("mg1-" + asset.digest),
                              try await transport.verifyDigest(asset.digest, at: "mg1-" + asset.digest) else {
                            throw CloudError.invalid("Restore the missing image in “\(entry.title)” before uploading.")
                        }
                    }
                }
                if intact && (canReuse || snapshot?.record == prior?.baseline) {
                    if backupBytes != nil, remote[id]?.verifiedBackupID == nil {
                        Self.backfill(entry, own: &own, remote: &remote)
                        catalogChanged = true
                    }
                    if var refreshed = prior, let snapshot,
                       refreshed.stamps != snapshot.stamps || refreshed.uploadRevision != revision {
                        refreshed.stamps = snapshot.stamps
                        refreshed.uploadRevision = revision
                        try save(refreshed, id: id)
                    }
                    state.selected.insert(id)
                    state.excluded.remove(id)
                    state.verified.insert(id)
                    result.alreadyVerified += 1
                    report(id, "Already verified")
                } else {
                    guard let snapshot else { throw CloudError.changed }
                    report(id, "Uploading")
                    for (digest, source) in snapshot.files {
                        try await publish(source, digest: digest, known: names, verifyExisting: true)
                        names.insert("mg1-" + digest)
                    }
                    let merged = try CloudMerge(base: prior?.bytes, baseline: prior?.baseline,
                                                local: snapshot.record, peers: [])
                    guard merged.record == snapshot.record else {
                        throw CloudError.invalid("Sync “" + entry.title + "” in the app before uploading.")
                    }
                    entry.digest = merged.bytes.cloudDigest
                    entry.generation = max(remote[id]?.generation ?? 0, tombstones[id] ?? 0) + 1
                    entry.uploadedAt = Date().timeIntervalSince1970
                    entry.deleted = nil
                    let next = MergeBase(bytes: merged.bytes, baseline: snapshot.record,
                                         seen: versions.union([entry.digest]), pending: true,
                                         stamps: snapshot.stamps, uploadRevision: revision)
                    try save(next, id: id)
                    try await publish(.data(merged.bytes), digest: entry.digest, known: names, verifyExisting: true)
                    names.insert("mg1-" + entry.digest)
                    own[id] = entry
                    remote[id] = entry
                    batch.append(id)
                }

                if batch.count == batchSize || (index == order.count - 1 && (!batch.isEmpty || catalogChanged)) {
                    guard try library.uploadRevision() == revision else { throw CloudError.changed }
                    let header = try CloudRecord.encode(own.values.sorted { $0.id < $1.id })
                    try await verifiedPut(header, key: state.header)
                    catalogChanged = false
                    for key in batch {
                        guard var saved = try base(key) else { throw CloudError.changed }
                        saved.pending = false
                        try save(saved, id: key)
                    }
                    state.selected.formUnion(batch)
                    state.excluded.subtract(batch)
                    state.verified.formUnion(batch)
                    state.remote = remote
                    try save()
                    for key in batch {
                        result.uploaded += 1
                        report(key, "Synced")
                    }
                    batch.removeAll()
                }
            }
            guard try library.uploadRevision() == revision else { throw CloudError.changed }
            state.remote = remote
            try save()
        } catch is CancellationError {
            throw CancellationError()
        } catch {
            result.failed = order.count - result.uploaded - result.alreadyVerified
            result.error = error.localizedDescription
        }
        return result
    }
}
#endif
