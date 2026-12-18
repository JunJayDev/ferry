import XCTest
@testable import PaperboatKit

final class AudioWireTests: XCTestCase {
    func testHeaderRoundTrip() {
        let header = AudioFrameHeader(seq: 4_000_000_001, captureTime: 123_456_789_012, sampleRate: 48000,
                                      channels: 2, codec: .pcm16)
        let samples = Data([1, 2, 3, 4, 5, 6, 7, 8])
        let encoded = header.encoded(with: samples)
        XCTAssertEqual(encoded.count, AudioFrameHeader.size + samples.count)
        let decoded = AudioFrameHeader.decode(encoded)
        XCTAssertEqual(decoded?.0, header)
        XCTAssertEqual(decoded?.1, samples)
    }

    func testTruncatedHeaderAndUnknownCodecAreRejected() {
        let encoded = AudioFrameHeader(seq: 1, captureTime: 2, sampleRate: 48000, channels: 2, codec: .pcm16)
            .encoded(with: Data())
        XCTAssertNil(AudioFrameHeader.decode(encoded.prefix(AudioFrameHeader.size - 1)))
        var unknown = encoded
        unknown[AudioFrameHeader.size - 1] = 9
        XCTAssertNil(AudioFrameHeader.decode(unknown))
    }

    func testAudioMessageRoundTrip() throws {
        let data = try JSONEncoder().encode(ClientMessage.audio(enabled: false))
        guard case .audio(let enabled) = try JSONDecoder().decode(ClientMessage.self, from: data) else {
            return XCTFail("wrong case")
        }
        XCTAssertFalse(enabled)
    }
}

final class PCMTests: XCTestCase {
    private func int16s(_ data: Data) -> [Int16] {
        stride(from: 0, to: data.count, by: 2).map { offset in
            Int16(littleEndian: data.withUnsafeBytes { $0.loadUnaligned(fromByteOffset: offset, as: Int16.self) })
        }
    }

    func testNonInterleavedFloatsBecomeInterleavedS16() {
        let left: [Float] = [0, 0.5, 1, -1]
        let right: [Float] = [0.25, -0.5, 2, .nan]
        let data = left.withUnsafeBufferPointer { l in
            right.withUnsafeBufferPointer { r in PCM.s16(from: [l, r], channels: 2) }
        }
        // Out of range clips, NaN becomes silence.
        XCTAssertEqual(int16s(data!), [0, 8192, 16384, -16384, 32767, 32767, -32767, 0])
    }

    func testInterleavedFloatsKeepTheirOrder() {
        let samples: [Float] = [0.1, -0.1, 0.2, -0.2, 0.3, -0.3, 0.4]
        let data = samples.withUnsafeBufferPointer { PCM.s16(from: [$0], channels: 2) }
        // The odd sample at the end is not a whole frame.
        XCTAssertEqual(int16s(data!), [3277, -3277, 6553, -6553, 9830, -9830])
    }

    func testUnexpectedShapeIsRejected() {
        let samples: [Float] = [0, 0]
        let data = samples.withUnsafeBufferPointer { PCM.s16(from: [$0, $0, $0], channels: 2) }
        XCTAssertNil(data)
    }

    func testS16BackToFloats() {
        let source: [Float] = [0.5, -0.25, 1, -1]
        let encoded = source.withUnsafeBufferPointer { PCM.s16(from: [$0], channels: 2) }!
        XCTAssertEqual(PCM.frames(inS16: encoded, channels: 2), 2)
        var left = [Float](repeating: 9, count: 2), right = [Float](repeating: 9, count: 2)
        left.withUnsafeMutableBufferPointer { l in
            right.withUnsafeMutableBufferPointer { r in
                PCM.floats(fromS16: encoded, channels: 2, into: [l.baseAddress!, r.baseAddress!], frames: 2)
            }
        }
        for (got, want) in zip(left + right, [0.5, 1, -0.25, -1] as [Float]) {
            XCTAssertEqual(got, want, accuracy: 1.0 / 32767)
        }
    }

    func testMonoPlaysOnBothSides() {
        let encoded = ([0.5, -0.5] as [Float]).withUnsafeBufferPointer { PCM.s16(from: [$0], channels: 1) }!
        var left = [Float](repeating: 0, count: 2), right = [Float](repeating: 0, count: 2)
        left.withUnsafeMutableBufferPointer { l in
            right.withUnsafeMutableBufferPointer { r in
                PCM.floats(fromS16: encoded, channels: 1, into: [l.baseAddress!, r.baseAddress!], frames: 2)
            }
        }
        XCTAssertEqual(left, right)
        XCTAssertEqual(left[0], 0.5, accuracy: 1.0 / 32767)
    }
}

