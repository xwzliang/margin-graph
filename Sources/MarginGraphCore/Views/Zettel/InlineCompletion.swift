import SwiftUI

/// TextKit reports UTF-16 offsets. Only inspect a short prefix of the current line.
struct InlineTrigger: Equatable, Sendable {
    enum Kind { case link, tag }
    let kind: Kind
    let query: String
    let range: NSRange

    static func detect(_ text: String, selection: NSRange) -> Self? {
        let source = text as NSString
        let end = selection.location
        guard selection.length == 0, end >= 2, end <= source.length else { return nil }
        let window = NSRange(location: max(0, end - 160), length: min(end, 160))
        let marker = source.rangeOfCharacter(from: CharacterSet(charactersIn: "[]#\r\n"),
                                              options: .backwards, range: window)
        guard marker.location != NSNotFound else { return nil }
        let start = marker.location
        let tail = NSRange(location: start + 1, length: end - start - 1)
        guard let bounds = Range(tail, in: text) else { return nil }
        let suffix = text[bounds]
        switch source.character(at: start) {
        case 91 where start > 0 && source.character(at: start - 1) == 91:
            guard start == 1 || source.character(at: start - 2) != 92,
                  !suffix.lowercased().hasPrefix("id:"), !suffix.contains("://") else { return nil }
            return Self(kind: .link, query: suffix.trimmingCharacters(in: .whitespaces),
                        range: NSRange(location: start - 1, length: end - start + 1))
        case 35:
            guard start == 0 || " \t\n\r([,;，。！：、（".utf16.contains(source.character(at: start - 1)),
                  !suffix.isEmpty, suffix.allSatisfy({ $0.isLetter || $0.isNumber || "_-/".contains($0) })
            else { return nil }
            return Self(kind: .tag, query: String(suffix), range: NSRange(location: start, length: end - start))
        default: return nil
        }
    }

    func matches(in database: Database, excluding owner: UUID) async throws -> [InlineChoice] {
        try await database.zettelRead { reader in
            if kind == .tag {
                let tags = VaultTag.matching(try reader.vaultTags(), query: query)
                return tags.prefix(6).map { InlineChoice(title: "#" + $0.name, detail: "Tag · \($0.count)", target: nil) }
            }
            let term = query.lowercased()
            var ranks = [[InlineChoice]](repeating: [], count: 4)
            for scope in [Database.NotesList.permanent(true), .titled, .excerpts] {
                let page = try reader.notesPage(scope, offset: 0, limit: 32, query: query, literal: true)
                for item in page.items {
                    try Task.checkCancellation()
                    let id = item.study?.id ?? item.note.id
                    guard id != owner else { continue }
                    let title = ZettelRowPreview(item).title
                    guard !title.isEmpty else { continue }
                    let name = title.lowercased()
                    let rank = name == term ? 0 : name.hasPrefix(term) ? 1 : name.contains(term) ? 2 : 3
                    let detail = item.study.map { "Study · " + $0.topicTitle } ?? item.note.kind.rawValue.capitalized
                    ranks[rank].append(InlineChoice(title: title, detail: detail, target: id))
                }
            }
            return Array(ranks.joined().prefix(6))
        }
    }
}

struct InlineChoice: Identifiable, Equatable, Sendable {
    let title: String
    let detail: String
    let target: UUID?
    var id: String { target?.uuidString ?? title }
    var insertion: String { target.map { ZettelLinkSyntax.orgLink(id: $0, label: title) } ?? title }
}

@MainActor @Observable
final class InlineCompletion {
    private(set) var choices: [InlineChoice] = []
    private(set) var selected = 0
    private(set) var caret = CGRect.zero
    private(set) var trigger: InlineTrigger?
    @ObservationIgnored private var task: Task<Void, Never>?
    @ObservationIgnored private var insert: ((InlineTrigger, String) -> Void)?
    @ObservationIgnored private var ignored: InlineTrigger?

