import SwiftUI
import Security

public extension Notification.Name {
    /// Posted on the main actor after a committed vault refresh, with its Database as object.
    static let zettelVaultDidRefresh = Notification.Name("MarginGraph.zettelVaultDidRefresh")
}

enum AccountStore {
    static var query: [String: Any] {
        [kSecClass as String: kSecClassGenericPassword,
         kSecAttrService as String: (Bundle.main.bundleIdentifier ?? "MarginGraph") + ".OpenCloud",
         kSecAttrAccount as String: "WebDAV"]
    }

    static func load(service: String? = nil) throws -> CloudAccount? {
        var request = query
        if let service { request[kSecAttrService as String] = service }
        request[kSecReturnData as String] = true
        var result: CFTypeRef?
        let status = SecItemCopyMatching(request as CFDictionary, &result)
        if status == errSecItemNotFound { return nil }
        guard status == errSecSuccess, let bytes = result as? Data else {
            throw CloudError.invalid("Unlock the Keychain to use cloud sync.")
        }
        return try JSONDecoder().decode(CloudAccount.self, from: bytes)
    }

    static func save(_ account: CloudAccount?) throws {
        #if DEBUG && os(iOS)
        if LibraryStorage.current.isolated { return }
        #endif
        guard let account else {
            let status = SecItemDelete(query as CFDictionary)
            guard [errSecSuccess, errSecItemNotFound].contains(status) else {
                throw CloudError.invalid("Could not disconnect the cloud sync account.")
            }
            return
        }
        let changes: [String: Any] = [kSecValueData as String: try JSONEncoder().encode(account),
            kSecAttrAccessible as String: kSecAttrAccessibleWhenUnlockedThisDeviceOnly]
        var status = SecItemUpdate(query as CFDictionary, changes as CFDictionary)
        if status == errSecItemNotFound {
            status = SecItemAdd(query.merging(changes) { _, new in new } as CFDictionary, nil)
        }
        guard status == errSecSuccess else { throw CloudError.invalid("Could not save the account in Keychain.") }
    }
}

// The account identity and database identifier must match pre-space installations.
// A display name is a suggestion only, never part of the binding identity.
struct CloudBinding {
    private let cloudRoot: URL
    let root: URL

    init(support: URL, account: CloudAccount, identifier: String) {
        cloudRoot = support.appendingPathComponent("MarginGraph/Cloud", isDirectory: true)
        root = cloudRoot.appendingPathComponent(account.identity, isDirectory: true)
            .appendingPathComponent(Data(identifier.utf8).cloudDigest, isDirectory: true)
    }

    func manages(_ url: URL) -> Bool {
        url.standardizedFileURL.path.hasPrefix(cloudRoot.standardizedFileURL.path + "/")
    }

    private var file: URL { root.appendingPathComponent("space.json") }

    func load(persistLegacy: Bool = true) throws -> CloudLibrarySpace? {
        if FileManager.default.fileExists(atPath: file.path) {
            return try JSONDecoder().decode(CloudLibrarySpace.self, from: Data(contentsOf: file)).validated()
        }
        guard FileManager.default.fileExists(atPath: root.appendingPathComponent("subscriptions.json").path)
        else { return nil }
        if persistLegacy { try save(.legacyRoot) }
        return .legacyRoot
    }

    func save(_ space: CloudLibrarySpace) throws {
        let data = try JSONEncoder().encode(space.validated())
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        try data.write(to: file, options: .atomic)
    }

    func storage(for space: CloudLibrarySpace) throws -> URL {
        switch try space.validated() {
        case .legacyRoot: root
        case .named(let name):
            root.appendingPathComponent("spaces", isDirectory: true)
                .appendingPathComponent(Data(name.utf8).cloudDigest, isDirectory: true)
        }
    }
}

