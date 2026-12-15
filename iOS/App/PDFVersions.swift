import PDFKit
import SwiftUI
import UniformTypeIdentifiers

extension Document {
  var originalPDFName: String { id.uuidString + ".pdf" }

  // Never follow an arbitrary path from an imported catalog.
  func ownsPDF(_ name: String) -> Bool {
    if name == originalPDFName { return true }
    let prefix = id.uuidString + "-"
    guard name.hasPrefix(prefix), name.hasSuffix(".pdf"),
      let revision = UUID(uuidString: String(name.dropFirst(prefix.count).dropLast(4)))
    else { return false }
    return name == prefix + revision.uuidString + ".pdf"
  }
}

extension Library {
  func versions(_ book: Document, db: Database, at key: String? = nil) throws -> (
    previous: String?, next: String?
  ) {
    let path = key ?? source(book).lastPathComponent
    let pair = try PDFRevision.history(path, hash: book.md5, in: db)
    return (
      pair.previous.flatMap { book.ownsPDF($0) ? $0 : nil },
      pair.next.flatMap { book.ownsPDF($0) ? $0 : nil }
    )
  }

  func otherVersions(_ book: Document, db: Database) throws -> Set<String> {
    let active = source(book).lastPathComponent
    var seen: Set<String> = [active]
    var pending = [active]
    while let key = pending.popLast() {
      let pair = try versions(book, db: db, at: key)
      for name in [pair.previous, pair.next].compactMap({ $0 }) where seen.insert(name).inserted {
        pending.append(name)
      }
    }
    seen.remove(active)
    return seen
  }
}

// The picker grant only needs to last through the copy. A cancelled preview
// owns its temporary directory and never writes to the catalog.
final class PendingPDF: Sendable {
  let book: Document
  let library: Library
  let action: PDFRevision.Action
  let url: URL
  let name: String
  let count: Int

  convenience init(book: Document, library: Library, action: PDFRevision.Action, url input: URL) throws {
    guard action != .replace || book.supportsPDFReplacement else {
      throw DatabaseError.open("Only an original PDF document can be replaced with another PDF.")
    }
    try self.init(book: book, library: library, action: action, candidateURL: input)
  }

  // Ink and text boxes create a new version of the same rendered pages.
  convenience init(book: Document, library: Library, annotatedPDF: URL) throws {
    try self.init(book: book, library: library, action: .replace, candidateURL: annotatedPDF)
  }

  private init(book: Document, library: Library, action: PDFRevision.Action, candidateURL input: URL) throws {
    guard !book.isMedia else { throw ReplacementError.unreadableOriginal }
    self.book = book
    self.library = library
    self.action = action
    name = input.lastPathComponent
    let candidate: URL
    if action == .replace {
      candidate = try SharedFile("Candidate.pdf").url
    } else {
      guard book.ownsPDF(input.lastPathComponent) else { throw ReplacementError.documentChanged }
      candidate = library.root.appending(path: input.lastPathComponent)
    }
    do {
      if action == .replace {
        try withFile(input) { try Library.copyFile(input, to: candidate) }
      }
      count = try Self.validate(original: library.source(book), candidate: candidate).after.pageCount
      url = candidate
    } catch {
      if action == .replace {
        try? FileManager.default.removeItem(at: candidate.deletingLastPathComponent())
      }
      throw error
    }
  }

  deinit {
    if action == .replace {
      try? FileManager.default.removeItem(at: url.deletingLastPathComponent())
    }
  }

  private static func validate(original: URL, candidate: URL) throws -> (before: PDFDocument, after: PDFDocument) {
    guard let before = PDFDocument(url: original), !before.isLocked, before.pageCount > 0 else {
      throw ReplacementError.unreadableOriginal
    }
    guard let after = PDFDocument(url: candidate), !after.isLocked, after.pageCount > 0 else {
      throw ReplacementError.unreadableReplacement
    }
    try PDFRevision.validate(after, against: before)
    return (before, after)
  }

