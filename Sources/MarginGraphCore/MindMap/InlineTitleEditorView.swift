import SwiftUI

public struct InlineTitleEditorView: View {
    @Binding public var text: String
    public var placeholder: String
    public var allowsEmptyTitle: Bool
    public var enforcesAbstractRule: Bool
    public var onCommit: (String) -> Void
    public var onCancel: () -> Void

    @FocusState private var isFocused: Bool
    @State private var draftText: String
    #if os(macOS)
    @State private var returnMonitor: Any?
    #endif
    @State private var showError = false
    @State private var hasCommitted: Bool = false

    public init(
        text: Binding<String>,
        placeholder: String = "Untitled Note",
        allowsEmptyTitle: Bool = false,
        enforcesAbstractRule: Bool = true,
        onCommit: @escaping (String) -> Void = { _ in },
        onCancel: @escaping () -> Void = {}
    ) {
        self._text = text
        self.placeholder = placeholder
        self.allowsEmptyTitle = allowsEmptyTitle
        self.enforcesAbstractRule = enforcesAbstractRule
        self.onCommit = onCommit
        self.onCancel = onCancel
        self._draftText = State(initialValue: text.wrappedValue)
    }

    public var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            field
            if enforcesAbstractRule {
                TitleValidationHint(result: validation(draftText), compact: true, showError: showError)
            }
        }
        .onChange(of: draftText) { _, _ in showError = true }
        .onDisappear { endEditing(draftText) }
        .padding(.horizontal, 4)
        .padding(.vertical, 2.5)
        .background(RoundedRectangle(cornerRadius: 3.5).fill(MarginNoteTheme.cardEditingBoxBackground))
        .frame(maxWidth: .infinity, alignment: .topLeading)
    }

    @ViewBuilder private var field: some View {
        #if os(iOS)
        InlineTitleField(initial: text, placeholder: placeholder,
                         onChange: { draftText = $0 }, commit: save, endEditing: endEditing, cancel: cancel)
        #elseif os(macOS)
        TextField(placeholder, text: $draftText, axis: .vertical)
            .font(.system(size: MapCardMetrics.title, weight: .semibold))
            .foregroundStyle(Color(white: 0.12))
            .textFieldStyle(.plain)
            .tint(Color(red: 55/255.0, green: 88/255.0, blue: 127/255.0))
            .lineLimit(1...15)
            .fixedSize(horizontal: false, vertical: true)
            .focused($isFocused)
            .onAppear {
                draftText = text
                hasCommitted = false
                showError = false
                isFocused = true
                // SwiftUI may submit a vertical field before onKeyPress sees
                // Shift-Return. Intercept only this field's unmarked Return.
                returnMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { event in
                    guard isFocused, !hasCommitted, event.keyCode == 36 || event.keyCode == 76,
                          let editor = event.window?.firstResponder as? NSTextView,
                          editor.window?.isKeyWindow == true, !editor.hasMarkedText() else { return event }
                    if !event.modifierFlags.intersection([.shift, .option]).isEmpty {
                        editor.insertText("\n", replacementRange: editor.selectedRange())
                    } else {
                        save(editor.string)
                    }
                    return nil
                }
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.05) {
                    isFocused = true
                    applySelectionStyle()
                }
            }
            .onDisappear {
                if let returnMonitor { NSEvent.removeMonitor(returnMonitor) }
                returnMonitor = nil
            }
            .onChange(of: isFocused) { _, focused in
                if focused {
                    DispatchQueue.main.async {
                        applySelectionStyle()
                    }
                }
            }
            .onReceive(NotificationCenter.default.publisher(for: NSTextView.didChangeSelectionNotification)) { note in
                if let tv = note.object as? NSTextView, tv.window != nil {
                    let darkBlue = NSColor(srgbRed: 55/255.0, green: 88/255.0, blue: 127/255.0, alpha: 1.0)
                    tv.selectedTextAttributes = [
                        .backgroundColor: darkBlue,
                        .foregroundColor: NSColor.white
                    ]
                    tv.insertionPointColor = darkBlue
                }
            }
            .onKeyPress(phases: .down) { press in
                if press.key == .escape {
                    cancel()
                    return .handled
                }
                if press.key == KeyEquivalent("z") && press.modifiers.contains(.command) {
                    let responder = NSApp.keyWindow?.firstResponder ?? NSApp.mainWindow?.firstResponder
                    if let editor = responder as? NSTextView, let um = editor.undoManager {
                        if press.modifiers.contains(.shift) {
                            if um.canRedo {
                                um.redo()
                                editor.didChangeText()
                                draftText = editor.string
                                return .handled
                            }
                        } else {
                            if um.canUndo {
                                um.undo()
                                editor.didChangeText()
                                draftText = editor.string
                                return .handled
                            }
                        }
                    }
                    return .ignored
                }
                return .ignored
            }
            .onSubmit { save(draftText) }
            .onExitCommand {
                cancel()
            }
        #endif
    }

    private func validation(_ value: String) -> NoteAbstractValidator.ValidationResult {
        NoteAbstractValidator.validateMindMapCardTitle(value, hasExcerpt: allowsEmptyTitle)
    }

    // Focus can already belong to a different editor when this view disappears.
    private func endEditing(_ final: String) {
        guard !hasCommitted else { return }
        if enforcesAbstractRule && !validation(final).isValid { cancel() }
        else { save(final) }
    }

    private func save(_ final: String) {
        guard !hasCommitted else { return }
        let normalized = enforcesAbstractRule ? NoteAbstractValidator.normalizeCardTitle(final) : final
        guard !enforcesAbstractRule || validation(normalized).isValid else {
            draftText = final
            showError = true
            #if os(macOS)
            isFocused = true
            #endif
            return
        }
        hasCommitted = true
        text = normalized
        onCommit(final)
    }

    private func cancel() {
        guard !hasCommitted else { return }
        hasCommitted = true
        onCancel()
    }

    #if os(macOS)
    private func applySelectionStyle() {
        let responder = NSApp.keyWindow?.firstResponder
            ?? NSApp.mainWindow?.firstResponder
            ?? NSApp.windows.compactMap({ $0.firstResponder as? NSTextView }).first
        if let editor = responder as? NSTextView {
            let darkBlue = NSColor(srgbRed: 55/255.0, green: 88/255.0, blue: 127/255.0, alpha: 1.0)
            editor.selectedTextAttributes = [
                .backgroundColor: darkBlue,
                .foregroundColor: NSColor.white
            ]
            editor.insertionPointColor = darkBlue
        }
    }
    #endif
}

