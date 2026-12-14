// SPDX-License-Identifier: GPL-3.0-only
import SwiftUI
import AdastrionClient

struct ChatToolsView: View {
    let workspace: Workspace
    let chat: Record
    @Environment(\.dismiss) private var dismiss
    @State private var response = Record()
    @State private var helpers: [Record] = []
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
                    if chat.isCode {
                        NavigationLink { CodeSessionView(workspace:workspace,chat:chat) } label: { Label("Code session",systemImage:"terminal") }
                    } else {
                        Button("Workspace and full conversation",systemImage:"globe") { portal = .chat(chat.id) }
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
                            NavigationLink {
                                WorkerReview(workspace:workspace,chat:latest,initial:helper)
                            } label: {
                                VStack(alignment:.leading,spacing:4) {
                                    Text(helper.text("name","Worker"))
                                    Text(helper.text("status").capitalized).font(.caption).foregroundStyle(.secondary)
                                }
                            }.accessibilityIdentifier("worker-" + helper.text("chatId"))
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
            helpers = []
            if !chat.isCode {
                let tree = try await workspace.api.call("/api/chats/\(chat.id)/agents")
                helpers = tree.records("agents").filter { !$0.text("chatId").isEmpty }
            }
        } catch { problem = error.localizedDescription }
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

private struct WorkerReview: View {
    let workspace: Workspace
    let chat: Record
    let initial: Record
    @State private var current: Record?
    @State private var checks: [Record] = []
    @State private var messages: [Record] = []
    @State private var changes: [Record] = []
    @State private var problem: String?
    @State private var portal: ServerPage?
    @State private var text = ""
    @State private var kind = "info"
    @State private var key = UUID()
    @State private var question = ""
    @State private var pending: WorkerAction?
    @State private var busy = false
    private var worker: Record { current ?? initial }
    private var running: Bool { worker.text("status") == "running" || worker.object("run").flag("running") }
    private var criteria: [String] {
        let tests = worker.strings("verificationCriteria")
        return tests.isEmpty ? worker.strings("acceptance") : tests
    }

    var body: some View {
        List {
            if let problem { Text(problem).foregroundStyle(.red) }
            if busy { ProgressView() }
            Section("Task") {
                Text(worker.text("status").capitalized).font(.headline)
                if !worker.text("task").isEmpty { Text(worker.text("task")).textSelection(.enabled) }
                if !worker.text("result").isEmpty { Text(worker.text("result")).textSelection(.enabled) }
                if let turns = worker.number("turns"), let tokens = worker.number("tokensUsed") {
                    Text("\(turns) turns · \(tokens) tokens").font(.caption)
                }
                NavigationLink("Full conversation") { RunTranscript(workspace:workspace,chat:worker.text("chatId"),web:.chat(worker.text("chatId"))) }
                if current != nil && !chat.managed && !chat.isCode && !worker.text("parentChatId").isEmpty {
                    Button(running ? "Stop worker" : "Resume worker") {
                        question = running ? "Stop this worker?" : "Resume this worker and its task?"
                        pending = .control(resume:!running)
                    }
                }
            }
            if !criteria.isEmpty || worker.flag("verification") { verification }
            if worker.flag("isolated") { files }
            if current != nil && !chat.managed && !chat.isCode { composer }
            Section("Messages") {
                if messages.isEmpty { Text("No messages").foregroundStyle(.secondary) }
                ForEach(messages) { note in
                    VStack(alignment:.leading,spacing:4) {
                        Text(note.text("userName",note.text("senderName","Worker")) + " · " + note.text("status"))
                            .font(.caption).foregroundStyle(.secondary)
                        Text(note.text("text")).textSelection(.enabled)
                        if !note.text("responseText").isEmpty { Text(note.text("responseText")) }
                    }
                }
            }
        }
        .navigationTitle(worker.text("name","Worker"))
        .disabled(busy)
        .toolbar { Button("Refresh",systemImage:"arrow.clockwise") { Task { await reload() } }.disabled(busy) }
        .task { await reload() }
        .confirmationDialog(question,isPresented:Binding(get:{pending != nil},set:{ if !$0 { pending = nil } }),
                            titleVisibility:.visible,presenting:pending) { action in
            Button("Confirm") { perform(action) }
            Button("Cancel",role:.cancel) {}
        }
        .sheet(item:$portal,onDismiss:{ Task { await reload() } }) { WebPanel(workspace:workspace,page:$0) }
    }

