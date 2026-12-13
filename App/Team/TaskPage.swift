// SPDX-License-Identifier: GPL-3.0-only
import SwiftUI
import AdastrionClient

enum TaskWords {
    static let states = ["queued":"Queued","preparing":"Preparing","running":"Working","waiting":"Waiting","needs_input":"Needs your input",
                         "recovery":"Needs review","completed":"Completed","failed":"Failed","cancelled":"Stopped"]
    static let reasons = ["capacity":"Waiting for a sandbox","coordinator_busy":"Waiting for the project coordinator","children":"Waiting for its subtasks",
        "consent":"Waiting for your consent","review":"Awaiting owner review","source_unavailable":"A source is unavailable","access_revoked":"Access removed",
        "feature_disabled":"Paused: Atlas is off","restart":"Waiting for the server to restart","browser_busy":"Waiting for the browser",
        "handoff":"Paused until you return the browser","browser_control":"You are in control of the browser",
        "device_unavailable":"Waiting for the computer to reconnect","device_pending":"Waiting to start on the computer",
        "workspace_unavailable":"The registered folder is unavailable","workspace_busy":"Another session is working in this folder",
        "computer_busy":"The computer is busy with other agents","update_pending":"Waiting for the companion update",
        "device_recovery":"Review the interrupted coding session","human_control":"You are in control of the coding session",
        "human_paused":"Paused until you return control to Atlas","timer":"Waiting for its check-in"]
    static let events = ["created":"Created","consent":"Consent requested","consent_approved":"Consent given","consent_declined":"Consent declined",
        "review":"Awaiting owner review","redirected":"Redirected","resumed":"Resumed","stale":"Superseded result","message":"Message",
        "message_response":"Reply","access_revoked":"Access removed","wake_failed":"Update not delivered","prepare_timeout":"Preparation timed out",
        "handoff":"Browser taken over","handoff_paused":"Browser handoff paused","returned":"Browser returned","decided_itself":"Decided without you",
        "consent_ruled":"Shared by your rule"]
    static func words(_ s: String) -> String { s.replacingOccurrences(of:"_",with:" ").capitalized }
    static func label(_ t: Record) -> String {
        let state = t.text("state"), why = reasons[t.text("reason")]
        if state == "needs_input", !t.object("blocker").text("kind").isEmpty {
            return ["checks":"Completion checks failed","evidence":"Cannot verify completion","blocked":"Agent is blocked",
                    "question":"Answer needed"][t.object("blocker").text("kind")] ?? "Task paused"
        }
        if state == "waiting", let why { return why }
        if state == "failed", let why { return "Failed · " + why }
        return states[state] ?? words(state)
    }
    static func title(_ t: Record) -> String {
        let line = t.text("objective").split(separator:"\n").first.map(String.init) ?? "Task"
        return t.text("title",line.count > 80 ? String(line.prefix(79)) + "…" : line)
    }
    static func ended(_ t: Record) -> Bool { ["completed","failed","cancelled"].contains(t.text("state")) }
    static func resumable(_ t: Record) -> Bool {
        let s = t.text("state"), r = t.text("reason")
        return t.text("destination") != "research" && (s == "needs_input" || s == "recovery" ||
            s == "waiting" && (r == "access_revoked" || t.text("destination") == "device_code" && r == "device_recovery"))
    }
}

/// A coworker's tasks ("Work and history").
struct AgentTasks: View {
    let workspace: Workspace
    let profile: String
    var finish: (Record?) -> Void = { _ in }
    @State private var tasks: [Record]?
    @State private var problem: String?
    var body: some View {
        List {
            Problem(text:problem)
            if tasks == nil && problem == nil { ProgressView() }
            if tasks?.isEmpty == true { Text("No tasks yet.").foregroundStyle(.secondary) }
            ForEach(tasks ?? []) { task in
                NavigationLink { TaskPage(workspace:workspace,id:task.id,finish:finish) } label: {
                    VStack(alignment:.leading,spacing:4) {
                        Text(TaskWords.title(task)).lineLimit(2)
                        Text(TaskWords.label(task)).font(.caption).foregroundStyle(.secondary)
                    }
                }
            }
        }
        .navigationTitle("Work and history")
        .task { await load() }.refreshable { await load() }
    }
    private func load() async {
        do { tasks = try await workspace.api.call("/api/agent-tasks",query:["profileId":profile]).records("tasks"); problem = nil }
        catch { problem = error.localizedDescription }
    }
}

