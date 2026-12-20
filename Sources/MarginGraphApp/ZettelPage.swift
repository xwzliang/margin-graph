import AppKit
import MarginGraphCore
import SwiftUI
import UniformTypeIdentifiers

struct ZettelPage: View {
    let model: AppModel
    @Binding var isSearchPresented: Bool
    @Binding var searchQuery: String
    @State private var showMirror = false

    var body: some View {
        let mirror = model.orgMirror
        ZettelWorkspace(store: model.zettel, isSearchPresented: $isSearchPresented, searchQuery: $searchQuery,
                        references: model.referenceWorkspace.quickEntries, openCard: { id in
            // The active notebook stays mounted in the model while editing a note.
            // Reuse its card and PDF instead of decoding the entire graph again.
            if let card = model.mindMapCards.first(where: { $0.id == id && $0.topicId == model.selectedTopicID }) {
                model.workspaceMode = .splitView
                model.isInStudyWorkspace = true
                model.select(card: card)
                model.cardIDToCenter = id
            } else {
                model.handleDeepLink(DeepLinkHandler.url(forCard: id))
            }
        }, pick: chooseFile, mirrorButton: { compact in
            AnyView(Button { showMirror = true } label: {
                HStack(spacing: 5) {
                    Image(systemName: "arrow.triangle.2.circlepath")
                    if !compact { Text("Org-roam").font(.system(size: 13, weight: .medium)) }
                    if mirror.hasWarning { Circle().fill(.orange).frame(width: 7, height: 7) }
                }
                .padding(.horizontal, 8).frame(minWidth: 44, minHeight: 44).contentShape(Rectangle())
            }.buttonStyle(.plain).hoverHint(compact ? "Org-roam Zettel Sync" : "").accessibilityLabel("Org-roam"))
        }, mirrorBanner: { AnyView(OrgMirrorBanner(mirror: mirror)) })
        .disabled(showMirror)
        .accessibilityHidden(showMirror)
        .overlay {
            if showMirror {
                OrgMirrorSettings(mirror: mirror) { showMirror = false }
            }
        }
        .clipped()
        .id(ObjectIdentifier(model.database))
    }

    private func chooseFile(vault: Bool) {
        // The Notes window can receive an accessibility action while the
        // application is inactive and has no key window.
        guard let window = NSApp.keyWindow ?? NSApp.mainWindow
            ?? NSApp.windows.first(where: { $0.isVisible && $0.canBecomeMain }) else { return }
        let store = model.zettel
        let panel = NSOpenPanel()
        panel.canChooseDirectories = vault
        panel.canChooseFiles = !vault
        panel.allowedContentTypes = vault ? [.folder] : [.image]
        panel.prompt = vault ? "Import" : "Insert Image"
        panel.beginSheetModal(for: window) { response in
            guard response == .OK, let url = panel.url else { return }
            Task {
                if vault { await store.importVault(url) }
                else { await store.insertImage(url) }
            }
        }
    }
}

private struct OrgMirrorBanner: View {
    let mirror: ZettelOrgMirrorController

    var body: some View {
        if let root = mirror.mirrorDirectory, mirror.hasWarning {
            let issue = mirror.validationIssues.first
            let path = mirror.conflicts.first ?? issue?.path
            let message = mirror.lastError ?? (mirror.conflicts.isEmpty
                ? issue?.message ?? "" : "Both versions were kept. Review the conflict copy.")
            ViewThatFits(in: .horizontal) {
                HStack {
                    Label(message, systemImage: "exclamationmark.triangle").lineLimit(2)
                    Spacer()
                    actions(root: root, path: path)
                }
                VStack(alignment: .leading) {
                    Text(message).lineLimit(2)
                    actions(root: root, path: path)
                }
            }
            .font(.callout).padding(.horizontal, 14).padding(.vertical, 7)
            .frame(maxWidth: .infinity, alignment: .leading).background(.orange.opacity(0.14))
        }
    }

    private func actions(root: URL, path: String?) -> some View {
        HStack {
            SyncConflictButton(items: mirror.reviews, resolve: mirror.resolve)
            Button("Reveal in Finder") {
                NSWorkspace.shared.activateFileViewerSelecting([path.map { root.appendingPathComponent($0) } ?? root])
            }
            Button("Re-sync") { mirror.syncNow() }.disabled(mirror.isSyncing)
        }.fixedSize()
    }
}

