// SPDX-License-Identifier: GPL-3.0-only
import SwiftUI
import AdastrionClient

/// A coworker's Access beyond its rule rows: fully autonomous, its limits, its logins, its rules at places, and its record.
struct AccessCoworkerMore: View {
    let workspace: Workspace
    let id: String
    @State private var page: AccessPage
    @State private var logins: AccessPage
    @State private var allOn = false
    @State private var adding = false
    @State private var replacing: Record?
    @State private var removing: Record?
    @State private var secret = ""

    init(workspace: Workspace, id: String) {
        self.workspace = workspace
        self.id = id
        _page = State(initialValue: AccessPage("/api/access/coworkers/\(id)"))
        _logins = State(initialValue: AccessPage("/api/access/coworkers/\(id)/logins"))
    }

    var body: some View {
        Form {
            ActivityRows(activity: page.activity)
            ActivityRows(activity: logins.activity)
            if let c = page.data {
                let name = c.object("coworker").text("name", "This coworker")
                Section {
                    AccessAutonomyRow(autonomy: c.object("autonomy"), coworker: id, allOn: allOn, page: page, workspace: workspace)
                } footer: { if c.flag("paused") { Text("Pause is on: every agent asks first.") } }
                Section("Limits for \(name)") { AccessCapRows(caps: c.object("caps"), coworker: id, page: page, workspace: workspace) }
                Section {
                    ForEach(logins.data?.records("logins") ?? [], id: \.ruleKey) { login in
                        HStack {
                            RowTitle(title: login.text("name"), detail: [login.text("site"), login.text("username")].filter { !$0.isEmpty }.joined(separator: " · "))
                            Spacer()
                            StatePill(text: Self.kinds[login.text("kind")].map { $0 + " ··" + login.text("last4") } ?? login.text("kind"))
                        }
                        .contextMenu {
                            Button("Replace secret") { secret = ""; replacing = login }
                            Button("Remove", role: .destructive) { removing = login }
                        }
                        .swipeActions {
                            Button("Remove", role: .destructive) { removing = login }
                            Button("Replace") { secret = ""; replacing = login }
                        }
                    }
                    Button("Add a login", systemImage: "plus") { adding = true }
                } header: { Text("Logins for \(name)") } footer: {
                    Text("Logins and keys made for \(name), kept encrypted on the server and never shown again. Never your own password.")
                }
                AccessRulesSection(title: "\(name)'s rules at places", rules: c.records("exceptions") + c.records("shared"), page: page, workspace: workspace,
                                   coworker: id)
                Section {
                    NavigationLink { AccessRecordPage(workspace: workspace, coworker: ["profileId": id]) } label: {
                        LabeledContent("What \(name) did on its own", value: "\(c.number("recordToday") ?? 0) today")
                    }
                }
            } else if !page.activity.busy { ProgressView() }
        }
        .formStyle(.grouped)
        .navigationTitle("Autonomy, limits and logins")
        .accessPage(page, workspace)
        .task {
            await logins.load(workspace)
            allOn = (try? await workspace.api.call("/api/access").object("autonomy").object("effective").flag("on")) ?? false
        }
        .sheet(isPresented: $adding, onDismiss: { Task { await logins.load(workspace, keeping: true) } }) {
            LoginForm(workspace: workspace, coworker: id, name: page.data?.object("coworker").text("name", "your coworker") ?? "your coworker")
        }
        .alert("Replace secret", isPresented: Binding(get: { replacing != nil }, set: { if !$0 { replacing = nil; secret = "" } })) {
            SecureField("New secret", text: $secret)
            Button("Save") { if let login = replacing { write(.replaceLogin(login, secret: secret), "Secret replaced") } }
            Button("Cancel", role: .cancel) {}
        }
        .confirmationDialog("Remove \(removing?.text("name") ?? "this login")?", isPresented: Binding(get: { removing != nil }, set: { if !$0 { removing = nil } }),
                            titleVisibility: .visible) {
            Button("Remove", role: .destructive) { if let login = removing { write(.removeLogin(login), "Removed") } }
        } message: { Text("Your coworker can't use it any more.") }
    }

