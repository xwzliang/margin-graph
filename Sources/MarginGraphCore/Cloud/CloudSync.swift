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
    var changed = false
    var refreshedZettel = false
    var refreshedNotebooks: Set<UUID> = []

    var all: [CloudID: CloudEntry] { remote.merging(local) { _, here in here } }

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
    var writer = UUID()
    var selected: Set<CloudID> = []
    var excluded: Set<CloudID> = []
    var downloaded: Set<CloudID> = []
    var verified: Set<CloudID> = []
    var references: [CloudID: URL] = [:]
    var remote: [CloudID: CloudEntry] = [:]
    var header: String { "mg1-" + writer.uuidString + ".json" }

    enum CodingKeys: CodingKey { case writer, selected, excluded, downloaded, verified, references, remote }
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
    private var running = false
    private let stateURL: URL
    nonisolated var storage: URL { stateURL.deletingLastPathComponent() }

    init(library: CloudLibrary, transport: any CloudTransport) throws {
        var library = library
        self.transport = transport
        try FileManager.default.createDirectory(at: library.storage, withIntermediateDirectories: true)
        let url = library.storage.appendingPathComponent("subscriptions.json")
        stateURL = url
        let saved = FileManager.default.fileExists(atPath: url.path)
            ? try JSONDecoder().decode(Subscriptions.self, from: Data(contentsOf: url)) : Subscriptions()
        state = saved
        library.references = saved.references
        self.library = library
    }

    // An empty subscribed vault is a real snapshot (including deletion of
    // the last note). An empty device without a base still needs a download.
    private func localCatalog(remote: [CloudID: CloudEntry]) throws -> [CloudID: CloudEntry] {
        let localVault = state.selected.contains(.zettelVault) &&
            (remote[.zettelVault] == nil || FileManager.default.fileExists(atPath: baseURL(.zettelVault).path))
        var local = try library.catalog(includeEmptyVault: localVault)
        // An intentionally skipped document has no version for other devices to download.
        for id in local.keys where id.kind == .folder {
            local[id]?.includes.removeAll { state.excluded.contains($0) && remote[$0] == nil }
        }
        return local
    }

    func overview() throws -> CloudOverview {
        let local = try localCatalog(remote: state.remote)
        var result = CloudOverview(local: local, remote: state.remote, selected: state.selected,
                                   verified: state.verified, downloaded: state.downloaded)
        result.active = CloudOverview.expand(state.selected, in: result.all, skipping: state.excluded)
        return result
    }

    private func save() throws { try CloudRecord.encode(state).write(to: stateURL, options: .atomic) }

    private func baseURL(_ id: CloudID) -> URL { library.storage.appendingPathComponent(id.id + ".base") }

    private func base(_ id: CloudID) throws -> MergeBase? {
        let url = baseURL(id)
        guard FileManager.default.fileExists(atPath: url.path) else { return nil }
        return try JSONDecoder().decode(MergeBase.self, from: Data(contentsOf: url))
    }

    private func save(_ base: MergeBase, id: CloudID) throws {
        try CloudRecord.encode(base).write(to: baseURL(id), options: .atomic)
    }

    func select(_ id: CloudID, file: URL? = nil) throws {
        guard !running else { throw CloudError.changed }
        if let file, id.kind == .bibliography {
            library.references[id] = file
            state.references[id] = file
        }
        state.selected.insert(id)
        state.excluded.remove(id)
        state.verified.remove(id)
        try save()
    }

    @discardableResult
    func stop(_ id: CloudID) throws -> CloudOverview {
        guard !running else { throw CloudError.changed }
        state.selected.remove(id)
        state.excluded.insert(id)
        try save()
        return try overview()
    }

    private func verifiedPut(_ data: Data, key: String) async throws {
        try await transport.put(data, at: key)
        guard try await transport.get(key) == data else { throw CloudError.invalid("Upload verification failed. Local files were kept.") }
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

    private func catalogs() async throws -> (Set<String>, [CloudID: [CloudEntry]], [CloudID: CloudEntry]) {
        let names = try await transport.list()
        var peers: [CloudID: [CloudEntry]] = [:]
        var own: [CloudID: CloudEntry] = [:]
        for name in names.sorted() where name.hasPrefix("mg1-") && name.hasSuffix(".json")
            && UUID(uuidString: String(name.dropFirst(4).dropLast(5))) != nil {
            let entries = try JSONDecoder().decode([CloudEntry].self, from: await transport.get(name))
            for entry in entries {
                peers[entry.id, default: []].append(entry)
                if name == state.header { own[entry.id] = entry }
            }
        }
        return (names, peers, own)
    }

    // Each installation writes its own catalog. Immutable content is published
    // first. Losing a connection mid-upload leaves the previous catalog usable.
    func sync(verify: Bool = false, progress: (@Sendable (CloudSyncProgress) -> Void)? = nil) async throws -> CloudOverview {
        guard !running else { throw CloudError.changed }
        running = true
        defer { running = false }
        let staging = URL.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        defer { try? FileManager.default.removeItem(at: staging) }
        var completed = 0
        var total = 0
        func report(_ phase: String, _ item: String = "") {
            progress?(CloudSyncProgress(completed: completed, total: total, currentItem: item, phase: phase))
        }
        report("Checking catalog…")
        try save()
        let (names, peers, previous) = try await catalogs()
        var own = previous
        var remote = peers.compactMapValues { $0.max { $0.generation < $1.generation } }
        let local = try localCatalog(remote: remote)
        let source = try state.selected.isEmpty ? library : library.indexedForCapture()
        var graph = remote.merging(local) { there, here in
            var merged = here
            merged.includes = Array(Set(there.includes + here.includes)).sorted()
            return merged
        }
        total = CloudOverview.expand(state.selected, in: graph, skipping: state.excluded).count
        var plans: [Plan] = []
        var processed = Set<CloudID>()
        var pending = Array(state.selected)
        while let id = pending.popLast() {
            try Task.checkCancellation()
            guard !state.excluded.contains(id), processed.insert(id).inserted else { continue }
            total = max(total, processed.count)
            let title = graph[id]?.title ?? ""
            report("Checking…", title)
            let base = try base(id)
            let snapshot = try source.capture(id, catalog: local, cached: verify ? [:] : base?.stamps ?? [:])
            var projection = snapshot?.record
            if snapshot == nil, state.references[id] != nil {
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
            }
            guard let item = graph[id] else { throw CloudError.invalid("A selected item is missing. Stop syncing it or restore it first.") }
            let versions = Set((peers[id] ?? []).map(\.digest))
            guard snapshot != nil || !versions.isEmpty else {
                throw CloudError.invalid("A shared item has no published version. Sync its source device first.")
            }
            let known = base?.seen ?? []
            let dirty = projection != nil && projection != base?.baseline
            if let base, !base.pending, !dirty, let snapshot, !verify, !versions.isEmpty,
               missing.isEmpty, (id != .zettelVault || snapshot.record == projection), versions.isSubset(of: known) {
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
                                        local: projection, peers: changes)
            try merged.record.requireNotebookImages(missing, title: title)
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
                entry.title = try merged.record.value("topic", as: Topic.self).title
            } else if id.kind == .deck {
                entry.title = try merged.record.value("deck", as: CardDeck.self).title
            } else if id.kind == .folder {
                entry.title = try merged.record.value("folder", as: DocumentFolder.self).name
            }
            let needsWrite = merged.upload || base?.pending == true || versions.isEmpty
            var next = MergeBase(bytes: merged.bytes, baseline: projection ?? merged.record,
                                 seen: versions, pending: needsWrite, stamps: snapshot?.stamps)
            if needsWrite {
                entry.digest = merged.bytes.cloudDigest
                entry.generation = (remote[id]?.generation ?? 0) + 1
                next.seen.insert(entry.digest)
                // Keep the precise Automerge operations across a lost acknowledgement.
                try save(next, id: id)
                report("Uploading…", title)
                try await publish(.data(merged.bytes), digest: entry.digest, known: names, verifyExisting: true)
                own[id] = entry
                remote[id] = entry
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
        let updates = plans.filter { $0.local != $0.merged }
        var observed: [CloudID: CloudRecord] = [:]
        var installed: [CloudID: [String: CloudFileStamp]] = [:]
        if !updates.isEmpty {
            try library.db.transaction(immediate: true) {
                let now = try library.catalog(includeEmptyVault: local[.zettelVault] != nil)
                for plan in updates {
                    guard try library.capture(plan.id, catalog: now, inTransaction: true)?.record == plan.local else { throw CloudError.changed }
                }
                // Folders precede books, and cards precede deck membership.
                let folders = Set(now.keys.filter { $0.kind == .folder }.map(\.uuid))
                    .union(updates.filter { $0.id.kind == .folder }.map(\.id.uuid))
                for kind in CloudKind.allCases {
                    for plan in updates where plan.id.kind == kind {
                        if plan.topicOnly {
                            try library.applyTopic(plan.id, plan.merged)
                        } else {
                            try library.apply(plan.id, record: plan.merged, assets: plan.assets, folders: folders)
                        }
                    }
                }
                // The vault can arrive before the notebook that owns an Org ID.
                if updates.contains(where: { $0.id.kind == .notebook && !$0.topicOnly || $0.id == .zettelVault }) {
                    try library.db.reconcileZettelLinkTargets()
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
                for plan in updates {
                    guard let saved = try library.capture(plan.id, catalog: catalog, inTransaction: true) else { throw CloudError.changed }
                    observed[plan.id] = saved.record
                    installed[plan.id] = saved.stamps
                }
            }
        }
        let final = try library.catalog(includeEmptyVault: processed.contains(.zettelVault))
        for plan in plans {
            var next = plan.base
            if plan.local == nil { state.downloaded.insert(plan.id) }
            next.baseline = observed[plan.id] ?? plan.merged
            next.stamps = installed[plan.id] ?? next.stamps
            next.pending = false
            try save(next, id: plan.id)
        }
        state.remote = remote
        state.verified = processed.intersection(final.keys)
        try save()
        var result = try overview()
        result.changed = !updates.isEmpty
        result.refreshedZettel = updates.contains { $0.id == .zettelVault }
        result.refreshedNotebooks = Set(updates.compactMap {
            $0.id.kind == .notebook && !$0.topicOnly ? $0.id.uuid : nil
        })
        return result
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
                    let source = library.source(book)
                    let paths = [source, library.original(book)].compactMap { $0 }
                    for path in paths {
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
                    if let entry = try library.entries(at: file).first(where: { CloudID.citation($0.key) == key }) {
                        try BibTeXLibrary.delete(entry, from: file)
                    }
                }
            }
            if !retired.isEmpty {
                let retained = try library.db.allDocuments().flatMap { book in
                    [library.source(book), library.original(book)].compactMap { $0?.standardizedFileURL }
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
        for key in remove { try FileManager.default.removeItem(at: baseURL(key)) }
        for url in retired { try FileManager.default.removeItem(at: url) }
        var result = try overview()
        result.changed = true
        result.refreshedNotebooks = current.refreshedNotebooks
        result.refreshedZettel = current.refreshedZettel || remove.contains(.zettelVault)
        return result
    }
}

#if os(macOS)
extension CloudSync {
    // Unlike a two-way sync, seed only explicit local rows. Expanding a folder
    // here could make a single batch include the whole library or a missing book.
    func uploadCatalog(_ local: [CloudID: CloudEntry], references: [CloudID: URL], missing: Set<CloudID>,
                       revision: String?, batchSize: Int, progress: (@Sendable (CloudSyncProgress) -> Void)?) async throws
        -> CloudBatchUploader.Summary {
        guard !running else { throw CloudError.changed }
        running = true
        defer { running = false }
        let (listed, peers, previous) = try await catalogs()
        var names = listed
        var own = previous
        var remote = peers.compactMapValues { $0.max { $0.generation < $1.generation } }
        var local = local
        for id in local.keys where id.kind == .folder {
            local[id]?.includes.removeAll { missing.contains($0) && remote[$0] == nil }
        }
        library.references.merge(references) { _, new in new }
        state.references = library.references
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
        func report(_ id: CloudID, _ phase: String) {
            progress?(CloudSyncProgress(completed: result.uploaded + result.alreadyVerified,
                                        total: order.count, currentItem: local[id]?.title ?? "", phase: phase))
        }
        do {
            for (index, id) in order.enumerated() {
                try Task.checkCancellation()
                guard var entry = local[id] else { throw CloudError.changed }
                let prior = try base(id)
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
                    [.notebook, .deck, .zettel].contains(id.kind) &&
                    prior?.stamps?.values.allSatisfy { (try? CloudFileStamp(URL(fileURLWithPath: $0.path))) == $0 } == true
                var snapshot = canReuse ? nil : try library.capture(id, catalog: local, cached: prior?.stamps ?? [:])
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
                    entry.generation = (remote[id]?.generation ?? 0) + 1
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

                if batch.count == batchSize || (index == order.count - 1 && !batch.isEmpty) {
                    guard try library.uploadRevision() == revision else { throw CloudError.changed }
                    let header = try CloudRecord.encode(own.values.sorted { $0.id < $1.id })
                    try await verifiedPut(header, key: state.header)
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
