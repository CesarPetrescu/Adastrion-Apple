// SPDX-License-Identifier: GPL-3.0-only
import SwiftUI
import UserNotifications
import UniformTypeIdentifiers
import AdastrionClient
#if os(macOS)
import AppKit
#endif

/// What reaches the app from outside: share-sheet drops, files opened in the app and alert taps.
/// All of it belongs to one sign-in (`owner`); signing out or a session that expired clears it.
@MainActor @Observable
final class Handoff: NSObject, UNUserNotificationCenterDelegate {
    static let shared = Handoff()
    struct Route: Equatable {
        /// A chat ID, or "inbox".
        let target: String
        /// The sign-in that posted the alert (`SignIn.key`).
        let owner: String
    }
    /// A tapped alert.
    var route: Route?
    /// Counts files opened in the app, so an open workspace imports them at once.
    var arrivals = 0
    /// A file that could not be opened in the app, shown once a workspace is open.
    var problem: String?
    /// The import running now; the next one waits for it.
    var imports: Task<Void,Never>?

    /// The sign-in that shares, the share sheet's list, alerts and alert taps belong to. Nil while signed out.
    private(set) static var owner: SignIn?
    private static let ownerKey = "handoff-owner"
    private static let importedKey = "handoff-imported"

    /// The App Group the share extension writes to on iPhone. Without one (a signer that gave no
    /// group, or the Mac), a folder of this app's own still takes files opened in Adastrion Code.
    nonisolated static let box: ShareBox = {
        #if os(iOS)
        let ids = ShareBox.groups(bundleID:Bundle.main.bundleIdentifier ?? "",info:Bundle.main.infoDictionary ?? [:])
        if let group = ids.lazy.compactMap({ FileManager.default.containerURL(forSecurityApplicationGroupIdentifier:$0) }).first {
            return ShareBox(root:group.appendingPathComponent("Shared",isDirectory:true))
        }
        #endif
        let support = (try? FileManager.default.url(for:.applicationSupportDirectory,in:.userDomainMask,appropriateFor:nil,create:true))
            ?? FileManager.default.temporaryDirectory
        return ShareBox.local(support:support,bundleID:Bundle.main.bundleIdentifier ?? "")
    }()

    static func signIn(of workspace: Workspace) -> SignIn {
        SignIn(origin:workspace.api.origin.url.absoluteString,account:workspace.account.id,client:workspace.controller.id)
    }

    /// Before a workspace shows. A different sign-in than the last one first clears what that one left.
    static func attach(_ workspace: Workspace) {
        let next = signIn(of:workspace)
        if owner != next {
            if let saved = UserDefaults.standard.string(forKey:ownerKey), saved != next.key { signOut() }
            UserDefaults.standard.set(next.key,forKey:ownerKey)
            owner = next
            // The share sheet takes shares only for the account it can name.
            if box.targets?.owner != next { try? box.save(targets:[],owner:next) }
        }
        BackgroundAlerts.workspace = workspace
    }

    /// Sign-out or an expired session: alerts, taps, pending shares and the share sheet's list go.
    static func signOut() {
        owner = nil
        shared.route = nil
        UserDefaults.standard.removeObject(forKey:ownerKey)
        UserDefaults.standard.removeObject(forKey:importedKey)
        BackgroundAlerts.workspace = nil
        BackgroundAlerts.reset()
        box.removeAll()
    }

    /// A drop already placed in full, whose folder could not be removed: never placed twice.
    static func imported(_ drop: SharedDrop) -> Bool {
        UserDefaults.standard.stringArray(forKey:importedKey)?.contains(drop.id.uuidString) == true
    }

    static func finished(_ drop: SharedDrop) {
        let ids = (UserDefaults.standard.stringArray(forKey:importedKey) ?? []) + [drop.id.uuidString]
        UserDefaults.standard.set(Array(ids.suffix(50)),forKey:importedKey)
        box.remove(drop)
    }

    /// "Open in Adastrion Code": the file becomes a draft in a new chat. Checked, then copied off the main thread.
    func open(file url: URL) {
        let owner = Self.owner
        Task {
            do {
                try await Task.detached { try Handoff.stage(url,owner:owner) }.value
                arrivals += 1
            } catch { problem = error.localizedDescription }
        }
    }

    nonisolated private static func stage(_ url: URL, owner: SignIn?) throws {
        let access = url.startAccessingSecurityScopedResource()
        defer { if access { url.stopAccessingSecurityScopedResource() } }
        let values = try url.resourceValues(forKeys:[.isRegularFileKey,.fileSizeKey])
        guard values.isRegularFile == true, let size = values.fileSize, size <= 20 * 1024 * 1024 else {
            throw CoreError("Adastrion Code opens files up to 20 MB.")
        }
        var drop = SharedDrop(owner:owner)
        do {
            try box.add(url,named:url.lastPathComponent,to:&drop)
            try box.finish(drop)
        } catch { box.remove(drop); throw error }
        #if os(iOS)
        // iOS hands over a copy in this app's Documents/Inbox; once the drop holds it, that copy goes.
        if let documents = FileManager.default.urls(for:.documentDirectory,in:.userDomainMask).first,
           ShareBox.inboxCopy(url,documents:documents) { try? FileManager.default.removeItem(at:url) }
        #endif
    }

