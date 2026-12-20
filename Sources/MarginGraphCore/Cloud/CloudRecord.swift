import Foundation
import Automerge

public enum CloudKind: String, Codable, CaseIterable, Sendable {
    case folder, document, notebook, deck, bibliography, zettel
}

public struct CloudID: Hashable, Codable, Comparable, Sendable, Identifiable {
    public let kind: CloudKind
    public let uuid: UUID
    public var id: String { kind.rawValue + "-" + uuid.uuidString }
    public init(_ kind: CloudKind, _ uuid: UUID) { self.kind = kind; self.uuid = uuid }
    public static func < (lhs: Self, rhs: Self) -> Bool { lhs.id < rhs.id }
    public static func book(_ book: Document) -> Self { Self(.document, Document.stableUUID(book.md5)) }
    public static let zettelVault = CloudID(.zettel, Document.stableUUID("zettel-vault"))
    public static func citation(_ key: String) -> Self { Self(.bibliography, Document.stableUUID("bib:" + key)) }
}

struct CloudEntry: Codable, Equatable, Identifiable, Sendable {
    let id: CloudID
    var title: String
    var includes: [CloudID] = []
    var digest = ""
    var generation = 0

    static let zettelVault = CloudEntry(id: .zettelVault, title: "Zettelkasten Notes")
}

struct CloudAsset: Codable, Equatable, Sendable {
    var digest: String
    var suffix: String
}

// Each field has its own root-map key. Editing a position must never rewrite a
// card's note text. IDs, not indexes, identify rows across imports and devices.
struct CloudRecord: Codable, Equatable, Sendable {
    var fields: [String: Data] = [:]

    static func encode<T: Encodable>(_ value: T) throws -> Data {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        return try encoder.encode(value)
    }

    mutating func set<T: Encodable>(_ value: T, _ key: String) throws {
        fields[key] = try Self.encode(value)
    }

    func read<T: Decodable>(_ key: String, as: T.Type = T.self) throws -> T {
        guard let bytes = fields[key] else { throw CloudError.invalid("Missing cloud field \(key).") }
        return try JSONDecoder().decode(T.self, from: bytes)
    }

    mutating func row<T: Encodable>(_ value: T, _ prefix: String) throws {
        guard let parts = try JSONSerialization.jsonObject(with: Self.encode(value)) as? [String: Any] else {
            throw CloudError.invalid("Invalid record.")
        }
        for (name, part) in parts {
            fields[prefix + "." + name] = try JSONSerialization.data(withJSONObject: part,
                options: [.fragmentsAllowed, .sortedKeys, .withoutEscapingSlashes])
        }
    }

    func rows<T: Decodable>(_ name: String, as: T.Type) throws -> [T] {
        var groups: [String: [String: Any]] = [:]
        for (key, bytes) in fields where key.hasPrefix(name + ".") {
            let parts = key.split(separator: ".")
            guard parts.count == 3 else { throw CloudError.invalid("Invalid cloud row key.") }
            groups[String(parts[1]), default: [:]][String(parts[2])] =
                try JSONSerialization.jsonObject(with: bytes, options: .fragmentsAllowed)
        }
        return try groups.keys.sorted().compactMap { id in
            guard let row = groups[id], let primary = row["id"] as? String else { return nil }
            guard primary == id else { throw CloudError.invalid("Inconsistent cloud row identity.") }
            return try JSONDecoder().decode(T.self, from: JSONSerialization.data(withJSONObject: row))
        }
    }

    func values<T: Decodable>(_ prefix: String, as: T.Type) throws -> [T] {
        try fields.keys.filter { $0.hasPrefix(prefix + ".") }.sorted().map { try read($0) }
    }

    func grouped<T: Decodable>(_ prefix: String, as: T.Type) throws -> [String: [T]] {
        var result: [String: [T]] = [:]
        for key in fields.keys.filter({ $0.hasPrefix(prefix) }).sorted() {
            let id = key.dropFirst(prefix.count).prefix { $0 != "." }
            result[String(id), default: []].append(try read(key))
        }
        return result
    }

    func value<T: Decodable>(_ name: String, as: T.Type) throws -> T {
        guard let item = try rows(name, as: T.self).first else { throw CloudError.invalid("Incomplete \(name).") }
        return item
    }

