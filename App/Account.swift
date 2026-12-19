// SPDX-License-Identifier: GPL-3.0-only
import SwiftUI
import Security
import AdastrionClient

struct Credentials: Codable {
    let origin: String
    let token: String
    let client: String
}

enum Vault {
    static var query: [String:Any] {
        [kSecClass as String:kSecClassGenericPassword,
         kSecAttrService as String:(Bundle.main.bundleIdentifier ?? "Adastrion") + ".account",
         kSecAttrAccount as String:"active", kSecUseDataProtectionKeychain as String:true]
    }
    /// Throws while the device is locked: the sign-in is kept but cannot be read yet.
    static func read() throws -> Credentials? {
        var request = query
        request[kSecReturnData as String] = true
        var item: CFTypeRef?
        let code = SecItemCopyMatching(request as CFDictionary, &item)
        if code == errSecInteractionNotAllowed { throw CoreError("Unlock this device to open your account.") }
        guard code == errSecSuccess, let data = item as? Data else { return nil }
        return try? JSONDecoder().decode(Credentials.self, from: data)
    }
    private static var draftQuery: [String:Any] {
        var request = query
        request[kSecAttrAccount as String] = "text-drafts"
        return request
    }
    static func savedDrafts() -> DraftSnapshot? {
        var request = draftQuery
        request[kSecReturnData as String] = true
        var item: CFTypeRef?
        guard SecItemCopyMatching(request as CFDictionary, &item) == errSecSuccess, let data = item as? Data else { return nil }
        return try? JSONDecoder().decode(DraftSnapshot.self,from:data)
    }
    static func writeDrafts(_ value: DraftSnapshot?) -> Bool {
        guard let value else {
            let code = SecItemDelete(draftQuery as CFDictionary)
            return code == errSecSuccess || code == errSecItemNotFound
        }
        guard let data = try? JSONEncoder().encode(value) else { return false }
        let fields = [kSecValueData as String:data]
        let code = SecItemUpdate(draftQuery as CFDictionary,fields as CFDictionary)
        guard code == errSecItemNotFound else { return code == errSecSuccess }
        var item = draftQuery
        item[kSecValueData as String] = data
        item[kSecAttrAccessible as String] = kSecAttrAccessibleWhenUnlockedThisDeviceOnly
        return SecItemAdd(item as CFDictionary,nil) == errSecSuccess
    }
    /// Draft attachments (`DraftFolder`): the app's own Application Support, not Keychain or the App Group.
    static var draftRoot: URL {
        FileManager.default.urls(for:.applicationSupportDirectory,in:.userDomainMask)[0]
            .appendingPathComponent(Bundle.main.bundleIdentifier ?? "Adastrion",isDirectory:true)
            .appendingPathComponent("Drafts",isDirectory:true)
    }
    static func clear() {
        _ = writeDrafts(nil)
        DraftFolder.clear(root:draftRoot)
        SecItemDelete(query as CFDictionary)
    }
    static func save(_ value: Credentials) -> Bool {
        guard let data = try? JSONEncoder().encode(value) else { return false }
        var attributes = query
        attributes[kSecValueData as String] = data
        attributes[kSecAttrAccessible as String] = kSecAttrAccessibleWhenUnlockedThisDeviceOnly
        clear()
        return SecItemAdd(attributes as CFDictionary, nil) == errSecSuccess
    }
}

@MainActor @Observable
final class Account {
    /// Bumped by every sign-in and sign-out. Work begun for one session (a timed prompt retry, a share
    /// being staged) compares it before publishing anything, so nothing lands after that session ended.
    private(set) static var generation = 0
    var workspace: Workspace?
    var demo = false
    var loading = true
    var message: String?
    /// A kept sign-in that could not be opened yet (offline, server down, device locked). Shown with Retry.
    var stalled: String?
    var address = "https://chat.adastrion.com"
    private var receipt = ""
    private var attempted = false

