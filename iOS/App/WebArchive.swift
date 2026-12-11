import Foundation
@preconcurrency import WebKit

/// Serve the saved response bytes at their original relative paths. A missing
/// resource fails locally, including when the page originally used HTTPS.
final class SavedWebPage: NSObject, WKURLSchemeHandler {
  nonisolated static let prefix = "mg-archive-"
  nonisolated static let protocols = ["http", "https", "file"]
  let entry: URL
  private let resources: [URL: Resource]

  private struct Resource: Decodable {
    let url: String
    let mime: String
    let encoding: String?
    let data: Data

    enum CodingKeys: String, CodingKey {
      case url = "WebResourceURL", mime = "WebResourceMIMEType"
      case encoding = "WebResourceTextEncodingName", data = "WebResourceData"
    }
  }

  private struct Archive: Decodable {
    let main: Resource
    let subresources: [Resource]?

    enum CodingKeys: String, CodingKey {
      case main = "WebMainResource", subresources = "WebSubresources"
    }
  }

  nonisolated init(_ file: URL) throws {
    let archive = try PropertyListDecoder().decode(Archive.self, from: Data(contentsOf: file, options: .mappedIfSafe))
    let main = archive.main
    guard ["text/html", "application/xhtml+xml"].contains(main.mime.lowercased()),
          let start = Self.address(main.url) else {
      throw EPUBPublication.Invalid("This web archive does not contain an HTML page.")
    }
    entry = start
    var contents: [URL: Resource] = [:]
    for item in archive.subresources ?? [] {
      if let address = Self.address(item.url) { contents[address] = item }
    }
    contents[start] = main
    resources = contents
  }

  private nonisolated static func address(_ url: String) -> URL? {
    guard var parts = URLComponents(string: url),
          let scheme = parts.scheme?.lowercased(), protocols.contains(scheme) else { return nil }
    parts.scheme = prefix + scheme
    parts.fragment = nil
    return parts.url
  }

  // Relative URLs resolve against the local replica. Map absolute URLs in
  // resource attributes as well. Keep ordinary hyperlinks usable in the PDF.
  static let resourceScript = #"""
    const local = url => url.replace(/^(https?|file):/i, (_, scheme) => 'mg-archive-' + scheme.toLowerCase() + ':');
    const remote = url => url.replace(/^mg-archive-(https?|file):/i, '$1:');
    for (const base of document.querySelectorAll('base[href]')) base.href = local(base.href);
    for (const element of document.querySelectorAll('[src], [poster], link[href], image, use')) {
      for (const attr of ['src', 'poster', 'href', 'xlink:href']) {
        const value = element.getAttribute(attr);
        if (value && local(value) !== value) element.setAttribute(attr, local(value));
      }
    }
    for (const element of document.querySelectorAll('[srcset]')) {
      const value = element.getAttribute('srcset');
      element.setAttribute('srcset', value.replace(/(^|,\s*|\s+)((?:https?|file):)/gi, (_, before, scheme) => before + local(scheme)));
    }
    for (const element of document.querySelectorAll('a[href]')) {
      if (!element.getAttribute('href').startsWith('#') && typeof element.href === 'string') element.href = remote(element.href);
    }
    const localCSS = css => css.replace(/(url\(\s*['"]?|@import\s+['"])((?:https?|file):)/gi,
      (_, start, scheme) => start + local(scheme));
    for (const el of document.querySelectorAll('style')) {
      const css = localCSS(el.textContent);
      if (el.textContent !== css) el.textContent = css;
    }
    for (const el of document.querySelectorAll('[style]')) {
      const css = localCSS(el.getAttribute('style'));
      if (el.getAttribute('style') !== css) el.setAttribute('style', css);
    }
    for (const element of document.querySelectorAll('img[loading="lazy"]')) element.loading = 'eager';
    """#

  func webView(_ webView: WKWebView, start task: WKURLSchemeTask) {
    guard let url = task.request.url, let item = resources[url] else {
      task.didFailWithError(URLError(.resourceUnavailable))
      return
    }
    var data = item.data
    var encoding = item.encoding
    // Stylesheet-relative references keep working against the mirrored URL.
    // Style blocks and style attributes in the main document can also contain
    // absolute url() references, so normalize those in the isolated DOM.
    if item.mime.lowercased() == "text/css" {
      let charset = item.encoding.map { CFStringConvertIANACharSetNameToEncoding($0 as CFString) } ?? kCFStringEncodingInvalidId
      let stringEncoding = charset == kCFStringEncodingInvalidId ? String.Encoding.utf8
        : String.Encoding(rawValue: CFStringConvertEncodingToNSStringEncoding(charset))
      if let style = String(data: data, encoding: stringEncoding) {
        data = Data(Self.localCSS(style).utf8)
        encoding = "UTF-8"
      }
    }
    task.didReceive(URLResponse(url: url, mimeType: item.mime, expectedContentLength: data.count, textEncodingName: encoding))
    task.didReceive(data)
    task.didFinish()
  }

  private static func localCSS(_ text: String) -> String {
    text.replacingOccurrences(of: #"(?i)(url\(\s*['"]?|@import\s+['"])(https?|file):"#,
                              with: "$1" + prefix + "$2:", options: .regularExpression)
  }

  func webView(_ webView: WKWebView, stop task: WKURLSchemeTask) {}
}
