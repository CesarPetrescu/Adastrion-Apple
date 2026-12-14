// SPDX-License-Identifier: GPL-3.0-only
import SwiftUI
import AdastrionClient

/// Loads one admin answer and reloads it after each change.
@MainActor @Observable
final class AdminPage {
    let activity = Activity()
    var data = Record()
    func load(_ workspace: Workspace, _ path: String, query: [String: String] = [:], keeping: Bool = false) async {
        await activity.run(keeping: keeping) { data = try await workspace.admin { try await workspace.api.call(path, query: query) } }
    }
    func send(_ workspace: Workspace, _ action: AdminAction, then path: String, _ message: String = "Saved") async {
        await activity.run(message) {
            let change = try action.change()
            _ = try await workspace.admin { try await change.send(using: workspace.api) }
        }
        await load(workspace, path, keeping: true)
    }
}

struct AdminErrors: View {
    let workspace: Workspace
    @State private var page = AdminPage()
    @State private var reference = ""
    @State private var result = Record()

    var body: some View {
        Form {
            ActivityRows(activity: page.activity)
            Section {
                TextField("AD-…", text: $reference).autocorrectionDisabled().accessibilityIdentifier("admin-error-reference")
                Button("Look up") { lookup() }.disabled(reference.isEmpty)
            } footer: { Text("Reports from the last 30 days. Each lookup is recorded.") }
            let incident = result.object("incident")
            if !incident.fields.isEmpty {
                Section("Report") {
                    ForEach(["reference", "occurredAt", "operation", "code", "cause", "source", "model", "harness", "outputStage", "revision"], id: \.self) { key in
                        if !incident.text(key).isEmpty { LabeledContent(key, value: incident.text(key)) }
                    }
                    ForEach(["status", "upstreamStatus", "requestedTokens", "availableTokens", "catalogWindow"], id: \.self) { key in
                        if let value = incident.number(key) { LabeledContent(key, value: String(value)) }
                    }
                    if !incident.text("chatId").isEmpty { LabeledContent("chatId", value: incident.text("chatId")) }
                }
                if !result.text("publicResponse").isEmpty { Section("What the person saw") { Text(result.text("publicResponse")) } }
            }
        }
        .formStyle(.grouped)
        .navigationTitle("Errors")
        .webFallback(workspace, .admin)
    }

    private func lookup() {
        Task {
            await page.activity.run {
                result = Record()
                let change = try AdminAction.lookup(reference).change()
                result = try await workspace.admin { try await change.send(using: workspace.api) }
            }
        }
    }
}

struct AdminSystem: View {
    let workspace: Workspace
    @State private var page = AdminPage()
    var body: some View {
        Form {
            ActivityRows(activity: page.activity)
            let info = page.data
            if info.flag("backgroundExternal") {
                Text("Background jobs use an external model, so chat excerpts and memories can leave the LAN.").foregroundStyle(.orange)
            }
            Section {
                LabeledContent("Background model", value: info.text("backgroundModel"))
                LabeledContent("Model gateway", value: info.text("litellmBaseUrl"))
                LabeledContent("Sandbox image", value: info.text("sandboxImage"))
                LabeledContent("Sandboxes", value: "\(info.number("runningSandboxes") ?? 0) of \(info.number("maxSandboxes") ?? 0) running")
                LabeledContent("Isolation", value: isolation(info.object("sandboxIsolation").text("state")))
            }
        }
        .formStyle(.grouped)
        .navigationTitle("System")
        .task { await page.load(workspace, "/api/admin/info") }
        .refreshable { await page.load(workspace, "/api/admin/info") }
    }

    private func isolation(_ state: String) -> String {
        ["isolated": "Isolated", "unisolated": "Not isolated", "unknown": "Not checked yet"][state] ?? "Unknown"
    }
}

