import Foundation

/// Precedes every piece of sound.
public struct AudioFrameHeader: Equatable {
    public enum Codec: UInt8 {
        /// Signed 16-bit little-endian samples, channels interleaved.
        case pcm16 = 0
    }

    public var seq: UInt32
    /// The sender's `uptime()` when the first sample was captured, in
    /// nanoseconds. From the host that is the clock of
    /// `VideoFrameHeader.captureTime`.
    public var captureTime: UInt64
    public var sampleRate: UInt32
    public var channels: UInt8
    public var codec: Codec

    public static let size = 18

    public init(seq: UInt32, captureTime: UInt64, sampleRate: UInt32, channels: UInt8, codec: Codec) {
        self.seq = seq
        self.captureTime = captureTime
        self.sampleRate = sampleRate
        self.channels = channels
        self.codec = codec
    }

    public func encoded(with samples: Data) -> Data {
        var w = ByteWriter()
        w.data.reserveCapacity(Self.size + samples.count)
        w.u32(seq)
        w.u64(captureTime)
        w.u32(sampleRate)
        w.u8(channels)
        w.u8(codec.rawValue)
        w.bytes(samples)
        return w.data
    }

    /// Nil for a codec this end does not know.
    public static func decode(_ data: Data) -> (AudioFrameHeader, Data)? {
        var r = ByteReader(data)
        guard let seq = r.u32(), let capture = r.u64(), let rate = r.u32(), let channels = r.u8(),
              let rawCodec = r.u8(), let codec = Codec(rawValue: rawCodec) else { return nil }
        return (AudioFrameHeader(seq: seq, captureTime: capture, sampleRate: rate, channels: channels,
                                 codec: codec), r.rest())
    }
}

/// Between the float samples both ends work with and the 16-bit samples that
/// travel. Uncompressed sound is about 1.5 Mbit/s, small next to the picture.
public enum PCM {
    /// Float samples to interleaved signed 16-bit little-endian. `planes` is
    /// either one buffer per channel, or a single buffer with the channels
    /// already interleaved. Nil for any other shape.
    public static func s16(from planes: [UnsafeBufferPointer<Float>], channels: Int) -> Data? {
        guard channels > 0, planes.count == 1 || planes.count == channels else { return nil }
        let interleaved = planes.count == 1
        let frames = interleaved ? planes[0].count / channels : planes.map(\.count).min() ?? 0
        var data = Data(count: frames * channels * 2)
        data.withUnsafeMutableBytes { raw in
            let out = raw.bindMemory(to: Int16.self)
            if interleaved {
                for i in 0..<frames * channels { out[i] = sample(planes[0][i]) }
            } else {
                for (channel, plane) in planes.enumerated() {
                    for frame in 0..<frames { out[frame * channels + channel] = sample(plane[frame]) }
                }
            }
        }
        return data
    }

    @inline(__always)
    private static func sample(_ value: Float) -> Int16 {
        // Clipped first: converting an out-of-range or NaN float traps.
        let clipped = value.isNaN ? 0 : max(-1, min(1, value))
        return Int16((clipped * 32767).rounded()).littleEndian
    }

    /// Whole frames in interleaved 16-bit samples of `channels` channels.
    public static func frames(inS16 data: Data, channels: Int) -> Int {
        channels > 0 ? data.count / (2 * channels) : 0
    }

    /// Interleaved 16-bit samples to one float buffer per output channel, each
    /// with room for `frames`. An output channel the input lacks gets the
    /// input's last channel, so mono plays on both sides.
    public static func floats(fromS16 data: Data, channels: Int, into planes: [UnsafeMutablePointer<Float>],
                              frames: Int) {
        guard channels > 0 else { return }
        let frames = min(frames, Self.frames(inS16: data, channels: channels))
        data.withUnsafeBytes { raw in
            for (output, plane) in planes.enumerated() {
                let channel = min(output, channels - 1)
                for frame in 0..<frames {
                    let offset = (frame * channels + channel) * 2
                    plane[frame] = Float(Int16(littleEndian: raw.loadUnaligned(fromByteOffset: offset, as: Int16.self))) / 32767
                }
            }
        }
    }
}

