import SwiftUI

public struct ZettelWorkspace: View {
    @Bindable var store: ZettelWorkspaceStore
    let openCard: (UUID) -> Void
    let pick: (Bool) -> Void
    private let mirrorButton: ((Bool) -> AnyView)?
    private let mirrorBanner: (() -> AnyView)?
    @Environment(\.scenePhase) private var scenePhase
    @State private var showingGraph = false
    @State private var expanded = true
    @State private var project: ZettelProject?
    @State private var removing: ZettelProject?

    public init(store: ZettelWorkspaceStore, openCard: @escaping (UUID) -> Void, pick: @escaping (Bool) -> Void,
                mirrorButton: ((Bool) -> AnyView)? = nil, mirrorBanner: (() -> AnyView)? = nil) {
        self.mirrorButton = mirrorButton
        self.mirrorBanner = mirrorBanner
        self.store = store
        self.openCard = openCard
        self.pick = pick
    }

    public var body: some View {
        GeometryReader { geometry in
            let width = geometry.size.width
            let compact = width < 640
            let splitInspector = width >= 930
            VStack(spacing: 0) {
                if !compact || store.draft == nil {
                    header(compact: compact, width: width)
                    rule
                }
                mirrorBanner?()
                if compact {
                    // Keep compact editing in this tab. A pushed destination can outlive the
                    // shelf underneath it when a citation switches to Reference.
                    if store.draft == nil { sidebar }
                    else { editor(compact: true, splitInspector: false) }
                } else {
                    HStack(spacing: 0) {
                        sidebar.frame(width: min(300, width * 0.38))
                        MarginNoteTheme.separatorColor.frame(width: 1)
                        editor(compact: false, splitInspector: splitInspector)
                        if splitInspector, store.inspector, store.mode != .fleeting, let draft = store.draft {
                            MarginNoteTheme.separatorColor.frame(width: 1)
                            ZettelInspector(store: store, draft: draft, openCard: openCard)
                                .frame(width: 260)
                        }
                    }
                }
            }
            .background(MarginNoteTheme.shelfBackground)
            .disabled(showingGraph)
            .accessibilityHidden(showingGraph)
            .overlay {
                if showingGraph {
                    ZettelGraphView(database: store.database, revision: store.graphRevision,
                                    close: { showingGraph = false }) { id in
                        showingGraph = false
                        store.open(id)
                    }
                }
            }
            .onChange(of: store.mode) { showingGraph = false }
            .clipped()
        }
        .tint(MarginNoteTheme.Toolbar.selection)
        .onAppear { store.refresh() }
        .onDisappear { store.cancelPreparation(); store.stopExcerptRead(); store.flushFleeting() }
        .onChange(of: scenePhase) { _, phase in
            if phase != .active { store.flushFleeting() }
        }
        .environment(\.colorScheme, .light)
        .alert("Discard unsaved changes?", isPresented: $store.confirmingDiscard) {
            Button("Keep Editing", role: .cancel) { store.resolveDiscard(false) }
            Button("Discard", role: .destructive) { store.resolveDiscard(true) }
        }
        .alert("Notes", isPresented: Binding(get: { store.error != nil }, set: { if !$0 { store.error = nil } })) {
            Button("OK") { store.error = nil }
        } message: { Text(store.error ?? "") }
        .alert("Delete project and all its notes?", isPresented: Binding(
            get: { removing != nil }, set: { if !$0 { removing = nil } }), presenting: removing
        ) { item in
            Button("Cancel", role: .cancel) {}
            Button("Delete", role: .destructive) { store.run { try store.deleteProject(item) } }
        } message: { Text($0.name) }
        .sheet(item: $project) { item in ProjectForm(store: store, project: item) }
        .sheet(isPresented: Binding(get: { store.report != nil }, set: { if !$0 { store.report = nil } })) {
            if let report = store.report {
                VStack(alignment: .leading, spacing: 16) {
                    HStack {
                        Text("Vault imported").font(.title2.bold())
                        Spacer()
                        Button("Done") { store.report = nil }
                    }
                    Text("\(report.importedNoteIDs.count) notes · \(report.images.count) images · \(report.bibliographies.count) bibliographies")
                    ScrollView {
                        LazyVStack(alignment: .leading, spacing: 10) {
                            if !report.legacyNotes.isEmpty {
                                Text("Legacy abstracts to review").font(.headline)
                                ForEach(report.legacyNotes.keys.sorted(by: { $0.uuidString < $1.uuidString }), id: \.self) { id in
                                    Text("\(id.uuidString) · \(report.legacyNotes[id] ?? "")")
                                }
                            }
                            ForEach(report.warnings.indices, id: \.self) { Text(report.warnings[$0]) }
                        }.textSelection(.enabled)
                    }
                }.padding(20).zettelSheet(height: 360)
            }
        }
    }