/// Atlas in people's chats and AI replies at once for Code: the server's rollout gates.
struct AdminRollouts: View {
    let workspace: Workspace
    @State private var atlas = AdminPage()
    @State private var code = AdminPage()
    @State private var perAccount = 1
    @State private var server = 1

    var body: some View {
        Form {
            ActivityRows(activity: atlas.activity)
            ActivityRows(activity: code.activity)
            let a = atlas.data.object("settings")
            if a.fields["reach"] != nil {
                Section {
                    Picker("Atlas in people's chats", selection: Binding(get: { a.text("reach") }, set: { level in
                        Task { await atlas.send(workspace, .atlasReach(level, revision: a.number("revision") ?? 1), then: "/api/admin/atlas") }
                    })) {
                        ForEach(AdminAction.reachLevels.indices, id: \.self) { index in
                            Text(AdminAction.reachLevels[index].1).tag(AdminAction.reachLevels[index].0)
                        }
                    }
                    .accessibilityIdentifier("admin-atlas-reach")
                    LabeledContent("Pilot list", value: "\(a.strings("reachPilotUserIds").count) people")
                } header: { Text("Atlas") } footer: { Text("Each person's own settings still decide where Atlas may post or work.") }
            }
            let c = code.data.object("settings")
            if c.fields["repliesPerAccount"] != nil {
                Section {
                    Stepper("Per account · \(perAccount)", value: $perAccount, in: 1...100)
                    Stepper("Whole server · \(server)", value: $server, in: 1...1000)
                    Button("Save") { saveCode(c) }.disabled(perAccount == c.number("repliesPerAccount") && server == c.number("repliesServer"))
                    LabeledContent("Now", value: "\(code.data.object("replies").number("running") ?? 0) running · \(code.data.object("replies").number("waiting") ?? 0) waiting")
                } header: { Text("AI replies at once for Code") } footer: { Text("Computers and API calls together.") }
            }
        }
        .formStyle(.grouped)
        .navigationTitle("Rollouts")
        .task { await load() }
        .refreshable { await load() }
    }

    private func load() async {
        await atlas.load(workspace, "/api/admin/atlas")
        await code.load(workspace, "/api/admin/code")
        let c = code.data.object("settings")
        perAccount = c.number("repliesPerAccount") ?? perAccount
        server = c.number("repliesServer") ?? server
    }

    /// Only the limits edited here, in one write against the revision they were read at: a change made meanwhile is refused,
    /// not undone. Afterwards a limit that was not edited shows the server's value, so a second Save cannot revert it either.
    private func saveCode(_ c: Record) {
        let edited = (perAccount: perAccount == c.number("repliesPerAccount") ? nil : perAccount,
                      server: server == c.number("repliesServer") ? nil : server)
        Task {
            await code.send(workspace, .codeReplies(perAccount: edited.perAccount, server: edited.server, revision: c.number("revision") ?? 1),
                            then: "/api/admin/code")
            let fresh = code.data.object("settings")
            if edited.perAccount == nil { perAccount = fresh.number("repliesPerAccount") ?? perAccount }
            if edited.server == nil { server = fresh.number("repliesServer") ?? server }
        }
    }
}

struct AdminLedger: View {
    let workspace: Workspace
    @State private var page = AdminPage()
    @State private var url = ""
    @State private var key = ""
    @State private var slug = ""
    @State private var person = ""
    @State private var people: [Record] = []
    @State private var removing: Record?