    private func write(_ action: AccessAction, _ message: String) {
        secret = ""
        Task {
            await logins.activity.run(message) { _ = try await action.change().send(using: workspace.api) }
            await logins.load(workspace, keeping: true)
        }
    }

    static let kinds = ["api_key": "API key", "password": "Password", "token": "Token"]
}

/// A new login for a coworker; the secret stays in this sheet only.
private struct LoginForm: View {
    let workspace: Workspace
    let coworker: String
    let name: String
    @Environment(\.dismiss) private var dismiss
    @State private var activity = Activity()
    @State private var title = ""
    @State private var kind = "api_key"
    @State private var username = ""
    @State private var site = ""
    @State private var note = ""
    @State private var secret = ""
    @State private var forCoworker = false

    var body: some View {
        NavigationStack {
            Form {
                ActivityRows(activity: activity)
                TextField("Name, such as GitHub token", text: $title)
                Picker("Kind", selection: $kind) {
                    ForEach(AccessCoworkerMore.kinds.sorted { $0.key < $1.key }, id: \.key) { Text($0.value).tag($0.key) }
                }
                if kind == "password" { TextField("Username", text: $username).autocorrectionDisabled() }
                TextField("Site", text: $site).autocorrectionDisabled()
                SecureField("Secret", text: $secret)
                TextField("Note for \(name)", text: $note, axis: .vertical)
                Toggle("Made for \(name), not my own password", isOn: $forCoworker)
            }
            .formStyle(.grouped)
            .navigationTitle("Add a login")
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() }.disabled(activity.busy) }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Save") { save() }.disabled(activity.busy || !forCoworker || title.isEmpty || secret.isEmpty)
                }
            }
            .interactiveDismissDisabled(activity.busy)
        }
    }

    private func save() {
        Task {
            await activity.run {
                let change = try AccessAction.addLogin(coworker: coworker, name: title, kind: kind, username: username, site: site, note: note, secret: secret).change()
                _ = try await change.send(using: workspace.api)
                secret = ""
                dismiss()
            }
        }
    }
}

/// A project's Access: what its owner set for everyone, your own rules there, the Project agent's, and rules at its places.
struct AccessProjectPage: View {
    let workspace: Workspace
    let id: String
    @State private var page: AccessPage

    init(workspace: Workspace, id: String) {
        self.workspace = workspace
        self.id = id
        _page = State(initialValue: AccessPage("/api/access/projects/\(id)"))
    }

    var body: some View {
        Form {
            ActivityRows(activity: page.activity)
            if let p = page.data {
                AccessOwnerSection(owner: p.object("owner"), project: id, name: p.text("name"), editable: p.flag("isOwner"), page: page, workspace: workspace)
                Section {
                    ForEach(p.records("mine"), id: \.lineKey) { line in
                        AccessLineRow(line: line) { page.line(workspace, line, $0, scope: ["level": "project", "projectId": id]) }
                    }
                } header: { Text("Just for you") } footer: { Text("Your agents in \(p.text("name")). They never go beyond the owner's limits.") }
                Section("Project agent, for your requests") {
                    ForEach(p.records("projectAgent"), id: \.lineKey) { line in
                        AccessLineRow(line: line) { page.line(workspace, line, $0, scope: ["level": "coworker"], coworker: ["projectAgentOf": id]) }
                    }
                    NavigationLink("What the Project agent did on its own") { AccessRecordPage(workspace: workspace, coworker: ["projectAgentOf": id]) }
                }
                AccessRulesSection(title: "Your rules in \(p.text("name"))", rules: p.records("rules"), page: page, workspace: workspace)
            } else if !page.activity.busy { ProgressView() }
        }
        .formStyle(.grouped)
        .navigationTitle("Project access")
        .accessPage(page, workspace)
    }
}

