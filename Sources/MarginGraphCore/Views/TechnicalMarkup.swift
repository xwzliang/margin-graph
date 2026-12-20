import SwiftUI
import SwiftMath

/// Delimiters are interpreted only for display. None of the runs are persisted.
enum TechnicalMarkup {
    enum Block: Equatable {
        case line(String)
        case code(language: String, source: String)
        case display(String)
    }

    static func mayContainMarkup(_ source: String) -> Bool {
        if source.contains("\\(") || source.contains("\\[") || source.contains("```") || source.contains("~~~") {
            return true
        }
        guard let first = source.utf8.firstIndex(of: UInt8(ascii: "$")) else { return false }
        return source.utf8[first...].dropFirst().contains(UInt8(ascii: "$"))
    }

    static func blocks(_ source: String) throws -> [Block] {
        let lines = source.split(omittingEmptySubsequences: false, whereSeparator: \.isNewline)
        var result = [Block]()
        var i = 0
        while i < lines.count {
            try Task.checkCancellation()
            let line = String(lines[i])
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            i += 1
            if let mark = trimmed.first, mark == "`" || mark == "~" {
                let fence = trimmed.prefix { $0 == mark }
                if fence.count >= 3 {
                    let info = trimmed.dropFirst(fence.count).split(whereSeparator: \.isWhitespace).first
                    let language = info.map { $0.lowercased().trimmingCharacters(in: CharacterSet(charactersIn: "{.}")) } ?? ""
                    let start = i
                    while i < lines.count {
                        let end = lines[i].trimmingCharacters(in: .whitespaces)
                        if end.hasPrefix(fence), end.allSatisfy({ $0 == mark }) { break }
                        i += 1
                    }
                    result.append(.code(language: language, source: lines[start..<i].joined(separator: "\n")))
                    i += 1
                    continue
                }
            }
            if trimmed.hasPrefix("$$") || trimmed.hasPrefix("\\[") {
                let close = trimmed.hasPrefix("$$") ? "$$" : "\\]"
                if trimmed.count > 3 && trimmed.hasSuffix(close) {
                    result.append(.display(trimmed))
                    continue
                }
                if !trimmed.dropFirst(2).contains(close),
                   let end = lines[i...].firstIndex(where: { $0.trimmingCharacters(in: .whitespaces).hasSuffix(close) }) {
                    result.append(.display(lines[(i-1)...end].joined(separator: "\n").trimmingCharacters(in: .whitespaces)))
                    i = end + 1
                    continue
                }
            }
            result.append(.line(line))
        }
        return result
    }

    // Match code before equations. Prices cannot close on whitespace or open
    // at the next price. Escaped backslashes are consumed in pairs.
    private static let inlinePattern = try! NSRegularExpression(pattern:
        #"(`+)[^`]*\1|(?<!\S)([~=])[^\n]+?\2(?!\w)|\\\\|\\\$|(\\\(.+?\\\)|\\\[.+?\\\]|\$\$.+?\$\$|\$(?![\s$]|\d[\d,.]*(?:\s|$))(?:\\.|[^`$\\])+(?<!\s)\$(?!\d))"#)

    static func equations(_ line: String) -> [Range<String.Index>] {
        guard line.contains("$") || line.contains("\\") else { return [] }
        return inlinePattern.matches(in: line, range: NSRange(line.startIndex..., in: line)).compactMap {
            Range($0.range(at: 3), in: line)
        }
    }
}

enum CodeTint {
    private static let common = "if else for while do switch case default break continue return true false null try catch throw class import in"
    private static let words: [String: Set<String>] = [
        "swift": common + " let var func struct enum extension protocol typealias guard nil as is async await throws actor public private static self some where defer",
        "python": "def class if elif else for in while True False None not and or lambda return import from as yield break continue async await with try except finally raise pass print",
        "cpp": common + " include define void int char float double long auto const unsigned short struct template namespace using public private virtual new delete typename constexpr nullptr std bool",
        "c": common + " include define void int char float double long const unsigned short struct typedef enum static sizeof NULL",
        "elisp": "defun defmacro defvar defcustom lambda interactive let let* if when unless cond while dolist save-excursion progn require provide setq t nil message car cdr cons",
        "bash": "if then else elif fi do for in while until done case esac function local export set echo printf return exit true false cd source",
        "sql": "select distinct from where and or as in not order by group having asc desc limit offset join left right inner outer on insert into values delete update set create table null primary key count sum case when then end",
        "json": "true false null"
    ].mapValues { Set($0.split(separator: " ").map(String.init)) }

