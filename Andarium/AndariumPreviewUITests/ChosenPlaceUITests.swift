// SPDX-License-Identifier: GPL-2.0-or-later
import UIKit
import XCTest

/// Location's three choices and the page that chooses a place, in the
/// Simulator preview: from Home, where it is a sheet, and from the session's
/// Settings, which pushes it. The map needs no network: a tap on it is a
/// coordinate whether or not its tiles have come.
final class ChosenPlaceUITests: XCTestCase {
    override func setUp() {
        continueAfterFailure = false
    }

    @MainActor
    private func launch(_ screen: String) -> XCUIApplication {
        let app = XCUIApplication()
        app.launchArguments = previewTestLanguage + ["-screen", screen]
        app.launch()
        XCTAssertTrue(app.wait(for: .runningForeground, timeout: 20), "\(screen) did not open")
        return app
    }

    private func element(_ app: XCUIApplication, _ identifier: String) -> XCUIElement {
        app.descendants(matching: .any)[identifier].firstMatch
    }

    @MainActor
    private func value(_ row: XCUIElement, becomes text: String, file: StaticString = #filePath, line: UInt = #line) {
        let said = expectation(for: NSPredicate(format: "value == %@", text), evaluatedWith: row)
        XCTAssertEqual(
            XCTWaiter.wait(for: [said], timeout: 10), .completed, "the row says \(String(describing: row.value))",
            file: file,
            line: line)
    }

    /// Types into a field, which keeps the keyboard until the next one is tapped.
    @MainActor
    private func enter(_ text: String, into identifier: String, _ app: XCUIApplication) {
        let field = app.textFields[identifier]
        XCTAssertTrue(field.waitForExistence(timeout: 10), "no field \(identifier)")
        field.tap()
        field.typeText(text)
    }

