// SPDX-License-Identifier: GPL-3.0-only
import Foundation

public enum ChatNotice: String {
    case complete = "A reply is ready."
    case waiting = "A conversation needs your input."
    case failed = "A conversation stopped with an error."

    public static func transition(from previous: Record?, to chat: Record, selected: String?, quiet: Bool) -> ChatNotice? {
        guard let previous, !quiet, !chat.id.isEmpty, previous.id == chat.id, selected != chat.id,
              previous.text("status") != chat.text("status"), !chat.managed, !chat.archived else { return nil }
        switch chat.text("status") {
        case "needs_input": return .waiting
        case "error": return .failed
        case "idle" where previous.text("status") == "running": return .complete
        default: return nil
        }
    }
}
