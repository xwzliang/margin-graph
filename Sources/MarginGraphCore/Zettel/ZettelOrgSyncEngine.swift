import Darwin
import Foundation

public struct ZettelOrgSyncReport: Codable, Sendable {
    public struct Issue: Codable, Sendable, Equatable {
        public let path: String
        public let message: String
    }
    public fileprivate(set) var imported: [String] = []
    public fileprivate(set) var exported: [String] = []
    public fileprivate(set) var deletedFiles: [String] = []
    public fileprivate(set) var deletedNotes: [UUID] = []
    public fileprivate(set) var recovered: [String] = []
    public fileprivate(set) var conflicts: [String] = []
    // The CLI summary carries paths only. Keep note bodies out of JSON reports.
    public fileprivate(set) var reviews: [SyncConflict] = []
    private enum CodingKeys: CodingKey {
        case imported, exported, deletedFiles, deletedNotes, recovered, conflicts, validationIssues
    }
    public fileprivate(set) var validationIssues: [Issue] = []

    public var summary: String {
        "\(imported.count) imported · \(exported.count) exported · \(deletedNotes.count + deletedFiles.count) deleted · \(recovered.count) recovered"
    }
}

public enum ZettelOrgSingleFileResult: Equatable, Sendable {
    case imported, unchanged, validationFailed(String), conflict(conflictPath: String)
}

public struct ZettelOrgValidationReport: Codable, Sendable {
    public let path: String
    public let isValid: Bool
    public let message: String?
}

public enum ZettelOrgSyncError: LocalizedError {
    case unsafePath(String), changed(String), conflict(String), invalid(String), missingNote

    public var errorDescription: String? {
        switch self {
        case .unsafePath(let path): "Unsafe Org mirror path: \(path)"
        case .changed(let path): "Changed during sync. Re-sync to retry: \(path)"
        case .conflict(let path): "Both versions were preserved. Review \(path)"
        case .invalid(let reason): reason
        case .missingNote: "No note with that UUID."
        }
    }
}

/// Synchronous entry points for a background worker or the command-line tool.
/// Both processes take the same directory lock. Never hold SQLite over file I/O.
public enum ZettelOrgSyncEngine {
    public struct StudyChoice: Encodable, Equatable, Sendable {
        public let id: UUID
        public let label: String
        public let notebook: String
    }

    public static func studyCards(at url: URL) throws -> [StudyChoice] {
        try studyCards(in: Database(readOnlyPath: url.path))
    }

    static func studyCards(in database: Database) throws -> [StudyChoice] {
        // One bounded text projection. Do not materialize geometry, image
        // attachments, or the full rich comment for every completion.
        try database.zettelRows("""
            SELECT c.id,substr(c.title,1,160),substr(c.highlight_text,1,160),
                   substr(c.notes_text,1,160),substr(t.title,1,100)
            FROM cards c JOIN topics t ON t.id=c.topic_id
            WHERE NOT (c.title GLOB 'Child Map *' AND c.highlight_text=''
                       AND c.highlight_pic_hash IS NULL AND c.mind_links<>'[]')
            ORDER BY c.updated_at DESC,c.id
            """) { row in
            func cleaned(_ column: Int32) -> String {
                (database.text(row, column) ?? "").split(whereSeparator: \.isWhitespace).joined(separator: " ")
            }
            let label = [cleaned(1), cleaned(2), cleaned(3)].first { !$0.isEmpty } ?? "Study card"
            return StudyChoice(id: try database.zettelID(row, 0), label: label, notebook: cleaned(4))
        }
    }

    public static func isNoteFile(_ url: URL) -> Bool {
        let name = url.lastPathComponent.lowercased()
        return name.hasSuffix(".org") && !name.hasPrefix(".") && !name.hasPrefix("#")
            && !name.contains(".conflict-")
    }

    public static func validateFile(at url: URL) throws -> ZettelOrgValidationReport {
        try checkLinks(url)
        let text = try String(contentsOf: url, encoding: .utf8)
        do {
            _ = try parse(text, at: url)
            return .init(path: url.path, isValid: true, message: nil)
        } catch {
            return .init(path: url.path, isValid: false, message: error.localizedDescription)
        }
    }

