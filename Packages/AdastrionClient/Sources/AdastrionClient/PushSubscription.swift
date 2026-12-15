// SPDX-License-Identifier: GPL-3.0-only
import Foundation

/// A registration identifies this sign-in only. Notification bodies never carry account names or messages.
public struct PushSubscription {
    public let installation: String
    public init(_ id:String) throws {
        guard UUID(uuidString:id) != nil else { throw CoreError("Enable alerts again.") }
        installation = id.lowercased()
    }
    public func enable(token:Data) throws -> Change {
        guard (16...256).contains(token.count) else { throw CoreError("Unexpected device registration.") }
        let bytes = token.map { String(format:"%02x",$0) }.joined()
        return Change("/api/push/apple","PUT",["installation":installation,"token":bytes])
    }
    public var disable:Change { Change("/api/push/apple","DELETE",["installation":installation]) }
    public func target(_ payload:[AnyHashable:Any]) -> String? {
        guard payload["installation"] as? String == installation else { return nil }
        guard let id = payload["chat"] as? String, UUID(uuidString:id) != nil else { return "inbox" }
        return id
    }
}
