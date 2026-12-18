import PaperboatKit
import Foundation

/// The mock's sound: the remote apps' sound it sends, and the client's
/// microphone, which it receives and measures. Main queue.
///
/// An app "records" from its made-up virtual microphone on a schedule or on
/// a signal; the client is told, as a real host tells it. What arrives from
/// the client is written to a report a test script reads: per recording,
/// how many pieces came, how loud and at what pitch, how long the first took
/// after the app started, how long they kept coming after it stopped, and
/// the gaps between them.
final class MockSound {
    private let tone: Double?
    private let device: String?
    private let schedule: [ClosedRange<Double>]
    private let app: String
    private let reportURL: URL?

    /// The client asked for the remote apps' sound.
    var remoteSoundWanted = false
    private var connection: PaperboatConnection?
    private var microphoneClient = false
    private var helloAt: Double?
    /// What the report's times count from: the last hello.
    private var reportBase = 0.0
    private var bySignal = false
    private var recording = false
    private var signals: [DispatchSourceSignal] = []
    private var lastReport = 0.0

    private var remoteTone: ToneGenerator?
    private var remoteStarted: Double?
    private var remoteSent = 0
    private var remoteSeq: UInt32 = 0

    /// One stretch of an app recording.
    private struct Span {
        var start: Double
        var end: Double?
        var pieces = 0
        var seconds = 0.0
        var meter = AudioMeter()
        var first: Double?
        var last: Double?
        /// Pieces that came after the app stopped.
        var afterEnd = 0
        var maxGap = 0.0
        var gaps = 0
        var missing = 0
    }
    private var spans: [Span] = []
    /// Pieces that came while no app recorded, long after the last stopped.
    private var outside = 0
    private var total = 0
    /// When pieces kept coming: a pause of more than 0.2 s starts a new run.
    private var runs: [(start: Double, end: Double)] = []
    private var lastArrival: Double?
    private var lastSeq: UInt32?
    private var lastHeader: AudioFrameHeader?

    /// After an app stops, pieces still in flight are expected for this long.
    private static let stopGrace = 2.0

    init(tone: Double?, device: String?, schedule: [ClosedRange<Double>], app: String, report: URL?) {
        self.tone = tone
        self.device = device
        self.schedule = schedule
        self.app = app
        self.reportURL = report
    }

    /// "3-8,12-15": from 3 to 8 seconds, and from 12 to 15.
    static func spans(_ text: String) -> [ClosedRange<Double>] {
        text.split(separator: ",").compactMap { part in
            let ends = part.split(separator: "-").compactMap { Double($0.trimmingCharacters(in: .whitespaces)) }
            return ends.count == 2 && ends[0] <= ends[1] ? ends[0]...ends[1] : nil
        }
    }

    func start() {
        for (number, starts) in [(SIGUSR1, true), (SIGUSR2, false)] {
            signal(number, SIG_IGN)
            let source = DispatchSource.makeSignalSource(signal: number, queue: .main)
            source.setEventHandler { [weak self] in
                print("mock: signal: an app \(starts ? "starts" : "stops") recording")
                self?.bySignal = starts
                self?.tick()
            }
            source.resume()
            signals.append(source)
        }
        Timer.scheduledTimer(withTimeInterval: 0.01, repeats: true) { [weak self] _ in self?.tick() }
    }

    func hello(_ connection: PaperboatConnection, version: Int) {
        self.connection = connection
        microphoneClient = version >= Paperboat.microphoneVersion
        helloAt = uptime()
        reportBase = helloAt ?? 0
        bySignal = false
        recording = false
        spans = []
        outside = 0
        total = 0
        runs = []
        lastArrival = nil
        lastSeq = nil
        sendState()
        writeReport()
    }

    func clientGone() {
        connection = nil
        helloAt = nil
        remoteSoundWanted = false
        tick()
    }

    private var state: MicrophoneState {
        MicrophoneState(device: device, recording: recording && device != nil ? [app] : [])
    }

    private func sendState() {
        guard microphoneClient, let connection else { return }
        connection.send(HostMessage.microphone(state))
        print("mock: microphone \(device ?? "none"), recording: \(state.recording)")
    }

