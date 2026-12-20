import SwiftUI
import UniformTypeIdentifiers

enum IncomingDocument {
  case book, marginNote

  // MarginNote declares .marginbackupall as a package, outside public.data.
  // Ask for the specific type so Files can select it without allowing every folder.
  private static let backupPackages = [UTType(filenameExtension: "marginbackupall", conformingTo: .item)].compactMap { $0 }
  static let marginNoteImportTypes = [UTType.data] + backupPackages
  static let openTypes = MobileEBook.importTypes + ["marginpkg", "marginnotes", "marginbackup"]
    .compactMap { UTType(filenameExtension: $0) } + backupPackages

  init?(_ url: URL) {
    guard url.isFileURL else { return nil }
    switch url.pathExtension.lowercased() {
    case "marginpkg", "marginnotes", "marginbackup", "marginbackupall": self = .marginNote
    case "pdf": self = .book
    default:
      let type = UTType(filenameExtension: url.pathExtension)
      guard MobileBookFormat(url: url) != nil || type?.conforms(to: .audio) == true
              || type?.conforms(to: .movie) == true else { return nil }
      self = .book
    }
  }

  // A share-sheet handoff can create a disposable copy here even when
  // opening in place is enabled. Never delete a Files provider's original,
  // a directory, or a path through a symlink.
  static func discardInboxCopy(_ url: URL) {
    guard url.isFileURL else { return }
    let inbox = URL.documentsDirectory.resolvingSymlinksInPath().appending(path: "Inbox", directoryHint: .isDirectory)
    guard url.deletingLastPathComponent().lastPathComponent == "Inbox",
          url.deletingLastPathComponent().resolvingSymlinksInPath().path == inbox.path,
          let info = try? url.resourceValues(forKeys: [.isSymbolicLinkKey, .isRegularFileKey]),
          info.isRegularFile == true, info.isSymbolicLink != true else { return }
    try? FileManager.default.removeItem(at: url)
  }
}

extension EnvironmentValues {
  @Entry var openReviewPassage: (@MainActor (NoteCard, Document) -> Void)?
}

struct NotebookLinkError: LocalizedError {
  let errorDescription: String?
}

// Each delivery is a new navigation, even when the user follows the same
// link twice after panning away or opening a different child map.
struct NotebookLink: Hashable {
  let delivery = UUID()
  let topic: UUID
  let card: UUID?

  let sourceDocument: UUID?

  init(_ url: URL, db: Database, sourceDocument: UUID? = nil) throws {
    self.sourceDocument = sourceDocument
    guard url.scheme?.lowercased() == "margin-graph", url.user == nil, url.password == nil,
          url.port == nil, url.pathComponents.filter({ $0 != "/" }).count == 1,
          let destination = DeepLinkHandler.parse(url) else {
      throw NotebookLinkError(errorDescription: "This MarginGraph link is invalid.")
    }
    switch destination {
    case .openZettel:
      throw NotebookLinkError(errorDescription: "Open this link in Notes.")
    case .openTopic(let id):
      guard try db.getTopic(id: id) != nil else {
        throw NotebookLinkError(errorDescription: "This notebook is unavailable in the current library. Switch libraries or import the notebook.")
      }
      topic = id
      card = nil
    case .openCard(let id):
      let linked = try LinkedDestination(id, db: db)
      topic = linked.topic.id
      card = linked.cardID
    }
  }
}

struct CopyDeepLink: View {
  let url: URL
  var title = "Copy Deep Link"

  var body: some View {
    Button(title, systemImage: "link") {
      UIPasteboard.general.items = [["public.url": url, "public.utf8-plain-text": url.absoluteString]]
      UIAccessibility.post(notification: .announcement, argument: "Link copied")
    }
  }
}

// Scope delivery to the receiving window. Replacing a navigation path while
// a sheet is editing a card, drawing or import can discard unsaved changes.
struct PresentationWindow: UIViewRepresentable {
  final class Probe {
    weak var view: UIView?
  }
  let probe: Probe
  func makeUIView(context: Context) -> UIView {
    let view = UIView()
    probe.view = view
    return view
  }
  func updateUIView(_ view: UIView, context: Context) {}
}

// A PDF scan can still be preparing its next question between two alerts.
struct CheckingAnnotations: PreferenceKey {
  static let defaultValue = false
  static func reduce(value: inout Bool, nextValue: () -> Bool) {
    value = nextValue() || value
  }
}

// A sheet owns its own key commands. Inline drafts and selections need
// the same protection even though they don't present a view controller.
struct LibraryCommandsSuspended: PreferenceKey {
  static let defaultValue = false
  static func reduce(value: inout Bool, nextValue: () -> Bool) {
    value = nextValue() || value
  }
}

// Route Escape to Notes overlays using the same window host as shelf menus.
struct WorkspaceDismissal: PreferenceKey {
  static var defaultValue: (() -> Void)? { nil }
  static func reduce(value: inout (() -> Void)?, nextValue: () -> (() -> Void)?) {
    value = nextValue() ?? value
  }
}