    func refresh(_ next: InlineTrigger?, at rect: CGRect, database: Database, owner: UUID,
                 insert: @escaping (InlineTrigger, String) -> Void) {
        if next != ignored { ignored = nil }
        guard let next, next != ignored else { stop(); return }
        self.insert = insert
        caret = rect
        guard next != trigger else { return }
        task?.cancel()
        selected = 0
        choices = []
        trigger = next
        task = Task { [weak self] in
            do {
                try await Task.sleep(for: .milliseconds(75))
                let rows = try await next.matches(in: database, excluding: owner)
                guard !Task.isCancelled, self?.trigger == next else { return }
                self?.choices = rows
            } catch {
                if !Task.isCancelled { self?.stop() }
            }
        }
    }

    func stop() {
        task?.cancel()
        task = nil
        trigger = nil
        insert = nil
        choices = []
    }

    func choose(_ item: InlineChoice) {
        guard let trigger, let insert, choices.contains(item) else { return }
        stop()
        if trigger.kind == .tag {
            ignored = InlineTrigger(kind: .tag, query: String(item.title.dropFirst()),
                                    range: NSRange(location: trigger.range.location, length: item.title.utf16.count))
        }
        insert(trigger, item.insertion)
    }

    enum Key { case up, down, accept, escape }

    func handle(_ key: Key) -> Bool {
        guard let trigger else { return false }
        if key == .escape {
            ignored = trigger
            stop()
            return true
        }
        guard !choices.isEmpty else { return false }
        if key == .accept { choose(choices[selected]) }
        else { selected = (selected + (key == .up ? -1 : 1) + choices.count) % choices.count }
        return true
    }
}

private struct CompletionAnchor: PreferenceKey {
    static var defaultValue: Anchor<CGRect>? { nil }
    static func reduce(value: inout Anchor<CGRect>?, nextValue: () -> Anchor<CGRect>?) {
        value = nextValue() ?? value
    }
}

extension View {
    func completionSource() -> some View {
        anchorPreference(key: CompletionAnchor.self, value: .bounds) { $0 }
    }

    func completionPanel(_ state: InlineCompletion) -> some View {
        overlayPreferenceValue(CompletionAnchor.self) { anchor in
            if let anchor, !state.choices.isEmpty {
                GeometryReader { proxy in
                    let box = proxy[anchor]
                    let rect = state.caret.offsetBy(dx: box.minX, dy: box.minY)
                    let width = max(0, min(374, proxy.size.width - 16))
                    let below = proxy.size.height - rect.maxY - 12
                    let above = rect.minY - 12
                    let height = max(0, min(CGFloat(state.choices.count) * 48 + 8,
                                            max(above, below), proxy.size.height - 16))
                    let x = min(max(8, rect.minX - 12), proxy.size.width - width - 8)
                    let y = below >= height || below >= above ? rect.maxY + 4 : rect.minY - height - 4
                    if height >= 48, box.intersects(CGRect(origin: .zero, size: proxy.size)) {
                        CompletionList(state: state)
                            .frame(width: width, height: height)
                            .offset(x: x, y: min(max(8, y), proxy.size.height - height - 8))
                    }
                }
            }
        }
        .onDisappear { state.stop() }
    }
}

private struct CompletionList: View {
    let state: InlineCompletion
    var body: some View {
        ScrollViewReader { scroll in
            ScrollView {
                VStack(spacing: 0) {
                    ForEach(Array(state.choices.enumerated()), id: \.element.id) { index, choice in
                        Button { state.choose(choice) } label: {
                            HStack(spacing: 10) {
                                Image(systemName: choice.target == nil ? "number" : "link")
                                    .foregroundStyle(MarginNoteTheme.Notes.teal)
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(verbatim: choice.title).font(.callout.weight(.medium))
                                    Text(verbatim: choice.detail).font(.caption).foregroundStyle(.secondary)
                                }.lineLimit(1)
                                Spacer(minLength: 0)
                            }
                            .padding(.horizontal, 10).frame(height: 48).contentShape(Rectangle())
                            .background(index == state.selected ? MarginNoteTheme.Notes.teal.opacity(0.15) : .clear,
                                        in: RoundedRectangle(cornerRadius: 7))
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel("Insert " + choice.title)
                        .accessibilityHint(choice.detail)
                        .accessibilityAddTraits(index == state.selected ? .isSelected : [])
                        .id(index)
                    }
                }
            }
            .scrollBounceBehavior(.basedOnSize)
            .onChange(of: state.selected) { _, index in scroll.scrollTo(index) }
            .padding(4).background(.regularMaterial, in: RoundedRectangle(cornerRadius: 10))
            .overlay(RoundedRectangle(cornerRadius: 10).strokeBorder(.secondary.opacity(0.3)))
            .shadow(color: .black.opacity(0.14), radius: 5, y: 2)
        }
    }
}

