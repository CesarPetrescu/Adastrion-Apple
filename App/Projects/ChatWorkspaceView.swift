// SPDX-License-Identifier: GPL-3.0-only
import SwiftUI
import AdastrionClient

/// What the web chat page adds around a conversation, natively: its workspace files (with the text editor),
/// goals and workers, and a Code session's own page. Generated visuals render in the transcript itself.
struct ChatWorkspaceView: View {
    let workspace: Workspace
    let chat: Record
    @Environment(\.dismiss) private var dismiss
    @State private var tools = false

    var body: some View {
        NavigationStack {
            Group {
                if chat.isCode {
                    CodeSessionView(workspace:workspace,chat:chat)
                } else {
                    List {
                        Section {
                            if chat.text("mode") == "agent" {
                                NavigationLink { TransfersView(workspace:workspace,chat:chat) } label: {
                                    Label("Workspace files and editor",systemImage:"folder")
                                }.accessibilityIdentifier("chat-workspace-files")
                            }
                            Button { tools = true } label: { Label("Goals, workers and checks",systemImage:"checklist") }
                        } footer: { Text("Visuals the assistant draws show in the conversation.") }
                        Section { WebFallbackButton(workspace:workspace,page:.chat(chat.id)) }
                    }
                    .navigationTitle("Workspace and tools")
                }
            }
            .toolbar { Button("Done") { dismiss() } }
            .sheet(isPresented:$tools) { ChatToolsView(workspace:workspace,chat:chat) }
        }
        #if os(macOS)
        .frame(minWidth:520,minHeight:480)
        #endif
    }
}
