// SPDX-License-Identifier: GPL-3.0-only
import SwiftUI
import UserNotifications
import AdastrionClient

@main
struct AdastrionCodeApp: App {
    @AppStorage("appearance") private var appearance = "system"
    private var scheme: ColorScheme? { appearance == "light" ? .light : appearance == "dark" ? .dark : nil }
    #if os(macOS)
    @NSApplicationDelegateAdaptor(ThisMacAppDelegate.self) private var thisMac
    #else
    @UIApplicationDelegateAdaptor(PushDelegate.self) private var pushDelegate
    #endif
    init() { UNUserNotificationCenter.current().delegate = Handoff.shared }
    var body: some Scene {
        #if os(macOS)
        Window("Adastrion Code", id: "main") {
            AccountView().tint(.indigo).preferredColorScheme(scheme).frame(minWidth: 720, minHeight: 520)
        }
        .defaultSize(width: 1040, height: 730)
        .commands {
            SidebarCommands()
        }
        Window("This Mac", id: "this-mac") { ThisMacView().tint(.indigo).frame(minWidth: 520, minHeight: 480) }
            .defaultSize(width: 620, height: 640)
        MenuBarExtra { ThisMacMenu() } label: { ThisMacMenuIcon() }
        #else
        WindowGroup { AccountView().tint(.indigo).preferredColorScheme(scheme) }
            .backgroundTask(.appRefresh(BackgroundAlerts.task)) { await BackgroundAlerts.refresh() }
        #endif
    }
}

struct WorkspaceView: View {
    @State private var workspace = DemoWorkspace()
    @State private var selection: UUID?
    @State private var compactColumn = NavigationSplitViewColumn.sidebar

    private var selectedSession: Session? {
        workspace.sessions.first { $0.id == selection }
    }

    var body: some View {
        NavigationSplitView(preferredCompactColumn: $compactColumn) {
            List(selection: $selection) {
                Section {
                    Label(workspace.name, systemImage: "folder.fill")
                        .font(.headline)
                        .foregroundStyle(.primary)
                    #if os(iOS)
                    Label("Offline demo", systemImage: "network.slash")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                    #endif
                } header: {
                    Text("Workspace")
                }

                Section("Sessions") {
                    ForEach(workspace.sessions) { session in
                        NavigationLink(value: session.id) {
                            VStack(alignment: .leading, spacing: 5) {
                                Text(session.title).font(.body.weight(.medium)).lineLimit(2)
                                Label(session.branch, systemImage: "arrow.triangle.branch")
                                    .font(.system(.caption, design: .monospaced))
                                    .foregroundStyle(.secondary)
                            }
                            .padding(.vertical, 6)
                        }
                        .accessibilityLabel(session.title)
                    }
                }
            }
            .navigationTitle("Adastrion Code")
            .toolbar {
                Button {
                    selection = workspace.startSession()
                    compactColumn = .detail
                } label: {
                    Label("New session", systemImage: "square.and.pencil")
                }
                .keyboardShortcut("n", modifiers: [.command, .shift])
                .accessibilityIdentifier("new-session")
            }
            .navigationSplitViewColumnWidth(min: 235, ideal: 265, max: 360)
        } detail: {
            if let session = selectedSession {
                SessionView(session: session, draft: draft(for: session.id)) {
                    workspace.send(in: session.id)
                }
                .id(session.id)
            } else {
                ContentUnavailableView("Choose a session", systemImage: "chevron.left.forwardslash.chevron.right",
                                       description: Text("Open a sample change or start a local session."))
            }
        }
        #if os(macOS)
        .onAppear {
            if selection == nil { selection = workspace.sessions.first?.id }
        }
        #endif
    }

    // New sessions are inserted at the top. Resolve edits by ID even during navigation.
    private func draft(for id: UUID) -> Binding<String> {
        Binding {
            workspace.sessions.first { $0.id == id }?.draft ?? ""
        } set: { value in
            guard let index = workspace.sessions.firstIndex(where: { $0.id == id }) else { return }
            workspace.sessions[index].draft = value
        }
    }
}
