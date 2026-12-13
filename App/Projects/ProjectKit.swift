// SPDX-License-Identifier: GPL-3.0-only
import SwiftUI
import Observation
import AdastrionClient
#if os(iOS)
import UIKit
#else
import AppKit
#endif

/// Closes the sheet a screen lives in, so it can open a chat in the main window (ClientView provides it).
struct CloseSheet: EnvironmentKey { static let defaultValue: () -> Void = {} }
extension EnvironmentValues {
    var closeSheet: () -> Void {
        get { self[CloseSheet.self] }
        set { self[CloseSheet.self] = newValue }
    }
}

func copyText(_ text: String) {
    #if os(iOS)
    UIPasteboard.general.string = text
    #else
    NSPasteboard.general.clearContents()
    NSPasteboard.general.setString(text,forType:.string)
    #endif
}

/// The server's page for what a native screen does not show yet.
struct WebFallbackButton: View {
    let workspace: Workspace
    let page: ServerPage
    @State private var shown: ServerPage?
    var body: some View {
        Button("Open on web",systemImage:"globe") { shown = page }
            .sheet(item:$shown) { WebPanel(workspace:workspace,page:$0) }
    }
}

/// One busy flag and one error line per screen.
@MainActor @Observable final class ScreenActivity {
    var busy = false
    var problem: String?
    func run(_ work: @escaping @MainActor () async throws -> Void) {
        guard !busy else { return }
        busy = true
        problem = nil
        Task { @MainActor in
            defer { busy = false }
            do { try await work() } catch { problem = error.localizedDescription }
        }
    }
}
