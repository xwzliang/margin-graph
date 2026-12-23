import CryptoKit
import Foundation

struct CloudRemoteDoc: Equatable, Sendable {
    let id: CloudID
    let rev: String
    let entry: CloudEntry
    let automergeBytes: Data?
}

struct CloudDeltaBatch: Sendable {
    let docs: [CloudID: CloudRemoteDoc]
    let lastSeq: String
    let isFullSnapshot: Bool
}

enum DeltaTransportError: Error {
    case conflict
}

protocol DeltaCloudTransport: CloudDAV {
    func fetchChanges(since seq: String?) async throws -> CloudDeltaBatch
    func getDoc(_ id: CloudID) async throws -> CloudRemoteDoc?
    func putDoc(_ id: CloudID, entry: CloudEntry, automergeBytes: Data?, rev: String?) async throws -> String
    func deleteDoc(_ id: CloudID, entry: CloudEntry, rev: String?) async throws -> String
    func assetExists(_ digest: String) async throws -> Bool
    func waitForChanges(since seq: String, timeoutSeconds: Int) async throws -> Bool
}

// MARK: - CouchDB Database Naming

enum CouchSpaceNaming {
    private static let plainPrefix = "mg_"
    private static let hexPrefix = "mgx_"

    static func databaseName(for space: CloudLibrarySpace) throws -> String {
        let name: String
        switch try space.validated() {
        case .legacyRoot: name = "root"
        case .named(let value): name = value
        }
        let isSimple = !name.isEmpty && name.allSatisfy {
            ($0 >= "a" && $0 <= "z") || ($0 >= "0" && $0 <= "9") || $0 == "_" || $0 == "-"
        }
        if isSimple { return plainPrefix + name }
        let hex = Data(name.utf8).map { String(format: "%02x", $0) }.joined()
        return hexPrefix + hex
    }

    static func spaceName(from databaseName: String) -> String? {
        if databaseName.hasPrefix(plainPrefix) {
            let value = String(databaseName.dropFirst(plainPrefix.count))
            return value.isEmpty ? nil : value
        }
        if databaseName.hasPrefix(hexPrefix) {
            let hex = String(databaseName.dropFirst(hexPrefix.count))
            guard hex.count % 2 == 0, !hex.isEmpty else { return nil }
            var bytes = Data()
            var index = hex.startIndex
            while index < hex.endIndex {
                let next = hex.index(index, offsetBy: 2)
                guard let byte = UInt8(hex[index..<next], radix: 16) else { return nil }
                bytes.append(byte)
                index = next
            }
            return String(data: bytes, encoding: .utf8)
        }
        return nil
    }
}

// MARK: - Garage S3 (AWS Signature Version 4)

struct GarageS3Signer: Sendable {
    static let emptyPayloadHash = "e3b0c44298fc1c149afbf4c8996fb92427ae41e4649b934ca495991b7852b855"

    let accessKey: String
    let secretKey: String
    let region: String

    func sign(
        _ request: inout URLRequest,
        method: String,
        canonicalURI: String,
        canonicalQuery: String = "",
        payloadHash: String,
        now: Date = Date()
    ) {
        guard let url = request.url, let host = url.host else { return }
        let hostHeader = url.port.map { "\(host):\($0)" } ?? host
        let amzDate = Self.amzDateString(now)
        let dateStamp = String(amzDate.prefix(8))
        let signedHeaders = "host;x-amz-content-sha256;x-amz-date"

        let canonicalHeaders =
            "host:\(hostHeader)\n" +
            "x-amz-content-sha256:\(payloadHash)\n" +
            "x-amz-date:\(amzDate)\n"

        let canonicalRequest =
            "\(method)\n" +
            "\(canonicalURI)\n" +
            "\(canonicalQuery)\n" +
            "\(canonicalHeaders)\n" +
            "\(signedHeaders)\n" +
            "\(payloadHash)"

        let scope = "\(dateStamp)/\(region)/s3/aws4_request"
        let canonicalHash = Data(canonicalRequest.utf8).cloudDigest
        let stringToSign = "AWS4-HMAC-SHA256\n\(amzDate)\n\(scope)\n\(canonicalHash)"

        let kDate = hmac(key: Data(("AWS4" + secretKey).utf8), message: dateStamp)
        let kRegion = hmac(key: kDate, message: region)
        let kService = hmac(key: kRegion, message: "s3")
        let kSigning = hmac(key: kService, message: "aws4_request")
        let signature = hmac(key: kSigning, message: stringToSign)
            .map { String(format: "%02x", $0) }.joined()

        request.httpMethod = method
        request.setValue(hostHeader, forHTTPHeaderField: "Host")
        request.setValue(amzDate, forHTTPHeaderField: "x-amz-date")
        request.setValue(payloadHash, forHTTPHeaderField: "x-amz-content-sha256")
        request.setValue(
            "AWS4-HMAC-SHA256 Credential=\(accessKey)/\(scope), SignedHeaders=\(signedHeaders), Signature=\(signature)",
            forHTTPHeaderField: "Authorization"
        )
    }

