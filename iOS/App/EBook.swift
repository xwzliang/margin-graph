import CryptoKit
import SwiftUI
import UniformTypeIdentifiers
import PDFKit
@preconcurrency import WebKit
import ZIPFoundation

private typealias BookError = EPUBPublication.Invalid

// Print layout preserves selectable text and paginates between lines.
@MainActor private final class BookPaper: UIPrintPageRenderer {
  override var paperRect: CGRect { BookPageLayout.viewport }
  override var printableRect: CGRect { paperRect.insetBy(dx: 36, dy: 36) }

  func render(_ view: WKWebView) throws -> PDFDocument {
    addPrintFormatter(view.viewPrintFormatter(), startingAtPageAt: 0)
    let count = numberOfPages
    guard count > 0 else { throw BookError("WebKit could not paginate this chapter.") }
    prepare(forDrawingPages: NSRange(location: 0, length: count))
    let bytes = UIGraphicsPDFRenderer(bounds: paperRect).pdfData { context in
      for index in 0..<count {
        context.beginPage()
        drawPage(at: index, in: paperRect)
      }
    }
    guard let pdf = PDFDocument(data: bytes), pdf.pageCount == count else {
      throw BookError("WebKit produced an incomplete chapter.")
    }
    return pdf
  }
}

@MainActor private final class BookChapter: NSObject, WKNavigationDelegate {
  private var pending: CheckedContinuation<Void, Error>?
  private var navigation: WKNavigation?
  private var chapterURL: URL?
  private var deadline: Task<Void, Never>?
  private let view: WKWebView

  private let continuousPage: Bool

  init(options: TypographyOptions, rules: WKContentRuleList, continuousPage: Bool, archive: SavedWebPage?) throws {
    self.continuousPage = continuousPage
    let configuration = WKWebViewConfiguration()
    configuration.websiteDataStore = .nonPersistent()
    configuration.defaultWebpagePreferences.allowsContentJavaScript = false
    configuration.userContentController.add(rules)
    if let archive {
      for scheme in SavedWebPage.protocols {
        configuration.setURLSchemeHandler(archive, forURLScheme: SavedWebPage.prefix + scheme)
      }
      configuration.userContentController.addUserScript(WKUserScript(source: SavedWebPage.resourceScript,
        injectionTime: .atDocumentEnd, forMainFrameOnly: true, in: .defaultClient))
    }
    let css = options.normalizingCSS + (continuousPage ? "" : "\nimg, svg { max-height: 740pt !important; max-width: 100% !important; }")
    let literal = String(decoding: try JSONEncoder().encode(css), as: UTF8.self)
    let viewport = continuousPage ? """
      let meta = document.querySelector('meta[name="viewport" i]');
      if (!meta) {
        meta = document.createElementNS('http://www.w3.org/1999/xhtml', 'meta');
        meta.setAttribute('name', 'viewport');
        (document.head || document.documentElement).appendChild(meta);
      }
      meta.setAttribute('content', 'width=device-width, initial-scale=1');
      """ : ""
    let script = """
      \(viewport)
      const style = document.createElementNS('http://www.w3.org/1999/xhtml', 'style');
      style.textContent = \(literal);
      (document.head || document.documentElement).appendChild(style);
      """
    configuration.userContentController.addUserScript(WKUserScript(
      source: script, injectionTime: .atDocumentEnd, forMainFrameOnly: true, in: .defaultClient))
    let paper = BookPaper()
    view = WKWebView(frame: continuousPage ? paper.paperRect : paper.printableRect, configuration: configuration)
    super.init()
    view.navigationDelegate = self
  }

  func render(_ url: URL, root: URL) async throws -> PDFDocument {
    try Task.checkCancellation()
    try await withTaskCancellationHandler {
      try await withCheckedThrowingContinuation { continuation in
        pending = continuation
        chapterURL = url
        deadline = Task { [weak self] in
          do { try await Task.sleep(for: .seconds(45)) } catch { return }
          self?.finish(.failure(BookError("Timed out loading " + url.lastPathComponent)))
        }
        navigation = url.isFileURL ? view.loadFileURL(url, allowingReadAccessTo: root) : view.load(URLRequest(url: url))
        if navigation == nil { finish(.failure(BookError("Could not load " + url.lastPathComponent))) }
      }
    } onCancel: {
      Task { @MainActor in self.finish(.failure(CancellationError())) }
    }
    try Task.checkCancellation()
    guard continuousPage else { return try BookPaper().render(view) }
    // Standalone web and rich-text documents use one content-height page on the Mac.
    let height: CGFloat = try await withCheckedThrowingContinuation { continuation in
      view.evaluateJavaScript(BookPageLayout.contentHeight, in: nil, in: .defaultClient) { result in
        continuation.resume(with: result.flatMap { value in
          guard let number = value as? NSNumber else { return .failure(BookError("Could not measure the document.")) }
          return .success(CGFloat(number.doubleValue))
        })
      }
    }
    let capture = WKPDFConfiguration()
    let bounds = BookPageLayout.bounds(contentHeight: height)
    // WebKit clips the requested rectangle to the view on iOS.
    view.frame = bounds
    view.layoutIfNeeded()
    capture.rect = view.bounds
    let data = try await view.pdf(configuration: capture)
    guard let pdf = PDFDocument(data: data), let page = pdf.page(at: 0),
          page.bounds(for: .mediaBox).height >= bounds.height - 1 else {
      throw BookError("WebKit could not capture the complete document page.")
    }
    return pdf
  }

