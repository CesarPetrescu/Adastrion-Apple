// SPDX-License-Identifier: GPL-3.0-only
import SwiftUI
import AdastrionClient

struct ProfileSettings: View {
    let workspace: Workspace
    @State private var activity = Activity()
    @State private var name = ""
    @State private var current = ""
    @State private var password = ""
    @State private var confirm = ""
    @State private var signOutDevices = true
    @State private var premium = Record()

    var body: some View {
        Form {
            ActivityRows(activity: activity)
            ProfilePhotoSection(workspace: workspace, activity: activity)
            Section("Account") {
                TextField("Name", text: $name)
                LabeledContent("Email", value: workspace.account.text("email"))
                Button("Save name") { saveName() }.disabled(trimmed.isEmpty || trimmed == workspace.account.text("name"))
            }
            Section {
                SecureField("Current password", text: $current).textContentType(.password)
                SecureField("New password", text: $password).textContentType(.newPassword)
                SecureField("Confirm new password", text: $confirm).textContentType(.newPassword)
                if workspace.codeEnabled || !workspace.devices.isEmpty {
                    Toggle("Also sign out Code devices", isOn: $signOutDevices)
                }
                Button("Change password") { changePassword() }.disabled(current.isEmpty || password.isEmpty || confirm.isEmpty)
            } header: { Text("Password") } footer: { Text("At least 10 characters. Your other sessions are signed out.") }
            if premium.flag("premium") {
                Section("Premium models") {
                    LabeledContent("Used this month", value: premiumUse)
                    ForEach(premium.records("models").filter { !$0.flag("available") }) { model in
                        LabeledContent(model.text("label", model.id), value: model.text("reason", "Not available"))
                    }
                }
            }
            if premium.fields["verified"] != nil {
                Section {
                    LabeledContent("Verified", value: premium.flag("verified") ? "On" : "Off")
                } header: { Text("Verified models") } footer: {
                    Text(premium.flag("verified") ? "Verified models have no money limit; their use is counted in tokens." : "Ask an administrator to switch Verified on for you.")
                }
            }
        }
        .formStyle(.grouped)
        .disabled(activity.busy)
        .task {
            name = workspace.account.text("name")
            premium = (try? await workspace.api.call("/api/premium")) ?? Record()
        }
    }

    private var trimmed: String { name.trimmingCharacters(in: .whitespacesAndNewlines) }
    private var premiumUse: String {
        let used = Words.dollars(micros: premium.number("usedMicros") ?? 0)
        let limit = Words.dollars(cents: premium.number("limitCents") ?? 0)
        return used + " of " + limit + " · resets " + Words.date(premium.text("resetsAt"))
    }

    private func saveName() {
        Task { await activity.run("Name saved") { try await workspace.saveAccount(try AccountChange.me(["name": trimmed])) } }
    }

    private func changePassword() {
        Task {
            await activity.run("Password changed. Your other sessions were signed out.") {
                let change = try AccountChange.password(current: current, new: password, confirm: confirm, signOutDevices: signOutDevices)
                try await workspace.saveAccount(change)
                current = ""
                password = ""
                confirm = ""
            }
        }
    }
}

struct AppearanceSettings: View {
    @AppStorage("appearance") private var appearance = "system"
    var body: some View {
        Form {
            Picker("Theme", selection: $appearance) {
                Text("System").tag("system")
                Text("Light").tag("light")
                Text("Dark").tag("dark")
            }
            .pickerStyle(.inline)
            Text("System follows your device. Text size follows your device's text size setting.")
                .font(.footnote).foregroundStyle(.secondary)
        }
        .formStyle(.grouped)
    }
}

struct NotificationSettings: View {
    let workspace: Workspace
    var body: some View {
        Form {
            Section {
                Toggle("Show in-app chat alerts", isOn: Binding(get: { workspace.liveAlerts }, set: { workspace.configureAlerts($0) }))
            } footer: {
                Text("A banner while the app is connected, when another chat finishes, fails or needs you.")
            }
            Section {
                NavigationLink("Email notifications") { SettingsScreen(workspace: workspace, tab: .email) }
            } footer: {
                Text("Alerts while the app is closed arrive by email on Apple devices.")
            }
        }
        .formStyle(.grouped)
    }
}

