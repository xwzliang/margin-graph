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
            throw CloudError.invalid("Unlock the Keychain to use OpenCloud.")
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
                throw CloudError.invalid("Could not disconnect the OpenCloud account.")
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

    func load() throws -> CloudLibrarySpace? {
        if FileManager.default.fileExists(atPath: file.path) {
            return try JSONDecoder().decode(CloudLibrarySpace.self, from: Data(contentsOf: file)).validated()
        }
        guard FileManager.default.fileExists(atPath: root.appendingPathComponent("subscriptions.json").path)
        else { return nil }
        try save(.legacyRoot)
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
        CloudSpaceDirectory(names: ["Reference", "testing"], hasLegacyObjects: true)
    }
    func createSpace(_ name: String) async throws {}
    func list() async throws -> Set<String> { [] }
    func get(_ key: String) async throws -> Data { throw CloudError.http(404) }
    // Keep the progress banner observable before this read-only fixture rejects writes.
    func put(_ data: Data, at key: String) async throws {
        try await Task.sleep(for: .seconds(5))
        throw CloudError.http(403)
    }
    func putFile(_ url: URL, at key: String) async throws { try await put(Data(), at: key) }
}
#endif

@MainActor @Observable
final class CloudController {
    private(set) var account: CloudAccount?
    private(set) var availableSpaces: [String] = []
    private(set) var hasLegacyRoot = false
    private(set) var boundSpace: CloudLibrarySpace?
    private(set) var localLibraryName = ""
    var choosingSpace = false
    var overview = CloudOverview()
    var presented = false
    var focus: CloudEntry?
    var file: URL?
    var error: String?
    var busy = false
    private(set) var progress: CloudSyncProgress?
    var lastSync: Date?
    @ObservationIgnored private var overviewTask: Task<Void, Never>?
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

