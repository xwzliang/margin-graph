import AppKit
import CoreText
import XCTest
@testable import MarginGraphCore

@MainActor final class ImageTextRecognizerTests: XCTestCase {
    static func pixels(_ text: String) throws -> CGImage {
        let context = try XCTUnwrap(CGContext(data: nil, width: 1250, height: 260, bitsPerComponent: 8,
            bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        context.setFillColor(CGColor(gray: 1, alpha: 1))
        context.fill(CGRect(x: 0, y: 0, width: 1250, height: 260))
        context.textPosition = CGPoint(x: 50, y: 100)
        let string = NSAttributedString(string: text, attributes: [
            .font: NSFont.systemFont(ofSize: 88), .foregroundColor: NSColor.black
        ])
        CTLineDraw(CTLineCreateWithAttributedString(string), context)
        return try XCTUnwrap(context.makeImage())
    }

    func testAutomaticRecognitionAndMainActorResponsiveness() async throws {
        let service = ImageTextRecognizer.shared
        let languages = try await service.languages()
        for (code, text) in [("en-US", "Notebook evidence"), ("zh-Hans", "读书笔记 学习计划"), ("zh-Hant", "讀書筆記 學習計畫")] {
            guard languages.contains(code) else { XCTFail("Missing recognition language \(code)"); continue }
            let image = try Self.pixels(text)
            var started = false
            var finished = false
            let work = Task { @MainActor in
                started = true
                defer { finished = true }
                return try await service.read(image)
            }
            while !started { await Task.yield() }
            XCTAssertFalse(finished, "Vision must yield the main actor while scanning")
            let result = try await work.value
            XCTAssertEqual(result.filter { !$0.isWhitespace }, text.filter { !$0.isWhitespace }, code)
        }
    }

    func testCancellationAndInvalidData() async throws {
        let image = try Self.pixels("Field notes")
        let work = Task { try await ImageTextRecognizer.shared.read(image) }
        work.cancel()
        do { _ = try await work.value; XCTFail("Cancelled recognition returned text") }
        catch is CancellationError {}
        do { _ = try await ImageTextRecognizer.shared.read(data: Data([0, 1])); XCTFail("Invalid image accepted") }
        catch is DatabaseError {}
        let empty = try await ImageTextRecognizer.shared.read(Self.pixels(""))
        XCTAssertTrue(empty.isEmpty)
    }

    func testImageDraftPreservesExistingTextAndSearchableHistory() async throws {
        let root = URL.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let media = try MediaStorage(directoryURL: root)
        let data = try XCTUnwrap(NSBitmapImageRep(cgImage: Self.pixels("Observation")).representation(using: .png, properties: [:]))
        let key = try media.saveImage(data, format: "png")
        let db = try Database(inMemory: true)
        let topic = Topic(title: "Birds")
        try db.insertTopic(topic)
        let original = NoteCard(topicId: topic.id, title: "Swallows nest in the barn", highlightText: "Original",
                                notesText: "Manual correction", highlightPicHash: key)
        try db.insertCard(original)
        let card = try XCTUnwrap(db.getCard(id: original.id))
        let text = try await ImageTextRecognizer.shared.read(card: card, media: media, database: db)
        var draft = try ZettelStudyBridge.distillLiteratureDraft(from: card, database: db)
        draft.excerpt = ImageTextRecognizer.combining(text, with: draft.excerpt, replace: false)
        XCTAssertEqual(draft.excerpt, "Original\n\nObservation")
        let edit = try db.editStudyCard(card, draft: draft)
        XCTAssertEqual(try db.searchCards(query: "Observation").map(\.id), [card.id])
        XCTAssertEqual(try db.getCard(id: card.id)?.notesText, card.notesText)
        try edit.replay(in: db, forward: false)
        XCTAssertTrue(try db.searchCards(query: "Observation").isEmpty)
        try edit.replay(in: db, forward: true)
        XCTAssertEqual(try db.getCard(id: card.id)?.highlightText, draft.excerpt)
        XCTAssertEqual(media.loadImage(hash: key), data)
    }

    func testExistingImageCaptionPermitsCorrectionsButNewTitlesStillValidate() throws {
        let db = try Database(inMemory: true)
        let topic = Topic(title: "Photos")
        try db.insertTopic(topic)
        let item = NoteCard(topicId: topic.id, title: "Image · Page 1", highlightPicHash: "scan")
        try db.insertCard(item)
        let card = try XCTUnwrap(db.getCard(id: item.id))
        var draft = try ZettelStudyBridge.distillLiteratureDraft(from: card, database: db)
        draft.excerpt = "Corrected text"
        let edit = try db.editStudyCard(card, draft: draft)
        XCTAssertEqual(edit.after.card?.card.title, item.title)
        try edit.replay(in: db, forward: false)
        draft.title = "Short"
        XCTAssertThrowsError(try db.editStudyCard(card, draft: draft))
        XCTAssertFalse(NoteAbstractValidator.validateMindMapCardTitle(card.title, hasExcerpt: true).isValid)
    }

    func testLateCaptureNeverReplacesCorrectionsOrUndoneCards() throws {
        let saved = NoteCard(topicId: UUID(), highlightText: "PDF layer", highlightPicHash: "a")
        XCTAssertNil(saved.applyingCaptureOCR("Text", to: nil))
        XCTAssertNil(saved.applyingCaptureOCR(" ", to: saved))
        XCTAssertEqual(saved.applyingCaptureOCR("Text", to: saved)?.highlightText, "Text")
        var edited = saved
        edited.highlightText = "Hand corrected"
        XCTAssertNil(saved.applyingCaptureOCR("Text", to: edited))
        edited = saved
        edited.highlightPicHash = "b"
        XCTAssertNil(saved.applyingCaptureOCR("Text", to: edited))
        edited = saved
        edited.updatedAt = saved.updatedAt.addingTimeInterval(1)
        XCTAssertNil(saved.applyingCaptureOCR("Text", to: edited))
    }
}
