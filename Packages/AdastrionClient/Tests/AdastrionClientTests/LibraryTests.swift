// SPDX-License-Identifier: GPL-3.0-only
import XCTest
@testable import AdastrionClient

final class LibraryTests: XCTestCase {
    func testLibraryKeepsProjectScopeAcrossFolderSearchTrashAndWrites() throws {
        let folder = LibraryLocation(project:"project",parent:"folder")
        XCTAssertEqual(try folder.folderQuery(),["projectId":"project","parentId":"folder"])
        XCTAssertEqual(try folder.listQuery(search:"notes"),["projectId":"project","query":"notes"])
        let create = try folder.newFolder(" Notes ")
        XCTAssertEqual(create.body?["parentId"] as? String,"folder")
        XCTAssertEqual(create.query,["projectId":"project"])
        XCTAssertThrowsError(try folder.newFolder("../bad"))
        let entry = Record(["id":UUID().uuidString,"name":"Old","parentId":"folder"])
        let rename = try folder.change(entry,name:"New")
        let from = try XCTUnwrap(rename.body?["from"] as? [String:Any])
        XCTAssertEqual(from["name"] as? String,"Old")
        XCTAssertTrue(from["deletedAt"] is NSNull)
        XCTAssertEqual(try folder.change(entry).body?["trashed"] as? Bool,true)
        let trash = LibraryLocation(project:"project",trash:true)
        XCTAssertThrowsError(try trash.newFolder("Bad"))
        XCTAssertThrowsError(try trash.change(entry))
        let restore = try trash.change(entry.merging(["deletedAt":"2026-01-01T10:00:00Z"]))
        XCTAssertEqual(restore.body?["trashed"] as? Bool,false)
        XCTAssertEqual(restore.query,["projectId":"project"])
    }
}