// A zero-sized SwiftUI shortcut button can shadow the real Manage Libraries
// action in the accessibility tree. Register directly on the receiving
// window's controller without taking first responder from the current pane.
struct LibraryKeys: UIViewRepresentable {
  let enabled: Bool
  let dismissMenu: (() -> Void)?
  let perform: (LibraryCommand) -> Void

  final class Host: UIView {
    static let active = NSMapTable<UIWindow, Host>.weakToWeakObjects()
    private weak var controller: UIViewController?
    var action: ((LibraryCommand) -> Void)?
    var dismissMenu: (() -> Void)?
    private var menuOpen = false
    private lazy var escape: UIKeyCommand = {
      let command = UIKeyCommand(input: UIKeyCommand.inputEscape, modifierFlags: [],
                                 action: #selector(UIWindow.performLibraryCommand(_:)))
      command.wantsPriorityOverSystemBehavior = true
      return command
    }()
    private lazy var commands = LibraryCommand.allCases.map { item in
      let key = item.shortcut
      var flags: UIKeyModifierFlags = .command
      if key.modifiers.contains(.shift) { flags.insert(.shift) }
      let command = UIKeyCommand(input: String(key.key.character), modifierFlags: flags,
                                 action: #selector(UIWindow.performLibraryCommand(_:)))
      command.discoverabilityTitle = item.rawValue
      return command
    }

    override func didMoveToWindow() {
      super.didMoveToWindow()
      updateCommands()
    }

    func updateCommands() {
      let next = action == nil && dismissMenu == nil ? nil : window?.rootViewController
      guard next !== controller || menuOpen != (dismissMenu != nil) else { return }
      if let controller {
        (menuOpen ? [escape] : commands).forEach(controller.removeKeyCommand)
        if let prior = controller.viewIfLoaded?.window, Self.active.object(forKey: prior) === self {
          Self.active.removeObject(forKey: prior)
        }
      }
      controller = next
      menuOpen = dismissMenu != nil
      if let next, let window {
        Self.active.setObject(self, forKey: window)
        (menuOpen ? [escape] : commands).forEach(next.addKeyCommand)
      }
    }
  }

  func makeUIView(context: Context) -> Host { Host() }
  func updateUIView(_ view: Host, context: Context) {
    view.action = enabled ? perform : nil
    view.dismissMenu = dismissMenu
    view.updateCommands()
  }
  static func dismantleUIView(_ view: Host, coordinator: ()) {
    view.action = nil
    view.dismissMenu = nil
    view.updateCommands()
  }
}

private extension UIWindow {
  @objc func performLibraryCommand(_ command: UIKeyCommand) {
    guard let root = rootViewController, root.presentedViewController == nil, root.transitionCoordinator == nil,
          let host = LibraryKeys.Host.active.object(forKey: self), host.window === self else { return }
    if command.input == UIKeyCommand.inputEscape {
      func hasMarkedText(_ view: UIView) -> Bool {
        if view.isFirstResponder { return (view as? UITextInput)?.markedTextRange != nil }
        return view.subviews.contains(where: hasMarkedText)
      }
      guard !hasMarkedText(self) else { return }
      host.dismissMenu?()
      return
    }
    guard let item = LibraryCommand.allCases.first(where: {
      String($0.shortcut.key.character) == command.input
        && $0.shortcut.modifiers.contains(.shift) == command.modifierFlags.contains(.shift)
    }) else { return }
    host.action?(item)
  }
}

struct NotebookNavigation: ViewModifier {
  @EnvironmentObject private var store: Store
  @State private var probe = PresentationWindow.Probe()
  @State private var pending: [Request] = []
  @State private var checkingAnnotations = false
  @State private var suspended = false
  @State private var pickingDocuments = false
  @State private var pickerTarget: (library: UUID, folder: UUID?)?
  @Binding var createdTopic: UUID?
  let dismissShelfMenu: (() -> Void)?
  @Binding var managingLibraries: Bool
  @Binding var choosingDestination: Bool
  let mountedLibrary: UUID?
  let folder: UUID?
  let blocked: Bool
  let receivesShortcuts: Bool
  let openShortcut: (ShelfShortcut) -> Void
  @Environment(\.scenePhase) private var phase
  let openFile: (URL, UUID?) -> Void
  let openZettel: (UUID) -> Void
  let open: (NavigationPath) -> Void

  private var available: Bool {
    mountedLibrary == store.library.id && store.db != nil && !store.busy && store.error == nil && !store.cloud.presented
      && !blocked && dismissShelfMenu == nil && !checkingAnnotations && !managingLibraries && !choosingDestination && !pickingDocuments
  }

  private var ready: UUID? {
    guard available else { return nil }
    return pending.first?.id ?? createdTopic.flatMap { id in
      store.topics.contains(where: { $0.id == id }) ? id : nil
    }
  }

