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

    func testOnceKeepsItsInstantAndReadsCoreTimes() throws {
        let fractional = "2027-01-05T07:00:00.123Z", plain = "2027-01-05T07:00:00Z"
        XCTAssertEqual(ISOTime.date(fractional)?.timeIntervalSince1970 ?? 0, (ISOTime.date(plain)?.timeIntervalSince1970 ?? 0) + 0.123, accuracy: 0.001)
        let job = Record(["id": UUID().uuidString, "chatId": UUID().uuidString, "kind": "once", "canManage": true, "prompt": "Ping",
                          "name": "Launch", "runAt": fractional, "timeZone": "Europe/Bucharest"])
        var edit = AutomationForm(job)
        edit.name = "Launch day"
        // a rename sends the saved instant exactly, never "an hour from now"
        XCTAssertEqual(try edit.change(editing: job).body?["runAt"] as? String, fractional)
        edit.runAt = ISOTime.date(plain)?.addingTimeInterval(3600)
        XCTAssertEqual(try edit.change(editing: job).body?["runAt"] as? String, "2027-01-05T08:00:00Z")
        var unreadable = AutomationForm(job.merging(["runAt": "soon"]))
        XCTAssertNil(unreadable.runAt)
        XCTAssertThrowsError(try unreadable.change(editing: job), "an unread time blocks Save")
        unreadable.runAt = ISOTime.date(fractional)
        unreadable.timeZone = "Mars/Olympus"
        XCTAssertThrowsError(try unreadable.change(editing: job), "an unknown zone blocks Save")
        XCTAssertEqual(AutomationForm(job).zone?.identifier, "Europe/Bucharest")
    }
}
