import Foundation
import CryptoKit
import Security

enum CloudError: LocalizedError {
    case invalid(String)
    case http(Int)
    case changed
    static func changedBecause(_ reason: String) -> CloudError {
        #if DEBUG
        .invalid("The library changed during sync (\(reason)). Local edits are safe. Sync again to include them.")
        #else
        .changed
        #endif
    }
    var errorDescription: String? {
        switch self {
        case .invalid(let reason): reason
        case .http(401), .http(403): "Check the sync server username, credentials and permissions."
        case .http(let status): "Sync server returned HTTP \(status). The local copy has been kept."
        case .changed: "The library changed during sync. Local edits are safe. Sync again to include them."
        }
    }
}

extension Data {
    var cloudDigest: String { SHA256.hash(data: self).map { String(format: "%02x", $0) }.joined() }
}

enum CloudAssetSource: Equatable, Sendable {
    case data(Data)
    case file(URL)

    func digest() throws -> String {
        switch self {
        case .data(let bytes): return bytes.cloudDigest
        case .file(let url):
            let handle = try FileHandle(forReadingFrom: url)
            defer { try? handle.close() }
            var hash = SHA256()
            while true {
                try Task.checkCancellation()
                let chunk = try autoreleasepool { try handle.read(upToCount: 1 << 20) }
                guard let chunk, !chunk.isEmpty else { break }
                hash.update(data: chunk)
            }
            return hash.finalize().map { String(format: "%02x", $0) }.joined()
        }
    }
}

public struct CloudAccount: Codable, Equatable, Sendable {
    public enum Backend: String, Codable, Sendable {
        case openCloud
        case couchS3
    }

    public var backend: Backend?
    public var folder: String
    public var username: String
    public var token: String
    public var fingerprint: String
    public var s3AccessKey: String?
    public var s3SecretKey: String?
    public var s3Bucket: String?
    public var s3Region: String?

    public init(
        folder: String,
        username: String,
        token: String,
        fingerprint: String = "",
        backend: Backend? = nil,
        s3AccessKey: String? = nil,
        s3SecretKey: String? = nil,
        s3Bucket: String? = nil,
        s3Region: String? = nil
    ) {
        self.backend = backend
        self.folder = folder
        self.username = username
        self.token = token
        self.fingerprint = fingerprint
        self.s3AccessKey = s3AccessKey
        self.s3SecretKey = s3SecretKey
        self.s3Bucket = s3Bucket
        self.s3Region = s3Region
    }

    public var effectiveBackend: Backend { backend ?? .openCloud }

    var identity: String {
        switch effectiveBackend {
        case .openCloud:
            return Data((folder + "\n" + username).utf8).cloudDigest
        case .couchS3:
            let bucket = s3Bucket ?? ""
            return Data(("couchS3\n" + folder + "\n" + username + "\n" + bucket).utf8).cloudDigest
        }
    }
    var pin: String { fingerprint.lowercased().filter { !$0.isWhitespace && $0 != ":" } }

    func validatedURL() throws -> URL {
        guard let url = URL(string: folder), url.scheme == "https", url.host != nil,
              url.query == nil, url.fragment == nil, url.user == nil, url.password == nil,
              !username.isEmpty, !username.contains(":"), !token.isEmpty,
              pin.isEmpty || (pin.count == 64 && pin.allSatisfy(\.isHexDigit)) else {
            throw CloudError.invalid(
                effectiveBackend == .couchS3
                    ? "Enter an HTTPS sync server URL, username, password, and optional SHA-256 certificate fingerprint."
                    : "Enter an HTTPS WebDAV folder, username and app token. A certificate fingerprint must be SHA-256."
            )
        }
        if effectiveBackend == .couchS3 {
            guard let key = s3AccessKey, !key.isEmpty,
                  let secret = s3SecretKey, !secret.isEmpty,
                  let bucket = s3Bucket, !bucket.isEmpty else {
                throw CloudError.invalid("Enter Garage S3 access key, secret key, and bucket name.")
            }
        }
        return url
    }
}

