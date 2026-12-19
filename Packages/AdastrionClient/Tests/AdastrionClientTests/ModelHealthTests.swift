// SPDX-License-Identifier: GPL-3.0-only
import XCTest
@testable import AdastrionClient

final class ModelHealthTests: XCTestCase {
    func testEvents() throws {
        XCTAssertNil(try Record.healthEvent(": keepalive"))
        XCTAssertThrowsError(try Record.healthEvent("data: not JSON"))
        let data = try XCTUnwrap(Record.healthEvent(#"data: {"muse-glimmer-1.5":{"state":"up","ms":123},"B":{"state":"busy"}}"#))
        XCTAssertEqual(data.object("muse-glimmer-1.5").healthLabel, "Online · 123 ms")
        XCTAssertEqual(data.object("B").healthLabel, "Rate limited")
        XCTAssertEqual(data.object("absent").healthLabel, "Unknown")
        XCTAssertEqual(Record(["state":"down"]).healthLabel, "Unavailable")
    }
}
