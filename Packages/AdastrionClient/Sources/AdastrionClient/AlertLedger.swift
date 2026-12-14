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
/// so a later question in the same chat alerts again. It belongs to one sign-in.
public struct AlertLedger: Codable, Equatable {
    public let owner: SignIn
    public var user: String { owner.account }
    private var chats: Set<String>?
    private var inbox: Set<String>?
    /// Chats whose question alerted from the chat list alone, with when that list was read. The question
    /// (by its request key) that the Inbox lists later for such a chat is that one if it was opened by then;
    /// one opened later is another question and alerts.
    /// No migration: build 8 (an array here) was never installed on a device; the phone went from build 7.
    private var asked: [String: Date] = [:]
    /// When the last background check requested the chat list.
    private var checked: Date?
    public init(owner: SignIn) { self.owner = owner }

    /// Build 7 stored `{"user": <account>, "chats": [...], "inbox": [...]}`, and "<origin> <account>" as the saved
    /// sign-in. Alerts that account had on there stay on, from a fresh baseline: the first check only records.
    public static func upgrade(_ stored: Data?, saved: String?, to owner: SignIn) -> AlertLedger? {
        struct Build7: Decodable { let user: String }
        guard let stored, saved == owner.origin + " " + owner.account,
              (try? JSONDecoder().decode(Build7.self, from: stored))?.user == owner.account else { return nil }
        return AlertLedger(owner: owner)
    }

    /// The server's own rule for pushes: your top-level chats, not workers or task sessions.
    private func classify(_ chat: Record) -> (notice: ChatNotice, key: String)? {
        guard !chat.id.isEmpty, chat.text("parentChatId").isEmpty, !chat.managed, !chat.archived,
              [user, ""].contains(chat.text("creatorId")) else { return nil }
        switch chat.text("status") {
        case "needs_input": return (.waiting, chat.id + ":needs_input")
        case "error": return (.failed, chat.id + ":error")
        case "idle" where chat.flag("unread"): return (.complete, chat.id + ":" + chat.text("lastMessageAt", chat.text("updatedAt")))
        default: return nil
        }
    }

    /// `inbox` nil: the Inbox could not be read, so its record stays as it was. `silenced`: coworkers the
    /// owner muted or archived; their items are recorded but never alert, as Core's own notices skip them.
    /// Nil: the coworker list could not be read, so a coworker's own chat waits for a check that knows.
    /// `at`: when the chat list was requested.
    public mutating func review(chats list: [Record], inbox items: [Record]?, silenced: Set<String>? = [], at now: Date = Date()) -> [LocalAlert] {
        var alerts: [LocalAlert] = []
        var keys = Set<String>()
        let known = inbox ?? []
        let listed = Dictionary(grouping: (items ?? []).filter { $0.text("kind") == "question" }) { $0.text("chatId") }
        var waiting = Set<String>()
        for chat in list {
            guard let (notice, key) = classify(chat) else { continue }
            if notice == .waiting { waiting.insert(chat.id) }
            let profile = chat.text("agentProfileId")
            // The first review only records, so it takes coworkers' chats too: mutes don't matter to it.
            if silenced == nil && !profile.isEmpty && chats != nil {
                if chats?.contains(key) == true { keys.insert(key) }
                continue
            }
            keys.insert(key)
            guard chats?.contains(key) == false else { continue }
            if notice == .waiting {
                let questions = (listed[chat.id] ?? []).map { $0.text("key") }
                // Already alerted from the Inbox: the question it listed then, or the one it still lists.
                if items == nil, known.contains(where: { $0.hasPrefix("question:" + chat.id + ":") }) { continue }
                if !questions.isEmpty, questions.allSatisfy(known.contains) { continue }
                if questions.isEmpty { asked[chat.id] = now }
            }
            if silenced?.contains(profile) != true {
                alerts.append(LocalAlert(id: "chat-" + chat.id, title: chat.title, body: notice.rawValue, chat: chat.id))
            }
        }
        chats = keys
        checked = now
        asked = asked.filter { waiting.contains($0.key) }
        guard let items else { return alerts }
        let alerted = Set(alerts.compactMap(\.chat))
        var seen = Set<String>()
        var settled = Set<String>()
        for item in items where !item.text("key").isEmpty && !item.flag("aged") {
            let key = item.text("key")
            seen.insert(key)
            let chat = item.text("chatId")
            var later = false
            if item.text("kind") == "question", let when = asked[chat] {
                settled.insert(chat)
                if let opened = ISOTime.date(item.text("createdAt")), opened <= when { continue }
                // Opened after the chat list alerted: another question, which alerts even on the Inbox's first read.
                later = true
            }
            guard later ? inbox?.contains(key) != true : inbox?.contains(key) == false,
                  !alerted.contains(chat), silenced?.contains(item.text("profileId")) != true else { continue }
            alerts.append(LocalAlert(id: chat.isEmpty ? "inbox-" + key : "chat-" + chat,
                                     title: item.text("kind").replacingOccurrences(of: "_", with: " ").capitalized,
                                     body: item.object("request").text("title", item.text("reason", "Open the Inbox to review it.")),
                                     chat: chat.isEmpty ? nil : chat))
        }
        for chat in settled { asked[chat] = nil }
        inbox = seen
        return alerts
    }

    /// What the app showed as it left the screen counts as seen. Each chat it showed is recorded as it is now, so
    /// an error it recovered from alerts again if it fails again. Chats it didn't show keep what was known, so a
    /// list that hadn't loaded yet forgets nothing.
    /// A row last updated before the last background check (a list loaded earlier, shown offline) is older than what
    /// that check saw, so it changes nothing.
    /// ponytail: compares the server's updatedAt with this device's clock; a skew of a few seconds can keep a key a moment too long.
    public mutating func saw(chats rows: [Record], at now: Date = Date()) {
        guard let before = chats else { return }
        let list = rows.filter { row in
            guard let checked, let updated = ISOTime.date(row.text("updatedAt")) else { return true }
            return updated > checked
        }
        let shown = Set(list.map(\.id))
        var known = before.filter { !shown.contains(String($0.prefix { $0 != ":" })) }
        for chat in list {
            guard chat.text("status") == "needs_input" else {
                // Its question was answered: the next one in this chat is a new question.
                asked[chat.id] = nil
                inbox = inbox?.filter { !$0.hasPrefix("question:" + chat.id + ":") }
                if let (_, key) = classify(chat) { known.insert(key) }
                continue
            }
            guard let (_, key) = classify(chat) else { continue }
            known.insert(key)
            if !before.contains(key) { asked[chat.id] = now }
        }
        chats = known
    }
}