enum CloudLibrarySpace: Codable, Hashable, Sendable {
    case named(String)
    case legacyRoot

    var title: String {
        switch self {
        case .named(let name): name
        case .legacyRoot: "Root (Legacy)"
        }
    }

    static func validatedName(_ raw: String) throws -> String {
        let name = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty, name.count <= 64, !name.hasPrefix("."), !name.contains(".."),
              !name.lowercased().hasPrefix("mg1-"),
              raw.rangeOfCharacter(from: .controlCharacters.union(CharacterSet(charactersIn: "/\\:"))) == nil else {
            throw CloudError.invalid("Use 1–64 characters. Avoid /, \\, :, .., control characters and names starting with . or mg1-.")
        }
        return name
    }

    static func suggestedName(from localLibraryName: String) -> String {
        if let valid = try? validatedName(localLibraryName) { return valid }
        let parts = localLibraryName.components(separatedBy: .controlCharacters.union(CharacterSet(charactersIn: "/\\:.")))
        var name = parts.map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }.joined(separator: "-")
        if name.lowercased().hasPrefix("mg1-") { name = "Library-" + name }
        return (try? validatedName(String(name.prefix(64)))) ?? "Library"
    }

    func validated() throws -> Self {
        switch self {
        case .legacyRoot: .legacyRoot
        case .named(let name): .named(try Self.validatedName(name))
        }
    }
}

struct CloudSpaceDirectory: Equatable, Sendable {
    var names: [String] = []
    var hasLegacyObjects = false
}

protocol CloudTransport: Sendable {
    func list() async throws -> Set<String>
    func get(_ key: String) async throws -> Data
    func put(_ data: Data, at key: String) async throws
    func putFile(_ url: URL, at key: String) async throws
    func downloadFile(at key: String, to destination: URL) async throws
    func verifyDigest(_ digest: String, at key: String) async throws -> Bool
}

extension CloudTransport {
    // Small in-memory transports need only implement get and put.
    func putFile(_ url: URL, at key: String) async throws {
        try await put(Data(contentsOf: url), at: key)
    }

    func downloadFile(at key: String, to destination: URL) async throws {
        try await get(key).write(to: destination, options: .withoutOverwriting)
    }

    func verifyDigest(_ digest: String, at key: String) async throws -> Bool {
        let file = URL.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: file) }
        try await downloadFile(at: key, to: file)
        return try CloudAssetSource.file(file).digest() == digest
    }
}

// An optional, explicitly configured pin is scoped to this session and its exact host.
// Never forward the app token through redirects, even to another HTTPS location.
final class CloudTLS: NSObject, URLSessionDataDelegate, @unchecked Sendable {
    private final class DigestStream {
        var hasher = SHA256()
        var statusCode = 0
        var continuation: CheckedContinuation<(Int, String), Error>?
    }

    let host: String
    let pin: String
    private let lock = NSLock()
    private var streams: [Int: DigestStream] = [:]

    init(host: String, pin: String) { self.host = host; self.pin = pin }

