import Foundation

enum BookPageLayout {
    static let viewport = CGRect(x: 0, y: 0, width: 595, height: 842)
    static let contentHeight = "Math.max(document.body?.scrollHeight || 0, document.documentElement.scrollHeight)"

    static func bounds(contentHeight: CGFloat) -> CGRect {
        CGRect(origin: .zero, size: CGSize(width: viewport.width, height: max(viewport.height, contentHeight)))
    }
}

protocol PrintablePublication {
    var title: String { get }
    var author: String { get }
    var chapters: [URL] { get }
    var contents: [(title: String, targetURL: URL)] { get }
}

extension EPUBPublication: PrintablePublication {}

/// HTML chapters are written inside the caller's temporary directory. Both
/// platforms paginate the same reading order and table of contents.
struct TextPublication: PrintablePublication {
    let title: String
    let contents: [(title: String, targetURL: URL)]
    var chapters: [URL] { contents.map(\.targetURL) }
    var author: String { "" }

    static func plainText(_ input: URL, title bookTitle: String, in tempDir: URL) throws -> Self {
        let data = try Data(contentsOf: input, options: .mappedIfSafe)
        let str: String
        if data.starts(with: [0xff, 0xfe]) || data.starts(with: [0xfe, 0xff]) {
            guard let decoded = String(data: data, encoding: .utf16) else {
                throw CocoaError(.fileReadInapplicableStringEncoding)
            }
            str = decoded
        } else {
            str = String(data: data, encoding: .utf8)
                ?? String(data: data, encoding: .windowsCP1252)
                ?? String(decoding: data.map { UInt16($0) }, as: UTF16.self)
        }
        let lines = str.replacingOccurrences(of: "\r\n", with: "\n").components(separatedBy: .newlines)

        let chapterPattern = "^(?:\\s*)(Chapter\\s+[0-9IVXLCDM]+.*|Book\\s+[0-9IVXLCDM]+.*|Section\\s+[0-9IVXLCDM]+.*|Part\\s+[0-9IVXLCDM]+.*|Prologue.*|Epilogue.*|ACT\\s+[0-9IVXLCDM]+.*|第[0-9一二三四五六七八九十百千万]+[章节回卷集部].*)$"
        let chapRegex = try? NSRegularExpression(pattern: chapterPattern, options: .caseInsensitive)

        var chapters: [(title: String, paragraphs: [String])] = []
        var currentTitle = "Beginning"
        var hasHeading = false
        var currentParas: [String] = []

        func commitChapter() {
            if hasHeading || !currentParas.isEmpty {
                chapters.append((title: currentTitle, paragraphs: currentParas))
                currentParas = []
            }
        }

        var currentPara = ""
        for rawLine in lines {
            let line = rawLine.trimmingCharacters(in: .whitespaces)
            if line.isEmpty {
                if !currentPara.isEmpty {
                    currentParas.append(currentPara)
                    currentPara = ""
                }
                continue
            }

            var isHeading = false
            if let chapRegex = chapRegex {
                let range = NSRange(location: 0, length: line.utf16.count)
                if chapRegex.firstMatch(in: line, options: [], range: range) != nil {
                    isHeading = true
                }
            }

            if isHeading {
                if !currentPara.isEmpty {
                    currentParas.append(currentPara)
                    currentPara = ""
                }
                commitChapter()
                hasHeading = true
                currentTitle = line
            } else {
                if currentPara.isEmpty {
                    currentPara = line
                } else {
                    currentPara += " " + line
                }
            }
        }
        if !currentPara.isEmpty {
            currentParas.append(currentPara)
        }
        commitChapter()

        // If no chapters detected, chunk paragraphs into groups of 50
        if chapters.count <= 1 && (chapters.first?.paragraphs.count ?? 0) > 60 {
            let allParas = chapters.first?.paragraphs ?? []
            chapters = []
            let chunkSize = 50
            for idx in stride(from: 0, to: allParas.count, by: chunkSize) {
                let end = min(idx + chunkSize, allParas.count)
                let chunk = Array(allParas[idx..<end])
                let partNum = (idx / chunkSize) + 1
                chapters.append((title: "Part \(partNum)", paragraphs: chunk))
            }
        }

        if chapters.isEmpty {
            chapters.append((title: bookTitle, paragraphs: ["(Empty Document)"]))
        }

        var tocItems: [(title: String, targetURL: URL)] = []

        for (idx, chap) in chapters.enumerated() {
            let bodyHTML = chap.paragraphs.map { "<p>\(escapeHTML($0))</p>" }.joined(separator: "\n")
            let fullHTML = """
            <!DOCTYPE html>
            <html>
            <head>
            <meta charset="utf-8">
            <style>
              @page { margin: 40pt 48pt; size: letter; }
              body {
                font-family: -apple-system, "Georgia", "Times New Roman", serif;
                font-size: 14pt;
                line-height: 1.65;
                color: #1a1a1a;
                margin: 0;
                padding: 40pt 48pt;
              }
              .chapter-title { font-size: 20pt; font-family: -apple-system, sans-serif; font-weight: 600; margin-top: 10pt; margin-bottom: 20pt; color: #111; }
              p { margin-top: 0; margin-bottom: 11pt; text-indent: 1.5em; text-align: justify; }
            </style>
            </head>
            <body>
              <h2 class="chapter-title">\(escapeHTML(chap.title))</h2>
              \(bodyHTML)
            </body>
            </html>
            """
            let chapURL = tempDir.appendingPathComponent("chapter_\(idx).html")
            try fullHTML.write(to: chapURL, atomically: true, encoding: .utf8)
            tocItems.append((title: chap.title, targetURL: chapURL))
        }

        return Self(title: bookTitle, contents: tocItems)
    }