    private var verification: some View {
        Section(worker.flag("verification") ? "Independent verification" : "Acceptance criteria") {
            ForEach(criteria.indices,id:\.self) { i in Text(criteria[i]) }
            let report = worker.object("verificationReport")
            if let passed = report.fields["passed"] as? Bool {
                Text(passed ? "Recorded snapshot passed" : "Recorded snapshot failed").bold()
                Text(report.text("recordedAt")).font(.caption)
                ForEach(report.records("criteria").indices,id:\.self) { i in
                    Text(report.records("criteria")[i].text("evidence")).textSelection(.enabled)
                }
            }
            if worker.flag("verification") && checks.isEmpty && problem == nil {
                Text("No recorded checks yet").foregroundStyle(.secondary)
            }
            ForEach(checks) { check in
                DisclosureGroup(check.text("name","Check") + (check.flag("isError") ? " · Failed" : "")) {
                    Text(verbatim:check.text("output","Waiting for output"))
                        .font(.system(.caption,design:.monospaced)).textSelection(.enabled)
                }.accessibilityIdentifier("worker-check-" + check.id)
            }
        }
    }

    private var files: some View {
        Section("Isolated changes") {
            if changes.isEmpty { Text("No changes to show").foregroundStyle(.secondary) }
            ForEach(changes.indices,id:\.self) { index in
                let file = changes[index]
                VStack(alignment:.leading) {
                    Text(file.text("path")).font(.body.monospaced())
                    Text(file.flag("conflict") ? "Conflict" : file.flag("integrated") ? "Integrated" : file.text("kind"))
                        .font(.caption)
                }
            }
        }
    }

    private var composer: some View {
        Section("Contact worker") {
            Picker("Message type",selection:$kind) {
                Text("Information").tag("info")
                Text("Request").tag("request")
                if worker.number("taskRevision") != nil { Text("New direction").tag("direction") }
            }.onChange(of:kind) { key = UUID() }
            TextField("Message",text:$text,axis:.vertical).lineLimit(1...8).onChange(of:text) { key = UUID() }
            Button("Send message") {
                let action = WorkerAction.send(text,kind:kind,key:key.uuidString)
                if kind == "direction" {
                    question = "Change the direction of this task?"
                    pending = action
                } else { perform(action) }
            }.disabled(text.trimmingCharacters(in:.whitespacesAndNewlines).isEmpty)
        }
    }

    private func reload() async {
        guard !busy else { return }
        busy = true
        defer { busy = false }
        do { try await load() }
        catch { problem = error.localizedDescription }
    }

    private func load() async throws {
        current = nil
        problem = nil
        let tree = try await workspace.api.call("/api/chats/\(chat.id)/agents")
        guard let row = tree.records("agents").first(where:{ $0.text("chatId") == initial.text("chatId") }),
              row.text("rootChatId") == initial.text("rootChatId") else { throw CoreError("Worker unavailable.") }
        current = row
        checks = []
        messages = []
        changes = []
        if row.flag("verification") {
            checks = try await WorkerAction.checks.change(for:row).send(using:workspace.api).records("checks")
        }
        messages = try await WorkerAction.messages.change(for:row).send(using:workspace.api).records("messages")
        if row.flag("isolated") {
            changes = try await WorkerAction.changes.change(for:row).send(using:workspace.api).records("changes")
        }
    }

    private func perform(_ action: WorkerAction) {
        guard !busy, let current else { return }
        busy = true
        Task {
            defer { busy = false }
            do {
                _ = try await action.change(for:current).send(using:workspace.api)
                if case .send = action { text = ""; key = UUID() }
                try await load()
            } catch { problem = error.localizedDescription }
        }
    }
}
