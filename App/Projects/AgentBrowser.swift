// SPDX-License-Identifier: GPL-3.0-only
import SwiftUI
import AdastrionClient

/// The lease and all input share this view's socket. Never replay a tap or typed text on reconnect.
@MainActor @Observable private final class AgentBrowserSession {
    let chat: String
    let api: CoreAPI
    var access: BrowserControl
    var status = Record()
    var width = 0.0
    var height = 0.0
    var image: Data?
    var problem: String?
    var live = false
    @ObservationIgnored var socket: URLSessionWebSocketTask?
    init(chat:String,api:CoreAPI,browser:String) {
        self.chat = chat; self.api = api
        access = BrowserControl(chat:chat,browser:browser)
    }

    func close() {
        socket?.cancel(with:.goingAway,reason:nil)
        socket = nil
        live = false; image = nil
        access = BrowserControl(chat:chat,browser:access.browser)
    }
    func open() async {
        close()
        problem = nil
        status = Record()
        do {
            let channel = try api.socket()
            socket = channel
            channel.resume()
            defer { if socket === channel { close() } }
            try await send(access.message("watch"),channel)
            let heart = Task {
                while !Task.isCancelled {
                    try await Task.sleep(for:.seconds(20))
                    do { try await self.send(["type":"ping"],channel) }
                    catch { channel.cancel(with:.goingAway,reason:nil); return }
                }
            }
            defer { heart.cancel() }
            try await withTaskCancellationHandler {
                while !Task.isCancelled {
                    let bytes: Data
                    switch try await channel.receive() {
                    case .string(let s): bytes = Data(s.utf8)
                    case .data(let data): bytes = data
                    @unknown default: continue
                    }
                    guard socket === channel, let f = try? Record(data:bytes), f.text("chatId") == chat else { continue }
                    access.receive(f)
                    if f.text("type") == "error" { problem = f.text("message","Browser unavailable.") }
                    guard f.text("browserId","chrome") == access.browser else { continue }
                    switch f.text("type") {
                    case "browser.frame":
                        let m = f.object("metadata")
                        guard let w = m.fields["deviceWidth"] as? Double, let h = m.fields["deviceHeight"] as? Double,
                              w > 0, h > 0, let data = Data(base64Encoded:f.text("data")) else { continue }
                        width = w; height = h; image = data; live = true
                    case "browser.status": status = f
                    case "browser.control": live = true
                    default: break
                    }
                }
            } onCancel: { channel.cancel(with:.goingAway,reason:nil) }
        } catch { if !Task.isCancelled { problem = error.localizedDescription } }
    }
    private func send(_ frame:[String:Any],_ channel:URLSessionWebSocketTask) async throws {
        let data = try JSONSerialization.data(withJSONObject:frame)
        try await channel.send(.string(String(decoding:data,as:UTF8.self)))
    }
    func control() {
        guard let socket, let packet = access.request() else { return }
        transmit([packet],socket)
    }
    func input(_ commands:[[String:Any]]) {
        guard let socket, access.acceptsInput else { return }
        transmit(commands.compactMap { access.input($0) },socket)
    }
    private func transmit(_ packets:[[String:Any]],_ channel:URLSessionWebSocketTask) {
        let lease = access.lease
        problem = nil
        Task {
            do {
                for packet in packets {
                    guard socket === channel, lease == access.lease else { return }
                    try await send(packet,channel)
                }
            } catch { if socket === channel { close(); problem = error.localizedDescription } }
        }
    }
}

struct AgentBrowser: View {
    let workspace: Workspace
    let chat: Record
    @State private var browser = "chrome"
    @State private var generation = 0
    @State private var session: AgentBrowserSession?
    @State private var url = ""
    @State private var typed = ""
    @Environment(\.scenePhase) private var phase

