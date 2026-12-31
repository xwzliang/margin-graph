import SwiftUI
#if os(macOS)
import MarginGraphCore
#endif

struct DocumentBibliographyEntry: Identifiable, Sendable {
    let bibliography: URL
    let entry: BibTeXEntry
    var suggested = false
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
                       unmatched: ([Database.SuggestedReference]) -> Void = { _ in },
                       readEntry: ((URL, String) throws -> BibTeXEntry?)? = nil,
                       read: (URL) throws -> [BibTeXEntry]) throws -> [Self] {
        let citations = try database.referenceStudyCitations(bookMD5: document.md5, topicID: topicID,
                                                            includesNotebookLink: includesNotebookLink)
        if let readEntry, !citations.isEmpty {
            var fastSaved: [DocumentBibliographyEntry] = []
            var firstError: Error?
            for citation in citations {
                do {
                    if let entry = try readEntry(citation.bibliography, citation.key) {
                        fastSaved.append(DocumentBibliographyEntry(bibliography: citation.bibliography, entry: entry))
                    }
                } catch {
                    if firstError == nil { firstError = error }
                }
            }
            if !fastSaved.isEmpty { return fastSaved }
            if let first = citations.first { throw UnavailableBibliographyEntry(citation: first) }
            if let firstError { throw firstError }
        }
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
                let stdBib = bibliography.standardizedFileURL
                return entries(in: bibliography).compactMap { entry -> DocumentBibliographyEntry? in
                    guard let fileField = entry.fields["file"], !fileField.isEmpty else { return nil }
                    guard ReferenceStudyMatcher.pdfAttachments(for: entry, bibliography: stdBib)
                        .contains(where: { paths.contains($0.path) }) else { return nil }
                    return DocumentBibliographyEntry(bibliography: bibliography, entry: entry)
                }
            }
            if !attached.isEmpty { return attached }
        }
        if let citation = citations.first { throw UnavailableBibliographyEntry(citation: citation) }
        if let firstReadError { throw firstReadError }
        if document.documentType == "pdf" {
            unmatched(files.flatMap { file in
                entries(in: file).map { Database.SuggestedReference(bibliography: file, entry: $0) }
            })
        }
        return []
    }

    static func records(for document: Document, database: Database, topicID: UUID?,
                        includesNotebookLink: Bool, files: [URL], localPDF: URL? = nil,
                        readEntry: ((URL, String) throws -> BibTeXEntry?)? = nil,
                        read: (URL) throws -> [BibTeXEntry]) async throws -> [Self] {
        var catalog = [Database.SuggestedReference]()
        let saved = try lookup(for: document, database: database, topicID: topicID,
                               includesNotebookLink: includesNotebookLink, files: files, localPDF: localPDF,
                               unmatched: { catalog = $0 }, readEntry: readEntry, read: read)
        guard saved.isEmpty, !catalog.isEmpty else { return saved }
        return try await database.suggestedReferences(for: document, in: catalog).map {
            Self(bibliography: $0.bibliography, entry: $0.entry, suggested: true)
        }
    }
}

struct DocumentBibliographySheet: View {
    let link: (DocumentBibliographyEntry) throws -> Void
    var generate: (() async throws -> DocumentBibliographyEntry?)? = nil
    let load: () async throws -> [DocumentBibliographyEntry]

    @Environment(\.dismiss) private var dismiss
    @State private var result: Result<[DocumentBibliographyEntry], Error>?
    @State private var generating = false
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
        panel
            .frame(width: Self.size.width, height: Self.size.height, alignment: .topLeading)
            .background(Color(NSColor.windowBackgroundColor))
        #endif
    }

    private var panel: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack {
                Text((try? result?.get().first?.suggested) == true ? "Suggested references" : "Linked BibTeX")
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
                    ContentUnavailableView {
                        Label("No Linked BibTeX Entry", systemImage: "books.vertical")
                            .foregroundStyle(.primary)
                    } description: {
                        if generate != nil {
                            Text("Generate a BibTeX entry using this document’s metadata and link it.")
                        }
                    } actions: {
                        if let generate {
                            Button {
                                guard !generating else { return }
                                generating = true
                                Task {
                                    defer { generating = false }
                                    do {
                                        if let created = try await generate() {
                                            self.result = .success([created])
                                        }
                                    } catch {
                                        self.result = .failure(error)
                                    }
                                }
                            } label: {
                                if generating {
                                    HStack(spacing: 6) {
                                        ProgressView()
                                            .controlSize(.small)
                                        Text("Generating…")
                                    }
                                } else {
                                    Label("Generate BibTeX Entry", systemImage: "sparkles")
                                }
                            }
                            .buttonStyle(.borderedProminent)
                            .controlSize(.regular)
                            .disabled(generating)
                        }
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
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
                                    if record.suggested {
                                        Button("Link reference") {
                                            do {
                                                try link(record)
                                                var saved = record
                                                saved.suggested = false
                                                self.result = .success([saved])
                                            } catch { self.result = .failure(error) }
                                        }
                                        .accessibilityHint(record.entry.key)
                                        #if os(iOS)
                                        .buttonStyle(ShelfButtonStyle())
                                        #endif
                                    }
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
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                }
            } else {
                ProgressView("Loading BibTeX…")
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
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
