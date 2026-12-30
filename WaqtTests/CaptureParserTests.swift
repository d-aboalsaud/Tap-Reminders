import XCTest
import SwiftData
@testable import Waqt

/// What the capture box understands: times, places, both, intervals,
/// recurrence and urgency — and what's left over as the reminder text.
final class CaptureParserTests: XCTestCase {
    private var container: ModelContainer!
    private var places: [SavedPlace] = []
    private let calendar = Calendar.current
    /// 10:00 today. NSDataDetector resolves bare times against the real clock,
    /// so "now" must be on today's date for time expectations to line up.
    private var now: Date!

    override func setUpWithError() throws {
        container = try ModelContainer(
            for: Reminder.self, SavedPlace.self,
            configurations: ModelConfiguration(isStoredInMemoryOnly: true)
        )
        let context = ModelContext(container)
        places = ["Work", "Home", "Gym"].map {
            let place = SavedPlace(name: $0, latitude: 21.54, longitude: 39.17)
            context.insert(place)
            return place
        }
        now = calendar.date(bySettingHour: 10, minute: 0, second: 0, of: .now)!
    }

    private func parse(_ text: String) -> ParsedCapture {
        CaptureParser.parse(text, savedPlaces: places, now: now)
    }

    private func assertTime(_ date: Date?, daysFromToday: Int, hour: Int, minute: Int = 0,
                            file: StaticString = #filePath, line: UInt = #line) {
        guard let date else { return XCTFail("no fire date", file: file, line: line) }
        let expectedDay = calendar.date(byAdding: .day, value: daysFromToday, to: calendar.startOfDay(for: now))!
        XCTAssertTrue(calendar.isDate(date, inSameDayAs: expectedDay), "wrong day: \(date)", file: file, line: line)
        XCTAssertEqual(calendar.component(.hour, from: date), hour, file: file, line: line)
        XCTAssertEqual(calendar.component(.minute, from: date), minute, file: file, line: line)
    }

    // MARK: - Time

    func testTimeLaterToday() {
        let parsed = parse("buy milk at 6pm")
        XCTAssertEqual(parsed.content, "buy milk")
        assertTime(parsed.fireDate, daysFromToday: 0, hour: 18)
        XCTAssertNil(parsed.savedPlace)
    }

    func testTimeAlreadyPassedTodayMovesToTomorrow() {
        let parsed = parse("call mom at 9am")
        XCTAssertEqual(parsed.content, "call mom")
        assertTime(parsed.fireDate, daysFromToday: 1, hour: 9)
    }

    func testTomorrowWithMinutesAndRemindMePrefix() {
        let parsed = parse("remind me to pay rent tomorrow at 9:30")
        XCTAssertEqual(parsed.content, "pay rent")
        assertTime(parsed.fireDate, daysFromToday: 1, hour: 9, minute: 30)
    }

    func testRelativeDurations() {
        XCTAssertEqual(parse("stretch in 20 minutes").fireDate, now.addingTimeInterval(20 * 60))
        XCTAssertEqual(parse("check oven after 2 hours").fireDate, now.addingTimeInterval(2 * 3600))
        XCTAssertEqual(parse("call back in half an hour").fireDate, now.addingTimeInterval(30 * 60))
        XCTAssertEqual(parse("stretch in 20 minutes").content, "stretch")
    }

    // MARK: - Place

    func testLeavePlace() {
        let parsed = parse("call dad when I leave Work")
        XCTAssertEqual(parsed.content, "call dad")
        XCTAssertEqual(parsed.savedPlace?.name, "Work")
        XCTAssertEqual(parsed.triggerType, .leave)
        XCTAssertNil(parsed.fireDate)
    }

    func testArrivePlace() {
        let parsed = parse("buy bread when I get to Home")
        XCTAssertEqual(parsed.content, "buy bread")
        XCTAssertEqual(parsed.savedPlace?.name, "Home")
        XCTAssertEqual(parsed.triggerType, .arrive)
    }

    func testLongerPlaceNameWins() {
        let office = SavedPlace(name: "Home Office", latitude: 21.5, longitude: 39.1)
        ModelContext(container).insert(office)
        let parsed = CaptureParser.parse("print report when I get to Home Office",
                                         savedPlaces: places + [office], now: now)
        XCTAssertEqual(parsed.savedPlace?.name, "Home Office")
        XCTAssertEqual(parsed.content, "print report")
        XCTAssertEqual(parse("nap when I get to Home").savedPlace?.name, "Home")
    }

    func testArabicLeavePhrase() {
        let parsed = parse("lama atla3 men Work call dad")
        XCTAssertEqual(parsed.savedPlace?.name, "Work")
        XCTAssertEqual(parsed.triggerType, .leave)
        XCTAssertEqual(parsed.content, "call dad")
    }

    func testPlaceNameMustBeWholeWord() {
        let parsed = parse("gymnastics practice at 7pm")
        XCTAssertNil(parsed.savedPlace, "'gym' must not match inside 'gymnastics'")
        assertTime(parsed.fireDate, daysFromToday: 0, hour: 19)
    }

