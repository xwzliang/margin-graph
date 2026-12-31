import SwiftUI
import UniformTypeIdentifiers

private extension View {
    func cloudTouchTarget(_ text: String) -> some View {
        #if os(macOS)
        self
        #else
        frame(minWidth: 44, minHeight: 44).accessibilityHint(text)
        #endif
    }
}

public struct CloudToolbarButton: View {
    public var scope: CloudPanelScope
    public var referenceFiles: [URL]
    @Environment(\.marginCloud) private var cloud

    public init(scope: CloudPanelScope = .documents, referenceFiles: [URL] = []) {
        self.scope = scope
        self.referenceFiles = referenceFiles
    }

    public var body: some View {
        if let cloud {
            Button { cloud.show(scope: scope, referenceFiles: referenceFiles) } label: {
                Image(systemName: cloud.error != nil ? "exclamationmark.icloud" :
                        cloud.busy ? "arrow.triangle.2.circlepath.icloud" : "icloud")
                    .font(.system(size: 15, weight: .medium))
                    #if os(iOS)
                    .frame(width: 44, height: 44)
                    #else
                    .frame(width: 32, height: 24)
                    #endif
                    .contentShape(Rectangle())
            }
            .overlay(alignment: .topTrailing) {
                if !cloud.conflicts.isEmpty {
                    Circle().fill(.orange).frame(width: 7, height: 7).allowsHitTesting(false)
                }
            }
            .appTooltip(cloud.serviceName)
            .buttonStyle(.plain)
        }
    }
}

struct CloudItemButton: View {
    let id: CloudID
    let title: String
    var file: URL?
    @Environment(\.marginCloud) private var cloud
    var body: some View {
        if let cloud {
            let syncing = cloud.syncingItems.contains(id)
            let active = cloud.overview.active.contains(id)
            let verified = active && cloud.overview.verified.contains(id)
            let pending = !syncing && active && (!verified || cloud.error != nil)
            Button {
                if active || syncing {
                    cloud.show(CloudEntry(id: id, title: title), file: file, isLocal: true)
                } else {
                    cloud.quickSync(CloudEntry(id: id, title: title), file: file)
                }
            } label: {
                Image(systemName: pending ? "exclamationmark.icloud" : (verified || syncing) ? "icloud.fill" : "arrow.up.circle")
                    .font(.system(size: 10, weight: .medium))
                    .foregroundStyle(pending ? Color.orange : syncing ? Color.accentColor.opacity(0.65) : verified ? Color.accentColor : Color.secondary.opacity(0.65))
                    .frame(width: 30, height: 16)
                    #if os(iOS)
                    .padding(.top, 6).frame(width: 44, height: 44, alignment: .top)
                    #endif
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Cloud options for " + title)
            .accessibilityValue(syncing ? "Syncing" : pending ? "Sync pending" : verified ? "Synced" : "Local only")
            .hoverHint(active || syncing ? "Manage Sync" : "Sync to \(cloud.serviceName)")
        }
    }
}

struct CloudZettelButton: View {
    @Environment(\.marginCloud) private var cloud

    var body: some View {
        if let cloud, cloud.account != nil {
            let id = CloudID.zettelVault
            let title = CloudEntry.zettelVault.title
            let syncing = cloud.syncingItems.contains(id)
            let active = cloud.overview.active.contains(id)
            let verified = active && cloud.overview.verified.contains(id)
            let pending = !syncing && active && (!verified || cloud.error != nil)
            Button {
                if active || syncing {
                    cloud.show(CloudEntry(id: id, title: title), isLocal: true)
                } else {
                    cloud.quickSync(CloudEntry(id: id, title: title))
                }
            } label: {
                Image(systemName: pending ? "exclamationmark.icloud" : (verified || syncing) ? "icloud.fill" : "arrow.up.circle")
                    .font(.system(size: 14, weight: .medium))
                    .foregroundStyle(pending ? Color.orange : syncing ? Color.accentColor.opacity(0.65) : verified ? Color.accentColor : Color.secondary)
                    #if os(macOS)
                    .frame(width: 30, height: 30)
                    #else
                    .frame(width: 44, height: 44)
                    #endif
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Cloud options for " + title)
            .accessibilityValue(syncing ? "Syncing" : pending ? "Sync pending" : verified ? "Synced" : "Local only")
            .appTooltip(active || syncing ? "Manage Sync" : "Sync to \(cloud.serviceName)")
        }
    }
}

public struct CloudCitationButton: View {
    let entry: BibTeXEntry
    let url: URL
    @Environment(\.marginCloud) private var cloud

    public init(_ entry: BibTeXEntry, file: URL) { self.entry = entry; url = file }
    public var body: some View {
        if let cloud {
            let id = CloudID.citation(entry.key)
            Button {
                cloud.show(CloudEntry(id: id, title: entry.key + " · " + entry.title), file: url, isLocal: true)
            } label: {
                Label("\(cloud.serviceName)…", systemImage: cloud.overview.active.contains(id) &&
                    cloud.overview.verified.contains(id) ? "icloud.fill" : "icloud")
            }
            .cloudTouchTarget("Manage \(cloud.serviceName) sync for this citation")
        }
    }
}

extension CloudEntry {
    var displayTitle: String {
        guard id.kind == .notebook else { return title }
        let name = Topic.displayTitle(title, id: id.uuid)
        guard let date = Topic.backupStamp(verifiedBackupID ?? Database.legacyBackupIDs[id.uuid], for: id.uuid),
              !name.hasPrefix("Backup \(date) · ") else { return name }
        return "Backup \(date) · \(name)"
    }
}

struct CloudCatalogRow: Identifiable {
    let entry: CloudEntry
    var notebooks: [CloudEntry] = []
    var folderSummary: CloudFolderSummary? = nil
    var id: CloudID { entry.id }
}

struct CloudFolderSummary: Equatable {
    let directCount: Int
    let totalItems: Int
    let activeItems: Int
    let localItems: Int
    let verifiedItems: Int
}

extension CloudOverview {
    func mergedIncludes(of id: CloudID) -> [CloudID] {
        let localIDs = local[id]?.includes ?? []
        let remoteIDs = remote[id]?.includes ?? []
        if localIDs.isEmpty && remoteIDs.isEmpty { return [] }
        return Array(Set(localIDs + remoteIDs)).sorted()
    }

    func folderBreadcrumbs(for folderID: CloudID?) -> [CloudEntry] {
        guard let folderID else { return [] }
        let items = all
        var parentOf = [CloudID: CloudID]()
        for entry in items.values where entry.id.kind == .folder {
            for child in mergedIncludes(of: entry.id) where child.kind == .folder && child != entry.id && parentOf[child] == nil {
                parentOf[child] = entry.id
            }
        }
        var chain = [CloudEntry]()
        var cursor: CloudID? = folderID
        var visited = Set<CloudID>()
        while let current = cursor, visited.insert(current).inserted, let entry = items[current] {
            chain.append(entry)
            cursor = parentOf[current]
        }
        return chain.reversed()
    }

    func folderSummary(for folderID: CloudID) -> CloudFolderSummary {
        let items = all
        let direct = Set(mergedIncludes(of: folderID)).filter { items[$0] != nil && $0 != folderID }
        var visited = Set<CloudID>([folderID])
        var stack = Array(direct)
        var total = 0
        var activeCount = 0
        var localCount = 0
        var verifiedCount = 0
        while let current = stack.popLast() {
            guard visited.insert(current).inserted, items[current] != nil else { continue }
            if current.kind == .folder {
                stack.append(contentsOf: mergedIncludes(of: current))
            } else if current.kind != .notebook {
                total += 1
                if active.contains(current) {
                    activeCount += 1
                    if verified.contains(current) { verifiedCount += 1 }
                }
                if local[current] != nil { localCount += 1 }
            }
        }
        return CloudFolderSummary(
            directCount: direct.count,
            totalItems: total,
            activeItems: activeCount,
            localItems: localCount,
            verifiedItems: verifiedCount
        )
    }

    private func folderMatchesFilter(_ folderID: CloudID, filter: Int, items: [CloudID: CloudEntry]) -> Bool {
        if filter == 0 { return true }
        var visited = Set<CloudID>()
        var stack = [folderID]
        while let current = stack.popLast() {
            guard visited.insert(current).inserted, items[current] != nil else { continue }
            let matches = filter == 1 ? active.contains(current) : local[current] == nil
            if matches { return true }
            stack.append(contentsOf: mergedIncludes(of: current))
        }
        return false
    }

    private func recursiveDescendants(of folderID: CloudID, items: [CloudID: CloudEntry]) -> Set<CloudID> {
        var result = Set<CloudID>()
        var stack = mergedIncludes(of: folderID)
        while let current = stack.popLast() {
            guard current != folderID, items[current] != nil, result.insert(current).inserted else { continue }
            stack.append(contentsOf: mergedIncludes(of: current))
        }
        return result
    }
}

enum CloudCatalogSort: String, CaseIterable, Identifiable {
    case date
    case name
    case kind
    case status

    var id: String { rawValue }

    var title: String {
        switch self {
        case .date: return "Date"
        case .name: return "Name"
        case .kind: return "Kind"
        case .status: return "Status"
        }
    }

    var defaultAscending: Bool {
        switch self {
        case .date: return false
        case .name, .kind, .status: return true
        }
    }

