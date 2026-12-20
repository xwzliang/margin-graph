import AppIntents
import SwiftUI

struct ShelfShortcut: Hashable, Identifiable {
  enum Destination: Hashable { case due, search(String) }
  let id = UUID()
  let destination: Destination
  let library: UUID?
}

extension Store {
  func route(_ destination: ShelfShortcut.Destination) {
    shortcut = ShelfShortcut(destination: destination, library: db == nil ? nil : library.id)
  }

  @discardableResult
  func captureThought(_ text: String) throws -> UUID {
    guard !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
      throw ZettelValidationError(message: "Write a thought first.")
    }
    guard !busy else { throw ZettelValidationError(message: "Wait for the library to finish opening.") }
    // A Lock Screen request may precede the first scene. Reuse a live
    // connection or open only the registered startup database, without
    // hydrating the shelf or creating a new library under data protection.
    let connection: Database
    if let db { connection = db }
    else {
      let target = startupLibrary
      guard libraries.contains(where: { $0.id == target.id }),
            FileManager.default.isWritableFile(atPath: target.database.path) else {
        throw DatabaseError.open("Unlock your device and open a library in MarginGraph first.")
      }
      connection = try target.open()
    }
    let note = ZettelNote(kind: .fleeting, body: text)
    _ = try connection.editNote(note, expected: nil, syncTitle: false)
    capturedThought = note.id
    return note.id
  }
}

struct CaptureThoughtIntent: AppIntent {
  static let title: LocalizedStringResource = "Capture Fleeting Note"
  static let description = IntentDescription("Save a thought to Fleeting in the active MarginGraph library.")
  @Parameter(title: "Thought", requestValueDialog: "What would you like to remember?") var thought: String
  static var parameterSummary: some ParameterSummary { Summary("Capture \(\.$thought)") }

  @MainActor func perform() async throws -> some IntentResult & ProvidesDialog {
    try Store.shared.captureThought(thought)
    return .result(dialog: "Saved to Fleeting.")
  }
}

struct OpenDueIntent: AppIntent {
  static let title: LocalizedStringResource = "Open Due Reviews"
  static let openAppWhenRun = true
  @MainActor func perform() async throws -> some IntentResult {
    Store.shared.route(.due)
    return .result()
  }
}

struct SearchLibraryIntent: AppIntent {
  static let title: LocalizedStringResource = "Search MarginGraph"
  static let openAppWhenRun = true
  @Parameter(title: "Search", requestValueDialog: "What are you looking for?") var query: String
  static var parameterSummary: some ParameterSummary { Summary("Search MarginGraph for \(\.$query)") }

  @MainActor func perform() async throws -> some IntentResult {
    Store.shared.route(.search(query.trimmingCharacters(in: .whitespacesAndNewlines)))
    return .result()
  }
}

struct MarginGraphShortcuts: AppShortcutsProvider {
  static var appShortcuts: [AppShortcut] {
    AppShortcut(intent: CaptureThoughtIntent(), phrases: ["Capture a thought in \(.applicationName)"],
                shortTitle: "Capture Fleeting Note", systemImageName: "bolt.fill")
    AppShortcut(intent: OpenDueIntent(), phrases: ["Open due reviews in \(.applicationName)"],
                shortTitle: "Open Due Reviews", systemImageName: "rectangle.stack")
    AppShortcut(intent: SearchLibraryIntent(), phrases: ["Search \(.applicationName)"],
                shortTitle: "Search MarginGraph", systemImageName: "magnifyingglass")
  }
}

@MainActor enum MobileFeedback {
  static func saved() {
    UIImpactFeedbackGenerator(style: .soft).impactOccurred(intensity: 0.55)
  }
}

// Keep unbound shelves local. Recheck the database and binding when the
// refresh actually fires, as the user may switch libraries during a drag.
struct PullToSync: ViewModifier {
  @Environment(\.marginCloud) private var cloud
  @EnvironmentObject private var store: Store
  @State private var completed: Date?

  func body(content: Content) -> some View {
    if let cloud, let space = cloud.boundSpace, let db = store.db {
      content.scrollBounceBehavior(.always, axes: .vertical)
        .refreshable {
          if let stamp = await store.refreshShelf(database: db, space: space) { completed = stamp }
        }
        .overlay(alignment: .top) {
          if let completed, cloud.lastSync == completed {
            Text("Sync complete").font(.callout.weight(.medium)).padding(10)
              .background(.regularMaterial, in: Capsule()).padding(8).allowsHitTesting(false)
              .task(id: completed) {
                do { try await Task.sleep(for: .seconds(3)) } catch { return }
                if self.completed == completed { self.completed = nil }
              }
          }
        }
    } else { content }
  }
}

extension Store {
  func refreshShelf(database: Database, space: CloudLibrarySpace) async -> Date? {
    guard database === db, cloud.isBound(to: database, space: space), !busy, !cloud.busy,
          !cloud.presented, !Task.isCancelled else { return nil }
    let previous = cloud.lastSync
    await cloud.run()
    guard database === db, cloud.isBound(to: database, space: space), !Task.isCancelled else { return nil }
    if cloud.error != nil { cloud.show(); return nil }
    guard let stamp = cloud.lastSync, stamp != previous else { return nil }
    UIAccessibility.post(notification: .announcement, argument: "Sync complete")
    return stamp
  }
}
