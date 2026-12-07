import SwiftUI

struct MoveDocumentsToLibrarySheet: View {
    let documents: [Document]
    let libraries: [LibraryEntry]
    let onMove: (LibraryEntry) async throws -> [DocumentLibraryMove.RetainedPDF]

    @Environment(\.dismiss) private var dismiss
    @State private var destinationID: UUID?
    @State private var isMoving = false
    @State private var errorMessage: String?
    @State private var retainedPDFs: [DocumentLibraryMove.RetainedPDF] = []

    private var destination: LibraryEntry? { libraries.first { $0.id == destinationID } }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            if retainedPDFs.isEmpty {
                destinationPicker
            } else {
                moveSummary
            }
        }
        .padding(24)
        .frame(width: 460)
        .interactiveDismissDisabled(isMoving)
    }

    private var moveSummary: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text(documents.count == 1 ? "Document Moved" : "Documents Moved")
                .font(.headline)
            Text("The destination has the documents and their linked notes. These original PDFs are still on disk.")
            ScrollView {
                VStack(alignment: .leading, spacing: 10) {
                    ForEach(Array(retainedPDFs.enumerated()), id: \.offset) { _, pdf in
                        VStack(alignment: .leading, spacing: 3) {
                            Text(pdf.title).fontWeight(.medium)
                            Text(pdf.reason).foregroundStyle(.secondary)
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                    }
                }
            }
            .frame(height: min(180, CGFloat(retainedPDFs.count) * 60))
            HStack {
                Spacer()
                Button("Done") { dismiss() }
                    .keyboardShortcut(.defaultAction)
            }
        }
    }

    private var destinationPicker: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("Move to Library")
                .font(.headline)
            Text(documents.count == 1 ? "Choose a library for “\(documents[0].title)”." : "Choose a library for \(documents.count) selected documents.")
                .lineLimit(2)
            if libraries.isEmpty {
                Text("Add another library in Manage Libraries to move documents.")
                    .foregroundStyle(.secondary)
            } else {
                Text("Linked notes and PDFs stored in this library will move with the selected documents.")
                    .foregroundStyle(.secondary)
                List(libraries, selection: $destinationID) { library in
                    Label(library.displayName, systemImage: library.isBuiltIn ? "house" : "externaldrive")
                        .tag(library.id)
                }
                .frame(height: 152)
                .disabled(isMoving)
                .accessibilityLabel("Destination library")
            }

            if let errorMessage {
                Text(errorMessage)
                    .foregroundStyle(.red)
                    .fixedSize(horizontal: false, vertical: true)
            }
            HStack {
                if isMoving {
                    ProgressView().controlSize(.small)
                    Text("Moving documents…").foregroundStyle(.secondary)
                }
                Spacer()
                Button("Cancel", role: .cancel) { dismiss() }
                    .disabled(isMoving)
                Button("Move") {
                    guard let destination else { return }
                    isMoving = true
                    errorMessage = nil
                    Task {
                        do {
                            retainedPDFs = try await onMove(destination)
                            if retainedPDFs.isEmpty { dismiss() }
                        } catch {
                            errorMessage = error.localizedDescription
                        }
                        isMoving = false
                    }
                }
                .keyboardShortcut(.defaultAction)
                .disabled(destination == nil || isMoving)
            }
        }
    }
}