    func directionLabel(ascending: Bool) -> String {
        switch self {
        case .date: return ascending ? "Oldest First" : "Newest First"
        case .name: return ascending ? "A to Z" : "Z to A"
        case .kind: return ascending ? "Kind Ascending" : "Kind Descending"
        case .status: return ascending ? "Synced First" : "Cloud Only First"
        }
    }
}

extension CloudOverview {
    private func effectiveDate(for id: CloudID, items: [CloudID: CloudEntry],
                               memo: inout [CloudID: TimeInterval?]) -> TimeInterval? {
        if let cached = memo[id] { return cached }
        guard let entry = items[id] else {
            memo[id] = nil
            return nil
        }
        var best = entry.uploadedAt ?? remote[id]?.uploadedAt
        if id.kind == .folder {
            var visited = Set<CloudID>([id])
            var stack = mergedIncludes(of: id)
            while let current = stack.popLast() {
                guard visited.insert(current).inserted, let child = items[current] else { continue }
                let candidate = child.uploadedAt ?? remote[current]?.uploadedAt
                if let candidate, best.map({ candidate > $0 }) ?? true {
                    best = candidate
                }
                if current.kind == .folder {
                    stack.append(contentsOf: mergedIncludes(of: current))
                }
            }
        }
        memo[id] = best
        return best
    }

    private func kindRank(_ kind: CloudKind) -> Int {
        switch kind {
        case .folder: return 0
        case .document: return 1
        case .notebook: return 2
        case .deck: return 3
        case .bibliography: return 4
        case .zettel: return 5
        }
    }

    private func statusRank(for id: CloudID, folderSummary: CloudFolderSummary?) -> Int {
        if let summary = folderSummary {
            if (active.contains(id) && verified.contains(id))
                || (summary.totalItems > 0 && summary.verifiedItems == summary.totalItems) {
                return 0
            }
            if active.contains(id) || summary.activeItems > 0 { return 1 }
            if local[id] != nil || summary.localItems > 0 { return 2 }
            return 3
        }
        if active.contains(id) {
            return verified.contains(id) ? 0 : 1
        }
        return local[id] != nil ? 2 : 3
    }

    private static func normalizedTitleKey(_ title: String) -> String {
        String(title.lowercased().unicodeScalars.filter { CharacterSet.alphanumerics.contains($0) })
    }

    // Group notebooks that belong to a single visible document under that document
    // even when titles differ slightly (e.g. punctuation or custom study titles).
    // When a notebook references multiple study documents (e.g. extra reference
    // books added to a book's study notebook), nest it under the unique owner
    // whose normalized title matches the notebook's title.
    // Filter first so a notebook stays reachable when its parent is absent from this tab.
    // When `search` is empty, keep folders collapsed at their level so users can
    // download an entire folder in one click or drill in to sync individual items.
    func catalogRows(filter: Int, search: String, folder: CloudID? = nil,
                     sort: CloudCatalogSort = .date, ascending: Bool? = nil) -> [CloudCatalogRow] {
        let isAscending = ascending ?? sort.defaultAscending
        let items = all
        let matchingFilter: (CloudID) -> Bool = { id in
            filter == 0 || (filter == 1 ? active.contains(id) : local[id] == nil)
        }
        let matchingSearch: (CloudEntry) -> Bool = { entry in
            search.isEmpty || entry.displayTitle.localizedCaseInsensitiveContains(search)
        }

        let visible: [CloudID: CloudEntry]
        if !search.isEmpty {
            let pool: Set<CloudID>
            if let folder {
                pool = recursiveDescendants(of: folder, items: items)
            } else {
                pool = Set(items.keys)
            }
            visible = items.filter { id, entry in
                pool.contains(id) && matchingFilter(id) && matchingSearch(entry)
            }
        } else if let folder {
            let direct = Set(mergedIncludes(of: folder)).filter { items[$0] != nil && $0 != folder }
            var scoped = [CloudID: CloudEntry]()
            var directBooks = [CloudID]()
            for id in direct {
                guard let entry = items[id] else { continue }
                if id.kind == .folder {
                    if folderMatchesFilter(id, filter: filter, items: items) { scoped[id] = entry }
                } else {
                    if id.kind == .document { directBooks.append(id) }
                    if matchingFilter(id) { scoped[id] = entry }
                }
            }
            // Keep notebooks of direct books reachable inside this folder even when their
            // parent book is hidden by the active filter (e.g. local book, cloud-only notebook).
            for bookID in directBooks {
                for nbID in mergedIncludes(of: bookID) where nbID.kind == .notebook {
                    guard let nb = items[nbID], matchingFilter(nbID) else { continue }
                    scoped[nbID] = nb
                }
            }
            visible = scoped
        } else {
            // Track every item owned by a visible folder so root shows folders rather than
            // flattened contents. Guard against parent cycles by only marking a folder nested
            // when its parent is distinct from itself.
            var contained = Set<CloudID>()
            for entry in items.values where entry.id.kind == .folder {
                for child in mergedIncludes(of: entry.id) where child != entry.id && items[child] != nil {
                    contained.insert(child)
                }
            }
            // Keep cycle-only folders reachable at root so nothing can vanish.
            var parentOf = [CloudID: CloudID]()
            for entry in items.values where entry.id.kind == .folder {
                for child in mergedIncludes(of: entry.id) where child.kind == .folder && child != entry.id && items[child] != nil && parentOf[child] == nil {
                    parentOf[child] = entry.id
                }
            }
            for entry in items.values where entry.id.kind == .folder && contained.contains(entry.id) {
                var cursor: CloudID? = parentOf[entry.id]
                var visited: Set<CloudID> = [entry.id]
                while let next = cursor {
                    if !visited.insert(next).inserted {
                        contained.remove(entry.id)
                        break
                    }
                    cursor = parentOf[next]
                }
            }
            // Notebooks exclusively owned by a document inside a folder stay inside that folder.
            var notebookOwners = [CloudID: Set<CloudID>]()
            for entry in items.values where entry.id.kind == .document {
                for nbID in mergedIncludes(of: entry.id) where nbID.kind == .notebook && items[nbID] != nil {
                    notebookOwners[nbID, default: []].insert(entry.id)
                }
            }
            for (nbID, owners) in notebookOwners where owners.allSatisfy({ contained.contains($0) }) {
                contained.insert(nbID)
            }
            var scoped = [CloudID: CloudEntry]()
            for (id, entry) in items where !contained.contains(id) {
                if id.kind == .folder {
                    if folderMatchesFilter(id, filter: filter, items: items) { scoped[id] = entry }
                } else if matchingFilter(id) {
                    scoped[id] = entry
                }
            }
            visible = scoped
        }

        var ownersByNotebook = [CloudID: [CloudEntry]]()
        for book in items.values where book.id.kind == .document {
            for id in mergedIncludes(of: book.id) where id.kind == .notebook && items[id] != nil {
                ownersByNotebook[id, default: []].append(book)
            }
        }
        var primaryOwner = [CloudID: CloudID]()
        for (nbID, owners) in ownersByNotebook {
            if owners.count == 1 {
                primaryOwner[nbID] = owners[0].id
            } else if let nb = items[nbID] {
                let key = Self.normalizedTitleKey(nb.displayTitle)
                if !key.isEmpty {
                    let exactMatches = owners.filter { Self.normalizedTitleKey($0.displayTitle) == key }
                    if exactMatches.count == 1 {
                        primaryOwner[nbID] = exactMatches[0].id
                    }
                }
            }
        }
        let books = visible.values.filter { $0.id.kind == .document }.sorted { $0.id < $1.id }
        var nested = Set<CloudID>()
        var groups = [CloudID: [CloudEntry]]()
        for book in books {
            for id in mergedIncludes(of: book.id) where id.kind == .notebook {
                guard let notebook = visible[id],
                      primaryOwner[id] == book.id,
                      nested.insert(id).inserted else { continue }
                groups[book.id, default: []].append(notebook)
            }
        }
        var dateMemo = [CloudID: TimeInterval?]()
        let rows = visible.values.filter { !nested.contains($0.id) }.map { entry in
            CloudCatalogRow(
                entry: entry,
                notebooks: groups[entry.id] ?? [],
                folderSummary: entry.id.kind == .folder ? folderSummary(for: entry.id) : nil
            )
        }
        func compareTitle(_ lhs: CloudCatalogRow, _ rhs: CloudCatalogRow) -> Bool {
            let order = lhs.entry.displayTitle.localizedStandardCompare(rhs.entry.displayTitle)
            return order == .orderedSame ? lhs.id < rhs.id : order == .orderedAscending
        }
        return rows.sorted { lhs, rhs in
            switch sort {
            case .name:
                let order = lhs.entry.displayTitle.localizedStandardCompare(rhs.entry.displayTitle)
                if order == .orderedSame { return lhs.id < rhs.id }
                return isAscending ? order == .orderedAscending : order == .orderedDescending
            case .date:
                let lt = effectiveDate(for: lhs.id, items: items, memo: &dateMemo)
                let rt = effectiveDate(for: rhs.id, items: items, memo: &dateMemo)
                switch (lt, rt) {
                case let (l?, r?) where l != r:
                    return isAscending ? l < r : l > r
                case (_?, nil):
                    return true
                case (nil, _?):
                    return false
                default:
                    return compareTitle(lhs, rhs)
                }
            case .kind:
                let lk = kindRank(lhs.id.kind)
                let rk = kindRank(rhs.id.kind)
                if lk != rk { return isAscending ? lk < rk : lk > rk }
                return compareTitle(lhs, rhs)
            case .status:
                let ls = statusRank(for: lhs.id, folderSummary: lhs.folderSummary)
                let rs = statusRank(for: rhs.id, folderSummary: rhs.folderSummary)
                if ls != rs { return isAscending ? ls < rs : ls > rs }
                return compareTitle(lhs, rhs)
            }
        }
    }