    /// Every outcome leaves a screen: the workspace, Retry, or the sign-in form.
    func restore(again: Bool = false) async {
        guard workspace == nil, again ? !loading : !attempted else { return }
        attempted = true
        loading = true
        stalled = nil
        Handoff.restoring = true
        defer { loading = false; if stalled == nil { Handoff.restoring = false } }
        #if DEBUG
        let arguments = ProcessInfo.processInfo.arguments
        if arguments.contains("--test-workspace") {
            workspace = try? Workspace.testWorkspace()
            return
        }
        if arguments.contains("--test-restore-failure") {
            try? await Task.sleep(for: .milliseconds(400))
            stalled = "The test server could not be reached."
            return
        }
        #endif
        // Keychain calls block their thread. Off the main thread, launch always draws its first frame.
        let saved: (Credentials?, DraftSnapshot?)
        do { saved = try await Task.detached(priority: .userInitiated) { (try Vault.read(), Vault.savedDrafts()) }.value }
        catch { stalled = error.localizedDescription; return }
        guard let credentials = saved.0 else { return }
        address = credentials.origin
        do {
            let origin = try Origin(address)
            // Its own time limit, so a stalled network ends in Retry rather than a long spinner.
            let probe = URLSessionConfiguration.ephemeral
            probe.timeoutIntervalForResource = 20
            let response = try await CoreAPI(origin: origin, cookie: credentials.token, configuration: probe).call("/api/auth/me")
            try activate(CoreAPI(origin: origin, cookie: credentials.token), response, credentials)
            workspace?.storeDrafts = Vault.writeDrafts
            workspace?.draftFiles = DraftFolder(root:Vault.draftRoot,client:credentials.client)
            if let snapshot = saved.1 { workspace?.restoreDrafts(snapshot) }
        } catch {
            if (error as? CoreError)?.status == 401 {
                Vault.clear()
                Handoff.signOut(expired: true)
                message = error.localizedDescription
            } else { stalled = error.localizedDescription }
        }
    }

    func signIn(email: String, password: String, registering name: String? = nil) async {
        loading = true
        message = nil
        defer { loading = false }
        do {
            let origin = try Origin(address)
            let api = CoreAPI(origin: origin)
            let (response, token): (Record, String)
            if let name {
                (response, token) = try await api.register(name: name, email: email, password: password)
            } else {
                (response, token) = try await api.login(email: email, password: password)
            }
            let credentials = Credentials(origin: origin.url.absoluteString, token: token, client: UUID().uuidString)
            try activate(CoreAPI(origin: origin, cookie: token), response, credentials)
            if Vault.save(credentials) {
                workspace?.storeDrafts = Vault.writeDrafts
                workspace?.draftFiles = DraftFolder(root:Vault.draftRoot,client:credentials.client)
            } else {
                workspace?.error = "Keychain is unavailable for this build. You can continue, but will need to sign in again on launch."
            }
        } catch { message = error.localizedDescription }
    }

    private func activate(_ client: CoreAPI, _ response: Record, _ credentials: Credentials) throws {
        let user = response.object("user")
        guard !user.id.isEmpty else { throw CoreError("Account information is unavailable.") }
        #if os(iOS)
        let platform = "ios"
        #else
        let platform = "macos"
        #endif
        let active = Workspace(api: client, account: user, controller: Controller(kind:platform, id:credentials.client))
        Self.generation += 1
        let session = Self.generation
        active.signedIn = { Account.generation == session }
        active.onExpiry = { [weak self, weak active] in
            guard let self, let active, self.workspace === active else { return }
            self.logout(expired: true)
        }
        receipt = response.text("logoutReceipt")
        Handoff.attach(active)
        workspace = active
    }

