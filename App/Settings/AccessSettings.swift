// SPDX-License-Identifier: GPL-3.0-only
import SwiftUI
import AdastrionClient

/// Settings → Access: Pause all agents, your defaults for every coworker, files agents save, and where rules of their own
/// live. Every value's words are the server's; a coworker's or computer's own page opens on the web.
struct AccessSettings: View {
    let workspace: Workspace
    @State private var activity = Activity()
    @State private var overview: Record?
    @State private var pending: (line: Record, option: String)?
    @State private var confirming = false
    @State private var page: ServerPage?
    private let groups = [("Posting", ["chat_post", "room_post", "personal_share", "unprompted_post"]),
                          ("Work", ["other_project", "web_content", "code_work", "unprompted_code", "write_files", "save_files", "decide"]),
                          ("Reading", ["chat_read"])]

    var body: some View {
        Form {
            ActivityRows(activity: activity)
            if let overview { content(overview) } else if !activity.busy { ProgressView() }
        }
        .formStyle(.grouped)
        .disabled(activity.busy)
        .task { await load() }
        .refreshable { await load() }
        .sheet(item: $page, onDismiss: { Task { await load() } }) { WebPanel(workspace: workspace, page: $0) }
        .confirmationDialog("Allow without asking?", isPresented: $confirming, titleVisibility: .visible) {
            Button("Allow") { if let pending { write(.rule(pending.line, option: pending.option, confirmed: true)) } }
            Button("Cancel", role: .cancel) { pending = nil }
        } message: {
            Text(confirmText)
        }
    }

    @ViewBuilder private func content(_ o: Record) -> some View {
        if o.object("notices").flag("adminOff") { Text("An administrator has turned agents off on this server.").foregroundStyle(.orange) }
        Section {
            Toggle("Pause all agents", isOn: Binding(get: { o.flag("paused") }, set: { value in
                write(.pause(value, revision: o.number("pauseRevision") ?? 0))
            }))
            .accessibilityIdentifier("access-pause")
            LabeledContent("All agents fully autonomous", value: o.object("autonomy").text("label", o.object("autonomy").object("effective").flag("on") ? "On" : "Off"))
        } footer: {
            Text(o.flag("paused") ? "Paused: agents ask before doing anything. \(o.number("waitingRequests") ?? 0) requests are waiting." : "Pause stops agents from posting or working without you; reading goes on.")
        }
        if !o.records("coworkers").isEmpty {
            Section("Your coworkers") {
                ForEach(o.records("coworkers"), id: \.profileID) { c in
                    Button { page = .access(c.text("profileId")) } label: {
                        LabeledContent(c.text("name"), value: [c.text("projectName"), summary(c)].filter { !$0.isEmpty }.joined(separator: " · "))
                    }
                }
            }
        }
        ForEach(groups.indices, id: \.self) { index in
            let lines = groups[index].1.compactMap { key in o.records("defaults").first { $0.text("permission") == key } }
            if !lines.isEmpty {
                Section(groups[index].0) {
                    ForEach(lines, id: \.permissionKey) { line in ruleRow(line) }
                }
            }
        }
        Section {
            Picker("Unreviewed files are deleted after", selection: Binding(get: { o.object("files").number("retentionDays") ?? 7 }, set: { days in
                write(.retention(days, revision: o.object("files").number("revision") ?? 0))
            })) {
                Text("1 day").tag(1)
                Text("7 days").tag(7)
                Text("30 days").tag(30)
            }
            LabeledContent("Waiting for your review", value: String((o.object("files").number("unreviewed") ?? 0) + (o.object("files").number("pending") ?? 0)))
        } header: { Text("Files agents save") }
        if !o.records("computers").isEmpty {
            Section("Your computers") {
                ForEach(o.records("computers"), id: \.deviceKey) { c in
                    LabeledContent(c.text("name") + (c.flag("online") ? " · Online" : " · Offline"), value: c.object("line").text("label"))
                }
            }
        }
        Section {
            LabeledContent("Places with rules of their own", value: String(o.records("exceptions").filter { !["account", "coworker"].contains($0.text("level")) }.count))
            LabeledContent("Done on their own today", value: String(o.number("recordToday") ?? 0))
        } footer: { Text("Limits, each place's rules and the record of what agents did open on the web.") }
    }

    private func ruleRow(_ line: Record) -> some View {
        let permission = line.text("permission")
        let selection = Binding<String>(get: { AccessAction.option(of: line) }, set: { option in
            if option.hasPrefix("allow"), AccessAction.confirmation[permission] != nil, line.text("setting") != "allow" {
                pending = (line, option)
                confirming = true
            } else {
                write(.rule(line, option: option, confirmed: false))
            }
        })
        return VStack(alignment: .leading, spacing: 4) {
            Picker(AccessAction.titles[permission] ?? permission, selection: selection) {
                if line.text("setting") == "inherit" { Text(line.text("label", "Default")).tag("inherit") }
                let options = AccessAction.options(permission)
                ForEach(options.indices, id: \.self) { index in Text(options[index].label).tag(options[index].value) }
            }
            .accessibilityIdentifier("access-" + permission)
            if !line.text("because").isEmpty { Text(line.text("because")).font(.caption).foregroundStyle(.secondary) }
        }
    }

    private var confirmText: String {
        let title = pending.flatMap { AccessAction.titles[$0.line.text("permission")] } ?? "This"
        return title + ": every coworker does this without asking you. Change it here at any time."
    }

    private func summary(_ c: Record) -> String {
        switch c.text("badge") {
        case "autonomous": "Fully autonomous"
        case "paused": "Paused"
        default: (c.number("rules") ?? 0) > 0 ? "\(c.number("rules") ?? 0) rules of its own" : ""
        }
    }

    private func load() async {
        await activity.run { overview = try await workspace.api.call("/api/access") }
    }

    private func write(_ action: AccessAction) {
        pending = nil
        Task {
            await activity.run("Saved") { _ = try await action.change().send(using: workspace.api) }
            let failed = activity.problem
            await load()
            if let failed { activity.problem = failed }
        }
    }
}

private extension Record {
    var profileID: String { text("profileId") }
    var permissionKey: String { text("permission") }
    var deviceKey: String { text("deviceId") }
}
