import AVFoundation
import PaperboatKit
#if os(macOS)
import CoreAudio
#endif

/// Records this device's microphone and sends it to the host, for the apps
/// there that record from the host's virtual microphone.
///
/// The microphone is open only while `MicrophonePlan` says so: an app on the
/// host records, the user has not turned it off, and the system allows it.
/// Otherwise it is closed, so the system's indicator is on only while an app
/// on the other end really listens. The first time an app there wants it and
/// the system has not been asked, it is asked then, when its question makes
/// sense.
///
/// It records from the system's default input and follows a change of it.
/// Voice processing cancels the echo of what this device plays, so the
/// remote apps' own sound coming out of the speakers is not sent back to
/// them. The canceller can only remove what plays through its own engine, so
/// while the microphone is open the remote sound plays through it
/// (`AudioPlayer.playThrough`); that also keeps it from being lowered, as
/// voice processing lowers every other sound.
///
/// On an iPhone or iPad the app must put its audio session into a category
/// that records before the plan can be `open`.
public final class MicrophoneSender {
    public enum Status: Equatable {
        case closed
        /// The system's question is on screen.
        case asking
        /// An app on the host wants the microphone; this device may not record.
        case denied
        case sending
        /// The microphone would not open.
        case failed(String)
    }

    /// Main queue: called whenever `status` changes.
    public var onStatus: ((Status) -> Void)?
    public private(set) var status: Status = .closed {
        didSet { if status != oldValue { onStatus?(status) } }
    }
    /// Plays the remote apps' sound; while recording with voice processing,
    /// it plays through the microphone's engine.
    public var remoteSound: AudioPlayer?

    /// With a frequency, a quiet sine of that pitch takes the place of the
    /// microphone, and the system is never asked. For tests.
    private let tone: Double?
    private let voiceProcessing: Bool
    /// The system's refusal, made up, for looking at what the app then says.
    private let deniedForTest: Bool
    private let queue = DispatchQueue(label: "paperboat.client.microphone", qos: .userInteractive)

    // Main queue.
    private var host: MicrophoneState?
    private var enabled = true
    private var asking = false

    private let lock = NSLock()
    /// Under `lock`: where the pieces go.
    private weak var session: RemoteSession?

    // `queue` only.
    private var engine: AVAudioEngine?
    private var observer: NSObjectProtocol?
    private var toneTimer: DispatchSourceTimer?
    private var open = false
    private var seq: UInt32 = 0
    private var meter = AudioMeter()
    private var sentSince: Double?
    private var openedAt: Double?
    private var closedAt: Double?
    #if os(macOS)
    private var inputWatch: AudioPropertyWatch?
    #endif

    public init(tone: Double? = nil, voiceProcessing: Bool = true, deniedForTest: Bool = false) {
        self.tone = tone
        self.voiceProcessing = voiceProcessing
        self.deniedForTest = deniedForTest
    }

    /// Main queue. Where the pieces go; nil while there is no connection.
    public func attach(_ session: RemoteSession?) {
        lock.lock()
        self.session = session
        lock.unlock()
    }

    /// Main queue. What the host last said, and the user's setting.
    public func update(host: MicrophoneState?, enabled: Bool) {
        self.host = host
        self.enabled = enabled
        evaluate()
    }

    private var access: MicrophoneAccess {
        if deniedForTest { return .denied }
        if tone != nil { return .granted }
        switch AVCaptureDevice.authorizationStatus(for: .audio) {
        case .authorized: return .granted
        case .notDetermined: return .undetermined
        default: return .denied
        }
    }

    /// Main queue.
    private func evaluate() {
        switch MicrophonePlan.decide(host: host, enabled: enabled, access: access) {
        case .closed:
            setOpen(false)
            status = .closed
        case .ask:
            setOpen(false)
            status = .asking
            guard !asking else { return }
            asking = true
            Log.info("microphone: asking the system for access")
            AVCaptureDevice.requestAccess(for: .audio) { granted in
                DispatchQueue.main.async {
                    Log.info("microphone: access \(granted ? "granted" : "refused")")
                    self.asking = false
                    self.evaluate()
                }
            }
        case .blocked:
            setOpen(false)
            status = .denied
        case .open:
            if status != .sending, !isFailed { status = .sending }
            setOpen(true)
        }
    }

    private var isFailed: Bool {
        if case .failed = status { return true }
        return false
    }

    /// Main queue.
    private func setOpen(_ wanted: Bool) {
        queue.async {
            guard wanted != self.open else { return }
            self.open = wanted
            wanted ? self.start() : self.stop()
        }
    }

    // MARK: Recording (queue)

