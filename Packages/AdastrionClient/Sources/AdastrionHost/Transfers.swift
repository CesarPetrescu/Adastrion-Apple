// SPDX-License-Identifier: GPL-3.0-only
#if os(macOS) || os(Linux)
import Foundation
#if canImport(Darwin)
import Darwin
import CryptoKit
#else
import Glibc
import Crypto
#endif

/// Each end has a separate, durable receipt, even when both chats use this Mac.
struct Transfers {
    private static let lock = NSLock()
    private static let limit = 1 << 30, chunk = 128 << 10
    private let invalid = HostError("bad_request", "Invalid handoff path, size, digest or offset.")
    private let conflict = HostError("conflict", "This handoff expired, changed, or has different bytes. Start a new transfer.")
    private let denied = HostError("forbidden_path", "Choose a regular file in this session's folder, without links.")
    var base = HostPaths.home.appendingPathComponent("file-transfers")
    private struct Receipt: Codable {
        let chat, root, path: String
        let date: Date
        let size: Int
        let sha256: String
        var cancelled = false, complete = false
        var expired: Bool { Date().timeIntervalSince(date) >= 8 * 86400 }
        var result: Frame { ["size": size, "sha256": sha256] }
    }

    private func reserve(_ size: Int) throws {
        let fm = FileManager.default
        _ = try HostPaths.directory(base)
        var count = 0, bytes = size
        for url in try fm.contentsOfDirectory(at: base, includingPropertiesForKeys: nil) {
            let file = url.appendingPathComponent("receipt")
            guard let r = try? JSONDecoder().decode(Receipt.self, from: Data(contentsOf: file)) else { continue }
            if r.expired { try? fm.removeItem(at: url.appendingPathComponent("bytes")); continue }
            if !r.cancelled && !r.complete { count += 1; bytes += r.size }
        }
        guard count < 100, bytes <= Self.limit * 10 else { throw HostError("workspace_unavailable", "Transfer storage is full.") }
    }

    private func copy(_ input: FileHandle, into output: FileHandle?) throws -> (Int, String) {
        try input.seek(toOffset: 0)
        var hash = SHA256(), size = 0
        while let data = try input.read(upToCount: Self.chunk), !data.isEmpty {
            size += data.count
            guard size <= Self.limit else { throw HostError("file_too_large", "Choose a file up to 1 GiB.") }
            hash.update(data: data)
            try output?.write(contentsOf: data)
        }
        try output?.synchronize()
        return (size, hash.finalize().map { String(format: "%02x", $0) }.joined())
    }

    /// Descend from a pinned directory and refuse links at every step.
    private func parent(_ root: String, _ path: String, create: Bool) throws -> (FileHandle, String) {
        let parts = path.components(separatedBy: "/")
        guard path.utf8.count <= 2048, !path.contains("\\"), !path.contains(":"),
              path.rangeOfCharacter(from: .controlCharacters) == nil,
              parts.allSatisfy({ !$0.isEmpty && !$0.hasPrefix(".") }) else { throw invalid }
        let flags = O_DIRECTORY | O_NOFOLLOW | O_RDONLY | O_CLOEXEC
        var fd = open(root, flags)
        guard fd >= 0 else { throw denied }
        for part in parts.dropLast() {
            if create && mkdirat(fd, part, 0o700) < 0 && errno != EEXIST { close(fd); throw denied }
            let next = openat(fd, part, flags)
            close(fd)
            guard next >= 0 else { throw denied }
            fd = next
        }
        return (FileHandle(fileDescriptor: fd, closeOnDealloc: true), parts.last!)
    }

    private func source(_ dir: FileHandle, _ name: String) throws -> FileHandle? {
        let fd = openat(dir.fileDescriptor, name, O_NOFOLLOW | O_NONBLOCK | O_RDONLY | O_CLOEXEC)
        if fd < 0 && errno == ENOENT { return nil }
        var s = stat()
        guard fd >= 0, fstat(fd, &s) == 0, s.st_mode & S_IFMT == S_IFREG, s.st_nlink == 1 else {
            if fd >= 0 { close(fd) }
            throw denied
        }
        return FileHandle(fileDescriptor: fd, closeOnDealloc: true)
    }

