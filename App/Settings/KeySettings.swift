// SPDX-License-Identifier: GPL-3.0-only
import SwiftUI
import AdastrionClient

struct GitKeySettings: View {
    let workspace: Workspace
    @State private var activity = Activity()
    @State private var keys: [Record] = []
    @State private var name = ""
    @State private var project = ""
    private var owned: [Record] { workspace.projects.filter { $0.text("role", "owner") == "owner" } }

    var body: some View {
        Form {
            ActivityRows(activity: activity)
            Section("Keys") {
                if keys.isEmpty && !activity.busy { Text("No Git keys yet.").foregroundStyle(.secondary) }
                ForEach(keys) { key in
                    NavigationLink {
                        GitKeyView(workspace: workspace, key: key) { await load() }
                    } label: {
                        VStack(alignment: .leading) {
                            Text(key.text("name"))
                            Text([key.text("projectName", "Personal"), key.text("fingerprint")].joined(separator: " · "))
                                .font(.caption).foregroundStyle(.secondary).lineLimit(1)
                        }
                    }
                    .accessibilityIdentifier("git-key-" + key.id)
                }
            }
            Section {
                TextField("Key name", text: $name).accessibilityIdentifier("git-key-name")
                Picker("Used in", selection: $project) {
                    Text("My private chats").tag("")
                    ForEach(owned) { Text($0.text("name")).tag($0.id) }
                }
                Button("Create key") { create() }.disabled(name.trimmingCharacters(in: .whitespaces).isEmpty).accessibilityIdentifier("git-key-create")
            } header: { Text("New key") } footer: { Text("Adastrion keeps the private half. Add the public key to your Git host, then agents can push and pull.") }
        }
        .formStyle(.grouped)
        .disabled(activity.busy)
        .task { await load() }
        .refreshable { await load() }
    }

    private func load(keeping: Bool = false) async {
        await activity.run(keeping: keeping) { keys = try await workspace.api.call("/api/git-keys").records("keys") }
    }

    private func create() {
        Task {
            await activity.run("Key created. Add its public key to your Git host.") {
                _ = try await GitKeyAction.create(name: name, projectID: project).change().send(using: workspace.api)
                name = ""
            }
            await load(keeping: true)
        }
    }
}

struct GitKeyView: View {
    let workspace: Workspace
    let key: Record
    let changed: () async -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var activity = Activity()
    @State private var connections: [Record] = []
    @State private var editing: Record?
    @State private var adding = false
    @State private var deleting = false

    var body: some View {
        Form {
            ActivityRows(activity: activity)
            Section {
                Text(key.text("publicKey")).font(.system(.caption, design: .monospaced)).textSelection(.enabled)
                Button("Copy public key", systemImage: "doc.on.doc") { Clipboard.copy(key.text("publicKey")); activity.done = "Copied" }
                LabeledContent("Fingerprint", value: key.text("fingerprint"))
                LabeledContent("Used in", value: key.text("projectName", "My private chats"))
                LabeledContent("Last used", value: key.text("lastUsedAt").isEmpty ? "Never" : Words.date(key.text("lastUsedAt")))
            } header: { Text("Public key") }
            Section {
                if connections.isEmpty { Text("No SSH connections.").foregroundStyle(.secondary) }
                ForEach(connections) { c in
                    Button { editing = c } label: {
                        LabeledContent(c.text("alias"), value: "\(c.text("user"))@\(c.text("host")):\(c.number("port") ?? 22)")
                    }
                }
                Button("Add SSH connection", systemImage: "plus") { adding = true }.accessibilityIdentifier("ssh-add")
            } header: { Text("SSH connections") } footer: { Text("Agents in these chats run ssh <alias> to reach your servers with this key.") }
            if key.flag("canManage") {
                Section { Button("Delete key", role: .destructive) { deleting = true }.accessibilityIdentifier("git-key-delete") }
            }
        }
        .formStyle(.grouped)
        .disabled(activity.busy)
        .navigationTitle(key.text("name"))
        .task { await load() }
        .sheet(isPresented: $adding) { NavigationStack { SshForm(workspace: workspace, key: key, editing: nil, others: connections) { await load() } } }
        .sheet(item: $editing) { c in NavigationStack { SshForm(workspace: workspace, key: key, editing: c, others: connections) { await load() } } }
        .confirmationDialog("Delete \(key.text("name"))?", isPresented: $deleting, titleVisibility: .visible) {
            Button("Delete key", role: .destructive) { delete() }
        } message: { Text("Agents can no longer use it, and its SSH connections are removed.") }
    }

