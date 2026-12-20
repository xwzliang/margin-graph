import AppKit
import Combine
import CoreServices
import MarginGraphCore

@MainActor @Observable
final class ZettelOrgMirrorController {
    private(set) var mirrorDirectory: URL?
    private(set) var databasePath = ""
    var notifyEmacsClient = false {
        didSet {
            if !databasePath.isEmpty { UserDefaults.standard.set(notifyEmacsClient, forKey: key + ".notify") }
        }
    }
    private(set) var isSyncing = false
    private(set) var lastSyncDate: Date?
    private(set) var lastSummary = ""
    private(set) var conflicts: [String] = []
    private(set) var reviews: [SyncConflict] = []
    private(set) var validationIssues: [ZettelOrgSyncReport.Issue] = []
    private(set) var lastError: String?
    var hasWarning: Bool { !conflicts.isEmpty || !validationIssues.isEmpty || lastError != nil }
    var cliPath: String {
        Bundle.main.executableURL!.deletingLastPathComponent().appendingPathComponent("margingraph-org-sync").path
    }
    private var key: String { "MarginGraph.OrgMirror." + databasePath }

    @ObservationIgnored private var generation = UUID()
    @ObservationIgnored private var database: Database?
    @ObservationIgnored private var subscriptions = Set<AnyCancellable>()
    @ObservationIgnored private var watcher: OrgEvents?
    @ObservationIgnored private var debounce: Task<Void, Never>?
    @ObservationIgnored private var worker: Task<ZettelOrgSyncReport, Error>?
    @ObservationIgnored private var externalEvent = false
    @ObservationIgnored private var needsInventory = false
    @ObservationIgnored private var changedFiles = Set<URL>()

    func connect(_ db: Database) {
        reset()
        subscriptions.removeAll()
        database = db
        databasePath = ""
        mirrorDirectory = nil
        notifyEmacsClient = false
        let token = generation
        Task { [weak self] in
            let path = await Task.detached(priority: .utility) {
                URL(fileURLWithPath: db.path).standardizedFileURL.resolvingSymlinksInPath().path
            }.value
            guard let self, token == self.generation else { return }
            self.databasePath = path
            self.notifyEmacsClient = UserDefaults.standard.bool(forKey: self.key + ".notify")
            for event in [Notification.Name.zettelDidChange, .zettelVaultDidRefresh] {
                NotificationCenter.default.publisher(for: event)
                    // Vault imports post from a worker. Even the filter inherits
                    // this controller's MainActor isolation.
                    .receive(on: DispatchQueue.main)
                    .filter { ($0.object as? Database) === db && $0.userInfo?["orgMirror"] == nil }
                    .sink { [weak self] _ in
                        guard self?.database === db else { return }
                        self?.schedule()
                    }.store(in: &self.subscriptions)
            }
            if let folder = UserDefaults.standard.string(forKey: self.key) {
                self.configure(URL(fileURLWithPath: folder, isDirectory: true))
            }
        }
    }

    private func reset() {
        generation = UUID()
        debounce?.cancel()
        worker?.cancel()
        worker = nil
        watcher?.stop()
        watcher = nil
        externalEvent = false
        needsInventory = false
        changedFiles = []
        isSyncing = false
        lastSyncDate = nil
        lastSummary = ""
        lastError = nil
        conflicts = []
        reviews = []
        validationIssues = []
    }

    func configure(_ url: URL?) {
        reset()
        mirrorDirectory = url
        UserDefaults.standard.set(url?.path, forKey: key)
        guard let url else { return }
        let token = generation
        let watcher = OrgEvents { [weak self] files in
            Task { @MainActor in
                guard let self, self.generation == token else { return }
                self.externalEvent = true
                self.schedule(files)
            }
        }
        self.watcher = watcher
        watcher.start(url) { [weak self] success in
            Task { @MainActor in
                guard let self, self.generation == token else { return }
                if success { self.schedule() }
                else { self.lastError = "Could not watch this folder. Check its location and access." }
            }
        }
    }

    func resolve(_ item: SyncConflict, text: String) async throws {
        guard let database, let root = mirrorDirectory, !isSyncing, reviews.contains(item)
        else { throw ZettelOrgSyncError.changed("Review the latest sync.") }
        let token = generation
        debounce?.cancel()
        isSyncing = true
        let task = Task.detached(priority: .userInitiated) {
            let connection = try Database(path: database.path)
            try Task.checkCancellation()
            try ZettelOrgSyncEngine.resolve(item, text: text, database: connection, mirrorRoot: root)
            return try ZettelOrgSyncEngine.syncAll(database: connection, mirrorRoot: root)
        }
        worker = task
        let result = await task.result
        guard generation == token else { throw CancellationError() }
        isSyncing = false
        worker = nil
        defer { if needsInventory || !changedFiles.isEmpty { schedule(changedFiles) } }
        let report = try result.get()
        reviews = report.reviews
        conflicts = report.conflicts
        validationIssues = report.validationIssues
        lastError = nil
        lastSyncDate = Date()
        lastSummary = report.summary
        NotificationCenter.default.post(name: .zettelVaultDidRefresh, object: database, userInfo: ["orgMirror": true])
    }

    func syncNow() { schedule(immediately: true) }

    private func schedule(_ files: Set<URL>? = nil, immediately: Bool = false) {
        guard mirrorDirectory != nil else { return }
        if let files { changedFiles.formUnion(files) } else { needsInventory = true }
        guard worker == nil else { return }
        debounce?.cancel()
        debounce = Task { [weak self] in
            if !immediately { try? await Task.sleep(for: .milliseconds(350)) }
            guard !Task.isCancelled else { return }
            await self?.runSync()
        }
    }