    private func hmac(key: Data, message: String) -> Data {
        let code = HMAC<SHA256>.authenticationCode(for: Data(message.utf8), using: SymmetricKey(data: key))
        return Data(code)
    }

    private static func amzDateString(_ date: Date) -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = TimeZone(secondsFromGMT: 0)
        formatter.dateFormat = "yyyyMMdd'T'HHmmss'Z'"
        return formatter.string(from: date)
    }
}

// MARK: - CouchDB 3 + Garage S3 Transport

final class CouchS3Transport: DeltaCloudTransport, @unchecked Sendable {
    private let baseURL: URL
    private let dbName: String
    private let couchAuth: String
    private let bucket: String
    private let signer: GarageS3Signer
    private let session: URLSession
    private let longpollSession: URLSession
    private let delegate: CloudTLS

    private struct WireDoc: Codable {
        var _id: String
        var _rev: String?
        var entry: CloudEntry
        var automergeBase64: String?
    }

    private struct PutResponse: Decodable {
        let ok: Bool?
        let id: String?
        let rev: String
    }

    private struct ChangesResponse: Decodable {
        struct Row: Decodable {
            let id: String
            let deleted: Bool?
            let doc: WireDoc?
        }
        let results: [Row]
        let last_seq: SeqValue

        enum SeqValue: Decodable {
            case string(String)
            case int(Int64)

            var stringValue: String {
                switch self {
                case .string(let s): s
                case .int(let n): String(n)
                }
            }

            init(from decoder: Decoder) throws {
                let container = try decoder.singleValueContainer()
                if let s = try? container.decode(String.self) {
                    self = .string(s)
                } else if let n = try? container.decode(Int64.self) {
                    self = .int(n)
                } else {
                    throw DecodingError.typeMismatch(String.self, .init(codingPath: decoder.codingPath, debugDescription: "Unsupported CouchDB seq"))
                }
            }
        }
    }

    init(_ account: CloudAccount, space: CloudLibrarySpace = .named("testing")) throws {
        let url = try account.validatedURL()
        var clean = url.absoluteString
        while clean.hasSuffix("/") { clean.removeLast() }
        guard let root = URL(string: clean), let host = root.host else {
            throw CloudError.invalid("Invalid MarginGraph Sync server URL.")
        }
        guard let accessKey = account.s3AccessKey, !accessKey.isEmpty,
              let secretKey = account.s3SecretKey, !secretKey.isEmpty,
              let bucket = account.s3Bucket, !bucket.isEmpty else {
            throw CloudError.invalid("Enter Garage S3 access key, secret key, and bucket name.")
        }
        self.baseURL = root
        self.dbName = try CouchSpaceNaming.databaseName(for: space)
        self.couchAuth = "Basic " + Data((account.username + ":" + account.token).utf8).base64EncodedString()
        self.bucket = bucket
        self.signer = GarageS3Signer(
            accessKey: accessKey,
            secretKey: secretKey,
            region: (account.s3Region?.isEmpty == false ? account.s3Region! : "garage")
        )
        let tls = CloudTLS(host: host, pin: account.pin)
        self.delegate = tls

        let config = URLSessionConfiguration.ephemeral
        config.urlCache = nil
        config.urlCredentialStorage = nil
        config.httpShouldSetCookies = false
        config.timeoutIntervalForRequest = 120
        config.timeoutIntervalForResource = 3600
        self.session = URLSession(configuration: config, delegate: tls, delegateQueue: nil)

        let lpConfig = URLSessionConfiguration.ephemeral
        lpConfig.urlCache = nil
        lpConfig.urlCredentialStorage = nil
        lpConfig.httpShouldSetCookies = false
        lpConfig.timeoutIntervalForRequest = 60
        lpConfig.timeoutIntervalForResource = 90
        self.longpollSession = URLSession(configuration: lpConfig, delegate: tls, delegateQueue: nil)
    }

