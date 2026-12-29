// SPDX-License-Identifier: GPL-3.0-only
import XCTest

final class AdastrionCodeUITests: XCTestCase {
    #if os(macOS)
    @MainActor func testMacProjectSidebarAndNewChatShortcut() {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchArguments = ["--test-workspace"]
        app.launch()
        let project = app.descendants(matching: .any)["filter-project-hiking"].firstMatch
        let code = app.descendants(matching: .any)["open-chat-sample"].firstMatch
        let chat = app.descendants(matching: .any)["open-chat-personal"].firstMatch
        XCTAssertTrue(project.waitForExistence(timeout: 20))
        XCTAssertTrue(code.waitForExistence(timeout: 10))
        XCTAssertLessThan(project.frame.minY, code.frame.minY)
        project.click()
        XCTAssertTrue(wait(code, "exists == false", timeout: 10))
        XCTAssertTrue(chat.waitForExistence(timeout: 10))
        app.typeKey("n", modifierFlags: [.command, .shift])
        XCTAssertTrue(app.buttons["Create"].firstMatch.waitForExistence(timeout: 10))
        let image = XCTAttachment(screenshot: app.screenshot())
        XCTAssertTrue(app.buttons["Use Chat instead"].waitForExistence(timeout: 5))
        app.buttons["Use Chat instead"].click()
        XCTAssertTrue(app.buttons["Use Agent instead"].waitForExistence(timeout: 5))
        image.name = "Mac new chat from project"
        image.lifetime = .keepAlways
        add(image)
    }
    #endif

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
        // Each tap waits for what it opens. A loaded simulator can wait a minute for the app to idle and then
        // drop a tap (CI 49090417989: the Chat actions menu stayed open), so a tap is repeated once, only when
        // nothing happened: the item is still hittable and what it opens is not there.
        let path = ["open-chat-personal","Chat actions","Chat tools and workers","worker-25d7c288-5af1-46cf-853f-08df973e8958","worker-check-sample-check"]
        var item = app.descendants(matching:.any)[path[0]].firstMatch
        XCTAssertTrue(item.waitForExistence(timeout:15),path[0])
        for next in path.dropFirst().map({ app.descendants(matching:.any)[$0].firstMatch }) + [app.staticTexts["Distance verified"]] {
            if !item.isHittable { app.swipeUp() }
            item.tap()
            if !next.waitForExistence(timeout:20), item.exists, item.isHittable { item.tap() }
            XCTAssertTrue(next.waitForExistence(timeout:20),next.debugDescription)
            item = next
        }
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

    #if os(iOS)
    /// A share that arrives while a sheet is open waits for the sheet to close rather than dismissing it.
    @MainActor func testShareWaitsForOpenSheet() {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchArguments = ["--test-workspace","--test-share-later"]
        app.launch()
        let tools = app.descendants(matching:.any)["open-tools"].firstMatch
        XCTAssertTrue(tools.waitForExistence(timeout:20))
        if !tools.isHittable { app.swipeUp() }
        let sheet = app.descendants(matching:.any)["tools-research"].firstMatch
        // A slow runner can drop the first tap while the app settles after launch.
        for _ in 0..<2 where !sheet.exists {
            tools.tap()
            _ = sheet.waitForExistence(timeout:12)
        }
        XCTAssertTrue(sheet.exists)
        XCUIDevice.shared.press(.home)
        app.activate()
        XCTAssertTrue(app.wait(for:.runningForeground,timeout:15))
        XCTAssertFalse(app.buttons["Remove Route.txt"].waitForExistence(timeout:6),"the draft opens only after the sheet closes")
        XCTAssertTrue(sheet.exists)
        app.buttons["Done"].firstMatch.tap()
        XCTAssertTrue(app.buttons["Remove Route.txt"].waitForExistence(timeout:12))
        let image = XCTAttachment(screenshot:app.screenshot())
        image.name = "Share after the sheet closed"
        image.lifetime = .keepAlways
        add(image)
    }
    #endif

    @MainActor func testTeam() { checkScreen("team", "team-add", "Team") }
    @MainActor func testFiles() { checkScreen("files", "export-doc", "My files") }
    @MainActor func testTools() {
        let app = checkScreen("tools", "tools-research", "Tools")
        #if os(iOS)
        let watch = app.descendants(matching:.any)["tools-watch"].firstMatch
        if !watch.isHittable { app.swipeUp() }
        XCTAssertTrue(watch.waitForExistence(timeout:8))
        watch.tap()
        let check = app.buttons["watch-check-code"]
        XCTAssertTrue(check.waitForExistence(timeout:10))
        XCTAssertFalse(check.isEnabled)
        let shot = XCTAttachment(screenshot:app.screenshot())
        shot.name = "Watch pairing"
        shot.lifetime = .keepAlways
        add(shot)
        #endif
    }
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

