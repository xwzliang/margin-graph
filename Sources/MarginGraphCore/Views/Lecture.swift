import AVFoundation
import CryptoKit
import Observation

struct LectureLoop: Equatable {
    private(set) var a: Double?
    private(set) var b: Double?

    mutating func start(_ time: Double, duration: Double) {
        guard duration.isFinite, time.isFinite, time >= 0, time + 0.25 <= duration else { return }
        a = time
        b = nil
    }

    mutating func finish(_ time: Double, duration: Double) {
        guard let a, duration.isFinite, time.isFinite, time >= a + 0.25, time <= duration else { return }
        b = time
    }

    func contains(_ time: Double) -> Bool {
        guard let a, let b else { return false }
        return time >= a && time < b
    }
}

struct LectureTranscript: Sendable {
    struct Cue: Identifiable, Equatable, Sendable {
        let id: Int
        let start: Double
        let end: Double
        let text: String

        func excerpt(duration: Double) -> MediaExcerpt? {
            guard duration.isFinite else { return nil }
            return MediaExcerpt(start: start, end: min(end, duration), quote: text)
        }
    }

    let cues: [Cue]
    private let ends: [Double]
    private static let tags = try! NSRegularExpression(pattern: #"</?[a-zA-Z][^>]*>|<\d[\d:.]*>"#)
    private static let stamp = try! NSRegularExpression(pattern: #"^(?:(\d{1,6}):)?([0-5]\d):([0-5]\d)[.,](\d{3})$"#)
    private static let limit = 16 * 1024 * 1024
    struct Invalid: LocalizedError {
        var errorDescription: String? { "Choose a UTF-8 SRT or WebVTT file with timed text (up to 16 MB)." }
    }

    private static func seconds(_ part: Substring) -> Double? {
        let text = String(part) as NSString
        guard let match = stamp.firstMatch(in: text as String, range: NSRange(location: 0, length: text.length)) else { return nil }
        func value(_ i: Int) -> Double {
            let range = match.range(at: i)
            return range.location == NSNotFound ? 0 : Double(text.substring(with: range)) ?? 0
        }
        return value(1) * 3600 + value(2) * 60 + value(3) + value(4) / 1000
    }

    init(data: Data) throws {
        guard data.count <= Self.limit, let source = String(data: data, encoding: .utf8) else { throw Invalid() }
        var rows = [Cue](), lines = [String](), times: (Double, Double)?, comment = false
        func flush() {
            defer { times = nil; lines.removeAll(keepingCapacity: true) }
            guard let (start, end) = times, end > start else { return }
            let raw = lines.joined(separator: "\n")
            let text = Self.tags.stringByReplacingMatches(in: raw, range: NSRange(raw.startIndex..., in: raw), withTemplate: "")
                .replacingOccurrences(of: "&lt;", with: "<").replacingOccurrences(of: "&gt;", with: ">")
                .replacingOccurrences(of: "&nbsp;", with: " ").replacingOccurrences(of: "&amp;", with: "&")
                .trimmingCharacters(in: .whitespacesAndNewlines)
            guard !text.isEmpty else { return }
            rows.append(Cue(id: rows.count, start: start, end: end, text: text))
        }
        for raw in source.drop(while: { $0 == "\u{feff}" }).split(omittingEmptySubsequences: false, whereSeparator: \.isNewline) {
            try Task.checkCancellation()
            let line = raw.trimmingCharacters(in: .whitespaces)
            if line.isEmpty { flush(); comment = false; continue }
            if comment { continue }
            if times == nil, line == "NOTE" || line.hasPrefix("NOTE ") || line == "STYLE" || line == "REGION" {
                comment = true
                continue
            }
            if line.contains("-->") {
                flush()
                let parts = line.split(maxSplits: 3, whereSeparator: \.isWhitespace)
                if parts.count >= 3, parts[1] == "-->", let start = Self.seconds(parts[0]), let end = Self.seconds(parts[2]) {
                    times = (start, end)
                }
            } else if times != nil { lines.append(line) }
        }
        flush()
        guard !rows.isEmpty else { throw Invalid() }
        cues = rows.sorted { $0.start < $1.start }
        var last = 0.0
        ends = cues.map { last = max(last, $0.end); return last }
    }

    // A short overlapping caption can end before the preceding speaker.
    func current(at time: Double) -> Cue? {
        var lo = 0, hi = cues.count
        while lo < hi {
            let mid = (lo + hi) / 2
            if cues[mid].start <= time { lo = mid + 1 } else { hi = mid }
        }
        while lo > 0 && ends[lo - 1] > time {
            lo -= 1
            if cues[lo].end > time { return cues[lo] }
        }
        return nil
    }

    static func sidecar(for url: URL) -> URL? {
        for ext in ["vtt", "srt", "VTT", "SRT"] {
            let file = url.deletingPathExtension().appendingPathExtension(ext)
            if let info = try? file.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey, .fileSizeKey]),
               info.isRegularFile == true, info.isSymbolicLink != true, (info.fileSize ?? 0) <= limit { return file }
        }
        return nil
    }

