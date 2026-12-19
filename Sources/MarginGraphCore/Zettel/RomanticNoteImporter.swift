import Foundation

/// Run on a worker queue. Source files are read-only, including external BibTeX libraries.
public struct RomanticNoteImporter {
    public struct ImportReport: Sendable {
        public internal(set) var importedNoteIDs = Set<UUID>()
        public internal(set) var legacyNotes = [UUID: String]()
        public internal(set) var bibliographies = [URL: [BibTeXEntry]]()
        public internal(set) var images = [URL: String]()
        public internal(set) var deduplicatedStudyCards = 0
        public internal(set) var matchedByLegacyURL = 0
        public internal(set) var matchedReferences = Set<String>()
        public internal(set) var newReferenceLinks = 0
        public internal(set) var noteCounts = [String: Int]()
        public internal(set) var files = 0
        public internal(set) var missingCitationKeys = Set<String>()
        public internal(set) var unresolvedIDs = Set<UUID>()
        public internal(set) var cardLinks = 0
        public internal(set) var zettelLinks = 0
        public internal(set) var warnings = [String]()
    }

    private let database: Database
    private let mediaStorage: MediaStorage
    private let bibliographyDirectory: URL?

    public init(database: Database, mediaStorage: MediaStorage, bibliographyDirectory: URL? = nil) {
        self.database = database
        self.mediaStorage = mediaStorage
        self.bibliographyDirectory = bibliographyDirectory ?? (database.isInMemory ? nil :
            URL(fileURLWithPath: database.path).deletingLastPathComponent().appendingPathComponent("Bibliographies"))
    }