#if DEBUG
// A read-only catalog for exercising the picker without a credential or a real server.
private struct PickerFixture: CloudDAV {
    static var enabled: Bool {
        #if os(macOS)
        Bundle.main.bundleIdentifier == "local.margingraph.ui-test" && UserDefaults.standard.bool(forKey: "CloudPickerTest")
        #else
        LibraryStorage.current.isolated && CommandLine.arguments.contains("-cloudPickerTest")
        #endif
    }
    func listSpaces() async throws -> CloudSpaceDirectory {
        var names = ["Reference", "testing"]
        #if os(iOS)
        if CommandLine.arguments.contains("-cloudMainTest") { names.insert("main", at: 0) }
        #endif
        return CloudSpaceDirectory(names: names, hasLegacyObjects: true)
    }
    func createSpace(_ name: String) async throws {}
    private let header = "mg1-00000000-0000-0000-0000-000000000001.json"
    func list() async throws -> Set<String> { [header] }
    func get(_ key: String) async throws -> Data {
        guard key == header else { throw CloudError.http(404) }
        let notebooks = ["first", "second"].map { CloudID(.notebook, Document.stableUUID($0)) }
        let title = "A cloud book"
        let book = CloudEntry(id: .init(.document, Document.stableUUID(title)), title: title, includes: notebooks)
        let blank = CloudEntry(id: .init(.notebook, Document.stableUUID("blank")), title: "(null)")
        let key = "BACKUP$00000000-0000-0000-0000-000000000001$2025-04-05-06-07-08"
        let backup = CloudEntry(id: .init(.notebook, Document.stableUUID(key)), title: title, marginNoteBackupID: key)
        return try CloudRecord.encode([book, blank, backup] + notebooks.map { CloudEntry(id: $0, title: title) })
    }
    // Keep the progress banner observable before this read-only fixture rejects writes.
    func put(_ data: Data, at key: String) async throws {
        try await Task.sleep(for: .seconds(5))
        throw CloudError.http(403)
    }
    func putFile(_ url: URL, at key: String) async throws { try await put(Data(), at: key) }
}
#endif

public enum CloudPanelScope: String, Sendable, Equatable {
    case documents
    case study
    case review
    case reference

    public var title: String {
        switch self {
        case .documents: return "Documents"
        case .study: return "Study Notebooks"
        case .review: return "Review Decks"
        case .reference: return "References"
        }
    }

    public var searchPlaceholder: String {
        switch self {
        case .documents: return "Search titles"
        case .study: return "Search notebooks"
        case .review: return "Search decks"
        case .reference: return "Search references"
        }
    }

    public var emptyMessage: String {
        switch self {
        case .documents: return "No matching items"
        case .study: return "No notebooks to sync yet"
        case .review: return "No review decks to sync yet"
        case .reference: return "No .bib files to sync yet. Open a .bib file on the Reference page or download one from your cloud library."
        }
    }

    public var allowedKinds: Set<CloudKind> {
        switch self {
        case .documents: return [.folder, .document, .notebook, .zettel]
        case .study: return [.notebook]
        case .review: return [.deck]
        case .reference: return [.bibliography]
        }
    }

    public func includes(_ id: CloudID) -> Bool {
        allowedKinds.contains(id.kind)
    }
}

@MainActor @Observable
final class CloudController {
    private(set) var account: CloudAccount?
    var serviceName: String {
        account?.effectiveBackend == .couchS3 ? "MarginGraph Sync" : "OpenCloud"
    }
    private(set) var availableSpaces: [String] = []
    private(set) var hasLegacyRoot = false
    private(set) var boundSpace: CloudLibrarySpace?
    private(set) var localLibraryName = ""
    var choosingSpace = false
    var overview = CloudOverview()
    var presented = false
    var panelScope: CloudPanelScope = .documents
    var scopedReferenceFiles: [URL] = []
    var focus: CloudEntry?
    var focusIsLocal = false
    var file: URL?
    var error: String?
    var busy = false
    private(set) var automaticSyncRunning = false
    private(set) var syncingItems = Set<CloudID>()
    var userBusy: Bool { busy && !automaticSyncRunning }
    private(set) var progress: CloudSyncProgress?
    private(set) var coverBackfillProgress: CloudSyncProgress?
    let automation = CloudAutomation()
    var lastSync: Date? { automation.lastSync }
    @ObservationIgnored private var verification: Task<Void, Never>?
    @ObservationIgnored private var inFlightCovers: [String: Task<Data?, Never>] = [:]
    @ObservationIgnored private var coverBackfillTask: Task<Void, Never>?
    @ObservationIgnored var onOpen: ((CloudID) -> Void)?
    @ObservationIgnored private var monitors = Set<UUID>()
    @ObservationIgnored private var overviewTask: Task<Void, Never>?
    @ObservationIgnored private var activeRunTask: Task<Void, Never>?
    @ObservationIgnored private var quickSyncTask: Task<Void, Never>?
    @ObservationIgnored private var quickSyncQueue: [(Set<CloudID>, URL?)] = []
    private var engine: CloudSync?
    private var db: Database?
    private var media: URL?
    private var image: @Sendable (String) -> Data? = { _ in nil }
    private var refresh: ((URL?, Set<UUID>) -> Void)?
    private var bibliography: URL? { engine?.storage.appendingPathComponent("OpenCloud.bib") }

