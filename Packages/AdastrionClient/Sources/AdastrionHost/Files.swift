// SPDX-License-Identifier: GPL-3.0-only
#if os(macOS) || os(Linux)
import Foundation
#if canImport(Glibc)
import Glibc
#else
import Darwin
#endif

/// Git as the session's memory of its folder: at start the host writes a tree of the session's folder (tracked and
/// untracked files Git does not ignore, below that folder only) through a temporary index, so a diff later is that
/// tree against a fresh one.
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

    /// Git's output without its final newline: a path may start or end with a space.
    static func text(_ args: [String], cwd: String, env: [String: String] = [:]) -> String? {
        let r = run(args, cwd: cwd, env: env)
        guard r.status == 0 else { return nil }
        let out = String(decoding: r.out, as: UTF8.self)
        return out.hasSuffix("\n") ? String(out.dropLast()) : out
    }

    static func root(_ path: String) -> String? { text(["rev-parse", "--show-toplevel"], cwd: path) }

    /// The tree of `path`'s repository with `path`'s files as they are on disk now (the rest as the real index has
    /// it), or nil outside Git. The real index is never touched, nothing outside `path` is hashed, and the host's own
    /// state is left out when `path` contains it.
    static func snapshot(_ path: String) -> String? {
        guard let root = root(path), let index = text(["rev-parse", "--path-format=absolute", "--git-path", "index"], cwd: root) else { return nil }
        let tmp = FileManager.default.temporaryDirectory.appendingPathComponent("adastrion-index-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: tmp) }
        try? FileManager.default.copyItem(at: URL(fileURLWithPath: index), to: tmp)
        let env = ["GIT_INDEX_FILE": tmp.path]
        var args = ["add", "-A", "--", "."]
        if let state = Folders.below(Folders.hostHome, path) { args.append(":(exclude,literal)\(state)") }
        guard run(args, cwd: path, env: env).status == 0 else { return nil }
        return text(["write-tree"], cwd: path, env: env)
    }

    /// A new worktree of `path`'s repository at `base` (default HEAD) on its own branch, under the host's folder; `cwd`
    /// is `path`'s place in it (a folder registered below its repository's top keeps that prefix).
    static func worktree(_ path: String, chatId: String, base: String?) throws -> (path: String, branch: String, base: String, cwd: String) {
        guard let root = root(path), let prefix = text(["rev-parse", "--show-prefix"], cwd: path) else {
            throw HostError("workspace_not_git", "This folder is not a Git repository.")
        }
        guard let sha = text(["rev-parse", "--verify", "\(base ?? "HEAD")^{commit}"], cwd: root), sha.count >= 40 else {
            throw HostError("bad_base", "The base is not a commit of this repository.")
        }
        let dir = HostPaths.home.appendingPathComponent("worktrees/\(chatId)").path
        guard !FileManager.default.fileExists(atPath: dir) else { throw HostError("worktree_exists", "A worktree for this session already exists.") }
        _ = try? HostPaths.directory(HostPaths.home.appendingPathComponent("worktrees"))
        let branch = "adastrion/\(chatId.prefix(8))"
        guard run(["worktree", "add", "-b", branch, dir, sha], cwd: root).status == 0 else {
            throw HostError("git_unavailable", "Git could not create the worktree.")
        }
        let real = Folders.realPath(dir) ?? dir
        let cwd = prefix.isEmpty ? real : real + "/" + (prefix.hasSuffix("/") ? String(prefix.dropLast()) : prefix)
        // the checkout is the worktree made here, and the session's folder a real folder inside it (no link out)
        guard text(["rev-parse", "--show-toplevel"], cwd: real) == real, Folders.realPath(cwd) == cwd, Folders.within(cwd, real),
              Folders.identity(cwd) != nil else {
            removeWorktree(real, root: root)
            throw HostError("workspace_unavailable", "The folder does not exist at that commit, or leads outside the worktree.")
        }
        return (real, branch, sha, cwd)
    }

    static func removeWorktree(_ dir: String, root: String) {
        run(["worktree", "remove", "--force", dir], cwd: root)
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

/// Folder identity and containment, as the companion checks them: a registered folder is used only while its path is
/// still canonical and names the same directory (dev:ino), and the host's own state is never shown.
enum Folders {
    static func realPath(_ path: String) -> String? {
        guard let p = realpath(path, nil) else { return nil }
        defer { free(p) }
        return String(cString: p)
    }

    /// dev:ino of the directory at `path` (not following a final link), else nil.
    /// ponytail: no birth time, so a reused inode at the same path matches; add st_birthtime where the OS has it.
    static func identity(_ path: String) -> String? {
        guard let a = try? FileManager.default.attributesOfItem(atPath: path), a[.type] as? FileAttributeType == .typeDirectory,
              let dev = (a[.systemNumber] as? NSNumber)?.uint64Value, let ino = (a[.systemFileNumber] as? NSNumber)?.uint64Value else { return nil }
        return "\(String(dev, radix: 16)):\(String(ino, radix: 16))"
    }

    /// Throws unless `path` is canonical and still the directory `id` named.
    static func verify(_ path: String, id: String?) throws {
        guard realPath(path) == path else { throw HostError("workspace_unavailable", "\(path) no longer exists or is reached through a link now.") }
        guard let id, identity(path) == id else {
            throw HostError("workspace_unavailable", "\(path) is another folder now: it was moved, replaced or recreated. Forget it and add it again.")
        }
    }

    /// The host's own folder (sign-in, sessions, worktrees, runtime), resolved.
    static var hostHome: String { realPath(HostPaths.home.path) ?? HostPaths.home.standardizedFileURL.path }

    /// `inner` relative to `outer` when it is strictly below it.
    static func below(_ inner: String, _ outer: String) -> String? {
        inner.hasPrefix(outer + "/") ? String(inner.dropFirst(outer.count + 1)) : nil
    }

    static func within(_ path: String, _ base: String) -> Bool { path == base || path.hasPrefix(base + "/") }

    /// What a session rooted at `root` may never show: the host's folder, unless the root is in the session's own
    /// worktree (the one readable part of it).
    static func deny(for root: String, chatId: String) -> [String] { within(root, hostHome + "/worktrees/" + chatId) ? [] : [hostHome] }

    /// `raw` inside `root` (canonical): no absolute path, `..` or control characters, the nearest existing ancestor
    /// resolved stays inside, and nothing of `deny` is reached.
    static func inside(_ root: String, _ raw: String, deny: [String] = []) throws -> (path: String, relative: String, exists: Bool) {
        let rel = raw.trimmingCharacters(in: CharacterSet(charactersIn: "/")).isEmpty ? "" : raw
        guard rel.utf8.count <= 4096, !rel.hasPrefix("/"), rel.rangeOfCharacter(from: .controlCharacters) == nil,
              !rel.split(separator: "/").contains("..") else {
            throw HostError("forbidden_path", "That path is outside this folder.")
        }
        var existing = rel.isEmpty ? root : root + "/" + rel.split(separator: "/").filter { $0 != "." }.joined(separator: "/")
        var missing: [String] = []
        while (try? FileManager.default.attributesOfItem(atPath: existing)) == nil {
            guard existing != root else { throw HostError("workspace_unavailable", "\(root) no longer exists.") }
            missing.insert((existing as NSString).lastPathComponent, at: 0)
            existing = (existing as NSString).deletingLastPathComponent
        }
        guard let real = realPath(existing) else { throw HostError("forbidden_path", "That path leads outside this folder (a link that cannot be resolved).") }
        let path = ([real] + missing).joined(separator: "/")
        guard within(path, root) else { throw HostError("forbidden_path", "That path leaves this folder.") }
        guard !deny.contains(where: { within(path, $0) }) else { throw HostError("forbidden_path", "That path belongs to the Adastrion host itself.") }
        return (path, rel, missing.isEmpty)
    }
}

extension CodeHost {
    static let maxRead = 2 * 1024 * 1024

    /// Core's file calls for a session: answered with `file`/`diff` chunks, then rpc.res. Only while App control is on
    /// here after a fresh look at Core's registrations, the folder and the session's folder are still the ones
    /// registered, and again just before the answer goes out.
    func files(_ method: String, id: String, session: Session, params: Frame, _ reply: @escaping (Result<Frame, HostError>) -> Void) {
        let workspaceId = session.meta.workspaceId, chatId = session.chatId
        let cwd = session.meta.cwd, cwdId = session.meta.cwdId, start = session.meta.startTree, startedAt = session.meta.startedAt, held = session.running
        let edits = session.meta.edits ?? EditHistory()
        let atlas = params["atlas"] as? Bool == true || session.meta.atlas
        Task.detached { [self] in
            do {
                try await sync()
                if let e = queue.sync(execute: { allowed(workspaceId, atlas: atlas) }) { throw e }
                try Folders.verify(cwd, id: cwdId)
                let began = Date()
                let (kind, body, result): (String, Data, Frame)
                if method.hasPrefix("files/import") || method.hasPrefix("files/export") {
                    (kind, body, result) = try Transfers().run(method, params, chat: chatId, cwd: cwd, root: cwdId ?? "") {
                        try queue.sync {
                            guard sessions[chatId] === session else { throw HostError("not_found", "Session ended.") }
                            if let e = allowed(workspaceId, atlas: atlas) { throw e }
                        }
                    }
                } else {
                    (kind, body, result) = try Self.answer(method, cwd: cwd, chatId: chatId, start: start, startedAt: startedAt, held: held, params: params, edits: edits)
                }
                // a slow read (a big diff, a slow disk) answers only if Core still has the grant on afterwards
                if Date().timeIntervalSince(began) > 1 { try await sync() }
                queue.async { [self] in
                    if let e = allowed(workspaceId, atlas: atlas) { return reply(.failure(e)) }
                    guard sessions[chatId] === session else { return reply(.failure(HostError("not_found", "This computer has no such session."))) }
                    do { try Folders.verify(cwd, id: cwdId) } catch { return reply(.failure(error as? HostError ?? HostError("workspace_unavailable", "\(error)"))) }
                    for chunk in Wire.chunks(body, head: ["type": kind, "id": id]) { channel.send(chunk, windowed: false) }
                    reply(.success(result))
                }
            } catch let e as HostError { queue.async { reply(.failure(e)) } }
            catch { queue.async { reply(.failure(HostError("unreadable", error.localizedDescription))) } }
        }
    }

    static func answer(_ method: String, cwd: String, chatId: String, start: String?, startedAt: Date, held: Bool, params: Frame, edits: EditHistory = EditHistory()) throws -> (String, Data, Frame) {
        let json = { (o: Any) throws -> Data in try JSONSerialization.data(withJSONObject: o) }
        let deny = Folders.deny(for: cwd, chatId: chatId)
        let inside = { try Folders.inside(cwd, params["path"] as? String ?? "", deny: deny) }
        switch method {
        case "files/get":
            let r = try inside()
            guard r.exists, let attrs = try? FileManager.default.attributesOfItem(atPath: r.path) else { throw HostError("not_found", "No such file or folder.") }
            if attrs[.type] as? FileAttributeType == .typeDirectory { return ("file", try json(list(r.path, try inside, deny: deny)), ["kind": "dir", "path": r.relative]) }
            guard attrs[.type] as? FileAttributeType == .typeRegular else { throw HostError("not_a_file", "That is not a regular file.") }
            let (data, size, links) = try read(r.path, again: inside)
            return ("file", data, ["kind": "file", "path": r.relative, "size": size, "mtime": Int(((attrs[.modificationDate] as? Date) ?? Date()).timeIntervalSince1970 * 1000),
                                   "binary": data.prefix(8000).contains(0), "truncated": size > data.count, "linked": links > 1])
        case "files/diff":
            let item = try inside()
            let rel = item.relative
            let page = params["page"] as? Int ?? 0
            guard !rel.isEmpty, page >= 0 else { throw HostError("bad_request","Name a file and a valid page.") }
            var out: Frame = ["path": rel, "page": 0, "pages": 1, "baseline": "none", "change": NSNull(), "by": NSNull(), "binary": false,
                              "tooLarge": false, "linked": false, "oldSize": NSNull(), "newSize": NSNull(), "cut": 0, "hunks": [Frame]()]
            if item.exists {
                let (_,size,links) = try read(item.path,again:inside)
                out["newSize"] = size
                out["linked"] = links > 1
                if size > 8 * 1024 * 1024 { out["tooLarge"] = true }
            }
            if let start, let now = Git.snapshot(cwd) {
                out["baseline"] = "start"
                if let size = Git.text(["cat-file","-s",start + ":./" + rel],cwd:cwd).flatMap(Int.init) {
                    out["oldSize"] = size
                    if size > 8 * 1024 * 1024 { out["tooLarge"] = true }
                }
                let status = Git.text(["--literal-pathspecs", "diff", "--name-status", "--no-renames", "--relative", start, now, "--", rel], cwd: cwd) ?? ""
                out["change"] = Self.change(status.first).map { $0 as Any } ?? NSNull()
                if out["change"] is String { out["by"] = edits.author(rel,cwd:cwd,chat:chatId,start:start) }
                if out["tooLarge"] as? Bool != true {
                    let diff = Git.run(["--literal-pathspecs","diff","--no-color","--no-ext-diff","--no-textconv","--no-renames","-U3","--relative",start,now,"--",rel],cwd:cwd)
                    guard diff.status == 0 else { throw HostError("unreadable","Git could not read this change.") }
                    let text = String(decoding:diff.out,as:UTF8.self)
                    out["binary"] = text.contains("\nBinary files ")
                    let pages = Git.pages(Git.hunks(text))
                    out["cut"] = text.split(separator:"\n").filter { $0.count > 16 * 1024 }.count
                    out["pages"] = pages.count
                    out["page"] = page
                    if pages.indices.contains(page) { out["hunks"] = pages[page] }
                }
            }
            guard page < (out["pages"] as? Int ?? 1) else { throw HostError("bad_request","No such diff page.") }
            return ("diff", try json(out), [:])
        case "files/changes":
            guard let start, let now = Git.snapshot(cwd) else { return ("diff", try json(["changes": NSNull()]), [:]) }
            let fields = (Git.text(["diff","-z","--name-status","--no-renames","--relative",start,now],cwd:cwd) ?? "").split(separator:"\0")
            let files: [Frame] = stride(from:0,to:min(40000,fields.count - 1),by:2).compactMap { i in
                guard let change = Self.change(fields[i].first) else { return nil }
                let path = String(fields[i+1])
                return ["path":path,"change":change,"by":edits.author(path,cwd:cwd,chat:chatId,start:start)]
            }
            let iso = ISO8601DateFormatter()
            let changes: Frame = ["held": held, "startedAt": iso.string(from: startedAt), "head": Git.text(["rev-parse", "HEAD"], cwd: cwd) as Any? ?? NSNull(),
                                  "indexTree": start, "complete": true, "files": files, "more": fields.count > 40_000, "opaqueTools": edits.opaque.sorted(), "problems": [String]()]
            return ("diff", try json(["changes": changes]), [:])
        default:
            throw HostError("unknown_method", "Unknown file call.")
        }
    }

    /// The folder's entries (the host's own folder left out), if it is still the folder the path names afterwards.
    static func list(_ path: String, _ again: () throws -> (path: String, relative: String, exists: Bool), deny: [String]) throws -> Frame {
        var before = stat(), after = stat()
        guard stat(path, &before) == 0, let names = try? FileManager.default.contentsOfDirectory(atPath: path) else { throw HostError("not_found", "No such folder.") }
        let now = try again()
        guard now.exists, now.path == path, stat(path, &after) == 0, after.st_dev == before.st_dev, after.st_ino == before.st_ino else {
            throw HostError("forbidden_path", "The folder changed while it was listed.")
        }
        let kept = names.filter { name in !deny.contains { Folders.within(path + "/" + name, $0) } }.sorted()
        let entries: [Frame] = kept.prefix(5000).map { name in
            let a = (try? FileManager.default.attributesOfItem(atPath: path + "/" + name)) ?? [:]
            let t = a[.type] as? FileAttributeType
            return ["name": name, "type": t == .typeDirectory ? "dir" : t == .typeSymbolicLink ? "symlink" : t == .typeRegular ? "file" : "other",
                    "size": (a[.size] as? NSNumber)?.intValue ?? 0,
                    "mtime": (a[.modificationDate] as? Date).map { Int($0.timeIntervalSince1970 * 1000) } as Any? ?? NSNull()]
        }
        return ["entries": entries, "more": max(0, kept.count - 5000)]
    }

    /// The first 2 MiB of the regular file at `path`, opened without following a link and checked to be the file the
    /// path names after a second resolution: its bytes, size and link count.
    static func read(_ path: String, again: () throws -> (path: String, relative: String, exists: Bool)) throws -> (Data, Int, Int) {
        let fd = open(path, O_RDONLY | O_NOFOLLOW | O_NONBLOCK)
        guard fd >= 0 else {
            throw errno == ELOOP ? HostError("forbidden_path", "The path changed into a link while it was opened.") : HostError("unreadable", "The file cannot be read.")
        }
        let handle = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
        var opened = stat(), now = stat()
        guard fstat(fd, &opened) == 0, (opened.st_mode & S_IFMT) == S_IFREG else { throw HostError("not_a_file", "That is not a regular file.") }
        let second = try again()
        guard second.exists, stat(second.path, &now) == 0, now.st_dev == opened.st_dev, now.st_ino == opened.st_ino else {
            throw HostError("forbidden_path", "The path changed while it was opened.")
        }
        return (handle.readData(ofLength: maxRead), Int(opened.st_size), Int(opened.st_nlink))
    }

    static func change(_ c: Character?) -> String? {
        switch c { case "A": "added"; case "M", "T": "modified"; case "D": "deleted"; default: nil }
    }
}
#endif