    public func importVault(at directory: URL) throws -> ImportReport {
        let root = directory.standardizedFileURL.resolvingSymlinksInPath()
        let files = FileManager.default
        if root.lastPathComponent == "roam" || files.fileExists(atPath: root.appendingPathComponent("roam").path) {
            return try OrgRoamVaultImporter(database: database, mediaStorage: mediaStorage).importVault(at: root)
        }
        let notes = root.lastPathComponent == "notes" ? root : root.appendingPathComponent("notes")
        var isDirectory: ObjCBool = false
        guard files.fileExists(atPath: notes.path, isDirectory: &isDirectory), isDirectory.boolValue,
              let entries = files.enumerator(at: root, includingPropertiesForKeys: [.isRegularFileKey, .isSymbolicLinkKey],
                                             options: [.skipsHiddenFiles, .skipsPackageDescendants]) else {
            throw CocoaError(.fileReadNoSuchFile)
        }
        var report = ImportReport()
        var projects = Dictionary(uniqueKeysWithValues: try database.zettelProjects().map { ($0.name, $0.id) })
        for case let entry as URL in entries {
            try Task.checkCancellation()
            let ext = entry.pathExtension.lowercased()
            guard ext == "org" || ext == "bib" else { continue }
            let attrs = try entry.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey, .contentModificationDateKey])
            guard attrs.isRegularFile == true, attrs.isSymbolicLink != true else { continue }
            let file = entry.resolvingSymlinksInPath()
            if ext == "bib" {
                do {
                    let library = try BibTeXLibrary.load(file)
                    var destination = file
                    if let bibliographyDirectory {
                        try files.createDirectory(at: bibliographyDirectory, withIntermediateDirectories: true)
                        destination = bibliographyDirectory.appendingPathComponent(file.lastPathComponent)
                        if !files.fileExists(atPath: destination.path) {
                            try files.copyItem(at: file, to: destination)
                        } else if !files.contentsEqual(atPath: file.path, andPath: destination.path) {
                            report.warnings.append("Kept existing \(destination.lastPathComponent). Review \(file.path) separately.")
                            destination = file
                        }
                    }
                    report.bibliographies[destination] = library.entries
                } catch { report.warnings.append("\(file.path): \(error.localizedDescription)") }
                continue
            }
            guard ZettelOrgSyncEngine.isNoteFile(file), file.path.hasPrefix(notes.path + "/") else { continue }
            let path = file.pathComponents.dropFirst(notes.pathComponents.count)
            guard path.count >= 2, let folder = path.first, let kind = ZettelNoteKind(rawValue: folder) else { continue }
            let subtype = path.count >= 3 ? path.dropFirst().first : nil
            let parsed: ZettelOrgCodec.Parsed
            do {
                parsed = try ZettelOrgCodec.parse(String(contentsOf: file, encoding: .utf8), defaultKind: kind,
                                                fileDate: attrs.contentModificationDate ?? Date())
            } catch {
                report.warnings.append("\(file.path): \(error.localizedDescription)")
                continue
            }
            var note = parsed.note
            if note.kind == .literature, note.citationKey == nil { note.citationKey = subtype }
            if note.kind == .project {
                guard let name = parsed.projectName ?? subtype, !name.isEmpty else {
                    report.warnings.append("Missing project name in \(file.path)")
                    continue
                }
                if projects[name] == nil {
                    let id = note.projectId ?? Document.stableUUID("romantic-note-project:" + name)
                    if let existing = try database.getZettelProject(id: id), existing.name != name {
                        report.warnings.append("Kept project \(existing.name) for \(file.path)")
                    } else {
                        try database.saveZettelProject(ZettelProject(id: id, name: name, createdAt: note.createdAt))
                    }
                    projects[name] = id
                }
                note.projectId = projects[name]
            }
            note.body = importImages(in: note.body, file: file, root: root, report: &report)
            note.excerpt = importImages(in: note.excerpt, file: file, root: root, report: &report)
            if let error = note.validationError { report.legacyNotes[note.id] = error }
            report.files += 1
            try database.transaction(immediate: true) {
                if let prior = try database.getZettelNote(id: note.id) {
                    if try ZettelOrgCodec.dbHash(prior) != ZettelOrgCodec.dbHash(note) {
                        report.warnings.append("Kept existing note \(note.id) from \(file.lastPathComponent)")
                    }
                    return
                }
                try database.writeZettelNote(note, validate: false)
                report.importedNoteIDs.insert(note.id)
                report.noteCounts[note.kind.rawValue, default: 0] += 1
            }
        }
        try database.reconcileZettelLinkTargets()
        NotificationCenter.default.post(name: .zettelDidChange, object: database)
        return report
    }

    private static let image = try! NSRegularExpression(
        pattern: #"\[\[(?:file:)?([^\[\]\n]+)\](?:\[[^\[\]\n]*\])?\]|!\[[^\]\n]*\]\(([^)\n]+)\)"#,
        options: .caseInsensitive
    )

    func importImages(in text: String, file: URL, root: URL, report: inout ImportReport) -> String {
        let source = text as NSString
        var result = ""
        var offset = 0
        for match in Self.image.matches(in: text, range: NSRange(location: 0, length: source.length)) {
            let range = match.range(at: match.range(at: 1).location == NSNotFound ? 2 : 1)
            let raw = source.substring(with: range)
            let path = raw.removingPercentEncoding ?? raw
            guard !path.hasPrefix("/"), !path.contains(":"), !path.hasPrefix("~"),
                  ["png", "jpg", "jpeg", "gif", "webp", "heic", "tiff", "bmp"].contains((path as NSString).pathExtension.lowercased())
            else { continue }
            let url = file.deletingLastPathComponent().appendingPathComponent(path).standardizedFileURL.resolvingSymlinksInPath()
            do {
                guard url.path.hasPrefix(root.path + "/"), try url.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile == true
                else { throw CocoaError(.fileReadNoPermission) }
                let name = try report.images[url] ?? mediaStorage.saveImportedImage(Data(contentsOf: url))
                report.images[url] = name
                result += source.substring(with: NSRange(location: offset, length: range.location - offset))
                result += "media/" + name
                offset = NSMaxRange(range)
            } catch { report.warnings.append("\(file.lastPathComponent) image \(raw): \(error.localizedDescription)") }
        }
        return result + source.substring(from: offset)
    }
}