    /// A stop and immediate relaunch must draw content, never an empty window.
    @MainActor func testRelaunchShowsContent() {
        continueAfterFailure = false
        let app = XCUIApplication()
        // By identifier, only once the new process is in front, and with a new query per process: an element
        // resolved before a relaunch can stay bound to the old one (CI 49093832896: "Lost connection to the application").
        let passes: [([String], String, String?)] = [(["--test-workspace"], "open-chat-sample", nil), ([], "offline-demo", "Explore offline demo")]
        for (arguments, id, label) in passes {
            app.launchArguments = arguments
            app.launch()
            XCTAssertTrue(app.wait(for:.runningForeground, timeout:20), "running \(arguments)")
            XCTAssertTrue(app.descendants(matching:.any)[id].firstMatch.waitForExistence(timeout:20), "content \(arguments)")
            app.terminate()
            app.launch()
            XCTAssertTrue(app.wait(for:.runningForeground, timeout:20), "running after relaunch \(arguments)")
            let content = app.descendants(matching:.any)[id].firstMatch
            XCTAssertTrue(content.waitForExistence(timeout:10), "content after relaunch \(arguments)")
            XCTAssertTrue(content.isHittable)
            if let label { XCTAssertEqual(content.label, label) }
        }
        let image = XCTAttachment(screenshot:app.screenshot())
        image.name = "After relaunch"
        image.lifetime = .keepAlways
        add(image)
    }

    /// A kept sign-in that cannot be opened offers Retry instead of a spinner or a blank screen.
    @MainActor func testRestoreFailureOffersRetry() {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchArguments = ["--test-restore-failure"]
        app.launch()
        let retry = app.buttons["Retry"]
        XCTAssertTrue(retry.waitForExistence(timeout:12))
        let image = XCTAttachment(screenshot:app.screenshot())
        image.name = "Restore needs retry"
        image.lifetime = .keepAlways
        add(image)
        let other = app.buttons["Sign in again"]
        #if os(macOS)
        other.click()
        #else
        other.tap()
        #endif
        XCTAssertTrue(app.buttons["Explore offline demo"].waitForExistence(timeout:8))
    }

    #if os(iOS)
    @MainActor func testSidebarShortcutsAtAccessibilitySize() {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchArguments = ["-UIPreferredContentSizeCategoryName", "UICTContentSizeCategoryAccessibilityL", "--test-workspace"]
        app.launch()
        XCTAssertTrue(app.wait(for:.runningForeground, timeout:20))
        var previous: XCUIElement?
        let shortcuts = [("open-team", "Team and Inbox"), ("open-tools", "Tools"), ("open-files", "My files"),
                         ("open-code", "Code"), ("open-computers", "Computers")]
        for (id, label) in shortcuts {
            let item = app.descendants(matching:.any)[id].firstMatch
            XCTAssertTrue(item.waitForExistence(timeout:20), id)
            XCTAssertTrue(item.label.contains(label), id)
            if let previous { XCTAssertLessThan(previous.frame.midY, item.frame.midY, id) }
            previous = item
        }
        guard let last = previous else { return }
        let row = app.cells.containing(.button, identifier:"open-team").firstMatch
        let image = XCTAttachment(screenshot:(row.exists ? row : last).screenshot())
        image.name = "Sidebar shortcuts at accessibility text size"
        image.lifetime = .keepAlways
        add(image)
    }

    /// Recent chats come before projects; the projects section stays as the person left it.
    @MainActor func testSidebarPutsChatsFirst() {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchArguments = ["--test-workspace"]
        app.launch()
        var chat = app.descendants(matching:.any)["open-chat-sample"].firstMatch
        var toggle = app.descendants(matching:.any)["toggle-projects"].firstMatch
        var project = app.descendants(matching:.any)["filter-project-hiking"].firstMatch
        XCTAssertTrue(chat.waitForExistence(timeout:20))
        XCTAssertTrue(toggle.waitForExistence(timeout:5))
        XCTAssertLessThan(chat.frame.minY, toggle.frame.minY)
        let open = project.exists
        toggle.tap()
        // Waits on the row itself: CI has shown a toggle applying ~3 s after its tap.
        let flipped = NSPredicate(format:"exists == %@", NSNumber(value:!open))
        wait(for:[XCTNSPredicateExpectation(predicate:flipped, object:project)], timeout:20)
        if !open {
            let image = XCTAttachment(screenshot:app.screenshot())
            image.name = "Sidebar with projects open"
            image.lifetime = .keepAlways
            add(image)
        }
        app.terminate()
        app.launch()
        XCTAssertTrue(app.wait(for:.runningForeground, timeout:20))
        // New queries for the new process (see testRelaunchShowsContent).
        chat = app.descendants(matching:.any)["open-chat-sample"].firstMatch
        toggle = app.descendants(matching:.any)["toggle-projects"].firstMatch
        project = app.descendants(matching:.any)["filter-project-hiking"].firstMatch
        XCTAssertTrue(chat.waitForExistence(timeout:20))
        XCTAssertEqual(project.exists, !open, "projects section state is remembered")
        toggle.tap()
        wait(for:[XCTNSPredicateExpectation(predicate:NSPredicate(format:"exists == %@", NSNumber(value:open)), object:project)], timeout:20)
    }
    #endif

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
        let patch = app.buttons["toggle-patch"]
        #if os(iOS)
        let session = app.descendants(matching: .any)["Fix route distance"].firstMatch
        XCTAssertTrue(session.waitForExistence(timeout: 10))
        session.tap()
        // After a long idle wait a loaded simulator can drop this tap (CI 49106128137: no highlight, the list stayed).
        // Tap once more only while the list is still showing.
        if !patch.waitForExistence(timeout: 10), session.isHittable { session.tap() }
        #endif

