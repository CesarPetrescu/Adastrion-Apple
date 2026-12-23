// SPDX-License-Identifier: GPL-3.0-only
import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

extension CoreAPI {
    public func liveVoiceSocket() throws -> URLSessionWebSocketTask {
        let task = session.webSocketTask(with: try request("/api/voice/conversation", socket: true))
        task.maximumMessageSize = 256 * 1024
        return task
    }
}

/// Only Core's authenticated connection can enable the microphone or offer an action.
public struct LiveVoice {
    public private(set) var ready = false
    public private(set) var muted = false
    public private(set) var caption = ""
    public private(set) var heard = ""
    public private(set) var notice = ""
    public private(set) var proposal: Record?
    public private(set) var result = ""
    public private(set) var receipt = ""
    public private(set) var interrupted = false
    /// Core and the answer both accepted the offered video. Only a 1.2 call can have it.
    public private(set) var video = false
    private var answered = false
    private var offered: SDP?
    private var takesVideo = false
    /// A 1.1 voice call.
    public init() {}
    /// A 1.2 call, whose answer is checked against this offer.
    public init(offer: String, video: Bool) throws {
        guard let sdp = SDP(offer), sdp.offers(video: video) else { throw CoreError("Could not prepare a voice offer.") }
        offered = sdp
    }

    public static func start(chat: String, offer: String, live12: Bool = false, video: Bool = false) -> [String: Any] {
        var fields: [String: Any] = ["type": "start", "protocol": live12 ? "live-1.2" : "live-1.1", "chatId": chat, "sdp": offer]
        if live12 && video { fields["video"] = true }
        return fields
    }
    public mutating func receive(_ frame: Record) throws {
        switch frame.text("type") {
        case "error": throw CoreError(frame.text("message", "The call ended."))
        case "answer":
            if let offered {
                guard !answered, let accepted = SDP(frame.text("sdp"))?.takesVideo(from: offered) else {
                    throw CoreError("Invalid voice connection.")
                }
                takesVideo = accepted
                answered = true
                return
            }
            // Swift can treat CRLF as a single character. Check whole SDP lines on every platform.
            let lines = frame.text("sdp").split(whereSeparator: \.isNewline)
            guard !answered, lines.first == "v=0", lines.contains(where: { $0.hasPrefix("m=audio ") }),
                  !lines.contains(where: { $0.hasPrefix("m=video ") }) else {
                throw CoreError("Invalid voice connection.")
            }
            answered = true
        case "ready":
            guard answered, !ready else { throw CoreError("Voice connection out of order.") }
            ready = true
            video = takesVideo && frame.flag("video")
        default:
            guard ready else { return }
            switch frame.text("type") {
            case "caption":
                if frame.text("role") == "user" { heard = frame.text("text"); resume() }
                if frame.text("role") == "assistant", !interrupted { caption = frame.text("text") }
            case "proposal": proposal = frame.id.isEmpty ? nil : frame
            case "result": result = frame.text("text"); receipt = frame.text("receipt")
            case "notice": notice = frame.text("message")
            case "work": notice = "Work · " + frame.text("state")
            default: break
            }
        }
    }
    public mutating func interrupt() -> [String: Any]? {
        guard ready, !interrupted else { return nil }
        interrupted = true
        proposal = nil
        caption = ""
        return ["type": "interrupt"]
    }
    public mutating func resume() { interrupted = false }
    public mutating func toggleMute() -> [String: Any]? {
        guard ready else { return nil }
        muted.toggle()
        if muted { proposal = nil }
        return ["type": "mute", "muted": muted]
    }
    public mutating func decide(_ id: String, accept: Bool) -> [String: Any]? {
        guard ready, proposal?.id == id, !accept || !muted else { return nil }
        proposal = nil
        return ["type": "decide", "id": id, "accept": accept]
    }
    public mutating func acknowledge() -> [String: Any]? {
        guard !receipt.isEmpty else { return nil }
        defer { receipt = ""; result = "" }
        return ["type": "ack", "receipt": receipt]
    }
}