    func testPlaceWithoutTriggerPhraseIsJustText() {
        let parsed = parse("gym session at 7pm")
        XCTAssertNil(parsed.savedPlace, "a bare place name is not a condition")
        XCTAssertEqual(parsed.content, "gym session")
    }

    func testTimeAndPlaceTogetherMakeARace() {
        let parsed = parse("call dad at 6pm when I leave Work")
        XCTAssertEqual(parsed.content, "call dad")
        assertTime(parsed.fireDate, daysFromToday: 0, hour: 18)
        XCTAssertEqual(parsed.savedPlace?.name, "Work")
        XCTAssertEqual(parsed.triggerType, .leave)
    }

    func testRelativeTimeAndPlaceMakeARace() {
        let parsed = parse("race check in 1 minute when I get to Work")
        XCTAssertEqual(parsed.content, "race check")
        XCTAssertEqual(parsed.fireDate, now.addingTimeInterval(60))
        XCTAssertEqual(parsed.savedPlace?.name, "Work")
        XCTAssertEqual(parsed.triggerType, .arrive)
    }

    func testDelayAfterPlace() {
        let arrive = parse("remind me to check in 5 minutes after I arrive at Work")
        XCTAssertEqual(arrive.content, "check in")
        XCTAssertEqual(arrive.locationDelayMinutes, 5)
        XCTAssertEqual(arrive.savedPlace?.name, "Work")
        XCTAssertEqual(arrive.triggerType, .arrive)
        XCTAssertNil(arrive.fireDate, "the delay is not a clock time")

        let leading = parse("remind me 10 min after I get to Work to stretch")
        XCTAssertEqual(leading.content, "stretch")
        XCTAssertEqual(leading.locationDelayMinutes, 10)

        let leave = parse("call dad half an hour after I leave Work")
        XCTAssertEqual(leave.content, "call dad")
        XCTAssertEqual(leave.locationDelayMinutes, 30)
        XCTAssertEqual(leave.triggerType, .leave)

        XCTAssertNil(parse("call dad when I leave Work").locationDelayMinutes)
    }

    // MARK: - Intervals and recurrence

    func testIntervals() {
        let water = parse("drink water every 2 hours")
        XCTAssertEqual(water.intervalMinutes, 120)
        XCTAssertEqual(water.content, "drink water")
        XCTAssertNil(water.fireDate)
        XCTAssertEqual(parse("take pills every 30 minutes").intervalMinutes, 30)
        XCTAssertEqual(parse("every hour stretch").intervalMinutes, 60)
        XCTAssertEqual(parse("every hour stretch").content, "stretch")
    }

    func testWeeklyOnAWeekday() {
        let parsed = parse("gym every monday at 7am")
        XCTAssertEqual(parsed.repeatRule, .weekly)
        XCTAssertEqual(parsed.content, "gym")
        let date = try! XCTUnwrap(parsed.fireDate)
        XCTAssertEqual(calendar.component(.weekday, from: date), 2)
        XCTAssertEqual(calendar.component(.hour, from: date), 7)
        XCTAssertGreaterThan(date, now)
        XCTAssertLessThanOrEqual(date.timeIntervalSince(now), 7 * 86400)
    }

    func testDailyAndMonthlyDefaultTo9AM() {
        let daily = parse("water plants daily")
        XCTAssertEqual(daily.repeatRule, .daily)
        XCTAssertEqual(daily.content, "water plants")
        assertTime(daily.fireDate, daysFromToday: 1, hour: 9)

        let monthly = parse("pay bills every month")
        XCTAssertEqual(monthly.repeatRule, .monthly)
        XCTAssertEqual(monthly.content, "pay bills")
        XCTAssertEqual(calendar.component(.hour, from: try! XCTUnwrap(monthly.fireDate)), 9)
    }

    private func assertMonthly(_ text: String, content: String, day: Int, hour: Int = 9,
                               file: StaticString = #filePath, line: UInt = #line) {
        let parsed = parse(text)
        XCTAssertEqual(parsed.repeatRule, .monthly, text, file: file, line: line)
        XCTAssertEqual(parsed.content, content, text, file: file, line: line)
        guard let date = parsed.fireDate else { return XCTFail("no fire date: \(text)", file: file, line: line) }
        XCTAssertEqual(calendar.component(.day, from: date), day, text, file: file, line: line)
        XCTAssertEqual(calendar.component(.hour, from: date), hour, text, file: file, line: line)
        XCTAssertGreaterThan(date, now, text, file: file, line: line)
    }

    func testMonthlyOnADay() {
        assertMonthly("pay rent on the 1st every month", content: "pay rent", day: 1)
        assertMonthly("pay rent every month on the 15th", content: "pay rent", day: 15)
        assertMonthly("pay rent on the 15th of every month at 8pm", content: "pay rent", day: 15, hour: 20)
        assertMonthly("pay rent every month on the 3rd at 7am", content: "pay rent", day: 3, hour: 7)
        assertMonthly("pay rent monthly on day 5", content: "pay rent", day: 5)
        assertMonthly("every month on the 1st pay rent", content: "pay rent", day: 1)
        assertMonthly("pay rent on the first of every month", content: "pay rent", day: 1)
        // Must land in a month that has a 31st, or the reminder would drift.
        assertMonthly("send report on the 31st every month", content: "send report", day: 31)
    }

