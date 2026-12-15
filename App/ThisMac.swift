// SPDX-License-Identifier: GPL-3.0-only
// "This Mac": the Mac as an Adastrion Code host (AdastrionHost in Packages/AdastrionClient). Its window, menu bar extra
// and the model both share. Docs: docs/MAC-HOST.md.
#if os(macOS)
import AdastrionHost
import AppKit
import ServiceManagement
import SwiftUI

@MainActor @Observable
final class ThisMac {
    static let shared = ThisMac()

    /// A sign-in in progress: the code to check, then the account to accept or decline here.
    struct SignIn {
        let link: CoreLink
        var grant: Grant?
        var account: HostState.Account?
        var name = ""
    }

    private(set) var state = HostPaths.load()
    private(set) var status = CodeHost.Status()
    private(set) var startsAtLogin = SMAppService.mainApp.status == .enabled
    var signIn: SignIn?
    var error: String?
    @ObservationIgnored private(set) var host: CodeHost?
    @ObservationIgnored private var pending: Task<Void, Never>?

    /// Only credentials the person at this Mac accepted do remote work.
    var accepted: Bool { state?.signedIn == true && state?.confirmedAt != nil }
    /// The folders as they count on this Mac now: a grant turned off here shows off, with any sync failure.
    var folders: [CodeHost.FolderStatus] { status.folders }
    var running: Int { status.sessions.filter { $0.running }.count }
    /// Sessions with a prompt admitted, Pi starting or a run: what Stop can stop.
    var busy: Int { status.sessions.filter { $0.busy }.count }

    private init() {
        // the host folder is this app's, or another process's (adastrion-host): then nothing here touches its sign-ins
        do { try HostPaths.lock() } catch { self.error = error.localizedDescription; return }
        // a sign-in nobody accepted here (the app quit at the question): revoke it rather than keep it
        Task { try? await CoreLink.dropPending() }
        guard let state, state.signedIn, let link = try? CoreLink(state: state) else { return }
        if state.confirmedAt != nil { Task { await run(link) } }
        else { Task { await link.signOut(); self.state = HostPaths.load() } }
    }

    func begin(server: String) {
        error = nil
        pending = Task {
            do {
                let link = try CoreLink(state: HostState(server: server.trimmingCharacters(in: .whitespaces)))
                signIn = SignIn(link: link)
                let grant = try await link.authorize(version: AdastrionHostInfo.version)
                signIn?.grant = grant
                openSignInPage()
                let account = try await link.redeem(grant)
                signIn?.account = account
                signIn?.name = await link.state.deviceName
            } catch is CancellationError {
            } catch { fail(error); signIn = nil }
        }
    }

    func openSignInPage() {
        guard let g = signIn?.grant, let url = URL(string: g.verificationURIComplete.isEmpty ? g.verificationURI : g.verificationURIComplete) else { return }
        NSWorkspace.shared.open(url)
    }

    func accept() async {
        guard let s = signIn else { return }
        do {
            try await s.link.confirm(name: s.name.trimmingCharacters(in: .whitespaces))
            state = await s.link.state
            signIn = nil
            await run(s.link)
        } catch { fail(error) }
    }

    /// Cancel before approval, or decline after it: either way this Mac keeps no credentials.
    func decline() async {
        pending?.cancel()
        guard let s = signIn else { return }
        signIn = nil
        await s.link.signOut()
        state = HostPaths.load()
    }

    private func run(_ link: CoreLink) async {
        do {
            let host = try await CodeHost(link: link, version: AdastrionHostInfo.version)
            host.onChange = { status in Task { @MainActor in ThisMac.shared.status = status } }
            for folder in await link.state.folders { access(folder) }
            self.host = host
            status = host.status
            host.start()
            MacUpdates.shared.report()
        } catch { fail(error) }
    }

    /// Resolves a folder's security-scoped bookmark so the folder stays reachable however the app is built.
    private func access(_ folder: HostState.Folder) {
        guard let data = folder.bookmark else { return }
        var stale = false
        // ponytail: a moved folder keeps its registered path; forget and add it again
        if let url = try? URL(resolvingBookmarkData: data, options: .withSecurityScope, relativeTo: nil, bookmarkDataIsStale: &stale) {
            _ = url.startAccessingSecurityScopedResource()
        }
    }

