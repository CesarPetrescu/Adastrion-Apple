// SPDX-License-Identifier: GPL-3.0-only
import Foundation

public struct Message: Identifiable, Equatable {
    public enum Author { case user, assistant }
    public let id = UUID()
    public let author: Author
    public let text: String
}

public struct CodeChange: Equatable {
    public let file: String
    public let before: String
    public let after: String
    public let explanation: String
    public let test: String
}

public struct Session: Identifiable {
    public let id = UUID()
    public fileprivate(set) var title: String
    public let branch: String
    public let change: CodeChange?
    public fileprivate(set) var messages: [Message]
    public var draft = ""
}

/// A synthetic, in-memory workspace. No requests, persistence or command execution.
public struct DemoWorkspace {
    public let name = "Trail Notes"
    public var sessions: [Session]

    public init() {
        let distance = CodeChange(
            file: "Distance.swift",
            before: "let km = meters / 100",
            after: "let km = meters / 1_000",
            explanation: "The route summary divides meters by 100. One kilometer is 1,000 meters, so the old result was ten times too large.",
            test: "Pass 1,500 meters to the formatter and check for 1.5 km. Include zero and a route shorter than a kilometer."
        )
        let ordering = CodeChange(
            file: "Journal.swift",
            before: "notes.sorted { $0.date < $1.date }",
            after: "notes.sorted { $0.date > $1.date }",
            explanation: "The comparison now puts the most recent date first. The original notes stay in their previous order.",
            test: "Create notes one day apart. Insert the newer note last and check that it appears first in the journal."
        )
        sessions = [
            Session(title: "Fix route distance", branch: "fix/distance", change: distance, messages: [
                Message(author: .user, text: "A 2 km walk shows up as 20 km. Can you spot the bug?"),
                Message(author: .assistant, text: distance.explanation)
            ]),
            Session(title: "Show newest notes first", branch: "feat/journal", change: ordering, messages: [
                Message(author: .user, text: "Put the latest trail notes at the top of the journal."),
                Message(author: .assistant, text: ordering.explanation)
            ])
        ]
    }

    @discardableResult
    public mutating func startSession() -> UUID {
        let session = Session(title: "New session", branch: "main", change: nil, messages: [])
        sessions.insert(session, at: 0)
        return session.id
    }

    @discardableResult
    public mutating func send(in id: UUID) -> Bool {
        guard let index = sessions.firstIndex(where: { $0.id == id }) else { return false }
        let prompt = sessions[index].draft.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !prompt.isEmpty else { return false }

        if sessions[index].messages.isEmpty {
            sessions[index].title = String(prompt.split(whereSeparator: { $0.isWhitespace })
                .joined(separator: " ").prefix(48))
        }
        let response: String
        if let change = sessions[index].change {
            response = prompt.lowercased().contains("test") ? change.test : change.explanation
        } else {
            response = "This session is local. Open a sample change to explore a code review and try a test suggestion."
        }
        sessions[index].draft = ""
        sessions[index].messages.append(Message(author: .user, text: prompt))
        sessions[index].messages.append(Message(author: .assistant, text: response))
        return true
    }
}