  func apply(db: Database) throws -> Document {
    let original = library.source(book)
    let target =
      action == .replace
      ? library.root.appending(path: book.id.uuidString + "-" + UUID().uuidString + ".pdf") : url
    if action == .replace {
      // Both locations are private to the app. Link the staged bytes when
      // possible so a large PDF does not need a second full copy.
      do { try FileManager.default.linkItem(at: url, to: target) } catch {
        try Library.copyFile(url, to: target)
      }
    }
    do {
      let (before, after) = try Self.validate(original: original, candidate: target)
      let pages = after.pageCount
      return try db.transaction {
        guard var current = try db.getDocument(id: book.id), current.md5 == book.md5,
          current.filePath == book.filePath, current.documentType == book.documentType
        else { throw ReplacementError.documentChanged }
        try PDFImport.reconcileMarks(from: before, to: after, hash: current.md5, db: db)
        try PDFRevision.switchVersion(
          action, from: original.lastPathComponent,
          to: target.lastPathComponent, hash: current.md5, in: db)
        current.filePath = target.lastPathComponent
        current.totalPages = pages
        try db.withStatement("UPDATE documents SET file_path = ?, total_pages = ? WHERE id = ?") {
          statement in
          db.bind(current.filePath, to: 1, in: statement)
          db.bind(pages, to: 2, in: statement)
          db.bind(current.id.uuidString, to: 3, in: statement)
          try db.requireDone(statement)
        }
        return current
      }
    } catch {
      if action == .replace { try? FileManager.default.removeItem(at: target) }
      throw error
    }
  }
}

private struct VersionPage: UIViewRepresentable {
  let url: URL
  let page: Int

  func makeUIView(context: Context) -> PDFView {
    let view = PDFView()
    view.displayMode = .singlePage
    view.document = PDFDocument(url: url)
    view.autoScales = true
    if let target = view.document?.page(at: page) { view.go(to: target) }
    return view
  }

  func updateUIView(_ view: PDFView, context: Context) {}
}

private struct VersionPreview: View {
  let url: URL
  let page: Int
  let title: String
  @State private var image: UIImage?
  @State private var enlarged = false
  @State private var failed = false
  var body: some View {
    VStack {
      Text(title).font(.caption.bold())
      if let image {
        Button {
          enlarged = true
        } label: {
          Image(uiImage: image).resizable().scaledToFit().frame(maxHeight: 230)
            .overlay { Rectangle().stroke(.secondary.opacity(0.4)) }
            .overlay(alignment: .bottomTrailing) {
              Image(systemName: "plus.magnifyingglass").padding(6).background(
                .regularMaterial, in: Circle()
              ).padding(4)
            }
        }.buttonStyle(.plain).accessibilityLabel("Enlarge " + title)
      } else if failed {
        Text("Preview unavailable")
      } else {
        ProgressView()
      }
    }.frame(maxWidth: .infinity)
      .sheet(isPresented: $enlarged) {
        NavigationStack {
          VersionPage(url: url, page: page)
            .navigationTitle(title).navigationBarTitleDisplayMode(.inline)
            .toolbar { Button("Done") { enlarged = false } }
        }
      }
      .task(id: page) {
        image = nil
        failed = false
        let result = await Task.detached {
          PDFDocument(url: url)?.page(at: page)?.thumbnail(
            of: CGSize(width: 680, height: 900), for: .cropBox)
        }.value
        if !Task.isCancelled {
          image = result
          failed = result == nil
        }
      }
  }
}

struct PDFVersions: View {
  let book: Document
  let library: Library
  let db: Database
  let initialPage: Int
  let initialAction: PDFRevision.Action?
  let changed: (Document) -> Void
  @State private var started = false
  @Environment(\.dismiss) private var dismiss
  @State private var previous: String?
  @State private var next: String?
  @State private var candidate: PendingPDF?
  @State private var picking = false
  @State private var busy = false
  @State private var error: String?
  @State private var page = 0