    private var rule: some View { MarginNoteTheme.separatorColor.frame(height: 1) }

    private func header(compact: Bool, width: CGFloat) -> some View {
        let stacked = compact && ((width < 400 && store.mode == .permanent) || (mirrorButton != nil && width < 500))
        let layout = stacked ? AnyLayout(VStackLayout(spacing: 0)) : AnyLayout(HStackLayout(spacing: 0))
        return layout {
            HStack(spacing: 2) {
                ForEach(ZettelMode.allCases, id: \.self) { mode in
                    Button {
                        if mode != store.mode { store.choose(mode) }
                    } label: {
                        HStack(spacing: 5) {
                            if !compact { Image(systemName: mode.icon) }
                            Text(mode.rawValue).font(.system(size: 13, weight: .medium))
                                .lineLimit(1).minimumScaleFactor(0.8)
                        }
                        .padding(.horizontal, compact ? 4 : 12)
                        .frame(maxWidth: compact ? .infinity : nil, minHeight: 30)
                        .background(store.mode == mode ? Color.white : .clear, in: RoundedRectangle(cornerRadius: 6))
                        .frame(height: 44).contentShape(Rectangle())
                    }.buttonStyle(.plain)
                        .accessibilityAddTraits(mode == store.mode ? .isSelected : [])
                }
            }.padding(.horizontal, 3)
                .background { RoundedRectangle(cornerRadius: 8).fill(.black.opacity(0.06)).frame(height: 36) }
            if !compact { Spacer() }
            headerTools(compact: compact)
        }.padding(.horizontal, compact ? 6 : 14)
            .frame(minHeight: MarginNoteTheme.topToolbarHeight)
            .background(MarginNoteTheme.headerBarBackground)
    }

    private func headerTools(compact: Bool) -> some View {
        HStack(spacing: 0) {
            mirrorButton?(compact)
            CloudZettelButton()
            if store.mode == .permanent {
                ZettelTool("Graph", "point.3.connected.trianglepath.dotted") { showingGraph = true }
                ZettelTool(store.showLiteratureInPermanent ? "Hide Literature Notes" : "Show Literature Notes",
                           store.showLiteratureInPermanent ? "eye" : "eye.slash", action: store.toggleLiterature)
                if store.importing {
                    ProgressView().controlSize(.small).frame(width: 44).accessibilityLabel("Importing vault")
                } else {
                    ZettelTool("Import Romantic Note Vault…", "square.and.arrow.down") { pick(true) }
                }
            }
            if !compact, store.mode != .fleeting, store.draft != nil { inspectorButton }
        }
    }

    private var inspectorButton: some View {
        ZettelTool("Links Inspector", store.inspector ? "sidebar.right.fill" : "sidebar.right") {
            store.inspector.toggle()
        }
    }

    private func closeEditor() { store.choose(store.mode, project: store.projectID) }

