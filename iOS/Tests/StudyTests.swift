import AVFoundation
import PDFKit
import XCTest

@testable import MarginGraph

final class StudyTests: XCTestCase {
  private let library = Library(id: UUID())

  override func setUpWithError() throws {
    try FileManager.default.createDirectory(at: library.root, withIntermediateDirectories: true)
  }
  override func tearDownWithError() throws {
    try FileManager.default.removeItem(at: library.root)
  }

  @MainActor func testPDFRoundTripAndReview() async throws {
    let db = try Database(inMemory: true)
    let input = try samplePDF()
    let book = try await library.importSource(input, db: db)
    let duplicate = try await library.importSource(input, db: db)
    XCTAssertEqual(book.id, duplicate.id)
    XCTAssertEqual(try db.allTopics().count, 1)
    let topic = try XCTUnwrap(db.allTopics().first)
    let pages = Pages()
    pages.show(book, library: library, cards: [])
    pages.query = "Active recall"
    pages.find()
    let card = try pages.excerpt(topic: topic.id)
    XCTAssertEqual(card.startPage, 1)
    XCTAssertFalse(card.highlightRects.isEmpty)
    try db.insertCard(card)
    pages.mark([card])
    let pdf = try XCTUnwrap(pages.view.document)
    let page = try XCTUnwrap(pdf.page(at: 1))
    XCTAssertTrue(page.annotations.contains { $0.type == "Highlight" })
    XCTAssertTrue(pages.existingHighlights(topic: topic.id, cards: []).isEmpty)
    let annotated = library.root.appending(path: "annotated.pdf")
    XCTAssertTrue(pdf.write(to: annotated))
    XCTAssertFalse(try XCTUnwrap(PDFDocument(url: annotated)?.page(at: 1)).annotations.isEmpty)
    XCTAssertTrue(
      try XCTUnwrap(PDFDocument(url: library.source(book))?.page(at: 1)).annotations.isEmpty)
    let external = PDFAnnotation(
      bounds: card.highlightRects.first.map {
        CGRect(x: $0.x, y: $0.y, width: $0.width, height: $0.height)
      } ?? .zero, forType: .underline, withProperties: nil)
    page.addAnnotation(external)
    let imported = pages.existingHighlights(topic: topic.id, cards: [])
    XCTAssertEqual(imported.count, 1)
    XCTAssertTrue(pages.existingHighlights(topic: topic.id, cards: imported).isEmpty)
    let deck = try db.createDeck(title: "Review")
    try db.addCardsToDeck(cardIds: [card.id], deckId: deck.id)
    XCTAssertEqual(try db.dueCardsForDeck(deckId: deck.id).count, 1)
    try db.recordCardReview(id: card.id, quality: 4)
    XCTAssertTrue(try db.dueCardsForDeck(deckId: deck.id).isEmpty)
    for export in [
      MarkdownExporter.export(topic: topic, cards: [card]),
      OPMLExporter.export(topic: topic, cards: [card]),
      OrgExporter.export(topic: topic, cards: [card]),
    ] {
      XCTAssertTrue(export.contains("Active recall"), export)
    }
  }

  @MainActor func testReconnectPreservesDesktopIdentity() async throws {
    let db = try Database(inMemory: true)
    let book = Document(
      title: "Desktop", filePath: "/Volumes/Books/Original.pdf", md5: "legacy-hash", totalPages: 2)
    try db.insertDocument(book)
    let topic = Topic(title: "Study", bookMD5List: [book.md5])
    try db.insertTopic(topic)
    let attached = try await library.importSource(
      samplePDF(), db: db, replacing: book, topic: topic.id)
    XCTAssertEqual(attached.id, book.id)
    XCTAssertEqual(try db.getDocument(id: book.id)?.filePath, book.filePath)
    XCTAssertEqual(try db.documentsForTopic(id: topic.id).map(\.md5), [book.md5])
    XCTAssertEqual(PDFDocument(url: library.source(book))?.pageCount, 2)
  }

  func testAudioAndTimestamp() async throws {
    let db = try Database(inMemory: true)
    let input = library.root.appending(path: "recording.wav")
    let format = try XCTUnwrap(AVAudioFormat(standardFormatWithSampleRate: 8000, channels: 1))
    do {
      let file = try AVAudioFile(forWriting: input, settings: format.settings)
      let buffer = try XCTUnwrap(AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 8000))
      buffer.frameLength = 8000
      try file.write(from: buffer)
    }
    let book = try await library.importSource(input, db: db)
    XCTAssertEqual(book.documentType, "audio")
    let playable = try await AVURLAsset(url: library.source(book)).load(.isPlayable)
    XCTAssertTrue(playable)
    let topic = try XCTUnwrap(db.allTopics().first)
    let card = NoteCard(
      topicId: topic.id, bookMD5: book.md5, title: "Listen", mediaType: "audio", videoStartTime: 0.5
    )
    try db.insertCard(card)
    XCTAssertEqual(try db.getCard(id: card.id)?.videoStartTime, 0.5)
  }
}