    static func markdown(_ input: URL, title fallbackTitle: String, in tempDir: URL) throws -> Self {
        let mdStr = try String(contentsOf: input, encoding: .utf8)
        var docTitle = fallbackTitle

        // Extract first # title if present
        let lines = mdStr.replacingOccurrences(of: "\r\n", with: "\n").components(separatedBy: .newlines)
        var fenced = false
        for line in lines {
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            if trimmed.hasPrefix("```") { fenced.toggle(); continue }
            if !fenced && trimmed.hasPrefix("# ") {
                docTitle = String(trimmed.dropFirst(2)).trimmingCharacters(in: .whitespaces)
                break
            }
        }

        // Split into sections by # or ##
        var sections: [(title: String, content: String)] = []
        var curTitle = docTitle
        var curLines: [String] = []

        fenced = false
        for line in lines {
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            if trimmed.hasPrefix("```") { fenced.toggle() }
            if !fenced && (trimmed.hasPrefix("# ") || trimmed.hasPrefix("## ")) {
                if !curLines.isEmpty {
                    sections.append((title: curTitle, content: curLines.joined(separator: "\n")))
                    curLines = []
                }
                curTitle = trimmed.hasPrefix("# ") ? String(trimmed.dropFirst(2)) : String(trimmed.dropFirst(3))
            }
            curLines.append(line)
        }
        if !curLines.isEmpty {
            sections.append((title: curTitle, content: curLines.joined(separator: "\n")))
        }

        if sections.isEmpty {
            sections.append((title: docTitle, content: mdStr))
        }

        var tocItems: [(title: String, targetURL: URL)] = []

        for (idx, sec) in sections.enumerated() {
            let renderedHTML = markdownToHTML(sec.content)
            let fullHTML = """
            <!DOCTYPE html>
            <html>
            <head>
            <meta charset="utf-8">
            <style>
              @page { margin: 40pt 48pt; size: letter; }
              body {
                font-family: -apple-system, BlinkMacSystemFont, "Segoe UI", Helvetica, Arial, sans-serif;
                font-size: 13.5pt;
                line-height: 1.6;
                color: #24292f;
                margin: 0;
                padding: 40pt 48pt;
              }
              h1, h2, h3, h4 { font-weight: 600; color: #1f2328; margin-top: 24pt; margin-bottom: 12pt; }
              h1 { font-size: 24pt; border-bottom: 1px solid #d0d7de; padding-bottom: 8pt; }
              h2 { font-size: 18pt; border-bottom: 1px solid #d0d7de; padding-bottom: 6pt; }
              h3 { font-size: 15pt; }
              p { margin-top: 0; margin-bottom: 12pt; }
              code { font-family: ui-monospace, SFMono-Regular, Menlo, Monaco, Consolas, monospace; font-size: 11.5pt; background: #f6f8fa; padding: 2pt 4pt; border-radius: 4pt; }
              pre { background: #f6f8fa; padding: 12pt; border-radius: 6pt; overflow-x: auto; font-family: monospace; font-size: 11.5pt; line-height: 1.45; }
              pre code { background: none; padding: 0; }
              blockquote { margin: 12pt 0; padding: 0 16pt; color: #57606a; border-left: 4px solid #d0d7de; }
              ul, ol { padding-left: 24pt; margin-bottom: 12pt; }
              li { margin-bottom: 4pt; }
              hr { height: 1px; background: #d0d7de; border: none; margin: 24pt 0; }
              img { max-width: 100%; border-radius: 4pt; }
              table { border-collapse: collapse; width: 100%; margin: 16pt 0; }
              th, td { border: 1px solid #d0d7de; padding: 6pt 10pt; text-align: left; }
              th { background: #f6f8fa; font-weight: 600; }
              tr:nth-child(even) { background: #fcfcfc; }
            </style>
            </head>
            <body>
              \(renderedHTML)
            </body>
            </html>
            """
            let chapURL = tempDir.appendingPathComponent("chapter_\(idx).html")
            try fullHTML.write(to: chapURL, atomically: true, encoding: .utf8)
            tocItems.append((title: sec.title, targetURL: chapURL))
        }

        return Self(title: docTitle, contents: tocItems)
    }

