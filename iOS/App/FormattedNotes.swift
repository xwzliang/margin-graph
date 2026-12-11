import SwiftUI
import UIKit

// Desktop comments are ordered fragments within the searchable plain text.
// Keep the original bytes unless the user actually changes the formatted draft.
enum FormattedNote {
  static let unsupported = DatabaseError.open(
    "This note contains formatting that needs the Mac editor. Its original data is preserved.")

  static func decode(_ text: String, _ comments: [RichNoteComment]) throws -> NSAttributedString {
    let plain: [NSAttributedString.Key: Any] = [
      .font: UIFont.preferredFont(forTextStyle: .body), .foregroundColor: UIColor.black,
    ]
    let result = NSMutableAttributedString(string: "")
    var start = text.startIndex
    for comment in comments {
      guard !comment.text.isEmpty,
        let range = text.range(of: comment.text, range: start..<text.endIndex),
        comment.rtf.starts(with: Data("{\\rtf".utf8)),
        let raw = String(data: comment.rtf, encoding: .isoLatin1),
        raw.range(
          of:
            #"\\(?:trowd|intbl|cellx|pict|object|shp|field|footnote|annotation|listtable|pntext|bin)\b|\\(?:cellx|bin)\d"#,
          options: [.regularExpression, .caseInsensitive]) == nil,
        let rich = try? NSAttributedString(
          data: comment.rtf,
          options: [.documentType: NSAttributedString.DocumentType.rtf], documentAttributes: nil),
        rich.string == comment.text
      else { throw unsupported }
      result.append(
        NSAttributedString(string: String(text[start..<range.lowerBound]), attributes: plain))
      result.append(rich)
      start = range.upperBound
    }
    result.append(NSAttributedString(string: String(text[start...]), attributes: plain))
    return result
  }

  static func encode(_ value: NSAttributedString) throws -> [RichNoteComment]? {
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
    let data = try value.data(
      from: range, documentAttributes: [.documentType: NSAttributedString.DocumentType.rtf])
    let comments = [RichNoteComment(text: value.string, rtf: data)]
    _ = try decode(value.string, comments)
    return comments
  }
}

struct NotePreview: View {
  let card: NoteCard
  var compact = false
  var mapLinks = false
  @State private var styled: AttributedString?
  var body: some View {
    Group {
      if let styled { Text(styled) }
      else if mapLinks { Text(NoteTextLinks.attributed(card.notesText)) }
      else { Text(NoteTextLinks.displayText(card.notesText)) }
    }
    .task(id: Content(text: card.notesText, comments: card.richComments, compact: compact, mapLinks: mapLinks)) {
      styled = nil
      guard let comments = card.richComments, !comments.isEmpty else { return }
      let preview = await PreviewRenderer.shared.render(
        card.notesText, comments: comments, compact: compact, mapLinks: mapLinks)
      if !Task.isCancelled { styled = preview }
    }
  }
  private struct Content: Equatable {
    let text: String
    let comments: [RichNoteComment]?
    let compact: Bool
    let mapLinks: Bool
  }
}

private extension UIColor {
  func isGray(_ level: CGFloat) -> Bool {
    var r: CGFloat = 0, g: CGFloat = 0, b: CGFloat = 0, alpha: CGFloat = 0
    return getRed(&r, green: &g, blue: &b, alpha: &alpha)
      && r == level && g == level && b == level && alpha == 1
  }
}

