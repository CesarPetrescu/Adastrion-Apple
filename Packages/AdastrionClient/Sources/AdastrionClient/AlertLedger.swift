// SPDX-License-Identifier: GPL-3.0-only
import Foundation

/// A local notification from a background check: opens `chat`, or the Inbox when nil.
public struct LocalAlert: Equatable {
    public let id: String
    public let title: String
    public let body: String
    public let chat: String?
}

/// What background checks have already seen, so one reply, question or Inbox item alerts once.
/// The first review only records. A key leaves the ledger when its item leaves the server's list,
/// so a later question in the same chat alerts again.
public struct AlertLedger: Codable, Equatable {
    public let user: String
    private var chats: Set<String>?
    private var inbox: Set<String>?
    public init(user: String) { self.user = user }

    /// `inbox` nil: the Inbox could not be read, so its record stays as it was.
    public mutating func review(chats list: [Record], inbox items: [Record]?) -> [LocalAlert] {
        var alerts: [LocalAlert] = []
        var keys = Set<String>()
        // The server's own rule for pushes: your top-level chats, not workers or task sessions.
        for chat in list where !chat.id.isEmpty && chat.text("parentChatId").isEmpty && !chat.managed && !chat.archived
            && [user, ""].contains(chat.text("creatorId")) {
            let notice: ChatNotice, key: String
            switch chat.text("status") {
            case "needs_input": (notice, key) = (.waiting, chat.id + ":needs_input")
            case "error": (notice, key) = (.failed, chat.id + ":error")
            case "idle" where chat.flag("unread"): (notice, key) = (.complete, chat.id + ":" + chat.text("lastMessageAt", chat.text("updatedAt")))
            default: continue
            }
            keys.insert(key)
            if chats?.contains(key) == false {
                alerts.append(LocalAlert(id: "chat-" + chat.id, title: chat.title, body: notice.rawValue, chat: chat.id))
            }
        }
        chats = keys
        guard let items else { return alerts }
        let alerted = Set(alerts.compactMap(\.chat))
        var seen = Set<String>()
        for item in items where !item.text("key").isEmpty && !item.flag("aged") {
            let key = item.text("key")
            seen.insert(key)
            let chat = item.text("chatId")
            guard inbox?.contains(key) == false, !alerted.contains(chat) else { continue }
            alerts.append(LocalAlert(id: chat.isEmpty ? "inbox-" + key : "chat-" + chat,
                                     title: item.text("kind").replacingOccurrences(of: "_", with: " ").capitalized,
                                     body: item.object("request").text("title", item.text("reason", "Open the Inbox to review it.")),
                                     chat: chat.isEmpty ? nil : chat))
        }
        inbox = seen
        return alerts
    }
}
