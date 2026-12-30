import XCTest
import SwiftData
@testable import Waqt

/// When reminders count as done, which days they land on, and how interval
/// reminders share iOS's 64-notification limit.
final class SchedulingTests: XCTestCase {
    private var container: ModelContainer!
    private var context: ModelContext!
    private let calendar = Calendar.current

    override func setUpWithError() throws {
        container = try ModelContainer(
            for: Reminder.self, SavedPlace.self,
            configurations: ModelConfiguration(isStoredInMemoryOnly: true)
        )
        context = ModelContext(container)
    }

    private func reminder(fireDate: Date? = nil, repeatRule: RepeatRule = .none,
                          interval: Int? = nil, place: SavedPlace? = nil) -> Reminder {
        let r = Reminder(content: "test", fireDate: fireDate, savedPlace: place,
                         triggerType: place == nil ? nil : .arrive)
        r.repeatRule = repeatRule
        r.intervalMinutes = interval
        context.insert(r)
        return r
    }

    private func day(_ year: Int, _ month: Int, _ day: Int, hour: Int = 9) -> Date {
        calendar.date(from: DateComponents(year: year, month: month, day: day, hour: hour))!
    }

    // MARK: - Monthly on late days

    func testMonthlyFireDayClampsToMonthEnd() {
        XCTAssertEqual(Reminder.monthlyFireDay(31, month: 4), 30)
        XCTAssertEqual(Reminder.monthlyFireDay(31, month: 2), 28)
        XCTAssertEqual(Reminder.monthlyFireDay(30, month: 2), 28)
        XCTAssertEqual(Reminder.monthlyFireDay(31, month: 12), 31)
        XCTAssertEqual(Reminder.monthlyFireDay(15, month: 2), 15)
    }

    func testMonthly31stShowsOnLastDayOfShortMonths() {
        let r = reminder(fireDate: day(2027, 1, 31), repeatRule: .monthly)
        XCTAssertTrue(r.occursOn(day(2027, 3, 31)))
        XCTAssertTrue(r.occursOn(day(2027, 4, 30)))
        XCTAssertFalse(r.occursOn(day(2027, 4, 29)))
        XCTAssertTrue(r.occursOn(day(2027, 2, 28)))
        XCTAssertFalse(r.occursOn(day(2026, 12, 31)), "nothing before the first occurrence")
    }

    func testWeeklyAndDailyOccurrence() {
        let monday = day(2027, 1, 4) // a Monday
        let weekly = reminder(fireDate: monday, repeatRule: .weekly)
        XCTAssertTrue(weekly.occursOn(day(2027, 1, 11)))
        XCTAssertFalse(weekly.occursOn(day(2027, 1, 12)))

        let daily = reminder(fireDate: monday, repeatRule: .daily)
        XCTAssertTrue(daily.occursOn(day(2027, 1, 5)))
        XCTAssertFalse(daily.occursOn(day(2027, 1, 3)))

        let once = reminder(fireDate: monday)
        XCTAssertTrue(once.occursOn(monday))
        XCTAssertFalse(once.occursOn(day(2027, 1, 11)))
    }

    // MARK: - When a reminder is done

    func testResolvedRules() {
        let empty = reminder()
        XCTAssertFalse(empty.isResolved, "no time or place yet stays in Upcoming")

        let timeOnly = reminder(fireDate: .now)
        XCTAssertFalse(timeOnly.isResolved)
        timeOnly.timeFired = true
        XCTAssertTrue(timeOnly.isResolved)

        let place = SavedPlace(name: "Work", latitude: 0, longitude: 0)
        context.insert(place)
        let race = reminder(fireDate: .now, place: place)
        XCTAssertTrue(race.isRace)
        race.timeFired = true
        XCTAssertFalse(race.isResolved, "race waits for the second condition")
        race.locationFired = true
        XCTAssertTrue(race.isResolved)

        let water = reminder(interval: 120)
        water.timeFired = true
        XCTAssertFalse(water.isResolved, "recurring reminders never finish on their own")
        water.isCompleted = true
        XCTAssertTrue(water.isResolved)
    }