    init() {}
    init(_ doc: Automerge.Document) throws {
        for (key, value) in try doc.mapEntries(obj: .ROOT) {
            switch value {
            case .Scalar(.Bytes(let bytes)):
                fields[key] = bytes
                if key.hasPrefix("review.") || key.hasPrefix("zettelReview.") || key.hasPrefix("scheduler.") {
                    let versions = try doc.getAll(obj: .ROOT, key: key)
                    if versions.count > 1 {
                        let candidates = try versions.map { value -> Data in
                            guard case .Scalar(.Bytes(let data)) = value else { throw CloudError.changed }
                            return data
                        }
                        fields[key] = try Self.resolveReview(key, candidates)
                    }
                }
            case .Object(let obj, .Text): try set(doc.text(obj: obj), key)
            default: throw CloudError.invalid("Unsupported cloud field format.")
            }
        }
    }

    // Preserve concurrent grades, but never splice two devices' intervals
    // and memory parameters together. Break timestamp ties by canonical bytes.
    static func resolveReview(_ key: String, _ candidates: [Data]) throws -> Data {
        let ordered = candidates.sorted { $0.lexicographicallyPrecedes($1) }
        let decoder = JSONDecoder()
        if key.hasPrefix("scheduler.") {
            let settings = try ordered.map { try decoder.decode(ReviewPreference.self, from: $0) }
            guard let winner = settings.max(by: { $0.updated < $1.updated }) else { throw CloudError.changed }
            return try encode(winner)
        }
        let schedules = try ordered.map { try decoder.decode(ReviewItem.self, from: $0) }
        func modified(_ value: ReviewItem) -> Date { value.memory?.changed ?? value.lastReviewed ?? .distantPast }
        guard var latest = schedules.max(by: { modified($0) < modified($1) }) else { throw CloudError.changed }
        var history = Set<ReviewMemory.Attempt>()
        for item in schedules {
            guard key == "review." + item.cardId.uuidString || key == "zettelReview." + item.cardId.uuidString
            else { throw CloudError.changed }
            try item.validateSchedule()
            history.formUnion(item.memory?.attempts ?? [])
        }
        if !history.isEmpty {
            var state = latest.memory ?? ReviewMemory(changed: modified(latest))
            state.attempts = history.sorted { ($0.date, $0.quality) < ($1.date, $1.quality) }
            latest.memory = state
        }
        return try encode(latest)
    }

    func apply(to doc: Automerge.Document, from old: CloudRecord) throws {
        for key in Set(old.fields.keys).subtracting(fields.keys) {
            try doc.delete(obj: .ROOT, key: key)
        }
        for (key, bytes) in fields where bytes != old.fields[key] {
            // Replace a legacy card title's Text object only when the title changes.
            // One register assignment gives concurrent edits a deterministic whole
            // winner and keeps the other values in Automerge's change history.
            let zettel = key.hasPrefix("zettelNote.")
            let otherTitle = key.hasSuffix(".title") && !key.hasPrefix("card.") && !zettel
            let zettelText = zettel && (key.hasSuffix(".body") || key.hasSuffix(".excerpt"))
            if zettelText || key.hasSuffix(".notesText") || otherTitle || key.hasSuffix(".highlightText") {
                let obj: ObjId
                if case .Object(let text, .Text) = try doc.get(obj: .ROOT, key: key) {
                    obj = text
                } else {
                    obj = try doc.putObject(obj: .ROOT, key: key, ty: .Text)
                }
                try doc.updateText(obj: obj, value: read(key))
            } else {
                try doc.put(obj: .ROOT, key: key, value: .Bytes(bytes))
            }
        }
    }
}

// Keep Automerge's Document distinct from the bookshelf Document.
struct CloudMerge {
    let bytes: Data
    let record: CloudRecord
    let upload: Bool

    init(base: Data?, baseline: CloudRecord?, local: CloudRecord?, peers: [Data]) throws {
        let doc = try base.map { try Automerge.Document($0) } ?? Automerge.Document()
        let changed = local != nil && local != baseline
        if let local, changed { try local.apply(to: doc, from: baseline ?? CloudRecord()) }
        for bytes in peers where bytes != base {
            try doc.merge(other: Automerge.Document(bytes))
        }
        record = try CloudRecord(doc)
        bytes = doc.save()
        upload = changed
    }
}