    @ViewBuilder private func editor(compact: Bool, splitInspector: Bool) -> some View {
        if let draft = store.draft {
            ZettelEditor(store: store, draft: draft, compact: compact, close: closeEditor,
                         openCard: openCard, pickImage: { pick(false) })
                .id(draft.id)
                .sheet(isPresented: Binding(
                    get: { !splitInspector && store.inspector && store.mode != .fleeting },
                    set: { if !$0 && !splitInspector { store.inspector = false } }
                )) {
                    VStack(spacing: 0) {
                        Button("Done") { store.inspector = false }
                            .frame(maxWidth: .infinity, minHeight: 44, alignment: .trailing).padding(.horizontal)
                        ZettelInspector(store: store, draft: draft, openCard: openCard, drawer: true)
                    }.zettelSheet(height: 420)
                }
        } else {
            ContentUnavailableView("Select a note", systemImage: store.mode.icon,
                                   description: Text("Choose a note or start a new one."))
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }

    private var sidebar: some View {
        VStack(alignment: .leading, spacing: 0) {
            if store.mode == .projects, store.projectID != nil {
                Button { store.choose(.projects) } label: {
                    Label(store.projects.first { $0.id == store.projectID }?.name ?? "All Projects",
                          systemImage: "chevron.left").lineLimit(1)
                }.buttonStyle(.plain).frame(minHeight: 44).padding(.horizontal)
            }
            if store.mode == .permanent || store.projectID != nil {
                TextField("Search notes · regex", text: Binding(get: { store.query }, set: { store.search($0) }))
                    .textFieldStyle(.roundedBorder).padding(12)
            }
            if store.mode == .projects && store.projectID == nil {
                newButton("New Project") { project = ZettelProject(name: "") }
                ScrollView {
                    LazyVStack(spacing: 0) {
                        ForEach(store.projects) { item in
                            HStack(spacing: 0) {
                                Button { store.choose(.projects, project: item.id) } label: {
                                    HStack {
                                        Image(systemName: "folder")
                                        Text(item.name).lineLimit(2)
                                        Spacer()
                                        Text("\(store.counts[item.id, default: 0])").foregroundStyle(.secondary)
                                    }.frame(minHeight: 48).contentShape(Rectangle())
                                }.buttonStyle(.plain)
                                ZettelTool("Rename Project", "pencil") { project = item }
                                ZettelTool("Delete Project", "trash") { removing = item }
                            }.padding(.leading, 14)
                            rule
                        }
                    }
                }
            } else {
                newButton(store.mode == .fleeting ? "New Fleeting" : store.mode == .projects ? "New Project Note" : "New Permanent",
                          action: store.newNote)
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 0) {
                        if store.mode == .fleeting { Text("Quick Notes").font(.headline).padding(14) }
                        if !store.loaded {
                            ProgressView().frame(maxWidth: .infinity).padding()
                        } else if store.notes.isEmpty {
                            Text(store.query.isEmpty ? "No notes yet" : "No matches")
                                .foregroundStyle(.secondary).padding(.horizontal, 14).padding(.vertical, 10)
                        }
                        ForEach(store.notes) { note in
                            Button { store.show(.existing(note)) } label: {
                                ZettelRow(note: note).background(store.draft?.id == note.id
                                    ? MarginNoteTheme.sidebarActiveIndicator.opacity(0.15) : .clear)
                            }.buttonStyle(.plain)
                            rule
                        }
                        if store.mode == .fleeting {
                            Button { expanded.toggle() } label: {
                                HStack {
                                    Image(systemName: expanded ? "chevron.down" : "chevron.right")
                                    Text("Reading Excerpts").font(.headline)
                                    Spacer()
                                    if store.loadingExcerpts { ProgressView().controlSize(.small) }
                                }.padding(.horizontal, 14).frame(height: 48).contentShape(Rectangle())
                            }.buttonStyle(.plain)
                            if expanded {
                                ForEach(store.excerpts) { item in
                                    VStack(alignment: .leading, spacing: 6) {
                                        Text(item.documentTitle ?? item.topicTitle).font(.caption).lineLimit(1).zettelBadge()
                                        Text(item.preview).lineLimit(3)
                                        HStack(spacing: 4) {
                                            Button("Open in Study") { openCard(item.id) }.frame(minHeight: 44)
                                            Spacer()
                                            ZettelTool("Distill to Literature", "book.closed") { store.show(.distill(item.card)) }
                                            ZettelTool("Promote to Permanent", "globe") { store.show(.promote(item.card)) }
                                        }
                                    }.padding(.horizontal, 14).padding(.top, 8)
                                    rule
                                }
                                if let offset = store.nextExcerpt {
                                    Button("Load more excerpts") { store.loadExcerpts(offset: offset) }
                                        .frame(maxWidth: .infinity, minHeight: 44)
                                        .disabled(store.loadingExcerpts)
                                }
                            }
                        }
                    }
                }
            }
        }.frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            .background(MarginNoteTheme.shelfBackground)
    }

    private func newButton(_ title: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Label(title, systemImage: "plus").font(.headline)
                .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading).padding(.horizontal, 14)
                .contentShape(Rectangle())
        }.buttonStyle(.plain).foregroundStyle(MarginNoteTheme.Toolbar.selection)
            .overlay(alignment: .bottom) { rule }
    }
}