    // Reference tabs can stay open when switching libraries. Never treat another
    // space's managed bibliography as an external file for this one.
    func belongsToAnotherSpace(_ url: URL?) -> Bool {
        guard let url, binding?.manages(url) == true else { return false }
        return url.standardizedFileURL != bibliography?.standardizedFileURL
    }
    private var binding: CloudBinding?
    private var session = UUID()

    enum LibraryPolicy: Equatable {
        case desktop
        case mobile(primary: Bool)

        func prefersMain(saved: CloudLibrarySpace?, name: String) -> Bool {
            guard case .mobile(let primary) = self, saved == nil || saved == .legacyRoot else { return false }
            let alias = name.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            return alias != "testing" && (primary || alias == "main" || saved == .legacyRoot)
        }
    }
    private var policy: LibraryPolicy = .desktop
    private var needsDefault = false

    // An isolated fixture replaces both Keychain and network access.
    struct Fixture {
        let account: CloudAccount
        let support: URL
        let transport: (CloudLibrarySpace) -> any CloudDAV
    }
    private let fixture: Fixture?

    #if DEBUG
    // The offline picker owns no user records. Preview the conflict sheet
    // without writing a simulated conflict to a real testing library.
    private var preview: SyncConflict? = PickerFixture.enabled && UserDefaults.standard.bool(forKey: "CloudConflictTest")
        ? SyncConflict(source: .cloud(.zettelVault, "sample"), title: "Field observations",
                       mine: "River surveys\nSwallows returned in April.\nSee field notes.",
                       other: "River surveys\nSwallows returned in May.\nSee field notes.",
                       expected: "River surveys\nSwallows returned in April.\nSee field notes.") : nil
    #endif

    var conflicts: [SyncConflict] {
        #if DEBUG
        if let preview { return [preview] }
        #endif
        return overview.conflicts
    }

    init(fixture: Fixture? = nil) {
        #if DEBUG
        if PickerFixture.enabled {
            self.fixture = Fixture(account: CloudAccount(folder: "https://fixture.invalid/", username: "fixture", token: "fixture"),
                                   support: URL.temporaryDirectory.appendingPathComponent(UUID().uuidString),
                                   transport: { _ in PickerFixture() })
            return
        }
        #endif
        self.fixture = fixture
    }

    private func transport(_ account: CloudAccount, space: CloudLibrarySpace = .legacyRoot) throws -> any CloudDAV {
        if let fixture { return fixture.transport(space) }
        switch account.effectiveBackend {
        case .openCloud:
            return try OpenCloud(account, space: space)
        case .couchS3:
            return try CouchS3Transport(account, space: space)
        }
    }

    deinit { overviewTask?.cancel(); verification?.cancel(); activeRunTask?.cancel(); quickSyncTask?.cancel() }

    private func reset() {
        overviewTask?.cancel()
        activeRunTask?.cancel()
        activeRunTask = nil
        quickSyncTask?.cancel()
        quickSyncTask = nil
        quickSyncQueue.removeAll()
        syncingItems.removeAll()
        session = UUID()
        engine = nil
        needsDefault = false
        binding = nil
        boundSpace = nil
        choosingSpace = false
        account = nil
        availableSpaces = []
        hasLegacyRoot = false
        overview = CloudOverview()
        verification?.cancel()
        automation.bind(database: nil, storage: nil) {}
        progress = nil
        busy = false
        automaticSyncRunning = false
        error = nil
    }

    func attach(database: Database?, libraryName: String, media: URL?, policy: LibraryPolicy = .desktop,
                image: @escaping @Sendable (String) -> Data?,
                refresh: @escaping (URL?, Set<UUID>) -> Void) {
        self.refresh = refresh
        let sameLibrary = database === db && self.policy == policy && localLibraryName == libraryName
        localLibraryName = libraryName
        guard !sameLibrary else { return }
        reset()
        self.policy = policy
        db = database
        self.media = media
        self.image = image
        presented = false
        focus = nil
        focusIsLocal = false
        file = nil
        guard let database else { return }
        do {
            if let fixture {
                try restore(fixture.account)
                return
            }
            #if DEBUG && os(iOS)
            if LibraryStorage.current.isolated {
                // Only the explicitly opted-in disposable DAV test uses a single folder.
                #if targetEnvironment(simulator)
                if CommandLine.arguments.contains("-cloudStudyTest") {
                    let file = URL.cachesDirectory.appendingPathComponent("CloudStudyTest.json")
                    let value = try JSONDecoder().decode(CloudAccount.self, from: Data(contentsOf: file))
                    try restore(value, testSpace: .legacyRoot)
                }
                #endif
                return
            }
            #endif
            guard !database.isInMemory else { return }
            if let value = try AccountStore.load() { try restore(value) }
        } catch {
            // Retry Keychain access on activation after a locked background launch.
            db = nil
            self.error = message(error)
        }
    }

