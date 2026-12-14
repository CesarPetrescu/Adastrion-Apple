// SPDX-License-Identifier: GPL-3.0-only
import SwiftUI
import AdastrionClient

enum PlanTab: String, CaseIterable, Identifiable {
    case milestones = "Milestones", checks = "Checks"
    var id: Self { self }
}

/// A run's Plan: its milestones and the checks that prove them, in two tabs. A person who controls an open run edits a
/// milestone and approves or dismisses a check the agent suggested; everyone else reads. Each write carries the revision
/// the person saw: a moved run is theirs to review, never retried.
struct ContinuousPlanView: View {
    let workspace: Workspace
    @Binding var run: Record
    /// Reads the run again (the run screen's guarded read).
    let changed: () async -> Void
    @State var tab: PlanTab
    @Environment(\.dismiss) private var dismiss
    @State private var activity = ScreenActivity()
    @State private var editing: Edit?
    @State private var draft = ""
    @State private var dismissing: Record?
    @State private var refreshing = false

    struct Edit: Equatable { let id: String; let seen: String }
    private var canEdit: Bool { ContinuousPlan.canEdit(run) }
    /// A write or a read is on its way: tabs, edits and decisions wait for it, so its answer cannot close a newer edit.
    private var pending: Bool { activity.busy || refreshing }

    var body: some View {
        List {
            Picker("Plan",selection:$tab) {
                ForEach(PlanTab.allCases) { Text($0.rawValue).tag($0) }
            }.pickerStyle(.segmented).labelsHidden().disabled(pending).accessibilityIdentifier("plan-tabs")
            if let problem = activity.problem { Text(problem).foregroundStyle(.red) }
            switch tab {
            case .milestones: milestones
            case .checks: checks
            }
        }
        .navigationTitle("Plan")
        .toolbar { ToolbarItem(placement:.confirmationAction) { Button("Done") { dismiss() }.disabled(activity.busy) } }
        .interactiveDismissDisabled(activity.busy)
        .refreshable {
            guard !pending else { return }
            refreshing = true
            await changed()
            refreshing = false
        }
        .onChange(of:tab) { editing = nil; activity.problem = nil }
        // an edit follows the run: once the plan can no longer change, the editor closes and says why
        .onChange(of:canEdit) { _, editable in
            guard !editable, editing != nil || dismissing != nil else { return }
            editing = nil
            dismissing = nil
            activity.problem = ContinuousPlan.closedReason(run)
        }
        .confirmationDialog("Dismiss “\(dismissing?.text("name") ?? "check")”?",
                            isPresented:Binding(get:{ dismissing != nil },set:{ if !$0 { dismissing = nil } }),
                            titleVisibility:.visible,presenting:dismissing) { check in
            Button("Dismiss check",role:.destructive) { send(.decideCheck(id:check.id,approve:false)) }
        } message: { _ in Text("The agent will not run this check.") }
    }

    // MARK: milestones

    @ViewBuilder private var milestones: some View {
        let items = run.records("requirements")
        Section {
            if items.isEmpty { Text("The agent plans the milestones in its first step.").foregroundStyle(.secondary) }
            ForEach(items) { item in milestone(item) }
        } header: { Text(ContinuousPlan.milestonesLine(items)).textCase(nil) }
    }

    private func milestone(_ item: Record) -> some View {
        VStack(alignment:.leading,spacing:6) {
            HStack(spacing:8) {
                Text(verbatim:item.id).font(.caption.monospaced()).foregroundStyle(.secondary)
                PlanPill(status:ContinuousPlan.milestoneStatus(item))
                if item.text("source") == "agent" { Text("Added by the agent").font(.caption).foregroundStyle(.secondary) }
                Spacer(minLength:0)
                if canEdit && editing?.id != item.id {
                    Button("Edit milestone \(item.id)",systemImage:"pencil") {
                        editing = Edit(id:item.id,seen:item.text("text"))
                        draft = item.text("text")
                        activity.problem = nil
                    }.labelStyle(.iconOnly).buttonStyle(.borderless).disabled(pending).accessibilityIdentifier("plan-edit-" + item.id)
                }
            }
            Text(item.text("text")).textSelection(.enabled)
            if canEdit, let edit = editing, edit.id == item.id { editor(item,edit) }
            if !item.text("evidence").isEmpty {
                Text(item.text("evidence")).font(.callout).foregroundStyle(.secondary).textSelection(.enabled)
            }
        }.padding(.vertical,2)
    }

