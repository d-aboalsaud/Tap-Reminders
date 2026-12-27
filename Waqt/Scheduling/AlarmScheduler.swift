import Foundation
import SwiftUI
#if canImport(AlarmKit)
import AlarmKit
import AppIntents
#endif

/// Real alarms (full screen, ring until stopped, even on silent) through
/// AlarmKit on iOS 26 and later. The normal notification is always scheduled
/// first and removed only once iOS accepts the alarm, so a refused alarm still
/// reminds the user.
enum AlarmScheduler {

    static var isSupported: Bool {
        #if canImport(AlarmKit)
        if #available(iOS 26.0, *) { return true }
        #endif
        return false
    }

    static var isAllowed: Bool {
        #if canImport(AlarmKit)
        if #available(iOS 26.0, *) { return AlarmManager.shared.authorizationState == .authorized }
        #endif
        return false
    }

    /// Asks for permission if needed. False when the user said no.
    static func requestAccess() async -> Bool {
        #if canImport(AlarmKit)
        if #available(iOS 26.0, *) {
            let state = try? await AlarmManager.shared.requestAuthorization()
            return state == .authorized
        }
        #endif
        return false
    }

    /// Swaps the reminder's pending notification for an alarm.
    static func schedule(for reminder: Reminder) {
        guard isSupported, reminder.usesAlarm, reminder.canUseAlarm,
              let date = reminder.fireDate,
              reminder.isRepeating || date > .now
        else { return }
        // Copied out now: the reminder may change or be deleted before this runs.
        let plan = Plan(title: reminder.content, date: date, rule: reminder.repeatRule)
        let id = reminder.id
        let notificationID = reminder.timeNotificationID
        enqueue(id) {
            guard await start(plan, id: id) else { return }
            NotificationScheduler.replaceWithAlarm(reminderID: id, notificationID: notificationID)
        }
    }

    static func cancel(reminderID: UUID) {
        guard isSupported else { return }
        enqueue(reminderID) { remove(reminderID) }
    }

    // MARK: - One change at a time per reminder

    private struct Plan {
        let title: String
        let date: Date
        let rule: RepeatRule
    }

    private static let lock = NSLock()
    private static var lastTask: [UUID: Task<Void, Never>] = [:]

    /// Editing cancels and re-schedules in quick succession; running the changes
    /// in order means the last one wins.
    private static func enqueue(_ id: UUID, _ work: @escaping () async -> Void) {
        lock.lock()
        defer { lock.unlock() }
        let previous = lastTask[id]
        lastTask[id] = Task {
            await previous?.value
            await work()
        }
    }

    // MARK: - AlarmKit

    private static func remove(_ id: UUID) {
        #if canImport(AlarmKit)
        if #available(iOS 26.0, *) {
            // Throws when there is no such alarm, which is fine.
            try? AlarmManager.shared.cancel(id: id)
        }
        #endif
    }

    private static func start(_ plan: Plan, id: UUID) async -> Bool {
        #if canImport(AlarmKit)
        if #available(iOS 26.0, *) {
            guard AlarmManager.shared.authorizationState == .authorized else { return false }
            let alert = AlarmPresentation.Alert(
                title: LocalizedStringResource(stringLiteral: plan.title),
                stopButton: AlarmButton(text: "Stop", textColor: .white, systemImageName: "stop.fill")
            )
            let attributes = AlarmAttributes<ReminderAlarmMetadata>(
                presentation: AlarmPresentation(alert: alert),
                metadata: ReminderAlarmMetadata(),
                tintColor: Color.tapBlue
            )
            let configuration = AlarmManager.AlarmConfiguration<ReminderAlarmMetadata>(
                countdownDuration: nil,
                schedule: alarmSchedule(for: plan),
                attributes: attributes,
                stopIntent: nil,
                secondaryIntent: nil
            )
            do {
                _ = try await AlarmManager.shared.schedule(id: id, configuration: configuration)
                return true
            } catch {
                return false
            }
        }
        #endif
        return false
    }

    #if canImport(AlarmKit)
    @available(iOS 26.0, *)
    private static func alarmSchedule(for plan: Plan) -> Alarm.Schedule {
        let calendar = Calendar.current
        let everyDay: [Locale.Weekday] = [
            .sunday, .monday, .tuesday, .wednesday, .thursday, .friday, .saturday,
        ]
        let days: [Locale.Weekday]
        switch plan.rule {
        case .daily:
            days = everyDay
        case .weekly:
            days = [everyDay[calendar.component(.weekday, from: plan.date) - 1]]
        case .none, .monthly: // AlarmKit has no monthly repeat; canUseAlarm excludes it
            return .fixed(plan.date)
        }
        let time = Alarm.Schedule.Relative.Time(
            hour: calendar.component(.hour, from: plan.date),
            minute: calendar.component(.minute, from: plan.date)
        )
        return .relative(.init(time: time, repeats: .weekly(days)))
    }
    #endif
}

#if canImport(AlarmKit)
/// AlarmKit wants a metadata type even when there is nothing extra to carry.
@available(iOS 26.0, *)
struct ReminderAlarmMetadata: AlarmMetadata {}
#endif