        XCTAssertTrue(patch.waitForExistence(timeout: 20))
        let screenshot = XCTAttachment(screenshot: app.screenshot())
        screenshot.name = "Code review"
        screenshot.lifetime = .keepAlways
        add(screenshot)
        let suggestion = app.buttons["suggest-test"]
        // The demo answers synchronously, but a loaded simulator can apply a tap seconds late (CI 49083552703:
        // ~8 s for the patch). Each step waits for the app's own state instead of a fixed delay.
        #if os(macOS)
        patch.click()
        #else
        patch.tap()
        #endif
        XCTAssertTrue(wait(patch, "value == 'Collapsed'", timeout: 20))
        #if os(iOS)
        if !suggestion.isHittable { app.swipeUp() }
        #endif
        XCTAssertTrue(wait(suggestion, "isHittable == true", timeout: 10))
        func suggest() {
            #if os(macOS)
            suggestion.click()
            #else
            suggestion.tap()
            #endif
        }
        let response = app.staticTexts.matching(NSPredicate(format: "label CONTAINS %@ OR value CONTAINS %@", "1,500 meters", "1,500 meters"))
        suggest()
        // A tap the simulator dropped leaves the button in place; tap once more. The button goes away with the
        // first send, so a late first tap cannot send twice: the single reply below proves it.
        if !response.firstMatch.waitForExistence(timeout: 20), suggestion.exists, suggestion.isEnabled { suggest() }
        XCTAssertTrue(response.firstMatch.waitForExistence(timeout: 20))
        XCTAssertEqual(response.count, 1)
        XCTAssertFalse(suggestion.exists)
        let editor = app.descendants(matching: .any)["composer"].firstMatch
        let send = app.buttons["send-message"]
        let leave = app.buttons["Leave offline demo"]
        XCTAssertTrue(editor.waitForExistence(timeout: 10))
        XCTAssertTrue(leave.waitForExistence(timeout: 10))
        XCTAssertFalse(leave.frame.intersects(editor.frame), "Leave offline demo overlaps the composer")
        #if os(macOS)
        // The multiline field can report no AX hit point. Click its visible center and verify the actual send.
        XCTAssertTrue(editor.isEnabled)
        XCTAssertFalse(editor.frame.isEmpty)
        XCTAssertTrue(app.windows.firstMatch.frame.contains(editor.frame))
        XCTAssertFalse(send.isEnabled)
        editor.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).click()
        app.typeText("Explain the unit conversion")
        XCTAssertTrue(wait(send, "isEnabled == true", timeout: 10))
        app.typeKey(.return, modifierFlags: .command)
        XCTAssertTrue(wait(send, "isEnabled == false", timeout: 10))
        XCTAssertTrue(app.staticTexts["Explain the unit conversion"].firstMatch.waitForExistence(timeout: 10))
        leave.click()
        #else
        XCTAssertTrue(wait(editor, "isHittable == true", timeout: 10))
        XCTAssertTrue(send.waitForExistence(timeout: 10))
        XCTAssertLessThanOrEqual(send.frame.maxY, leave.frame.minY)
        editor.tap()
        let keyboard = app.keyboards.firstMatch
        if keyboard.waitForExistence(timeout: 3) {
            XCTAssertLessThanOrEqual(editor.frame.maxY, leave.frame.minY)
            XCTAssertLessThanOrEqual(leave.frame.maxY, keyboard.frame.minY)
        }
        leave.tap()
        #endif
        XCTAssertTrue(demo.waitForExistence(timeout: 10))
    }

    private func wait(_ element: XCUIElement, _ state: String, timeout: TimeInterval) -> Bool {
        XCTWaiter().wait(for: [XCTNSPredicateExpectation(predicate: NSPredicate(format: state), object: element)], timeout: timeout) == .completed
    }
}
