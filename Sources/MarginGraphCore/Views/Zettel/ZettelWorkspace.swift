import SwiftUI

public struct ZettelWorkspace: View {
    @Bindable var store: ZettelWorkspaceStore
    @Binding var isSearchPresented: Bool
    @Binding var searchQuery: String
    @FocusState private var searchFocused: Bool
    @State private var menu: NotesMenu?
    @State private var browsing = false
    @State private var selection = NoteSelection()
    #if os(iOS)
    @State private var tagging: ZettelListItem?
    @State private var tagText = ""
    @State private var receipt: (id: UUID, message: String)?
    #endif
    @State private var exporting = false
    @State private var health = false

    private var selectionScope: [String] {
        [store.mode.rawValue, store.projectID?.uuidString ?? "", store.globalQuery, store.query,
         store.tag ?? "", store.sort.rawValue, expanded.description]
    }

    private var visibleItems: [ZettelListItem] {
        if store.mixedList { return store.results }
        let cards = expanded && store.mode == .fleeting ? store.excerpts.map(ZettelListItem.study) : []
        return store.notes.map(ZettelListItem.note) + cards
    }

    private func select(_ item: ZettelListItem) -> Bool {
        #if os(macOS)
        let modifiers = NSApp.currentEvent?.modifierFlags ?? NSEvent.modifierFlags
        let range = modifiers.contains(.shift)
        guard selection.active || range || modifiers.contains(.command) else { return false }
        #else
        let range = false
        guard selection.active else { return false }
        #endif
        let current = store.draft.flatMap { draft in
            draft.study.map(ZettelListItem.study) ?? draft.saved.map(ZettelListItem.note)
        }
        selection.select(item.id, range: range, visible: range ? visibleItems.map(\.id) : [], current: current?.id)
        return true
    }
    @State private var contextItem: ZettelListItem?
    @State private var deleting: ZettelListItem?
    let references: @MainActor () async -> [BibTeXEntry]
    let openCard: (UUID) -> Void
    let pick: (Bool) -> Void
    private let mirrorButton: ((Bool) -> AnyView)?
    private let mirrorBanner: (() -> AnyView)?
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    private var showingGraph: Bool {
        get { store.showingGraph }
        nonmutating set { store.showingGraph = newValue }
    }
    @State private var searchAllNotes = false
    @State private var expanded = true
    @State private var project: ZettelProject?
    @State private var removing: ZettelProject?
    @State private var outline: ZettelProject?

    public init(store: ZettelWorkspaceStore, isSearchPresented: Binding<Bool>, searchQuery: Binding<String>,
                references: @escaping @MainActor () async -> [BibTeXEntry] = { [] },
                openCard: @escaping (UUID) -> Void, pick: @escaping (Bool) -> Void,
                mirrorButton: ((Bool) -> AnyView)? = nil, mirrorBanner: (() -> AnyView)? = nil) {
        _isSearchPresented = isSearchPresented
        _searchQuery = searchQuery
        self.mirrorButton = mirrorButton
        self.mirrorBanner = mirrorBanner
        self.store = store
        self.references = references
        self.openCard = openCard
        self.pick = pick
    }