/// What a project owner set for everyone in the project: editable by the owner, values for everyone else.
struct AccessOwnerSection: View {
    let owner: Record
    let project: String
    let name: String
    let editable: Bool
    let page: AccessPage
    let workspace: Workspace
    static let autonomy = [("nobody", "Nobody's"), ("members", "Each member decides"), ("everyone", "Everyone's")]
    static let groupChats = [("off", "Off"), ("read", "Read only"), ("post", "Read and post")]
    static let limit = [("members", "Members decide"), ("ask", "Always ask"), ("deny", "Never")]
    static let tints: [String: Color] = ["everyone": .green, "post": .green, "ask": .orange, "read": .orange, "deny": .red, "nobody": .red]
    static let limits = ["chat_post": "Post in this project's chats", "room_post": "Post in this project's group chats",
                         "personal_share": "Bring personal material here", "unprompted_post": "Post things they start on their own",
                         "other_project": "Bring material from other projects here", "export": "Take this project's material elsewhere",
                         "web_content": "Act after reading web pages", "write_files": "Change project files", "decide": "Decide instead of asking"]

    var body: some View {
        Section {
            row("autonomy", "Fully autonomous agents", owner.text("autonomy", "members"), Self.autonomy)
            row("groupChats", "Atlas in group chats", owner.text("groupChats", "off"), Self.groupChats)
            DisclosureGroup {
                ForEach(AccessAction.ownerLimits, id: \.self) { key in
                    row(key, Self.limits[key] ?? key, owner.object("limits").text(key, "members"), Self.limit)
                }
            } label: {
                LabeledContent("Limits for members' agents", value: owner.object("limits").fields.isEmpty ? "None" : "\(owner.object("limits").fields.count) set")
            }
            LabeledContent("Keep working past the budget", value: owner.object("budget").flag("unlimited") ? "Until done" : "Limited")
        } header: { Text("For everyone in \(name)") } footer: {
            Text(editable ? "The most any member's agents may do here. A member's own Access can only be stricter." : "Set by the project owner.")
        }
    }

    @ViewBuilder private func row(_ key: String, _ title: String, _ value: String, _ options: [(String, String)]) -> some View {
        let words = options.first { $0.0 == value }?.1 ?? value
        let tint = Self.tints[value] ?? .secondary
        HStack {
            Text(title)
            Spacer()
            if editable {
                Menu {
                    ForEach(options.indices, id: \.self) { i in Button(options[i].1) { choose(key, options[i].0) } }
                } label: { StatePill(text: words, tint: tint) }
                .accessibilityIdentifier("access-owner-" + key)
            } else {
                StatePill(text: words, tint: tint)
            }
        }
    }

    private func choose(_ key: String, _ value: String) {
        let message = key == "autonomy" ? "Members' agents work on their own here unless a member chose Don't allow." : "Atlas reads and posts in this project's group chats."
        page.choose(workspace, needs: AccessAction.ownerNeedsConfirmation(key, value), title: "Change it for everyone in \(name)?", message: message) {
            .owner(project: project, key: key, value: value, revision: owner.number("revision") ?? 0, confirmed: $0)
        }
    }
}

/// A group chat's Access: your rules there, coworkers' rules there, and what the project owner set.
struct AccessRoomPage: View {
    let workspace: Workspace
    let id: String
    @State private var page: AccessPage

    init(workspace: Workspace, id: String) {
        self.workspace = workspace
        self.id = id
        _page = State(initialValue: AccessPage("/api/access/rooms/\(id)"))
    }

    var body: some View {
        Form {
            ActivityRows(activity: page.activity)
            if let r = page.data {
                let room = r.text("title").hasPrefix("#") ? r.text("title") : "#" + r.text("title")
                Section("Just for you in \(room)") {
                    ForEach(r.records("mine"), id: \.lineKey) { line in
                        AccessLineRow(line: line) { page.line(workspace, line, $0, scope: ["level": "room", "roomId": r.text("roomId", id)]) }
                    }
                }
                AccessRulesSection(title: "Coworker rules in \(room)", rules: r.records("rules"), page: page, workspace: workspace)
                AccessOwnerSection(owner: r.object("owner"), project: r.text("projectId"), name: r.text("projectName"), editable: false, page: page, workspace: workspace)
                if r.flag("isOwner") { NavigationLink("Change it for the project") { AccessProjectPage(workspace: workspace, id: r.text("projectId")) } }
            } else if !page.activity.busy { ProgressView() }
        }
        .formStyle(.grouped)
        .navigationTitle("Group chat access")
        .accessPage(page, workspace)
    }
}

