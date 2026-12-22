import Foundation

/// A one-way import. Inventory the whole vault before deciding which book
/// roots are needed. Never use the two-way mirror to read a source vault.
public struct OrgRoamVaultImporter {
    public typealias ImportReport = RomanticNoteImporter.ImportReport
    private let database: Database
    private let images: RomanticNoteImporter

    public init(database: Database, mediaStorage: MediaStorage) {
        self.database = database
        images = RomanticNoteImporter(database: database, mediaStorage: mediaStorage)
    }

    private struct File {
        let url: URL
        let folder: String
        let project: String?
        let date: Date
        var root: Section
        var headings: [Section]
    }

    private struct Section {
        var title = ""
        var tags = [String]()
        var properties = [String: String]()
        var body = ""
        var original: String?
        var id: UUID? { properties["ID"].flatMap(UUID.init(uuidString:)) }
        var legacyID: UUID? {
            for key in ["MARGINGRAPH_LINK", "MARGINNOTE_LINK"] {
                if let value = properties[key], let url = URL(string: value), url.host == "note",
                   let id = UUID(uuidString: url.lastPathComponent) { return id }
            }
            return nil
        }
        var citation: String? {
            guard let refs = properties["ROAM_REFS"],
                  let match = refs.firstMatch(of: /(?i)\bcite:&?([^\s,\]]+)/) else { return nil }
            return String(match.1)
        }
        var location: String? {
            if let page = properties["NOTER_PAGE"] {
                if let end = properties["NOTER_PAGE_END"], end != page { return "pp. \(page)–\(end)" }
                return "p. \(page)"
            }
            return properties["MPV_POSITION_START"]
        }

        func note(id: UUID, kind: ZettelNoteKind, fileDate: Date, inheritedTags: [String] = []) -> ZettelNote {
            var seen = Set<String>()
            let tags = (inheritedTags + tags).filter { seen.insert($0.lowercased()).inserted }
            let created = timestamp(properties["CREATED"]) ?? fileDate
            let modified = timestamp(properties["MODIFIED"]) ?? created
            let extra = properties.keys.sorted().filter { $0 != "ID" && $0 != "ROAM_REFS" }
                .map { ":\($0): \(properties[$0]!)" }.joined(separator: "\n")
            let quote = kind == .literature && (legacyID != nil || location != nil)
            return ZettelNote(id: id, kind: kind, title: title, body: quote ? "" : body, tags: tags,
                              citationKey: citation, pageOrLocation: location, excerpt: quote ? body : "",
                              extraOrgMetadata: extra.isEmpty ? nil : extra, createdAt: created, updatedAt: modified)
        }

