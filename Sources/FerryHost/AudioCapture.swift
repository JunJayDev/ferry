import CoreMedia
import FerryKit
import ScreenCaptureKit

/// Captures the sound of the apps that have windows on the stage and sends it
/// to the client.
///
/// A stream of its own, apart from the picture's: its filter names apps and
/// changes as windows come and go, which the picture's must not. ScreenCaptureKit
/// insists on a picture even here, so it gets the smallest and slowest one.
///
/// The sound still plays on the host's own output as well. Silencing it there
/// needs a Core Audio process tap, which this does not do.
final class AudioCapture: NSObject, SCStreamOutput, SCStreamDelegate {
    private let displayID: CGDirectDisplayID
    private let connection: FerryConnection
    private let queue = DispatchQueue(label: "ferry.audio", qos: .userInteractive)

    // All below: `queue` only.
    private var stream: SCStream?
    /// The processes whose apps' sound is wanted, and those the stream was
    /// last set up for.
    private var wanted: Set<pid_t> = []
    private var applied: Set<pid_t> = []
    /// A ScreenCaptureKit call is under way. Calls finish later, and the next
    /// one waits for it rather than overlap.
    private var busy = false
    private var stopped = false
    private var seq: UInt32 = 0
    private var formatReported = false
    /// How long the sound has been pure silence, in seconds.
    private var silence = 0.0

    /// ScreenCaptureKit delivers silence as readily as sound, all the time.
    /// After this much of it nothing is sent until there is sound again: it
    /// would cost the link 1.5 Mbit/s and keep the client's output open for
    /// nothing.
    private static let silenceSent = 0.3

    /// Sound is dropped rather than queued once this much waits to be sent:
    /// late sound is worth nothing, and it must not hold up the picture.
    private static let backlogLimit = 1_000_000

    private var stats = Stats()
    private struct Stats {
        var sent = 0, dropped = 0
        var seconds = 0.0
        var since = uptime()
    }

    init(displayID: CGDirectDisplayID, connection: FerryConnection) {
        self.displayID = displayID
        self.connection = connection
    }

    /// Capture the sound of these processes' apps. None stops the stream.
    func setApps(pids: Set<pid_t>) {
        queue.async {
            guard !self.stopped else { return }
            self.wanted = pids
            self.reconcile()
        }
    }

    /// For good: later `setApps` calls are ignored.
    func stop() {
        queue.async {
            self.stopped = true
            self.wanted = []
            self.reconcile()
        }
    }

    /// Takes the stream one step toward `wanted`.
    private func reconcile() {
        guard !busy, wanted != applied else { return }
        busy = true
        let target = wanted
        guard !target.isEmpty else { return shutDown(target) }
        SCShareableContent.getExcludingDesktopWindows(false, onScreenWindowsOnly: false) { content, error in
            self.queue.async { self.apply(target, content: content, error: error) }
        }
    }

    private func finished(_ target: Set<pid_t>) {
        applied = target
        busy = false
        reconcile()
    }

    private func shutDown(_ target: Set<pid_t>) {
        guard let stream else { return finished(target) }
        self.stream = nil
        report()
        Log.info("audio: stopped")
        stream.stopCapture { _ in
            self.queue.async { self.finished(target) }
        }
    }