    private func start() {
        openedAt = uptime()
        if let tone { return startTone(tone) }
        let engine = AVAudioEngine()
        let input = engine.inputNode
        var processing = false
        if voiceProcessing {
            do {
                try input.setVoiceProcessingEnabled(true)
                // The remote sound plays through this engine and is not
                // lowered; this is for every other app's.
                input.voiceProcessingOtherAudioDuckingConfiguration =
                    AVAudioVoiceProcessingOtherAudioDuckingConfiguration(enableAdvancedDucking: false, duckingLevel: .min)
                processing = true
            } catch {
                Log.error("microphone: no voice processing: \(error)")
            }
        }
        let format = input.outputFormat(forBus: 0)
        guard format.sampleRate > 0, format.channelCount > 0 else {
            return fail(L("这台 Mac 没有可用的麦克风。", "This Mac has no microphone available."))
        }
        let resampler = MonoResampler()
        var cutter = PieceCutter()
        // The tap runs on a thread of the engine's, one buffer after another.
        input.installTap(onBus: 0, bufferSize: 960, format: format) { [weak self] buffer, _ in
            guard let samples = resampler.convert(buffer) else { return }
            let pieces = cutter.add(samples)
            guard !pieces.isEmpty else { return }
            self?.queue.async { pieces.forEach { self?.send($0) } }
        }
        // Voice processing runs the output as well; the remote sound plays there.
        _ = engine.mainMixerNode
        engine.prepare()
        do {
            try engine.start()
        } catch {
            input.removeTap(onBus: 0)
            // The system's description is in English; it goes to the log.
            Log.error("mic: the engine would not start: \(error)")
            return fail(L("无法使用麦克风。", "Unable to use the microphone."))
        }
        self.engine = engine
        if processing { remoteSound?.playThrough(engine) }
        observer = NotificationCenter.default.addObserver(
            forName: .AVAudioEngineConfigurationChange, object: engine, queue: nil) { [weak self] _ in
            self?.queue.async { self?.restart("the audio devices changed") }
        }
        #if os(macOS)
        // A new default input does not always reach the engine by itself.
        let watch = AudioPropertyWatch(queue: queue) { [weak self] in self?.restart("the default input changed") }
        watch.watch(AudioDevices.system, kAudioHardwarePropertyDefaultInputDevice)
        inputWatch = watch
        #endif
        Log.info("microphone: recording at \(Int(format.sampleRate)) Hz, \(format.channelCount) channel(s), voice processing \(processing ? "on" : "off")")
    }

    private func startTone(_ frequency: Double) {
        var generator = ToneGenerator(frequency: frequency)
        let started = uptime()
        var made = 0
        let pieceSeconds = Double(MicrophoneFormat.pieceFrames) / MicrophoneFormat.sampleRate
        let timer = DispatchSource.makeTimerSource(queue: queue)
        timer.schedule(deadline: .now(), repeating: pieceSeconds)
        timer.setEventHandler { [weak self] in
            // As many pieces as a microphone would have recorded by now.
            while Double(made) * pieceSeconds <= uptime() - started {
                made += 1
                if let piece = generator.next(MicrophoneFormat.pieceFrames).withUnsafeBufferPointer({
                    PCM.s16(from: [$0], channels: 1)
                }) {
                    self?.send(piece)
                }
            }
        }
        timer.resume()
        toneTimer = timer
        Log.info("microphone: sending a \(Int(frequency)) Hz tone instead of the microphone")
    }

    private func stop() {
        closedAt = uptime()
        toneTimer?.cancel()
        toneTimer = nil
        #if os(macOS)
        inputWatch = nil
        #endif
        if let observer { NotificationCenter.default.removeObserver(observer) }
        observer = nil
        guard let engine else { return Log.info("microphone: closed") }
        // Off the engine before it stops.
        remoteSound?.playThrough(nil)
        engine.inputNode.removeTap(onBus: 0)
        engine.stop()
        self.engine = nil
        Log.info("microphone: closed")
    }

    private func restart(_ reason: String) {
        // Turning voice processing on reconfigures the devices by itself;
        // what that announces right after opening is not a change to follow.
        guard open, engine != nil, uptime() - (openedAt ?? 0) > 1 else { return }
        Log.info("microphone: \(reason); opening it again")
        stop()
        start()
    }

    private func fail(_ text: String) {
        Log.error("microphone: \(text)")
        DispatchQueue.main.async {
            guard self.status == .sending else { return }
            self.status = .failed(text)
        }
    }

    private func send(_ piece: Data) {
        guard open else { return }
        seq &+= 1
        let seconds = Double(PCM.frames(inS16: piece, channels: 1)) / MicrophoneFormat.sampleRate
        let header = AudioFrameHeader(seq: seq, captureTime: UInt64(max(uptime() - seconds, 0) * 1e9),
                                      sampleRate: UInt32(MicrophoneFormat.sampleRate),
                                      channels: UInt8(MicrophoneFormat.channels), codec: .pcm16)
        meter.add(s16: piece, channels: 1, sampleRate: MicrophoneFormat.sampleRate)
        lock.lock()
        let session = self.session
        lock.unlock()
        session?.sendAudio(header, piece)
    }

    /// For tests: what has been sent.
    public var summary: [String: Any] {
        let status = "\(self.status)"
        return queue.sync {
            var result: [String: Any] = [
                "status": status,
                "open": open,
                "pieces": meter.received,
                "seconds": meter.seconds,
                "rms": meter.rms,
                "frequency": meter.frequency,
                "tone": tone ?? 0,
            ]
            if let openedAt { result["sinceOpened"] = uptime() - openedAt }
            if let closedAt { result["sinceClosed"] = uptime() - closedAt }
            return result
        }
    }
}
