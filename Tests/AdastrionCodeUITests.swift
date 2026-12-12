// SPDX-License-Identifier: GPL-3.0-only
import XCTest

final class AdastrionCodeUITests: XCTestCase {
    @MainActor
    func testReviewAndRequestTest() throws {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launch()
        #if os(iOS)
        let session = app.descendants(matching: .any)["Fix route distance"].firstMatch
        XCTAssertTrue(session.waitForExistence(timeout: 10))
        session.tap()
        #endif

        let patch = app.buttons["toggle-patch"]
        XCTAssertTrue(patch.waitForExistence(timeout: 10))
        let screenshot = XCTAttachment(screenshot: app.screenshot())
        screenshot.name = "Code review"
        screenshot.lifetime = .keepAlways
        add(screenshot)
        let suggestion = app.buttons["suggest-test"]
        #if os(macOS)
        patch.click()
        suggestion.click()
        #else
        patch.tap()
        if !suggestion.isHittable { app.swipeUp() }
        suggestion.tap()
        #endif
        let response = app.staticTexts.matching(NSPredicate(format: "label CONTAINS %@ OR value CONTAINS %@", "1,500 meters", "1,500 meters"))
        XCTAssertTrue(response.firstMatch.waitForExistence(timeout: 5))
    }
}
