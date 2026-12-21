import Foundation
import MarginGraphCore

extension AppModel {
    func referenceStudyTarget(for entry: BibTeXEntry, bibliography: URL) async throws -> ReferenceStudyTarget {
        let database = database
        let topics = topics
        let documents = documents
        return try await Task.detached {
            try database.resolveStudyTarget(for: entry, bibliography: bibliography, topics: topics,
                                            documents: documents, readablePDF: Self.isReadablePDF,
                                            canOpenAttachment: { FileManager.default.isReadableFile(atPath: $0.path) })
        }.value
    }

    func openReferenceStudy(_ target: ReferenceStudyTarget, entry: BibTeXEntry, bibliography: URL,
                            locatedPDF: URL? = nil) async throws {
        let intendedTopic = target.topic.flatMap { targetTopic in topics.first { $0.id == targetTopic.id } }
        if target.topic != nil && intendedTopic == nil { throw ReferenceStudyError.cannotOpenNotebook }
        var document = target.document
        if let file = locatedPDF ?? (document == nil ? target.attachment : nil) {
            let path = file.standardizedFileURL.path
            document = documents.first { URL(fileURLWithPath: $0.filePath).standardizedFileURL.path == path }
            if document == nil { document = openDocument(url: file) }
            guard document != nil else { throw ReferenceStudyError.cannotOpenPDF }
        }

        let save = !target.isSaved || locatedPDF != nil || target.document?.id != document?.id
        try await openReader(topic: intendedTopic, document: document, focusBook: !target.isPinned,
                             reference: save ? ReferenceStudyCitation(bibliography: bibliography, key: entry.key) : nil,
                             pinned: target.isPinned, requirePDF: document != nil)
        workspaceMode = document == nil ? .mindMapOnly : .splitView
    }

    nonisolated private static func isReadablePDF(_ document: Document) -> Bool {
        !document.filePath.isEmpty &&
            (document.documentType == "pdf" || URL(fileURLWithPath: document.filePath).pathExtension.lowercased() == "pdf") &&
            FileManager.default.isReadableFile(atPath: document.filePath)
    }
}