    // An isolated fixture replaces both Keychain and network access.
    struct Fixture {
        let account: CloudAccount
        let support: URL
        let transport: (CloudLibrarySpace) -> any CloudDAV
    }
    private let fixture: Fixture?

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
        return try OpenCloud(account, space: space)
    }

    deinit { overviewTask?.cancel() }

    private func reset() {
        overviewTask?.cancel()
        session = UUID()
        engine = nil
        binding = nil
        boundSpace = nil
        choosingSpace = false
        account = nil
        availableSpaces = []
        hasLegacyRoot = false
        overview = CloudOverview()
        lastSync = nil
        progress = nil
        busy = false
        error = nil
    }

    func attach(database: Database?, libraryName: String, media: URL?, image: @escaping @Sendable (String) -> Data?,
                refresh: @escaping (URL?, Set<UUID>) -> Void) {
        self.refresh = refresh
        localLibraryName = libraryName
        guard database !== db else { return }
        reset()
        db = database
        self.media = media
        self.image = image
        presented = false
        focus = nil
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
        let space = try testSpace ?? binding.load()
        let service = try space.map { try makeEngine(value, binding: binding, space: $0) }
        if saveAccount, fixture == nil { try AccountStore.save(value) }
        account = value
        self.binding = binding
        install(service, space: space)
    }

    private func makeEngine(_ value: CloudAccount, binding: CloudBinding, space: CloudLibrarySpace) throws -> CloudSync {
        guard let db, let media else { throw CloudError.invalid("Open a library before connecting.") }
        let library = CloudLibrary(db: db, storage: try binding.storage(for: space), media: media, readImage: image)
        return try CloudSync(library: library, transport: transport(value, space: space))
    }

    private func install(_ service: CloudSync?, space: CloudLibrarySpace?) {
        overviewTask?.cancel()
        engine = service
        boundSpace = space
        overview = CloudOverview()
        lastSync = nil
        progress = nil
        choosingSpace = false
        error = nil
    }

    func show(_ item: CloudEntry? = nil, file: URL? = nil) {
        focus = item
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
            availableSpaces = directory.names
            hasLegacyRoot = directory.hasLegacyObjects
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

    func changeSpace() { choosingSpace = true }

    func refreshSpaces() async {
        guard let account, !busy else { return }
        let current = session
        busy = true
        defer { if current == session { busy = false } }
        do {
            let directory = try await transport(account).listSpaces()
            guard current == session else { return }
            availableSpaces = directory.names
            hasLegacyRoot = directory.hasLegacyObjects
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
        refresh?(url, overview.refreshedNotebooks)
    }

    enum Action { case sync, select(CloudID, URL?), stop(CloudID), remove(CloudID) }

    func run(_ action: Action = .sync) async {
        guard let engine, !busy, !(presented && choosingSpace) else { return }
        overviewTask?.cancel()
        busy = true
        // Buffer only the newest item while the UI is waiting for its next frame.
        let (events, sink) = AsyncStream<CloudSyncProgress>.makeStream(bufferingPolicy: .bufferingNewest(1))
        let report: @Sendable (CloudSyncProgress) -> Void = { sink.yield($0) }
        let display = Task {
            for await value in events {
                guard !Task.isCancelled, engine === self.engine else { return }
                progress = value
                do { try await Task.sleep(for: .milliseconds(100)) } catch { return }
            }
        }
        defer {
            sink.finish()
            display.cancel()
            if engine === self.engine { progress = nil; busy = false }
        }
        do {
            let result: CloudOverview
            switch action {
            case .select(let id, let file):
                guard !belongsToAnotherSpace(file) else {
                    throw CloudError.invalid("This bibliography belongs to another cloud library.")
                }
                try await engine.select(id, file: file?.standardizedFileURL == bibliography?.standardizedFileURL ? nil : file)
                result = try await engine.sync(progress: report)
            case .sync: result = try await engine.sync(progress: report)
            case .stop(let id): result = try await engine.stop(id)
            case .remove(let id): result = try await engine.removeDownload(id, progress: report)
            }
            guard engine === self.engine else { return }
            overview = result
            if case .stop = action {} else { lastSync = Date() }
            error = nil
            if result.changed { reload() }
        } catch {
            guard engine === self.engine else { return }
            let latest = try? await engine.overview()
            guard engine === self.engine else { return }
            if let latest { overview = latest }
            if !(error is CancellationError) { self.error = message(error) }
        }
    }
}

extension EnvironmentValues {
    @Entry var marginCloud: CloudController? = nil
}

struct CloudPresentation: ViewModifier {
    let controller: CloudController

    func body(content: Content) -> some View {
        content
            .disabled(controller.presented)
            .environment(\.marginCloud, controller)
            .overlay {
                if controller.presented {
                    GeometryReader { geometry in
                        ZStack {
                            Color.black.opacity(0.25).ignoresSafeArea()
                                .onTapGesture { controller.presented = false }
                            CloudPanel(controller: controller)
                                .frame(width: min(560, max(1, geometry.size.width - 24)),
                                       height: min(620, max(1, geometry.size.height - 24)))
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
    let refresh: (URL?, Set<UUID>) -> Void
    @State private var controller = CloudController()

    func body(content: Content) -> some View {
        content.modifier(CloudPresentation(controller: controller))
            .task(id: "\(db.map { ObjectIdentifier($0) }.debugDescription)-\(paused)-\(libraryName)") {
                controller.attach(database: db, libraryName: libraryName, media: media, image: image, refresh: refresh)
                guard !paused else { return }
                while !Task.isCancelled {
                    await controller.run()
                    do { try await Task.sleep(for: .seconds(30)) } catch { return }
                }
            }
    }
}

public extension View {
    func cloudLibrary(_ database: Database?, libraryName: String, media: URL?, paused: Bool,
                      image: @escaping @Sendable (String) -> Data? = { _ in nil },
                      refresh: @escaping (URL?, Set<UUID>) -> Void) -> some View {
        modifier(CloudHost(db: database, libraryName: libraryName, media: media, paused: paused, image: image, refresh: refresh))
    }
}
#endif