final class JitterBufferTests: XCTestCase {
    func testWaitsForTargetBeforePlaying() {
        var buffer = JitterBuffer<String>(target: 30, limit: 100)
        XCTAssertTrue(buffer.push("a", frames: 10).chunks.isEmpty)
        XCTAssertTrue(buffer.push("b", frames: 10).chunks.isEmpty)
        XCTAssertFalse(buffer.playing)
        let step = buffer.push("c", frames: 10)
        XCTAssertTrue(buffer.playing)
        XCTAssertFalse(step.flush)
        XCTAssertEqual(step.chunks, ["a", "b", "c"])
        // Once playing, each piece goes straight to the output.
        XCTAssertEqual(buffer.push("d", frames: 10).chunks, ["d"])
        XCTAssertEqual(buffer.queuedFrames, 40)
    }

    func testUnderrunBuffersAgain() {
        var buffer = JitterBuffer<String>(target: 20, limit: 100)
        _ = buffer.push("a", frames: 10)
        _ = buffer.push("b", frames: 10)
        buffer.played()
        XCTAssertTrue(buffer.playing)
        buffer.played()
        XCTAssertFalse(buffer.playing)
        XCTAssertEqual(buffer.underruns, 1)
        XCTAssertEqual(buffer.queuedFrames, 0)
        // A lone late piece waits for company instead of playing by itself.
        XCTAssertTrue(buffer.push("c", frames: 10).chunks.isEmpty)
        XCTAssertEqual(buffer.push("d", frames: 10).chunks, ["c", "d"])
        XCTAssertTrue(buffer.playing)
    }

    func testOverflowDropsTheOldestDownToTarget() {
        var buffer = JitterBuffer<Int>(target: 30, limit: 100)
        for chunk in 0..<10 {
            XCTAssertFalse(buffer.push(chunk, frames: 10).flush)
        }
        XCTAssertEqual(buffer.queuedFrames, 100)
        let step = buffer.push(10, frames: 10)
        XCTAssertTrue(step.flush)
        XCTAssertEqual(step.chunks, [8, 9, 10])
        XCTAssertEqual(buffer.queuedFrames, 30)
        XCTAssertEqual(buffer.droppedFrames, 80)
        XCTAssertTrue(buffer.playing)
        // What the output was handed again is what it reports as played.
        buffer.played()
        XCTAssertEqual(buffer.queuedFrames, 20)
    }

    func testResetForgetsEverything() {
        var buffer = JitterBuffer<Int>(target: 10, limit: 100)
        _ = buffer.push(1, frames: 10)
        buffer.reset()
        XCTAssertFalse(buffer.playing)
        XCTAssertEqual(buffer.queuedFrames, 0)
        XCTAssertTrue(buffer.push(2, frames: 5).chunks.isEmpty)
    }
}

final class AudioMeterTests: XCTestCase {
    /// `seconds` of a stereo sine, as the host sends it: 1024-frame pieces.
    private func tone(frequency: Double, amplitude: Double, seconds: Double, rate: Double = 48000) -> [Data] {
        let frames = Int(rate * seconds)
        let samples = (0..<frames).flatMap { index -> [Float] in
            let value = Float(amplitude * sin(2 * Double.pi * frequency * Double(index) / rate))
            return [value, value]
        }
        return stride(from: 0, to: samples.count, by: 2048).map { start in
            samples[start..<min(start + 2048, samples.count)].withUnsafeBufferPointer {
                PCM.s16(from: [$0], channels: 2)!
            }
        }
    }

    func testToneLevelAndPitch() {
        var meter = AudioMeter()
        let pieces = tone(frequency: 440, amplitude: 0.05, seconds: 2)
        for piece in pieces { meter.add(s16: piece, channels: 2, sampleRate: 48000) }
        XCTAssertEqual(meter.received, pieces.count)
        XCTAssertEqual(meter.seconds, 2, accuracy: 0.001)
        XCTAssertEqual(meter.rms, 0.05 / 2.0.squareRoot(), accuracy: 0.001)
        XCTAssertEqual(meter.frequency, 440, accuracy: 3)
    }

    func testPitchFollowsTheLastSecond() {
        var meter = AudioMeter()
        for piece in tone(frequency: 440, amplitude: 0.05, seconds: 1.5) + tone(frequency: 1000, amplitude: 0.05, seconds: 1.5) {
            meter.add(s16: piece, channels: 2, sampleRate: 48000)
        }
        XCTAssertEqual(meter.frequency, 1000, accuracy: 5)
    }

    func testSilenceHasNoPitch() {
        var meter = AudioMeter()
        meter.add(s16: Data(count: 4096), channels: 2, sampleRate: 48000)
        XCTAssertEqual(meter.rms, 0)
        XCTAssertEqual(meter.frequency, 0)
    }
}
