import SwiftUI
import UniformTypeIdentifiers

// Start each provider load during the drop gesture. File representations
// expire when the provider's callback returns, even if a conversion is queued.
struct ShelfDrop {
  static let types = MobileEBook.importTypes + [.fileURL]

  private struct File: Sendable {
    let name: String
    let staged: URL

    init(source: URL, suggestedName: String?, type: UTType?) throws {
      guard source.isFileURL else { throw DatabaseError.open("Drop a file from Files.") }
      let suggested = suggestedName?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
      let leaf = (suggested as NSString).lastPathComponent
      let base = ["", ".", "..", "/"].contains(leaf) ? source.lastPathComponent : leaf
      var original = URL(fileURLWithPath: base)
      if !Self.supported(original) {
        let suffix = Self.supported(source) ? source.pathExtension : type?.preferredFilenameExtension
        if let suffix { original.appendPathExtension(suffix) }
      }
      guard Self.supported(original) else {
        throw DatabaseError.open("Choose a PDF, ebook, audio or video file.")
      }
      name = original.lastPathComponent
      let copy = URL.temporaryDirectory.appending(path: UUID().uuidString)
        .appendingPathExtension(FictionBookPublication.sourceExtension(original))
      func stage(_ source: URL) throws {
        let info = try source.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey])
        guard info.isRegularFile == true, info.isSymbolicLink != true else {
          throw DatabaseError.open("Drop individual files instead of folders or links.")
        }
        do { try FileManager.default.copyItem(at: source, to: copy) }
        catch {
          try? FileManager.default.removeItem(at: copy)
          throw error
        }
      }
      if type == nil {
        // URL-only providers can point to an original managed by iCloud.
        try ReferenceUpdate.coordinated(source, writing: false, stage)
      } else {
        try stage(source)
      }
      staged = copy
    }

    private static func supported(_ url: URL) -> Bool {
      if MobileBookFormat(url: url) != nil || url.pathExtension.lowercased() == "pdf" { return true }
      guard let type = UTType(filenameExtension: url.pathExtension) else { return false }
      return type.conforms(to: .audio) || type.conforms(to: .movie)
    }
  }

  private struct Request {
    let label: String
    let files: AsyncThrowingStream<File, Error>

    init(_ provider: NSItemProvider) {
      let name = provider.suggestedName
      label = name ?? "File"
      files = AsyncThrowingStream { stream in
        let url = provider.hasItemConformingToTypeIdentifier(UTType.url.identifier)
        let type = provider.registeredTypeIdentifiers.compactMap { UTType($0) }.first { offered in
          // Dragged links often include a plain-text rendering of the URL.
          if url && offered.conforms(to: .plainText) { return false }
          return MobileEBook.importTypes.contains { offered.conforms(to: $0) }
        }
        @Sendable func receive(_ url: URL?, _ error: Error?) {
          do {
            guard let url else { throw error ?? DatabaseError.open("Could not read this file.") }
            let file = try File(source: url, suggestedName: name, type: type)
            stream.yield(file)
            stream.finish()
          } catch { stream.finish(throwing: error) }
        }
        if let type {
          provider.loadFileRepresentation(forTypeIdentifier: type.identifier, completionHandler: receive)
        } else if provider.hasItemConformingToTypeIdentifier(UTType.fileURL.identifier) {
          _ = provider.loadObject(ofClass: URL.self, completionHandler: receive)
        } else {
          stream.finish(throwing: DatabaseError.open("Unsupported document type."))
        }
      }
    }
  }

  struct Report {
    var added: [UUID] = []
    var existing: [UUID] = []
    var failures: [String] = []
    var message: String? {
      if failures.isEmpty, existing.isEmpty { return nil }
      if added.isEmpty, failures.isEmpty, existing.count == 1 {
        return "This book is already in the library. Its folder is unchanged."
      }
      var lines = ["Imported \(added.count)."]
      if !existing.isEmpty { lines.append("Already in the library: \(existing.count). Folders are unchanged.") }
      lines.append(contentsOf: failures.prefix(4))
      if failures.count > 4 { lines.append("And \(failures.count - 4) more files could not be imported.") }
      return lines.joined(separator: "\n")
    }
  }

  private let requests: [Request]

  init(_ providers: [NSItemProvider]) {
    requests = providers.map(Request.init)
  }

  // Convert one file at a time in the user's order. A malformed document
  // must not discard the other files or move an existing book between folders.
  func apply(to library: Library, db: Database, folder: UUID?, known: Set<UUID>) async -> Report {
    var report = Report()
    var seen = known
    for request in requests {
      var label = request.label
      do {
        for try await file in request.files {
          defer { try? FileManager.default.removeItem(at: file.staged) }
          label = file.name
          let book = try await library.importStagedSource(file.staged, originalName: file.name, db: db, folder: folder)
          if seen.insert(book.id).inserted { report.added.append(book.id) }
          else { report.existing.append(book.id) }
        }
      } catch { report.failures.append(label + " — " + error.localizedDescription) }
    }
    return report
  }
}

extension Store {
  func dropBooks(_ providers: [NSItemProvider], folder: UUID?, reveal: @escaping (UUID, [Document]) -> Void) -> Bool {
    guard let db, !busy, !providers.isEmpty else { return false }
    let target = library
    let known = Set(books.map(\.id))
    busy = true
    let batch = ShelfDrop(providers)
    Task {
      defer { busy = false }
      let report = await Task.detached(priority: .userInitiated) {
        await batch.apply(to: target, db: db, folder: folder, known: known)
      }.value
      guard self.db === db, self.library.id == target.id else { return }
      run {
        try refresh()
        if let book = report.added.first ?? report.existing.first {
          let catalog = Dictionary(uniqueKeysWithValues: books.map { ($0.id, $0) })
          reveal(book, report.added.compactMap { catalog[$0] })
        }
        error = report.message
      }
    }
    return true
  }
}

#if DEBUG
// Isolated UI tests drag a separate Files-style item into the actual shelf.
struct ShelfDropSample: UIViewRepresentable {
  func makeCoordinator() -> Source { Source() }

  func makeUIView(context: Context) -> UILabel {
    let label = UILabel()
    label.text = "Shoreline.pdf"
    label.accessibilityIdentifier = "drop-source"
    label.isUserInteractionEnabled = true
    let drag = UIDragInteraction(delegate: context.coordinator)
    drag.isEnabled = true
    label.addInteraction(drag)
    return label
  }

  func updateUIView(_ view: UILabel, context: Context) {}

  final class Source: NSObject, UIDragInteractionDelegate {
    func dragInteraction(_ interaction: UIDragInteraction, itemsForBeginning session: UIDragSession) -> [UIDragItem] {
      func item(_ name: String, _ file: URL) -> UIDragItem {
        let provider = NSItemProvider()
        provider.suggestedName = name
        provider.registerFileRepresentation(forTypeIdentifier: UTType.pdf.identifier, fileOptions: [], visibility: .all) { handler in
          handler(file, false, nil)
          return nil
        }
        return UIDragItem(itemProvider: provider)
      }
      do {
        let sample = try samplePDF(numbered: true)
        if CommandLine.arguments.contains("-markedBatch") {
          let dir = URL.temporaryDirectory
          let first = try annotatedSample(sample, in: dir)
          let second = try annotatedSample(sample, in: dir, consecutive: true, name: "Shoreline")
          return [item("Coast.pdf", first), item("Shoreline.pdf", second), item("Copy.pdf", first)]
        }
        return [item("Shoreline.pdf", sample)]
      } catch { return [] }
    }
  }
}
#endif