    private func makeBinding(_ value: CloudAccount) throws -> CloudBinding {
        guard let db else { throw CloudError.invalid("Open a library before connecting.") }
        #if os(iOS)
        let identifier = URL(fileURLWithPath: db.path).deletingLastPathComponent().lastPathComponent
        let support = LibraryStorage.current.directory
        #else
        let identifier = db.path
        let support = URL.applicationSupportDirectory
        #endif
        return CloudBinding(support: fixture?.support ?? support, account: value,
                            identifier: db.isInMemory ? media?.path ?? identifier : identifier)
    }

    private func restore(_ value: CloudAccount, testSpace: CloudLibrarySpace? = nil, saveAccount: Bool = false) throws {
        let binding = try makeBinding(value)
        let saved = try testSpace ?? binding.load(persistLegacy: policy == .desktop)
        // Never start a root engine while waiting for the mobile catalog. Keep
        // the named space's own writer, selections and merge bases independent.
        let space = testSpace == nil && policy != .desktop && saved == .legacyRoot ? nil : saved
        let service = try space.map { try makeEngine(value, binding: binding, space: $0) }
        if saveAccount, fixture == nil { try AccountStore.save(value) }
        account = value
        self.binding = binding
        install(service, space: space)
        needsDefault = testSpace == nil && policy.prefersMain(saved: saved, name: localLibraryName)
    }

    private func useDirectory(_ directory: CloudSpaceDirectory) throws {
        availableSpaces = directory.names
        hasLegacyRoot = policy == .desktop && directory.hasLegacyObjects
        guard needsDefault, let account, let binding else { return }
        guard directory.names.contains("main") else {
            // Leave the picker available. Never create a server folder implicitly.
            needsDefault = false
            return
        }
        let space = CloudLibrarySpace.named("main")
        let service = try makeEngine(account, binding: binding, space: space)
        try binding.save(space)
        install(service, space: space)
    }

    private func makeEngine(_ value: CloudAccount, binding: CloudBinding, space: CloudLibrarySpace) throws -> CloudSync {
        guard let db, let media else { throw CloudError.invalid("Open a library before connecting.") }
        let library = CloudLibrary(db: db, storage: try binding.storage(for: space), media: media, readImage: image)
        return try CloudSync(library: library, transport: transport(value, space: space))
    }

    private func install(_ service: CloudSync?, space: CloudLibrarySpace?) {
        overviewTask?.cancel()
        quickSyncTask?.cancel()
        quickSyncTask = nil
        quickSyncQueue.removeAll()
        syncingItems.removeAll()
        engine = service
        needsDefault = false
        boundSpace = space
        overview = service?.cachedOverview ?? CloudOverview()
        verification?.cancel()
        automation.bind(database: db, storage: service?.storage, persistent: fixture == nil) { [weak self] in
            await self?.run(automatic: true)
        }
        progress = nil
        choosingSpace = false
        error = nil
    }

    func isSynced(_ id: CloudID) -> Bool {
        overview.active.contains(id) || syncingItems.contains(id)
    }

    func openLocal(_ id: CloudID) {
        guard let onOpen else { return }
        presented = false
        onOpen(id)
    }

    func scheduleCoverBackfill() {
        guard fixture == nil, coverBackfillTask == nil, !busy, let engine = self.engine else { return }
        coverBackfillTask = Task { [weak self] in
            defer {
                Task { @MainActor [weak self] in
                    self?.coverBackfillTask = nil
                    self?.coverBackfillProgress = nil
                }
            }
            let report: @Sendable (Int, Int) -> Void = { [weak self] done, total in
                Task { @MainActor [weak self] in
                    self?.coverBackfillProgress = .init(
                        completed: done,
                        total: total,
                        currentItem: "",
                        phase: "Syncing thumbnails"
                    )
                }
            }
            let updated = await engine.backfillMissingCovers(onProgress: report)
            guard let self, self.engine === engine, let updated, !Task.isCancelled else { return }
            self.overview = updated
        }
    }

    func cachedCover(for entry: CloudEntry) -> Data? {
        guard entry.id.kind == .document else { return nil }
        if let digest = entry.coverDigest, let data = CloudCoverStore.load(key: digest) {
            return data
        }
        return nil
    }

