// SPDX-License-Identifier: GPL-3.0-only
import Foundation

public struct WatchPairing {
    public let code: String
    public init(_ text:String) throws {
        let c = text.uppercased().filter { !$0.isWhitespace && $0 != "-" }
        guard c.count == 8, c.allSatisfy({ "BCDFGHJKLMNPQRSTVWXZ".contains($0) }) else {
            throw CoreError("Enter the eight letters on your watch.")
        }
        code = String(c.prefix(4))+"-"+String(c.suffix(4))
    }
    public var lookup: Change { Change("/api/watch/lookup","POST",["code":code]) }
    public func decide(approve:Bool,confirmed:Bool) throws -> Change {
        guard !approve || confirmed else { throw CoreError("Check that the code matches your watch.") }
        return Change(approve ? "/api/watch/approve" : "/api/watch/deny","POST",["code":code])
    }
    public static func remove(_ id:String) throws -> Change {
        guard UUID(uuidString:id) != nil else { throw CoreError("Select a signed-in watch.") }
        return Change("/api/watch/sessions/"+id,"DELETE")
    }
}
