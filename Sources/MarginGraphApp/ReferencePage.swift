import AppKit
import MarginGraphCore
import SwiftUI

struct ReferencePage: View {
    @ObservedObject var workspace: ReferenceWorkspace
    @ObservedObject var model: AppModel
    @Binding var search: String
    @FocusState private var isSearchFocused: Bool
    @State private var studyMatch: StudyMatch?
    @State private var linkEditor: LinkEditor?
    @State private var linkRevision = 0
    @State private var editor: Editor?
    @State private var pendingDelete: Deletion?
    @State private var pendingNote: BibTeXEntry?
    @State private var noteToOpen: (BibTeXEntry, OrgExporter.ReferenceKind)?
    @State private var isLookupPresented = false
    @State private var lookupInput = ""

    private struct StudyRequest: Equatable {
        let file: URL
        let entry: BibTeXEntry
        let library: ObjectIdentifier
        let revision: Int
    }

    private struct StudyMatch {
        let request: StudyRequest
        let target: ReferenceStudyTarget
    }

    private struct LinkEditor: Identifiable {
        let id = UUID()
        let match: StudyMatch
    }

    private struct Editor: Identifiable {
        let id = UUID()
        let file: URL
        let original: BibTeXEntry?
        let draft: BibTeXEntryDraft
    }

    private struct Deletion {
        let file: URL
        let entry: BibTeXEntry
    }

    private var matchingEntries: [BibTeXEntry] {
        workspace.matching(search)
    }

    private var selected: BibTeXEntry? {
        workspace.entries.first { $0.key == workspace.selectedEntryKey }
    }

