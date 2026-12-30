import Foundation
import SwiftUI

#if os(macOS)
import AppKit
#elseif canImport(UIKit)
import UIKit
#endif

@MainActor
public final class PomodoroManager: ObservableObject {
    public static let shared = PomodoroManager()

    public static let enabledKey = "MarginGraph.Pomodoro.Enabled"
    public static let durationMinutesKey = "MarginGraph.Pomodoro.DurationMinutes"
    public static let defaultDurationMinutes = 25
    public static let defaultSnoozeMinutes = 5
    /// Minimum time spent locked, backgrounded, or inactive before returning
    /// counts as a completed break and resets the reading timer.
    public static let autoBreakResetSeconds: TimeInterval = 5 * 60
    public static let durationRange: ClosedRange<Int> = 1...120
    public static let presetDurations: [Int] = [15, 25, 45, 60]

    /// Enabled by default on iOS/iPadOS, disabled by default on macOS.
    #if os(iOS)
    public static let platformDefaultEnabled: Bool = true
    #else
    public static let platformDefaultEnabled: Bool = false
    #endif

    @Published public var isEnabled: Bool {
        didSet {
            defaults.set(isEnabled, forKey: Self.enabledKey)
            if !isEnabled {
                isBreakReminderPresented = false
                isOnBreak = false
                isSnoozed = false
                elapsedSeconds = 0
                inactiveSinceDate = nil
                activeTargetSeconds = defaultTargetSeconds
                stopTimer()
            } else {
                updateTimerState()
            }
        }
    }

    @Published public var durationMinutes: Int {
        didSet {
            let clamped = Self.clampDuration(durationMinutes)
            if clamped != durationMinutes {
                durationMinutes = clamped
                return
            }
            defaults.set(clamped, forKey: Self.durationMinutesKey)
            if !isSnoozed {
                let newTarget = TimeInterval(clamped * 60)
                activeTargetSeconds = newTarget
                if elapsedSeconds >= newTarget {
                    elapsedSeconds = 0
                }
            }
        }
    }

    @Published public private(set) var elapsedSeconds: TimeInterval = 0
    @Published public private(set) var isBreakReminderPresented: Bool = false
    @Published public private(set) var isOnBreak: Bool = false
    @Published public private(set) var isSnoozed: Bool = false
    @Published public private(set) var activeSessionStack: [UUID] = []
    @Published public private(set) var isAppActive: Bool = true
    @Published public private(set) var isSettingsPresented: Bool = false

    private let defaults: UserDefaults
    private let nowProvider: () -> Date
    private let autoScheduleTimer: Bool
    private var activeTargetSeconds: TimeInterval
    private var debugTargetSecondsOverride: TimeInterval?
    private var debugAutoBreakResetSecondsOverride: TimeInterval?
    private var lastTickDate: Date?
    private var inactiveSinceDate: Date?
    nonisolated(unsafe) private var timer: Timer?
    nonisolated(unsafe) private var appLifecycleObservers: [NSObjectProtocol] = []

    /// Caps a single timer tick delta so system sleep/wake jumps do not fire a false break reminder.
    private static let maxTickDeltaSeconds: TimeInterval = 5.0

    public init(
        defaults: UserDefaults = .standard,
        defaultEnabled: Bool = PomodoroManager.platformDefaultEnabled,
        now: @escaping () -> Date = Date.init,
        autoScheduleTimer: Bool = true,
        observeSystemLifecycle: Bool = false
    ) {
        self.defaults = defaults
        self.nowProvider = now
        self.autoScheduleTimer = autoScheduleTimer

        let resolvedEnabled: Bool
        if defaults.object(forKey: Self.enabledKey) == nil {
            resolvedEnabled = defaultEnabled
        } else {
            resolvedEnabled = defaults.bool(forKey: Self.enabledKey)
        }

        let rawDuration = defaults.object(forKey: Self.durationMinutesKey) as? Int
            ?? Self.defaultDurationMinutes
        let resolvedDuration = Self.clampDuration(rawDuration)

        self.isEnabled = resolvedEnabled
        self.durationMinutes = resolvedDuration
        self.activeTargetSeconds = TimeInterval(resolvedDuration * 60)

        #if DEBUG
        if Self.allowsDebugTestOverrides {
            if let idx = CommandLine.arguments.firstIndex(of: "-pomodoroTestSeconds"),
               idx + 1 < CommandLine.arguments.count,
               let seconds = TimeInterval(CommandLine.arguments[idx + 1]),
               seconds > 0 {
                self.debugTargetSecondsOverride = seconds
                self.activeTargetSeconds = seconds
            }
            if let idx = CommandLine.arguments.firstIndex(of: "-pomodoroTestAutoBreakSeconds"),
               idx + 1 < CommandLine.arguments.count,
               let seconds = TimeInterval(CommandLine.arguments[idx + 1]),
               seconds > 0 {
                self.debugAutoBreakResetSecondsOverride = seconds
            }
        }
        #endif

        if observeSystemLifecycle {
            installSystemLifecycleObservers()
        }
    }