  private struct Request: Identifiable {
    let id = UUID()
    let url: URL
    var sourceDocument: UUID?
    var library: UUID?
    var folder: UUID?
  }

  private func enqueue(_ urls: [URL]) {
    guard let target = pickerTarget else { return }
    // Opening a duplicate can navigate to its original folder. Keep the
    // destination chosen for the whole batch before opening the first file.
    pending.append(contentsOf: urls.map { Request(url: $0, library: target.library, folder: target.folder) })
  }

  private func showPicker() {
    pickerTarget = (store.library.id, folder)
    #if DEBUG
    if CommandLine.arguments.contains("-isolatedStudyTest"), CommandLine.arguments.contains("-sampleOpenDocuments") {
      store.run {
        let original = LibraryStorage.current.temporaryDirectory.appending(path: "Field notes.pdf")
        enqueue([original, try samplePDF(numbered: true)])
      }
      return
    }
    #endif
    pickingDocuments = true
  }

  // Register once per window, including when the shelf is behind a reader.
  // Reuse the Open In queue so each selection waits for the previous
  // document's copy, conversion and highlight questions to finish.
  private func commands(dismissWorkspace: (() -> Void)?) -> some View {
    LibraryKeys(enabled: available && !suspended && pending.isEmpty && createdTopic == nil,
                dismissMenu: dismissShelfMenu ?? dismissWorkspace) { command in
      switch command {
      case .open: showPicker()
      case .backup: choosingDestination = true
      case .manage: managingLibraries = true
      }
    }
    .frame(width: 0, height: 0).allowsHitTesting(false)
    .fileImporter(isPresented: $pickingDocuments, allowedContentTypes: IncomingDocument.openTypes,
                  allowsMultipleSelection: true) { result in
      store.run { enqueue(try result.get()) }
    }
  }

  func body(content: Content) -> some View {
    content
      .onPreferenceChange(CheckingAnnotations.self) { checkingAnnotations = $0 }
      .onPreferenceChange(LibraryCommandsSuspended.self) { suspended = $0 }
      .backgroundPreferenceValue(WorkspaceDismissal.self) { commands(dismissWorkspace: $0) }
      .background(PresentationWindow(probe: probe).frame(width: 0, height: 0).allowsHitTesting(false))
      .environment(\.openReviewPassage) { card, book in
        pending.append(Request(url: card.deepLinkURL, sourceDocument: book.id, library: store.library.id))
      }
      .onOpenURL { url in
        guard url.isFileURL || url.scheme?.lowercased() == "margin-graph" else { return }
        // A cold launch may deliver the URL before the startup library opens.
        pending.append(Request(url: url, library: store.db == nil ? nil : store.library.id, folder: folder))
      }
      // Only the library scene consumes foreground shortcuts. Keep reader
      // drafts and sheets intact, even for a delivery during a transition.
      .task(id: receivesShortcuts && available && !suspended && ready == nil && phase == .active
            ? store.shortcut?.id : nil) {
        guard receivesShortcuts, available, !suspended, ready == nil, phase == .active,
              let request = store.shortcut else { return }
        while !Task.isCancelled {
          if let root = probe.view?.window?.rootViewController,
             root.presentedViewController == nil, root.transitionCoordinator == nil {
            guard store.shortcut?.id == request.id else { return }
            store.shortcut = nil
            if request.library == nil || request.library == store.library.id { openShortcut(request) }
            return
          }
          do { try await Task.sleep(for: .milliseconds(150)) } catch { return }
        }
      }
      .task(id: ready) {
        guard let delivery = ready else { return }
        // Pushing from the Create alert can leave the shelf visible on
        // iPad. Wait for dismissal just as we do for incoming links.
        while !Task.isCancelled {
          if let root = probe.view?.window?.rootViewController, root.presentedViewController == nil,
             root.transitionCoordinator == nil, !store.busy, let db = store.db {
            guard ready == delivery else { return }
            if let request = pending.first {
              pending.removeFirst()
              guard request.library == nil || request.library == store.library.id else {
                if request.url.isFileURL {
                  IncomingDocument.discardInboxCopy(request.url)
                  store.error = "The active library changed. Open the file again."
                }
                return
              }
              if request.url.isFileURL {
                openFile(request.url, request.folder)
                return
              }
              if case .openZettel(let id) = DeepLinkHandler.parse(request.url) {
                createdTopic = nil
                openZettel(id)
                return
              }
              store.run {
                let link = try NotebookLink(request.url, db: db, sourceDocument: request.sourceDocument)
                createdTopic = nil
                open(NavigationPath([link]))
              }
            } else if let topic = createdTopic {
              createdTopic = nil
              open(NavigationPath([topic]))
            }
            return
          }
          do { try await Task.sleep(for: .milliseconds(200)) } catch { return }
        }
      }
  }
}
