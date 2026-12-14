// SPDX-License-Identifier: GPL-3.0-only
import SwiftUI
import AdastrionClient

/// Continuous work: long runs an administrator starts, pauses and stops (Core restricts it during rollout).
struct ContinuousView: View {
    let workspace: Workspace
    let project: Record
    @State private var list = Record()
    @State private var creating = false
    @State private var activity = ScreenActivity()

    var body: some View {
        List {
            if let problem = activity.problem { Text(problem).foregroundStyle(.red) }
            if list.fields.isEmpty && activity.problem == nil { ProgressView() }
            if list.flag("canStart") {
                Button("New run",systemImage:"plus") { creating = true }.accessibilityIdentifier("continuous-new")
            }
            Section("Runs") {
                let runs = list.records("runs")
                if runs.isEmpty && !list.fields.isEmpty { Text("No runs yet.").foregroundStyle(.secondary) }
                ForEach(runs) { run in
                    NavigationLink {
                        ContinuousRunView(workspace:workspace,project:project,run:run) { await load() }.adminOnly(workspace)
                    } label: {
                        VStack(alignment:.leading,spacing:3) {
                            Text(run.text("title",run.text("task"))).lineLimit(2)
                            Text(runState(run)).font(.caption).foregroundStyle(.secondary)
                        }
                    }
                }
            }
            Section { WebFallbackButton(workspace:workspace,page:.continuous(project.id)) }
        }
        .navigationTitle("Continuous work")
        .refreshable { await load() }
        .task { await load() }
        .sheet(isPresented:$creating) {
            NavigationStack { NewRunForm(workspace:workspace,project:project) { await load() } }
                #if os(macOS)
                .frame(minWidth:480,minHeight:460)
                #endif
        }
    }

    /// A 403 here means the admin role is gone: `workspace.admin` drops it, so this screen and the Projects link close.
    private func load() async {
        do { list = try await workspace.admin { try await workspace.api.call("/api/projects/\(project.id)/continuous") }; activity.problem = nil }
        catch { if (error as? CoreError)?.status == 403 { list = Record() }; activity.problem = error.localizedDescription }
    }
}

func runState(_ run: Record) -> String {
    var words = run.text("state").capitalized
    if !run.text("waitingReason").isEmpty { words += " · " + run.text("waitingReason").replacingOccurrences(of:"_",with:" ") }
    if !run.text("outcome").isEmpty { words += " · " + run.text("outcome").replacingOccurrences(of:"_",with:" ") }
    return words
}

private struct NewRunForm: View {
    let workspace: Workspace
    let project: Record
    let created: () async -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var task = ""
    @State private var title = ""
    @State private var model = ""
    @State private var minutes = 60
    @State private var activity = ScreenActivity()

    var body: some View {
        Form {
            if let problem = activity.problem { Text(problem).foregroundStyle(.red) }
            TextField("Task",text:$task,axis:.vertical).lineLimit(3...10)
            TextField("Title (optional)",text:$title)
            Picker("Model",selection:$model) {
                ForEach(workspace.models) { Text($0.text("label",$0.id)).tag($0.id) }
            }
            Picker("Work for",selection:$minutes) {
                ForEach(ContinuousAction.durations.indices,id:\.self) { i in
                    Text(ContinuousAction.durations[i].1).tag(ContinuousAction.durations[i].0)
                }
            }
            Section {
                Button("Start run") { create(start:true) }
                Button("Save draft") { create(start:false) }
            } footer: { Text("A run keeps working until its time is up or you stop it. It uses the chosen model's tokens.") }
        }
        .formStyle(.grouped)
        .disabled(activity.busy)
        .navigationTitle("New run")
        .toolbar { Button("Cancel") { dismiss() } }
        .onAppear { if model.isEmpty { model = workspace.models.first?.id ?? "" } }
    }

    private func create(start: Bool) {
        activity.run {
            do {
                _ = try await ContinuousAction.create(task:task,title:title,model:model,minutes:minutes,start:start)
                    .change(project:project.id).send(using:workspace.api)
            } catch let error as CoreError where error.status == 403 {
                // "not allowed to start" or a lost role: the guarded list read tells them apart and clears cached runs
                await created()
                throw error
            }
            await created()
            dismiss()
        }
    }
}

struct ContinuousRunView: View {
    let workspace: Workspace
    let project: Record
    @State var run: Record
    let changed: () async -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var detail = Record()
    @State private var activity = ScreenActivity()
    @State private var confirm: String?
    @State private var planStart: PlanTab?
    private let labels = ["start":"Start","pause":"Pause","resume":"Resume","retry":"Retry","stop":"Stop","delete":"Delete"]

