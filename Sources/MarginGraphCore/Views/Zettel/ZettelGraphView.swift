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
    let nodes: Int
    let links: Int

    init(_ data: ZettelGraphData) throws {
        json = String(decoding: try JSONEncoder().encode(data), as: UTF8.self)
        nodes = data.nodes.count
        links = data.links.count
    }
}

struct ZettelGraphView: View {
    let database: Database
    let revision: Int
    let close: () -> Void
    let open: (UUID) -> Void
    @State private var payload: GraphPayload?
    @State private var mode = "2d"
    @State private var fit = 0
    @State private var ready = false
    @State private var failed = false

    var body: some View {
        ZStack(alignment: .top) {
            Color(red: 16/255, green: 16/255, blue: 32/255)
            if let payload, let url = ZettelGraphResources.index {
                GraphWebView(url: url, payload: payload, mode: mode, fit: fit, open: open) { success in
                    ready = success
                    failed = !success
                }
            }
            if failed || ZettelGraphResources.index == nil {
                Text("Couldn’t load the graph.").frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if !ready {
                ProgressView("Loading graph…").frame(maxWidth: .infinity, maxHeight: .infinity)
            }
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 12) { closeButton; counts; legend; controls }.fixedSize()
                VStack(spacing: 0) {
                    HStack { closeButton; Spacer(); controls }
                    HStack(spacing: 12) { counts; legend }.padding(.bottom, 10)
                }
            }
            .font(.system(size: 12, weight: .medium))
            .padding(.horizontal, 6)
            .background(Color(red: 0.14, green: 0.14, blue: 0.24).opacity(0.95), in: RoundedRectangle(cornerRadius: 15))
            .overlay(RoundedRectangle(cornerRadius: 15).stroke(.white.opacity(0.13)))
            .padding(10)
        }
        .foregroundStyle(.white)
        .environment(\.colorScheme, .dark)
        .tint(.white)
        .clipped().tooltipContainer()
        .task(id: revision) {
            do {
                payload = try await database.zettelRead { reader in
                    try GraphPayload(reader.zettelGraphDataInSnapshot())
                }
            } catch {
                if !Task.isCancelled { failed = true }
            }
        }
    }

    private var closeButton: some View {
        ZettelTool("Close Graph", "xmark", action: close).keyboardShortcut(.cancelAction)
    }

    private var counts: some View {
        let nodes = payload?.nodes ?? 0, links = payload?.links ?? 0
        return Text(verbatim: "\(nodes) \(nodes == 1 ? "note" : "notes") · \(links) \(links == 1 ? "link" : "links")")
            .monospacedDigit().lineLimit(1).minimumScaleFactor(0.7)
    }

    private var legend: some View {
        HStack(spacing: 5) {
            Circle().fill(Color(red: 0.39, green: 0.86, blue: 0.98)).frame(width: 8, height: 8)
            Text("Permanent")
            Circle().fill(Color(red: 1, green: 0.70, blue: 0.42)).frame(width: 8, height: 8)
            Text("Literature")
        }.foregroundStyle(.white.opacity(0.8)).lineLimit(1).minimumScaleFactor(0.7)
    }

    private var controls: some View {
        HStack(spacing: 4) {
            HStack(spacing: 0) {
                ForEach(["2d", "3d"], id: \.self) { value in
                    Button { mode = value } label: {
                        Text(value.uppercased()).fontWeight(.semibold)
                            .frame(width: 48, height: 30)
                            .background(mode == value ? Color.indigo : .clear, in: Capsule())
                            .frame(height: 44).contentShape(Rectangle())
                    }.buttonStyle(.plain).appTooltip(value.uppercased()).accessibilityAddTraits(mode == value ? .isSelected : [])
                }
            }.background { Capsule().fill(.black.opacity(0.35)).frame(height: 32) }
            ZettelTool("Fit Graph", "arrow.up.left.and.arrow.down.right") { fit += 1 }
        }.disabled(!ready || payload?.nodes == 0)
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
    let mode: String
    let fit: Int
    let open: (UUID) -> Void
    let loaded: (Bool) -> Void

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
            let script: String
            var arguments: [String: Any] = [:]
            if displayed != next.payload.id {
                displayed = next.payload.id
                script = "window.renderZettelGraph(json, mode)"
                arguments = ["json": next.payload.json, "mode": next.mode]
            } else if prior.mode != next.mode {
                script = "window.setZettelMode(mode)"
                arguments = ["mode": next.mode]
            } else if prior.fit != next.fit {
                script = "window.fitZettelGraph()"
            } else { return }
            view.callAsyncJavaScript(script, arguments: arguments, in: nil, in: .page) { [weak self] result in
                switch result {
                case .success: self?.parent.loaded(true)
                case .failure: self?.parent.loaded(false)
                }
            }
        }

        func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
            finished = true
            displayed = nil
            update(parent, webView)
        }

        func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) {
            parent.loaded(false)
        }

        func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) {
            parent.loaded(false)
        }

        func webViewWebContentProcessDidTerminate(_ webView: WKWebView) {
            finished = false
            webView.reload()
        }

        func userContentController(_ controller: WKUserContentController, didReceive message: WKScriptMessage) {
            guard message.frameInfo.isMainFrame, let body = message.body as? [String: String],
                  body["type"] == "openNode", let raw = body["id"], let id = UUID(uuidString: raw) else { return }
            parent.open(id)
        }
    }
}