    private func load() async {
        await activity.run {
            let all = try await workspace.api.call("/api/git-keys").records("keys")
            connections = all.first { $0.id == key.id }?.records("connections") ?? []
        }
    }

    private func delete() {
        Task {
            await activity.run { _ = try await GitKeyAction.delete.change(for: key).send(using: workspace.api) }
            if activity.problem == nil { await changed(); dismiss() }
        }
    }
}

struct SshForm: View {
    let workspace: Workspace
    let key: Record
    let editing: Record?
    let others: [Record]
    let saved: () async -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var draft = SshDraft()
    @State private var activity = Activity()
    @State private var checked: [Record] = []
    @State private var removing = false

    var body: some View {
        Form {
            ActivityRows(activity: activity)
            Section {
                TextField("Alias", text: $draft.alias).autocorrectionDisabled().accessibilityIdentifier("ssh-alias")
                TextField("Host", text: $draft.host).autocorrectionDisabled().accessibilityIdentifier("ssh-host")
                TextField("Port", text: $draft.port)
                TextField("User", text: $draft.user).autocorrectionDisabled()
                Picker("Jump host", selection: $draft.jumpID) {
                    Text("None").tag("")
                    ForEach(others.filter { $0.id != editing?.id }) { Text($0.text("alias")).tag($0.id) }
                }
                TextField("Note", text: $draft.note)
            }
            Section {
                TextField("ssh-ed25519 AAAA… (or a known_hosts line)", text: $draft.hostKeys, axis: .vertical)
                    .font(.system(.caption, design: .monospaced)).autocorrectionDisabled()
                Button("Check host keys") { check() }.disabled(draft.host.isEmpty)
                ForEach(checked.indices, id: \.self) { index in
                    Text(checked[index].text("type") + " " + checked[index].text("fingerprint")).font(.caption)
                }
                if !checked.isEmpty { Button("Trust these keys") { draft.hostKeys = GitKeyAction.hostKeysText(checked); checked = [] } }
                if draft.hostKeys.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    Toggle("Trust the first key it sees", isOn: $draft.trustFirst)
                }
            } header: { Text("Host keys") } footer: { Text("Paste them, or check them: Adastrion connects once and shows the server's keys.") }
            if let editing {
                Section { Button("Remove connection", role: .destructive) { removing = true } }
            }
        }
        .formStyle(.grouped)
        .disabled(activity.busy)
        .navigationTitle(editing == nil ? "Add SSH connection" : editing?.text("alias") ?? "")
        .toolbar {
            ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
            ToolbarItem(placement: .confirmationAction) { Button("Save") { save() }.accessibilityIdentifier("ssh-save") }
        }
        .onAppear { if let editing { draft = SshDraft(editing) } }
        .confirmationDialog("Remove \(editing?.text("alias") ?? "")?", isPresented: $removing, titleVisibility: .visible) {
            Button("Remove connection", role: .destructive) { if let editing { remove(editing) } }
        } message: {
            Text("Agents can no longer run ssh \(editing?.text("alias") ?? "") with \(key.text("name")). Chats that use it fail until you add it again.")
        }
    }

    private func check() {
        Task {
            await activity.run {
                checked = try await GitKeyAction.checkHost(host: draft.host, port: draft.port).change(for: key).send(using: workspace.api).records("hostKeys")
            }
        }
    }

    private func save() { finish { try draft.change(key: key, editing: editing) } }

    private func remove(_ c: Record) { finish { try GitKeyAction.removeConnection(c).change(for: key) } }

    private func finish(_ make: @escaping () throws -> Change) {
        Task {
            await activity.run { _ = try await make().send(using: workspace.api) }
            if activity.problem == nil { await saved(); dismiss() }
        }
    }
}

struct ApiKeySettings: View {
    let workspace: Workspace
    @State private var activity = Activity()
    @State private var overview = Record()
    @State private var creating = false
    @State private var created: String?
    @State private var secret: String?
    @State private var pending: (key: Record, action: ApiKeyAction)?
    @State private var confirming = false
    @State private var limiting: Record?
    @State private var limit = ""