    func testDelayedPlaceIsDoneOnlyAfterTheDelay() {
        let place = SavedPlace(name: "Work", latitude: 0, longitude: 0)
        context.insert(place)
        let r = reminder(place: place)
        r.locationDelayMinutes = 5
        XCTAssertEqual(r.activeLocationDelay, 5)
        r.locationFired = true
        r.locationDueAt = .now.addingTimeInterval(300)
        XCTAssertFalse(r.isResolved, "still waiting out the delay")
        r.locationDueAt = .now.addingTimeInterval(-1)
        XCTAssertTrue(r.isResolved)

        r.fireDate = .now
        XCTAssertNil(r.activeLocationDelay, "no delay when there is also a time")
    }

    func testWhichRemindersCanBeAlarms() {
        XCTAssertTrue(reminder(fireDate: .now).canUseAlarm)
        XCTAssertTrue(reminder(fireDate: .now, repeatRule: .weekly).canUseAlarm)
        XCTAssertFalse(reminder(fireDate: .now, repeatRule: .monthly).canUseAlarm)
        XCTAssertFalse(reminder(interval: 60).canUseAlarm)
        XCTAssertFalse(reminder().canUseAlarm)
        let place = SavedPlace(name: "Work", latitude: 0, longitude: 0)
        context.insert(place)
        XCTAssertTrue(reminder(place: place).canUseAlarm)
        XCTAssertTrue(reminder(fireDate: .now, place: place).canUseAlarm, "the second one rings")
    }

    // MARK: - Suggested places

    func testLongStaysAreSuggestedOnce() {
        var log = StayLog()
        let noon = day(2027, 1, 4, hour: 12)
        log.left(latitude: 21.5, longitude: 39.1, arrival: noon.addingTimeInterval(-3600), departure: noon)
        XCTAssertTrue(log.suggestions(now: noon, saved: []).isEmpty, "one hour is too short")

        log.left(latitude: 21.5, longitude: 39.1, arrival: noon.addingTimeInterval(-4 * 3600), departure: noon)
        log.left(latitude: 21.5003, longitude: 39.1, arrival: noon.addingTimeInterval(-3 * 3600), departure: noon)
        let found = log.suggestions(now: noon, saved: [])
        XCTAssertEqual(found.count, 1, "33 m apart is the same place")
        XCTAssertEqual(found.first?.stayText, "You stayed here for 4 hours")

        XCTAssertTrue(log.suggestions(now: noon, saved: [(21.5, 39.1, 150)]).isEmpty, "already saved")
        log.dismiss(found[0])
        XCTAssertTrue(log.suggestions(now: noon, saved: []).isEmpty, "dismissed")
    }

    func testCurrentStayIsSuggestedAfterThreeHours() {
        var log = StayLog()
        let start = day(2027, 1, 4, hour: 9)
        log.arrived(latitude: 21.5, longitude: 39.1, at: start)
        XCTAssertTrue(log.suggestions(now: start.addingTimeInterval(3600), saved: []).isEmpty)
        XCTAssertEqual(log.suggestions(now: start.addingTimeInterval(3 * 3600), saved: []).count, 1)
    }

    func testWhichIPhonesHaveAnActionButton() {
        XCTAssertTrue(ActionButtonGuide.hasActionButton(model: "iPhone16,1"), "15 Pro")
        XCTAssertTrue(ActionButtonGuide.hasActionButton(model: "iPhone17,3"), "16")
        XCTAssertFalse(ActionButtonGuide.hasActionButton(model: "iPhone15,4"), "15")
        XCTAssertFalse(ActionButtonGuide.hasActionButton(model: "arm64"))
    }

    // MARK: - Interval budget