    deinit {
        timer?.invalidate()
        for observer in appLifecycleObservers {
            NotificationCenter.default.removeObserver(observer)
        }
    }

    public static func clampDuration(_ minutes: Int) -> Int {
        min(max(minutes, durationRange.lowerBound), durationRange.upperBound)
    }

    #if DEBUG
    private static var allowsDebugTestOverrides: Bool {
        #if os(macOS)
        return Bundle.main.bundleIdentifier == "local.margingraph.ui-test"
        #else
        return CommandLine.arguments.contains("-isolatedStudyTest")
        #endif
    }
    #endif

    private var defaultTargetSeconds: TimeInterval {
        debugTargetSecondsOverride ?? TimeInterval(durationMinutes * 60)
    }

    private var effectiveAutoBreakResetSeconds: TimeInterval {
        debugAutoBreakResetSecondsOverride ?? Self.autoBreakResetSeconds
    }

    public var isReading: Bool {
        !activeSessionStack.isEmpty
    }

    public var isCountingDown: Bool {
        isEnabled && isReading && isAppActive && !isBreakReminderPresented && !isOnBreak && !isSettingsPresented
    }

    public var remainingSeconds: TimeInterval {
        max(0, activeTargetSeconds - elapsedSeconds)
    }

    public var formattedRemainingTime: String {
        let total = Int(ceil(remainingSeconds))
        let minutes = total / 60
        let seconds = total % 60
        return String(format: "%02d:%02d", minutes, seconds)
    }

    public var statusDescription: String {
        if !isEnabled {
            return "Off"
        }
        if isOnBreak {
            return "On a break"
        }
        if isBreakReminderPresented {
            return "Time for a break"
        }
        if isCountingDown {
            let label = isSnoozed ? "snooze remaining" : "remaining"
            return "\(formattedRemainingTime) \(label)"
        }
        if isReading && isSettingsPresented {
            return "Paused while Settings is open (\(formattedRemainingTime))"
        }
        if isReading {
            return "Paused (\(formattedRemainingTime) remaining)"
        }
        if elapsedSeconds > 0 || isSnoozed {
            return "Paused (\(formattedRemainingTime) remaining)"
        }
        return "Starts automatically when reading (\(durationMinutes) min)"
    }

    public var reminderTitle: String {
        isOnBreak ? "On a Break" : "Time for a Break"
    }

    public var reminderMessage: String {
        if isOnBreak {
            return "Step away briefly to rest your eyes and recharge. Choose I'm Back when you're ready to continue reading."
        }
        if isSnoozed {
            return "Your \(Self.defaultSnoozeMinutes)-minute snooze is up. Step away briefly to rest your eyes and recharge."
        }
        let unit = durationMinutes == 1 ? "minute" : "minutes"
        return "You've been reading for \(durationMinutes) \(unit). Step away briefly to rest your eyes and recharge."
    }

    public func shouldShowReminder(for sessionID: UUID) -> Bool {
        isBreakReminderPresented && activeSessionStack.last == sessionID
    }

    // MARK: - Reading & App Lifecycle

    public func beginReadingSession(id: UUID) {
        if !activeSessionStack.contains(id) {
            activeSessionStack.append(id)
        }
        updateTimerState()
    }

    public func endReadingSession(id: UUID) {
        activeSessionStack.removeAll { $0 == id }
        updateTimerState()
    }

    public func setAppActive(_ active: Bool) {
        guard isAppActive != active else { return }
        if !active {
            flushElapsedSinceLastTick()
            if inactiveSinceDate == nil {
                inactiveSinceDate = nowProvider()
            }
        } else if let inactiveSince = inactiveSinceDate {
            let awayDuration = nowProvider().timeIntervalSince(inactiveSince)
            inactiveSinceDate = nil
            if awayDuration >= effectiveAutoBreakResetSeconds && !isOnBreak {
                resetForCompletedAutoBreak()
            }
        }
        isAppActive = active
        updateTimerState()
    }

    public func setSettingsPresented(_ presented: Bool) {
        guard isSettingsPresented != presented else { return }
        if presented {
            flushElapsedSinceLastTick()
        }
        isSettingsPresented = presented
        updateTimerState()
    }

    // MARK: - Actions

    public func takeBreak() {
        isOnBreak = true
        isBreakReminderPresented = true
        isSnoozed = false
        elapsedSeconds = 0
        inactiveSinceDate = nil
        activeTargetSeconds = defaultTargetSeconds
        stopTimer()
    }

    public func resumeFromBreak() {
        isOnBreak = false
        isBreakReminderPresented = false
        isSnoozed = false
        elapsedSeconds = 0
        inactiveSinceDate = nil
        activeTargetSeconds = defaultTargetSeconds
        lastTickDate = nil
        updateTimerState()
    }

    public func snooze(minutes: Int = PomodoroManager.defaultSnoozeMinutes) {
        let clamped = max(1, minutes)
        isOnBreak = false
        isBreakReminderPresented = false
        isSnoozed = true
        elapsedSeconds = 0
        inactiveSinceDate = nil
        activeTargetSeconds = TimeInterval(clamped * 60)
        lastTickDate = isCountingDown ? nowProvider() : nil
        updateTimerState()
    }