    deinit {
        session.finishTasksAndInvalidate()
        longpollSession.finishTasksAndInvalidate()
    }

    // MARK: - CouchDB Spaces

    func listSpaces() async throws -> CloudSpaceDirectory {
        try await verifyS3Bucket()
        let (data, status) = try await couchRequest("GET", path: "/_all_dbs")
        guard status == 200 else { throw CloudError.http(status) }
        let dbs = try JSONDecoder().decode([String].self, from: data)
        let names = dbs.compactMap(CouchSpaceNaming.spaceName(from:))
            .sorted { $0.caseInsensitiveCompare($1) == .orderedAscending }
        return CloudSpaceDirectory(names: names, hasLegacyObjects: false)
    }

    private func verifyS3Bucket() async throws {
        let canonicalURI = "/\(bucket)"
        let canonicalQuery = "list-type=2&max-keys=0"
        guard let url = URL(string: baseURL.absoluteString + canonicalURI + "?" + canonicalQuery) else {
            throw CloudError.invalid("Invalid S3 bucket URL.")
        }
        var request = URLRequest(url: url)
        request.allowsCellularAccess = !OpenCloud.restrictCellular
        signer.sign(&request, method: "GET", canonicalURI: canonicalURI,
                    canonicalQuery: canonicalQuery, payloadHash: GarageS3Signer.emptyPayloadHash)
        let (_, response) = try await session.data(for: request)
        guard let http = response as? HTTPURLResponse else {
            throw CloudError.invalid("Invalid S3 response.")
        }
        if http.statusCode == 403 || http.statusCode == 401 {
            throw CloudError.invalid("Check the Garage S3 access key, secret key, and bucket permissions.")
        }
        if http.statusCode == 404 {
            throw CloudError.invalid("Garage S3 bucket “\(bucket)” was not found.")
        }
        guard http.statusCode == 200 else { throw CloudError.http(http.statusCode) }
    }

    func createSpace(_ name: String) async throws {
        let db = try CouchSpaceNaming.databaseName(for: .named(name))
        let (_, status) = try await couchRequest("PUT", path: "/\(db)")
        guard [200, 201, 202, 412].contains(status) else { throw CloudError.http(status) }
    }

    // MARK: - CouchDB Delta & Documents

    private func ensureDatabase() async throws {
        let (_, status) = try await couchRequest("PUT", path: "/\(dbName)")
        guard [200, 201, 202, 412].contains(status) else { throw CloudError.http(status) }
    }