// Serialize RTF decoding away from the main thread when a large map opens.
actor PreviewRenderer {
  static let shared = PreviewRenderer()
  func render(_ text: String, comments: [RichNoteComment], compact: Bool, mapLinks: Bool = false) -> AttributedString? {
    guard !Task.isCancelled, let decoded = try? FormattedNote.decode(text, comments)
    else { return nil }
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
          value.addAttribute(
            .font, value: font.withSize(UIFont.preferredFont(forTextStyle: .caption1).pointSize),
            range: run)
        }
      }
    }
    // Replace from the end after styling so all UTF-16 ranges still refer to the original.
    for reference in NoteTextLinks.references(in: text).reversed() {
      value.replaceCharacters(in: reference.range, with: reference.label)
      if mapLinks {
        let label = NSRange(location: reference.range.location, length: (reference.label as NSString).length)
        value.addAttributes([.link: DeepLinkHandler.url(forCard: reference.target),
                             .foregroundColor: UIColor.systemBlue,
                             .underlineStyle: NSUnderlineStyle.single.rawValue], range: label)
      }
    }
    return try? AttributedString(value, including: \.uiKit)
  }
}

@MainActor final class NoteDraft: NSObject, ObservableObject, UITextViewDelegate {
  let view = UITextView()
  private var original = NSAttributedString(string: "")
  @Published private(set) var readOnly = false
  @Published private(set) var changed = false
  @Published private(set) var bold = false
  @Published private(set) var italic = false
  @Published private(set) var underline = false

  @Published private(set) var struck = false
  @Published private(set) var size: CGFloat = 0

  init(card: NoteCard) {
    super.init()
    view.overrideUserInterfaceStyle = .light
    view.backgroundColor = .white
    view.textColor = .black
    view.font = .preferredFont(forTextStyle: .body)
    view.textContainerInset = UIEdgeInsets(top: 16, left: 12, bottom: 16, right: 12)
    view.accessibilityLabel = "Note text"
    view.accessibilityIdentifier = "Note text"
    do {
      let decoded = try FormattedNote.decode(card.notesText, card.richComments ?? [])
      if decoded.length > 0 { view.attributedText = decoded }
    } catch {
      readOnly = true
      view.text = card.notesText
    }
    view.isEditable = !readOnly
    view.allowsEditingTextAttributes = !readOnly
    view.selectedRange = NSRange(location: 0, length: 0)
    original = NSAttributedString(attributedString: view.textStorage)
    view.delegate = self
    refreshStyle()
  }

  func textViewDidChange(_ textView: UITextView) {
    changed = true
    refreshStyle()
  }
  func textViewDidChangeSelection(_ textView: UITextView) { refreshStyle() }
  func textViewDidChangeTypingAttributes(_ textView: UITextView) { refreshStyle() }

  func refreshStyle() {
    let range = view.selectedRange
    let attrs =
      range.length > 0 && range.location < view.textStorage.length
      ? view.textStorage.attributes(at: range.location, effectiveRange: nil) : view.typingAttributes
    let traits = (attrs[.font] as? UIFont)?.fontDescriptor.symbolicTraits ?? []
    struck = (attrs[.strikethroughStyle] as? NSNumber)?.intValue ?? 0 != 0
    size =
      (attrs[.font] as? UIFont)?.pointSize ?? UIFont.preferredFont(forTextStyle: .body).pointSize
    bold = traits.contains(.traitBold)
    italic = traits.contains(.traitItalic)
    underline = (attrs[.underlineStyle] as? NSNumber)?.intValue ?? 0 != 0
  }

  func toggle(_ action: Selector) {
    guard !readOnly else { return }
    view.becomeFirstResponder()
    UIApplication.shared.sendAction(action, to: view, from: nil, for: nil)
    if view.selectedRange.length > 0 { changed = true }
    refreshStyle()
  }

  typealias Attributes = [NSAttributedString.Key: Any]

  func resize(by delta: CGFloat) {
    format { attrs in
      let font = attrs[.font] as? UIFont ?? .preferredFont(forTextStyle: .body)
      attrs[.font] = font.withSize(max(1, font.pointSize + delta))
    }
  }

  func toggleStrike() {
    let remove = struck
    format { attrs in
      if remove {
        attrs.removeValue(forKey: .strikethroughStyle)
      } else {
        attrs[.strikethroughStyle] = NSUnderlineStyle.single.rawValue
      }
    }
  }

