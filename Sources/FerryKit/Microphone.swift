import AVFoundation
import Foundation

// The client's microphone, heard by the host's apps.
//
// The host has no microphone of its own (a Mac mini has none). It plays what
// the client records into a loopback device, a virtual device whose input
// gives back what is played to its output, and apps on the host record from
// that device's input. The host tells the client which apps are recording
// from it; the client records only while some app is, so that its
// microphone, and the system's indicator for it, are on only then.
//
// What is decided here is plain code, kept apart from Core Audio and
// AVFoundation so that it can be tested.

// MARK: - Host: which device, and who records from it

/// What the host knows about one audio device.
public struct AudioDeviceSummary: Equatable {
    public var id: UInt32
    /// Stable across restarts, unlike `id`.
    public var uid: String
    public var name: String
    public var inputChannels: Int
    public var outputChannels: Int
    /// Made by a driver in software, not a piece of hardware.
    public var isVirtual: Bool

    public init(id: UInt32, uid: String, name: String, inputChannels: Int, outputChannels: Int, isVirtual: Bool) {
        self.id = id
        self.uid = uid
        self.name = name
        self.inputChannels = inputChannels
        self.outputChannels = outputChannels
        self.isVirtual = isVirtual
    }
}

/// What the host knows about one process that uses audio.
public struct AudioProcessSummary: Equatable {
    public var pid: Int32
    public var bundleID: String?
    /// Recording from some device right now.
    public var runningInput: Bool
    /// The devices it records from (`AudioDeviceSummary.id`).
    public var inputDevices: [UInt32]
    /// Playing to some device right now, and the devices it plays to.
    public var runningOutput: Bool
    public var outputDevices: [UInt32]

    public init(pid: Int32, bundleID: String?, runningInput: Bool, inputDevices: [UInt32],
                runningOutput: Bool = false, outputDevices: [UInt32] = []) {
        self.pid = pid
        self.bundleID = bundleID
        self.runningInput = runningInput
        self.inputDevices = inputDevices
        self.runningOutput = runningOutput
        self.outputDevices = outputDevices
    }
}

public enum LoopbackDevice {
    /// The name the device's name starts with when the user has named none.
    public static let defaultNamePrefix = "BlackHole"

    /// The device the host plays the client's microphone into: one with an
    /// input and an output, named `preferred` (exactly, else by its start)
    /// when the user named one, otherwise a virtual one whose name starts
    /// with "BlackHole". Of several, the one with the fewest channels: the
    /// two-channel BlackHole rather than the sixteen-channel one.
    public static func pick(from devices: [AudioDeviceSummary], preferred: String? = nil) -> AudioDeviceSummary? {
        let both = devices.filter { $0.inputChannels > 0 && $0.outputChannels > 0 }
        let fewest = { (a: AudioDeviceSummary, b: AudioDeviceSummary) in
            (a.inputChannels, a.name) < (b.inputChannels, b.name)
        }
        if let preferred = preferred?.trimmingCharacters(in: .whitespaces), !preferred.isEmpty {
            if let exact = both.first(where: { $0.name == preferred || $0.uid == preferred }) { return exact }
            return both.filter { $0.name.hasPrefix(preferred) }.min(by: fewest)
        }
        return both.filter { $0.isVirtual && $0.name.hasPrefix(defaultNamePrefix) }.min(by: fewest)
    }

    /// The processes recording from `device` right now, other than the one
    /// asking: the host plays into the device and must not count itself.
    public static func recorders(of device: UInt32, among processes: [AudioProcessSummary],
                                 excluding own: Int32) -> [AudioProcessSummary] {
        processes.filter { $0.pid != own && $0.runningInput && $0.inputDevices.contains(device) }
    }
}

// MARK: - Client: when to record

/// Whether this device may record, as the system answers.
public enum MicrophoneAccess: Equatable {
    case undetermined, granted, denied
}

/// What the client does with its microphone.
public enum MicrophonePlan: Equatable {
    /// Closed: no app on the host records, or the user turned it off.
    case closed
    /// Ask the system for access, which shows its question.
    case ask
    /// An app on the host wants the microphone, but this device may not
    /// record. Said in the interface, with the way to allow it.
    case blocked
    /// Record and send.
    case open

    /// Open only while the host has a virtual microphone that some app
    /// records from, the user has not turned it off, and the system allows
    /// it; otherwise closed, so that the system's indicator is on only while
    /// an app on the other end really listens.
    public static func decide(host: MicrophoneState?, enabled: Bool, access: MicrophoneAccess) -> MicrophonePlan {
        guard enabled, let host, host.inUse else { return .closed }
        switch access {
        case .undetermined: return .ask
        case .denied: return .blocked
        case .granted: return .open
        }
    }
}

// MARK: - Client: what is sent