  // Each Word heading points into one continuous PDF page. Measure the
  // rendered elements so wrapped or repeated heading text stays unambiguous.
  func headingOffsets() async throws -> [CGFloat] {
    let script = """
      return Array.from(document.querySelectorAll('[data-word-heading]'),
        e => (e.getBoundingClientRect().top + window.scrollY) * width / window.innerWidth);
      """
    guard let values = try await view.callAsyncJavaScript(script, arguments: ["width": view.bounds.width],
                                                           in: nil, contentWorld: .defaultClient) as? [NSNumber] else {
      throw BookError("Could not locate the Word headings.")
    }
    return values.map { CGFloat($0.doubleValue) }
  }

  // WebKit can lay out text differently while generating the PDF. Resolve
  // complete heading lines in the printed text, using the DOM position to
  // distinguish repeated titles and as a fallback for wrapped headings.
  static func printedHeadingY(_ title: String, page: PDFPage, text: NSString, estimate: CGFloat) -> CGFloat {
    guard !title.isEmpty else { return estimate }
    var start = 0
    var closest: CGFloat?
    while start < text.length {
      let found = text.range(of: title, options: [], range: NSRange(location: start, length: text.length - start))
      guard found.location != NSNotFound else { break }
      start = NSMaxRange(found)
      guard let match = page.selection(for: found) else { continue }
      let box = match.bounds(for: page)
      guard !box.isEmpty, let line = page.selectionForLine(at: CGPoint(x: box.midX, y: box.midY)),
            line.string?.trimmingCharacters(in: .whitespacesAndNewlines) == title else { continue }
      if closest.map({ abs(box.maxY - estimate) < abs($0 - estimate) }) ?? true { closest = box.maxY }
    }
    return closest ?? estimate
  }

  private func finish(_ result: Result<Void, Error>) {
    guard let continuation = pending else { return }
    pending = nil
    deadline?.cancel()
    deadline = nil
    navigation = nil
    if case .failure = result { view.stopLoading() }
    continuation.resume(with: result)
  }

  func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
    if navigation === self.navigation { finish(.success(())) }
  }
  func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) {
    if navigation === self.navigation { finish(.failure(error)) }
  }
  func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) {
    if navigation === self.navigation { finish(.failure(error)) }
  }
  func webViewWebContentProcessDidTerminate(_ webView: WKWebView) {
    finish(.failure(BookError("WebKit stopped while reading this book.")))
  }
  func webView(_ webView: WKWebView, decidePolicyFor action: WKNavigationAction,
               decisionHandler: @escaping (WKNavigationActionPolicy) -> Void) {
    decisionHandler(action.targetFrame?.isMainFrame == true && action.request.url == chapterURL ? .allow : .cancel)
  }
}

enum MobileBookFormat: String {
  case epub, markdown, text, fb2, comic, rtf, html, docx

  init?(url: URL) {
    switch FictionBookPublication.sourceExtension(url) {
    case "fb2", "zfb2": self = .fb2
    case "html", "htm", "xhtml", "webarchive": self = .html
    case "docx": self = .docx
    case "rtf": self = .rtf
    case "cbz": self = .comic
    case "epub": self = .epub
    case "md", "markdown": self = .markdown
    case "txt", "text": self = .text
    default: return nil
    }
  }

  var fileExtension: String {
    switch self {
    case .html: return "html"
    case .docx: return "docx"
    case .rtf: return "rtf"
    case .comic: return "cbz"
    case .fb2: return "fb2"
    case .epub: return "epub"
    case .markdown: return "md"
    case .text: return "txt"
    }
  }

  var name: String {
    switch self {
    case .html: return "HTML"
    case .docx: return "DOCX"
    case .rtf: return "RTF"
    case .comic: return "CBZ"
    case .fb2: return "FictionBook"
    case .epub: return "EPUB"
    case .markdown: return "Markdown"
    case .text: return "Plain text"
    }
  }

  var creator: String { "MarginGraph " + name }
}

