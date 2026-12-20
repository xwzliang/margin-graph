import SwiftUI
import WebKit

enum ZettelGraphResources {
    static var index: URL? {
        #if SWIFT_PACKAGE
        // SwiftPM's generated accessor checks the app root and then an absolute
        // build path. Prefer the signed copy even on the development machine.
        if let resources = Bundle.main.resourceURL,
           let packaged = Bundle(url: resources.appendingPathComponent("MarginGraph_MarginGraphCore.bundle")) {
            return packaged.url(forResource: "index", withExtension: "html", subdirectory: "ZettelGraph")
        }
        guard Bundle.main.bundleURL.pathExtension != "app" else { return nil }
        let bundle = Bundle.module
        #else
        let bundle = Bundle.main
        #endif
        return bundle.url(forResource: "index", withExtension: "html", subdirectory: "ZettelGraph")
    }
}

private struct GraphPayload: Sendable {
    let id = UUID()
    let json: String
    let hasFleeting: Bool

    init(_ data: ZettelGraphData) throws {
        json = String(decoding: try JSONEncoder().encode(data), as: UTF8.self)
        hasFleeting = data.nodes.contains { $0.kind == .fleeting }
    }
}

private struct GraphOptions: Equatable {
    var mode = "2d"
    var hidden: Set<ZettelGraphKind> = []
    var connected = false
    var query = ""
    var fit = 0
    var focus = 0
}

struct ZettelGraphView: View {
    let database: Database
    let revision: Int
    let initialCenter: UUID?
    let selection: UUID?
    @State private var neighborhood: ZettelNeighborhood?
    @State private var center: UUID?
    @State private var depth = 0

    private struct Scope: Equatable {
        let revision: Int
        let center: UUID?
        let depth: Int
        let loaded: Bool
    }
    let close: () -> Void
    let open: (UUID) -> Void
    @State private var payload: GraphPayload?
    @State private var options = GraphOptions()
    @State private var counts = (nodes: 0, links: 0, matches: 0)
    @State private var expanded = false
    @FocusState private var searching: Bool
    @State private var ready = false
    @State private var failed = false

    var body: some View {
        GeometryReader { proxy in
            VStack(spacing: 0) {
                header(width: proxy.size.width)
                ZStack {
                    if let payload, let url = ZettelGraphResources.index {
                        GraphWebView(url: url, payload: payload, options: options, open: open, focusNode: focusNode) { result in
                            ready = result != nil
                            failed = !ready
                            if let result { counts = result }
                        }
                    }
                    if failed || ZettelGraphResources.index == nil {
                        Text("Couldn’t load the graph.")
                    } else if !ready {
                        ProgressView("Loading graph…")
                    }
                }.frame(maxWidth: .infinity, maxHeight: .infinity).clipped()
            }.background(Color(red: 16/255, green: 16/255, blue: 32/255))
        }
        .foregroundStyle(.white)
        .environment(\.colorScheme, .dark)
        .tint(.white)
        .clipped().tooltipContainer()
        #if os(macOS)
        .onReceive(NotificationCenter.default.publisher(for: .notesFind)) { _ in searching = true }
        #endif
        .task(id: revision) {
            neighborhood = nil
            do {
                let root = center ?? initialCenter ?? selection
                let index = try await database.zettelRead { reader in
                    var data = try reader.zettelGraphDataInSnapshot()
                    if let root, !data.nodes.contains(where: { $0.id == root }) {
                        // An isolated Study card is absent from the normal vault graph.
                        let extra = try reader.studyGraphNodes(ids: [root.uuidString])
                        data = ZettelGraphData(nodes: data.nodes + extra, links: data.links)
                    }
                    return ZettelNeighborhood(data)
                }
                guard !Task.isCancelled else { return }
                if center == nil, initialCenter != nil { depth = 1 }
                center = root.flatMap { index.labels[$0] == nil ? nil : $0 } ?? index.graph.nodes.first?.id
                neighborhood = index
            } catch {
                if !Task.isCancelled { failed = true }
            }
        }
        .task(id: Scope(revision: revision, center: center, depth: depth, loaded: neighborhood != nil)) {
            guard let neighborhood else { return }
            let work = Task.detached(priority: .userInitiated) { [center, depth] in
                try Task.checkCancellation()
                return try GraphPayload(neighborhood.data(around: center, hops: depth))
            }
            do {
                let next = try await withTaskCancellationHandler { try await work.value } onCancel: { work.cancel() }
                guard !Task.isCancelled else { return }
                payload = next
            } catch { if !Task.isCancelled { failed = true } }
        }
    }

    private func focusNode(_ id: UUID) {
        guard neighborhood?.labels[id] != nil else { return }
        center = id
        if depth == 0 { depth = 1 }
        options.query = ""
        options.hidden.removeAll()
        options.connected = false
        searching = false
    }