    public static func resolve(_ conflict: SyncConflict, text: String, database: Database, mirrorRoot: URL) throws {
        let mirror = try Mirror(database, mirrorRoot)
        try mirror.resolve(conflict, text: text)
    }

    public static func syncAll(database: Database, mirrorRoot: URL) throws -> ZettelOrgSyncReport {
        let mirror = try Mirror(database, mirrorRoot)
        try mirror.scan()
        return mirror.report
    }

    /// Coalesced file changes from the live watcher. Directory changes and
    /// missing files need a full inventory to distinguish moves from deletions.
    public static func syncChanges(_ urls: Set<URL>, database: Database, mirrorRoot: URL) throws -> ZettelOrgSyncReport {
        let mirror = try Mirror(database, mirrorRoot)
        for url in urls where isNoteFile(url) {
            let path = try mirror.relative(url)
            guard try mirror.exists(path) else {
                try mirror.scan()
                break
            }
            if let file = try mirror.read(path) {
                try mirror.reconcile(id: file.id, file: file, action: .importFile)
            }
        }
        return mirror.report
    }

    public static func importFile(at url: URL, mirrorRoot: URL, database: Database) throws -> ZettelOrgSingleFileResult {
        guard isNoteFile(url) else { return .unchanged }
        try checkLinks(url)
        let canonical = url.standardizedFileURL.resolvingSymlinksInPath()
        guard canonical.path.hasPrefix(mirrorRoot.standardizedFileURL.resolvingSymlinksInPath().path + "/")
        else { throw ZettelOrgSyncError.unsafePath(url.path) }
        let mirror = try Mirror(database, mirrorRoot)
        let path = try mirror.relative(url)
        guard let file = try mirror.read(path) else {
            return .validationFailed(mirror.report.validationIssues[0].message)
        }
        try mirror.reconcile(id: file.id, file: file, action: .importFile)
        if let path = mirror.report.conflicts.first { return .conflict(conflictPath: path) }
        if let issue = mirror.report.validationIssues.first { return .validationFailed(issue.message) }
        return mirror.report.imported.isEmpty ? .unchanged : .imported
    }

    public static func exportNote(id: UUID, mirrorRoot: URL, database: Database) throws -> URL {
        let mirror = try Mirror(database, mirrorRoot)
        guard try database.getZettelNote(id: id) != nil else { throw ZettelOrgSyncError.missingNote }
        var file: File?
        if let state = try database.zettelOrgSyncState(noteId: id) ?? database.orgDeletion(id: id),
           try mirror.exists(state.relativePath) {
            file = try mirror.read(state.relativePath)
            guard file?.id == id else { throw ZettelOrgSyncError.invalid("Missing or changed Org ID.") }
        } else {
            // A rename can race an explicit CLI export before the watcher runs.
            // Locate the UUID before creating a second file for the same note.
            let inventory = try mirror.inventory()
            guard !inventory.blocked.contains(id) else { throw ZettelOrgSyncError.invalid("Duplicate or changed Org ID.") }
            file = inventory.files[id]
            mirror.report.validationIssues.removeAll() // Unrelated files are outside this single-note operation.
        }
        try mirror.reconcile(id: id, file: file, action: .export)
        if let path = mirror.report.conflicts.first { throw ZettelOrgSyncError.conflict(path) }
        if let issue = mirror.report.validationIssues.first { throw ZettelValidationError(message: issue.message) }
        guard let path = try database.zettelOrgSyncState(noteId: id)?.relativePath else { throw ZettelOrgSyncError.missingNote }
        return try mirror.url(path)
    }

    private static func parse(_ text: String, at url: URL) throws -> ZettelOrgCodec.Parsed {
        let kind = url.pathComponents.reversed().compactMap(ZettelNoteKind.init(rawValue:)).first ?? .permanent
        let parsed = try ZettelOrgCodec.parse(text, defaultKind: kind)
        if let message = parsed.note.validationError { throw ZettelOrgSyncError.invalid(message) }
        return parsed
    }

