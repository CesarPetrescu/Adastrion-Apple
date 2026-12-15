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
                                NavigationLink { SandboxTools(workspace:workspace,chat:chat) } label: { Label("Sandbox, VS Code and previews",systemImage:"rectangle.on.rectangle") }
                                NavigationLink { AgentBrowser(workspace:workspace,chat:chat) } label: { Label("Agent browser",systemImage:"globe") }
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

private struct SandboxTools: View {
    let workspace: Workspace
    let chat: Record
    @State private var sandbox = Record()
    @State private var previews: [Record] = []
    @State private var tool: WorkspaceTool?
    @State private var minutes = 5
    @State private var problem: String?
    @State private var busy = false
    @State private var stopping = false
    private var running: Bool { sandbox.text("state") == "running" }

    var body: some View {
        List {
            Problem(text:problem)
            Section("Agent workspace") {
                LabeledContent("Sandbox",value:sandbox.text("state","Checking…").capitalized)
                if !sandbox.text("message").isEmpty { Text(sandbox.text("message")) }
                if let date = ISOTime.date(sandbox.text("expiresAt")) { LabeledContent("Until",value:date.formatted()) }
                Picker("Run for",selection:$minutes) {
                    ForEach([5,15,30,60],id:\.self) { Text("\($0) minutes").tag($0) }
                }
                Button(running ? "Extend sandbox" : "Start sandbox") { power(minutes) }
                if running {
                    Button("Open VS Code") { open(nil) }
                    Button("Stop sandbox",role:.destructive) { stopping = true }
                }
            }
            Section("App previews") {
                if previews.isEmpty { Text("Previews the agent creates will appear here.").foregroundStyle(.secondary) }
                ForEach(previews) { item in
                    VStack(alignment:.leading,spacing:6) {
                        Text(item.text("name","Preview")).font(.headline)
                        Text(item.text("command")).font(.caption.monospaced()).textSelection(.enabled)
                        if item.flag("ready") { Button("Open preview") { open(item) } }
                        else if item.flag("running") { Text("Starting…") }
                        else { Button("Run preview for \(minutes) minutes") { power(minutes,item.id) } }
                        if !item.text("log").isEmpty { DisclosureGroup("Log") { Text(verbatim:item.text("log")).font(.caption.monospaced()) } }
                    }
                }
            }.buttonStyle(.borderless)
            Button("Refresh status") { Task { await refresh() } }
        }
        .navigationTitle("Workspace")
        .disabled(busy)
        .task {
            while !Task.isCancelled {
                if !busy && tool == nil { await refresh() }
                do { try await Task.sleep(for:.seconds(6)) } catch { break }
            }
        }
        .sheet(item:$tool) { WebPanel(workspace:workspace,page:.chat(chat.id),tool:$0) }
        .confirmationDialog("Stop this workspace and its running programs?",isPresented:$stopping,titleVisibility:.visible) {
            Button("Stop sandbox",role:.destructive) { power(nil) }
        }
    }

    private func refresh() async {
        do {
            let api = workspace.api
            sandbox = try await api.call("/api/chats/\(chat.id)/sandbox")
            let list = try await api.call("/api/chats/\(chat.id)/previews").records("previews")
            var current: [Record] = []
            for item in list where item.text("chatId") == chat.id && UUID(uuidString:item.id) != nil {
                let detail = try await api.call("/api/previews/\(item.id)")
                if detail.text("chatId") == chat.id { current.append(detail) }
            }
            previews = current
        } catch { if !Task.isCancelled { problem = error.localizedDescription } }
    }
    private func power(_ duration:Int?,_ preview:String? = nil) {
        guard !busy else { return }
        busy = true; problem = nil
        Task {
            defer { busy = false }
            do {
                _ = try await WorkspaceTool.power(chat:chat.id,preview:preview,minutes:duration).send(using:workspace.api)
                await refresh()
            } catch { problem = error.localizedDescription }
        }
    }
    private func open(_ item:Record?) {
        guard !busy else { return }
        busy = true; problem = nil
        Task {
            defer { busy = false }
            do {
                let api = workspace.api
                let result = try await api.call(item.map { "/api/previews/\($0.id)" } ?? "/api/chats/\(chat.id)/editor")
                tool = try WorkspaceTool(on:api.origin,chat:chat.id,response:result,preview:item != nil)
            } catch { problem = error.localizedDescription }
        }
    }
}
