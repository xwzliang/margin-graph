import SwiftUI
import UIKit

struct NotePreview: View {
  let card: NoteCard
  var compact = false
  var mapLinks = false
  @State private var styled: RenderedNote?
  var body: some View {
    VStack(alignment: .leading, spacing: 0) {
      if !compact, TechnicalMarkup.mayContainMarkup(card.notesText),
         card.richComments?.contains(where: FormattedNote.containsTable) != true {
        TechnicalText(card.notesText)
      }
      else if case .table(let table) = styled { TablePreview(value: table, onMap: mapLinks) }
      else if case .text(let value) = styled { Text(value) }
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

private enum RenderedNote {
  case text(AttributedString)
  case table(NSAttributedString)
}

private actor PreviewRenderer {
  static let shared = PreviewRenderer()

  func render(_ content: String, comments: [RichNoteComment], compact: Bool, mapLinks: Bool) -> RenderedNote? {
    guard let value = MobileNoteText.preview(content, comments: comments, compact: compact, mapLinks: mapLinks) else { return nil }
    if comments.contains(where: FormattedNote.containsTable) { return .table(value) }
    return (try? AttributedString(value, including: \.uiKit)).map(RenderedNote.text)
  }
}

// SwiftUI Text drops TextKit table blocks. Let the native layout manager
// measure wrapped cells in the actual pane, including after rotation.
private struct TablePreview: UIViewRepresentable {
  let value: NSAttributedString
  let onMap: Bool
  @Environment(\.lineLimit) private var lineLimit
  @Environment(\.openURL) private var openURL

  final class Surface: UITextView {
    var follow: ((URL) -> Void)?
    func link(at point: CGPoint) -> URL? {
      let index = layoutManager.glyphIndex(for: point, in: textContainer)
      guard index < layoutManager.numberOfGlyphs,
            layoutManager.boundingRect(forGlyphRange: NSRange(location: index, length: 1), in: textContainer).contains(point)
      else { return nil }
      let character = layoutManager.characterIndexForGlyph(at: index)
      return textStorage.attribute(.link, at: character, effectiveRange: nil) as? URL
    }
    override func point(inside point: CGPoint, with event: UIEvent?) -> Bool {
      super.point(inside: point, with: event) && link(at: point) != nil
    }
    @objc func tapped(_ tap: UITapGestureRecognizer) {
      if let url = link(at: tap.location(in: self)) { follow?(url) }
    }
  }

  func makeUIView(context: Context) -> Surface {
    let view = Surface(usingTextLayoutManager: false)
    view.isEditable = false
    view.isSelectable = false
    view.isScrollEnabled = false
    view.textContainerInset = .zero
    view.textContainer.lineFragmentPadding = 0
    view.backgroundColor = onMap ? .clear : .systemBackground
    view.addGestureRecognizer(UITapGestureRecognizer(target: view, action: #selector(Surface.tapped(_:))))
    return view
  }

  func updateUIView(_ view: Surface, context: Context) {
    if !view.attributedText.isEqual(to: value) { view.attributedText = value }
    view.follow = { openURL($0) }
  }

  func sizeThatFits(_ proposal: ProposedViewSize, uiView: Surface, context: Context) -> CGSize? {
    guard let width = proposal.width, width.isFinite, width > 0 else { return nil }
    let fullHeight = uiView.sizeThatFits(CGSize(width: width, height: .greatestFiniteMagnitude)).height
    // A TextKit line limit can end inside a row and repeatedly invalidate it.
    // Lay out the whole table, then clip the preview to the available lines.
    guard let lineLimit, value.length > 0 else { return CGSize(width: width, height: ceil(fullHeight)) }
    let font = value.attribute(.font, at: 0, effectiveRange: nil) as? UIFont ?? UIFont.preferredFont(forTextStyle: .body)
    return CGSize(width: width, height: ceil(min(fullHeight, CGFloat(lineLimit) * font.lineHeight)))
  }
}

@MainActor final class NoteDraft: NSObject, ObservableObject, Identifiable, UITextViewDelegate {
  let view: UITextView
  var onTextChange: ((String) -> Void)?
  private let editingTable: Bool
  private var original = NSAttributedString(string: "")
  @Published var applyError: String?
  @Published private(set) var readOnly = false
  @Published private(set) var changed = false
  @Published private(set) var bold = false
  @Published private(set) var italic = false
  @Published private(set) var underline = false

  @Published private(set) var struck = false
  @Published private(set) var size: CGFloat = 0

  init(card: NoteCard) {
    editingTable = card.richComments?.contains(where: FormattedNote.containsTable) == true
    view = editingTable ? CompletionTextView(usingTextLayoutManager: false) : CompletionTextView()
    (view as? CompletionTextView)?.owner = card.id
    super.init()
    view.backgroundColor = .systemBackground
    view.textColor = .label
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
    onTextChange?(textView.text)
    (textView as? CompletionTextView)?.updateSuggestions()
    refreshStyle()
  }
  func textViewDidChangeSelection(_ textView: UITextView) {
    refreshStyle()
    (textView as? CompletionTextView)?.updateSuggestions()
  }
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
    let comments = try FormattedNote.encode(value, standardScaling: editingTable)
    card.notesText = value.string
    card.richComments = comments
  }
}

struct NoteSurface: UIViewRepresentable {
  let draft: NoteDraft
  let completion: InlineCompletion
  let database: Database
  var onTextChange: ((String) -> Void)?

  func makeUIView(context: Context) -> UITextView {
    if onTextChange != nil {
      // Match the text origin of the Mac card's inline NSTextView.
      draft.view.textContainerInset = UIEdgeInsets(top: 8, left: 10, bottom: 8, right: 10)
      draft.view.textContainer.lineFragmentPadding = 0
      let bar = UIToolbar()
      let done = UIBarButtonItem(barButtonSystemItem: .done, target: draft.view,
                                 action: #selector(UIResponder.resignFirstResponder))
      done.accessibilityIdentifier = "cardEditor.finishTyping"
      bar.items = [.flexibleSpace(), done]
      bar.sizeToFit()
      draft.view.inputAccessoryView = bar
    }
    return draft.view
  }
  func updateUIView(_ uiView: UITextView, context: Context) {
    draft.onTextChange = onTextChange
    (uiView as? CompletionTextView)?.completion = completion
    (uiView as? CompletionTextView)?.database = database
  }
  static func dismantleUIView(_ uiView: UITextView, coordinator: ()) {
    (uiView.delegate as? NoteDraft)?.onTextChange = nil
  }
}

struct FormattedEditor: View {
  @ObservedObject var draft: NoteDraft
  let database: Database
  @State private var completion = InlineCompletion()
  let cancel: () -> Void
  let apply: () -> Void
  @State private var expanded = false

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
        NoteSurface(draft: draft, completion: completion, database: database).completionSource()
      }
      .completionPanel(completion)
      .navigationTitle("Formatted notes").navigationBarTitleDisplayMode(.inline)
      .toolbar {
        ToolbarItem(placement: .cancellationAction) {
          Button(draft.readOnly ? "Done" : "Cancel", action: cancel)
        }
        if !draft.readOnly {
          ToolbarItem(placement: .confirmationAction) {
            Button("Apply", action: apply)
          }
        }
      }
      .interactiveDismissDisabled(draft.changed)
      .alert(
        "Could not apply formatting",
        isPresented: Binding(get: { draft.applyError != nil }, set: { _ in draft.applyError = nil })
      ) {
        Button("OK") {}
      } message: {
        Text(draft.applyError ?? "")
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

#if DEBUG
func sampleTableComment() -> RichNoteComment {
  let raw = #"""
      {\rtf1\ansi\ansicpg1252\cocoartf2822
      \cocoatextscaling0\cocoaplatform0{\fonttbl\f0\froman\fcharset0 Times-Bold;\f1\froman\fcharset0 Times-Roman;}
      {\colortbl;\red255\green255\blue255;\red0\green0\blue0;}
      {\*\expandedcolortbl;;\cssrgb\c0\c0\c0;}
      \deftab720
      \pard\pardeftab720\sa280\partightenfactor0

      \f0\b\fs28 \cf0 \expnd0\expndtw0\kerning0
      \outl0\strokewidth0 \strokec2 Checklist\

      \itap1\trowd \taflags0 \trgaph108\trleft-108 \trbrdrt\brdrs\brdrw20\brdrcf2 \trbrdrl\brdrs\brdrw20\brdrcf2 \trbrdrr\brdrs\brdrw20\brdrcf2
      \clvertalc \clshdrawnil \clwWidth920\clftsWidth3 \clbrdrt\brdrs\brdrw20\brdrcf2 \clbrdrl\brdrs\brdrw20\brdrcf2 \clbrdrb\brdrs\brdrw20\brdrcf2 \clbrdrr\brdrs\brdrw20\brdrcf2 \clpadt20 \clpadl20 \clpadb20 \clpadr20 \gaph\cellx4320
      \clvertalc \clshdrawnil \clwWidth746\clftsWidth3 \clbrdrt\brdrs\brdrw20\brdrcf2 \clbrdrl\brdrs\brdrw20\brdrcf2 \clbrdrb\brdrs\brdrw20\brdrcf2 \clbrdrr\brdrs\brdrw20\brdrcf2 \clpadt20 \clpadl20 \clpadb20 \clpadr20 \gaph\cellx8640
      \pard\intbl\itap1\pardeftab720\partightenfactor0

      \fs24 \cf0 Question
      \f1\b0 \cell
      \pard\intbl\itap1\pardeftab720\partightenfactor0
      \cf0 Answer\cell \row

      \itap1\trowd \taflags0 \trgaph108\trleft-108 \trbrdrl\brdrs\brdrw20\brdrcf2 \trbrdrb\brdrs\brdrw20\brdrcf2 \trbrdrr\brdrs\brdrw20\brdrcf2
      \clvertalc \clshdrawnil \clwWidth920\clftsWidth3 \clbrdrt\brdrs\brdrw20\brdrcf2 \clbrdrl\brdrs\brdrw20\brdrcf2 \clbrdrb\brdrs\brdrw20\brdrcf2 \clbrdrr\brdrs\brdrw20\brdrcf2 \clpadt20 \clpadl20 \clpadb20 \clpadr20 \gaph\cellx4320
      \clvertalc \clshdrawnil \clwWidth746\clftsWidth3 \clbrdrt\brdrs\brdrw20\brdrcf2 \clbrdrl\brdrs\brdrw20\brdrcf2 \clbrdrb\brdrs\brdrw20\brdrcf2 \clbrdrr\brdrs\brdrw20\brdrcf2 \clpadt20 \clpadl20 \clpadb20 \clpadr20 \gaph\cellx8640
      \pard\intbl\itap1\pardeftab720\partightenfactor0
      \cf0 Weather?\cell
      \pard\intbl\itap1\pardeftab720\partightenfactor0
      \cf0 Calm\cell \lastrow\row
      \pard\pardeftab720\sa240\partightenfactor0
      \cf0 End note.\
      }
      """#
  return RichNoteComment(text: "Checklist\nQuestion\nAnswer\nWeather?\nCalm\nEnd note.\n", rtf: Data(raw.utf8))
}
#endif