    static func importSidecar(from url: URL, to local: URL) {
        guard let file = sidecar(for: url) else { return }
        let copy = local.deletingPathExtension().appendingPathExtension(file.pathExtension.lowercased())
        if file != copy, !FileManager.default.fileExists(atPath: copy.path) {
            try? FileManager.default.copyItem(at: file, to: copy)
        }
    }

    static func load(media: URL, storage: URL?, hash: String, chosen: URL?) throws -> Self? {
        let name = SHA256.hash(data: Data(hash.utf8)).map { String(format: "%02x", $0) }.joined()
        let stored = storage?.appendingPathComponent("Transcript-\(name).vtt")
        let existing = stored.flatMap { FileManager.default.fileExists(atPath: $0.path) ? $0 : nil }
        guard let file = chosen ?? existing ?? sidecar(for: media) else { return nil }
        let access = file.startAccessingSecurityScopedResource()
        defer { if access { file.stopAccessingSecurityScopedResource() } }
        let info = try file.resourceValues(forKeys: [.fileSizeKey, .isRegularFileKey, .isSymbolicLinkKey])
        guard info.isSymbolicLink != true, info.isRegularFile == true, (info.fileSize ?? 0) <= limit else { throw Invalid() }
        let bytes = try Data(contentsOf: file)
        let transcript = try Self(data: bytes)
        try Task.checkCancellation()
        if chosen != nil, let storage, let stored {
            try FileManager.default.createDirectory(at: storage, withIntermediateDirectories: true)
            try bytes.write(to: stored, options: .atomic)
        }
        return transcript
    }
}

@MainActor @Observable
final class LectureSession {
    var loop = LectureLoop()
    var showing = false
    @ObservationIgnored private weak var player: AVPlayer?
    @ObservationIgnored private var boundary: Any?
    @ObservationIgnored private var end: Any?

    func markStart(_ time: Double, duration: Double) {
        clear()
        loop.start(time, duration: duration)
    }

    func repeatSegment(_ player: AVPlayer, to time: Double, duration: Double) {
        guard let a = loop.a, loop.b == nil, let item = player.currentItem else { return }
        loop.finish(time, duration: duration)
        guard let b = loop.b else { return }
        self.player = player
        item.forwardPlaybackEndTime = .invalid
        let limit = CMTime(seconds: b, preferredTimescale: 600)
        boundary = player.addBoundaryTimeObserver(forTimes: [NSValue(time: limit)], queue: .main) { [weak self] in
            MainActor.assumeIsolated { self?.rewind(at: b, ended: false) }
        }
        end = NotificationCenter.default.addObserver(forName: .AVPlayerItemDidPlayToEndTime, object: item,
                                                     queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.rewind(at: b, ended: true) }
        }
        player.seek(to: CMTime(seconds: a, preferredTimescale: 600), toleranceBefore: .zero, toleranceAfter: .zero)
        player.play()
    }

    private func rewind(at b: Double, ended: Bool) {
        guard let player, loop.b == b, let a = loop.a,
              ended || player.rate != 0, player.currentTime().seconds >= b - 0.03 else { return }
        player.seek(to: CMTime(seconds: a, preferredTimescale: 600), toleranceBefore: .zero, toleranceAfter: .zero)
        if ended { player.play() }
    }

    func willSeek(to time: Double) {
        if loop.b != nil && !loop.contains(time) { clear() }
    }

    func clear() {
        if let boundary { player?.removeTimeObserver(boundary) }
        if let end { NotificationCenter.default.removeObserver(end) }
        player = nil
        boundary = nil
        end = nil
        loop = LectureLoop()
    }
}
