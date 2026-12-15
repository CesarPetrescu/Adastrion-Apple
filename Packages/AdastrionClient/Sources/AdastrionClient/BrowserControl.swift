// SPDX-License-Identifier: GPL-3.0-only
import Foundation

/// A lease belongs to one socket. A new connection always starts as a viewer.
public struct BrowserControl {
    public let chat: String
    public let browser: String
    public private(set) var lease = ""
    public private(set) var mine = false
    public private(set) var paused = false
    public private(set) var pending = false
    public init(chat: String, browser: String) { self.chat = chat; self.browser = browser }
    public var available: Bool { !pending && (lease.isEmpty || mine) }
    public var acceptsInput: Bool { mine && !pending }
    public var status: String {
        if pending { return "Waiting for confirmation…" }
        if mine { return "You control this browser" }
        if paused { return "The agent is waiting for you" }
        return lease.isEmpty ? "Watching" : "Another viewer has control"
    }
    public var button: String { mine ? "Return control" : paused ? "Resume" : "Request control" }
    public func message(_ command:String) -> [String:Any] {
        ["type":"browser."+command,"chatId":chat,"browserId":browser]
    }
    public mutating func request() -> [String:Any]? {
        guard available else { return nil }
        pending = true
        var command = message("control")
        command["action"] = mine || paused ? "return" : "take"
        return command
    }
    public mutating func receive(_ frame:Record) {
        guard frame.text("chatId") == chat else { return }
        if frame.text("type") == "error", !frame.text("action").isEmpty { pending = false; return }
        guard frame.text("type") == "browser.control" else { return }
        let next = frame.text("leaseId")
        let own = !next.isEmpty && frame.text("browserId","chrome") == browser && !frame.text("expiresAt").isEmpty
        if own || (mine && next != lease) || (paused && next.isEmpty) { pending = false }
        mine = own || (mine && next == lease)
        lease = next
        paused = lease.isEmpty && frame.flag("paused") && frame.text("browserId",browser) == browser
    }
    public func input(_ data:[String:Any]) -> [String:Any]? {
        guard acceptsInput else { return nil }
        var packet = message("input")
        packet["input"] = data
        return packet
    }
    public static func pointer(x:Double,y:Double,width:Double,height:Double,scroll:Double = 0) -> [[String:Any]] {
        guard (0...1).contains(x), (0...1).contains(y), width > 0, height > 0, width <= 32768, height <= 32768 else { return [] }
        var point: [String:Any] = ["kind":"mouse","x":min(x * width,width-1),"y":min(y * height,height-1)]
        if scroll != 0 {
            point["type"] = "mouseWheel"; point["deltaX"] = 0; point["deltaY"] = scroll
            return [point]
        }
        point["button"] = "left"; point["clickCount"] = 1
        return ["mousePressed","mouseReleased"].map { action in var input = point; input["type"] = action; return input }
    }
}
