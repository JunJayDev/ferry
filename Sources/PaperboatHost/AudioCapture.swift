import AppKit
import CoreAudio
import CoreMedia
import PaperboatKit
import PaperboatPrivate
import ScreenCaptureKit

/// Captures the sound of the apps that have windows on the stage and sends it
/// to the client.
///
/// A stream of its own, apart from the picture's: its filter names apps and
/// changes as windows come and go, which the picture's must not. ScreenCaptureKit
/// insists on a picture even here, so it gets the smallest and slowest one.
///
/// The stream runs only while one of those apps plays, and a few seconds
/// after (`AppSound`, `SoundGate`): macOS counts it as recording, and tools
/// that react to recording would take Paperboat for a call the whole time windows
/// are over.
///
/// The sound still plays on the host's own output as well. Silencing it there
/// needs a Core Audio process tap, which this does not do.
final class AudioCapture: NSObject, SCStreamOutput, SCStreamDelegate {
    private let displayID: CGDirectDisplayID
    private let connection: PaperboatConnection
    private let queue = DispatchQueue(label: "paperboat.audio", qos: .userInteractive)
    /// Asks Core Audio which processes play. The audio server can keep a call
    /// waiting, and `queue` carries the sound itself.
    private let server = DispatchQueue(label: "paperboat.audio.server", qos: .userInitiated)

    // All below: `queue` only.
    private var stream: SCStream?
    /// The processes whose apps' sound is wanted, and those the stream was
    /// last set up for.
    private var wanted: Set<pid_t> = []
    private var applied: Set<pid_t> = []
    /// Whether one of the wanted apps plays, or did a moment ago.
    private var gate = SoundGate()
    private var open = false
    /// A ScreenCaptureKit call is under way. Calls finish later, and the next
    /// one waits for it rather than overlap.
    private var busy = false
    private var stopped = false
    /// Waiting for `stop` to be over.
    private var stopWaiters: [() -> Void] = []
    private var seq: UInt32 = 0
    private var formatReported = false
    /// How long the sound has been pure silence, in seconds.
    private var silence = 0.0

    // `server` only.
    private var watch: AudioPropertyWatch?
    private var watchedProcesses: Set<AudioObjectID> = []
    private var timer: DispatchSourceTimer?
    private var lookPending = false
    private var looking: Set<pid_t> = []

    /// ScreenCaptureKit delivers silence as readily as sound, all the time.
    /// After this much of it nothing is sent until there is sound again: it
    /// would cost the link 1.5 Mbit/s and keep the client's output open for
    /// nothing.
    private static let silenceSent = 0.3

    /// Sound is dropped rather than queued once this much waits to be sent:
    /// late sound is worth nothing, and it must not hold up the picture.
    private static let backlogLimit = 1_000_000

    /// `stop` gives up waiting for ScreenCaptureKit after this long.
    private static let stopWait = 2.0

    private var stats = Stats()
    private struct Stats {
        var sent = 0, dropped = 0
        var seconds = 0.0
        var since = uptime()
    }

    init(displayID: CGDirectDisplayID, connection: PaperboatConnection) {
        self.displayID = displayID
        self.connection = connection
    }

    /// Capture the sound of these processes' apps while they play. None
    /// stops the stream.
    func setApps(pids: Set<pid_t>) {
        queue.async {
            guard !self.stopped, pids != self.wanted else { return }
            self.wanted = pids
            self.listen(for: pids)
            if pids.isEmpty {
                self.gate = SoundGate()
                self.open = false
            }
            self.reconcile()
        }
    }

    /// For good: later `setApps` calls are ignored. `completion` runs on the
    /// main queue once the stream has stopped, also one still starting: a
    /// process that quits before leaves replayd recording for nobody, for
    /// as long as it runs (seen 2026-11-26).
    func stop(completion: @escaping () -> Void = {}) {
        queue.async {
            self.stopped = true
            self.wanted = []
            self.listen(for: [])
            self.stopWaiters.append(completion)
            self.reconcile()
            self.checkStopped()
        }
        queue.asyncAfter(deadline: .now() + Self.stopWait) {
            guard !self.stopWaiters.isEmpty else { return }
            Log.error("audio: the stream has not stopped after \(Self.stopWait) s; going on")
            self.callStopWaiters()
        }
    }

