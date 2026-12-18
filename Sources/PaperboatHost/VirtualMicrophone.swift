import AppKit
import CoreAudio
import PaperboatKit
import PaperboatPrivate

/// The host's microphone: a loopback device that apps on this Mac record
/// from, and into which the host plays the client's microphone.
///
/// Watches which device that is, whether it is the default input, and which
/// processes record from it, and says so on every change. Everything that
/// asks Core Audio runs on a queue of its own: the audio server can keep a
/// call waiting, and neither the main queue nor a session's may wait (see
/// `PairingPrompt`). It needs no permission: listing processes and playing
/// to a device are open to every app.
final class VirtualMicrophone {
    struct Facts: Equatable {
        var device: AudioDeviceSummary?
        var isDefaultInput = false
        /// The apps recording from the device, by name.
        var recording: [String] = []

        var state: MicrophoneState { MicrophoneState(device: device?.name, recording: recording) }
    }

    /// `defaults write com.whyeung.ferry.host microphoneDevice "<name>"` names the
    /// device to use when it is not a BlackHole.
    static let deviceDefaultsKey = "microphoneDevice"

    private let queue = DispatchQueue(label: "paperboat.microphone", qos: .userInitiated)
    private let lock = NSLock()
    // Under `lock`: read from the main queue and the sessions' queues.
    private var published = Facts()
    private var player: AudioPlayer?
    private var playerDevice: String?
    private var dropReported = false

    // `queue` only.
    private var watch: AudioPropertyWatch?
    private var watchedProcesses: Set<AudioObjectID> = []
    private var rescanPending = false
    private var timer: DispatchSourceTimer?

    /// Called on the main queue after every change.
    var onChange: ((Facts) -> Void)?

    var facts: Facts {
        lock.lock(); defer { lock.unlock() }
        return published
    }

    func start() {
        queue.async { self.install() }
    }

    private func install() {
        let watch = AudioPropertyWatch(queue: queue) { [weak self] in self?.scheduleRescan() }
        watch.watch(AudioDevices.system, kAudioHardwarePropertyDevices)
        watch.watch(AudioDevices.system, kAudioHardwarePropertyDefaultInputDevice)
        watch.watch(AudioDevices.system, kAudioHardwarePropertyProcessObjectList)
        self.watch = watch
        // In case a change goes unannounced.
        let timer = DispatchSource.makeTimerSource(queue: queue)
        timer.schedule(deadline: .now() + 3, repeating: 3)
        timer.setEventHandler { [weak self] in self?.rescan() }
        timer.resume()
        self.timer = timer
        rescan()
    }

    /// A piece of the client's microphone. Any queue; never waits.
    func receive(_ header: AudioFrameHeader, _ samples: Data) {
        lock.lock()
        let player = self.player
        let report = player == nil && !dropReported
        if report { dropReported = true }
        lock.unlock()
        if report { Log.info("microphone: sound from the client, but this Mac has no virtual microphone") }
        player?.receive(header, samples)
    }

    /// Makes the device the system's default input. Only on the user's click.
    func makeDefaultInput() {
        queue.async {
            guard let device = self.facts.device else { return }
            let done = AudioDevices.makeDefaultInput(device.id)
            Log.info("microphone: \(device.name) \(done ? "is now" : "could not be made") the default input")
            self.rescan()
        }
    }

    private func scheduleRescan() {
        guard !rescanPending else { return }
        rescanPending = true
        // Changes come in bursts: one look after the burst.
        queue.asyncAfter(deadline: .now() + 0.1) { [weak self] in
            self?.rescanPending = false
            self?.rescan()
        }
    }

