import AppKit
import CoreMedia
import PaperboatKit
import ScreenCaptureKit

/// Proves that capturing the stage returns the stage.
///
/// It shows a small magenta square at a known spot on the stage, captures the
/// stage, and looks for the square. On a Mac with mirrored displays the system
/// can hand back the main display instead (see `Stage.create`), and nothing in
/// the capture API says so; the only way to know is to look.
final class StageCheck: NSObject, SCStreamOutput, SCStreamDelegate {
    /// The checks under way: one per stage being built, and `--stage-test`
    /// checks several stages at once.
    private static var running: [ObjectIdentifier: StageCheck] = [:]

    private let stage: Stage
    private let completion: (Bool) -> Void
    private var marker: NSWindow?
    private var stream: SCStream?
    private var finished = false
    private let queue = DispatchQueue(label: "paperboat.stagecheck")
    /// Centre of the marker in stage points.
    private var probePoint = CGPoint.zero

    /// Main queue in, main queue out.
    static func run(stage: Stage, completion: @escaping (Bool) -> Void) {
        let check = StageCheck(stage: stage, completion: completion)
        running[ObjectIdentifier(check)] = check
        check.begin()
    }

    private init(stage: Stage, completion: @escaping (Bool) -> Void) {
        self.stage = stage
        self.completion = completion
    }

    private func begin() {
        guard let screen = stage.screen else { return finish(false) }
        let side = 48.0
        let inset = 24.0
        let top = stage.visible.minY + inset
        probePoint = CGPoint(x: inset + side / 2, y: top + side / 2)
        let frame = NSRect(x: screen.frame.minX + inset, y: screen.frame.maxY - top - side, width: side, height: side)
        let window = NSWindow(contentRect: frame, styleMask: [.borderless], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.backgroundColor = NSColor(srgbRed: 1, green: 0, blue: 1, alpha: 1)
        window.hasShadow = false
        window.level = .floating
        window.ignoresMouseEvents = true
        window.orderFrontRegardless()
        marker = window

        // Give the square a moment to reach the screen, then capture.
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.15) { self.attempt(1) }
    }

    /// Pictures that arrived from the stream now running, and what the last
    /// one showed where the square should be. Capture queue.
    private var pictures = 0
    private var lastSeen = ""
    private static let attempts = 3

    /// Main queue. Opens the stream and gives its verdict. A stream that
    /// shows something else does so from its first picture, so that verdict
    /// comes after a second. One that delivers nothing at all is given longer
    /// and opened again: the stage may not have been ready for it.
    private func attempt(_ number: Int) {
        guard !finished else { return }
        queue.sync {
            pictures = 0
            lastSeen = ""
        }
        startStream()
        func look(final: Bool) {
            guard !finished else { return }
            let (count, seen) = queue.sync { (pictures, lastSeen) }
            if count > 0 {
                Log.info("stagecheck: \(count) pictures, none with the mark; last saw \(seen)")
                return finish(false)
            }
            guard final else { return }
            if number < Self.attempts {
                Log.info("stagecheck: no picture from the stage (attempt \(number)); opening the stream again")
                stream?.stopCapture { _ in }
                stream = nil
                return attempt(number + 1)
            }
            Log.error("stagecheck: the stage's stream delivered no picture")
            finish(false)
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.0) { look(final: false) }
        DispatchQueue.main.asyncAfter(deadline: .now() + 2.5) { look(final: true) }
    }

    private func startStream() {
        SCShareableContent.getExcludingDesktopWindows(false, onScreenWindowsOnly: false) { content, _ in
            guard let content, let display = content.displays.first(where: { $0.displayID == self.stage.displayID }) else {
                Log.error("stagecheck: the stage is not among the displays that can be captured")
                return DispatchQueue.main.async { self.finish(false) }
            }
            let config = SCStreamConfiguration()
            config.width = self.stage.pixelWidth
            config.height = self.stage.pixelHeight
            config.pixelFormat = kCVPixelFormatType_32BGRA
            config.showsCursor = false
            let stream = SCStream(filter: Capture.filter(for: display, in: content),
                                  configuration: config, delegate: self)
            try? stream.addStreamOutput(self, type: .screen, sampleHandlerQueue: self.queue)
            self.stream = stream
            stream.startCapture { error in
                if let error {
                    Log.error("stagecheck: capture did not start: \(error)")
                    DispatchQueue.main.async { self.finish(false) }
                }
            }
        }
    }

    func stream(_ stream: SCStream, didOutputSampleBuffer sampleBuffer: CMSampleBuffer, of type: SCStreamOutputType) {
        guard type == .screen, let buffer = sampleBuffer.imageBuffer else { return }
        CVPixelBufferLockBaseAddress(buffer, .readOnly)
        defer { CVPixelBufferUnlockBaseAddress(buffer, .readOnly) }
        guard let base = CVPixelBufferGetBaseAddress(buffer) else { return }
        let x = Int(probePoint.x * stage.scale), y = Int(probePoint.y * stage.scale)
        guard x < CVPixelBufferGetWidth(buffer), y < CVPixelBufferGetHeight(buffer) else { return }
        let pixel = base.advanced(by: y * CVPixelBufferGetBytesPerRow(buffer) + x * 4)
            .assumingMemoryBound(to: UInt8.self)
        let (blue, green, red) = (pixel[0], pixel[1], pixel[2])
        pictures += 1
        // What the picture is like, without keeping any of it: how many of a
        // grid of points are black, and how many different colours they have.
        var black = 0
        var colours = Set<UInt32>()
        let width = CVPixelBufferGetWidth(buffer), height = CVPixelBufferGetHeight(buffer)
        for row in 0..<12 {
            for column in 0..<16 {
                let at = base.advanced(by: (height * (2 * row + 1) / 24) * CVPixelBufferGetBytesPerRow(buffer)
                                           + (width * (2 * column + 1) / 32) * 4).assumingMemoryBound(to: UInt8.self)
                if at[0] < 8, at[1] < 8, at[2] < 8 { black += 1 }
                colours.insert(UInt32(at[0] >> 3) << 16 | UInt32(at[1] >> 3) << 8 | UInt32(at[2] >> 3))
            }
        }
        lastSeen = "red \(red) green \(green) blue \(blue) at the mark in \(width)x\(height); of 192 points \(black) black, \(colours.count) colours"
        if red > 200, green < 70, blue > 200 {
            DispatchQueue.main.async { self.finish(true) }
        }
    }

    func stream(_ stream: SCStream, didStopWithError error: Error) {
        DispatchQueue.main.async {
            // One that was closed to be opened again is not the verdict.
            guard stream === self.stream else { return }
            Log.error("stagecheck: the stream stopped: \(error)")
            self.finish(false)
        }
    }

    private func finish(_ found: Bool) {
        guard !finished else { return }
        finished = true
        stream?.stopCapture { _ in }
        stream = nil
        marker?.orderOut(nil)
        marker = nil
        Self.running[ObjectIdentifier(self)] = nil
        completion(found)
    }
}
