import CryptoKit
import Foundation

public enum ZettelOrgCodec {
    public struct Parsed: Sendable {
        public var note: ZettelNote
        public var projectName: String?
    }

    public enum ParseError: LocalizedError {
        case missingID, repeatedID, unknownKind(String)

        public var errorDescription: String? {
            switch self {
            case .missingID: "Missing or invalid file-level Org UUID."
            case .repeatedID: "Repeated file-level Org UUID."
            case .unknownKind(let kind): "Unknown Org node type '\(kind)'."
            }
        }
    }

    public static func serialize(_ note: ZettelNote, projectName: String? = nil) -> String {
        var lines = [":PROPERTIES:", ":ID: \(note.id.uuidString)"]
        func property(_ name: String, _ value: String?) {
            if let value { lines.append(":\(name): \(singleLine(value))") }
        }
        property("CITATION_KEY", note.citationKey)
        property("SOURCE_CARD_ID", note.sourceCardId?.uuidString)
        property("SOURCE_BOOK_MD5", note.sourceBookMD5)
        property("PROJECT_ID", note.projectId?.uuidString)
        property("MG_CREATED_AT", String(note.createdAt.timeIntervalSinceReferenceDate))
        property("MG_UPDATED_AT", String(note.updatedAt.timeIntervalSinceReferenceDate))

        // Unknown file properties precede the extra keywords and whole custom drawers.
        let extra = note.extraOrgMetadata?.components(separatedBy: "\n") ?? []
        let properties = extra.prefix { line in
            guard let (_, value) = field(line, prefix: ":") else { return false }
            return !value.isEmpty
        }
        lines += properties
        lines += [":END:", "#+title: \(singleLine(note.title))", "#+nodeType: \(note.kind.rawValue)"]
        let subtype = note.kind == .project ? projectName : note.kind == .literature ? note.citationKey : nil
        if let subtype { lines.append("#+nodeSubType: \(singleLine(subtype))") }
        if !note.tags.isEmpty { lines.append("#+filetags: :\(note.tags.map(encodeTag).joined(separator: ":")):") }
        lines += extra.dropFirst(properties.count)
        lines.append("")
        if note.kind == .literature {
            lines += ["* DETAIL", note.body, "* EXCERPT"]
            var excerpt = note.excerpt
            if let location = note.pageOrLocation {
                let page = ":PAGE_OR_LOCATION: \(singleLine(location))"
                if excerpt.uppercased().hasPrefix(":PROPERTIES:\n") {
                    excerpt = ":PROPERTIES:\n" + page + "\n" + excerpt.dropFirst(":PROPERTIES:\n".count)
                } else {
                    lines += [":PROPERTIES:", page, ":END:"]
                }
            }
            lines.append(excerpt)
        } else {
            lines.append(note.body)
        }
        return lines.joined(separator: "\n") + "\n"
    }

    // Colons delimit tags and whitespace separates unwrapped filetags.
    // Mark escaped values explicitly so ordinary percent literals survive.
    private static func encodeTag(_ tag: String) -> String {
        guard tag.hasPrefix("MG%") || tag.contains(where: { $0 == ":" || $0.isWhitespace }) else { return tag }
        return "MG%" + (tag.addingPercentEncoding(withAllowedCharacters: .alphanumerics) ?? tag)
    }

    static func fileTags(_ value: String) -> [String] {
        let wrapped = value.trimmingCharacters(in: .whitespaces).hasPrefix(":")
        return value.split { $0 == ":" || (!wrapped && $0.isWhitespace) }.compactMap { token in
            let tag = token.trimmingCharacters(in: .whitespaces)
            if tag.isEmpty { return nil }
            if tag.hasPrefix("MG%"), let decoded = tag.dropFirst(3).removingPercentEncoding,
               encodeTag(decoded) == tag { return decoded }
            return tag
        }
    }

    private static func singleLine(_ value: String) -> String {
        value.split(omittingEmptySubsequences: false, whereSeparator: \.isNewline).joined(separator: " ")
    }

    private static func field(_ line: String, prefix: String) -> (String, String)? {
        let trimmed = line.trimmingCharacters(in: .whitespaces)
        guard trimmed.hasPrefix(prefix) else { return nil }
        let rest = trimmed.dropFirst(prefix.count)
        guard let colon = rest.firstIndex(of: ":") else { return nil }
        return (rest[..<colon].uppercased(), rest[rest.index(after: colon)...].trimmingCharacters(in: .whitespaces))
    }