#if os(macOS)
// Keep the original SwiftUI and rich TextKit editors, their input methods
// and undo managers. Only observe the field directly above this probe.
struct CompletionProbe: NSViewRepresentable {
    let state: InlineCompletion
    let database: Database?
    let owner: UUID

    func makeNSView(context: Context) -> Probe { Probe() }
    func updateNSView(_ view: Probe, context: Context) { view.source = self }
    static func dismantleNSView(_ view: Probe, coordinator: ()) { view.detach() }

    final class Probe: NSView {
        var source: CompletionProbe?
        private weak var active: NSTextView?
        private var monitor: Any?

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            detach()
            guard window != nil else { return }
            let center = NotificationCenter.default
            for name in [NSText.didChangeNotification, NSTextView.didChangeSelectionNotification] {
                center.addObserver(self, selector: #selector(changed), name: name, object: nil)
            }
            center.addObserver(self, selector: #selector(ended), name: NSText.didEndEditingNotification, object: nil)
        }

        func detach() {
            NotificationCenter.default.removeObserver(self)
            end()
        }

        private func end() {
            if let monitor { NSEvent.removeMonitor(monitor); self.monitor = nil }
            if active != nil { source?.state.stop() }
            active = nil
        }

        @objc private func ended(_ notification: Notification) {
            if notification.object as? NSTextView === active { end() }
        }

        @objc private func changed(_ notification: Notification) {
            guard let source, let database = source.database, let window,
                  let view = notification.object as? NSTextView, view.window === window,
                  window.firstResponder === view, view.isEditable,
                  bounds.intersects(convert(view.visibleRect, from: view)) else { return }
            let selection = view.selectedRange()
            guard !view.hasMarkedText(), let trigger = InlineTrigger.detect(view.string, selection: selection) else {
                end()
                return
            }
            active = view
            if monitor == nil {
                monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
                    guard let self, let active = self.active, let window = self.window, event.window === window, window.firstResponder === active,
                          !active.hasMarkedText(), event.modifierFlags.intersection([.command, .option, .control, .shift]).isEmpty
                    else { return event }
                    let key: InlineCompletion.Key
                    switch event.keyCode {
                    case 125: key = .down
                    case 126: key = .up
                    case 36, 48, 76: key = .accept
                    case 53: key = .escape
                    default: return event
                    }
                    return self.source?.state.handle(key) == true ? nil : event
                }
            }
            let rect = view.firstRect(forCharacterRange: selection, actualRange: nil)
            var caret = convert(window.convertFromScreen(rect), from: nil)
            if !isFlipped { caret.origin.y = bounds.height - caret.maxY }
            source.state.refresh(trigger, at: caret, database: database, owner: source.owner) { [weak view] expected, text in
                guard let view, !view.hasMarkedText(),
                      InlineTrigger.detect(view.string, selection: view.selectedRange()) == expected else { return }
                view.insertText(text, replacementRange: expected.range)
            }
        }
    }
}
#else
/// Commands belong to the active text view, so a sheet's Return/Escape
/// shortcuts cannot save or dismiss a card while selecting a completion.
final class CompletionTextView: UITextView {
    weak var completion: InlineCompletion?
    var database: Database?
    var owner: UUID?

