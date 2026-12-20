import XCTest
@testable import MarginGraphCore

@MainActor final class InlineCompletionTests: XCTestCase {
    private func detect(_ text: String) -> InlineTrigger? {
        InlineTrigger.detect(text, selection: NSRange(location: text.utf16.count, length: 0))
    }

    func testIncompleteTokensOnlyAndUTF16Replacement() throws {
        let prefix = "👩🏽‍💻，概念 [[图结构"
        let text = prefix + " and more"
        let token = try XCTUnwrap(InlineTrigger.detect(text, selection: NSRange(location: prefix.utf16.count, length: 0)))
        XCTAssertEqual(token.kind, .link)
        XCTAssertEqual(token.query, "图结构")
        let id = UUID()
        let choice = InlineChoice(title: "C++ [基础]", detail: "Study", target: id)
        let updated = (text as NSString).replacingCharacters(in: token.range, with: choice.insertion)
        XCTAssertTrue(updated.hasPrefix("👩🏽‍💻，概念 [[id:"))
        XCTAssertTrue(updated.hasSuffix(" and more"))
        XCTAssertEqual(ZettelLinkSyntax.references(in: updated).first?.targetId, id)
        XCTAssertEqual(detect("[[")?.query, "")
        XCTAssertEqual(detect("📚 #研究_方向")?.query, "研究_方向")
        XCTAssertEqual(detect("#cafe\u{301}")?.kind, .tag)
        for text in ["[[closed]]", "[[broken\nline", "\\[[literal", "[[id:123", "https://page#part",
                     "[[https://example", "##", "#", "##heading", "#done ", "C#lang", "plain [one"] {
            XCTAssertNil(detect(text), text)
        }
        XCTAssertNil(InlineTrigger.detect("abc [[abcd", selection: NSRange(location: 7, length: 1)))
        XCTAssertNil(InlineTrigger.detect("abc [[abcd", selection: NSRange(location: NSNotFound, length: 0)))
    }

    func testRankLiteralAndCJKAcrossSources() async throws {
        let db = try Database(inMemory: true)
        let topic = Topic(title: "Lecture")
        try db.insertTopic(topic)
        let owner = ZettelNote(kind: .permanent, title: "Neural networks explain many different things")
        let note = ZettelNote(kind: .permanent, title: "Neural networks learn with many examples",
                              body: "信号处理", tags: ["wiki", "维基百科"])
        let literature = ZettelNote(kind: .literature, title: "Evidence for neural computation in biology")
        let other = ZettelNote(kind: .fleeting, body: "Neural networks")
        for item in [owner, note, literature, other] { try db.saveZettelNote(item) }
        let card = NoteCard(topicId: topic.id, title: "Neural", notesText: "C++ 信号")
        try db.insertCard(card)
        func search(_ value: String) async throws -> [InlineChoice] {
            let token = try XCTUnwrap(detect(value))
            return try await token.matches(in: db, excluding: owner.id)
        }
        let ranked = try await search("[[Neural")
        XCTAssertEqual(ranked.compactMap(\.target), [card.id, note.id, literature.id])
        let cjk = try await search("[[信号")
        XCTAssertEqual(Set(cjk.compactMap(\.target)), [note.id, card.id])
        let code = try await search("[[C++")
        XCTAssertEqual(code.compactMap(\.target), [card.id])
        let tags = try await search("#维")
        XCTAssertEqual(tags.map(\.insertion), ["#维基百科"])
        let wiki = try await search("#WI")
        XCTAssertEqual(wiki.map(\.insertion), ["#wiki"])
        var linked = owner
        linked.body = try XCTUnwrap(ranked.first?.insertion)
        try db.saveZettelNote(linked)
        XCTAssertEqual(try db.forwardLinks(forZettelId: owner.id).first?.targetKind, .card)
    }

    func testCancelledAndDismissedRequestsCannotInsertStaleChoices() async throws {
        let db = try Database(inMemory: true)
        let owner = UUID()
        try db.saveZettelNote(ZettelNote(kind: .permanent, title: "A sentence about birds and flight", tags: ["wiki", "winter"]))
        let state = InlineCompletion()
        var result = ""
        func type(_ text: String) {
            state.refresh(detect(text), at: .zero, database: db, owner: owner) { _, insertion in result = insertion }
        }
        type("[[birds")
        type("#wi")
        let until = ContinuousClock.now + .seconds(2)
        while state.choices.isEmpty, ContinuousClock.now < until { try await Task.sleep(for: .milliseconds(10)) }
        XCTAssertEqual(state.choices.count, 2)
        XCTAssertTrue(state.handle(.up))
        XCTAssertEqual(state.selected, 1)
        XCTAssertTrue(state.handle(.down))
        let prior = try XCTUnwrap(state.choices.first)
        XCTAssertTrue(state.handle(.escape))
        type("#wi")
        XCTAssertNil(state.trigger)
        type("#win")
        state.choose(prior)
        XCTAssertEqual(result, "")
        let deadline = ContinuousClock.now + .seconds(2)
        while state.choices.isEmpty, ContinuousClock.now < deadline { try await Task.sleep(for: .milliseconds(10)) }
        XCTAssertTrue(state.handle(.accept))
        XCTAssertEqual(result, "#winter")
        XCTAssertFalse(state.handle(.accept))
    }
}
