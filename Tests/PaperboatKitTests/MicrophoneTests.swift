import AVFoundation
import XCTest
@testable import PaperboatKit

final class MicrophoneStateTests: XCTestCase {
    func testStateRoundTripsInAHostMessage() throws {
        for state in [MicrophoneState(device: "BlackHole 2ch", recording: ["语音备忘录", "微信"]),
                      MicrophoneState(device: nil, recording: [])] {
            let data = try JSONEncoder().encode(HostMessage.microphone(state))
            guard case .microphone(let decoded) = try JSONDecoder().decode(HostMessage.self, from: data) else {
                return XCTFail("wrong case")
            }
            XCTAssertEqual(decoded, state)
        }
    }

    func testInUseNeedsADeviceAndARecorder() {
        XCTAssertTrue(MicrophoneState(device: "BlackHole 2ch", recording: ["微信"]).inUse)
        XCTAssertFalse(MicrophoneState(device: "BlackHole 2ch", recording: []).inUse)
        XCTAssertFalse(MicrophoneState(device: nil, recording: ["微信"]).inUse)
    }

    func testVersionFiveIsServedAndOlderClientsStill() {
        XCTAssertGreaterThanOrEqual(Paperboat.protocolVersion, Paperboat.microphoneVersion)
        XCTAssertEqual(Paperboat.oldestClientVersion, 3)
        XCTAssertTrue((Paperboat.oldestClientVersion...Paperboat.protocolVersion).contains(Paperboat.microphoneVersion))
    }
}

final class LoopbackDeviceTests: XCTestCase {
    private let speakers = AudioDeviceSummary(id: 90, uid: "BuiltInSpeakerDevice", name: "Mac mini Speakers",
                                              inputChannels: 0, outputChannels: 2, isVirtual: false)
    private let blackHole2 = AudioDeviceSummary(id: 58, uid: "BlackHole2ch_UID", name: "BlackHole 2ch",
                                                inputChannels: 2, outputChannels: 2, isVirtual: true)
    private let blackHole16 = AudioDeviceSummary(id: 59, uid: "BlackHole16ch_UID", name: "BlackHole 16ch",
                                                 inputChannels: 16, outputChannels: 16, isVirtual: true)
    private let loopback = AudioDeviceSummary(id: 70, uid: "Loopback_UID", name: "Loopback Audio",
                                              inputChannels: 2, outputChannels: 2, isVirtual: true)

    func testTheTwoChannelBlackHoleIsPicked() {
        XCTAssertEqual(LoopbackDevice.pick(from: [speakers, blackHole16, blackHole2, loopback])?.id, 58)
        XCTAssertEqual(LoopbackDevice.pick(from: [speakers, blackHole16])?.id, 59)
    }

    func testNoBlackHoleMeansNone() {
        XCTAssertNil(LoopbackDevice.pick(from: [speakers, loopback]))
        // Named like one, but hardware, or only one way.
        var hardware = blackHole2
        hardware.isVirtual = false
        var outputOnly = blackHole2
        outputOnly.inputChannels = 0
        XCTAssertNil(LoopbackDevice.pick(from: [hardware, outputOnly]))
    }

    func testANamedDeviceWinsAndIsTheOnlyChoice() {
        XCTAssertEqual(LoopbackDevice.pick(from: [blackHole2, loopback], preferred: "Loopback Audio")?.id, 70)
        XCTAssertEqual(LoopbackDevice.pick(from: [blackHole2, loopback], preferred: "Loopback")?.id, 70)
        XCTAssertEqual(LoopbackDevice.pick(from: [blackHole2, loopback], preferred: "Loopback_UID")?.id, 70)
        XCTAssertNil(LoopbackDevice.pick(from: [blackHole2], preferred: "Loopback"))
        // An empty name is no name.
        XCTAssertEqual(LoopbackDevice.pick(from: [blackHole2], preferred: " ")?.id, 58)
    }

    func testRecordersAreOthersWithTheDeviceOpenForInputAndRunning() {
        let processes = [
            // Recording from it.
            AudioProcessSummary(pid: 10, bundleID: "com.apple.VoiceMemos", runningInput: true, inputDevices: [58]),
            // The host itself, which plays into it.
            AudioProcessSummary(pid: 20, bundleID: "com.whyeung.ferry.host", runningInput: true, inputDevices: [58],
                                runningOutput: true, outputDevices: [58]),
            // Has it open as an input, records nothing (as a player that
            // opens the device both ways does).
            AudioProcessSummary(pid: 30, bundleID: nil, runningInput: false, inputDevices: [58],
                                runningOutput: true, outputDevices: [58]),
            // Recording, from another device.
            AudioProcessSummary(pid: 40, bundleID: "us.zoom.xos", runningInput: true, inputDevices: [100]),
        ]
        XCTAssertEqual(LoopbackDevice.recorders(of: 58, among: processes, excluding: 20).map(\.pid), [10])
        XCTAssertEqual(LoopbackDevice.recorders(of: 100, among: processes, excluding: 20).map(\.pid), [40])
    }
}

