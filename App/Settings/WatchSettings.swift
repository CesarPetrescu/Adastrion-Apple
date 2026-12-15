// SPDX-License-Identifier: GPL-3.0-only
import SwiftUI
import AdastrionClient

struct WatchSettings: View {
    let workspace: Workspace
    @State private var input = ""
    @State private var request: Record?
    @State private var pairing: WatchPairing?
    @State private var matches = false
    @State private var watches: [Record] = []
    @State private var removing: Record?
    @State private var message: String?
    @State private var problem: String?
    @State private var busy = false
    var body: some View {
        Form {
            Problem(text:problem)
            if let message { Text(message).foregroundStyle(.secondary) }
            if let request, let pairing {
                Section("Check your watch") {
                    Text(pairing.code).font(.title2.monospaced().bold())
                    Text(request.text("name","Watch")).font(.headline)
                    if let date = ISOTime.date(request.text("requestedAt")) { Text(date.formatted()) }
                    Text("Account " + workspace.account.text("email"))
                    Text("Only approve your own sign-in. This watch can read chats and Atlas updates, answer questions, approve requests, send messages and stop jobs on computers. It cannot change settings or browse files, API keys or administration.")
                    Toggle("This code is on my watch",isOn:$matches)
                    Button("Approve watch") { decide(pairing,true) }.disabled(!matches)
                    Button("Deny",role:.destructive) { decide(pairing,false) }
                    Button("Cancel") { reset() }
                }
            } else {
                Section("Add a watch") {
                    TextField("Eight-letter watch code",text:$input).autocorrectionDisabled().textFieldStyle(.roundedBorder)
                    Button("Check code") { lookup() }.disabled(input.isEmpty).accessibilityIdentifier("watch-check-code")
                }
            }
            Section("Signed-in watches") {
                if watches.isEmpty { Text("No watches connected").foregroundStyle(.secondary) }
                ForEach(watches) { w in
                    VStack(alignment:.leading) {
                        Text(w.text("name","Watch")).font(.headline)
                        if let d = ISOTime.date(w.text("lastSeenAt")) { Text("Last seen " + d.formatted()).font(.caption) }
                        Button("Remove",role:.destructive) { removing = w }
                    }
                }
                Button("Refresh watches") { Task { await load() } }
            }
        }
        .formStyle(.grouped).navigationTitle("Smartwatch")
        .disabled(busy).task { await load() }
        .confirmationDialog("Sign out \(removing?.text("name") ?? "watch")?",isPresented:Binding(get:{removing != nil},set:{ if !$0 { removing = nil } }),
                            titleVisibility:.visible,presenting:removing) { w in
            Button("Sign out",role:.destructive) { perform { _ = try await WatchPairing.remove(w.id).send(using:workspace.api); await load() } }
        }
    }
    private func reset() { matches = false; input = ""; pairing = nil; request = nil }
    private func perform(_ job:@escaping @MainActor () async throws -> Void) {
        guard !busy else { return }
        busy = true; problem = nil; message = nil
        Task { defer { busy = false }; do { try await job() } catch { problem = error.localizedDescription } }
    }
    private func load() async {
        do { watches = try await workspace.api.call("/api/watch/sessions").records("watches"); problem = nil }
        catch { problem = error.localizedDescription }
    }
    private func lookup() {
        perform {
            let item = try WatchPairing(input)
            request = try await item.lookup.send(using:workspace.api)
            pairing = item; matches = false
        }
    }
    private func decide(_ pair:WatchPairing,_ allow:Bool) {
        perform {
            let action = try pair.decide(approve:allow,confirmed:matches)
            reset()
            _ = try await action.send(using:workspace.api)
            message = allow ? "Approved. The watch will finish signing in." : "Request denied."
            await load()
        }
    }
}
