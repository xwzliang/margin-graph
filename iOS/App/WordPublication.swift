import Foundation

/// Read the main Word story in order. Relationships are relative to their
/// owning part, including documents whose main part is outside word/.
struct WordPublication: PrintablePublication {
  let title: String
  let author: String
  let chapters: [URL]
  let contents: [(title: String, targetURL: URL)]

  init(package: URL, directory: URL, fallback: String) throws {
    let root = package.standardizedFileURL.resolvingSymlinksInPath()
    let packageLinks = try PartLinks(directory: root, filename: ".rels", root: root)
    guard let main = try packageLinks.file(type: "officeDocument") else {
      throw EPUBPublication.Invalid("This file has no Word document.")
    }
    let document = try WordXML.read(main)
    guard document.name == "document", let body = document.first("body") else {
      throw EPUBPublication.Invalid("This file has no Word document body.")
    }
    let metadata = try packageLinks.file(type: "core-properties").map(WordXML.read)
    let name = metadata?.first("title")?.text.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
    title = name.isEmpty ? fallback : name
    author = metadata?.first("creator")?.text ?? ""
    let links = try PartLinks(directory: main.deletingLastPathComponent(),
                              filename: main.lastPathComponent + ".rels", root: root)
    var renderer = try WordHTML(links: links)
    let markup = try renderer.render(body)
    guard !markup.isEmpty else { throw EPUBPublication.Invalid("The Word document contains no readable body.") }
    let page = directory.appendingPathComponent("index.html")
    let html = "<!doctype html><html><head><meta charset=\"utf-8\">" + TextPublication.officeStyle
      + "<style>.word-text{white-space:pre-wrap;overflow-wrap:anywhere}</style></head><body>" + markup + "</body></html>"
    try html.write(to: page, atomically: true, encoding: .utf8)
    chapters = [page]
    contents = (renderer.headings.isEmpty ? [title] : renderer.headings).map { ($0, page) }
  }
}

private struct PartLinks {
  let directory: URL
  let root: URL
  var records: [String: WordXML] = [:]

  init(directory: URL, filename: String, root: URL) throws {
    self.directory = directory
    self.root = root
    let file = directory.appendingPathComponent("_rels").appendingPathComponent(filename)
    if FileManager.default.fileExists(atPath: file.path) {
      for link in try WordXML.read(file).children where link.name == "Relationship" {
        if let id = link.attributes["Id"] { records[id] = link }
      }
    }
  }

  func file(type: String) throws -> URL? {
    try file(records.values.first { $0.attributes["Type"]?.hasSuffix("/" + type) == true })
  }

  func file(_ link: WordXML?) throws -> URL? {
    guard let link, link.attributes["TargetMode"] != "External", let raw = link.attributes["Target"] else { return nil }
    guard let path = raw.removingPercentEncoding, !path.isEmpty, !path.contains("\\"), !path.contains("\0"),
          !path.contains(":"), !path.hasPrefix("//") else { throw EPUBPublication.Invalid("Invalid Word file reference.") }
    let target = (path.hasPrefix("/") ? root.appendingPathComponent(String(path.dropFirst())) : directory.appendingPathComponent(path))
      .standardizedFileURL.resolvingSymlinksInPath()
    guard target.path.hasPrefix(root.path + "/"),
          (try? target.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile) == true else {
      throw EPUBPublication.Invalid("A Word document part is missing or outside the package.")
    }
    return target
  }
}

private final class WordXML {
  let name: String
  let attributes: [String: String]
  var children: [WordXML] = []
  var text = ""

  init(_ name: String, _ attributes: [String: String]) {
    self.name = name
    self.attributes = attributes
  }
  func first(_ name: String) -> WordXML? { children.first { $0.name == name } }
  func attr(_ key: String) -> String? {
    attributes[key] ?? attributes.first(where: { $0.key.hasSuffix(":" + key) })?.value
  }
  var val: String? { attr("val") }
  var visibleText: String {
    switch name {
    case "del", "moveFrom", "instrText", "drawing", "pPr", "rPr": return ""
    case "t": return text
    case "tab", "br": return " "
    default: return children.map(\.visibleText).joined()
    }
  }
  static func read(_ url: URL) throws -> WordXML {
    guard let parser = XMLParser(contentsOf: url) else { throw EPUBPublication.Invalid("Cannot read a Word document part.") }
    let reader = WordXMLReader()
    parser.shouldProcessNamespaces = true
    parser.externalEntityResolvingPolicy = .never
    parser.delegate = reader
    guard parser.parse(), parser.parserError == nil, let root = reader.root else {
      throw EPUBPublication.Invalid("Invalid Word XML in " + url.lastPathComponent + ".")
    }
    return root
  }
}

