// SPDX-License-Identifier: GPL-3.0-only
import SwiftUI
import AdastrionClient

/// Schedules and webhooks that send prompts into a chat.
struct AutomationsView: View {
    let workspace: Workspace
    @State private var jobs: [Record]?
    @State private var problem: String?
    private var chats: [Record] { workspace.chats.filter { $0.execution.fields.isEmpty && $0.text("continuousRunId").isEmpty && !$0.archived } }

    var body: some View {
        List {
            Text("Send prompts into a chat on a schedule or from another app.").font(.callout)
            if chats.isEmpty { Text("Create a chat or agent chat first to choose where prompts run.").foregroundStyle(.secondary) }
            Problem(text:problem)
            if jobs == nil && problem == nil { ProgressView() }
            if jobs?.isEmpty == true { Text("No automations yet. Add a schedule for a repeated prompt, or a webhook another app can call.").foregroundStyle(.secondary) }
            ForEach(jobs ?? []) { job in
                NavigationLink { AutomationDetail(workspace:workspace,initial:job) } label: {
                    HStack {
                        Image(systemName:job.text("kind") == "webhook" ? "link" : job.text("kind") == "once" ? "calendar" : "clock")
                        VStack(alignment:.leading,spacing:2) {
                            Text(job.text("name"))
                            Text((workspace.chats.first { $0.id == job.text("chatId") }?.title ?? "Chat") + " · " + AutomationDetail.schedule(job))
                                .font(.caption).foregroundStyle(.secondary)
                        }
                        Spacer()
                        if job.flag("canManage") {
                            Toggle("\(job.text("name")) on",isOn:Binding(get:{ job.flag("enabled") },set:{ toggle(job,$0) })).labelsHidden()
                        } else { Text(AutomationDetail.state(job)).font(.caption) }
                    }
                }.accessibilityIdentifier("automation-" + job.id)
            }
        }
        .navigationTitle("Automations")
        .toolbar {
            NavigationLink { AutomationEditor(workspace:workspace,job:nil,chats:chats) } label: { Label("New automation",systemImage:"plus") }
                .disabled(chats.isEmpty)
        }
        .task { await load() }.refreshable { await load() }
    }

    private func toggle(_ job: Record, _ on: Bool) {
        Task {
            do { _ = try await AutomationAction.toggle(on).change(for:job).send(using:workspace.api); await load() }
            catch { problem = error.localizedDescription }
        }
    }

    private func load() async {
        do { jobs = try await workspace.api.call("/api/automations").records("automations"); problem = nil }
        catch { problem = error.localizedDescription }
    }
}

struct AutomationDetail: View {
    let workspace: Workspace
    let initial: Record
    @Environment(\.dismiss) private var dismiss
    @State private var job: Record?
    @State private var runs: [Record]?
    @State private var token: String?
    @State private var problem: String?
    @State private var busy = false
    @State private var deleting = false
    /// The webhook whose token "New token" would replace, as it was when tapped.
    @State private var rotating: Record?
    private var current: Record { job ?? initial }

    static func state(_ job: Record) -> String {
        job.flag("enabled") ? job.text("kind") == "webhook" ? "Listening" : job.text("nextRunAt").isEmpty ? "Finishing" : "Scheduled" : "Paused"
    }
    static func schedule(_ job: Record) -> String {
        switch job.text("kind") {
        case "webhook": "Webhook"
        case "once": "Once · " + (ISOTime.date(job.text("runAt")).map { at in
            var style = Date.FormatStyle(date:.abbreviated,time:.shortened)
            style.timeZone = TimeZone(identifier:job.text("timeZone")) ?? .current
            return at.formatted(style) + " · " + job.text("timeZone").replacingOccurrences(of:"_",with:" ")
        } ?? job.text("runAt"))
        default: job.text("cron") + " · " + job.text("timeZone").replacingOccurrences(of:"_",with:" ")
        }
    }