        private func timestamp(_ value: String?) -> Date? {
            guard let value else { return nil }
            if let iso = try? Date(value, strategy: .iso8601) { return iso }
            guard let day = value.firstMatch(of: /(\d{4})-(\d\d)-(\d\d)/) else { return nil }
            let time = value.firstMatch(of: /(\d\d):(\d\d)(?::(\d\d))?/)
            var parts = DateComponents()
            parts.year = Int(day.1)
            parts.month = Int(day.2)
            parts.day = Int(day.3)
            parts.hour = time.flatMap { Int($0.1) }
            parts.minute = time.flatMap { Int($0.2) }
            parts.second = time?.3.flatMap { Int($0) }
            return Calendar(identifier: .gregorian).date(from: parts)
        }
    }

    private func decode(_ text: String) -> String {
        guard text.contains("&") else { return text }
        return text.replacingOccurrences(of: "&#39;", with: "'")
            .replacingOccurrences(of: "&apos;", with: "'")
            .replacingOccurrences(of: "&quot;", with: "\"")
            .replacingOccurrences(of: "&lt;", with: "<")
            .replacingOccurrences(of: "&gt;", with: ">")
            .replacingOccurrences(of: "&amp;", with: "&")
    }

    private func parseSection(_ lines: ArraySlice<String>, heading: Bool, file: URL) throws -> Section {
        var section = Section()
        var body = [String]()
        var drawer = false
        for (index, raw) in lines.enumerated() {
            let line = raw.trimmingCharacters(in: .whitespaces)
            if heading && index == 0 {
                var title = String(line.drop(while: { $0 == "*" })).trimmingCharacters(in: .whitespaces)
                if let tags = title.firstMatch(of: /\s+(:[^\s:]+(?::[^\s:]+)*:)$/) {
                    section.tags = ZettelOrgCodec.fileTags(String(tags.1))
                    title.removeSubrange(tags.range)
                }
                section.title = decode(title)
            } else if drawer {
                if line.uppercased() == ":END:" { drawer = false; continue }
                if line.hasPrefix(":"), let end = line.dropFirst().firstIndex(of: ":") {
                    let key = line[..<end].dropFirst().uppercased()
                    let value = line[end...].dropFirst().trimmingCharacters(in: .whitespaces)
                    if key == "ID", UUID(uuidString: value) == nil || section.id != nil {
                        throw ZettelValidationError(message: "Invalid or repeated Org ID in \(file.lastPathComponent)")
                    }
                    section.properties[key] = value
                }
            } else if line.uppercased() == ":PROPERTIES:" && body.allSatisfy({ $0.isEmpty }) {
                drawer = true
            } else if !heading && line.lowercased().hasPrefix("#+title:") {
                section.title = decode(line.dropFirst(8).trimmingCharacters(in: .whitespaces))
            } else if !heading && line.lowercased().hasPrefix("#+filetags:") {
                section.tags += ZettelOrgCodec.fileTags(String(line.dropFirst(11)))
            } else {
                body.append(raw)
            }
        }
        guard !drawer else { throw ZettelValidationError(message: "Unclosed property drawer in \(file.lastPathComponent)") }
        section.body = decode(body.joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines))
        return section
    }

    private func inventory(_ roam: URL, targets: inout [UUID]) throws -> [File] {
        var failure: Error?
        let keys: [URLResourceKey] = [.isRegularFileKey, .isSymbolicLinkKey, .contentModificationDateKey]
        guard let entries = FileManager.default.enumerator(at: roam, includingPropertiesForKeys: keys,
            options: [.skipsHiddenFiles, .skipsPackageDescendants], errorHandler: { _, error in
                failure = error
                return false
            }) else { throw CocoaError(.fileReadNoSuchFile) }
        var files = [File]()
        for case let url as URL in entries where ZettelOrgSyncEngine.isNoteFile(url) {
            try Task.checkCancellation()
            let attrs = try url.resourceValues(forKeys: Set(keys))
            guard attrs.isRegularFile == true, attrs.isSymbolicLink != true,
                  url.resolvingSymlinksInPath().path.hasPrefix(roam.path + "/") else { continue }
            let path = url.resolvingSymlinksInPath().pathComponents.dropFirst(roam.pathComponents.count).dropLast()
            let folder = path.first ?? ""
            let project = folder == "project" ? path.dropFirst().first : nil
            if folder == "project" && project == nil {
                throw ZettelValidationError(message: "Missing project directory for \(url.lastPathComponent)")
            }
            let source = try String(contentsOf: url, encoding: .utf8)
                .replacingOccurrences(of: "\r\n", with: "\n").replacingOccurrences(of: "\r", with: "\n")
            // Count Org references, never the exported card URLs in property drawers.
            let text = source as NSString
            for link in ZettelLinkSyntax.references(in: source) {
                if let id = link.targetId, text.substring(with: link.range).lowercased().hasPrefix("[[id:") {
                    targets.append(id)
                }
            }
            let lines = String(source.drop(while: { $0 == "\u{feff}" })).components(separatedBy: "\n")
            let starts = lines.indices.filter { lines[$0].first == "*" && lines[$0].drop(while: { $0 == "*" }).first?.isWhitespace == true }
            let end = starts.first ?? lines.endIndex
            let root = try parseSection(lines[..<end], heading: false, file: url)
            guard root.id != nil else { throw ZettelValidationError(message: "Missing file ID in \(url.lastPathComponent)") }
            var headings = [Section]()
            for (start, stop) in zip(starts, starts.dropFirst() + [lines.endIndex]) {
                var section = try parseSection(lines[start..<stop], heading: true, file: url)
                if folder != "literature" {
                    // Ordinary files stay intact unless a heading is itself a link destination.
                    section.original = decode(lines[start..<stop].joined(separator: "\n"))
                }
                headings.append(section)
            }
            files.append(File(url: url, folder: folder, project: project,
                              date: attrs.contentModificationDate ?? .distantPast, root: root, headings: headings))
        }
        if let failure { throw failure }
        return files.sorted { $0.url.path < $1.url.path }
    }

    public func importVault(at directory: URL) throws -> ImportReport {
        let root = directory.standardizedFileURL.resolvingSymlinksInPath()
        let roam = root.lastPathComponent == "roam" ? root : root.appendingPathComponent("roam")
        guard roam.resolvingSymlinksInPath().path == roam.path else { throw CocoaError(.fileReadNoPermission) }
        var targets = [UUID]()
        var files = try inventory(roam, targets: &targets)
        let referenced = Set(targets)
        var report = ImportReport()
        report.files = files.count
        let bib = root.appendingPathComponent("ebib/refs.bib")
        if FileManager.default.fileExists(atPath: bib.path), bib.resolvingSymlinksInPath().path.hasPrefix(root.path + "/") {
            report.bibliographies[bib] = try BibTeXLibrary.load(bib).entries
        }
        let entries = Dictionary(grouping: report.bibliographies[bib] ?? [], by: \.key)
        for index in files.indices {
            let url = files[index].url
            func media(_ text: String) -> String {
                images.importImages(in: text, file: url, root: root, report: &report)
            }
            files[index].root.body = media(files[index].root.body)
            for child in files[index].headings.indices {
                let section = files[index].headings[child]
                if let original = section.original, section.id.map(referenced.contains) != true {
                    files[index].headings[child].body = media(original)
                } else {
                    files[index].headings[child].body = media(section.body)
                }
            }
        }

        try database.transaction(immediate: true) {
            var projects = Dictionary(uniqueKeysWithValues: try database.zettelProjects().map { ($0.name, $0.id) })
            let candidates = files.flatMap { [$0.root] + $0.headings }.compactMap { $0.id ?? $0.legacyID }
            let cards = try studyMatches(Set(candidates).union(referenced))
            let aliases = try database.mergedFragmentAliases(for: Array(Set(candidates)))
            var seen = Set<UUID>()
            for file in files {
                try Task.checkCancellation()
                var root = file.root
                let book = file.folder == "literature"
                let kind: ZettelNoteKind = book ? .literature : file.project != nil ? .project :
                    file.folder == "fleeting" ? .fleeting : .permanent
                if file.folder == "wiki" { root.tags.append("wiki") }
                if let name = file.project, projects[name] == nil {
                    let project = ZettelProject(id: Document.stableUUID("org-roam-project:" + name),
                                                name: name, createdAt: file.date)
                    guard try database.getZettelProject(id: project.id) == nil else {
                        throw ZettelValidationError(message: "Project ID conflict for \(name)")
                    }
                    try database.writeZettelProject(project)
                    projects[name] = project.id
                }

                let matches = book ? file.headings.compactMap { section -> ReferenceStudyLink? in
                    guard let id = section.id ?? section.legacyID else { return nil }
                    if let card = cards[id] { return card }
                    return aliases[id].map { ReferenceStudyLink(topicID: $0.topicID, bookMD5: $0.bookMD5) }
                } : []
                let study = try matchReference(key: book ? root.citation : nil, bibliography: bib,
                                               entries: entries, matches: matches, report: &report)

                func save(_ section: Section, id: UUID, isRoot: Bool) throws {
                    if cards[id] != nil {
                        if seen.insert(id).inserted {
                            if section.id == nil { report.matchedByLegacyURL += 1 }
                            else { report.deduplicatedStudyCards += 1 }
                        }
                        return
                    }
                    if book, !isRoot, let alias = aliases[id], !referenced.contains(id), alias.contains(section.body) {
                        let candidate = section.note(id: id, kind: kind, fileDate: file.date, inheritedTags: root.tags)
                        if ZettelLinkSyntax.links(in: candidate).isEmpty {
                            if seen.insert(id).inserted {
                                if section.id == nil { report.matchedByLegacyURL += 1 }
                                else { report.deduplicatedStudyCards += 1 }
                            }
                            return
                        }
                    }
                    guard seen.insert(id).inserted else {
                        throw ZettelValidationError(message: "Duplicate Org ID \(id) in \(file.url.lastPathComponent)")
                    }
                    var note = section.note(id: id, kind: kind, fileDate: file.date, inheritedTags: isRoot ? [] : root.tags)
                    note.projectId = file.project.flatMap { projects[$0] }
                    note.citationKey = section.citation ?? root.citation
                    note.sourceBookMD5 = study?.bookMD5
                    if let message = note.validationError { report.legacyNotes[id] = message }
                    if let prior = try database.getZettelNote(id: id) {
                        if try ZettelOrgCodec.dbHash(prior) != ZettelOrgCodec.dbHash(note) {
                            report.warnings.append("Kept existing note \(id) from \(file.url.lastPathComponent)")
                        }
                        return
                    }
                    try database.writeZettelNote(note, validate: false)
                    report.importedNoteIDs.insert(id)
                    report.noteCounts[file.folder == "wiki" ? "wiki" : kind.rawValue, default: 0] += 1
                }

                for section in file.headings {
                    if let id = section.id ?? section.legacyID, book || referenced.contains(id) {
                        try save(section, id: id, isRoot: false)
                    } else if !section.body.isEmpty {
                        root.body += (root.body.isEmpty ? "" : "\n") + section.body
                    }
                }
                if let id = root.id, !book || matches.isEmpty || referenced.contains(id) || !root.body.isEmpty {
                    try save(root, id: id, isRoot: true)
                }
            }
            try database.reconcileZettelLinkTargets()
            let notes = Set(try database.zettelRows("SELECT id FROM zettel_notes") { row in
                database.text(row, 0).flatMap(UUID.init(uuidString:))
            })
            for target in targets {
                if notes.contains(target) { report.zettelLinks += 1 }
                else if cards[target] != nil { report.cardLinks += 1 }
                else { report.unresolvedIDs.insert(target) }
            }
            if !report.unresolvedIDs.isEmpty {
                let ids = report.unresolvedIDs.map(\.uuidString).sorted().joined(separator: ", ")
                throw ZettelValidationError(message: "Vault import rolled back. Unresolved Org IDs: \(ids)")
            }
            try Task.checkCancellation()
        }
        NotificationCenter.default.post(name: .zettelDidChange, object: database)
        return report
    }

    private func matchReference(key: String?, bibliography: URL, entries: [String: [BibTeXEntry]],
                                matches: [ReferenceStudyLink], report: inout ImportReport) throws -> ReferenceStudyLink? {
        var study = preferredMatch(matches)
        guard let key, report.bibliographies[bibliography] != nil else { return study }
        if entries[key] == nil { report.missingCitationKeys.insert(key) }
        if let saved = try database.referenceStudyLink(bibliography: bibliography, key: key) {
            report.matchedReferences.insert(key)
            return saved
        }
        if study == nil, let records = entries[key], records.count == 1 {
            // Match catalog metadata even when an attachment is offline.
            let target = try database.resolveStudyTarget(for: records[0], bibliography: bibliography,
                topics: database.allTopics(), documents: database.allDocuments(),
                readablePDF: { _ in true }, canOpenAttachment: { _ in false })
            if let topic = target.topic {
                study = ReferenceStudyLink(topicID: topic.id, bookMD5: target.document?.md5)
            }
        }
        if let study {
            try database.saveReferenceStudyLink(study, bibliography: bibliography, key: key, pinned: false)
            report.newReferenceLinks += 1
            report.matchedReferences.insert(key)
        }
        return study
    }

    // A course can span many video notebooks. Prefer the most exact hits,
    // breaking ties by the first occurrence in the file.
    private func preferredMatch(_ matches: [ReferenceStudyLink]) -> ReferenceStudyLink? {
        var counts = [ReferenceStudyLink: Int]()
        for match in matches { counts[match, default: 0] += 1 }
        return matches.max { counts[$0, default: 0] < counts[$1, default: 0] }
    }

    private func studyMatches(_ ids: Set<UUID>) throws -> [UUID: ReferenceStudyLink] {
        let ids = ids.map(\.uuidString)
        var result = [UUID: ReferenceStudyLink]()
        for start in stride(from: 0, to: ids.count, by: 500) {
            let batch = Array(ids[start...].prefix(500))
            let params = Array(repeating: "?", count: batch.count).joined(separator: ",")
            let matches: [(UUID, ReferenceStudyLink)] = try database.zettelRows(
                "SELECT id,topic_id,book_md5 FROM cards WHERE id IN (\(params))", batch
            ) { row in
                guard let id = database.text(row, 0).flatMap(UUID.init(uuidString:)),
                      let topic = database.text(row, 1).flatMap(UUID.init(uuidString:)) else { throw DatabaseError.encoding }
                return (id, ReferenceStudyLink(topicID: topic, bookMD5: database.text(row, 2)))
            }
            for (id, link) in matches { result[id] = link }
        }
        return result
    }
}