    private func rescan() {
        let preferred = UserDefaults.standard.string(forKey: Self.deviceDefaultsKey)
        let device = LoopbackDevice.pick(from: AudioDevices.all(), preferred: preferred)
        var facts = Facts(device: device)
        if let device {
            facts.isDefaultInput = AudioDevices.defaultInput == device.id
            let recorders = LoopbackDevice.recorders(of: device.id, among: AudioDevices.processes(),
                                                     excluding: getpid())
            facts.recording = Set(recorders.map { Self.appName(pid: $0.pid, bundleID: $0.bundleID) }).sorted()
        }
        watchProcesses()

        lock.lock()
        let changed = facts != published
        published = facts
        if device?.uid != playerDevice {
            player = device.map { AudioPlayer(name: "microphone", deviceUID: $0.uid) }
            playerDevice = device?.uid
            dropReported = false
        }
        lock.unlock()
        guard changed else { return }
        Log.info("microphone: " + Self.describe(facts))
        DispatchQueue.main.async { self.onChange?(facts) }
    }

    /// Each process's recording, and the devices it records from, are told
    /// apart from the list of processes.
    private func watchProcesses() {
        guard let watch else { return }
        let now = Set(AudioDevices.processObjects())
        watch.forget(watchedProcesses.subtracting(now))
        for object in now.subtracting(watchedProcesses) {
            watch.watch(object, kAudioProcessPropertyIsRunningInput)
            watch.watch(object, kAudioProcessPropertyDevices, scope: kAudioObjectPropertyScopeInput)
        }
        watchedProcesses = now
    }

    /// What the menu bar item says about it: one line, an explanation, and
    /// a button when the device is not the default input.
    struct MenuText: Equatable {
        var line: String
        var help: String
        var button: String?

        init(_ facts: Facts) {
            guard let device = facts.device else {
                line = L("没有虚拟麦克风：这台 Mac 上的 App 用不了对方 Mac 的麦克风", "No virtual microphone: apps on this Mac can't use the other Mac's microphone")
                help = L("装上 BlackHole（2 声道版，existential.audio/blackhole），这台 Mac 上的 App 就能用连过来的 Mac 的麦克风。", "Install BlackHole (2ch, existential.audio/blackhole) so apps on this Mac can use the connected Mac's microphone.")
                button = nil
                return
            }
            if facts.isDefaultInput {
                line = L("麦克风：\(device.name)，是默认输入", "Microphone: \(device.name), the default input")
                help = L("这台 Mac 上的 App 录音时，听到的是连过来的 Mac 的麦克风。", "Apps on this Mac that record hear the connected Mac's microphone.")
                button = nil
            } else {
                line = L("麦克风：\(device.name)，不是默认输入", "Microphone: \(device.name), not the default input")
                help = L("只有选了 \(device.name) 的 App 才听得到连过来的 Mac 的麦克风。设为默认输入后，所有 App 都默认用它。", "Only apps set to \(device.name) hear the connected Mac's microphone. As the default input, it's what every app uses unless set otherwise.")
                button = L("将 \(device.name) 设为默认输入", "Use \(device.name) as Default Input")
            }
        }
    }

    static func describe(_ facts: Facts) -> String {
        guard let device = facts.device else { return "none" }
        return "\(device.name)\(facts.isDefaultInput ? ", the default input" : ", not the default input"), "
            + (facts.recording.isEmpty ? "nobody recording" : "recording: \(facts.recording.joined(separator: ", "))")
    }

    /// What the user knows the process as: its app, also for a helper that
    /// records on an app's behalf (a browser's).
    static func appName(pid: Int32, bundleID: String?) -> String {
        if let app = NSRunningApplication(processIdentifier: pid), app.activationPolicy == .regular,
           let name = app.localizedName {
            return name
        }
        let responsible = PaperboatResponsiblePID(pid)
        if responsible != pid, let name = NSRunningApplication(processIdentifier: responsible)?.localizedName {
            return name
        }
        if let name = NSRunningApplication(processIdentifier: pid)?.localizedName { return name }
        var buffer = [CChar](repeating: 0, count: 256)
        if proc_name(pid, &buffer, UInt32(buffer.count)) > 0 {
            return String(decoding: buffer.prefix { $0 != 0 }.map { UInt8(bitPattern: $0) }, as: UTF8.self)
        }
        return bundleID ?? "pid \(pid)"
    }
}
