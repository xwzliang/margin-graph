import Foundation
import ImageIO
import UniformTypeIdentifiers

struct PortableExportError: LocalizedError {
    let errorDescription: String?
    init(_ message: String) { errorDescription = message }
}

struct NotesArchive: Sendable {
    enum Format: String, CaseIterable { case markdown = "Markdown", site = "Offline HTML" }
    enum Scope: Hashable, Sendable { case all, tag(String), project(UUID) }
    let title: String
    let notes: [ZettelNote]

    static func read(_ database: Database, scope: Scope) async throws -> Self {
        try await database.zettelRead { db in
            switch scope {
            case .all: return Self(title: "All notes", notes: try db.allZettelNotes())
            case .tag(let tag):
                let key = VaultTag.clean(tag).lowercased()
                let rows = try db.allZettelNotes().filter { $0.tags.contains { VaultTag.clean($0).lowercased() == key } }
                return Self(title: "#" + key, notes: rows)
            case .project(let id):
                guard let project = try db.getZettelProject(id: id) else { throw PortableExportError("Project not found.") }
                return Self(title: project.name, notes: try db.outlineNotes(project))
            }
        }
    }

    static func stem(_ title: String, fallback: String) -> String {
        let invalid = CharacterSet.controlCharacters.union(CharacterSet(charactersIn: "/:\\[]#|?^*<>\""))
        let text = title.components(separatedBy: invalid).joined(separator: " ")
            .split(whereSeparator: \.isWhitespace).joined(separator: " ")
        var clean = ""
        for character in text {
            if clean.utf8.count + character.utf8.count > 175 { break }
            clean.append(character)
        }
        clean = clean.trimmingCharacters(in: CharacterSet(charactersIn: ". "))
        return clean.isEmpty ? fallback : clean
    }

    private var filenames: [UUID: String] {
        var names = [UUID: String](), used = Set<String>()
        for note in notes.sorted(by: { $0.id.uuidString < $1.id.uuidString }) {
            let base = Self.stem(note.title, fallback: "Capture \(note.id.uuidString.prefix(8))")
            var file = base
            if !used.insert(file.lowercased()).inserted {
                file += " \(note.id)"
                while !used.insert(file.lowercased()).inserted { file += "-" }
            }
            names[note.id] = file
        }
        return names
    }

    func write(to folder: URL, format: Format, media: MediaStorage, entries: [BibTeXEntry] = [],
               progress: @Sendable (Int, Int) -> Void = { _, _ in }) async throws {
        guard !notes.isEmpty else { throw PortableExportError("No saved notes in this collection.") }
        let fm = FileManager.default
        let draft = folder.deletingLastPathComponent().appendingPathComponent(UUID().uuidString)
        try fm.createDirectory(at: draft, withIntermediateDirectories: false)
        defer { try? fm.removeItem(at: draft) }
        try fm.createDirectory(at: draft.appendingPathComponent("media"), withIntermediateDirectories: false)
        let writer = ArchiveWriter(folder: draft, media: media, format: format, names: filenames,
                                   entries: Dictionary(entries.map { ($0.key, $0) }, uniquingKeysWith: { first, _ in first }))
        for (i, note) in notes.enumerated() {
            try Task.checkCancellation()
            try await writer.write(note)
            progress(i + 1, notes.count)
        }
        if format == .site { try writer.finishSite(notes, title: title) }
        try Task.checkCancellation()
        try fm.moveItem(at: draft, to: folder)
    }
}

// One writer belongs to one background export. Backlinks come from the
// actual rendered links, excluding code, formulas and out-of-scope targets.
private final class ArchiveWriter {
    let folder: URL
    let media: MediaStorage
    let format: NotesArchive.Format
    let names: [UUID: String]
    let entries: [String: BibTeXEntry]
    var backlinks = [UUID: Set<UUID>]()
    var attachments = [String: (String, Bool)]()
    var citations = [String]()
    let iso = ISO8601DateFormatter()

    init(folder: URL, media: MediaStorage, format: NotesArchive.Format, names: [UUID: String], entries: [String: BibTeXEntry]) {
        self.folder = folder
        self.media = media
        self.format = format
        self.names = names
        self.entries = entries
    }