    func scopedRows(scope: CloudPanelScope, filter: Int, search: String,
                    extraEntries: [CloudID: CloudEntry] = [:],
                    sort: CloudCatalogSort = .name, ascending: Bool? = nil) -> [CloudCatalogRow] {
        let isAscending = ascending ?? sort.defaultAscending
        var items = all.filter { scope.includes($0.key) }
        for (id, entry) in extraEntries where scope.includes(id) && items[id] == nil {
            items[id] = entry
        }
        let matchingFilter: (CloudID) -> Bool = { id in
            let isLocal = local[id] != nil || extraEntries[id] != nil
            switch filter {
            case 1: return active.contains(id)
            case 2: return !isLocal
            default: return true
            }
        }
        let matchingSearch: (CloudEntry) -> Bool = { entry in
            search.isEmpty || entry.displayTitle.localizedCaseInsensitiveContains(search)
        }
        let rows = items.values
            .filter { matchingFilter($0.id) && matchingSearch($0) }
            .map { CloudCatalogRow(entry: $0, notebooks: [], folderSummary: nil) }
        func compareTitle(_ lhs: CloudCatalogRow, _ rhs: CloudCatalogRow) -> Bool {
            let order = lhs.entry.displayTitle.localizedStandardCompare(rhs.entry.displayTitle)
            return order == .orderedSame ? lhs.id < rhs.id : order == .orderedAscending
        }
        var dateMemo = [CloudID: TimeInterval?]()
        return rows.sorted { lhs, rhs in
            switch sort {
            case .name, .kind:
                let order = lhs.entry.displayTitle.localizedStandardCompare(rhs.entry.displayTitle)
                if order == .orderedSame { return lhs.id < rhs.id }
                return isAscending ? order == .orderedAscending : order == .orderedDescending
            case .date:
                let lt = effectiveDate(for: lhs.id, items: items, memo: &dateMemo)
                let rt = effectiveDate(for: rhs.id, items: items, memo: &dateMemo)
                switch (lt, rt) {
                case let (l?, r?) where l != r:
                    return isAscending ? l < r : l > r
                case (_?, nil):
                    return true
                case (nil, _?):
                    return false
                default:
                    return compareTitle(lhs, rhs)
                }
            case .status:
                let ls = active.contains(lhs.id) ? (verified.contains(lhs.id) ? 0 : 1) : ((local[lhs.id] != nil || extraEntries[lhs.id] != nil) ? 2 : 3)
                let rs = active.contains(rhs.id) ? (verified.contains(rhs.id) ? 0 : 1) : ((local[rhs.id] != nil || extraEntries[rhs.id] != nil) ? 2 : 3)
                if ls != rs { return isAscending ? ls < rs : ls > rs }
                return compareTitle(lhs, rhs)
            }
        }
    }
}

private struct ConnectionDocument: FileDocument {
    static var readableContentTypes: [UTType] { [.json] }
    let data: Data

    init(data: Data) { self.data = data }
    init(configuration: ReadConfiguration) throws {
        guard let bytes = configuration.file.regularFileContents else { throw CocoaError(.fileReadCorruptFile) }
        data = bytes
    }
    func fileWrapper(configuration: WriteConfiguration) throws -> FileWrapper {
        FileWrapper(regularFileWithContents: data)
    }
}

struct CloudPanel: View {
    private enum Transfer {
        case export(CloudAccount)
        case unlock(CloudConnectionFile.Envelope)
    }

    @State private var transfer: Transfer?
    @State private var password = ""
    @State private var confirmation = ""
    @State private var processing = false
    @State private var exporting = false
    @State private var document: ConnectionDocument?
    @State private var notice: String?
    @State private var transferError: String?
    @Bindable var controller: CloudController
    @State private var account = CloudAccount(folder: "", username: "", token: "")
    @State private var newName = ""
    @State private var search = ""
    @State private var confirming: CloudID?
    @State private var settings = false
    @State private var importing = false
    private enum ViewMode: String {
        case grid
        case list
    }

    @State private var filter = 0
    @AppStorage("MarginGraph.CloudPanel.ViewMode") private var viewModeRaw = ViewMode.grid.rawValue
    @AppStorage("MarginGraph.CloudPanel.SortField") private var sortFieldRaw = CloudCatalogSort.date.rawValue
    @AppStorage("MarginGraph.CloudPanel.SortAscending") private var sortAscending = false
    @State private var expanded = Set<CloudID>()
    @State private var diagnostics = false
    @State private var currentFolder: CloudID?
    @State private var isSelecting = false
    @State private var selectedItems = Set<CloudID>()
    @State private var localBibFiles: [(file: URL, entries: [BibTeXEntry])] = []
    @State private var loadingLocalBibs = false

    private var viewMode: ViewMode {
        get { ViewMode(rawValue: viewModeRaw) ?? .grid }
    }

    private var sortField: CloudCatalogSort {
        CloudCatalogSort(rawValue: sortFieldRaw) ?? .date
    }

    private var connecting: Bool { settings || controller.account == nil }

