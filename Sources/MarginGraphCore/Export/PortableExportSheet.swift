import SwiftUI
import UniformTypeIdentifiers

struct PortableExportSheet: View {
    enum Source {
        case pdf(URL, book: String, title: String, cards: [NoteCard], hideNumbers: Bool)
        case notes(ZettelWorkspaceStore, @MainActor () async -> [BibTeXEntry])
    }
    let source: Source
    @Environment(\.dismiss) private var dismiss
    @State private var format = NotesArchive.Format.markdown
    @State private var scope = NotesArchive.Scope.all
    @State private var callouts = false
    @State private var progress = 0.0
    @State private var status = ""
    @State private var error: String?
    @State private var working = false
    @State private var picking = false
    @State private var destination: URL?
    @State private var copy: ExportCopy?
    @State private var saved = false

    init(source: Source) {
        self.source = source
        if case .notes(let store, _) = source {
            if let id = store.projectID { _scope = State(initialValue: .project(id)) }
            else if let tag = store.tag { _scope = State(initialValue: .tag(tag)) }
        }
    }

    private var isPDF: Bool {
        if case .pdf = source { return true }
        return false
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            Label(isPDF ? "Export Annotated PDF" : "Export Notes", systemImage: "square.and.arrow.up")
                .font(.title2.bold())
            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    options.disabled(working || copy != nil)
                    if working {
                        ProgressView(value: progress)
                        Text(status).font(.callout.monospacedDigit())
                    } else if copy != nil {
                        Label(saved ? "Saved" : "Ready to save", systemImage: "checkmark.circle.fill")
                            .foregroundStyle(MarginNoteTheme.sidebarActiveIndicator)
                        Text(status).font(.callout)
                    }
                    if let error { Text(error).foregroundStyle(.red) }
                }.frame(maxWidth: .infinity, alignment: .leading)
            }
            Divider()
            HStack {
                Button(working || copy == nil ? "Cancel" : "Done") { dismiss() }
                    .keyboardShortcut(.cancelAction).disabled(destination != nil)
                Spacer()
                if let copy, !working {
                    if isPDF { ShareLink(item: copy.file) { Text("Share") } }
                    Button("Save to Folder…") { picking = true }.buttonStyle(.borderedProminent)
                } else if !working {
                    Button("Prepare Copy") { working = true }.buttonStyle(.borderedProminent)
                }
            }.frame(minHeight: 44)
        }
        .padding(20)
        .zettelSheet(height: 418, sized: true)
        .interactiveDismissDisabled(destination != nil)
        .fileImporter(isPresented: $picking, allowedContentTypes: [.folder]) { result in
            do { destination = try result.get(); working = true }
            catch { self.error = error.localizedDescription }
        }
        .task(id: working) {
            guard working else { return }
            error = nil
            progress = 0
            defer { working = false; destination = nil }
            do {
                if let destination, let copy {
                    status = "Saving copy…"
                    let location = try await Self.background { try copy.save(in: destination) }
                    saved = true
                    status = location.lastPathComponent
                } else {
                    status = "Preparing…"
                    copy = try await prepare()
                    if let copy { status = copy.file.lastPathComponent }
                }
            } catch {
                if !Task.isCancelled { self.error = error.localizedDescription }
            }
        }
    }

    @ViewBuilder private var options: some View {
        switch source {
        case .pdf(_, _, let title, _, _):
            Text(title).font(.headline).lineLimit(2)
            Toggle("Include note callouts", isOn: $callouts)
            Text("Flatten saved ink and highlights into a shareable copy. Callouts appear beside the annotated pages.")
                .foregroundStyle(.secondary)
        case .notes(let store, _):
            Picker("Format", selection: $format) {
                ForEach(NotesArchive.Format.allCases, id: \.self) { Text($0.rawValue) }
            }.pickerStyle(.segmented)
            if store.tag != nil || store.projectID != nil {
                Picker("Collection", selection: $scope) {
                    Text("All notes").tag(NotesArchive.Scope.all)
                    if let tag = store.tag { Text("#" + tag).tag(NotesArchive.Scope.tag(tag)) }
                    if let id = store.projectID { Text("Project").tag(NotesArchive.Scope.project(id)) }
                }.pickerStyle(.segmented)
                if case .project(let id) = scope {
                    Text(store.projects.first { $0.id == id }?.name ?? "Current project").font(.headline)
                }
            } else {
                Text("All saved notes").font(.headline)
                Text("Select a tag or open a project in Notes to export a smaller collection.").foregroundStyle(.secondary)
            }
            Text(format == .site ? "Open index.html in a browser to read offline." :
                 "Includes YAML metadata, wikilinks and a media folder.").font(.callout)
        }
    }

    private static func background<T: Sendable>(_ body: @escaping @Sendable () async throws -> T) async throws -> T {
        let job = Task.detached(priority: .userInitiated, operation: body)
        return try await withTaskCancellationHandler { try await job.value } onCancel: { job.cancel() }
    }

    private func prepare() async throws -> ExportCopy {
        let report: @Sendable (Int, Int) -> Void = { n, total in
            guard n % max(1, total / 100) == 0 || n == total else { return }
            Task { @MainActor in
                guard working, copy == nil else { return }
                progress = Double(n) / Double(total)
                status = "\(n) of \(total)"
            }
        }
        switch source {
        case .pdf(let file, let book, let title, let cards, let hidden):
            let include = callouts
            return try await Self.background {
                let result = try ExportCopy(name: NotesArchive.stem(title, fallback: "Document") + " annotated.pdf")
                try AnnotatedPDF.write(source: file, to: result.file, book: book, cards: cards,
                                       callouts: include, hideNumbers: hidden, progress: report)
                return result
            }
        case .notes(let store, let references):
            let selected = format, collection = scope, media = store.media, db = store.database
            let entries = selected == .site ? await references() : []
            return try await Self.background {
                let archive = try await NotesArchive.read(db, scope: collection)
                let result = try ExportCopy(name: NotesArchive.stem(archive.title, fallback: "Notes") + " " + selected.rawValue)
                try await archive.write(to: result.file, format: selected, media: media, entries: entries, progress: report)
                return result
            }
        }
    }
}

final class ExportCopy: Sendable {
    let file: URL

    init(name: String) throws {
        let fm = FileManager.default
        let root = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try fm.createDirectory(at: root, withIntermediateDirectories: false)
        file = root.appendingPathComponent(name)
    }

    deinit { try? FileManager.default.removeItem(at: file.deletingLastPathComponent()) }

    func save(in folder: URL) throws -> URL {
        let access = folder.startAccessingSecurityScopedResource()
        defer { if access { folder.stopAccessingSecurityScopedResource() } }
        let fm = FileManager.default
        let draft = folder.appendingPathComponent(".\(UUID())")
        defer { try? fm.removeItem(at: draft) }
        try fm.copyItem(at: file, to: draft)
        try Task.checkCancellation()
        var destination = folder.appendingPathComponent(file.lastPathComponent)
        let ext = file.pathExtension == "pdf" ? ".pdf" : ""
        let stem = file.lastPathComponent.dropLast(ext.count)
        var n = 2
        while fm.fileExists(atPath: destination.path) {
            destination = folder.appendingPathComponent("\(stem) \(n)\(ext)")
            n += 1
        }
        try fm.moveItem(at: draft, to: destination)
        return destination
    }
}