    private func escape(_ text: String) -> String {
        text.replacingOccurrences(of: "&", with: "&amp;").replacingOccurrences(of: "<", with: "&lt;")
            .replacingOccurrences(of: ">", with: "&gt;").replacingOccurrences(of: "\"", with: "&quot;")
            .replacingOccurrences(of: "'", with: "&#39;")
    }

    private func png(_ image: CGImage) throws -> Data {
        let data = NSMutableData()
        guard let encoder = CGImageDestinationCreateWithData(data, UTType.png.identifier as CFString, 1, nil) else {
            throw CocoaError(.fileWriteUnknown)
        }
        CGImageDestinationAddImage(encoder, image, nil)
        guard CGImageDestinationFinalize(encoder) else { throw CocoaError(.fileWriteUnknown) }
        return data as Data
    }

    private func attachment(_ name: String) throws -> (String, Bool) {
        if let saved = attachments[name] { return saved }
        try CloudLibrary.checkName(name)
        #if os(iOS)
        let file = media.library.imageURL(name)
        #else
        let file: URL? = media.imageURL(hash: name)
        #endif
        var bytes: Data
        if let file, FileManager.default.fileExists(atPath: file.path) {
            let values = try file.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey])
            guard values.isRegularFile == true, values.isSymbolicLink != true else {
                throw PortableExportError("Unsafe attachment \(name).")
            }
            bytes = try Data(contentsOf: file, options: .mappedIfSafe)
        } else if let data = media.loadImage(hash: name) { bytes = data }
        else { throw PortableExportError("Missing attachment \(name). Restore it before exporting.") }
        var ext = "bin", image = false
        if let src = CGImageSourceCreateWithData(bytes as CFData, nil), let kind = CGImageSourceGetType(src) {
            switch kind as String {
            case UTType.jpeg.identifier: ext = "jpg"
            case UTType.png.identifier: ext = "png"
            case UTType.gif.identifier: ext = "gif"
            default:
                guard let pixels = CGImageSourceCreateImageAtIndex(src, 0, nil) else { throw CocoaError(.fileReadCorruptFile) }
                bytes = try png(pixels)
                ext = "png"
            }
            image = true
        } else if bytes.starts(with: Data("%PDF-".utf8)) { ext = "pdf" }
        // Never publish an executable or HTML attachment under a user-controlled suffix.
        let path = "media/attachment-\(attachments.count + 1).\(ext)"
        try bytes.write(to: folder.appendingPathComponent(path), options: .withoutOverwriting)
        attachments[name] = (path, image)
        return (path, image)
    }

    private func equation(_ raw: String) async throws -> String {
        guard let bitmap = await FormulaCache.shared.render(raw, size: 18) else { return "<code>\(escape(raw))</code>" }
        let data = try png(bitmap.pixels).base64EncodedString()
        let width = Int(CGFloat(bitmap.pixels.width) / bitmap.scale)
        return #"<img class="math" alt="\#(escape(raw))" width="\#(width)" src="data:image/png;base64,\#(data)">"#
    }

    private func footnote(_ key: String) -> String {
        if !citations.contains(key) { citations.append(key) }
        let n = (citations.firstIndex(of: key) ?? 0) + 1
        return ##"<sup><a href="#ref-\##(n)">[\##(n)]</a></sup>"##
    }

    private static let tokens = try! NSRegularExpression(pattern:
        #"([`]+)([^`]*)\1|\[\[(?:file:)?(?:\./)?media/([^\]\n]+)\](?:\[([^\]\n]*)\])?\]|!?\[([^\]\n]*)\]\((?:\./)?media/([^\)\n]+)\)|\[(?:cite:)?@([^\s;\]]+)\]"#)

    private func inline(_ text: String, source: UUID) async throws -> String {
        let html = format == .site, raw = text as NSString
        var tokens = [(NSRange, () async throws -> String)]()
        func plain(_ string: String) -> String { html ? escape(string) : string }
        for match in Self.tokens.matches(in: text, range: NSRange(location: 0, length: raw.length)) {
            tokens.append((match.range, { [self] in
                func part(_ n: Int) -> String? {
                    let range = match.range(at: n)
                    return range.location == NSNotFound ? nil : raw.substring(with: range)
                }
                if let code = part(2) { return html ? "<code>\(escape(code))</code>" : raw.substring(with: match.range) }
                if let key = part(7) { return html ? footnote(key) : raw.substring(with: match.range) }
                let name = part(3) ?? part(6) ?? ""
                let (path, image) = try attachment(name.removingPercentEncoding ?? name)
                let label = part(4) ?? part(5) ?? name
                if html {
                    return image ? #"<img loading="lazy" src="\#(path)" alt="\#(escape(label))">"#
                        : #"<a href="\#(path)" download>\#(escape(label))</a>"#
                }
                return (image ? "!" : "") + "[\(label)](\(path))"
            }))
        }
        for range in TechnicalMarkup.equations(text) {
            tokens.append((NSRange(range, in: text), { [self] in
                let raw = String(text[range])
                return html ? try await equation(raw) : raw
            }))
        }
        for link in ZettelLinkSyntax.references(in: text) {
            tokens.append((link.range, { [self] in
                if let id = link.targetId, link.targetKind == .zettel {
                    guard let name = names[id] else { return plain(link.label.isEmpty ? "Linked note" : link.label) }
                    if id != source { backlinks[id, default: []].insert(source) }
                    let caption = link.label.isEmpty ? name : link.label
                    if html { return #"<a href="\#(id).html">\#(escape(caption))</a>"# }
                    let alias = caption == name ? "" : "|" + caption.replacingOccurrences(of: "]", with: "&#93;")
                    return "[[\(name)\(alias)]]"
                }
                let url = link.url.absoluteString, caption = link.label.isEmpty ? url : link.label
                if !html { return "[\(caption)](\(url))" }
                return link.targetKind == .card ? escape(caption) : #"<a href="\#(escape(url))">\#(escape(caption))</a>"#
            }))
        }
        var output = "", pos = 0
        for (range, render) in tokens.sorted(by: { $0.0.location < $1.0.location }) where range.location >= pos {
            try Task.checkCancellation()
            output += plain(raw.substring(with: NSRange(location: pos, length: range.location - pos)))
            output += try await render()
            pos = NSMaxRange(range)
        }
        return output + plain(raw.substring(from: pos))
    }

    private func body(_ input: String, id: UUID) async throws -> String {
        let html = format == .site
        var lines = [String]()
        for block in try TechnicalMarkup.blocks(input) {
            switch block {
            case .display(let raw):
                lines.append(html ? try await "<div class=\"display\">\(equation(raw))</div>" : raw)
            case .code(let language, let code):
                if html {
                    lines.append("<pre><code class=\"language-\(escape(language))\">\(escape(code))</code></pre>")
                } else {
                    var fence = "```"
                    while code.contains(fence) { fence += "`" }
                    lines.append("\(fence)\(language)\n\(code)\n\(fence)")
                }
            case .line(let line):
                let value = try await inline(line, source: id)
                lines.append(html ? "<div class=\"line\">\(value)</div>" : value)
            }
        }
        return lines.joined(separator: "\n")
    }

    func write(_ note: ZettelNote) async throws {
        let name = names[note.id] ?? note.id.uuidString
        let title = note.title.isEmpty ? name : note.title
        citations.removeAll(keepingCapacity: true)
        let excerpt = note.excerpt.isEmpty ? "" : try await body(note.excerpt, id: note.id)
        let content = try await body(note.body, id: note.id)
        if format == .markdown {
            func yaml<T: Encodable>(_ value: T) throws -> String {
                String(decoding: try JSONEncoder().encode(value), as: UTF8.self)
            }
            var output = try """
            ---
            id: \(yaml(note.id.uuidString))
            kind: \(note.kind.rawValue)
            tags: \(yaml(note.tags))
            citation: \(yaml(note.citationKey))
            location: \(yaml(note.pageOrLocation))
            created: \(yaml(iso.string(from: note.createdAt)))
            updated: \(yaml(iso.string(from: note.updatedAt)))
            ---

            # \(title)

            """
            if !excerpt.isEmpty { output += excerpt.components(separatedBy: "\n").map { "> " + $0 }.joined(separator: "\n") + "\n\n" }
            try (output + content + "\n").write(to: folder.appendingPathComponent(name + ".md"), atomically: true, encoding: .utf8)
        } else {
            var page = header(title) + #"<nav><a href="index.html">← Collection</a></nav>"#
            page += "<h1>\(escape(title))</h1><small>\(note.kind.rawValue) · \(escape(note.tags.joined(separator: " · ")))</small>"
            if !excerpt.isEmpty { page += "<blockquote>\(excerpt)</blockquote>" }
            page += content
            if let key = note.citationKey, !key.isEmpty {
                page += "<p>Source \(footnote(key)) \(escape(note.pageOrLocation ?? ""))</p>"
            }
            if !citations.isEmpty {
                page += "<h2>Bibliography</h2><ol>"
                for (index, key) in citations.enumerated() {
                    let citation = entries[key].map { CitationFormat.apa.text(for: $0) } ?? "@\(key)"
                    page += "<li id=\"ref-\(index+1)\">\(escape(citation))</li>"
                }
                page += "</ol>"
            }
            try page.write(to: folder.appendingPathComponent("\(note.id).html"), atomically: true, encoding: .utf8)
        }
    }

    private func header(_ title: String) -> String {
        """
        <!doctype html><html><head><meta charset="utf-8"><meta name="viewport" content="width=device-width, initial-scale=1">
        <meta http-equiv="Content-Security-Policy" content="default-src 'none'; img-src 'self' data: file:; style-src 'unsafe-inline'">
        <title>\(escape(title))</title><style>
        body{margin:0 auto;max-width:40em;padding:6vh 6vw 12vh;font:1.2rem/1.65 Georgia,serif;background:#faf7ee;color:#302921}
        nav,small,h2{display:block;font:600 .85em/1.6 system-ui;color:#8d512d;letter-spacing:.04em;margin:1.8em 0 1em}
        h1{font-size:2em;line-height:1.15;margin:.8em 0}h2{border-top:1px solid #dfd3bc;padding-top:1em}
        blockquote{margin:1.5em 0;padding-left:1em;border-left:3px solid #c69554;color:#665039}
        a{color:#14645c;text-underline-offset:4px}a:hover{color:#ab4d19}img{max-width:100%;height:auto}
        .line{white-space:pre-wrap;min-height:1em}main{overflow-wrap:anywhere}.math{vertical-align:middle}
        .display{margin:1em auto;text-align:center}pre,code{background:#eee8d9;border-radius:5px}pre{padding:1em;overflow:auto}
        </style></head><body><main>
        """
    }

    func finishSite(_ notes: [ZettelNote], title: String) throws {
        func row(_ item: ZettelNote) -> String {
            let title = item.title.isEmpty ? names[item.id] ?? "Capture" : item.title
            return #"<li><a href="\#(item.id).html">\#(escape(title))</a></li>"#
        }
        let end = "</main></body></html>"
        let index = header(title) + "<h1>\(escape(title))</h1><ol>" + notes.map(row).joined() + "</ol>" + end
        try index.write(to: folder.appendingPathComponent("index.html"), atomically: true, encoding: .utf8)
        let byID = Dictionary(uniqueKeysWithValues: notes.map { ($0.id, $0) })
        for note in notes {
            try Task.checkCancellation()
            var footer = ""
            if let ids = backlinks[note.id] {
                footer = "<h2>Backlinks</h2><ul>" + ids.sorted(by: { $0.uuidString < $1.uuidString })
                    .compactMap { byID[$0] }.map(row).joined() + "</ul>"
            }
            let file = try FileHandle(forWritingTo: folder.appendingPathComponent("\(note.id).html"))
            defer { try? file.close() }
            try file.seekToEnd()
            try file.write(contentsOf: Data((footer + end).utf8))
        }
    }
}
