// SPDX-License-Identifier: GPL-3.0-only
#if os(macOS) || os(Linux)
import Foundation

/// Git as the session's memory of its folder: at start the host writes a tree of the whole working tree (tracked and
/// untracked files Git does not ignore) through a temporary index, so a diff later is that tree against a fresh one.
enum Git {
    @discardableResult
    static func run(_ args: [String], cwd: String, env: [String: String] = [:]) -> (status: Int32, out: Data) {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/usr/bin/env")
        p.arguments = ["git"] + args
        p.currentDirectoryURL = URL(fileURLWithPath: cwd)
        p.environment = ProcessInfo.processInfo.environment.merging(env.merging(["GIT_TERMINAL_PROMPT": "0", "LC_ALL": "C"]) { $1 }) { $1 }
        let out = Pipe()
        p.standardOutput = out
        p.standardError = FileHandle.nullDevice
        guard (try? p.run()) != nil else { return (-1, Data()) }
        let data = out.fileHandleForReading.readDataToEndOfFile()
        p.waitUntilExit()
        return (p.terminationStatus, data)
    }

    static func text(_ args: [String], cwd: String, env: [String: String] = [:]) -> String? {
        let r = run(args, cwd: cwd, env: env)
        return r.status == 0 ? String(decoding: r.out, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines) : nil
    }

    static func root(_ path: String) -> String? { text(["rev-parse", "--show-toplevel"], cwd: path) }

    /// The tree of `path`'s repository as it is on disk now, or nil outside Git. The real index is never touched.
    static func snapshot(_ path: String) -> String? {
        guard let root = root(path), let index = text(["rev-parse", "--path-format=absolute", "--git-path", "index"], cwd: root) else { return nil }
        let tmp = FileManager.default.temporaryDirectory.appendingPathComponent("adastrion-index-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: tmp) }
        try? FileManager.default.copyItem(at: URL(fileURLWithPath: index), to: tmp)
        let env = ["GIT_INDEX_FILE": tmp.path]
        guard run(["add", "-A", "--", "."], cwd: root, env: env).status == 0 else { return nil }
        return text(["write-tree"], cwd: root, env: env)
    }

    /// A new worktree of `path`'s repository at `base` (default HEAD) on its own branch, under the host's folder.
    static func worktree(_ path: String, chatId: String, base: String?) throws -> (path: String, branch: String, base: String) {
        guard let root = root(path) else { throw HostError("workspace_not_git", "This folder is not a Git repository.") }
        guard let sha = text(["rev-parse", "--verify", "\(base ?? "HEAD")^{commit}"], cwd: root), sha.count >= 40 else {
            throw HostError("bad_base", "The base is not a commit of this repository.")
        }
        let dir = HostPaths.home.appendingPathComponent("worktrees/\(chatId)").path
        guard !FileManager.default.fileExists(atPath: dir) else { throw HostError("worktree_exists", "A worktree for this session already exists.") }
        try? FileManager.default.createDirectory(atPath: HostPaths.home.appendingPathComponent("worktrees").path, withIntermediateDirectories: true)
        let branch = "adastrion/\(chatId.prefix(8))"
        guard run(["worktree", "add", "-b", branch, dir, sha], cwd: root).status == 0 else {
            throw HostError("git_unavailable", "Git could not create the worktree.")
        }
        return (dir, branch, sha)
    }

    /// Unified diff hunks of one file between two trees.
    static func hunks(_ diff: String) -> [Frame] {
        var hunks: [Frame] = []
        var lines: [String] = []
        var head: [Int] = []
        func flush() { if head.count == 4 { hunks.append(["oldStart": head[0], "oldLines": head[1], "newStart": head[2], "newLines": head[3], "lines": lines]) } }
        for line in diff.components(separatedBy: "\n") {
            if line.hasPrefix("@@") {
                flush()
                lines = []
                let nums = line.split(separator: " ").dropFirst().prefix(2).map { part -> [Int] in
                    let n = part.dropFirst().split(separator: ",").compactMap { Int($0) }
                    return [n.first ?? 0, n.count > 1 ? n[1] : 1]
                }
                head = nums.flatMap { $0 }
            } else if !head.isEmpty, let c = line.first, [" ", "+", "-", "\\"].contains(c) {
                lines.append(String(line.prefix(16 * 1024)))
            }
        }
        flush()
        return hunks
    }
}

extension CodeHost {
    static let maxRead = 2 * 1024 * 1024

    /// Core's file calls for a session: answered with `file`/`diff` chunks, then rpc.res. Paths stay inside the
    /// session's folder: no absolute paths, no `..`, and the resolved path (symlinks followed) must still be inside.
    func files(_ method: String, id: String, session: Session, params: Frame, _ reply: @escaping (Result<Frame, HostError>) -> Void) {
        guard folder(session.meta.workspaceId)?.appControl == true else {
            return reply(.failure(HostError("registration_disabled", "App control is off for this folder on this computer.")))
        }
        let cwd = session.meta.cwd, start = session.meta.startTree, startedAt = session.meta.startedAt, held = session.running
        Task.detached { [self] in
            do {
                let (kind, body, result) = try Self.answer(method, cwd: cwd, start: start, startedAt: startedAt, held: held, params: params)
                queue.async { [self] in
                    for chunk in Wire.chunks(body, head: ["type": kind, "id": id]) { channel.send(chunk, windowed: false) }
                    reply(.success(result))
                }
            } catch let e as HostError { queue.async { reply(.failure(e)) } }
            catch { queue.async { reply(.failure(HostError("unreadable", error.localizedDescription))) } }
        }
    }

