// SPDX-License-Identifier: GPL-3.0-only
#if os(iOS)
import SwiftUI
import AVFAudio
import AdastrionClient
import WebRTC

@MainActor
private final class VoiceCall: ObservableObject {
    @Published private(set) var state = LiveVoice()
    @Published private(set) var status = "Connecting…"
    @Published private(set) var ended = false
    private var socket: URLSessionWebSocketTask?
    private var peer: RTCPeerConnection?
    private var channel: RTCDataChannel?
    private var mic: RTCAudioTrack?
    private var monitor: Task<Void, Never>?
    private var ownsAudio = false
    private static let factory: RTCPeerConnectionFactory = {
        RTCInitializeSSL()
        return RTCPeerConnectionFactory()
    }()

    func start(_ api: CoreAPI, _ chat: String) async {
        guard await AVAudioApplication.requestRecordPermission() else {
            stop("Allow microphone access in Settings to use Live voice.")
            return
        }
        guard !ended, !Task.isCancelled else { return }
        let audio = RTCAudioSession.sharedInstance()
        audio.useManualAudio = true
        audio.isAudioEnabled = false
        ownsAudio = true
        let config = RTCConfiguration()
        config.sdpSemantics = .unifiedPlan
        let constraints = RTCMediaConstraints(mandatoryConstraints: nil, optionalConstraints: nil)
        let factory = Self.factory
        guard let pc = factory.peerConnection(with: config, constraints: constraints, delegate: nil) else {
            stop("Could not start the audio connection.")
            return
        }
        peer = pc
        let track = factory.audioTrack(with: factory.audioSource(with: constraints), trackId: "voice")
        track.isEnabled = false
        mic = track
        channel = pc.dataChannel(forLabel: "oai-events", configuration: RTCDataChannelConfiguration())
        guard channel != nil, pc.add(track, streamIds: ["voice"]) != nil else {
            stop("Could not prepare microphone audio.")
            return
        }
        monitor = Task { [weak self] in
            var stalled = 0
            let start = ContinuousClock.now
            while !Task.isCancelled {
                try? await Task.sleep(for: .milliseconds(500))
                guard let self, !self.ended else { return }
                if pc.connectionState == .failed || pc.connectionState == .closed || self.channel?.readyState == .closed {
                    self.stop("Audio disconnected. Start a new call.")
                    return
                }
                if ContinuousClock.now - start > .seconds(32) && (!self.state.ready || pc.connectionState == .new || pc.connectionState == .connecting) {
                    self.stop("Voice did not connect. Try again.")
                    return
                }
                stalled = pc.connectionState == .disconnected ? stalled + 1 : 0
                if stalled > 9 { self.stop("Audio disconnected."); return }
                if self.state.ready {
                    self.status = stalled > 0 ? "Reconnecting…" : self.state.muted ? "Muted" : "Listening"
                    track.isEnabled = !self.state.muted && pc.connectionState == .connected
                }
            }
        }
        do {
            let offer: RTCSessionDescription = try await withCheckedThrowingContinuation { continuation in
                pc.offer(for: constraints) { description, error in
                    if let description { continuation.resume(returning: description) }
                    else { continuation.resume(throwing: error ?? CoreError("Could not prepare a voice offer.")) }
                }
            }
            guard !ended, !Task.isCancelled else { return }
            try await pc.setLocalDescription(offer)
            guard !ended, !Task.isCancelled else { return }
            let ws = try api.liveVoiceSocket()
            socket = ws
            ws.resume()
            try await ws.send(message(LiveVoice.start(chat: chat, offer: offer.sdp)))
            while !ended && !Task.isCancelled {
                let frame: Record
                switch try await ws.receive() {
                case .data(let data): frame = try Record(data: data)
                case .string(let text): frame = try Record(data: Data(text.utf8))
                @unknown default: throw CoreError("Unsupported voice response.")
                }
                guard !ended else { return }
                let paused = state.interrupted
                try state.receive(frame)
                if paused && !state.interrupted { setPlayback(true) }
                if frame.text("type") == "answer" {
                    try await pc.setRemoteDescription(RTCSessionDescription(type: .answer, sdp: frame.text("sdp")))
                } else if frame.text("type") == "ready" {
                    audio.isAudioEnabled = true
                    track.isEnabled = pc.connectionState == .connected
                }
            }
        } catch let error as CoreError { stop(error.message) }
        catch { stop("The call disconnected. Start a new call when ready.") }
    }

