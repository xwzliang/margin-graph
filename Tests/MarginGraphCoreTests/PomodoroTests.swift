import Foundation
import XCTest
@testable import MarginGraphCore

@MainActor
final class PomodoroTests: XCTestCase {
    private func withIsolatedDefaults(_ body: (UserDefaults) -> Void) {
        let suiteName = "MarginGraphPomodoroTests.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        defaults.removePersistentDomain(forName: suiteName)
        defer { defaults.removePersistentDomain(forName: suiteName) }
        body(defaults)
    }

    func testPlatformDefaultEnabled() {
        withIsolatedDefaults { defaults in
            #if os(iOS)
            XCTAssertTrue(PomodoroManager.platformDefaultEnabled)
            #else
            XCTAssertFalse(PomodoroManager.platformDefaultEnabled)
            #endif

            let defaultManager = PomodoroManager(defaults: defaults, autoScheduleTimer: false)
            XCTAssertEqual(defaultManager.isEnabled, PomodoroManager.platformDefaultEnabled)
            XCTAssertEqual(defaultManager.durationMinutes, PomodoroManager.defaultDurationMinutes)
        }
    }

    func testPersistenceOfEnabledAndDuration() {
        withIsolatedDefaults { defaults in
            let manager = PomodoroManager(
                defaults: defaults,
                defaultEnabled: false,
                autoScheduleTimer: false
            )
            XCTAssertFalse(manager.isEnabled)
            manager.isEnabled = true
            manager.durationMinutes = 40

            let reloaded = PomodoroManager(
                defaults: defaults,
                defaultEnabled: false,
                autoScheduleTimer: false
            )
            XCTAssertTrue(reloaded.isEnabled)
            XCTAssertEqual(reloaded.durationMinutes, 40)
        }
    }

    func testDurationClampingAndAdjustmentWhileReading() {
        withIsolatedDefaults { defaults in
            let manager = PomodoroManager(
                defaults: defaults,
                defaultEnabled: true,
                autoScheduleTimer: false
            )
            let session = UUID()
            manager.beginReadingSession(id: session)

            manager.durationMinutes = 0
            XCTAssertEqual(manager.durationMinutes, 1)

            manager.durationMinutes = 999
            XCTAssertEqual(manager.durationMinutes, 120)

            manager.durationMinutes = 25
            manager.advance(by: 600) // 10 minutes
            XCTAssertEqual(manager.remainingSeconds, 900, accuracy: 0.001)

            // Extending duration keeps elapsed reading time.
            manager.durationMinutes = 30
            XCTAssertEqual(manager.elapsedSeconds, 600, accuracy: 0.001)
            XCTAssertEqual(manager.remainingSeconds, 1200, accuracy: 0.001)

            // Lowering duration below elapsed resets safely instead of firing inside Settings.
            manager.durationMinutes = 5
            XCTAssertEqual(manager.elapsedSeconds, 0, accuracy: 0.001)
            XCTAssertFalse(manager.isBreakReminderPresented)
        }
    }

    func testCountsOnlyWhenEnabledReadingAppActiveAndSettingsClosed() {
        withIsolatedDefaults { defaults in
            let manager = PomodoroManager(
                defaults: defaults,
                defaultEnabled: false,
                autoScheduleTimer: false
            )
            let session = UUID()
            manager.durationMinutes = 1

            // Disabled -> does not advance.
            manager.beginReadingSession(id: session)
            manager.advance(by: 30)
            XCTAssertEqual(manager.elapsedSeconds, 0)

            // Enabled while reading and active -> advances.
            manager.isEnabled = true
            XCTAssertTrue(manager.isCountingDown)
            manager.advance(by: 20)
            XCTAssertEqual(manager.elapsedSeconds, 20, accuracy: 0.001)

            // App inactive -> paused.
            manager.setAppActive(false)
            XCTAssertFalse(manager.isCountingDown)
            manager.advance(by: 20)
            XCTAssertEqual(manager.elapsedSeconds, 20, accuracy: 0.001)

            // App active again, Settings open -> paused.
            manager.setAppActive(true)
            manager.setSettingsPresented(true)
            XCTAssertFalse(manager.isCountingDown)
            manager.advance(by: 20)
            XCTAssertEqual(manager.elapsedSeconds, 20, accuracy: 0.001)

            // Settings closed -> resumes and triggers break reminder at 60s.
            manager.setSettingsPresented(false)
            manager.advance(by: 40)
            XCTAssertTrue(manager.isBreakReminderPresented)
            XCTAssertFalse(manager.isCountingDown)
        }
    }