    func loadCover(for entry: CloudEntry) async -> Data? {
        guard entry.id.kind == .document else { return nil }
        if let digest = entry.coverDigest, let cached = CloudCoverStore.load(key: digest) {
            return cached
        }
        let key = entry.coverDigest ?? entry.id.id
        if let existing = inFlightCovers[key] {
            return await existing.value
        }
        let engine = self.engine
        let task = Task<Data?, Never> {
            guard let engine else { return nil }
            if let source = await engine.localDocumentSource(for: entry.id) {
                let localKey = "local:\(entry.id.id):\(source.url.path)"
                let data = await Task.detached(priority: .utility) {
                    CloudCoverStore.localCoverData(
                        for: source.url,
                        documentType: source.documentType,
                        cacheKey: localKey
                    )
                }.value
                if let data {
                    if let digest = entry.coverDigest {
                        CloudCoverStore.save(data, key: digest)
                    }
                    return data
                }
            }
            if let digest = entry.coverDigest {
                return try? await engine.fetchCover(digest: digest)
            }
            return nil
        }
        inFlightCovers[key] = task
        let result = await task.value
        inFlightCovers.removeValue(forKey: key)
        return result
    }

    /// Updates OpenCloud state after locally deleting one or more synced documents.
    /// When `alsoDeleteFromCloud` is false, stops syncing them on this device so
    /// they remain in OpenCloud without re-downloading here. When true, publishes
    /// cloud deletion tombstones and unsubscribes them here.
    func finishLocalDelete(_ ids: [CloudID], alsoDeleteFromCloud: Bool) async {
        let targets = Set(ids)
        guard !targets.isEmpty else { return }
        quickSyncQueue = quickSyncQueue.compactMap { batch, file in
            let remaining = batch.subtracting(targets)
            return remaining.isEmpty ? nil : (remaining, file)
        }
        syncingItems.subtract(targets)
        if busy, automaticSyncRunning, let prior = activeRunTask {
            prior.cancel()
            await prior.value
        }
        guard let engine else { return }
        if busy, let prior = activeRunTask {
            await prior.value
        }
        guard self.engine === engine, !busy else { return }
        overviewTask?.cancel()
        busy = true
        defer {
            if self.engine === engine {
                progress = nil
                busy = false
            }
        }
        do {
            let result: CloudOverview
            if alsoDeleteFromCloud {
                progress = .init(completed: 0, total: targets.count, currentItem: "", phase: "Deleting from cloud…")
                result = try await engine.deleteFromCloud(targets)
                automation.record("Deleted \(targets.count == 1 ? "item" : "\(targets.count) items") from cloud", success: true)
            } else {
                result = try await engine.stopAfterLocalDelete(targets)
                automation.record("Stopped syncing deleted \(targets.count == 1 ? "item" : "items")")
            }
            guard self.engine === engine else { return }
            overview = result
            error = nil
        } catch {
            guard self.engine === engine else { return }
            if !Task.isCancelled, !(error is CancellationError) {
                if let latest = try? await engine.overview(), self.engine === engine { overview = latest }
                self.error = message(error)
            }
        }
    }

    /// Starts syncing an unsynced shelf item immediately in the background
    /// without opening the OpenCloud modal panel (falling back to the panel
    /// only when no account or cloud library is bound yet).
    func quickSync(_ item: CloudEntry, file: URL? = nil) {
        guard account != nil, boundSpace != nil, !belongsToAnotherSpace(file) else {
            show(item, file: file, isLocal: true)
            return
        }
        guard !overview.active.contains(item.id), !syncingItems.contains(item.id) else {
            show(item, file: file, isLocal: true)
            return
        }
        syncingItems.insert(item.id)
        quickSyncQueue.append(([item.id], file))
        drainQuickSyncQueue()
    }

    /// Batch-syncs multiple selected shelf items in the background without
    /// opening the Cloud panel (falling back to the panel only when no account
    /// or cloud library is bound yet).
    func quickSyncMany(_ ids: [CloudID]) {
        let unique = Set(ids)
        guard !unique.isEmpty else { return }
        guard account != nil, boundSpace != nil else {
            show()
            return
        }
        let unsynced = unique.filter { !overview.active.contains($0) && !syncingItems.contains($0) }
        let targets = unsynced.isEmpty ? unique : unsynced
        syncingItems.formUnion(targets)
        quickSyncQueue.append((targets, nil))
        drainQuickSyncQueue()
    }

    private func drainQuickSyncQueue() {
        guard quickSyncTask == nil else { return }
        let current = session
        quickSyncTask = Task { @MainActor [weak self] in
            defer {
                if let self, self.session == current {
                    self.quickSyncTask = nil
                    self.syncingItems.removeAll()
                }
            }
            while let self, self.session == current, !self.quickSyncQueue.isEmpty {
                let (batch, nextFile) = self.quickSyncQueue.removeFirst()
                if batch.count == 1, let single = batch.first {
                    await self.run(.select(single, nextFile))
                } else if !batch.isEmpty {
                    await self.run(.selectMany(batch))
                }
                if self.session == current { self.syncingItems.subtract(batch) }
            }
        }
    }