/// One task: its state, the decision it waits for, its result and evidence, its work and its activity.
struct TaskPage: View {
    let workspace: Workspace
    let id: String
    var finish: (Record?) -> Void = { _ in }
    @State private var detail = Record()
    @State private var events: [Record] = []
    @State private var problem: String?
    @State private var busy = false
    @State private var message = ""
    @State private var key = UUID().uuidString
    @State private var pending: WorkAction?
    @State private var question = ""
    @State private var inspect: Record?
    @State private var skill: String?
    private var task: Record { detail.object("task") }
    private var links: [Record] { detail.records("links") }
    private var codeChat: Record? {
        guard task.text("destination") == "device_code",
              let chat = links.last(where: { $0.text("purpose") == "dispatch" && $0.text("kind") == "device" })?.text("chatId") else { return nil }
        return workspace.chats.first { $0.id == chat }
    }
    private var conversation: Record? {
        let id = links.last(where: { $0.text("purpose") == "dispatch" && ["session","delegate","device","coordinator"].contains($0.text("kind"))
            && $0.text("state") != "stale" && !$0.text("chatId").isEmpty })?.text("chatId")
        return workspace.chats.first { $0.id == id }
    }

    var body: some View {
        List {
            Problem(text:problem)
            if task.id.isEmpty { if problem == nil { ProgressView() } } else { content }
        }
        .navigationTitle("Task")
        .disabled(busy)
        .task { await load() }.refreshable { await load() }
        .onChange(of:message) { key = UUID().uuidString }
        .confirmationDialog(question,isPresented:Binding(get:{pending != nil},set:{ if !$0 { pending = nil } }),titleVisibility:.visible,presenting:pending) { action in
            Button("Confirm") { control(action) }
            Button("Cancel",role:.cancel) {}
        }
        .sheet(item:$inspect) { chat in NavigationStack { FileInspector(workspace:workspace,chat:chat) } }
        .navigationDestination(item:$skill) { SkillReview(workspace:workspace,id:$0) }
    }

    @ViewBuilder private var content: some View {
        Section {
            Text(TaskWords.label(task)).font(.caption.bold())
                .foregroundStyle(task.text("state") == "failed" ? Color.red : ["needs_input","recovery","waiting"].contains(task.text("state")) ? Color.orange : Color.secondary)
            Text(TaskWords.title(task)).font(.headline)
            Text("Revision \(task.number("revision") ?? 0) · attempt \(task.number("attempt") ?? 0)").font(.caption).foregroundStyle(.secondary)
            if !task.object("blocker").text("message").isEmpty { Text(task.object("blocker").text("message")) }
            DisclosureGroup("Full instructions") { Text(task.text("objective")).textSelection(.enabled) }
            ForEach(task.strings("acceptance"),id:\.self) { Text("• " + $0).font(.callout).foregroundStyle(.secondary) }
        }
        if task.text("state") == "waiting" && task.text("reason") == "consent" {
            if let package = ConsentPackage(events:events) {
                ConsentCard(workspace:workspace,task:task,package:package) { await load() }
            } else { Section { Text("Loading the package…").foregroundStyle(.secondary) } }
        }
        if ["needs_input","recovery"].contains(task.text("state")) || task.text("reason") == "device_recovery" {
            Section(task.text("state") == "recovery" || task.text("reason") == "device_recovery" ? "Execution needs review" : "Task paused") {
                Text(task.object("blocker").text("message","The run ended before completion was confirmed."))
                Text("Review what already ran, then resume this task here if you want it to continue. A new attempt may repeat unfinished steps.").font(.caption)
            }
        }
        if conversation != nil || codeChat != nil {
            Section("Conversation") {
                if let conversation { Button("Open task conversation",systemImage:"bubble.left.and.bubble.right") { finish(conversation) } }
                if let chat = codeChat {
                    let mine = workspace.controller.owns(chat.execution.object("controller"))
                    let returning = ["human_control","human_paused"].contains(task.text("reason"))
                    if !TaskWords.ended(task) && workspace.canControl(chat) {
                        Button(returning || mine ? "Return to Atlas" : "Take control") {
                            Task { await workspace.control(chat,take:!(returning || mine)); await load() }
                        }
                    }
                    Button("Review changes",systemImage:"doc.text.magnifyingglass") { inspect = chat }
                }
            }
        }
        result
        if !TaskWords.ended(task) { controls }
        if task.text("state") == "completed" {
            Section { Button("Save as skill",systemImage:"graduationcap") { draftSkill() } }
        }
        if !links.filter({ $0.text("purpose") == "dispatch" }).isEmpty {
            Section("Work") {
                ForEach(links.filter { $0.text("purpose") == "dispatch" }) { link in
                    VStack(alignment:.leading,spacing:2) {
                        Text(TaskWords.words(link.text("kind")) + " · " + link.text("state"))
                        let verdict = link.flag("verified") ? "Verified" : link.flag("stale") ? "Stale: changed after the report" :
                            link.text("reportedResult").isEmpty ? "" : "Reported, not independently verified"
                        if !verdict.isEmpty { Text(verdict).font(.caption) }
                        if !link.text("reportedResult").isEmpty { Text(String(link.text("reportedResult").prefix(200))).font(.caption).foregroundStyle(.secondary) }
                    }
                }
            }
        }
        if !task.records("refs").isEmpty {
            Section("Sources") {
                ForEach(Array(task.records("refs").enumerated()),id:\.offset) { _, ref in
                    Text(ref.text("title",ref.text("locator"))) + Text(" · " + TaskWords.words(ref.text("status","current"))).foregroundColor(.secondary)
                }
            }
        }
        if !events.isEmpty {
            Section("Activity") {
                ForEach(Array(events.reversed().enumerated()),id:\.offset) { _, event in
                    VStack(alignment:.leading,spacing:2) {
                        Text(TaskWords.events[event.text("kind")] ?? TaskWords.states[event.text("kind")] ?? TaskWords.words(event.text("kind"))).font(.subheadline)
                        if !event.text("summary").isEmpty { Text(event.text("summary")).font(.caption).foregroundStyle(.secondary).lineLimit(4) }
                    }
                }
            }
        }
    }