    public static func parse(_ source: String, defaultKind: ZettelNoteKind = .permanent,
                             fileDate: Date = Date()) throws -> Parsed {
        var lines = source.replacingOccurrences(of: "\r\n", with: "\n").components(separatedBy: "\n")
        if lines.first?.hasPrefix("\u{feff}") == true { lines[0].removeFirst() }
        if lines.last == "" { lines.removeLast() }
        var properties = [String: String]()
        var keywords = [String: String]()
        var tags = [String]()
        var extraProperties = [String]()
        var extraHeaders = [String]()
        var index = 0
        // Only the file header owns the note ID. Subtree IDs belong to Emacs.
        while index < lines.count {
            let line = lines[index]
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            if trimmed.isEmpty {
                index += 1
                if !keywords.isEmpty || !properties.isEmpty {
                    if index == lines.count { break }
                    let next = lines[index].trimmingCharacters(in: .whitespaces)
                    if !next.hasPrefix("#+") && !(next.hasPrefix(":") && next.hasSuffix(":")) { break }
                }
            } else if let (key, value) = field(line, prefix: "#+") {
                switch key {
                case "NODESUBTYPE":
                    // Romantic Note can concatenate filetags onto the subtype line.
                    if let marker = value.range(of: "#+filetags:", options: .caseInsensitive) {
                        keywords[key] = String(value[..<marker.lowerBound]).trimmingCharacters(in: .whitespaces)
                        tags += fileTags(String(value[marker.upperBound...]))
                    } else { keywords[key] = value }
                case "FILETAGS": tags += fileTags(value)
                case "TITLE", "NODETYPE": keywords[key] = value
                default: extraHeaders.append(line)
                }
                index += 1
            } else if trimmed.hasPrefix(":"), trimmed.hasSuffix(":"),
                      let end = lines[(index + 1)...].firstIndex(where: { $0.trimmingCharacters(in: .whitespaces).uppercased() == ":END:" }) {
                if trimmed.uppercased() == ":PROPERTIES:" {
                    for property in lines[(index + 1)..<end] {
                        guard let (key, value) = field(property, prefix: ":") else { extraProperties.append(property); continue }
                        if key == "ID", properties[key] != nil { throw ParseError.repeatedID }
                        switch key {
                        case "ID", "CITATION_KEY", "PROJECT_ID", "SOURCE_CARD_ID", "SOURCE_BOOK_MD5", "MG_CREATED_AT", "MG_UPDATED_AT":
                            properties[key] = value
                        default: extraProperties.append(property)
                        }
                    }
                } else { extraHeaders += lines[index...end] }
                index = end + 1
            } else if trimmed.hasPrefix("# ") {
                extraHeaders.append(line)
                index += 1
            } else { break }
        }
        guard let id = properties["ID"].flatMap(UUID.init(uuidString:)) else { throw ParseError.missingID }
        let type = keywords["NODETYPE"]?.lowercased() ?? defaultKind.rawValue
        guard let kind = ZettelNoteKind(rawValue: type) else { throw ParseError.unknownKind(type) }
        let subtype = keywords["NODESUBTYPE"]
        var body = lines[index...]
        var excerpt = ""
        var location: String?
        if kind == .literature {
            // Match only top-level sections. Keep subheadings and their drawers intact.
            if let detail = body.firstIndex(where: { $0.trimmingCharacters(in: .whitespaces).uppercased() == "* DETAIL" }) {
                extraHeaders += body[..<detail]
                body = body[(detail + 1)...]
            }
            if let start = body.firstIndex(where: { $0.trimmingCharacters(in: .whitespaces).uppercased() == "* EXCERPT" }) {
                var quote = body[(start + 1)...]
                body = body[..<start]
                var drawer = [String]()
                if quote.first?.trimmingCharacters(in: .whitespaces).uppercased() == ":PROPERTIES:",
                   let end = quote.firstIndex(where: { $0.trimmingCharacters(in: .whitespaces).uppercased() == ":END:" }) {
                    for property in quote[..<end].dropFirst() {
                        if let (key, value) = field(property, prefix: ":"), key == "PAGE_OR_LOCATION" { location = value }
                        else { drawer.append(property) }
                    }
                    quote = quote[(end + 1)...]
                }
                // A section ID must never become a second file ID.
                if !drawer.isEmpty { drawer = [":PROPERTIES:"] + drawer + [":END:"] }
                excerpt = (drawer + quote).joined(separator: "\n")
            }
        }
        let extra = extraProperties + extraHeaders
        func date(_ key: String) -> Date {
            guard let raw = properties[key], let seconds = Double(raw), seconds.isFinite else { return fileDate }
            return Date(timeIntervalSinceReferenceDate: seconds)
        }
        let note = ZettelNote(id: id, kind: kind, title: keywords["TITLE"] ?? "", body: body.joined(separator: "\n"),
            tags: tags, citationKey: properties["CITATION_KEY"] ?? (kind == .literature ? subtype : nil),
            pageOrLocation: location, excerpt: excerpt, projectId: properties["PROJECT_ID"].flatMap(UUID.init(uuidString:)),
            sourceCardId: properties["SOURCE_CARD_ID"].flatMap(UUID.init(uuidString:)), sourceBookMD5: properties["SOURCE_BOOK_MD5"],
            extraOrgMetadata: extra.isEmpty ? nil : extra.joined(separator: "\n"),
            createdAt: date("MG_CREATED_AT"), updatedAt: date("MG_UPDATED_AT"))
        return Parsed(note: note, projectName: kind == .project ? subtype : nil)
    }

    public static func dbHash(_ note: ZettelNote, projectName: String? = nil) throws -> String {
        struct Snapshot: Encodable {
            let note: ZettelNote
            let projectName: String?
            let links: [ZettelLink]
        }
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        encoder.dateEncodingStrategy = .custom { date, encoder in
            var value = encoder.singleValueContainer()
            try value.encode((date.timeIntervalSince1970 * 1000).rounded())
        }
        return try hash(encoder.encode(Snapshot(note: note, projectName: projectName, links: ZettelLinkSyntax.links(in: note))))
    }

    public static func orgHash(_ text: String) -> String { hash(Data(text.utf8)) }

    private static func hash(_ data: Data) -> String {
        SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }

    public static func filename(for note: ZettelNote) -> String {
        let slug = note.title.lowercased().split { !$0.isLetter && !$0.isNumber }.joined(separator: "_").prefix(60)
        guard !slug.isEmpty, slug.utf8.count <= 190 else { return "\(note.id.uuidString.lowercased()).org" }
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = TimeZone(secondsFromGMT: 0)
        formatter.dateFormat = "yyyyMMddHHmmss"
        return "\(formatter.string(from: note.createdAt))-\(slug).org"
    }
}
