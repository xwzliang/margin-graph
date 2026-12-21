import SwiftUI

struct ReferenceDestination: Hashable {
  let library: UUID
  let topic: UUID
  let split: Bool
  var newPDFs: NewPDFs? = nil
  var bookOnly = false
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
    try db.transaction(immediate: true) {
      if let book {
        guard FileManager.default.isReadableFile(atPath: library.source(book).path) else {
          throw ReferenceStudyError.cannotOpenPDF
        }
        if try db.getTopic(id: id)?.bookMD5List.contains(book.md5) != true {
          try db.addDocument(to: id, md5: book.md5)
        }
        try db.updateTopicLastDocument(id: id, md5: book.md5)
      }
      // Retain the preferred PDF when its local copy is temporarily unavailable.
      if imported != nil || !target.isSaved {
        try db.saveReferenceStudyLink(.init(topicID: id, bookMD5: book?.md5), bibliography: file, key: entry.key, pinned: target.isPinned)
      }
    }
    if imported != nil { try refresh() } else { try refreshOpenedTopic(id) }
    return ReferenceDestination(library: library.id, topic: id, split: book != nil, bookOnly: target.bookOnly)
  }
}

struct ReferenceStudySection<Notes: View>: View {
  @EnvironmentObject private var store: Store
  let entry: BibTeXEntry
  let file: URL
  @Binding var destination: ReferenceDestination?
  let copyToNotebook: () -> Void
  @ViewBuilder let notes: (Document?) -> Notes
  @State private var target: ReferenceStudyTarget?
  @State private var linking = false
  @State private var locating = false
  @State private var revision = 0
  @State private var failure: String?

  var body: some View {
    VStack(alignment: .leading, spacing: 0) {
      if let target {
        ReferenceStudyControls(target: target, canLink: !store.topics.isEmpty) { action in
          switch action {
          case .addPDF(let pdf): importPDF(pdf, target: target)
          case .openDocument, .openMap:
            store.run { destination = try store.openReference(entry, in: file, target: target) }
          }
        } link: {
          linking = true
        } locate: {
          locating = true
        } copy: {
          copyToNotebook()
        }
        if !target.isSaved, let db = store.db {
          SuggestedPDFs(entry: entry, bibliography: file, database: db) {
            store.run { try store.refresh() }
            revision += 1
          }
          .padding(.vertical, 8)
        }
      } else if let failure {
        Text(failure).font(.footnote).foregroundStyle(.secondary)
        Button("Copy to notebook…", action: copyToNotebook).buttonStyle(ShelfButtonStyle())
      } else {
        ProgressView("Loading Study…")
      }
    }
    .task(id: revision) {
      failure = nil
      do {
        let result = try await store.studyTarget(entry, in: file)
        if !Task.isCancelled { target = result }
      } catch {
        if !Task.isCancelled {
          target = nil
          failure = error.localizedDescription
        }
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
    if target != nil || failure != nil { notes(target?.document) }
  }

  private func importPDF(_ url: URL, target: ReferenceStudyTarget) {
    store.importDocument(url, topic: target.topic?.id) { book, added in
      var route = try store.openReference(entry, in: file, target: target, imported: book)
      if added { route.newPDFs = NewPDFs(library: store.library.id, added: [book]) }
      destination = route
    }
  }
}