    var body: some View {
        Form {
            Problem(text:problem)
            if !current.text("message").isEmpty { Text(current.text("message")).foregroundStyle(.orange) }
            if let token {
                Section("Webhook credentials") {
                    Text("Copy the token now. It is shown once.").font(.caption)
                    Text(verbatim:url).font(.caption.monospaced()).textSelection(.enabled)
                    Text(verbatim:token).font(.caption.monospaced()).textSelection(.enabled)
                    Button("Done") { self.token = nil }
                }
            }
            Section("Automation") {
                if current.flag("canManage") {
                    Toggle("On",isOn:Binding(get:{ current.flag("enabled") },set:{ v in act(.toggle(v)) }))
                    if !current.flag("enabled") { Text("Paused: nothing is sent until you turn it on.").font(.caption) }
                } else { LabeledContent("State",value:Self.state(current)) }
                if current.text("kind") != "webhook" { LabeledContent("Schedule",value:Self.schedule(current)) }
                if current.flag("enabled") && current.text("kind") == "cron" && !current.text("nextRunAt").isEmpty {
                    LabeledContent("Next run",value:current.text("nextRunAt"))
                }
                LabeledContent("Chat",value:workspace.chats.first { $0.id == current.text("chatId") }?.title ?? "Chat")
                LabeledContent(current.text("kind") == "webhook" ? "Saved prompt" : "Prompt",
                               value:current.text("prompt").isEmpty ? "None: each request sends its own text." : current.text("prompt"))
                if current.flag("canManage") {
                    Button("Run now") { act(.run) }.disabled(current.text("prompt").trimmingCharacters(in:.whitespacesAndNewlines).isEmpty)
                }
            }
            if current.text("kind") == "webhook" {
                Section("Webhook") {
                    Text(verbatim:url).font(.caption.monospaced()).textSelection(.enabled)
                    if current.flag("canManage") { Button("New token…") { rotating = current } }
                    Text("Shown once when it is made. A new one stops the old one.").font(.caption)
                }
            }
            Section("Runs") {
                if runs == nil { ProgressView() }
                if runs?.isEmpty == true { Text("No runs yet.").foregroundStyle(.secondary) }
                ForEach((runs ?? []).prefix(10)) { run in
                    HStack {
                        VStack(alignment:.leading) {
                            Text(TaskWords.words(run.text("status")))
                            Text(run.text("createdAt")).font(.caption2).foregroundStyle(.secondary)
                            if !run.text("message").isEmpty { Text(run.text("message")).font(.caption) }
                        }
                        Spacer()
                        if run.text("status") == "queued" && current.flag("canManage") { Button("Cancel prompt") { act(.cancel(run)) } }
                    }
                }
            }
            if current.flag("canManage") {
                Section {
                    NavigationLink("Edit") { AutomationEditor(workspace:workspace,job:current,chats:[]) }
                    Button("Delete automation",role:.destructive) { deleting = true }
                }
            }
        }
        .formStyle(.grouped).disabled(busy)
        .navigationTitle(current.text("name"))
        .task { await load() }.refreshable { await load() }
        .confirmationDialog("Delete automation?",isPresented:$deleting,titleVisibility:.visible) {
            Button("Delete",role:.destructive) { act(.delete) }
            Button("Cancel",role:.cancel) {}
        } message: { Text("Future triggers and queued prompts are removed. A prompt already running carries on in its chat.") }
        .confirmationDialog("Replace the token of “\(rotating?.text("name") ?? "")”?",isPresented:Binding(get:{rotating != nil},set:{ if !$0 { rotating = nil } }),
                            titleVisibility:.visible,presenting:rotating) { hook in
            Button("Replace token",role:.destructive) { act(.newToken,hook) }
            Button("Cancel",role:.cancel) {}
        } message: { _ in Text("The current token stops working at once. Apps that call this webhook fail until you give them the new one, shown once.") }
    }

    private var url: String { workspace.api.origin.url.absoluteString + "/api/webhooks/" + current.id }

    private func load() async {
        do {
            job = try await workspace.api.call("/api/automations").records("automations").first { $0.id == initial.id }
            if job == nil { throw CoreError("It was deleted, or you can no longer see it.") }
            runs = try await workspace.api.call("/api/automations/\(initial.id)/runs").records("runs")
            problem = nil
        } catch { problem = error.localizedDescription }
    }

    private func act(_ action: AutomationAction, _ target: Record? = nil) {
        busy = true
        Task {
            defer { busy = false }
            do {
                let result = try await action.change(for:target ?? current).send(using:workspace.api)
                if case .delete = action { dismiss(); return }
                if case .newToken = action { token = result.text("token") }
                await load()
            } catch { problem = error.localizedDescription }
        }
    }
}

/// A new or changed automation: the fields only make sense together, so one Save.
struct AutomationEditor: View {
    let workspace: Workspace
    let job: Record?
    let chats: [Record]
    @Environment(\.dismiss) private var dismiss
    @State private var form = AutomationForm()
    @State private var recurrence = Recurrence.weekdays(hour:9,minute:0)
    @State private var time = Calendar.current.date(bySettingHour:9,minute:0,second:0,of:Date()) ?? Date()
    @State private var problem: String?
    @State private var busy = false
    @State private var token: String?
    @State private var loaded = false

