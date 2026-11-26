import Foundation

// When the host captures the sound of the apps on the stage.
//
// macOS counts capturing an app's sound as recording: ScreenCaptureKit's
// daemon, replayd, shows as using the microphone for as long as the capture
// runs. Tools that react to recording take that for a call: AutoPause mutes
// the music, a microphone relay turns its microphone on. So the host captures
// only while an app on the stage is playing, and a little after, not for as
// long as its windows are over.
//
// Plain code, kept apart from Core Audio so that it can be tested.

public enum AppSound {
    /// The apps among `apps` that are playing now. A process that plays
    /// counts for the app responsible for it: a browser's audio helper for
    /// the browser, WebKit's GPU process for the app showing the web page.
    public static func playing(_ apps: Set<Int32>, among processes: [AudioProcessSummary],
                               responsible: (Int32) -> Int32) -> Set<Int32> {
        var playing: Set<Int32> = []
        for process in processes where process.runningOutput {
            if apps.contains(process.pid) {
                playing.insert(process.pid)
            } else {
                let owner = responsible(process.pid)
                if apps.contains(owner) { playing.insert(owner) }
            }
        }
        return playing
    }
}

/// Open while something plays and for `hold` seconds after: sounds that come
/// close together (a video paused and played again, a run of notifications)
/// find the capture still running, as starting it loses the first moment.
public struct SoundGate: Equatable {
    public static let defaultHold = 5.0

    public let hold: Double
    private var lastPlaying: Double?

    public init(hold: Double = SoundGate.defaultHold) {
        self.hold = hold
    }

    /// Whether to capture, given whether anything plays at `now` (seconds,
    /// from any steady clock).
    public mutating func update(playing: Bool, now: Double) -> Bool {
        if playing { lastPlaying = now }
        guard let lastPlaying else { return false }
        if now - lastPlaying <= hold { return true }
        self.lastPlaying = nil
        return false
    }
}