    static func escapeHTML(_ string: String) -> String {
        string.replacingOccurrences(of: "&", with: "&amp;")
              .replacingOccurrences(of: "<", with: "&lt;")
              .replacingOccurrences(of: ">", with: "&gt;")
              .replacingOccurrences(of: "\"", with: "&quot;")
    }

    static func markdownToHTML(_ markdown: String) -> String {
        var html = ""
        let lines = markdown.components(separatedBy: .newlines)
        var inCodeBlock = false
        var inList = false
        var inBlockquote = false
        var inTable = false

        for line in lines {
            let trimmed = line.trimmingCharacters(in: .whitespaces)

            if trimmed.hasPrefix("```") {
                if inCodeBlock {
                    html += "</code></pre>\n"
                    inCodeBlock = false
                } else {
                    if inList { html += "</ul>\n"; inList = false }
                    if inBlockquote { html += "</blockquote>\n"; inBlockquote = false }
                    if inTable { html += "</tbody></table>\n"; inTable = false }
                    html += "<pre><code>"
                    inCodeBlock = true
                }
                continue
            }

            if inCodeBlock {
                html += escapeHTML(line) + "\n"
                continue
            }

            // Tables: | col1 | col2 |
            if trimmed.hasPrefix("|") && trimmed.hasSuffix("|") && trimmed.count > 2 {
                if inList { html += "</ul>\n"; inList = false }
                if inBlockquote { html += "</blockquote>\n"; inBlockquote = false }

                let cells = trimmed.dropFirst().dropLast().components(separatedBy: "|").map {
                    $0.trimmingCharacters(in: .whitespaces)
                }

                let isSeparator = cells.allSatisfy { cell in
                    let clean = cell.replacingOccurrences(of: ":", with: "").replacingOccurrences(of: "-", with: "")
                    return clean.isEmpty && !cell.isEmpty
                }

                if isSeparator {
                    continue
                }

                if !inTable {
                    html += "<table><thead><tr>\n"
                    for cell in cells {
                        html += "<th>\(parseInlineMarkdown(cell))</th>\n"
                    }
                    html += "</tr></thead><tbody>\n"
                    inTable = true
                } else {
                    html += "<tr>\n"
                    for cell in cells {
                        html += "<td>\(parseInlineMarkdown(cell))</td>\n"
                    }
                    html += "</tr>\n"
                }
                continue
            } else if inTable {
                html += "</tbody></table>\n"
                inTable = false
            }

            if trimmed.isEmpty {
                if inList { html += "</ul>\n"; inList = false }
                if inBlockquote { html += "</blockquote>\n"; inBlockquote = false }
                continue
            }

            if trimmed.hasPrefix("# ") {
                html += "<h1>\(parseInlineMarkdown(String(trimmed.dropFirst(2))))</h1>\n"
            } else if trimmed.hasPrefix("## ") {
                html += "<h2>\(parseInlineMarkdown(String(trimmed.dropFirst(3))))</h2>\n"
            } else if trimmed.hasPrefix("### ") {
                html += "<h3>\(parseInlineMarkdown(String(trimmed.dropFirst(4))))</h3>\n"
            } else if trimmed.hasPrefix("#### ") {
                html += "<h4>\(parseInlineMarkdown(String(trimmed.dropFirst(5))))</h4>\n"
            } else if trimmed.hasPrefix("> ") {
                if !inBlockquote {
                    html += "<blockquote>"
                    inBlockquote = true
                }
                html += "<p>\(parseInlineMarkdown(String(trimmed.dropFirst(2))))</p>\n"
            } else if trimmed.hasPrefix("- [ ] ") || trimmed.hasPrefix("* [ ] ") {
                if !inList {
                    html += "<ul class=\"task-list\">\n"
                    inList = true
                }
                html += "<li style=\"list-style: none;\"><input type=\"checkbox\" disabled/> \(parseInlineMarkdown(String(trimmed.dropFirst(6))))</li>\n"
            } else if trimmed.hasPrefix("- [x] ") || trimmed.hasPrefix("- [X] ") || trimmed.hasPrefix("* [x] ") || trimmed.hasPrefix("* [X] ") {
                if !inList {
                    html += "<ul class=\"task-list\">\n"
                    inList = true
                }
                html += "<li style=\"list-style: none;\"><input type=\"checkbox\" checked disabled/> \(parseInlineMarkdown(String(trimmed.dropFirst(6))))</li>\n"
            } else if trimmed.hasPrefix("- ") || trimmed.hasPrefix("* ") {
                if !inList {
                    html += "<ul>\n"
                    inList = true
                }
                html += "<li>\(parseInlineMarkdown(String(trimmed.dropFirst(2))))</li>\n"
            } else if trimmed == "---" || trimmed == "***" {
                html += "<hr/>\n"
            } else {
                html += "<p>\(parseInlineMarkdown(trimmed))</p>\n"
            }
        }

        if inCodeBlock { html += "</code></pre>\n" }
        if inList { html += "</ul>\n" }
        if inBlockquote { html += "</blockquote>\n" }
        if inTable { html += "</tbody></table>\n" }

        return html
    }

