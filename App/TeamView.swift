// SPDX-License-Identifier: GPL-3.0-only
import SwiftUI
import AdastrionClient

struct TeamView: View {
    let workspace: Workspace
    let finish: (Record?) -> Void
    @State private var agents: [Record] = []
    @State private var tasks: [Record] = []
    @State private var inbox: [Record] = []
    @State private var gate: Record?
    @State private var loading = true
    @State private var problem: String?
    @State private var page: ServerPage?
    @State private var panel = 0

    var body: some View {
        List {
            if let problem { Text(problem).foregroundStyle(.red) }
            if loading { ProgressView() }
            if let gate, !gate.flag("enabled") {
                ContentUnavailableView("Atlas is unavailable",systemImage:"person.2",description:Text("This server hasn’t enabled Atlas for your account."))
            } else if let gate {
                Picker("View",selection:$panel) {
                    Text("Team").tag(0)
                    Text("Inbox · \(inbox.count)").tag(1)
                    Text("Tasks").tag(2)
                }.pickerStyle(.segmented)
                if panel == 0 { roster(gate) }
                if panel == 1 { attention(gate) }
                if panel == 2 {
                    if tasks.isEmpty { Text("No tasks yet.") }
                    ForEach(tasks) { task in
                        NavigationLink {
                            TaskDetail(workspace:workspace,initial:task)
                        } label: { WorkRow(task:task) }
                    }
                }
            }
        }
        .navigationTitle("Team")
        .toolbar {
            Button("Refresh",systemImage:"arrow.clockwise") { Task { await refresh() } }.disabled(loading)
            Button("Done") { finish(nil) }
        }
        .task { await refresh() }
        .refreshable { await refresh() }
        .sheet(item:$page,onDismiss:{ Task { await refresh() } }) { WebPanel(workspace:workspace,page:$0) }
    }

    @ViewBuilder private func roster(_ gate: Record) -> some View {
        Section("Coworkers") {
            ForEach(agents) { agent in
                NavigationLink {
                    AgentView(workspace:workspace,agent:agent,gate:gate,finish:finish)
                } label: {
                    HStack {
                        Image(systemName:agent.text("kind") == "atlas" ? "sparkles":"person.crop.circle")
                            .foregroundStyle(.indigo)
                        VStack(alignment:.leading) {
                            Text(agent.text("name")).font(.headline)
                            Text(agent.text("presence").capitalized).font(.caption)
                        }
                        Spacer()
                        if let count = agent.number("needsYouCount"), count > 0 { Text("\(count) waiting").font(.caption) }
                    }
                }
            }
        }
        if gate.flag("team") {
            Button("New coworker",systemImage:"person.badge.plus") { page = .coworker }.accessibilityIdentifier("team-add")
            Button("Manage team",systemImage:"person.2.badge.gearshape") { page = .manage }
            Button("Skills",systemImage:"books.vertical") { page = .skills }
        }
    }

    @ViewBuilder private func attention(_ gate: Record) -> some View {
        Section("Needs your attention") {
            if inbox.isEmpty { Text("You’re all caught up.").foregroundStyle(.secondary) }
            ForEach(inbox.indices,id:\.self) { i in
                let item = inbox[i]
                Button {
                    if !item.text("taskId").isEmpty { page = .task(item.text("taskId")) }
                    else if let chat = workspace.chats.first(where: { $0.id == item.text("chatId") }) { finish(chat) }
                    else { page = gate.flag("team") ? .inbox : .attention }
                } label: {
                    VStack(alignment:.leading,spacing:4) {
                        Text(item.text("kind").replacingOccurrences(of:"_",with:" ").capitalized)
                        Text(item.object("request").text("title",item.text("reason",item.text("state"))))
                            .font(.subheadline).foregroundStyle(.secondary).lineLimit(3)
                    }
                }
            }
            Button("Review decisions and approvals") { page = gate.flag("team") ? .inbox : .attention }
            if gate.flag("team") { Button("Updates and threads") { page = .updates } }
        }
    }