    // lstat also catches dangling links, which fileExists would treat as vacant.
    @discardableResult
    private static func checkLinks(_ url: URL) throws -> Bool {
        guard url.isFileURL, !url.pathComponents.contains("..") else { throw ZettelOrgSyncError.unsafePath(url.path) }
        var path = ""
        for component in url.pathComponents.dropFirst() {
            path += "/" + component
            var info = stat()
            if lstat(path, &info) != 0 {
                if errno == ENOENT { return false }
                throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
            }
            if info.st_mode & S_IFMT == S_IFLNK && !["/tmp", "/var", "/etc"].contains(path) {
                throw ZettelOrgSyncError.unsafePath(path)
            }
        }
        return true
    }

    private struct File {
        let path: String
        let text: String
        let hash: String
        let parsed: ZettelOrgCodec.Parsed
        var id: UUID { parsed.note.id }
    }

    private enum Action { case all, importFile, export }

    private final class Mirror {
        let db: Database
        let root: URL
        private let descriptor: Int32
        var report = ZettelOrgSyncReport()
        private let fm = FileManager.default

        init(_ db: Database, _ directory: URL) throws {
            guard try checkLinks(directory) else { throw CocoaError(.fileNoSuchFile) }
            self.db = db
            root = directory.standardizedFileURL.resolvingSymlinksInPath()
            descriptor = open(root.path, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
            guard descriptor >= 0, flock(descriptor, LOCK_EX) == 0 else {
                throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
            }
            var info = stat()
            guard fstat(descriptor, &info) == 0 else { throw ZettelOrgSyncError.unsafePath(root.path) }
            try db.prepareOrgMirror(identity: "\(root.path)/\(info.st_ino)")
        }

        deinit { if descriptor >= 0 { close(descriptor) } }

        func relative(_ file: URL) throws -> String {
            try checkLinks(file)
            let path = file.standardizedFileURL.resolvingSymlinksInPath().path
            guard path.hasPrefix(root.path + "/") else { throw ZettelOrgSyncError.unsafePath(path) }
            return String(path.dropFirst(root.path.count + 1))
        }

        func url(_ path: String) throws -> URL {
            let file = root.appendingPathComponent(path)
            guard !path.hasPrefix("/"), !path.split(separator: "/").contains(".."),
                  file.standardizedFileURL.path.hasPrefix(root.path + "/"), isNoteFile(file)
            else { throw ZettelOrgSyncError.unsafePath(path) }
            try checkLinks(file)
            return file
        }

        func exists(_ path: String) throws -> Bool { try checkLinks(url(path)) }

        func issue(_ path: String, _ message: String) {
            report.validationIssues.append(.init(path: path, message: message))
        }

        func read(_ path: String) throws -> File? {
            let file = try url(path)
            let text = try String(contentsOf: file, encoding: .utf8)
            do {
                let parsed = try ZettelOrgCodec.parse(text, defaultKind: path.split(separator: "/").first
                    .flatMap { ZettelNoteKind(rawValue: String($0)) } ?? .permanent)
                return File(path: path, text: text, hash: ZettelOrgCodec.orgHash(text), parsed: parsed)
            } catch {
                issue(path, error.localizedDescription)
                return nil
            }
        }

        func inventory() throws -> (files: [UUID: File], blocked: Set<UUID>) {
            var failure: Error?
            guard let entries = fm.enumerator(at: root, includingPropertiesForKeys: [.isRegularFileKey, .isSymbolicLinkKey],
                options: [.skipsHiddenFiles], errorHandler: { _, error in failure = error; return false })
            else { throw CocoaError(.fileReadUnknown) }
            var files = [UUID: File]()
            var blocked = Set<UUID>()
            for case let entry as URL in entries {
                try Task.checkCancellation()
                let values = try entry.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey])
                if values.isSymbolicLink == true { throw ZettelOrgSyncError.unsafePath(entry.path) }
                guard values.isRegularFile == true, isNoteFile(entry) else { continue }
                let path = try relative(entry)
                let owner = try db.orgPathOwner(path)
                guard let file = try read(path) else {
                    if let owner { blocked.insert(owner) }
                    continue
                }
                if let owner, owner != file.id {
                    blocked.formUnion([file.id, owner])
                    issue(path, "File ID changed. Restore the original ID before syncing.")
                } else if let other = files[file.id] {
                    blocked.insert(file.id)
                    issue(path, "Duplicate Org ID also in \(other.path).")
                } else { files[file.id] = file }
            }
            // An incomplete inventory must never imply deletions.
            if let failure { throw failure }
            return (files, blocked)
        }

