import SwiftUI

public struct ZettelWorkspace: View {
    @Bindable var store: ZettelWorkspaceStore
    @Binding var isSearchPresented: Bool
    @Binding var searchQuery: String
    @FocusState private var searchFocused: Bool
    @State private var contextItem: ZettelListItem?
    @State private var deleting: ZettelListItem?
    let openCard: (UUID) -> Void
    let pick: (Bool) -> Void
    private let mirrorButton: ((Bool) -> AnyView)?
    private let mirrorBanner: (() -> AnyView)?
    @Environment(\.scenePhase) private var scenePhase
    @State private var showingGraph = false
    @State private var expanded = true
    @State private var project: ZettelProject?
    @State private var removing: ZettelProject?

    public init(store: ZettelWorkspaceStore, isSearchPresented: Binding<Bool>, searchQuery: Binding<String>,
                openCard: @escaping (UUID) -> Void, pick: @escaping (Bool) -> Void,
                mirrorButton: ((Bool) -> AnyView)? = nil, mirrorBanner: (() -> AnyView)? = nil) {
        _isSearchPresented = isSearchPresented
        _searchQuery = searchQuery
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
                if !compact || store.draft == nil || searchFocused {
                    header(compact: compact, width: width)
                    rule
                }
                mirrorBanner?()
                if compact {
                    // Keep compact editing in this tab. A pushed destination can outlive the
                    // shelf underneath it when a citation switches to Reference.
                    if store.draft == nil || searchFocused { sidebar }
                    else { editor(compact: true, splitInspector: false) }
                } else {
                    HStack(spacing: 0) {
                        sidebar.frame(width: min(300, width * 0.38))
                        MarginNoteTheme.separatorColor.frame(width: 1)
                        editor(compact: false, splitInspector: splitInspector)
                        if splitInspector, store.inspector, store.supportsInspector, let draft = store.draft {
                            MarginNoteTheme.separatorColor.frame(width: 1)
                            ZettelInspector(store: store, draft: draft)
                                .frame(width: 260)
                        }
                    }
                }
            }
            .background(MarginNoteTheme.shelfBackground)
            .overlayPreferenceValue(RowMenuAnchor.self) { anchor in
                if let contextItem, let anchor {
                    GeometryReader { proxy in
                        let row = proxy[anchor]
                        let width = min(200, max(0, proxy.size.width - 16))
                        ZStack(alignment: .topLeading) {
                            Color.black.opacity(0.001).onTapGesture { self.contextItem = nil }
                            Button(role: .destructive) {
                                deleting = contextItem
                                self.contextItem = nil
                            } label: {
                                Label(contextItem.study == nil ? "Delete Note" : "Delete Study Card", systemImage: "trash")
                                    .frame(width: width, height: 44).contentShape(Rectangle())
                            }.buttonStyle(.plain).foregroundStyle(.red).appTooltip(contextItem.study == nil ? "Delete Note" : "Delete Study Card")
                                .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 10))
                                .shadow(radius: 4)
                                .offset(x: min(max(8, row.midX - width / 2), proxy.size.width - width - 8),
                                        y: max(8, min(row.midY, proxy.size.height - 52)))
                        }
                        #if os(macOS)
                        .onExitCommand { self.contextItem = nil }
                        #endif
                    }
                }
            }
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
        .tooltipContainer()
        .tint(MarginNoteTheme.Toolbar.selection)
        .onChange(of: isSearchPresented, initial: true) { _, presented in
            if presented {
                showingGraph = false
                searchFocused = true
                if store.globalQuery != searchQuery { store.searchAll(searchQuery) }
            } else {
                searchFocused = false
                searchQuery = ""
                if store.searching { store.searchAll("") }
            }
        }
        .onChange(of: searchQuery) { _, value in
            if isSearchPresented { store.searchAll(value) }
        }
        .alert(deleting?.study == nil ? "Delete this note?" : "Delete this Study card and its links?",
               isPresented: Binding(get: { deleting != nil }, set: { if !$0 { deleting = nil } }),
               presenting: deleting) { item in
            Button("Cancel", role: .cancel) {}.appTooltip("Cancel")
            Button("Delete", role: .destructive) { store.run { try store.delete(item) } }.appTooltip("Delete")
        }
        .onAppear { store.refresh() }
        .onDisappear { store.cancelPreparation(); store.suspendReads(); store.flushFleeting() }
        .onChange(of: scenePhase) { _, phase in
            if phase != .active { store.flushFleeting() }
        }
        .environment(\.colorScheme, .light)
        .alert("Discard unsaved changes?", isPresented: $store.confirmingDiscard) {
            Button("Keep Editing", role: .cancel) { store.resolveDiscard(false) }.appTooltip("Keep Editing")
            Button("Discard", role: .destructive) { store.resolveDiscard(true) }.appTooltip("Discard Changes")
        }
        .alert("Notes", isPresented: Binding(get: { store.error != nil }, set: { if !$0 { store.error = nil } })) {
            Button("OK") { store.error = nil }.appTooltip("OK")
        } message: { Text(store.error ?? "") }
        .alert("Delete project and all its notes?", isPresented: Binding(
            get: { removing != nil }, set: { if !$0 { removing = nil } }), presenting: removing
        ) { item in
            Button("Cancel", role: .cancel) {}.appTooltip("Cancel")
            Button("Delete", role: .destructive) { store.run { try store.deleteProject(item) } }.appTooltip("Delete Project")
        } message: { Text($0.name) }
        .sheet(item: $project) { item in ProjectForm(store: store, project: item) }
        .sheet(isPresented: Binding(get: { store.report != nil }, set: { if !$0 { store.report = nil } })) {
            if let report = store.report {
                VStack(alignment: .leading, spacing: 16) {
                    HStack {
                        Text("Vault imported").font(.title2.bold())
                        Spacer()
                        Button("Done") { store.report = nil }.appTooltip("Done")
                    }
                    Text("\(report.importedNoteIDs.count) notes · \(report.images.count) images · \(report.bibliographies.count) bibliographies")
                    ScrollView {
                        LazyVStack(alignment: .leading, spacing: 10) {
                            if report.deduplicatedStudyCards + report.matchedByLegacyURL > 0 {
                                Text("\(report.deduplicatedStudyCards + report.matchedByLegacyURL) Study cards reused · \(report.matchedReferences.count) references matched")
                            }
                            ForEach(report.missingCitationKeys.sorted(), id: \.self) { Text("Missing bibliography entry \($0)") }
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
        let stacked = width < 680
        let condensed = width < 900
        let layout = stacked ? AnyLayout(VStackLayout(spacing: 0)) : AnyLayout(HStackLayout(spacing: 0))
        return layout {
            HStack(spacing: 2) {
                ForEach(ZettelMode.allCases, id: \.self) { mode in
                    Button {
                        if mode != store.mode || isSearchPresented {
                            isSearchPresented = false
                            store.choose(mode)
                        }
                    } label: {
                        HStack(spacing: 5) {
                            if !condensed { Image(systemName: mode.icon) }
                            Text(mode.rawValue).font(.system(size: 13, weight: .medium))
                                .lineLimit(1).minimumScaleFactor(0.8)
                        }
                        .padding(.horizontal, condensed ? 3 : 10)
                        .frame(maxWidth: condensed ? .infinity : nil, minHeight: 30)
                        .background(store.mode == mode ? Color.white : .clear, in: RoundedRectangle(cornerRadius: 6))
                        .frame(height: 44).contentShape(Rectangle())
                    }.buttonStyle(.plain)
                        .appTooltip(mode.rawValue)
                        .accessibilityAddTraits(mode == store.mode ? .isSelected : [])
                }
            }.padding(.horizontal, 3)
                .background { RoundedRectangle(cornerRadius: 8).fill(.black.opacity(0.06)).frame(height: 36) }
            if !stacked { Spacer(minLength: 4) }
            if width < 332 {
                ScrollView(.horizontal, showsIndicators: false) { headerTools(compact: compact, condensed: true) }
            } else { headerTools(compact: compact, condensed: condensed) }
        }.padding(.horizontal, compact ? 6 : 14)
            .frame(minHeight: MarginNoteTheme.topToolbarHeight)
            .background(MarginNoteTheme.headerBarBackground)
    }

    private func headerTools(compact: Bool, condensed: Bool) -> some View {
        HStack(spacing: 0) {
            ZettelTool("Search All Notes", isSearchPresented ? "magnifyingglass.circle.fill" : "magnifyingglass") {
                isSearchPresented.toggle()
            }
            ZettelHistoryTools(store: store)
            mirrorButton?(condensed)
            CloudZettelButton()
            if store.mode == .permanent {
                ZettelTool("Graph", "point.3.connected.trianglepath.dotted") { showingGraph = true }
                ZettelTool(store.showLiteratureInPermanent ? "Hide Literature Notes" : "Show Literature Notes",
                           store.showLiteratureInPermanent ? "eye" : "eye.slash", action: store.toggleLiterature)
                if store.importing {
                    ProgressView().controlSize(.small).frame(width: 44).accessibilityLabel("Importing vault")
                } else {
                    ZettelTool("Import Vault…", "square.and.arrow.down") { pick(true) }
                }
            }
            if !compact, store.supportsInspector, store.draft != nil { inspectorButton }
        }
    }

    private var inspectorButton: some View {
        ZettelTool("Links Inspector", store.inspector ? "sidebar.right.fill" : "sidebar.right") {
            store.inspector.toggle()
        }
    }

    private func closeEditor() {
        store.choose(store.mode, project: store.projectID)
    }

    @ViewBuilder private func editor(compact: Bool, splitInspector: Bool) -> some View {
        if let draft = store.draft {
            ZettelEditor(store: store, draft: draft, compact: compact, close: closeEditor,
                         openCard: openCard, pickImage: { pick(false) })
                .id(draft.id)
                .sheet(isPresented: Binding(
                    get: { !splitInspector && store.inspector && store.supportsInspector },
                    set: { if !$0 && !splitInspector { store.inspector = false } }
                )) {
                    VStack(spacing: 0) {
                        Button("Done") { store.inspector = false }.appTooltip("Done")
                            .frame(maxWidth: .infinity, minHeight: 44, alignment: .trailing).padding(.horizontal)
                        ZettelInspector(store: store, draft: draft, drawer: true)
                    }.zettelSheet(height: 420)
                }
        } else {
            ContentUnavailableView("Select a note", systemImage: store.mode.icon,
                                   description: Text("Choose a note or start a new one."))
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }

    private var searchBar: some View {
        HStack(spacing: 0) {
            TextField("Search all notes · regex", text: $searchQuery)
                .textFieldStyle(.roundedBorder).focused($searchFocused)
                .accessibilityLabel("Search all notes")
                #if os(iOS)
                .textInputAutocapitalization(.never).autocorrectionDisabled()
                #endif
            if !searchQuery.isEmpty {
                ZettelTool("Clear Search", "xmark.circle.fill") { searchQuery = ""; searchFocused = true }
            }
            ZettelTool("Close Search", "xmark") { isSearchPresented = false }
                .keyboardShortcut(.cancelAction)
        }.padding(.leading, 12)
            .onAppear { searchFocused = true }
    }

    private var sidebar: some View {
        VStack(alignment: .leading, spacing: 0) {
            if isSearchPresented { searchBar }
            if !store.searching {
                if store.mode == .projects, store.projectID != nil {
                    Button { store.choose(.projects) } label: {
                        Label(store.projects.first { $0.id == store.projectID }?.name ?? "All Projects",
                              systemImage: "chevron.left").lineLimit(1)
                    }.buttonStyle(.plain).frame(minHeight: 44).padding(.horizontal).appTooltip("All Projects")
                }
                if !isSearchPresented && (store.mode == .permanent || store.projectID != nil) {
                    TextField("Search notes · regex", text: Binding(get: { store.query }, set: { store.search($0) }))
                        .textFieldStyle(.roundedBorder).padding(12)
                }
            }
            if !store.searching && store.mode == .projects && store.projectID == nil {
                projectsList
            } else {
                if !store.searching {
                    newButton(store.mode == .projects ? "New Project Note" : "New " + store.mode.rawValue) {
                        searchFocused = false
                        store.newNote()
                    }
                }
                noteList
            }
        }.frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            .background(MarginNoteTheme.shelfBackground)
    }

    private var projectsList: some View {
        VStack(spacing: 0) {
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
                            }.buttonStyle(.plain).appTooltip("Open " + item.name)
                            ZettelTool("Rename Project", "pencil") { project = item }
                            ZettelTool("Delete Project", "trash") { removing = item }
                        }.padding(.leading, 14)
                        rule
                    }
                }
            }
        }
    }

    private var noteList: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 0) {
                if !store.searching && store.mode == .fleeting { Text("Quick Notes").font(.headline).padding(14) }
                if !store.loaded {
                    ProgressView().frame(maxWidth: .infinity).padding()
                } else if store.mixedList ? store.results.isEmpty : store.notes.isEmpty {
                    Text(store.searching || !store.query.isEmpty ? "No matches" : "No notes yet")
                        .foregroundStyle(.secondary).padding(.horizontal, 14).padding(.vertical, 10)
                }
                if store.mixedList {
                    ForEach(store.results) { item in row(item) }
                    loadMore
                } else {
                    ForEach(store.notes) { note in row(.note(note)) }
                    if store.mode == .fleeting { readingExcerpts }
                }
            }
        }.id(store.mode.rawValue + store.globalQuery)
    }

    @ViewBuilder private var loadMore: some View {
        if let offset = store.nextExcerpt {
            let label = store.mixedList ? "Load more" : "Load more excerpts"
            Button(label) { store.loadExcerpts(offset: offset) }
                .frame(maxWidth: .infinity, minHeight: 44)
                .appTooltip(label).disabled(store.loadingExcerpts)
        }
    }

    @ViewBuilder private var readingExcerpts: some View {
        Button { expanded.toggle() } label: {
            HStack {
                Image(systemName: expanded ? "chevron.down" : "chevron.right")
                Text("Reading Excerpts").font(.headline)
                Spacer()
                if store.loadingExcerpts { ProgressView().controlSize(.small) }
            }.padding(.horizontal, 14).frame(height: 48).contentShape(Rectangle())
        }.buttonStyle(.plain).appTooltip(expanded ? "Hide Reading Excerpts" : "Show Reading Excerpts")
        if expanded {
            ForEach(store.excerpts) { item in row(.study(item)) }
            loadMore
        }
    }

    @ViewBuilder private func row(_ item: ZettelListItem) -> some View {
        let note = item.note
        let study = item.study
        let project = store.projects.first { $0.id == note.projectId }?.name
        let kind = project.map { "Project · " + $0 } ?? note.kind.rawValue.capitalized
        let title = note.title.isEmpty ? String((study?.preview ?? note.body).prefix(100)) : note.title
        VStack(spacing: 0) {
            Button {
                #if os(iOS)
                // A simultaneous long press can also send Button's release.
                guard contextItem == nil else { return }
                #endif
                searchFocused = false
                if let study { store.editStudy(study) } else { store.show(.existing(note)) }
            } label: {
                ZettelRow(note: note, study: study, kind: store.searching ? kind : nil)
                    .background(store.draft?.id == note.id ? MarginNoteTheme.sidebarActiveIndicator.opacity(0.15) : .clear)
            }.buttonStyle(.plain).appTooltip(study == nil ? "Open Note" : "Edit Study Card")
                .accessibilityLabel(kind + " · " + title)
                #if os(macOS)
                .overlay { SecondaryClick { contextItem = item } }
                #else
                .simultaneousGesture(LongPressGesture().onEnded { _ in contextItem = item })
                #endif
                .anchorPreference(key: RowMenuAnchor.self, value: .bounds) { contextItem?.id == item.id ? $0 : nil }
            if let study, !store.searching && note.kind == .fleeting {
                HStack(spacing: 4) {
                    Button("Open in Study") { openCard(study.id) }.appTooltip("Open in Study")
                    Spacer(minLength: 0)
                    ZettelTool("Distill to Literature", "book.closed") { store.show(.distill(study.card)) }
                    ZettelTool("Promote to Permanent", "globe") { store.show(.promote(study.card)) }
                }.padding(.horizontal, 14)
            }
            rule
        }
    }

    private func newButton(_ title: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Label(title, systemImage: "plus").font(.headline)
                .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading).padding(.horizontal, 14)
                .contentShape(Rectangle())
        }.buttonStyle(.plain).foregroundStyle(MarginNoteTheme.Toolbar.selection)
            .appTooltip(title)
            .overlay(alignment: .bottom) { rule }
    }
}

