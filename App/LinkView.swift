// SPDX-License-Identifier: GPL-3.0-only
import SwiftUI
import AdastrionClient

struct LinkView: View {
    let workspace: Workspace
    let finish: (Record?) -> Void
    @State var address: String
    @State private var problem: String?
    @State private var busy = false
    @State private var mode = "agent"
    private var link: ChatLink? { try? ChatLink(address, origin:workspace.api.origin) }

    var body: some View {
        Form {
            Section("Conversation link") {
                TextField("Paste a chat or draft link",text:$address,axis:.vertical)
                    .autocorrectionDisabled().lineLimit(1...4)
                    #if os(iOS)
                    .textInputAutocapitalization(.never).keyboardType(.URL)
                    #endif
                Text(workspace.api.origin.url.absoluteString).font(.footnote).foregroundStyle(.secondary)
                if !address.isEmpty && link == nil { Text("Use a link from this server.").foregroundStyle(.red) }
            }
            if let link {
                switch link {
                case .existing:
                    Button("Open conversation") { open(link) }
                case .draft(let text,_,_):
                    Section("Review draft") {
                        Text(text).textSelection(.enabled)
                        let options = link.options(models:workspace.models)
                        LabeledContent("Model", value:options["model"] ?? "Account default")
                        if let effort = options["thinking"] { LabeledContent("Reasoning",value:effort.capitalized) }
                        Text("This creates a personal chat. Your draft stays on this device until you send it.").font(.footnote)
                        ConversationMode(mode: $mode)
                        Button("Create chat with draft") { open(link) }
                    }
                }
            }
            if let problem { Text(problem).foregroundStyle(.red) }
            if busy { ProgressView() }
        }
        .navigationTitle("Open link")
        .formStyle(.grouped).disabled(busy).interactiveDismissDisabled(busy)
        .toolbar { Button("Cancel") { finish(nil) }.disabled(busy) }
    }
    private func open(_ link: ChatLink) {
        busy = true
        Task {
            defer { busy = false }
            do {
                switch link {
                case .existing(let id):
                    let response = try await workspace.api.call("/api/chats/\(id)",query:["limit":"1"])
                    let chat = response.object("chat")
                    guard chat.id == id else { throw CoreError("Conversation unavailable.") }
                    finish(chat)
                case .draft(let text,_,_):
                    var fields = link.options(models:workspace.models)
                    fields["mode"] = mode
                    fields["harness"] = "pi"
                    let chat = try await workspace.api.call("/api/chats","POST",fields).object("chat")
                    guard !chat.id.isEmpty, workspace.drafts[chat.id] == nil else {
                        throw CoreError("A draft is already saved in this conversation.")
                    }
                    workspace.edit(chat) { $0.text = text }
                    finish(chat)
                }
            } catch { problem = error.localizedDescription }
        }
    }
}
