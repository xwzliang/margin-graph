import SwiftUI
import UniformTypeIdentifiers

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
            .accessibilityLabel("OpenCloud")
            .help("OpenCloud")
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
            let active = cloud.overview.active.contains(id)
            let verified = active && cloud.overview.verified.contains(id)
            let pending = active && (!verified || cloud.error != nil)
            Button {
                cloud.show(CloudEntry(id: id, title: title), file: file)
            } label: {
                Image(systemName: pending ? "exclamationmark.icloud" : verified ? "icloud.fill" : "arrow.up.circle")
                    .font(.system(size: 10, weight: .medium))
                    .foregroundStyle(pending ? Color.orange : verified ? Color.accentColor : Color.secondary.opacity(0.65))
                    .frame(width: 30, height: 16)
                    #if os(iOS)
                    .padding(.top, 6).frame(width: 44, height: 44, alignment: .top)
                    #endif
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Cloud options for " + title)
            .accessibilityValue(pending ? "Sync pending" : verified ? "Synced" : "Local only")
            .help(active ? "Manage sync for " + title : "Sync " + title + " to OpenCloud")
        }
    }
}

struct CloudZettelButton: View {
    @Environment(\.marginCloud) private var cloud

    var body: some View {
        if cloud?.account != nil {
            CloudItemButton(id: .zettelVault, title: CloudEntry.zettelVault.title).appTooltip("Cloud Sync")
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
                cloud.show(CloudEntry(id: id, title: entry.key + " · " + entry.title), file: url)
            } label: {
                Label("OpenCloud…", systemImage: cloud.overview.active.contains(id) &&
                    cloud.overview.verified.contains(id) ? "icloud.fill" : "icloud")
            }
        }
    }
}

struct CloudPanel: View {
    @Bindable var controller: CloudController
    @State private var account = CloudAccount(folder: "", username: "", token: "")
    @State private var search = ""
    @State private var confirming: CloudID?
    @State private var settings = false
    @State private var importing = false
    @State private var filter = 0