    func addFolder() async {
        guard let host else { return }
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.allowsMultipleSelection = false
        panel.prompt = "Add folder"
        panel.message = "Choose a folder Adastrion Code may work in. App control and Atlas stay off until you turn them on."
        guard panel.runModal() == .OK, let url = panel.url else { return }
        do {
            let bookmark = try? url.bookmarkData(options: .withSecurityScope, includingResourceValuesForKeys: nil, relativeTo: nil)
            let folder = try await host.addFolder(url, bookmark: bookmark)
            access(folder)
        } catch { fail(error) }
        state = await host.link.state
    }

    /// Call only after the person confirmed turning a grant on. An Off that did not reach the disk or Adastrion stays
    /// off and shows "Sync failed" on its folder.
    func set(_ folder: HostState.Folder, app: Bool? = nil, atlas: Bool? = nil) async {
        guard let host else { return }
        do { try await host.setGrants(folder.id, appControl: app, atlasDelegation: atlas) }
        catch let e as HostError where e.code == "sync_failed" {}
        catch { fail(error) }
        state = await host.link.state
    }

    func forget(_ folder: HostState.Folder) async {
        guard let host else { return }
        do { try await host.forget(folder.id) } catch { fail(error) }
        state = await host.link.state
    }

    var canUpdate: Bool { host?.canUpdate ?? true }
    func updateStatus(_ state:String, version:String?, automatic:Bool) {
        host?.reportUpdate(state,version:version,automatic:automatic)
    }

    func stopAll() { host?.stopAll() }

    func signOut() async {
        guard let host else { return }
        await shutdown()
        let r = await host.link.signOut()
        if let e = r.local { error = "Not signed out on this Mac: \(e.localizedDescription)" }
        else if !r.revoked { error = "Signed out on this Mac. Adastrion could not be reached: remove this device there to end its sign-in." }
        state = HostPaths.load()
    }

    /// Waits for this Mac's saves of what was turned off or forgotten here: why the last one failed, if it did.
    func flush() async -> String? { await host?.flush() }

    /// Every Pi ended and its tree swept, the channel closed (sign-out, Quit).
    func shutdown() async {
        guard let host else { return }
        if !(await host.shutdown()) { error = "Some of Pi's processes may still be running." }
        self.host = nil
        status = CodeHost.Status()
    }

    func setStartsAtLogin(_ on: Bool) {
        do { if on { try SMAppService.mainApp.register() } else { try SMAppService.mainApp.unregister() } } catch { fail(error) }
        startsAtLogin = SMAppService.mainApp.status == .enabled
    }

    private func fail(_ e: Error) { error = e.localizedDescription }
}

/// The host starts with the app, window or not, and keeps running in the menu bar when the windows close.
@MainActor final class ThisMacAppDelegate: NSObject, NSApplicationDelegate {
    func applicationDidFinishLaunching(_ notification: Notification) { _ = ThisMac.shared; MacUpdates.shared.start() }
    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { false }
    /// Quit waits for what was turned off or forgotten here to be saved (asking first when it could not be), then
    /// (10 s at most) for Pi to end, so no run outlives the app.
    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        Task {
            if let why = await ThisMac.shared.flush() {
                let alert = NSAlert()
                alert.messageText = "A folder change was not saved"
                alert.informativeText = "What you turned off or forgot on this Mac is off now, but could not be saved, so it may count again when the app starts: \(why)"
                alert.addButton(withTitle: "Don't Quit")
                alert.addButton(withTitle: "Quit Anyway")
                if alert.runModal() == .alertFirstButtonReturn { return sender.reply(toApplicationShouldTerminate: false) }
            }
            await ThisMac.shared.shutdown()
            sender.reply(toApplicationShouldTerminate: true)
        }
        return .terminateLater
    }
}

private struct Pill: View {
    let text: String
    let color: Color
    var body: some View {
        Text(text).font(.caption.weight(.semibold)).padding(.horizontal, 8).padding(.vertical, 2)
            .background(color.opacity(0.18), in: Capsule()).foregroundStyle(color)
    }
}