        func scan() throws {
            let (files, blocked) = try inventory()
            let ids = try Set(db.orgMirrorIDs()).union(files.keys).subtracting(blocked)
            for id in ids.sorted(by: { $0.uuidString < $1.uuidString }) {
                try Task.checkCancellation()
                try reconcile(id: id, file: files[id], action: .all)
            }
        }

        private func projectName(_ note: ZettelNote) throws -> String? {
            try note.projectId.flatMap { try db.getZettelProject(id: $0)?.name }
        }

        func reconcile(id: UUID, file: File?, action: Action) throws {
            let base = try db.zettelOrgSyncState(noteId: id) ?? db.orgDeletion(id: id)
            let note = try db.getZettelNote(id: id)
            let name = try note.flatMap(projectName)
            let hash = try note.map { try ZettelOrgCodec.dbHash($0, projectName: name) }
            let dbChanged = hash != base?.lastSyncedDBHash
            if let file {
                if let owner = try db.orgPathOwner(file.path), owner != id {
                    return issue(file.path, "This path belongs to another Org ID.")
                }
                if let base, base.relativePath != file.path, try exists(base.relativePath) {
                    return issue(file.path, "Duplicate Org ID also in \(base.relativePath).")
                }
                let orgChanged = file.hash != base?.lastSyncedOrgHash
                if let note, let hash, dbChanged && orgChanged {
                    let text = serialize(note, name)
                    if text.utf8.elementsEqual(file.text.utf8) {
                        try remember(id, file.path, hash, file.text)
                    } else {
                        try conflict(file, text)
                    }
                    return
                }
                if let error = file.parsed.note.validationError, orgChanged {
                    return issue(file.path, error)
                }
                if note == nil, let base, !orgChanged, file.path == base.relativePath {
                    try remove(file)
                    try db.clearOrgDeletion(id: id)
                    return
                }
                if orgChanged || note == nil {
                    try importOrg(file, replacing: note, project: name)
                    if note == nil && base != nil { report.recovered.append(file.path) }
                    return
                }
                if !dbChanged || action == .importFile {
                    if let hash, !dbChanged, base?.relativePath != file.path { try remember(id, file.path, hash, file.text) }
                    return
                }
            } else if let base {
                guard try !exists(base.relativePath) else { throw ZettelOrgSyncError.changed(base.relativePath) }
                guard let note else { return try db.clearOrgDeletion(id: id) }
                if !dbChanged && action == .all {
                    try db.transaction(immediate: true) {
                        guard try db.getZettelNote(id: id) == note, try projectName(note) == name
                        else { throw ZettelOrgSyncError.changed(base.relativePath) }
                        try db.deleteZettelOrgSyncState(noteId: id)
                        try db.deleteZettelNote(id: id)
                    }
                    report.deletedNotes.append(id)
                    return
                }
                if dbChanged { report.recovered.append(base.relativePath) }
            }
            if let note, let hash { try export(note, name, hash, replacing: file) }
        }

        private func remember(_ id: UUID, _ path: String, _ hash: String, _ text: String) throws {
            try db.saveZettelOrgSyncState(.init(noteId: id, relativePath: path, lastSyncedDBHash: hash,
                lastSyncedOrgHash: ZettelOrgCodec.orgHash(text), lastSyncedOrgText: text))
            try db.clearOrgDeletion(id: id)
        }