    private var headerTitle: String {
        if controller.panelScope == .documents || connecting || controller.choosingSpace || controller.boundSpace == nil {
            return controller.serviceName
        }
        return "\(controller.serviceName) · \(controller.panelScope.title)"
    }

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Label(headerTitle, systemImage: "icloud").font(.headline)
                if controller.busy && (connecting || controller.choosingSpace || controller.boundSpace == nil) { ProgressView().controlSize(.small) }
                Spacer()
                if controller.account != nil && transfer == nil {
                    Button(settings ? "Back" : "Account") {
                        settings.toggle()
                        account = controller.account ?? account
                        notice = nil
                        transferError = nil
                    }.disabled(controller.busy || processing)
                    .cloudTouchTarget(settings ? "Return to the library" : "Manage the \(controller.serviceName) account")
                }
                Button("Done") { controller.presented = false }.keyboardShortcut(.cancelAction)
                    .cloudTouchTarget("Close \(controller.serviceName)")
            }
            .padding(.horizontal, 16).frame(minHeight: MarginNoteTheme.topToolbarHeight)
            Divider()
            if let message = controller.error {
                Text(message).font(.callout).foregroundStyle(.red).lineLimit(4)
                    .frame(maxWidth: .infinity, alignment: .leading).padding(12)
            }
            if let transfer {
                transferForm(transfer)
            } else if connecting {
                connection
            } else if controller.choosingSpace || controller.boundSpace == nil {
                spacePicker
            } else {
                library
            }
        }
        .tooltipContainer()
        .task(id: controller.boundSpace) {
            controller.scheduleCoverBackfill()
        }
        .task(id: "\(controller.panelScope.rawValue)|\(controller.scopedReferenceFiles.map(\.path).joined(separator: "\n"))") {
            guard controller.panelScope == .reference, !controller.scopedReferenceFiles.isEmpty else {
                localBibFiles = []
                loadingLocalBibs = false
                return
            }
            let files = controller.scopedReferenceFiles
            loadingLocalBibs = true
            let loaded = await Task.detached(priority: .userInitiated) {
                files.compactMap { file -> (file: URL, entries: [BibTeXEntry])? in
                    guard let entries = try? BibTeXLibrary.load(file).entries else { return nil }
                    return (file, entries)
                }
            }.value
            if !Task.isCancelled {
                localBibFiles = loaded
                loadingLocalBibs = false
            }
        }
        .onChange(of: controller.panelScope) { _, _ in
            confirming = nil
            search = ""
            filter = 0
            currentFolder = nil
            isSelecting = false
            selectedItems.removeAll()
        }
        .onChange(of: controller.boundSpace) { _, _ in
            confirming = nil
            search = ""
            filter = 0
            expanded.removeAll()
            diagnostics = false
            newName = ""
            currentFolder = nil
            isSelecting = false
            selectedItems.removeAll()
        }
        .onChange(of: currentFolder) { _, _ in
            confirming = nil
            isSelecting = false
            selectedItems.removeAll()
        }
        .fileImporter(isPresented: $importing, allowedContentTypes: [.json]) { result in
            guard case .success(let url) = result else {
                transferError = "Couldn’t open the connection file."
                return
            }
            processing = true
            Task {
                defer { processing = false }
                do {
                    switch try await CloudConnectionFile.read(url) {
                    case .legacy(let value): review(value)
                    case .encrypted(let file): transfer = .unlock(file)
                    }
                } catch { transferError = "Choose a valid cloud sync connection file." }
            }
        }
        .fileExporter(isPresented: $exporting, document: document, contentType: .json,
                      defaultFilename: controller.account?.effectiveBackend == .couchS3 ? "MarginGraph-Sync" : "MarginGraph-OpenCloud") { result in
            document = nil
            switch result {
            case .success: notice = "Encrypted connection saved. Keep the password separate from the file."
            case .failure: transferError = "Couldn’t save the connection file. Try another location."
            }
        }
    }

    private func finishTransfer() {
        password = ""
        confirmation = ""
        transferError = nil
        transfer = nil
    }

    private func review(_ value: CloudAccount) {
        finishTransfer()
        account = value
        notice = value.effectiveBackend == .couchS3
            ? "Review the server URL and credentials. Choose Connect to verify and save this account."
            : "Review the folder and username. Choose Connect to verify and save this account."
    }

    private func transferForm(_ operation: Transfer) -> some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 12) {
                switch operation {
                case .export(let saved):
                    Text("Export Connection").font(.title3.bold())
                    Text(saved.effectiveBackend == .couchS3
                         ? "The encrypted file includes the saved sync credentials for \(saved.username) at \(URL(string: saved.folder)?.host ?? saved.folder). Library selections stay on this device."
                         : "The encrypted file includes the saved app token for \(saved.username) at \(URL(string: saved.folder)?.host ?? saved.folder). Library selections stay on this device.")
                    Text("Choose a transfer password of at least 12 characters. You’ll need it on the other device.")
                        .foregroundStyle(.secondary)
                    SecureField("Transfer password", text: $password)
                    SecureField("Confirm password", text: $confirmation)
                case .unlock:
                    Text("Import Connection").font(.title3.bold())
                    Text("Enter the password you chose when exporting this connection.")
                    SecureField("Transfer password", text: $password)
                }
                if let transferError { Text(transferError).foregroundStyle(.red) }
                HStack {
                    Button("Cancel") { finishTransfer() }.cloudTouchTarget("Return to account settings")
                    Spacer()
                    if processing { ProgressView().controlSize(.small) }
                    switch operation {
                    case .export(let saved):
                        Button("Save File…") {
                            guard password == confirmation else {
                                transferError = "The passwords don’t match."
                                return
                            }
                            processing = true
                            Task {
                                defer { processing = false }
                                do {
                                    let data = try await CloudConnectionFile.export(saved, password: password)
                                    document = ConnectionDocument(data: data)
                                    finishTransfer()
                                    exporting = true
                                } catch { transferError = "Couldn’t encrypt the saved connection." }
                            }
                        }
                        .buttonStyle(.borderedProminent)
                        .disabled(password.trimmingCharacters(in: .whitespacesAndNewlines).count < 12 || confirmation.isEmpty)
                        .cloudTouchTarget("Save the encrypted connection")
                    case .unlock(let file):
                        Button("Unlock") {
                            processing = true
                            Task {
                                defer { processing = false }
                                do { review(try await file.unlock(password: password)) }
                                catch {
                                    password = ""
                                    transferError = "Check the password or choose an undamaged file."
                                }
                            }
                        }
                        .buttonStyle(.borderedProminent).disabled(password.isEmpty)
                        .cloudTouchTarget("Unlock this connection for review")
                    }
                }
            }
            .textFieldStyle(.roundedBorder).autocorrectionDisabled().disabled(processing).padding(18)
        }
    }

    @ViewBuilder private var transferButtons: some View {
        Button("Import Connection…") {
            notice = nil
            transferError = nil
            importing = true
        }
        .cloudTouchTarget("Choose a cloud sync connection file")
        if let saved = controller.account {
            Button("Export Connection…") {
                notice = nil
                transferError = nil
                transfer = .export(saved)
            }
            .cloudTouchTarget("Export the saved account with a transfer password")
        }
    }

    private var connection: some View {
        let isCouch = account.effectiveBackend == .couchS3
        return ScrollView {
            VStack(alignment: .leading, spacing: 12) {
                Text(isCouch ? "Connect CouchDB + Garage S3" : "Connect a WebDAV folder").font(.title3.bold())
                Picker("Sync Backend", selection: Binding(
                    get: { account.effectiveBackend },
                    set: { next in
                        account.backend = next
                        if next == .couchS3 {
                            if (account.s3Bucket ?? "").isEmpty { account.s3Bucket = "margingraph-blobs" }
                            if (account.s3Region ?? "").isEmpty { account.s3Region = "garage" }
                            if account.username.isEmpty { account.username = "admin" }
                        }
                    }
                )) {
                    Text("CouchDB + Garage S3").tag(CloudAccount.Backend.couchS3)
                    Text("OpenCloud (WebDAV)").tag(CloudAccount.Backend.openCloud)
                }
                .pickerStyle(.segmented)
                Text(isCouch
                     ? "Fast delta sync via Apache CouchDB 3 with Garage S3 on-demand PDF/media storage."
                     : "Use an OpenCloud app token. Only items you select and their related notebooks will sync.")
                    .font(.callout).foregroundStyle(.secondary)
                Text(isCouch ? "Sync server URL" : "WebDAV folder").font(.caption.bold())
                TextField(isCouch ? "https://daily.local:9443" : "https://…/remote.php/dav/files/…/", text: $account.folder)
                Text("Username").font(.caption.bold())
                TextField(isCouch ? "CouchDB username" : "OpenCloud username", text: $account.username)
                Text(isCouch ? "Password" : "App token").font(.caption.bold())
                SecureField(isCouch ? "CouchDB password" : "App token", text: $account.token)
                if isCouch {
                    Text("Garage S3 Access Key").font(.caption.bold())
                    TextField("GK…", text: Binding(
                        get: { account.s3AccessKey ?? "" },
                        set: { account.s3AccessKey = $0 }
                    ))
                    Text("Garage S3 Secret Key").font(.caption.bold())
                    SecureField("Secret access key", text: Binding(
                        get: { account.s3SecretKey ?? "" },
                        set: { account.s3SecretKey = $0 }
                    ))
                    HStack(spacing: 10) {
                        VStack(alignment: .leading, spacing: 4) {
                            Text("S3 Bucket").font(.caption.bold())
                            TextField("margingraph-blobs", text: Binding(
                                get: { account.s3Bucket ?? "" },
                                set: { account.s3Bucket = $0 }
                            ))
                        }
                        VStack(alignment: .leading, spacing: 4) {
                            Text("S3 Region").font(.caption.bold())
                            TextField("garage", text: Binding(
                                get: { account.s3Region ?? "" },
                                set: { account.s3Region = $0 }
                            ))
                        }
                    }
                }
                Text("Certificate SHA-256 · optional for trusted HTTPS").font(.caption.bold())
                TextField("Fingerprint from your administrator", text: $account.fingerprint)
                ViewThatFits(in: .horizontal) {
                    HStack(spacing: 14) { transferButtons.fixedSize() }
                    VStack(alignment: .leading, spacing: 4) { transferButtons }
                }
                if let transferError { Text(transferError).foregroundStyle(.red) }
                if let notice { Text(notice).font(.callout).foregroundStyle(.secondary) }
                HStack {
                    if controller.account != nil {
                        Button("Disconnect", role: .destructive) { controller.disconnect(); settings = false; account.token = ""; notice = nil; transferError = nil }
                            .hoverHint("Remove the account from this device and keep both copies")
                            .cloudTouchTarget("Remove the account from this device and keep both copies")
                    }
                    Spacer()
                    Button("Connect") {
                        notice = nil
                        transferError = nil
                        Task {
                            await controller.connect(account)
                            if controller.error == nil { settings = false }
                        }
                    }.buttonStyle(.borderedProminent)
                    .cloudTouchTarget(isCouch ? "Verify the sync server and save this connection" : "Verify the WebDAV folder and save this connection")
                }
                Text("The app saves credentials in this device’s Keychain. Disconnecting keeps your local and cloud copies.")
                    .font(.caption).foregroundStyle(.secondary)
            }
            .textFieldStyle(.roundedBorder)
            .autocorrectionDisabled()
            #if os(iOS)
            .textInputAutocapitalization(.never)
            #endif
            .disabled(controller.busy || processing).padding(18)
        }
    }

    private var spacePicker: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                HStack {
                    Text("Choose Cloud Library").font(.title3.bold())
                    Spacer(minLength: 4)
                    Button("Refresh") { Task { await controller.refreshSpaces() } }
                        .cloudTouchTarget(controller.account?.effectiveBackend == .couchS3
                                          ? "Check the sync server for cloud libraries"
                                          : "Check OpenCloud for library folders")
                }
                Text(controller.account?.effectiveBackend == .couchS3
                     ? "Choose which cloud library “\(controller.localLibraryName)” syncs with. Each library stays isolated."
                     : "Choose which OpenCloud library folder “\(controller.localLibraryName)” syncs with. Each library stays isolated.")
                    .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                VStack(spacing: 0) {
                    ForEach(controller.availableSpaces, id: \.self) { name in
                        spaceButton(.named(name))
                    }
                    if controller.hasLegacyRoot { spaceButton(.legacyRoot) }
                }
                Divider()
                Text("Create New Cloud Library").font(.headline)
                TextField("Library name", text: $newName)
                    .textFieldStyle(.roundedBorder)
                    .autocorrectionDisabled()
                    #if os(iOS)
                    .textInputAutocapitalization(.never)
                    #endif
                HStack {
                    if controller.boundSpace != nil {
                        Button("Cancel") { controller.choosingSpace = false }
                            .cloudTouchTarget("Keep the current cloud library")
                    }
                    Spacer(minLength: 4)
                    Button("Create & Use") {
                        let name = newName
                        Task { await controller.selectSpace(.named(name)) }
                    }
                    .buttonStyle(.borderedProminent)
                    .disabled(newName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                    .cloudTouchTarget("Create this folder and use it for this library")
                }
            }
            .disabled(controller.busy)
            .padding(18)
        }
        .task {
            await controller.refreshSpaces()
            let suggested = CloudLibrarySpace.suggestedName(from: controller.localLibraryName)
            guard newName.isEmpty, !Task.isCancelled else { return }
            if !controller.availableSpaces.contains(where: { $0.caseInsensitiveCompare(suggested) == .orderedSame }) {
                newName = suggested
            }
        }
    }

    private func spaceButton(_ space: CloudLibrarySpace) -> some View {
        Button {
            Task { await controller.selectSpace(space) }
        } label: {
            HStack {
                Image(systemName: "folder").foregroundStyle(Color.accentColor)
                Text(space.title).lineLimit(2).multilineTextAlignment(.leading)
                Spacer(minLength: 4)
                if case .named(let name) = space,
                   name.caseInsensitiveCompare(controller.localLibraryName) == .orderedSame {
                    Text("Recommended").font(.caption.weight(.medium))
                        .foregroundStyle(Color.accentColor)
                        .padding(.horizontal, 7).padding(.vertical, 3)
                        .background(Color.accentColor.opacity(0.1), in: Capsule())
                }
                Image(systemName: controller.boundSpace == space ? "checkmark" : "chevron.right")
                    .font(.caption).foregroundStyle(.secondary)
            }
            .padding(.horizontal, 10)
            .frame(maxWidth: .infinity, minHeight: 44)
            .background(controller.boundSpace == space ? Color.accentColor.opacity(0.10) : .clear,
                        in: RoundedRectangle(cornerRadius: 8))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(space.title)
        .accessibilityAddTraits(controller.boundSpace == space ? .isSelected : [])
        .cloudTouchTarget(space == .legacyRoot ? "Use the original WebDAV folder" : "Use this \(controller.serviceName) library")
    }

    private var syncControls: some View {
        HStack {
            Button("Switch…") { controller.changeSpace() }
                .cloudTouchTarget("Choose another cloud library")
            Button("Sync Now") { Task { await controller.run() } }
                .cloudTouchTarget("Check for changes in this cloud library")
        }.disabled(controller.userBusy)
    }

    private var libraryTitle: some View {
        Text("Cloud Library: " + (controller.boundSpace?.title ?? ""))
            .font(.headline).lineLimit(2).truncationMode(.middle)
    }

    private func localReferenceIndex() -> (files: [CloudID: URL], entries: [CloudID: CloudEntry]) {
        guard controller.panelScope == .reference else { return ([:], [:]) }
        var map = [CloudID: URL]()
        var entries = [CloudID: CloudEntry]()
        for group in localBibFiles {
            for entry in group.entries {
                let id = CloudID.citation(entry.key)
                if map[id] == nil {
                    map[id] = group.file
                    entries[id] = CloudEntry(
                        id: id,
                        title: entry.key + (entry.title.isEmpty ? "" : " · " + entry.title)
                    )
                }
            }
        }
        return (map, entries)
    }

    private var library: some View {
        VStack(spacing: 10) {
            ViewThatFits(in: .horizontal) {
                HStack { libraryTitle.fixedSize(); Spacer(minLength: 8); syncControls }
                VStack(alignment: .leading, spacing: 2) {
                    libraryTitle
                    syncControls
                }.frame(maxWidth: .infinity, alignment: .leading)
            }.padding(.horizontal, 16)
            CloudSyncStatus(controller: controller).padding(.horizontal, 16)
            HStack {
                Button { diagnostics.toggle() } label: {
                    Label("Sync health", systemImage: diagnostics ? "chevron.down" : "chevron.right")
                        .font(.callout.bold()).frame(minHeight: 44).contentShape(Rectangle())
                }.buttonStyle(.plain)
                Spacer()
                SyncConflictButton(items: controller.conflicts, resolve: controller.resolve)
            }.padding(.horizontal, 16)
            if diagnostics {
                CloudHealth(controller: controller)
            } else if let focus = controller.focus {
                ScrollView {
                    VStack(spacing: 4) {
                        if controller.belongsToAnotherSpace(controller.file) {
                            Text("This bibliography belongs to another cloud library. Switch back to manage it.")
                                .padding()
                        } else {
                            item(controller.overview.all[focus.id] ?? focus, file: controller.file)
                        }
                        Button("Show All Items") {
                            controller.focus = nil
                            controller.focusIsLocal = false
                            controller.file = nil
                            currentFolder = nil
                            isSelecting = false
                            selectedItems.removeAll()
                        }
                        .cloudTouchTarget("Show the complete local and cloud catalog").padding()
                    }
                }
            } else {
                let scope = controller.panelScope
                let isScoped = scope != .documents
                let refIndex = localReferenceIndex()
                let localBibMap = refIndex.files
                let extraBibEntries = refIndex.entries
                let activeFolder = isScoped ? nil : currentFolder.flatMap { controller.overview.all[$0] != nil ? $0 : nil }
                let results = isScoped
                    ? controller.overview.scopedRows(
                        scope: scope,
                        filter: filter,
                        search: search,
                        extraEntries: extraBibEntries,
                        sort: sortField,
                        ascending: sortAscending
                    )
                    : controller.overview.catalogRows(
                        filter: filter,
                        search: search,
                        folder: activeFolder,
                        sort: sortField,
                        ascending: sortAscending
                    )
                let unsyncedLocalIDs = Set(results.compactMap { row -> CloudID? in
                    let id = row.id
                    let isActive = controller.overview.active.contains(id)
                    let isLocal = controller.overview.local[id] != nil || localBibMap[id] != nil
                    return (!isActive && isLocal && id.kind != .folder) ? id : nil
                })
                Picker("Show", selection: $filter) {
                    Text("All").tag(0)
                    Text("Syncing").tag(1)
                    Text("Cloud Only").tag(2)
                }.labelsHidden().pickerStyle(.segmented).padding(.horizontal, 16)
                HStack(spacing: 8) {
                    TextField(
                        activeFolder.flatMap { controller.overview.all[$0]?.displayTitle }.map { "Search in \($0)" }
                            ?? scope.searchPlaceholder,
                        text: $search
                    )
                    .textFieldStyle(.roundedBorder)
                    if isScoped && !unsyncedLocalIDs.isEmpty {
                        Button {
                            Task { await controller.run(.selectMany(unsyncedLocalIDs, files: localBibMap)) }
                        } label: {
                            Label("Upload All (\(unsyncedLocalIDs.count))", systemImage: "arrow.up.circle")
                                .font(.callout.weight(.medium))
                                .lineLimit(1)
                        }
                        .buttonStyle(.borderedProminent)
                        .controlSize(.small)
                        .disabled(controller.userBusy)
                        .fixedSize()
                    }
                    if scope != .reference {
                        viewModeToggle
                    }
                }
                .padding(.horizontal, 16)
                sortBar
                    .padding(.horizontal, 16)
                if scope == .reference && !localBibFiles.isEmpty {
                    VStack(spacing: 6) {
                        ForEach(localBibFiles, id: \.file) { group in
                            let groupIDs = Set(group.entries.map { CloudID.citation($0.key) })
                            let groupUnsynced = groupIDs.filter { !controller.overview.active.contains($0) }
                            let groupSynced = groupIDs.count - groupUnsynced.count
                            HStack(spacing: 10) {
                                Image(systemName: "doc.text.fill")
                                    .foregroundStyle(Color.accentColor)
                                VStack(alignment: .leading, spacing: 1) {
                                    Text(group.file.lastPathComponent)
                                        .font(.callout.weight(.semibold))
                                        .lineLimit(1)
                                    Text("\(group.entries.count) \(group.entries.count == 1 ? "entry" : "entries") · \(groupSynced) synced")
                                        .font(.caption)
                                        .foregroundStyle(.secondary)
                                }
                                Spacer(minLength: 8)
                                if groupUnsynced.isEmpty {
                                    Label("All Synced", systemImage: "checkmark.circle.fill")
                                        .font(.caption.weight(.medium))
                                        .foregroundStyle(.green)
                                } else {
                                    Button {
                                        var fileMap = [CloudID: URL]()
                                        for id in groupUnsynced { fileMap[id] = group.file }
                                        Task { await controller.run(.selectMany(groupUnsynced, files: fileMap)) }
                                    } label: {
                                        Label("Upload \(group.file.lastPathComponent)", systemImage: "arrow.up.circle")
                                            .font(.caption.weight(.medium))
                                            .lineLimit(1)
                                    }
                                    .buttonStyle(.borderedProminent)
                                    .controlSize(.small)
                                    .disabled(controller.userBusy)
                                    .hoverHint("Upload all unsynced citations from \(group.file.lastPathComponent)")
                                }
                            }
                            .padding(.horizontal, 12)
                            .padding(.vertical, 8)
                            .background(Color.accentColor.opacity(0.08), in: RoundedRectangle(cornerRadius: 8))
                        }
                    }
                    .padding(.horizontal, 16)
                }
                if let activeFolder {
                    folderNavigationBar(activeFolder, results: results)
                        .padding(.horizontal, 16)
                }
                if isSelecting {
                    selectionActionBar(results: results)
                        .padding(.horizontal, 16)
                }
                ScrollView {
                    if scope == .reference && loadingLocalBibs && results.isEmpty {
                        ProgressView("Reading bibliography files…")
                            .padding()
                    } else if results.isEmpty {
                        Text(scope.emptyMessage)
                            .foregroundStyle(.secondary)
                            .multilineTextAlignment(.center)
                            .padding()
                    } else if scope != .reference && viewMode == .grid {
                        LazyVGrid(
                            columns: [GridItem(.adaptive(minimum: 132, maximum: 176), spacing: 14, alignment: .top)],
                            alignment: .leading,
                            spacing: 16
                        ) {
                            ForEach(results) { row in
                                gridItem(row)
                            }
                        }
                        .padding(.horizontal, 16)
                        .padding(.vertical, 12)
                    } else {
                        LazyVStack(spacing: 0) {
                            ForEach(results) { row in
                                item(row.entry, file: localBibMap[row.id], folderSummary: row.folderSummary)
                                if !row.notebooks.isEmpty {
                                    let open = expanded.contains(row.id)
                                    Button {
                                        if open { expanded.remove(row.id) } else { expanded.insert(row.id) }
                                        confirming = nil
                                    } label: {
                                        Label(open ? "Hide notebooks" : "Show notebooks (\(row.notebooks.count))",
                                              systemImage: open ? "chevron.down" : "chevron.right")
                                            .font(.callout)
                                            .cloudTouchTarget("Manage linked notebooks individually")
                                    }
                                    .buttonStyle(.plain).foregroundStyle(Color.accentColor)
                                    .frame(maxWidth: .infinity, alignment: .leading)
                                    .padding(.horizontal, 16).padding(.bottom, 8)
                                    if open {
                                        let titleCounts = Dictionary(grouping: row.notebooks, by: \.displayTitle).mapValues(\.count)
                                        ForEach(row.notebooks) { notebook in
                                            let disambiguate = (titleCounts[notebook.displayTitle] ?? 0) > 1
                                            item(notebook, file: nil, disambiguateTitle: disambiguate).padding(.leading, 20)
                                        }
                                    }
                                }
                                Divider()
                            }
                        }
                    }
                }
            }
        }.padding(.top, 12)
    }

    private func folderNavigationBar(_ folderID: CloudID, results: [CloudCatalogRow]) -> some View {
        let info = controller.overview
        let crumbs = info.folderBreadcrumbs(for: folderID)
        let active = info.active.contains(folderID)
        let local = info.local[folderID] != nil
        let summary = info.folderSummary(for: folderID)
        let allChildrenActive = summary.totalItems > 0 && summary.activeItems == summary.totalItems
        let allChildrenLocal = summary.totalItems > 0 && summary.localItems == summary.totalItems
        let isFolderSynced = active || allChildrenActive

        return ViewThatFits(in: .horizontal) {
            HStack(spacing: 8) {
                breadcrumbTrail(crumbs)
                Spacer(minLength: 4)
                folderBarActions(folderID, results: results, isFolderSynced: isFolderSynced,
                                 allLocal: local && allChildrenLocal)
            }
            VStack(alignment: .leading, spacing: 6) {
                breadcrumbTrail(crumbs)
                folderBarActions(folderID, results: results, isFolderSynced: isFolderSynced,
                                 allLocal: local && allChildrenLocal)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    private func breadcrumbTrail(_ crumbs: [CloudEntry]) -> some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 4) {
                Button {
                    currentFolder = nil
                } label: {
                    HStack(spacing: 3) {
                        Image(systemName: "chevron.left")
                            .font(.caption.weight(.semibold))
                        Text("All Items")
                            .font(.callout.weight(.medium))
                    }
                    .foregroundStyle(Color.accentColor)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .cloudTouchTarget("Return to the top-level sync list")

                ForEach(Array(crumbs.enumerated()), id: \.element.id) { index, crumb in
                    let isLast = index == crumbs.count - 1
                    Image(systemName: "chevron.right")
                        .font(.caption2.weight(.semibold))
                        .foregroundStyle(.tertiary)
                    if isLast {
                        Label(crumb.displayTitle, systemImage: "folder.fill")
                            .font(.callout.weight(.semibold))
                            .foregroundStyle(.primary)
                            .lineLimit(1)
                    } else {
                        Button(crumb.displayTitle) {
                            currentFolder = crumb.id
                        }
                        .font(.callout.weight(.medium))
                        .foregroundStyle(Color.accentColor)
                        .buttonStyle(.plain)
                        .lineLimit(1)
                    }
                }
            }
            .padding(.vertical, 2)
        }
    }

    @ViewBuilder
    private func folderBarActions(_ folderID: CloudID, results: [CloudCatalogRow],
                                  isFolderSynced: Bool, allLocal: Bool) -> some View {
        HStack(spacing: 6) {
            if !results.isEmpty && !isSelecting {
                Button("Select") {
                    isSelecting = true
                    selectedItems.removeAll()
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
                .cloudTouchTarget("Select one or more items in this folder to sync")
            }
            if !isSelecting {
                if isFolderSynced {
                    Button("Stop Syncing") {
                        Task { await controller.run(.stop(folderID)) }
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                    .disabled(controller.userBusy)
                } else {
                    Button(allLocal ? "Sync Folder" : "Download Folder") {
                        Task { await controller.run(.select(folderID, nil)) }
                    }
                    .buttonStyle(.borderedProminent)
                    .controlSize(.small)
                    .disabled(controller.userBusy)
                }
            }
        }
    }

    private func selectionActionBar(results: [CloudCatalogRow]) -> some View {
        let resultIDs = Set(results.map(\.id))
        let allSelected = !resultIDs.isEmpty && resultIDs.isSubset(of: selectedItems)
        let hasCloudOnly = selectedItems.contains { controller.overview.local[$0] == nil }
        let actionTitle = selectedItems.isEmpty
            ? "Sync Selected"
            : "\(hasCloudOnly ? "Download" : "Sync") (\(selectedItems.count))"

        return HStack(spacing: 8) {
            Button(allSelected ? "Deselect All" : "Select All") {
                if allSelected {
                    selectedItems.subtract(resultIDs)
                } else {
                    selectedItems.formUnion(resultIDs)
                }
            }
            .buttonStyle(.bordered)
            .controlSize(.small)

            Spacer(minLength: 4)

            Button("Cancel") {
                isSelecting = false
                selectedItems.removeAll()
            }
            .buttonStyle(.bordered)
            .controlSize(.small)

            Button(actionTitle) {
                let ids = selectedItems
                isSelecting = false
                selectedItems.removeAll()
                Task { await controller.run(.selectMany(ids)) }
            }
            .buttonStyle(.borderedProminent)
            .controlSize(.small)
            .disabled(selectedItems.isEmpty || controller.userBusy)
        }
        .padding(.vertical, 4)
    }

    private func folderStatusText(active: Bool, synced: Bool, local: Bool, summary: CloudFolderSummary) -> String {
        if active {
            if synced { return "Synced" }
            if summary.totalItems > 0 && summary.verifiedItems > 0 {
                return "\(summary.verifiedItems)/\(summary.totalItems) synced"
            }
            return "Pending"
        }
        if summary.totalItems > 0 && summary.verifiedItems == summary.totalItems && summary.activeItems == summary.totalItems {
            return "Synced"
        }
        if summary.totalItems > 0 && summary.activeItems > 0 {
            return "\(summary.activeItems)/\(summary.totalItems) syncing"
        }
        if summary.totalItems > 0 && summary.localItems > 0 && summary.localItems < summary.totalItems {
            return "\(summary.localItems)/\(summary.totalItems) on device"
        }
        return local ? "On device" : "Cloud only"
    }

    private var sortBar: some View {
        let directionLabel = sortField.directionLabel(ascending: sortAscending)
        return HStack(spacing: 8) {
            Text("Sort")
                .font(.caption.weight(.medium))
                .foregroundStyle(.secondary)
            Picker("Sort by", selection: Binding(
                get: { sortField },
                set: { next in
                    sortFieldRaw = next.rawValue
                    sortAscending = next.defaultAscending
                }
            )) {
                ForEach(CloudCatalogSort.allCases) { option in
                    Text(option.title).tag(option)
                }
            }
            .labelsHidden()
            .pickerStyle(.segmented)
            Button {
                sortAscending.toggle()
            } label: {
                Image(systemName: sortAscending ? "arrow.up" : "arrow.down")
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(Color.primary)
                    #if os(iOS)
                    .frame(width: 34, height: 30)
                    #else
                    .frame(width: 28, height: 22)
                    #endif
                    .background(
                        RoundedRectangle(cornerRadius: 6, style: .continuous)
                            .fill(Color.secondary.opacity(0.12))
                    )
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel(directionLabel)
            .hoverHint(directionLabel)
        }
    }

    private func toggleSelection(_ id: CloudID) {
        if selectedItems.contains(id) {
            selectedItems.remove(id)
        } else {
            selectedItems.insert(id)
        }
    }

    private var viewModeToggle: some View {
        HStack(spacing: 2) {
            modeButton(.grid, icon: "square.grid.2x2", label: "Grid View")
            modeButton(.list, icon: "list.bullet", label: "List View")
        }
        .padding(2)
        .background(Color.secondary.opacity(0.12), in: RoundedRectangle(cornerRadius: 7, style: .continuous))
    }

    private func modeButton(_ mode: ViewMode, icon: String, label: String) -> some View {
        let selected = viewMode == mode
        return Button {
            viewModeRaw = mode.rawValue
        } label: {
            Image(systemName: icon)
                .font(.system(size: 13, weight: selected ? .semibold : .regular))
                .foregroundStyle(selected ? Color.primary : Color.secondary)
                #if os(iOS)
                .frame(width: 34, height: 30)
                #else
                .frame(width: 28, height: 22)
                #endif
                .background(
                    RoundedRectangle(cornerRadius: 5, style: .continuous)
                        .fill(selected ? MarginNoteTheme.control : Color.clear)
                )
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(label)
        .accessibilityAddTraits(selected ? .isSelected : [])
        .hoverHint(label)
    }

    private func gridItem(_ row: CloudCatalogRow) -> some View {
        let entry = row.entry
        let info = controller.overview
        let id = entry.id
        let isFolder = id.kind == .folder
        let summary = row.folderSummary ?? (isFolder ? info.folderSummary(for: id) : nil)
        let active = info.active.contains(id)
        let downloaded = info.downloaded.contains(id)
        let local = info.local[id] != nil || (controller.focus?.id == id && controller.focusIsLocal)
        let synced = active && info.verified.contains(id) && controller.error == nil
        let status: String = {
            if let summary {
                return folderStatusText(active: active, synced: synced, local: local, summary: summary)
            }
            return active ? (synced ? "Synced" : "Pending") : local ? "On device" : "Cloud only"
        }()
        let canOpen = local && (id.kind == .document || id.kind == .notebook) && controller.onOpen != nil
        let isSelected = selectedItems.contains(id)

        return VStack(alignment: .leading, spacing: 6) {
            ZStack(alignment: .topTrailing) {
                Group {
                    if isFolder {
                        CloudFolderThumbnail(itemCount: summary?.directCount ?? 0, fillContainer: true)
                    } else if id.kind == .document {
                        CloudDocumentThumbnail(entry: entry, controller: controller, fillContainer: true)
                    } else {
                        ZStack {
                            RoundedRectangle(cornerRadius: 6, style: .continuous)
                                .fill(Color.secondary.opacity(0.10))
                            Image(systemName: iconName(for: id))
                                .font(.system(size: 28, weight: .regular))
                                .foregroundStyle(.secondary)
                        }
                        .aspectRatio(3.0 / 4.0, contentMode: .fit)
                        .overlay(
                            RoundedRectangle(cornerRadius: 6, style: .continuous)
                                .stroke(Color.primary.opacity(0.10), lineWidth: 0.75)
                        )
                    }
                }
                .overlay(
                    RoundedRectangle(cornerRadius: 6, style: .continuous)
                        .stroke(isSelecting && isSelected ? Color.accentColor : Color.clear, lineWidth: 2.5)
                )
                .contentShape(Rectangle())
                .onTapGesture {
                    if isSelecting {
                        toggleSelection(id)
                    } else if isFolder {
                        currentFolder = id
                    } else if canOpen && !controller.userBusy {
                        controller.openLocal(id)
                    }
                }

                // Compact selection or sync status badge
                Group {
                    if isSelecting {
                        Image(systemName: isSelected ? "checkmark.circle.fill" : "circle")
                            .font(.system(size: 18, weight: .semibold))
                            .foregroundStyle(isSelected ? Color.accentColor : Color.white)
                            .shadow(color: .black.opacity(0.35), radius: 2)
                            .padding(2)
                    } else if active {
                        Image(systemName: synced ? "icloud.fill" : "exclamationmark.icloud.fill")
                            .font(.system(size: 11, weight: .semibold))
                            .foregroundStyle(synced ? Color.accentColor : Color.orange)
                            .padding(5)
                            .background(.regularMaterial, in: Circle())
                    } else if !local {
                        Image(systemName: "icloud.and.arrow.down")
                            .font(.system(size: 10.5, weight: .semibold))
                            .foregroundStyle(.secondary)
                            .padding(5)
                            .background(.regularMaterial, in: Circle())
                    }
                }
                .padding(5)
                .allowsHitTesting(false)
            }

            Text(id == .zettelVault ? CloudEntry.zettelVault.title : entry.displayTitle)
                .font(.caption.weight(.medium))
                .lineLimit(2)
                .multilineTextAlignment(.leading)
                .frame(maxWidth: .infinity, minHeight: 30, alignment: .topLeading)
                .contentShape(Rectangle())
                .onTapGesture {
                    if isSelecting {
                        toggleSelection(id)
                    } else if isFolder {
                        currentFolder = id
                    }
                }

            HStack(spacing: 4) {
                Text(id == .zettelVault ? status : "\(id.kind.rawValue.capitalized) · \(status)")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                if !row.notebooks.isEmpty {
                    Spacer(minLength: 2)
                    Text("\(row.notebooks.count) nb")
                        .font(.caption2)
                        .foregroundStyle(.tertiary)
                        .fixedSize(horizontal: true, vertical: false)
                }
            }

            if !isSelecting {
                if confirming == id {
                    VStack(alignment: .leading, spacing: 4) {
                        Text("Remove local copy?")
                            .font(.caption2.weight(.medium))
                        HStack(spacing: 6) {
                            Button("Cancel") { confirming = nil }
                                .controlSize(.mini)
                            Button("Remove", role: .destructive) {
                                confirming = nil
                                Task { await controller.run(.remove(id)) }
                            }
                            .controlSize(.mini)
                        }
                    }
                } else {
                    HStack(spacing: 6) {
                        if canOpen {
                            Button("Open") { controller.openLocal(id) }
                                .buttonStyle(.borderedProminent)
                                .controlSize(.small)
                                .lineLimit(1)
                                .fixedSize(horizontal: true, vertical: false)
                        }
                        if active {
                            Button((canOpen || (isFolder && downloaded && local)) ? "Stop" : "Stop Syncing") {
                                Task { await controller.run(.stop(id)) }
                            }
                            .buttonStyle(.bordered)
                            .controlSize(.small)
                            .lineLimit(1)
                            .fixedSize(horizontal: true, vertical: false)
                            .hoverHint("Stop syncing this item and keep both copies")
                        } else {
                            let allFolderLocal = isFolder && local && ((summary?.totalItems ?? 0) == 0 || summary?.localItems == summary?.totalItems)
                            Button {
                                Task { await controller.run(.select(id, nil)) }
                            } label: {
                                Label((isFolder ? allFolderLocal : local) ? "Upload" : "Download",
                                      systemImage: (isFolder ? allFolderLocal : local) ? "arrow.up.circle" : "icloud.and.arrow.down")
                            }
                            .buttonStyle(.borderedProminent)
                            .controlSize(.small)
                            .lineLimit(1)
                            .fixedSize(horizontal: true, vertical: false)
                            .hoverHint(isFolder ? "Download and sync this folder and everything in it" : (local ? "Upload and sync to cloud" : "Download & Sync"))
                        }
                        if downloaded && local {
                            Button(role: .destructive) {
                                confirming = id
                            } label: {
                                Image(systemName: "trash")
                                    .font(.caption)
                            }
                            .buttonStyle(.bordered)
                            .controlSize(.small)
                            .accessibilityLabel("Remove Download")
                            .hoverHint("Remove Download…")
                        }
                    }
                    .disabled(controller.userBusy)
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .topLeading)
    }

    private func iconName(for id: CloudID) -> String {
        switch id.kind {
        case .document: return "doc.text"
        case .notebook: return "point.3.connected.trianglepath.dotted"
        case .folder: return "folder"
        case .deck: return "rectangle.stack"
        case .bibliography: return "books.vertical"
        case .zettel: return "note.text"
        }
    }

    private func item(_ entry: CloudEntry, file: URL?, disambiguateTitle: Bool = false,
                      folderSummary: CloudFolderSummary? = nil) -> some View {
        let info = controller.overview
        let id = entry.id
        let isFolder = id.kind == .folder
        let summary = folderSummary ?? (isFolder ? info.folderSummary(for: id) : nil)
        let active = info.active.contains(id)
        let downloaded = info.downloaded.contains(id)
        let local = info.local[id] != nil || file != nil || (controller.focus?.id == id && controller.focusIsLocal)
        let synced = active && info.verified.contains(id) && controller.error == nil
        let status: String = {
            if let summary {
                return folderStatusText(active: active, synced: synced, local: local, summary: summary)
            }
            return active ? (synced ? "Synced" : "Pending") : local ? "On device" : "Cloud only"
        }()
        let heading = disambiguateTitle
            ? "\(entry.displayTitle) · \(id.uuid.uuidString.prefix(6))"
            : entry.displayTitle
        let isSelected = selectedItems.contains(id)
        return HStack(alignment: .top, spacing: 12) {
            if isSelecting {
                Image(systemName: isSelected ? "checkmark.circle.fill" : "circle")
                    .font(.system(size: 20))
                    .foregroundStyle(isSelected ? Color.accentColor : Color.secondary)
                    .padding(.top, 14)
            }
            if isFolder {
                CloudFolderThumbnail(itemCount: summary?.directCount ?? 0, fillContainer: false)
                    .contentShape(Rectangle())
                    .onTapGesture {
                        if isSelecting { toggleSelection(id) } else { currentFolder = id }
                    }
            } else if id.kind == .document {
                CloudDocumentThumbnail(entry: entry, controller: controller)
            }
            VStack(alignment: .leading, spacing: 6) {
                if id == .zettelVault {
                    Label(CloudEntry.zettelVault.title, systemImage: "note.text").font(.body.weight(.medium))
                    Text("All notes, projects and images · " + status).font(.caption).foregroundStyle(.secondary)
                } else {
                    Text(heading).font(.body.weight(.medium)).lineLimit(3)
                        .contentShape(Rectangle())
                        .onTapGesture {
                            if isSelecting { toggleSelection(id) } else if isFolder { currentFolder = id }
                        }
                    Text(id.kind.rawValue.capitalized + " · " + status).font(.caption).foregroundStyle(.secondary)
                }
                if let summary {
                    let countText = "\(summary.directCount) \(summary.directCount == 1 ? "item" : "items")"
                    Text("\(countText) · Includes nested folders, books and related notebooks.")
                        .font(.caption).foregroundStyle(.secondary)
                } else if !entry.includes.isEmpty {
                    Text(entry.includes.count == 1 ? "Includes one related notebook and all its cards." :
                         "Includes \(entry.includes.count) related notebooks and all their cards.")
                        .font(.caption).foregroundStyle(.secondary)
                }
                if !isSelecting {
                    if confirming == id {
                        Text("Remove this download and its unshared downloads here? The cloud copy will stay available.")
                            .font(.callout)
                        HStack {
                            Button("Cancel") { confirming = nil }.cloudTouchTarget("Keep this download")
                            Button("Remove Download", role: .destructive) {
                                confirming = nil
                                Task { await controller.run(.remove(id)) }
                            }.cloudTouchTarget("Verify changes and remove the local download")
                        }
                    } else {
                        ViewThatFits(in: .horizontal) {
                            HStack { actions(id, active: active, local: local, downloaded: downloaded, file: file, folderSummary: summary) }.fixedSize()
                            VStack(alignment: .leading) { actions(id, active: active, local: local, downloaded: downloaded, file: file, folderSummary: summary) }
                        }
                    }
                }
            }
        }
        .buttonStyle(.bordered)
        .disabled(controller.userBusy)
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, 16).padding(.vertical, 12)
        .contentShape(Rectangle())
        .onTapGesture {
            if isSelecting { toggleSelection(id) }
        }
    }

    @ViewBuilder private func actions(_ id: CloudID, active: Bool, local: Bool, downloaded: Bool, file: URL?,
                                      folderSummary: CloudFolderSummary? = nil) -> some View {
        if id.kind == .folder {
            Button("Open") { currentFolder = id }
                .buttonStyle(.borderedProminent)
                .hoverHint("Open this folder to view or sync individual items")
                .cloudTouchTarget("Open this folder")
        } else if local && (id.kind == .document || id.kind == .notebook) && controller.onOpen != nil {
            Button("Open") { controller.openLocal(id) }
                .buttonStyle(.borderedProminent)
                .hoverHint("Open this \(id.kind == .document ? "document" : "notebook")")
                .cloudTouchTarget("Open this \(id.kind == .document ? "document" : "notebook")")
        }
        if active {
            Button("Stop Syncing") { Task { await controller.run(.stop(id)) } }
                .hoverHint("Stop syncing this item and keep both copies")
                .cloudTouchTarget("Stop syncing this item and keep both copies")
        } else {
            let allFolderLocal = id.kind == .folder && local && ((folderSummary?.totalItems ?? 0) == 0 || folderSummary?.localItems == folderSummary?.totalItems)
            let isUpload = id.kind == .folder ? allFolderLocal : local
            let label = id.kind == .folder
                ? (allFolderLocal ? "Sync Folder" : "Download All")
                : (local ? "Upload" : "Download & Sync")
            Button {
                Task { await controller.run(.select(id, file)) }
            } label: {
                Label(label, systemImage: isUpload ? "arrow.up.circle" : "icloud.and.arrow.down")
            }
            .buttonStyle(.borderedProminent)
            .cloudTouchTarget(id.kind == .folder ? "Download and sync this folder and everything in it" : (local ? "Upload and sync this item to the selected cloud library" : "Download this item and keep it in sync"))
        }
        if downloaded && local {
            Button("Remove Download…") { confirming = id }
                .cloudTouchTarget("Review removal of this local download")
        }
    }
}

private struct CloudFolderThumbnail: View {
    let itemCount: Int
    var fillContainer: Bool = false

    var body: some View {
        let radius: CGFloat = fillContainer ? 6 : 4
        let shape = RoundedRectangle(cornerRadius: radius, style: .continuous)

        Group {
            if fillContainer {
                Color.clear
                    .aspectRatio(3.0 / 4.0, contentMode: .fit)
                    .frame(maxWidth: .infinity)
                    .overlay { content }
            } else {
                Color.clear
                    .frame(width: 40, height: 54)
                    .overlay { content }
            }
        }
        .background(
            LinearGradient(
                colors: [
                    Color(red: 0.94, green: 0.94, blue: 0.96),
                    Color(red: 0.88, green: 0.89, blue: 0.92)
                ],
                startPoint: .top,
                endPoint: .bottom
            )
        )
        .clipShape(shape)
        .overlay(shape.stroke(Color.primary.opacity(0.10), lineWidth: 0.75))
        .shadow(color: .black.opacity(0.08), radius: 2, y: 1)
        .accessibilityHidden(true)
    }

    private var content: some View {
        VStack(spacing: fillContainer ? 10 : 3) {
            Image(systemName: "folder.fill")
                .font(.system(size: fillContainer ? 48 : 20))
                .foregroundStyle(
                    LinearGradient(
                        colors: [
                            Color(red: 0.28, green: 0.58, blue: 0.96),
                            Color(red: 0.16, green: 0.44, blue: 0.86)
                        ],
                        startPoint: .top,
                        endPoint: .bottom
                    )
                )
                .shadow(color: Color.blue.opacity(0.2), radius: fillContainer ? 3 : 1, x: 0, y: fillContainer ? 2 : 1)

            if fillContainer {
                Text("\(itemCount) \(itemCount == 1 ? "item" : "items")")
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(.secondary)
                    .padding(.horizontal, 8)
                    .padding(.vertical, 3)
                    .background(MarginNoteTheme.raised.opacity(0.85), in: Capsule())
            } else {
                Text("\(itemCount)")
                    .font(.system(size: 9, weight: .semibold))
                    .foregroundStyle(.secondary)
                    .monospacedDigit()
            }
        }
    }
}


private struct CloudDocumentThumbnail: View {
    let entry: CloudEntry
    let controller: CloudController
    var fillContainer: Bool = false
    @State private var imageData: Data?

    var body: some View {
        let rendered = (imageData ?? controller.cachedCover(for: entry)).flatMap(CloudCoverStore.image(from:))
        let radius: CGFloat = fillContainer ? 6 : 4
        let shape = RoundedRectangle(cornerRadius: radius, style: .continuous)

        Group {
            if fillContainer {
                // Anchor layout strictly to a 3:4 box so wide video frames or tall covers
                // can never expand the grid cell or collide with neighboring cards.
                Color.clear
                    .aspectRatio(3.0 / 4.0, contentMode: .fit)
                    .frame(maxWidth: .infinity)
                    .overlay {
                        thumbnailContent(rendered, radius: radius)
                    }
            } else {
                Color.clear
                    .frame(width: 40, height: 54)
                    .overlay {
                        thumbnailContent(rendered, radius: radius)
                    }
            }
        }
        .background(Color.white)
        .clipShape(shape)
        .overlay(shape.stroke(Color.primary.opacity(0.12), lineWidth: 0.75))
        .shadow(color: .black.opacity(0.08), radius: 2, y: 1)
        .accessibilityHidden(true)
        .task(id: "\(entry.id.id):\(entry.coverDigest ?? "")") {
            if imageData == nil {
                imageData = controller.cachedCover(for: entry)
            }
            if imageData == nil {
                imageData = await controller.loadCover(for: entry)
            }
        }
    }

    @ViewBuilder
    private func thumbnailContent(_ rendered: Image?, radius: CGFloat) -> some View {
        if let rendered {
            rendered
                .resizable()
                .scaledToFill()
        } else {
            ZStack {
                RoundedRectangle(cornerRadius: radius, style: .continuous)
                    .fill(Color.secondary.opacity(0.10))
                Image(systemName: "doc.text")
                    .font(.system(size: fillContainer ? 26 : 16, weight: .regular))
                    .foregroundStyle(.secondary.opacity(0.75))
            }
        }
    }
}

// Keep the status slot stable as items change and isolate frequent updates
// from the sorted catalog and its rows.
private struct CloudSyncStatus: View {
    let controller: CloudController

    var body: some View {
        VStack(alignment: .leading, spacing: 3) {
            if controller.busy, let progress = controller.progress {
                let phase = progress.phase.trimmingCharacters(in: CharacterSet(charactersIn: "…"))
                let count = progress.total > 0 ? " \(progress.completed) / \(progress.total)" : "…"
                let item = progress.currentItem.isEmpty ? "" : " · " + progress.currentItem
                Text(phase + count + item).monospacedDigit().lineLimit(1).truncationMode(.tail)
                ProgressView(value: Double(progress.completed), total: Double(max(1, progress.total)))
                    .progressViewStyle(.linear).tint(Color.accentColor)
                    .controlSize(.small).accessibilityLabel("Sync progress")
            } else if let cover = controller.coverBackfillProgress {
                Text("\(cover.phase) \(cover.completed) / \(cover.total)").monospacedDigit().lineLimit(1)
                ProgressView(value: Double(cover.completed), total: Double(max(1, cover.total)))
                    .progressViewStyle(.linear).tint(Color.accentColor)
                    .controlSize(.small).accessibilityLabel("Thumbnail sync progress")
            } else if let last = controller.lastSync {
                Label("Last sync \(last.formatted(date: .abbreviated, time: .shortened))", systemImage: "clock").lineLimit(1)
            } else {
                Label("Ready to sync", systemImage: "icloud")
            }
        }
        .font(.caption).foregroundStyle(.secondary)
        .frame(maxWidth: .infinity, minHeight: 26, alignment: .leading)
    }
}
