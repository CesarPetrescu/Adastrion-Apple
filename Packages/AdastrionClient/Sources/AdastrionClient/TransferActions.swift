// SPDX-License-Identifier: GPL-3.0-only
import Foundation

public enum TransferAction {
    case start(path:String, to:String, name:String, key:String)
    case approve(Record), cancel(Record)

    public func change(for chat: String) throws -> Change {
        guard UUID(uuidString:chat) != nil else { throw CoreError("Select a conversation.") }
        switch self {
        case .start(let path,let target,let name,let key):
            guard Self.valid(path), !key.isEmpty else { throw CoreError("Choose a file inside the workspace.") }
            var body = ["sourceChatId":chat,"sourcePath":path,"requestKey":key]
            if !target.isEmpty {
                guard target != chat, UUID(uuidString:target) != nil, Self.valid(name) else {
                    throw CoreError("Select a different session and a relative destination path.")
                }
                body["destinationChatId"] = target
                body["destinationPath"] = name
            }
            return Change("/api/file-transfers","POST",body)
        case .approve(let row), .cancel(let row):
            guard UUID(uuidString:row.id) != nil, [row.text("sourceChatId"),row.text("destinationChatId")].contains(chat) else {
                throw CoreError("This transfer belongs to another conversation.")
            }
            let root = "/api/file-transfers/" + row.id
            if case .approve = self {
                let hash = row.text("sha256")
                guard row.text("state") == "awaiting_approval", hash.count == 64, hash.allSatisfy(\.isHexDigit) else {
                    throw CoreError("Refresh the file details before approving.")
                }
                return Change(root + "/approve","POST",["sha256":hash])
            }
            return Change(root + "/cancel")
        }
    }

    private static func valid(_ value: String) -> Bool {
        !value.isEmpty && !value.contains("\\") && value.split(separator:"/",omittingEmptySubsequences:false)
            .allSatisfy { !$0.isEmpty && $0 != "." && $0 != ".." }
    }
}