  func color(_ key: NSAttributedString.Key, _ value: UIColor?) {
    format { $0[key] = value }
  }

  // Transform each run independently so resizing a mixed selection keeps its faces and links.
  private func format(_ edit: (inout Attributes) -> Void) {
    guard !readOnly else { return }
    view.becomeFirstResponder()
    let range = view.selectedRange
    guard range.location != NSNotFound else { return }
    if range.length == 0 {
      var attrs = view.typingAttributes
      edit(&attrs)
      view.typingAttributes = attrs
      refreshStyle()
      return
    }
    let source = view.textStorage.attributedSubstring(from: range)
    let result = NSMutableAttributedString(attributedString: source)
    source.enumerateAttributes(in: NSRange(location: 0, length: source.length)) { attrs, run, _ in
      var updated = attrs
      edit(&updated)
      result.setAttributes(updated, range: run)
    }
    if !result.isEqual(to: source) { restore(result, in: range) }
  }

  private func restore(_ value: NSAttributedString, in range: NSRange) {
    guard NSMaxRange(range) <= view.textStorage.length else { return }
    let previous = view.textStorage.attributedSubstring(from: range)
    // UITextView invokes its undo handlers synchronously on the main thread.
    let undo: @MainActor @Sendable (NoteDraft) -> Void = { $0.restore(previous, in: range) }
    view.undoManager?.registerUndo(withTarget: self) { draft in
      MainActor.assumeIsolated { undo(draft) }
    }
    view.textStorage.replaceCharacters(in: range, with: value)
    view.selectedRange = range
    textViewDidChange(view)
  }

  func apply(to card: inout NoteCard) throws {
    guard !readOnly else { return }
    view.unmarkText()
    let value = view.textStorage
    guard changed, !original.isEqual(to: value) else { return }
    let comments = try FormattedNote.encode(value)
    card.notesText = value.string
    card.richComments = comments
  }
}

private struct NoteSurface: UIViewRepresentable {
  let draft: NoteDraft
  func makeUIView(context: Context) -> UITextView { draft.view }
  func updateUIView(_ uiView: UITextView, context: Context) {}
}

struct FormattedEditor: View {
  @Binding private var card: NoteCard
  @StateObject private var draft: NoteDraft
  @Environment(\.dismiss) private var dismiss
  @State private var expanded = false
  @State private var error: String?

  init(card: Binding<NoteCard>) {
    _card = card
    _draft = StateObject(wrappedValue: NoteDraft(card: card.wrappedValue))
  }

  private func style(_ name: String, _ icon: String, _ active: Bool, _ action: Selector)
    -> some View
  {
    Button {
      draft.toggle(action)
    } label: {
      Image(systemName: icon).frame(width: 44, height: 44)
        .background(
          active ? Color.teal.opacity(0.2) : Color.clear, in: RoundedRectangle(cornerRadius: 8))
    }.accessibilityLabel(name).accessibilityValue(active ? "On" : "Off")
      .accessibilityIdentifier("note.format." + icon)
  }

  private func palette(_ title: String, _ icon: String, _ key: NSAttributedString.Key) -> some View
  {
    Menu {
      Button(key == .foregroundColor ? "Black" : "Remove highlight") {
        draft.color(key, key == .foregroundColor ? .black : nil)
      }
      let colors: [(name: String, value: UIColor)] = [
        ("Red", .systemRed), ("Orange", .systemOrange), ("Yellow", .systemYellow),
        ("Green", .systemGreen), ("Blue", .systemBlue), ("Purple", .systemPurple),
      ]
      ForEach(colors, id: \.name) { swatch in
        let color = swatch.value.resolvedColor(with: UITraitCollection(userInterfaceStyle: .light))
        Button {
          draft.color(key, color)
        } label: {
          Label {
            Text(swatch.name)
          } icon: {
            // Native menus otherwise tint every swatch with the same label color.
            if let dot = UIImage(systemName: "circle.fill") {
              Image(uiImage: dot.withTintColor(color, renderingMode: .alwaysOriginal))
                .renderingMode(.original)
            }
          }
        }
      }
    } label: {
      Image(systemName: icon).frame(width: 44, height: 44)
    }.accessibilityLabel(title)
  }

