// SPDX-License-Identifier: GPL-3.0-only
#if os(macOS) || os(Linux)
import XCTest
@testable import AdastrionHost

final class TransferTests: XCTestCase {
    let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    var cwd: String { Folders.realPath(dir.path)! }
    var id = UUID().uuidString.lowercased()
    let bytes = Data("sample".utf8)
    override func setUpWithError() throws { _ = try HostPaths.directory(dir) }
    override func tearDownWithError() throws { try FileManager.default.removeItem(at: dir) }
    @discardableResult
    func run(_ op: String, _ path: String = "out/new.txt", _ part: String = "sample", at: Int = 0,
             chat: String = "a", check: () throws -> Void = {}) throws -> (String,Data,Frame) {
        let p: Frame = ["id": id, "path": path, "data": Data(part.utf8).base64EncodedString(), "offset": at,
                        "size": bytes.count, "sha256": sha256Hex(bytes)]
        return try Transfers(base: dir.appendingPathComponent(".stage")).run("files/" + op, p, chat: chat, cwd: cwd,
                                                                            root: Folders.identity(cwd)!, authorize: check)
    }
    func testSnapshotSurvivesChangeAndIsScoped() throws {
        let path = dir.appendingPathComponent("a")
        try bytes.write(to: path)
        XCTAssertEqual(try run("export","a").2["sha256"] as? String, sha256Hex(bytes))
        try Data().write(to: path)
        XCTAssertEqual(try run("export-read",at: 1).1, bytes.dropFirst())
        XCTAssertThrowsError(try run("export-read",chat:"b"))
        XCTAssertThrowsError(try run("export-read",at:7))
    }
    func testRetryIntegrityResumeAndReceipt() throws {
        try run("import")
        try run("import-write","out/new.txt","sam")
        XCTAssertEqual(try run("import").2["offset"] as? Int, 3)
        try run("import-write","out/new.txt","sam")
        XCTAssertThrowsError(try run("import-write","out/new.txt","xyz"))
        XCTAssertThrowsError(try run("import-commit"))
        try run("import-write","out/new.txt","ple",at:3)
        try run("import-commit")
        try run("import-commit")
        XCTAssertEqual(try Data(contentsOf: dir.appendingPathComponent("out/new.txt")), bytes)
    }
    func testCancelAndMismatch() throws {
        try run("import")
        try run("import-write","out/new.txt","wrong!")
        XCTAssertThrowsError(try run("import-commit"))
        try run("import-cancel")
        XCTAssertEqual(try run("import-cancel").2["complete"] as? Bool, false, "Retry after losing the cancel reply")
        XCTAssertThrowsError(try run("import-cancel", "other.txt"))
        XCTAssertThrowsError(try run("import"))
        XCTAssertThrowsError(try run("import-write"))
        XCTAssertThrowsError(try run("import-commit"))
        XCTAssertFalse(FileManager.default.fileExists(atPath:cwd + "/out/new.txt"))
    }
    func testNoLinksTraversalOrReplacement() throws {
        let a = dir.appendingPathComponent("a")
        try Data([1]).write(to: a)
        try FileManager.default.createSymbolicLink(at:dir.appendingPathComponent("link"),withDestinationURL:dir)
        for path in ["link/a", "../a", "/a", ".git/config", "x//a"] { XCTAssertThrowsError(try run("import", path)) }
        try FileManager.default.linkItem(at: a, to: dir.appendingPathComponent("hard"))
        XCTAssertThrowsError(try run("export","hard"))
        try run("import","a")
        try run("import-write","a")
        XCTAssertThrowsError(try run("import-commit","a"))
        XCTAssertEqual(try Data(contentsOf:a), Data([1]))
    }
    func testRevocationAtPublication() throws {
        try run("import")
        try run("import-write")
        var checks = 0
        XCTAssertThrowsError(try run("import-commit") {
            checks += 1
            if checks == 3 { throw HostError("registration_disabled", "Revoked") }
        })
        XCTAssertEqual(checks,3)
        XCTAssertFalse(FileManager.default.fileExists(atPath:cwd + "/out/new.txt"))
    }
}
#endif
