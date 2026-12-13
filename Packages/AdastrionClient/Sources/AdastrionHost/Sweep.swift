// SPDX-License-Identifier: GPL-3.0-only
#if os(macOS) || os(Linux)
import Foundation
#if canImport(Glibc)
import Glibc
#else
import Darwin
#endif

/// The processes of a session's Pi tree. Every process Pi starts inherits ADASTRION_HOST_SESSION=<chat id>, as the
/// companion marks its trees where it has no containment, so a stop finds them by that whatever they renamed themselves
/// to or whoever adopted them. A process can drop the marker, so a sweep that finds none proves only that none marked
/// is left: the host reports its cleanup unconfirmed, as the companion does without a scope or job.
enum Sweep {
    static let variable = "ADASTRION_HOST_SESSION"

    /// This user's live processes carrying `marker`, except this one and `keep`.
    static func marked(_ marker: String, except keep: pid_t? = nil) -> [pid_t] {
        let needle = Data("\0\(variable)=\(marker)\0".utf8)
        var buffer = [UInt8]()
        return pids().filter { pid in
            guard pid != getpid(), pid != keep, let env = environment(pid, &buffer) else { return false }
            return (Data([0]) + env + Data([0])).range(of: needle) != nil
        }
    }

    /// SIGKILLs the marked processes (except `keep`) until none is found or 3 s pass: whether none is left, how many died.
    static func sweep(_ marker: String, keep: pid_t? = nil) -> (empty: Bool, killed: Int) {
        let deadline = Date().addingTimeInterval(3)
        var killed = 0
        while true {
            let found = marked(marker, except: keep)
            if found.isEmpty { return (true, killed) }
            for pid in found where kill(pid, SIGKILL) == 0 { killed += 1 }
            if Date() > deadline { return (marked(marker, except: keep).isEmpty, killed) }
            usleep(20_000)
        }
    }

    #if os(Linux)
    static func pids() -> [pid_t] { ((try? FileManager.default.contentsOfDirectory(atPath: "/proc")) ?? []).compactMap { pid_t($0) } }

    /// /proc/<pid>/environ (unreadable for another user's process; empty for a zombie).
    static func environment(_ pid: pid_t, _ buffer: inout [UInt8]) -> Data? {
        guard let h = FileHandle(forReadingAtPath: "/proc/\(pid)/environ") else { return nil }
        defer { try? h.close() }
        return h.readDataToEndOfFile()
    }
    #else
    static func pids() -> [pid_t] {
        var mib: [Int32] = [CTL_KERN, KERN_PROC, KERN_PROC_UID, Int32(bitPattern: getuid())]
        var size = 0
        guard sysctl(&mib, 4, nil, &size, nil, 0) == 0 else { return [] }
        var procs = [kinfo_proc](repeating: kinfo_proc(), count: size / MemoryLayout<kinfo_proc>.stride + 16)
        size = procs.count * MemoryLayout<kinfo_proc>.stride
        guard sysctl(&mib, 4, &procs, &size, nil, 0) == 0 else { return [] }
        return procs.prefix(size / MemoryLayout<kinfo_proc>.stride).map { $0.kp_proc.p_pid }
    }

    /// KERN_PROCARGS2: argc, the executable's path, the arguments and the environment, NUL-separated.
    static func environment(_ pid: pid_t, _ buffer: inout [UInt8]) -> Data? {
        if buffer.isEmpty { buffer = [UInt8](repeating: 0, count: argmax) }
        var mib: [Int32] = [CTL_KERN, KERN_PROCARGS2, pid]
        var size = buffer.count
        guard sysctl(&mib, 3, &buffer, &size, nil, 0) == 0 else { return nil }
        return Data(buffer.prefix(size))
    }

    static let argmax: Int = {
        var mib: [Int32] = [CTL_KERN, KERN_ARGMAX]
        var value: Int32 = 0
        var size = MemoryLayout<Int32>.size
        return sysctl(&mib, 2, &value, &size, nil, 0) == 0 && value > 0 ? Int(value) : 1 << 20
    }()
    #endif
}
#endif
