// SPDX-License-Identifier: GPL-3.0-only
#if os(macOS) || os(Linux)
import XCTest
@testable import AdastrionHost

final class HostTests: XCTestCase {
    func testExtensionBundleIsVerified() throws {
        let home = FileManager.default.temporaryDirectory.appendingPathComponent("host-test-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: home) }
        let files = [("index.ts", "export default 1\n"), ("tool-context.ts", "export const x = 2\n")]
        let entries = files.map { ["path": $0.0, "sha256": sha256Hex(Data($0.1.utf8)), "content": $0.1] }
        let bundle = sha256Hex(Data(entries.map { "\($0["path"]!) \($0["sha256"]!)\n" }.sorted().joined().utf8))
        let index = try PiExtension.install(["sha256": bundle, "files": entries], home: home)
        XCTAssertEqual(try String(contentsOf: index, encoding: .utf8), "export default 1\n")
        var tampered = entries
        tampered[1]["content"] = "export const x = 3\n"
        XCTAssertThrowsError(try PiExtension.install(["sha256": String(repeating: "0", count: 64), "files": tampered], home: home))
        XCTAssertThrowsError(try PiExtension.install(["sha256": String(bundle.reversed()), "files": entries], home: home))
        var escape = entries
        escape[0]["path"] = "../index.ts"
        XCTAssertThrowsError(try PiExtension.install(["sha256": bundle, "files": escape], home: home.appendingPathComponent("x")))
    }

    func testPathsStayInsideTheFolder() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("host-folder-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir.appendingPathComponent("src"), withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        try FileManager.default.createSymbolicLink(atPath: dir.appendingPathComponent("out").path, withDestinationPath: "/etc")
        let root = try XCTUnwrap(Folders.realPath(dir.path))
        XCTAssertEqual(try Folders.inside(root, "src").relative, "src")
        for bad in ["/etc/passwd", "../x", "src/../../x", "out/passwd"] {
            XCTAssertThrowsError(try Folders.inside(root, bad)) { XCTAssertEqual(($0 as? HostError)?.code, "forbidden_path") }
        }
    }

    func testDiffAgainstTheStartTree() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("host-git-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        guard Git.run(["init", "-q"], cwd: dir.path).status == 0 else { throw XCTSkip("git is not installed") }
        try "one\ntwo\n".write(to: dir.appendingPathComponent("a.txt"), atomically: true, encoding: .utf8)
        let start = try XCTUnwrap(Git.snapshot(dir.path))
        let cwd = try XCTUnwrap(Folders.realPath(dir.path)) // a session's folder is canonical (macOS: /private/var/…)
        try "one\nthree\n".write(to: dir.appendingPathComponent("a.txt"), atomically: true, encoding: .utf8)
        try "new\n".write(to: dir.appendingPathComponent("b.txt"), atomically: true, encoding: .utf8)
        let (_, body, _) = try CodeHost.answer("files/changes", cwd: cwd, chatId: "c", start: start, startedAt: Date(), held: false, params: [:])
        let changes = try XCTUnwrap((try JSONSerialization.jsonObject(with: body) as? Frame)?["changes"] as? Frame)
        XCTAssertEqual((changes["files"] as? [Frame])?.map { "\($0["path"]!) \($0["change"]!)" }, ["a.txt modified", "b.txt added"])
        let (kind, diffBody, _) = try CodeHost.answer("files/diff", cwd: cwd, chatId: "c", start: start, startedAt: Date(), held: false, params: ["path": "a.txt"])
        XCTAssertEqual(kind, "diff")
        let diff = try XCTUnwrap(try JSONSerialization.jsonObject(with: diffBody) as? Frame)
        XCTAssertEqual(diff["baseline"] as? String, "start")
        let hunk = try XCTUnwrap((diff["hunks"] as? [Frame])?.first)
        XCTAssertEqual(hunk["lines"] as? [String], [" one", "-two", "+three"])
        XCTAssertEqual([hunk["oldStart"], hunk["oldLines"], hunk["newStart"], hunk["newLines"]] as? [Int], [1, 2, 1, 2])
        // the real index is untouched: b.txt is still untracked
        XCTAssertEqual(Git.text(["status", "--porcelain"], cwd: dir.path), "?? a.txt\n?? b.txt".components(separatedBy: "\n").joined(separator: "\n"))
    }

    func testDiffPagingAndAttribution() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        _ = try HostPaths.directory(dir)
        defer { try? FileManager.default.removeItem(at:dir) }
        let cwd = try XCTUnwrap(Folders.realPath(dir.path))
        guard Git.run(["init","-q"],cwd:cwd).status == 0 else { throw XCTSkip("Git unavailable") }
        let url = dir.appendingPathComponent("notes.txt")
        let old = Data("before\n".utf8), new = Data(String(repeating:"long line here\n",count:11000).utf8)
        try old.write(to:url)
        let start = try XCTUnwrap(Git.snapshot(cwd))
        try new.write(to:url)
        var edits = EditHistory()
        edits.record("notes.txt",before:sha256Hex(old),after:sha256Hex(new))
        func diff(_ page:Int) throws -> Frame {
            let response = try CodeHost.answer("files/diff",cwd:cwd,chatId:"chat",start:start,startedAt:Date(),held:false,
                                               params:["path":"notes.txt","page":page],edits:edits)
            return try XCTUnwrap(JSONSerialization.jsonObject(with:response.1) as? Frame)
        }
        let first = try diff(0), last = try diff(1)
        XCTAssertEqual(first["oldSize"] as? Int,old.count)
        XCTAssertEqual(last["newSize"] as? Int,new.count)
        XCTAssertEqual(last["by"] as? String,"agent")
        XCTAssertEqual(last["page"] as? Int,1)
        XCTAssertEqual(first["pages"] as? Int,2)
        let lines = [first,last].flatMap { $0["hunks"] as? [Frame] ?? [] }.flatMap { $0["lines"] as? [String] ?? [] }
        XCTAssertEqual(lines.count,11001)
        XCTAssertThrowsError(try diff(2))
        try Data([0,2,4]).write(to:url)
        XCTAssertEqual(try diff(0)["by"] as? String,"mixed")
        XCTAssertEqual(try diff(0)["binary"] as? Bool,true)
    }

    func testSlimDropsWhatCoreDrops() {
        let update = Session.slim(["type": "message_update", "message": ["role": "assistant"], "assistantMessageEvent": ["type": "text_delta", "delta": "hi", "partial": ["x": 1]]])
        XCTAssertNil(update["message"])
        XCTAssertEqual((update["assistantMessageEvent"] as? Frame)?.keys.sorted(), ["delta", "type"])
        XCTAssertEqual(Session.slim(["type": "turn_end", "message": "x"]).count, 1)
        let huge = Session.slim(["type": "tool_execution_end", "result": String(repeating: "x", count: Wire.maxFrameBytes)])
        XCTAssertEqual(huge["truncated"] as? Bool, true)
    }
}
#endif
