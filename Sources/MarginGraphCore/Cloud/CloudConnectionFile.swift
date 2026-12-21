import CommonCrypto
import CryptoKit
import Foundation
import Security

/// Only the saved credentials travel. Library bindings, writer IDs and sync state stay local.
enum CloudConnectionFile: Sendable {
    case legacy(CloudAccount)
    case encrypted(Envelope)

    private static let limit = 64 * 1024

    static func read(_ url: URL) async throws -> Self {
        let scoped = url.startAccessingSecurityScopedResource()
        defer { if scoped { url.stopAccessingSecurityScopedResource() } }
        guard try url.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile == true else {
            throw CocoaError(.fileReadCorruptFile)
        }
        let file = try FileHandle(forReadingFrom: url)
        defer { try? file.close() }
        return try decode(file.read(upToCount: limit + 1) ?? Data())
    }

    static func decode(_ data: Data) throws -> Self {
        guard data.count <= limit,
              let fields = try JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            throw CocoaError(.fileReadCorruptFile)
        }
        // Never fall back to a plaintext token for an invalid or newer encrypted file.
        if fields.keys.contains("version") || fields.keys.contains("sealed") || fields.keys.contains("salt") {
            let envelope = try JSONDecoder().decode(Envelope.self, from: data)
            guard envelope.version == 1, envelope.salt.count == 16, envelope.sealed.count > 28 else {
                throw CocoaError(.fileReadCorruptFile)
            }
            return .encrypted(envelope)
        }
        return .legacy(try validated(data))
    }

    private static func validated(_ data: Data) throws -> CloudAccount {
        let value = try JSONDecoder().decode(CloudAccount.self, from: data)
        _ = try value.validatedURL()
        return value
    }

    static func export(_ account: CloudAccount, password: String) async throws -> Data {
        _ = try account.validatedURL()
        guard password.trimmingCharacters(in: .whitespacesAndNewlines).count >= 12 else {
            throw CloudError.invalid("Use at least 12 characters for the transfer password.")
        }
        var salt = [UInt8](repeating: 0, count: 16)
        guard SecRandomCopyBytes(kSecRandomDefault, salt.count, &salt) == errSecSuccess else {
            throw CocoaError(.fileWriteUnknown)
        }
        let key = try Envelope.key(password, salt: Data(salt))
        let payload = try JSONEncoder().encode(account)
        guard let sealed = try AES.GCM.seal(payload, using: key).combined else {
            throw CocoaError(.fileWriteUnknown)
        }
        let output = try JSONEncoder().encode(Envelope(version: 1, salt: Data(salt), sealed: sealed))
        guard output.count <= limit else { throw CocoaError(.fileWriteUnknown) }
        return output
    }

    struct Envelope: Codable, Sendable {
        let version: Int
        let salt: Data
        let sealed: Data

        func unlock(password: String) async throws -> CloudAccount {
            let key = try Self.key(password, salt: salt)
            return try validated(AES.GCM.open(AES.GCM.SealedBox(combined: sealed), using: key))
        }

        // Version 1 uses fixed parameters so an imported file cannot choose the work factor.
        fileprivate static func key(_ password: String, salt: Data) throws -> SymmetricKey {
            let bytes = password.precomposedStringWithCanonicalMapping.utf8CString
            var output = [UInt8](repeating: 0, count: 32)
            let status = salt.withUnsafeBytes { raw in
                CCKeyDerivationPBKDF(CCPBKDFAlgorithm(kCCPBKDF2), Array(bytes), bytes.count - 1,
                                      raw.bindMemory(to: UInt8.self).baseAddress, raw.count,
                                      CCPseudoRandomAlgorithm(kCCPRFHmacAlgSHA256), 600_000, &output, 32)
            }
            guard status == kCCSuccess else { throw CocoaError(.fileReadUnknown) }
            return SymmetricKey(data: output)
        }
    }
}