    static func highlight(_ source: String, language: String) -> AttributedString {
        let name = ["py":"python", "c++":"cpp", "emacs-lisp":"elisp", "sh":"bash", "shell":"bash"][language] ?? language
        guard let keywords = words[name], source.utf8.count < 128_000 else { return AttributedString(source) }
        let comments: String
        switch name {
        case "python", "bash": comments = "#.*"
        case "elisp": comments = ";.*"
        case "sql": comments = "--.*|/\\*[\\s\\S]*?\\*/"
        case "json": comments = "(?!)"
        default: comments = "//.*|/\\*[\\s\\S]*?\\*/"
        }
        let pattern = "(" + comments + #")|("(?:\\.|[^"\\\n])*"|'(?:\\.|[^'\\\n])*')|(\b\d+(?:\.\d+)?\b)|([A-Za-z_]\w*)"#
        guard let regex = try? NSRegularExpression(pattern: pattern) else { return AttributedString(source) }
        let text = source as NSString
        var result = AttributedString()
        var cursor = 0
        for match in regex.matches(in: source, range: NSRange(location: 0, length: text.length)) {
            let token = text.substring(with: match.range)
            let color: Color
            if match.range(at: 1).location != NSNotFound { color = .secondary }
            else if match.range(at: 2).location != NSNotFound { color = .teal }
            else if match.range(at: 3).location != NSNotFound { color = .blue }
            else if keywords.contains(name == "sql" ? token.lowercased() : token) { color = .purple }
            else { continue }
            result += AttributedString(text.substring(with: NSRange(location: cursor, length: match.range.location - cursor)))
            var tinted = AttributedString(token)
            tinted.foregroundColor = color
            result += tinted
            cursor = NSMaxRange(match.range)
        }
        result += AttributedString(text.substring(from: cursor))
        return result
    }
}

/// Serialize the font library and rasterize here, including AppKit's lazy drawing
/// handler. The main actor only receives a finished, template-tinted bitmap.
actor FormulaCache {
    static let shared = FormulaCache()
    struct Bitmap: Sendable {
        let pixels: CGImage
        let scale: CGFloat
        let descent: CGFloat
    }
    private final class Entry {
        let bitmap: Bitmap?
        init(_ bitmap: Bitmap?) { self.bitmap = bitmap }
    }
    private let cache = NSCache<NSString, Entry>()
    init() {
        cache.countLimit = 240
        cache.totalCostLimit = 16 * 1024 * 1024
    }

    func render(_ raw: String, size: CGFloat) -> Bitmap? {
        guard raw.utf8.count <= 1024, size.isFinite, (6...64).contains(size) else { return nil }
        let display = raw.hasPrefix("$$") || raw.hasPrefix("\\[")
        let n = raw.hasPrefix("$") && !display ? 1 : 2
        let latex = String(raw.dropFirst(n).dropLast(n)).trimmingCharacters(in: .whitespacesAndNewlines)
        // NSCache hashes the full content and presentation tuple, not a note ID.
        let key = "\(display):\(size):\(latex)" as NSString
        if let hit = cache.object(forKey: key) { return hit.bitmap }
        let bitmap = rasterize(latex, display: display, size: size)
        let cost = bitmap.map { $0.pixels.bytesPerRow * $0.pixels.height } ?? 1
        cache.setObject(Entry(bitmap), forKey: key, cost: cost)
        return bitmap
    }

    private func rasterize(_ latex: String, display: Bool, size: CGFloat) -> Bitmap? {
        guard !latex.isEmpty, !latex.hasSuffix("\\"), !latex.hasSuffix("^"), !latex.hasSuffix("_"),
              !latex.contains("\\kern"), !latex.contains("\\mkern"), !latex.contains("\\hspace"),
              !latex.contains("\\raisebox"), !latex.contains("\\rule") else { return nil }
        var depth = 0, commands = 0, escaped = false
        for c in latex {
            if escaped { escaped = false; continue }
            if c == "\\" { escaped = true; commands += 1 }
            if c == "{" { depth += 1 }
            if c == "}" { depth -= 1 }
            guard (0...24).contains(depth), commands <= 100 else { return nil }
        }
        guard depth == 0 else { return nil }
        var formula = MathImage(latex: latex, fontSize: size, textColor: .black,
                                labelMode: display ? .display : .text)
        formula.contentInsets = .init(top: 1, left: 2, bottom: 1, right: 2)
        let (error, image, layout) = formula.asImage()
        guard error == nil, let image, let layout, image.size.width > 4, image.size.height > 2 else { return nil }
        #if os(macOS)
        let scale: CGFloat = 2
        let width = Int(image.size.width * scale), height = Int(image.size.height * scale)
        guard width <= 16384, height <= 4096, width * height <= 4_000_000,
              let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
                                      space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
        else { return nil }
        context.scaleBy(x: scale, y: scale)
        NSGraphicsContext.saveGraphicsState()
        defer { NSGraphicsContext.restoreGraphicsState() }
        NSGraphicsContext.current = NSGraphicsContext(cgContext: context, flipped: false)
        image.draw(in: CGRect(origin: .zero, size: image.size))
        guard let pixels = context.makeImage() else { return nil }
        #else
        let scale = image.scale
        guard let pixels = image.cgImage else { return nil }
        #endif
        return Bitmap(pixels: pixels, scale: scale, descent: layout.descent + 1)
    }
}

enum TechnicalRun: Sendable {
    case text(AttributedString)
    case formula(String, FormulaCache.Bitmap? = nil)

    var label: String {
        switch self {
        case .text(let text): String(text.characters)
        case .formula(let raw, _): raw
        }
    }

