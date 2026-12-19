import SwiftUI
import Security

public extension Notification.Name {
    /// Posted on the main actor after a committed vault refresh, with its Database as object.
    static let zettelVaultDidRefresh = Notification.Name("MarginGraph.zettelVaultDidRefresh")
}

private enum AccountStore {
    static var query: [String: Any] {
        [kSecClass as String: kSecClassGenericPassword,
         kSecAttrService as String: (Bundle.main.bundleIdentifier ?? "MarginGraph") + ".OpenCloud",
         kSecAttrAccount as String: "WebDAV"]
    }

    static func load() throws -> CloudAccount? {
        var request = query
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

@MainActor @Observable
final class CloudController {
    var account: CloudAccount?
    var overview = CloudOverview()
    var presented = false
    var focus: CloudEntry?
    var file: URL?
    var error: String?
    var busy = false
    var lastSync: Date?
    private var engine: CloudSync?
    private var db: Database?
    private var media: URL?
    private var image: @Sendable (String) -> Data? = { _ in nil }
    private var refresh: ((URL?, Set<UUID>) -> Void)?
    private var bibliography: URL?

    func attach(database: Database?, media: URL?, image: @escaping @Sendable (String) -> Data?,
                refresh: @escaping (URL?, Set<UUID>) -> Void) {
        self.refresh = refresh
        guard database !== db else { return }
        db = database
        self.media = media
        self.image = image
        engine = nil
        overview = CloudOverview()
        lastSync = nil
        busy = false
        error = nil
        presented = false
        guard let database else { return }
        #if DEBUG && os(iOS)
        guard !database.isInMemory || LibraryStorage.current.isolated else { return }
        #else
        guard !database.isInMemory else { return }
        #endif
        do {
            #if DEBUG && os(iOS)
            if LibraryStorage.current.isolated {
                // Isolated UI tests never access a user's Keychain or library.
                account = nil
                #if targetEnvironment(simulator)
                if CommandLine.arguments.contains("-cloudStudyTest") {
                    let file = URL.cachesDirectory.appendingPathComponent("CloudStudyTest.json")
                    account = try JSONDecoder().decode(CloudAccount.self, from: Data(contentsOf: file))
                }
                #endif
            } else {
                account = try AccountStore.load()
            }
            #else
            account = try AccountStore.load()
            #endif
            if let account { engine = try makeEngine(account) }
        } catch {
            // Retry Keychain access on activation after a locked background launch.
            db = nil
            self.error = message(error)
        }
    }

    private func makeEngine(_ account: CloudAccount) throws -> CloudSync {
        guard let db, let media else { throw CloudError.invalid("Open a library before connecting.") }
        let transport = try OpenCloud(account)
        #if os(iOS)
        let identifier = URL(fileURLWithPath: db.path).deletingLastPathComponent().lastPathComponent
        #else
        let identifier = db.path
        #endif
        #if os(iOS)
        let support = LibraryStorage.current.directory
        #else
        let support = URL.applicationSupportDirectory
        #endif
        let root = support.appendingPathComponent("MarginGraph/Cloud")
            .appendingPathComponent(account.identity).appendingPathComponent(Data(identifier.utf8).cloudDigest)
        bibliography = root.appendingPathComponent("OpenCloud.bib")
        return try CloudSync(library: CloudLibrary(db: db, storage: root, media: media, readImage: image),
                             transport: transport)
    }

    func show(_ item: CloudEntry? = nil, file: URL? = nil) {
        focus = item
        self.file = file
        presented = true
        if let engine, !busy {
            Task {
                do {
                    let initial = try await engine.overview()
                    if self.engine === engine, !busy { overview = initial }
                } catch { self.error = message(error) }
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
        let current = db
        error = nil
        busy = true
        defer { if current === db { busy = false } }
        do {
            let service = try makeEngine(value)
            let initial = try await service.sync()
            guard current === db else { return }
            try AccountStore.save(value)
            account = value
            engine = service
            overview = initial
            lastSync = Date()
            error = nil
            if initial.changed { reload() }
        } catch { self.error = message(error) }
    }

    func disconnect() {
        guard !busy else { return }
        do {
            try AccountStore.save(nil)
            engine = nil
            overview = CloudOverview()
            lastSync = nil
            account = nil
            error = nil
        } catch { self.error = message(error) }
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
        guard let engine, !busy else { return }
        busy = true
        defer { if engine === self.engine { busy = false } }
        do {
            let result: CloudOverview
            switch action {
            case .select(let id, let file):
                try await engine.select(id, file: file)
                result = try await engine.sync()
            case .sync: result = try await engine.sync()
            case .stop(let id): result = try await engine.stop(id)
            case .remove(let id): result = try await engine.removeDownload(id)
            }
            guard engine === self.engine else { return }
            overview = result
            if case .stop = action {} else { lastSync = Date() }
            error = nil
            if result.changed { reload() }
        } catch {
            guard engine === self.engine else { return }
            if let latest = try? await engine.overview() { overview = latest }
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
    let media: URL?
    let paused: Bool
    let image: @Sendable (String) -> Data?
    let refresh: (URL?, Set<UUID>) -> Void
    @State private var controller = CloudController()

    func body(content: Content) -> some View {
        content.modifier(CloudPresentation(controller: controller))
            .task(id: "\(db.map { ObjectIdentifier($0) }.debugDescription)-\(paused)") {
                controller.attach(database: db, media: media, image: image, refresh: refresh)
                guard !paused else { return }
                while !Task.isCancelled {
                    await controller.run()
                    do { try await Task.sleep(for: .seconds(30)) } catch { return }
                }
            }
    }
}

public extension View {
    func cloudLibrary(_ database: Database?, media: URL?, paused: Bool,
                      image: @escaping @Sendable (String) -> Data? = { _ in nil },
                      refresh: @escaping (URL?, Set<UUID>) -> Void) -> some View {
        modifier(CloudHost(db: database, media: media, paused: paused, image: image, refresh: refresh))
    }
}
#endif
