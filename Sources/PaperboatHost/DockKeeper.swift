import AppKit
import PaperboatKit

/// Keeps this Mac's Dock off the stage.
///
/// macOS has one Dock and shows it on one display: the one whose bottom edge
/// the pointer last pushed against. One mouse event in a display's last row
/// of points that says the pointer moved down is such a push. While the
/// client's pointer is over a ferried window it is this Mac's pointer, and a
/// window that fills the client's screen ends at the stage's bottom edge:
/// the pointer leaving it downwards, for the client's own Dock, sends exactly
/// that event. The Dock then sits on the stage, over the bottom of every
/// window there: in the picture, and in the way of the clicks. Seen on
/// 2026-11-24 on macOS 27.2: one such event, and the Dock took the bottom 86
/// points of the stage.
///
/// Two things are done about it. The pointer is kept `margin` points clear
/// of the stage's bottom edge (`Stage.pointerMargin`): with 2, neither one
/// such event nor sixty in a row brought the Dock over. And should the Dock
/// arrive all the same (something else moves this Mac's pointer too), it is
/// called back to the display it was on, by the same push made there.
///
/// Not covered: a Dock kept at the right edge of the screen belongs on the
/// rightmost display, which the stage is. No push moves it; after a few
/// tries it is left there.
final class DockKeeper {
    private let stage: Stage
    /// The display the Dock was on before there was a stage.
    private let home: CGDirectDisplayID
    private var timer: Timer?
    private var onStage = false
    private var lastCall = 0.0
    private var calls = 0
    private static let callLimit = 8
    private let queue = DispatchQueue(label: "paperboat.dock", qos: .userInitiated)
    private let source = CGEventSource(stateID: .hidSystemState)

    /// How many points of the stage's bottom edge the pointer is kept out
    /// of. `defaults write com.whyeung.ferry.host dockMargin -float 0` lets a test
    /// bring the Dock over, to see it called back.
    static var margin: Double {
        UserDefaults.standard.object(forKey: "dockMargin") as? Double ?? 2
    }

    private static var dockPID: pid_t? {
        NSRunningApplication.runningApplications(withBundleIdentifier: "com.apple.dock").first?.processIdentifier
    }

    /// The Dock's own window: as large as the display it is on, at the level
    /// named after it. While the Dock changes displays there are two.
    private static func dockWindows(in windows: [ServerWindow]) -> [ServerWindow] {
        guard let pid = dockPID else { return [] }
        return windows.filter { $0.pid == pid && $0.layer == Int(CGWindowLevelForKey(.dockWindow)) }
    }

    /// `windowsBefore`: the on-screen windows as they were before the stage
    /// was made.
    init(stage: Stage, windowsBefore: [ServerWindow]) {
        self.stage = stage
        var display = CGMainDisplayID()
        if let dock = Self.dockWindows(in: windowsBefore).first {
            var found: CGDirectDisplayID = 0
            var count: UInt32 = 0
            let middle = CGPoint(x: dock.bounds.midX, y: dock.bounds.midY)
            // Never another device's stage, should the Dock be there.
            if CGGetDisplaysWithPoint(middle, 1, &found, &count) == .success, count > 0,
               CGDisplayVendorNumber(found) != Stage.vendorID { display = found }
        }
        home = display
    }

    /// Main queue.
    func start() {
        timer = Timer.scheduledTimer(withTimeInterval: 0.25, repeats: true) { [weak self] _ in self?.check() }
    }

    /// Main queue.
    func stop() {
        timer?.invalidate()
        timer = nil
    }

    private func check() {
        let bounds = stage.bounds
        guard bounds.width > 0 else { return }
        let docks = Self.dockWindows(in: ServerWindow.onScreen())
        let there = docks.contains { bounds.contains(CGPoint(x: $0.bounds.midX, y: $0.bounds.midY)) }
        if there != onStage {
            onStage = there
            Log.info("dock: \(there ? "came to the stage" : "left the stage")")
            if !there { calls = 0 }
        }
        // A Dock on its way from one display to the other has a window on
        // each, and takes no call until it has arrived.
        guard there, docks.count == 1, uptime() - lastCall > 1 else { return }
        guard calls < Self.callLimit else {
            if calls == Self.callLimit {
                calls += 1
                Log.error("dock: it stays on the stage after \(Self.callLimit) calls; leaving it there")
            }
            return
        }
        lastCall = uptime()
        calls += 1
        queue.async { self.callHome() }
    }

    /// Pushes the pointer against the bottom edge of the display the Dock
    /// belongs on, as a hand would, and puts the pointer back.
    private func callHome() {
        let display = CGDisplayIsOnline(home) != 0 ? home : CGMainDisplayID()
        let bounds = CGDisplayBounds(display)
        guard let before = CGEvent(source: nil)?.location else { return }
        let edge = CGPoint(x: bounds.midX, y: bounds.maxY - 1)
        Log.info("dock: calling it back to display \(display)")
        func move(to point: CGPoint, dy: Int64) {
            guard let event = CGEvent(mouseEventSource: source, mouseType: .mouseMoved, mouseCursorPosition: point,
                                      mouseButton: .left) else { return }
            event.setIntegerValueField(.mouseEventDeltaY, value: dy)
            event.postAsPaperboat()
        }
        move(to: CGPoint(x: edge.x, y: edge.y - 40), dy: 0)
        for _ in 0..<24 {
            usleep(8_000)
            move(to: edge, dy: 12)
        }
        usleep(8_000)
        // Not into the stage's own last rows, which would call it over again.
        let floor = stage.bounds.maxY - 1 - stage.pointerMargin
        let back = stage.bounds.contains(before) ? CGPoint(x: before.x, y: min(before.y, floor)) : before
        move(to: back, dy: 0)
    }
}
