// SPDX-License-Identifier: GPL-3.0-only
import SwiftUI
import UserNotifications
import UniformTypeIdentifiers
import AdastrionClient
#if os(macOS)
import AppKit
#endif

/// What reaches the app from outside: share-sheet drops, files opened in the app and alert taps.
@MainActor @Observable
final class Handoff: NSObject, UNUserNotificationCenterDelegate {
    static let shared = Handoff()
    /// A tapped alert's chat ID, or "inbox".
    var route: String?
    /// Counts files opened in the app, so an open workspace imports them at once.
    var arrivals = 0

    /// The App Group the share extension writes to on iPhone. Without one (a signer that gave no
    /// group, or the Mac), the app's own folder still takes files opened in Adastrion Code.
    static let box: ShareBox = {
        #if os(iOS)
        let ids = ShareBox.groups(bundleID:Bundle.main.bundleIdentifier ?? "",info:Bundle.main.infoDictionary ?? [:])
        if let group = ids.lazy.compactMap({ FileManager.default.containerURL(forSecurityApplicationGroupIdentifier:$0) }).first {
            return ShareBox(root:group.appendingPathComponent("Shared",isDirectory:true))
        }
        #endif
        let support = (try? FileManager.default.url(for:.applicationSupportDirectory,in:.userDomainMask,appropriateFor:nil,create:true))
            ?? FileManager.default.temporaryDirectory
        return ShareBox(root:support.appendingPathComponent("Shared",isDirectory:true))
    }()

    /// "Open in Adastrion Code": the file becomes a draft in a new chat.
    func open(file url: URL) {
        let access = url.startAccessingSecurityScopedResource()
        defer { if access { url.stopAccessingSecurityScopedResource() } }
        var drop = SharedDrop()
        do {
            try Self.box.add(url,named:url.lastPathComponent,to:&drop)
            try Self.box.finish(drop)
            arrivals += 1
            #if os(iOS)
            // iOS hands over a copy in Documents/Inbox.
            if url.deletingLastPathComponent().lastPathComponent == "Inbox" { try? FileManager.default.removeItem(at:url) }
            #endif
        } catch { Self.box.remove(drop) }
    }

    /// Another account, or none: alerts, pending shares and the recent chat list go.
    static func attach(_ workspace: Workspace) {
        let owner = workspace.api.origin.url.absoluteString + " " + workspace.account.id
        let saved = UserDefaults.standard.string(forKey:"handoff-owner")
        if saved != nil && saved != owner { signOut() }
        UserDefaults.standard.set(owner,forKey:"handoff-owner")
        BackgroundAlerts.session = workspace.api
    }

    static func signOut() {
        BackgroundAlerts.session = nil
        BackgroundAlerts.reset()
        box.removeAll()
    }

    nonisolated func userNotificationCenter(_ center: UNUserNotificationCenter, didReceive response: UNNotificationResponse) async {
        let target = response.notification.request.content.userInfo["chat"] as? String ?? "inbox"
        await MainActor.run { self.route = target }
    }

    nonisolated func userNotificationCenter(_ center: UNUserNotificationCenter, willPresent notification: UNNotification) async -> UNNotificationPresentationOptions {
        [.banner,.list]
    }
}

/// Imports shared items into composer drafts (never sending), follows alert taps and keeps
/// background alerts in step with the open workspace.
struct HandoffRoutes: ViewModifier {
    let workspace: Workspace
    let open: (Record?) -> Void
    let inbox: () -> Void
    @Environment(\.scenePhase) private var phase
    @State private var importing = false