#if os(iOS)
/// A map shortcut can create another title while the previous keyboard is
/// closing. Acquire focus once the new field is attached to its window.
private struct InlineTitleField: UIViewRepresentable {
    let initial: String
    let placeholder: String
    let onChange: (String) -> Void
    let commit: (String) -> Void
    let endEditing: (String) -> Void
    let cancel: () -> Void

    final class Field: UITextView, UITextViewDelegate {
        var editor: InlineTitleField?
        private var requestedFocus = false
        private let hint = UILabel()
        private var insertingLineBreak = false
        private let lineHeightLimit = 15

        func configure(_ editor: InlineTitleField) {
            self.editor = editor
            font = .systemFont(ofSize: MapCardMetrics.title, weight: .semibold)
            textColor = UIColor(white: 0.12, alpha: 1)
            tintColor = UIColor(red: 55/255, green: 88/255, blue: 127/255, alpha: 1)
            backgroundColor = .clear
            textContainerInset = .zero
            textContainer.lineFragmentPadding = 0
            returnKeyType = .done
            accessibilityLabel = "Card title"
            text = editor.initial
            hint.font = font
            hint.textColor = .placeholderText
            hint.text = editor.placeholder
            hint.isAccessibilityElement = false
            hint.isUserInteractionEnabled = false
            hint.sizeToFit()
            hint.isHidden = !text.isEmpty
            addSubview(hint)
            delegate = self
            let bar = UIToolbar()
            let discard = UIBarButtonItem(systemItem: .cancel, primaryAction: UIAction { [weak self] _ in self?.editor?.cancel() })
            discard.accessibilityIdentifier = "Cancel card title"
            let save = UIBarButtonItem(systemItem: .done, primaryAction: UIAction { [weak self] _ in self?.submit() })
            save.accessibilityIdentifier = "Save card title"
            bar.items = [discard, .flexibleSpace(), save]
            bar.sizeToFit()
            inputAccessoryView = bar
        }