    var body: some View {
        Form {
            ActivityRows(activity: activity)
            if !overview.fields.isEmpty {
                if !overview.flag("enabled") {
                    Text(overview.text("disabledReason") == "server_disabled" ? "API keys are off on this server." : "An administrator set your API limit to zero.")
                        .foregroundStyle(.orange)
                }
                Section {
                    LabeledContent("Base URL", value: overview.text("baseUrl"))
                    Button("Copy base URL", systemImage: "doc.on.doc") { Clipboard.copy(overview.text("baseUrl")); activity.done = "Copied" }
                    LabeledContent("Today", value: usage(overview.object("today").number("chargedTokens"), overview.number("effectiveDailyTokenCap")))
                    LabeledContent("Keys", value: "\(overview.number("keyCount") ?? 0) of \(overview.number("maxKeysPerAccount") ?? 0)")
                } header: { Text("Your API") } footer: { Text("OpenAI-compatible. Send Authorization: Bearer <key>.") }
                Section("Keys") {
                    if overview.records("keys").isEmpty { Text("No keys yet.").foregroundStyle(.secondary) }
                    ForEach(overview.records("keys")) { key in keyRow(key) }
                }
                Section {
                    Button("Create key", systemImage: "plus") { creating = true }
                        .disabled(!overview.flag("enabled") || (overview.number("keyCount") ?? 0) >= (overview.number("maxKeysPerAccount") ?? 0))
                        .accessibilityIdentifier("api-key-create")
                }
            }
        }
        .formStyle(.grouped)
        .disabled(activity.busy)
        .task { await load() }
        .refreshable { await load() }
        .sheet(isPresented: $creating, onDismiss: { created = nil }) {
            NavigationStack {
                ApiKeyForm(workspace: workspace, models: overview.records("models"), secret: $created) { await load(keeping: true) }
            }
        }
        .sheet(isPresented: Binding(get: { secret != nil }, set: { if !$0 { secret = nil } })) {
            NavigationStack { SecretView(secret: secret ?? "") { secret = nil } }
        }
        .confirmationDialog(confirmTitle, isPresented: $confirming, titleVisibility: .visible) {
            Button(confirmTitle, role: .destructive) { if let pending { act(pending.key, pending.action) } }
        } message: { Text(confirmMessage) }
        .alert("Daily limit", isPresented: Binding(get: { limiting != nil }, set: { if !$0 { limiting = nil } })) {
            TextField("Tokens a day", text: $limit)
            Button("Save") { if let key = limiting { act(key, .limit(Int(limit.filter(\.isNumber)) ?? 0)) } }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("Tokens this key may use each UTC day, within your account's \(Words.tokens(overview.number("effectiveDailyTokenCap"))).")
        }
    }

    private var confirmTitle: String {
        if case .revoke? = pending?.action { return "Revoke key" }
        return "Rotate key"
    }
    private var confirmMessage: String {
        if case .revoke? = pending?.action { return "Apps using it stop working at once. This cannot be undone." }
        return "The old secret stops working at once. The new one is shown once."
    }

    private func keyRow(_ key: Record) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(key.text("name"))
            Text(keyLine(key)).font(.caption).foregroundStyle(.secondary)
            Text(usage(key.object("today").number("chargedTokens"), key.number("dailyTokenCap")) + " today")
                .font(.caption).foregroundStyle(.secondary)
            HStack {
                Button("Daily limit") { limit = String(key.number("dailyTokenCap") ?? 0); limiting = key }.buttonStyle(.bordered)
                    .accessibilityIdentifier("api-key-limit-" + key.id)
                Button("Rotate") { pending = (key, .rotate); confirming = true }.buttonStyle(.bordered)
                Button("Revoke", role: .destructive) { pending = (key, .revoke); confirming = true }.buttonStyle(.bordered)
                    .accessibilityIdentifier("api-key-revoke-" + key.id)
            }
        }
    }

    private func keyLine(_ key: Record) -> String {
        let state = key.text("state") == "expired" ? "Expired" : "Active"
        let used = key.text("lastUsedAt").isEmpty ? "never" : Words.date(key.text("lastUsedAt"))
        return "\(key.text("prefix"))… · \(state) · last used \(used)"
    }

    private func usage(_ used: Int?, _ limit: Int?) -> String {
        "\(Words.tokens(used)) of \(Words.tokens(limit)) tokens"
    }

    private func load(keeping: Bool = false) async {
        await activity.run(keeping: keeping) { overview = try await workspace.api.call("/api/me/api-keys") }
    }

    private func act(_ key: Record, _ action: ApiKeyAction) {
        pending = nil
        Task {
            await activity.run {
                let change = try action.change(for: key)
                guard case .rotate = action else { _ = try await change.send(using: workspace.api); return }
                do { secret = try ApiKeyAction.secret(from: try await change.send(using: workspace.api)).secret }
                catch let error where ApiKeyAction.uncertain(error) {
                    throw CoreError("\(key.text("name")) may have been rotated without its new secret reaching this device, so its old secret may no longer work. "
                        + "Check its prefix below; if it changed, rotate it again and update the apps that use it.")
                }
            }
            await load(keeping: true)
        }
    }
}