    func streamDigest(session: URLSession, request: URLRequest) async throws -> (Int, String) {
        let task = session.dataTask(with: request)
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                let stream = DigestStream()
                stream.continuation = continuation
                lock.lock()
                streams[task.taskIdentifier] = stream
                lock.unlock()
                task.resume()
            }
        } onCancel: {
            task.cancel()
        }
    }

    func urlSession(_ session: URLSession, task: URLSessionTask,
                    willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest) async -> URLRequest? { nil }

    func urlSession(_ session: URLSession, didReceive challenge: URLAuthenticationChallenge)
        async -> (URLSession.AuthChallengeDisposition, URLCredential?) {
        let space = challenge.protectionSpace
        guard space.authenticationMethod == NSURLAuthenticationMethodServerTrust else {
            return (.performDefaultHandling, nil)
        }
        guard !pin.isEmpty else { return (.performDefaultHandling, nil) }
        guard space.host == host, let trust = space.serverTrust,
              let leaf = (SecTrustCopyCertificateChain(trust) as? [SecCertificate])?.first,
              (SecCertificateCopyData(leaf) as Data).cloudDigest == pin,
              SecTrustSetAnchorCertificates(trust, [leaf] as CFArray) == errSecSuccess,
              SecTrustEvaluateWithError(trust, nil) else { return (.cancelAuthenticationChallenge, nil) }
        return (.useCredential, URLCredential(trust: trust))
    }

    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask,
                    didReceive response: URLResponse,
                    completionHandler: @escaping (URLSession.ResponseDisposition) -> Void) {
        let status = (response as? HTTPURLResponse)?.statusCode ?? 0
        lock.lock()
        if let stream = streams[dataTask.taskIdentifier] {
            stream.statusCode = status
        }
        lock.unlock()
        completionHandler(.allow)
    }

    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive data: Data) {
        lock.lock()
        if let stream = streams[dataTask.taskIdentifier], stream.statusCode == 200 {
            stream.hasher.update(data: data)
        }
        lock.unlock()
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        lock.lock()
        let stream = streams.removeValue(forKey: task.taskIdentifier)
        lock.unlock()
        guard let stream, let continuation = stream.continuation else { return }
        stream.continuation = nil
        if let error {
            continuation.resume(throwing: error)
        } else {
            let digest = stream.statusCode == 200
                ? stream.hasher.finalize().map { String(format: "%02x", $0) }.joined()
                : ""
            continuation.resume(returning: (stream.statusCode, digest))
        }
    }
}

protocol CloudDAV: CloudTransport {
    func listSpaces() async throws -> CloudSpaceDirectory
    func createSpace(_ name: String) async throws
}

final class OpenCloud: CloudDAV {
    @TaskLocal static var restrictCellular = false
    private let session: URLSession
    private let delegate: CloudTLS
    private let root: URL
    private let folder: URL
    private let auth: String

    init(_ account: CloudAccount, space: CloudLibrarySpace = .legacyRoot) throws {
        let url = try account.validatedURL()
        root = url.hasDirectoryPath ? url : url.appendingPathComponent("", isDirectory: false)
        switch try space.validated() {
        case .legacyRoot: folder = root
        case .named(let name): folder = root.appendingPathComponent(name, isDirectory: true)
        }
        auth = "Basic " + Data((account.username + ":" + account.token).utf8).base64EncodedString()
        let config = URLSessionConfiguration.ephemeral
        config.urlCache = nil
        config.urlCredentialStorage = nil
        config.httpShouldSetCookies = false
        config.timeoutIntervalForRequest = 300
        config.timeoutIntervalForResource = 3600
        let tls = CloudTLS(host: root.host ?? "", pin: account.pin)
        delegate = tls
        session = URLSession(configuration: config, delegate: tls, delegateQueue: nil)
    }

    deinit { session.finishTasksAndInvalidate() }

    /// OpenCloud can acknowledge PUT before a large CIFS blob finishes asynchronous
    /// post-processing, returning HTTP 425 Too Early for tens of seconds on multi-GB files.
    static func retryDelayMilliseconds(status: Int, attempt: Int) -> Int? {
        if status == 425 {
            guard attempt < 120 else { return nil }
            return min(3_000, 150 << min(attempt, 5))
        }
        guard attempt < 6, [423, 429, 502, 503, 504].contains(status) else { return nil }
        return 150 << attempt
    }

