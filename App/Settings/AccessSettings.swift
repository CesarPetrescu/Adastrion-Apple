// SPDX-License-Identifier: GPL-3.0-only
import SwiftUI
import AdastrionClient

/// Settings → Access: Pause, fully autonomous, your defaults for every coworker, limits, files agents save, computers,
/// places with rules of their own, and the record. Every value's words are the server's.
struct AccessSettings: View {
    let workspace: Workspace
    @State private var page = AccessPage("/api/access")
    private let groups = [("Posting", ["chat_post", "room_post", "personal_share", "unprompted_post"]),
                          ("Work", ["other_project", "web_content", "code_work", "unprompted_code", "write_files", "save_files", "decide"]),
                          ("Reading", ["chat_read"])]

    var body: some View {
        Form {
            ActivityRows(activity: page.activity)
            if let overview = page.data { content(overview) } else if !page.activity.busy { ProgressView() }
        }
        .formStyle(.grouped)
        .accessPage(page, workspace)
    }

    @ViewBuilder private func content(_ o: Record) -> some View {
        if o.object("notices").flag("adminOff") { Text("An administrator has turned agents off on this server.").foregroundStyle(.orange) }
        Section {
            Toggle("Pause all agents", isOn: Binding(get: { o.flag("paused") }, set: { value in
                page.send(workspace, .pause(value, revision: o.number("pauseRevision") ?? 0))
            }))
            .accessibilityIdentifier("access-pause")
            AccessAutonomyRow(autonomy: o.object("autonomy"), coworker: nil, allOn: o.object("autonomy").object("effective").flag("on"), page: page, workspace: workspace)
        } footer: {
            Text(o.flag("paused") ? "Paused: agents ask before doing anything. \(o.number("waitingRequests") ?? 0) requests are waiting." : "Pause stops agents from posting or working without you; reading goes on.")
        }
        if !o.records("coworkers").isEmpty {
            Section("Your coworkers") {
                ForEach(o.records("coworkers"), id: \.profileID) { c in
                    NavigationLink { CoworkerAccess(workspace: workspace, id: c.text("profileId")) } label: {
                        HStack {
                            RowTitle(title: c.text("name"), detail: c.text("projectName"))
                            Spacer()
                            if let words = summary(c) { StatePill(text: words.0, tint: words.1) }
                        }
                    }
                }
            }
        }
        ForEach(groups.indices, id: \.self) { index in
            let lines = groups[index].1.compactMap { key in o.records("defaults").first { $0.text("permission") == key } }
            if !lines.isEmpty {
                Section(groups[index].0) {
                    ForEach(lines, id: \.lineKey) { line in AccessLineRow(line: line) { page.line(workspace, line, $0, scope: nil) } }
                }
            }
        }
        Section { NavigationLink("What would Atlas do?") { AtlasWhatIf(workspace:workspace) } }
        Section("Limits for every coworker") { AccessCapRows(caps: o.object("caps"), coworker: nil, page: page, workspace: workspace) }
        Section {
            Picker("Unreviewed files are deleted after", selection: Binding(get: { o.object("files").number("retentionDays") ?? 7 }, set: { days in
                page.send(workspace, .retention(days, revision: o.object("files").number("revision") ?? 0))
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
                    NavigationLink { AccessComputerPage(workspace: workspace, id: c.text("deviceId")) } label: {
                        HStack {
                            RowTitle(title: c.text("name"), detail: c.flag("online") ? "Online" : "Offline")
                            Spacer()
                            StatePill(text: c.object("line").text("label"), tint: StatePill.tint(c.object("line").text("effective")))
                        }
                    }
                }
            }
        }
        let spots = places(o.records("exceptions"))
        if !spots.isEmpty {
            Section("Places with rules of their own") {
                ForEach(spots) { place in
                    NavigationLink { place.page } label: { LabeledContent(place.name, value: "\(place.count) rules") }
                }
            }
        }
        AccessRulesSection(title: "Your rules at places", rules: o.records("exceptions").filter { !["account", "coworker"].contains($0.text("level")) },
                           page: page, workspace: workspace)
        Section {
            NavigationLink { AccessRecordPage(workspace: workspace, coworker: nil) } label: {
                LabeledContent("Done on their own", value: "\(o.number("recordToday") ?? 0) today")
            }
        }
    }

    private struct Place: Identifiable { let id: String; let name: String; var count: Int; let page: AnyView }

    /// The projects, group chats and computers that have rules of their own, each with its own page.
    private func places(_ rules: [Record]) -> [Place] {
        var out: [Place] = []
        for rule in rules {
            let id = rule.text("scopeId"), level = rule.text("level")
            guard !id.isEmpty, ["project", "room", "device"].contains(level) else { continue }
            if let i = out.firstIndex(where: { $0.id == id }) { out[i].count += 1; continue }
            let page: AnyView = switch level {
            case "project": AnyView(AccessProjectPage(workspace: workspace, id: id))
            case "room": AnyView(AccessRoomPage(workspace: workspace, id: id))
            default: AnyView(AccessComputerPage(workspace: workspace, id: id))
            }
            out.append(Place(id: id, name: rule.text("name", rule.text("projectName", level.capitalized)), count: 1, page: page))
        }
        return out
    }

    private func summary(_ c: Record) -> (String, Color)? {
        switch c.text("badge") {
        case "autonomous": ("Fully autonomous", Color.green)
        case "paused": ("Paused", Color.orange)
        default: (c.number("rules") ?? 0) > 0 ? ("\(c.number("rules") ?? 0) rules", Color.secondary) : nil
        }
    }
}

private extension Record {
    var profileID: String { text("profileId") }
    var deviceKey: String { text("deviceId") }
}