enum MobileEBook {
  static func convert(_ input: URL, to output: URL, title: String, options: TypographyOptions) async throws -> String {
    let directory = URL.temporaryDirectory.resolvingSymlinksInPath()
      .appending(path: UUID().uuidString, directoryHint: .isDirectory)
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false)
    defer { try? FileManager.default.removeItem(at: directory) }
    guard let format = MobileBookFormat(url: input) else { throw BookError("Unsupported ebook format.") }
    var archive: SavedWebPage?
    let book: any PrintablePublication
    switch format {
    case .comic:
      _ = try Library.unpack(input, into: directory)
      return try ComicPublication.render(directory: directory, fallbackTitle: title, to: output)
    case .epub:
      do { _ = try Library.unpack(input, into: directory) }
      catch is CancellationError { throw CancellationError() }
      catch { throw BookError("Cannot unpack this EPUB. Check the file and available storage. " + error.localizedDescription) }
      book = try EPUBPublication(directory: directory, fallbackTitle: title)
    case .fb2:
      var xml = input
      if FictionBookPublication.sourceExtension(input) == "zfb2" {
        let extraction = directory.appending(path: "archive", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: extraction, withIntermediateDirectories: false)
        guard let file = try Library.unpack(input, into: extraction, singleFileExtensions: ["fb2"]).first else {
          throw BookError("Choose an archive containing one FictionBook file.")
        }
        xml = file
      }
      book = try FictionBookPublication(xml: xml, title: title, directory: directory)
    case .docx:
      let package = directory.appending(path: "package", directoryHint: .isDirectory)
      try FileManager.default.createDirectory(at: package, withIntermediateDirectories: false)
      _ = try Library.unpack(input, into: package)
      book = try WordPublication(package: package, directory: directory, fallback: title)
    case .html:
      // Expose only the selected document to WebKit, including when reflowing
      // an original stored alongside private library files.
      let page: URL
      if input.pathExtension.lowercased() == "webarchive" {
        let saved = try SavedWebPage(input)
        archive = saved
        page = saved.entry
      } else {
        page = directory.appendingPathComponent("index").appendingPathExtension(input.pathExtension.lowercased())
        try Library.copyFile(input, to: page)
      }
      book = TextPublication(title: title, contents: [(title, page)])
    case .rtf:
      book = try TextPublication.richText(input, title: title, in: directory)
    case .markdown:
      book = try TextPublication.markdown(input, title: title, in: directory)
    case .text:
      book = try TextPublication.plainText(input, title: title, in: directory)
    }
    try await printBook(book, root: directory, to: output, options: options, format: format, archive: archive)
    return book.title
  }

  @MainActor private static func printBook(_ book: any PrintablePublication, root: URL, to output: URL,
                                          options: TypographyOptions, format: MobileBookFormat, archive: SavedWebPage?) async throws {
    // Block network subresources as well as top-level navigation. Only the
    // extracted book is granted file access. Publisher scripts stay disabled.
    let json = #"[{"trigger":{"url-filter":".*"},"action":{"type":"block"}},{"trigger":{"url-filter":"^file:"},"action":{"type":"ignore-previous-rules"}},{"trigger":{"url-filter":"^mg-archive-"},"action":{"type":"ignore-previous-rules"}},{"trigger":{"url-filter":"^data:"},"action":{"type":"ignore-previous-rules"}}]"#
    guard let rules = try await WKContentRuleListStore.default().compileContentRuleList(
      forIdentifier: "MarginGraphOfflineBook", encodedContentRuleList: json) else {
      throw BookError("Could not configure offline ebook reading.")
    }
    let renderer = try BookChapter(options: options, rules: rules, continuousPage: format == .rtf || format == .html || format == .docx, archive: archive)
    let pdf = PDFDocument()
    var starts: [URL: Int] = [:]
    for chapter in book.chapters {
      let pages = try await renderer.render(chapter, root: root)
      if starts[chapter] == nil { starts[chapter] = pdf.pageCount }
      for index in 0..<pages.pageCount {
        guard let page = pages.page(at: index) else { throw BookError("Missing rendered page.") }
        pdf.insert(page, at: pdf.pageCount)
      }
    }
    let outline = PDFOutline()
    let offsets = book is WordPublication ? try await renderer.headingOffsets() : []
    let printedText = offsets.isEmpty ? nil : pdf.page(at: 0)?.string as NSString?
    for (index, item) in book.contents.enumerated() {
      guard let first = starts[item.targetURL], let page = pdf.page(at: first) else { continue }
      let entry = PDFOutline()
      entry.label = item.title
      let bounds = page.bounds(for: .mediaBox)
      let offset = offsets.indices.contains(index) ? offsets[index] : 0
      let estimate = max(bounds.minY, bounds.maxY - offset)
      let y = printedText.map { BookChapter.printedHeadingY(item.title, page: page, text: $0, estimate: estimate) } ?? estimate
      entry.destination = PDFDestination(page: page, at: CGPoint(x: bounds.minX, y: y))
      outline.insertChild(entry, at: outline.numberOfChildren)
    }
    if outline.numberOfChildren > 0 { pdf.outlineRoot = outline }
    pdf.documentAttributes = [
      PDFDocumentAttribute.creatorAttribute: format.creator,
      PDFDocumentAttribute.titleAttribute: book.title,
      PDFDocumentAttribute.authorAttribute: book.author,
      PDFDocumentAttribute.keywordsAttribute: [options.editionKeyword]
    ]
    try Task.checkCancellation()
    guard pdf.pageCount > 0, pdf.write(to: output) else { throw BookError("Could not save the ebook PDF.") }
  }
}

#if DEBUG
func sampleWebPage(in folder: URL, ext: String = "html") throws -> URL {
  let url = folder.appending(path: "Coastal atlas").appendingPathExtension(ext)
  let archive = ext == "webarchive"
  let png = Data(base64Encoded: "iVBORw0KGgoAAAANSUhEUgAAAFAAAAAoCAIAAADmAupWAAAASklEQVR4nO3PAQkAMAzAsKmYf2mXchmHPlABzZzdr5rnB8DAwMDAwMDfBFwPuB5wPeB6wPWA6wHXA64HXA+4HnA94HrA9YDrAde7q84WxGYdVjIAAAAASUVORK5CYII=")!
  let base = "https://example.invalid/survey/"
  let sheet = archive ? #"<style>.plate{display:none}</style><link rel="stylesheet" href="styles/layout.css"/>"# : ""
  let image = archive ? base + "plate.png" : "data:image/png;base64," + png.base64EncodedString()
  let observations = (1...55).map { "<p>Station " + String($0) + ". Water level recorded.</p>" }.joined()
  let markup = """
    <!DOCTYPE html><html xmlns="http://www.w3.org/1999/xhtml"><head>
    <meta charset="utf-8"/><style>h1{color:#17587e} body{padding:8px} img{width:80px}</style>
    \(sheet)<title>Survey</title></head><body><h1>Coastal atlas</h1>
    <p>Survey of the <em>tidal flats</em>.</p><img class="plate" src="\(image)" alt="Red survey plate"/>
    \(observations)<p>End of transect.</p><script>document.body.append('Publisher script executed')</script></body></html>
    """
  if archive {
    let contents: [String: Any] = [
      "WebMainResource": ["WebResourceURL": base + "index.html", "WebResourceMIMEType": "text/html",
                          "WebResourceTextEncodingName": "UTF-8", "WebResourceFrameName": "", "WebResourceData": Data(markup.utf8)],
      "WebSubresources": [
        ["WebResourceURL": base + "plate.png", "WebResourceMIMEType": "image/png", "WebResourceData": png],
        ["WebResourceURL": base + "styles/layout.css", "WebResourceMIMEType": "text/css",
         "WebResourceData": Data(".plate{display:block}".utf8)]
      ]
    ]
    try PropertyListSerialization.data(fromPropertyList: contents, format: .binary, options: 0).write(to: url)
  } else {
    try markup.write(to: url, atomically: true, encoding: .utf8)
  }
  return url
}