private struct OrgMirrorSettings: View {
    @Bindable var mirror: ZettelOrgMirrorController
    let close: () -> Void

    private var snippet: String {
        let quote = ZettelOrgMirrorController.quoted
        return """
        (use-package margin-graph-roam
          :load-path "~/path/to/margin-graph/emacs"
          :custom
          (margin-graph-roam-cli-path \(quote(mirror.cliPath)))
          (margin-graph-roam-database \(quote(mirror.databasePath)))
          (margin-graph-roam-directory \(quote(mirror.mirrorDirectory?.path ?? "~/org-roam/zettel")))
          :config (margin-graph-roam-mode 1))
        """
    }

    var body: some View {
        GeometryReader { proxy in
            ZStack {
                Color.black.opacity(0.20).onTapGesture(perform: close)
                VStack(spacing: 14) {
                    HStack {
                        Text("Org-roam Zettel Sync").font(.title2.bold())
                        Spacer()
                        Button("Done", action: close).keyboardShortcut(.cancelAction)
                    }
                    Divider()
                    ScrollView {
                        VStack(alignment: .leading, spacing: 12) {
                            Text("Mirror folder").font(.headline)
                            Text(mirror.mirrorDirectory?.path ?? "Choose a dedicated zettel folder inside your Org-roam directory.")
                                .textSelection(.enabled).foregroundStyle(.secondary)
                            HStack {
                                Button(mirror.mirrorDirectory == nil ? "Choose Folder…" : "Change Folder…", action: choose)
                                    .disabled(mirror.databasePath.isEmpty || mirror.isSyncing)
                                if mirror.mirrorDirectory != nil {
                                    Button("Clear") { mirror.configure(nil) }.disabled(mirror.isSyncing)
                                }
                                Spacer()
                                Button(mirror.isSyncing ? "Syncing…" : "Sync Now") { mirror.syncNow() }
                                    .disabled(mirror.mirrorDirectory == nil || mirror.isSyncing)
                            }
                            if let date = mirror.lastSyncDate {
                                Text("\(date.formatted()) · \(mirror.lastSummary)").font(.callout)
                            }
                            if let error = mirror.lastError { Text(error).foregroundStyle(.red) }
                            SyncConflictButton(items: mirror.reviews, resolve: mirror.resolve)
                            ForEach(mirror.conflicts, id: \.self) { path in Text("Conflict · \(path)") }
                            ForEach(mirror.validationIssues, id: \.path) { issue in
                                Text("\(issue.path) · \(issue.message)")
                            }
                            Divider()
                            Toggle("Notify Emacs via emacsclient", isOn: $mirror.notifyEmacsClient)
                            Text("CLI path").font(.headline)
                            Text(mirror.cliPath).font(.system(.callout, design: .monospaced)).textSelection(.enabled)
                            HStack {
                                Text("Emacs setup").font(.headline)
                                Spacer()
                                Button("Copy Snippet") {
                                    NSPasteboard.general.clearContents()
                                    NSPasteboard.general.setString(snippet, forType: .string)
                                }.disabled(mirror.mirrorDirectory == nil)
                            }
                            Text(snippet).font(.system(.callout, design: .monospaced))
                                .textSelection(.enabled).padding(10).frame(maxWidth: .infinity, alignment: .leading)
                                .background(.black.opacity(0.05), in: RoundedRectangle(cornerRadius: 8))
                        }.padding(.trailing, 8).frame(maxWidth: .infinity, alignment: .leading)
                    }
                }
                .padding(20)
                .frame(width: min(560, max(0, proxy.size.width - 32)), height: min(560, max(0, proxy.size.height - 32)))
                .background(MarginNoteTheme.shelfBackground, in: RoundedRectangle(cornerRadius: 14))
                .shadow(color: .black.opacity(0.18), radius: 10, y: 3)
            }
        }
    }

    private func choose() {
        guard let window = NSApp.keyWindow else { return }
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.canCreateDirectories = true
        panel.prompt = "Choose"
        panel.message = "Choose the dedicated Zettel folder. Changes and deletions sync both ways."
        panel.beginSheetModal(for: window) { response in
            if response == .OK, let url = panel.url { mirror.configure(url) }
        }
    }
}