private final class WordXMLReader: NSObject, XMLParserDelegate {
  var root: WordXML?
  private var stack: [WordXML] = []
  func parser(_ parser: XMLParser, didStartElement name: String, namespaceURI: String?,
              qualifiedName: String?, attributes: [String: String]) {
    guard stack.count < 256, !Task.isCancelled else { parser.abortParsing(); return }
    let node = WordXML(name, attributes)
    if let parent = stack.last { parent.children.append(node) } else { root = node }
    stack.append(node)
  }
  func parser(_ parser: XMLParser, foundCharacters string: String) { stack.last?.text += string }
  func parser(_ parser: XMLParser, foundCDATA data: Data) { stack.last?.text += String(decoding: data, as: UTF8.self) }
  func parser(_ parser: XMLParser, didEndElement name: String, namespaceURI: String?, qualifiedName: String?) {
    stack.removeLast()
  }
}

private struct WordHTML {
  let links: PartLinks
  var styles: [String: WordXML] = [:]
  var numbering: [String: WordXML] = [:]
  var definitions: [String: WordXML] = [:]
  var counters: [String: [Int: Int]] = [:]
  var headings: [String] = []

  init(links: PartLinks) throws {
    self.links = links
    if let part = try links.file(type: "styles") {
      for style in try WordXML.read(part).children where style.name == "style" {
        if let id = style.attr("styleId") { styles[id] = style }
      }
    }
    if let part = try links.file(type: "numbering") {
      for entry in try WordXML.read(part).children {
        if entry.name == "num", let id = entry.attr("numId") { numbering[id] = entry }
        if entry.name == "abstractNum", let id = entry.attr("abstractNumId") { definitions[id] = entry }
      }
    }
  }

  private func properties(_ direct: WordXML?, style: String?, group: String) -> [WordXML] {
    var result = direct.map { [$0] } ?? []
    var current = style
    var visited = Set<String>()
    while let id = current, visited.insert(id).inserted, let item = styles[id] {
      if let properties = item.first(group) { result.append(properties) }
      current = item.first("basedOn")?.val
    }
    return result
  }

  mutating func render(_ node: WordXML) throws -> String {
    let escape = TextPublication.escapeHTML
    switch node.name {
    case "t": return "<span class=\"word-text\">" + escape(node.text) + "</span>"
    case "br", "cr": return "<br>"
    case "tab": return "<span class=\"word-text\">\t</span>"
    case "noBreakHyphen": return "&#8209;"
    case "softHyphen": return "&shy;"
    case "AlternateContent":
      if let content = node.first("Choice") ?? node.first("Fallback") { return try render(content) }
      return ""
    case "blip", "imagedata":
      guard let id = node.attr(node.name == "blip" ? "embed" : "id"), let record = links.records[id],
            record.attr("Type")?.hasSuffix("/image") == true, let image = try links.file(record),
            ["png","jpg","jpeg","gif","bmp","webp","tif","tiff","heic"].contains(image.pathExtension.lowercased()) else { return "" }
      return "<img src=\"" + escape(image.absoluteString) + "\">"
    case "inline", "anchor":
      let inner = try children(of: node)
      guard let cx = node.first("extent")?.attr("cx").flatMap(Int64.init), cx > 0 else { return inner }
      let width = Double(cx) / 12_700 // English Metric Units per point
      return "<span style=\"display:block;max-width:100%;width:" + String(width) + "pt;margin:auto\">" + inner + "</span>"
    case "p":
      let direct = node.first("pPr")
      let props = properties(direct, style: direct?.first("pStyle")?.val, group: "pPr")
      let level = props.lazy.compactMap { $0.first("outlineLvl")?.val.flatMap(Int.init) }.first
      let tag = level.map { (0..<6).contains($0) ? "h" + String($0 + 1) : "p" } ?? "p"
      let label = node.visibleText.trimmingCharacters(in: .whitespacesAndNewlines)
      let listed = ["h1", "h2", "h3"].contains(tag) && !label.isEmpty
      if listed { headings.append(label) }
      let alignment = props.lazy.compactMap { $0.first("jc")?.val }.first ?? ""
      let alignments = ["left": "left", "right": "right", "center": "center", "both": "justify", "start": "start", "end": "end"]
      let align = alignments[alignment].map { " style=\"text-align:" + $0 + "\"" } ?? ""
      let list = listPrefix(props)
      let text = try children(of: node)
      return "<" + tag + (listed ? " data-word-heading" : "") + align + ">" + list + (text.isEmpty ? "<br>" : text) + "</" + tag + ">"
    case "r":
      let direct = node.first("rPr")
      let props = properties(direct, style: direct?.first("rStyle")?.val, group: "rPr")
      func enabled(_ property: String) -> Bool {
        guard let value = props.lazy.compactMap({ $0.first(property) }).first else { return false }
        return !["0", "false", "off", "none"].contains(value.val ?? "")
      }
      if enabled("vanish") { return "" }
      var text = try children(of: node)
      for (property, tag) in [("b", "strong"), ("i", "em"), ("u", "u"), ("strike", "s")] where enabled(property) {
        text = "<" + tag + ">" + text + "</" + tag + ">"
      }
      if let value = props.lazy.compactMap({ $0.first("vertAlign")?.val }).first,
         let tag = ["subscript": "sub", "superscript": "sup"][value] {
        text = "<" + tag + ">" + text + "</" + tag + ">"
      }
      if let color = props.lazy.compactMap({ $0.first("color")?.val }).first,
         color.count == 6, color.allSatisfy(\.isHexDigit) {
        text = "<span style=\"color:#" + color + "\">" + text + "</span>"
      }
      return text
    case "tbl": return "<table>" + (try children(of: node)) + "</table>"
    case "tr": return "<tr>" + (try children(of: node)) + "</tr>"
    case "tc":
      let span = node.first("tcPr")?.first("gridSpan")?.val.flatMap(Int.init) ?? 1
      return "<td colspan=\"" + String(max(1,min(1000,span))) + "\">" + (try children(of: node)) + "</td>"
    case "hyperlink":
      let label = try children(of: node)
      if let id = node.attr("id"), let record = links.records[id], record.attr("Type")?.hasSuffix("/hyperlink") == true,
         let target = record.attr("Target"), let scheme = URL(string: target)?.scheme?.lowercased(),
         ["https","http","mailto"].contains(scheme) { return "<a href=\"" + escape(target) + "\">" + label + "</a>" }
      return label
    case "body","sdt","sdtContent","ins","moveTo","smartTag","fldSimple","customXml","drawing",
         "graphic","graphicData","pic","blipFill","pict","shape","txbx","txbxContent","Choice","Fallback":
      return try children(of: node)
    default: return ""
    }
  }