    var body: some View {
        ScrollView {
            VStack(alignment:.leading,spacing:12) {
                Picker("Browser",selection:$browser) {
                    Text("Chrome").tag("chrome")
                    Text("Camoufox").tag("camoufox")
                }.pickerStyle(.segmented).disabled(session?.access.mine == true || session?.access.pending == true)
                if let session {
                    controls(session)
                    if let image = session.image {
                        ImagePreview(data:image).overlay {
                            GeometryReader { bounds in
                                Color.clear.contentShape(Rectangle()).gesture(DragGesture(minimumDistance:0).onEnded { v in
                                    let dy = v.translation.height
                                    session.input(BrowserControl.pointer(x:v.startLocation.x / max(1,bounds.size.width),
                                        y:v.startLocation.y / max(1,bounds.size.height),width:session.width,height:session.height,
                                        scroll:abs(dy) > 6 ? -dy * 3 : 0))
                                })
                            }
                        }.accessibilityLabel("Agent browser screen")
                    } else { Text("Waiting for a frame. Check that the sandbox is running.").foregroundStyle(.secondary) }
                    if session.access.acceptsInput { keyboard(session) }
                    if let problem = session.problem { Text(problem).foregroundStyle(.red) }
                    Button("Reconnect") { generation += 1 }.disabled(session.access.mine)
                    Text("Return control before leaving so the agent can continue. Other programs in this sandbox can still read the page. Keep sensitive data out.").font(.footnote).foregroundStyle(.secondary)
                }
            }.padding()
        }.navigationTitle("Agent browser")
        .task(id:[browser,String(generation),phase == .background ? "off":"on"]) {
            session?.close()
            typed = ""; url = ""
            guard phase != .background else { return }
            let next = AgentBrowserSession(chat:chat.id,api:workspace.api,browser:browser)
            session = next
            await next.open()
        }
        .onDisappear { session?.close() }
    }

    @ViewBuilder private func controls(_ s:AgentBrowserSession) -> some View {
        let passive = !chat.text("continuousRunId").isEmpty ||
            (!chat.text("agentTaskId").isEmpty && !chat.text("creatorId").isEmpty && chat.text("creatorId") != workspace.account.id)
        HStack {
            Text(passive ? "View only" : s.access.status).font(.subheadline)
            Spacer()
            if !passive { Button(s.access.button) { s.control() }.buttonStyle(.borderedProminent).disabled(!s.live || !s.access.available) }
        }
        HStack {
            Button("Back",systemImage:"chevron.left") { s.input([["kind":"back"]]) }.disabled(!s.status.flag("canGoBack"))
            Button("Forward",systemImage:"chevron.right") { s.input([["kind":"forward"]]) }.disabled(!s.status.flag("canGoForward"))
            Button("Reload",systemImage:"arrow.clockwise") { s.input([["kind":"reload"]]) }
            Spacer()
            Menu("Tabs",systemImage:"square.on.square") {
                ForEach(s.status.records("targets"),id:\.targetKey) { t in
                    Button(t.text("title",t.text("url"))) { s.input([["kind":"selectTarget","targetId":t.targetKey]]) }
                }
            }
        }.labelStyle(.iconOnly).disabled(!s.access.acceptsInput)
        Text(s.status.text("url","Waiting for page")).font(.caption).lineLimit(2).textSelection(.enabled)
        if s.access.acceptsInput {
            HStack {
                TextField("Website address",text:$url).autocorrectionDisabled().textFieldStyle(.roundedBorder)
                Button("Go") {
                    s.input([["kind":"navigate","url":url.contains("://") ? url : "https://" + url]])
                    url = ""
                }.disabled(url.isEmpty)
            }
        }
    }
    @ViewBuilder private func keyboard(_ s:AgentBrowserSession) -> some View {
        HStack {
            TextField("Text for the selected field",text:$typed).textFieldStyle(.roundedBorder)
            Button("Type") { s.input([["kind":"text","text":typed]]); typed = "" }.disabled(typed.isEmpty)
        }
        HStack {
            ForEach(["Enter","Tab","Backspace","Escape"],id:\.self) { key in
                Button(key) {
                    s.input([["kind":"key","type":"keyDown","code":key,"key":key,"text":key == "Enter" ? "\r" : ""],
                             ["kind":"key","type":"keyUp","code":key,"key":key]])
                }
            }
        }.buttonStyle(.bordered)
    }
}
private extension Record { var targetKey: String { text("targetId") } }
