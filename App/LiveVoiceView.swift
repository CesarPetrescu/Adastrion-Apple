// SPDX-License-Identifier: GPL-3.0-only
#if os(iOS)
import SwiftUI
import AVFoundation
import ReplayKit
import AdastrionClient
import WebRTC

@MainActor
private final class VoiceCall: ObservableObject {
    @Published private(set) var state = LiveVoice()
    @Published private(set) var status = "Connecting…"
    @Published private(set) var ended = false
    @Published private(set) var share = LiveShare()
    @Published private(set) var canShare = false
    @Published private(set) var preview: RTCVideoTrack?
    @Published private(set) var front = false
    @Published private(set) var flipping = false
    @Published private(set) var shareNotice = ""
    private var socket: URLSessionWebSocketTask?
    private var peer: RTCPeerConnection?
    private var channel: RTCDataChannel?
    private var mic: RTCAudioTrack?
    private var monitor: Task<Void, Never>?
    private var ownsAudio = false
    private var live12 = false
    private var events: LiveChannel?
    private var transceiver: RTCRtpTransceiver?
    private var answered = false
    private var started = false
    private var camera: RTCCameraVideoCapturer?
    private var screen: ScreenFeed?
    private var recorded = false
    /// A 1.2 call Core is still finishing. It holds the audio session and the account's one call until then.
    private static var closing: Task<Void, Never>?
    private static let factory: RTCPeerConnectionFactory = {
        RTCInitializeSSL()
        return RTCPeerConnectionFactory()
    }()

    func start(_ api: CoreAPI, _ chat: String, _ mode: LiveMode) async {
        guard await AVAudioApplication.requestRecordPermission() else {
            stop("Allow microphone access in Settings to use Live voice.")
            return
        }
        await Self.closing?.value
        guard !ended, !Task.isCancelled else { return }
        live12 = mode.live12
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
        if mode.live12 {
            let events = LiveChannel { [weak self] event in Task { @MainActor [weak self] in self?.receive(event) } }
            self.events = events
            channel?.delegate = events
        }
        // The video section is agreed now and stays empty until the person shares. Without H.264 this is a voice call.
        if mode.video, factory.rtpSenderCapabilities(forKind: kRTCMediaStreamTrackKindVideo).codecs
            .contains(where: { $0.name.uppercased() == "H264" }) {
            let options = RTCRtpTransceiverInit()
            options.direction = .sendOnly
            let encoding = RTCRtpEncodingParameters()
            // Leaves room for the voice on a weak connection.
            encoding.maxBitrateBps = 1_500_000
            options.sendEncodings = [encoding]
            transceiver = pc.addTransceiver(of: .video, init: options)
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
                self.watchShare(pc, stalled: stalled)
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
            var sdp = offer.sdp
            if mode.live12 {
                // Core forwards one complete offer, so it should already carry this phone's network addresses.
                for _ in 0..<30 where !ended && pc.iceGatheringState != .complete { try await Task.sleep(for: .milliseconds(100)) }
                sdp = pc.localDescription?.sdp ?? sdp
                state = try LiveVoice(offer: sdp, video: transceiver != nil)
            }
            guard !ended, !Task.isCancelled else { return }
            let ws = try api.liveVoiceSocket()
            socket = ws
            ws.resume()
            try await ws.send(message(LiveVoice.start(chat: chat, offer: sdp, live12: mode.live12, video: transceiver != nil)))
            // Outlives the view: a 1.2 call still waits here for Core's last word after End call.
            Task { await listen(ws, pc) }
        } catch let error as CoreError { stop(error.message) }
        catch { stop("The call disconnected. Start a new call when ready.") }
    }