    private var studyRequest: StudyRequest? {
        guard let entry = selected, let file = workspace.selectedFile else { return nil }
        return StudyRequest(file: file, entry: entry, library: ObjectIdentifier(model.database), revision: linkRevision)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            header
            Divider()
            if workspace.files.isEmpty {
                ReferenceLayout.emptyWorkspace()
            } else {
                GeometryReader { geometry in
                    HStack(alignment: .top, spacing: 0) {
                        entryList.frame(width: geometry.size.width * ReferenceLayout.listFraction)
                        Divider()
                        entryDetail.frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                    }
                    .frame(width: geometry.size.width, height: geometry.size.height, alignment: .topLeading)
                }
            }
            if let message = workspace.message {
                Divider()
                Label(message, systemImage: "info.circle")
                    .font(.callout)
                    .padding(12)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .background(MarginNoteTheme.shelfBackground)
        .task { workspace.execute { try await workspace.reload() } }
        .onChange(of: workspace.entries) { _, entries in
            if !entries.contains(where: { $0.key == workspace.selectedEntryKey }) { workspace.selectedEntryKey = nil }
        }
        .task(id: studyRequest) { [request = studyRequest] in
            guard let request else { return }
            do {
                let target = try await model.referenceStudyTarget(for: request.entry, bibliography: request.file)
                if !Task.isCancelled { studyMatch = StudyMatch(request: request, target: target) }
            } catch {
                if !Task.isCancelled {
                    workspace.message = error.localizedDescription
                    studyMatch = StudyMatch(request: request, target: ReferenceStudyTarget())
                }
            }
        }
        .sheet(item: $linkEditor) { editor in
            let match = editor.match
            ReferenceNotebookPicker(topics: model.topics, cardCounts: model.cardCounts, selectedID: match.target.topic?.id,
                                    canReset: match.target.isSaved) { topic in
                guard match.request.library == ObjectIdentifier(model.database) else {
                    throw ReferenceStudyError.cannotOpenNotebook
                }
                try model.database.chooseStudyNotebook(topic?.id, bibliography: match.request.file,
                                                       key: match.request.entry.key)
                linkRevision += 1
                linkEditor = nil
            }
        }
        .sheet(item: $editor) { item in
            ReferenceEntryEditor(draft: item.draft, isEditing: item.original != nil) { entry in
                try await workspace.save(entry, replacing: item.original, in: item.file)
                workspace.selectedEntryKey = entry.key
            }
        }
        .referenceLookupAlert(isPresented: $isLookupPresented, input: $lookupInput) { number in
            guard let file = workspace.selectedFile else { return }
            workspace.execute { try await show(workspace.proposeIdentifier(number), in: file) }
        }
        .sheet(item: $pendingNote, onDismiss: openPendingNote) { entry in
            LiteratureNoteChoice(entry: entry, cancel: { pendingNote = nil }) { kind in
                queueNote(entry, kind: kind)
            }
        }
        .alert("Delete reference?", isPresented: Binding(
            get: { pendingDelete != nil }, set: { if !$0 { pendingDelete = nil } }
        ), presenting: pendingDelete) { deletion in
            Button("Cancel", role: .cancel) {}
            Button("Delete", role: .destructive) {
                workspace.execute { try await workspace.delete(deletion.entry, from: deletion.file) }
                workspace.selectedEntryKey = nil
            }
        } message: { deletion in
            Text("“\(deletion.entry.key)” will be removed from \(deletion.file.lastPathComponent). Existing Org notes may still cite this key.")
        }
    }

    private var header: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text("Reference").font(.title2.bold())
                if workspace.busy { ProgressView().controlSize(.small).accessibilityLabel("Working") }
                Spacer()
                Button("Open Bibliography…") { workspace.execute { try await workspace.chooseBibliographies() } }
                Button("New Bibliography…") { workspace.execute { try await workspace.createBibliography() } }
            }.frame(minHeight: MarginNoteTheme.topToolbarHeight)
            HStack {
                Button("Literature Folder…") { workspace.execute { await workspace.chooseLiteratureDirectory() } }
                Text(workspace.literatureDirectory?.path ?? "Choose the literature folder inside your Org-roam directory.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .truncationMode(.middle)
            }
            if !workspace.files.isEmpty {
                ScrollView(.horizontal) {
                    HStack(spacing: ReferenceLayout.tabSpacing) {
                        ForEach(workspace.files, id: \.self) { file in
                            let selected = workspace.selectedFile == file
                            Button { workspace.select(file) } label: {
                                ReferenceTabLabel(name: file.lastPathComponent, selected: selected)
                            }
                            .buttonStyle(.plain)
                            .hoverHint(file.path)
                            .accessibilityAddTraits(selected ? .isSelected : [])
                        }
                        Button("Close") { workspace.closeSelectedBibliography() }
                        Button("Reload") { workspace.execute { try await workspace.reload() } }
                    }
                }
                .scrollIndicators(.hidden)
                .frame(height: 28)
            }
        }
        .padding(.horizontal, ReferenceLayout.headerInset)
        .padding(.bottom, 12)
        .background(MarginNoteTheme.headerBarBackground)
        .disabled(workspace.busy)
    }

    private var entryList: some View {
        VStack(spacing: 0) {
            VStack(spacing: ReferenceLayout.actionSpacing) {
                ReferenceSearchBar(text: $search, focus: $isSearchFocused) {
                    TextField(ReferenceLayout.searchPrompt, text: $search)
                }
                HStack(spacing: ReferenceLayout.actionSpacing) {
                    Button("Add Entry…") {
                        guard let file = workspace.selectedFile else { return }
                        editor = Editor(file: file, original: nil, draft: BibTeXEntryDraft())
                    }
                    Button("Lookup…") { lookupInput = ""; isLookupPresented = true }
                    Button("From PDF…") {
                        guard let file = workspace.selectedFile else { return }
                        workspace.execute {
                            guard let pdf = await workspace.choosePDF() else { return }
                            try await show(workspace.proposePDF(pdf), in: file)
                        }
                    }
                    Spacer(minLength: 0)
                }
                .controlSize(.small)
                .disabled(workspace.busy || workspace.selectedFile == nil)
            }
            .padding(ReferenceLayout.searchInset)

            let rows = matchingEntries
            List(selection: $workspace.selectedEntryKey) {
                ForEach(rows.indices, id: \.self) { index in
                    let entry = rows[index]
                    ReferenceRow(entry: entry)
                        .tag(entry.key)
                }
            }
            Text(ReferenceLayout.countLabel(rows.count))
                .font(.caption)
                .foregroundStyle(.secondary)
                .padding(8)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    @ViewBuilder
    private var entryDetail: some View {
        if let entry = selected, let file = workspace.selectedFile {
            ReferenceEntryDetail(entry: entry) {
                editButtons(for: entry, in: file)
                    .disabled(workspace.busy)
                CloudCitationButton(entry, file: file)
            } study: {
                if let studyMatch, studyMatch.request == studyRequest {
                    Divider()
                    studySection(studyMatch)
                        .disabled(workspace.busy)
                    if !studyMatch.target.isSaved {
                        SuggestedPDFs(entry: entry, bibliography: file, database: model.database) {
                            model.reloadLibrary()
                            linkRevision += 1
                        }
                        .id(studyMatch.request.library)
                    }
                    ReferenceZettelNotesSection(entry: entry, document: studyMatch.target.document)
                }
            }
        } else {
            ReferenceLayout.selectionPrompt
        }
    }

    private func studySection(_ match: StudyMatch) -> some View {
        let request = match.request
        return ReferenceStudyControls(target: match.target, canLink: !model.topics.isEmpty) { _ in
            workspace.execute {
                guard request.library == ObjectIdentifier(model.database) else { return }
                try await model.openReferenceStudy(match.target, entry: request.entry, bibliography: request.file)
            }
        } link: {
            linkEditor = LinkEditor(match: match)
        } locate: {
            workspace.execute {
                guard let pdf = await workspace.choosePDF(title: "Locate the Reference PDF"),
                      request.library == ObjectIdentifier(model.database) else { return }
                try await model.openReferenceStudy(match.target, entry: request.entry,
                                             bibliography: request.file, locatedPDF: pdf)
            }
        }
    }

    @ViewBuilder
    private func editButtons(for entry: BibTeXEntry, in file: URL) -> some View {
        Button("Edit…") {
            workspace.execute {
                editor = Editor(file: file, original: entry, draft: try BibTeXEntryDraft(entry))
            }
        }
        Button("Open Literature Note…") { pendingNote = entry }
        Button("Delete…", role: .destructive) { pendingDelete = Deletion(file: file, entry: entry) }
    }

    private func queueNote(_ entry: BibTeXEntry, kind: OrgExporter.ReferenceKind) {
        noteToOpen = (entry, kind)
        pendingNote = nil
    }

    private func openPendingNote() {
        guard let (entry, kind) = noteToOpen else { return }
        noteToOpen = nil
        workspace.execute {
            if let url = try await workspace.literatureNote(for: entry, kind: kind), !NSWorkspace.shared.open(url) {
                NSWorkspace.shared.activateFileViewerSelecting([url])
            }
        }
    }

    private func show(_ proposal: ReferenceWorkspace.Proposal, in file: URL) async throws {
        if let existingFile = proposal.existingFile {
            try await workspace.showExisting(existingFile)
            workspace.selectedEntryKey = proposal.entry.key
            workspace.message = "This reference is already in \(existingFile.lastPathComponent)."
            return
        }
        editor = Editor(file: file, original: nil, draft: try BibTeXEntryDraft(proposal.entry))
    }
}