    private func tick() {
        let now = uptime()
        let since = helloAt.map { now - $0 }
        let wanted = since.map { at in bySignal || schedule.contains { $0.contains(at) } } ?? false
        if wanted != recording {
            recording = wanted
            if wanted {
                spans.append(Span(start: now))
            } else if !spans.isEmpty {
                spans[spans.count - 1].end = now
            }
            print("mock: an app \(wanted ? "starts" : "stops") recording at \(String(format: "%.2f", since ?? 0)) s")
            sendState()
            writeReport()
        }
        sendRemoteSound(now)
        if now - lastReport >= 0.5 { writeReport() }
    }

    /// The remote apps' sound: a quiet stereo tone, in pieces of 20 ms, paced
    /// as a real capture would deliver them.
    private func sendRemoteSound(_ now: Double) {
        guard let tone, remoteSoundWanted, let connection else {
            remoteStarted = nil
            return
        }
        if remoteStarted == nil {
            remoteStarted = now
            remoteSent = 0
            remoteTone = ToneGenerator(frequency: tone)
        }
        let piece = 960, seconds = Double(piece) / 48000
        while Double(remoteSent) * seconds <= now - (remoteStarted ?? now) {
            remoteSent += 1
            remoteSeq &+= 1
            guard let mono = remoteTone?.next(piece) else { return }
            let stereo = mono.flatMap { [$0, $0] }
            guard let samples = stereo.withUnsafeBufferPointer({ PCM.s16(from: [$0], channels: 2) }) else { return }
            let header = AudioFrameHeader(seq: remoteSeq, captureTime: UInt64(now * 1e9), sampleRate: 48000,
                                          channels: 2, codec: .pcm16)
            connection.send(.audio, header.encoded(with: samples))
        }
    }

    func received(_ header: AudioFrameHeader, _ samples: Data) {
        let now = uptime()
        total += 1
        lastHeader = header
        if let last = runs.indices.last, now - runs[last].end <= 0.2 {
            runs[last].end = now
        } else {
            runs.append((now, now))
        }
        defer {
            lastArrival = now
            lastSeq = header.seq
        }
        let channels = Int(header.channels)
        var index = spans.indices.last
        if !recording, let last = index, let end = spans[last].end, now - end > Self.stopGrace {
            index = nil
        }
        guard let index else {
            outside += 1
            return
        }
        var span = spans[index]
        span.pieces += 1
        span.seconds += Double(PCM.frames(inS16: samples, channels: channels)) / Double(max(header.sampleRate, 1))
        span.meter.add(s16: samples, channels: channels, sampleRate: Double(header.sampleRate))
        if span.first == nil { span.first = now }
        if let end = span.end, now > end { span.afterEnd += 1 }
        if let previous = span.last {
            let gap = now - previous
            span.maxGap = max(span.maxGap, gap)
            if gap > 0.1 { span.gaps += 1 }
        }
        if let lastSeq, header.seq > lastSeq &+ 1, span.last != nil { span.missing += Int(header.seq - lastSeq - 1) }
        span.last = now
        spans[index] = span
    }

    private func writeReport() {
        lastReport = uptime()
        guard let reportURL else { return }
        let base = reportBase
        let rounded = { (value: Double) in (value * 1000).rounded() / 1000 }
        let report: [String: Any] = [
            "connected": connection != nil,
            "device": device ?? "",
            "recording": recording,
            "now": rounded(uptime() - base),
            "pieces": total,
            "outside": outside,
            "runs": runs.map { [rounded($0.start - base), rounded($0.end - base)] },
            "format": lastHeader.map { ["sampleRate": Int($0.sampleRate), "channels": Int($0.channels)] } ?? [:],
            "spans": spans.map { span -> [String: Any] in
                var entry: [String: Any] = [
                    "start": rounded(span.start - base),
                    "pieces": span.pieces,
                    "seconds": rounded(span.seconds),
                    "rms": (span.meter.rms * 10000).rounded() / 10000,
                    "frequency": (span.meter.frequency * 10).rounded() / 10,
                    "maxGap": rounded(span.maxGap),
                    "gapsOver100ms": span.gaps,
                    "missing": span.missing,
                    "afterEnd": span.afterEnd,
                ]
                if let end = span.end { entry["end"] = rounded(end - base) }
                if let first = span.first { entry["firstAfterStart"] = rounded(first - span.start) }
                // Negative when the last piece came before the app stopped.
                if let end = span.end, let last = span.last { entry["lastAfterEnd"] = rounded(last - end) }
                return entry
            },
        ]
        guard let data = try? JSONSerialization.data(withJSONObject: report, options: [.prettyPrinted, .sortedKeys]) else { return }
        try? data.write(to: reportURL, options: .atomic)
    }
}