    private func refresh() async {
        loading = true
        defer { loading = false }
        do {
            let status = try await workspace.api.call("/api/atlas/status")
            gate = status
            problem = nil
            guard status.flag("enabled") else { agents = []; inbox = []; tasks = []; return }
            agents = try await workspace.api.call("/api/agents").records("agents")
            inbox = try await workspace.api.call("/api/attention",query:["include":"device,rooms,memories,check_ins,watches,routines,actions"]).records("items")
            tasks = try await workspace.api.call("/api/agent-tasks").records("tasks")
        } catch {
            if !Task.isCancelled {
                gate = nil; agents = []; inbox = []; tasks = []
                problem = error.localizedDescription
                if (error as? CoreError)?.status == 401 { workspace.report(error) }
            }
        }
    }
}

private struct AgentView: View {
    let workspace: Workspace
    let agent: Record
    let gate: Record
    let finish: (Record?) -> Void
    @State private var problem: String?
    @State private var busy = false
    @State private var page: ServerPage?
    var body: some View {
        List {
            Text(agent.text("description",agent.text("role",agent.text("kind").capitalized)))
            if let problem { Text(problem).foregroundStyle(.red) }
            if agent.text("state") == "active" {
                Button("Message \(agent.text("name"))",systemImage:"bubble.left") {
                    busy = true
                    Task {
                        defer { busy = false }
                        do {
                            let home = try await workspace.api.call("/api/agents/\(agent.id)/home","POST").object("home")
                            guard !home.id.isEmpty else { throw CoreError("No current conversation.") }
                            finish(home)
                        } catch { problem = error.localizedDescription }
                    }
                }.disabled(busy)
                if gate.flag("admissionOpen") {
                    NavigationLink("Delegate a task") { AssignmentView(workspace:workspace,agent:agent) }
                } else { Text("New tasks are paused.").foregroundStyle(.secondary) }
            }
            NavigationLink("Routines") { RoutineView(workspace:workspace,agent:agent) }
            Button("Work and history") { page = .agent(agent.id) }
            if gate.flag("team") {
                Button("Profile and settings") { page = .profile(agent.id) }
                Button("Access rules") { page = .access(agent.id) }
            }
        }
        .navigationTitle(agent.text("name"))
        .sheet(item:$page) { WebPanel(workspace:workspace,page:$0) }
    }
}

private struct AssignmentView: View {
    let workspace: Workspace
    let agent: Record
    @State private var draft = Assignment()
    @State private var problem: String?
    @State private var confirming = false
    @State private var busy = false
    @State private var submitted: Record?
    private var folders: [Record] { workspace.folders.filter { f in
        f.flag("atlasDelegation") && workspace.devices.contains(where: { $0.id == f.text("deviceId") && $0.flag("online") })
    } }
    private func location(_ folder: Record) -> String {
        let host = workspace.devices.first { $0.id == folder.text("deviceId") }
        return "\(host?.text("name") ?? "") · \(folder.text("displayPath",folder.text("name")))"
    }
    private var target: String {
        guard draft.destination == "device_code", let folder = folders.first(where: { $0.id == draft.folder }) else {
            return agent.text("name")
        }
        return location(folder) + (draft.worktree ? " · New worktree":" · Direct edits")
    }

    var body: some View {
        Form {
            if let submitted {
                Section("Task submitted") {
                    NavigationLink { TaskDetail(workspace:workspace,initial:submitted) } label: { WorkRow(task:submitted) }
                }
            } else {
                if let problem { Text(problem).foregroundStyle(.red) }
                Section("Task for \(agent.text("name"))") {
                    TextField("Objective",text:$draft.objective,axis:.vertical).lineLimit(3...8)
                    TextField("Success criteria, one per line",text:$draft.acceptance,axis:.vertical).lineLimit(2...6)
                }
                if agent.text("kind") == "atlas" {
                    Picker("Run on",selection:$draft.destination) {
                        Text("Private session").tag("private")
                        Text("Connected computer").tag("device_code")
                    }
                    if draft.destination == "device_code" {
                        Picker("Approved folder",selection:$draft.folder) {
                            Text("Choose a folder").tag("")
                            ForEach(folders) { folder in Text(location(folder)).tag(folder.id) }
                        }
                        if folders.isEmpty { Text("Enable Atlas delegation locally for a folder on a connected computer.").font(.caption) }
                        Toggle("New Git worktree",isOn:$draft.worktree)
                    }
                }
                Button("Review task") { confirming = true }
                    .disabled(draft.objective.trimmingCharacters(in:.whitespacesAndNewlines).isEmpty ||
                              (draft.destination == "device_code" && !folders.contains(where:{$0.id == draft.folder})))
            }
        }
        .formStyle(.grouped).disabled(busy).interactiveDismissDisabled(busy)
        .navigationTitle("Delegate")
        .onAppear { if agent.text("kind") == "specialist" { draft.destination = "specialist" } }
        .onChange(of:draft) { old, new in if old.requestID == new.requestID { draft.requestID = UUID().uuidString } }
        .confirmationDialog("Send task to \(target)?",isPresented:$confirming,titleVisibility:.visible) {
            Button("Send task") { send() }
            Button("Cancel",role:.cancel) {}
        } message: { Text(draft.objective) }
    }

