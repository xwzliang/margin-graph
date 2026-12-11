#if canImport(UIKit)
import UIKit

// Desktop comments are ordered fragments within the searchable plain text.
// Keep the original bytes unless the user actually changes the formatted draft.
enum FormattedNote {
  static let unsupported = DatabaseError.open(
    "This note contains formatting that needs the Mac editor. Its original data is preserved.")

  static func containsTable(_ comment: RichNoteComment) -> Bool {
    comment.rtf.range(of: Data(#"\trowd"#.utf8)) != nil
  }

  // UIKit reads Mac TextKit table paragraphs. Check the cell boundaries
  // before enabling edits because the RTF reader can silently drop malformed rows.
  private static let tableControls = try! NSRegularExpression(
    pattern: #"\\(?:trowd|cellx-?\d+|cell|row|clmgf|clmrg|clvmgf|clvmrg|nestcell|nestrow)(?![A-Za-z0-9])"#)
  private static func shape(_ raw: String) -> [String] {
    let text = raw as NSString
    return tableControls.matches(in: raw, range: NSRange(location: 0, length: text.length)).map { match in
      let control = text.substring(with: match.range)
      return control.hasPrefix(#"\cellx"#) ? #"\cellx"# : control
    }
  }

  static func decode(_ text: String, _ comments: [RichNoteComment]) throws -> NSAttributedString {
    let plain: [NSAttributedString.Key: Any] = [
      .font: UIFont.preferredFont(forTextStyle: .body), .foregroundColor: UIColor.black,
    ]
    let result = NSMutableAttributedString(string: "")
    let table = comments.contains(where: containsTable)
    var options: [NSAttributedString.DocumentReadingOptionKey: Any] = [.documentType: NSAttributedString.DocumentType.rtf]
    if table { options[.targetTextScaling] = NSTextScalingType.standard.rawValue }
    var start = text.startIndex
    for comment in comments {
      let hasTable = containsTable(comment)
      guard !comment.text.isEmpty,
        let range = text.range(of: comment.text, range: start..<text.endIndex),
        comment.rtf.starts(with: Data("{\\rtf".utf8)),
        let raw = String(data: comment.rtf, encoding: .isoLatin1),
        (hasTable || raw.range(of: #"\\(?:intbl|cellx)"#, options: .regularExpression) == nil),
        raw.range(
          of:
            #"\\(?:pict|object|shp|field|footnote|annotation|listtable|pntext|bin)\b|\\bin\d"#,
          options: [.regularExpression, .caseInsensitive]) == nil,
        let rich = try? NSAttributedString(
          data: comment.rtf,
          options: options, documentAttributes: nil),
        rich.string == comment.text || (hasTable && rich.string == comment.text + "\n")
      else { throw unsupported }
      if hasTable {
        let layout = shape(raw)
        guard layout.contains(#"\cell"#), layout.contains(#"\row"#),
              let output = try? rich.data(from: NSRange(location: 0, length: rich.length),
                                          documentAttributes: [.documentType: NSAttributedString.DocumentType.rtf]),
              let serialized = String(data: output, encoding: .isoLatin1), shape(serialized) == layout
        else { throw unsupported }
      }
      result.append(
        NSAttributedString(string: String(text[start..<range.lowerBound]), attributes: plain))
      result.append(rich)
      start = range.upperBound
      // Some legacy fragments omit the final table paragraph break from
      // their searchable text. Reuse a separator already present in the note.
      if rich.string != comment.text, start < text.endIndex, text[start] == "\n" {
        start = text.index(after: start)
      }
    }
    result.append(NSAttributedString(string: String(text[start...]), attributes: plain))
    return result
  }

  static func encode(_ value: NSAttributedString, standardScaling: Bool = false) throws -> [RichNoteComment]? {
    guard value.length > 0 else { return nil }
    let range = NSRange(location: 0, length: value.length)
    var attachment = false
    value.enumerateAttribute(.attachment, in: range) { item, _, stop in
      if item != nil {
        attachment = true
        stop.pointee = true
      }
    }
    guard !attachment else {
      throw DatabaseError.open(
        "Remove pasted attachments before saving. Use image excerpts for pictures.")
    }
    var attributes: [NSAttributedString.DocumentAttributeKey: Any] = [.documentType: NSAttributedString.DocumentType.rtf]
    if standardScaling { attributes[.textScaling] = NSTextScalingType.standard.rawValue }
    let data = try value.data(from: range, documentAttributes: attributes)
    let comments = [RichNoteComment(text: value.string, rtf: data)]
    _ = try decode(value.string, comments)
    return comments
  }
}

private extension UIColor {
  func isGray(_ level: CGFloat) -> Bool {
    var r: CGFloat = 0, g: CGFloat = 0, b: CGFloat = 0, alpha: CGFloat = 0
    return getRed(&r, green: &g, blue: &b, alpha: &alpha)
      && r == level && g == level && b == level && alpha == 1
  }
}

enum MobileNoteText {
  static func preview(_ text: String, comments: [RichNoteComment], compact: Bool, mapLinks: Bool = false) -> NSAttributedString? {
    guard !Task.isCancelled, let decoded = try? FormattedNote.decode(text, comments)
    else { return nil }
    let isTable = comments.contains(where: FormattedNote.containsTable)
    let value = NSMutableAttributedString(attributedString: decoded)
    let range = NSRange(location: 0, length: value.length)
    // Keep explicit ink and paper together on dark cards. Ordinary black text
    // on white can inherit the surrounding adaptive foreground and background.
    decoded.enumerateAttributes(in: range) { attrs, run, _ in
      let ink = attrs[.foregroundColor] as? UIColor ?? .black
      let paper = attrs[.backgroundColor] as? UIColor ?? .white
      if ink.isGray(0), paper.isGray(1) {
        value.removeAttribute(.foregroundColor, range: run)
        value.removeAttribute(.backgroundColor, range: run)
      } else {
        value.addAttributes([.foregroundColor: ink, .backgroundColor: paper], range: run)
      }
    }
    if compact {
      decoded.enumerateAttribute(.font, in: range) { font, run, _ in
        if let font = font as? UIFont {
          let size = mapLinks && isTable ? max(10, font.pointSize * 0.55) : UIFont.preferredFont(forTextStyle: .caption1).pointSize
          value.addAttribute(.font, value: font.withSize(size), range: run)
        }
      }
    }
    // Replace from the end after styling so all UTF-16 ranges still refer to the original.
    for reference in NoteTextLinks.references(in: decoded.string).reversed() {
      value.replaceCharacters(in: reference.range, with: reference.label)
      if mapLinks {
        let label = NSRange(location: reference.range.location, length: (reference.label as NSString).length)
        value.addAttributes([.link: DeepLinkHandler.url(forCard: reference.target),
                             .foregroundColor: UIColor.systemBlue,
                             .underlineStyle: NSUnderlineStyle.single.rawValue], range: label)
      }
    }
    return value
  }
}

extension MobileNoteText {
  private final class Measurement {
    let notes: String
    let comments: [RichNoteComment]
    let width: CGFloat
    let height: CGFloat

    init(_ card: NoteCard, comments: [RichNoteComment], width: CGFloat, height: CGFloat) {
      notes = card.notesText
      self.comments = comments
      self.width = width
      self.height = height
    }
  }

  private static let measurements: NSCache<NSUUID, Measurement> = {
    let cache = NSCache<NSUUID, Measurement>()
    cache.countLimit = 1024
    return cache
  }()

  static func tableHeight(for card: NoteCard, width: CGFloat) -> CGFloat? {
    guard let comments = card.richComments, !comments.isEmpty else { return nil }
    let key = card.id as NSUUID
    if let cached = measurements.object(forKey: key), cached.width == width, cached.notes == card.notesText,
       cached.comments == comments { return cached.height }
    guard comments.contains(where: FormattedNote.containsTable),
          let text = preview(card.notesText, comments: comments, compact: true, mapLinks: true) else { return nil }
    let storage = NSTextStorage(attributedString: text)
    let layout = NSLayoutManager()
    let container = NSTextContainer(size: CGSize(width: width, height: .greatestFiniteMagnitude))
    container.lineFragmentPadding = 0
    storage.addLayoutManager(layout)
    layout.addTextContainer(container)
    layout.ensureLayout(for: container)
    let height = ceil(layout.usedRect(for: container).height)
    measurements.setObject(Measurement(card, comments: comments, width: width, height: height), forKey: key)
    return height
  }
}
#endif