    @ViewBuilder private var result: some View {
        let result = task.object("result")
        let text = result.text("text",result.text("evidence",result.text("summary",task.text("result"))))
        if !text.isEmpty {
            Section(result.text("label","Result")) {
                Text(text).textSelection(.enabled)
                if !result.text("evidence").isEmpty && result.text("evidence") != text {
                    DisclosureGroup("Evidence") { Text(verbatim:result.text("evidence")).font(.system(.caption,design:.monospaced)).textSelection(.enabled) }
                }
                if links.contains(where: { $0.text("kind") == "device" && $0.flag("stale") }) {
                    Text("The files have changed since this result was recorded.").foregroundStyle(.orange).font(.caption)
                }
                ForEach(Array(result.records("checks").enumerated()),id:\.offset) { _, check in
                    let exit = check.number("exitCode").map { "Exit \($0)" } ?? "No exit code"
                    Text(verbatim:"\(check.text("command")) · \(check.flag("passed") ? "Passed" : "Failed") · \(exit) · \(check.number("durationMs") ?? 0) ms")
                        .font(.system(.caption,design:.monospaced))
                }
                ForEach(result.strings("files"),id:\.self) { path in
                    if let chat = codeChat { Button(path) { inspect = chat }.font(.caption.monospaced()) } else { Text(path).font(.caption.monospaced()) }
                }
            }
        }
    }

    @ViewBuilder private var controls: some View {
        Section("Guide this task") {
            if task.text("destination") != "research" {
                TextField("Message or new objective",text:$message,axis:.vertical).lineLimit(2...6)
                Button("Send message") { apply(.message(message)) }.disabled(message.trimmingCharacters(in:.whitespacesAndNewlines).isEmpty)
                Button("Redirect") { question = "Change the objective of this task?"; pending = .redirect(message) }
                    .disabled(message.trimmingCharacters(in:.whitespacesAndNewlines).isEmpty)
            }
            if TaskWords.resumable(task) {
                Button("Resume task") {
                    question = "Resume this task? Review what already ran before continuing. A new attempt may repeat unfinished actions."
                    pending = .resume
                }
            }
            Button("Stop",role:.destructive) { question = "Stop this task?"; pending = .stop }
        }
    }

    private func load() async {
        do {
            let next = try await workspace.api.call("/api/agent-tasks/\(id)")
            guard next.object("task").id == id else { throw CoreError("This task is not available.") }
            detail = next
            events = try await workspace.api.call("/api/agent-tasks/\(id)/events",query:["after":"0"]).records("events")
            problem = nil
            if let last = next.object("task").number("lastSeq"), last > (next.object("task").number("seenSeq") ?? 0) {
                _ = try? await workspace.api.call("/api/agent-tasks/\(id)/seen","POST",["seq":last])
            }
        } catch { problem = error.localizedDescription }
    }

    private func control(_ action: WorkAction) { apply(action) }

    private func apply(_ action: WorkAction) {
        busy = true
        Task {
            defer { busy = false }
            do {
                _ = try await action.change(for:task,key:key).send(using:workspace.api)
                key = UUID().uuidString
                message = ""
                await load()
            } catch { problem = error.localizedDescription }
        }
    }