    private func listen(_ ws: URLSessionWebSocketTask, _ pc: RTCPeerConnection) async {
        do {
            while socket === ws {
                let frame: Record
                switch try await ws.receive() {
                case .data(let data): frame = try Record(data: data)
                case .string(let text): frame = try Record(data: Data(text.utf8))
                @unknown default: throw CoreError("Unsupported voice response.")
                }
                if frame.text("type") == "ended" {
                    release()
                    stop()
                    return
                }
                guard !ended else { continue }
                let paused = state.interrupted
                try state.receive(frame)
                if paused && !state.interrupted { setPlayback(true) }
                if frame.text("type") == "answer" {
                    try await pc.setRemoteDescription(RTCSessionDescription(type: .answer, sdp: frame.text("sdp")))
                    answered = true
                } else if frame.text("type") == "ready" {
                    guard !ended else { continue }
                    RTCAudioSession.sharedInstance().isAudioEnabled = true
                    mic?.isEnabled = pc.connectionState == .connected
                }
            }
        } catch {
            if ended { release() }
            else { stop((error as? CoreError)?.message ?? "The call disconnected. Start a new call when ready.") }
        }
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
        stopSharing()
        canShare = false
        status = reason
        monitor?.cancel()
        monitor = nil
        mic?.isEnabled = false
        mic = nil
        setPlayback(false)
        if ownsAudio { RTCAudioSession.sharedInstance().isAudioEnabled = false }
        state = LiveVoice()
        guard live12, let socket, let end = try? message(["type": "end"]) else { release(); return }
        // Capture is already off. Core closes the 1.2 session before this phone drops the connection.
        socket.send(end) { _ in }
        let background = UIApplication.shared.beginBackgroundTask()
        Self.closing = Task {
            for _ in 0..<25 where self.socket != nil { try? await Task.sleep(for: .milliseconds(100)) }
            release()
            UIApplication.shared.endBackgroundTask(background)
        }
    }

    private func release() {
        channel?.delegate = nil
        channel?.close()
        peer?.close()
        channel = nil
        events = nil
        transceiver = nil
        peer = nil
        if ownsAudio {
            let audio = RTCAudioSession.sharedInstance()
            audio.isAudioEnabled = false
            audio.useManualAudio = false
            ownsAudio = false
        }
        socket?.cancel(with: .normalClosure, reason: nil)
        socket = nil
    }

    // MARK: Sharing

    private func receive(_ event: LiveEvent) {
        guard !ended else { return }
        switch event {
        case .started: started = true
        case .appended(let id): share.confirm(id)
        }
    }

    /// Runs twice a second with the call's own checks.
    private func watchShare(_ pc: RTCPeerConnection, stalled: Int) {
        guard let transceiver else { return }
        var direction = RTCRtpTransceiverDirection.inactive
        let ready = state.video && started && answered && pc.connectionState == .connected && channel?.readyState == .open
            && transceiver.currentDirection(&direction) && direction == .sendOnly
        if canShare != ready { canShare = ready }
        guard share.source != nil else { return }
        if stalled > 2 {
            stopSharing("The connection dropped, so sharing stopped. Share again when the call is back.")
            return
        }
        guard share.live else { return }
        if let session = camera?.captureSession, session.isInterrupted || !session.isRunning {
            stopSharing("The camera was interrupted, so sharing stopped. Your call continues.")
            return
        }
        if screen != nil {
            let recording = RPScreenRecorder.shared().isRecording
            if recorded && !recording {
                stopSharing("Screen sharing was stopped. Your call continues.")
                return
            }
            recorded = recording
        }
        let attempt = share.attempt
        pc.statistics(for: transceiver.sender) { [weak self] report in
            let bytes = report.statistics.values.filter { $0.type == "outbound-rtp" }
                .compactMap { ($0.values["bytesSent"] as? NSNumber)?.int64Value }.reduce(0, +)
            Task { @MainActor [weak self] in
                guard let self, !self.share.measured(bytes, attempt) else { return }
                self.stopSharing("Video wasn't getting through, so sharing stopped. Your call continues.")
            }
        }
    }

    func startSharing(_ source: LiveShare.Source) {
        guard canShare, let sender = transceiver?.sender, let attempt = share.begin(source) else { return }
        shareNotice = ""
        Task {
            do { try await open(source, attempt, sender) }
            catch {
                guard share.holds(attempt) else { return }
                stopSharing((error as? CoreError)?.message ?? (source == .camera
                    ? "The camera did not start. Your call continues." : "This app was not shared. Your call continues."))
            }
        }
    }