    /// The text the editor opened with is the baseline: if the run's text moved since, nothing is sent.
    private func editor(_ item: Record, _ edit: Edit) -> some View {
        let value = draft.trimmingCharacters(in:.whitespacesAndNewlines)
        let stale = item.text("text") != edit.seen
        return VStack(alignment:.leading,spacing:8) {
            TextField("Milestone",text:$draft,axis:.vertical).lineLimit(2...8).textFieldStyle(.roundedBorder).disabled(pending)
                .onChange(of:draft) { _, text in
                    if text.count > ContinuousPlan.maxMilestone { draft = String(text.prefix(ContinuousPlan.maxMilestone)) }
                }
                .accessibilityIdentifier("plan-milestone-text")
            Text("A changed milestone is open again until the agent shows it is done.").font(.caption).foregroundStyle(.secondary)
            if stale { Text(ContinuousPlan.stale).font(.caption).foregroundStyle(.red) }
            HStack {
                Button("Save milestone") {
                    send(.editMilestone(id:edit.id,text:draft,seen:edit.seen)) { editing = nil }
                }.buttonStyle(.borderedProminent).disabled(pending || value.isEmpty || value == edit.seen || stale)
                    .accessibilityIdentifier("plan-milestone-save")
                Button("Cancel") { editing = nil; activity.problem = nil }.buttonStyle(.bordered).disabled(pending)
            }
        }
    }

    // MARK: checks

    @ViewBuilder private var checks: some View {
        let all = run.records("checks")
        Section {
            if canEdit && all.contains(where:ContinuousPlan.isSuggested) {
                Label("Read the command and what it runs against before you approve a suggested check.",systemImage:"exclamationmark.triangle")
                    .font(.callout).foregroundStyle(.orange)
            }
            if all.contains(where:ContinuousPlan.isEnabled) && !["finished","stopping"].contains(run.text("state")) {
                Label("Checks run when work is reported complete, and about hourly while the run monitors.",systemImage:"clock")
                    .font(.callout).foregroundStyle(.secondary)
            }
        } header: { Text(ContinuousPlan.checksLine(all)).textCase(nil) }
        ForEach(ContinuousPlan.ordered(all)) { check in Section { card(check) } }
    }

    @ViewBuilder private func card(_ check: Record) -> some View {
        HStack(alignment:.firstTextBaseline) {
            Text(check.text("name","Check")).font(.headline)
            Spacer(minLength:8)
            PlanPill(status:ContinuousPlan.checkStatus(check))
        }
        let milestoneId = check.text("milestoneId")
        if !milestoneId.isEmpty {
            let text = run.records("requirements").first(where:{ $0.id == milestoneId })?.text("text") ?? ""
            HStack(alignment:.firstTextBaseline,spacing:4) {
                Text(verbatim:milestoneId).font(.caption.monospaced())
                if !text.isEmpty { Text("· " + text).lineLimit(2) }
            }.font(.callout).foregroundStyle(.secondary)
        }
        Text(check.text("command")).font(.callout.monospaced()).textSelection(.enabled)
        if let last = ContinuousPlan.last(check) {
            let title = "Last result · " + when(last.text("at"))
            if last.number("exitCode") == nil && last.text("output").isEmpty {
                Text(title).font(.callout).foregroundStyle(.secondary)
            } else {
                DisclosureGroup(title) {
                    if let code = last.number("exitCode") { Text("Exit code \(code)").font(.caption) }
                    if !last.text("output").isEmpty {
                        Text(last.text("output")).font(.caption.monospaced()).textSelection(.enabled)
                    }
                }.font(.callout)
            }
        }
        if canEdit && ContinuousPlan.isSuggested(check) {
            HStack {
                Button("Approve check") { send(.decideCheck(id:check.id,approve:true)) }
                    .buttonStyle(.borderedProminent).accessibilityIdentifier("plan-approve-" + check.id)
                Button("Dismiss check",role:.destructive) { dismissing = check }
                    .buttonStyle(.bordered).accessibilityIdentifier("plan-dismiss-" + check.id)
            }.disabled(pending)
        }
    }

    // MARK: writes

    /// Sends at the revision on screen. The server's run is shown at once, then read again; a 409 reads the run again
    /// and asks the person to review it; any other refusal also re-reads, so a lost control shows as it is now.
    private func send(_ plan: ContinuousPlanChange, done: @escaping () -> Void = {}) {
        guard !pending else { return }
        activity.run {
            do {
                let reply = try await plan.change(run:run).send(using:workspace.api)
                if reply.object("run").id == run.id { run = reply.object("run") }
                done()
                await changed()
            } catch let error as CoreError where error.status != 0 {
                await changed()
                throw error.code == "revision_conflict" ? CoreError(ContinuousPlan.changed) : error
            }
        }
    }

    /// The device's short form without seconds; a time of today shows the time only.
    private func when(_ iso: String) -> String {
        guard let date = ISOTime.date(iso) else { return "" }
        if Calendar.current.isDateInToday(date) { return date.formatted(date:.omitted,time:.shortened) }
        let style: Date.FormatStyle = .dateTime.month(.abbreviated).day().hour().minute()
        return date.formatted(Calendar.current.isDate(date,equalTo:.now,toGranularity:.year) ? style : style.year())
    }
}

private struct PlanPill: View {
    let status: ContinuousPlan.Status
    private var color: Color {
        switch status.tone {
        case .ok: return .green
        case .warn: return .orange
        case .danger: return .red
        case .neutral: return .secondary
        }
    }
    var body: some View {
        Text(status.label).font(.caption.weight(.semibold)).padding(.horizontal,8).padding(.vertical,2)
            .background(color.opacity(0.15),in:Capsule()).foregroundStyle(color)
            .fixedSize()
    }
}