    func testSlotShare() {
        XCTAssertEqual(NotificationScheduler.intervalSlotShare(activeCount: 1), 24)
        XCTAssertEqual(NotificationScheduler.intervalSlotShare(activeCount: 2), 20)
        XCTAssertEqual(NotificationScheduler.intervalSlotShare(activeCount: 3), 13)
        XCTAssertEqual(NotificationScheduler.intervalSlotShare(activeCount: 100), 1)
    }

    func testSingleIntervalSpacing() {
        let every30 = reminder(interval: 30)
        XCTAssertEqual(NotificationScheduler.effectiveIntervalMinutes(for: every30, slotShare: 24), 35)
        let every2h = reminder(interval: 120)
        XCTAssertEqual(NotificationScheduler.effectiveIntervalMinutes(for: every2h, slotShare: 24), 120)
    }

    /// For any mix of interval reminders: total slots stay within the budget
    /// (so iOS never silently drops any), and each still covers its whole day.
    func testBudgetHoldsAndDaysStayCovered() {
        for count in 1...12 {
            let share = NotificationScheduler.intervalSlotShare(activeCount: count)
            for interval in [30, 60, 120, 180, 240] {
                let r = reminder(interval: interval)
                let window = (r.activeEndHour - r.activeStartHour) * 60
                let spacing = try! XCTUnwrap(NotificationScheduler.effectiveIntervalMinutes(for: r, slotShare: share))
                let slots = min(share, window / spacing + 1)
                XCTAssertGreaterThanOrEqual(spacing, interval, "never fires more often than asked")
                XCTAssertLessThanOrEqual(slots * count, 40, "\(count) × every \(interval)m overflows")
                XCTAssertGreaterThan((slots - 1) * spacing, window - spacing,
                                     "\(count) × every \(interval)m stops early in the day")
            }
        }
    }

    func testIntervalChip() {
        let r = reminder(interval: 120)
        XCTAssertTrue(r.intervalChipText?.hasPrefix("Every 2h") == true)
        let half = reminder(interval: 30)
        XCTAssertTrue(half.intervalChipText?.hasPrefix("Every 30m") == true)
    }

    func testDoneReminderCanBeUsedAgain() {
        let place = SavedPlace(name: "Work", latitude: 0, longitude: 0)
        context.insert(place)
        let r = reminder(fireDate: .now.addingTimeInterval(-60), place: place)
        r.timeFired = true
        r.locationFired = true
        r.usesAlarm = true
        r.isCompleted = true
        r.reuse()
        XCTAssertFalse(r.isResolved)
        XCTAssertNil(r.fireDate, "a passed time has to be picked again")
        XCTAssertFalse(r.locationFired)
        XCTAssertEqual(r.savedPlace?.name, "Work")
        XCTAssertTrue(r.usesAlarm)

        let early = reminder(fireDate: .now.addingTimeInterval(3600))
        early.isCompleted = true
        early.reuse()
        XCTAssertNotNil(early.fireDate, "done early: its time is still to come")

        let daily = reminder(fireDate: .now.addingTimeInterval(-60), repeatRule: .daily)
        daily.isCompleted = true
        daily.reuse()
        XCTAssertNotNil(daily.fireDate)
        XCTAssertFalse(daily.isResolved)
    }

    func testPlaceEmojiGoesByTheNameUntilOneIsPicked() {
        let place = SavedPlace(name: "Home", latitude: 0, longitude: 0)
        XCTAssertEqual(place.icon, "🏠")
        place.name = "My Gym"
        XCTAssertEqual(place.icon, SavedPlace.dumbbell)
        place.name = "Carla"
        XCTAssertEqual(place.icon, "📍", "whole words only")
        XCTAssertEqual(SavedPlace.suggestedEmoji(for: "Digital Coffee Shop"), "☕")
        XCTAssertEqual(SavedPlace.suggestedEmoji(for: "المسجد"), "🕌")
        place.emoji = "🐴"
        XCTAssertEqual(place.icon, "🐴")
        XCTAssertEqual(Set(SavedPlace.emojiChoices).count, SavedPlace.emojiChoices.count)
    }
}