    func testBreakReminderActionsSnoozeAndDisable() {
        withIsolatedDefaults { defaults in
            let manager = PomodoroManager(
                defaults: defaults,
                defaultEnabled: true,
                autoScheduleTimer: false
            )
            let session = UUID()
            manager.durationMinutes = 1
            manager.beginReadingSession(id: session)

            manager.advance(by: 60)
            XCTAssertTrue(manager.isBreakReminderPresented)
            XCTAssertTrue(manager.shouldShowReminder(for: session))
            XCTAssertEqual(
                manager.reminderMessage,
                "You've been reading for 1 minute. Step away briefly to rest your eyes and recharge."
            )

            // Snooze schedules a 5-minute reminder.
            manager.snooze(minutes: 5)
            XCTAssertFalse(manager.isBreakReminderPresented)
            XCTAssertTrue(manager.isSnoozed)
            XCTAssertEqual(manager.remainingSeconds, 300, accuracy: 0.001)
            manager.advance(by: 299)
            XCTAssertFalse(manager.isBreakReminderPresented)
            manager.advance(by: 1)
            XCTAssertTrue(manager.isBreakReminderPresented)
            XCTAssertTrue(manager.reminderMessage.contains("5-minute snooze"))

            // Take a break keeps the popup visible, pauses countdown, and switches to "On a Break".
            manager.takeBreak()
            XCTAssertTrue(manager.isBreakReminderPresented)
            XCTAssertTrue(manager.isOnBreak)
            XCTAssertTrue(manager.shouldShowReminder(for: session))
            XCTAssertFalse(manager.isSnoozed)
            XCTAssertFalse(manager.isCountingDown)
            XCTAssertEqual(manager.reminderTitle, "On a Break")
            XCTAssertEqual(manager.statusDescription, "On a break")
            XCTAssertEqual(manager.elapsedSeconds, 0, accuracy: 0.001)
            XCTAssertEqual(manager.remainingSeconds, 60, accuracy: 0.001)

            // Advancing while on break must not advance the timer.
            manager.advance(by: 30)
            XCTAssertEqual(manager.elapsedSeconds, 0, accuracy: 0.001)

            // "I'm Back" dismisses the popup and restarts the timer for normal reading.
            manager.resumeFromBreak()
            XCTAssertFalse(manager.isBreakReminderPresented)
            XCTAssertFalse(manager.isOnBreak)
            XCTAssertTrue(manager.isCountingDown)
            XCTAssertEqual(manager.elapsedSeconds, 0, accuracy: 0.001)
            XCTAssertEqual(manager.remainingSeconds, 60, accuracy: 0.001)

            // Timer restarts and can trigger the next break reminder normally.
            manager.advance(by: 60)
            XCTAssertTrue(manager.isBreakReminderPresented)
            XCTAssertFalse(manager.isOnBreak)

            // Disabling while on break dismisses and clears both flags.
            manager.takeBreak()
            XCTAssertTrue(manager.isOnBreak)
            manager.isEnabled = false
            XCTAssertFalse(manager.isBreakReminderPresented)
            XCTAssertFalse(manager.isOnBreak)
            XCTAssertEqual(manager.elapsedSeconds, 0, accuracy: 0.001)
        }
    }

    func testNestedReadingSessionsShowReminderOnlyOnTopSession() {
        withIsolatedDefaults { defaults in
            let manager = PomodoroManager(
                defaults: defaults,
                defaultEnabled: true,
                autoScheduleTimer: false
            )
            let parent = UUID()
            let nested = UUID()
            manager.durationMinutes = 1

            manager.beginReadingSession(id: parent)
            manager.beginReadingSession(id: nested)
            manager.advance(by: 60)

            XCTAssertTrue(manager.isBreakReminderPresented)
            XCTAssertFalse(manager.shouldShowReminder(for: parent))
            XCTAssertTrue(manager.shouldShowReminder(for: nested))

            // Closing nested reader hands reminder ownership back to parent.
            manager.endReadingSession(id: nested)
            XCTAssertTrue(manager.shouldShowReminder(for: parent))
            XCTAssertTrue(manager.isReading)

            manager.endReadingSession(id: parent)
            XCTAssertFalse(manager.isReading)
        }
    }

    func testTickClampsSleepSpikeDelta() {
        withIsolatedDefaults { defaults in
            var now = Date(timeIntervalSince1970: 1_000)
            let manager = PomodoroManager(
                defaults: defaults,
                defaultEnabled: true,
                now: { now },
                autoScheduleTimer: false
            )
            let session = UUID()
            manager.durationMinutes = 25
            manager.beginReadingSession(id: session)

            // First tick initializes lastTickDate, then simulate a 1-hour system sleep jump.
            manager.tick()
            now = now.addingTimeInterval(3_600)
            manager.tick()

            XCTAssertLessThanOrEqual(manager.elapsedSeconds, 5.0)
            XCTAssertFalse(manager.isBreakReminderPresented)
        }
    }

    func testFormattedRemainingTime() {
        withIsolatedDefaults { defaults in
            let manager = PomodoroManager(
                defaults: defaults,
                defaultEnabled: true,
                autoScheduleTimer: false
            )
            manager.durationMinutes = 25
            XCTAssertEqual(manager.formattedRemainingTime, "25:00")

            manager.beginReadingSession(id: UUID())
            manager.advance(by: 61)
            XCTAssertEqual(manager.formattedRemainingTime, "23:59")
        }
    }