    private func open(_ source: LiveShare.Source, _ attempt: Int, _ sender: RTCRtpSender) async throws {
        let video = Self.factory.videoSource(forScreenCast: source == .screen)
        switch source {
        case .camera:
            guard await AVCaptureDevice.requestAccess(for: .video) else {
                throw CoreError("Allow camera access in Settings to show your camera. Your call continues.")
            }
            try await foreground(attempt)
            let capturer = RTCCameraVideoCapturer(delegate: video)
            camera = capturer
            try await aim(capturer, front: false, attempt)
        case .screen:
            let feed = ScreenFeed(video) { [weak self] in
                Task { @MainActor [weak self] in
                    guard let self, self.share.holds(attempt) else { return }
                    self.stopSharing("Screen sharing was stopped. Your call continues.")
                }
            }
            screen = feed
            recorded = false
            try await withCheckedThrowingContinuation { (done: CheckedContinuation<Void, Error>) in
                feed.start { error in
                    if let error { done.resume(throwing: error) } else { done.resume() }
                }
            }
            try await foreground(attempt)
        }
        let track = Self.factory.videoTrack(with: video, trackId: "share")
        guard share.goLive(attempt) else { throw CancellationError() }
        sender.track = track
        guard sender.track?.trackId == track.trackId else { throw CoreError("Video could not start. Your call continues.") }
        if source == .camera { preview = track }
        UIApplication.shared.isIdleTimerDisabled = true
        loudspeaker(true)
        tell()
    }

    /// System prompts make the app inactive. Nothing is shared until the person is back in it.
    private func foreground(_ attempt: Int) async throws {
        for _ in 0..<30 where share.holds(attempt) && UIApplication.shared.applicationState != .active {
            try await Task.sleep(for: .milliseconds(100))
        }
        guard share.holds(attempt) else { throw CancellationError() }
        guard UIApplication.shared.applicationState == .active else {
            throw CoreError("Sharing starts only while this app is open. Your call continues.")
        }
    }

    private func aim(_ capturer: RTCCameraVideoCapturer, front: Bool, _ attempt: Int) async throws {
        func away(_ format: AVCaptureDevice.Format) -> Int32 {
            let size = CMVideoFormatDescriptionGetDimensions(format.formatDescription)
            return abs(size.width - 1280) + abs(size.height - 720)
        }
        // Checked in the same step that starts capture, so a Stop before it cannot be followed by a camera turning on.
        guard share.holds(attempt) else { throw CancellationError() }
        guard let device = RTCCameraVideoCapturer.captureDevices().first(where: { $0.position == (front ? .front : .back) }),
              let format = RTCCameraVideoCapturer.supportedFormats(for: device)
                .filter({ $0.videoSupportedFrameRateRanges.contains { $0.minFrameRate <= 15 && $0.maxFrameRate >= 15 } })
                .min(by: { away($0) < away($1) }) else {
            throw CoreError("This camera is not available. Your call continues.")
        }
        try await withCheckedThrowingContinuation { (done: CheckedContinuation<Void, Error>) in
            capturer.startCapture(with: device, format: format, fps: 15, completionHandler: { error in
                if let error { done.resume(throwing: error) } else { done.resume() }
            })
        }
        guard share.holds(attempt) else { throw CancellationError() }
        self.front = front
    }

    func flip() {
        guard let camera, share.live, !flipping else { return }
        let attempt = share.attempt
        flipping = true
        Task {
            do {
                try await aim(camera, front: !front, attempt)
                flipping = false
                tell()
            } catch {
                guard share.holds(attempt) else { return }
                stopSharing("The other camera did not start, so sharing stopped. Your call continues.")
            }
        }
    }

