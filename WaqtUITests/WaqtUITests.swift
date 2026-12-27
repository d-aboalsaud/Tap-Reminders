import XCTest
import CoreLocation

/// End-to-end flows: create a saved place, capture reminders by text
/// (time-only, both-conditions race, urgent), verify the post-save detail
/// sheet, the list, and the saved-place deletion warning.
final class WaqtUITests: XCTestCase {
    var app: XCUIApplication!
    let springboard = XCUIApplication(bundleIdentifier: "com.apple.springboard")

    /// Tests build on each other in order (test1's place is used by test5),
    /// so the app's data is wiped once, before the first test of the run.
    private static var didReset = false

    override func setUpWithError() throws {
        continueAfterFailure = false
        app = XCUIApplication()
        // UserDefaults honors command-line overrides: start in text mode so
        // capture tests don't depend on tapping the mode segment.
        app.launchArguments += ["-lastCaptureMode", "text"]
        if !Self.didReset {
            app.launchArguments += ["-uiTestReset"]
            Self.didReset = true
        }
        app.launch()
        dismissSystemAlerts()
    }

    /// Location/notification permission alerts appear on first launch.
    private func dismissSystemAlerts() {
        for _ in 0..<4 {
            let candidates = [
                "Change to Always Allow",
                "Allow While Using App",
                "Keep Only While Using",
                "Allow Full Access",
                "Allow",
                "OK",
            ]
            var tapped = false
            for label in candidates {
                let button = springboard.buttons[label]
                if button.waitForExistence(timeout: 2) {
                    button.tap()
                    tapped = true
                    break
                }
            }
            if !tapped { break }
        }
        app.activate()
    }

    private func goToTab(_ name: String) {
        // The floating tab bar is covered while the keyboard is up — dismiss
        // first, and retry: the keyboard animation can race the tab tap.
        for _ in 0..<3 {
            let hideKeyboard = app.buttons["Hide keyboard"]
            if hideKeyboard.exists && hideKeyboard.isHittable {
                hideKeyboard.tap()
                usleep(400_000)
            }
            let tab = app.tabBars.buttons[name]
            if tab.waitForExistence(timeout: 3) { tab.tap() }
            usleep(400_000)
            if tab.isSelected { return }
        }
    }

    private func typeCapture(_ text: String) {
        goToTab("Capture")
        let textSegment = app.buttons["Text"]
        if textSegment.waitForExistence(timeout: 2) { textSegment.tap() }
        let field = app.textFields["captureField"]
        if !field.waitForExistence(timeout: 3) {
            // Multiline TextField can surface as textView
            let tv = app.textViews["captureField"]
            XCTAssertTrue(tv.waitForExistence(timeout: 3), "capture field not found")
            tv.tap()
            tv.typeText(text)
        } else {
            field.tap()
            field.typeText(text)
        }
        app.buttons["captureSubmit"].tap()
    }

    private func dismissDetailSheet() {
        let done = app.buttons["Done"]
        if done.waitForExistence(timeout: 3) { done.tap() }
    }

    // MARK: - Tests (ordered by name: test1, test2, …)

    func test1_createSavedPlace() throws {
        goToTab("Places")
        app.buttons["addPlaceButton"].tap()

        pinMapCenter(named: "Work")

        let save = app.buttons["Save"]
        XCTAssertTrue(save.waitForExistence(timeout: 2))
        XCTAssertTrue(save.isEnabled, "Save should enable after name + pin")
        save.tap()

        XCTAssertTrue(app.staticTexts["Work"].waitForExistence(timeout: 3), "place not in list")
    }

    func test2_timeOnlyCaptureShowsDetailSheet() throws {
        typeCapture("buy milk at 9pm")

        // Post-save detail sheet must open automatically.
        XCTAssertTrue(app.navigationBars["Edit"].waitForExistence(timeout: 4), "detail sheet did not open after capture")
        XCTAssertTrue(app.textViews.containing(NSPredicate(format: "value CONTAINS[c] 'buy milk'")).firstMatch.exists
                      || app.textFields.containing(NSPredicate(format: "value CONTAINS[c] 'buy milk'")).firstMatch.exists,
                      "content not shown on detail page")
        // Time row present, location empty with add affordance.
        XCTAssertTrue(app.staticTexts["Add location"].exists, "should offer adding second condition")
        dismissDetailSheet()

        goToTab("Reminders")
        XCTAssertTrue(app.staticTexts["buy milk"].waitForExistence(timeout: 3), "reminder missing from list")
    }

