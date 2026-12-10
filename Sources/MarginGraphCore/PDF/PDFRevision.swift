import Foundation
import PDFKit
import SQLite3

// Desktop stores absolute paths. Mobile uses document-scoped filenames that
// survive sandbox relocation. Never resolve these keys against the process cwd.
enum PDFRevision {
    enum Action { case replace, restore, redo }

    static func validate(_ candidate: PDFDocument, against original: PDFDocument) throws {
        guard candidate.pageCount == original.pageCount else {
            throw ReplacementError.pageCount(expected: original.pageCount, actual: candidate.pageCount)
        }
        for index in 0..<original.pageCount {
            guard let before = original.page(at: index), let after = candidate.page(at: index),
                  before.rotation == after.rotation, before.bounds(for: .cropBox) == after.bounds(for: .cropBox) else {
                throw ReplacementError.pageLayout(page: index + 1)
            }
        }
    }

    static func history(_ path: String, hash: String, in database: Database) throws -> (previous: String?, next: String?) {
        try database.withStatement("""
            SELECT
                (SELECT previous_path FROM pdf_replacement_history WHERE replacement_path = ?1),
                (SELECT replacement_path FROM pdf_replacement_redo WHERE previous_path = ?1 AND document_md5 = ?2)
            """) { statement in
            database.bind(path, to: 1, in: statement)
            database.bind(hash, to: 2, in: statement)
            guard sqlite3_step(statement) == SQLITE_ROW else {
                throw DatabaseError.sqlite("Unable to read PDF replacement history.")
            }
            return (
                previous: database.text(statement, 0),
                next: database.text(statement, 1)
            )
        }
    }

    private static func recordPredecessor(_ previousPath: String, for replacementPath: String, in database: Database) throws {
        try database.withStatement("INSERT INTO pdf_replacement_history(replacement_path,previous_path) VALUES(?,?)") { statement in
            database.bind(replacementPath, to: 1, in: statement)
            database.bind(previousPath, to: 2, in: statement)
            try database.requireDone(statement)
        }
    }

    // Called under both catalog transactions for each reachable mobile filename.
    // Transfer only validated edges and remove them so a later move back is safe.
    static func moveLinks(at path: String, previous: String?, next: String?, hash: String,
                          from source: Database, to target: Database) throws {
        let existing = try history(path, hash: hash, in: target)
        guard existing.previous == nil, existing.next == nil else { throw ReplacementError.documentChanged }
        if let previous {
            try recordPredecessor(previous, for: path, in: target)
            try source.withStatement("DELETE FROM pdf_replacement_history WHERE replacement_path = ?") { statement in
                source.bind(path, to: 1, in: statement)
                try source.requireDone(statement)
            }
        }
        if let next {
            try target.withStatement("INSERT INTO pdf_replacement_redo(document_md5,previous_path,replacement_path) VALUES(?,?,?)") { statement in
                target.bind(hash, to: 1, in: statement)
                target.bind(path, to: 2, in: statement)
                target.bind(next, to: 3, in: statement)
                try target.requireDone(statement)
            }
            try source.withStatement("DELETE FROM pdf_replacement_redo WHERE document_md5 = ? AND previous_path = ?") { statement in
                source.bind(hash, to: 1, in: statement)
                source.bind(path, to: 2, in: statement)
                try source.requireDone(statement)
            }
        }
    }

    // Call inside the same transaction as the document path update.
    static func switchVersion(_ action: Action, from path: String, to target: String,
                              hash: String, in database: Database) throws {
        let links = try history(path, hash: hash, in: database)
        switch action {
        case .replace:
            try database.withStatement("DELETE FROM pdf_replacement_redo WHERE document_md5 = ?") { statement in
                database.bind(hash, to: 1, in: statement)
                try database.requireDone(statement)
            }
            try recordPredecessor(path, for: target, in: database)
        case .restore:
            guard links.previous == target else { throw ReplacementError.documentChanged }
            try database.withStatement("DELETE FROM pdf_replacement_history WHERE replacement_path = ?") { statement in
                database.bind(path, to: 1, in: statement)
                try database.requireDone(statement)
            }
            try database.withStatement("INSERT INTO pdf_replacement_redo(document_md5,previous_path,replacement_path) VALUES(?,?,?)") { statement in
                database.bind(hash, to: 1, in: statement)
                database.bind(target, to: 2, in: statement)
                database.bind(path, to: 3, in: statement)
                try database.requireDone(statement)
            }
        case .redo:
            guard links.next == target else { throw ReplacementError.documentChanged }
            try database.withStatement("DELETE FROM pdf_replacement_redo WHERE document_md5 = ? AND previous_path = ?") { statement in
                database.bind(hash, to: 1, in: statement)
                database.bind(path, to: 2, in: statement)
                try database.requireDone(statement)
            }
            try recordPredecessor(path, for: target, in: database)
        }
    }
}

enum ReplacementError: LocalizedError {
    case unreadableOriginal
    case unreadableReplacement
    case unreadablePreviousPDF
    case unreadableReplacementPDF
    case pageCount(expected: Int, actual: Int)
    case pageLayout(page: Int)
    case documentChanged
    case historyPDFInUse

    var errorDescription: String? {
        switch self {
        case .unreadableOriginal:
            "The current PDF could not be read."
        case .unreadableReplacement:
            "The selected file is not a readable, unlocked PDF."
        case .unreadablePreviousPDF:
            "The previous PDF is no longer available or could not be read."
        case .unreadableReplacementPDF:
            "The replacement PDF is no longer available or could not be read."
        case .pageCount(let expected, let actual):
            "The current PDF has \(expected) pages. The selected PDF has \(actual). Choose a PDF with the same pages so your notes stay aligned."
        case .pageLayout(let page):
            "Page \(page) has a different size, crop, or rotation. Choose a PDF with the same page layout so your highlights stay aligned."
        case .documentChanged:
            "The current document changed while the PDF update was being prepared. Reopen it and try again."
        case .historyPDFInUse:
            "This PDF already belongs to another document in this library."
        }
    }
}
