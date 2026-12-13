// SPDX-License-Identifier: GPL-3.0-only
import XCTest
@testable import AdastrionClient

final class CodeSettingsTests: XCTestCase {
    func testRemoteSwitchesOnlyTurnOff() throws {
        let folder = Record(["id": UUID().uuidString, "appControl": true, "atlasDelegation": false])
        let off = try FolderAction.turnOffAppControl.change(for: folder)
        XCTAssertEqual(off.body?["appControl"] as? Bool, false)
        XCTAssertEqual(off.body?.count, 1)
        XCTAssertThrowsError(try FolderAction.turnOffAtlas.change(for: folder), "already off")
        let project = Record(["projectId": UUID().uuidString, "revision": 3])
        let choice = try FolderAction.project(project, policy: "deny").change(for: folder)
        XCTAssertEqual([choice.method, choice.body?["policy"] as? String], ["PUT", "deny"])
        XCTAssertEqual(choice.body?["expectedRevision"] as? Int, 3)
        XCTAssertThrowsError(try FolderAction.project(project, policy: "always").change(for: folder))
    }

    func testDeviceRenameAndRemove() throws {
        let device = Record(["id": UUID().uuidString])
        XCTAssertEqual(try DeviceAction.rename(" Studio ").change(for: device).body?["name"] as? String, "Studio")
        XCTAssertThrowsError(try DeviceAction.rename("  ").change(for: device))
        XCTAssertEqual(try DeviceAction.remove.change(for: device).method, "DELETE")
        XCTAssertThrowsError(try DeviceAction.stopAll.change(for: Record(["id": "pc"])))
    }
}
