import AVFoundation
import XCTest
@testable import MarginGraphCore

final class LectureTests: XCTestCase {
    private var root: URL!
    override func setUpWithError() throws {
        root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false)
    }
    override func tearDownWithError() throws { try FileManager.default.removeItem(at: root) }

    func testMultilineSRTAndOverlappingVTT() throws {
        let srt = "\u{feff}1\r\n01:02:03,450 --> 01:02:05,550\r\n<b>导数</b>\r\n第二行 &amp; &lt;x&gt;"
        let cue = try XCTUnwrap(LectureTranscript(data: Data(srt.utf8)).cues.first)
        XCTAssertEqual(cue.text, "导数\n第二行 & <x>")
        XCTAssertEqual(cue.start, 3723.45, accuracy: 0.0001)
        XCTAssertEqual(cue.end, 3725.55, accuracy: 0.0001)
        let vtt = """
        WEBVTT

        NOTE introduction
        00:00.000 --> 00:01.000
        Ignore me

        caption
        00:02.000 --> 00:08.000 align:start
        <v Tutor><c.green>Gradient</c>

        00:03.000 --> 00:04.400
        2 < 3

        00:09.000 --> 00:08.000
        wrong direction
        """
        let transcript = try LectureTranscript(data: Data(vtt.utf8))
        XCTAssertEqual(transcript.cues.count, 2)
        XCTAssertNil(transcript.current(at: 1.999))
        XCTAssertEqual(transcript.current(at: 2)?.text, "Gradient")
        XCTAssertEqual(transcript.current(at: 4)?.text, "2 < 3")
        XCTAssertEqual(transcript.current(at: 4.4)?.text, "Gradient")
        XCTAssertNil(transcript.current(at: 8))
    }

    func testCopySidecarAndLocallyOverrideOnlyAfterValidation() throws {
        let file = root.appendingPathComponent("Talk.mp4")
        let vtt = root.appendingPathComponent("Talk.vtt")
        try Data("media".utf8).write(to: file)
        try Data("00:00.000 --> 00:01.000\noriginal".utf8).write(to: vtt)
        let copy = try ManagedDocumentImport.copySource(file, into: root.appendingPathComponent("copies"))
        let storage = root.appendingPathComponent("storage")
        func read(_ chosen: URL? = nil) throws -> String? {
            try LectureTranscript.load(media: copy, storage: storage, hash: "../../1", chosen: chosen)?.cues.first?.text
        }
        XCTAssertEqual(try read(), "original")
        let manual = root.appendingPathComponent("Other.srt")
        try Data("00:00:01,000 --> 00:00:03,200\nreplacement".utf8).write(to: manual)
        XCTAssertEqual(try read(manual), "replacement")
        try Data([0xff, 0, 2]).write(to: manual)
        XCTAssertThrowsError(try read(manual))
        XCTAssertEqual(try read(), "replacement")
        XCTAssertEqual(try LectureTranscript(data: Data(contentsOf: vtt)).cues.first?.text, "original")
    }

    func testTranscriptCardPreservesExactQuoteTimesAndPoster() throws {
        let cue = LectureTranscript.Cue(id: 6, start: 12.05, end: 17.3, text: "梯度\nLinear model")
        XCTAssertNil(cue.excerpt(duration: 12))
        let excerpt = try XCTUnwrap(cue.excerpt(duration: 16))
        let doc = Document(title: "Talk", filePath: "a.mp4", md5: "abc", totalPages: 16, documentType: "video")
        let db = try Database(inMemory: true)
        let topic = Topic(title: "ML")
        try db.insertTopic(topic)
        try db.insertDocument(doc)
        let card = excerpt.card(for: doc, topic: topic.id, after: [], poster: "poster.heic")
        try db.insertCard(card)
        let saved = try XCTUnwrap(db.getCard(id: card.id))
        XCTAssertEqual(saved.highlightText, cue.text)
        XCTAssertEqual(saved.videoStartTime, 12.05)
        XCTAssertEqual(saved.videoEndTime, 16)
        XCTAssertEqual(saved.highlightPicHash, "poster.heic")
        XCTAssertEqual(saved.bookMD5, "abc")
    }

    func testLoopBoundsAndReplacement() {
        var loop = LectureLoop()
        loop.finish(2, duration: 5)
        XCTAssertNil(loop.b)
        for value in [Double.nan, .infinity, -1, 4.9] { loop.start(value, duration: 5) }
        XCTAssertNil(loop.a)
        loop.start(2, duration: 5)
        for value in [Double.nan, .infinity, 5.5, 2, 2.1, 1] { loop.finish(value, duration: 5) }
        XCTAssertNil(loop.b)
        loop.finish(5, duration: 5)
        XCTAssertTrue(loop.contains(2))
        XCTAssertFalse(loop.contains(5))
        loop.start(0, duration: 5)
        XCTAssertNil(loop.b)
    }

    @MainActor
    func testLoopActuallyRepeatsAndClearsOnOutsideSeek() async throws {
        let url = root.appendingPathComponent("Test.wav")
        let format = try XCTUnwrap(AVAudioFormat(standardFormatWithSampleRate: 8000, channels: 1))
        let buffer = try XCTUnwrap(AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 24000))
        buffer.frameLength = buffer.frameCapacity
        buffer.floatChannelData![0].update(repeating: 0, count: 24000)
        do {
            let file = try AVAudioFile(forWriting: url, settings: format.settings)
            try file.write(from: buffer)
        }
        let coordinator = MediaPlaybackCoordinator()
        let session = LectureSession()
        coordinator.setup(filePath: url.path)
        defer { session.clear(); coordinator.teardown() }
        let player = try XCTUnwrap(coordinator.player)
        for _ in 0..<150 {
            if player.currentItem?.status == .readyToPlay && coordinator.duration == 3 { break }
            try await Task.sleep(for: .milliseconds(40))
        }
        XCTAssertEqual(coordinator.duration, 3)
        coordinator.setRate(1.75)
        XCTAssertEqual(player.rate, 0)
        session.markStart(0.25, duration: 3)
        session.repeatSegment(player, to: 1, duration: 3)
        var previous = 0.0, wraps = 0
        for _ in 0..<75 {
            try await Task.sleep(for: .milliseconds(40))
            let now = player.currentTime().seconds
            if previous - now > 0.4 { wraps += 1 }
            previous = now
            if wraps > 1 { break }
        }
        XCTAssertGreaterThanOrEqual(wraps, 2)
        XCTAssertEqual(player.rate, 1.75)
        session.willSeek(to: 0.5)
        XCTAssertEqual(session.loop.a, 0.25)
        session.willSeek(to: 2.5)
        XCTAssertNil(session.loop.a)
        coordinator.pause()
        coordinator.play()
        XCTAssertEqual(player.defaultRate, 1.75)
    }
}