    private func runSync() async {
        guard let db = database, let root = mirrorDirectory else { return }
        let token = generation
        let external = externalEvent
        externalEvent = false
        let files = changedFiles
        let full = needsInventory || hasWarning || files.isEmpty
        changedFiles = []
        needsInventory = false
        isSyncing = true
        let task = Task.detached(priority: .utility) {
            try Task.checkCancellation()
            // Keep bulk queries off the editor's connection lock.
            let connection = try Database(path: db.path)
            return try full ? ZettelOrgSyncEngine.syncAll(database: connection, mirrorRoot: root)
                : ZettelOrgSyncEngine.syncChanges(files, database: connection, mirrorRoot: root)
        }
        worker = task
        let result = await task.result
        guard generation == token else { return }
        worker = nil
        isSyncing = false
        switch result {
        case .success(let report):
            lastError = nil
            lastSyncDate = Date()
            lastSummary = report.summary
            conflicts = report.conflicts
            reviews = report.reviews
            validationIssues = report.validationIssues
            // The CLI can finish importing before FSEvents delivers the save.
            if external || !report.imported.isEmpty || !report.deletedNotes.isEmpty {
                NotificationCenter.default.post(name: .zettelVaultDidRefresh, object: db, userInfo: ["orgMirror": true])
            }
            if notifyEmacsClient && !report.exported.isEmpty {
                Task.detached(priority: .utility) {
                    for path in report.exported { Self.notify(root.appendingPathComponent(path)) }
                }
            }
        case .failure(let error): lastError = error.localizedDescription
        }
        if needsInventory || !changedFiles.isEmpty { schedule(changedFiles) }
    }

    nonisolated static func quoted(_ string: String) -> String {
        "\"" + string.replacingOccurrences(of: "\\", with: "\\\\")
            .replacingOccurrences(of: "\"", with: "\\\"").replacingOccurrences(of: "\n", with: "\\n") + "\""
    }

    nonisolated private static func notify(_ url: URL) {
        let paths = ["/opt/homebrew/bin", "/usr/local/bin", "/Applications/Emacs.app/Contents/MacOS/bin"]
            + (ProcessInfo.processInfo.environment["PATH"] ?? "").split(separator: ":").map(String.init)
        guard let client = paths.map({ $0 + "/emacsclient" }).first(where: FileManager.default.isExecutableFile) else { return }
        let process = Process()
        process.executableURL = URL(fileURLWithPath: client)
        process.arguments = ["--no-wait", "--eval", "(when (fboundp 'margin-graph-roam-on-external-change) (margin-graph-roam-on-external-change \(quoted(url.path))))"]
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        if (try? process.run()) != nil { process.waitUntilExit() }
    }
}

// Stream lifecycle and callbacks are serialized on this queue. The retained
// context contains just the callback, so it cannot form a cycle with the stream.
private final class OrgEvents: @unchecked Sendable {
    final class Callback {
        let receive: @Sendable (Set<URL>?) -> Void
        init(_ receive: @escaping @Sendable (Set<URL>?) -> Void) { self.receive = receive }
    }

    private let callback: Callback
    private let queue = DispatchQueue(label: "MarginGraph.OrgEvents", qos: .utility)
    private var stream: FSEventStreamRef?

    init(_ receive: @escaping @Sendable (Set<URL>?) -> Void) { callback = Callback(receive) }

    func start(_ root: URL, ready: @escaping @Sendable (Bool) -> Void) {
        queue.async { [self] in
            var context = FSEventStreamContext(version: 0, info: Unmanaged.passUnretained(callback).toOpaque(),
                retain: { UnsafeRawPointer(Unmanaged<Callback>.fromOpaque($0!).retain().toOpaque()) },
                release: { Unmanaged<Callback>.fromOpaque($0!).release() }, copyDescription: nil)
            let flags = kFSEventStreamCreateFlagFileEvents | kFSEventStreamCreateFlagIgnoreSelf | kFSEventStreamCreateFlagWatchRoot
            let handler: FSEventStreamCallback = { _, info, count, raw, flags, _ in
                guard let info else { return }
                let callback = Unmanaged<Callback>.fromOpaque(info).takeUnretainedValue()
                let paths = raw.assumingMemoryBound(to: UnsafePointer<CChar>.self)
                var files = Set<URL>()
                for index in 0..<count {
                    let flag = Int(flags[index])
                    if flag & (kFSEventStreamEventFlagMustScanSubDirs | kFSEventStreamEventFlagRootChanged) != 0 {
                        return callback.receive(nil)
                    }
                    let file = URL(fileURLWithPath: String(cString: paths[index]))
                    let directory = flag & kFSEventStreamEventFlagItemIsDir != 0
                    guard directory || ZettelOrgSyncEngine.isNoteFile(file) else { continue }
                    if directory || flag & (kFSEventStreamEventFlagItemRemoved | kFSEventStreamEventFlagItemRenamed) != 0 {
                        return callback.receive(nil)
                    }
                    files.insert(file)
                }
                if !files.isEmpty { callback.receive(files) }
            }
            guard let stream = FSEventStreamCreate(nil, handler, &context, [root.path] as CFArray,
                FSEventStreamEventId(kFSEventStreamEventIdSinceNow), 0.4, FSEventStreamCreateFlags(flags))
            else { return ready(false) }
            FSEventStreamSetDispatchQueue(stream, queue)
            self.stream = stream
            ready(FSEventStreamStart(stream))
        }
    }

    func stop() {
        queue.async { [self] in
            guard let stream else { return }
            FSEventStreamStop(stream)
            FSEventStreamInvalidate(stream)
            FSEventStreamRelease(stream)
            self.stream = nil
        }
    }
}