struct EmailSettings: View {
    let workspace: Workspace
    @State private var activity = Activity()
    @State private var prefs: Record?
    private let categories = [("questions", "Questions and decisions", "Only when your input is needed."),
                              ("failures", "Failures", "A task or chat needs attention after a failure."),
                              ("completions", "Finished work", "Chat replies, coordinator and Atlas tasks, and research ready for review.")]

    var body: some View {
        Form {
            ActivityRows(activity: activity)
            if let prefs {
                if !prefs.flag("available") { Text("Activity emails are not set up on this server.").foregroundStyle(.secondary) }
                if prefs.flag("pending") { Text("Check your inbox and confirm. Activity emails start after that.").foregroundStyle(.orange) }
                if prefs.flag("unconfirmed") && !prefs.flag("pending") {
                    Text("Your email address changed, so activity emails are paused until you confirm it.").foregroundStyle(.orange)
                    Button("Confirm address") { set("enabled", true, "Confirmation sent. Check your inbox.") }
                }
                Section {
                    Toggle("Activity emails", isOn: Binding(get: { prefs.flag("enabled") || prefs.flag("pending") },
                                                           set: { set("enabled", $0, $0 ? "Confirmation sent. Check your inbox." : "Activity emails off") }))
                        .disabled(!prefs.flag("available"))
                        .accessibilityIdentifier("email-enabled")
                } footer: { Text("Sent to \(workspace.account.text("email")). Password recovery and security emails are always sent.") }
                Section("Email me about") {
                    ForEach(categories.indices, id: \.self) { index in
                        let item = categories[index]
                        Toggle(isOn: Binding(get: { prefs.flag(item.0) }, set: { set(item.0, $0, "Saved") })) {
                            VStack(alignment: .leading) {
                                Text(item.1)
                                Text(item.2).font(.caption).foregroundStyle(.secondary)
                            }
                        }
                        .disabled(waiting(prefs))
                        .accessibilityIdentifier("email-" + item.0)
                    }
                }
                Section {
                    Toggle("Include titles", isOn: Binding(get: { prefs.flag("titles") }, set: { set("titles", $0, "Saved") }))
                        .disabled(waiting(prefs))
                } header: { Text("Privacy") } footer: { Text("Titles can be private and become visible to your email provider. Off keeps emails generic.") }
            } else if !activity.busy {
                ProgressView()
            }
        }
        .formStyle(.grouped)
        .disabled(activity.busy)
        .task { await load() }
        .refreshable { await load() }
    }

    private func waiting(_ prefs: Record) -> Bool {
        !prefs.flag("available") || prefs.flag("pending") || prefs.flag("unconfirmed")
    }

    private func load() async {
        await activity.run { prefs = try await workspace.api.call("/api/notifications/email") }
    }

    private func set(_ key: String, _ value: Bool, _ message: String) {
        guard let prefs else { return }
        Task {
            await activity.run(message) {
                self.prefs = try await AccountChange.email(prefs, set: key, to: value).send(using: workspace.api)
            }
        }
    }
}

struct ChatDefaultsSettings: View {
    let workspace: Workspace
    @State private var activity = Activity()
    private var user: Record { workspace.account }
    private var harness: String { user.text("defaultHarness", "pi") }
    private var choices: [Record] { workspace.models.filter { harness == "pi" || !$0.flag("piOnly") } }
    private var levels: [String] { workspace.models.first { $0.id == user.text("defaultModel") }?.strings("thinkingLevels") ?? [] }