    func testAwayLessThanFiveMinutesResumesWithoutReset() {
        withIsolatedDefaults { defaults in
            var now = Date(timeIntervalSince1970: 1_000)
            let manager = PomodoroManager(
                defaults: defaults,
                defaultEnabled: true,
                now: { now },
                autoScheduleTimer: false
            )
            manager.durationMinutes = 25
            manager.beginReadingSession(id: UUID())
            manager.advance(by: 600) // 10 minutes elapsed

            // Lock / background for 4m59s (299s) -> must resume from 10:00 elapsed.
            manager.setAppActive(false)
            now = now.addingTimeInterval(299)
            manager.setAppActive(true)

            XCTAssertEqual(manager.elapsedSeconds, 600, accuracy: 0.001)
            XCTAssertEqual(manager.remainingSeconds, 900, accuracy: 0.001)
            XCTAssertTrue(manager.isCountingDown)
        }
    }

    func testAwayFiveMinutesOrMoreResetsTimerAsBreak() {
        withIsolatedDefaults { defaults in
            var now = Date(timeIntervalSince1970: 1_000)
            let manager = PomodoroManager(
                defaults: defaults,
                defaultEnabled: true,
                now: { now },
                autoScheduleTimer: false
            )
            manager.durationMinutes = 25
            manager.beginReadingSession(id: UUID())
            manager.advance(by: 600) // 10 minutes elapsed

            // Lock / background for exactly 5 minutes (300s) -> reset timer.
            manager.setAppActive(false)
            now = now.addingTimeInterval(PomodoroManager.autoBreakResetSeconds)
            manager.setAppActive(true)

            XCTAssertEqual(manager.elapsedSeconds, 0, accuracy: 0.001)
            XCTAssertEqual(manager.remainingSeconds, 1_500, accuracy: 0.001)
            XCTAssertTrue(manager.isCountingDown)
            XCTAssertFalse(manager.isBreakReminderPresented)
            XCTAssertFalse(manager.isSnoozed)
        }
    }

    func testAwayFiveMinutesDismissesStaleReminderAndClearsSnoozeButKeepsExplicitOnBreak() {
        withIsolatedDefaults { defaults in
            var now = Date(timeIntervalSince1970: 1_000)
            let manager = PomodoroManager(
                defaults: defaults,
                defaultEnabled: true,
                now: { now },
                autoScheduleTimer: false
            )
            manager.durationMinutes = 1
            manager.beginReadingSession(id: UUID())

            // Stale "Time for a Break" reminder clears after 5 min away.
            manager.advance(by: 60)
            XCTAssertTrue(manager.isBreakReminderPresented)
            XCTAssertFalse(manager.isOnBreak)
            manager.setAppActive(false)
            now = now.addingTimeInterval(300)
            manager.setAppActive(true)
            XCTAssertFalse(manager.isBreakReminderPresented)
            XCTAssertEqual(manager.elapsedSeconds, 0, accuracy: 0.001)
            XCTAssertEqual(manager.remainingSeconds, 60, accuracy: 0.001)

            // Active snooze resets back to configured duration after 5 min away.
            manager.advance(by: 60)
            manager.snooze(minutes: 5)
            XCTAssertTrue(manager.isSnoozed)
            manager.advance(by: 120)
            manager.setAppActive(false)
            now = now.addingTimeInterval(300)
            manager.setAppActive(true)
            XCTAssertFalse(manager.isSnoozed)
            XCTAssertEqual(manager.elapsedSeconds, 0, accuracy: 0.001)
            XCTAssertEqual(manager.remainingSeconds, 60, accuracy: 0.001)

            // Explicit "Take a Break" ("I'm Back") stays visible even after 5+ min away.
            manager.advance(by: 60)
            manager.takeBreak()
            XCTAssertTrue(manager.isOnBreak)
            manager.setAppActive(false)
            now = now.addingTimeInterval(600)
            manager.setAppActive(true)
            XCTAssertTrue(manager.isOnBreak)
            XCTAssertTrue(manager.isBreakReminderPresented)
            XCTAssertFalse(manager.isCountingDown)
        }
    }

    func testClockRollbackWhileInactiveDoesNotReset() {
        withIsolatedDefaults { defaults in
            var now = Date(timeIntervalSince1970: 5_000)
            let manager = PomodoroManager(
                defaults: defaults,
                defaultEnabled: true,
                now: { now },
                autoScheduleTimer: false
            )
            manager.durationMinutes = 25
            manager.beginReadingSession(id: UUID())
            manager.advance(by: 300)

            manager.setAppActive(false)
            now = now.addingTimeInterval(-120)
            manager.setAppActive(true)

            XCTAssertEqual(manager.elapsedSeconds, 300, accuracy: 0.001)
            XCTAssertTrue(manager.isCountingDown)
        }
    }
}
