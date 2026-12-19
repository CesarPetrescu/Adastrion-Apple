// SPDX-License-Identifier: GPL-3.0-only
import SwiftUI
import AdastrionClient

/// The generation of account reads: each read takes the next one, and only the newest may apply its answer.
/// ponytail: one counter for every workspace; a stray bump only drops a read.
@MainActor private var accountReads = 0

extension Workspace {
    /// The account as the server knows it now, so a role changed in another session shows here. A newer read, or any change
    /// to the account while this one was in flight (a saved profile, a lost role), makes its answer stale: it is dropped.
    func refreshAccount() async {
        accountReads += 1
        let generation = accountReads, before = account
        guard let user = try? await api.call("/api/auth/me").object("user"), generation == accountReads, user.id == account.id,
              NSDictionary(dictionary: account.fields).isEqual(to: before.fields) else { return }
        account = user
    }

    /// An admin call. A 403 that means the role is gone (the account read after it says so) closes every admin screen,
    /// whatever the cached account says; any other 403 is that call's error and is shown where it happened.
    func admin<T>(_ call: () async throws -> T) async throws -> T {
        do { return try await call() } catch let error as CoreError where error.status == 403 {
            let now = (try? await api.call("/api/auth/me").object("user")).flatMap { $0.id == account.id ? $0 : nil }
            if AdminAction.roleLost(error, now: now) { account = account.merging(["isAdmin": false]) }
            throw error
        }
    }
}

/// Re-reads the account on open and on each return to the app.
struct AccountRefresh: ViewModifier {
    let workspace: Workspace
    @Environment(\.scenePhase) private var phase
    func body(content: Content) -> some View {
        content.task(id: phase) { if phase == .active { await workspace.refreshAccount() } }
    }
}

/// An administrator's screen: without the role its content (and the data it holds) goes at once and the screen closes.
struct AdminOnly: ViewModifier {
    let workspace: Workspace
    @Environment(\.dismiss) private var dismiss
    private var admin: Bool { workspace.account.flag("isAdmin") }
    func body(content: Content) -> some View {
        Group {
            if admin { content } else { Text("Only administrators can open this.").foregroundStyle(.secondary) }
        }
        .refreshesAccount(workspace)
        .onChange(of: admin) { if !admin { dismiss() } }
    }
}

extension View {
    func refreshesAccount(_ workspace: Workspace) -> some View { modifier(AccountRefresh(workspace: workspace)) }
    func adminOnly(_ workspace: Workspace) -> some View { modifier(AdminOnly(workspace: workspace)) }
}

/// Administration, with the sections Android has natively. Only administrators see it; the server checks every call.
struct AdminView: View {
    let workspace: Workspace

    var body: some View {
        List {
            Section("People") {
                row("Users", "person.2", "People who can sign in.") { AdminUsers(workspace: workspace) }
                row("Premium models", "diamond", "Who can use Premium models.") { AdminPremium(workspace: workspace) }
                row("Verified models", "checkmark.seal", "Who may use verified models.") { AdminVerified(workspace: workspace) }
                row("API", "curlybraces", "Personal API keys on this server.") { AdminApi(workspace: workspace) }
            }
            Section("Server") {
                row("Sandboxes and nodes", "shippingbox", "Running agent sandboxes and where they run.") { AdminSandboxes(workspace: workspace) }
                row("Errors", "exclamationmark.shield", "Look up an error report.") { AdminErrors(workspace: workspace) }
                row("System", "info.circle", "Models, sandbox image and isolation.") { AdminSystem(workspace: workspace) }
                row("Rollouts", "flag", "Atlas in people's chats and AI replies for Code.") { AdminRollouts(workspace: workspace) }
                row("Server Ledger", "flask", "Research for people without their own Ledger.") { AdminLedger(workspace: workspace) }
                row("Model health", "waveform.path.ecg", "Live status and 30 days of availability.") { AdminModelHealth(workspace: workspace) }
                row("Usage", "chart.bar", "Tokens by model and by person.") { AdminUsage(workspace: workspace) }
            }
        }
        .navigationTitle("Administration")
        .webFallback(workspace, .admin)
        .adminOnly(workspace)
    }

    private func row<Destination: View>(_ title: String, _ symbol: String, _ detail: String,
                                        @ViewBuilder destination: @escaping () -> Destination) -> some View {
        NavigationLink { destination().adminOnly(workspace) } label: {
            VStack(alignment: .leading) {
                Label(title, systemImage: symbol)
                Text(detail).font(.caption).foregroundStyle(.secondary)
            }
        }
        .accessibilityIdentifier("admin-" + title)
    }
}

struct AdminUsers: View {
    let workspace: Workspace
    @State private var activity = Activity()
    @State private var users: [Record] = []
    @State private var adding = false

    var body: some View {
        List {
            ActivityRows(activity: activity)
            ForEach(users) { user in
                NavigationLink {
                    AdminUserView(workspace: workspace, user: user) { await load(keeping: true) }.adminOnly(workspace)
                } label: {
                    VStack(alignment: .leading) {
                        Text(user.text("name", user.text("email"))) + Text(user.flag("isAdmin") ? "  Admin" : "").foregroundColor(.secondary)
                        Text(line(user)).font(.caption).foregroundStyle(.secondary)
                    }
                }
                .accessibilityIdentifier("admin-user-" + user.text("email"))
            }
        }
        .navigationTitle("Users")
        .toolbar { ToolbarItem { Button("Add user", systemImage: "person.badge.plus") { adding = true }.accessibilityIdentifier("admin-add-user") } }
        .sheet(isPresented: $adding) { NavigationStack { AdminNewUser(workspace: workspace) { await load(keeping: true) }.adminOnly(workspace) } }
        .task { await load() }
        .refreshable { await load() }
    }