    var body: some View {
        Form {
            ActivityRows(activity: page.activity)
            let s = page.data.object("settings")
            if !s.text("message").isEmpty { Text(s.text("message")).foregroundStyle(.red) }
            Section {
                Toggle("Let people without their own Ledger use the server's", isOn: Binding(get: { s.flag("enabled") }, set: { on in
                    Task { await page.send(workspace, .ledger(enabled: on), then: "/api/admin/research") }
                }))
                HStack {
                    RowTitle(title: "Saved key", detail: s.text("keyName").isEmpty ? "" : "Last tested: " + s.text("keyName"))
                    Spacer()
                    StatePill(text: s.flag("hasKey") ? "Saved" : "None", tint: s.flag("hasKey") ? .green : .orange)
                }
                Button("Test saved connection") {
                    Task {
                        await page.activity.run {
                            let reply: Record
                            do { reply = try await workspace.admin { try await AdminAction.ledgerTest.change().send(using: workspace.api) } }
                            catch let error as CoreError where error.status == 403 && error.code != "forbidden" {
                                // the key's own refusal (no research dispatch, or Ledger's 403): the role is untouched
                                throw CoreError("Saved Ledger key · " + error.message, status: 403, code: error.code)
                            }
                            page.activity.done = "Connected as " + reply.text("key", "the saved key")
                        }
                        await page.load(workspace, "/api/admin/research", keeping: true)
                    }
                }
                .disabled(!s.flag("hasKey"))
            } footer: { Text("An optional fallback. Each person connects their own Ledger in Settings → Research.") }
            if page.data.fields["settings"] != nil {
                Section {
                    TextField("https://ledger.example.com", text: $url).autocorrectionDisabled()
                    SecureField(s.flag("hasKey") ? "Replace API key (empty keeps the saved one)" : "API key", text: $key)
                    ResearchOptions(workspace: workspace, connection: s, title: "Save") { options in
                        Task {
                            await page.send(workspace, .ledgerSave(url: url, key: key, options: options), then: "/api/admin/research")
                            if page.activity.problem == nil { key = "" }
                        }
                    }
                } header: { Text("Connection and hours") } footer: { Text("Create a key in Ledger → Agents → API keys. Saved keys are never shown or sent to an agent.") }
            }
            Section {
                ForEach(page.data.records("routes"), id: \.routeKey) { r in
                    LabeledContent(r.text("slug"), value: "Runs for " + r.text("name", r.text("email")))
                        .swipeActions { Button("Remove", role: .destructive) { removing = r } }
                        .contextMenu { Button("Remove route", role: .destructive) { removing = r } }
                }
                TextField("Ledger project slug", text: $slug).autocorrectionDisabled()
                Picker("Runs for", selection: $person) {
                    Text("Choose a person").tag("")
                    ForEach(people.filter { !$0.flag("disabled") }) { Text($0.text("name", $0.text("email"))).tag($0.id) }
                }
                Button("Route project") {
                    Task {
                        await page.send(workspace, .ledgerRoute(slug: slug, userID: person), then: "/api/admin/research", "Routed")
                        if page.activity.problem == nil { slug = ""; person = "" }
                    }
                }
                .disabled(slug.isEmpty || person.isEmpty)
            } header: { Text("Ledger projects") } footer: {
                Text("Each task runs for the person its Ledger project is routed to, while they have no Ledger of their own. Tasks in other projects are not run.")
            }
        }
        .formStyle(.grouped)
        .disabled(page.activity.busy)
        .navigationTitle("Server Ledger")
        .task {
            await page.load(workspace, "/api/admin/research")
            url = page.data.object("settings").text("url")
            people = (try? await workspace.admin { try await workspace.api.call("/api/admin/users") }.records("users")) ?? []
        }
        .confirmationDialog("Remove the route for \(removing?.text("slug") ?? "")?", isPresented: Binding(get: { removing != nil }, set: { if !$0 { removing = nil } }),
                            titleVisibility: .visible) {
            Button("Remove", role: .destructive) {
                if let r = removing { Task { await page.send(workspace, .ledgerRoute(slug: r.text("slug"), userID: nil), then: "/api/admin/research", "Removed") } }
            }
        } message: { Text("Tasks in this Ledger project are no longer run.") }
    }
}