  private mutating func children(of node: WordXML) throws -> String {
    var text = ""
    for child in node.children { text += try render(child) }
    return text
  }

  private mutating func listPrefix(_ properties: [WordXML]) -> String {
    guard let num = properties.lazy.compactMap({ $0.first("numPr") }).first,
          let id = num.first("numId")?.val, let instance = numbering[id],
          let abstract = instance.first("abstractNumId")?.val, let definition = definitions[abstract] else { return "" }
    let level = Int(num.first("ilvl")?.val ?? "0") ?? 0
    guard (0...8).contains(level) else { return "" }
    func atLevel(_ node: WordXML, name: String, index: Int) -> WordXML? {
      node.children.first { $0.name == name && $0.attr("ilvl") == String(index) }
    }
    let override = atLevel(instance, name: "lvlOverride", index: level)
    guard let spec = override?.first("lvl") ?? atLevel(definition, name: "lvl", index: level) else { return "" }
    let start = Int(override?.first("startOverride")?.val ?? spec.first("start")?.val ?? "1") ?? 1
    var counts = (counters[id] ?? [:]).filter { $0.key <= level }
    counts[level] = counts[level].map { min($0, Int(Int32.max)) + 1 } ?? start
    counters[id] = counts
    var marker = spec.first("lvlText")?.val ?? "%1."
    if spec.first("numFmt")?.val == "bullet" { marker = "•" }
    else {
      for index in 0...level {
        let value = counts[index] ?? 1
        let format = atLevel(definition, name: "lvl", index: index)?.first("numFmt")?.val
        var token = String(value)
        if ["lowerLetter","upperLetter"].contains(format ?? ""), (1...26).contains(value) {
          token = String(UnicodeScalar((format == "lowerLetter" ? 96 : 64) + value)!)
        } else if ["lowerRoman","upperRoman"].contains(format ?? ""), (1...3999).contains(value) {
          var remainder = value
          token = ""
          for (n,s) in [(1000,"M"),(900,"CM"),(500,"D"),(400,"CD"),(100,"C"),(90,"XC"),(50,"L"),(40,"XL"),(10,"X"),(9,"IX"),(5,"V"),(4,"IV"),(1,"I")] {
            while remainder >= n { token += s; remainder -= n }
          }
          if format == "lowerRoman" { token = token.lowercased() }
        }
        marker = marker.replacingOccurrences(of: "%" + String(index + 1), with: token)
      }
    }
    return "<span style=\"margin-left:" + String(level * 18) + "pt\">" + TextPublication.escapeHTML(marker) + "&nbsp;</span>"
  }
}
