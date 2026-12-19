// SPDX-License-Identifier: GPL-3.0-only
import Foundation

extension Record {
    public var healthLabel: String {
        switch text("state") {
        case "up":
            guard let ms = number("ms"), ms >= 0 else { return "Online" }
            return ms < 1000 ? "Online · \(ms) ms" : String(format: "Online · %.1f s", Double(ms) / 1000)
        case "down": return "Unavailable"
        case "timeout": return "Timed out"
        case "busy": return "Rate limited"
        case "invalid": return "Invalid reply"
        default: return "Unknown"
        }
    }

    /// Core emits one complete snapshot per data line. Comments are keepalives.
    static func healthEvent(_ line: String) throws -> Record? {
        guard line.hasPrefix("data:") else { return nil }
        return try Record(data: Data(line.dropFirst(5).utf8))
    }
}

extension CoreAPI {
    @MainActor public func watchModelHealth(_ receive: (Record) async -> Void) async {
        let path = "/api/models/health"
        while !Task.isCancelled {
            #if canImport(Darwin)
            do {
                var req = try request(path)
                req.setValue("text/event-stream", forHTTPHeaderField: "Accept")
                req.timeoutInterval = 45
                let (bytes, response) = try await session.bytes(for: req)
                defer { bytes.task.cancel() }
                guard let http = response as? HTTPURLResponse, http.statusCode == 200,
                      http.mimeType == "text/event-stream" else { throw CoreError("Live status unavailable.") }
                for try await line in bytes.lines {
                    try Task.checkCancellation()
                    if let data = try Record.healthEvent(line) { await receive(data) }
                }
            } catch { if Task.isCancelled { return } }
            #endif
            guard !Task.isCancelled else { return }
            let data = try? await call(path)
            guard !Task.isCancelled else { return }
            await receive(data ?? Record())
            do { try await Task.sleep(for: .seconds(Int.random(in: 55...65))) } catch { return }
        }
    }
}