struct ZettelRow: View {
    let note: ZettelNote
    var body: some View {
        VStack(alignment: .leading, spacing: 5) {
            Text(note.title.isEmpty ? String(note.body.prefix(180)) : note.title)
                .font(.headline).lineLimit(2).multilineTextAlignment(.leading)
            if !note.tags.isEmpty {
                Text(note.tags.map { "#" + $0 }.joined(separator: "  ")).font(.caption).lineLimit(1)
            }
            HStack {
                if note.kind == .literature {
                    Text(note.citationKey ?? "Literature").lineLimit(1).zettelBadge()
                }
                Text(note.updatedAt.formatted(date: .abbreviated, time: .shortened))
                    .foregroundStyle(.secondary).lineLimit(1)
            }.font(.caption)
        }.padding(14).frame(maxWidth: .infinity, alignment: .leading).contentShape(Rectangle())
    }
}

struct ZettelTool: View {
    let title: String
    let icon: String
    let action: () -> Void

    init(_ title: String, _ icon: String, action: @escaping () -> Void) {
        self.title = title
        self.icon = icon
        self.action = action
    }

    var body: some View {
        Button(action: action) {
            Image(systemName: icon).font(.system(size: 15))
                .frame(width: 44, height: 44).contentShape(Rectangle())
        }.buttonStyle(.plain).accessibilityLabel(title).help(title)
    }
}

extension View {
    func zettelBadge() -> some View {
        padding(.horizontal, 8).padding(.vertical, 4)
            .background(MarginNoteTheme.sidebarActiveIndicator.opacity(0.13), in: Capsule())
    }

    func zettelSheet(height: CGFloat) -> some View {
        self.background(MarginNoteTheme.shelfBackground).environment(\.colorScheme, .light)
            #if os(macOS)
            .frame(width: 460, height: height)
            #else
            .presentationDetents([.medium, .large])
            #endif
    }
}

private struct ProjectForm: View {
    let store: ZettelWorkspaceStore
    @State var project: ZettelProject
    @Environment(\.dismiss) private var dismiss
    @State private var error: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Project name").font(.headline)
            TextField("Name", text: $project.name).textFieldStyle(.roundedBorder)
            if let error { Text(error).foregroundStyle(.red) }
            HStack {
                Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction)
                Spacer()
                Button("Save") {
                    do { try store.saveProject(project); dismiss() }
                    catch { self.error = error.localizedDescription }
                }.keyboardShortcut(.defaultAction)
            }
        }.padding(20).zettelSheet(height: 200)
    }
}