    var body: some View {
        List {
            if let problem = activity.problem { Text(problem).foregroundStyle(.red) }
            Section {
                Text(run.text("title",run.text("task"))).font(.headline)
                LabeledContent("State",value:runState(run))
                LabeledContent("Model",value:run.text("model"))
                LabeledContent("Steps",value:"\(run.number("stepCount") ?? 0)")
                LabeledContent("Tokens",value:"\(run.number("tokensUsed") ?? 0)")
                if !run.text("summary").isEmpty { Text(run.text("summary")).font(.callout) }
            }
            let controls = ContinuousAction.controls(run)
            if !controls.isEmpty {
                Section("Controls") {
                    ForEach(controls,id:\.self) { name in
                        Button(labels[name] ?? name.capitalized,role:["stop","delete"].contains(name) ? .destructive : nil) {
                            if ["stop","delete"].contains(name) { confirm = name } else { act(name) }
                        }.accessibilityIdentifier("continuous-" + name)
                    }
                }
            }
            let checks = run.records("checks")
            Section("Plan") {
                Button { planStart = .milestones } label: { planRow(ContinuousPlan.milestonesLine(run.records("requirements")),"list.bullet") }
                    .buttonStyle(.plain).accessibilityIdentifier("continuous-plan")
                Button { planStart = .checks } label: { planRow(ContinuousPlan.checksLine(checks),"checkmark.seal") }
                    .buttonStyle(.plain).accessibilityIdentifier("continuous-checks")
                if ContinuousPlan.canEdit(run) && checks.contains(where:ContinuousPlan.isSuggested) {
                    Button("Review checks",systemImage:"exclamationmark.bubble") { planStart = .checks }
                        .accessibilityIdentifier("continuous-review-checks")
                }
            }
            let steps = detail.records("steps")
            if !steps.isEmpty {
                Section("Steps") {
                    ForEach(Array(steps.reversed())) { step in
                        VStack(alignment:.leading,spacing:3) {
                            Text("Step \(step.number("number") ?? 0) · " + step.text("state").capitalized).font(.subheadline)
                            if !step.text("summary").isEmpty { Text(step.text("summary")).font(.caption) }
                        }
                    }
                }
            }
            Section { WebFallbackButton(workspace:workspace,page:.continuous(project.id)) }
        }
        .navigationTitle("Run")
        .disabled(activity.busy)
        .refreshable { await reload() }
        .task { await reload() }
        .confirmationDialog((confirm == "delete" ? "Delete" : "Stop") + " this run?",
                            isPresented:Binding(get:{ confirm != nil },set:{ if !$0 { confirm = nil } }),titleVisibility:.visible) {
            Button(confirm == "delete" ? "Delete run" : "Stop run",role:.destructive) { if let confirm { act(confirm) } }
        }
        .sheet(item:$planStart) { start in
            NavigationStack { ContinuousPlanView(workspace:workspace,run:$run,changed:{ await reload() },tab:start) }
                #if os(macOS)
                .frame(minWidth:520,minHeight:520)
                #endif
        }
    }

    private func planRow(_ text: String, _ icon: String) -> some View {
        HStack {
            Label(text,systemImage:icon)
            Spacer()
            Image(systemName:"chevron.right").font(.caption.weight(.semibold)).foregroundStyle(.tertiary)
        }.contentShape(Rectangle())
    }

    private func act(_ name: String) {
        activity.run {
            let action: ContinuousAction = name == "delete" ? .delete : .control(name)
            do {
                let reply = try await action.change(project:project.id,run:run).send(using:workspace.api)
                await changed()
                if name == "delete" { dismiss(); return }
                if !reply.object("run").id.isEmpty { run = reply.object("run") }
                await reload()
            } catch let error as CoreError where error.status == 403 {
                // a control's 403 can also mean "not the owner or starter"; re-reading tells a lost role apart
                await reload()
                throw error
            }
        }
    }

    /// A 403 means the admin role is gone: the cached run and steps are cleared at once, then the screen closes.
    private func reload() async {
        do {
            detail = try await workspace.admin { try await workspace.api.call("/api/continuous/" + run.id) }
            if !detail.object("run").id.isEmpty { run = detail.object("run") }
        } catch let error as CoreError where error.status == 403 {
            detail = Record()
            planStart = nil
            run = Record(["id":run.id])
            activity.problem = "You no longer have access to this run."
            dismiss()
        } catch { activity.problem = error.localizedDescription }
    }
}