        private func importOrg(_ file: File, replacing previous: ZettelNote?, project: String?) throws {
            var note = file.parsed.note
            if let previous {
                note.createdAt = previous.createdAt
                note.updatedAt = Date()
            }
            try db.transaction(immediate: true) {
                guard try db.getZettelNote(id: note.id) == previous, try previous.flatMap(projectName) == project
                else { throw ZettelOrgSyncError.changed(file.path) }
                if note.kind == .project {
                    let folder = file.path.split(separator: "/").dropLast().last.map(String.init)
                    let subtype = file.parsed.projectName.flatMap { $0.isEmpty ? nil : $0 }
                    let name = subtype ?? folder ?? "Inbox"
                    let existing = try note.projectId.flatMap { try db.getZettelProject(id: $0) }
                    if existing == nil || (subtype != nil && existing?.name != name) {
                        if let match = try db.zettelProjects().first(where: { $0.name == name }) {
                            note.projectId = match.id
                        } else {
                            let new = ZettelProject(id: existing == nil ? note.projectId ?? UUID() : UUID(), name: name)
                            try db.saveZettelProject(new)
                            note.projectId = new.id
                        }
                    }
                } else { note.projectId = nil }
                try db.writeZettelNote(note, validate: true)
                let hash = try ZettelOrgCodec.dbHash(note, projectName: projectName(note))
                try remember(note.id, file.path, hash, file.text)
            }
            report.imported.append(file.path)
        }

        private func serialize(_ note: ZettelNote, _ project: String?) -> String {
            var copy = note
            if copy.kind == .literature {
                copy.tags.removeAll { $0 == "literature" }
                copy.tags.insert("literature", at: 0)
            }
            // Retain legacy references as inert metadata. Only the bibliography
            // node may own the active Org-roam citation reference.
            return ZettelOrgCodec.serialize(copy, projectName: project)
                .replacingOccurrences(of: #"(?im)^([ \t]*):ROAM_REFS:"#,
                                      with: "$1:MG_ROAM_REFS:", options: .regularExpression)
        }

        private func stamp(_ date: Date) -> String {
            let formatter = DateFormatter()
            formatter.locale = Locale(identifier: "en_US_POSIX")
            formatter.timeZone = TimeZone(secondsFromGMT: 0)
            formatter.dateFormat = "yyyyMMddHHmmss"
            return formatter.string(from: date)
        }

        private func path(_ note: ZettelNote, _ project: String?, alternate: Bool) -> String {
            var directory = note.kind.rawValue
            if note.kind == .literature || note.kind == .project {
                let value = (note.kind == .project ? project : note.citationKey) ?? ""
                let safe = value.split { !$0.isLetter && !$0.isNumber && !"-_".contains($0) }
                    .joined(separator: "_").prefix(48)
                directory += "/" + (safe.isEmpty || safe.utf8.count > 240 ? "Unfiled" : String(safe))
            }
            var filename = ZettelOrgCodec.filename(for: note)
            if alternate || filename.hasPrefix(note.id.uuidString.lowercased()) || filename.utf8.count > 210 {
                filename = "\(stamp(note.createdAt))-\(note.id.uuidString.lowercased()).org"
            }
            return directory + "/" + filename
        }

        private func export(_ note: ZettelNote, _ name: String?, _ hash: String, replacing old: File?) throws {
            var target = path(note, name, alternate: false)
            if target != old?.path, try exists(target) || db.orgPathOwner(target).map({ $0 != note.id }) == true {
                target = path(note, name, alternate: true)
            }
            let text = serialize(note, name)
            let destination = try url(target)
            try fm.createDirectory(at: destination.deletingLastPathComponent(), withIntermediateDirectories: true)
            try write(text, at: destination, expected: old?.path == target ? old?.text : nil)
            if let old, old.path != target { try remove(old) }
            try remember(note.id, target, hash, text)
            report.exported.append(target)
        }