    func test2b_intervalReminderCapture() throws {
        typeCapture("drink water every 2 hours")

        XCTAssertTrue(app.navigationBars["Edit"].waitForExistence(timeout: 4), "detail sheet did not open")
        // Interval reminders show the "Repeats through the day" section.
        XCTAssertTrue(
            app.staticTexts.containing(NSPredicate(format: "label CONTAINS[c] 'Repeats through the day'")).firstMatch
                .waitForExistence(timeout: 2),
            "interval section missing on detail page"
        )
        let shot = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
        shot.name = "interval-detail"
        shot.lifetime = .keepAlways
        add(shot)
        dismissDetailSheet()

        goToTab("Reminders")
        XCTAssertTrue(app.staticTexts["drink water"].waitForExistence(timeout: 3), "interval reminder missing from list")
        let intervalChip = app.staticTexts.containing(NSPredicate(format: "label CONTAINS[c] 'Every 2h'")).firstMatch
        XCTAssertTrue(intervalChip.waitForExistence(timeout: 2), "interval chip missing in list")
    }

    func test3_bothConditionsCreateRaceReminder() throws {
        typeCapture("call dad at 6pm when I leave Work")

        XCTAssertTrue(app.navigationBars["Edit"].waitForExistence(timeout: 4))
        // Race banner on the edit page proves both conditions landed.
        let racePredicate = NSPredicate(format: "label CONTAINS[c] 'Both conditions are set'")
        let banner = app.staticTexts.containing(racePredicate).firstMatch
        // It sits below the Alarm section, off screen until scrolled to.
        for _ in 0..<3 where !banner.waitForExistence(timeout: 1) { app.swipeUp() }
        XCTAssertTrue(banner.waitForExistence(timeout: 2),
                      "race banner missing — one condition was dropped")
        dismissDetailSheet()

        goToTab("Reminders")
        XCTAssertTrue(app.staticTexts["call dad"].waitForExistence(timeout: 3))
        let raceRow = NSPredicate(format: "label CONTAINS[c] 'pings you'")
        XCTAssertTrue(app.staticTexts.containing(raceRow).firstMatch.exists, "race caption missing in list")
    }

    func test4_urgentDoubleBang() throws {
        typeCapture("pay rent tomorrow at noon!!")

        XCTAssertTrue(app.navigationBars["Edit"].waitForExistence(timeout: 4))
        let urgentToggle = app.switches["Urgent"].firstMatch
        XCTAssertTrue(urgentToggle.waitForExistence(timeout: 2))
        XCTAssertEqual(urgentToggle.value as? String, "1", "!! did not set urgent")
        dismissDetailSheet()
    }

    func test7_notificationTapOpensReminder() throws {
        typeCapture("notif tap check in 1 minute")
        XCTAssertTrue(app.navigationBars["Edit"].waitForExistence(timeout: 4))
        dismissDetailSheet()
        app.terminate()

        let banner = springboard.descendants(matching: .any)
            .matching(NSPredicate(format: "label CONTAINS[c] 'notif tap check'"))
            .firstMatch
        XCTAssertTrue(banner.waitForExistence(timeout: 90), "notification never appeared")
        banner.tap()

        XCTAssertTrue(app.wait(for: .runningForeground, timeout: 10), "app did not open from tap")
        XCTAssertTrue(
            app.navigationBars["Edit"].waitForExistence(timeout: 8),
            "tap opened the app but not the reminder's page"
        )
    }