    func logout(expired: Bool = false) {
        guard let old = workspace else { return }
        let logoutReceipt = receipt
        receipt = ""
        Self.generation += 1
        old.retire()
        workspace = nil
        Handoff.signOut(expired: expired)
        Vault.clear()
        if expired {
            old.close()
            message = "Your session expired. Sign in again."
        } else {
            Task {
                defer { old.api.close() }
                do {
                    let body: [String:Any] = logoutReceipt.isEmpty ? [:] : ["logoutReceipt":logoutReceipt]
                    _ = try await old.api.call("/api/auth/logout", "POST", body)
                } catch {
                    if workspace == nil { message = "Signed out here. The server could not confirm sign-out." }
                }
            }
        }
    }
}

struct AccountView: View {
    @State private var session = Account()
    @State private var email = ""
    @State private var password = ""
    @State private var checking = false
    @State private var registering = false
    @State private var name = ""
    @State private var recovery = false
    @State private var incoming: URL?
    @State private var custom = false
    @Environment(\.scenePhase) private var phase
    var body: some View {
        Group {
            if let workspace = session.workspace {
                ClientView(workspace: workspace, incoming: $incoming) { session.logout() }
                    .id(ObjectIdentifier(workspace))
            } else if session.demo {
                #if os(macOS)
                WorkspaceView().toolbar {
                    ToolbarItem(placement: .primaryAction) {
                        Button("Leave offline demo") { session.demo = false }
                    }
                }
                #else
                VStack(spacing: 0) {
                    WorkspaceView()
                    Button { session.demo = false } label: {
                        Text("Leave offline demo").frame(minHeight: 44)
                    }
                }
                #endif
            } else if session.loading {
                ProgressView("Connecting to Adastrion…").frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if let problem = session.stalled {
                ContentUnavailableView {
                    Label("Can’t open your account", systemImage: "wifi.exclamationmark")
                } description: {
                    Text(problem + "\n" + session.address)
                } actions: {
                    Button("Retry") { Task { await session.restore(again: true) } }.buttonStyle(.borderedProminent)
                    Button("Sign in again") { session.stalled = nil; Handoff.restoring = false }
                }
            } else {
                ScrollView {
                    VStack(alignment: .leading, spacing: 18) {
                        Image(systemName: "chevron.left.forwardslash.chevron.right")
                            .font(.system(size: 35, weight: .semibold)).foregroundStyle(.indigo)
                        Text("Adastrion Code").font(.largeTitle.bold())
                        Text("Sign in to your chats, projects and connected computers.")
                            .foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                        Group {
                            if registering { TextField("Your name", text: $name) }
                            TextField("Email", text: $email)
                                .textContentType(.username)
                                #if os(iOS)
                                .textInputAutocapitalization(.never).keyboardType(.emailAddress)
                                #endif
                                .autocorrectionDisabled()
                            SecureField("Password", text: $password)
                                .textContentType(registering ? .newPassword : .password).onSubmit { signIn() }
                        }
                        .textFieldStyle(.roundedBorder)
                        .controlSize(.large)
                        DisclosureGroup(isExpanded: $custom) {
                            TextField("https://", text: $session.address)
                                .textFieldStyle(.roundedBorder)
                                .autocorrectionDisabled()
                                #if os(iOS)
                                .textInputAutocapitalization(.never).keyboardType(.URL)
                                #endif
                        } label: {
                            Text(session.address).lineLimit(1).font(.footnote.monospaced())
                        }
                        if let message = session.message { Text(message).font(.callout).foregroundStyle(.red) }
                        Button(action: signIn) { Text(registering ? "Create account" : "Sign in").frame(maxWidth: .infinity) }
                            .buttonStyle(.borderedProminent).controlSize(.large)
                            .disabled(email.isEmpty || password.isEmpty || (registering && (name.isEmpty || password.count < 10)))
                        if registering {
                            Text("Use at least 10 characters.").font(.caption)
                        }
                        Button(registering ? "Use an existing account" : "Create account") {
                            if registering {
                                registering = false
                                password = ""
                                session.message = nil
                            } else { checkRegistration() }
                        }.buttonStyle(.borderless).disabled(checking)
                        if !registering {
                            Button("Forgot password?") { recovery = true }.buttonStyle(.borderless)
                        }
                        Button { session.demo = true } label: {
                            Text("Explore offline demo").frame(maxWidth: .infinity)
                        }
                        .buttonStyle(.borderless).accessibilityIdentifier("offline-demo")
                    }
                    .padding(28).frame(maxWidth: 440).frame(maxWidth: .infinity).padding(.top, 40)
                }
            }
        }
        .task { await session.restore() }
        .onChange(of: phase) { if phase == .active && session.stalled != nil { Task { await session.restore(again: true) } } }
        .onContinueUserActivity(NSUserActivityTypeBrowsingWeb) { activity in
            if let url = activity.webpageURL, url.scheme?.lowercased() == "https" { incoming = url }
        }
        .onOpenURL { url in
            if ["adastrion-code","https"].contains(url.scheme?.lowercased() ?? "") { incoming = url }
            else if url.isFileURL { Handoff.shared.open(file:url) }
        }
        .onChange(of: session.address) { registering = false; session.message = nil; password = "" }
        .sheet(isPresented: $recovery) {
            RecoveryView(address: session.address, email: email)
        }
    }

    private func checkRegistration() {
        let address = session.address
        checking = true
        Task {
            defer { checking = false }
            do {
                let status = try await CoreAPI(origin: Origin(address)).call("/api/auth/status")
                guard address == session.address else { return }
                if status.flag("registrationOpen") {
                    session.message = nil
                    password = ""
                    registering = true
                } else { session.message = "Registration is closed. Ask the server administrator for an account." }
            } catch { session.message = error.localizedDescription }
        }
    }

    private func signIn() {
        guard !email.isEmpty && !password.isEmpty && !session.loading else { return }
        let secret = password
        password = ""
        let identity = registering ? name.trimmingCharacters(in: .whitespacesAndNewlines) : nil
        Task { await session.signIn(email: email.trimmingCharacters(in: .whitespacesAndNewlines), password: secret, registering: identity) }
    }
}

private struct RecoveryView: View {
    @Environment(\.dismiss) private var dismiss
    let address: String
    @State var email: String
    @State private var link = ""
    @State private var password = ""
    @State private var busy = false
    @State private var message = ""
    @State private var finished = false

