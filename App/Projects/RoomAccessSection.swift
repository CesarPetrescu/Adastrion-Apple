// SPDX-License-Identifier: GPL-3.0-only
import SwiftUI
import AdastrionClient

/// Group chat settings → Access: one row to your rules here, hidden where the server has no Access (404).
struct RoomAccessSection: View {
    let workspace: Workspace
    let project: String
    let room: String
    @State private var view: Record?
    @State private var missing = false

    var body: some View {
        if !missing {
            Section {
                NavigationLink {
                    RoomAccessView(workspace: workspace, project: project, room: room, initial: view)
                } label: {
                    LabeledContent("Access", value: view.map(RoomAccess.summary) ?? "")
                }
                .accessibilityIdentifier("room-access")
                .task { await probe() }
            } footer: { Text("What your agents may do here, and what the project owner set.") }
        }
    }

    private func probe() async {
        do { view = try await workspace.api.call(try RoomAccess.path(room)) }
        catch let error as CoreError where error.status == 404 { missing = true }
        catch {} // the Access screen says what went wrong
    }
}

/// Your rules in one group chat for all your agents (a thread follows its group chat), each coworker's own rules here, and
/// what the project owner set. Every word of an answer is the server's; a change is one rule at its revision.
struct RoomAccessView: View {
    let workspace: Workspace
    let project: String
    let room: String
    @State private var view: Record
    @State private var activity = ScreenActivity()
    @State private var pending: Pending?
    @State private var undo: Change?
    @State private var saved = false

    private struct Pending { let line: Record; let option: String }

    init(workspace: Workspace, project: String, room: String, initial: Record?) {
        self.workspace = workspace
        self.project = project
        self.room = room
        _view = State(initialValue: initial ?? Record())
    }

    private var title: String { view.text("title", "this group chat") }
    private var roomID: String { view.text("roomId", room) }
    private var warning: (title: String, message: String) {
        RoomAccess.warning(pending.flatMap { RoomAccess.confirmKind($0.line) } ?? "", room: title)
    }

    var body: some View {
        Form {
            if let problem = activity.problem { Text(problem).foregroundStyle(.red) }
            if saved {
                HStack {
                    Label("Saved", systemImage: "checkmark.circle").foregroundStyle(.green)
                    Spacer()
                    if let undo {
                        Button("Undo") { write(undoable: false) { undo } }.accessibilityIdentifier("room-access-undo")
                    }
                }
            }
            if view.fields.isEmpty { if activity.problem == nil { ProgressView() } } else { content }
        }
        .formStyle(.grouped)
        .disabled(activity.busy)
        .navigationTitle("Access")
        .webFallback(workspace, .group(project, room))
        .task { await reload() }
        .refreshable { await reload() }
        .confirmationDialog(warning.title, isPresented: Binding(get: { pending != nil }, set: { if !$0 { pending = nil } }),
                            titleVisibility: .visible, presenting: pending) { choice in
            Button(confirmLabel(choice)) { save(choice.line, choice.option, confirmed: true) }
            Button("Cancel", role: .cancel) {}
        } message: { _ in Text(warning.message) }
    }

    @ViewBuilder private var content: some View {
        if view.flag("paused") {
            Label("Paused: your agents ask before doing anything", systemImage: "pause.circle.fill").foregroundStyle(.orange)
        }
        Section {
            ForEach(RoomAccess.lines(view), id: \.roomPermission) { line in row(line) }
        } header: { Text("Just for you in \(title)") } footer: { Text("Rules here are for \(title) only; a thread follows its group chat.") }
        let rules = RoomAccess.coworkerRules(view)
        if !rules.isEmpty {
            Section {
                ForEach(rules) { rule in
                    let shown = RoomAccess.ruleRow(rule)
                    VStack(alignment: .leading, spacing: 2) {
                        LabeledContent(shown.title, value: shown.value)
                        if !shown.note.isEmpty { Text(shown.note).font(.caption).foregroundStyle(.secondary) }
                    }
                }
            } header: { Text("Coworkers with their own rules here") } footer: { Text("Each is changed on that coworker's Access page.") }
        }
        Section {
            ForEach(Array(RoomAccess.ownerRows(view).enumerated()), id: \.offset) { _, owned in
                LabeledContent(owned.label, value: owned.value)
            }
        } header: { Text("Set by the project owner") } footer: {
            Text((view.flag("isOwner") ? "You set these in the project's Access on the web. " : "Set by the project owner. ") + RoomAccess.ownerAutonomyHelp(view))
        }
    }

    private func row(_ line: Record) -> some View {
        let permission = line.text("permission")
        let name = RoomAccess.titles[permission] ?? permission.replacingOccurrences(of: "_", with: " ").capitalized
        let caption = RoomAccess.caption(line)
        return VStack(alignment: .leading, spacing: 4) {
            if RoomAccess.editable(line) {
                Picker(name, selection: Binding(get: { RoomAccess.option(of: line) }, set: { choose(line, $0) })) {
                    let options = RoomAccess.options(line)
                    ForEach(options.indices, id: \.self) { index in Text(options[index].label).tag(options[index].value) }
                }
                .accessibilityIdentifier("room-access-" + permission)
            } else {
                LabeledContent(name, value: line.text("label", "Not available"))
            }
            if !caption.isEmpty {
                Text(caption).font(.caption).foregroundStyle(line.object("limitedBy").fields.isEmpty ? Color.secondary : Color.orange)
            }
        }
    }

    /// The confirmation's button says exactly what it saves ("Allow for 1 hour").
    private func confirmLabel(_ choice: Pending) -> String {
        RoomAccess.options(choice.line).first(where: { $0.value == choice.option })?.label ?? "Allow"
    }

    private func choose(_ line: Record, _ option: String) {
        guard option != RoomAccess.option(of: line), option != "allowUntil" else { return }
        if RoomAccess.needsConfirmation(line, option: option) { pending = Pending(line: line, option: option) }
        else { save(line, option, confirmed: false) }
    }

    private func save(_ line: Record, _ option: String, confirmed: Bool) {
        let place = roomID
        write(undoable: true) { try RoomAccess.rule(line, room: place, option: option, confirmed: confirmed) }
    }

    /// One write, then the page read again; a refused write (a stale revision too) reads the page again and says why.
    private func write(undoable: Bool, _ make: @escaping () throws -> Change) {
        pending = nil
        saved = false
        undo = nil
        activity.run {
            do {
                let answer = try await make().send(using: workspace.api)
                undo = undoable ? RoomAccess.undo(answer, room: roomID) : nil
                saved = true
            } catch {
                try? await load()
                throw CoreError(RoomAccess.words(error))
            }
            try await load()
        }
    }

    private func load() async throws { view = try await workspace.api.call(try RoomAccess.path(room)) }

    private func reload() async {
        do { try await load() }
        catch let error as CoreError where error.status == 404 { activity.problem = "Access isn't available for this group chat." }
        catch { activity.problem = RoomAccess.words(error) }
    }
}

private extension Record {
    var roomPermission: String { text("permission") }
}