    private func apply(_ target: Set<pid_t>, content: SCShareableContent?, error: Error?) {
        // The wanted apps changed while the list was fetched: go for those.
        guard target == wanted else {
            busy = false
            return reconcile()
        }
        guard let display = content?.displays.first(where: { $0.displayID == displayID }) else {
            Log.error("audio: the stage is not listed\(error.map { " (\($0))" } ?? "")")
            return finished(target)
        }
        let apps = content?.applications.filter { target.contains($0.processID) } ?? []
        guard !apps.isEmpty else {
            Log.info("audio: no app found for pids \(target.sorted())")
            return shutDown(target)
        }
        let names = apps.map(\.applicationName).sorted().joined(separator: ", ")
        let filter = SCContentFilter(display: display, including: apps, exceptingWindows: [])
        if let stream {
            stream.updateContentFilter(filter) { error in
                self.queue.async {
                    if let error {
                        Log.error("audio: could not switch to \(names): \(error)")
                    } else {
                        Log.info("audio: now from \(names)")
                    }
                    self.finished(target)
                }
            }
            return
        }

        let config = SCStreamConfiguration()
        config.capturesAudio = true
        config.sampleRate = 48000
        config.channelCount = 2
        config.excludesCurrentProcessAudio = true
        config.width = 2
        config.height = 2
        config.minimumFrameInterval = CMTime(value: 1, timescale: 1)
        config.showsCursor = false
        let stream = SCStream(filter: filter, configuration: config, delegate: self)
        do {
            try stream.addStreamOutput(self, type: .audio, sampleHandlerQueue: queue)
        } catch {
            Log.error("audio: could not add the output: \(error)")
            return finished(target)
        }
        stream.startCapture { error in
            self.queue.async {
                if let error {
                    Log.error("audio: did not start: \(error)")
                } else {
                    self.stream = stream
                    self.stats = Stats()
                    Log.info("audio: capturing \(names)")
                }
                self.finished(target)
            }
        }
    }

    func stream(_ stream: SCStream, didOutputSampleBuffer sampleBuffer: CMSampleBuffer, of type: SCStreamOutputType) {
        guard type == .audio, stream === self.stream, sampleBuffer.isValid else { return }
        guard let format = sampleBuffer.formatDescription?.audioStreamBasicDescription,
              format.mFormatID == kAudioFormatLinearPCM, format.mFormatFlags & kAudioFormatFlagIsFloat != 0,
              format.mBitsPerChannel == 32, format.mSampleRate > 0 else {
            if !formatReported {
                formatReported = true
                Log.error("audio: unexpected sample format \(String(describing: sampleBuffer.formatDescription))")
            }
            return
        }
        let channels = Int(format.mChannelsPerFrame)
        let samples = try? sampleBuffer.withAudioBufferList { list, _ in
            PCM.s16(from: list.map { buffer -> UnsafeBufferPointer<Float> in
                guard let data = buffer.mData else { return UnsafeBufferPointer(start: nil, count: 0) }
                return UnsafeBufferPointer(start: data.assumingMemoryBound(to: Float.self),
                                           count: Int(buffer.mDataByteSize) / MemoryLayout<Float>.size)
            }, channels: channels)
        }
        guard let samples, !samples.isEmpty else { return }

        let now = uptime()
        if now - stats.since >= 5 { report() }
        if samples.allSatisfy({ $0 == 0 }) {
            silence += Double(PCM.frames(inS16: samples, channels: channels)) / format.mSampleRate
            guard silence <= Self.silenceSent else { return }
        } else {
            silence = 0
        }
        seq &+= 1
        guard connection.pendingBytes < Self.backlogLimit else {
            stats.dropped += 1
            return
        }
        let time = sampleBuffer.presentationTimeStamp
        let captured = time.isNumeric ? max(time.seconds, 0) : now
        let header = AudioFrameHeader(seq: seq, captureTime: UInt64(captured * 1e9),
                                      sampleRate: UInt32(format.mSampleRate), channels: UInt8(clamping: channels),
                                      codec: .pcm16)
        connection.send(.audio, header.encoded(with: samples))
        stats.sent += 1
        stats.seconds += Double(PCM.frames(inS16: samples, channels: channels)) / format.mSampleRate
    }

    func stream(_ stream: SCStream, didStopWithError error: Error) {
        Log.error("audio: stream stopped: \(error)")
        queue.async {
            guard stream === self.stream else { return }
            self.stream = nil
            // Started again with the next change of apps.
            self.applied = []
        }
    }

    private func report() {
        if stats.sent > 0 || stats.dropped > 0 {
            Log.info(String(format: "audio: %.1f s of sound in %d frames sent, %d dropped for backlog",
                            stats.seconds, stats.sent, stats.dropped))
        }
        stats = Stats()
    }
}
