// SPDX-License-Identifier: GPL-3.0-only
import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

/// The authenticated device WebSocket (GET /api/code/connect): hello and its ack, the in-band token renewal, Core's
/// flow window and reconnects with backoff. Every callback runs on `queue`, the host's one serial queue.
final class Channel {
    enum State: Equatable { case connecting, online, offline(String), stopped(String) }

    let queue: DispatchQueue
    let link: CoreLink
    let version: String
    let capabilities: [String]
    var onFrame: (Frame) -> Void = { _ in }
    var onState: (State) -> Void = { _ in }
    /// The sessions the hello lists (SessionHello objects).
    var sessions: () -> [Frame] = { [] }

    private(set) var state = State.offline("Not connected")
    private(set) var agreed: Set<String> = []
    private var task: URLSessionWebSocketTask?
    private var epoch = 0
    private var attempt = 0
    private var onlineSince: Date?
    private var renewTimer: DispatchSourceTimer?
    private var pingTimer: DispatchSourceTimer?
    /// Frames sent on this connection and handled by Core (its flow frames); windowed frames wait while 48 are in flight.
    private var sent = 0, handled = 0
    private var held: [Frame] = []
    static let window = 48

    init(queue: DispatchQueue, link: CoreLink, version: String, capabilities: [String]) {
        self.queue = queue; self.link = link; self.version = version; self.capabilities = capabilities
    }

    func start() {
        guard task == nil else { return }
        if case .stopped = state { state = .offline("Not connected") }
        connect()
    }

    func stop(_ reason: String = "Stopped") {
        epoch += 1
        task?.cancel(with: .normalClosure, reason: nil)
        task = nil
        timers(off: true)
        set(.stopped(reason))
    }

    private func set(_ s: State) { state = s; onState(s) }

    private func timers(off: Bool) {
        renewTimer?.cancel(); renewTimer = nil
        pingTimer?.cancel(); pingTimer = nil
    }

    private func connect() {
        epoch += 1
        let mine = epoch
        set(.connecting)
        Task {
            do {
                let request = try await link.channelRequest()
                queue.async { self.open(request, mine) }
            } catch {
                queue.async { self.lost(mine, code: nil, error: error) }
            }
        }
    }

    private func open(_ request: URLRequest, _ mine: Int) {
        guard mine == epoch else { return }
        let task = URLSession.shared.webSocketTask(with: request)
        task.maximumMessageSize = 2 * 1024 * 1024
        self.task = task
        sent = 0; handled = 0; held = []; agreed = []
        task.resume()
        let env: Frame = ["os": CoreLink.environmentKind, "kind": CoreLink.environmentKind,
                          "hostLabel": String(ProcessInfo.processInfo.hostName.prefix(256))]
        write(["type": "hello", "protocol": Wire.protocolVersion, "minProtocol": Wire.protocolVersion, "capabilities": capabilities,
               "version": version, "environment": env, "background": [String: Any](), "update": [String: Any](),
               "sessions": sessions(), "moreSessions": false], negotiated: Wire.protocolVersion)
        receive(task, mine)
    }

    private func receive(_ task: URLSessionWebSocketTask, _ mine: Int) {
        task.receive { result in
            self.queue.async {
                guard mine == self.epoch else { return }
                switch result {
                case .failure(let error): self.lost(mine, code: task.closeCode.rawValue, error: error)
                case .success(let message):
                    var text = ""
                    if case .string(let s) = message { text = s } else if case .data(let d) = message { text = String(decoding: d, as: UTF8.self) }
                    self.take(text, mine)
                    if mine == self.epoch { self.receive(task, mine) }
                }
            }
        }
    }

    private func take(_ text: String, _ mine: Int) {
        let frame: Frame
        do { frame = try Wire.decode(text, negotiated: state == .online ? Wire.protocolVersion : nil) }
        catch { return close(1008, "protocol error") }
        switch frame["type"] as? String {
        case "hello.ack":
            agreed = Set(frame["capabilities"] as? [String] ?? [])
            onlineSince = Date()
            set(.online)
            scheduleRenew()
            schedulePing(mine)
            flush()
        case "update_required":
            stop("Core needs a newer Adastrion host: \(frame["message"] as? String ?? "update required")")
        case "flow":
            handled = max(handled, frame["handled"] as? Int ?? 0)
            flush()
        case "auth.ack":
            break
        case "core_restarting":
            break // the close (1012) follows; reconnect then
        default:
            onFrame(frame)
        }
    }