    nonisolated func userNotificationCenter(_ center: UNUserNotificationCenter, didReceive response: UNNotificationResponse) async {
        let info = response.notification.request.content.userInfo
        let route = Route(target:info["chat"] as? String ?? "inbox",owner:info["owner"] as? String ?? "")
        await MainActor.run { self.route = route }
    }

    nonisolated func userNotificationCenter(_ center: UNUserNotificationCenter, willPresent notification: UNNotification) async -> UNNotificationPresentationOptions {
        [.banner,.list]
    }
}

/// Imports shared items into composer drafts (never sending), follows alert taps and keeps
/// background alerts in step with the open workspace. While a sheet is open, where to go waits
/// for it to close, so nothing unsaved in it is dismissed.
struct HandoffRoutes: ViewModifier {
    let workspace: Workspace
    let modal: Bool
    let open: (Record?) -> Void
    let inbox: () -> Void
    @Environment(\.scenePhase) private var phase
    /// `modal` as tasks see it after an await (they hold an older copy of this view).
    @State private var covered = false
    @State private var queued: Destination?
    @State private var stuck: Stuck?

    private enum Destination { case chat(Record), inbox }
    private struct Stuck { let drop: SharedDrop; let message: String }
    /// A drop kept on disk: `message` asks the owner what to do, nil waits silently.
    private struct Kept: Error { let message: String? }

    /// A prompt is on its way in this chat: a share into it waits, so the draft never mixes with the prompt in flight.
    // ponytail: keeps the drop until delivery settles; swap for Workspace's share queue once it has one.
    private func delivering(_ id: String) -> Bool {
        workspace.sending.contains(id) || workspace.outbox.pending[id].map { $0 == workspace.drafts[id]?.key } == true
    }

    func body(content: Content) -> some View {
        content
            // A settled delivery retries what waited for it.
            .task(id:[phase == .active ? "on" : "off",String(Handoff.shared.arrivals),"\(workspace.sending.count)/\(workspace.outbox.pending.count)"]) {
                Handoff.attach(workspace)
                guard phase == .active else { return }
                let previous = Handoff.shared.imports
                let run = Task { await previous?.value; await importShares() }
                Handoff.shared.imports = run
                await run.value
            }
            .onChange(of:phase) {
                guard phase != .active else { return }
                offerTargets()
                #if os(iOS)
                if phase == .background {
                    #if DEBUG
                    Self.backgrounded = true
                    #endif
                    BackgroundAlerts.schedule()
                    let seen = workspace.chats
                    Task { await BackgroundAlerts.baseline(seen) }
                }
                #endif
            }
            .onChange(of:Handoff.shared.route,initial:true) { follow() }
            .onChange(of:modal,initial:true) {
                covered = modal
                if !modal, let next = queued { queued = nil; go(next) }
            }
            .onChange(of:Handoff.shared.problem,initial:true) {
                guard let problem = Handoff.shared.problem else { return }
                Handoff.shared.problem = nil
                workspace.error = problem
            }
            .alert("Shared item not added",isPresented:Binding(get:{ stuck != nil && !modal },set:{ if !$0 { stuck = nil } }),presenting:stuck) { item in
                Button("Add to a new chat") { retarget(item.drop) }
                Button("Discard",role:.destructive) { stuck = nil; Handoff.box.remove(item.drop) }
                Button("Later",role:.cancel) {}
            } message: { Text($0.message) }
            .task {
                #if os(macOS)
                while !Task.isCancelled {
                    if BackgroundAlerts.enabled { await BackgroundAlerts.check(post:!NSApplication.shared.isActive) }
                    try? await Task.sleep(for:.seconds(60))
                }
                #endif
            }
    }