    func updateSuggestions() {
        guard let completion, let database, let owner, isFirstResponder else { return }
        guard markedTextRange == nil, let selection = selectedTextRange,
              let trigger = InlineTrigger.detect(text, selection: selectedRange) else {
            completion.stop()
            return
        }
        let rect = caretRect(for: selection.end).offsetBy(dx: -contentOffset.x, dy: -contentOffset.y)
        completion.refresh(trigger, at: rect, database: database, owner: owner) { [weak self] expected, value in
            guard let self, markedTextRange == nil,
                  InlineTrigger.detect(text, selection: selectedRange) == expected,
                  let start = position(from: beginningOfDocument, offset: expected.range.location),
                  let end = position(from: start, offset: expected.range.length),
                  let range = textRange(from: start, to: end) else { return }
            replace(range, withText: value)
        }
    }

    override var keyCommands: [UIKeyCommand]? {
        guard markedTextRange == nil, let completion, completion.trigger != nil else { return super.keyCommands }
        var keys = [UIKeyCommand.inputEscape]
        if !completion.choices.isEmpty { keys += [UIKeyCommand.inputUpArrow, UIKeyCommand.inputDownArrow, "\r", "\t"] }
        return keys.map {
            let command = UIKeyCommand(input: $0, modifierFlags: [], action: #selector(choose))
            command.wantsPriorityOverSystemBehavior = true
            return command
        } + (super.keyCommands ?? [])
    }

    @objc private func choose(_ sender: UIKeyCommand) {
        guard markedTextRange == nil, let completion else { return }
        switch sender.input {
        case UIKeyCommand.inputEscape: _ = completion.handle(.escape)
        case UIKeyCommand.inputDownArrow: _ = completion.handle(.down)
        case UIKeyCommand.inputUpArrow: _ = completion.handle(.up)
        default: _ = completion.handle(.accept)
        }
    }

    override func insertText(_ text: String) {
        if markedTextRange == nil, ["\n", "\t", "\r"].contains(text), completion?.handle(.accept) == true { return }
        super.insertText(text)
    }

    override func resignFirstResponder() -> Bool {
        let result = super.resignFirstResponder()
        if result { completion?.stop() }
        return result
    }
}

struct InlineTextEditor: UIViewRepresentable {
    @Binding var text: String
    let label: String
    let size: CGFloat
    let scrolls: Bool
    let state: InlineCompletion
    let database: Database
    let owner: UUID

    func makeCoordinator() -> Delegate { Delegate(self) }

    func makeUIView(context: Context) -> CompletionTextView {
        let view = CompletionTextView()
        view.backgroundColor = .clear
        view.isScrollEnabled = scrolls
        view.delegate = context.coordinator
        view.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        return view
    }

    func updateUIView(_ view: CompletionTextView, context: Context) {
        context.coordinator.parent = self
        view.completion = state
        view.database = database
        view.owner = owner
        view.accessibilityLabel = label
        view.accessibilityIdentifier = label
        if view.markedTextRange == nil {
            if view.font?.pointSize != size {
                let style = NSMutableParagraphStyle()
                style.lineSpacing = scrolls ? 0 : 5
                view.font = .systemFont(ofSize: size)
                view.textColor = .label
                view.typingAttributes[.paragraphStyle] = style
            }
            // Selection changes can invalidate the overlay before UIKit sends
            // didChange. Never replay the previous binding over that keystroke.
            if context.coordinator.lastValue != text {
                context.coordinator.lastValue = text
                if view.text != text { view.text = text }
            }
        }
    }

    final class Delegate: NSObject, UITextViewDelegate {
        var lastValue: String?
        var parent: InlineTextEditor
        init(_ parent: InlineTextEditor) { self.parent = parent }

        func textViewDidChange(_ textView: UITextView) {
            lastValue = textView.text
            parent.text = textView.text
            (textView as? CompletionTextView)?.updateSuggestions()
        }
        func textViewDidChangeSelection(_ textView: UITextView) {
            guard textView.text == lastValue else { return }
            (textView as? CompletionTextView)?.updateSuggestions()
        }
    }
}
#endif