  private var extraStyles: some View {
    HStack(spacing: 0) {
      Button {
        draft.toggleStrike()
      } label: {
        Image(systemName: "strikethrough").frame(width: 44, height: 44)
          .background(
            draft.struck ? Color.teal.opacity(0.2) : .clear, in: RoundedRectangle(cornerRadius: 8))
      }.accessibilityLabel("Strikethrough").accessibilityValue(draft.struck ? "On" : "Off")
      Button {
        draft.resize(by: -1)
      } label: {
        Image(systemName: "minus").frame(width: 44, height: 44)
      }.accessibilityLabel("Decrease font size")
      Text(draft.size.formatted()).monospacedDigit().fixedSize().accessibilityLabel("Font size")
        .accessibilityValue(draft.size.formatted())
      Button {
        draft.resize(by: 1)
      } label: {
        Image(systemName: "plus").frame(width: 44, height: 44)
      }.accessibilityLabel("Increase font size")
      palette("Text color", "a.circle", .foregroundColor)
      palette("Highlight", "highlighter", .backgroundColor)
    }
  }

  var body: some View {
    NavigationStack {
      VStack(spacing: 0) {
        if draft.readOnly {
          Text("Plain text preview. Edit this note on Mac to preserve its original formatting.")
            .font(.callout).padding()
        } else {
          ViewThatFits(in: .horizontal) {
            HStack {
              basicStyles
              extraStyles.fixedSize(horizontal: true, vertical: false)
              Spacer()
              selectAll
            }
            VStack(spacing: 0) {
              HStack(spacing: 0) {
                basicStyles
                Button {
                  expanded.toggle()
                } label: {
                  Image(systemName: expanded ? "chevron.up" : "ellipsis").frame(
                    width: 44, height: 44)
                }.accessibilityLabel("More formatting")
                Spacer()
                selectAll
              }
              if expanded { ScrollView(.horizontal) { extraStyles } }
            }
          }.padding(.horizontal)
        }
        Divider()
        NoteSurface(draft: draft)
      }
      .navigationTitle("Formatted notes").navigationBarTitleDisplayMode(.inline)
      .toolbar {
        ToolbarItem(placement: .cancellationAction) {
          Button(draft.readOnly ? "Done" : "Cancel") { dismiss() }
        }
        if !draft.readOnly {
          ToolbarItem(placement: .confirmationAction) {
            Button("Apply") {
              do {
                var updated = card
                try draft.apply(to: &updated)
                card = updated
                dismiss()
              } catch { self.error = error.localizedDescription }
            }
          }
        }
      }
      .interactiveDismissDisabled(draft.changed)
      .alert(
        "Could not apply formatting",
        isPresented: Binding(get: { error != nil }, set: { _ in error = nil })
      ) {
        Button("OK") {}
      } message: {
        Text(error ?? "")
      }
    }
  }
  private var basicStyles: some View {
    Group {
      style(
        "Bold", "bold", draft.bold,
        #selector(UIResponderStandardEditActions.toggleBoldface(_:)))
      style(
        "Italic", "italic", draft.italic,
        #selector(UIResponderStandardEditActions.toggleItalics(_:)))
      style(
        "Underline", "underline", draft.underline,
        #selector(UIResponderStandardEditActions.toggleUnderline(_:)))
    }
  }
  private var selectAll: some View {
    Button("Select all") {
      draft.view.becomeFirstResponder()
      draft.view.selectAll(nil)
    }.accessibilityIdentifier("note.selectAll")
  }
}