    private var connecting: Bool { settings || controller.account == nil }

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Label("OpenCloud", systemImage: "icloud").font(.headline)
                if controller.busy { ProgressView().controlSize(.small) }
                Spacer()
                if controller.account != nil {
                    Button(settings ? "Back" : "Account") {
                        settings.toggle()
                        account = controller.account ?? account
                    }.disabled(controller.busy)
                }
                Button("Done") { controller.presented = false }.keyboardShortcut(.cancelAction)
            }
            .padding(.horizontal, 16).frame(minHeight: 52)
            Divider()
            if let message = controller.error {
                Text(message).font(.callout).foregroundStyle(.red).lineLimit(4)
                    .frame(maxWidth: .infinity, alignment: .leading).padding(12)
            }
            if connecting {
                connection
            } else {
                library
            }
        }
        .fileImporter(isPresented: $importing, allowedContentTypes: [.json]) { result in
            do {
                let url = try result.get()
                let scoped = url.startAccessingSecurityScopedResource()
                defer { if scoped { url.stopAccessingSecurityScopedResource() } }
                account = try JSONDecoder().decode(CloudAccount.self, from: Data(contentsOf: url))
                _ = try account.validatedURL()
            } catch { controller.error = "Choose a valid OpenCloud connection file." }
        }
    }

    private var connection: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 12) {
                Text("Connect a WebDAV folder").font(.title3.bold())
                Text("Use an OpenCloud app token. Only items you select and their related notebooks will sync.")
                    .font(.callout).foregroundStyle(.secondary)
                Text("WebDAV folder").font(.caption.bold())
                TextField("https://…/remote.php/dav/files/…/", text: $account.folder)
                Text("Username").font(.caption.bold())
                TextField("OpenCloud username", text: $account.username)
                Text("App token").font(.caption.bold())
                SecureField("App token", text: $account.token)
                Text("Certificate SHA-256 · optional for trusted HTTPS").font(.caption.bold())
                TextField("Fingerprint from your administrator", text: $account.fingerprint)
                Button("Import Connection…") { importing = true }
                HStack {
                    if controller.account != nil {
                        Button("Disconnect", role: .destructive) { controller.disconnect(); settings = false; account.token = "" }
                    }
                    Spacer()
                    Button("Connect") {
                        Task {
                            await controller.connect(account)
                            if controller.error == nil { settings = false }
                        }
                    }.buttonStyle(.borderedProminent)
                }
                Text("The app saves credentials in this device’s Keychain. Disconnecting keeps your local and cloud copies.")
                    .font(.caption).foregroundStyle(.secondary)
            }
            .textFieldStyle(.roundedBorder)
            .autocorrectionDisabled()
            #if os(iOS)
            .textInputAutocapitalization(.never)
            #endif
            .disabled(controller.busy).padding(18)
        }
    }

    private var results: [CloudEntry] {
        let info = controller.overview
        return info.all.values.filter {
            (filter == 0 || (filter == 1 ? info.active.contains($0.id) : info.local[$0.id] == nil))
                && (search.isEmpty || $0.title.localizedCaseInsensitiveContains(search))
        }.sorted { $0.title.localizedStandardCompare($1.title) == .orderedAscending }
    }

    private var library: some View {
        VStack(spacing: 10) {
            HStack {
                if let last = controller.lastSync {
                    Text("Last sync \(last.formatted(date: .abbreviated, time: .shortened))").font(.caption)
                }
                Spacer()
                Button("Sync Now") { Task { await controller.run() } }.disabled(controller.busy)
            }.padding(.horizontal, 16)
            if let focus = controller.focus {
                ScrollView {
                    VStack(spacing: 4) {
                        item(controller.overview.all[focus.id] ?? focus, file: controller.file)
                        Button("Show All Items") { controller.focus = nil; controller.file = nil }.padding()
                    }
                }
            } else {
                Picker("Show", selection: $filter) {
                    Text("All").tag(0)
                    Text("Syncing").tag(1)
                    Text("Cloud Only").tag(2)
                }.labelsHidden().pickerStyle(.segmented).padding(.horizontal, 16)
                TextField("Search titles", text: $search).textFieldStyle(.roundedBorder).padding(.horizontal, 16)
                ScrollView {
                    LazyVStack(spacing: 0) {
                        if results.isEmpty { Text("No matching items").foregroundStyle(.secondary).padding() }
                        ForEach(results) { entry in
                            item(entry, file: nil)
                            Divider()
                        }
                    }
                }
            }
        }.padding(.top, 12)
    }

    private func item(_ entry: CloudEntry, file: URL?) -> some View {
        let info = controller.overview
        let id = entry.id
        let active = info.active.contains(id)
        let downloaded = info.downloaded.contains(id)
        let local = info.local[id] != nil || file != nil
        let status = active ? (info.verified.contains(id) && controller.error == nil ? "Synced" : "Pending") :
            local ? "On device" : "Cloud only"
        return VStack(alignment: .leading, spacing: 6) {
            if id == .zettelVault {
                Label(CloudEntry.zettelVault.title, systemImage: "note.text").font(.body.weight(.medium))
                Text("All notes, projects and images · " + status).font(.caption).foregroundStyle(.secondary)
            } else {
                Text(entry.title).font(.body.weight(.medium)).lineLimit(3)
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
                    Button("Cancel") { confirming = nil }
                    Button("Remove Download", role: .destructive) {
                        confirming = nil
                        Task { await controller.run(.remove(id)) }
                    }
                }
            } else {
                ViewThatFits(in: .horizontal) {
                    HStack { actions(id, active: active, local: local, downloaded: downloaded, file: file) }.fixedSize()
                    VStack(alignment: .leading) { actions(id, active: active, local: local, downloaded: downloaded, file: file) }
                }
            }
        }
        .buttonStyle(.bordered)
        .disabled(controller.busy)
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, 16).padding(.vertical, 12)
    }

    @ViewBuilder private func actions(_ id: CloudID, active: Bool, local: Bool, downloaded: Bool, file: URL?) -> some View {
        if active {
            Button("Stop Syncing") { Task { await controller.run(.stop(id)) } }
        } else {
            Button(local ? "Sync to Cloud" : "Download & Sync") { Task { await controller.run(.select(id, file)) } }
        }
        if downloaded && local {
            Button("Remove Download…") { confirming = id }
        }
    }
}
