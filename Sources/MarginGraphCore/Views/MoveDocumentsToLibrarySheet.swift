import SwiftUI

struct MoveDocumentsToLibrarySheet<Destination: Identifiable>: View where Destination.ID == UUID {
    let documents: [Document]
    let libraries: [Destination]
    let label: (Destination) -> Label<Text, Image>
    let onMove: @MainActor (Destination) async throws -> [DocumentLibraryMove.RetainedPDF]

    @Environment(\.dismiss) private var dismiss
    @State private var destinationID: UUID?
    @State private var isMoving = false
    @State private var errorMessage: String?
    @State private var retained: [DocumentLibraryMove.RetainedPDF] = []

    private var destination: Destination? { libraries.first { $0.id == destinationID } }
    private let listHeight: CGFloat = 152
    private let panelWidth: CGFloat = 460

    #if os(iOS)
    @ScaledMetric(relativeTo: .body) private var textSize: CGFloat = 13
    #endif

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text(retained.isEmpty ? "Move to Library" : (documents.count == 1 ? "Document Moved" : "Documents Moved"))
                #if os(iOS)
                .bold()
                #else
                .font(.headline)
                #endif
                .accessibilityAddTraits(.isHeader)
            #if os(iOS)
            // Keep the footer in reach even in landscape or with large text.
            // Short windows get one scroll surface instead of nested lists.
            ScrollViewReader { proxy in
                ViewThatFits(in: .vertical) {
                    details(bounded: true).fixedSize(horizontal: false, vertical: true)
                    ScrollView { details(bounded: false) }
                }
                .onGeometryChange(for: CGSize.self) { $0.size } action: { _ in
                    if errorMessage != nil { proxy.scrollTo("move.error") }
                    else if let destinationID { proxy.scrollTo(destinationID, anchor: .center) }
                }
                .onChange(of: errorMessage) { _, message in
                    if message != nil { proxy.scrollTo("move.error") }
                }
            }
            #else
            details(bounded: true)
            #endif
            footer
        }
        .padding(24)
        #if os(iOS)
        .font(.system(size: textSize))
        .frame(maxWidth: panelWidth)
        .background {
            RoundedRectangle(cornerRadius: 14).fill(Color(uiColor: .systemBackground))
                .shadow(color: .black.opacity(0.18), radius: 20, y: 8)
        }
        .padding(8)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(.black.opacity(0.3), ignoresSafeAreaEdges: .all)
        .presentationBackground(.clear)
        .accessibilityAction(.escape) { if !isMoving { dismiss() } }
        #else
        .frame(width: panelWidth)
        #endif
        .interactiveDismissDisabled(isMoving)
    }

    private func details(bounded: Bool) -> some View {
        VStack(alignment: .leading, spacing: 14) {
            if retained.isEmpty {
                Text(documents.count == 1 ? "Choose a library for “\(documents[0].title)”." : "Choose a library for \(documents.count) selected documents.")
                    .lineLimit(bounded ? 2 : nil)
                if libraries.isEmpty {
                    Text("Add another library in Manage Libraries to move documents.")
                        .foregroundStyle(.secondary)
                } else {
                    #if os(iOS)
                    Text("Files and linked notes move together. Links between moved cards and cards left behind will be removed.")
                        .foregroundStyle(.secondary)
                    #else
                    Text("Linked notes and PDFs stored in this library will move with the selected documents.")
                        .foregroundStyle(.secondary)
                    #endif
                    destinations(bounded: bounded).disabled(isMoving)
                }
                if let errorMessage {
                    Text(errorMessage).foregroundStyle(.red)
                        .fixedSize(horizontal: false, vertical: true)
                        .id("move.error")
                }
            } else {
                Text("The destination has the documents and their linked notes. These original files are still on disk.")
                if bounded {
                    ScrollView { retainedFiles }
                        .frame(height: min(180, CGFloat(retained.count) * 60))
                } else {
                    retainedFiles
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private var retainedFiles: some View {
        VStack(alignment: .leading, spacing: 10) {
            ForEach(Array(retained.enumerated()), id: \.offset) { _, file in
                VStack(alignment: .leading, spacing: 3) {
                    Text(file.title).fontWeight(.medium)
                    Text(file.reason).foregroundStyle(.secondary)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
    }

    @ViewBuilder private func destinations(bounded: Bool) -> some View {
        #if os(iOS)
        let rows = VStack(spacing: 0) {
            ForEach(libraries) { library in
                let selected = destinationID == library.id
                Button {
                    destinationID = library.id
                    errorMessage = nil
                } label: {
                    label(library)
                        .labelStyle(DestinationLabelStyle(selected: selected))
                        .padding(.horizontal, 6)
                        .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
                        .background(selected ? ShelfButtonStyle.blue : Color.clear, in: RoundedRectangle(cornerRadius: 5))
                        .overlay(alignment: .bottom) {
                            if !selected && library.id != libraries.last?.id {
                                Divider().padding(.horizontal, 6).allowsHitTesting(false)
                            }
                        }
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityAddTraits(selected ? .isSelected : [])
                .id(library.id)
            }
        }
        .padding(.horizontal, 10)
        if bounded {
            ScrollView { rows }.frame(height: listHeight)
        } else {
            rows
        }
        #else
        List(libraries, selection: $destinationID) { library in
            label(library).tag(library.id)
        }
        .frame(height: listHeight)
        .accessibilityLabel("Destination library")
        #endif
    }

    #if os(iOS)
    private struct DestinationLabelStyle: LabelStyle {
        let selected: Bool
        @Environment(\.accessibilityDifferentiateWithoutColor) private var differentiate

        func makeBody(configuration: Configuration) -> some View {
            HStack(spacing: 6) {
                configuration.icon.foregroundStyle(selected ? Color.white : ShelfButtonStyle.blue)
                configuration.title
                if differentiate && selected { Image(systemName: "checkmark").accessibilityHidden(true) }
            }
            .foregroundStyle(selected ? Color.white : Color.primary)
        }
    }
    #endif

    private var footer: some View {
        HStack {
            if isMoving {
                ProgressView().controlSize(.small)
                Text("Moving documents…").foregroundStyle(.secondary)
            }
            Spacer(minLength: 0)
            if retained.isEmpty {
                Button("Cancel", role: .cancel) { dismiss() }
                    .disabled(isMoving)
                    #if os(iOS)
                    .buttonStyle(ShelfButtonStyle())
                    #endif
            }
            Button(retained.isEmpty ? "Move" : "Done") {
                if retained.isEmpty { move() } else { dismiss() }
            }
            .keyboardShortcut(.defaultAction)
            .disabled(isMoving || (retained.isEmpty && (destination == nil || documents.isEmpty)))
            #if os(iOS)
            .buttonStyle(ShelfButtonStyle(kind: .prominent))
            #endif
        }
    }

    private func move() {
        guard !isMoving, let destination else { return }
        isMoving = true
        errorMessage = nil
        Task {
            defer { isMoving = false }
            do {
                retained = try await onMove(destination)
                if retained.isEmpty { dismiss() }
            } catch {
                errorMessage = error.localizedDescription
            }
        }
    }
}