struct AdminPremium: View {
    let workspace: Workspace
    @State private var page = AdminPage()
    var body: some View {
        Form {
            ActivityRows(activity: page.activity)
            LabeledContent("Default monthly limit", value: Words.dollars(cents: page.data.number("userLimitCents") ?? 0))
            Section("People") {
                ForEach(page.data.records("users")) { user in
                    Toggle(isOn: Binding(get: { user.flag("premium") }, set: { on in
                        Task { await page.send(workspace, .premium(userID: user.id, on: on), then: "/api/admin/premium") }
                    })) {
                        VStack(alignment: .leading) {
                            Text(user.text("name", user.text("email")))
                            Text("\(Words.dollars(micros: user.number("usedMicros") ?? 0)) used\(user.flag("isAdmin") ? " · admin" : "")").font(.caption).foregroundStyle(.secondary)
                        }
                    }
                    .disabled(user.flag("isAdmin") || user.flag("disabled"))
                }
            }
        }
        .formStyle(.grouped)
        .navigationTitle("Premium models")
        .task { await page.load(workspace, "/api/admin/premium") }
    }
}

struct AdminVerified: View {
    let workspace: Workspace
    @State private var page = AdminPage()
    var body: some View {
        Form {
            ActivityRows(activity: page.activity)
            Section("People") {
                ForEach(page.data.records("users")) { user in
                    Toggle(isOn: Binding(get: { user.flag("verified") }, set: { on in
                        Task { await page.send(workspace, .verified(userID: user.id, on: on), then: "/api/admin/verified") }
                    })) {
                        VStack(alignment: .leading) {
                            Text(user.text("name", user.text("email")))
                            Text("\(Words.tokens((user.number("inputTokens") ?? 0) + (user.number("outputTokens") ?? 0))) tokens this month").font(.caption).foregroundStyle(.secondary)
                        }
                    }
                    .disabled(user.flag("isAdmin") || user.flag("disabled"))
                }
            }
        }
        .formStyle(.grouped)
        .navigationTitle("Verified models")
        .task { await page.load(workspace, "/api/admin/verified") }
    }
}

struct AdminApi: View {
    let workspace: Workspace
    @State private var page = AdminPage()
    @State private var maxKeys = 5
    @State private var people: [Record] = []
    var body: some View {
        Form {
            ActivityRows(activity: page.activity)
            let s = page.data.object("settings")
            Section {
                Toggle("Personal API keys", isOn: Binding(get: { s.flag("enabled") }, set: { on in
                    Task { await page.send(workspace, .apiPolicy(enabled: on, maxKeys: nil, revision: s.number("revision") ?? 1), then: "/api/admin/api-keys") }
                }))
                .accessibilityIdentifier("admin-api-enabled")
                Stepper("Keys per account · \(maxKeys)", value: $maxKeys, in: 1...100)
                Button("Save") {
                    Task { await page.send(workspace, .apiPolicy(enabled: nil, maxKeys: maxKeys, revision: s.number("revision") ?? 1), then: "/api/admin/api-keys") }
                }
                .disabled(maxKeys == s.number("maxKeysPerAccount"))
            } footer: { Text("Turning keys off ends running API calls; people can still see and revoke their keys.") }
            if !people.isEmpty {
                Section("People") {
                    ForEach(people) { user in
                        NavigationLink { AdminApiPerson(workspace: workspace, user: user).adminOnly(workspace) } label: { RowTitle(title: user.text("name", user.text("email")), detail: user.text("email")) }
                    }
                }
            }
        }
        .formStyle(.grouped)
        .navigationTitle("API")
        .task {
            await page.load(workspace, "/api/admin/api-keys")
            maxKeys = page.data.object("settings").number("maxKeysPerAccount") ?? maxKeys
            people = (try? await workspace.admin { try await workspace.api.call("/api/admin/users") }.records("users")) ?? []
        }
    }
}

/// One person's API: their limit per day, their keys and today's use, and revoking all their keys.
struct AdminApiPerson: View {
    let workspace: Workspace
    let user: Record
    @State private var page = AdminPage()
    @State private var editing = false
    @State private var revoking = false
    @State private var amount = ""