struct ZettelRow: View {
    let note: ZettelNote
    var study: FleetingExcerptItem? = nil
    var kind: String? = nil
    var body: some View {
        VStack(alignment: .leading, spacing: 5) {
            if let kind { Text(kind).font(.caption.weight(.medium)).lineLimit(1).zettelBadge() }
            Text(note.title.isEmpty ? String((study?.preview ?? note.body).prefix(180)) : note.title)
                .font(.headline).lineLimit(2).multilineTextAlignment(.leading)
            if !note.tags.isEmpty {
                Text(note.tags.map { "#" + $0 }.joined(separator: "  ")).font(.caption).lineLimit(1)
            }
            if study != nil || (note.kind == .literature && (kind == nil || note.citationKey != nil || note.pageOrLocation != nil)) {
                HStack(spacing: 5) {
                    if let source = note.citationKey ?? study?.documentTitle ?? study?.topicTitle {
                        Text(source).lineLimit(1).zettelBadge()
                    } else if kind == nil { Text("Literature").zettelBadge() }
                    if let location = note.pageOrLocation, !location.isEmpty {
                        Text(location).lineLimit(1).zettelBadge().layoutPriority(1)
                    }
                }.font(.caption)
            }
            Text(note.updatedAt.formatted(date: .abbreviated, time: .shortened))
                .font(.caption).foregroundStyle(.secondary).lineLimit(1)
        }.padding(14).frame(maxWidth: .infinity, alignment: .leading).contentShape(Rectangle())
    }
}

