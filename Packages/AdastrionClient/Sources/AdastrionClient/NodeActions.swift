// SPDX-License-Identifier: GPL-3.0-only
import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

/// Admin → Sandboxes: what a node can do in its state, and moving a chat's sandbox to another node. Node writes have no
/// revision on the server; each action is offered only in the state that allows it and the server checks it again.
public enum NodeAction: String, CaseIterable {
    case cap, drain, endDrain = "end-drain", disable, activate, confirmPowerOff = "confirm-power-off"

    public static let powerOffText = "I confirm this VM is powered off."

    public var title: String {
        switch self {
        case .cap: "Change cap"
        case .drain: "Drain"
        case .endDrain: "End drain"
        case .disable: "Turn off"
        case .activate: "Turn on"
        case .confirmPowerOff: "Confirm powered off"
        }
    }

    public static func name(_ node: Record) -> String { node.text("id") == "local" ? "Core" : node.text("id") }

    /// Not registered, Drained, Off, or the state's own word.
    public static func status(_ node: Record) -> String {
        let state = node.text("state")
        if node.text("id") != "local" && !node.flag("relayRegistered") { return "Not registered" }
        if state == "draining" && node.flag("drained") { return "Drained" }
        if state == "disabled" { return "Off" }
        return state.prefix(1).uppercased() + state.dropFirst()
    }

    public static func available(_ node: Record) -> [NodeAction] {
        let state = node.text("state")
        if node.text("id") == "local" { return state == "active" ? [.cap] : [] }
        guard node.flag("relayRegistered") else { return [] }
        switch state {
        case "active": return [.cap, .drain]
        case "disabled": return [.activate]
        case "draining": return node.flag("drained") ? [.endDrain, .disable] : [.endDrain]
        case "down": return node.text("generation").isEmpty ? [] : [.confirmPowerOff]
        default: return []
        }
    }

    /// Free slots: the node's cap (or the server's) less what runs and starts there.
    public static func free(_ node: Record, serverCap: Int) -> Int {
        max(0, (node.number("cap") ?? serverCap) - (node.number("running") ?? 0) - (node.number("starting") ?? 0))
    }

    /// Where a chat's sandbox can go: an active node with room, not the one it runs on.
    public static func targets(_ nodes: [Record], for chat: Record, serverCap: Int) -> [Record] {
        nodes.filter { n in
            n.text("state") == "active" && (n.text("id") == "local" || n.flag("relayRegistered"))
                && (chat.text("state") == "stopped" || n.text("id") != chat.text("node", "local")) && free(n, serverCap: serverCap) > 0
        }
    }

    /// `cap`: nil for the server's cap. `force`: a drain moves running chats now. `confirmed`: the power-off sentence was ticked.
    public func change(for node: Record, cap: Int? = nil, force: Bool = false, confirmed: Bool = false) throws -> Change {
        let id = node.text("id")
        guard Self.available(node).contains(self), id.range(of: "^[a-z0-9][a-z0-9-]{0,62}$", options: .regularExpression) != nil else {
            throw CoreError("That action is no longer available.")
        }
        let path = "/api/admin/sandbox-nodes/" + id
        switch self {
        case .cap:
            if let cap, !(1...8192).contains(cap) { throw CoreError("Enter 1 to 8192, or leave it empty for the server's cap.") }
            return Change(path, "PATCH", ["cap": cap ?? NSNull()])
        case .drain: return Change(path + "/drain", "POST", ["mode": force ? "force" : "wait"])
        case .confirmPowerOff:
            guard confirmed, UUID(uuidString: node.text("generation")) != nil else { throw CoreError("Confirm the VM is powered off first.") }
            return Change(path + "/confirm-power-off", "POST", ["generation": node.text("generation"), "confirmation": Self.powerOffText])
        case .endDrain, .disable, .activate: return Change(path + "/" + rawValue, "POST", [:])
        }
    }

    /// An activation turns a node on only when every check passed.
    public static func activated(_ reply: Record) throws {
        let failed = reply.records("checks").filter { !$0.flag("ok") }.map { $0.text("name") }
        guard reply.text("state") == "active", !reply.records("checks").isEmpty, failed.isEmpty else {
            throw CoreError(reply.text("reason", failed.isEmpty ? "Activation failed." : "Failed checks · " + failed.joined(separator: ", ")))
        }
    }

    /// Moving `chat` (with `group`, the chats that share its workspace, once the admin reviewed them) to `target`.
    public static func move(_ chat: String, to target: String, force: Bool, group: [String] = []) throws -> Change {
        let chats = group.isEmpty ? [chat] : group
        guard UUID(uuidString: chat) != nil, chats.contains(chat), Set(chats).count == chats.count, chats.allSatisfy({ UUID(uuidString: $0) != nil }),
              target.range(of: "^[a-z0-9][a-z0-9-]{0,62}$", options: .regularExpression) != nil else { throw CoreError("Choose where to move it.") }
        return Change("/api/admin/sandboxes/\(chat)/move", "POST", ["target": target, "force": force, "chats": chats])
    }

    public enum Moved { case done(String), group([Record]) }

    /// Whether a move has a running sandbox to pause or stop: the chat's own, or one of the chats sharing its workspace
    /// (`group`, as the server listed them; `sandboxes`, the page's rows). A stopped chat moving with a running one needs
    /// the same choice, or Core refuses the run that has not finished.
    public static func running(_ chat: Record, group: [Record], sandboxes: [Record]) -> Bool {
        let ids = Set(group.map { $0.text("chatId") }).union([chat.text("chatId")])
        return chat.text("state") == "running" || sandboxes.contains { ids.contains($0.text("chatId")) && $0.text("state") == "running" }
    }

    /// The server's answer to a move: done, or the chats sharing the workspace, which are never added without a second review.
    /// A refusal that names one of the chats says which (`titles`: chat id to title).
    public static func moved(status: Int, reply: Record, sent: [String], titles: [String: String] = [:]) throws -> Moved {
        let ids = Set(reply.records("chats").map { $0.text("chatId") })
        if status == 409 && reply.text("error") == "workspace_busy" && !ids.isDisjoint(with: sent) {
            guard ids == Set(sent) else { return .group(reply.records("chats")) }
            throw CoreError("Another chat shares this workspace and cannot be listed. The group cannot be moved here.")
        }
        guard (200..<300).contains(status) else {
            let message = reply.text("message", "Move failed."), chat = reply.text("chatId")
            throw CoreError(sent.contains(chat) ? "\(titles[chat].flatMap { $0.isEmpty ? nil : $0 } ?? "Untitled agent chat") · \(message)" : message,
                            status: status, code: reply.text("error"))
        }
        guard ids == Set(sent) else { throw CoreError("Check the latest placement to confirm the move.") }
        let now = reply.records("chats").filter { $0.text("outcome") == "continuing" }.count
        return .done("\(now) continuing · \(ids.count - now) scheduled for next start")
    }
}

public extension CoreAPI {
    /// A move keeps the conflict's answer: it names the chats that would have to move together.
    func moveSandbox(_ change: Change, titles: [String: String] = [:]) async throws -> NodeAction.Moved {
        var req = try request(change.path)
        req.httpMethod = "POST"
        req.httpBody = try JSONSerialization.data(withJSONObject: change.body ?? [:])
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        let (data, response) = try await session.data(for: req)
        guard let http = response as? HTTPURLResponse else { throw CoreError("No HTTP response.") }
        return try NodeAction.moved(status: http.statusCode, reply: (try? Record(data: data)) ?? Record(), sent: change.body?["chats"] as? [String] ?? [], titles: titles)
    }
}