struct ThisMacView: View {
    private let mac = ThisMac.shared
    @State private var server = "https://chat.adastrion.com"
    @State private var consent: Consent?
    @State private var forgetting: HostState.Folder?
    @State private var permissionFolder: HostState.Folder?

    private struct Consent: Identifiable {
        let folder: HostState.Folder
        let atlas: Bool
        var id: String { folder.id + (atlas ? ".atlas" : ".app") }
    }

    var body: some View {
        Form {
            if let s = mac.signIn { signIn(s) }
            else if !mac.accepted {
                Section {
                    Label("Let your Adastrion apps run Pi in folders on this Mac.", systemImage: "laptopcomputer")
                    TextField("Server", text: $server)
                    Button("Sign in") { mac.begin(server: server) }.buttonStyle(.borderedProminent)
                } header: { Text("Host Code work on this Mac") }
            } else {
                device
                folders
                work
            }
            MacUpdateSection()
        }
        .formStyle(.grouped)
        .navigationTitle("This Mac")
        .sheet(item:$permissionFolder) { MacProjectPermissions(folder:$0) }
        .alert(consent?.atlas == true ? "Turn on Atlas delegation?" : "Turn on App control?",
               isPresented: Binding(get: { consent != nil }, set: { if !$0 { consent = nil } }), presenting: consent) { c in
            Button("Turn on") { Task { await mac.set(c.folder, app: c.atlas ? nil : true, atlas: c.atlas ? true : nil) } }
            Button("Cancel", role: .cancel) {}
        } message: { c in
            let what: String = c.atlas ? AdastrionHostInfo.atlasConsent : AdastrionHostInfo.appControlConsent
            let account: String = mac.state?.account.email ?? ""
            Text(verbatim: "\(what)\n\n\(c.folder.path)\nAccount: \(account)")
        }
        .confirmationDialog("Forget \(forgetting?.name ?? "this folder")?", isPresented: Binding(get: { forgetting != nil }, set: { if !$0 { forgetting = nil } }),
                            presenting: forgetting) { f in
            Button("Stop its work and forget it", role: .destructive) { Task { await mac.forget(f) } }
        } message: { f in Text("\(f.path)\nYour files stay where they are.") }
        .alert("This Mac", isPresented: Binding(get: { mac.error != nil }, set: { if !$0 { mac.error = nil } })) {
            Button("OK") { mac.error = nil }
        } message: { Text(mac.error ?? "") }
    }

    @ViewBuilder private func signIn(_ s: ThisMac.SignIn) -> some View {
        if let account = s.account {
            Section {
                LabeledContent("Approved by", value: account.name.isEmpty ? account.email : "\(account.name) · \(account.email)")
                ForEach(AdastrionHostInfo.disclosure, id: \.self) { Label($0, systemImage: "info.circle").font(.callout) }
                TextField("Device name", text: Binding(get: { mac.signIn?.name ?? "" }, set: { mac.signIn?.name = $0 }))
                HStack {
                    Button("Decline", role: .cancel) { Task { await mac.decline() } }
                    Spacer()
                    Button("Accept remote work for \(account.email)") { Task { await mac.accept() } }.buttonStyle(.borderedProminent)
                }
            } header: { Text("Accept remote work on this Mac?") }
        } else if let grant = s.grant {
            Section {
                LabeledContent("Code") { Text(grant.userCode).font(.title2.monospaced().weight(.semibold)).textSelection(.enabled) }
                Text("Approve this Mac in the browser page that opened, after checking it shows the same code.").foregroundStyle(.secondary)
                HStack {
                    Button("Cancel", role: .cancel) { Task { await mac.decline() } }
                    Spacer()
                    Button("Open the page again") { mac.openSignInPage() }
                }
            } header: { Text("Sign in") }
        } else {
            Section { ProgressView("Starting sign-in…") }
        }
    }

