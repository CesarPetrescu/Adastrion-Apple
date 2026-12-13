// SPDX-License-Identifier: GPL-3.0-only
import SwiftUI
import WebKit
import AdastrionClient

struct McpSettings: View {
    let workspace: Workspace
    @State private var activity = Activity()
    @State private var connections: [Record] = []
    @State private var adding = false

    var body: some View {
        List {
            ActivityRows(activity: activity)
            Section {
                if connections.isEmpty && !activity.busy {
                    Text("No connections yet. Add an MCP server URL, then sign in or enter its token. Each chat chooses which ones it uses.")
                        .foregroundStyle(.secondary)
                }
                ForEach(connections) { c in
                    NavigationLink {
                        McpConnectionView(workspace: workspace, connection: c) { await load() }
                    } label: {
                        VStack(alignment: .leading) {
                            Text(c.text("name"))
                            Text(c.text("message", McpAction.status(c))).font(.caption)
                                .foregroundStyle(c.text("message").isEmpty ? Color.secondary : Color.orange)
                        }
                    }
                    .accessibilityIdentifier("mcp-" + c.id)
                }
            } footer: { Text("Use your tools with Pi or DeepSeek Harness. Private chats start with all of them on.") }
        }
        .toolbar { ToolbarItem { Button("Add connection", systemImage: "plus") { adding = true }.accessibilityIdentifier("mcp-add") } }
        .sheet(isPresented: $adding) {
            NavigationStack {
                McpForm(workspace: workspace, editing: nil) { warning in
                    await load()
                    if let warning { activity.problem = warning }
                }
            }
        }
        .task { await load() }
        .refreshable { await load() }
    }

    private func load() async {
        await activity.run { connections = try await workspace.api.call("/api/mcps").records("connections") }
    }
}

struct McpConnectionView: View {
    let workspace: Workspace
    @State var connection: Record
    let changed: () async -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var activity = Activity()
    @State private var editing = false
    @State private var removing = false
    @State private var forgetting = false
    @State private var signIn: SignInPage?

    var body: some View {
        Form {
            ActivityRows(activity: activity)
            if !connection.text("message").isEmpty { Text(connection.text("message")).foregroundStyle(.orange) }
            Section("Connection") {
                LabeledContent("Status", value: McpAction.status(connection))
                LabeledContent("Address", value: connection.text("url"))
                LabeledContent("Transport", value: connection.text("transport") == "sse" ? "SSE" : "Streamable HTTP")
                LabeledContent("Authentication", value: ["oauth": "OAuth sign-in", "token": "Bearer token", "none": "No authentication"][connection.text("auth")] ?? "")
            }
            Section {
                if connection.text("auth") == "oauth" {
                    Button(connection.text("status") == "connected" ? "Sign in again" : "Sign in") { startSignIn() }
                        .accessibilityIdentifier("mcp-sign-in")
                }
                Button("Test connection") { act(.test, "Checked") }.accessibilityIdentifier("mcp-test")
                Button("Edit connection") { editing = true }
                if connection.text("auth") != "none" {
                    Button("Forget saved sign-in") { forgetting = true }
                }
            } header: { Text("Actions") } footer: { Text("Sign-in opens the provider's page. Adastrion keeps the credentials on the server.") }
            Section {
                Button("Remove connection", role: .destructive) { removing = true }.accessibilityIdentifier("mcp-remove")
            } footer: { Text("It is removed from every chat.") }
        }
        .formStyle(.grouped)
        .disabled(activity.busy)
        .navigationTitle(connection.text("name"))
        .sheet(isPresented: $editing) {
            NavigationStack {
                McpForm(workspace: workspace, editing: connection) { warning in
                    activity.problem = warning
                    await changed()
                    await reload()
                }
            }
        }
        .sheet(item: $signIn) { page in
            NavigationStack {
                OAuthSignIn(workspace: workspace, address: page.url) { result in
                    signIn = nil
                    Task {
                        if let result { activity.problem = result ? nil : "Sign-in could not be completed. Start sign-in again." }
                        await reload()
                        await changed()
                    }
                }
            }
        }
        .confirmationDialog("Remove \(connection.text("name"))?", isPresented: $removing, titleVisibility: .visible) {
            Button("Remove", role: .destructive) { remove() }
        } message: { Text("Chats lose its tools on their next call.") }
        .confirmationDialog("Forget the saved sign-in for \(connection.text("name"))?", isPresented: $forgetting, titleVisibility: .visible) {
            Button("Forget sign-in", role: .destructive) { act(.disconnect, "Disconnected") }
        } message: {
            Text(connection.text("auth") == "token" ? "The saved token is deleted. Chats lose its tools until you enter a token again."
                 : "Adastrion deletes its tokens. Chats lose its tools until you sign in again.")
        }
    }

