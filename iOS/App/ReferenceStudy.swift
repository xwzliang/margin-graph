import SwiftUI

struct ReferenceDestination: Hashable {
  let library: UUID
  let topic: UUID
  let split: Bool
  var newPDFs: NewPDFs? = nil
}

extension Store {
  func studyTarget(_ entry: BibTeXEntry, in file: URL) async throws -> ReferenceStudyTarget {
    guard let db else { throw ReferenceStudyError.cannotOpenNotebook }
    var target = try await Task.detached(priority: .userInitiated) { [library, topics, books] in
      try db.resolveStudyTarget(for: entry, bibliography: file, topics: topics, documents: books,
        readablePDF: { book in
          !book.isMedia && FileManager.default.isReadableFile(atPath: library.source(book).path)
        },
        // A path supplied by a bibliography is not a Files access grant.
        canOpenAttachment: { _ in false })
    }.value
    if let pdf = await bibliographies.attachment(in: file, key: entry.key) {
      // An explicitly selected PDF wins over a title guess, even when another
      // notebook happens to have the same title. Respect later manual links.
      if !target.isSaved { target = ReferenceStudyTarget(attachment: pdf) }
      else if target.document == nil { target.attachment = pdf }
    }
    return target
  }

  func openReference(_ entry: BibTeXEntry, in file: URL, target: ReferenceStudyTarget,
                     imported: Document? = nil) throws -> ReferenceDestination {
    guard let db else { throw ReferenceStudyError.cannotOpenNotebook }
    let book = imported ?? target.document
    let id: UUID
    if let topic = target.topic {
      guard try db.getTopic(id: topic.id) != nil else { throw ReferenceStudyError.cannotOpenNotebook }
      id = topic.id
    } else if let book {
      id = try openBook(book)
    } else { throw ReferenceStudyError.cannotOpenNotebook }
    try db.transaction {
      if let book {
        guard FileManager.default.isReadableFile(atPath: library.source(book).path) else {
          throw ReferenceStudyError.cannotOpenPDF
        }
        if try !db.documentsForTopic(id: id).contains(where: { $0.id == book.id }) {
          try db.addDocument(to: id, md5: book.md5)
        }
        try db.updateTopicLastDocument(id: id, md5: book.md5)
      }
      // Retain the preferred PDF when its local copy is temporarily unavailable.
      if book != nil || !target.isSaved {
        try db.saveReferenceStudyLink(.init(topicID: id, bookMD5: book?.md5), bibliography: file, key: entry.key)
      }
    }
    try refresh()
    return ReferenceDestination(library: library.id, topic: id, split: book != nil)
  }
}

struct ReferenceStudySection: View {
  @EnvironmentObject private var store: Store
  let entry: BibTeXEntry
  let file: URL
  @Binding var destination: ReferenceDestination?
  let copyToNotebook: () -> Void
  @State private var target: ReferenceStudyTarget?
  @State private var linking = false
  @State private var locating = false
  @State private var revision = 0
  @State private var failure: String?

  var body: some View {
    VStack(alignment: .leading, spacing: 0) {
      Text("Study").font(.footnote.bold()).padding(.bottom, 8)
      if let target {
        Text(target.title ?? "Link a notebook or locate this reference’s PDF.")
          .font(.footnote).foregroundStyle(.secondary)
        if let pdf = target.attachment {
          Text(pdf.lastPathComponent).font(.caption).foregroundStyle(.secondary)
          Button("Add PDF & Open Study") { importPDF(pdf, target: target) }.buttonStyle(ShelfButtonStyle(kind: .prominent, compact: true))
        }
        if target.document != nil || target.topic != nil {
          Button(target.document != nil ? "Open PDF & Mind Map" : "Open Mind Map") {
            store.run { destination = try store.openReference(entry, in: file, target: target) }
          }.buttonStyle(ShelfButtonStyle(kind: .prominent, compact: true))
        }
      } else if failure == nil { ProgressView() }
      if let failure { Text(failure).font(.footnote).foregroundStyle(.secondary) }
      ViewThatFits(in: .horizontal) {
        HStack(spacing: 8) { actions }.fixedSize()
        VStack(alignment: .leading, spacing: 0) { actions }
      }.buttonStyle(ShelfButtonStyle())
    }
    .task(id: revision) {
      failure = nil
      do {
        let result = try await store.studyTarget(entry, in: file)
        if !Task.isCancelled { target = result }
      } catch {
        if !Task.isCancelled { failure = error.localizedDescription }
      }
    }
    .fullScreenCover(isPresented: $linking) {
      ReferenceNotebookPicker(topics: store.topics, cardCounts: store.counts,
                              selectedID: target?.topic?.id, canReset: target?.isSaved == true) { topic in
        guard let db = store.db else { throw ReferenceStudyError.cannotOpenNotebook }
        try db.chooseStudyNotebook(topic?.id, bibliography: file, key: entry.key)
        linking = false
        target = nil
        revision += 1
      }
    }
    .referenceFilePicker(.pdf, isPresented: $locating) { url in
      if let target { importPDF(url, target: target) }
    }
  }

  private func importPDF(_ url: URL, target: ReferenceStudyTarget) {
    store.importDocument(url, topic: target.topic?.id) { book, added in
      var route = try store.openReference(entry, in: file, target: target, imported: book)
      if added { route.newPDFs = NewPDFs(library: store.library.id, added: [book]) }
      destination = route
    }
  }

  @ViewBuilder private var actions: some View {
    if let target {
      Button(target.isSaved ? "Change Link…" : "Link Notebook…") { linking = true }
        .disabled(store.topics.isEmpty)
      if target.document == nil {
        Button("Locate PDF…") { locating = true }
      }
    }
    Button("Copy to notebook…", action: copyToNotebook)
  }
}