    private func draftSkill() {
        busy = true
        Task {
            defer { busy = false }
            do {
                let made = try await SkillAction.draft.change(for:task).send(using:workspace.api).object("skill")
                guard !made.id.isEmpty else { throw CoreError("The draft could not be confirmed.") }
                skill = made.id
            } catch { problem = error.localizedDescription }
        }
    }
}

/// The exact package a task would share, whole, and the decision about it.
struct ConsentCard: View {
    let workspace: Workspace
    let task: Record
    let package: ConsentPackage
    let decided: () async -> Void
    @State private var key = UUID().uuidString
    @State private var busy = false
    @State private var problem: String?
    @State private var confirmProject = false
    private var device: Bool { task.text("destination") == "device_code" }
    private var project: String { workspace.projects.first { $0.id == task.text("projectId") }?.text("name") ?? "the project" }
    private var computer: String { workspace.devices.first { $0.id == task.object("target").text("deviceId") }?.text("name") ?? "the computer" }
    private var folder: String { workspace.folders.first { $0.id == task.object("target").text("workspaceId") }?.text("name") ?? "the registered folder" }

    var body: some View {
        Section(device ? "Allow this task on \(computer)?" : "Send this task to \(project)?") {
            Problem(text:problem)
            Text(device ? "This task will run in \(folder) on \(computer). The context shown below goes to that computer."
                 : "Members of the project can see what this task sends there: exactly what is below, nothing else.").font(.callout)
            if device && !package.pending.isEmpty {
                VStack(alignment:.leading,spacing:4) {
                    Text("Projects: " + package.pending.map { $0.text("name") }.joined(separator:", ")).bold()
                    Text("Atlas has read these projects. Their context may be included even when no files are attached.").font(.caption)
                }
                NavigationLink("Manage project permissions") { PermissionsView(workspace:workspace,folder:task.object("target").text("workspaceId")) }
            }
            Text(package.objective).textSelection(.enabled)
            ForEach(package.acceptance,id:\.self) { Text("• " + $0).font(.callout).foregroundStyle(.secondary) }
            ForEach(Array(package.sources.enumerated()),id:\.offset) { _, source in
                let personal = source.text("projectId").isEmpty
                VStack(alignment:.leading,spacing:2) {
                    Text([source.text("title",source.text("locator","Source")),personal ? "Personal" : "Project",TaskWords.words(source.text("status","current"))].joined(separator:" · "))
                        .font(.subheadline.bold()).foregroundStyle(personal ? Color.orange : Color.primary)
                    if !source.text("excerpt").isEmpty { Text(source.text("excerpt")).font(.caption).foregroundStyle(.secondary).textSelection(.enabled) }
                }
            }
            Text("Package " + String(package.digest.prefix(12))).font(.caption2.monospaced()).foregroundStyle(.secondary)
            Button(device ? "Allow this task once" : "Send this task") { decide(.allow) }.accessibilityIdentifier("consent-allow")
            if Decision.alwaysProject(revision:0).offered(for:task,package:package) {
                Button("Always allow for this project") { confirmProject = true }
            }
            if Decision.allowProjects.offered(for:task,package:package) {
                Button("Always allow these projects in this folder") { decide(.allowProjects) }
            }
            Button("Cancel task",role:.destructive) { decide(.decline) }.accessibilityIdentifier("consent-decline")
        }
        .disabled(busy)
        .confirmationDialog("Always allow for \(project)?",isPresented:$confirmProject,titleVisibility:.visible) {
            Button("Always allow") { alwaysProject() }
            Button("Cancel",role:.cancel) {}
        } message: {
            Text("Atlas may include your personal material in tasks it sends to \(project) without asking. Members of the project can see it. You can change this in Access.")
        }
    }

    private func decide(_ decision: Decision) {
        busy = true
        Task {
            defer { busy = false }
            do {
                _ = try await decision.change(for:task,package:package,key:key).send(using:workspace.api)
                key = UUID().uuidString
                problem = nil
                await decided()
            } catch {
                problem = error.localizedDescription
                if (error as? CoreError)?.code == "consent_stale" { await decided() }
            }
        }
    }

    private func alwaysProject() {
        busy = true
        Task {
            // the person's personal_share rule for this project, at the revision the server holds (0: none yet)
            let rules = (try? await workspace.api.call("/api/reach/projects/\(task.text("projectId"))").records("rules")) ?? []
            let revision = rules.first { $0.text("capability") == "personal_share" && $0.text("level") == "project" }?.number("revision") ?? 0
            busy = false
            decide(.alwaysProject(revision:revision))
        }
    }
}