    func fetchChanges(since seq: String?) async throws -> CloudDeltaBatch {
        let encodedSince = (seq ?? "0").addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed) ?? "0"
        let query = "include_docs=true&since=\(encodedSince)"
        var (data, status) = try await couchRequest("GET", path: "/\(dbName)/_changes", query: query)
        if status == 404 {
            try await ensureDatabase()
            (data, status) = try await couchRequest("GET", path: "/\(dbName)/_changes", query: query)
        }
        guard status == 200 else { throw CloudError.http(status) }
        let response = try JSONDecoder().decode(ChangesResponse.self, from: data)
        var docs: [CloudID: CloudRemoteDoc] = [:]
        for row in response.results {
            guard !row.id.hasPrefix("_design/"), let wire = row.doc else { continue }
            guard let rev = wire._rev else { continue }
            let bytes = wire.automergeBase64.flatMap { Data(base64Encoded: $0) }
            docs[wire.entry.id] = CloudRemoteDoc(id: wire.entry.id, rev: rev, entry: wire.entry, automergeBytes: bytes)
        }
        return CloudDeltaBatch(docs: docs, lastSeq: response.last_seq.stringValue, isFullSnapshot: seq == nil)
    }

    func waitForChanges(since seq: String, timeoutSeconds: Int = 25) async throws -> Bool {
        let encodedSince = seq.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed) ?? "0"
        let ms = max(5, min(50, timeoutSeconds)) * 1000
        let query = "feed=longpoll&since=\(encodedSince)&timeout=\(ms)&heartbeat=10000"
        let (data, status) = try await couchRequest("GET", path: "/\(dbName)/_changes", query: query, useLongpoll: true)
        if status == 404 { return false }
        guard status == 200 else { throw CloudError.http(status) }
        let response = try JSONDecoder().decode(ChangesResponse.self, from: data)
        return !response.results.isEmpty
    }

    func getDoc(_ id: CloudID) async throws -> CloudRemoteDoc? {
        let encoded = id.id.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? id.id
        let (data, status) = try await couchRequest("GET", path: "/\(dbName)/\(encoded)")
        if status == 404 { return nil }
        guard status == 200 else { throw CloudError.http(status) }
        let wire = try JSONDecoder().decode(WireDoc.self, from: data)
        guard let rev = wire._rev else { return nil }
        let bytes = wire.automergeBase64.flatMap { Data(base64Encoded: $0) }
        return CloudRemoteDoc(id: wire.entry.id, rev: rev, entry: wire.entry, automergeBytes: bytes)
    }

    func putDoc(_ id: CloudID, entry: CloudEntry, automergeBytes: Data?, rev: String?) async throws -> String {
        let encoded = id.id.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? id.id
        let wire = WireDoc(_id: id.id, _rev: rev, entry: entry, automergeBase64: automergeBytes?.base64EncodedString())
        let body = try CloudRecord.encode(wire)
        var (data, status) = try await couchRequest("PUT", path: "/\(dbName)/\(encoded)", body: body)
        if status == 404 {
            try await ensureDatabase()
            (data, status) = try await couchRequest("PUT", path: "/\(dbName)/\(encoded)", body: body)
        }
        if status == 409 { throw DeltaTransportError.conflict }
        guard [200, 201, 202].contains(status) else { throw CloudError.http(status) }
        return try JSONDecoder().decode(PutResponse.self, from: data).rev
    }

    func deleteDoc(_ id: CloudID, entry: CloudEntry, rev: String?) async throws -> String {
        var tombstone = entry
        tombstone.deleted = true
        tombstone.includes = []
        tombstone.digest = ""
        return try await putDoc(id, entry: tombstone, automergeBytes: nil, rev: rev)
    }

    // MARK: - Garage S3 Content-Addressed Blobs

    func assetExists(_ digest: String) async throws -> Bool {
        let key = "mg1-" + digest
        let request = try s3Request("HEAD", key: key, payloadHash: GarageS3Signer.emptyPayloadHash)
        let (_, response) = try await session.data(for: request)
        guard let http = response as? HTTPURLResponse else { throw CloudError.invalid("Invalid S3 response.") }
        if http.statusCode == 200 { return true }
        if http.statusCode == 404 { return false }
        throw CloudError.http(http.statusCode)
    }

    func list() async throws -> Set<String> { [] }

    func get(_ key: String) async throws -> Data {
        let request = try s3Request("GET", key: key, payloadHash: GarageS3Signer.emptyPayloadHash)
        let (data, response) = try await session.data(for: request)
        guard let http = response as? HTTPURLResponse else { throw CloudError.invalid("Invalid S3 response.") }
        guard http.statusCode == 200 else { throw CloudError.http(http.statusCode) }
        return data
    }

    func put(_ data: Data, at key: String) async throws {
        let digest = data.cloudDigest
        var request = try s3Request("PUT", key: key, payloadHash: digest)
        request.setValue("application/octet-stream", forHTTPHeaderField: "Content-Type")
        let (_, response) = try await session.upload(for: request, from: data)
        guard let http = response as? HTTPURLResponse else { throw CloudError.invalid("Invalid S3 response.") }
        guard [200, 201, 204].contains(http.statusCode) else { throw CloudError.http(http.statusCode) }
    }

    func putFile(_ url: URL, at key: String) async throws {
        let digest: String
        if key.hasPrefix("mg1-"), key.count == 68 {
            digest = String(key.dropFirst(4))
        } else {
            digest = try CloudAssetSource.file(url).digest()
        }
        var request = try s3Request("PUT", key: key, payloadHash: digest)
        request.setValue("application/octet-stream", forHTTPHeaderField: "Content-Type")
        let (_, response) = try await session.upload(for: request, fromFile: url)
        guard let http = response as? HTTPURLResponse else { throw CloudError.invalid("Invalid S3 response.") }
        guard [200, 201, 204].contains(http.statusCode) else { throw CloudError.http(http.statusCode) }
    }

    func downloadFile(at key: String, to destination: URL) async throws {
        let request = try s3Request("GET", key: key, payloadHash: GarageS3Signer.emptyPayloadHash)
        let (temporary, response) = try await session.download(for: request)
        defer { try? FileManager.default.removeItem(at: temporary) }
        guard let http = response as? HTTPURLResponse else { throw CloudError.invalid("Invalid S3 response.") }
        guard http.statusCode == 200 else { throw CloudError.http(http.statusCode) }
        try FileManager.default.moveItem(at: temporary, to: destination)
    }

    func verifyDigest(_ digest: String, at key: String) async throws -> Bool {
        let request = try s3Request("GET", key: key, payloadHash: GarageS3Signer.emptyPayloadHash)
        let (status, computed) = try await delegate.streamDigest(session: session, request: request)
        guard status == 200 else { throw CloudError.http(status) }
        return computed == digest
    }

    // MARK: - Low-level HTTP Helpers

    private func couchRequest(
        _ method: String,
        path: String,
        query: String? = nil,
        body: Data? = nil,
        useLongpoll: Bool = false
    ) async throws -> (Data, Int) {
        var urlString = baseURL.absoluteString + "/db" + path
        if let query, !query.isEmpty { urlString += "?" + query }
        guard let url = URL(string: urlString) else {
            throw CloudError.invalid("Invalid CouchDB request URL.")
        }
        var request = URLRequest(url: url)
        request.httpMethod = method
        request.allowsCellularAccess = !OpenCloud.restrictCellular
        request.setValue(couchAuth, forHTTPHeaderField: "Authorization")
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        if let body {
            request.httpBody = body
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        }
        let targetSession = useLongpoll ? longpollSession : session
        for attempt in 0..<4 {
            try Task.checkCancellation()
            let (data, response) = try await targetSession.data(for: request)
            guard let http = response as? HTTPURLResponse else { throw CloudError.invalid("Invalid CouchDB response.") }
            if [429, 502, 503, 504].contains(http.statusCode), attempt < 3 {
                try await Task.sleep(for: .milliseconds(150 << attempt))
                continue
            }
            return (data, http.statusCode)
        }
        throw CloudError.http(503)
    }

    private func s3Request(_ method: String, key: String, payloadHash: String) throws -> URLRequest {
        let encodedKey = key.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? key
        let canonicalURI = "/\(bucket)/\(encodedKey)"
        guard let url = URL(string: baseURL.absoluteString + canonicalURI) else {
            throw CloudError.invalid("Invalid S3 object URL.")
        }
        var request = URLRequest(url: url)
        request.allowsCellularAccess = !OpenCloud.restrictCellular
        signer.sign(&request, method: method, canonicalURI: canonicalURI, payloadHash: payloadHash)
        return request
    }
}