    func show(_ item: CloudEntry? = nil, file: URL? = nil, isLocal: Bool = false,
              scope: CloudPanelScope = .documents, referenceFiles: [URL] = []) {
        panelScope = scope
        scopedReferenceFiles = referenceFiles
        focus = item
        focusIsLocal = isLocal
        self.file = file
        choosingSpace = false
        presented = true
        overviewTask?.cancel()
        if let engine, !busy {
            overviewTask = Task { [weak self] in
                do {
                    try Task.checkCancellation()
                    let initial = try await engine.overview()
                    guard !Task.isCancelled, let self, self.engine === engine, !busy else { return }
                    overview = initial
                } catch {
                    guard !Task.isCancelled, let self, self.engine === engine else { return }
                    self.error = message(error)
                }
            }
        }
    }

    private func message(_ error: Error) -> String {
        #if os(macOS)
        if let network = error as? URLError,
           [.timedOut, .notConnectedToInternet, .cannotFindHost, .cannotConnectToHost].contains(network.code) {
            return network.localizedDescription + " Check the server address and System Settings → Privacy & Security → Local Network for MarginGraph."
        }
        #endif
        return error.localizedDescription
    }

    func connect(_ value: CloudAccount) async {
        guard !busy else { return }
        let current = session
        busy = true
        error = nil
        defer { if current == session { busy = false } }
        do {
            let directory = try await transport(value).listSpaces()
            guard current == session else { return }
            try restore(value, saveAccount: true)
            try useDirectory(directory)
            busy = false
            await run()
        } catch { if current == session { self.error = message(error) } }
    }

    func disconnect() {
        guard !busy else { return }
        do {
            if fixture == nil { try AccountStore.save(nil) }
            reset()
        } catch { self.error = message(error) }
    }

    func isBound(to database: Database, space: CloudLibrarySpace) -> Bool {
        db === database && boundSpace == space && engine != nil
    }

    func changeSpace() {
        if automaticSyncRunning { activeRunTask?.cancel() }
        choosingSpace = true
    }

    func refreshSpaces() async {
        guard let account, !busy else { return }
        let current = session
        busy = true
        defer { if current == session { busy = false } }
        do {
            let directory = try await transport(account).listSpaces()
            guard current == session else { return }
            try useDirectory(directory)
            error = nil
        } catch {
            if current == session, !Task.isCancelled { self.error = message(error) }
        }
    }

    func selectSpace(_ requested: CloudLibrarySpace) async {
        guard let account, let binding, !busy else { return }
        let current = session
        busy = true
        defer { if current == session { busy = false } }
        do {
            let space = try requested.validated()
            if case .named(let name) = space {
                try await transport(account).createSpace(name)
            } else if !hasLegacyRoot {
                throw CloudError.invalid("No legacy OpenCloud objects were found.")
            }
            guard current == session else { return }
            let service = try makeEngine(account, binding: binding, space: space)
            try binding.save(space)
            if case .named(let name) = space, !availableSpaces.contains(name) {
                availableSpaces.append(name)
                availableSpaces.sort { $0.caseInsensitiveCompare($1) == .orderedAscending }
            }
            install(service, space: space)
            busy = false
            await run()
        } catch { if current == session { self.error = message(error) } }
    }

    private func reload() {
        let url = bibliography.flatMap { FileManager.default.fileExists(atPath: $0.path) ? $0 : nil }
        if overview.refreshedZettel, let db {
            NotificationCenter.default.post(name: .zettelVaultDidRefresh, object: db)
        }
        if !overview.refreshedBibliographies.isEmpty {
            for bib in overview.refreshedBibliographies {
                refresh?(bib, overview.refreshedNotebooks)
            }
        } else {
            refresh?(url, overview.refreshedNotebooks)
        }
    }

    enum Action { case sync, select(CloudID, URL?), selectMany(Set<CloudID>, files: [CloudID: URL] = [:]), stop(CloudID), remove(CloudID) }

    func resolve(_ conflict: SyncConflict, text: String) async throws {
        guard let engine, !busy else { throw CloudError.changed }
        busy = true
        defer { if engine === self.engine { busy = false } }
        #if DEBUG
        if preview == conflict { preview = nil; return }
        #endif
        let result = try await engine.resolve(conflict, text: text)
        guard engine === self.engine else { return }
        overview = result
        automation.record("Resolved a conflict locally")
        reload()
    }

