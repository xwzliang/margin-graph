import Darwin
import Foundation
import os.log

/// Lightweight background watchdog that detects macOS main-thread stalls
/// (>= 400ms unresponsive, i.e. spinning wait cursor / beachball) and logs
/// the exact symbolicated main-thread stack trace + app context to:
/// `~/Library/Logs/MarginGraph/beachball.log`
final class BeachballWatchdog: @unchecked Sendable {
    static let shared = BeachballWatchdog()

    static var logURL: URL {
        let logsDir = FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/Logs/MarginGraph", isDirectory: true)
        try? FileManager.default.createDirectory(at: logsDir, withIntermediateDirectories: true)
        return logsDir.appendingPathComponent("beachball.log")
    }

    private let logger = Logger(subsystem: "com.broliang.MarginGraph", category: "Beachball")
    private let lock = NSLock()
    private let maxLogBytes: UInt64 = 2 * 1024 * 1024

    private var started = false
    private var contextSummary = "starting"
    private var mainThread: pthread_t?
    private var watchdogThread: Thread?
    private var stopRequested = false

    // Ping/pong state protected by `lock`
    private var pingSentAt: CFAbsoluteTime = 0
    private var awaitingPong = false
    private var activeStallStart: CFAbsoluteTime = 0
    private var lastSnapshotAt: CFAbsoluteTime = 0
    private var stallID = 0
    private var snapshotIndex = 0

    // Thresholds
    private let pingInterval: TimeInterval = 0.20
    private let stallThreshold: TimeInterval = 0.40
    private let repeatSnapshotInterval: TimeInterval = 1.50

    // Async-signal-safe capture buffer populated only inside SIGUSR2 handler
    nonisolated(unsafe) private static var capturedFrames = UnsafeMutablePointer<UnsafeMutableRawPointer?>.allocate(capacity: 64)
    nonisolated(unsafe) private static var capturedCount: Int32 = 0
    nonisolated(unsafe) private static var captureReady: Int32 = 0

    private static let demangleFn: (@convention(c) (UnsafePointer<CChar>, Int, UnsafeMutablePointer<CChar>?, UnsafeMutablePointer<Int>?, UInt32) -> UnsafeMutablePointer<CChar>?)? = {
        guard let sym = dlsym(UnsafeMutableRawPointer(bitPattern: -2), "swift_demangle") else { return nil }
        return unsafeBitCast(sym, to: (@convention(c) (UnsafePointer<CChar>, Int, UnsafeMutablePointer<CChar>?, UnsafeMutablePointer<Int>?, UInt32) -> UnsafeMutablePointer<CChar>?)?.self)
    }()

    private init() {}

    @MainActor
    func start() {
        lock.lock()
        guard !started else {
            lock.unlock()
            return
        }
        started = true
        mainThread = pthread_self()
        stopRequested = false
        lock.unlock()

        installSignalHandler()
        appendLog("==== Watchdog started (pid=\(ProcessInfo.processInfo.processIdentifier), build=\(Bundle.main.infoDictionary?["CFBundleVersion"] as? String ?? "dev"), threshold=\(Int(stallThreshold * 1000))ms) ====")

        let thread = Thread { [weak self] in
            self?.runLoop()
        }
        thread.name = "MarginGraph.BeachballWatchdog"
        thread.qualityOfService = .userInteractive
        watchdogThread = thread
        thread.start()
    }

    func setContext(_ summary: String) {
        lock.lock()
        contextSummary = summary
        lock.unlock()
    }

    private func installSignalHandler() {
        var action = sigaction()
        action.__sigaction_u.__sa_handler = { _ in
            let count = backtrace(BeachballWatchdog.capturedFrames, 64)
            BeachballWatchdog.capturedCount = count
            OSAtomicIncrement32Barrier(&BeachballWatchdog.captureReady)
        }
        sigemptyset(&action.sa_mask)
        action.sa_flags = SA_RESTART
        sigaction(SIGUSR2, &action, nil)
    }

