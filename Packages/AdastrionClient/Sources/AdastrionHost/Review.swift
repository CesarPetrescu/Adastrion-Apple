// SPDX-License-Identifier: GPL-3.0-only
#if os(macOS) || os(Linux)
import Foundation

/// Evidence for tools with named, local destinations. Unknown tools and unobserved edits stay uncertain.
struct EditHistory: Codable {
    struct Write: Codable {
        var before: String
        var after: String
        var mixed: Bool
    }
    var files: [String:Write] = [:]
    var opaque: Set<String> = []

    static func fingerprint(_ name: String, cwd: String, chat: String) -> String? {
        let deny = Folders.deny(for:cwd,chatId:chat)
        func resolve() throws -> (path:String,relative:String,exists:Bool) { try Folders.inside(cwd,name,deny:deny) }
        guard !name.isEmpty, let item = try? resolve(), item.path == cwd + "/" + name else { return nil }
        if !item.exists { return "-" }
        guard let (data, size, links) = try? CodeHost.read(item.path,again:resolve), data.count == size, links == 1 else { return nil }
        return sha256Hex(data)
    }
    mutating func record(_ file:String, before:String, after:String) {
        guard before != after, files.count < 2000 || files[file] != nil else { return }
        let previous = files[file]
        files[file] = Write(before:previous?.before ?? before, after:after, mixed:previous.map { $0.mixed || $0.after != before } ?? false)
    }
    func author(_ file:String,cwd:String,chat:String,start:String) -> String {
        guard let edit = files[file], let now = Self.fingerprint(file,cwd:cwd,chat:chat) else { return "uncertain" }
        if edit.mixed || now != edit.after { return "mixed" }
        let key = start + ":./" + file
        if let n = Git.text(["cat-file","-s",key],cwd:cwd).flatMap(Int.init) {
            guard n <= CodeHost.maxRead else { return "uncertain" }
            let old = Git.run(["cat-file","blob",key],cwd:cwd)
            guard old.status == 0 else { return "uncertain" }
            return sha256Hex(old.out) == edit.before ? "agent" : "mixed"
        }
        return edit.before == "-" ? "agent" : "uncertain"
    }
}

extension Git {
    /// Keep a long hunk readable across pages, adjusting the two line counters independently.
    static func pages(_ hunks:[Frame], budget:Int = 128 * 1024) -> [[Frame]] {
        var result: [[Frame]] = [], page: [Frame] = [], cost = 0
        for h in hunks {
            var old = h["oldStart"] as? Int ?? 0, new = h["newStart"] as? Int ?? 0
            var lines: [String] = [], left = 0, right = 0
            func flush() {
                guard !lines.isEmpty else { return }
                page.append(["oldStart":old, "newStart":new, "oldLines":left, "newLines":right,"lines":lines])
                old += left; new += right; lines = []; left = 0; right = 0
            }
            cost += 96
            for line in h["lines"] as? [String] ?? [] {
                let bytes = line.utf8.count + 4
                if cost + bytes > budget && (!page.isEmpty || !lines.isEmpty) {
                    flush()
                    result.append(page); page = []; cost = 96
                }
                lines.append(line)
                cost += bytes
                if line.first == "-" || line.first == " " { left += 1 }
                if line.first == "+" || line.first == " " { right += 1 }
            }
            flush()
        }
        if !page.isEmpty || result.isEmpty { result.append(page) }
        return result
    }
}
#endif