struct ApiKeyForm: View {
    let workspace: Workspace
    let models: [Record]
    /// The parent's: a key created while this sheet closes still reaches it.
    @Binding var secret: String?
    let finished: () async -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var activity = Activity()
    @State private var sending = false
    @State private var name = ""
    @State private var cap = ""
    @State private var expiry = 0
    @State private var allModels = true
    @State private var chosen = Set<String>()

    var body: some View {
        if let secret {
            SecretView(secret: secret) { dismiss() }
        } else {
            form
        }
    }

    private var form: some View {
        Form {
            ActivityRows(activity: activity)
            Section {
                TextField("Name", text: $name).accessibilityIdentifier("api-key-name")
                TextField("Daily token limit (optional)", text: $cap)
                Picker("Expires", selection: $expiry) {
                    Text("Never").tag(0)
                    Text("In 30 days").tag(30)
                    Text("In 90 days").tag(90)
                    Text("In 365 days").tag(365)
                }
            }
            Section("Models") {
                Toggle("Every current and future model", isOn: $allModels)
                if !allModels {
                    ForEach(models.filter { $0.flag("available") }) { model in
                        Toggle(model.text("label", model.id), isOn: Binding(get: { chosen.contains(model.id) }, set: { on in
                            if on { chosen.insert(model.id) } else { chosen.remove(model.id) }
                        }))
                    }
                }
            }
        }
        .formStyle(.grouped)
        .disabled(sending)
        .interactiveDismissDisabled(sending)
        .navigationTitle("Create API key")
        .toolbar {
            ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() }.disabled(sending) }
            ToolbarItem(placement: .confirmationAction) { Button("Create") { create() }.disabled(sending).accessibilityIdentifier("api-key-save") }
        }
    }

    private func create() {
        guard !sending else { return }
        sending = true
        Task {
            await activity.run {
                let limit = cap.trimmingCharacters(in: .whitespaces)
                guard limit.isEmpty || Int(limit) != nil else { throw CoreError("Enter the daily token limit as a whole number.") }
                let change = try ApiKeyAction.create(name: name, dailyTokenCap: Int(limit), models: allModels ? nil : Array(chosen).sorted(),
                                                     expiryDays: expiry == 0 ? nil : expiry).change()
                do { secret = try ApiKeyAction.secret(from: try await change.send(using: workspace.api)).secret }
                catch let error where ApiKeyAction.uncertain(error) {
                    throw CoreError("The key may have been created without its secret reaching this device. If it is in your list, revoke it and create another.")
                }
            }
            await finished()
            sending = false
        }
    }
}

/// A new secret, shown once: never stored by the app.
struct SecretView: View {
    let secret: String
    let close: () -> Void
    var body: some View {
        Form {
            Section {
                Text(secret).font(.system(.body, design: .monospaced)).textSelection(.enabled).accessibilityIdentifier("api-key-secret")
                Button("Copy", systemImage: "doc.on.doc") { Clipboard.copy(secret) }
            } footer: { Text("Copy it now. It is not shown again.") }
        }
        .formStyle(.grouped)
        .navigationTitle("Your new key")
        .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done") { close() } } }
        .interactiveDismissDisabled()
    }
}