    private func runLoop() {
        while true {
            lock.lock()
            let shouldStop = stopRequested
            let awaiting = awaitingPong
            let sentAt = pingSentAt
            let stallStart = activeStallStart
            let lastSnap = lastSnapshotAt
            let targetThread = mainThread
            lock.unlock()

            if shouldStop { return }

            let now = CFAbsoluteTimeGetCurrent()

            if !awaiting {
                lock.lock()
                awaitingPong = true
                pingSentAt = now
                lock.unlock()

                DispatchQueue.main.async { [weak self] in
                    guard let self else { return }
                    let pongTime = CFAbsoluteTimeGetCurrent()
                    self.lock.lock()
                    let hadStall = self.activeStallStart > 0
                    let endedID = self.stallID
                    let totalMs = hadStall ? Int(((pongTime - self.activeStallStart) * 1000).rounded()) : 0
                    let ctx = self.contextSummary
                    self.awaitingPong = false
                    self.activeStallStart = 0
                    self.lastSnapshotAt = 0
                    self.snapshotIndex = 0
                    self.lock.unlock()

                    if hadStall {
                        self.logger.warning("STALL #\(endedID) ENDED total=\(totalMs)ms ctx=\(ctx, privacy: .public)")
                        self.appendLog("---- STALL #\(endedID) ENDED total=\(totalMs)ms | ctx: \(ctx) ----")
                    }
                }
            } else {
                let elapsed = now - sentAt
                if elapsed >= stallThreshold {
                    let isNewStall = stallStart == 0
                    let shouldDump = isNewStall || (now - lastSnap >= repeatSnapshotInterval)
                    if shouldDump, let targetThread {
                        lock.lock()
                        if activeStallStart == 0 {
                            stallID += 1
                            activeStallStart = sentAt
                            snapshotIndex = 0
                        }
                        snapshotIndex += 1
                        lastSnapshotAt = now
                        let currentID = stallID
                        let snapIdx = snapshotIndex
                        let ctx = contextSummary
                        let totalMs = Int(((now - activeStallStart) * 1000).rounded())
                        lock.unlock()

                        let stack = captureMainThreadStack(targetThread)
                        let header = "STALL #\(currentID) (snapshot \(snapIdx)) duration=\(totalMs)ms | ctx: \(ctx)"
                        logger.warning("\(header, privacy: .public)\n\(stack, privacy: .public)")
                        appendLog("[\(timestamp())] \(header)\n\(stack)")
                    }
                }
            }

            Thread.sleep(forTimeInterval: pingInterval)
        }
    }

    private func captureMainThreadStack(_ thread: pthread_t) -> String {
        BeachballWatchdog.captureReady = 0
        BeachballWatchdog.capturedCount = 0
        guard pthread_kill(thread, SIGUSR2) == 0 else {
            return "  <failed to signal main thread>"
        }

        // Wait up to 30ms for signal handler to populate capturedFrames
        var waited = 0
        while BeachballWatchdog.captureReady == 0 && waited < 30 {
            usleep(1000)
            waited += 1
        }
        guard BeachballWatchdog.captureReady != 0 else {
            return "  <main thread did not handle SIGUSR2 within 30ms (likely deep kernel/driver wait)>"
        }

        let count = Int(BeachballWatchdog.capturedCount)
        guard count > 0 else { return "  <empty backtrace>" }

        var lines: [String] = []
        lines.reserveCapacity(count)
        for i in 0..<min(count, 40) {
            guard let addr = BeachballWatchdog.capturedFrames[i] else { continue }
            var info = Dl_info()
            if dladdr(addr, &info) != 0 {
                let image = info.dli_fname.map { URL(fileURLWithPath: String(cString: $0)).lastPathComponent } ?? "?"
                let rawSym = info.dli_sname.map { String(cString: $0) } ?? "<redacted>"
                let sym = Self.demangle(rawSym)
                let offset = UInt(bitPattern: addr) - UInt(bitPattern: info.dli_saddr)
                lines.append(String(format: "  #%02d  %-28@  %@ + 0x%lx", i, image, sym, offset))
            } else {
                lines.append(String(format: "  #%02d  0x%lx", i, UInt(bitPattern: addr)))
            }
        }
        return lines.joined(separator: "\n")
    }

    private static func demangle(_ symbol: String) -> String {
        guard symbol.hasPrefix("$s") || symbol.hasPrefix("_$s") || symbol.hasPrefix("$S") else {
            return symbol
        }
        guard let fn = demangleFn else { return symbol }
        guard let ptr = symbol.withCString({ fn($0, strlen($0), nil, nil, 0) }) else {
            return symbol
        }
        defer { free(ptr) }
        return String(cString: ptr)
    }

    private func timestamp() -> String {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return formatter.string(from: Date())
    }

    private func appendLog(_ text: String) {
        let url = Self.logURL
        let entry = text + "\n"
        guard let data = entry.data(using: .utf8) else { return }

        if let attrs = try? FileManager.default.attributesOfItem(atPath: url.path),
           let size = attrs[.size] as? UInt64,
           size > maxLogBytes {
            let prev = url.deletingLastPathComponent().appendingPathComponent("beachball.prev.log")
            try? FileManager.default.removeItem(at: prev)
            try? FileManager.default.moveItem(at: url, to: prev)
        }

        if FileManager.default.fileExists(atPath: url.path),
           let handle = try? FileHandle(forWritingTo: url) {
            defer { try? handle.close() }
            handle.seekToEndOfFile()
            handle.write(data)
        } else {
            try? data.write(to: url, options: .atomic)
        }
    }
}
