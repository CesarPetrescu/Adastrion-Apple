// SPDX-License-Identifier: GPL-3.0-only
import SwiftUI
import AdastrionClient

struct PreferencesView: View {
    let workspace: Workspace
    @Environment(\.dismiss) private var dismiss
    @State private var name = ""
    @State private var mode = "chat"
    @State private var harness = "pi"
    @State private var model = ""
    @State private var thinking = ""
    @State private var timeZone = ""
    @State private var visuals = "auto"
    @State private var ultra = false
    @State private var helpers = 1
    @State private var current = ""
    @State private var password = ""
    @State private var signOut = true
    @State private var saving = false
    @State private var problem: String?
    private var levels: [String] {
        workspace.models.first(where: { $0.id == model })?.strings("thinkingLevels") ?? []
    }

    var body: some View {
        Form {
            Section("Account") {
                Text(workspace.account.text("email")).foregroundStyle(.secondary)
                TextField("Display name", text: $name)
                LabeledContent("Time zone", value: timeZone)
                Button("Use this device’s time zone") { timeZone = TimeZone.current.identifier }
            }
            if workspace.storeDrafts != nil {
                Section("Drafts on this device") {
                    Toggle("Keep drafts on this device",isOn:Binding(get:{workspace.keepsTextDrafts},set:{workspace.keepDrafts($0)}))
                    Text("Restore unsent chat and group messages, with their attachments, when reopening this session. Text stays in Keychain, files in this app's storage. Nothing sends automatically. Signing out clears them.")
                        .font(.footnote).foregroundStyle(.secondary)
                }
            }
            Section("Activity") {
                Toggle("Show in-app chat alerts",isOn:Binding(get:{workspace.liveAlerts},set:{workspace.configureAlerts($0)}))
                Text("Show a banner while connected when another chat finishes, fails or needs you. For alerts when the app is closed, use Tools → Email notifications.")
                    .font(.footnote).foregroundStyle(.secondary)
                #if os(iOS)
                PushSettings(workspace:workspace)
                #else
                BackgroundAlertToggle(workspace:workspace)
                #endif
            }
            Section("New chats") {
                Picker("Mode",selection:$mode) {
                    Text("Chat").tag("chat")
                    Text("Agent").tag("agent")
                }
                Picker("Engine",selection:$harness) {
                    Text("Pi").tag("pi")
                    Text("DSH").tag("dsh")
                }
                Picker("Model",selection:$model) {
                    if !workspace.models.contains(where: { $0.id == model }) { Text("Current default").tag(model) }
                    ForEach(workspace.models) { option in Text(option.text("label", option.id)).tag(option.id) }
                }.onChange(of: model) {
                    if !levels.contains(thinking) { thinking = levels.first ?? "" }
                }
                if !levels.isEmpty {
                    Picker("Reasoning", selection: $thinking) {
                        ForEach(levels, id:\.self) { Text($0.capitalized).tag($0) }
                    }
                }
                Picker("Interactive visuals", selection: $visuals) {
                    Text("Off").tag("off")
                    Text("Automatic").tag("auto")
                    Text("Rich").tag("rich")
                }
                Toggle("Ultra by default", isOn: $ultra)
                if ultra { Stepper("Helpers at once · \(helpers)", value: $helpers, in: 1...6) }
            }
            Section("Change password") {
                SecureField("Current password", text: $current).textContentType(.password)
                SecureField("New password (10+ characters)", text: $password).textContentType(.newPassword)
                if !password.isEmpty {
                    Text("Saving your new password signs out your other sessions.").font(.footnote)
                    Toggle("Also sign out Code computers", isOn: $signOut)
                }
            }
            if let problem { Text(problem).foregroundStyle(.red) }
        }
        .formStyle(.grouped).disabled(saving)
        .navigationTitle("Account settings")
        .toolbar {
            ToolbarItem(placement:.cancellationAction) { Button("Cancel") { dismiss() }.disabled(saving) }
            ToolbarItem(placement:.confirmationAction) {
                Button("Save") { save() }.disabled(saving || name.trimmingCharacters(in:.whitespacesAndNewlines).isEmpty ||
                    ((!password.isEmpty || !current.isEmpty) && (password.count < 10 || current.isEmpty)))
            }
        }
        .interactiveDismissDisabled(saving)
        .onAppear {
            let user = workspace.account
            name = user.text("name")
            mode = user.text("defaultMode","chat")
            harness = user.text("defaultHarness","pi")
            model = user.text("defaultModel")
            thinking = user.text("defaultThinking")
            timeZone = user.text("timeZone", TimeZone.current.identifier)
            visuals = user.text("visuals","auto")
            ultra = user.flag("defaultUltra")
            helpers = user.number("ultraHelpers") ?? 1
        }
    }

    private func save() {
        saving = true
        Task {
            defer { saving = false }
            var fields: [String:Any] = [:]
            let user = workspace.account
            for (key,value) in ["name":name, "defaultMode":mode, "defaultHarness":harness, "defaultModel":model,
                                "defaultThinking":thinking, "visuals":visuals, "timeZone":timeZone]
                where !value.isEmpty && user.text(key) != value { fields[key] = value }
            if user.flag("defaultUltra") != ultra { fields["defaultUltra"] = ultra }
            if user.number("ultraHelpers") != helpers { fields["ultraHelpers"] = helpers }
            if !password.isEmpty {
                fields["currentPassword"] = current
                fields["newPassword"] = password
                fields["signOutDevices"] = signOut
            }
            do {
                if !fields.isEmpty {
                    let updated = try await workspace.api.call("/api/auth/me","PATCH",fields).object("user")
                    guard updated.id == user.id else { throw CoreError("Account update could not be verified.") }
                    workspace.account = updated
                    await workspace.refresh()
                }
                dismiss()
            } catch { problem = error.localizedDescription; workspace.report(error) }
        }
    }
}
