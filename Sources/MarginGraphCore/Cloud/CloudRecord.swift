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
    public static func bibliographyFile(_ filename: String) -> Self {
        let clean = (filename as NSString).lastPathComponent.trimmingCharacters(in: .whitespacesAndNewlines)
        return Self(.bibliography, Document.stableUUID("bibfile:" + clean.lowercased()))
    }
}

struct CloudEntry: Codable, Equatable, Identifiable, Sendable {
    let id: CloudID
    var title: String
    var includes: [CloudID] = []
    var digest = ""
    var generation = 0
    var marginNoteBackupID: String?
    var uploadedAt: TimeInterval?
    var coverDigest: String?
    var deleted: Bool?

    var verifiedBackupID: String? {
        guard id.kind == .notebook, Topic.backupStamp(marginNoteBackupID, for: id.uuid) != nil else { return nil }
        return marginNoteBackupID
    }

    // The snapshot identity is immutable. A newer catalog from an older
    // client can change a notebook's title without knowing its provenance.
    static func latest(_ entries: [Self]) -> Self? {
        guard var result = entries.max(by: { lhs, rhs in
            if lhs.generation != rhs.generation { return lhs.generation < rhs.generation }
            return lhs.deleted != true && rhs.deleted == true
        }) else { return nil }
        if result.id.kind == .notebook {
            result.marginNoteBackupID = entries.lazy.compactMap(\.verifiedBackupID).first
        }
        if result.uploadedAt == nil {
            result.uploadedAt = entries.compactMap(\.uploadedAt).max()
        }
        if result.coverDigest == nil {
            result.coverDigest = entries.lazy.compactMap(\.coverDigest).first
        }
        return result
    }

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
    private(set) var alternatives: [String: (mine: String, other: String)] = [:]

    init(base: Data?, baseline: CloudRecord?, local: CloudRecord?, peers: [Data],
         notebook: CloudEntry? = nil) throws {
        let doc = try base.map { try Automerge.Document($0) } ?? Automerge.Document()
        let changed = local != nil && local != baseline
        if let local, changed { try local.apply(to: doc, from: baseline ?? CloudRecord()) }
        var concurrent: [(Automerge.Document, Set<ChangeHash>)] = []
        for bytes in peers where bytes != base {
            let peer = try Automerge.Document(bytes)
            let here = doc.heads(), there = peer.heads()
            try doc.merge(other: peer)
            let heads = doc.heads()
            if local != nil, !here.subtracting(there).isDisjoint(with: heads),
               !there.subtracting(here).isDisjoint(with: heads) {
                concurrent.append((peer, here))
            }
        }
        var result = try CloudRecord(doc)
        var repaired = false
        if let notebook, let key = notebook.verifiedBackupID {
            let prefix = "topic." + notebook.id.uuid.uuidString + "."
            guard try result.read(prefix + "id", as: UUID.self) == notebook.id.uuid else { throw CloudError.changed }
            let field = prefix + "marginNoteBackupID"
            let encoded = try CloudRecord.encode(key)
            if result.fields[field] != encoded {
                // Repair the register itself so future edits and downloads
                // retain the designation even after a legacy writer removed it.
                try doc.put(obj: .ROOT, key: field, value: .Bytes(encoded))
                result.fields[field] = encoded
                repaired = true
            }
        }
        record = result
        if !peers.isEmpty {
            alternatives = try Self.copies(in: doc, local: local, result: record, concurrent: concurrent)
        }
        bytes = doc.save()
        upload = changed || repaired
    }
}

extension CloudMerge {
    // Registers retain both whole titles. For Text objects, ask for the
    // common revision only when two causally independent edits differ.
    private static func copies(in doc: Automerge.Document, local: CloudRecord?, result: CloudRecord,
                               concurrent: [(Automerge.Document, Set<ChangeHash>)]) throws
        -> [String: (mine: String, other: String)] {
        var copies: [String: (String, String)] = [:]
        for key in result.fields.keys where (key.hasPrefix("card.") || key.hasPrefix("zettelNote.")) && key.hasSuffix(".title") {
            let versions = try doc.getAll(obj: .ROOT, key: key)
            guard versions.count > 1 else { continue }
            let values: [String] = try versions.compactMap {
                guard case .Scalar(.Bytes(let data)) = $0 else { return nil }
                return try JSONDecoder().decode(String.self, from: data)
            }
            let mine = try (try? local?.read(key, as: String.self)) ?? result.read(key, as: String.self)
            if let alternative = values.sorted().first(where: { $0 != mine }) { copies[key] = (mine, alternative) }
        }
        guard let local else { return copies }
        for (peer, here) in concurrent {
            let remote = try CloudRecord(peer)
            var common: Set<ChangeHash>?
            for (key, mine) in local.fields {
                guard result.fields[key] != nil, let other = remote.fields[key], mine != other,
                      (key.hasPrefix("card.") && (key.hasSuffix(".notesText") || key.hasSuffix(".highlightText")))
                        || (key.hasPrefix("zettelNote.") && (key.hasSuffix(".body") || key.hasSuffix(".excerpt"))) else { continue }
                if common == nil { common = Set(try doc.forkAt(heads: here).getHistory()).intersection(peer.getHistory()) }
                guard let common else { continue }
                let old: String
                switch try doc.getAt(obj: .ROOT, key: key, heads: common) {
                case .Object(let text, .Text): old = try doc.textAt(obj: text, heads: common)
                case .Scalar(.Bytes(let data)): old = try JSONDecoder().decode(String.self, from: data)
                default: old = ""
                }
                let a: String = try local.read(key), b: String = try remote.read(key)
                guard a != old, b != old, a != b, overlaps(old, a, b) else { continue }
                copies[key] = (a, b)
            }
        }
        return copies
    }

    // Edits to opposite ends of a passage can merge silently. Simultaneous
    // insertions at the same cursor or overlapping replacements need review.
    static func overlaps(_ old: String, _ a: String, _ b: String) -> Bool {
        func range(_ text: String) -> Range<Int> {
            let prefix = old.commonPrefix(with: text).count
            let suffix = zip(old.dropFirst(prefix).reversed(), text.dropFirst(prefix).reversed())
                .prefix(while: { $0 == $1 }).count
            return prefix..<(old.count - suffix)
        }
        let lhs = range(a), rhs = range(b)
        return lhs.overlaps(rhs) || lhs.lowerBound == rhs.lowerBound
            || lhs.contains(rhs.lowerBound) || rhs.contains(lhs.lowerBound)
    }
}
