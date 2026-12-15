// SPDX-License-Identifier: GPL-3.0-only
import Foundation

/// One frame of Core's device channel: a JSON object `{v, type, ...}`. Unknown extra fields are kept, as Core allows.
public typealias Frame = [String: Any]

public enum Wire {
    /// The protocol range this host speaks (Core speaks N and N-1).
    public static let protocolVersion = 1
    /// Companion frames stay at or below 512 KiB.
    public static let maxFrameBytes = 512 * 1024
    /// Raw bytes per base64 chunk of a file, diff or snapshot body.
    public static let maxChunkBytes = 320 * 1024
    /// Close codes of the channel.
    public enum Close {
        public static let revoked = 4001, replaced = 4002, updateRequired = 4003, featureDisabled = 4004, tokenExpired = 4005
    }
    /// Frames Core may send a companion; anything else is refused.
    static let fromCore: Set<String> = ["hello.ack", "update_required", "error", "replicate.ack", "session.resume", "flow",
        "rpc.req", "rpc.res", "prompt.ack", "command", "answer", "stop", "controller", "release", "reconfigure",
        "core_restarting", "auth.ack", "update.hold"]
    static let ids = try! NSRegularExpression(pattern: "^[A-Za-z0-9][A-Za-z0-9_.:-]{0,127}$")

    public struct Refused: Error, Equatable { public let reason: String }

    /// Parses one frame from Core and checks its envelope: size, JSON object, a known type, the negotiated version
    /// (hello.ack, update_required and error are readable at any version) and a well-formed chatId when present.
    public static func decode(_ text: String, negotiated: Int? = nil) throws -> Frame {
        guard text.utf8.count <= maxFrameBytes else { throw Refused(reason: "frame_too_large") }
        guard let frame = (try? JSONSerialization.jsonObject(with: Data(text.utf8))) as? Frame else { throw Refused(reason: "bad_json") }
        guard let type = frame["type"] as? String, fromCore.contains(type) else { throw Refused(reason: "unknown_type") }
        guard let v = frame["v"] as? Int, v >= 1 else { throw Refused(reason: "unsupported_protocol") }
        if !["hello.ack", "update_required", "error"].contains(type), v != (negotiated ?? protocolVersion) {
            throw Refused(reason: "unsupported_protocol")
        }
        if let chat = frame["chatId"], !validId(chat as? String) { throw Refused(reason: "bad_frame") }
        return frame
    }

    /// Serializes a frame at the negotiated version; refuses one over the frame limit.
    public static func encode(_ frame: Frame, negotiated: Int = protocolVersion) throws -> String {
        var frame = frame
        frame["v"] = negotiated
        let data = try JSONSerialization.data(withJSONObject: frame, options: [.sortedKeys, .withoutEscapingSlashes])
        guard data.count <= maxFrameBytes else { throw Refused(reason: "frame_too_large") }
        return String(decoding: data, as: UTF8.self)
    }

    public static func validId(_ s: String?) -> Bool {
        guard let s else { return false }
        return ids.firstMatch(in: s, range: NSRange(s.startIndex..., in: s)) != nil
    }

    /// A body as base64 chunks: `{index, last, data}` merged into `head`. Empty input is one empty chunk.
    public static func chunks(_ body: Data, head: Frame, max: Int = maxChunkBytes) -> [Frame] {
        let parts = body.isEmpty ? [Data()] : stride(from: 0, to: body.count, by: max).map { body.subdata(in: $0..<Swift.min($0 + max, body.count)) }
        return parts.enumerated().map { i, part in
            head.merging(["index": i, "last": i == parts.count - 1, "data": part.base64EncodedString()]) { $1 }
        }
    }
}

/// FoundationNetworking on Linux may deliver a large WebSocket JSON message in curl-sized parts.
/// Keep bytes until a single complete envelope decodes. Apple platforms require one complete message.
struct FrameReader {
    private var bytes = Data()
    private(set) var pieces = 0
    private(set) var token = 0

    mutating func accept(_ data:Data, negotiated:Int?, partial:Bool) throws -> Frame? {
        guard !data.isEmpty, data.count <= Wire.maxFrameBytes - bytes.count, pieces < 512 else {
            throw Wire.Refused(reason:"frame_too_large")
        }
        bytes.append(data)
        pieces += 1
        let buffered = partial && bytes.first == 123 && bytes.count < Wire.maxFrameBytes
        if buffered && bytes.last != 125 { return nil }
        guard let text = String(data:bytes,encoding:.utf8) else { throw Wire.Refused(reason:"bad_json") }
        do {
            let frame = try Wire.decode(text,negotiated:negotiated)
            bytes = Data()
            pieces = 0
            token += 1
            return frame
        } catch let failure as Wire.Refused where buffered && failure.reason == "bad_json" {
            return nil
        }
    }
}
