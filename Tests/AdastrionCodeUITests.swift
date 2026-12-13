// SPDX-License-Identifier: GPL-3.0-only
import XCTest

final class AdastrionCodeUITests: XCTestCase {
    @MainActor
    func testOpenCodeFromSidebar() throws {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchArguments = ["--test-workspace"]
        app.launch()
        let row = app.descendants(matching: .any)["open-chat-sample"].firstMatch
        XCTAssertTrue(row.waitForExistence(timeout: 20))
        let sidebar = XCTAttachment(screenshot: app.screenshot())
        sidebar.name = "Chat sidebar"
        sidebar.lifetime = .keepAlways
        add(sidebar)
        #if os(macOS)
        row.click()
        #else
        if !row.isHittable { app.swipeUp() }
        row.tap()
        #endif
        XCTAssertTrue(app.buttons["Take control"].waitForExistence(timeout: 10))
        XCTAssertTrue(app.staticTexts["How far is the trail?"].waitForExistence(timeout: 10))
        let chat = XCTAttachment(screenshot: app.screenshot())
        chat.name = "Connected Code workspace"
        chat.lifetime = .keepAlways
        add(chat)
        #if os(iOS)
        let actions = app.buttons["Chat actions"]
        XCTAssertTrue(actions.waitForExistence(timeout:8))
        actions.tap()
        let files = app.buttons["Files and transfers"]
        XCTAssertTrue(files.waitForExistence(timeout:8))
        files.tap()
        let entry = app.buttons["Trail.swift"]
        XCTAssertTrue(entry.waitForExistence(timeout:10))
        entry.tap()
        XCTAssertTrue(app.buttons["Prepare export"].waitForExistence(timeout:8))
        let transfer = XCTAttachment(screenshot:app.screenshot())
        transfer.name = "Review workspace export"
        transfer.lifetime = .keepAlways
        add(transfer)
        #endif
    }

    @MainActor
    @discardableResult private func checkScreen(_ entry: String, _ expected: String, _ name: String) -> XCUIApplication {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchArguments = ["--test-workspace"]
        app.launch()
        let row = app.descendants(matching: .any)["open-" + entry].firstMatch
        XCTAssertTrue(row.waitForExistence(timeout: 20))
        #if os(macOS)
        row.click()
        #else
        if !row.isHittable { app.swipeUp() }
        row.tap()
        #endif
        XCTAssertTrue(app.descendants(matching:.any)[expected].firstMatch.waitForExistence(timeout: 12))
        let image = XCTAttachment(screenshot:app.screenshot())
        image.name = name
        image.lifetime = .keepAlways
        add(image)
        return app
    }

    #if os(iOS)
    @MainActor func testWorkerVerification() {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchArguments = ["--test-workspace"]
        app.launch()
        for id in ["open-chat-personal","Chat actions","Chat tools and workers","worker-25d7c288-5af1-46cf-853f-08df973e8958"] {
            let item = app.descendants(matching:.any)[id].firstMatch
            XCTAssertTrue(item.waitForExistence(timeout:15),id)
            if !item.isHittable { app.swipeUp() }
            item.tap()
        }
        let check = app.descendants(matching:.any)["worker-check-sample-check"].firstMatch
        XCTAssertTrue(check.waitForExistence(timeout:12))
        check.tap()
        XCTAssertTrue(app.staticTexts["Distance verified"].waitForExistence(timeout:8))
        let image = XCTAttachment(screenshot:app.screenshot())
        image.name = "Worker verification"
        image.lifetime = .keepAlways
        add(image)
    }
    #endif

    /// A share-sheet drop for the sample chat becomes its draft, with the file attached and nothing sent.
    @MainActor func testSharedItemBecomesDraft() {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchArguments = ["--test-workspace","--test-share"]
        app.launch()
        XCTAssertTrue(app.buttons["Remove Route.txt"].waitForExistence(timeout:20))
        let inputs = app.textViews.allElementsBoundByIndex + app.textFields.allElementsBoundByIndex
        XCTAssertTrue(inputs.contains { ($0.value as? String)?.contains("example.com/trail") == true })
        XCTAssertFalse(app.staticTexts["Sending…"].exists)
        let image = XCTAttachment(screenshot:app.screenshot())
        image.name = "Shared item as draft"
        image.lifetime = .keepAlways
        add(image)
    }

    @MainActor func testTeam() { checkScreen("team", "team-add", "Team") }
    @MainActor func testFiles() { checkScreen("files", "export-doc", "My files") }
    @MainActor func testTools() { checkScreen("tools", "tools-research", "Tools") }
    @MainActor func testInvitations() {
        let app = checkScreen("projects", "invitation-accept", "Invitations")
        #if os(iOS)
        for id in ["manage-project-hiking","project-groups","group-bd5ce597-dcaa-449c-b95e-86a33352d804"] {
            let item = app.descendants(matching:.any)[id].firstMatch
            XCTAssertTrue(item.waitForExistence(timeout:12),id)
            if !item.isHittable { app.swipeUp() }
            item.tap()
        }
        XCTAssertTrue(app.staticTexts["Meet at the trailhead."].waitForExistence(timeout:12))
        let group = XCTAttachment(screenshot:app.screenshot())
        group.name = "Group conversation"
        group.lifetime = .keepAlways
        add(group)
        #endif
    }

    @MainActor
    func testRecoveryDoesNotSendUntilRequested() throws {
        let app = XCUIApplication()
        app.launch()
        let forgot = app.buttons["Forgot password?"]
        XCTAssertTrue(forgot.waitForExistence(timeout: 12))
        #if os(macOS)
        forgot.click()
        #else
        forgot.tap()
        #endif
        let request = app.buttons["Request link"]
        XCTAssertTrue(request.waitForExistence(timeout: 6))
        XCTAssertFalse(request.isEnabled)
        XCTAssertFalse(app.buttons["Reset password"].isEnabled)
    }

    @MainActor
    func testReviewAndRequestTest() throws {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launch()
        let demo = app.buttons["Explore offline demo"]
        XCTAssertTrue(demo.waitForExistence(timeout: 12))
        XCTAssertFalse(app.buttons["Sign in"].isEnabled)
        let login = XCTAttachment(screenshot: app.screenshot())
        login.name = "Sign in"
        login.lifetime = .keepAlways
        add(login)
        #if os(macOS)
        demo.click()
        #else
        demo.tap()
        #endif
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
