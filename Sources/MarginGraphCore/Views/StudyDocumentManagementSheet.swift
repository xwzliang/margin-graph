import SwiftUI

struct ManageDocumentsLabel: View {
    var body: some View {
        HStack(spacing: 4) {
            Image(systemName: "slider.horizontal.3")
                .font(.system(size: 10.5))
            Text("Manage")
                .font(.system(size: 11.5, weight: .medium))
        }
        .foregroundStyle(Color.accentColor)
        .padding(.horizontal, 8)
        .padding(.vertical, 4)
        .background(Color.accentColor.opacity(0.10), in: RoundedRectangle(cornerRadius: 4))
    }
}

public enum StudyDocumentSheetMode: Identifiable, Sendable {
    case manage
    case addExisting

    public var id: Self { self }
}

public struct StudyDocumentManagementSheet: View {
    public var documents: [Document]
    public var allDocuments: [Document]
    public var activeDocument: Document?
    public var onSwitchDocument: (Document) -> Void
    public var onDetachDocument: (Document) -> Void
    public var onAddExistingDocument: (Document) -> Void
    public var onImportDocument: (() -> Void)?
    public var onDismiss: () -> Void

    @Environment(\.colorScheme) private var scheme
    @State private var mode: StudyDocumentSheetMode
    @State private var searchText: String = ""
    @State private var attachedHeight: CGFloat = 220
    @State private var availableHeight: CGFloat = 240
    @FocusState private var isSearchFieldFocused: Bool

    public init(
        documents: [Document],
        allDocuments: [Document] = [],
        activeDocument: Document?,
        initialMode: StudyDocumentSheetMode = .manage,
        onSwitchDocument: @escaping (Document) -> Void,
        onDetachDocument: @escaping (Document) -> Void,
        onAddExistingDocument: @escaping (Document) -> Void,
        onImportDocument: (() -> Void)? = nil,
        onDismiss: @escaping () -> Void
    ) {
        self.documents = documents
        self.allDocuments = allDocuments
        self.activeDocument = activeDocument
        self._mode = State(initialValue: initialMode)
        self.onSwitchDocument = onSwitchDocument
        self.onDetachDocument = onDetachDocument
        self.onAddExistingDocument = onAddExistingDocument
        self.onImportDocument = onImportDocument
        self.onDismiss = onDismiss
    }

    private var availableDocuments: [Document] {
        let attachedMD5s = Set(documents.map(\.md5))
        let candidates = allDocuments.filter { !attachedMD5s.contains($0.md5) }
        let clean = searchText.trimmingCharacters(in: .whitespacesAndNewlines)
        if clean.isEmpty {
            return candidates
        }
        return candidates.filter { $0.title.localizedCaseInsensitiveContains(clean) }
    }

    public var body: some View {
        Group {
            if mode == .addExisting {
                addExistingView
            } else {
                manageView
            }
        }
        .padding(20)
        .frame(idealWidth: 500, maxWidth: 500)
        #if os(macOS)
        .frame(width: 500)
        #endif
        .background(backgroundColor)
        #if os(iOS)
        .presentationBackground(backgroundColor)
        #endif
    }

    private var backgroundColor: Color { scheme == .dark ? Color(white: 0.12) : Color(white: 0.97) }
    private var rowColor: Color { scheme == .dark ? Color(white: 0.17) : Color(white: 0.98) }
    private var borderColor: Color { scheme == .dark ? Color(white: 0.3) : Color(white: 0.88) }

    // MARK: - Manage View