    func run(_ method: String, _ p: Frame, chat: String, cwd: String, root: String,
             authorize: () throws -> Void) throws -> (String, Data, Frame) {
        Self.lock.lock()
        defer { Self.lock.unlock() }
        try authorize()
        try Folders.verify(cwd, id: root)
        guard let id = p["id"] as? String, UUID(uuidString: id)?.uuidString.lowercased() == id else { throw invalid }
        let exporting = method.hasPrefix("files/export")
        let folder = base.appendingPathComponent(id + (exporting ? "-export" : "-import"))
        let data = folder.appendingPathComponent("bytes"), file = folder.appendingPathComponent("receipt")
        func save(_ r: Receipt) throws { try HostPaths.write(JSONEncoder().encode(r), to: file) }
        func result(_ f: Frame) -> (String, Data, Frame) { ("file", Data(), f) }
        var receipt: Receipt?
        if FileManager.default.fileExists(atPath: file.path) {
            let r = try JSONDecoder().decode(Receipt.self, from: Data(contentsOf: file))
            guard r.chat == chat, r.root == root else { throw denied }
            guard !r.expired, !r.cancelled || method == "files/import-cancel" else { throw conflict }
            receipt = r
        }
        if method == "files/export-read" {
            guard let r = receipt, let at = p["offset"] as? Int, (0...r.size).contains(at) else { throw invalid }
            let f = try FileHandle(forReadingFrom: data)
            try f.seek(toOffset: UInt64(at))
            return ("file", try f.read(upToCount: min(Self.chunk, r.size - at)) ?? Data(), [:])
        }
        guard let path = p["path"] as? String else { throw invalid }
        guard receipt == nil || receipt?.path == path else { throw conflict }
        _ = try Folders.inside(cwd, path, deny: Folders.deny(for: cwd, chatId: chat))
        if exporting {
            if let r = receipt { return result(r.result) }
            let (dir, name) = try parent(cwd, path, create: false)
            guard let input = try source(dir, name) else { throw HostError("not_found", "File not found.") }
            try reserve(Self.limit)
            _ = try HostPaths.directory(folder)
            try HostPaths.write(Data(), to: data)
            do {
                let (size, sha) = try copy(input, into: FileHandle(forWritingTo: data))
                try authorize()
                let r = Receipt(chat: chat, root: root, path: path, date: Date(), size: size, sha256: sha)
                try save(r)
                return result(r.result)
            } catch { try? FileManager.default.removeItem(at: data); throw error }
        }
        guard let size = p["size"] as? Int, (0...Self.limit).contains(size), let sha = p["sha256"] as? String,
              sha.utf8.count == 64, sha.allSatisfy({ "0123456789abcdef".contains($0) }) else { throw invalid }
        if receipt == nil {
            guard method == "files/import" else { throw conflict }
            let (dir, _) = try parent(cwd, path, create: true)
            try dir.close()
            try reserve(size)
            _ = try HostPaths.directory(folder)
            try HostPaths.write(Data(), to: data)
            let r = Receipt(chat: chat, root: root, path: path, date: Date(), size: size, sha256: sha)
            try save(r)
            receipt = r
        }
        guard var r = receipt, r.size == size, r.sha256 == sha else { throw conflict }
        if method == "files/import-cancel" {
            if !r.complete && !r.cancelled { r.cancelled = true; try save(r); try? FileManager.default.removeItem(at: data) }
            return result(["complete": r.complete])
        }
        if r.complete { return result(["offset": size, "sha256": sha, "size": size]) }
        let f = try FileHandle(forUpdating: data)
        let offset = Int(try f.seekToEnd())
        if method == "files/import" { return result(["offset": offset]) }
        if method == "files/import-write" {
            guard let at = p["offset"] as? Int, at >= 0, at <= offset, let encoded = p["data"] as? String,
                  encoded.utf8.count <= (Self.chunk + 2) / 3 * 4, let chunk = Data(base64Encoded: encoded),
                  !chunk.isEmpty, chunk.count <= Self.chunk, at + chunk.count <= size else { throw invalid }
            if at == offset { try f.write(contentsOf: chunk); try f.synchronize() }
            else {
                try f.seek(toOffset: UInt64(at))
                guard try f.read(upToCount: chunk.count) == chunk else { throw conflict }
            }
            return result(["offset": at + chunk.count])
        }
        guard method == "files/import-commit", offset == size, try copy(f, into: nil) == (size, sha) else { throw conflict }
        try authorize()
        let (dir, name) = try parent(cwd, path, create: false)
        if let existing = try source(dir, name) {
            guard try copy(existing, into: nil) == (size, sha) else { throw HostError("exists", "The destination already contains a different file.") }
        } else {
            // Publish on the destination volume without replacing any concurrent writer.
            let temp = ".adastrion-" + UUID().uuidString
            let d = dir.fileDescriptor
            let fd = openat(d, temp, O_CREAT | O_EXCL | O_WRONLY | O_CLOEXEC | O_NOFOLLOW, 0o600)
            guard fd >= 0 else { throw denied }
            defer { unlinkat(d, temp, 0) }
            let out = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
            guard try copy(f, into: out) == (size, sha) else { throw conflict }
            try authorize()
            try Folders.verify(cwd, id: root)
            let (current, _) = try parent(cwd, path, create: false)
            var one = stat(), two = stat()
            guard fstat(d, &one) == 0, fstat(current.fileDescriptor, &two) == 0, one.st_ino == two.st_ino, one.st_dev == two.st_dev,
                  linkat(d, temp, d, name, 0) == 0 else { throw denied }
            _ = fsync(d)
        }
        r.complete = true
        try save(r)
        try? FileManager.default.removeItem(at: data)
        return result(r.result)
    }
}
#endif