    @MainActor var content: Text {
        switch self {
        case .text(let styled): Text(styled)
        case .formula(let raw, nil): Text(verbatim: raw).monospaced()
        case .formula(let raw, let bitmap?):
            Text(Image(bitmap.pixels, scale: bitmap.scale, label: Text(verbatim: raw)).renderingMode(.template))
                .baselineOffset(-bitmap.descent)
        }
    }
}

struct TechnicalLine: View {
    let runs: [TechnicalRun]
    var body: some View {
        let text = runs.reduce(Text("")) { $0 + $1.content }
        if runs.contains(where: { if case .formula(_, .some) = $0 { return true }; return false }) {
            text.accessibilityIdentifier("math.rendered")
        } else { text }
    }
}

struct TechnicalCode: View {
    let language: String
    let text: AttributedString
    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            if !language.isEmpty {
                Text(verbatim: language.uppercased()).font(.caption2.weight(.semibold)).foregroundStyle(.secondary)
            }
            ScrollView(.horizontal) {
                Text(text).font(.system(.callout, design: .monospaced)).lineSpacing(3)
                    .fixedSize().textSelection(.enabled)
            }.scrollBounceBehavior(.basedOnSize)
        }
        .padding(10).background(.secondary.opacity(0.08), in: RoundedRectangle(cornerRadius: 8))
    }
}

extension TechnicalRun {
    static func parse(_ line: String, prose: (String) -> AttributedString) -> [TechnicalRun] {
        var runs: [TechnicalRun] = []
        var cursor = line.startIndex
        for range in TechnicalMarkup.equations(line) {
            if cursor < range.lowerBound { runs.append(.text(prose(String(line[cursor..<range.lowerBound])))) }
            runs.append(.formula(String(line[range])))
            cursor = range.upperBound
        }
        if cursor < line.endIndex || runs.isEmpty { runs.append(.text(prose(String(line[cursor...])))) }
        return runs
    }
}

struct TechnicalText: View {
    let source: String
    let compact: Bool
    @State private var rendered: [ZettelProse.Block] = []
    @State private var loaded: String?
    @ScaledMetric private var size: CGFloat = 16

    init(_ source: String, compact: Bool = false) {
        self.source = source
        self.compact = compact
    }

    private struct Request: Equatable {
        let source: String
        let size: CGFloat
    }

    var body: some View {
        if !TechnicalMarkup.mayContainMarkup(source) {
            Text(verbatim: source)
        } else {
            let fontSize = compact ? 11 : size
            Group {
                if loaded == source {
                    VStack(alignment: .leading, spacing: compact ? 1 : 7) {
                        ForEach(rendered.indices, id: \.self) { i in
                            let block = rendered[i]
                            switch block.style {
                            case .code(let language):
                                if compact { Text(block.text).monospaced() }
                                else { TechnicalCode(language: language, text: block.text) }
                            case .display where !compact: TechnicalDisplay(runs: block.runs)
                            default: TechnicalLine(runs: block.runs)
                            }
                        }
                    }
                } else { Text(verbatim: source) }
            }
            .task(id: Request(source: source, size: fontSize)) {
                let task = Task.detached(priority: .userInitiated) { [source] in
                    let blocks = try ZettelProse.parse(source, plain: true)
                    return try await ZettelProse.render(blocks, size: fontSize)
                }
                do {
                    let result = try await withTaskCancellationHandler { try await task.value } onCancel: { task.cancel() }
                    try Task.checkCancellation()
                    rendered = result
                    loaded = source
                } catch { /* Keep the original source until the next request. */ }
            }
        }
    }
}

struct TechnicalDisplay: View {
    let runs: [TechnicalRun]
    var body: some View {
        ViewThatFits(in: .horizontal) {
            TechnicalLine(runs: runs).fixedSize()
            ScrollView(.horizontal) { TechnicalLine(runs: runs).fixedSize() }
        }
        .padding(.vertical, 5)
        .frame(maxWidth: .infinity)
    }
}

struct TechnicalCommentPreview: View {
    let source: String
    @State private var expanded = false

    var body: some View {
        if TechnicalMarkup.mayContainMarkup(source) {
            DisclosureGroup("Preview math and code", isExpanded: $expanded) {
                if expanded {
                    TechnicalText(source).frame(maxWidth: .infinity, alignment: .leading)
                        .textSelection(.enabled).padding(.vertical, 6)
                }
            }
            .font(.callout).frame(minHeight: 44)
        }
    }
}

extension View {
    /// Preserve the map's measured TextKit geometry. If the rendered version
    /// needs more room, the user can see it in the full comment preview.
    @ViewBuilder func mapCommentPreview(_ source: String, comments: [RichNoteComment]) -> some View {
        if TechnicalMarkup.mayContainMarkup(source),
           !comments.contains(where: { $0.rtf.range(of: Data(#"\trowd"#.utf8)) != nil }) {
            hidden().overlay(alignment: .topLeading) {
                ViewThatFits(in: [.vertical, .horizontal]) {
                    TechnicalText(source, compact: true).fixedSize(horizontal: false, vertical: true)
                    self
                }
            }
        } else { self }
    }
}
