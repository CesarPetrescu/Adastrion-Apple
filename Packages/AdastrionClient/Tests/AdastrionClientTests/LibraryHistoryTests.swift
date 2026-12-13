// SPDX-License-Identifier: GPL-3.0-only
import XCTest
@testable import AdastrionClient

final class LibraryHistoryTests: XCTestCase {
    func testHistoryPathsReferenceAndOlderVersion() throws {
        let file = Record(["id":UUID().uuidString,"kind":"file","name":"plan \"a\"/b.md","version":2,"currentVersionId":"v2","size":4])
        let paths = try LibraryLocation(project:"p").history(file)
        XCTAssertEqual(paths.versions,"/api/library/\(file.id)/versions")
        XCTAssertThrowsError(try LibraryLocation().history(file.merging(["kind":"folder"])))
        XCTAssertEqual(LibraryLocation.reference(file),
                       "Library reference: \"plan \\\"a\\\"/b.md\" (v2), fileId=\(file.id), versionId=v2. Read with files_read.")
        let older = LibraryLocation.entry(file,at:Record(["id":"v1","size":9,"version":1]))
        XCTAssertEqual(older.text("currentVersionId"),"v1")
        XCTAssertEqual(older.number("size"),9)
        XCTAssertEqual(older.id,file.id)
    }
}