    public var body: some View {
        GeometryReader { geometry in
            let width = geometry.size.width
            let pinned = store.reference != nil && store.draft != nil
            let compact = width < (pinned ? NoteSplitLayout.minimum + 301 : 640)
            let splitInspector = width >= (pinned ? NoteSplitLayout.minimum + 562 : 930)
            VStack(spacing: 0) {
                if !compact || store.draft == nil || isSearchPresented || searchFocused || browsing {
                    VStack(spacing: 0) {
                        header(compact: compact, width: width)
                        ZStack {
                            if isSearchPresented {
                                searchBar(compact: compact)
                                    .transition(reduceMotion ? .opacity : .opacity.combined(with: .move(edge: .top)))
                            }
                        }
                        .allowsHitTesting(isSearchPresented)
                    }
                    .background(MarginNoteTheme.headerBarBackground.ignoresSafeArea(edges: .top))
                    .motionAnimation(MotionTokens.micro, value: isSearchPresented, reduceMotionFallback: MotionTokens.reduceMotionCrossfade)
                    rule
                }
                mirrorBanner?()
                if compact {
                    // Keep compact editing in this tab. A pushed destination can outlive the
                    // shelf underneath it when a citation switches to Reference.
                    if store.draft == nil || isSearchPresented || searchFocused || browsing { sidebar }
                    else { ZettelSplit(store: store) { editor(compact: true, splitInspector: false) } }
                } else {
                    HStack(spacing: 0) {
                        sidebar.frame(width: min(300, width * 0.38))
                        MarginNoteTheme.separatorColor.frame(width: 1)
                        ZettelSplit(store: store) {
                            editor(compact: false, splitInspector: splitInspector)
                        }
                        if splitInspector, store.inspector, store.supportsInspector, let draft = store.draft {
                            MarginNoteTheme.separatorColor.frame(width: 1)
                            ZettelInspector(store: store, draft: draft)
                                .frame(width: 260)
                                .background {
                                    if !isSearchPresented && contextItem == nil && !store.showingActions && menu == nil && store.tag == nil {
                                        Button("Close Links Inspector") { store.inspector = false }
                                            .keyboardShortcut(.cancelAction).hidden()
                                    }
                                }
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
                            VStack(spacing: 0) {
                                Button {
                                    self.contextItem = nil
                                    pin(contextItem)
                                } label: {
                                    Label("Open in Split View", systemImage: "rectangle.split.2x1")
                                        .frame(width: width, height: 44).contentShape(Rectangle())
                                }.buttonStyle(.plain)
                                Button(role: .destructive) {
                                    deleting = contextItem
                                    self.contextItem = nil
                                } label: {
                                    Label(contextItem.study == nil ? "Delete Note" : "Delete Study Card", systemImage: "trash")
                                        .frame(width: width, height: 44).contentShape(Rectangle())
                                }.buttonStyle(.plain).foregroundStyle(.red)
                            }
                            .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 10))
                            .shadow(radius: 4)
                            .offset(x: min(max(8, row.midX - width / 2), proxy.size.width - width - 8),
                                    y: max(8, min(row.midY, proxy.size.height - 96)))
                        }
                        .background {
                            Button("Dismiss") { self.contextItem = nil }
                                .keyboardShortcut(.cancelAction).hidden()
                        }
                    }
                }
            }
            .overlayPreferenceValue(NotesMenuAnchor.self) { anchor in
                if let menu, let anchor {
                    GeometryReader { proxy in
                        let size = proxy.size
                        InWindowPopoverContainer(anchorFrame: proxy[anchor], containerWidth: size.width,
                            containerHeight: size.height, popoverWidth: menu == .sort ? 224 : 268,
                            onDismiss: { self.menu = nil }) {
                            ZettelListMenu(store: store, menu: menu, height: max(0, size.height - 36)) {
                                self.menu = nil
                            }
                        }
                    }
                }
            }
            .onChange(of: compact) { browsing = compact && selection.active; menu = nil }
            .onChange(of: selectionScope) { selection = NoteSelection() }
            .onChange(of: store.draft?.id) { browsing = false; menu = nil }
            .opacity(showingGraph ? 0 : 1)
            .disabled(showingGraph)
            .accessibilityHidden(showingGraph)
            .overlay {
                if showingGraph {
                    ZettelGraphView(database: store.database, revision: store.graphRevision,
                                    initialCenter: store.graphCenter, selection: store.draft?.saved?.id,
                                    close: { showingGraph = false }) { id in
                        showingGraph = false
                        store.open(id)
                    }
                }
            }
            .onChange(of: store.mode) { showingGraph = false }
        }
        .background(MarginNoteTheme.shelfBackground.ignoresSafeArea(edges: .top))
        .tooltipContainer()
        .tint(MarginNoteTheme.Toolbar.selection)
        .onChange(of: isSearchPresented, initial: true) { _, presented in
            if presented {
                showingGraph = false
                searchFocused = true
                applyActiveSearch(searchQuery)
            } else {
                searchFocused = false
                searchAllNotes = false
                searchQuery = ""
                if !store.globalQuery.isEmpty { store.searchAll("") }
                if !store.query.isEmpty { store.search("") }
            }
        }
        .onChange(of: searchQuery) { _, value in
            if isSearchPresented { applyActiveSearch(value) }
        }
        .onChange(of: searchAllNotes) { _, _ in
            if isSearchPresented { applyActiveSearch(searchQuery) }
        }
        .onChange(of: store.mode) { _, _ in
            if isSearchPresented && !searchAllNotes { applyActiveSearch(searchQuery) }
        }
        .onChange(of: store.projectID) { _, _ in
            if isSearchPresented && !searchAllNotes { applyActiveSearch(searchQuery) }
        }
        .alert(deleting?.study == nil ? "Delete this note?" : "Delete this Study card and its links?",
               isPresented: Binding(get: { deleting != nil }, set: { if !$0 { deleting = nil } }),
               presenting: deleting) { item in
            Button("Cancel", role: .cancel) {}
            Button("Delete", role: .destructive) { store.run { try store.delete(item) } }
        }
        #if os(macOS)
        .onReceive(NotificationCenter.default.publisher(for: .notesFind)) { _ in
            guard !showingGraph else { return }
            store.showingActions = false
            isSearchPresented = true
            searchFocused = true
        }
        .onReceive(NotificationCenter.default.publisher(for: .notesNew)) { _ in
            guard !showingGraph else { return }
            searchFocused = false
            isSearchPresented = false
            store.showingActions = false
            if store.mode == .projects && store.projectID == nil { project = ZettelProject(name: "") }
            else { store.newNote() }
        }
        #else
        .preference(key: WorkspaceDismissal.self, value: dismissOverlay)
        #endif
        .task(id: store.graphRevision) { await store.refreshReference() }
        .onAppear { store.refresh(afterSync: true) }
        .onDisappear { store.cancelPreparation(); store.suspendReads(); store.flushFleeting() }
        .onChange(of: scenePhase) { _, phase in
            if phase != .active { store.flushFleeting() }
        }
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
        .sheet(isPresented: $exporting) {
            PortableExportSheet(source: .notes(store, references))
        }
        .sheet(isPresented: $health) { VaultHealthView(store: store) }
        .sheet(item: $outline) { item in
            ProjectOutline(store: store, projectID: item.id)
        }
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

    #if os(iOS)
    private var dismissOverlay: (() -> Void)? {
        if menu != nil { return { menu = nil } }
        if selection.active { return { selection = NoteSelection() } }
        if showingGraph { return { showingGraph = false } }
        if contextItem != nil { return { contextItem = nil } }
        if store.showingActions { return { store.showingActions = false } }
        if store.tag != nil { return { store.filter(tag: nil) } }
        if isSearchPresented { return { isSearchPresented = false } }
        if store.inspector { return { store.inspector = false } }
        return nil
    }
    #endif

    private var rule: some View { MarginNoteTheme.separatorColor.frame(height: 1) }

    private var newActionLabel: String {
        if store.mode == .projects {
            return store.projectID == nil ? "New Project" : "New Project Note"
        }
        return store.mode == .all ? "New Note" : "New " + store.mode.rawValue
    }

    private func performNewAction() {
        if store.mode == .projects && store.projectID == nil {
            project = ZettelProject(name: "")
        } else {
            searchFocused = false
            store.newNote()
        }
    }

    private var headerNewButton: some View {
        Button(action: performNewAction) {
            ShelfToolbarPill(title: "New", icon: "plus", kind: .primary)
                #if os(iOS)
                .frame(minWidth: 44, minHeight: 44)
                #endif
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(newActionLabel)
    }

    private func header(compact: Bool, width: CGFloat) -> some View {
        let stacked = width < 860
        let condensed = width < 1120
        let modePicker = HStack(spacing: 2) {
            ForEach(ZettelMode.allCases, id: \.self) { mode in
                Button {
                    if mode != store.mode || (isSearchPresented && searchAllNotes) {
                        if searchAllNotes { isSearchPresented = false }
                        store.choose(mode)
                    }
                } label: {
                    HStack(spacing: 5) {
                        if !condensed { Image(systemName: mode.icon) }
                        Text(mode.rawValue).font(.system(size: 13, weight: .medium))
                            .lineLimit(1).minimumScaleFactor(0.8)
                    }
                    .padding(.horizontal, condensed ? 6 : 10)
                    .frame(maxWidth: stacked ? .infinity : nil, minHeight: 24)
                    .foregroundStyle(store.mode == mode ? Color.primary : Color.secondary)
                    .background {
                        if store.mode == mode {
                            RoundedRectangle(cornerRadius: 5.5)
                                .fill(MarginNoteTheme.raised)
                                .shadow(color: .black.opacity(0.08), radius: 1.5, y: 0.5)
                        }
                    }
                    #if os(iOS)
                    .frame(height: 36)
                    #else
                    .frame(height: 28)
                    #endif
                    .contentShape(Rectangle())
                }.buttonStyle(.plain)
                    .accessibilityAddTraits(mode == store.mode ? .isSelected : [])
            }
        }
        .padding(.horizontal, 2)
        .background {
            RoundedRectangle(cornerRadius: 7)
                .fill(Color.secondary.opacity(0.10))
                #if os(iOS)
                .frame(height: 32)
                #else
                .frame(height: 28)
                #endif
        }
        .motionAnimation(MotionTokens.micro, value: store.mode)

        return Group {
            if stacked {
                VStack(spacing: 4) {
                    HStack(spacing: 8) {
                        headerNewButton
                        Spacer(minLength: 4)
                        if width < 420 {
                            ScrollView(.horizontal, showsIndicators: false) {
                                headerTools(compact: compact, condensed: true, reservePermanentSpace: false)
                            }
                        } else {
                            headerTools(compact: compact, condensed: condensed)
                        }
                    }
                    .frame(minHeight: ShelfLayout.toolbarHeight)
                    modePicker
                        .padding(.bottom, 6)
                }
                .padding(.horizontal, compact ? 10 : 24)
            } else {
                HStack(spacing: 12) {
                    headerNewButton
                    Spacer(minLength: 4)
                    modePicker
                    Spacer(minLength: 4)
                    headerTools(compact: compact, condensed: condensed)
                }
                .padding(.horizontal, 24)
                .frame(minHeight: ShelfLayout.toolbarHeight)
            }
        }
    }

    private func headerTools(compact: Bool, condensed: Bool, reservePermanentSpace: Bool = true) -> some View {
        let showPermanent = store.mode == .permanent
        return HStack(spacing: 0) {
            if showPermanent || reservePermanentSpace {
                // Keep Permanent-only controls to the left of the shared tools and
                // reserve their exact width on other tabs so neither the centered
                // mode picker nor the shared buttons shift when switching tabs.
                HStack(spacing: 0) {
                    ZettelTool("Graph", "point.3.connected.trianglepath.dotted", hint: "2D/3D Knowledge Graph") { showingGraph = true }
                    ZettelTool(store.showLiteratureInPermanent ? "Hide Literature Notes" : "Show Literature Notes",
                               store.showLiteratureInPermanent ? "eye" : "eye.slash", action: store.toggleLiterature)
                    if store.importing {
                        ProgressView().controlSize(.small).frame(width: 44).accessibilityLabel("Importing vault")
                    } else {
                        ZettelTool("Import Vault…", "square.and.arrow.down") { pick(true) }
                    }
                }
                .opacity(showPermanent ? 1 : 0)
                .allowsHitTesting(showPermanent)
                .disabled(!showPermanent)
                .accessibilityHidden(!showPermanent)
            }
            ZettelTool("Search All Notes", (isSearchPresented && (searchAllNotes || store.mode == .all)) ? "magnifyingglass.circle.fill" : "magnifyingglass", shortcut: "⌘F") {
                if isSearchPresented && (searchAllNotes || store.mode == .all) {
                    isSearchPresented = false
                } else {
                    searchAllNotes = true
                    isSearchPresented = true
                    searchFocused = true
                }
            }
            #if os(iOS)
            .keyboardShortcut("f", modifiers: .command)
            #endif
            ZettelHistoryTools(store: store)
            ZettelTool("Vault Health & Inbox Triage", "checklist") {
                searchFocused = false
                health = true
            }
            ZettelTool("Export Notes…", "square.and.arrow.up") {
                searchFocused = false
                store.flushFleeting()
                exporting = true
            }
            mirrorButton?(condensed)
            CloudZettelButton()
        }
    }

    private func pin(_ item: ZettelListItem) {
        searchFocused = false
        browsing = false
        store.pin(item)
    }

    private func closeEditor() {
        if store.reference != nil { browsing = true }
        else { store.choose(store.mode, project: store.projectID) }
    }

    @ViewBuilder private func editor(compact: Bool, splitInspector: Bool) -> some View {
        if let draft = store.draft {
            ZettelEditor(store: store, draft: draft, compact: compact, close: closeEditor,
                         openCard: openCard, pickImage: { pick(false) }, menu: $menu) { tag in
                store.filter(tag: tag)
                if compact { browsing = true }
            }
                .id(draft.id)
                .sheet(isPresented: Binding(
                    get: { !splitInspector && store.inspector && store.supportsInspector },
                    set: { if !$0 && !splitInspector { store.inspector = false } }
                )) {
                    VStack(spacing: 0) {
                        Button("Done") { store.inspector = false }.keyboardShortcut(.cancelAction)
                            .frame(maxWidth: .infinity, minHeight: 44, alignment: .trailing).padding(.horizontal)
                        ZettelInspector(store: store, draft: draft, drawer: true)
                    }.zettelSheet(height: 420)
                }
        } else {
            let folders = store.mode == .projects && store.projectID == nil && !store.searching
            ShelfEmptyState(
                icon: store.mode.icon,
                title: folders ? "Select a Project" : "Select a Note",
                detail: folders ? "Choose a project or start a new one." : "Choose a note or start a new one."
            )
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }

    private func applyActiveSearch(_ value: String) {
        if searchAllNotes || store.mode == .all {
            if !store.query.isEmpty { store.search("") }
            if store.globalQuery != value.trimmingCharacters(in: .whitespacesAndNewlines) {
                store.searchAll(value)
            }
        } else {
            if !store.globalQuery.isEmpty { store.searchAll("") }
            if store.query != value {
                store.search(value)
            }
        }
    }

    private var searchPromptTitle: String {
        if searchAllNotes || store.mode == .all { return "Search all notes" }
        if store.mode == .projects {
            if let id = store.projectID, let name = store.projects.first(where: { $0.id == id })?.name {
                return "Search \(name)"
            }
            return "Search Projects"
        }
        return "Search \(store.mode.rawValue)"
    }

    private var searchAccessibilityLabel: String {
        if searchAllNotes || store.mode == .all { return "Search all notes" }
        return "Search \(store.mode.rawValue)"
    }

    private func searchBar(compact: Bool) -> some View {
        ShelfSearchBar(
            text: $searchQuery,
            placeholder: searchPromptTitle,
            accessibilityLabel: searchAccessibilityLabel,
            focus: $searchFocused,
            onClose: { isSearchPresented = false }
        ) {
            if store.mode != .all {
                Button {
                    searchAllNotes.toggle()
                    searchFocused = true
                } label: {
                    Text(searchAllNotes ? "All" : store.mode.rawValue)
                        .font(.system(size: 11.5, weight: .medium))
                        .padding(.horizontal, 8)
                        .padding(.vertical, 4)
                        .background(
                            (searchAllNotes ? Color.accentColor.opacity(0.16) : Color.secondary.opacity(0.12)),
                            in: Capsule()
                        )
                        .foregroundStyle(searchAllNotes ? Color.accentColor : Color.primary)
                        #if os(iOS)
                        .frame(minHeight: 36)
                        #endif
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel(searchAllNotes ? "Searching all notes. Tap to search \(store.mode.rawValue) only" : "Searching \(store.mode.rawValue). Tap to search all notes")
            }
        }
        .padding(.horizontal, compact ? 16 : 24)
        .padding(.bottom, 8)
    }

    private var sidebar: some View {
        VStack(alignment: .leading, spacing: 0) {
            if !store.searching {
                if store.mode == .projects, store.projectID != nil {
                    HStack {
                        Button { store.choose(.projects) } label: {
                            Label(store.projects.first { $0.id == store.projectID }?.name ?? "All Projects",
                                  systemImage: "chevron.left").lineLimit(1)
                        }.buttonStyle(.plain).frame(minHeight: 44).accessibilityLabel("All Projects")
                        Spacer()
                        ZettelTool("Project Outline", "list.number") {
                            outline = store.projects.first { $0.id == store.projectID }
                        }
                    }.padding(.horizontal)
                }
            }
            let folders = !store.searching && store.mode == .projects && store.projectID == nil
            HStack(spacing: 0) {
                if selection.active {
                    Text("Select notes").font(.headline).padding(.leading, 14)
                    Spacer(minLength: 0)
                } else if store.searching {
                    Text("All Notes").notesEyebrow().padding(.leading, 14)
                    Spacer()
                } else {
                    Text(folders ? "Projects" : store.mode.rawValue)
                        .notesEyebrow()
                        .padding(.leading, 14)
                    Spacer(minLength: 0)
                }
                if !folders && !selection.active {
                    ZettelTool("Select Notes", "checkmark.circle") { selection.active = true }
                }
                ZettelTool("Filter by Tag", "tag") { menu = .tags }
                    .anchorPreference(key: NotesMenuAnchor.self, value: .bounds) { menu == .tags ? $0 : nil }
                if !folders {
                    ZettelTool("Sort Notes", "arrow.up.arrow.down") { menu = .sort }
                        .anchorPreference(key: NotesMenuAnchor.self, value: .bounds) { menu == .sort ? $0 : nil }
                }
            }.foregroundStyle(MarginNoteTheme.Notes.teal).frame(minHeight: 44).padding(.trailing, 6)
            if let tag = store.tag {
                Button { store.filter(tag: nil) } label: {
                    HStack(spacing: 7) {
                        Text("#" + tag).lineLimit(1)
                        Image(systemName: "xmark").font(.system(size: 10, weight: .semibold))
                    }.font(.subheadline.weight(.medium)).zettelBadge()
                        .frame(minHeight: 44).contentShape(Rectangle())
                }.buttonStyle(.plain).padding(.horizontal, 12).foregroundStyle(MarginNoteTheme.Notes.teal)
                    .accessibilityLabel("Clear #" + tag)
                    .keyboardShortcut(menu == nil && !store.showingActions && contextItem == nil ? .cancelAction : nil)
            }
            if browsing, store.draft != nil {
                Button("Return to Note") { browsing = false }.buttonStyle(.plain)
                    .padding(.horizontal, 14).frame(minHeight: 44)
            }
            rule
            if folders { projectsList } else { noteList }
            if selection.active && !folders {
                rule
                NoteBatchBar(store: store, items: visibleItems.filter { selection.ids.contains($0.id) }) {
                    selection = NoteSelection()
                }
            }
        }.frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            .background(MarginNoteTheme.shelfBackground)
    }

    private var projectsList: some View {
        VStack(spacing: 0) {
            if store.loaded && store.projects.isEmpty {
                Text(store.tag == nil ? "Create a project to group your working notes." : "No matching projects")
                    .font(.callout).foregroundStyle(MarginNoteTheme.Notes.muted).padding(16)
            }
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
                            ZettelTool("Project Outline", "list.number") { outline = item }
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
        ScrollViewReader { proxy in
            listContent
                #if os(macOS)
                .background {
                    if !selection.active && menu == nil && !showingGraph && !store.showingActions && !store.confirmingDiscard {
                        ListArrowKeys { moveSelection($0, proxy: proxy) }
                    }
                }
                #endif
        }
    }

    #if os(macOS)
    private func moveSelection(_ step: Int, proxy: ScrollViewProxy) {
        guard contextItem == nil, let item = store.adjacentItem(step: step, includeExcerpts: expanded) else { return }
        if let study = item.study { store.editStudy(study) } else { store.show(.existing(item.note)) }
        if store.draft?.id == item.note.id { proxy.scrollTo(item.id) }
    }
    #endif

    private var listContent: some View {
        Group {
            #if os(iOS)
            if UIDevice.current.userInterfaceIdiom == .phone {
                List {
                    listRows
                        .listRowInsets(EdgeInsets())
                        .listRowSeparator(.hidden)
                        .listRowBackground(Color.clear)
                }
                .listStyle(.plain).scrollContentBackground(.hidden)
                .environment(\.defaultMinListRowHeight, 0)
                .safeAreaInset(edge: .bottom) { undoBanner }
                .alert("Add Tags", isPresented: Binding(get: { tagging != nil }, set: { if !$0 { tagging = nil } }),
                       presenting: tagging) { item in
                    TextField("Tags separated by commas", text: $tagText).textInputAutocapitalization(.never)
                    Button("Cancel", role: .cancel) {}
                    Button("Add") { apply(.tag(tagText, remove: false), item, "Tags added") }
                }
            } else { scrollingRows }
            #else
            scrollingRows
            #endif
        }.id([store.mode.rawValue, store.globalQuery, store.query, store.tag ?? "", store.sort.rawValue])
    }

    private var scrollingRows: some View {
        ScrollView { LazyVStack(alignment: .leading, spacing: 0) { listRows } }
    }

    @ViewBuilder private var listRows: some View {
        if !store.searching && store.mode == .fleeting { Text("Quick Notes").font(.headline).padding(14) }
        if !store.loaded {
            ProgressView().frame(maxWidth: .infinity).padding()
        } else if store.mixedList ? store.results.isEmpty : store.notes.isEmpty {
            let filtering = store.tag != nil || store.searching || !store.query.isEmpty
            VStack(spacing: 8) {
                Image(systemName: filtering ? "magnifyingglass" : store.mode.icon).font(.title3)
                Text(filtering ? "No matches" : store.mode == .fleeting ? "No quick notes yet" : "No notes yet").font(.callout.weight(.medium))
            }.frame(maxWidth: .infinity).padding(.vertical, 28).foregroundStyle(MarginNoteTheme.Notes.muted)
        }
        if store.mixedList {
            ForEach(store.results) { item in row(item) }
            loadMore
        } else {
            ForEach(store.notes) { note in row(.note(note)) }
            if store.mode == .fleeting { readingExcerpts } else { loadMore }
        }
    }

    #if os(iOS)
    private func apply(_ action: NoteBatch, _ item: ZettelListItem, _ message: String) {
        store.run {
            try store.performBatch(action, items: [item])
            receipt = (store.undoRevision, message)
        }
    }

    @ViewBuilder private var undoBanner: some View {
        if let receipt, receipt.id == store.undoRevision {
            HStack(spacing: 8) {
                Text(receipt.message).font(.callout)
                Spacer(minLength: 0)
                Button("Undo") {
                    store.undo(ifCurrent: receipt.id)
                    self.receipt = nil
                }.frame(minWidth: 52, minHeight: 44).accessibilityIdentifier("swipe.undo")
            }
            .padding(.horizontal, 12).background(.regularMaterial, in: RoundedRectangle(cornerRadius: 12))
            .padding(8)
            .task(id: receipt.id) {
                do { try await Task.sleep(for: .seconds(6)) } catch { return }
                if self.receipt?.id == receipt.id { self.receipt = nil }
            }
        }
    }
    #endif

    @ViewBuilder private var loadMore: some View {
        if let offset = store.nextExcerpt {
            let label = !store.searching && store.mode == .fleeting ? "Load more excerpts" : "Load more"
            Button(label) { store.loadExcerpts(offset: offset) }
                .frame(maxWidth: .infinity, minHeight: 44)
                .disabled(store.loadingExcerpts)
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
        }.buttonStyle(.plain)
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
        let preview = store.previews[item.id] ?? ZettelRowPreview(item)
        VStack(spacing: 0) {
            Button {
                #if os(iOS)
                // A simultaneous long press can also send Button's release.
                guard contextItem == nil else { return }
                #endif
                if select(item) { return }
                if NoteSplitLayout.optionClick { pin(item); return }
                searchFocused = false
                browsing = false
                if let study { store.editStudy(study) } else { store.show(.existing(note)) }
            } label: {
                HStack(spacing: 0) {
                    if selection.active {
                        Image(systemName: selection.ids.contains(item.id) ? "checkmark.circle.fill" : "circle")
                            .foregroundStyle(MarginNoteTheme.Notes.teal).padding(.leading, 10)
                    }
                    ZettelRow(note: note, study: study, preview: preview, kind: store.searching ? kind : nil,
                              selected: selection.active ? selection.ids.contains(item.id) : store.draft?.id == note.id)
                }.contentShape(Rectangle())
            }.buttonStyle(.plain)
                .accessibilityLabel(kind + " · " + preview.title)
                .accessibilityValue(preview.detail)
                .accessibilityAddTraits(selection.ids.contains(item.id) ? .isSelected : [])
                #if os(macOS)
                .overlay { SecondaryClick { if !selection.active { contextItem = item } } }
                #else
                .simultaneousGesture(LongPressGesture().onEnded { _ in if !selection.active { contextItem = item } })
                #endif
                .anchorPreference(key: RowMenuAnchor.self, value: .bounds) { contextItem?.id == item.id ? $0 : nil }
            if !note.tags.isEmpty {
                HStack(spacing: 8) {
                    ForEach(Array(note.tags.prefix(2).enumerated()), id: \.offset) { _, value in
                        Button { store.filter(tag: value) } label: {
                            Text("#" + VaultTag.clean(value)).lineLimit(1)
                                .font(.caption.weight(.medium)).zettelBadge()
                                #if os(iOS)
                                .frame(minWidth: 44, minHeight: 44)
                                #else
                                .frame(minHeight: 28)
                                #endif
                                .contentShape(Rectangle())
                        }.buttonStyle(.plain).foregroundStyle(MarginNoteTheme.Notes.teal)
                            .accessibilityHint("Filter notes by this tag")
                    }
                    Spacer(minLength: 0)
                }.padding(.leading, 40).padding(.trailing, 12).padding(.bottom, 5)
            }
            if let study, !selection.active && !store.searching && note.kind == .fleeting {
                HStack(spacing: 4) {
                    Button("Open in Study") { openCard(study.id) }
                        .buttonStyle(.plain).font(.system(size: 12, weight: .medium))
                        .foregroundStyle(MarginNoteTheme.Notes.teal).frame(minHeight: 44)
                    Spacer(minLength: 0)
                    ZettelTool("Distill to Literature", "book.closed") { store.show(.distill(study.card)) }
                    ZettelTool("Promote to Permanent", "globe") { store.show(.promote(study.card)) }
                }.padding(.horizontal, 14)
            }
        }.id(item.id)
        #if os(iOS)
        .swipeActions(edge: .leading, allowsFullSwipe: false) {
            if !selection.active {
                if study == nil && note.canReview {
                    Button { apply(.review, item, "Enrolled in Review") } label: {
                        Label("Review", systemImage: "rectangle.stack")
                    }.buttonStyle(.automatic).tint(MarginNoteTheme.Notes.teal)
                }
                let marked = note.tags.contains { VaultTag.clean($0).lowercased() == "bookmark" }
                Button {
                    apply(.tag("bookmark", remove: marked), item, marked ? "Bookmark removed" : "Bookmarked")
                } label: {
                    Label(marked ? "Unbookmark" : "Bookmark", systemImage: marked ? "bookmark.slash" : "bookmark")
                }.buttonStyle(.automatic).tint(.blue)
            }
        }
        .swipeActions(edge: .trailing, allowsFullSwipe: false) {
            if !selection.active {
                Button(role: .destructive) {
                    apply(.delete, item, study == nil ? "Note deleted" : "Study card deleted")
                } label: { Label("Delete", systemImage: "trash") }.buttonStyle(.automatic).tint(.red)
                Button { tagText = ""; tagging = item } label: {
                    Label("Tag", systemImage: "tag")
                }.buttonStyle(.automatic).tint(MarginNoteTheme.Notes.teal)
            }
        }
        #endif
    }
}

extension ZettelNoteKind {
    var symbol: String {
        switch self {
        case .fleeting: "bolt.fill"
        case .literature: "book.closed"
        case .permanent: "globe"
        case .project: "folder"
        }
    }
}

struct ZettelRow: View {
    let note: ZettelNote
    var study: FleetingExcerptItem?
    var preview: ZettelRowPreview
    var kind: String?
    var selected = false
    @State private var hovered = false

    var body: some View {
        let source = note.citationKey ?? study?.documentTitle ?? study?.topicTitle
        HStack(alignment: .top, spacing: 8) {
            Image(systemName: study == nil ? note.kind.symbol : "book.closed")
                .font(.system(size: 13, weight: .medium)).frame(width: 16, height: 18)
                .foregroundStyle(MarginNoteTheme.Notes.teal)
            VStack(alignment: .leading, spacing: 5) {
                if let kind { Text(kind).font(.caption.weight(.medium)).foregroundStyle(MarginNoteTheme.Notes.muted).lineLimit(1) }
                Text(preview.title).font(.system(size: 14, weight: .semibold)).foregroundStyle(MarginNoteTheme.Notes.ink)
                    .lineLimit(2).multilineTextAlignment(.leading)
                if !preview.detail.isEmpty {
                    Text(preview.detail)
                        .font(.system(size: 12.5)).lineLimit(1)
                }
                HStack(spacing: 6) {
                    if let source = source ?? note.pageOrLocation {
                        Text(source).lineLimit(1).truncationMode(.middle)
                            .padding(.horizontal, 6).padding(.vertical, 2)
                            .background(.brown.opacity(0.09), in: Capsule())
                    }
                    Spacer(minLength: 0)
                    Text(note.updatedAt, format: .dateTime.month(.abbreviated).day()).fixedSize()
                }.font(.system(size: 11)).padding(.top, 2)
            }
        }
        .foregroundStyle(MarginNoteTheme.Notes.muted)
        .padding(.horizontal, 10).padding(.vertical, 11)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(selected ? MarginNoteTheme.sidebarActiveIndicator.opacity(0.14)
                    : hovered ? Color.brown.opacity(0.065) : .clear, in: RoundedRectangle(cornerRadius: 8))
        .contentShape(Rectangle())
        #if os(macOS)
        .onHover { hovered = $0 }
        #endif
        .padding(.horizontal, 6).padding(.vertical, 2)
    }
}

struct ZettelHistoryTools: View {
    let store: ZettelWorkspaceStore

    var body: some View {
        HStack(spacing: 0) {
            ZettelTool(store.undoTitle, "arrow.uturn.backward", shortcut: "⌘Z", action: store.undo)
                .disabled(!store.canUndo).accessibilityIdentifier("notesUndo")
            ZettelTool(store.redoTitle, "arrow.uturn.forward", shortcut: "⇧⌘Z", action: store.redo)
                .disabled(!store.canRedo).accessibilityIdentifier("notesRedo")
        }
    }
}

struct ZettelTool: View {
    let title: String
    let icon: String
    let action: () -> Void

    let shortcut: String?
    let hint: String?

    init(_ title: String, _ icon: String, shortcut: String? = nil, hint: String? = nil, action: @escaping () -> Void) {
        self.title = title
        self.icon = icon
        self.shortcut = shortcut
        self.hint = hint
        self.action = action
    }

    var body: some View {
        Button(action: action) {
            Image(systemName: icon).font(.system(size: 14, weight: .medium))
                #if os(macOS)
                .frame(width: 30, height: 30)
                #else
                .frame(width: 44, height: 44)
                #endif
                .contentShape(Rectangle())
        }.buttonStyle(.plain).appTooltip(hint ?? title, shortcut: shortcut).accessibilityLabel(title)
    }
}

extension View {
    func notesEyebrow() -> some View {
        font(.system(size: 11, weight: .semibold)).tracking(1.4).textCase(.uppercase)
            .foregroundStyle(MarginNoteTheme.Notes.muted)
    }

    func zettelBadge() -> some View {
        padding(.horizontal, 8).padding(.vertical, 4)
            .background(MarginNoteTheme.sidebarActiveIndicator.opacity(0.13), in: Capsule())
    }

    func zettelSheet(height: CGFloat, sized: Bool = false) -> some View {
        self.tooltipContainer().background(MarginNoteTheme.shelfBackground)
            #if os(macOS)
            .frame(width: 460, height: height)
            #else
            .presentationDetents([sized ? .height(height) : .medium, .large])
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

private struct RowMenuAnchor: PreferenceKey {
    static var defaultValue: Anchor<CGRect>? { nil }
    static func reduce(value: inout Anchor<CGRect>?, nextValue: () -> Anchor<CGRect>?) {
        if let next = nextValue() { value = next }
    }
}

#if os(macOS)
// Scope plain arrows to the mounted list's own window. An editor, sheet or
// text field must keep its normal selection and input-method behavior.
private struct ListArrowKeys: NSViewRepresentable {
    let move: (Int) -> Void
    func makeNSView(context: Context) -> Target { Target() }
    func updateNSView(_ view: Target, context: Context) { view.move = move }

    final class Target: NSView {
        var move: ((Int) -> Void)?
        private var monitor: Any?

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            if let monitor { NSEvent.removeMonitor(monitor); self.monitor = nil }
            guard window != nil else { return }
            monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
                guard let self, let window = self.window, event.window === window, window.isKeyWindow,
                      window.attachedSheet == nil, !(window.firstResponder is NSText),
                      event.modifierFlags.intersection([.command, .shift, .option, .control]).isEmpty,
                      event.keyCode == 125 || event.keyCode == 126 else { return event }
                self.move?(event.keyCode == 125 ? 1 : -1)
                return nil
            }
        }
    }
}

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
