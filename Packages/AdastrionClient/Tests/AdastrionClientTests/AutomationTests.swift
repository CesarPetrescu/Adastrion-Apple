// SPDX-License-Identifier: GPL-3.0-only
import XCTest
@testable import AdastrionClient

final class AutomationTests: XCTestCase {
    func testRepeatChoicesRoundTrip() {
        for choice: Recurrence in [.every("*/30 * * * *"), .hourly(minute: 5), .daily(hour: 9, minute: 0), .weekdays(hour: 8, minute: 30), .weekly(day: 1, hour: 7, minute: 15)] {
            XCTAssertEqual(Recurrence(cron: choice.cron), choice)
        }
        XCTAssertEqual(Recurrence(cron: "0 9 1 * *"), .custom("0 9 1 * *"))
    }

    func testFormKeepsChatAndTriggerOnEdit() throws {
        var form = AutomationForm()
        form.name = "Morning"
        XCTAssertThrowsError(try form.change(), "no chat")
        form.chatId = UUID().uuidString
        XCTAssertThrowsError(try form.change(), "no prompt")
        form.prompt = "Summarise"
        let made = try form.change()
        XCTAssertEqual([made.method, made.body?["cron"] as? String], ["POST", "0 9 * * 1-5"])
        form.kind = "once"
        form.runAt = Date(timeIntervalSinceNow: -60)
        XCTAssertThrowsError(try form.change())
        let job = Record(["id": UUID().uuidString, "chatId": form.chatId, "kind": "cron", "canManage": true, "prompt": "Summarise"])
        var edit = AutomationForm(job)
        edit.name = "Evening"
        XCTAssertEqual(try edit.change(editing: job).method, "PUT")
        edit.chatId = UUID().uuidString
        XCTAssertThrowsError(try edit.change(editing: job))
        XCTAssertEqual(try AutomationAction.toggle(false).change(for: job).body?["enabled"] as? Bool, false)
        XCTAssertThrowsError(try AutomationAction.toggle(true).change(for: job.merging(["canManage": false])))
        XCTAssertThrowsError(try AutomationAction.cancel(Record(["id": UUID().uuidString, "status": "running"])).change(for: job))
        XCTAssertThrowsError(try AutomationAction.newToken.change(for: job))
    }
}
