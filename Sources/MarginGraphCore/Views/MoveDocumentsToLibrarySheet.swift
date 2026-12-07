import SwiftUI

struct MoveDocumentsToLibrarySheet: View {
    let documents: [Document]
    let libraries: [LibraryEntry]
    let onMove: (LibraryEntry) async throws -> Void

    @Environment(\.dismiss) private var dismiss
    @State private var destinationID: UUID?
    @State private var isMoving = false
    @State private var errorMessage: String?

    private var destination: LibraryEntry? { libraries.first { $0.id == destinationID } }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("Move to Library")
                .font(.headline)
            Text(documents.count == 1 ? "Choose a library for “\(documents[0].title)”." : "Choose a library for \(documents.count) selected documents.")
                .lineLimit(2)
            if libraries.isEmpty {
                Text("Add another library in Manage Libraries to move documents.")
                    .foregroundStyle(.secondary)
            } else {
                Text("Notes linked to these documents will move with them.")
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
                            try await onMove(destination)
                        } catch {
                            errorMessage = error.localizedDescription
                            isMoving = false
                        }
                    }
                }
                .keyboardShortcut(.defaultAction)
                .disabled(destination == nil || isMoving)
            }
        }
        .padding(24)
        .frame(width: 460)
        .interactiveDismissDisabled(isMoving)
    }
}