    func test8_voiceOrbDiagnostic() throws {
        func snap(_ name: String) {
            let shot = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
            shot.name = name
            shot.lifetime = .keepAlways
            add(shot)
        }

        goToTab("Capture")
        app.buttons["Voice"].tap()
        sleep(1)
        snap("v1-voice-mode")

        let orb = app.buttons["Start recording"]
        XCTAssertTrue(orb.waitForExistence(timeout: 3), "voice orb button not found/tappable")
        orb.tap()
        sleep(2)

        // Speech + mic permission alerts on first use.
        for _ in 0..<3 {
            var tapped = false
            for label in ["OK", "Allow", "Allow While Using App"] {
                let b = springboard.buttons[label]
                if b.waitForExistence(timeout: 2) { b.tap(); tapped = true; break }
            }
            if !tapped { break }
        }
        app.activate()
        sleep(2)
        snap("v2-after-tap")

        let recording = app.buttons["Stop recording"].exists
        let errorShown = app.staticTexts.containing(
            NSPredicate(format: "label CONTAINS[c] 'permission' OR label CONTAINS[c] 'not available' OR label CONTAINS[c] 'Could not'")
        ).firstMatch
        print("VOICE-DIAG recording=\(recording) errorVisible=\(errorShown.exists) errorLabel=\(errorShown.exists ? errorShown.label : "none")")
        snap("v3-final")
    }

    func test9_screenshotTour() throws {
        func snap(_ name: String) {
            let shot = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
            shot.name = name
            shot.lifetime = .keepAlways
            add(shot)
        }

        // Capture screen with live parse chips visible.
        goToTab("Capture")
        let field = app.textFields["captureField"].exists
            ? app.textFields["captureField"] : app.textViews["captureField"]
        field.tap()
        field.typeText("call dad at 6pm when I leave Work")
        sleep(1)
        snap("1-capture-chips")

        app.buttons["captureSubmit"].tap()
        if app.navigationBars["Edit"].waitForExistence(timeout: 4) {
            snap("2-detail-map")
            dismissDetailSheet()
        }

        goToTab("Reminders")
        sleep(1)
        snap("3-list")

        goToTab("Calendar")
        sleep(1)
        snap("3b-calendar")

        goToTab("Places")
        sleep(1)
        snap("4-places")

        goToTab("Calendar")
        dismissSystemAlerts()
        sleep(1)
        snap("5-calendar")
    }

