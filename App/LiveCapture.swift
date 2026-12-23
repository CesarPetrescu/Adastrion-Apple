// SPDX-License-Identifier: GPL-3.0-only
#if os(iOS)
import SwiftUI
import AVFoundation
import ImageIO
import ReplayKit
import AdastrionClient
import WebRTC

/// The camera frames being shared, never the screen: a preview of this app inside itself would repeat forever.
struct CameraPreview: UIViewRepresentable {
    let track: RTCVideoTrack
    func makeCoordinator() -> RTCVideoTrack { track }
    func makeUIView(context: Context) -> RTCMTLVideoView {
        let view = RTCMTLVideoView()
        view.videoContentMode = .scaleAspectFit
        track.add(view)
        return view
    }
    func updateUIView(_ view: RTCMTLVideoView, context: Context) {}
    static func dismantleUIView(_ view: RTCMTLVideoView, coordinator: RTCVideoTrack) { coordinator.remove(view) }
}

/// The media channel, called on WebRTC's own thread. Everything but the two known events is dropped unread.
final class LiveChannel: NSObject, RTCDataChannelDelegate {
    private let received: (LiveEvent) -> Void
    init(_ received: @escaping (LiveEvent) -> Void) { self.received = received }
    func dataChannelDidChangeState(_ dataChannel: RTCDataChannel) {}
    func dataChannel(_ dataChannel: RTCDataChannel, didReceiveMessageWith buffer: RTCDataBuffer) {
        guard !buffer.isBinary, let event = LiveEvent(buffer.data) else { return }
        received(event)
    }
}

/// This app's own windows through ReplayKit, which asks the person before it starts and sees no other app.
/// Audio samples are ignored. All state stays on one queue.
final class ScreenFeed {
    private let queue = DispatchQueue(label: "com.adastrion.code.live-screen")
    private let source: RTCVideoSource
    private let capturer: RTCVideoCapturer
    private let failed: () -> Void
    private var latest: (pixels: CVPixelBuffer, turned: RTCVideoRotation)?
    private var timer: DispatchSourceTimer?
    private var open = true
    private var recording = false

    init(_ source: RTCVideoSource, failed: @escaping () -> Void) {
        self.source = source
        self.failed = failed
        capturer = RTCVideoCapturer(delegate: source)
    }

    func start(_ done: @escaping (Error?) -> Void) {
        let recorder = RPScreenRecorder.shared()
        recorder.isMicrophoneEnabled = false
        recorder.isCameraEnabled = false
        recorder.startCapture(handler: { [weak self] sample, kind, error in
            if error != nil { self?.failed(); return }
            guard kind == .video, CMSampleBufferIsValid(sample), let pixels = CMSampleBufferGetImageBuffer(sample) else { return }
            let side = CMGetAttachment(sample, key: RPVideoSampleOrientationKey as CFString, attachmentModeOut: nil) as? NSNumber
            let turned: RTCVideoRotation
            switch side.flatMap({ CGImagePropertyOrientation(rawValue: $0.uint32Value) }) {
            case .left, .leftMirrored: turned = ._90
            case .down, .downMirrored: turned = ._180
            case .right, .rightMirrored: turned = ._270
            default: turned = ._0
            }
            self?.queue.async { [weak self] in
                guard let self, self.open else { return }
                self.latest = (pixels, turned)
            }
        }, completionHandler: { error in
            // Holds the feed until ReplayKit answers, so a consent given after Stop is still undone.
            self.queue.async {
                if error == nil {
                    self.recording = true
                    if self.open { self.pump() } else { self.end() }
                }
                done(error)
            }
        })
    }

    /// ReplayKit sends nothing while the screen is still. A steady five frames a second keeps the view current for Live.
    private func pump() {
        let timer = DispatchSource.makeTimerSource(queue: queue)
        timer.schedule(deadline: .now(), repeating: .milliseconds(200))
        timer.setEventHandler { [weak self] in
            guard let self, self.open, let latest = self.latest else { return }
            let width = CVPixelBufferGetWidth(latest.pixels), height = CVPixelBufferGetHeight(latest.pixels)
            // Scaled here: WebRTC's own output format would crop a tall screen.
            let size = LiveShare.fit(width: width, height: height)
            let buffer = RTCCVPixelBuffer(pixelBuffer: latest.pixels, adaptedWidth: Int32(size.width), adaptedHeight: Int32(size.height),
                                          cropWidth: Int32(width), cropHeight: Int32(height), cropX: 0, cropY: 0)
            let now = Int64(CACurrentMediaTime() * 1_000_000_000)
            self.source.capturer(self.capturer, didCapture: RTCVideoFrame(buffer: buffer, rotation: latest.turned, timeStampNs: now))
        }
        self.timer = timer
        timer.resume()
    }

    func stop() {
        queue.async {
            self.open = false
            self.timer?.cancel()
            self.timer = nil
            self.latest = nil
            self.end()
        }
    }

    private func end() {
        guard recording else { return }
        recording = false
        RPScreenRecorder.shared().stopCapture { _ in }
    }
}
#endif