    @ViewBuilder private var depthBar: some View {
        if let center, let title = neighborhood?.labels[center] {
            HStack(spacing: 4) {
                Text(depth == 0 ? "Local Graph" : title)
                    .lineLimit(1).frame(maxWidth: .infinity, alignment: .leading)
                    .foregroundStyle(.white.opacity(0.85))
                ForEach([1, 2, 0], id: \.self) { value in
                    Button {
                        if value > 0 && depth == 0 { focusNode(center) }
                        depth = value
                    } label: {
                        Text(value == 0 ? "Full" : value == 1 ? "1 hop" : "2 hops")
                            .frame(minWidth: 54, minHeight: 30)
                            .background(depth == value ? Color.indigo : .clear, in: Capsule())
                            .frame(minHeight: 44).contentShape(Rectangle())
                    }.buttonStyle(.plain).accessibilityAddTraits(value == depth ? .isSelected : [])
                }
            }.padding(.horizontal, 8).accessibilityElement(children: .contain)
                .accessibilityLabel("Local Graph")
        }
    }

    private func header(width: CGFloat) -> some View {
        let compact = width < 650
        let inline = width >= 1020
        return VStack(spacing: 0) {
            HStack(spacing: 6) {
                ZettelTool("Close Graph", "xmark", shortcut: "Esc", action: close).keyboardShortcut(.cancelAction)
                if !compact { search.frame(maxWidth: 280) }
                Text(verbatim: "\(counts.nodes) \(counts.nodes == 1 ? "node" : "nodes") · \(counts.links) \(counts.links == 1 ? "link" : "links")")
                    .monospacedDigit().lineLimit(1).minimumScaleFactor(0.7).foregroundStyle(.white.opacity(0.75))
                Spacer(minLength: 0)
                if inline { filters }
                controls
            }
            depthBar
            if compact {
                HStack(spacing: 4) {
                    search
                    ZettelTool("Graph Filters", expanded || options.connected || !options.hidden.isEmpty
                               ? "line.3.horizontal.decrease.circle.fill" : "line.3.horizontal.decrease.circle") {
                        searching = false
                        expanded.toggle()
                    }
                }
            }
            if !inline && (!compact || expanded) {
                ViewThatFits(in: .horizontal) {
                    filters.fixedSize()
                    VStack(spacing: 0) { kinds; connected }
                }
            }
        }
        .font(.system(size: 12, weight: .medium))
        .padding(.horizontal, 10).padding(.bottom, 4)
        #if os(iOS)
        // Full-screen iPad windows still have a multitasking button at top center.
        .padding(.top, UIDevice.current.userInterfaceIdiom == .pad ? 24 : 0)
        #endif
        .background(Color(red: 0.14, green: 0.14, blue: 0.24))
    }

    private func focus() {
        searching = false
        options.focus += 1
    }

    private var search: some View {
        HStack(spacing: 4) {
            Image(systemName: "magnifyingglass").foregroundStyle(.secondary)
            TextField("Search graph", text: $options.query)
                .textFieldStyle(.plain).focused($searching).onSubmit(focus)
                .accessibilityLabel("Search graph").submitLabel(.search)
                .autocorrectionDisabled()
                #if os(iOS)
                .textInputAutocapitalization(.never)
                #endif
            if !options.query.isEmpty {
                Button("\(counts.matches) \(counts.matches == 1 ? "match" : "matches")", action: focus)
                    .buttonStyle(.plain).foregroundStyle(.cyan).monospacedDigit()
                    .lineLimit(1).frame(minHeight: 40).disabled(counts.matches == 0)
                    .hoverHint("Focus best match  ↩")
                ZettelTool("Clear Graph Search", "xmark.circle.fill") {
                    options.query = ""
                    searching = true
                }
            }
        }
        .padding(.leading, 10).frame(height: 44)
        .background { RoundedRectangle(cornerRadius: 9).fill(.black.opacity(0.24)).frame(height: 34) }
    }

    private var filters: some View { HStack(spacing: 10) { kinds; connected } }

    private var kinds: some View {
        HStack(spacing: 10) {
            ForEach(ZettelGraphKind.allCases, id: \.self) { kind in
                if kind != .fleeting || payload?.hasFleeting == true {
                    let enabled = !options.hidden.contains(kind)
                    Button {
                        if enabled { options.hidden.insert(kind) } else { options.hidden.remove(kind) }
                    } label: {
                        HStack(spacing: 4) {
                            Circle().fill(color(kind)).frame(width: 8, height: 8)
                            Text(kind.rawValue.capitalized).strikethrough(!enabled)
                        }.frame(height: 44).contentShape(Rectangle()).opacity(enabled ? 1 : 0.55)
                    }.buttonStyle(.plain).accessibilityAddTraits(enabled ? .isSelected : [])
                        .accessibilityIdentifier("graphKind." + kind.rawValue)
                }
            }
        }
    }

    private func color(_ kind: ZettelGraphKind) -> Color {
        switch kind {
        case .permanent: .cyan
        case .literature: .orange
        case .study: .mint
        case .fleeting: .purple
        }
    }

    private var connected: some View {
        Button { options.connected.toggle() } label: {
            Label("Connected only", systemImage: options.connected ? "checkmark.circle.fill" : "circle")
                .frame(height: 44).contentShape(Rectangle())
        }.buttonStyle(.plain).accessibilityAddTraits(options.connected ? .isSelected : [])
    }