    public func reset() {
        isOnBreak = false
        isBreakReminderPresented = false
        isSnoozed = false
        elapsedSeconds = 0
        inactiveSinceDate = nil
        activeTargetSeconds = defaultTargetSeconds
        lastTickDate = isCountingDown ? nowProvider() : nil
        updateTimerState()
    }

    /// Advances the timer by the current wall-clock delta since the last tick.
    public func tick() {
        guard isCountingDown else {
            lastTickDate = nil
            return
        }
        let now = nowProvider()
        guard let last = lastTickDate else {
            lastTickDate = now
            return
        }
        let rawDelta = now.timeIntervalSince(last)
        lastTickDate = now
        let delta = max(0, min(rawDelta, Self.maxTickDeltaSeconds))
        advance(by: delta)
    }

    /// Directly advances elapsed reading time (useful for deterministic unit tests).
    public func advance(by seconds: TimeInterval) {
        guard isCountingDown, seconds > 0 else { return }
        elapsedSeconds += seconds
        if elapsedSeconds >= activeTargetSeconds {
            elapsedSeconds = activeTargetSeconds
            triggerBreakReminder()
        }
    }

    // MARK: - Internal

    private func resetForCompletedAutoBreak() {
        isBreakReminderPresented = false
        isSnoozed = false
        elapsedSeconds = 0
        activeTargetSeconds = defaultTargetSeconds
        lastTickDate = nil
    }

    private func triggerBreakReminder() {
        stopTimer()
        isOnBreak = false
        isBreakReminderPresented = true
        #if canImport(UIKit)
        UINotificationFeedbackGenerator().notificationOccurred(.success)
        #endif
    }

    private func flushElapsedSinceLastTick() {
        guard isCountingDown, let last = lastTickDate else {
            lastTickDate = nil
            return
        }
        let now = nowProvider()
        let rawDelta = now.timeIntervalSince(last)
        lastTickDate = nil
        let delta = max(0, min(rawDelta, Self.maxTickDeltaSeconds))
        if delta > 0 {
            elapsedSeconds = min(activeTargetSeconds, elapsedSeconds + delta)
            if elapsedSeconds >= activeTargetSeconds {
                triggerBreakReminder()
            }
        }
    }

    private func updateTimerState() {
        if isCountingDown {
            if lastTickDate == nil {
                lastTickDate = nowProvider()
            }
            if autoScheduleTimer && timer == nil {
                let scheduled = Timer(timeInterval: 1.0, repeats: true) { [weak self] _ in
                    Task { @MainActor [weak self] in
                        self?.tick()
                    }
                }
                RunLoop.main.add(scheduled, forMode: .common)
                timer = scheduled
            }
        } else {
            stopTimer()
        }
    }

    private func stopTimer() {
        timer?.invalidate()
        timer = nil
        lastTickDate = nil
    }

    private func installSystemLifecycleObservers() {
        guard appLifecycleObservers.isEmpty else { return }
        #if os(macOS)
        isAppActive = NSApp?.isActive ?? true
        installMacLifecycleObservers()
        #elseif canImport(UIKit)
        isAppActive = UIApplication.shared.applicationState == .active
        if !isAppActive {
            inactiveSinceDate = nowProvider()
        }
        installUIKitLifecycleObservers()
        #endif
        updateTimerState()
    }

    #if os(macOS)
    private func installMacLifecycleObservers() {
        let center = NotificationCenter.default
        let became = center.addObserver(
            forName: NSApplication.didBecomeActiveNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.setAppActive(true)
            }
        }
        let resigned = center.addObserver(
            forName: NSApplication.didResignActiveNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.setAppActive(false)
            }
        }
        appLifecycleObservers = [became, resigned]
    }
    #elseif canImport(UIKit)
    private func installUIKitLifecycleObservers() {
        let center = NotificationCenter.default
        let deactivateNames: [Notification.Name] = [
            UIApplication.willResignActiveNotification,
            UIApplication.didEnterBackgroundNotification,
            UIApplication.protectedDataWillBecomeUnavailableNotification
        ]
        var observers: [NSObjectProtocol] = deactivateNames.map { name in
            center.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                Task { @MainActor [weak self] in
                    self?.setAppActive(false)
                }
            }
        }
        let becameActive = center.addObserver(
            forName: UIApplication.didBecomeActiveNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.setAppActive(true)
            }
        }
        // On passcode-locked devices, protected data can become available
        // before the user returns to MarginGraph; only resume if active.
        let unlocked = center.addObserver(
            forName: UIApplication.protectedDataDidBecomeAvailableNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor [weak self] in
                if UIApplication.shared.applicationState == .active {
                    self?.setAppActive(true)
                }
            }
        }
        observers.append(becameActive)
        observers.append(unlocked)
        appLifecycleObservers = observers
    }
    #endif
}

// MARK: - App-Wide Shared Instance Wiring

public extension PomodoroManager {
    /// Installs system lifecycle observers once for the shared singleton.
    func startObservingSystemLifecycle() {
        installSystemLifecycleObservers()
    }
}