    private var device: some View {
        Section {
            LabeledContent("Account", value: mac.state?.account.email ?? "")
            LabeledContent("Device", value: mac.state?.deviceName ?? "")
            LabeledContent("Server", value: mac.state?.server ?? "")
            if mac.status.agentLimit > 0 {
                LabeledContent("Agents") {
                    Text("\(mac.status.sessions.filter { $0.busy }.count) of \(mac.status.agentLimit) active · \(mac.status.waiting) waiting")
                }
            }
            LabeledContent("Connection") { Pill(text: mac.status.connection, color: mac.status.online ? .green : .orange) }
            if let e = mac.status.lastError { LabeledContent("Last error") { Text(e).foregroundStyle(.red).textSelection(.enabled) } }
            Toggle("Start at login", isOn: Binding(get: { mac.startsAtLogin }, set: { mac.setStartsAtLogin($0) }))
            Button("Sign out this Mac", role: .destructive) { Task { await mac.signOut() } }
        } header: { Text("This Mac") }
    }

    private var folders: some View {
        Section {
            if mac.folders.isEmpty { Text("No folders yet. Pi works only in folders you add here.").foregroundStyle(.secondary) }
            ForEach(mac.folders) { s in
                let f = s.folder
                VStack(alignment: .leading, spacing: 6) {
                    HStack {
                        Label(f.name, systemImage: "folder").font(.headline)
                        Spacer()
                        if s.syncError != nil { Pill(text: "Sync failed", color: .red) }
                        Button("Forget…") { forgetting = f }.buttonStyle(.borderless)
                    }
                    Text(f.path).font(.caption.monospaced()).foregroundStyle(.secondary).textSelection(.enabled)
                    Toggle("App control", isOn: Binding(get: { f.appControl }, set: { on in
                        if on { consent = Consent(folder: f, atlas: false) } else { Task { await mac.set(f, app: false) } }
                    }))
                    Toggle("Atlas delegation", isOn: Binding(get: { f.atlasDelegation }, set: { on in
                        if on { consent = Consent(folder: f, atlas: true) } else { Task { await mac.set(f, atlas: false) } }
                    })).disabled(!f.appControl)
                    Button("Project data permissions…") { permissionFolder = f }.buttonStyle(.link)
                    if let e = s.syncError { Text(e).font(.caption).foregroundStyle(.red).textSelection(.enabled) }
                }.padding(.vertical, 4)
            }
            Button("Add folder…", systemImage: "folder.badge.plus") { Task { await mac.addFolder() } }
        } header: { Text("Folders") }
    }

    private var work: some View {
        Section {
            if mac.status.sessions.isEmpty { Text("No Code sessions on this Mac.").foregroundStyle(.secondary) }
            ForEach(mac.status.sessions) { s in
                HStack {
                    Label(s.folder, systemImage: "chevron.left.forwardslash.chevron.right")
                    Spacer()
                    if s.questions > 0 { Pill(text: "\(s.questions) waiting", color: .blue) }
                    Pill(text: s.running ? "Running" : "Idle", color: s.running ? .green : .secondary)
                }
            }
            Button("Stop all work", systemImage: "stop.circle", role: .destructive) { mac.stopAll() }.disabled(mac.busy == 0)
        } header: { Text("Active work") }
    }
}

struct ThisMacMenu: View {
    @Environment(\.openWindow) private var openWindow
    private let mac = ThisMac.shared
    var body: some View {
        if mac.accepted {
            Text("\(mac.state?.deviceName ?? "This Mac") · \(mac.status.connection)")
            Text("\(mac.running) running · \(mac.status.sessions.count) sessions")
        } else {
            Text("This Mac is not hosting Code work")
        }
        Divider()
        Button("Stop all work") { mac.stopAll() }.disabled(mac.busy == 0)
        Button("Open This Mac…") {
            openWindow(id: "this-mac")
            NSApp.activate(ignoringOtherApps: true)
        }
        Divider()
        Button("Quit Adastrion Code") { NSApp.terminate(nil) }.keyboardShortcut("q")
    }
}

struct ThisMacMenuIcon: View {
    private let mac = ThisMac.shared
    var body: some View {
        Image(systemName: !mac.accepted || mac.status.online ? (mac.running > 0 ? "chevron.left.forwardslash.chevron.right" : "laptopcomputer")
                                                             : "laptopcomputer.trianglebadge.exclamationmark")
    }
}
#endif