    private var controls: some View {
        HStack(spacing: 4) {
            HStack(spacing: 0) {
                ForEach(["2d", "3d"], id: \.self) { value in
                    Button { options.mode = value } label: {
                        Text(value.uppercased()).fontWeight(.semibold)
                            .frame(width: 48, height: 30)
                            .background(options.mode == value ? Color.indigo : .clear, in: Capsule())
                            .frame(height: 44).contentShape(Rectangle())
                    }.buttonStyle(.plain).accessibilityAddTraits(options.mode == value ? .isSelected : [])
                }
            }.background { Capsule().fill(.black.opacity(0.35)).frame(height: 32) }
            ZettelTool("Fit Graph", "arrow.up.left.and.arrow.down.right") { options.fit += 1 }
        }.disabled(!ready || counts.nodes == 0)
    }
}

#if os(macOS)
private typealias GraphRepresentable = NSViewRepresentable
#else
private typealias GraphRepresentable = UIViewRepresentable
#endif

private struct GraphWebView: GraphRepresentable {
    let url: URL
    let payload: GraphPayload
    let options: GraphOptions
    let open: (UUID) -> Void
    let focusNode: (UUID) -> Void
    let loaded: ((Int, Int, Int)?) -> Void

    func makeCoordinator() -> Coordinator { Coordinator(self) }

    private func makeWebView(_ context: Context) -> WKWebView {
        let configuration = WKWebViewConfiguration()
        configuration.websiteDataStore = .nonPersistent()
        configuration.userContentController.add(context.coordinator, name: "zettelGraph")
        let view = WKWebView(frame: .zero, configuration: configuration)
        view.navigationDelegate = context.coordinator
        #if os(iOS)
        view.scrollView.isScrollEnabled = false
        view.scrollView.contentInsetAdjustmentBehavior = .never
        view.isOpaque = false
        #endif
        view.underPageBackgroundColor = .init(red: 16/255, green: 16/255, blue: 32/255, alpha: 1)
        view.loadFileURL(url, allowingReadAccessTo: url.deletingLastPathComponent())
        return view
    }

    private static func dismantle(_ view: WKWebView) {
        view.navigationDelegate = nil
        view.configuration.userContentController.removeScriptMessageHandler(forName: "zettelGraph")
        view.stopLoading()
        view.evaluateJavaScript("window.disposeZettelGraph?.()")
    }

    #if os(macOS)
    func makeNSView(context: Context) -> WKWebView { makeWebView(context) }
    func updateNSView(_ view: WKWebView, context: Context) { context.coordinator.update(self, view) }
    static func dismantleNSView(_ view: WKWebView, coordinator: Coordinator) { dismantle(view) }
    #else
    func makeUIView(context: Context) -> WKWebView { makeWebView(context) }
    func updateUIView(_ view: WKWebView, context: Context) { context.coordinator.update(self, view) }
    static func dismantleUIView(_ view: WKWebView, coordinator: Coordinator) { dismantle(view) }
    #endif

    @MainActor final class Coordinator: NSObject, WKScriptMessageHandler, WKNavigationDelegate {
        private var parent: GraphWebView
        private var finished = false
        private var displayed: UUID?
        init(_ parent: GraphWebView) { self.parent = parent }

        func update(_ next: GraphWebView, _ view: WKWebView) {
            let prior = parent
            parent = next
            guard finished else { return }
            let reload = displayed != next.payload.id
            let options = next.options
            guard reload || prior.options != options else { return }
            displayed = next.payload.id
            let arguments: [String: Any] = [
                "json": reload ? next.payload.json : "", "mode": options.mode,
                "hidden": options.hidden.map(\.rawValue), "connected": options.connected, "query": options.query,
                "focus": prior.options.focus != options.focus, "fit": prior.options.fit != options.fit
            ]
            view.callAsyncJavaScript("""
                return window.updateZettelGraph(json, mode, hidden, connected, query, focus, fit)
                """, arguments: arguments, in: nil, in: .page) { [weak self] result in
                guard let self, parent.options == options, displayed == next.payload.id else { return }
                if case .success(let value) = result, let counts = value as? [Int], counts.count == 3 {
                    parent.loaded((counts[0], counts[1], counts[2]))
                } else { parent.loaded(nil) }
            }
        }

        func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
            finished = true
            displayed = nil
            update(parent, webView)
        }

        func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) {
            parent.loaded(nil)
        }

        func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) {
            parent.loaded(nil)
        }

        func webViewWebContentProcessDidTerminate(_ webView: WKWebView) {
            finished = false
            webView.reload()
        }

        func userContentController(_ controller: WKUserContentController, didReceive message: WKScriptMessage) {
            guard message.frameInfo.isMainFrame, let body = message.body as? [String: String],
                  let raw = body["id"], let id = UUID(uuidString: raw) else { return }
            if body["type"] == "openNode" { parent.open(id) }
            if body["type"] == "focusNode" { parent.focusNode(id) }
        }
    }
}
