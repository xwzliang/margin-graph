import Foundation
import MarginGraphCore

private let usage = """
Usage: margingraph-org-sync <command> [--json]
  cloud-upload --db <sqlite-path> --space <space-name> [--profile <json-path> | --keychain-service <service>]
               [--bib <refs.bib>] [--batch-size <N>] [--skip-missing-files] [--json]
  sync [--db <path>] --dir <mirror-dir>
  watch --db <path> --dir <mirror-dir> [--debounce-ms <1...60000>]
  study-cards --db <path>
  import-vault --db <path> --vault <path>
  import-file [--db <path>] --dir <mirror-dir> <file.org>
  export-note [--db <path>] --dir <mirror-dir> <uuid>
  validate <file.org>
"""

private struct VaultSummary: Encodable {
    let files, importedNotes: Int
    let counts: [String: Int]
    let deduplicatedStudyCards, matchedByLegacyURL, matchedReferences, newReferenceLinks: Int
    let missingCitationKeys: [String]
    let legacyNotes, images, bibliographyEntries, zettelLinks, cardLinks: Int
    let unresolvedIDs, warnings: [String]

    init(report: RomanticNoteImporter.ImportReport) {
        files = report.files
        importedNotes = report.importedNoteIDs.count
        counts = report.noteCounts
        deduplicatedStudyCards = report.deduplicatedStudyCards
        matchedByLegacyURL = report.matchedByLegacyURL
        matchedReferences = report.matchedReferences.count
        newReferenceLinks = report.newReferenceLinks
        missingCitationKeys = report.missingCitationKeys.sorted()
        legacyNotes = report.legacyNotes.count
        images = report.images.count
        bibliographyEntries = report.bibliographies.values.reduce(0) { $0 + $1.count }
        zettelLinks = report.zettelLinks
        cardLinks = report.cardLinks
        unresolvedIDs = report.unresolvedIDs.map(\.uuidString).sorted()
        warnings = report.warnings
    }
}

private struct Command {
    let json: Bool
    var arguments: [String]
    let invalid = ZettelOrgSyncError.invalid(usage)

    func output<T: Encodable>(_ value: T, _ message: String) throws {
        if json {
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
            print(String(decoding: try encoder.encode(value), as: UTF8.self))
        } else { print(message) }
    }

    func url(_ path: String) -> URL {
        URL(fileURLWithPath: (path as NSString).expandingTildeInPath)
    }

    private func upload(_ options: [String: String]) async throws -> Int32 {
        guard let path = options["--db"], let space = options["--space"],
              options["--profile"] == nil || options["--keychain-service"] == nil,
              let size = Int(options["--batch-size"] ?? "10"), size > 0 else { throw invalid }
        let uploader = try CloudBatchUploader(database: url(path), space: space,
                                              profile: options["--profile"].map(url),
                                              keychainService: options["--keychain-service"])
        let summary = try await uploader.upload(bibliography: options["--bib"].map(url), batchSize: size,
                                                skipMissingFiles: options["--skip-missing-files"] != nil) { event in
            let title = event.currentItem.components(separatedBy: .controlCharacters).joined(separator: " ")
            let line = "[\(event.completed)/\(event.total)] \(event.phase): \(title)\n"
            FileHandle.standardError.write(Data(line.utf8))
        }
        for path in summary.skippedMissingFiles {
            FileHandle.standardError.write(Data("Skipped missing file: \(path)\n".utf8))
        }
        let seconds = String(format: "%.1f", summary.elapsedSeconds)
        let counts = "Uploaded \(summary.uploaded), already verified \(summary.alreadyVerified), skipped missing \(summary.skippedMissing), failed \(summary.failed) in \(seconds)s."
        try output(summary, counts + (summary.error.map { "\n" + $0 } ?? ""))
        return summary.error == nil ? 0 : 1
    }

    private func report(_ value: ZettelOrgSyncReport) throws {
        let details = value.conflicts.map { "Conflict: \($0)" }
            + value.validationIssues.map { "\($0.path): \($0.message)" }
        try output(value, ([value.summary] + details).joined(separator: "\n"))
    }

    private enum WatchEvent: Sendable {
        case started(Bool), changes(Set<URL>?), settle(UInt64), stop
    }

    private func watch(db: Database, root: URL, delay: Int) async throws {
        let (events, sink) = AsyncStream<WatchEvent>.makeStream()
        let signals = [SIGINT, SIGTERM].map { number in
            signal(number, SIG_IGN)
            let source = DispatchSource.makeSignalSource(signal: number, queue: .global())
            source.setEventHandler { sink.yield(.stop) }
            source.resume()
            return source
        }
        let watcher = OrgEvents { sink.yield(.changes($0)) }
        var timer: Task<Void, Never>?
        defer {
            timer?.cancel()
            watcher.stop()
            signals.forEach { $0.cancel() }
            sink.finish()
        }
        // Start listening before the first inventory to cover saves during it.
        watcher.start(root) { sink.yield(.started($0)) }
        var batch = OrgWatchBatch()
        var generation: UInt64 = 0
        func flush() throws {
            if let value = try batch.drain(database: db, root: root) {
                try report(value)
                fflush(nil)
            }
        }
        for await event in events {
            switch event {
            case .started(false): throw ZettelOrgSyncError.invalid("Cannot watch the mirror directory.")
            case .started(true):
                batch.add(nil)
                try flush()
            case .changes(let paths):
                batch.add(paths)
                timer?.cancel()
                generation &+= 1
                timer = Task { [generation] in
                    do { try await Task.sleep(for: .milliseconds(delay)) } catch { return }
                    sink.yield(.settle(generation))
                }
            case .settle(let token):
                guard token == generation else { continue }
                do { try flush() }
                catch {
                    // Keep the batch for the next save if a writer raced us.
                    FileHandle.standardError.write(Data(("Mirror check failed: " + error.localizedDescription + "\n").utf8))
                }
            case .stop:
                try flush()
                return
            }
        }
    }