    static func inside(_ cwd: String, _ raw: String) throws -> (url: URL, relative: String) {
        let rel = raw.trimmingCharacters(in: CharacterSet(charactersIn: "/")).isEmpty ? "" : raw
        guard !rel.hasPrefix("/"), !rel.contains("\0"), !rel.split(separator: "/").contains("..") else {
            throw HostError("forbidden_path", "That path is outside this folder.")
        }
        let base = URL(fileURLWithPath: cwd).resolvingSymlinksInPath().path
        let url = URL(fileURLWithPath: cwd).appendingPathComponent(rel)
        let real = url.resolvingSymlinksInPath().path
        guard real == base || real.hasPrefix(base + "/") else { throw HostError("forbidden_path", "That path leaves this folder.") }
        return (url, rel)
    }

    static func answer(_ method: String, cwd: String, start: String?, startedAt: Date, held: Bool, params: Frame) throws -> (String, Data, Frame) {
        let json = { (o: Any) throws -> Data in try JSONSerialization.data(withJSONObject: o) }
        switch method {
        case "files/get":
            let (url, rel) = try inside(cwd, params["path"] as? String ?? "")
            let fm = FileManager.default
            guard let attrs = try? fm.attributesOfItem(atPath: url.path) else { throw HostError("not_found", "No such file or folder.") }
            if attrs[.type] as? FileAttributeType == .typeDirectory {
                let names = (try? fm.contentsOfDirectory(atPath: url.path)) ?? []
                let entries: [Frame] = names.sorted().prefix(5000).map { name in
                    let a = (try? fm.attributesOfItem(atPath: url.appendingPathComponent(name).path)) ?? [:]
                    let t = a[.type] as? FileAttributeType
                    return ["name": name, "type": t == .typeDirectory ? "dir" : t == .typeSymbolicLink ? "symlink" : t == .typeRegular ? "file" : "other",
                            "size": (a[.size] as? NSNumber)?.intValue ?? 0,
                            "mtime": (a[.modificationDate] as? Date).map { Int($0.timeIntervalSince1970 * 1000) } as Any? ?? NSNull()]
                }
                return ("file", try json(["entries": entries, "more": max(0, names.count - 5000)]), ["kind": "dir", "path": rel])
            }
            guard attrs[.type] as? FileAttributeType == .typeRegular else { throw HostError("not_a_file", "That is not a regular file.") }
            guard let handle = FileHandle(forReadingAtPath: url.path) else { throw HostError("unreadable", "The file cannot be read.") }
            defer { try? handle.close() }
            let data = handle.readData(ofLength: maxRead)
            let size = (attrs[.size] as? NSNumber)?.intValue ?? data.count
            let linked = ((try? fm.attributesOfItem(atPath: url.path)) ?? [:])[.type] as? FileAttributeType == .typeSymbolicLink
            return ("file", data, ["kind": "file", "path": rel, "size": size, "mtime": Int(((attrs[.modificationDate] as? Date) ?? Date()).timeIntervalSince1970 * 1000),
                                   "binary": data.prefix(8000).contains(0), "truncated": size > data.count, "linked": linked])
        case "files/diff":
            let (_, rel) = try inside(cwd, params["path"] as? String ?? "")
            var out: Frame = ["path": rel, "page": 0, "pages": 1, "baseline": "none", "change": NSNull(), "by": NSNull(), "binary": false,
                              "tooLarge": false, "linked": false, "oldSize": NSNull(), "newSize": NSNull(), "cut": 0, "hunks": [Frame]()]
            if let start, let now = Git.snapshot(cwd) {
                out["baseline"] = "start"
                let status = Git.text(["diff", "--name-status", "--no-renames", "--relative", start, now, "--", rel], cwd: cwd) ?? ""
                out["change"] = Self.change(status.first).map { $0 as Any } ?? NSNull()
                if out["change"] is String { out["by"] = "uncertain" }
                let diff = Git.run(["diff", "--no-color", "--no-ext-diff", "--no-renames", "-U3", "--relative", start, now, "--", rel], cwd: cwd).out
                if diff.count > 2 * 1024 * 1024 - 64 * 1024 { out["tooLarge"] = true }
                else {
                    let text = String(decoding: diff, as: UTF8.self)
                    out["binary"] = text.contains("\nBinary files ")
                    out["hunks"] = Git.hunks(text)
                }
            }
            return ("diff", try json(out), [:])
        case "files/changes":
            guard let start, let now = Git.snapshot(cwd) else { return ("diff", try json(["changes": NSNull()]), [:]) }
            let lines = (Git.text(["diff", "--name-status", "--no-renames", "--relative", start, now], cwd: cwd) ?? "").split(separator: "\n")
            let files: [Frame] = lines.prefix(20_000).compactMap { line in
                let parts = line.split(separator: "\t", maxSplits: 1)
                guard parts.count == 2, let change = Self.change(parts[0].first) else { return nil }
                return ["path": String(parts[1]), "change": change, "by": "uncertain"]
            }
            let iso = ISO8601DateFormatter()
            let changes: Frame = ["held": held, "startedAt": iso.string(from: startedAt), "head": Git.text(["rev-parse", "HEAD"], cwd: cwd) as Any? ?? NSNull(),
                                  "indexTree": start, "complete": true, "files": files, "more": lines.count > 20_000, "opaqueTools": [String](), "problems": [String]()]
            return ("diff", try json(["changes": changes]), [:])
        default:
            throw HostError("unknown_method", "Unknown file call.")
        }
    }

    static func change(_ c: Character?) -> String? {
        switch c { case "A": "added"; case "M", "T": "modified"; case "D": "deleted"; default: nil }
    }
}
#endif
