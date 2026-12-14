import SwiftUI
#if os(iOS)
import UIKit
#endif

/// Capture the target when the menu opens so a shelf refresh cannot redirect an edit.
enum ShelfNameRequest: Hashable, Identifiable {
    case create(parent: DocumentFolder?, folderCount: Int)
    case folder(DocumentFolder)
    case document(Document)

    var id: Self { self }

    var title: String {
        switch self {
        case .create(let parent, _): parent.map { "New Subfolder in \"\($0.name)\"" } ?? "New Folder"
        case .folder: "Rename Folder"
        case .document: "Rename Document"
        }
    }

    var initialName: String {
        switch self {
        case .create(_, let count): "Folder \(count + 1)"
        case .folder(let folder): folder.name
        case .document(let book): book.title
        }
    }

    var placeholder: String {
        if case .document = self { return "Document Title" }
        return "Folder Name"
    }

    var action: String {
        if case .create = self { return "Create" }
        return "Rename"
    }

    var fieldWidth: CGFloat {
        if case .document = self { return 320 }
        return 260
    }
}

struct ShelfNameSheet: View {
    let request: ShelfNameRequest
    let onSave: (String) -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var draft: String

    init(_ request: ShelfNameRequest, onSave: @escaping (String) -> Void) {
        self.request = request
        self.onSave = onSave
        _draft = State(initialValue: request.initialName)
    }

    private var trimmed: String { draft.trimmingCharacters(in: .whitespacesAndNewlines) }

    private func save() {
        guard !trimmed.isEmpty else { return }
        onSave(trimmed)
        dismiss()
    }

    var body: some View {
        #if os(iOS)
        GeometryReader { bounds in
            ScrollView {
                form(short: bounds.size.height < 210)
                    .background {
                        RoundedRectangle(cornerRadius: 14).fill(Color(uiColor: .systemBackground))
                            .shadow(color: .black.opacity(0.18), radius: 20, y: 8)
                    }
                    .padding(.horizontal, 8)
                    .frame(maxWidth: .infinity, minHeight: bounds.size.height)
            }
            .scrollBounceBehavior(.basedOnSize)
            .scrollClipDisabled()
        }
        .background(.black.opacity(0.3), ignoresSafeAreaEdges: .all)
        .presentationBackground(.clear)
        .accessibilityAction(.escape) { dismiss() }
        #else
        form(short: false)
        #endif
    }

    private func form(short: Bool) -> some View {
        VStack(spacing: short ? 5 : 18) {
            Text(request.title)
                #if os(iOS)
                .font(.system(size: titleSize, weight: .bold))
                #else
                .font(.headline)
                #endif
                .multilineTextAlignment(.center)
                .lineLimit(short ? 1 : 2)
                .truncationMode(.middle)
                .accessibilityAddTraits(.isHeader)

            #if os(iOS)
            ShelfNameField(placeholder: request.placeholder, text: $draft, submit: save)
                .frame(height: max(34, titleSize + 18))
            #else
            TextField(request.placeholder, text: $draft)
                .textFieldStyle(.roundedBorder)
            #endif

            HStack(spacing: 12) {
                Button("Cancel", role: .cancel) { dismiss() }
                    .keyboardShortcut(.cancelAction)
                    #if os(iOS)
                    .buttonStyle(ShelfButtonStyle())
                    #endif
                Spacer(minLength: 0)
                Button(request.action, action: save)
                    .keyboardShortcut(.defaultAction)
                    #if os(iOS)
                    .buttonStyle(ShelfButtonStyle(kind: .prominent))
                    #else
                    .buttonStyle(.borderedProminent)
                    #endif
                    .disabled(trimmed.isEmpty)
            }
        }
        #if os(iOS)
        .frame(maxWidth: request.fieldWidth)
        #else
        .frame(width: request.fieldWidth)
        #endif
        .padding(.horizontal, 24)
        .padding(.vertical, short ? 8 : 24)
    }

    #if os(iOS)
    @ScaledMetric(relativeTo: .headline) private var titleSize: CGFloat = 13
    #endif
}

#if os(iOS)
/// iOS 17 has no SwiftUI text selection binding. Select the initial value
/// once, and leave the caret and marked text alone when the keyboard resizes.
private struct ShelfNameField: UIViewControllerRepresentable {
    let placeholder: String
    @Binding var text: String
    let submit: () -> Void

    final class Controller: UIViewController, UITextFieldDelegate {
        let field = UITextField()
        var onChange: ((String) -> Void)?
        var onSubmit: (() -> Void)?
        private var started = false

        override func loadView() {
            field.borderStyle = .roundedRect
            field.font = UIFontMetrics.default.scaledFont(for: .systemFont(ofSize: 14))
            field.adjustsFontForContentSizeCategory = true
            field.autocorrectionType = .no
            field.returnKeyType = .done
            field.delegate = self
            field.addTarget(self, action: #selector(changed), for: .editingChanged)
            field.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
            view = field
        }

        override func viewDidAppear(_ animated: Bool) {
            super.viewDidAppear(animated)
            // During presentation a field can accept input before its window
            // owns the keyboard. Wait for the cover to finish appearing.
            guard !started, field.becomeFirstResponder() else { return }
            started = true
            field.selectedTextRange = field.textRange(from: field.beginningOfDocument, to: field.endOfDocument)
        }

        @objc private func changed() { onChange?(field.text ?? "") }

        func textFieldShouldReturn(_ textField: UITextField) -> Bool {
            if textField.markedTextRange == nil { onSubmit?() }
            return false
        }
    }

    func makeUIViewController(context: Context) -> Controller { Controller() }

    func updateUIViewController(_ controller: Controller, context: Context) {
        let field = controller.field
        field.placeholder = placeholder
        field.accessibilityLabel = placeholder
        if field.markedTextRange == nil, field.text != text { field.text = text }
        controller.onChange = { text = $0 }
        controller.onSubmit = submit
    }
}
#endif