    func run() async throws -> Int32 {
        var args = arguments[...]
        guard let command = args.popFirst() else { throw invalid }
        var options = [String: String]()
        var operands = [String]()
        let values: Set<String> = command == "cloud-upload"
            ? ["--db", "--space", "--profile", "--keychain-service", "--bib", "--batch-size"]
            : command == "watch" ? ["--db", "--dir", "--debounce-ms"]
            : command == "import-vault" ? ["--db", "--dir", "--vault"] : ["--db", "--dir"]
        while let arg = args.popFirst() {
            if command == "cloud-upload" && arg == "--skip-missing-files" {
                guard options[arg] == nil else { throw invalid }
                options[arg] = "true"
            } else if values.contains(arg) {
                guard options[arg] == nil, let value = args.popFirst(), !value.hasPrefix("--"), !value.isEmpty
                else { throw invalid }
                options[arg] = value
            } else if arg.hasPrefix("-") { throw invalid }
            else { operands.append(arg) }
        }
        if command == "cloud-upload" {
            guard operands.isEmpty else { throw invalid }
            return try await upload(options)
        }
        if command == "study-cards" {
            guard let path = options["--db"], options.count == 1, operands.isEmpty else { throw invalid }
            let cards = try ZettelOrgSyncEngine.studyCards(at: url(path))
            try output(cards, json ? "" : cards.map { "\($0.id)\t\($0.notebook)\t\($0.label)" }.joined(separator: "\n"))
            return 0
        }
        if command == "watch" {
            guard let path = options["--db"], let directory = options["--dir"], operands.isEmpty,
                  let delay = Int(options["--debounce-ms"] ?? "350"), (1...60000).contains(delay),
                  FileManager.default.fileExists(atPath: url(path).path),
                  (try? url(directory).resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true
            else { throw invalid }
            try await watch(db: Database(path: url(path).path, preserveJournalMode: true),
                            root: url(directory).standardizedFileURL, delay: delay)
            return 0
        }
        if command == "validate" {
            guard options.isEmpty, operands.count == 1 else { throw invalid }
            let report = try ZettelOrgSyncEngine.validateFile(at: url(operands[0]))
            try output(report, report.message ?? "Valid")
            return report.isValid ? 0 : 2
        }
        if command == "import-vault" {
            guard let path = options["--db"], let vault = options["--vault"],
                  options.count == 2, operands.isEmpty else { throw invalid }
            let root = url(vault).standardizedFileURL.resolvingSymlinksInPath()
            let destination = url(path).standardizedFileURL.resolvingSymlinksInPath()
            guard !destination.path.hasPrefix(root.path + "/") else {
                throw ZettelValidationError(message: "Choose a database outside the source vault.")
            }
            let db = try Database(path: destination.path, preserveJournalMode: true)
            let report = try RomanticNoteImporter(database: db, mediaStorage: MediaStorage()).importVault(at: root)
            let details = report.warnings + report.missingCitationKeys.sorted().map { "Missing bibliography entry \($0)" }
            let summary = "\(report.importedNoteIDs.count) notes imported, \(report.deduplicatedStudyCards + report.matchedByLegacyURL) Study cards reused, \(report.matchedReferences.count) references matched."
            try output(VaultSummary(report: report), ([summary] + details).joined(separator: "\n"))
            return 0
        }
        guard let dir = options["--dir"], ["sync", "import-file", "export-note"].contains(command),
              operands.count == (command == "sync" ? 0 : 1) else { throw invalid }
        let root = url(dir)
        let db = try Database(path: options["--db"].map { url($0).path })
        switch command {
        case "sync":
            let report = try ZettelOrgSyncEngine.syncAll(database: db, mirrorRoot: root)
            try self.report(report)
            return !report.conflicts.isEmpty ? 3 : report.validationIssues.isEmpty ? 0 : 2
        case "import-file":
            switch try ZettelOrgSyncEngine.importFile(at: url(operands[0]), mirrorRoot: root, database: db) {
            case .imported: try output(["status": "imported"], "Imported")
            case .unchanged: try output(["status": "unchanged"], "Unchanged")
            case .validationFailed(let message):
                try output(["status": "validationFailed", "message": message], message)
                return 2
            case .conflict(let path): throw ZettelOrgSyncError.conflict(path)
            }
        default:
            guard let id = UUID(uuidString: operands[0]) else { throw invalid }
            let path = try ZettelOrgSyncEngine.exportNote(id: id, mirrorRoot: root, database: db).path
            try output(["status": "exported", "path": path], path)
        }
        return 0
    }
}

private let args = CommandLine.arguments.dropFirst()
private let command = Command(json: args.contains("--json"), arguments: args.filter { $0 != "--json" })
do {
    exit(try await command.run())
} catch let error as ZettelValidationError {
    try command.output(["status": "validationFailed", "message": error.message], error.message)
    exit(2)
} catch ZettelOrgSyncError.conflict(let path) {
    try command.output(["status": "conflict", "conflictPath": path], "Conflict: \(path)")
    exit(3)
} catch {
    if command.json { try command.output(["error": error.localizedDescription], error.localizedDescription) }
    else { FileHandle.standardError.write(Data((error.localizedDescription + "\n").utf8)) }
    exit(1)
}
