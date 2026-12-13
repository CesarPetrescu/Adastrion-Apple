// SPDX-License-Identifier: GPL-3.0-only
import XCTest
@testable import AdastrionClient

final class ProjectActionTests: XCTestCase {
    let owner = UUID().uuidString, group = UUID().uuidString, person = UUID().uuidString
    func testMemberCannotChangeOrTransferProject() throws {
        let project = Record(["id": group, "ownerId": owner, "role":"member"])
        let member = Record(["id": person, "role":"member", "status":"active"])
        XCTAssertThrowsError(try ProjectAction.invite("someone@example.invalid").change(for:project,actor:person))
        XCTAssertThrowsError(try ProjectAction.transfer(member).change(for:project,actor:person))
        XCTAssertEqual(try ProjectAction.remove(member).change(for:project,actor:person).method, "DELETE")
        let owned = project.merging(["role":"owner"])
        XCTAssertThrowsError(try ProjectAction.transfer(member.merging(["status":"invited"])).change(for:owned,actor:owner))
        XCTAssertEqual(try ProjectAction.transfer(member).change(for:owned,actor:owner).body?["userId"] as? String, person)
        XCTAssertEqual(try ProjectAction.edit(name:" X ", instructions:"Y").change(for:owned,actor:owner).body?["name"] as? String, "X")
    }

    func testAcceptAndDeclineStayBoundToTheInvite() throws {
        let invitation = Record(["projectId":group])
        XCTAssertEqual(try ProjectAction.invitation(accept:true).change(for:invitation,actor:person).path, "/api/project-invitations/\(group)/accept")
        XCTAssertEqual(try ProjectAction.invitation(accept:false).change(for:invitation,actor:person).method, "DELETE")
    }
}