    var body: some View {
        NavigationStack {
            Form {
                Text(address).font(.footnote).foregroundStyle(.secondary)
                if !finished {
                    Section("Send a reset email") {
                        TextField("Email", text: $email).autocorrectionDisabled()
                        Button("Request link") { submit(reset: false) }.disabled(email.isEmpty)
                    }
                    Section("Already have a reset link?") {
                        SecureField("Paste the link from your email", text: $link)
                        SecureField("New password (10+ characters)", text: $password).textContentType(.newPassword)
                        Text("Resetting signs out other sessions and connected computers.").font(.caption)
                        Button("Reset password") { submit(reset: true) }.disabled(link.isEmpty || password.count < 10)
                    }
                }
                if busy { ProgressView() }
                if !message.isEmpty { Text(message).accessibilityIdentifier("recovery-status") }
            }
            .formStyle(.grouped).disabled(busy)
            .navigationTitle("Account recovery")
            .toolbar { Button("Done") { dismiss() } }
        }
        #if os(macOS)
        .frame(minWidth: 450, minHeight: 420)
        #endif
    }

    private func submit(reset: Bool) {
        busy = true
        Task {
            defer { busy = false }
            do {
                let origin = try Origin(address)
                let api = CoreAPI(origin: origin)
                let result: Record
                if reset {
                    let token = try origin.resetToken(from: link)
                    result = try await api.call("/api/auth/reset-password","POST",["token":token, "password":password])
                    link = ""; password = ""; finished = true
                } else {
                    result = try await api.call("/api/auth/forgot-password","POST",["email":email.trimmingCharacters(in:.whitespacesAndNewlines)])
                }
                message = result.text("message", "Check your email.")
            } catch { message = error.localizedDescription }
        }
    }
}
