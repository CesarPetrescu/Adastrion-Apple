// SPDX-License-Identifier: GPL-3.0-only
#if os(macOS) || os(Linux)
import Foundation
#if canImport(Glibc)
import Glibc
#else
import Darwin
#endif

/// A tiny HTTP/1.1 server on 127.0.0.1 for the Pi processes of this host: one request per connection, a body by
/// Content-Length, the response ended by closing the connection (so a model stream can be relayed as it arrives).
/// ponytail: blocking sockets, a thread per connection; Pi makes a handful of calls at a time.
final class Loopback {
    struct Request { let method: String; let path: String; let headers: [String: String]; let body: Data }
    let port: UInt16
    private let fd: Int32
    static let maxBody = 32 * 1024 * 1024

    init(handler: @escaping (Request, Reply) -> Void) throws {
        signal(SIGPIPE, SIG_IGN)
        #if canImport(Glibc)
        let fd = socket(AF_INET, Int32(SOCK_STREAM.rawValue), 0)
        #else
        let fd = socket(AF_INET, SOCK_STREAM, 0)
        #endif
        guard fd >= 0 else { throw HostError("loopback", "Could not open a local socket.") }
        var addr = sockaddr_in()
        #if !canImport(Glibc)
        addr.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
        #endif
        addr.sin_family = sa_family_t(AF_INET)
        addr.sin_addr.s_addr = inet_addr("127.0.0.1")
        addr.sin_port = 0
        let bound = withUnsafePointer(to: &addr) { $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { bind(fd, $0, socklen_t(MemoryLayout<sockaddr_in>.size)) } }
        guard bound == 0, listen(fd, 64) == 0 else { close(fd); throw HostError("loopback", "Could not listen on 127.0.0.1.") }
        var len = socklen_t(MemoryLayout<sockaddr_in>.size)
        _ = withUnsafeMutablePointer(to: &addr) { $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { getsockname(fd, $0, &len) } }
        port = UInt16(bigEndian: addr.sin_port)
        self.fd = fd
        Thread.detachNewThread {
            while true {
                let client = accept(fd, nil, nil)
                if client < 0 { if errno == EINTR { continue }; return }
                Thread.detachNewThread {
                    let reply = Reply(fd: client)
                    guard let req = Loopback.read(client) else { return reply.json(400, ["error": "bad_request", "message": "Malformed request."]) }
                    handler(req, reply)
                }
            }
        }
    }

    func stop() { shutdown(fd, Int32(SHUT_RDWR)); close(fd) }

    static func read(_ fd: Int32) -> Request? {
        var buffer = Data()
        var chunk = [UInt8](repeating: 0, count: 64 * 1024)
        var headEnd: Range<Data.Index>?
        while headEnd == nil {
            let n = recv(fd, &chunk, chunk.count, 0)
            if n <= 0 || buffer.count > 64 * 1024 { return nil }
            buffer.append(contentsOf: chunk[0..<n])
            headEnd = buffer.range(of: Data("\r\n\r\n".utf8))
        }
        let head = String(decoding: buffer[..<headEnd!.lowerBound], as: UTF8.self).components(separatedBy: "\r\n")
        let line = head[0].split(separator: " ")
        guard line.count >= 2 else { return nil }
        var headers: [String: String] = [:]
        for h in head.dropFirst() {
            guard let colon = h.firstIndex(of: ":") else { continue }
            headers[h[..<colon].lowercased()] = h[h.index(after: colon)...].trimmingCharacters(in: .whitespaces)
        }
        if headers["transfer-encoding"] != nil { return nil }
        let length = Int(headers["content-length"] ?? "0") ?? -1
        guard (0...maxBody).contains(length) else { return nil }
        var body = Data(buffer[headEnd!.upperBound...])
        while body.count < length {
            let n = recv(fd, &chunk, min(chunk.count, length - body.count), 0)
            if n <= 0 { return nil }
            body.append(contentsOf: chunk[0..<n])
        }
        return Request(method: String(line[0]), path: String(line[1].split(separator: "?", maxSplits: 1)[0]), headers: headers, body: body)
    }

    /// The response side of one connection. Every method may be called from any thread; the first `close` wins.
    final class Reply {
        private let fd: Int32
        private let lock = NSLock()
        private var open = true
        init(fd: Int32) { self.fd = fd }

        func head(_ status: Int, _ headers: [String: String]) {
            var text = "HTTP/1.1 \(status) \(status < 300 ? "OK" : "Error")\r\nConnection: close\r\n"
            for (k, v) in headers { text += "\(k): \(v)\r\n" }
            write(Data((text + "\r\n").utf8))
        }

        @discardableResult func write(_ data: Data) -> Bool {
            lock.lock(); defer { lock.unlock() }
            guard open else { return false }
            return data.withUnsafeBytes { raw in
                var sent = 0
                while sent < raw.count {
                    #if canImport(Glibc)
                    let n = send(fd, raw.baseAddress! + sent, raw.count - sent, Int32(MSG_NOSIGNAL))
                    #else
                    let n = send(fd, raw.baseAddress! + sent, raw.count - sent, 0)
                    #endif
                    if n <= 0 { return false }
                    sent += n
                }
                return true
            }
        }

        func json(_ status: Int, _ body: Any) {
            let data = (try? JSONSerialization.data(withJSONObject: body, options: [.fragmentsAllowed])) ?? Data("null".utf8)
            head(status, ["Content-Type": "application/json", "Content-Length": "\(data.count)"])
            write(data)
            close()
        }

        func close() {
            lock.lock(); defer { lock.unlock() }
            guard open else { return }
            open = false
            shutdown(fd, Int32(SHUT_RDWR))
            #if canImport(Glibc)
            Glibc.close(fd)
            #else
            Darwin.close(fd)
            #endif
        }
    }
}
#endif