/// A computer's Access: its rules for every coworker, each coworker's own, and the folders agents work in.
struct AccessComputerPage: View {
    let workspace: Workspace
    let id: String
    @State private var page: AccessPage

    init(workspace: Workspace, id: String) {
        self.workspace = workspace
        self.id = id
        _page = State(initialValue: AccessPage("/api/access/devices/\(id)"))
    }

    var body: some View {
        Form {
            ActivityRows(activity: page.activity)
            if let d = page.data {
                let scope = ["level": "device", "deviceId": id]
                Section {
                    ForEach(d.records("lines"), id: \.lineKey) { line in AccessLineRow(line: line) { page.line(workspace, line, $0, scope: scope) } }
                } header: {
                    HStack { Text("Every coworker"); Spacer(); StatePill(text: d.flag("online") ? "Online" : "Offline", tint: d.flag("online") ? .green : .secondary) }
                }
                ForEach(d.records("own"), id: \.ownKey) { own in
                    Section("Just for \(own.object("coworker").text("name"))") {
                        ForEach(own.records("lines"), id: \.lineKey) { line in
                            AccessLineRow(line: line) { page.line(workspace, line, $0, scope: scope, coworker: ["profileId": own.object("coworker").text("profileId")]) }
                        }
                    }
                }
                if !d.records("folders").isEmpty {
                    Section {
                        ForEach(d.records("folders"), id: \.folderKey) { folder in
                            LabeledContent(folder.text("displayPath"), value: "\(folder.records("commands").count + folder.strings("commands").count) commands")
                        }
                    } header: { Text("Folders") } footer: { Text("Folder settings are turned on at the computer.") }
                }
            } else if !page.activity.busy { ProgressView() }
        }
        .formStyle(.grouped)
        .navigationTitle(page.data?.text("name", "Computer") ?? "Computer")
        .accessPage(page, workspace)
    }
}

/// What agents did on their own, newest first, a day at a time.
struct AccessRecordPage: View {
    let workspace: Workspace
    let coworker: [String: String]?
    @State private var activity = Activity()
    @State private var entries: [Record] = []
    @State private var older: Int?

    var body: some View {
        List {
            ActivityRows(activity: activity)
            if entries.isEmpty && !activity.busy { Text("Nothing yet.").foregroundStyle(.secondary) }
            ForEach(days, id: \.day) { day in
                Section(day.day) {
                    ForEach(day.entries, id: \.entryKey) { e in
                        RowTitle(title: e.text("text"), detail: [e.text("whyText"), Self.time(e.text("at"))].filter { !$0.isEmpty }.joined(separator: " · "))
                    }
                }
            }
            if let older { Button("Show older") { Task { await load(before: older) } } }
        }
        .navigationTitle("Record")
        .task { await load(before: nil) }
        .refreshable { await load(before: nil) }
    }

    private struct Day { let day: String; let entries: [Record] }

    private var days: [Day] {
        var order: [String] = [], groups: [String: [Record]] = [:]
        for e in entries {
            let day = Self.parse(e.text("at"))?.formatted(date: .complete, time: .omitted) ?? ""
            if groups[day] == nil { order.append(day) }
            groups[day, default: []].append(e)
        }
        return order.map { Day(day: $0, entries: groups[$0] ?? []) }
    }

    private func load(before: Int?) async {
        await activity.run {
            let page = try await workspace.api.call("/api/access/record", query: AccessAction.recordQuery(coworker: coworker, before: before))
            entries = (before == nil ? [] : entries) + page.records("entries")
            older = page.number("nextBefore")
        }
    }

    private static func parse(_ iso: String) -> Date? {
        (try? Date.ISO8601FormatStyle(includingFractionalSeconds: true).parse(iso)) ?? (try? Date.ISO8601FormatStyle().parse(iso))
    }
    private static func time(_ iso: String) -> String { parse(iso)?.formatted(date: .omitted, time: .shortened) ?? "" }
}

private extension Record {
    var ownKey: String { object("coworker").text("profileId") }
    var folderKey: String { text("workspaceId", text("displayPath")) }
    var entryKey: String { String(number("id") ?? 0) }
}
