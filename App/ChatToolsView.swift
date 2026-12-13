// SPDX-License-Identifier: GPL-3.0-only
import SwiftUI
import AdastrionClient

struct ChatToolsView: View {
    let workspace: Workspace
    let chat: Record
    @Environment(\.dismiss) private var dismiss
    @State private var response = Record()
    @State private var helpers: [Record] = []
    @State private var checks: [Record] = []
    @State private var objective = ""
    @State private var budget = "50000"
    @State private var turns = "20"
    @State private var problem: String?
    @State private var busy = false
    @State private var regenerationKey = UUID().uuidString
    @State private var pending: Change?
    @State private var confirmation = ""
    @State private var confirming = false
    @State private var portal: ServerPage?
    private var goal: Record { response.object("goal") }
    private var latest: Record { response.object("chat") }

    var body: some View {
        NavigationStack {
            List {
                if let problem { Text(problem).foregroundStyle(.red) }
                if busy { ProgressView() }
                Section("Conversation") {
                    Button("Workspace and full conversation",systemImage:"globe") {
                        portal = chat.isCode ? .codeChat(chat.id) : .chat(chat.id)
                    }
                    if response.object("regenerate").flag("available") {
                        Button("Regenerate latest answer",systemImage:"arrow.triangle.2.circlepath") {
                            request(.regenerate(requestKey:regenerationKey),"Replace the latest answer with a new response? This runs the model again.")
                        }
                    }
                }
                if latest.text("mode") == "agent" && !latest.isCode && !latest.managed &&
                    latest.text("agentProfileId").isEmpty && latest.text("parentChatId").isEmpty {
                    goalSection
                }
                if !helpers.isEmpty {
                    Section("Workers") {
                        ForEach(helpers.indices,id:\.self) { i in
                            let helper = helpers[i]
                            DisclosureGroup(helper.text("name","Worker") + " · " + helper.text("status")) {
                                Text(helper.text("task"))
                                if !helper.text("result").isEmpty { Text(helper.text("result")).textSelection(.enabled) }
                                Button("Review worker") { portal = .chat(helper.text("chatId")) }
                            }
                        }
                    }
                }
                if !checks.isEmpty {
                    Section("Verification") {
                        ForEach(checks) { check in
                            DisclosureGroup(check.text("name","Check")) {
                                Text(check.text("output","Waiting for output")).font(.system(.caption,design:.monospaced)).textSelection(.enabled)
                            }
                        }
                    }
                }
            }
            .navigationTitle("Chat tools")
            .toolbar { Button("Done") { dismiss() } }
            .disabled(busy).interactiveDismissDisabled(busy)
            .task { await load() }
            .refreshable { await load() }
            .confirmationDialog(confirmation,isPresented:$confirming,titleVisibility:.visible) {
                Button("Confirm") { if let pending { perform(pending) } }
                Button("Cancel",role:.cancel) {}
            }
            .sheet(item:$portal,onDismiss:{ Task { await load() } }) { WebPanel(workspace:workspace,page:$0) }
        }
        #if os(macOS)
        .frame(minWidth:520,minHeight:480)
        #endif
    }

    @ViewBuilder private var goalSection: some View {
        Section("Goal") {
            if !goal.id.isEmpty {
                Text(goal.text("objective")).font(.headline)
                Text(goal.text("status").capitalized)
                Text("\(goal.number("tokensUsed") ?? 0) tokens · \(goal.number("turns") ?? 0) turns")
                ForEach(["progress","reason","evidence"],id:\.self) { field in
                    if !goal.text(field).isEmpty { Text(goal.text(field)).textSelection(.enabled) }
                }
            }
            if goal.id.isEmpty || ["complete","cancelled"].contains(goal.text("status")) {
                TextField("Objective",text:$objective,axis:.vertical).lineLimit(2...6)
                LabeledContent("Token budget") { TextField("Tokens",text:$budget).multilineTextAlignment(.trailing) }
                LabeledContent("Turn limit") { TextField("Turns",text:$turns).multilineTextAlignment(.trailing) }
                Button("Start goal") {
                    request(.start(objective,tokens:Int(budget) ?? 0,turns:Int(turns) ?? 0),
                            "Start this goal with a limit of \(budget) tokens and \(turns) turns?")
                }.disabled(objective.isEmpty)
            } else {
                if goal.text("status") == "active" { Button("Pause") { request(.pause,"Pause this goal?") } }
                else { Button("Resume") { request(.resume,"Resume work on this goal?") } }
                Button("Cancel goal",role:.destructive) { request(.cancel,"Cancel this goal and stop the run?") }
            }
        }
    }

    private func load() async {
        do {
            let item = try await workspace.api.call("/api/chats/\(chat.id)",query:["limit":"1"])
            if item.object("chat").number("historyRevision") != latest.number("historyRevision") {
                regenerationKey = UUID().uuidString
            }
            response = item
            problem = nil
            helpers = (try? await workspace.api.call("/api/chats/\(chat.id)/agents").records("agents")) ?? []
            if chat.text("mode") == "agent" {
                checks = (try? await workspace.api.call("/api/chats/\(chat.id)/verification-checks").records("checks")) ?? []
            }
        } catch { problem = error.localizedDescription; response = Record(); helpers = []; checks = [] }
    }

    private func request(_ command: ChatCommand, _ prompt: String) {
        do {
            pending = try command.change(for:response,expected:chat.id)
            confirmation = prompt
            confirming = true
        } catch { problem = error.localizedDescription }
    }

    private func perform(_ change: Change) {
        busy = true
        Task {
            defer { busy = false }
            do {
                _ = try await change.send(using:workspace.api)
                objective = ""
                await workspace.load(chat.id)
                await load()
            } catch { problem = error.localizedDescription }
        }
    }
}