  private func prepare(_ action: PDFRevision.Action, _ url: URL) {
    busy = true
    Task {
      defer { busy = false }
      do {
        let ready = try await Task.detached {
          try PendingPDF(book: book, library: library, action: action, url: url)
        }.value
        page = min(max(0, initialPage), ready.count - 1)
        candidate = ready
      } catch { self.error = error.localizedDescription }
    }
  }

  private func apply(_ ready: PendingPDF) {
    busy = true
    Task {
      defer { busy = false }
      do {
        let updated = try await Task.detached { try ready.apply(db: db) }.value
        changed(updated)
        dismiss()
      } catch { self.error = error.localizedDescription }
    }
  }

  var body: some View {
    NavigationStack {
      Form {
        if let candidate {
          Section {
            if candidate.action == .replace { Text(candidate.name) }
            Stepper(
              "Page \(page + 1) of \(candidate.count)", value: $page, in: 0...(candidate.count - 1))
            HStack(alignment: .top) {
              VersionPreview(url: library.source(book), page: page, title: "Current")
              VersionPreview(url: candidate.url, page: page, title: "Proposed")
            }
            Text(
              "Page sizes and rotations match. Check that the text is still in the same place. Highlights stay at their original coordinates."
            )
            if candidate.action == .replace && next != nil {
              Text("Replacing now clears redo for this document.")
            }
            Button("Back to versions") { self.candidate = nil }
          }
        } else {
          if book.supportsPDFReplacement {
            Section {
              Button("Choose replacement PDF") { picking = true }
              #if DEBUG
                if CommandLine.arguments.contains("-isolatedStudyTest") {
                  Button("Preview annotated sample") {
                    do {
                      let rounded = CommandLine.arguments.contains("-roundedReplacement")
                      let sample = try annotatedSample(samplePDF(), in: library.root, consecutive: rounded)
                      prepare(.replace, rounded ? try roundedSample(sample, in: library.root) : sample)
                    } catch { self.error = error.localizedDescription }
                  }
                }
              #endif
            } header: {
              Text(book.title)
            } footer: {
              Text(
                "This changes the PDF in every notebook using this book. Choose a copy with the same pages and layout. Your cards, bookmarks and reading position stay attached."
              )
            }
          }
          if previous != nil || next != nil {
            Section("Version history") {
              if let previous {
                Button("Restore previous PDF") {
                  prepare(.restore, library.root.appending(path: previous))
                }
              }
              if let next {
                Button("Redo PDF replacement") {
                  prepare(.redo, library.root.appending(path: next))
                }
              }
            }
          }
        }
      }
      .navigationTitle("PDF versions").navigationBarTitleDisplayMode(.inline)
      .toolbar {
        ToolbarItem(placement: .cancellationAction) {
          Button("Cancel") { dismiss() }.disabled(busy)
        }
        if let candidate {
          ToolbarItem(placement: .confirmationAction) {
            Button("Use this PDF") { apply(candidate) }.disabled(busy)
          }
        }
      }
      .disabled(busy).overlay { if busy { ProgressView() } }
      .interactiveDismissDisabled(busy)
      .task {
        guard !started else { return }
        started = true
        do {
          (previous, next) = try library.versions(book, db: db)
          switch initialAction {
          case .replace: picking = book.supportsPDFReplacement
          case .restore: if let previous { prepare(.restore, library.root.appending(path: previous)) }
          case .redo: if let next { prepare(.redo, library.root.appending(path: next)) }
          case nil: break
          }
        } catch {
          self.error = error.localizedDescription
        }
      }
      .fileImporter(isPresented: $picking, allowedContentTypes: [.pdf]) { result in
        do { prepare(.replace, try result.get()) } catch { self.error = error.localizedDescription }
      }
      .alert(
        "PDF versions", isPresented: Binding(get: { error != nil }, set: { if !$0 { error = nil } })
      ) {
        Button("OK") {}
      } message: {
        Text(error ?? "")
      }
    }
  }
}
