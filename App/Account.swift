// SPDX-License-Identifier: GPL-3.0-only
import SwiftUI
import Security
import AdastrionClient

private struct Credentials: Codable {
    let origin: String
    let token: String
    let client: String
}

private enum Vault {
    static var query: [String:Any] {
        [kSecClass as String:kSecClassGenericPassword,
         kSecAttrService as String:(Bundle.main.bundleIdentifier ?? "Adastrion") + ".account",
         kSecAttrAccount as String:"active", kSecUseDataProtectionKeychain as String:true]
    }
    static func read() -> Credentials? {
        var request = query
        request[kSecReturnData as String] = true
        var item: CFTypeRef?
        guard SecItemCopyMatching(request as CFDictionary, &item) == errSecSuccess, let data = item as? Data else { return nil }
        return try? JSONDecoder().decode(Credentials.self, from: data)
    }
    static func clear() { SecItemDelete(query as CFDictionary) }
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
    var workspace: Workspace?
    var demo = false
    var loading = true
    var message: String?
    var address = "https://chat.adastrion.com"
    private var receipt = ""
    private var attempted = false

    func restore() async {
        guard !attempted else { return }
        attempted = true
        defer { loading = false }
        #if DEBUG
        if ProcessInfo.processInfo.arguments.contains("--test-workspace") {
            workspace = try? Workspace.testWorkspace()
            return
        }
        #endif
        guard let credentials = Vault.read() else { return }
        address = credentials.origin
        do {
            let client = CoreAPI(origin: try Origin(address), cookie: credentials.token)
            let response = try await client.call("/api/auth/me")
            try activate(client, response, credentials)
        } catch {
            if (error as? CoreError)?.status == 401 { Vault.clear() }
            message = error.localizedDescription
        }
    }

    func signIn(email: String, password: String) async {
        loading = true
        message = nil
        defer { loading = false }
        do {
            let origin = try Origin(address)
            let (response, token) = try await CoreAPI(origin: origin).login(email: email, password: password)
            let credentials = Credentials(origin: origin.url.absoluteString, token: token, client: UUID().uuidString)
            try activate(CoreAPI(origin: origin, cookie: token), response, credentials)
            if !Vault.save(credentials) {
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
        active.onExpiry = { [weak self, weak active] in
            guard let self, let active, self.workspace === active else { return }
            self.logout(expired: true)
        }
        receipt = response.text("logoutReceipt")
        workspace = active
    }

    func logout(expired: Bool = false) {
        guard let old = workspace else { return }
        let logoutReceipt = receipt
        receipt = ""
        workspace = nil
        Vault.clear()
        if expired {
            old.close()
            message = "Your session expired. Sign in again."
        } else {
            Task {
                defer { old.close() }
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
    @State private var custom = false
    var body: some View {
        Group {
            if let workspace = session.workspace {
                ClientView(workspace: workspace) { session.logout() }
                    .id(ObjectIdentifier(workspace))
            } else if session.demo {
                WorkspaceView().safeAreaInset(edge: .bottom) {
                    Button("Leave offline demo") { session.demo = false }.padding(8)
                }
            } else if session.loading {
                ProgressView("Connecting to Adastrion…").frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                ScrollView {
                    VStack(alignment: .leading, spacing: 18) {
                        Image(systemName: "chevron.left.forwardslash.chevron.right")
                            .font(.system(size: 35, weight: .semibold)).foregroundStyle(.indigo)
                        Text("Adastrion Code").font(.largeTitle.bold())
                        Text("Sign in to your chats, projects and connected computers.")
                            .foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                        Group {
                            TextField("Email", text: $email)
                                .textContentType(.username)
                                #if os(iOS)
                                .textInputAutocapitalization(.never).keyboardType(.emailAddress)
                                #endif
                                .autocorrectionDisabled()
                            SecureField("Password", text: $password)
                                .textContentType(.password).onSubmit { signIn() }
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
                        Button(action: signIn) { Text("Sign in").frame(maxWidth: .infinity) }
                            .buttonStyle(.borderedProminent).controlSize(.large)
                            .disabled(email.isEmpty || password.isEmpty)
                        Button { session.demo = true } label: {
                            Text("Explore offline demo").frame(maxWidth: .infinity)
                        }
                        .buttonStyle(.borderless)
                    }
                    .padding(28).frame(maxWidth: 440).frame(maxWidth: .infinity).padding(.top, 40)
                }
            }
        }
        .task { await session.restore() }
    }

    private func signIn() {
        guard !email.isEmpty && !password.isEmpty && !session.loading else { return }
        let secret = password
        password = ""
        Task { await session.signIn(email: email.trimmingCharacters(in: .whitespacesAndNewlines), password: secret) }
    }
}