    /// Stops capture at once, whatever state it was in. A callback still on its way finds its attempt gone.
    func stopSharing(_ notice: String = "") {
        guard share.source != nil else { return }
        let shared = share.stop()
        transceiver?.sender.track = nil
        preview = nil
        camera?.stopCapture()
        camera = nil
        screen?.stop()
        screen = nil
        flipping = false
        front = false
        shareNotice = notice
        guard shared else { return }
        UIApplication.shared.isIdleTimerDisabled = false
        loudspeaker(false)
        tell()
    }

    private func tell() {
        guard !ended, let channel, channel.readyState == .open, let data = share.notice() else { return }
        channel.sendData(RTCDataBuffer(data: data, isBinary: false))
    }

    /// Nobody can hold the phone to an ear while showing something. Headphones and Bluetooth keep the sound.
    private func loudspeaker(_ on: Bool) {
        let audio = RTCAudioSession.sharedInstance()
        guard !on || audio.currentRoute.outputs.contains(where: { $0.portType == .builtInReceiver }) else { return }
        audio.lockForConfiguration()
        try? audio.overrideOutputAudioPort(on ? .speaker : .none)
        audio.unlockForConfiguration()
    }
}

struct LiveVoiceView: View {
    let api: CoreAPI
    let chatID: String
    let mode: LiveMode
    /// Another kind of call offered here can share video.
    let videoElsewhere: Bool
    let available: Bool
    @StateObject private var call = VoiceCall()
    @AppStorage("live-camera-explained") private var cameraExplained = false
    @AppStorage("live-screen-explained") private var screenExplained = false
    @State private var asking: LiveShare.Source?
    @State private var detent = PresentationDetent.large
    @Environment(\.verticalSizeClass) private var height
    @Environment(\.dismiss) private var dismiss
    @Environment(\.scenePhase) private var phase

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(spacing: 20) {
                    stage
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
                    if mode.video && !call.ended { sharing }
                    if call.state.ready {
                        HStack {
                            Button(call.state.muted ? "Unmute" : "Mute", systemImage: call.state.muted ? "mic" : "mic.slash") { call.mute() }
                            Button(call.state.interrupted ? "Resume audio" : "Interrupt") { call.interrupt() }
                        }.buttonStyle(.bordered)
                    }
                    Button(call.ended ? "Close" : "End call", role: .destructive) { call.stop(); dismiss() }
                        .buttonStyle(.borderedProminent).controlSize(.large)
                    // Shrunk, the call keeps its room for captions and reviews.
                    if detent == .large {
                        Text("Ending the call leaves agent tasks running.").font(.footnote).foregroundStyle(.secondary)
                        if mode.video {
                            Text("Shared video goes to OpenAI. Adastrion saves the transcript, not the video.")
                                .font(.footnote).foregroundStyle(.secondary).multilineTextAlignment(.center)
                        } else if videoElsewhere && !call.ended {
                            Text("To show your camera, end this call and choose Live 1.2 in chat actions.")
                                .font(.footnote).foregroundStyle(.secondary).multilineTextAlignment(.center)
                        }
                    }
                }.padding().frame(maxWidth: .infinity).background(.bar)
            }
            .navigationTitle(mode.live12 ? "Live 1.2" : "Live voice")
            .confirmationDialog("Share live video with OpenAI?", isPresented: Binding(get: { asking != nil }, set: { if !$0 { asking = nil } }),
                                titleVisibility: .visible, presenting: asking) { source in
                Button(source == .camera ? "Show camera" : "Share this app") {
                    if source == .camera { cameraExplained = true } else { screenExplained = true }
                    call.startSharing(source)
                }
                Button("Cancel", role: .cancel) {}
            } message: { source in
                Text((source == .camera ? "" : "Live sees everything shown in this app, never other apps, and only while it is open. ")
                    + "Your voice transcript is saved to this chat. Adastrion won’t save the video.")
            }
        }
        // While this app is shared the call shrinks, so the chat behind it can be seen and scrolled.
        .presentationDetents(mode.video ? [.medium, .large] : [.large], selection: $detent)
        .presentationBackgroundInteraction(mode.video ? .enabled(upThrough: .medium) : .automatic)
        .interactiveDismissDisabled(call.share.source != nil)
        .onChange(of: call.share.live) { _, live in
            if live && call.share.source == .screen { detent = .medium }
            UIAccessibility.post(notification: .announcement, argument: live ? "Sharing started" : "Sharing stopped")
        }
        .onChange(of: call.state.proposal?.id) { _, review in if review != nil { detent = .large } }
        // Keep the ended call on screen so a reconnect cannot start the microphone again.
        .task { if available && !call.ended { await call.start(api, chatID, mode) } }
        .onChange(of: available, initial: true) {
            if !available { call.stop("This chat is no longer available.") }
        }
        .onDisappear { call.stop() }
        .onChange(of: phase) { _, value in
            if value == .background { call.stop() }
            // A system prompt also makes the app inactive, but sharing is not live until it is answered.
            else if value == .inactive, call.share.live { call.stopSharing("Sharing stops when you leave the app. Share again when you’re ready.") }
        }
        .onReceive(NotificationCenter.default.publisher(for: AVAudioSession.interruptionNotification)) { _ in
            call.stop("Audio was interrupted.")
        }
    }

    @ViewBuilder private var stage: some View {
        if let track = call.preview {
            CameraPreview(track: track)
                .id(ObjectIdentifier(track))
                // Only this preview is mirrored, as in a mirror. Live gets the true picture.
                .scaleEffect(x: call.front ? -1 : 1)
                .frame(maxWidth: .infinity).frame(height: height == .compact ? 160 : 300)
                .background(.black).clipShape(RoundedRectangle(cornerRadius: 16))
                .accessibilityElement().accessibilityLabel(call.front ? "Front camera preview" : "Back camera preview")
        } else {
            Image(systemName: call.ended ? "phone.down" : call.share.live ? "rectangle.inset.filled.on.rectangle"
                  : call.state.muted ? "mic.slash" : "waveform")
                .font(.system(size: 56)).foregroundStyle(.teal).accessibilityHidden(true)
        }
    }

    /// Always in the bottom bar, so captions, reviews and scrolling never cover the indicator or Stop.
    @ViewBuilder private var sharing: some View {
        if call.share.source != nil {
            VStack(spacing: 8) {
                Label(call.share.label(muted: call.state.muted), systemImage: call.share.live ? "record.circle.fill" : "hourglass")
                    .font(.subheadline.bold()).foregroundStyle(call.share.live ? .red : .secondary)
                    .accessibilityIdentifier("live-sharing")
                ViewThatFits(in: .horizontal) {
                    HStack { shareControls }
                    VStack { shareControls }
                }
            }
        } else {
            if call.canShare {
                ViewThatFits(in: .horizontal) {
                    HStack { shareChoices }
                    VStack { shareChoices }
                }.buttonStyle(.bordered)
            } else if call.state.ready && !call.state.video {
                Text("Video isn’t available in this call. You can keep talking.").font(.footnote).foregroundStyle(.secondary)
            }
            if !call.shareNotice.isEmpty {
                Text(call.shareNotice).font(.footnote).multilineTextAlignment(.center)
            }
        }
    }

    @ViewBuilder private var shareControls: some View {
        Button(call.share.live ? "Stop sharing" : "Cancel", systemImage: "stop.fill") {
            call.stopSharing(call.share.live ? "Sharing stopped. Live may still refer to what it already saw in this call." : "")
        }.buttonStyle(.borderedProminent).tint(.red)
        if call.preview != nil {
            Button("Flip camera", systemImage: "arrow.triangle.2.circlepath.camera") { call.flip() }
                .buttonStyle(.bordered).disabled(call.flipping)
        }
    }

    @ViewBuilder private var shareChoices: some View {
        Button("Show camera", systemImage: "video") { choose(.camera, explained: cameraExplained) }
        if RPScreenRecorder.shared().isAvailable {
            Button("Share this app", systemImage: "rectangle.on.rectangle") { choose(.screen, explained: screenExplained) }
        }
    }

    private func choose(_ source: LiveShare.Source, explained: Bool) {
        if explained { call.startSharing(source) } else { asking = source }
    }
}
#endif
