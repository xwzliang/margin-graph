import Foundation
import Network
import Observation

// Preserve the ordinary catalog refresh cadence. The optional fast path
// coalesces local commits and only runs after a quiet editing interval.
@MainActor @Observable
final class CloudAutomation {
    private(set) var enabled = false
    private(set) var wifiOnly = false
    private(set) var wifi = false
    private(set) var lastSync: Date?
    private(set) var events: [Event] = []
    private(set) var integrity: String?

    struct Event: Identifiable {
        let id = UUID()
        let date = Date()
        let message: String
    }

    @ObservationIgnored private var key: String?
    @ObservationIgnored private var defaults: UserDefaults?
    @ObservationIgnored private var generation = UUID()
    @ObservationIgnored private var observer: Task<Void, Never>?
    @ObservationIgnored private var pending: Task<Void, Never>?
    @ObservationIgnored private var active: Task<Void, Never>?
    @ObservationIgnored private var network: NWPathMonitor?
    @ObservationIgnored private var quietAfter = ContinuousClock.now
    @ObservationIgnored private var watching = false
    @ObservationIgnored private weak var db: Database?
    @ObservationIgnored private var check: (@MainActor () async -> Void)?
    let delay: Duration

    init(delay: Duration = .seconds(2)) { self.delay = delay }

    deinit {
        observer?.cancel()
        pending?.cancel()
        active?.cancel()
        network?.cancel()
    }

    // iOS can relocate Application Support on upgrade. CloudBinding already
    // scopes the suffix by account, database identity and selected space.
    static func preferenceKey(_ url: URL) -> String {
        let path = url.standardizedFileURL.path
        let suffix = path.range(of: "/MarginGraph/Cloud/", options: .backwards)
            .map { String(path[$0.upperBound...]) } ?? path
        return "CloudAutomation." + Data(suffix.utf8).cloudDigest
    }

    func bind(database: Database?, storage: URL?, persistent: Bool = true,
              check: @escaping @MainActor () async -> Void) {
        stop()
        db = database
        self.check = check
        events = []
        integrity = nil
        key = storage.map { Self.preferenceKey($0) }
        defaults = persistent ? .standard : nil
        enabled = key.flatMap { defaults?.bool(forKey: $0 + ".enabled") } ?? false
        wifiOnly = key.flatMap { defaults?.bool(forKey: $0 + ".wifiOnly") } ?? false
        lastSync = key.flatMap { defaults?.object(forKey: $0 + ".lastSync") as? Date }
        start()
    }

    func configure(enabled: Bool, wifiOnly: Bool) {
        guard let key else { return }
        stop()
        self.enabled = enabled
        self.wifiOnly = wifiOnly
        defaults?.set(enabled, forKey: key + ".enabled")
        defaults?.set(wifiOnly, forKey: key + ".wifiOnly")
        start()
        if enabled { changed() }
    }

    func record(_ message: String, success: Bool = false) {
        events.insert(Event(message: message), at: 0)
        events = Array(events.prefix(12))
        if success, let key {
            lastSync = Date()
            defaults?.set(lastSync, forKey: key + ".lastSync")
        }
    }

    func verified(_ message: String) {
        integrity = message
        record("Local check finished")
    }

    func watch(_ value: Bool) {
        watching = value
        if value { start() } else { stop() }
    }

    private func stop() {
        generation = UUID()
        observer?.cancel()
        observer = nil
        pending?.cancel()
        pending = nil
        active?.cancel()
        active = nil
        network?.cancel()
        network = nil
        wifi = false
    }

    private func start() {
        guard watching, let db, key != nil else { return }
        let token = generation
        #if os(iOS)
        if wifiOnly, network == nil {
            let monitor = NWPathMonitor()
            network = monitor
            monitor.pathUpdateHandler = { [weak self] path in
                let available = path.status == .satisfied && path.usesInterfaceType(.wifi)
                Task { @MainActor in
                    guard let self, self.generation == token else { return }
                    self.wifi = available
                    if !available { self.active?.cancel() }
                    else if self.enabled { self.changed() }
                }
            }
            monitor.start(queue: DispatchQueue(label: "MarginGraph.Cloud.WiFi", qos: .utility))
        }
        #endif
        guard enabled, observer == nil else { return }
        let commits = db.localCommits()
        observer = Task { [weak self] in
            for await _ in commits {
                guard !Task.isCancelled, let self, generation == token else { return }
                changed()
            }
        }
    }

    func typing() {
        quietAfter = .now.advanced(by: delay)
        let interrupted = active != nil
        active?.cancel()
        if interrupted || pending != nil { changed() }
    }

    func changed() {
        guard enabled, watching else { return }
        quietAfter = .now.advanced(by: delay)
        pending?.cancel()
        let token = generation
        pending = Task { [weak self, delay] in
            do { try await Task.sleep(for: delay) } catch { return }
            guard let self, !Task.isCancelled, generation == token else { return }
            pending = nil
            await run()
        }
    }

    func powerChanged() {
        if ProcessInfo.processInfo.isLowPowerModeEnabled { active?.cancel() }
        else { changed() }
    }

    static func allowed(lowPower: Bool, wifiOnly: Bool, wifi: Bool, quiet: Bool) -> Bool {
        quiet && !lowPower && (!wifiOnly || wifi)
    }

    func run() async {
        guard key != nil, !Task.isCancelled, active == nil, let check,
              Self.allowed(lowPower: ProcessInfo.processInfo.isLowPowerModeEnabled, wifiOnly: wifiOnly,
                           wifi: wifi, quiet: .now >= quietAfter) else { return }
        let token = generation
        let task = Task(priority: .utility) {
            guard !Task.isCancelled else { return }
            await OpenCloud.$restrictCellular.withValue(wifiOnly) { await check() }
        }
        active = task
        await withTaskCancellationHandler { await task.value } onCancel: { task.cancel() }
        if token == generation { active = nil }
    }
}