    var body: some View {
        Form {
            Problem(text:problem)
            if let token {
                Section("Webhook credentials") {
                    Text("Copy the token now. It is shown once.").font(.caption)
                    Text(verbatim:token).font(.caption.monospaced()).textSelection(.enabled)
                    Button("Done") { dismiss() }
                }
            }
            Section {
                TextField("Name",text:$form.name)
                if job == nil {
                    Picker("Destination chat",selection:$form.chatId) {
                        Text("Choose a chat").tag("")
                        ForEach(chats) { Text($0.title).tag($0.id) }
                    }
                    Picker("Trigger",selection:$form.kind) {
                        Text("Repeat").tag("cron")
                        Text("Once").tag("once")
                        Text("Webhook").tag("webhook")
                    }
                }
                TextField(form.kind == "webhook" ? "Saved prompt (optional)" : "Prompt",text:$form.prompt,axis:.vertical).lineLimit(3...10)
            }
            if form.kind == "cron" {
                Section("Repeat") {
                    Picker("Repeat",selection:Binding(get:{ kind },set:{ choose($0) })) {
                        ForEach(0..<Recurrence.steps.count,id:\.self) { i in Text(Recurrence.steps[i].1).tag(Recurrence.steps[i].0) }
                        Text("Every hour").tag("hourly")
                        Text("Every day").tag("daily")
                        Text("Weekdays").tag("weekdays")
                        Text("Every week").tag("weekly")
                        Text("Custom (cron)").tag("custom")
                    }
                    switch recurrence {
                    case .hourly(let m):
                        Stepper("Minute past the hour: \(m)",value:Binding(get:{ m },set:{ recurrence = .hourly(minute:$0); sync() }),in:0...59)
                    case .daily, .weekdays:
                        DatePicker("Time",selection:Binding(get:{ time },set:{ time = $0; choose(kind) }),displayedComponents:.hourAndMinute)
                    case .weekly(let day,_,_):
                        Picker("Day",selection:Binding(get:{ day },set:{ recurrence = .weekly(day:$0,hour:hm.0,minute:hm.1); sync() })) {
                            ForEach(0..<7,id:\.self) { Text(Calendar.current.weekdaySymbols[$0]).tag($0) }
                        }
                        DatePicker("Time",selection:Binding(get:{ time },set:{ time = $0; choose(kind) }),displayedComponents:.hourAndMinute)
                    case .custom(let text):
                        TextField("Cron expression",text:Binding(get:{ text },set:{ recurrence = .custom($0); sync() }))
                            .font(.body.monospaced())
                        Text("Minute, hour, day of month, month, day of week.").font(.caption)
                    case .every: EmptyView()
                    }
                    TextField("Time zone",text:$form.timeZone)
                }
            } else if form.kind == "once" {
                Section {
                    if let zone = form.zone {
                        DatePicker("Run at",selection:Binding(get:{ form.runAt ?? Date() },set:{ form.runAt = $0 })).environment(\.timeZone,zone)
                        if form.runAt == nil { Text("Its saved time could not be read. Choose when it runs.").font(.caption).foregroundStyle(.orange) }
                    } else { Text("Enter a time zone this device knows, such as Europe/Bucharest, to choose the time.").font(.caption).foregroundStyle(.orange) }
                    TextField("Time zone",text:$form.timeZone)
                    Text("The time is in this zone.").font(.caption)
                }
            } else {
                Text("Save to get its URL and a token, shown once. A request’s text replaces the saved prompt.").font(.caption)
            }
            Button("Save automation") { save() }.disabled(token != nil).accessibilityIdentifier("automation-save")
        }
        .formStyle(.grouped).disabled(busy)
        .navigationTitle(job.map { "Edit " + $0.text("name") } ?? "New automation")
        .onAppear {
            guard !loaded else { return }
            loaded = true
            if let job { form = AutomationForm(job) } else {
                form.chatId = chats.first?.id ?? ""
                form.timeZone = workspace.account.text("timeZone",TimeZone.current.identifier)
            }
            recurrence = Recurrence(cron:form.cron)
            if case .daily(let h,let m) = recurrence { time = at(h,m) }
            if case .weekdays(let h,let m) = recurrence { time = at(h,m) }
            if case .weekly(_,let h,let m) = recurrence { time = at(h,m) }
        }
    }

    private var kind: String {
        switch recurrence {
        case .every(let step): step
        case .hourly: "hourly"
        case .daily: "daily"
        case .weekdays: "weekdays"
        case .weekly: "weekly"
        case .custom: "custom"
        }
    }
    private var hm: (Int,Int) { let c = Calendar.current.dateComponents([.hour,.minute],from:time); return (c.hour ?? 9, c.minute ?? 0) }
    private func at(_ h: Int, _ m: Int) -> Date { Calendar.current.date(bySettingHour:h,minute:m,second:0,of:Date()) ?? Date() }

    private func choose(_ value: String) {
        let (h, m) = hm
        switch value {
        case "hourly": recurrence = .hourly(minute:0)
        case "daily": recurrence = .daily(hour:h,minute:m)
        case "weekdays": recurrence = .weekdays(hour:h,minute:m)
        case "weekly":
            if case .weekly(let d,_,_) = recurrence { recurrence = .weekly(day:d,hour:h,minute:m) } else { recurrence = .weekly(day:1,hour:h,minute:m) }
        case "custom": recurrence = .custom(form.cron)
        default: recurrence = .every(value)
        }
        sync()
    }
    private func sync() { form.cron = recurrence.cron }

    private func save() {
        busy = true
        Task {
            defer { busy = false }
            do {
                let result = try await form.change(editing:job).send(using:workspace.api)
                if !result.text("token").isEmpty { token = result.text("token") } else { dismiss() }
            } catch { problem = error.localizedDescription }
        }
    }
}