    private func send(_ method: String, to url: URL, upload: CloudAssetSource? = nil,
                      download: URL? = nil) async throws -> Data {
        var request = URLRequest(url: url)
        request.httpMethod = method
        #if os(iOS)
        if OpenCloud.restrictCellular { request.allowsCellularAccess = false }
        #endif
        request.setValue(auth, forHTTPHeaderField: "Authorization")
        if method == "PROPFIND" {
            request.setValue("1", forHTTPHeaderField: "Depth")
            request.setValue("application/xml", forHTTPHeaderField: "Content-Type")
            request.httpBody = Data(#"<propfind xmlns="DAV:"><prop><resourcetype/></prop></propfind>"#.utf8)
        }
        if upload != nil { request.setValue("application/octet-stream", forHTTPHeaderField: "Content-Type") }
        var retry = 0
        var networkRetries = 0
        while true {
            try Task.checkCancellation()
            do {
                let result: (Data, URLResponse)
                switch upload {
                case .data(let bytes): result = try await session.upload(for: request, from: bytes)
                case .file(let file): result = try await session.upload(for: request, fromFile: file)
                case nil:
                    if let download {
                        let (temp, response) = try await session.download(for: request)
                        defer { try? FileManager.default.removeItem(at: temp) }
                        if (response as? HTTPURLResponse)?.statusCode == 200 {
                            try FileManager.default.moveItem(at: temp, to: download)
                        }
                        result = (Data(), response)
                    } else {
                        result = try await session.data(for: request)
                    }
                }
                let status = (result.1 as? HTTPURLResponse)?.statusCode ?? 0
                if (method == "PROPFIND" && status == 207) || (method == "GET" && status == 200)
                    || (method == "MKCOL" && [200, 201, 204, 405].contains(status))
                    || (method == "PUT" && [200, 201, 204].contains(status)) { return result.0 }
                guard let delayMs = Self.retryDelayMilliseconds(status: status, attempt: retry) else {
                    throw CloudError.http(status)
                }
                retry += 1
                try await Task.sleep(for: .milliseconds(delayMs))
            } catch let error as URLError {
                guard networkRetries < 6, [.timedOut, .networkConnectionLost, .notConnectedToInternet,
                                           .cannotFindHost, .cannotConnectToHost, .dnsLookupFailed].contains(error.code)
                else { throw error }
                let delayMs = 150 << networkRetries
                networkRetries += 1
                try await Task.sleep(for: .milliseconds(delayMs))
            }
        }
    }

    func verifyDigest(_ digest: String, at key: String) async throws -> Bool {
        var request = URLRequest(url: try object(key))
        request.httpMethod = "GET"
        #if os(iOS)
        if OpenCloud.restrictCellular { request.allowsCellularAccess = false }
        #endif
        request.setValue(auth, forHTTPHeaderField: "Authorization")
        var retry = 0
        var networkRetries = 0
        while true {
            try Task.checkCancellation()
            do {
                let (status, actual) = try await delegate.streamDigest(session: session, request: request)
                if status == 200 { return actual == digest }
                guard let delayMs = Self.retryDelayMilliseconds(status: status, attempt: retry) else {
                    throw CloudError.http(status)
                }
                retry += 1
                try await Task.sleep(for: .milliseconds(delayMs))
            } catch let error as URLError {
                guard networkRetries < 6, [.timedOut, .networkConnectionLost, .notConnectedToInternet,
                                           .cannotFindHost, .cannotConnectToHost, .dnsLookupFailed].contains(error.code)
                else { throw error }
                let delayMs = 150 << networkRetries
                networkRetries += 1
                try await Task.sleep(for: .milliseconds(delayMs))
            }
        }
    }

    func listSpaces() async throws -> CloudSpaceDirectory {
        try await listing(at: root).directory
    }

    func createSpace(_ name: String) async throws {
        let url = root.appendingPathComponent(try CloudLibrarySpace.validatedName(name), isDirectory: true)
        _ = try await send("MKCOL", to: url)
    }

    func list() async throws -> Set<String> { try await listing(at: folder).files }

    private func listing(at url: URL) async throws -> Listing {
        try Listing(data: await send("PROPFIND", to: url), folder: url)
    }

    private func object(_ key: String) throws -> URL {
        try CloudLibrary.checkName(key)
        return folder.appendingPathComponent(key, isDirectory: false)
    }

    func get(_ key: String) async throws -> Data { try await send("GET", to: object(key)) }
    func put(_ data: Data, at key: String) async throws { _ = try await send("PUT", to: object(key), upload: .data(data)) }
    func putFile(_ url: URL, at key: String) async throws {
        _ = try await send("PUT", to: object(key), upload: .file(url))
    }
    func downloadFile(at key: String, to destination: URL) async throws {
        _ = try await send("GET", to: object(key), download: destination)
    }

    // A response can contain several propstats and even nested hrefs (e.g. owner).
    // Only the response's own href and successful resource type describe its child.
    final class Listing: NSObject, XMLParserDelegate {
        private(set) var files = Set<String>()
        private var folders = Set<String>()
        private let folder: URL
        private var path: [String] = []
        private var multistatus = false
        private var href = ""
        private var status = ""
        private var collection = false
        private var resourceType = false
        private var typeIsCollection: Bool?

        var directory: CloudSpaceDirectory {
            let names = folders.sorted {
                let order = $0.caseInsensitiveCompare($1)
                return order == .orderedSame ? $0 < $1 : order == .orderedAscending
            }
            return CloudSpaceDirectory(names: names, hasLegacyObjects: files.contains { $0.hasPrefix("mg1-") })
        }

        init(data: Data, folder: URL) throws {
            self.folder = folder
            super.init()
            let parser = XMLParser(data: data)
            parser.shouldProcessNamespaces = true
            parser.delegate = self
            guard parser.parse(), multistatus else { throw CloudError.invalid("Expected a WebDAV folder listing.") }
        }

        func parser(_ parser: XMLParser, didStartElement name: String, namespaceURI: String?,
                    qualifiedName: String?, attributes: [String: String]) {
            path.append(namespaceURI == "DAV:" ? name : "")
            switch path {
            case ["multistatus"]: multistatus = true
            case ["multistatus", "response"]:
                href = ""
                typeIsCollection = nil
            case ["multistatus", "response", "propstat"]:
                status = ""
                collection = false
                resourceType = false
            case ["multistatus", "response", "propstat", "prop", "resourcetype"]: resourceType = true
            case ["multistatus", "response", "propstat", "prop", "resourcetype", "collection"]: collection = true
            default: break
            }
        }

        func parser(_ parser: XMLParser, foundCharacters string: String) {
            switch path {
            case ["multistatus", "response", "href"]: href += string
            case ["multistatus", "response", "propstat", "status"]: status += string
            default: break
            }
        }

        func parser(_ parser: XMLParser, didEndElement name: String, namespaceURI: String?, qualifiedName: String?) {
            defer { path.removeLast() }
            switch path {
            case ["multistatus", "response", "propstat"]:
                if resourceType, status.isEmpty || status.split(separator: " ").dropFirst().first == "200" {
                    typeIsCollection = collection
                }
            case ["multistatus", "response"]: addChild()
            default: break
            }
        }

        private func addChild() {
            guard let typeIsCollection,
                  let url = URL(string: href.trimmingCharacters(in: .whitespacesAndNewlines), relativeTo: folder)?.absoluteURL,
                  url.query == nil, url.fragment == nil else { return }
            // Split before decoding so %2F cannot turn a nested path into a sibling.
            let parts = url.path(percentEncoded: true).split(separator: "/")
            let parent = folder.path(percentEncoded: true).split(separator: "/")
            guard parts.count == parent.count + 1,
                  zip(parts, parent).allSatisfy({ $0.removingPercentEncoding == $1.removingPercentEncoding }),
                  let name = parts.last?.removingPercentEncoding else { return }
            if typeIsCollection {
                if (try? CloudLibrarySpace.validatedName(name)) == name { folders.insert(name) }
            } else if !url.hasDirectoryPath, (try? CloudLibrary.checkName(name)) != nil {
                files.insert(name)
            }
        }
    }
}