    var body: some View {
        Form {
            ActivityRows(activity: activity)
            Section {
                Picker("Default mode", selection: binding("defaultMode", "chat")) {
                    Text("Chat").tag("chat")
                    Text("Agent").tag("agent")
                }
                Picker("Default harness", selection: Binding(get: { harness }, set: { setHarness($0) })) {
                    Text("Pi").tag("pi")
                    Text("DeepSeek Harness").tag("dsh")
                }
                Picker("Default model", selection: Binding(get: { user.text("defaultModel") }, set: { setModel($0) })) {
                    if !choices.contains(where: { $0.id == user.text("defaultModel") }) { Text("Current default").tag(user.text("defaultModel")) }
                    ForEach(choices) { model in Text(model.text("label", model.id)).tag(model.id) }
                }
                if !levels.isEmpty {
                    Picker("Default reasoning", selection: binding("defaultThinking", levels.first ?? "")) {
                        ForEach(levels, id: \.self) { Text($0.capitalized).tag($0) }
                    }
                }
                if user.fields["defaultUltra"] != nil {
                    Toggle("Ultra", isOn: Binding(get: { user.flag("defaultUltra") }, set: { save(["defaultUltra": $0]) }))
                    Stepper("Ultra helpers at once · \(user.number("ultraHelpers") ?? 1)",
                            value: Binding(get: { user.number("ultraHelpers") ?? 1 }, set: { save(["ultraHelpers": $0]) }), in: 1...6)
                }
            } header: { Text("New chats") } footer: { Text("Your starting choices for new chats, on every device. Existing chats keep theirs.") }
            Section {
                Picker("Visuals", selection: binding("visuals", "auto")) {
                    Text("Off").tag("off")
                    Text("Auto").tag("auto")
                    Text("Rich").tag("rich")
                }
            } header: { Text("Answers") } footer: { Text("Interactive visuals in answers: off, when they help, or whenever they make an answer clearer.") }
            Section {
                LabeledContent("Time zone", value: user.text("timeZone", "Not set"))
                if user.text("timeZone") != TimeZone.current.identifier {
                    Button("Use \(TimeZone.current.identifier)") { save(["timeZone": TimeZone.current.identifier]) }
                }
            } header: { Text("Schedules") } footer: { Text("Schedules your agents set up from a conversation use it.") }
        }
        .formStyle(.grouped)
        .disabled(activity.busy)
    }

    private func binding(_ key: String, _ fallback: String) -> Binding<String> {
        Binding(get: { user.text(key, fallback) }, set: { value in save([key: value]) })
    }

    private func setModel(_ id: String) {
        guard let model = workspace.models.first(where: { $0.id == id }) else { return }
        var fields: [String: Any] = ["defaultModel": id]
        let levels = model.strings("thinkingLevels")
        if !levels.isEmpty && !levels.contains(user.text("defaultThinking")) { fields["defaultThinking"] = levels.last ?? "" }
        save(fields)
    }

    /// A model that runs only with Pi moves to the first one the new harness offers.
    private func setHarness(_ value: String) {
        var fields: [String: Any] = ["defaultHarness": value]
        let current = workspace.models.first { $0.id == user.text("defaultModel") }
        if value == "dsh", current?.flag("piOnly") == true, let next = workspace.models.first(where: { !$0.flag("piOnly") }) {
            fields["defaultModel"] = next.id
        }
        save(fields)
    }

    private func save(_ fields: [String: Any]) {
        Task { await activity.run("Saved") { try await workspace.saveAccount(try AccountChange.me(fields)) } }
    }
}

struct BrowserSettings: View {
    let workspace: Workspace
    @State private var activity = Activity()
    var body: some View {
        Form {
            ActivityRows(activity: activity)
            Section {
                toggle("Keep Chrome logins in new private chats", "chromePersistenceDefault",
                       "Cookies and site storage survive when a workspace sleeps or restarts. Each chat can change it.")
                toggle("Share Chrome logins in new projects", "projectChromePersistenceDefault",
                       "All chats in the project share them, so members can use saved logins. Each project can change it.")
            } header: { Text("Chrome") } footer: {
                Text("Defaults for new chats and projects. Camoufox is always temporary: its cookies, storage and identity are discarded when it stops.")
            }
        }
        .formStyle(.grouped)
        .disabled(activity.busy)
    }

    private func toggle(_ label: String, _ key: String, _ detail: String) -> some View {
        Toggle(isOn: Binding(get: { workspace.account.flag(key) }, set: { value in
            Task { await activity.run("Saved") { try await workspace.saveAccount(try AccountChange.me([key: value])) } }
        })) {
            VStack(alignment: .leading) {
                Text(label)
                Text(detail).font(.caption).foregroundStyle(.secondary)
            }
        }
        .accessibilityIdentifier("browser-" + key)
    }
}
