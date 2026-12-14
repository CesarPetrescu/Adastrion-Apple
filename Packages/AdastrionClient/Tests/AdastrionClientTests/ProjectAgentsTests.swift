// SPDX-License-Identifier: GPL-3.0-only
import XCTest
@testable import AdastrionClient

final class ProjectAgentsTests: XCTestCase {
    private let me = "7a1c2d3e-4f50-4a61-8b72-9c83d4e5f601"
    private var project: Record {
        Record(["id": "0b1c2d3e-4f50-4a61-8b72-9c83d4e5f6a7", "name": "Bakery", "role": "owner", "ownerId": me,
                "agentWorkspaceMode": "parallel", "agentConcurrency": 4, "chromePersistence": false])
    }

    func testOneFieldPerChange() throws {
        let mode = try ProjectAgents.workspaces("shared").change(for: project, actor: me)
        XCTAssertEqual([mode.path, mode.method], ["/api/projects/" + project.id, "PATCH"])
        XCTAssertEqual(mode.body?.count, 1)
        XCTAssertEqual(mode.body?["agentWorkspaceMode"] as? String, "shared")
        let workers = try ProjectAgents.workers(6).change(for: project, actor: me)
        XCTAssertEqual(workers.body?.count, 1)
        XCTAssertEqual(workers.body?["agentConcurrency"] as? Int, 6)
        let chrome = try ProjectAgents.chromeLogins(true).change(for: project, actor: me)
        XCTAssertEqual(chrome.body?.count, 1)
        XCTAssertEqual(chrome.body?["chromePersistence"] as? Bool, true)
    }

    func testValidationAndOwnerOnly() {
        XCTAssertThrowsError(try ProjectAgents.workers(0).change(for: project, actor: me))
        XCTAssertThrowsError(try ProjectAgents.workers(7).change(for: project, actor: me))
        XCTAssertThrowsError(try ProjectAgents.workspaces("solo").change(for: project, actor: me))
        let shared = project.merging(["agentWorkspaceMode": "shared"])
        XCTAssertThrowsError(try ProjectAgents.workers(2).change(for: shared, actor: me), "a shared workspace runs one worker")
        XCTAssertEqual(ProjectAgents.workerCount(of: shared), 1)
        XCTAssertEqual(ProjectAgents.workerCount(of: project), 4)
        XCTAssertEqual(ProjectAgents.workerCount(of: Record(["id": project.id])), 3)
        XCTAssertEqual(ProjectAgents.mode(of: Record()), "parallel")
        XCTAssertEqual([ProjectAgents.summary(project), ProjectAgents.summary(shared)], ["Parallel · up to 4 at once", "Shared workspace"])
        let member = project.merging(["role": "member"])
        XCTAssertFalse(ProjectAgents.isOwner(member, actor: me))
        XCTAssertThrowsError(try ProjectAgents.chromeLogins(true).change(for: member, actor: me))
        XCTAssertThrowsError(try ProjectAgents.chromeLogins(true).change(for: project, actor: UUID().uuidString))
        XCTAssertThrowsError(try ProjectAgents.chromeLogins(true).change(for: project.merging(["id": "bakery"]), actor: me))
    }

    func testChromeWarningAndAnswers() throws {
        XCTAssertEqual(ProjectAgents.chromeWarning(on: false).confirm, "Delete shared logins")
        XCTAssertTrue(ProjectAgents.chromeWarning(on: false).message.contains("will be deleted"))
        XCTAssertEqual(ProjectAgents.chromeWarning(on: true).confirm, "Share logins")
        XCTAssertEqual(try ProjectAgents.project(Record(["project": project.fields]), id: project.id).number("agentConcurrency"), 4)
        XCTAssertThrowsError(try ProjectAgents.project(Record(["project": ["id": UUID().uuidString]]), id: project.id))
    }

    func testProjectPermissionRowReusesFolderAction() throws {
        let folder = Record(["id": UUID().uuidString, "name": "bakery-web", "displayPath": "~/code/bakery-web", "appControl": true, "atlasDelegation": false])
        let answer = Record(["projects": [["projectId": UUID().uuidString, "name": "Other", "policy": "allow", "revision": 1],
                                          ["projectId": project.id.uppercased(), "name": "Bakery", "policy": "ask", "revision": 5]]])
        let row = try XCTUnwrap(ProjectAgents.permission(in: answer, project: project.id))
        XCTAssertEqual(row.text("name"), "Bakery")
        XCTAssertNil(ProjectAgents.permission(in: answer, project: UUID().uuidString))
        let put = try FolderAction.project(row, policy: "deny").change(for: folder)
        XCTAssertEqual([put.method, put.path], ["PUT", "/api/code/workspaces/\(folder.id)/projects/\(row.text("projectId"))"])
        XCTAssertEqual(put.body?["expectedRevision"] as? Int, 5)
        XCTAssertEqual(ProjectAgents.policies.map(\.value), ["allow", "ask", "deny"])
        XCTAssertEqual(ProjectAgents.folderNote(folder), "~/code/bakery-web · App control or Atlas is off on the computer")
        XCTAssertEqual(ProjectAgents.folderNote(folder.merging(["atlasDelegation": true])), "~/code/bakery-web")
    }
}