    private static func safe(_ id: String) -> Bool {
        !id.isEmpty && id.count <= 80 && id.allSatisfy { $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "-") }
    }

    private func go(_ destination: Destination) {
        guard !covered else { queued = destination; return }
        switch destination {
        case .chat(let chat): open(chat)
        case .inbox: inbox()
        }
    }

    /// The share sheet can't ask the server, so it offers the chats and projects saved here, for this sign-in only.
    private func offerTargets() {
        guard let owner = Handoff.owner, owner == Handoff.signIn(of:workspace) else { return }
        let chats = workspace.chats.filter { !$0.isCode && !$0.managed && !$0.archived && $0.text("parentChatId").isEmpty }
            .sorted { $0.text("lastMessageAt",$0.text("updatedAt")) > $1.text("lastMessageAt",$1.text("updatedAt")) }
            .prefix(12).map { ShareTarget(id:$0.id,title:$0.title,project:false) }
        let projects = workspace.projects.prefix(12).map { ShareTarget(id:$0.id,title:$0.text("name"),project:true) }
        try? Handoff.box.save(targets:chats + projects,owner:owner)
    }

    private func importShares() async {
        guard let owner = Handoff.owner, owner == Handoff.signIn(of:workspace) else { return }
        #if DEBUG
        Self.seedFixture(owner)
        #endif
        for drop in Handoff.box.pending() {
            guard Handoff.owner == owner, stuck == nil else { return }
            // Placed already, or left by another sign-in: it went with that sign-in.
            if Handoff.imported(drop) || drop.owner.map({ $0 != owner }) == true { Handoff.box.remove(drop); continue }
            do { try await place(drop,owner:owner) }
            catch {
                guard Handoff.owner == owner else { return }
                let status = (error as? CoreError)?.status ?? 0
                if let kept = error as? Kept, kept.message == nil { continue }
                // A refused destination or file asks; a lost connection, a busy server or an expired session
                // (which signs out) leaves the drop for the next try.
                if error is Kept || (400..<500).contains(status) && ![401,408,429].contains(status) {
                    let latest = Handoff.box.pending().first { $0.id == drop.id } ?? drop
                    stuck = Stuck(drop:latest,message:(error as? Kept)?.message ?? error.localizedDescription)
                } else { workspace.report(error) }
                return
            }
        }
    }

    /// Puts the drop into a composer draft, recording on disk what it placed, so a retry adds only the rest.
    private func place(_ original: SharedDrop, owner: SignIn) async throws {
        var drop = original
        // Opened before anyone signed in: it only ever becomes a new chat.
        if drop.owner == nil { drop.chat = nil; drop.project = nil; drop.owner = owner }
        let urls = drop.files.compactMap { path in Handoff.box.url(path,in:drop).map { (path,$0) } }
        let chat: Record
        if let id = drop.chat {
            guard Self.safe(id) else { throw CoreError("The shared item’s conversation is unavailable.",status:404) }
            chat = try await workspace.api.call("/api/chats/\(id)",query:["limit":"1"]).object("chat")
            guard chat.id == id else { throw CoreError("The shared item’s conversation is unavailable.",status:404) }
        } else {
            let documents = urls.contains { UTType(filenameExtension:$0.1.pathExtension)?.conforms(to:.image) != true }
            var fields: [String:Any] = ["mode":documents ? "agent" : workspace.account.text("defaultMode","chat"),
                                        "harness":workspace.account.text("defaultHarness","pi")]
            if let project = drop.project { fields["projectId"] = project }
            chat = try await workspace.api.call("/api/chats","POST",fields).object("chat")
            guard !chat.id.isEmpty else { throw CoreError("Could not start a chat for the shared item.") }
            // A retry adds to this chat rather than starting another.
            drop.chat = chat.id
            drop.project = nil
            try? Handoff.box.finish(drop)
        }
        let textOnly = chat.text("mode") != "agent"
        var files: [DraftFile] = []
        var left: [String] = []
        var problem: String?
        for (path,url) in urls {
            do { files.append(try await Task.detached { try Importer.document(url,textOnly:textOnly) }.value) }
            catch { left.append(path); problem = error.localizedDescription }
        }
        guard Handoff.owner == owner else { throw CancellationError() }
        if delivering(chat.id) { throw Kept(message:nil) }
        workspace.edit(chat) { draft in
            if !drop.text.isEmpty { draft.text += (draft.text.isEmpty ? "" : "\n\n") + drop.text }
            draft.files += files
        }
        go(.chat(chat))
        guard let problem else { Handoff.finished(drop); return }
        drop.text = ""
        drop.files = left
        try? Handoff.box.finish(drop)
        throw Kept(message:problem)
    }

    private func retarget(_ drop: SharedDrop) {
        stuck = nil
        var drop = drop
        drop.chat = nil
        drop.project = nil
        try? Handoff.box.finish(drop)
        Handoff.shared.arrivals += 1
    }

    private func follow() {
        guard let route = Handoff.shared.route, let owner = Handoff.owner else { return }
        Handoff.shared.route = nil
        // An alert another sign-in posted opens nothing here.
        guard route.owner == owner.key else { return }
        guard route.target != "inbox", Self.safe(route.target) else { go(.inbox); return }
        Task {
            do {
                let chat = try await workspace.api.call("/api/chats/\(route.target)",query:["limit":"1"]).object("chat")
                guard chat.id == route.target else { throw CoreError("Conversation unavailable.") }
                if Handoff.owner == owner { go(.chat(chat)) }
            } catch { workspace.report(error) }
        }
    }

    #if DEBUG
    private static var seeded = false
    private static var backgrounded = false
    /// UI tests: a link and a text file for the sample chat, as the share extension writes them.
    /// `--test-share-later` waits until the app has been in the background once.
    private static func seedFixture(_ owner: SignIn) {
        let arguments = ProcessInfo.processInfo.arguments
        guard !seeded, arguments.contains("--test-share") || arguments.contains("--test-share-later") && backgrounded else { return }
        seeded = true
        var drop = SharedDrop(text:"Trail map https://example.com/trail",chat:"personal",owner:owner)
        try? Handoff.box.add(Data("Trailhead to ridge: 1.5 km".utf8),named:"Route.txt",to:&drop)
        try? Handoff.box.finish(drop)
    }
    #endif
}
