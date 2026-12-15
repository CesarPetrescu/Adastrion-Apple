// SPDX-License-Identifier: GPL-3.0-only
import SwiftUI
import WebKit
import AdastrionClient

/// Each presentation receives one ephemeral cookie store bound to the signed-in origin.
/// There is no JavaScript bridge, no credential in the URL and no shared browser history.
@MainActor
private final class PageSession: NSObject, ObservableObject, WKNavigationDelegate {
    @Published var problem: String?
    @Published var loading = true
    @Published var back = false
    private var origin: Origin?
    private var tool: WorkspaceTool?
    let web: WKWebView

    override init() {
        let config = WKWebViewConfiguration()
        config.websiteDataStore = .nonPersistent()
        config.preferences.javaScriptCanOpenWindowsAutomatically = false
        web = WKWebView(frame:.zero,configuration:config)
        super.init()
        web.navigationDelegate = self
        web.allowsBackForwardNavigationGestures = true
    }

    func open(_ page: ServerPage, in workspace: Workspace, tool:WorkspaceTool? = nil) async {
        self.tool = tool
        problem = nil
        loading = true
        do {
            let server = workspace.api.origin
            let url = try tool?.entry ?? page.url(on:server,admin:workspace.account.flag("isAdmin"))
            let cookie = try workspace.api.webSession()
            origin = server
            await web.configuration.websiteDataStore.httpCookieStore.setCookie(cookie)
            guard !Task.isCancelled, origin == server else { return }
            web.load(URLRequest(url:url))
        } catch { problem = error.localizedDescription; loading = false }
    }

    func end() {
        origin = nil
        web.stopLoading()
        web.navigationDelegate = nil
        web.configuration.websiteDataStore.removeData(ofTypes:WKWebsiteDataStore.allWebsiteDataTypes(),modifiedSince:.distantPast) {}
    }

    func webView(_ webView: WKWebView, decidePolicyFor action: WKNavigationAction,
                 decisionHandler: @escaping (WKNavigationActionPolicy) -> Void) {
        guard let address = action.request.url, let origin else { decisionHandler(.cancel); return }
        if action.targetFrame?.isMainFrame == false {
            // The server's browser/editor previews are sandboxed HTTPS subframes.
            decisionHandler(["https","about","blob"].contains(address.scheme ?? "") ? .allow : .cancel)
        } else if tool?.permits(address) ?? origin.contains(address) {
            if action.targetFrame == nil {
                decisionHandler(.cancel)
                webView.load(action.request)
            } else { decisionHandler(.allow) }
        } else {
            decisionHandler(.cancel)
            loading = false
            problem = "External sign-in and links must be opened separately in your browser."
        }
    }

    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        loading = false
        back = webView.canGoBack
    }
    func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) { fail(error) }
    func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) { fail(error) }
    private func fail(_ error: Error) {
        if (error as? URLError)?.code == .cancelled { return }
        problem = error.localizedDescription
        loading = false
    }
}

#if os(iOS)
private struct PageContent: UIViewRepresentable {
    let web: WKWebView
    func makeUIView(context: Context) -> WKWebView { web }
    func updateUIView(_ uiView: WKWebView, context: Context) {}
}
#else
private struct PageContent: NSViewRepresentable {
    let web: WKWebView
    func makeNSView(context: Context) -> WKWebView { web }
    func updateNSView(_ nsView: WKWebView, context: Context) {}
}
#endif

struct WebPanel: View {
    let workspace: Workspace
    let page: ServerPage
    var tool: WorkspaceTool? = nil
    @Environment(\.dismiss) private var dismiss
    @StateObject private var session = PageSession()

    var body: some View {
        VStack(spacing:0) {
            HStack(spacing:16) {
                Button("Back",systemImage:"chevron.left") { session.web.goBack() }
                    .labelStyle(.iconOnly).disabled(!session.back)
                Spacer()
                Label(tool?.destination.url.host ?? workspace.api.origin.url.host ?? "Adastrion",systemImage:"lock")
                    .font(.caption).lineLimit(1)
                Spacer()
                Button("Reload",systemImage:"arrow.clockwise") {
                    Task { await session.open(page,in:workspace,tool:tool) }
                }.labelStyle(.iconOnly)
                Button("Done") { dismiss() }
            }.padding()
            Divider()
            if session.loading { ProgressView().padding(8) }
            if let problem = session.problem { Text(problem).font(.callout).foregroundStyle(.red).padding() }
            PageContent(web:session.web)
        }
        #if os(macOS)
        .frame(minWidth:760,minHeight:550)
        #endif
        .task { await session.open(page,in:workspace,tool:tool) }
        .onDisappear {
            session.end()
            Task { await workspace.refresh() }
        }
    }
}

struct ToolsView: View {
    let workspace: Workspace
    @Environment(\.dismiss) private var dismiss
    @State private var page: ServerPage?
    var body: some View {
        List {
            Section("Work") {
                native("Research","magnifyingglass") { ResearchView(workspace:workspace) { dismiss() } }.accessibilityIdentifier("tools-research")
                link("Schedules and automations","calendar",.schedules)
                NavigationLink { ProjectsView(workspace:workspace) } label: { Label("Projects and group chats",systemImage:"person.3") }
                NavigationLink { LibraryView(workspace:workspace,place:LibraryLocation(),title:"My files") } label: {
                    Label("File history and sharing",systemImage:"folder")
                }
                if workspace.codeEnabled {
                    link("Computer settings","desktopcomputer",.code)
                    link("Code permissions","hand.raised",.permissions)
                }
            }
            Section("Settings and connections") {
                NavigationLink { WatchSettings(workspace:workspace) } label: { Label("Smartwatch",systemImage:"applewatch") }.accessibilityIdentifier("tools-watch")
                ForEach(ServerPage.Preference.allCases,id:\.self) { option in
                    native(option.title,"gearshape") { SettingsScreen(workspace:workspace,tab:option) }.accessibilityIdentifier("settings-"+option.rawValue)
                }
            }
            if workspace.account.flag("isAdmin") {
                Section("Server") { native("Administration","server.rack") { AdminView(workspace:workspace) } }
            }
        }
        .navigationTitle("Tools")
        .refreshesAccount(workspace)
        .toolbar { Button("Done") { dismiss() } }
        .sheet(item:$page) { PageSheet(workspace:workspace,page:$0) }
    }
    private func native<Screen: View>(_ title: String, _ symbol: String, @ViewBuilder _ screen: @escaping () -> Screen) -> some View {
        NavigationLink(destination:screen) { Label(title,systemImage:symbol) }
    }
    private func link(_ title: String, _ symbol: String, _ destination: ServerPage) -> some View {
        Button { page = destination } label: {
            HStack {
                Label(title,systemImage:symbol)
                Spacer()
                if !TeamPage.native(destination) { Image(systemName:"globe").font(.caption).foregroundStyle(.secondary) }
            }
        }
    }
}
