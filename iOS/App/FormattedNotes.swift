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
  @State private var styled: AttributedString?
  var body: some View {
    Group {
      if let styled { Text(styled) } else { Text(NoteTextLinks.displayText(card.notesText)) }
    }
    .task(id: Content(text: card.notesText, comments: card.richComments)) {
      styled = nil
      guard let comments = card.richComments, !comments.isEmpty else { return }
      let preview = await PreviewRenderer.shared.render(
        card.notesText, comments: comments, compact: compact)
      if !Task.isCancelled { styled = preview }
    }
  }
  private struct Content: Equatable {
    let text: String
    let comments: [RichNoteComment]?
  }
}

// Serialize RTF decoding away from the main thread when a large map opens.
private actor PreviewRenderer {
  static let shared = PreviewRenderer()
  func render(_ text: String, comments: [RichNoteComment], compact: Bool) -> AttributedString? {
    guard !Task.isCancelled, let decoded = try? FormattedNote.decode(text, comments)
    else { return nil }
    let value = NSMutableAttributedString(attributedString: decoded)
    let range = NSRange(location: 0, length: value.length)
    // Use adaptive foreground colors outside the white RTF editing surface.
    value.removeAttribute(.foregroundColor, range: range)
    value.removeAttribute(.backgroundColor, range: range)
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

  var body: some View {
    NavigationStack {
      VStack(spacing: 0) {
        if draft.readOnly {
          Text("Plain text preview. Edit this note on Mac to preserve its original formatting.")
            .font(.callout).padding()
        } else {
          HStack {
            style(
              "Bold", "bold", draft.bold,
              #selector(UIResponderStandardEditActions.toggleBoldface(_:)))
            style(
              "Italic", "italic", draft.italic,
              #selector(UIResponderStandardEditActions.toggleItalics(_:)))
            style(
              "Underline", "underline", draft.underline,
              #selector(UIResponderStandardEditActions.toggleUnderline(_:)))
            Spacer()
            Button("Select all") {
              draft.view.becomeFirstResponder()
              draft.view.selectAll(nil)
            }.accessibilityIdentifier("note.selectAll")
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
}