/// Decides when sound is played, so that it neither stutters nor lags.
///
/// Sound arrives in pieces, some a little early, some late; the output takes
/// it at an even pace. Playback starts once `target` frames are queued, so a
/// late piece does not leave a gap at once. If the queue runs dry anyway, it
/// waits for `target` frames again rather than playing each piece as it
/// trickles in. If more than `limit` frames pile up (after a stall, or when
/// the host's clock runs a little fast), the oldest are dropped down to
/// `target`: sound that late is worse than a skip, and keeping the excess
/// would keep the delay for good.
///
/// While playing, every piece is handed to the output at once, so it never
/// waits on this type to stay fed; dropping what it holds means a flush.
public struct JitterBuffer<Chunk> {
    /// What the output is to do next: drop everything it was handed if
    /// `flush`, then queue `chunks` in order.
    public struct Step {
        public var flush = false
        public var chunks: [Chunk] = []
    }

    public let target: Int
    public let limit: Int
    public private(set) var playing = false
    /// Times the queue ran dry while playing, the natural end of a sound
    /// included.
    public private(set) var underruns = 0
    public private(set) var droppedFrames = 0
    public private(set) var queuedFrames = 0
    /// Received and not yet played, oldest first. While playing, all of it
    /// has been handed to the output.
    private var queue: [(chunk: Chunk, frames: Int)] = []

    public init(target: Int, limit: Int) {
        self.target = target
        self.limit = limit
    }

    public mutating func push(_ chunk: Chunk, frames: Int) -> Step {
        queue.append((chunk, frames))
        queuedFrames += frames
        if playing {
            guard queuedFrames > limit else { return Step(chunks: [chunk]) }
            while queuedFrames > target, queue.count > 1 {
                let oldest = queue.removeFirst()
                queuedFrames -= oldest.frames
                droppedFrames += oldest.frames
            }
            return Step(flush: true, chunks: queue.map(\.chunk))
        }
        guard queuedFrames >= target else { return Step() }
        playing = true
        return Step(chunks: queue.map(\.chunk))
    }

    /// The output finished the oldest chunk it was handed.
    public mutating func played() {
        guard playing, !queue.isEmpty else { return }
        queuedFrames -= queue.removeFirst().frames
        if queue.isEmpty {
            playing = false
            underruns += 1
        }
    }

    /// Forget everything queued; the output has been stopped.
    public mutating func reset() {
        queue = []
        queuedFrames = 0
        playing = false
    }
}

/// What sound has arrived, for tests: how much, how loud, and at what pitch,
/// the last two over the most recent second.
public struct AudioMeter {
    /// Pieces of sound received.
    public private(set) var received = 0
    public private(set) var seconds = 0.0

    private struct Piece {
        var seconds: Double
        var squares = 0.0
        var samples: Int
        var crossings = 0
    }
    /// Just over the last second.
    private var recent: [Piece] = []
    /// Which side of zero the first channel was last seen on: 1, -1, or 0 for
    /// not yet.
    private var side = 0
    /// How far a sample must swing past zero to count as a crossing, so that
    /// noise around silence does not count (about -54 dBFS).
    private static let deadBand: Int16 = 64

    public init() {}

    public mutating func add(s16 data: Data, channels: Int, sampleRate: Double) {
        guard channels > 0, sampleRate > 0 else { return }
        let frames = PCM.frames(inS16: data, channels: channels)
        var piece = Piece(seconds: Double(frames) / sampleRate, samples: frames * channels)
        data.withUnsafeBytes { raw in
            for index in 0..<frames * channels {
                let value = Int16(littleEndian: raw.loadUnaligned(fromByteOffset: index * 2, as: Int16.self))
                let x = Double(value) / 32767
                piece.squares += x * x
                guard index % channels == 0 else { continue }
                let now = value > Self.deadBand ? 1 : value < -Self.deadBand ? -1 : 0
                guard now != 0 else { continue }
                if side != 0, now != side { piece.crossings += 1 }
                side = now
            }
        }
        received += 1
        seconds += piece.seconds
        recent.append(piece)
        var span = recent.reduce(0) { $0 + $1.seconds }
        while let first = recent.first, span - first.seconds >= 1 {
            span -= first.seconds
            recent.removeFirst()
        }
    }

    /// Root mean square of the last second, 0 to 1.
    public var rms: Double {
        let samples = recent.reduce(0) { $0 + $1.samples }
        return samples > 0 ? (recent.reduce(0) { $0 + $1.squares } / Double(samples)).squareRoot() : 0
    }

    /// The dominant frequency of the last second, from how often the first
    /// channel crosses zero. Right for a plain tone, rough for anything else.
    public var frequency: Double {
        let span = recent.reduce(0) { $0 + $1.seconds }
        return span > 0 ? Double(recent.reduce(0) { $0 + $1.crossings }) / 2 / span : 0
    }
}