    private func message(_ fields: [String: Any]) throws -> URLSessionWebSocketTask.Message {
        .string(String(decoding: try JSONSerialization.data(withJSONObject: fields), as: UTF8.self))
    }

    private func send(_ fields: [String: Any]?) {
        guard let fields, let socket, !ended else { return }
        Task {
            do { try await socket.send(message(fields)) }
            catch { stop("The call disconnected. Check the chat before retrying an action.") }
        }
    }

    func mute() {
        let fields = state.toggleMute()
        mic?.isEnabled = !state.muted && peer?.connectionState == .connected
        send(fields)
    }
    func decide(_ id: String, _ accept: Bool) { send(state.decide(id, accept: accept)) }
    func acknowledge() { send(state.acknowledge()) }
    private func setPlayback(_ enabled: Bool) {
        for receiver in peer?.receivers ?? [] where receiver.track?.kind == "audio" {
            receiver.track?.isEnabled = enabled
        }
    }
    func interrupt() {
        if state.interrupted {
            state.resume()
            setPlayback(true)
        } else {
            send(state.interrupt())
            setPlayback(false)
        }
    }
    func stop(_ reason: String = "Call ended") {
        guard !ended else { return }
        ended = true
        status = reason
        monitor?.cancel()
        monitor = nil
        mic?.isEnabled = false
        channel?.close()
        peer?.close()
        channel = nil
        peer = nil
        mic = nil
        if ownsAudio {
            let audio = RTCAudioSession.sharedInstance()
            audio.isAudioEnabled = false
            audio.useManualAudio = false
            ownsAudio = false
        }
        socket?.cancel(with: .normalClosure, reason: nil)
        socket = nil
        state = LiveVoice()
    }
}

struct LiveVoiceView: View {
    let api: CoreAPI
    let chatID: String
    let available: Bool
    @StateObject private var call = VoiceCall()
    @Environment(\.dismiss) private var dismiss
    @Environment(\.scenePhase) private var phase

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(spacing: 20) {
                    Image(systemName: call.ended ? "phone.down" : call.state.muted ? "mic.slash" : "waveform")
                        .font(.system(size: 56)).foregroundStyle(.teal).accessibilityHidden(true)
                    Text(call.status).font(.title2.bold())
                    if !call.state.heard.isEmpty { Text(call.state.heard).foregroundStyle(.secondary) }
                    if !call.state.caption.isEmpty { Text(call.state.caption).font(.title3) }
                    if !call.state.notice.isEmpty { Text(call.state.notice) }
                    if !call.state.result.isEmpty { Text(call.state.result) }
                    if !call.state.receipt.isEmpty { Button("Mark as read") { call.acknowledge() } }
                    if let review = call.state.proposal {
                        GroupBox("Review action") {
                            VStack(spacing: 12) {
                                Text(review.text("label")).bold()
                                Text(review.text("detail"))
                                Button("Approve") { call.decide(review.id, true) }.disabled(call.state.muted)
                                Button("Decline", role: .destructive) { call.decide(review.id, false) }
                            }
                        }
                    }
                }.frame(maxWidth: .infinity).padding()
            }
            .safeAreaInset(edge: .bottom) {
                VStack {
                    if call.state.ready {
                        HStack {
                            Button(call.state.muted ? "Unmute" : "Mute", systemImage: call.state.muted ? "mic" : "mic.slash") { call.mute() }
                            Button(call.state.interrupted ? "Resume audio" : "Interrupt") { call.interrupt() }
                        }.buttonStyle(.bordered)
                    }
                    Button(call.ended ? "Close" : "End call", role: .destructive) { call.stop(); dismiss() }
                        .buttonStyle(.borderedProminent).controlSize(.large)
                    Text("Ending the call leaves agent tasks running.").font(.footnote).foregroundStyle(.secondary)
                }.padding().frame(maxWidth: .infinity).background(.bar)
            }
            .navigationTitle("Live voice")
        }
        // Keep the ended call on screen so a reconnect cannot start the microphone again.
        .task { if available && !call.ended { await call.start(api, chatID) } }
        .onChange(of: available, initial: true) {
            if !available { call.stop("This chat is no longer available.") }
        }
        .onDisappear { call.stop() }
        .onChange(of: phase) { _, value in if value == .background { call.stop() } }
        .onReceive(NotificationCenter.default.publisher(for: AVAudioSession.interruptionNotification)) { _ in
            call.stop("Audio was interrupted.")
        }
    }
}
#endif