    private func checkStopped() {
        if stopped, !busy, stream == nil { callStopWaiters() }
    }

    private func callStopWaiters() {
        let waiters = stopWaiters
        stopWaiters = []
        waiters.forEach { DispatchQueue.main.async(execute: $0) }
    }

    /// What the stream should capture now.
    private var target: Set<pid_t> {
        stopped || !open ? [] : wanted
    }

    /// Takes the stream one step toward `target`.
    private func reconcile() {
        guard !busy, target != applied else { return }
        busy = true
        let target = self.target
        guard !target.isEmpty else { return shutDown(target) }
        SCShareableContent.getExcludingDesktopWindows(false, onScreenWindowsOnly: false) { content, error in
            self.queue.async { self.apply(target, content: content, error: error) }
        }
    }

    // MARK: Who plays

    /// Watches whether these apps play, until called with none.
    private func listen(for apps: Set<pid_t>) {
        server.async {
            self.looking = apps
            guard !apps.isEmpty else {
                self.watch?.stop()
                self.watch = nil
                self.watchedProcesses = []
                self.timer?.cancel()
                self.timer = nil
                return
            }
            if self.watch == nil {
                let watch = AudioPropertyWatch(queue: self.server) { [weak self] in self?.scheduleLook() }
                watch.watch(AudioDevices.system, kAudioHardwarePropertyProcessObjectList)
                self.watch = watch
                // For the gate to close, and in case a change goes unannounced.
                let timer = DispatchSource.makeTimerSource(queue: self.server)
                timer.schedule(deadline: .now() + 1, repeating: 1)
                timer.setEventHandler { [weak self] in self?.look() }
                timer.resume()
                self.timer = timer
            }
            self.look()
        }
    }

    /// `server`. Changes come in bursts: one look after the burst.
    private func scheduleLook() {
        guard !lookPending else { return }
        lookPending = true
        server.asyncAfter(deadline: .now() + 0.03) { [weak self] in
            self?.lookPending = false
            self?.look()
        }
    }

    /// `server`.
    private func look() {
        let apps = looking
        guard !apps.isEmpty, let watch else { return }
        let objects = Set(AudioDevices.processObjects())
        watch.forget(watchedProcesses.subtracting(objects))
        for object in objects.subtracting(watchedProcesses) {
            watch.watch(object, kAudioProcessPropertyIsRunningOutput)
        }
        watchedProcesses = objects
        let own = getpid()
        let processes = AudioDevices.processes().filter { $0.pid != own }
        let playing = AppSound.playing(apps, among: processes, responsible: PaperboatResponsiblePID)
        queue.async { self.heard(playing, from: apps) }
    }

    private func heard(_ playing: Set<pid_t>, from apps: Set<pid_t>) {
        guard !stopped, apps == wanted else { return }
        let nowOpen = gate.update(playing: !playing.isEmpty, now: uptime())
        guard nowOpen != open else { return }
        open = nowOpen
        if nowOpen {
            let names = playing.map { NSRunningApplication(processIdentifier: $0)?.localizedName ?? "pid \($0)" }
            Log.info("audio: \(names.sorted().joined(separator: ", ")) playing")
        } else {
            Log.info("audio: the stage's apps have been quiet for \(Int(gate.hold)) s")
        }
        reconcile()
    }

    // MARK: The stream

    private func finished(_ target: Set<pid_t>) {
        applied = target
        busy = false
        reconcile()
        checkStopped()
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
        // What is wanted changed while the list was fetched: go for that.
        guard target == self.target else {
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
            // Started again when the apps, or whether they play, change.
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