/// The shape of the microphone's sound on the wire: 48 kHz, one channel,
/// in pieces of 20 ms.
public enum MicrophoneFormat {
    public static let sampleRate = 48000.0
    public static let channels = 1
    public static let pieceFrames = 960
}

/// Cuts a stream of mono samples into 16-bit pieces of equal length. What is
/// left over waits for the next samples.
public struct PieceCutter {
    public let frames: Int
    private var pending: [Float] = []

    public init(frames: Int = MicrophoneFormat.pieceFrames) {
        self.frames = frames
        pending.reserveCapacity(frames * 2)
    }

    public mutating func add(_ samples: UnsafeBufferPointer<Float>) -> [Data] {
        pending.append(contentsOf: samples)
        var pieces: [Data] = []
        var start = 0
        while pending.count - start >= frames {
            let piece = pending[start..<start + frames].withUnsafeBufferPointer { PCM.s16(from: [$0], channels: 1) }
            if let piece { pieces.append(piece) }
            start += frames
        }
        pending.removeFirst(start)
        return pieces
    }

    public mutating func add(_ samples: [Float]) -> [Data] {
        samples.withUnsafeBufferPointer { add($0) }
    }

    public mutating func reset() {
        pending.removeAll(keepingCapacity: true)
    }
}

/// A sine wave, continued across calls. Stands in for the microphone in tests.
public struct ToneGenerator {
    public let frequency: Double
    public let amplitude: Double
    public let sampleRate: Double
    private var phase = 0.0

    public init(frequency: Double, amplitude: Double = 0.05, sampleRate: Double = MicrophoneFormat.sampleRate) {
        self.frequency = frequency
        self.amplitude = amplitude
        self.sampleRate = sampleRate
    }

    public mutating func next(_ frames: Int) -> [Float] {
        let step = 2 * Double.pi * frequency / sampleRate
        var samples = [Float](repeating: 0, count: frames)
        for index in 0..<frames {
            samples[index] = Float(amplitude * sin(phase))
            phase += step
            if phase > 2 * Double.pi { phase -= 2 * Double.pi }
        }
        return samples
    }
}

/// Turns what a microphone delivers, at whatever rate and with however many
/// channels, into 48 kHz mono. Only the first channel is kept: with voice
/// processing on, that is the cleaned-up voice.
public final class MonoResampler {
    private let output = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: MicrophoneFormat.sampleRate,
                                       channels: 1, interleaved: false)!
    private var converter: AVAudioConverter?
    private var inputRate = 0.0

    public init() {}

    /// The samples of `buffer`, or nil for a buffer this cannot read.
    public func convert(_ buffer: AVAudioPCMBuffer) -> [Float]? {
        guard let channels = buffer.floatChannelData, buffer.format.channelCount > 0 else { return nil }
        let frames = Int(buffer.frameLength)
        let first = channels[0]
        let stride = buffer.format.isInterleaved ? Int(buffer.format.channelCount) : 1
        let rate = buffer.format.sampleRate
        var mono = [Float](repeating: 0, count: frames)
        for index in 0..<frames { mono[index] = first[index * stride] }
        guard rate != MicrophoneFormat.sampleRate else { return mono }
        return resample(mono, from: rate)
    }

    /// Mono samples at `rate` to 48 kHz.
    public func resample(_ samples: [Float], from rate: Double) -> [Float]? {
        guard rate > 0 else { return nil }
        if converter == nil || rate != inputRate {
            guard let format = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: rate, channels: 1,
                                             interleaved: false) else { return nil }
            converter = AVAudioConverter(from: format, to: output)
            inputRate = rate
        }
        guard let converter, !samples.isEmpty,
              let input = AVAudioPCMBuffer(pcmFormat: converter.inputFormat, frameCapacity: AVAudioFrameCount(samples.count))
        else { return samples.isEmpty ? [] : nil }
        input.frameLength = AVAudioFrameCount(samples.count)
        samples.withUnsafeBufferPointer { input.floatChannelData![0].update(from: $0.baseAddress!, count: samples.count) }
        // Room for what the converter held back from the last call as well.
        let capacity = AVAudioFrameCount(Double(samples.count) * MicrophoneFormat.sampleRate / rate) + 64
        guard let result = AVAudioPCMBuffer(pcmFormat: output, frameCapacity: capacity) else { return nil }
        var given = false
        var error: NSError?
        let status = converter.convert(to: result, error: &error) { _, state in
            if given {
                // More next time; the converter keeps its filter state.
                state.pointee = .noDataNow
                return nil
            }
            given = true
            state.pointee = .haveData
            return input
        }
        guard status != .error, let data = result.floatChannelData else { return nil }
        return Array(UnsafeBufferPointer(start: data[0], count: Int(result.frameLength)))
    }
}