    private static func parseInlineMarkdown(_ text: String) -> String {
        var res = escapeHTML(text)
        // Strikethrough: ~~text~~
        res = res.replacingOccurrences(of: "~~(.*?)~~", with: "<del>$1</del>", options: .regularExpression)
        // Bold: **text**
        res = res.replacingOccurrences(of: "\\*\\*(.*?)\\*\\*", with: "<strong>$1</strong>", options: .regularExpression)
        // Italic: *text*
        res = res.replacingOccurrences(of: "\\*(.*?)\\*", with: "<em>$1</em>", options: .regularExpression)
        // Inline code: `text`
        res = res.replacingOccurrences(of: "`(.*?)`", with: "<code>$1</code>", options: .regularExpression)
        // Links: [text](url)
        res = res.replacingOccurrences(of: "\\[(.*?)\\]\\((.*?)\\)", with: "<a href=\"$2\">$1</a>", options: .regularExpression)
        return res
    }
}

extension TextPublication {
    static let officeStyle = """
        <style>
          @page { margin: 40pt 48pt; size: letter; }
          body {
            font-family: -apple-system, "Georgia", "Times New Roman", serif;
            font-size: 13.5pt;
            line-height: 1.65;
            color: #1a1a1a;
            margin: 0;
            padding: 40pt 48pt;
          }
          h1, h2, h3, h4 { font-family: -apple-system, sans-serif; font-weight: 600; color: #111; margin-top: 18pt; margin-bottom: 8pt; }
          h1 { font-size: 22pt; border-bottom: 1px solid #e0e0e0; padding-bottom: 6pt; }
          h2 { font-size: 17pt; }
          p { margin-top: 0; margin-bottom: 10pt; text-align: justify; }
          table { border-collapse: collapse; width: 100%; margin: 16pt 0; }
          th, td { border: 1px solid #ddd; padding: 6pt 10pt; text-align: left; }
          th { background: #f5f5f5; font-weight: 600; }
          img { max-width: 100%; height: auto; display: block; margin: 12pt auto; border-radius: 4pt; }
        </style>
        """
}
