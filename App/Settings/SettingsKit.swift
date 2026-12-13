// SPDX-License-Identifier: GPL-3.0-only
import SwiftUI
import AdastrionClient
#if os(iOS)
import UIKit
#else
import AppKit
#endif

/// One screen's requests: busy while one runs, then its problem or its confirmation in plain words.
@MainActor @Observable
final class Activity {
    var busy = false
    var problem: String?
    var done: String?

    /// `keeping`: a reload after a write. It never hides what the write said; its own failure shows only when the write had none.
    func run(_ message: String? = nil, keeping: Bool = false, _ work: () async throws -> Void) async {
        busy = true
        if !keeping { problem = nil; done = nil }
        defer { busy = false }
        do {
            try await work()
            if let message { done = message }
        } catch {
            if !keeping || problem == nil { problem = error.localizedDescription }
        }
    }
}

struct ActivityRows: View {
    let activity: Activity
    var body: some View {
        if activity.busy { ProgressView() }
        if let problem = activity.problem { Text(problem).foregroundStyle(.red) }
        if let done = activity.done { Label(done, systemImage: "checkmark.circle").foregroundStyle(.green) }
    }
}

/// Every native screen keeps the server's own page one tap away.
struct WebFallback: ViewModifier {
    let workspace: Workspace
    let page: ServerPage
    @State private var open = false
    func body(content: Content) -> some View {
        content
            .toolbar {
                ToolbarItem {
                    Button("Open on web", systemImage: "globe") { open = true }.accessibilityIdentifier("open-on-web")
                }
            }
            .sheet(isPresented: $open) { WebPanel(workspace: workspace, page: page) }
    }
}

extension View {
    func webFallback(_ workspace: Workspace, _ page: ServerPage) -> some View {
        modifier(WebFallback(workspace: workspace, page: page))
    }
}

extension Workspace {
    /// Saves account fields and keeps the answer only when it is this account.
    func saveAccount(_ change: Change) async throws {
        let user = try await change.send(using: api).object("user")
        guard user.id == account.id else { throw CoreError("Account update could not be verified.") }
        account = user
    }
}

enum Clipboard {
    static func copy(_ text: String) {
        #if os(iOS)
        UIPasteboard.general.string = text
        #else
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
        #endif
    }
}

enum Words {
    static func tokens(_ n: Int?) -> String { (n ?? 0).formatted() }
    static func date(_ iso: String) -> String {
        let parsed = (try? Date.ISO8601FormatStyle(includingFractionalSeconds: true).parse(iso)) ?? (try? Date.ISO8601FormatStyle().parse(iso))
        guard let parsed else { return iso.isEmpty ? "—" : iso }
        return parsed.formatted(date: .abbreviated, time: .shortened)
    }
    static func dollars(micros: Int) -> String { (Double(micros) / 1_000_000).formatted(.currency(code: "USD")) }
    static func dollars(cents: Int) -> String { (Double(cents) / 100).formatted(.currency(code: "USD")) }
}

/// Settings → one section, native, with the web page as a fallback.
struct SettingsScreen: View {
    let workspace: Workspace
    let tab: ServerPage.Preference
    var body: some View {
        content
            .navigationTitle(tab.title)
            .webFallback(workspace, .settings(tab))
    }

    @ViewBuilder private var content: some View {
        switch tab {
        case .profile: ProfileSettings(workspace: workspace)
        case .appearance: AppearanceSettings()
        case .notifications: NotificationSettings(workspace: workspace)
        case .email: EmailSettings(workspace: workspace)
        case .defaults: ChatDefaultsSettings(workspace: workspace)
        case .browsers: BrowserSettings(workspace: workspace)
        case .memories: MemoriesView(workspace: workspace, project: nil)
        case .access: AccessSettings(workspace: workspace)
        case .mcps: McpSettings(workspace: workspace)
        case .git: GitKeySettings(workspace: workspace)
        case .apiKeys: ApiKeySettings(workspace: workspace)
        case .research: ResearchConnectionSettings(workspace: workspace)
        }
    }
}