final class MicrophonePlanTests: XCTestCase {
    private let recording = MicrophoneState(device: "BlackHole 2ch", recording: ["微信"])
    private let idle = MicrophoneState(device: "BlackHole 2ch", recording: [])
    private let none = MicrophoneState(device: nil, recording: [])

    func testOpenOnlyWhileAnAppRecordsTheSettingIsOnAndAccessIsGranted() {
        XCTAssertEqual(MicrophonePlan.decide(host: recording, enabled: true, access: .granted), .open)
        XCTAssertEqual(MicrophonePlan.decide(host: idle, enabled: true, access: .granted), .closed)
        XCTAssertEqual(MicrophonePlan.decide(host: none, enabled: true, access: .granted), .closed)
        XCTAssertEqual(MicrophonePlan.decide(host: nil, enabled: true, access: .granted), .closed)
        XCTAssertEqual(MicrophonePlan.decide(host: recording, enabled: false, access: .granted), .closed)
    }

    func testTheSystemIsAskedOnlyWhenAnAppWantsIt() {
        XCTAssertEqual(MicrophonePlan.decide(host: recording, enabled: true, access: .undetermined), .ask)
        XCTAssertEqual(MicrophonePlan.decide(host: idle, enabled: true, access: .undetermined), .closed)
        XCTAssertEqual(MicrophonePlan.decide(host: recording, enabled: false, access: .undetermined), .closed)
    }

    func testDeniedIsSaidOnlyWhenAnAppWantsIt() {
        XCTAssertEqual(MicrophonePlan.decide(host: recording, enabled: true, access: .denied), .blocked)
        XCTAssertEqual(MicrophonePlan.decide(host: idle, enabled: true, access: .denied), .closed)
        XCTAssertEqual(MicrophonePlan.decide(host: recording, enabled: false, access: .denied), .closed)
    }
}

final class MicrophoneConversionTests: XCTestCase {
    private func int16s(_ data: Data) -> [Int16] {
        stride(from: 0, to: data.count, by: 2).map { offset in
            Int16(littleEndian: data.withUnsafeBytes { $0.loadUnaligned(fromByteOffset: offset, as: Int16.self) })
        }
    }

    func testPiecesAreEqualAndTheRestWaits() {
        var cutter = PieceCutter(frames: 4)
        XCTAssertEqual(cutter.add([0.5, 0.5, 0.5]).count, 0)
        let pieces = cutter.add([0.5, -0.5, -0.5, -0.5, -0.5, 0, 0])
        XCTAssertEqual(pieces.map(int16s), [[16384, 16384, 16384, 16384], [-16384, -16384, -16384, -16384]])
        // Two samples wait; a reset drops them.
        cutter.reset()
        XCTAssertEqual(cutter.add([1, 1, 1]).count, 0)
        XCTAssertEqual(cutter.add([1]).map(int16s), [[32767, 32767, 32767, 32767]])
    }

    func testTwentyMillisecondPiecesAtFortyEightKilohertz() {
        var cutter = PieceCutter()
        let pieces = cutter.add([Float](repeating: 0, count: 48000))
        XCTAssertEqual(pieces.count, 50)
        XCTAssertEqual(pieces.first?.count, MicrophoneFormat.pieceFrames * 2)
    }

    func testToneHasItsPitchAndLevelAcrossCalls() {
        var tone = ToneGenerator(frequency: 440, amplitude: 0.05)
        var meter = AudioMeter()
        for _ in 0..<100 {
            let piece = tone.next(480).withUnsafeBufferPointer { PCM.s16(from: [$0], channels: 1) }!
            meter.add(s16: piece, channels: 1, sampleRate: 48000)
        }
        XCTAssertEqual(meter.frequency, 440, accuracy: 2)
        // A sine's level is its amplitude over √2.
        XCTAssertEqual(meter.rms, 0.05 / 2.0.squareRoot(), accuracy: 0.002)
    }

