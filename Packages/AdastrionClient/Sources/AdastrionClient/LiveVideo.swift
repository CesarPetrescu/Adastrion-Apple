// SPDX-License-Identifier: GPL-3.0-only
import Foundation

/// A call Core offers this account, chosen before it starts. Fields missing from an older server leave only the 1.1 call.
public struct LiveMode: Hashable, Identifiable, Sendable {
    public let live12: Bool
    /// The offer carries a video section. Nothing is captured until the person shares.
    public let video: Bool
    public var id: Self { self }
    public var title: String {
        video ? "Live 1.2 with camera and screen" : live12 ? "Live voice 1.2" : "Live voice"
    }
    public var symbol: String { video ? "video" : "waveform" }

    /// The 1.1 default comes first.
    public static func offered(_ status: Record) -> [LiveMode] {
        let conversation = status.object("conversation")
        guard conversation.flag("enabled") else { return [] }
        let voice = LiveMode(live12: false, video: false)
        guard conversation.flag("live12") else { return [voice] }
        return [voice, LiveMode(live12: true, video: conversation.flag("video"))]
    }
}

/// The media sections of an offer or answer, read by whole lines. Nothing is ever rewritten.
struct SDP {
    struct Media {
        let kind: String
        let port: Int
        let formats: Set<String>
        fileprivate(set) var lines: [Substring] = []

        var mid: String? { lines.first { $0.hasPrefix("a=mid:") }.map { String($0.dropFirst(6)) } }
        /// RFC 8866: a section that names no direction both sends and receives.
        fileprivate(set) var direction = "sendrecv"
        var h264: Set<String> {
            Set(lines.compactMap { line in
                guard line.hasPrefix("a=rtpmap:") else { return nil }
                let parts = line.dropFirst(9).split(separator: " ")
                guard parts.count == 2, parts[1].uppercased() == "H264/90000", formats.contains(String(parts[0])) else { return nil }
                return String(parts[0])
            })
        }
    }
    private(set) var media: [Media] = []

    init?(_ text: String) {
        // Swift can treat CRLF as a single character. Check whole SDP lines on every platform.
        let lines = text.split(whereSeparator: \.isNewline)
        guard lines.first == "v=0" else { return nil }
        let directions = ["a=sendrecv", "a=sendonly", "a=recvonly", "a=inactive"]
        var session = "sendrecv"
        for line in lines {
            if line.hasPrefix("m=") {
                let parts = line.dropFirst(2).split(separator: " ")
                guard parts.count > 3, let port = Int(parts[1].prefix { $0 != "/" }) else { return nil }
                media.append(Media(kind: String(parts[0]), port: port, formats: Set(parts.dropFirst(3).map(String.init))))
                media[media.count - 1].direction = session
            } else if directions.contains(String(line)) {
                if media.isEmpty { session = String(line.dropFirst(2)) }
                else { media[media.count - 1].direction = String(line.dropFirst(2)) }
            } else if !media.isEmpty {
                media[media.count - 1].lines.append(line)
            }
        }
    }

    /// Our own offer: audio, and either no video or one send-only H.264 section.
    func offers(video: Bool) -> Bool {
        let sections = media.filter { $0.kind == "video" }
        guard media.contains(where: { $0.kind == "audio" && $0.port != 0 }) else { return false }
        guard video else { return sections.isEmpty }
        return sections.count == 1 && sections[0].port != 0 && sections[0].direction == "sendonly" && !sections[0].h264.isEmpty
    }

    /// Whether this answer takes the offered video. Nil when it is not a valid answer to the offer.
    func takesVideo(from offer: SDP) -> Bool? {
        // RFC 3264: an answer keeps every offered section, in order.
        guard media.map(\.kind) == offer.media.map(\.kind), media.map(\.mid) == offer.media.map(\.mid),
              media.contains(where: { $0.kind == "audio" && $0.port != 0 }) else { return nil }
        guard let index = media.firstIndex(where: { $0.kind == "video" }) else { return false }
        let video = media[index]
        if video.port == 0 || video.direction == "inactive" { return false }
        // Only Live may receive: a section that could send video here is not one we asked for.
        guard video.direction == "recvonly", !video.h264.isDisjoint(with: offer.media[index].h264) else { return nil }
        return true
    }
}

/// The only events read from the media channel. Captions and actions come from Core alone.
public enum LiveEvent: Equatable, Sendable {
    case started
    case appended(String)

    public init?(_ data: Data) {
        guard data.count <= 256 * 1024, let event = try? Record(data: data) else { return nil }
        switch event.text("type") {
        case "session.started": self = .started
        case "session.thinking.appended": self = .appended(event.text("client_event_id"))
        default: return nil
        }
    }
}

/// What the person shares: one view at a time, always started by a tap.
/// Each start is a new attempt, so a late permission or camera callback can tell it was overtaken.
public struct LiveShare {
    public enum Source: Sendable { case camera, screen }
    public private(set) var source: Source?
    public private(set) var live = false
    public private(set) var attempt = 0
    /// Video is leaving the phone. A local preview alone does not show that.
    public private(set) var flowing = false
    private var unconfirmed: String?
    private var sent: Int64?
    private var quiet = 0
    public init() {}

    public mutating func begin(_ source: Source) -> Int? {
        guard self.source == nil else { return nil }
        self.source = source
        attempt += 1
        return attempt
    }
    public func holds(_ attempt: Int) -> Bool { source != nil && attempt == self.attempt }
    public mutating func goLive(_ attempt: Int) -> Bool {
        guard holds(attempt) else { return false }
        live = true
        return true
    }
    /// Returns whether anything had been shared.
    public mutating func stop() -> Bool {
        defer { source = nil; live = false; flowing = false; sent = nil; quiet = 0; attempt += 1 }
        return live
    }

    /// Bytes sent so far, read twice a second. False when video has not left the phone for 12 seconds.
    public mutating func measured(_ bytes: Int64, _ attempt: Int) -> Bool {
        guard live, holds(attempt) else { return true }
        defer { sent = bytes }
        if let sent, bytes > sent { flowing = true; quiet = 0; return true }
        quiet += 1
        if quiet >= 8 { flowing = false }
        return quiet < 24
    }

    /// Context for the model about the current view. It grants nothing.
    public mutating func notice(id: String = UUID().uuidString.lowercased()) -> Data? {
        unconfirmed = id
        return try? JSONSerialization.data(withJSONObject: [
            "type": "session.thinking.append", "event_id": id, "delegation_id": NSNull(),
            "content": live ? "Sharing is active. Refer to the latest frames." : "Sharing stopped. There is no live view now."
        ])
    }
    public mutating func confirm(_ id: String) { if id == unconfirmed { unconfirmed = nil } }

    public func label(muted: Bool) -> String {
        guard let source else { return "" }
        let name = source == .camera ? "Camera on" : "Sharing this app"
        let text = !live ? (source == .camera ? "Starting camera…" : "Waiting to share this app…")
            : flowing ? name + (unconfirmed == nil ? " · Live is receiving video" : " · Sending video")
            : name + (quiet >= 8 ? " · Video interrupted" : " · Connecting video…")
        return muted ? "Mic muted · " + text : text
    }

    /// A frame size that keeps the shape and fits the 720p budget every H.264 level offered here allows.
    public static func fit(width: Int, height: Int) -> (width: Int, height: Int) {
        let scale = min(1, (880_000 / Double(max(1, width * height))).squareRoot())
        return (max(2, Int(Double(width) * scale) & ~1), max(2, Int(Double(height) * scale) & ~1))
    }
}