    private func send() {
        busy = true
        Task {
            defer { busy = false }
            do {
                if draft.destination == "device_code" { await workspace.refresh() }
                let change = try draft.change(for:agent,folders:workspace.folders,computers:workspace.devices)
                let task = try await change.send(using:workspace.api).object("task")
                guard !task.id.isEmpty else { throw CoreError("Task could not be confirmed. Retry without changing the instructions.") }
                submitted = task
            } catch { problem = error.localizedDescription }
        }
    }
}

private struct WorkRow: View {
    let task: Record
    var body: some View {
        VStack(alignment:.leading,spacing:4) {
            Text(task.text("title",task.text("objective"))).lineLimit(2)
            Text(task.text("state").replacingOccurrences(of:"_",with:" ").capitalized)
                .foregroundStyle(.secondary).font(.caption)
        }
    }
}

private struct TaskDetail: View {
    let workspace: Workspace
    let initial: Record
    @State private var updated: Record?
    @State private var page: ServerPage?
    @State private var key = UUID().uuidString
    @State private var message = ""
    @State private var problem: String?
    @State private var busy = false
    @State private var pending: WorkAction?
    @State private var confirm = false
    private var task: Record { updated ?? initial }
    var body: some View {
        List {
            if let problem { Text(problem).foregroundStyle(.red) }
            Section(task.text("state").capitalized) {
                Text(task.text("objective"))
                ForEach(Array(task.strings("acceptance").enumerated()),id:\.offset) { _, criterion in Text(criterion) }
                if !task.text("reason").isEmpty { Text(task.text("reason")) }
                Button("Review files, approvals and results") { page = .task(task.id) }
            }
            if !["completed","cancelled"].contains(task.text("state")) {
                Section("Guide this task") {
                    TextField("Message or new objective",text:$message,axis:.vertical).lineLimit(2...6)
                    Button("Send message") { apply(.message(message)) }.disabled(message.isEmpty)
                    Button("Change objective") { pending = .redirect(message); confirm = true }.disabled(message.isEmpty)
                    if ["waiting","recovery","needs_input","failed"].contains(task.text("state")) {
                        Button("Resume") { pending = .resume; confirm = true }
                    }
                    Button("Stop task",role:.destructive) { pending = .stop; confirm = true }
                }
            }
        }
        .navigationTitle("Task")
        .disabled(busy)
        .onChange(of:message) { key = UUID().uuidString }
        .task { await refresh() }.refreshable { await refresh() }
        .confirmationDialog("Apply this change to the task?", isPresented:$confirm,titleVisibility:.visible) {
            Button("Confirm") { if let pending { apply(pending) } }
            Button("Cancel", role:.cancel) {}
        }
        .sheet(item:$page,onDismiss:{Task {await refresh()} }) { WebPanel(workspace:workspace,page:$0) }
    }
    private func refresh() async {
        do {
            let next = try await workspace.api.call("/api/agent-tasks/\(initial.id)").object("task")
            guard next.id == initial.id else { throw CoreError("Task unavailable.") }
            updated = next
            problem = nil
        } catch { problem = error.localizedDescription }
    }
    private func apply(_ action: WorkAction) {
        busy = true
        Task {
            defer { busy = false }
            do {
                _ = try await action.change(for:task,key:key).send(using:workspace.api)
                key = UUID().uuidString; message = ""
                await refresh()
            } catch { problem = error.localizedDescription }
        }
    }
}