    /// Taps the map of a page opened on the preview's place until the pin
    /// moves: a map that has just come may not take the first tap.
    @MainActor
    private func dropPin(at point: CGVector, _ app: XCUIApplication, file: StaticString = #filePath, line: UInt = #line)
    {
        let map = element(app, "place-map")
        XCTAssertTrue(map.waitForExistence(timeout: 20), "the page did not open", file: file, line: line)
        let latitude = app.textFields["place-latitude"]
        XCTAssertEqual(latitude.value as? String, "48.85837", file: file, line: line)
        for _ in 0..<4 {
            map.coordinate(withNormalizedOffset: point).tap()
            let moved = expectation(for: NSPredicate(format: "value != %@", "48.85837"), evaluatedWith: latitude)
            if XCTWaiter.wait(for: [moved], timeout: 4) == .completed { return }
        }
        XCTFail("the pin did not move", file: file, line: line)
    }

    @MainActor
    func testTheFirstPlaceIsChosenOnThePageAndOffAfterItKeepsIt() {
        let app = launch("home-capabilities")
        let row = element(app, "home-location")
        XCTAssertTrue(row.waitForExistence(timeout: 20))
        XCTAssertEqual(row.label, "Location")
        value(row, becomes: "Off")
        row.tap()
        XCTAssertTrue(app.buttons["Off"].waitForExistence(timeout: 5))
        XCTAssertTrue(app.buttons["This device"].exists)
        XCTAssertFalse(app.buttons["Change Place\u{2026}"].exists, "there is no place yet")
        app.buttons["Chosen place"].tap()

        let save = app.buttons["place-save"]
        XCTAssertTrue(save.waitForExistence(timeout: 10), "the page did not open")
        XCTAssertFalse(save.isEnabled)
        XCTAssertFalse(app.buttons["place-forget"].exists)
        // VoiceOver reads each field by its name.
        XCTAssertEqual(app.textFields["place-latitude"].label, "Latitude")
        XCTAssertEqual(app.textFields["place-longitude"].label, "Longitude")
        enter("95", into: "place-latitude", app)
        XCTAssertFalse(element(app, "place-latitude-problem").exists, "the person is still in the field")
        enter("2.29448", into: "place-longitude", app)
        let problem = element(app, "place-latitude-problem")
        XCTAssertTrue(problem.waitForExistence(timeout: 5))
        XCTAssertEqual(problem.label, "Enter a number from -90 to 90.")
        XCTAssertFalse(element(app, "place-longitude-problem").exists)
        // The end of the field: the cursor goes behind what is there.
        app.textFields["place-latitude"].coordinate(withNormalizedOffset: CGVector(dx: 0.99, dy: 0.5)).tap()
        app.textFields["place-latitude"].typeText(
            String(repeating: XCUIKeyboardKey.delete.rawValue, count: 2) + "48.8583704347")
        XCTAssertTrue(save.isEnabled)
        save.tap()
        value(row, becomes: "Chosen place \u{00B7} 48.85837, 2.29448")

        row.tap()
        app.buttons["Off"].tap()
        value(row, becomes: "Off")
        row.tap()
        app.buttons["Change Place\u{2026}"].tap()
        XCTAssertTrue(save.waitForExistence(timeout: 10))
        XCTAssertEqual(
            app.textFields["place-latitude"].value as? String, "48.8583704347",
            "the page lost digits of what was entered")
    }

    @MainActor
    func testATapOnTheMapDropsThePinAndCancelKeepsTheOldPlace() {
        let app = launch("place")
        dropPin(at: CGVector(dx: 0.3, dy: 0.25), app)
        let now = Double(app.textFields["place-latitude"].value as? String ?? "") ?? 0
        XCTAssertEqual(now, 48.86, accuracy: 0.05, "the pin is where the map was tapped")
        app.buttons["Cancel"].tap()
        value(element(app, "home-location"), becomes: "Chosen place \u{00B7} 48.85837, 2.29448")
    }

    @MainActor
    func testPasteFillsBothFieldsAndSaysWhenItCannot() {
        UIPasteboard.general.string = "somewhere nice"
        let app = launch("place-new")
        let paste = element(app, "place-paste")
        XCTAssertTrue(paste.waitForExistence(timeout: 20))
        XCTAssertEqual(paste.label, "Paste", "VoiceOver says what the button does")
        paste.tap()
        let problem = element(app, "place-paste-problem")
        XCTAssertTrue(problem.waitForExistence(timeout: 5), "nothing says the text could not be read")
        XCTAssertFalse(app.buttons["place-save"].isEnabled)
        UIPasteboard.general.string = "37.33490\u{00B0} N, 122.00900\u{00B0} W"
        paste.tap()
        XCTAssertTrue(problem.waitForNonExistence(timeout: 5))
        XCTAssertEqual(app.textFields["place-latitude"].value as? String, "37.3349")
        XCTAssertEqual(app.textFields["place-longitude"].value as? String, "-122.009")
        XCTAssertTrue(app.buttons["place-save"].isEnabled)
    }

    @MainActor
    func testForgettingThePlaceTurnsLocationOff() {
        let app = launch("home-location-place")
        let row = element(app, "home-location")
        XCTAssertTrue(row.waitForExistence(timeout: 20))
        row.tap()
        app.buttons["Change Place\u{2026}"].tap()
        XCTAssertTrue(app.buttons["place-save"].waitForExistence(timeout: 20))
        let forget = app.buttons["place-forget"]
        for _ in 0..<4 where !forget.isHittable { app.collectionViews.firstMatch.swipeUp() }
        forget.tap()
        XCTAssertTrue(app.buttons["place-save"].waitForNonExistence(timeout: 10), "the page stays")
        value(row, becomes: "Off")
        row.tap()
        XCTAssertTrue(app.buttons["Chosen place"].waitForExistence(timeout: 5))
        XCTAssertFalse(app.buttons["Change Place\u{2026}"].exists)
    }

    @MainActor
    func testThePlaceMovesFromTheSessionsSettings() {
        let app = launch("settings-location-place")
        let row = element(app, "settings-location")
        XCTAssertTrue(row.waitForExistence(timeout: 20))
        value(row, becomes: "Chosen place \u{00B7} 48.85837, 2.29448")
        row.tap()
        app.buttons["Change Place\u{2026}"].tap()
        dropPin(at: CGVector(dx: 0.7, dy: 0.7), app)
        app.buttons["place-save"].tap()
        XCTAssertTrue(row.waitForExistence(timeout: 10), "Settings did not come back")
        let said = expectation(
            for: NSPredicate(
                format: "value BEGINSWITH %@ AND value != %@", "Chosen place", "Chosen place \u{00B7} 48.85837, 2.29448"
            ),
            evaluatedWith: row)
        wait(for: [said], timeout: 10)
    }
}