        override func didMoveToWindow() {
            super.didMoveToWindow()
            guard window != nil, !requestedFocus else { return }
            requestedFocus = true
            DispatchQueue.main.async { [weak self] in
                guard let self, window != nil else { return }
                becomeFirstResponder()
            }
        }

        override func pressesBegan(_ presses: Set<UIPress>, with event: UIPressesEvent?) {
            // Some hardware shortcuts arrive as presses rather than key
            // commands. Consume only title history here. Leave marked text
            // and unrelated keys to the standard text input system.
            var remaining = presses
            for press in presses {
                guard let key = press.key, key.charactersIgnoringModifiers.lowercased() == "z",
                      key.modifierFlags.intersection([.command, .control, .alternate]) == .command,
                      markedTextRange == nil else { continue }
                remaining.remove(press)
                if let manager = undoManager {
                    if key.modifierFlags.contains(.shift) {
                        if manager.canRedo { manager.redo() }
                    } else if manager.canUndo {
                        manager.undo()
                    }
                }
            }
            if !remaining.isEmpty { super.pressesBegan(remaining, with: event) }
        }

        override var keyCommands: [UIKeyCommand]? {
            guard markedTextRange == nil else { return super.keyCommands }
            let newline = [UIKeyModifierFlags.shift, .alternate].map {
                UIKeyCommand(input: "\r", modifierFlags: $0, action: #selector(insertLine))
            }
            let escape = UIKeyCommand(input: UIKeyCommand.inputEscape, modifierFlags: [], action: #selector(discard))
            let save = UIKeyCommand(input: "\r", modifierFlags: [], action: #selector(submit))
            let commands = newline + [escape, save]
            commands.forEach { $0.wantsPriorityOverSystemBehavior = true }
            return commands
        }
        @objc private func discard() { editor?.cancel() }
        @objc private func submit() { editor?.commit(text) }
        @objc private func insertLine() {
            insertingLineBreak = true
            insertText("\n")
            insertingLineBreak = false
        }

        func textView(_ textView: UITextView, shouldChangeTextIn range: NSRange, replacementText replacement: String) -> Bool {
            if !insertingLineBreak, (replacement == "\n" || replacement == "\r"), markedTextRange == nil { submit(); return false }
            return true
        }
        func textViewDidChange(_ textView: UITextView) {
            hint.isHidden = !text.isEmpty
            editor?.onChange(text)
            invalidateIntrinsicContentSize()
        }
        func textViewDidEndEditing(_ textView: UITextView) { editor?.endEditing(text) }

        func fittingSize(width: CGFloat) -> CGSize {
            let line = font?.lineHeight ?? 16
            let height = sizeThatFits(CGSize(width: width, height: .greatestFiniteMagnitude)).height
            return CGSize(width: width, height: min(ceil(line * CGFloat(lineHeightLimit)), max(ceil(line), height)))
        }
    }

    func makeUIView(context: Context) -> Field {
        let field = Field()
        field.configure(self)
        return field
    }
    func updateUIView(_ field: Field, context: Context) { field.editor = self }
    func sizeThatFits(_ proposal: ProposedViewSize, uiView: Field, context: Context) -> CGSize? {
        proposal.width.map { uiView.fittingSize(width: $0) }
    }
}
#endif
