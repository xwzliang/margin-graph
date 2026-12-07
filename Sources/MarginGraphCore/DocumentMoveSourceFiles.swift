import Foundation
import SQLite3

struct DocumentMoveSourceFile {
    let url: URL
    private let original: Identity?

    init(url: URL) {
        self.url = url
        original = Identity(at: url)
    }

    private struct Identity: Equatable {
        let device: UInt64
        let inode: UInt64
        let size: UInt64
        let modified: Date

        init?(at url: URL) {
            guard let values = try? FileManager.default.attributesOfItem(atPath: url.path),
                  values[.type] as? FileAttributeType == .typeRegular,
                  let device = values[.systemNumber] as? NSNumber,
                  let inode = values[.systemFileNumber] as? NSNumber,
                  let size = values[.size] as? NSNumber,
                  let modified = values[.modificationDate] as? Date else { return nil }
            self.device = device.uint64Value
            self.inode = inode.uint64Value
            self.size = size.uint64Value
            self.modified = modified
        }
    }

    func remove(inside roots: [URL], referencedPaths: Set<String>) -> String? {
        let resolved = url.resolvingSymlinksInPath().standardizedFileURL
        let insideLibrary = roots.contains { resolved.path.hasPrefix($0.path + "/") }
        guard insideLibrary, !Self.isBackupPath(url), !Self.isBackupPath(resolved) else {
            return "The original belongs to a backup or is outside the library folder."
        }
        guard !referencedPaths.contains(resolved.path) else {
            return "Another document or library still uses the original."
        }
        guard let original, Identity(at: url) == original, Identity(at: resolved) == original else {
            return "The source file changed or is a symbolic link."
        }

        do {
            try FileManager.default.removeItem(at: resolved)
            try? FileManager.default.removeItem(at: resolved.appendingPathExtension("md5"))
            return nil
        } catch {
            return "The source file could not be removed. \(error.localizedDescription)"
        }
    }

    static func isBackupPath(_ url: URL) -> Bool {
        let packageExtensions = ["marginbackupall", "marginbackup", "marginpkg", "marginnotes"]
        return url.pathComponents.contains { packageExtensions.contains(($0 as NSString).pathExtension.lowercased()) }
    }
}

extension Database {
    func pathsReferencedByDocuments() throws -> Set<String> {
        try withStatement(Self.documentFileReferencesSQL(hasHistory: true, hasRedo: true), Self.readDocumentFileReferences)
    }

    static func pathsReferencedByDocuments(at url: URL) throws -> Set<String> {
        var db: OpaquePointer?
        defer { sqlite3_close(db) }
        guard sqlite3_open_v2(url.path, &db, SQLITE_OPEN_READONLY | SQLITE_OPEN_FULLMUTEX, nil) == SQLITE_OK else {
            throw DatabaseError.open(url.lastPathComponent)
        }
        sqlite3_busy_timeout(db, 5000)

        func query<T>(_ sql: String, _ read: (OpaquePointer) throws -> T) throws -> T {
            var statement: OpaquePointer?
            guard sqlite3_prepare_v2(db, sql, -1, &statement, nil) == SQLITE_OK, let statement else {
                throw DatabaseError.sqlite(String(cString: sqlite3_errmsg(db)))
            }
            defer { sqlite3_finalize(statement) }
            return try read(statement)
        }

        let tables = try query("SELECT name FROM sqlite_master WHERE type = 'table'", Self.readDocumentFileReferences)
        guard tables.contains("documents") else { return [] }
        return try query(
            documentFileReferencesSQL(hasHistory: tables.contains("pdf_replacement_history"),
                                      hasRedo: tables.contains("pdf_replacement_redo")),
            Self.readDocumentFileReferences
        )
    }

    private static func documentFileReferencesSQL(hasHistory: Bool, hasRedo: Bool) -> String {
        let activeFiles = "SELECT file_path FROM documents WHERE file_path <> ''"
        var edges: [String] = []
        if hasHistory { edges.append("SELECT replacement_path, previous_path FROM pdf_replacement_history") }
        if hasRedo { edges.append("SELECT previous_path, replacement_path FROM pdf_replacement_redo") }
        guard !edges.isEmpty else { return activeFiles }

        // Only revision paths reachable from a current catalog entry can still be used.
        return """
            WITH RECURSIVE edges(active, dependency) AS (\(edges.joined(separator: " UNION "))),
            paths(path) AS (
                \(activeFiles)
                UNION
                SELECT edges.dependency FROM paths JOIN edges ON edges.active = paths.path
            )
            SELECT path FROM paths
            """
    }

    private static func readDocumentFileReferences(_ statement: OpaquePointer) throws -> Set<String> {
        var values = Set<String>()
        while true {
            switch sqlite3_step(statement) {
            case SQLITE_DONE:
                return values
            case SQLITE_ROW:
                if let value = sqlite3_column_text(statement, 0) { values.insert(String(cString: value)) }
            default:
                throw DatabaseError.sqlite("Unable to check document file references.")
            }
        }
    }
}
