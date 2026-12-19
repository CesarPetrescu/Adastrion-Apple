// SPDX-License-Identifier: GPL-3.0-only
import Foundation

/// Prompts whose delivery is unknown, by chat. Core recognises a resend by its clientId and payload,
/// so a retry posts the stored body unchanged, even after the run state (steer or follow-up) moved on.
public struct Outbox {
    private var sent: [String: (key: String, body: [String: Any], tries: Int)] = [:]
    public init() {}

    /// Chat → draft key of each send still owed a retry.
    public var pending: [String: String] { sent.mapValues(\.key) }

    /// The body to post for this draft: the one already tried while the draft is unchanged.
    public mutating func body(_ chat: String, key: String, build: () throws -> [String: Any]) rethrows -> [String: Any] {
        if let entry = sent[chat], entry.key == key { return entry.body }
        let body = try build()
        sent[chat] = (key, body, 0)
        return body
    }

    /// Seconds before an uncertain send retries by itself (2, 4, 8), or nil once those are spent.
    /// A reconnect still retries it after that.
    public mutating func backoff(_ chat: String, key: String) -> Int? {
        guard let entry = sent[chat], entry.key == key, entry.tries < 3 else { return nil }
        sent[chat]?.tries += 1
        return 2 << entry.tries
    }

    /// Drops the attempt of a chat that is gone.
    public mutating func forget(_ chat: String) { sent[chat] = nil }

    /// Forgets the attempt unless its outcome is unknown. True while a retry is owed.
    @discardableResult
    public mutating func settle(_ chat: String, key: String, error: Error?) -> Bool {
        guard sent[chat]?.key == key else { return false }
        if let error, Self.uncertain(error) { return true }
        sent[chat] = nil
        return false
    }

    /// Core saves nothing for a request it refuses (4xx). Any other failure may have reached it.
    public static func uncertain(_ error: Error) -> Bool {
        guard let refusal = error as? CoreError else { return true }
        return !(400..<500).contains(refusal.status)
    }
}

/// The device's network path as the chat socket needs it. A new usable path (back online, Wi-Fi to
/// cellular) bumps `generation`, so the socket reconnects at once instead of waiting out its backoff.
public struct Link: Equatable {
    public private(set) var online = true
    public private(set) var generation = 0
    private var path: String?
    public init() {}

    /// `interfaces`: the interface types the path uses, such as "wifi" or "cellular".
    public mutating func update(satisfied: Bool, interfaces: [String]) {
        let next = satisfied ? interfaces.sorted().joined(separator: "+") : ""
        if satisfied, let path, !online || path != next { generation += 1 }
        path = next
        online = satisfied
    }

    public func label(connected: Bool) -> String? {
        online ? (connected ? nil : "Reconnecting…") : "Offline"
    }
}