struct ZettelHistoryTools: View {
    let store: ZettelWorkspaceStore

    var body: some View {
        HStack(spacing: 0) {
            ZettelTool(store.undoTitle, "arrow.uturn.backward", action: store.undo)
                .disabled(!store.canUndo).accessibilityIdentifier("notesUndo")
            ZettelTool(store.redoTitle, "arrow.uturn.forward", action: store.redo)
                .disabled(!store.canRedo).accessibilityIdentifier("notesRedo")
        }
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
        }.buttonStyle(.plain).appTooltip(title)
    }
}

extension View {
    func zettelBadge() -> some View {
        padding(.horizontal, 8).padding(.vertical, 4)
            .background(MarginNoteTheme.sidebarActiveIndicator.opacity(0.13), in: Capsule())
    }

    func zettelSheet(height: CGFloat) -> some View {
        self.tooltipContainer().background(MarginNoteTheme.shelfBackground).environment(\.colorScheme, .light)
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
                Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction).appTooltip("Cancel")
                Spacer()
                Button("Save") {
                    do { try store.saveProject(project); dismiss() }
                    catch { self.error = error.localizedDescription }
                }.keyboardShortcut(.defaultAction).appTooltip("Save Project")
            }
        }.padding(20).zettelSheet(height: 200)
    }
}

private struct RowMenuAnchor: PreferenceKey {
    static var defaultValue: Anchor<CGRect>? { nil }
    static func reduce(value: inout Anchor<CGRect>?, nextValue: () -> Anchor<CGRect>?) {
        if let next = nextValue() { value = next }
    }
}

#if os(macOS)
private struct SecondaryClick: NSViewRepresentable {
    let action: () -> Void
    func makeNSView(context: Context) -> Target { Target() }
    func updateNSView(_ view: Target, context: Context) { view.action = action }

    final class Target: NSView {
        var action: (() -> Void)?
        override func hitTest(_ point: NSPoint) -> NSView? {
            guard let event = NSApp.currentEvent, event.type == .rightMouseDown ||
                    (event.type == .leftMouseDown && event.modifierFlags.contains(.control)) else { return nil }
            return super.hitTest(point)
        }
        override func rightMouseDown(with event: NSEvent) { action?() }
        override func mouseDown(with event: NSEvent) { action?() }
    }
}
#endif