    func body(content: Content) -> some View {
        content
            .task(id:[phase == .active ? "on" : "off",String(Handoff.shared.arrivals)]) {
                if phase == .active { await importShares() }
            }
            .onChange(of:phase) {
                guard phase != .active else { return }
                offerTargets()
                #if os(iOS)
                if phase == .background {
                    BackgroundAlerts.schedule()
                    Task { await BackgroundAlerts.check(post:false) }
                }
                #endif
            }
            .onChange(of:Handoff.shared.route,initial:true) { follow() }
            .task {
                Handoff.attach(workspace)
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

    /// The share sheet can't ask the server, so it offers the chats and projects saved here.
    private func offerTargets() {
        let chats = workspace.chats.filter { !$0.isCode && !$0.managed && !$0.archived && $0.text("parentChatId").isEmpty }
            .sorted { $0.text("lastMessageAt",$0.text("updatedAt")) > $1.text("lastMessageAt",$1.text("updatedAt")) }
            .prefix(12).map { ShareTarget(id:$0.id,title:$0.title,project:false) }
        let projects = workspace.projects.prefix(12).map { ShareTarget(id:$0.id,title:$0.text("name"),project:true) }
        try? Handoff.box.save(targets:chats + projects)
    }

    private func importShares() async {
        guard !importing else { return }
        importing = true
        defer { importing = false }
        #if DEBUG
        Self.seedFixture()
        #endif
        for drop in Handoff.box.pending() {
            do {
                try await place(drop)
                Handoff.box.remove(drop)
            } catch {
                // A refused destination stays refused; after a network failure the drop waits for the next try.
                if let status = (error as? CoreError)?.status, (400..<500).contains(status) { Handoff.box.remove(drop) }
                workspace.report(error)
            }
        }
    }

    private func place(_ drop: SharedDrop) async throws {
        let urls = drop.files.compactMap { Handoff.box.url($0,in:drop) }
        let chat: Record
        if let id = drop.chat {
            guard Self.safe(id) else { throw CoreError("The shared item’s conversation is unavailable.",status:404) }
            chat = try await workspace.api.call("/api/chats/\(id)",query:["limit":"1"]).object("chat")
            guard chat.id == id else { throw CoreError("The shared item’s conversation is unavailable.",status:404) }
        } else {
            let documents = urls.contains { UTType(filenameExtension:$0.pathExtension)?.conforms(to:.image) != true }
            var fields: [String:Any] = ["mode":documents ? "agent" : workspace.account.text("defaultMode","chat"),
                                        "harness":workspace.account.text("defaultHarness","pi")]
            if let project = drop.project { fields["projectId"] = project }
            chat = try await workspace.api.call("/api/chats","POST",fields).object("chat")
            guard !chat.id.isEmpty else { throw CoreError("Could not start a chat for the shared item.") }
        }
        let textOnly = chat.text("mode") != "agent"
        var files: [DraftFile] = []
        var problem: String?
        for url in urls {
            do { files.append(try await Task.detached { try Importer.document(url,textOnly:textOnly) }.value) }
            catch { problem = error.localizedDescription }
        }
        workspace.edit(chat) { draft in
            if !drop.text.isEmpty { draft.text += (draft.text.isEmpty ? "" : "\n\n") + drop.text }
            draft.files += files
        }
        open(chat)
        if let problem { workspace.error = problem }
    }

    private func follow() {
        guard let target = Handoff.shared.route else { return }
        Handoff.shared.route = nil
        guard target != "inbox", Self.safe(target) else { inbox(); return }
        Task {
            do {
                let chat = try await workspace.api.call("/api/chats/\(target)",query:["limit":"1"]).object("chat")
                guard chat.id == target else { throw CoreError("Conversation unavailable.") }
                open(chat)
            } catch { workspace.report(error) }
        }
    }

    #if DEBUG
    private static var seeded = false
    /// UI tests: a link and a text file for the sample chat, as the share extension writes them.
    private static func seedFixture() {
        guard !seeded, ProcessInfo.processInfo.arguments.contains("--test-share") else { return }
        seeded = true
        var drop = SharedDrop(text:"Trail map https://example.com/trail",chat:"personal")
        try? Handoff.box.add(Data("Trailhead to ridge: 1.5 km".utf8),named:"Route.txt",to:&drop)
        try? Handoff.box.finish(drop)
    }
    #endif
}