    func test5_deletePlaceWarnsAboutAffectedReminders() throws {
        goToTab("Places")
        let workCell = app.cells.containing(.staticText, identifier: "Work").firstMatch
        XCTAssertTrue(workCell.waitForExistence(timeout: 3))
        workCell.swipeLeft()
        let delete = app.buttons["Delete"]
        XCTAssertTrue(delete.waitForExistence(timeout: 3), "swipe delete button not shown")
        delete.tap()

        // Warning must mention affected reminder count before confirming.
        let warning = app.staticTexts.containing(
            NSPredicate(format: "label CONTAINS[c] 'affects'")
        ).firstMatch
        XCTAssertTrue(warning.waitForExistence(timeout: 3), "no deletion warning with affected count")
        // iOS 26 confirmation dialogs expose no Cancel button to the a11y tree;
        // dismissing is done by tapping outside the sheet.
        app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.85)).tap()
        XCTAssertTrue(app.staticTexts["Work"].waitForExistence(timeout: 3), "dismissing should keep the place")
    }

    // MARK: - Real notifications and geofences (simulated GPS)
    //
    // These need "Always" location access, which the permission alerts can't
    // grant: run `xcrun simctl privacy <sim> grant location-always com.tap.reminders`
    // before the suite. Each place gets its own name so reruns don't collide.

    /// A spot in Jeddah, and one ~5.5 km north of it — well outside any geofence.
    private let atPlace = CLLocation(latitude: 21.5433, longitude: 39.1728)
    private let farAway = CLLocation(latitude: 21.5933, longitude: 39.1728)

    private func moveDevice(to location: CLLocation) {
        XCUIDevice.shared.location = XCUILocation(location: location)
        sleep(3)
    }

    /// Taps the middle of the place map, then names the pin in the card that appears.
    private func pinMapCenter(named name: String) {
        let map = app.maps.firstMatch
        XCTAssertTrue(map.waitForExistence(timeout: 5), "map not shown")
        let nameField = app.textFields["Home, Work, Gym…"]
        // A tap can land while the camera is still settling; retry until a pin is set.
        for _ in 0..<4 where !nameField.exists {
            sleep(2)
            map.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).tap()
            _ = nameField.waitForExistence(timeout: 2)
        }
        XCTAssertTrue(nameField.exists, "map tap never dropped a pin")
        sleep(2) // the map may fill in the name of a shop at that spot
        // The right end, so the cursor lands after the whole name.
        nameField.coordinate(withNormalizedOffset: CGVector(dx: 0.98, dy: 0.5)).tap()
        if let old = nameField.value as? String, old != nameField.placeholderValue {
            nameField.typeText(String(repeating: XCUIKeyboardKey.delete.rawValue, count: old.count))
        }
        nameField.typeText(name + "\n") // return closes the keyboard
    }

    /// Saves a place at the device's current location: the place map opens
    /// centered on the user, so tapping its center drops the pin right there.
    /// Places persist between runs, so each gets a unique suffix ("Lab Kmvt")
    /// to keep a leftover place with the same name from matching instead.
    @discardableResult
    private func createPlace(named base: String, unique: Bool = true) -> String {
        let tag = String((0..<4).map { _ in "bcdfghjkmnpqrstvwxz".randomElement()! })
        let name = unique ? "\(base) \(tag.capitalized)" : base
        goToTab("Places")
        app.buttons["addPlaceButton"].tap()
        pinMapCenter(named: name)
        let save = app.buttons["Save"]
        XCTAssertTrue(save.isEnabled, "map tap never dropped a pin")
        save.tap()
        XCTAssertTrue(app.staticTexts[name].waitForExistence(timeout: 3), "place not saved")
        return name
    }

    /// Passive notifications skip the banner and go straight to Notification Center.
    private func notificationCenterShows(_ text: String, timeout: TimeInterval) -> Bool {
        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline {
            let top = springboard.coordinate(withNormalizedOffset: CGVector(dx: 0.3, dy: 0.005))
            top.press(forDuration: 0.1, thenDragTo: springboard.coordinate(withNormalizedOffset: CGVector(dx: 0.3, dy: 0.7)))
            let found = notification(containing: text).waitForExistence(timeout: 3)
            XCUIDevice.shared.press(.home)
            if found { return true }
            sleep(10)
        }
        return false
    }

    private func notification(containing text: String) -> XCUIElement {
        springboard.descendants(matching: .any)
            .matching(NSPredicate(format: "label CONTAINS[c] %@", text))
            .firstMatch
    }

    private func capture(_ text: String) {
        typeCapture(text)
        XCTAssertTrue(app.navigationBars["Edit"].waitForExistence(timeout: 4), "detail sheet did not open")
        dismissDetailSheet()
        sleep(3) // region registration happens on save
    }

    func test6a_doneOnNotificationCompletesReminder() throws {
        capture("done action check in 1 minute")
        XCUIDevice.shared.press(.home)

        let banner = notification(containing: "done action check")
        XCTAssertTrue(banner.waitForExistence(timeout: 90), "time notification never appeared")
        banner.press(forDuration: 1.2)
        let done = springboard.buttons["Done ✓"]
        XCTAssertTrue(done.waitForExistence(timeout: 5), "Done action missing on the notification")
        done.tap()
        sleep(3)

        app.activate()
        goToTab("Reminders")
        let row = app.staticTexts["done action check"].firstMatch
        XCTAssertTrue(row.waitForExistence(timeout: 5))
        // Rows in the Done section aren't links; Upcoming rows open the editor.
        row.tap()
        XCTAssertFalse(app.navigationBars["Edit"].waitForExistence(timeout: 2),
                       "reminder still in Upcoming after tapping Done on its notification")
    }

    func test6b_arrivingAtPlaceFires() throws {
        moveDevice(to: atPlace)
        let place = createPlace(named: "Lab")
        moveDevice(to: farAway)
        capture("geo arrive check when I get to \(place)")
        XCUIDevice.shared.press(.home)
        moveDevice(to: atPlace)
        XCTAssertTrue(notification(containing: "geo arrive check").waitForExistence(timeout: 120),
                      "arrive notification never appeared")
    }

    func test6c_leavingPlaceFires() throws {
        moveDevice(to: atPlace)
        let place = createPlace(named: "Gate")
        capture("geo leave check when I leave \(place)")
        XCUIDevice.shared.press(.home)
        moveDevice(to: farAway)
        XCTAssertTrue(notification(containing: "geo leave check").waitForExistence(timeout: 120),
                      "leave notification never appeared")
    }

    func test6d_samePlaceRemindersStackIntoOne() throws {
        moveDevice(to: atPlace)
        let place = createPlace(named: "Park")
        moveDevice(to: farAway)
        capture("stack one when I get to \(place)")
        capture("stack two when I get to \(place)")
        XCUIDevice.shared.press(.home)
        moveDevice(to: atPlace)
        let banner = notification(containing: "stack one")
        XCTAssertTrue(banner.waitForExistence(timeout: 120), "stacked notification never appeared")
        XCTAssertTrue(banner.label.localizedCaseInsensitiveContains("stack two"),
                      "both reminders should be in ONE notification, got: \(banner.label)")
    }

    func test6e_raceTimeFirstThenPlace() throws {
        moveDevice(to: atPlace)
        let place = createPlace(named: "Dock")
        moveDevice(to: farAway)
        capture("race check in 1 minute when I get to \(place)")
        XCUIDevice.shared.press(.home)

        // Time comes first → a soft ping that names what it's waiting for.
        // It's passive (no banner), so look in Notification Center.
        XCTAssertTrue(notificationCenterShows("Waiting on the place for: race check", timeout: 100),
                      "soft time ping never appeared")

        // Then the place → the full reminder.
        moveDevice(to: atPlace)
        XCTAssertTrue(notification(containing: "At \(place)").waitForExistence(timeout: 60)
                      || notificationCenterShows("At \(place)", timeout: 60),
                      "full reminder never appeared when arriving second")
    }

    func test6f_intervalThatCantFitShowsSpacingNote() throws {
        capture("stretch check every 30 minutes")
        goToTab("Reminders")
        app.staticTexts["stretch check"].firstMatch.tap()
        let note = app.staticTexts.containing(
            NSPredicate(format: "label CONTAINS[c] 'spaces this one to every'")
        ).firstMatch
        XCTAssertTrue(note.waitForExistence(timeout: 4), "spacing note missing for a 30-minute interval")
    }

    /// App Store screenshots: run alone on a fresh app (STORE_SHOTS=1) so the
    /// list holds only these realistic reminders.
    func testStoreScreenshots() throws {
        try XCTSkipUnless(ProcessInfo.processInfo.environment["STORE_SHOTS"] == "1")
        func snap(_ name: String) {
            let shot = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
            shot.name = name
            shot.lifetime = .keepAlways
            add(shot)
        }
        for (name, location) in [("Gym", CLLocation(latitude: 21.5550, longitude: 39.1500)),
                                 ("Home", CLLocation(latitude: 21.5600, longitude: 39.1800)),
                                 ("Work", atPlace)] {
            moveDevice(to: location)
            dismissSystemAlerts()
            createPlace(named: name, unique: false)
        }
        for text in ["drink water every 2 hours",
                     "pay rent every month",
                     "buy bread when I get to Home",
                     "!! submit the report at 4pm",
                     "pick up the laundry tomorrow at 10am",
                     "bring the gym bag when I leave Home"] {
            capture(text)
        }

        goToTab("Capture")
        let field = app.textFields["captureField"].exists
            ? app.textFields["captureField"] : app.textViews["captureField"]
        field.tap()
        field.typeText("call dad at 6pm when I leave Work")
        sleep(1)
        snap("1-capture")
        app.buttons["captureSubmit"].tap()
        if app.navigationBars["Edit"].waitForExistence(timeout: 4) {
            sleep(6) // map tiles
            snap("2-detail")
            dismissDetailSheet()
        }
        goToTab("Reminders"); sleep(1); snap("3-list")
        goToTab("Calendar"); dismissSystemAlerts(); sleep(1); snap("4-calendar")
        goToTab("Places"); sleep(6); snap("5-places")
    }
}
