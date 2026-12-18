import CoreMedia
import PaperboatKit
import ScreenCaptureKit

/// Captures the stage display. Pictures arrive only when something on the
/// stage changed, so an idle stage costs nothing.
final class Capture: NSObject, SCStreamOutput, SCStreamDelegate {
    private let stage: Stage
    private let fps: Int
    private var stream: SCStream?
    private let queue = DispatchQueue(label: "paperboat.capture", qos: .userInteractive)

    /// Called on the capture queue with each changed picture and the host
    /// `uptime()` in nanoseconds at which it was captured.
    var onFrame: ((CVPixelBuffer, UInt64) -> Void)?
    var onStopped: ((Error?) -> Void)?

    /// What of the stage is captured: everything on it but the Dock. The
    /// Dock should never be there (see `DockKeeper`); if it is, for the
    /// moment it takes to call it back, it is not in the picture, over the
    /// bottom of every window.
    ///
    /// `leaving`: apps whose floating windows are on the stage without
    /// belonging to any window there (see `WindowDirector.overlayApps`).
    static func filter(for display: SCDisplay, in content: SCShareableContent,
                       leaving: Set<pid_t> = []) -> SCContentFilter {
        let left = content.applications.filter { $0.bundleIdentifier == "com.apple.dock" || leaving.contains($0.processID) }
        return SCContentFilter(display: display, excludingApplications: left, exceptingWindows: [])
    }

    /// Apps left out of the picture now. Capture queue.
    private var leaving: Set<pid_t> = []

    /// Leaves these apps out of the picture from now on. Any queue.
    func leaveOut(_ pids: Set<pid_t>) {
        queue.async {
            guard pids != self.leaving else { return }
            self.leaving = pids
            guard let stream = self.stream else { return }
            SCShareableContent.getExcludingDesktopWindows(false, onScreenWindowsOnly: false) { content, _ in
                self.queue.async {
                    guard pids == self.leaving, self.stream === stream, let content,
                          let display = content.displays.first(where: { $0.displayID == self.stage.displayID }) else { return }
                    stream.updateContentFilter(Self.filter(for: display, in: content, leaving: pids)) { error in
                        if let error { Log.error("capture: could not change what is left out: \(error)") }
                    }
                }
            }
        }
    }

    init(stage: Stage, fps: Int) {
        self.stage = stage
        self.fps = fps
    }

    func start(completion: @escaping (Error?) -> Void) {
        start(attemptsLeft: 30, completion: completion)
    }

    private func start(attemptsLeft: Int, completion: @escaping (Error?) -> Void) {
        SCShareableContent.getExcludingDesktopWindows(false, onScreenWindowsOnly: false) { [self] content, error in
            guard let content else { return completion(error ?? CaptureError.stageNotFound) }
            // A display that has only just appeared can be listed with the
            // position it had before the system arranged it. A stream started
            // from that entry captures whatever is at the old position — the
            // main display. Wait until ScreenCaptureKit agrees with the window
            // server about where the stage is.
            let expected = self.stage.bounds
            guard let display = content.displays.first(where: { $0.displayID == self.stage.displayID }),
                  display.frame == expected else {
                let seen = content.displays.first(where: { $0.displayID == self.stage.displayID })?.frame
                guard attemptsLeft > 0 else {
                    Log.error("capture: stage listed at \(String(describing: seen)), expected \(expected)")
                    return completion(CaptureError.stageNotFound)
                }
                Log.info("capture: waiting for the stage to settle (listed at \(String(describing: seen)), expected \(expected))")
                self.queue.asyncAfter(deadline: .now() + 0.1) {
                    self.start(attemptsLeft: attemptsLeft - 1, completion: completion)
                }
                return
            }
            let filter = Self.filter(for: display, in: content, leaving: self.leaving)
            Log.info("capture: stage listed at \(display.frame), filter rect \(filter.contentRect), scale \(filter.pointPixelScale)")
            let config = SCStreamConfiguration()
            config.width = self.stage.pixelWidth
            config.height = self.stage.pixelHeight
            // Half the frame time: the stage refreshes at `fps` anyway, and an
            // interval of exactly one frame drops every picture that arrives a
            // hair early.
            config.minimumFrameInterval = CMTime(value: 1, timescale: CMTimeScale(self.fps * 2))
            config.pixelFormat = kCVPixelFormatType_420YpCbCr8BiPlanarFullRange
            config.colorSpaceName = CGColorSpace.sRGB
            config.colorMatrix = CGDisplayStream.yCbCrMatrix_ITU_R_709_2
            // The client draws its own pointer; the host's must not be baked in.
            config.showsCursor = false
            config.queueDepth = 4
            config.capturesAudio = false
            config.captureResolution = .best

            let stream = SCStream(filter: filter, configuration: config, delegate: self)
            do {
                try stream.addStreamOutput(self, type: .screen, sampleHandlerQueue: self.queue)
            } catch {
                return completion(error)
            }
            stream.startCapture { error in
                if error == nil {
                    self.stream = stream
                    Log.info("capture: started \(config.width)x\(config.height) at up to \(self.fps) fps")
                }
                completion(error)
            }
        }
    }

    func stop() {
        guard let stream else { return }
        self.stream = nil
        stream.stopCapture { _ in }
    }

    func stream(_ stream: SCStream, didOutputSampleBuffer sampleBuffer: CMSampleBuffer, of type: SCStreamOutputType) {
        guard type == .screen, sampleBuffer.isValid,
              let attachments = CMSampleBufferGetSampleAttachmentsArray(sampleBuffer, createIfNecessary: false) as? [[SCStreamFrameInfo: Any]],
              let rawStatus = attachments.first?[.status] as? Int,
              SCFrameStatus(rawValue: rawStatus) == .complete,
              let pixelBuffer = sampleBuffer.imageBuffer else { return }
        // A frame without a valid time gives NaN, which no integer can hold.
        let seconds = CMTimeGetSeconds(sampleBuffer.presentationTimeStamp)
        onFrame?(pixelBuffer, seconds.isFinite ? UInt64(max(seconds, 0) * 1e9) : 0)
    }

    func stream(_ stream: SCStream, didStopWithError error: Error) {
        Log.error("capture: stopped: \(error)")
        self.stream = nil
        onStopped?(error)
    }

    enum CaptureError: Error { case stageNotFound }
}
