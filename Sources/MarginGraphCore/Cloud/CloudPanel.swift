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

struct CloudToolbarButton: View {
    @Environment(\.marginCloud) private var cloud

    var body: some View {
        if let cloud {
            Button { cloud.show() } label: {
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
    var id: CloudID { entry.id }
}

extension CloudOverview {
    // Group notebooks that belong to a single visible document under that document
    // even when titles differ slightly (e.g. punctuation or custom study titles).
    // Filter first so a notebook stays reachable when its parent is absent from this tab.
    func catalogRows(filter: Int, search: String) -> [CloudCatalogRow] {
        let visible = all.filter { id, entry in
            (filter == 0 || (filter == 1 ? active.contains(id) : local[id] == nil))
                && (search.isEmpty || entry.displayTitle.localizedCaseInsensitiveContains(search))
        }
        let books = visible.values.filter { $0.id.kind == .document }.sorted { $0.id < $1.id }
        var ownerCount = [CloudID: Int]()
        for book in books {
            let ids = Set(book.includes + (remote[book.id]?.includes ?? []))
            for id in ids where id.kind == .notebook && visible[id] != nil {
                ownerCount[id, default: 0] += 1
            }
        }
        var nested = Set<CloudID>()
        var groups = [CloudID: [CloudEntry]]()
        for book in books {
            let ids = Set(book.includes + (remote[book.id]?.includes ?? []))
            for id in ids.sorted() where id.kind == .notebook {
                guard let notebook = visible[id],
                      ownerCount[id] == 1,
                      nested.insert(id).inserted else { continue }
                groups[book.id, default: []].append(notebook)
            }
        }
        return visible.values.filter { !nested.contains($0.id) }.sorted { lhs, rhs in
            let lt = lhs.uploadedAt ?? remote[lhs.id]?.uploadedAt
            let rt = rhs.uploadedAt ?? remote[rhs.id]?.uploadedAt
            switch (lt, rt) {
            case let (l?, r?) where l != r:
                return l > r
            case (_?, nil):
                return true
            case (nil, _?):
                return false
            default:
                let order = lhs.displayTitle.localizedStandardCompare(rhs.displayTitle)
                return order == .orderedSame ? lhs.id < rhs.id : order == .orderedAscending
            }
        }.map { CloudCatalogRow(entry: $0, notebooks: groups[$0.id] ?? []) }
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
    @State private var expanded = Set<CloudID>()
    @State private var diagnostics = false

    private var viewMode: ViewMode {
        get { ViewMode(rawValue: viewModeRaw) ?? .grid }
    }

    private var connecting: Bool { settings || controller.account == nil }

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Label(controller.serviceName, systemImage: "icloud").font(.headline)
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
        .onChange(of: controller.boundSpace) { _, _ in
            confirming = nil
            search = ""
            filter = 0
            expanded.removeAll()
            diagnostics = false
            newName = ""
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
                        Button("Show All Items") { controller.focus = nil; controller.focusIsLocal = false; controller.file = nil }
                            .cloudTouchTarget("Show the complete local and cloud catalog").padding()
                    }
                }
            } else {
                Picker("Show", selection: $filter) {
                    Text("All").tag(0)
                    Text("Syncing").tag(1)
                    Text("Cloud Only").tag(2)
                }.labelsHidden().pickerStyle(.segmented).padding(.horizontal, 16)
                HStack(spacing: 8) {
                    TextField("Search titles", text: $search)
                        .textFieldStyle(.roundedBorder)
                    viewModeToggle
                }
                .padding(.horizontal, 16)
                ScrollView {
                    let results = controller.overview.catalogRows(filter: filter, search: search)
                    if results.isEmpty {
                        Text("No matching items").foregroundStyle(.secondary).padding()
                    } else if viewMode == .grid {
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
                                item(row.entry, file: nil)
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
        let active = info.active.contains(id)
        let downloaded = info.downloaded.contains(id)
        let local = info.local[id] != nil || (controller.focus?.id == id && controller.focusIsLocal)
        let synced = active && info.verified.contains(id) && controller.error == nil
        let status = active ? (synced ? "Synced" : "Pending") : local ? "On device" : "Cloud only"
        let canOpen = local && (id.kind == .document || id.kind == .notebook) && controller.onOpen != nil

        return VStack(alignment: .leading, spacing: 6) {
            ZStack(alignment: .topTrailing) {
                Group {
                    if id.kind == .document {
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
                .contentShape(Rectangle())
                .onTapGesture {
                    if canOpen && !controller.userBusy {
                        controller.openLocal(id)
                    }
                }

                // Compact sync status badge
                Group {
                    if active {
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
                        Button(canOpen ? "Stop" : "Stop Syncing") {
                            Task { await controller.run(.stop(id)) }
                        }
                        .buttonStyle(.bordered)
                        .controlSize(.small)
                        .lineLimit(1)
                        .fixedSize(horizontal: true, vertical: false)
                        .hoverHint("Stop syncing this item and keep both copies")
                    } else {
                        Button(local ? "Sync" : "Download") {
                            Task { await controller.run(.select(id, nil)) }
                        }
                        .buttonStyle(.bordered)
                        .controlSize(.small)
                        .lineLimit(1)
                        .fixedSize(horizontal: true, vertical: false)
                        .hoverHint(local ? "Sync to Cloud" : "Download & Sync")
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

    private func item(_ entry: CloudEntry, file: URL?, disambiguateTitle: Bool = false) -> some View {
        let info = controller.overview
        let id = entry.id
        let active = info.active.contains(id)
        let downloaded = info.downloaded.contains(id)
        let local = info.local[id] != nil || file != nil || (controller.focus?.id == id && controller.focusIsLocal)
        let status = active ? (info.verified.contains(id) && controller.error == nil ? "Synced" : "Pending") :
            local ? "On device" : "Cloud only"
        let heading = disambiguateTitle
            ? "\(entry.displayTitle) · \(id.uuid.uuidString.prefix(6))"
            : entry.displayTitle
        return HStack(alignment: .top, spacing: 12) {
            if id.kind == .document {
                CloudDocumentThumbnail(entry: entry, controller: controller)
            }
            VStack(alignment: .leading, spacing: 6) {
                if id == .zettelVault {
                    Label(CloudEntry.zettelVault.title, systemImage: "note.text").font(.body.weight(.medium))
                    Text("All notes, projects and images · " + status).font(.caption).foregroundStyle(.secondary)
                } else {
                    Text(heading).font(.body.weight(.medium)).lineLimit(3)
                    Text(id.kind.rawValue.capitalized + " · " + status).font(.caption).foregroundStyle(.secondary)
                }
                if !entry.includes.isEmpty {
                    Text(id.kind == .folder ? "Includes nested folders, books and related notebooks." :
                         entry.includes.count == 1 ? "Includes one related notebook and all its cards." :
                         "Includes \(entry.includes.count) related notebooks and all their cards.")
                        .font(.caption).foregroundStyle(.secondary)
                }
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
                        HStack { actions(id, active: active, local: local, downloaded: downloaded, file: file) }.fixedSize()
                        VStack(alignment: .leading) { actions(id, active: active, local: local, downloaded: downloaded, file: file) }
                    }
                }
            }
        }
        .buttonStyle(.bordered)
        .disabled(controller.userBusy)
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, 16).padding(.vertical, 12)
    }

    @ViewBuilder private func actions(_ id: CloudID, active: Bool, local: Bool, downloaded: Bool, file: URL?) -> some View {
        if local && (id.kind == .document || id.kind == .notebook) && controller.onOpen != nil {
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
            Button(local ? "Sync to Cloud" : "Download & Sync") { Task { await controller.run(.select(id, file)) } }
                .cloudTouchTarget(local ? "Sync this item to the selected cloud library" : "Download this item and keep it in sync")
        }
        if downloaded && local {
            Button("Remove Download…") { confirming = id }
                .cloudTouchTarget("Review removal of this local download")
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
