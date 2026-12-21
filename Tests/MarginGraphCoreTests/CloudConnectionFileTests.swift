import XCTest
@testable import MarginGraphCore

final class CloudConnectionFileTests: XCTestCase {
    private let account = CloudAccount(folder: "https://example.invalid/private/", username: "user测试",
                                       token: "private-token", fingerprint: String(repeating: "AB", count: 32))
    private let password = "a long café phrase"

    func testProtectedRoundTrip() async throws {
        let data = try await CloudConnectionFile.export(account, password: password)
        let other = try await CloudConnectionFile.export(account, password: password)
        XCTAssertNotEqual(data, other)
        let fields = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
        XCTAssertEqual(Set(fields.keys), ["version", "salt", "sealed"])
        let file = URL.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try data.write(to: file)
        defer { try? FileManager.default.removeItem(at: file) }
        guard case .encrypted(let envelope) = try await CloudConnectionFile.read(file) else {
            return XCTFail("Expected a password prompt")
        }
        let result = try await envelope.unlock(password: password.decomposedStringWithCanonicalMapping)
        XCTAssertEqual(result, account)
        do {
            _ = try await envelope.unlock(password: "wrong password")
            XCTFail("Accepted an incorrect password")
        } catch {}
        var modified = envelope.sealed
        modified[modified.count - 1] ^= 1
        let corrupted = CloudConnectionFile.Envelope(version: 1, salt: envelope.salt, sealed: modified)
        do {
            _ = try await corrupted.unlock(password: password)
            XCTFail("Accepted an altered file")
        } catch {}
    }

    func testLegacyImportAndInvalidFiles() throws {
        let original = try JSONEncoder().encode(account)
        guard case .legacy(let value) = try CloudConnectionFile.decode(original) else { return XCTFail() }
        XCTAssertEqual(value, account)
        var fields = try XCTUnwrap(JSONSerialization.jsonObject(with: original) as? [String: Any])
        fields["version"] = 2
        XCTAssertThrowsError(try CloudConnectionFile.decode(JSONSerialization.data(withJSONObject: fields)))
        var bad = account
        bad.folder = "http://example.invalid/"
        XCTAssertThrowsError(try CloudConnectionFile.decode(JSONEncoder().encode(bad)))
        XCTAssertThrowsError(try CloudConnectionFile.decode(original + Data(repeating: 32, count: 65536)))
        XCTAssertThrowsError(try CloudConnectionFile.decode(Data("{}".utf8)))
    }

    func testRefusesShortPassword() async throws {
        do {
            _ = try await CloudConnectionFile.export(account, password: "short")
            XCTFail("Accepted a short password")
        } catch {}
    }
}
