import SwiftUI

struct ZettelProse: Sendable {
    enum Style: Equatable { case paragraph, heading(Int), quote, list(String), image(String), display, code(String) }
    struct Block: Sendable {
        let style: Style
        let text: AttributedString
        var runs: [TechnicalRun] = []
    }

    static func render(_ input: [Block], size: CGFloat) async throws -> [Block] {
        var blocks = input
        for i in blocks.indices {
            for j in blocks[i].runs.indices {
                guard case .formula(let raw, _) = blocks[i].runs[j] else { continue }
                try Task.checkCancellation()
                let bitmap = await FormulaCache.shared.render(raw, size: blocks[i].style == .display ? size * 1.22 : size)
                blocks[i].runs[j] = .formula(raw, bitmap)
            }
        }
        return blocks
    }

    static func parse(_ text: String, titles: [UUID: String] = [:], plain: Bool = false) throws -> [Block] {
        var blocks = [Block]()
        var quoting = false
        let org = text.contains("[[id:") || text.contains("#+") || text.contains(/(?:^|\n)\*+\s/)
        for segment in try TechnicalMarkup.blocks(text) {
            try Task.checkCancellation()
            let line: String
            switch segment {
            case .code(let language, let source):
                blocks.append(Block(style: .code(language), text: CodeTint.highlight(source, language: language)))
                continue
            case .display(let raw):
                blocks.append(Block(style: .display, text: AttributedString(raw), runs: [.formula(raw)]))
                continue
            case .line(let value): line = value
            }
            if plain {
                let runs = TechnicalRun.parse(line) { NoteTextLinks.attributed($0) }
                blocks.append(Block(style: .paragraph, text: AttributedString(line), runs: runs))
                continue
            }
            var content = line.trimmingCharacters(in: .whitespaces)
            var style: Style = quoting ? .quote : .paragraph
            if content.lowercased() == "#+begin_quote" { quoting = true; continue }
            if content.lowercased() == "#+end_quote" { quoting = false; continue }
            if let heading = content.prefixMatch(of: /^(#{1,6}|\*{1,6})\s+/) {
                style = .heading(heading.1.count)
                content.removeFirst(heading.0.count)
            } else if let bullet = content.prefixMatch(of: /^([-+]|\d+[.)])\s+/) {
                style = .list(bullet.1.count == 1 ? "•" : String(bullet.1))
                content.removeFirst(bullet.0.count)
            } else if content.hasPrefix(">") {
                style = .quote
                content = String(content.dropFirst()).trimmingCharacters(in: .whitespaces)
            }
            func append(_ part: Substring) {
                guard !part.isEmpty else { return }
                let runs = TechnicalRun.parse(String(part)) { inline($0, titles: titles, org: org) }
                let text: AttributedString
                if runs.count == 1, case .text(let styled) = runs[0] { text = styled }
                else { text = AttributedString(part) }
                blocks.append(Block(style: style, text: text, runs: runs))
                style = quoting ? .quote : .paragraph
            }
            var cursor = content.startIndex
            for image in content.matches(of: /(?:\[\[(?:file:)?media\/([^\]\/\\]+)\]\]|!\[[^\]]*\]\(media\/([^)\/\\]+)\))/) {
                guard let value = image.1 ?? image.2, (try? CloudLibrary.checkName(String(value))) != nil else { continue }
                append(content[cursor..<image.range.lowerBound])
                blocks.append(Block(style: .image(String(value)), text: AttributedString()))
                cursor = image.range.upperBound
            }
            append(content[cursor...])
        }
        return blocks
    }

    private static func inline(_ line: String, titles: [UUID: String], org: Bool) -> AttributedString {
        let source = line as NSString
        var output = AttributedString()
        var cursor = 0
        func append(until end: Int) {
            let raw = source.substring(with: NSRange(location: cursor, length: end - cursor))
            var markup = raw.replacingOccurrences(of: #"(?<!\S)[~=]([^~=]+)[~=](?!\w)"#, with: "`$1`", options: .regularExpression)
                .replacingOccurrences(of: #"(?<!\S)/([^/]+)/(?=[\s.,!?]|$)"#, with: "_$1_", options: .regularExpression)
            if org {
                markup = markup.replacingOccurrences(of: #"(?<!\S)\*([^*]+)\*(?!\w)"#, with: "**$1**", options: .regularExpression)
            }
            output += (try? AttributedString(markdown: markup,
                options: .init(interpretedSyntax: .inlineOnlyPreservingWhitespace))) ?? AttributedString(raw)
        }
        for reference in ZettelLinkSyntax.references(in: line) {
            append(until: reference.range.location)
            let fallback = reference.targetId.map { titles[$0] ?? "Linked note" } ?? reference.url.absoluteString
            var label = AttributedString(reference.label.isEmpty ? fallback : reference.label)
            label.link = reference.url
            output += label
            cursor = NSMaxRange(reference.range)
        }
        append(until: source.length)
        return output
    }
}

struct ZettelPreview: View {
    let store: ZettelWorkspaceStore
    let text: String
    var navigate: ((UUID) -> Void)? = nil
    @State private var blocks = [ZettelProse.Block]()
    @State private var image: Picture?
    private struct Picture: Identifiable { let id: String }
    @ScaledMetric private var size: CGFloat = 16
    private struct Request: Equatable { let text: String; let revision: Int; let size: CGFloat }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            ForEach(blocks.indices, id: \.self) { index in
                let block = blocks[index]
                let prose = TechnicalLine(runs: block.runs).lineSpacing(5).fixedSize(horizontal: false, vertical: true)
                switch block.style {
                case .display: TechnicalDisplay(runs: block.runs)
                case .code(let language): TechnicalCode(language: language, text: block.text)
                case .paragraph: prose
                case .heading(let depth):
                    prose.font(depth == 1 ? .title2.bold() : .headline).accessibilityAddTraits(.isHeader)
                case .quote:
                    prose.font(.system(.body, design: .serif)).padding(.leading, 14)
                        .overlay(alignment: .leading) { Capsule().fill(.brown).frame(width: 3) }
                case .list(let marker):
                    HStack(alignment: .firstTextBaseline) { Text(marker).foregroundStyle(.secondary); prose }
                case .image(let name):
                    Button { image = Picture(id: name) } label: {
                        ZettelThumbnail(media: store.media, name: name, pixels: 1200)
                            .frame(maxWidth: .infinity, minHeight: 44, maxHeight: 300)
                    }.buttonStyle(.plain).appTooltip("Preview Image").accessibilityLabel("Preview Image")
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(10)
        .environment(\.openURL, OpenURLAction { url in
            if url.scheme == "margin-graph", let id = UUID(uuidString: url.lastPathComponent) {
                if let navigate { navigate(id) } else { store.follow(id) }
                return .handled
            }
            return ["https", "http"].contains(url.scheme?.lowercased()) ? .systemAction : .discarded
        })
        .sheet(item: $image) { picture in
            VStack {
                Button("Done") { image = nil }.keyboardShortcut(.cancelAction).frame(minHeight: 44)
                ZettelThumbnail(media: store.media, name: picture.id, pixels: 2600)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            }.padding().background(MarginNoteTheme.Notes.paper)
            #if os(macOS)
            .frame(width: 660, height: 520)
            #endif
        }
        .task(id: Request(text: text, revision: store.graphRevision, size: size)) {
            do {
                let parsed = try await store.database.zettelRead { [text] db in
                    let ids = Set(ZettelLinkSyntax.references(in: text).compactMap(\.targetId))
                    let titles = try db.linkLabels(ids) { title, body in title.isEmpty ? String(body.prefix(120)) : title }
                    return try ZettelProse.parse(text, titles: titles.mapValues(\.0))
                }
                let rendered = try await ZettelProse.render(parsed, size: size)
                try Task.checkCancellation()
                blocks = rendered
            } catch { if !Task.isCancelled { store.error = error.localizedDescription } }
        }
    }
}
