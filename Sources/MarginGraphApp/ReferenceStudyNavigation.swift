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
                            locatedPDF: URL? = nil) throws {
        let intendedTopic = target.topic.flatMap { targetTopic in topics.first { $0.id == targetTopic.id } }
        var document = target.document
        if let file = locatedPDF ?? (document == nil ? target.attachment : nil) {
            let path = file.standardizedFileURL.path
            document = documents.first { URL(fileURLWithPath: $0.filePath).standardizedFileURL.path == path }
            if document == nil { document = openDocument(url: file) }
            guard document != nil else { throw ReferenceStudyError.cannotOpenPDF }
        }

        if let intendedTopic {
            if let document {
                let notebookDocuments = try database.documentsForTopic(id: intendedTopic.id)
                if !notebookDocuments.contains(where: { $0.id == document.id }) {
                    try database.addDocument(to: intendedTopic.id, md5: document.md5)
                }
            }
            enterStudyWorkspace(topic: intendedTopic)
            if let document, activeDocument?.id != document.id { switchToDocument(document) }
        } else if let document {
            openDocumentInReader(document: document)
        } else {
            throw ReferenceStudyError.cannotOpenNotebook
        }

        guard let topicID = selectedTopicID else { throw ReferenceStudyError.cannotOpenNotebook }
        if let document, activeDocument?.id != document.id || manager == nil {
            exitStudyWorkspace()
            throw ReferenceStudyError.cannotOpenPDF
        }
        // Reference explicitly requests the PDF and map together. Leave
        // the user's saved Document and Study layout alone.
        workspaceMode = document == nil ? .mindMapOnly : .splitView
        if document == nil && target.isSaved { return }
        try database.saveReferenceStudyLink(ReferenceStudyLink(topicID: topicID, bookMD5: document?.md5),
                                            bibliography: bibliography, key: entry.key)
    }

    nonisolated private static func isReadablePDF(_ document: Document) -> Bool {
        !document.filePath.isEmpty &&
            (document.documentType == "pdf" || URL(fileURLWithPath: document.filePath).pathExtension.lowercased() == "pdf") &&
            FileManager.default.isReadableFile(atPath: document.filePath)
    }
}