    func verifyLocalIntegrity() {
        guard let engine, !busy else { return }
        busy = true
        progress = .init(completed: 0, total: 0, currentItem: "", phase: "Checking local files…")
        verification = Task { [weak self] in
            let message: String
            do { message = try await engine.verifyLocal().message }
            catch { message = "Local check failed. " + error.localizedDescription }
            guard let self, self.engine === engine, !Task.isCancelled else { return }
            automation.verified(message)
            progress = nil
            busy = false
        }
    }

    func mirrorChanged(_ database: Database?) {
        if database === db { automation.changed() }
    }

    func monitor() async {
        let id = UUID()
        monitors.insert(id)
        automation.watch(true)
        defer {
            monitors.remove(id)
            if monitors.isEmpty { automation.watch(false) }
        }
        if needsDefault { await refreshSpaces() }
        // For CouchDB 3 + Garage S3, hold a lightweight long-poll listener so
        // remote edits on other devices trigger an immediate delta sync.
        let listener = Task { [weak self] in
            while !Task.isCancelled {
                guard let self, let engine = self.engine else {
                    try? await Task.sleep(for: .seconds(5))
                    continue
                }
                guard await engine.supportsLiveChanges else {
                    try? await Task.sleep(for: .seconds(10))
                    continue
                }
                do {
                    if await engine.isBackfillingCovers() {
                        try? await Task.sleep(for: .seconds(2))
                        continue
                    }
                    let started = Date()
                    let hasChanges = try await engine.waitForRemoteChanges(timeoutSeconds: 25)
                    if await engine.isBackfillingCovers() {
                        continue
                    }
                    if hasChanges, !Task.isCancelled, self.engine === engine {
                        await self.run(automatic: true)
                        if self.error != nil || Date().timeIntervalSince(started) < 2 {
                            try? await Task.sleep(for: .seconds(3))
                        }
                    } else if Date().timeIntervalSince(started) < 2 {
                        try? await Task.sleep(for: .seconds(3))
                    }
                } catch is CancellationError {
                    return
                } catch {
                    try? await Task.sleep(for: .seconds(5))
                }
            }
        }
        defer { listener.cancel() }
        while !Task.isCancelled {
            if fixture == nil { await automation.run() }
            do { try await Task.sleep(for: .seconds(30)) } catch { return }
        }
    }

    func run(_ action: Action = .sync, automatic: Bool = false) async {
        // If an automatic background check is running and the user explicitly
        // clicks an action (e.g. Sync to Cloud on a new book), preempt it
        // immediately so the user's request never waits behind a full scan.
        if !automatic, busy, automaticSyncRunning, let prior = activeRunTask {
            prior.cancel()
            await prior.value
        }
        if needsDefault {
            let current = session
            await refreshSpaces()
            guard current == session, !Task.isCancelled else { return }
        }
        guard let engine, !busy, !Task.isCancelled, !(presented && choosingSpace) else { return }
        if automatic, await engine.isBackfillingCovers() { return }
        overviewTask?.cancel()
        busy = true
        automaticSyncRunning = automatic
        let task = Task { @MainActor in
            // Buffer only the newest item while the UI is waiting for its next frame.
            let (events, sink) = AsyncStream<CloudSyncProgress>.makeStream(bufferingPolicy: .bufferingNewest(1))
            let report: @Sendable (CloudSyncProgress) -> Void = { sink.yield($0) }
            let display = Task {
                for await value in events {
                    guard !Task.isCancelled, engine === self.engine else { return }
                    if !automatic || value.total > 0 {
                        progress = value
                    }
                    do { try await Task.sleep(for: .milliseconds(100)) } catch { return }
                }
            }
            defer {
                sink.finish()
                display.cancel()
                if engine === self.engine {
                    progress = nil
                    busy = false
                    automaticSyncRunning = false
                }
            }
            do {
                let result = try await Database.$applyingCloudChanges.withValue(true) {
                    switch action {
                    case .select(let id, let file):
                        guard !belongsToAnotherSpace(file) else {
                            throw CloudError.invalid("This bibliography belongs to another cloud library.")
                        }
                        try await engine.select(id, file: file?.standardizedFileURL == bibliography?.standardizedFileURL ? nil : file)
                        return try await engine.sync(roots: [id], progress: report)
                    case .selectMany(let ids, let files):
                        let filtered = files.compactMapValues { url -> URL? in
                            guard !belongsToAnotherSpace(url) else { return nil }
                            return url.standardizedFileURL == bibliography?.standardizedFileURL ? nil : url
                        }
                        try await engine.select(ids, files: filtered)
                        return try await engine.sync(roots: ids, progress: report)
                    case .sync: return try await engine.sync(progress: report)
                    case .stop(let id): return try await engine.stop(id)
                    case .remove(let id): return try await engine.removeDownload(id, progress: report)
                    }
                }
                guard engine === self.engine else { return }
                let overviewChanged = result.changed
                    || !automatic
                    || overview.active != result.active
                    || overview.verified != result.verified
                    || overview.downloaded != result.downloaded
                    || overview.selected != result.selected
                    || overview.conflicts != result.conflicts
                    || overview.remote != result.remote
                if overviewChanged {
                    overview = result
                }
                if case .stop = action { automation.record("Stopped syncing an item") }
                else if !automatic || result.changed {
                    let count = result.verified.intersection(result.active).count
                    automation.record((automatic ? "Automatic sync" : "Sync") + " · \(count) verified", success: true)
                }
                error = nil
                if result.changed { reload() }
                scheduleCoverBackfill()
            } catch {
                guard engine === self.engine else { return }
                if !Task.isCancelled, !(error is CancellationError) {
                    let latest = try? await engine.overview()
                    guard engine === self.engine else { return }
                    if let latest { overview = latest }
                    self.error = message(error)
                    automation.record("Sync interrupted · local changes kept")
                }
            }
        }
        activeRunTask = task
        await task.value
        if activeRunTask == task { activeRunTask = nil }
    }
}

