import Foundation
import PDFKit
import SQLite3

public enum PDFDocumentReplacement {
    static let directoryName = Database.replacementDirectory

    public struct History: Sendable {
        public let previous: URL?
        public let next: URL?
    }

    public static func history(for document: Document, in database: Database) throws -> History {
        let paths = try PDFRevision.history(document.filePath, hash: document.md5, in: database)
        return History(previous: paths.previous.map { URL(fileURLWithPath: $0) },
                       next: paths.next.map { URL(fileURLWithPath: $0) })
    }

    public static func previousURL(for document: Document, in database: Database) throws -> URL? {
        try history(for: document, in: database).previous
    }

    /// Keep the catalog identity because notes, bookmarks and notebook attachments use it.
    public static func replace(
        _ document: Document, with source: URL, in database: Database, managedDirectory: URL
    ) throws -> (document: Document, manager: PDFDocumentManager) {
        // Discovery skips this directory, including copies staged before a catalog commit.
        let folder = managedDirectory.appendingPathComponent(directoryName, isDirectory: true)
            .appendingPathComponent(UUID().uuidString, isDirectory: true)
        let copy = folder.appendingPathComponent(source.lastPathComponent)
        let fm = FileManager.default
        try fm.createDirectory(at: folder, withIntermediateDirectories: true)
        var saved = false
        defer {
            if !saved { try? fm.removeItem(at: folder) }
        }

        try fm.copyItem(at: source.resolvingSymlinksInPath(), to: copy)
        let replacement = try loadCompatiblePDF(copy, for: document, onReadFailure: .unreadableReplacement)
        try document.md5.write(to: copy.appendingPathExtension("md5"), atomically: true, encoding: .utf8)
        let updated = try database.transaction {
            let current = try currentDocument(matching: document, in: database)
            try PDFRevision.switchVersion(.replace, from: current.filePath, to: copy.path, hash: current.md5, in: database)
            return try updatePDF(current, to: replacement, in: database)
        }
        saved = true
        return (updated, replacement)
    }

    public static func restore(
        _ document: Document, to previous: URL, in database: Database
    ) throws -> (document: Document, manager: PDFDocumentManager) {
        try move(document, to: previous, direction: .restore, in: database)
    }

    public static func redo(
        _ document: Document, to next: URL, in database: Database
    ) throws -> (document: Document, manager: PDFDocumentManager) {
        try move(document, to: next, direction: .redo, in: database)
    }

    private enum Direction {
        case restore, redo
    }

    private static func move(
        _ document: Document, to target: URL, direction: Direction, in database: Database
    ) throws -> (document: Document, manager: PDFDocumentManager) {
        let historyPath = direction == .restore ? \History.previous : \History.next
        guard try history(for: document, in: database)[keyPath: historyPath] == target else {
            throw ReplacementError.documentChanged
        }
        let pdf = try loadCompatiblePDF(target, for: document,
                                        onReadFailure: direction == .restore ? .unreadablePreviousPDF : .unreadableReplacementPDF)
        let updated = try database.transaction {
            let current = try currentDocument(matching: document, in: database)
            guard try database.getDocumentByPath(filePath: target.path) == nil else {
                throw ReplacementError.historyPDFInUse
            }
            try PDFRevision.switchVersion(direction == .restore ? .restore : .redo, from: current.filePath,
                                          to: target.path, hash: current.md5, in: database)
            return try updatePDF(current, to: pdf, in: database)
        }
        return (updated, pdf)
    }

    private static func loadCompatiblePDF(
        _ url: URL, for document: Document, onReadFailure: ReplacementError
    ) throws -> PDFDocumentManager {
        let originalURL = URL(fileURLWithPath: document.filePath)
        guard let original = PDFDocument(url: originalURL), !original.isLocked, original.pageCount > 0 else {
            throw ReplacementError.unreadableOriginal
        }
        guard let candidate = try? PDFDocumentManager(url: url, md5: document.md5),
              candidate.url == url, !candidate.document.isLocked, candidate.pageCount > 0 else {
            throw onReadFailure
        }
        try PDFRevision.validate(candidate.document, against: original)
        return candidate
    }

    private static func currentDocument(matching document: Document, in database: Database) throws -> Document {
        guard let current = try database.getDocument(id: document.id),
              current.md5 == document.md5, current.filePath == document.filePath else {
            throw ReplacementError.documentChanged
        }
        return current
    }

    private static func updatePDF(
        _ document: Document, to pdf: PDFDocumentManager, in database: Database
    ) throws -> Document {
        try database.recordRetiredDocumentPath(document.filePath, md5: document.md5)
        try database.clearRetiredDocumentPath(pdf.url.path)
        try database.withStatement("UPDATE documents SET file_path = ?, total_pages = ? WHERE id = ?") { statement in
            database.bind(pdf.url.path, to: 1, in: statement)
            database.bind(pdf.pageCount, to: 2, in: statement)
            database.bind(document.id.uuidString, to: 3, in: statement)
            try database.requireDone(statement)
        }
        var updated = document
        updated.filePath = pdf.url.path
        updated.totalPages = pdf.pageCount
        return updated
    }
}
