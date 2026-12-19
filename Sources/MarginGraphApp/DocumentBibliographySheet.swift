import SwiftUI
#if os(macOS)
import MarginGraphCore
#endif

struct DocumentBibliographyEntry: Identifiable, Sendable {
    let bibliography: URL
    let entry: BibTeXEntry
    var id: String { bibliography.absoluteString + "#" + entry.key }
}

private struct UnavailableBibliographyEntry: LocalizedError {
    let citation: ReferenceStudyCitation

    var errorDescription: String? {
        #if os(iOS)
        "“\(citation.key)” could not be read from \(citation.bibliography.lastPathComponent). Reopen the file in Reference and check the citation key."
        #else
        "“\(citation.key)” could not be read from \(citation.bibliography.lastPathComponent)."
        #endif
    }
}

extension DocumentBibliographyEntry {
    // A saved link wins over attachment matching. The platform supplies the
    // reader so a stored path never substitutes for an iOS Files grant.
    static func lookup(for document: Document, database: Database, topicID: UUID?,
                       includesNotebookLink: Bool, files: [URL], localPDF: URL? = nil,
                       read: (URL) throws -> [BibTeXEntry]) throws -> [Self] {
        let citations = try database.referenceStudyCitations(bookMD5: document.md5, topicID: topicID,
                                                            includesNotebookLink: includesNotebookLink)
        var catalog: [URL: [BibTeXEntry]] = [:]
        var firstReadError: Error?
        func entries(in bibliography: URL) -> [BibTeXEntry] {
            if let entries = catalog[bibliography] { return entries }
            do {
                let entries = try read(bibliography)
                catalog[bibliography] = entries
                return entries
            } catch {
                if firstReadError == nil { firstReadError = error }
                catalog[bibliography] = []
                return []
            }
        }
        let saved = citations.compactMap { citation -> DocumentBibliographyEntry? in
            entries(in: citation.bibliography).first { $0.key == citation.key }
                .map { DocumentBibliographyEntry(bibliography: citation.bibliography, entry: $0) }
        }
        if !saved.isEmpty { return saved }

        var paths = Set<String>()
        if !document.filePath.isEmpty, document.filePath.lowercased().hasSuffix(".pdf") {
            paths.insert(URL(fileURLWithPath: document.filePath).standardizedFileURL.path)
        }
        if let localPDF, localPDF.pathExtension.lowercased() == "pdf" {
            paths.insert(localPDF.standardizedFileURL.path)
        }
        if !paths.isEmpty {
            let attached = files.flatMap { bibliography in
                entries(in: bibliography).filter { entry in
                    ReferenceStudyMatcher.pdfAttachments(for: entry, bibliography: bibliography)
                        .contains { paths.contains($0.path) }
                }.map { DocumentBibliographyEntry(bibliography: bibliography, entry: $0) }
            }
            if !attached.isEmpty { return attached }
        }
        if let citation = citations.first { throw UnavailableBibliographyEntry(citation: citation) }
        if let firstReadError { throw firstReadError }
        return []
    }
}

struct DocumentBibliographySheet: View {
    let load: () async throws -> [DocumentBibliographyEntry]

    @Environment(\.dismiss) private var dismiss
    @State private var result: Result<[DocumentBibliographyEntry], Error>?
    private static let size = CGSize(width: 510, height: 360)
    #if os(iOS)
    @ScaledMetric(relativeTo: .headline) private var heading: CGFloat = 13
    @ScaledMetric(relativeTo: .title3) private var titleSize: CGFloat = 15
    @ScaledMetric(relativeTo: .caption) private var filenameSize: CGFloat = 10
    @ScaledMetric(relativeTo: .callout) private var sourceSize: CGFloat = 12
    #endif

    var body: some View {
        #if os(iOS)
        panel
            .frame(maxWidth: Self.size.width, maxHeight: Self.size.height)
            .referencePanel()
            .padding(8)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .referenceBackdrop { dismiss() }
        #else
        panel.frame(width: Self.size.width, height: Self.size.height)
        #endif
    }

    private var panel: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack {
                Text("Linked BibTeX")
                    #if os(iOS)
                    .font(.system(size: heading, weight: .bold))
                    #else
                    .font(.headline)
                    #endif
                Spacer()
                Button("Done") { dismiss() }
                    .keyboardShortcut(.cancelAction)
                    #if os(iOS)
                    .buttonStyle(ShelfButtonStyle())
                    #endif
            }
            #if os(iOS)
            .padding(.horizontal, 16)
            .padding(.vertical, 5)
            #else
            .padding(16)
            #endif
            Divider()
            if let result {
                switch result {
                case .success(let entries) where entries.isEmpty:
                    ContentUnavailableView("No Linked BibTeX Entry", systemImage: "books.vertical")
                case .success(let entries):
                    ScrollView {
                        VStack(alignment: .leading, spacing: 14) {
                            ForEach(entries) { record in
                                if record.id != entries.first?.id { Divider() }
                                VStack(alignment: .leading, spacing: 6) {
                                    Text(record.entry.title.isEmpty ? record.entry.key : record.entry.title)
                                        #if os(iOS)
                                        .font(.system(size: titleSize, weight: .semibold))
                                        #else
                                        .font(.title3.weight(.semibold))
                                        #endif
                                    Text(record.bibliography.lastPathComponent)
                                        #if os(iOS)
                                        .font(.system(size: filenameSize))
                                        #else
                                        .font(.caption)
                                        #endif
                                        .foregroundStyle(.secondary)
                                        .hoverHint(record.bibliography.path)
                                    Text(record.entry.source)
                                        #if os(iOS)
                                        .font(.system(size: sourceSize, design: .monospaced))
                                        #else
                                        .font(.system(.callout, design: .monospaced))
                                        #endif
                                        .textSelection(.enabled)
                                        .padding(.top, 5)
                                }
                            }
                        }
                        .padding(16)
                        .frame(maxWidth: .infinity, alignment: .leading)
                    }
                case .failure(let error):
                    ContentUnavailableView("Couldn’t Load BibTeX", systemImage: "exclamationmark.circle",
                                           description: Text(error.localizedDescription))
                }
            } else {
                ProgressView("Loading BibTeX…")
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .task {
            do {
                let entries = try await load()
                if !Task.isCancelled { result = .success(entries) }
            } catch {
                if !Task.isCancelled { result = .failure(error) }
            }
        }
    }
}