extension EnvironmentValues {
    @Entry var marginCloud: CloudController? = nil
}

struct CloudPresentation: ViewModifier {
    let controller: CloudController

    func body(content: Content) -> some View {
        content
            #if os(macOS)
            .onReceive(NotificationCenter.default.publisher(for: NSText.didChangeNotification)) { _ in controller.automation.typing() }
            .onReceive(NotificationCenter.default.publisher(for: NSControl.textDidChangeNotification)) { _ in controller.automation.typing() }
            #else
            .onReceive(NotificationCenter.default.publisher(for: UITextView.textDidChangeNotification)) { _ in controller.automation.typing() }
            .onReceive(NotificationCenter.default.publisher(for: UITextField.textDidChangeNotification)) { _ in controller.automation.typing() }
            #endif
            .onReceive(NotificationCenter.default.publisher(for: .NSProcessInfoPowerStateDidChange)
                .receive(on: DispatchQueue.main)) { _ in controller.automation.powerChanged() }
            .onReceive(NotificationCenter.default.publisher(for: .zettelVaultDidRefresh)
                .receive(on: DispatchQueue.main)) { notification in
                if notification.userInfo?["orgMirror"] != nil { controller.mirrorChanged(notification.object as? Database) }
            }
            .disabled(controller.presented)
            .environment(\.marginCloud, controller)
            .overlay {
                if controller.presented {
                    GeometryReader { geometry in
                        ZStack {
                            Color.black.opacity(0.25).ignoresSafeArea()
                                .onTapGesture { controller.presented = false }
                            CloudPanel(controller: controller)
                                .frame(width: min(680, max(1, geometry.size.width - 24)),
                                       height: min(680, max(1, geometry.size.height - 24)))
                                .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 14))
                                .clipShape(RoundedRectangle(cornerRadius: 14))
                                .shadow(radius: 12)
                        }.frame(width: geometry.size.width, height: geometry.size.height)
                    }
                }
            }
    }
}

#if os(macOS)
private struct CloudHost: ViewModifier {
    let db: Database?
    let libraryName: String
    let media: URL?
    let paused: Bool
    let image: @Sendable (String) -> Data?
    let onOpen: ((CloudID) -> Void)?
    let refresh: (URL?, Set<UUID>) -> Void
    @State private var controller = CloudController()

    func body(content: Content) -> some View {
        let key = "\(db.map { ObjectIdentifier($0) }.debugDescription)-\(paused)-\(libraryName)"
        content.modifier(CloudPresentation(controller: controller))
            .onChange(of: key, initial: true) { _, _ in
                controller.onOpen = onOpen
                controller.attach(database: db, libraryName: libraryName, media: media, image: image, refresh: refresh)
            }
            .task(id: key) {
                controller.onOpen = onOpen
                controller.attach(database: db, libraryName: libraryName, media: media, image: image, refresh: refresh)
                guard !paused else { return }
                await controller.monitor()
            }
    }
}

public extension View {
    func cloudLibrary(_ database: Database?, libraryName: String, media: URL?, paused: Bool,
                      image: @escaping @Sendable (String) -> Data? = { _ in nil },
                      onOpen: ((CloudID) -> Void)? = nil,
                      refresh: @escaping (URL?, Set<UUID>) -> Void) -> some View {
        modifier(CloudHost(db: database, libraryName: libraryName, media: media, paused: paused, image: image, onOpen: onOpen, refresh: refresh))
    }
}
#endif
