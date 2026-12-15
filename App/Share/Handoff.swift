// SPDX-License-Identifier: GPL-3.0-only
import SwiftUI
import UserNotifications
import UniformTypeIdentifiers
import AdastrionClient
#if os(macOS)
import AppKit
#endif

/// What reaches the app from outside: share-sheet drops, files opened in the app and alert taps.
/// All of it belongs to one account. Signing out clears it; a session that expired keeps pending shares
/// for that account's next sign-in.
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
    /// A file that could not be opened in the app, shown once a workspace of its account is open.
    var problem: Problem?
    struct Problem: Equatable { let owner: SignIn?; let message: String }
    /// The import running now; the next one waits for it.
    var imports: Task<Void,Never>?

    /// The sign-in that shares, the share sheet's list, alerts and alert taps belong to. Nil while signed out.
    private(set) static var owner: SignIn?
    /// Rises at each sign-out, so a file still being copied for the session before lands nowhere.
    private(set) static var generation = 0
    /// A saved sign-in is still being opened (launch, or Retry after it stalled): a file opened meanwhile is its.
    /// Off once that ends, and when the person picks "Sign in again"; then a file opened signed out is unowned and asks.
    static var restoring = true
    /// Files being copied with no owner: a sign-out meanwhile keeps them, as it keeps finished ones.
    private static var copying: Set<UUID> = []
    /// A new chat made for a drop whose manifest could not record it: the drop waits until it can, rather than make another.
    static var unsaved: [UUID: SharedDrop] = [:]
    private static let ownerKey = "handoff-owner"
    private static let importedKey = "handoff-imported"

    /// The App Group the share extension writes to on iPhone. Without one (a signer that gave no
    /// group, or the Mac), a folder of this app's own still takes files opened in Adastrion Code.
    nonisolated static let box: ShareBox = {
        #if os(iOS)
        if let group = ShareBox.group(bundleID:Bundle.main.bundleIdentifier ?? "",info:Bundle.main.infoDictionary ?? [:],
                                      container:{ FileManager.default.containerURL(forSecurityApplicationGroupIdentifier:$0) }) { return group }
        #endif
        let support = (try? FileManager.default.url(for:.applicationSupportDirectory,in:.userDomainMask,appropriateFor:nil,create:true))
            ?? FileManager.default.temporaryDirectory
        return ShareBox.local(support:support,bundleID:Bundle.main.bundleIdentifier ?? "")
    }()

    static func signIn(of workspace: Workspace) -> SignIn {
        SignIn(origin:workspace.api.origin.url.absoluteString,account:workspace.account.id,client:workspace.controller.id)
    }

    /// Before a workspace shows. Another account first clears what the last one left; the same account signing
    /// in again, after its session expired or from build 7, keeps its pending shares.
    static func attach(_ workspace: Workspace) {
        let next = signIn(of:workspace)
        if owner != next {
            let saved = UserDefaults.standard.string(forKey:ownerKey)
            let upgraded = BackgroundAlerts.build7(for:next,saved:saved)
            if let saved, saved != next.key { signOut(expired:next.sameAccount(saved)) }
            UserDefaults.standard.set(next.key,forKey:ownerKey)
            owner = next
            if let upgraded { BackgroundAlerts.resume(upgraded) }
            // The share sheet takes shares only for the account it can name.
            if box.targets?.owner != next { try? box.save(targets:[],owner:next) }
        }
        BackgroundAlerts.workspace = workspace
        #if os(iOS)
        ApplePush.shared.bind(workspace,next)
        #endif
    }

    /// Sign-out: alerts, taps, the share sheet's list and the account's pending shares and file copies go. Files
    /// opened with no owner stay for the next one to assign. An expired session (`expired`) keeps pending shares on
    /// disk, for this account only: another account's sign-in clears them.
    static func signOut(expired: Bool = false) {
        #if os(iOS)
        ApplePush.shared.clear()
        #endif
        owner = nil
        shared.route = nil
        BackgroundAlerts.workspace = nil
        BackgroundAlerts.reset()
        box.removeTargets()
        guard !expired else { return }
        generation += 1
        unsaved = [:]
        UserDefaults.standard.removeObject(forKey:ownerKey)
        UserDefaults.standard.removeObject(forKey:importedKey)
        box.removeAll(copying:copying)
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

    /// "Open in Adastrion Code": the file becomes a draft in a new chat. It belongs to the account signed in, or
    /// being restored, as it opened (`SignIn.opener`); with none, the next sign-in is asked. Checked and copied off
    /// the main thread; a sign-out meanwhile drops it.
    func open(file url: URL) {
        let signedIn = Self.owner, saved = UserDefaults.standard.string(forKey:Self.ownerKey), generation = Self.generation,
            restoring = Self.restoring
        Task {
            // The Keychain blocks its thread. Its credentials stay only while a sign-in is saved or being restored.
            let owner: SignIn?
            if let signedIn { owner = signedIn }
            else if restoring { owner = await Task.detached { SignIn.opener(signedIn:nil,saved:saved,keptClient:(try? Vault.read())?.client) }.value }
            else { owner = nil }
            var blank = SharedDrop(owner:owner)
            if owner == nil { blank.unowned = true; Self.copying.insert(blank.id) }
            defer { Self.copying.remove(blank.id) }
            do {
                let drop = try await Task.detached { try Handoff.copy(url,into:blank) }.value
                // Signed out meanwhile: a file of that sign-in goes; one with no owner waits for the next.
                guard owner == nil || Self.generation == generation else { Self.box.remove(drop); return }
                do { try Self.box.finish(drop) } catch { Self.box.remove(drop); throw error }
                #if os(iOS)
                // iOS hands over a copy in this app's Documents/Inbox; once the drop holds it, that copy goes.
                if let documents = FileManager.default.urls(for:.documentDirectory,in:.userDomainMask).first,
                   ShareBox.inboxCopy(url,documents:documents) { try? FileManager.default.removeItem(at:url) }
                #endif
                arrivals += 1
            } catch { if owner == nil || Self.generation == generation { problem = Problem(owner:owner,message:error.localizedDescription) } }
        }
    }

    /// The file in a drop that is not complete yet: nothing imports it until `finish`.
    nonisolated private static func copy(_ url: URL, into blank: SharedDrop) throws -> SharedDrop {
        let access = url.startAccessingSecurityScopedResource()
        defer { if access { url.stopAccessingSecurityScopedResource() } }
        let values = try url.resourceValues(forKeys:[.isRegularFileKey,.fileSizeKey])
        guard values.isRegularFile == true, let size = values.fileSize, size <= 20 * 1024 * 1024 else {
            throw CoreError("Adastrion Code opens files up to 20 MB.")
        }
        var drop = blank
        do { try box.add(url,named:url.lastPathComponent,to:&drop) } catch { box.remove(drop); throw error }
        return drop
    }

    nonisolated func userNotificationCenter(_ center: UNUserNotificationCenter, didReceive response: UNNotificationResponse) async {
        let info = response.notification.request.content.userInfo
        #if os(iOS)
        if let install = info["installation"] as? String {
            let data = ["installation":install,"chat":info["chat"] as? String ?? ""]
            await MainActor.run { self.route = ApplePush.shared.route(data) }
            return
        }
        #endif
        let route = Route(target:info["chat"] as? String ?? "inbox",owner:info["owner"] as? String ?? "")
        await MainActor.run { self.route = route }
    }

    nonisolated func userNotificationCenter(_ center: UNUserNotificationCenter, willPresent notification: UNNotification) async -> UNNotificationPresentationOptions {
        #if os(iOS)
        let info = notification.request.content.userInfo
        if let install = info["installation"] as? String {
            let chat = info["chat"] as? String ?? ""
            let valid = await MainActor.run { ApplePush.shared.route(["installation":install,"chat":chat]) != nil }
            if !valid { return [] }
        }
        #endif
        return [.banner,.list]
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
    /// A drop that asks the owner what to do. The others go on importing meanwhile.
    @State private var stuck: Stuck?
    /// Drops the owner put off, asked about again when the app next comes back.
    @State private var later: Set<UUID> = []

    /// A chat by ID, looked up when it opens, or the Inbox (nil).
    private struct Destination { let owner: SignIn; let chat: String? }
    private struct Stuck { let drop: SharedDrop; let title: String; let message: String }
    /// A drop kept on disk: `message` asks the owner what to do.
    private struct Kept: Error { let message: String }

    func body(content: Content) -> some View {
        content
            .task(id:[phase == .active ? "on" : "off",String(Handoff.shared.arrivals)]) {
                Handoff.attach(workspace)
                guard phase == .active else { return }
                let previous = Handoff.shared.imports
                let run = Task { await previous?.value; await importShares() }
                Handoff.shared.imports = run
                await run.value
            }
            .onChange(of:phase) {
                guard phase != .active else { return }
                later = []
                offerTargets()
                #if os(iOS)
                if phase == .background {
                    #if DEBUG
                    Self.backgrounded = true
                    #endif
                    BackgroundAlerts.schedule()
                    let seen = workspace.chats, owner = Handoff.signIn(of:workspace)
                    Task { await BackgroundAlerts.baseline(seen,from:owner) }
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
                // The message can name the file: only its own account sees it.
                if let from = problem.owner {
                    if Handoff.signIn(of:workspace).sameAccount(from.key) { workspace.error = problem.message }
                } else { workspace.error = "A file opened before you signed in couldn’t be added." }
            }
            .alert(stuck?.title ?? "",isPresented:Binding(get:{ stuck != nil && !modal },set:{ if !$0 { stuck = nil } }),presenting:stuck) { item in
                Button("Add to a new chat") { assign(item.drop) }
                Button("Discard",role:.destructive) { decide { Handoff.box.remove(item.drop) } }
                Button("Later",role:.cancel) { decide { _ = later.insert(item.drop.id) } }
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
        guard destination.owner == Handoff.owner else { return }
        guard let id = destination.chat else { inbox(); return }
        // The chat as it is now: one deleted meanwhile opens nothing.
        if let chat = workspace.chats.first(where:{ $0.id == id }) { open(chat) }
    }

    /// A chat the list doesn't have yet, made or fetched for a share or an alert.
    private func register(_ chat: Record) {
        if !workspace.chats.contains(where:{ $0.id == chat.id }) { workspace.update(chat) }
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
        for drop in Handoff.box.pending() where !later.contains(drop.id) && stuck?.drop.id != drop.id {
            guard Handoff.owner == owner else { return }
            // Placed already, or another account's: it went with that sign-in.
            if Handoff.imported(drop) { Handoff.box.remove(drop); continue }
            switch drop.claim(by:owner) {
            case .gone: Handoff.box.remove(drop); continue
            case .ask:
                // Opened while no one was signed in, or shared under build 7: added only when the owner says so.
                ask(Stuck(drop:drop,title:"Shared item waiting",message:"\(Self.contents(drop)) arrived before this sign-in. Add it to a new chat for \(workspace.account.text("email",workspace.account.text("name")))?"))
                continue
            case .mine: break
            }
            do { try await place(drop,owner:owner) }
            catch {
                guard Handoff.owner == owner else { return }
                let status = (error as? CoreError)?.status ?? 0
                // A refused destination or file asks and the rest go on. A lost connection, a busy server, full
                // storage or an expired session (which signs out) stops here and leaves the drops for the next try.
                guard error is Kept || (400..<500).contains(status) && ![401,408,429].contains(status) else { workspace.report(error); return }
                let latest = Handoff.box.pending().first { $0.id == drop.id } ?? drop
                ask(Stuck(drop:latest,title:"Shared item not added",message:(error as? Kept)?.message ?? error.localizedDescription))
            }
        }
    }

    private func ask(_ item: Stuck) { if stuck == nil { stuck = item } }

    /// The owner answered: the pass goes on with what is left.
    private func decide(_ answer: () -> Void) {
        stuck = nil
        answer()
        Handoff.shared.arrivals += 1
    }

    private static func contents(_ drop: SharedDrop) -> String {
        drop.files.isEmpty ? "“\(drop.text.prefix(60))”" : drop.files.map { String($0.split(separator:"/").last ?? "") }.joined(separator:", ")
    }

    private func checkpoint(_ drop: SharedDrop) throws {
        do { try Handoff.box.finish(drop) }
        catch { throw CoreError("Adastrion Code couldn’t save its progress with a shared item. Free up some storage, then try again.") }
    }

    /// Puts the drop into a composer draft. Each step is on disk before it shows, so a retry adds only the rest;
    /// a step that can't be saved holds the drop until it can.
    private func place(_ original: SharedDrop, owner: SignIn) async throws {
        var drop = original
        if let made = Handoff.unsaved[drop.id] {
            try checkpoint(made)
            Handoff.unsaved[drop.id] = nil
            drop = made
        }
        let urls = drop.files.compactMap { path in Handoff.box.url(path,in:drop).map { (path,$0) } }
        var chat: Record
        if let id = drop.chat {
            chat = try await fetch(id)
        } else {
            let documents = urls.contains { UTType(filenameExtension:$0.1.pathExtension)?.conforms(to:.image) != true }
            var fields: [String:Any] = ["mode":documents ? "agent" : workspace.account.text("defaultMode","chat"),
                                        "harness":workspace.account.text("defaultHarness","pi")]
            if let project = drop.project { fields["projectId"] = project }
            chat = try await workspace.api.call("/api/chats","POST",fields).object("chat")
            guard !chat.id.isEmpty else { throw CoreError("Could not start a chat for the shared item.") }
            // Signed out meanwhile: the manifest went with that sign-in, and nothing writes it again.
            guard Handoff.owner == owner else { throw CancellationError() }
            // A retry adds to this chat rather than starting another.
            drop.chat = chat.id
            drop.project = nil
            do { try checkpoint(drop) } catch { Handoff.unsaved[drop.id] = drop; throw error }
        }
        let textOnly = chat.text("mode") != "agent"
        var files: [DraftFile] = []
        var left: [String] = []
        var problem: String?
        for (path,url) in urls {
            do { files.append(try await Task.detached { try Importer.document(url,textOnly:textOnly) }.value) }
            catch { left.append(path); problem = error.localizedDescription }
        }
        // Deleted while the files were read: nothing is used up, and the owner is asked.
        if !urls.isEmpty { chat = try await fetch(chat.id) }
        guard Handoff.owner == owner else { throw CancellationError() }
        if problem == nil { Handoff.finished(drop) } else {
            var rest = drop
            rest.text = ""
            rest.files = left
            try checkpoint(rest)
        }
        register(chat)
        if !files.isEmpty || !drop.text.isEmpty {
            // While a prompt is on its way in this chat, this waits beside its draft and becomes the next draft,
            // so the posted body and its client id never change.
            workspace.queueDraft(chat,text:drop.text,files:files)
            go(Destination(owner:owner,chat:chat.id))
        }
        if let problem { throw Kept(message:problem) }
    }

    private func fetch(_ id: String) async throws -> Record {
        guard Self.safe(id) else { throw CoreError("The shared item’s conversation is unavailable.",status:404) }
        let chat = try await workspace.api.call("/api/chats/\(id)",query:["limit":"1"]).object("chat")
        guard chat.id == id else { throw CoreError("The shared item’s conversation is unavailable.",status:404) }
        return chat
    }

    /// "Add to a new chat": the drop becomes this account's, for a chat of its own.
    private func assign(_ drop: SharedDrop) {
        guard let owner = Handoff.owner else { stuck = nil; return }
        var drop = drop
        drop.owner = owner
        drop.unowned = nil
        drop.chat = nil
        drop.project = nil
        do { try checkpoint(drop) } catch { workspace.error = error.localizedDescription }
        decide {}
    }

    private func follow() {
        guard let route = Handoff.shared.route, let owner = Handoff.owner else { return }
        Handoff.shared.route = nil
        // An alert another sign-in posted opens nothing here.
        guard route.owner == owner.key else { return }
        guard route.target != "inbox", Self.safe(route.target) else { go(Destination(owner:owner,chat:nil)); return }
        Task {
            do {
                let chat = try await workspace.api.call("/api/chats/\(route.target)",query:["limit":"1"]).object("chat")
                guard chat.id == route.target else { throw CoreError("Conversation unavailable.") }
                guard Handoff.owner == owner else { return }
                register(chat)
                go(Destination(owner:owner,chat:chat.id))
            } catch { if Handoff.owner == owner { workspace.report(error) } }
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