func sampleRichText(in folder: URL) throws -> URL {
  let url = folder.appending(path: "Expedition log.rtf")
  let paragraphs = (1...64).map { #"Observation "# + String($0) + #". Wind from the west.\par"# }.joined(separator: "\n")
  let richText = #"{\rtf1\ansi{\fonttbl{\f0 Helvetica;}}{\colortbl;\red16\green88\blue160;}\f0\fs26\b Expedition log\b0\par Notes from the \i crossing\i0 .\par \cf1 Blue water\cf0 .\par "# + paragraphs + #"\par Landfall reached.}"#
  try richText.write(to: url, atomically: true, encoding: .utf8)
  return url
}

func sampleComic(in folder: URL) throws -> URL {
  let url = folder.appending(path: "Crossings.cbz")
  if FileManager.default.fileExists(atPath: url.path) { try FileManager.default.removeItem(at: url) }
  let archive = try Archive(url: url, accessMode: .create)
  func add(_ path: String, _ data: Data) throws {
    try archive.addEntry(with: path, type: .file, uncompressedSize: Int64(data.count)) { offset, count in
      data.subdata(in: Int(offset)..<min(data.count, Int(offset) + count))
    }
  }
  let xml = "<ComicInfo><Title>Light &amp; Shadow</Title><Writer>Ada Marin</Writer></ComicInfo>"
  try add("Issue/ComicInfo.xml", Data(xml.utf8))
  let format = UIGraphicsImageRendererFormat()
  format.scale = 1
  format.opaque = true
  for (number, label, tint, width) in [(10, "Nightfall", UIColor.black, 300), (2, "Daybreak", UIColor.systemOrange, 400)] {
    let size = CGSize(width: width, height: 500)
    let data = UIGraphicsImageRenderer(size: size, format: format).pngData { context in
      tint.setFill()
      context.fill(CGRect(origin: .zero, size: size))
      (label as NSString).draw(at: CGPoint(x: 22, y: 35),
        withAttributes: [.font: UIFont.boldSystemFont(ofSize: 34), .foregroundColor: UIColor.white])
    }
    try add("Issue/page" + String(number) + ".png", data)
    if number == 2 { try add("__MACOSX/._cover.png", data) }
  }
  return url
}

func sampleFictionBook(in folder: URL, compressed: Bool) throws -> URL {
  let xml = """
  <?xml version="1.0" encoding="utf-8"?>
  <FictionBook xmlns="http://www.gribuser.ru/xml/fictionbook/2.0" xmlns:art="http://www.w3.org/1999/xlink">
  <description><title-info><book-title>Atlas &amp; Tide</book-title>
  <author><first-name>Ada</first-name><last-name>Marin</last-name></author></title-info></description>
  <body><section id="voyage"><title><p>Departure</p></title><p>The voyage begins.</p>
  <section id="soundings"><title><p>Soundings</p></title><p>Depth at <emphasis>high tide</emphasis>.</p></section>
  <p>Back on deck.</p></section>
  <section id="landfall"><title><p>Landfall</p></title><p>Harbour lights.</p><image art:href="#plate/one"/></section></body>
  <binary content-type="image/png" id="plate/one">iVBORw0KGgoAAAANSUhEUgAAAFAAAAAoCAIAAADmAupWAAAASklEQVR4nO3PAQkAMAzAsKmYf2mXchmHPlABzZzdr5rnB8DAwMDAwMDfBFwPuB5wPeB6wPWA6wHXA64HXA+4HnA94HrA9YDrAde7q84WxGYdVjIAAAAASUVORK5CYII=</binary></FictionBook>
  """
  if compressed {
    let url = folder.appending(path: "Voyage.FB2.ZIP")
    let archive = try Archive(url: url, accessMode: .create)
    let bytes = Data(xml.utf8)
    try archive.addEntry(with: "books/Voyage.fb2", type: .file, uncompressedSize: Int64(bytes.count)) { offset, size in
      bytes.subdata(in: Int(offset)..<min(bytes.count, Int(offset) + size))
    }
    return url
  }
  let url = folder.appending(path: "Voyage.fb2")
  try xml.write(to: url, atomically: true, encoding: .utf8)
  return url
}

func sampleTextBook(_ format: MobileBookFormat, in folder: URL) throws -> URL {
  let markdown = format == .markdown
  let title = markdown ? "Field journal" : "Study journal"
  let url = folder.appending(path: title + (markdown ? ".Markdown" : ".TEXT"))
  let body = (1...50).map { "Observation "+String($0)+". Record the evidence in your own words." }.joined(separator: "\r\n\r\n")
  let text = markdown
    ? "# Field journal\r\n\r\n" + body + "\r\n\r\n```\r\n# Sample code\r\n```\r\n## Recall\r\nReview the observations."
    : "Chapter I\r\n\r\n" + body + "\r\n\r\nChapter II\r\nReview the observations."
  try text.write(to: url, atomically: true, encoding: markdown ? .utf8 : .utf16)
  return url
}

func sampleEPUB(in folder: URL) throws -> URL {
  let url = folder.appending(path: "Sample.epub")
  let archive = try Archive(url: url, accessMode: .create)
  func bytes(_ name: String, _ data: Data) throws {
    try archive.addEntry(with: name, type: .file, uncompressedSize: Int64(data.count)) { offset, size in
      data.subdata(in: Int(offset)..<min(data.count, Int(offset) + size))
    }
  }
  func add(_ name: String, _ text: String) throws { try bytes(name, Data(text.utf8)) }
  try add("mimetype", "application/epub+zip")
  try add("META-INF/container.xml", "<container><rootfiles><rootfile full-path='book.opf'/></rootfiles></container>")
  try add("book.opf", """
  <package xmlns="http://www.idpf.org/2007/opf" xmlns:dc="http://purl.org/dc/elements/1.1/">
  <metadata><dc:title>Field notes</dc:title><dc:creator>Sample author</dc:creator></metadata>
  <manifest><item id="b" href="end.xhtml"/><item id="a" href="start.xhtml"/>
  <item id="nav" properties="nav" href="nav.xhtml"/></manifest>
  <spine><itemref idref="a"/><itemref idref="b"/></spine></package>
  """)
  try add("nav.xhtml", "<nav><a href='start.xhtml'>Field notes</a><a href='end.xhtml'>Recall</a></nav>")
  let paragraphs = (1...50).map { "<p>Observation \($0). Record the evidence in your own words.</p>" }.joined()
  try add("start.xhtml", """
  <html xmlns="http://www.w3.org/1999/xhtml"><head><title>Field notes</title></head>
  <body><h1>Field notes</h1>\(paragraphs)</body></html>
  """)
  try add("art.svg", "<svg xmlns='http://www.w3.org/2000/svg' width='120' height='80'><rect width='120' height='80' fill='red'/></svg>")
  try add("end.xhtml", """
  <html xmlns="http://www.w3.org/1999/xhtml"><body><h1>Active recall</h1>
  <img src="art.svg" alt="Illustration"/>
  <script>document.body.textContent = 'Publisher script ran';</script></body></html>
  """)
  return url
}
#endif

// Carry the actual layout with the PDF across library moves and device
// transfers. A global preference only supplies the next import default.
extension TypographyOptions {
  var editionKeyword: String {
    "MarginGraph/\(fontSize)/\(lineSpacing)/\(fontStyle.rawValue)"
  }

  static func edition(at url: URL) -> Self? {
    guard let attributes = PDFDocument(url: url)?.documentAttributes,
          let keywords = attributes[PDFDocumentAttribute.keywordsAttribute] as? [String],
          let key = keywords.first(where: { $0.hasPrefix("MarginGraph/") }) else { return nil }
    let fields = key.split(separator: "/")
    guard fields.count == 4, let size = Double(fields[1]), size.isFinite,
          let spacing = Double(fields[2]), spacing.isFinite,
          let style = FontStyle(rawValue: String(fields[3])) else { return nil }
    return Self(fontSize: size, lineSpacing: spacing, fontStyle: style)
  }
}

extension MobileEBook {
  static let importTypes: [UTType] = {
    var types: [UTType] = [.pdf, .epub, .movie, .audio, .plainText, .rtf, .html, .webArchive, .zip]
      + ["md", "markdown", "text", "fb2", "zfb2", "cbz", "xhtml", "docx"].compactMap { UTType(filenameExtension: $0) }
    // Some devices declare FictionBook as public.content only. Keep both
    // that identifier and the file type returned by the public.data lookup.
    if let fb2 = UTType("org.fictionbook.fb2"), !types.contains(fb2) { types.append(fb2) }
    return types
  }()

  static func hash(_ url: URL) throws -> String {
    let file = try FileHandle(forReadingFrom: url)
    defer { try? file.close() }
    var digest = Insecure.MD5()
    while let bytes = try file.read(upToCount: 1024 * 1024), !bytes.isEmpty {
      try Task.checkCancellation()
      digest.update(data: bytes)
    }
    return digest.finalize().map { String(format: "%02x", $0) }.joined()
  }
}

extension Document {
  var isSourceEPUB: Bool { documentType == "epub" && filePath == id.uuidString + ".epub" }
}

extension Library {
  // Earlier downloads stored the original archive under a PDF revision name.
  static func isDisguisedEPUB(_ book: Document, at url: URL) -> Bool {
    guard book.documentType == "epub", book.ownsPDF(book.filePath),
          let handle = try? FileHandle(forReadingFrom: url) else { return false }
    defer { try? handle.close() }
    return (try? handle.read(upToCount: 4)) == Data([0x50, 0x4b, 3, 4])
  }

  func prepareCloudEPUB(_ book: Document, db: Database) async throws -> Document {
    let original = ebookSource(book)
    let previous = source(book)
    var updated = book
    updated.filePath = original.lastPathComponent
    let pdf = source(updated)
    let fm = FileManager.default
    if !book.isSourceEPUB {
      guard Self.isDisguisedEPUB(book, at: previous) else { throw CloudError.changed }
      if fm.fileExists(atPath: original.path) {
        guard fm.contentsEqual(atPath: original.path, andPath: previous.path) else { throw CloudError.changed }
      } else {
        try Self.copyFile(previous, to: original)
      }
    }
    let options = TypographyPreferences.shared.options(forDocumentMD5: book.md5)
    let edition = try await prepareLayout(updated, options: options)
    try Task.checkCancellation()
    try db.transaction(immediate: true) {
      guard let current = try db.getDocument(id: book.id), current.md5 == book.md5,
            current.filePath == book.filePath, fm.fileExists(atPath: original.path) else { throw CloudError.changed }
      // Publish only a complete, validated PDF. Preserve the source's cloud page metadata.
      if !fm.fileExists(atPath: pdf.path) {
        try fm.moveItem(at: edition.url, to: pdf)
      } else if (PDFDocument(url: pdf)?.pageCount ?? 0) == 0 {
        _ = try fm.replaceItemAt(pdf, withItemAt: edition.url)
      }
      if !book.isSourceEPUB {
        try db.withStatement("UPDATE documents SET file_path = ? WHERE id = ?") { row in
          db.bind(updated.filePath, to: 1, in: row)
          db.bind(book.id.uuidString, to: 2, in: row)
          try db.requireDone(row)
        }
      }
    }
    if !book.isSourceEPUB { try? fm.removeItem(at: previous) }
    return updated
  }

  func ebookSource(_ book: Document, in directory: URL? = nil, attaching input: URL? = nil) -> URL {
    let base = (directory ?? root).appending(path: book.id.uuidString)
    let format = MobileBookFormat(rawValue: book.documentType)
    let variants: [String]
    switch format {
    case .fb2: variants = ["zfb2"]
    case .html: variants = ["xhtml", "webarchive", "htm"]
    default: variants = []
    }
    let primary = format?.fileExtension ?? "epub"
    let supported = [primary] + variants
    for suffix in supported {
      let existing = base.appendingPathExtension(suffix)
      if FileManager.default.fileExists(atPath: existing.path) { return existing }
    }
    let incoming = input.map(FictionBookPublication.sourceExtension) ?? primary
    return base.appendingPathExtension(supported.contains(incoming) ? incoming : primary)
  }

  func hasEBook(_ book: Document) -> Bool {
    MobileBookFormat(rawValue: book.documentType) != nil && FileManager.default.fileExists(atPath: ebookSource(book).path)
  }

  func canReflow(_ book: Document) -> Bool {
    book.documentType != MobileBookFormat.comic.rawValue && hasEBook(book)
  }

  func importEBook(_ input: URL, format: MobileBookFormat, title: String, db: Database, topic: UUID?, folder: UUID?) async throws -> Document {
    let hash = try MobileEBook.hash(input)
    var match = try db.getDocumentByMD5(md5: hash)
    // Native packages use a sampled hash. Verify the entire original before reusing that identity.
    if match == nil, format == .epub,
       let native = try db.getDocumentByMD5(md5: MarginPackageExporter.nativeBookHash(url: input)),
       native.documentType == "epub",
       FileManager.default.contentsEqual(atPath: input.path, andPath: ebookSource(native).path) {
      match = native
    }
    if let existing = match {
      // A Mac transfer may already contain the exact pagination used by
      // its highlights. Reattach the original without regenerating pages.
      guard FileManager.default.fileExists(atPath: source(existing).path) else {
        throw BookError("Locate the original rendered PDF before attaching this ebook.")
      }
      guard existing.documentType == format.rawValue else {
        throw BookError("A document with these contents is already in the library in another format.")
      }
      let original = ebookSource(existing, attaching: input)
      let install = !FileManager.default.fileExists(atPath: original.path)
      if install { try Self.copyFile(input, to: original) }
      do {
        try db.transaction { try attach(existing, db: db, topic: topic, createNotebook: true) }
      } catch {
        if install { try? FileManager.default.removeItem(at: original) }
        throw error
      }
      return existing
    }
    let output = root.appending(path: UUID().uuidString + ".pdf")
    defer { try? FileManager.default.removeItem(at: output) }
    let options = TypographyPreferences.shared.options(forDocumentMD5: hash)
    let name = try await MobileEBook.convert(input, to: output, title: title, options: options)
    return try installEdition(input, format: format, pdf: output, title: name, hash: hash, db: db, topic: topic, folder: folder)
  }

  private func installEdition(_ input: URL, format: MobileBookFormat, pdf: URL, title: String, hash: String, db: Database,
                              topic: UUID?, folder: UUID?, copying prior: Document? = nil) throws -> Document {
    guard let count = PDFDocument(url: pdf)?.pageCount, count > 0 else { throw BookError("Empty ebook PDF.") }
    var book = Document(title: title, filePath: "", md5: hash, totalPages: count, documentType: format.rawValue, folderId: folder)
    book.filePath = book.originalPDFName
    let original = ebookSource(book, attaching: input)
    let destination = source(book)
    try Self.copyFile(input, to: original)
    var installedPDF = false
    do {
      if prior == nil { try FileManager.default.moveItem(at: pdf, to: destination) }
      else { try Self.copyFile(pdf, to: destination) }
      installedPDF = true
      try db.transaction(immediate: true) {
        if let prior {
          guard let current = try db.getDocument(id: prior.id), current.filePath == prior.filePath,
                current.md5 == prior.md5, current.folderId == prior.folderId else {
            throw BookError("This book changed. Reopen Reading Appearance before saving a copy.")
          }
        }
        if let topic, try db.getTopic(id: topic) == nil {
          throw BookError("The destination notebook is no longer available.")
        }
        guard try db.getDocumentByMD5(md5: hash) == nil else { throw BookError("This edition is already in the library.") }
        if let folder, try !db.allFolders().contains(where: { $0.id == folder }) {
          throw BookError("The destination folder is no longer available.")
        }
        try db.insertDocument(book, deduplicateByTitle: false)
        try attach(book, db: db, topic: topic, createNotebook: true)
      }
      return book
    } catch {
      try? FileManager.default.removeItem(at: original)
      if installedPDF { try? FileManager.default.removeItem(at: destination) }
      throw error
    }
  }

  // Reflow changes page coordinates. Never move an existing excerpt,
  // bookmark, drawing or replacement history onto different text.
  func needsSeparateEdition(_ book: Document, db: Database) throws -> Bool {
    guard let format = MobileBookFormat(rawValue: book.documentType), let pdf = PDFDocument(url: source(book)),
          pdf.documentAttributes?[PDFDocumentAttribute.creatorAttribute] as? String == format.creator,
          try db.cardsForDocument(md5: book.md5).isEmpty,
          try db.getBookmarks(for: book.md5).isEmpty,
          try otherVersions(book, db: db).isEmpty else { return true }
    return (0..<pdf.pageCount).contains { index in
      guard let page = pdf.page(at: index) else { return true }
      return page.annotations.contains { $0.type != "Link" }
    }
  }

  func reflow(_ book: Document, options: TypographyOptions, separate: Bool, topic: UUID, db: Database) async throws -> Document {
    let edition = try await prepareLayout(book, options: options)
    return try saveLayout(edition, separate: separate, topic: topic, db: db)
  }

  func prepareLayout(_ book: Document, options: TypographyOptions) async throws -> PreparedBookLayout {
    guard let format = MobileBookFormat(rawValue: book.documentType), format != .comic else { throw BookError("This document has fixed pages.") }
    let output = URL.temporaryDirectory.appending(path: UUID().uuidString + ".pdf")
    do {
      _ = try await MobileEBook.convert(ebookSource(book), to: output, title: book.title, options: options)
      try Task.checkCancellation()
      return try PreparedBookLayout(book: book, url: output, options: options)
    } catch {
      try? FileManager.default.removeItem(at: output)
      throw error
    }
  }

  func saveLayout(_ edition: PreparedBookLayout, separate: Bool, topic: UUID, db: Database) throws -> Document {
    let book = edition.book
    guard let format = MobileBookFormat(rawValue: book.documentType) else { throw BookError("Unknown ebook format.") }
    let original = ebookSource(book)
    let options = edition.options
    let output = edition.url
    if separate {
      return try installEdition(original, format: format, pdf: output, title: book.title + " · " + String(Int(options.fontSize)) + " pt",
                                hash: MobileEBook.hash(output), db: db, topic: topic, folder: book.folderId, copying: book)
    }
    let count = edition.document.pageCount
    let destination = root.appending(path: book.id.uuidString + "-" + UUID().uuidString + ".pdf")
    // Keep the preview usable if revalidation or the database write fails.
    var installed = false
    defer { if !installed { try? FileManager.default.removeItem(at: destination) } }
    try Self.copyFile(output, to: destination)
    let updated = try db.transaction(immediate: true) {
      guard var current = try db.getDocument(id: book.id), current.filePath == book.filePath,
            current.md5 == book.md5, try !needsSeparateEdition(current, db: db) else {
        throw BookError("This book changed. Reopen Reading Appearance to keep the existing pages.")
      }
      let progress = Double(current.lastPageIndex) / Double(max(1, current.totalPages - 1))
      current.lastPageIndex = min(count - 1, max(0, Int((progress * Double(count - 1)).rounded())))
      current.lastPageOffsetY = 0
      current.filePath = destination.lastPathComponent
      current.totalPages = count
      try db.withStatement("UPDATE documents SET file_path = ?, total_pages = ? WHERE id = ?") { statement in
        db.bind(current.filePath, to: 1, in: statement)
        db.bind(count, to: 2, in: statement)
        db.bind(current.id.uuidString, to: 3, in: statement)
        try db.requireDone(statement)
      }
      try db.updateDocumentPosition(md5: current.md5, pageIndex: current.lastPageIndex, pageOffsetY: 0)
      return current
    }
    installed = true
    try? FileManager.default.removeItem(at: source(book))
    return updated
  }
}

final class PreparedBookLayout {
  let book: Document
  let url: URL
  let options: TypographyOptions
  let document: PDFDocument

  init(book: Document, url: URL, options: TypographyOptions) throws {
    guard let pdf = PDFDocument(url: url), pdf.pageCount > 0 else { throw BookError("Empty ebook PDF.") }
    self.book = book
    self.url = url
    self.options = options
    document = pdf
  }

  deinit { try? FileManager.default.removeItem(at: url) }
}

struct BookReadingPosition {
  var progress: CGFloat = 0
  var offset: CGFloat = 0

  init() {}
  init(view: PDFView, index: Int) {
    guard let pdf = view.document, let page = pdf.page(at: index) else { return }
    progress = CGFloat(index) / CGFloat(max(1, pdf.pageCount - 1))
    let bounds = page.bounds(for: view.displayBox)
    let y = view.convert(view.bounds.origin, to: page).y
    if bounds.height > 0, y.isFinite { offset = min(1, max(0, (bounds.maxY - y) / bounds.height)) }
  }

  func destination(in pdf: PDFDocument) -> PDFDestination? {
    guard let page = pdf.page(at: Int((progress * CGFloat(max(0, pdf.pageCount - 1))).rounded())) else { return nil }
    let bounds = page.bounds(for: .cropBox)
    return PDFDestination(page: page, at: CGPoint(x: bounds.minX, y: bounds.maxY - offset * bounds.height))
  }
}

struct BookLayoutPreview: UIViewRepresentable {
  let edition: PreparedBookLayout
  let original: PDFView
  let position: BookReadingPosition

  func makeUIView(context: Context) -> PDFView {
    let view = PDFView()
    view.isUserInteractionEnabled = false
    view.displayMode = original.displayMode
    view.displayDirection = original.displayDirection
    view.displaysPageBreaks = original.displaysPageBreaks
    view.pageBreakMargins = original.pageBreakMargins
    view.pageShadowsEnabled = original.pageShadowsEnabled
    view.backgroundColor = original.backgroundColor
    return view
  }

  func updateUIView(_ view: PDFView, context: Context) {
    guard view.document !== edition.document else { return }
    view.document = edition.document
    view.autoScales = true
    let document = edition.document
    DispatchQueue.main.async {
      guard view.document === document, let destination = position.destination(in: document) else { return }
      view.layoutIfNeeded()
      view.go(to: destination)
    }
  }
}

struct ReadingAppearance: View {
  let library: Library
  let book: Document
  let topic: UUID
  let db: Database
  let maxHeight: CGFloat
  @Binding var preview: PreparedBookLayout?
  @Binding var rendering: Task<Void, Never>?
  let cancel: () -> Void
  let changed: (Document) -> Void

  @State private var options = TypographyOptions.default
  @State private var original = TypographyOptions.default
  @State private var separate: Bool?
  @State private var pending: TypographyOptions?
  @State private var saving = false
  @State private var error: String?
  @State private var height: CGFloat = 340

  var body: some View {
    ScrollView {
      VStack(alignment: .leading, spacing: 10) {
        TypographyHeader {
          options = .default
          requestPreview(.default)
        }.disabled(saving)
        Divider()
        TypographyControls(options: $options, triggerApply: requestPreview).disabled(saving)
        if separate == true {
          Text("Save a copy to keep existing notes and bookmarks on their original pages.")
            .font(.caption).foregroundStyle(.secondary)
        }
        if let error { Text(error).font(.caption).foregroundStyle(.red) }
        HStack {
          if pending != nil {
            ProgressView().controlSize(.small).accessibilityLabel("Preparing pages")
          } else if let preview {
            Text("Preview · " + String(preview.document.pageCount) + (preview.document.pageCount == 1 ? " page" : " pages"))
              .font(.caption2).foregroundStyle(.secondary).accessibilityIdentifier("appearance.preview")
          }
          Spacer(minLength: 2)
          Button("Cancel", action: cancel)
          Button(separate == true ? "Save Copy" : "Apply", action: apply)
            .buttonStyle(.borderedProminent).disabled(separate == nil || saving)
        }.font(.subheadline).buttonStyle(.bordered)
      }
      .padding(.horizontal, 14).padding(.bottom, 12)
      .onGeometryChange(for: CGFloat.self, of: { $0.size.height }) { height = $0 }
    }
    .scrollBounceBehavior(.basedOnSize)
    .frame(height: min(height, maxHeight))
    .task {
      original = TypographyOptions.edition(at: library.source(book))
        ?? TypographyPreferences.shared.options(forDocumentMD5: book.md5)
      options = original
      do { separate = try await Task.detached { [library, book, db] in try library.needsSeparateEdition(book, db: db) }.value }
      catch { self.error = error.localizedDescription }
    }
    .onDisappear { rendering?.cancel() }
  }

  private func requestPreview(_ requested: TypographyOptions) {
    guard pending != requested else { return }
    rendering?.cancel()
    pending = nil
    error = nil
    if requested == original && !saving { preview = nil; return }
    if preview?.options == requested { return }
    pending = requested
    rendering = Task { @MainActor in
      do {
        try await Task.sleep(for: .milliseconds(250))
        let edition = try await library.prepareLayout(book, options: requested)
        try Task.checkCancellation()
        preview = edition
        pending = nil
        if saving { save(edition) }
      } catch {
        guard !Task.isCancelled else { return }
        pending = nil
        saving = false
        self.error = error.localizedDescription
      }
    }
  }

  private func apply() {
    guard !saving, separate != nil else { return }
    if let preview, preview.options == options { save(preview); return }
    if options == original && separate == false { cancel(); return }
    saving = true
    requestPreview(options)
  }

  private func save(_ edition: PreparedBookLayout) {
    guard let separate else { return }
    do {
      let updated = try library.saveLayout(edition, separate: separate, topic: topic, db: db)
      if !CommandLine.arguments.contains("-isolatedStudyTest") {
        TypographyPreferences.shared.setOptions(edition.options, forDocumentMD5: updated.md5)
      }
      changed(updated)
    } catch {
      saving = false
      self.error = error.localizedDescription
    }
  }
}
