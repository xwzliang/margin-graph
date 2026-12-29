import SwiftUI

public struct PomodoroBreakReminderOverlay: ViewModifier {
    @ObservedObject private var manager: PomodoroManager
    private let sessionID: UUID?

    public init(manager: PomodoroManager = .shared, sessionID: UUID? = nil) {
        self.manager = manager
        self.sessionID = sessionID
    }

    private var shouldShow: Bool {
        if let sessionID {
            return manager.shouldShowReminder(for: sessionID)
        }
        return manager.isBreakReminderPresented
    }

    public func body(content: Content) -> some View {
        content
            .disabled(shouldShow)
            .accessibilityHidden(shouldShow)
            .overlay {
                ZStack {
                    if shouldShow {
                        ZStack {
                            Color.black.opacity(0.32)
                                .ignoresSafeArea()
                                .accessibilityHidden(true)

                            PomodoroBreakReminderCard(manager: manager)
                                .padding(16)
                        }
                        .transition(.opacity)
                        .zIndex(900)
                    }
                }
                .allowsHitTesting(shouldShow)
            }
            .motionAnimation(MotionTokens.pane, value: shouldShow, reduceMotionFallback: MotionTokens.reduceMotionCrossfade)
    }
}

public extension View {
    func pomodoroBreakReminder(
        manager: PomodoroManager = .shared,
        sessionID: UUID? = nil
    ) -> some View {
        modifier(PomodoroBreakReminderOverlay(manager: manager, sessionID: sessionID))
    }
}

public struct PomodoroBreakReminderCard: View {
    @ObservedObject private var manager: PomodoroManager

    public init(manager: PomodoroManager = .shared) {
        self.manager = manager
    }

    public var body: some View {
        VStack(spacing: 16) {
            Image(systemName: "cup.and.saucer.fill")
                .font(.system(size: 30, weight: .semibold))
                .foregroundStyle(MarginNoteTheme.warning)
                .frame(width: 60, height: 60)
                .background(MarginNoteTheme.warning.opacity(0.14), in: Circle())
                .accessibilityHidden(true)

            VStack(spacing: 6) {
                Text(manager.reminderTitle)
                    .font(.title3.bold())
                    .multilineTextAlignment(.center)
                    .accessibilityAddTraits(.isHeader)

                Text(manager.reminderMessage)
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
                    .fixedSize(horizontal: false, vertical: true)
            }

            VStack(spacing: 8) {
                Button {
                    if manager.isOnBreak {
                        manager.resumeFromBreak()
                    } else {
                        manager.takeBreak()
                    }
                } label: {
                    Text(manager.isOnBreak ? "I'm Back" : "Take a Break")
                        .font(.body.weight(.semibold))
                        .frame(maxWidth: .infinity, minHeight: 44)
                }
                .buttonStyle(.borderedProminent)
                .keyboardShortcut(.defaultAction)
                .accessibilityIdentifier(manager.isOnBreak ? "pomodoro.imBack" : "pomodoro.takeBreak")

                if !manager.isOnBreak {
                    Button {
                        manager.snooze(minutes: PomodoroManager.defaultSnoozeMinutes)
                    } label: {
                        Text("Remind in \(PomodoroManager.defaultSnoozeMinutes) min")
                            .frame(maxWidth: .infinity, minHeight: 44)
                    }
                    .buttonStyle(.bordered)
                    .keyboardShortcut(.cancelAction)
                    .accessibilityIdentifier("pomodoro.snooze")
                }

                Button {
                    manager.isEnabled = false
                } label: {
                    Text("Turn Off Break Reminders")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                        .frame(minHeight: 32)
                }
                .buttonStyle(.plain)
            }
        }
        .padding(20)
        .frame(maxWidth: 340)
        .background(MarginNoteTheme.raised, in: RoundedRectangle(cornerRadius: 16))
        .shadow(color: .black.opacity(0.18), radius: 18, y: 6)
        .motionAnimation(MotionTokens.micro, value: manager.isOnBreak, reduceMotionFallback: MotionTokens.reduceMotionCrossfade)
        .accessibilityElement(children: .contain)
        .accessibilityAddTraits(.isModal)
        .accessibilityIdentifier("pomodoro.breakReminder")
    }
}
