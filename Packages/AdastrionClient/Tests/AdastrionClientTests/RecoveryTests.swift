// SPDX-License-Identifier: GPL-3.0-only
import XCTest
@testable import AdastrionClient

final class RecoveryTests: XCTestCase {
    func testResetLinksCannotSwitchServers() throws {
        let site = try Origin("https://example.invalid")
        XCTAssertEqual(try site.resetToken(from: "https://example.invalid/reset-password#test-123"), "test-123")
        for value in ["https://example.invalid.attacker.invalid/reset-password#abc", "https://example.invalid:404/reset-password#abc", "https://example.invalid/reset-password", "https://user@example.invalid/reset-password#abc", "http://example.invalid/reset-password#abc", "https://example.invalid/c/123#abc"] {
            XCTAssertThrowsError(try site.resetToken(from: value))
        }
    }
}