    private func reload() async {
        await activity.run(keeping: true) {
            if let fresh = try await workspace.api.call("/api/mcps").records("connections").first(where: { $0.id == connection.id }) { connection = fresh }
        }
    }

    private func act(_ action: McpAction, _ message: String) {
        Task {
            await activity.run(message) {
                let reply = try await action.change(for: connection).send(using: workspace.api).object("connection")
                if reply.id == connection.id { connection = reply }
            }
            await changed()
        }
    }

    private func startSignIn() {
        Task {
            await activity.run {
                let reply = try await McpAction.signIn.change(for: connection).send(using: workspace.api)
                guard let url = URL(string: reply.text("authorizationUrl")), url.scheme?.lowercased() == "https" else {
                    throw CoreError("The server did not return a sign-in page.")
                }
                signIn = SignInPage(url: url)
            }
        }
    }

    private func remove() {
        Task {
            await activity.run { _ = try await McpAction.remove.change(for: connection).send(using: workspace.api) }
            if activity.problem == nil {
                await changed()
                dismiss()
            }
        }
    }
}

struct SignInPage: Identifiable {
    let id = UUID()
    let url: URL
}

struct McpForm: View {
    let workspace: Workspace
    let editing: Record?
    /// After a save: why the connection test did not pass, if it did not.
    let saved: (String?) async -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var draft = McpDraft()
    @State private var activity = Activity()
    private var kept: (secret: Bool, headers: Bool) { draft.keeps(editing) }

    var body: some View {
        Form {
            ActivityRows(activity: activity)
            Section {
                TextField("Name", text: $draft.name).accessibilityIdentifier("mcp-name")
                TextField("https://your-server.example/mcp", text: $draft.url).accessibilityIdentifier("mcp-url")
                    .autocorrectionDisabled()
                Picker("Transport", selection: $draft.transport) {
                    Text("Streamable HTTP").tag("http")
                    Text("SSE").tag("sse")
                }
                Picker("Authentication", selection: $draft.auth) {
                    Text("OAuth sign-in").tag("oauth")
                    Text("Bearer token").tag("token")
                    Text("No authentication").tag("none")
                }
                .accessibilityIdentifier("mcp-auth")
                if draft.auth == "token" {
                    SecureField(kept.secret ? "Leave blank to keep the saved token" : "Bearer token", text: $draft.token)
                        .accessibilityIdentifier("mcp-token")
                }
            }
            if draft.auth == "oauth" {
                Section {
                    TextField("Client ID", text: $draft.clientId).autocorrectionDisabled()
                    SecureField(kept.secret ? "Leave blank to keep the saved secret" : "Client secret", text: $draft.clientSecret)
                    TextField("Scopes", text: $draft.scope).autocorrectionDisabled()
                } header: { Text("OAuth client (optional)") } footer: {
                    Text("If your provider requires a registered client, use this callback: \(workspace.api.origin.url.absoluteString)/api/mcps/oauth/callback")
                }
            }
            Section {
                TextField(kept.headers ? "Leave blank to keep saved headers; {} clears them" : "{\"X-API-Key\": \"your-key\"}",
                          text: $draft.headers, axis: .vertical)
                    .font(.system(.body, design: .monospaced)).autocorrectionDisabled()
            } header: { Text("Custom headers as JSON (optional)") } footer: {
                if let editing, editing.text("url") != draft.url.trimmingCharacters(in: .whitespacesAndNewlines),
                   editing.flag("hasSecret") || editing.flag("hasHeaders") {
                    Text("A new address keeps no saved token, client secret or headers: enter them again, or {} for no headers.").foregroundStyle(.orange)
                }
            }
            if workspace.account.flag("isAdmin") { Toggle("Allow this LAN server", isOn: $draft.allowLan) }
        }
        .formStyle(.grouped)
        .disabled(activity.busy)
        .navigationTitle(editing == nil ? "Add a connection" : "Edit connection")
        .toolbar {
            ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
            ToolbarItem(placement: .confirmationAction) { Button("Save") { save() }.accessibilityIdentifier("mcp-save") }
        }
        .onAppear { if let editing { draft = McpDraft(editing) } }
    }