    @ViewBuilder
    private var manageView: some View {
        VStack(alignment: .leading, spacing: 16) {
            // Header
            HStack {
                Text("Manage Study Documents")
                    .font(.system(size: 15, weight: .bold))
                    .foregroundStyle(Color.primary)

                Spacer()

                Button("Done") {
                    onDismiss()
                }
                .keyboardShortcut(.defaultAction)
                .buttonStyle(.borderedProminent)
                .controlSize(.small)
            }

            Text("Documents attached to this study notebook. Excerpts and notes created across these documents appear on the shared MindMap.")
                .font(.system(size: 11.5))
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)

            // Document List
            if documents.isEmpty {
                VStack(spacing: 8) {
                    Image(systemName: "doc.text")
                        .font(.system(size: 28))
                        .foregroundStyle(.secondary)
                    Text("No documents attached")
                        .font(.system(size: 13, weight: .medium))
                        .foregroundStyle(.secondary)
                }
                .frame(maxWidth: .infinity, minHeight: 140)
                .background(rowColor)
                .clipShape(RoundedRectangle(cornerRadius: 6))
            } else {
                ScrollView {
                    VStack(spacing: 6) {
                        ForEach(documents) { doc in
                            HStack(spacing: 12) {
                                Image(systemName: format(for: doc).symbol)
                                    .font(.system(size: 18))
                                    .foregroundStyle(format(for: doc).iconColor)

                                VStack(alignment: .leading, spacing: 2) {
                                    Text(doc.title)
                                        .font(.system(size: 12.5, weight: .medium))
                                        .lineLimit(1)
                                        .truncationMode(.middle)
                                    metadataText(for: doc)
                                        .font(.system(size: 10.5))
                                        .foregroundStyle(.secondary)
                                }

                                Spacer()

                                if activeDocument?.id == doc.id || activeDocument?.md5 == doc.md5 {
                                    Text("Active")
                                        .font(.system(size: 10.5, weight: .semibold))
                                        .foregroundStyle(Color(red: 0.15, green: 0.45, blue: 0.85))
                                        .padding(.horizontal, 7)
                                        .padding(.vertical, 2.5)
                                        .background(Color(red: 0.15, green: 0.45, blue: 0.85).opacity(0.12), in: Capsule())
                                } else {
                                    Button {
                                        onSwitchDocument(doc)
                                    } label: {
                                        Text("Switch").documentActionTarget()
                                    }
                                    .accessibilityLabel("Switch to " + doc.title)
                                    .buttonStyle(.bordered)
                                    .controlSize(.small)
                                }

                                Button(role: .destructive) {
                                    onDetachDocument(doc)
                                } label: {
                                    Image(systemName: "trash")
                                        .font(.system(size: 11.5))
                                        .foregroundStyle(.secondary)
                                        .documentActionTarget()
                                }
                                .buttonStyle(.plain)
                                .accessibilityLabel("Detach " + doc.title)
                                .help("Detach document from notebook")
                            }
                            .padding(.horizontal, 12)
                            .padding(.vertical, 8)
                            .background(rowColor)
                            .clipShape(RoundedRectangle(cornerRadius: 6))
                            .overlay(
                                RoundedRectangle(cornerRadius: 6)
                                    .stroke(borderColor, lineWidth: 0.75)
                            )
                        }
                    }
                    .padding(.vertical, 2)
                    .onGeometryChange(for: CGFloat.self, of: { $0.size.height }) { attachedHeight = $0 }
                }
                .frame(idealHeight: min(220, attachedHeight), maxHeight: min(220, attachedHeight))
            }

            // Bottom Actions: Add Existing + Import Document
            HStack(spacing: 12) {
                Button {
                    mode = .addExisting
                } label: {
                    Label("Add Document…", systemImage: "plus")
                        .font(.system(size: 12, weight: .medium))
                }
                .buttonStyle(.bordered)
                .controlSize(.regular)
                .help("Add existing documents from library")

                if let onImportDocument {
                    Button {
                        onImportDocument()
                    } label: {
                        Label("Import Document…", systemImage: "square.and.arrow.down")
                            .font(.system(size: 12, weight: .medium))
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.regular)
                    .help("Import a new document from your computer")
                }

                Spacer()
            }
        }
    }

    // MARK: - Add Existing View

    @ViewBuilder
    private var addExistingView: some View {
        VStack(alignment: .leading, spacing: 14) {
            // Header
            HStack(spacing: 8) {
                Button {
                    mode = .manage
                } label: {
                    HStack(spacing: 4) {
                        Image(systemName: "chevron.left")
                            .font(.system(size: 11, weight: .semibold))
                        Text("Manage")
                            .font(.system(size: 12))
                    }.documentActionTarget()
                }
                .buttonStyle(.plain)
                .foregroundStyle(Color.accentColor)
                .accessibilityIdentifier("notebook.manageBack")

                Spacer()

                Text("Add Existing Document")
                    .font(.system(size: 14, weight: .bold))
                    .foregroundStyle(Color.primary)

                Spacer()

                Button("Done") {
                    onDismiss()
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.small)
            }

            // Search Bar with auto-focus
            HStack(spacing: 8) {
                Image(systemName: "magnifyingglass")
                    .font(.system(size: 12))
                    .foregroundStyle(.secondary)

                TextField("Search library documents…", text: $searchText)
                    .textFieldStyle(.plain)
                    .font(.system(size: 12))
                    .focused($isSearchFieldFocused)

                if !searchText.isEmpty {
                    Button {
                        searchText = ""
                    } label: {
                        Image(systemName: "xmark.circle.fill")
                            .font(.system(size: 11))
                            .foregroundStyle(.secondary)
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding(.horizontal, 8)
            .padding(.vertical, 6)
            .background(rowColor)
            .clipShape(RoundedRectangle(cornerRadius: 6))
            .overlay(
                RoundedRectangle(cornerRadius: 6)
                    .stroke(borderColor, lineWidth: 0.75)
            )

            // Document List
            if availableDocuments.isEmpty {
                VStack(spacing: 8) {
                    Image(systemName: searchText.isEmpty ? "checkmark.circle" : "magnifyingglass")
                        .font(.system(size: 28))
                        .foregroundStyle(.secondary)
                    Text(searchText.isEmpty ? "All library documents have been added" : "No matching documents found")
                        .font(.system(size: 13, weight: .medium))
                        .foregroundStyle(.secondary)
                }
                .frame(maxWidth: .infinity, minHeight: 160)
                .background(rowColor)
                .clipShape(RoundedRectangle(cornerRadius: 6))
            } else {
                ScrollView {
                    VStack(spacing: 6) {
                        ForEach(availableDocuments) { doc in
                            HStack(spacing: 12) {
                                Image(systemName: format(for: doc).symbol)
                                    .font(.system(size: 18))
                                    .foregroundStyle(format(for: doc).iconColor)

                                VStack(alignment: .leading, spacing: 2) {
                                    Text(doc.title)
                                        .font(.system(size: 12.5, weight: .medium))
                                        .lineLimit(1)
                                        .truncationMode(.middle)

                                    metadataText(for: doc)
                                        .font(.system(size: 10.5))
                                        .foregroundStyle(.secondary)
                                }

                                Spacer()

                                Button {
                                    onAddExistingDocument(doc)
                                } label: {
                                    HStack(spacing: 4) {
                                        Image(systemName: "plus")
                                            .font(.system(size: 10, weight: .bold))
                                        Text("Add")
                                            .font(.system(size: 11, weight: .semibold))
                                    }.documentActionTarget()
                                }
                                .accessibilityLabel("Add " + doc.title)
                                .buttonStyle(.borderedProminent)
                                .controlSize(.small)
                            }
                            .padding(.horizontal, 12)
                            .padding(.vertical, 8)
                            .background(rowColor)
                            .clipShape(RoundedRectangle(cornerRadius: 6))
                            .overlay(
                                RoundedRectangle(cornerRadius: 6)
                                    .stroke(borderColor, lineWidth: 0.75)
                            )
                        }
                    }
                    .padding(.vertical, 2)
                    .onGeometryChange(for: CGFloat.self, of: { $0.size.height }) { availableHeight = $0 }
                }
                .frame(idealHeight: min(240, availableHeight), maxHeight: min(240, availableHeight))
            }
        }
        .onAppear {
            #if os(macOS)
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.1) {
                isSearchFieldFocused = true
            }
            #endif
        }
    }

    // MARK: - Helpers

    private func format(for doc: Document) -> DocumentFormatStyle {
        if !doc.documentType.isEmpty { return DocumentFormatStyle(doc.documentType) }
        let url = URL(fileURLWithPath: doc.filePath)
        return DocumentFormatStyle(MediaDocumentHelper.documentType(for: url))
    }

    @ViewBuilder
    private func metadataText(for doc: Document) -> some View {
        let docType = format(for: doc).docType
        if docType == "video" {
            Text("Video")
        } else if docType == "audio" {
            Text("Audio")
        } else if docType == "comic" {
            Text("Comic Book (\(doc.totalPages) pages)")
        } else if docType == "epub" {
            Text("EPUB Document (\(doc.totalPages) pages)")
        } else if docType == "mobi" {
            Text("MOBI EBook (\(doc.totalPages) pages)")
        } else if docType == "azw3" {
            Text("AZW3 / KF8 EBook (\(doc.totalPages) pages)")
        } else if docType == "pdb" {
            Text("PalmDOC Book (\(doc.totalPages) pages)")
        } else if docType == "docx" {
            Text("Word Document (\(doc.totalPages) pages)")
        } else if docType == "odt" {
            Text("OpenDocument Text (\(doc.totalPages) pages)")
        } else if docType == "chm" {
            Text("HTML Help Book (\(doc.totalPages) pages)")
        } else if docType == "djvu" {
            Text("DjVu Document (\(doc.totalPages) pages)")
        } else if docType == "latex" {
            Text("LaTeX Document (\(doc.totalPages) pages)")
        } else if docType == "asciidoc" {
            Text("AsciiDoc Book (\(doc.totalPages) pages)")
        } else if docType == "org" {
            Text("Org Mode Book (\(doc.totalPages) pages)")
        } else if docType == "rst" {
            Text("reStructuredText (\(doc.totalPages) pages)")
        } else if docType == "fb2" {
            Text("FB2 Book (\(doc.totalPages) pages)")
        } else if docType == "text" {
            Text("Text Book (\(doc.totalPages) pages)")
        } else if docType == "markdown" {
            Text("Markdown Book (\(doc.totalPages) pages)")
        } else if docType == "rtf" {
            Text("Rich Text (\(doc.totalPages) pages)")
        } else if docType == "html" {
            Text("Web Book (\(doc.totalPages) pages)")
        } else {
            Text("\(doc.totalPages) pages")
        }
    }
}

private extension View {
    @ViewBuilder func documentActionTarget() -> some View {
        #if os(iOS)
        frame(minWidth: 44, minHeight: 44).contentShape(Rectangle())
        #else
        self
        #endif
    }
}