    func testMonthlyIgnoresNumbersThatAreNotDays() {
        XCTAssertEqual(parse("clean on the 2nd floor every month").content, "clean on the 2nd floor")
    }

    // MARK: - Urgency and plain text

    func testDoubleBangIsUrgent() {
        let parsed = parse("!! submit form at 5pm")
        XCTAssertTrue(parsed.isUrgent)
        XCTAssertEqual(parsed.content, "submit form")
        assertTime(parsed.fireDate, daysFromToday: 0, hour: 17)
    }

    func testUrgentWordIsUrgentAndRemoved() {
        let parsed = parse("urgent call bank")
        XCTAssertTrue(parsed.isUrgent)
        XCTAssertEqual(parsed.content, "call bank")
        XCTAssertFalse(parsed.hasCondition)
    }

    func testHourWithoutAmOrPmIsTheNextOne() {
        // "now" is 10:00.
        let gym = parse("stretch at 7")
        assertTime(gym.fireDate, daysFromToday: 0, hour: 19)
        XCTAssertEqual(gym.content, "stretch")
        assertTime(parse("stretch at 11").fireDate, daysFromToday: 0, hour: 11)
        assertTime(parse("stretch tomorrow at 7").fireDate, daysFromToday: 1, hour: 7)
        assertTime(parse("stretch tomorrow at 3").fireDate, daysFromToday: 1, hour: 15)
        XCTAssertNil(parse("look at 3 houses").fireDate)
    }

    func testNumbersInWords() {
        // Voice capture writes "two", not "2".
        let test = parse("Test in two minutes")
        XCTAssertEqual(test.fireDate, now.addingTimeInterval(2 * 60))
        XCTAssertEqual(test.content, "Test")
        XCTAssertEqual(parse("test in forty-five minutes").fireDate, now.addingTimeInterval(45 * 60))
        XCTAssertEqual(parse("test in an hour and a half").fireDate, now.addingTimeInterval(90 * 60))
        XCTAssertEqual(parse("drink water every two hours").intervalMinutes, 120)
        assertTime(parse("stretch at seven").fireDate, daysFromToday: 0, hour: 19)
        XCTAssertNil(parse("look at two houses").fireDate)
    }

    func testUnsavedPlaceIsNoticed() {
        let parsed = CaptureParser.parse("call dad when I get home", savedPlaces: [], now: now)
        XCTAssertEqual(parsed.missingPlace?.name, "Home")
        XCTAssertEqual(parsed.missingPlace?.trigger, .arrive)
        XCTAssertNil(parse("call dad when I get home").missingPlace, "Home is saved")
        XCTAssertNil(CaptureParser.parse("buy milk", savedPlaces: [], now: now).missingPlace)
    }

    func testOrBetweenTimeAndPlaceIsRemoved() {
        XCTAssertEqual(parse("water plants in 20 minutes or when I get to Work").content, "water plants")
    }

    func testAlarmWords() {
        let gym = parse("set an alarm at 7am for gym")
        XCTAssertTrue(gym.wantsAlarm)
        XCTAssertEqual(gym.content, "alarm for gym")
        XCTAssertNotNil(gym.fireDate, "the time must not be read as a place")
        XCTAssertNil(gym.savedPlace)
        XCTAssertTrue(parse("wake me up at 6am").wantsAlarm)
        XCTAssertFalse(parse("fix the alarm at 5pm").wantsAlarm)
        for words in ["buy a clock with an alarm at 5pm", "turn off the 6am alarm", "cancel my 7am alarm",
                      "help dad with the alarm system tomorrow", "help mom with the alarm at 6pm",
                      "call dad at 7pm, don't make it an alarm"] {
            XCTAssertFalse(parse(words).wantsAlarm, words)
        }

        for words in ["call dad at 7pm with an alarm", "call dad with an alarm at 7pm",
                      "call dad at 7pm and make it an alarm", "make it an alarm call dad at 7pm",
                      "call dad at 7pm alarm", "call dad at 7 pm alarm.",
                      "remind me with an alarm to call dad at 7pm", "make it an alarm to call dad at 7pm"] {
            let parsed = parse(words)
            XCTAssertTrue(parsed.wantsAlarm, words)
            XCTAssertEqual(parsed.content, "call dad", words)
            XCTAssertNotNil(parsed.fireDate, words)
        }
    }

    func testPlainTextHasNoCondition() {
        let parsed = parse("buy milk")
        XCTAssertEqual(parsed.content, "buy milk")
        XCTAssertFalse(parsed.hasCondition)
        XCTAssertFalse(parsed.isUrgent)
    }
}