    private func line(_ user: Record) -> String {
        let state = user.flag("disabled") ? "Disabled · " : ""
        return "\(state)\(user.text("email")) · \(user.number("chatCount") ?? 0) chats · joined \(Words.date(user.text("createdAt")))"
    }

    private func load(keeping: Bool = false) async {
        await activity.run(keeping: keeping) { users = try await workspace.admin { try await workspace.api.call("/api/admin/users") }.records("users") }
    }
}

struct AdminUserView: View {
    let workspace: Workspace
    @State var user: Record
    let changed: () async -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var activity = Activity()
    @State private var name = ""
    @State private var email = ""
    @State private var admin = false
    @State private var enabled = true
    @State private var password = ""
    @State private var confirm: AdminAction?
    private var me: Bool { user.id == workspace.account.id }

    var body: some View {
        Form {
            ActivityRows(activity: activity)
            if me { Text("This is your own account. You cannot remove your own administrator role or disable yourself.").font(.footnote) }
            Section("Account") {
                TextField("Name", text: $name)
                TextField("Email", text: $email).autocorrectionDisabled()
                Toggle("Administrator", isOn: $admin).disabled(me)
                Toggle("Can sign in", isOn: $enabled).disabled(me).accessibilityIdentifier("admin-user-enabled")
                if !enabled && !user.flag("disabled") { Text("Disabling signs them out everywhere and stops their running agents.").font(.footnote) }
                Button("Save changes") { save(.update(user, name: name, email: email, admin: admin, enabled: enabled), "Saved") }
                    .accessibilityIdentifier("admin-user-save")
            }
            Section {
                SecureField("New password", text: $password)
                Button("Set password") { save(.password(user, password), "Password set") }.disabled(password.count < 10)
            } header: { Text("Password") } footer: { Text("At least 10 characters. Setting it signs them out everywhere.") }
            Section {
                Button("Sign out everywhere") { confirm = .signOut(user) }
                if !me { Button("Delete account", role: .destructive) { confirm = .deleteUser(user) }.accessibilityIdentifier("admin-user-delete") }
            }
        }
        .formStyle(.grouped)
        .disabled(activity.busy)
        .navigationTitle(user.text("name", user.text("email")))
        .onAppear { reset() }
        .confirmationDialog(confirmTitle, isPresented: Binding(get: { confirm != nil }, set: { if !$0 { confirm = nil } }), titleVisibility: .visible) {
            Button(confirmTitle, role: .destructive) { if let confirm { save(confirm, "Done") } }
        } message: { Text(confirmMessage) }
    }

    private var deleting: Bool {
        if case .deleteUser? = confirm { return true }
        return false
    }
    private var confirmTitle: String { deleting ? "Delete account" : "Sign out everywhere" }
    private var confirmMessage: String {
        deleting ? "\(user.text("email")) and all of their chats, workspaces and memories will be deleted. Running sandboxes are stopped."
            : "\(user.text("email")) will be signed out of every browser and Code computer. The account stays enabled."
    }

    private func reset() {
        name = user.text("name")
        email = user.text("email")
        admin = user.flag("isAdmin")
        enabled = !user.flag("disabled")
    }

    private func save(_ action: AdminAction, _ message: String) {
        confirm = nil
        Task {
            var removed = false
            await activity.run(message) {
                let change = try action.change()
                let reply = try await workspace.admin { try await change.send(using: workspace.api) }
                if case .deleteUser = action { removed = true }
                if case .signOut = action {
                    activity.done = "Signed out \(reply.number("sessions") ?? 0) sessions and \(reply.number("devices") ?? 0) Code computers."
                }
                let updated = reply.object("user")
                if updated.id == user.id { user = updated; password = ""; reset() }
            }
            await changed()
            if removed { dismiss() }
        }
    }
}

struct AdminNewUser: View {
    let workspace: Workspace
    let created: () async -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var activity = Activity()
    @State private var name = ""
    @State private var email = ""
    @State private var password = ""
    @State private var admin = false

    var body: some View {
        Form {
            ActivityRows(activity: activity)
            TextField("Name", text: $name).accessibilityIdentifier("admin-new-name")
            TextField("Email", text: $email).autocorrectionDisabled().accessibilityIdentifier("admin-new-email")
            SecureField("Password (10+ characters)", text: $password).accessibilityIdentifier("admin-new-password")
            Toggle("Administrator", isOn: $admin)
            Text("Share the password with them privately.").font(.footnote).foregroundStyle(.secondary)
        }
        .formStyle(.grouped)
        .disabled(activity.busy)
        .navigationTitle("Add user")
        .toolbar {
            ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
            ToolbarItem(placement: .confirmationAction) { Button("Create") { create() }.accessibilityIdentifier("admin-new-save") }
        }
    }

    private func create() {
        Task {
            await activity.run {
                let change = try AdminAction.createUser(name: name, email: email, password: password, admin: admin).change()
                _ = try await workspace.admin { try await change.send(using: workspace.api) }
            }
            if activity.problem == nil { await created(); dismiss() }
        }
    }
}