        func resolve(_ item: SyncConflict, text: String) throws {
            guard case .org(let id, let path) = item.source,
                  let note = try db.getZettelNote(id: id), let file = try read(path), file.id == id,
                  file.text.utf8.elementsEqual(item.other.utf8)
            else { throw ZettelOrgSyncError.changed(item.title) }
            let name = try projectName(note)
            guard serialize(note, name).utf8.elementsEqual(item.mine.utf8)
            else { throw ZettelOrgSyncError.changed(path) }
            let target = try url(path)
            let keepMine = text.utf8.elementsEqual(item.mine.utf8)
            let parsed = try ZettelOrgCodec.parse(text, defaultKind: note.kind)
            guard parsed.note.id == id else { throw ZettelOrgSyncError.invalid("Keep the original Org ID.") }
            if !keepMine, let message = parsed.note.validationError { throw ZettelOrgSyncError.invalid(message) }
            let replacing = !text.utf8.elementsEqual(file.text.utf8)
            if replacing { try write(text, at: target, expected: file.text) }
            do {
                if keepMine {
                    try db.transaction(immediate: true) {
                        guard try db.getZettelNote(id: id) == note, try projectName(note) == name
                        else { throw ZettelOrgSyncError.changed(path) }
                        try remember(id, path, ZettelOrgCodec.dbHash(note, projectName: name), text)
                    }
                } else {
                    let resolved = File(path: path, text: text, hash: ZettelOrgCodec.orgHash(text), parsed: parsed)
                    try importOrg(resolved, replacing: note, project: name)
                }
            } catch {
                // Never overwrite a newer Emacs save, even during rollback.
                if replacing { try write(file.text, at: target, expected: text) }
                throw error
            }
        }

        private func conflict(_ file: File, _ text: String) throws {
            report.reviews.append(.init(source: .org(file.id, file.path), title: file.path,
                                        mine: text, other: file.text, expected: text))
            let original = try url(file.path)
            let folder = original.deletingLastPathComponent()
            let stem = original.deletingPathExtension().lastPathComponent
            let prefix = (stem.utf8.count > 220 ? file.id.uuidString : stem) + ".conflict-"
            // Do not let org-roam index duplicate file/subtree IDs from the recovery copy.
            let copy = "# MarginGraph database version. Original Org file left unchanged.\n" +
                text.replacingOccurrences(of: #"(?im)^([ \t]*):ID:"#,
                                          with: "$1:MG_CONFLICT_ID:", options: .regularExpression)
            for name in try fm.contentsOfDirectory(atPath: folder.path) where name.hasPrefix(prefix) && name.hasSuffix(".org") {
                let candidate = folder.appendingPathComponent(name)
                try checkLinks(candidate)
                if try String(contentsOf: candidate, encoding: .utf8).utf8.elementsEqual(copy.utf8) {
                    report.conflicts.append(try relative(candidate))
                    return
                }
            }
            var date = Date()
            var candidate = folder.appendingPathComponent(prefix + stamp(date) + ".org")
            while try checkLinks(candidate) {
                date.addTimeInterval(1)
                candidate = folder.appendingPathComponent(prefix + stamp(date) + ".org")
            }
            try write(copy, at: candidate, expected: nil)
            report.conflicts.append(try relative(candidate))
        }

        private func remove(_ file: File) throws {
            try write(nil, at: url(file.path), expected: file.text)
            report.deletedFiles.append(file.path)
        }

        private func write(_ text: String?, at file: URL, expected: String?) throws {
            var coordination: NSError?
            var failure: Error?
            NSFileCoordinator().coordinate(writingItemAt: file, options: text == nil ? .forDeleting : .forReplacing,
                                           error: &coordination) { target in
                do {
                    guard try self.relative(target) == self.relative(file) else { throw ZettelOrgSyncError.unsafePath(target.path) }
                    if let expected {
                        guard try String(contentsOf: target, encoding: .utf8).utf8.elementsEqual(expected.utf8)
                        else { throw ZettelOrgSyncError.changed(target.path) }
                    } else if try checkLinks(target) { throw ZettelOrgSyncError.changed(target.path) }
                    if let text {
                        if expected == nil {
                            // Publish a complete file with an exclusive rename, even against non-coordinating writers.
                            let temp = target.deletingLastPathComponent().appendingPathComponent(".\(UUID()).tmp")
                            try Data(text.utf8).write(to: temp, options: .withoutOverwriting)
                            defer { try? self.fm.removeItem(at: temp) }
                            guard renamex_np(temp.path, target.path, UInt32(RENAME_EXCL)) == 0
                            else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
                        } else { try text.write(to: target, atomically: true, encoding: .utf8) }
                    } else { try self.fm.removeItem(at: target) }
                } catch { failure = error }
            }
            if let failure { throw failure }
            if let coordination { throw coordination }
        }
    }
}
