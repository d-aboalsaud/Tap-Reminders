import Foundation
import SwiftData
import UserNotifications

/// Implements the time+location race and same-place notification stacking.
///
/// Race rules (both conditions set):
///  - whichever condition is met FIRST fires a soft/info ping
///  - whichever is met SECOND fires the full reminder content
///
/// iOS can't rewrite a *delivered* notification, but it CAN rewrite a *pending*
/// one — so the time leg is pre-scheduled with soft content (correct if time
/// wins), and if location wins first we rewrite the still-pending time leg to
/// full content.
@MainActor
enum RaceCoordinator {

    /// Registers all notifications/regions for a newly created or edited reminder.
    static func activate(_ reminder: Reminder, geofence: GeofenceManager) {
        NotificationScheduler.cancelAll(for: reminder)
        geofence.stopMonitoring(reminder)
        guard !reminder.isResolved else { return }

        if reminder.hasTimeCondition && !reminder.timeFired {
            NotificationScheduler.scheduleTimeLeg(for: reminder)
            AlarmScheduler.schedule(for: reminder)
        }
        if reminder.hasLocationCondition && !reminder.locationFired {
            geofence.startMonitoring(reminder)
        }
        // Already at the place and waiting out the delay: put back what cancelAll removed.
        if reminder.hasLocationCondition, reminder.locationFired,
           let due = reminder.locationDueAt, due > .now {
            NotificationScheduler.scheduleDelayedLocation(for: reminder, at: due)
            Task { await AlarmScheduler.schedulePlace(for: reminder, at: due) }
        }
    }

    static func deactivate(_ reminder: Reminder, geofence: GeofenceManager) {
        NotificationScheduler.cancelAll(for: reminder)
        geofence.stopMonitoring(reminder)
        // Freed interval slots go back to the other interval reminders.
        if reminder.isInterval, let context = reminder.modelContext {
            NotificationScheduler.rescheduleIntervals(in: context, excluding: reminder.id)
        }
    }

    /// Called from the CLLocationManager delegate when a monitored region fires.
    static func handleGeofenceEvent(
        regionID: String,
        event: LocationTriggerType,
        context: ModelContext,
        geofence: GeofenceManager
    ) async {
        let all = (try? context.fetch(FetchDescriptor<Reminder>())) ?? []
        guard let reminder = all.first(where: { $0.regionID == regionID }),
              reminder.triggerType == event,
              !reminder.locationFired,
              !reminder.isResolved
        else { return }

        if reminder.isRace {
            await resolveRaceLocationEvent(reminder, context: context)
        } else if let delay = reminder.activeLocationDelay {
            let due = Date.now.addingTimeInterval(Double(delay) * 60)
            reminder.locationDueAt = due
            NotificationScheduler.scheduleDelayedLocation(for: reminder, at: due)
            await AlarmScheduler.schedulePlace(for: reminder, at: due)
        } else {
            await deliverLocationOnly(fired: reminder, allReminders: all, geofence: geofence, context: context)
        }

        reminder.locationFired = true
        geofence.stopMonitoring(reminder)
        try? context.save()
        NotificationScheduler.updateBadgeNow(context: context)
    }

    // MARK: - Race resolution (location leg fired)

    private static func resolveRaceLocationEvent(_ reminder: Reminder, context: ModelContext) async {
        let timeStillPending = await NotificationScheduler.isTimeLegStillPending(for: reminder)
        if timeStillPending {
            // Location won the race → soft ping now, upgrade the pending time leg to full.
            let content = NotificationScheduler.softContent(for: reminder, leg: .location)
            await attachMapIfPossible(to: content, reminder: reminder)
            NotificationScheduler.deliverNow(id: reminder.locationNotificationID, content: content)
            NotificationScheduler.rewriteTimeLegAsFull(for: reminder)
            if let date = reminder.fireDate { await AlarmScheduler.scheduleSecond(for: reminder, at: date) }
        } else {
            // Time already fired (as the soft ping) → location is second → full content.
            let content = NotificationScheduler.fullContent(for: reminder)
            await attachMapIfPossible(to: content, reminder: reminder)
            content.badge = NSNumber(value: NotificationScheduler.unhandledCount(in: context) + 1)
            NotificationScheduler.deliverNow(id: reminder.locationNotificationID, content: content)
            NotificationScheduler.scheduleNags(for: reminder, startingAt: .now)
            await ringNow(reminder)
        }
    }

    private static func attachMapIfPossible(to content: UNMutableNotificationContent, reminder: Reminder) async {
        guard let coordinate = reminder.locationCoordinate else { return }
        await NotificationScheduler.attachMapSnapshot(
            to: content, coordinate: coordinate, radius: reminder.locationRadius
        )
    }

    // MARK: - Location-only delivery with stacking

    /// Multiple location-only reminders sharing the same place+trigger group into
    /// ONE combined notification instead of separate pings.
    private static func deliverLocationOnly(
        fired: Reminder,
        allReminders: [Reminder],
        geofence: GeofenceManager,
        context: ModelContext
    ) async {
        let siblings = allReminders.filter { other in
            other.id != fired.id
            && !other.isRace
            && other.activeLocationDelay == nil
            && !other.locationFired
            && !other.isResolved
            && other.triggerType == fired.triggerType
            && sameLocation(other, fired)
        }

        if siblings.isEmpty {
            let content = NotificationScheduler.fullContent(for: fired)
            await attachMapIfPossible(to: content, reminder: fired)
            content.badge = NSNumber(value: NotificationScheduler.unhandledCount(in: context) + 1)
            NotificationScheduler.deliverNow(id: fired.locationNotificationID, content: content)
            NotificationScheduler.scheduleNags(for: fired, startingAt: .now)
            await ringNow(fired)
        } else {
            let group = [fired] + siblings
            NotificationScheduler.deliverStacked(
                reminders: group,
                placeName: fired.locationName ?? "your place",
                trigger: fired.triggerType ?? .arrive
            )
            for sibling in siblings {
                sibling.locationFired = true
                geofence.stopMonitoring(sibling)
            }
            // Urgent members keep re-alerting until acknowledged, as they would alone.
            for member in group where member.isUrgent {
                NotificationScheduler.scheduleNags(for: member, startingAt: .now)
            }
            for member in group { await ringNow(member) }
        }
    }

    /// AlarmKit takes a time, not "now", so the alarm is set a few seconds ahead.
    private static func ringNow(_ reminder: Reminder) async {
        await AlarmScheduler.schedulePlace(for: reminder, at: .now.addingTimeInterval(5))
    }

    private static func sameLocation(_ a: Reminder, _ b: Reminder) -> Bool {
        if let pa = a.savedPlace, let pb = b.savedPlace { return pa.id == pb.id }
        guard let ca = a.locationCoordinate, let cb = b.locationCoordinate else { return false }
        return abs(ca.latitude - cb.latitude) < 0.0001 && abs(ca.longitude - cb.longitude) < 0.0001
    }

    // MARK: - Time-leg delivery bookkeeping

    /// Marks time legs as fired once their date passes (called on foreground).
    static func reconcileFiredTimeLegs(context: ModelContext) {
        let all = (try? context.fetch(FetchDescriptor<Reminder>())) ?? []
        var changed = false
        for reminder in all where reminder.hasTimeCondition && !reminder.timeFired && !reminder.recurs {
            if let date = reminder.fireDate, date <= .now {
                reminder.timeFired = true
                changed = true
            }
        }
        if changed { try? context.save() }
    }
}
