// SPDX-License-Identifier: GPL-3.0-only
import SwiftUI
import AdastrionClient

struct BootAccessView: View {
    let workspace: Workspace
    @State private var list: Record?
    @State private var problem: String?
    @State private var revoking: Change?
    @State private var busy = false
    var body: some View {
        List {
            Problem(text:problem)
            if let list {
                if !list.flag("enabled") { Text("Portable computers are disabled on this server.") }
                if list.records("media").isEmpty { Text("No portable USB computers.") }
                ForEach(list.records("boots")) { boot in
                    let media = list.records("media").first { $0.id == boot.text("mediaId") }
                    Section(boot.text("mediaName","USB computer")) {
                        LabeledContent(boot.text("hostname"),value:boot.text("state").capitalized)
                        Text(boot.text("os") + " · " + boot.text("arch")).font(.caption)
                        if let date = ISOTime.date(boot.text("expiresAt")) { LabeledContent("Expires",value:date.formatted()) }
                        DisclosureGroup("Computer details") {
                            Text(boot.text("hardwareFingerprint","No hardware fingerprint")).textSelection(.enabled)
                            ForEach(boot.records("disks")) { d in
                                LabeledContent(d.text("model","Disk"),value:ByteCountFormatter.string(fromByteCount:Int64(d.number("sizeBytes") ?? 0),countStyle:.file))
                            }
                            Text(boot.text("templateSha256")).font(.caption.monospaced()).textSelection(.enabled)
                        }
                        if list.flag("enabled"), let media, media.text("revokedAt").isEmpty, boot.text("state") == "pending" {
                            BootApproval(boot:boot,media:media,send:send)
                                .id([boot.id,String(boot.number("revision") ?? -1),media.text("currentBootId")])
                        } else if boot.text("state") == "approved" {
                            Button("Revoke this boot",role:.destructive) { confirm(boot,false) }
                        }
                    }
                }
                Section("USB devices") {
                    ForEach(list.records("media")) { media in
                        VStack(alignment:.leading) {
                            Text(media.text("name","USB"))
                            Text(media.text("publicKeyFingerprint")).font(.caption.monospaced()).textSelection(.enabled)
                            if media.text("revokedAt").isEmpty {
                                Button("Revoke USB access",role:.destructive) { confirm(media,true) }
                            } else { Text("Access revoked") }
                        }
                    }
                }
            } else if problem == nil { ProgressView() }
        }
        .navigationTitle("Portable USB")
        .task { await load() }.refreshable { await load() }
        .disabled(busy)
        .confirmationDialog("Revoke remote access?",isPresented:Binding(get:{revoking != nil},set:{ if !$0 { revoking = nil } }),
                            titleVisibility:.visible,presenting:revoking) { change in
            Button("Revoke",role:.destructive) { send(change) }
        } message: { _ in Text("Programs that have started may continue running. Files on the computer and USB remain in place.") }
    }
    private func confirm(_ item:Record,_ media:Bool) {
        do { revoking = try BootAccess.revoke(item,media:media) } catch { problem = error.localizedDescription }
    }
    private func load() async {
        do { list = try await workspace.api.call("/api/code/live-boot"); problem = nil }
        catch { problem = error.localizedDescription }
    }
    private func send(_ change:Change) {
        guard !busy else { return }
        busy = true
        Task {
            defer { busy = false }
            do { _ = try await change.send(using:workspace.api); await load() }
            catch { let msg = error.localizedDescription; await load(); problem = msg }
        }
    }
}

private struct BootApproval: View {
    let boot: Record
    let media: Record
    let send: (Change) -> Void
    @State private var password = ""
    @State private var accepted = false
    @State private var replace = false
    @State private var errorText: String?
    var body: some View {
        let other = media.text("currentBootId")
        let replacing = !other.isEmpty && other != boot.id
        Text("Remote Code and Atlas can run as administrator, install programs, change files, erase disks and shut down the computer. Only approve a computer you may administer.").foregroundStyle(.orange)
        if replacing {
            Toggle("Replace and revoke the earlier connection. Running programs may continue.",isOn:$replace)
        }
        Toggle("I authorize administrator access on this computer",isOn:$accepted)
        SecureField("USB password",text:$password)
        Problem(text:errorText)
        Button(boot.text("recoveryOf").isEmpty ? "Approve boot" : "Approve reconnection") {
            do {
                send(try BootAccess.approve(boot,media:media,enabled:true,password:password,accepted:accepted,replace:replace))
                password = ""; accepted = false; replace = false
            } catch { errorText = error.localizedDescription }
        }.disabled(password.isEmpty || !accepted || (replacing && !replace))
    }
}
