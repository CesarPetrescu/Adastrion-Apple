// SPDX-License-Identifier: GPL-3.0-only
import XCTest
@testable import AdastrionClient

final class AccessRuleTests: XCTestCase {
    func testCoworkerRuleNeedsItsConfirmation() throws {
        let coworker = UUID().uuidString
        let line = Record(["permission": "personal_share", "setting": "inherit", "revision": 0, "confirm": "personal"])
        XCTAssertThrowsError(try AccessChoice("allow", until: "hour").change(for: line, coworker: coworker))
        let allow = try AccessChoice("allow", until: "today").change(for: line, coworker: coworker, confirmed: true)
        XCTAssertEqual(allow.body?["confirmed"] as? [String], ["personal"])
        XCTAssertEqual(allow.body?["until"] as? String, "today")
        XCTAssertNotNil(allow.body?["timeZone"])
        XCTAssertTrue(allow.body?["ruleId"] is NSNull)
        XCTAssertEqual((allow.body?["coworker"] as? [String: String])?["profileId"], coworker)
        let saved = line.merging(["revision": 4, "ruleId": "rule"])
        let ask = try AccessChoice("ask").change(for: saved, coworker: coworker)
        XCTAssertEqual([ask.body?["ruleId"] as? String, ask.body?["policy"] as? String], ["rule", "ask"])
        XCTAssertNil(ask.body?["confirmed"])
        XCTAssertThrowsError(try AccessChoice("ask").change(for: line.merging(["applies": false]), coworker: coworker))
    }
}