    /// Sends a frame. Session traffic (`windowed`) waits for Core's flow window; answers to Core's calls never do.
    func send(_ frame: Frame, windowed: Bool = true) {
        guard state == .online else { return }
        if windowed && agreed.contains("replication") && (!held.isEmpty || sent - handled >= Self.window) { held.append(frame); return }
        write(frame)
    }

    private func flush() {
        while !held.isEmpty, sent - handled < Self.window { write(held.removeFirst()) }
    }

    private func write(_ frame: Frame, negotiated: Int = Wire.protocolVersion) {
        guard let task, let text = try? Wire.encode(frame, negotiated: negotiated) else { return }
        sent += 1
        task.send(.string(text)) { _ in }
    }

    private func close(_ code: Int, _ reason: String) {
        task?.cancel(with: URLSessionWebSocketTask.CloseCode(rawValue: code) ?? .policyViolation, reason: Data(reason.utf8))
        lost(epoch, code: code, error: nil)
    }

    /// The connection ended: decide from the close code (or the sign-in error) whether to stop, refresh or back off.
    private func lost(_ mine: Int, code: Int?, error: Error?) {
        guard mine == epoch else { return }
        epoch += 1
        task?.cancel(with: .goingAway, reason: nil)
        task = nil
        timers(off: true)
        if let since = onlineSince, Date().timeIntervalSince(since) > 30 { attempt = 0 }
        onlineSince = nil
        let hostError = error as? HostError
        if code == Wire.Close.revoked || hostError?.code == "device_revoked" { return stop("This Mac was signed out of Adastrion.") }
        if code == Wire.Close.updateRequired { return stop("Core needs a newer Adastrion host.") }
        if hostError?.code == "sign_in_expired" || hostError?.code == "invalid_device_token" && hostError?.status == 401 && code == nil {
            return stop("The sign-in expired. Sign in again.")
        }
        attempt += 1
        let cap = min(60.0, pow(2.0, Double(attempt)))
        var delay = Double.random(in: cap / 2...cap)
        if code == Wire.Close.featureDisabled || code == Wire.Close.replaced || hostError?.code == "feature_disabled" { delay = 60 }
        set(.offline(hostError?.message ?? (code.map { "Disconnected (\($0))." } ?? "Disconnected.")))
        let again = epoch
        queue.asyncAfter(deadline: .now() + delay) { if again == self.epoch, self.task == nil, !self.stopped { self.connect() } }
    }

    private var stopped: Bool { if case .stopped = state { return true } else { return false } }

    /// auth.renew two minutes before the access token expires.
    private func scheduleRenew() {
        renewTimer?.cancel()
        Task {
            let expires = await link.state.accessExpiresAt
            queue.async {
                let t = DispatchSource.makeTimerSource(queue: self.queue)
                t.schedule(deadline: .now() + max(5, expires.timeIntervalSinceNow - 120))
                let mine = self.epoch
                t.setEventHandler {
                    Task {
                        let stale = await self.link.state.accessToken
                        let fresh = try? await self.link.refresh(stale: stale)
                        self.queue.async {
                            guard mine == self.epoch else { return }
                            if let fresh { self.write(["type": "auth.renew", "accessToken": fresh]); self.scheduleRenew() }
                            else { self.renewTimer?.schedule(deadline: .now() + 15) }
                        }
                    }
                }
                self.renewTimer = t
                t.resume()
            }
        }
    }

    /// Core pings every 30 s and URLSession answers; this ping finds a dead link from our side.
    private func schedulePing(_ mine: Int) {
        let t = DispatchSource.makeTimerSource(queue: queue)
        t.schedule(deadline: .now() + 30, repeating: 30)
        t.setEventHandler { [weak self] in
            guard let self, mine == self.epoch, let task = self.task else { return }
            task.sendPing { error in if error != nil { self.queue.async { self.lost(mine, code: nil, error: nil) } } }
        }
        pingTimer = t
        t.resume()
    }
}