    private func save() {
        Task {
            var warning: String?
            await activity.run {
                let saved = try await draft.change(editing: editing).send(using: workspace.api).object("connection")
                guard !saved.id.isEmpty else { throw CoreError("The connection could not be verified.") }
                guard saved.text("auth") != "oauth" else { return }
                do {
                    let tested = try await McpAction.test.change(for: saved).send(using: workspace.api).object("connection")
                    if tested.text("status") != "connected" {
                        warning = "Saved, but the connection test failed" + (tested.text("message").isEmpty ? "." : ": " + tested.text("message"))
                    }
                } catch { warning = "Saved, but the connection could not be tested: " + error.localizedDescription }
            }
            if activity.problem == nil {
                await saved(warning)
                dismiss()
            }
        }
    }
}

/// The provider's sign-in page in an ephemeral web view, as Android does. When the provider redirects to the server's
/// callback, the view stops and this session finishes it: the callback needs this session's cookie, which no browser has.
struct OAuthSignIn: View {
    let workspace: Workspace
    let address: URL
    let finished: (Bool?) -> Void

    var body: some View {
        SignInWeb(address: address, prefix: workspace.api.origin.url.absoluteString + "/api/mcps/oauth/callback?", callback: { url in
            Task { @MainActor in
                do { finished(try await workspace.api.finishMcpOAuth(url)) } catch { finished(false) }
            }
        })
        .navigationTitle("Sign in")
        .toolbar { ToolbarItem(placement: .cancellationAction) { Button("Close") { finished(nil) } } }
        #if os(macOS)
        .frame(minWidth: 640, minHeight: 560)
        #endif
    }
}

private final class SignInCoordinator: NSObject, WKNavigationDelegate {
    let callbackPrefix: String
    let callback: (URL) -> Void
    var done = false
    init(callbackPrefix: String, callback: @escaping (URL) -> Void) {
        self.callbackPrefix = callbackPrefix
        self.callback = callback
    }

    func webView(_ webView: WKWebView, decidePolicyFor action: WKNavigationAction,
                 decisionHandler: @escaping (WKNavigationActionPolicy) -> Void) {
        guard let url = action.request.url else { decisionHandler(.cancel); return }
        if url.absoluteString.hasPrefix(callbackPrefix) {
            decisionHandler(.cancel)
            if !done { done = true; callback(url) }
        } else {
            decisionHandler(["https", "about"].contains(url.scheme?.lowercased() ?? "") ? .allow : .cancel)
        }
    }
}

private func signInWebView(_ address: URL, _ coordinator: SignInCoordinator) -> WKWebView {
    let config = WKWebViewConfiguration()
    config.websiteDataStore = .nonPersistent()
    let web = WKWebView(frame: .zero, configuration: config)
    web.navigationDelegate = coordinator
    web.load(URLRequest(url: address))
    return web
}

#if os(iOS)
private struct SignInWeb: UIViewRepresentable {
    let address: URL
    let prefix: String
    let callback: (URL) -> Void
    func makeCoordinator() -> SignInCoordinator { SignInCoordinator(callbackPrefix: prefix, callback: callback) }
    func makeUIView(context: Context) -> WKWebView { signInWebView(address, context.coordinator) }
    func updateUIView(_ uiView: WKWebView, context: Context) {}
}
#else
private struct SignInWeb: NSViewRepresentable {
    let address: URL
    let prefix: String
    let callback: (URL) -> Void
    func makeCoordinator() -> SignInCoordinator { SignInCoordinator(callbackPrefix: prefix, callback: callback) }
    func makeNSView(context: Context) -> WKWebView { signInWebView(address, context.coordinator) }
    func updateNSView(_ nsView: WKWebView, context: Context) {}
}
#endif
