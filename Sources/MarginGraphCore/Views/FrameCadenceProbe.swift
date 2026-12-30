#if DEBUG
import Foundation
import QuartzCore
#if os(macOS)
import AppKit
#elseif canImport(UIKit)
import UIKit
#endif

/// DEBUG-only per-frame display-link cadence profiler shared across macOS and iOS.
@MainActor
public final class FrameCadenceProbe: NSObject {
    #if os(macOS)
    public typealias Window = NSWindow
    #elseif canImport(UIKit)
    public typealias Window = UIWindow
    #endif

    public enum ProbeError: Error, LocalizedError {
        case invalidDuration, invalidPhase, timedOut

        public var errorDescription: String? {
            switch self {
            case .invalidDuration: "Probe duration must be finite and within (0, 3600] seconds."
            case .invalidPhase: "Probe phase must produce a non-empty, safe filename component."
            case .timedOut: "Display link probe timed out before completing."
            }
        }
    }

    private let seconds: Double
    private let outputURL: URL
    private let step: @MainActor (Double) -> Void
    private var continuation: CheckedContinuation<URL, Error>?
    private var displayLink: CADisplayLink?
    private var timeoutTask: Task<Void, Never>?
    private var firstTickTime: CFTimeInterval?
    private var samples: [(elapsed: Double, timestamp: Double, target: Double, work: Double)] = []

    private init(seconds: Double, outputURL: URL, step: @escaping @MainActor (Double) -> Void) {
        self.seconds = seconds
        self.outputURL = outputURL
        self.step = step
        samples.reserveCapacity(min(max(64, Int((seconds * 120).rounded(.up)) + 32), 60_000))
        super.init()
    }

    /// Runs a display-link-driven probe on `window`, flushing raw frame timings to a temp CSV.
    public static func run(
        window: Window,
        phase: String,
        seconds: Double = 4,
        step: @escaping @MainActor (Double) -> Void
    ) async throws -> URL {
        guard seconds.isFinite, seconds > 0, seconds <= 3600 else {
            throw ProbeError.invalidDuration
        }
        try Task.checkCancellation()
        let url = try outputURL(for: phase)
        let probe = FrameCadenceProbe(seconds: seconds, outputURL: url, step: step)
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { probe.start(continuation: $0, window: window) }
        } onCancel: {
            Task { @MainActor in probe.finish { throw CancellationError() } }
        }
    }

    private func start(continuation: CheckedContinuation<URL, Error>, window: Window) {
        self.continuation = continuation
        guard !Task.isCancelled else {
            return finish { throw CancellationError() }
        }
        #if os(macOS)
        let screenLink = window.screen == nil
            ? NSScreen.main?.displayLink(target: self, selector: #selector(tick(_:)))
            : nil
        let link = screenLink ?? window.displayLink(target: self, selector: #selector(tick(_:)))
        #elseif canImport(UIKit)
        let link = window.windowScene?.screen.displayLink(withTarget: self, selector: #selector(tick(_:)))
            ?? CADisplayLink(target: self, selector: #selector(tick(_:)))
        #endif
        displayLink = link
        link.add(to: .main, forMode: .common)
        let timeout = seconds + max(3.0, min(10.0, seconds))
        timeoutTask = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .seconds(timeout))
            if !Task.isCancelled { self?.finish { throw ProbeError.timedOut } }
        }
    }

    @objc private func tick(_ link: CADisplayLink) {
        guard continuation != nil else {
            displayLink?.invalidate()
            return
        }
        let now = CACurrentMediaTime()
        let origin = firstTickTime ?? now
        firstTickTime = origin
        let elapsed = max(0, now - origin)
        let progress = min(1.0, max(0.0, elapsed / seconds))
        let (timestamp, targetTimestamp) = (link.timestamp, link.targetTimestamp)
        let workStart = CACurrentMediaTime()
        step(progress)
        let work = max(0, CACurrentMediaTime() - workStart)
        guard continuation != nil else { return }
        samples.append((elapsed, timestamp, targetTimestamp, work))
        if elapsed >= seconds { finish { try writeCSV() } }
    }

    private func finish(_ result: () throws -> URL) {
        guard let continuation else { return }
        self.continuation = nil
        displayLink?.invalidate()
        timeoutTask?.cancel()
        continuation.resume(with: Result(catching: result))
    }

    private static func outputURL(for phase: String) throws -> URL {
        let safe = String(phase.trimmingCharacters(in: .whitespacesAndNewlines).map {
            ($0.isASCII && ($0.isLetter || $0.isNumber || $0 == "-" || $0 == "_" || $0 == ".")) ? $0 : "-"
        }).trimmingCharacters(in: CharacterSet(charactersIn: "."))
        guard !safe.isEmpty, !safe.contains("..") else { throw ProbeError.invalidPhase }
        return FileManager.default.temporaryDirectory
            .appendingPathComponent("mg-cadence-\(safe).csv", isDirectory: false)
    }

    private func writeCSV() throws -> URL {
        let header = "elapsed_s,timestamp_s,target_s,work_s\n"
        var csv = header
        csv.reserveCapacity(samples.count * 52 + header.utf8.count)
        for s in samples {
            csv += "\(s.elapsed),\(s.timestamp),\(s.target),\(s.work)\n"
        }
        try Data(csv.utf8).write(to: outputURL, options: .atomic)
        return outputURL
    }
}
#endif