    /// A 1 kHz tone at 44.1 kHz in two channels, as a microphone might give it.
    private func buffer(rate: Double, interleaved: Bool, seconds: Double) -> AVAudioPCMBuffer {
        let format = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: rate, channels: 2, interleaved: interleaved)!
        let frames = AVAudioFrameCount(rate * seconds)
        let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: frames)!
        buffer.frameLength = frames
        let data = buffer.floatChannelData!
        for index in 0..<Int(frames) {
            let value = Float(0.25 * sin(2 * Double.pi * 1000 * Double(index) / rate))
            if interleaved {
                data[0][index * 2] = value
                data[0][index * 2 + 1] = 0
            } else {
                data[0][index] = value
                data[1][index] = 0
            }
        }
        return buffer
    }

    func testAnyRateBecomesFortyEightKilohertzMonoOfTheFirstChannel() {
        for interleaved in [false, true] {
            let resampler = MonoResampler()
            var samples: [Float] = []
            // In pieces, as a tap delivers them; the converter keeps its state.
            for _ in 0..<10 {
                samples += resampler.convert(buffer(rate: 44100, interleaved: interleaved, seconds: 0.1)) ?? []
            }
            XCTAssertEqual(Double(samples.count), 48000, accuracy: 200, "interleaved \(interleaved)")
            var meter = AudioMeter()
            var cutter = PieceCutter()
            for piece in cutter.add(samples) { meter.add(s16: piece, channels: 1, sampleRate: 48000) }
            XCTAssertEqual(meter.frequency, 1000, accuracy: 5, "interleaved \(interleaved)")
            XCTAssertEqual(meter.rms, 0.25 / 2.0.squareRoot(), accuracy: 0.01, "interleaved \(interleaved)")
        }
    }

    func testFortyEightKilohertzPassesUnchanged() {
        let source = buffer(rate: 48000, interleaved: false, seconds: 0.02)
        let samples = MonoResampler().convert(source)
        XCTAssertEqual(samples?.count, 960)
        XCTAssertEqual(samples?[10], source.floatChannelData![0][10])
    }

    func testThePlayerMeasuresAnyRateAndChannelCount() {
        let player = AudioPlayer(muted: true, name: "test")
        var tone = ToneGenerator(frequency: 300, amplitude: 0.1, sampleRate: 16000)
        for seq in 1...50 {
            let piece = tone.next(320).withUnsafeBufferPointer { PCM.s16(from: [$0], channels: 1) }!
            player.receive(AudioFrameHeader(seq: UInt32(seq), captureTime: 0, sampleRate: 16000, channels: 1,
                                            codec: .pcm16), piece)
        }
        let summary = player.summary
        XCTAssertEqual(summary["frames"] as? Int, 50)
        XCTAssertEqual(summary["sampleRate"] as? Int, 16000)
        XCTAssertEqual(summary["channels"] as? Int, 1)
        XCTAssertEqual(summary["frequency"] as? Double ?? 0, 300, accuracy: 3)
    }
}

/// Opens this Mac's audio output, at level 0: only with
/// PAPERBOAT_AUDIO_OUTPUT_TESTS=1 in the environment.
final class AudioOutputTests: XCTestCase {
    override func setUpWithError() throws {
        try XCTSkipUnless(ProcessInfo.processInfo.environment["PAPERBOAT_AUDIO_OUTPUT_TESTS"] == "1",
                          "opens the audio output; set PAPERBOAT_AUDIO_OUTPUT_TESTS=1")
    }

    private func feed(_ player: AudioPlayer, seconds: Double) {
        var tone = ToneGenerator(frequency: 440, amplitude: 0.05)
        let start = Date()
        var sent = 0
        while Date().timeIntervalSince(start) < seconds {
            while Double(sent) * 0.02 <= Date().timeIntervalSince(start) {
                sent += 1
                let piece = tone.next(960).withUnsafeBufferPointer { PCM.s16(from: [$0], channels: 1) }!
                player.receive(AudioFrameHeader(seq: UInt32(sent), captureTime: 0, sampleRate: 48000, channels: 1,
                                                codec: .pcm16), piece)
            }
            Thread.sleep(forTimeInterval: 0.005)
        }
    }

    /// As while the microphone is open: the remote sound moves into the
    /// microphone's engine, and back out when it closes.
    func testPlayingThroughABorrowedEngineAndBack() throws {
        let player = AudioPlayer(muted: false, volume: 0, name: "test")
        feed(player, seconds: 0.5)
        XCTAssertEqual(player.summary["engineRunning"] as? Bool, true)

        let borrowed = AVAudioEngine()
        _ = borrowed.mainMixerNode
        try borrowed.start()
        let nodes = borrowed.attachedNodes.count
        player.playThrough(borrowed)
        feed(player, seconds: 0.6)
        let through = player.summary
        XCTAssertEqual(through["engineRunning"] as? Bool, true)
        XCTAssertGreaterThan(through["playedSeconds"] as? Double ?? 0, 0.2)
        XCTAssertEqual(borrowed.attachedNodes.count, nodes + 1, "the player has joined")

        player.playThrough(nil)
        XCTAssertEqual(borrowed.attachedNodes.count, nodes, "the player has left")
        borrowed.stop()
        feed(player, seconds: 1.2)
        XCTAssertEqual(player.summary["engineRunning"] as? Bool, true, "its own engine again")
    }
}