    var body: some View {
        Form {
            ActivityRows(activity: page.activity)
            let a = page.data.object("account")
            if page.data.fields["account"] != nil {
                Section("API") {
                    HStack {
                        Text("API limit per day")
                        Spacer()
                        Button { amount = a.number("overrideDailyTokenCap").map(String.init) ?? ""; editing = true } label: {
                            StatePill(text: capLabel(a), tint: a.number("overrideDailyTokenCap") == 0 ? .red : a.number("overrideDailyTokenCap") == nil ? .secondary : .orange)
                        }
                        .buttonStyle(.plain)
                        .accessibilityIdentifier("admin-api-person-limit")
                    }
                    LabeledContent("Keys", value: String(a.number("keyCount") ?? 0))
                    LabeledContent("Used today", value: "\(Words.tokens(a.object("today").number("chargedTokens"))) of \(Words.tokens(a.number("effectiveDailyTokenCap")))")
                }
                Section {
                    Button("Revoke all API keys", role: .destructive) { revoking = true }.disabled((a.number("keyCount") ?? 0) == 0)
                } footer: { Text("Programs using this person's keys stop working at once. Their usage stays.") }
            }
        }
        .formStyle(.grouped)
        .disabled(page.activity.busy)
        .navigationTitle(user.text("name", user.text("email")))
        .task { await page.load(workspace, path) }
        .refreshable { await page.load(workspace, path) }
        .alert("API limit per day", isPresented: $editing) {
            TextField("Empty for the maximum", text: $amount)
            Button("Save") {
                let digits = amount.filter(\.isNumber)
                Task { await page.send(workspace, .apiAccount(userID: user.id, cap: digits.isEmpty ? nil : Int(digits), revision: page.data.object("account").number("revision") ?? 1), then: path) }
            }
            Button("Cancel", role: .cancel) {}
        } message: { Text("Empty is the maximum, \(AdminAction.accountDailyMax.formatted()). 0 turns the API off for this person.") }
        .confirmationDialog("Revoke all API keys?", isPresented: $revoking, titleVisibility: .visible) {
            Button("Revoke all", role: .destructive) { Task { await page.send(workspace, .revokeApiKeys(userID: user.id), then: path, "Keys revoked") } }
        } message: { Text("Programs using \(user.text("name", "this person"))'s keys stop working at once. Their usage stays in the totals.") }
    }

    private var path: String { "/api/admin/users/\(user.id)/api-keys" }

    private func capLabel(_ a: Record) -> String {
        switch a.number("overrideDailyTokenCap") {
        case nil: "Maximum"
        case 0?: "No API"
        case let n?: n.formatted()
        }
    }
}

struct AdminUsage: View {
    let workspace: Workspace
    @State private var page = AdminPage()
    @State private var days = 30
    var body: some View {
        Form {
            ActivityRows(activity: page.activity)
            Picker("Period", selection: $days) {
                Text("Today").tag(1)
                Text("7 days").tag(7)
                Text("30 days").tag(30)
                Text("All time").tag(0)
            }
            .pickerStyle(.segmented)
            Section("Models") {
                ForEach(page.data.records("models")) { m in LabeledContent(m.text("label", m.id), value: total(m)) }
            }
            Section("People") {
                ForEach(page.data.records("users")) { u in LabeledContent(u.text("name", u.text("email")), value: total(u)) }
            }
        }
        .formStyle(.grouped)
        .navigationTitle("Usage")
        .task(id: days) { await page.load(workspace, "/api/admin/usage", query: days == 0 ? [:] : ["days": String(days)]) }
    }

    private func total(_ row: Record) -> String {
        "\(Words.tokens(row.number("inputTokens"))) in · \(Words.tokens(row.number("outputTokens"))) out"
    }
}

private extension Record {
    var routeKey: String { text("slug") }
}
