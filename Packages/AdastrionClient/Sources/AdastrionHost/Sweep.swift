// SPDX-License-Identifier: GPL-3.0-only
#if os(macOS) || os(Linux)
import Foundation
#if canImport(Glibc)
import Glibc
#else
import Darwin
#endif

/// The processes of one Pi engine's tree. Every process an engine starts inherits ADASTRION_HOST_SESSION=<the engine's
/// own marker> (a fresh one per launch, so a sweep for an engine that ended never touches the next one), as the
/// companion marks its trees where it has no containment: a stop finds them by that whatever they renamed themselves to
/// or whoever adopted them. A process can drop the marker, so a sweep that finds none proves only that none marked is
/// left: the host reports its cleanup unconfirmed, as the companion does without a scope or job.
enum Sweep {
    static let variable = "ADASTRION_HOST_SESSION"

    /// One look at a process's environment: its entries, nothing to look at (it ended, is a zombie or is another
    /// user's), or unreadable although it is there (the look is incomplete).
    enum Environment { case entries([Data]), skip, unreadable }
    /// How a process's environment is read (a test stands in one that cannot be).
    static var inspect: (pid_t, inout [UInt8]) -> Environment = { environment($0, &$1) }

    /// This user's live processes carrying `marker`, except this one and `keep`, and whether the look was complete
    /// (the process list, and every live process's environment, could be read). Only environment entries count; what
    /// an incomplete look did find is still returned.
    static func marked(_ marker: String, except keep: pid_t? = nil) -> (pids: [pid_t], complete: Bool) {
        let entry = Data("\(variable)=\(marker)".utf8)
        guard let all = pids() else { return ([], false) }
        var found: [pid_t] = [], complete = true
        var buffer = [UInt8]()
        for pid in all where pid != getpid() && pid != keep {
            switch inspect(pid, &buffer) {
            case .entries(let env): if env.contains(entry) { found.append(pid) }
            case .skip: continue
            case .unreadable: complete = false
            }
        }
        return (found, complete)
    }

    /// SIGKILLs the marked processes found (except `keep`) until a complete look finds none or 3 s pass: whether a
    /// complete look found none (an incomplete one never counts as empty), and how many were signalled.
    static func sweep(_ marker: String, keep: pid_t? = nil) -> (empty: Bool, killed: Int) {
        let deadline = Date().addingTimeInterval(3)
        var killed = 0
        while true {
            let look = marked(marker, except: keep)
            if look.complete && look.pids.isEmpty { return (true, killed) }
            for pid in look.pids where kill(pid, SIGKILL) == 0 { killed += 1 }
            if Date() > deadline {
                let last = marked(marker, except: keep)
                return (last.complete && last.pids.isEmpty, killed)
            }
            usleep(20_000)
        }
    }

    #if os(Linux)
    static func pids() -> [pid_t]? {
        guard let names = try? FileManager.default.contentsOfDirectory(atPath: "/proc") else { return nil }
        return names.compactMap { pid_t($0) }
    }

    /// /proc/<pid>/environ (a zombie's is empty). One whose /proc entry another user owns (another user's, or one that
    /// ran a setuid program) is not this host's to read.
    static func environment(_ pid: pid_t, _ buffer: inout [UInt8]) -> Environment {
        let fd = open("/proc/\(pid)/environ", O_RDONLY)
        if fd < 0 {
            var s = stat()
            if errno == ENOENT || errno == ESRCH || stat("/proc/\(pid)", &s) != 0 { return .skip }
            return s.st_uid == getuid() ? .unreadable : .skip
        }
        defer { close(fd) }
        if buffer.isEmpty { buffer = [UInt8](repeating: 0, count: 65536) }
        var data = Data()
        while true {
            let n = read(fd, &buffer, buffer.count)
            if n < 0 { return kill(pid, 0) == 0 ? .unreadable : .skip }
            if n == 0 { break }
            data.append(contentsOf: buffer[0..<n])
        }
        return .entries(data.split(separator: 0).map { Data($0) })
    }
    #else
    /// This user's processes, zombies left out (KERN_PROC_UID); nil when the list could not be read.
    static func pids() -> [pid_t]? {
        var mib: [Int32] = [CTL_KERN, KERN_PROC, KERN_PROC_UID, Int32(bitPattern: getuid())]
        for _ in 0..<3 { // the list can grow between the size and the read
            var size = 0
            guard sysctl(&mib, 4, nil, &size, nil, 0) == 0 else { return nil }
            var procs = [kinfo_proc](repeating: kinfo_proc(), count: size / MemoryLayout<kinfo_proc>.stride + 16)
            size = procs.count * MemoryLayout<kinfo_proc>.stride
            if sysctl(&mib, 4, &procs, &size, nil, 0) == 0 {
                return procs.prefix(size / MemoryLayout<kinfo_proc>.stride).filter { $0.kp_proc.p_stat != 5 /* SZOMB */ }.map { $0.kp_proc.p_pid }
            }
            if errno != ENOMEM { return nil }
        }
        return nil
    }

    /// KERN_PROCARGS2: argc, the executable's path and its padding, the arguments, then the environment, each
    /// NUL-terminated, an empty string after the last. Only the environment's entries are returned: an argument that
    /// looks like the marker is not one.
    static func environment(_ pid: pid_t, _ buffer: inout [UInt8]) -> Environment {
        if buffer.isEmpty { buffer = [UInt8](repeating: 0, count: argmax) }
        var mib: [Int32] = [CTL_KERN, KERN_PROCARGS2, pid]
        var size = buffer.count
        guard sysctl(&mib, 3, &buffer, &size, nil, 0) == 0 else { return kill(pid, 0) != 0 && errno == ESRCH ? .skip : .unreadable }
        guard size >= 4 else { return .unreadable }
        let b = buffer, argc = Int(b.withUnsafeBytes { $0.load(as: Int32.self) })
        var i = 4
        while i < size && b[i] != 0 { i += 1 } // the executable's path
        while i < size && b[i] == 0 { i += 1 } // its padding
        for _ in 0..<max(0, argc) {
            while i < size && b[i] != 0 { i += 1 }
            i += 1
        }
        var entries: [Data] = []
        while i < size && b[i] != 0 {
            let start = i
            while i < size && b[i] != 0 { i += 1 }
            entries.append(Data(b[start..<i]))
            i += 1
        }
        return .entries(entries)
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
