import AppKit
import PaperboatKit

extension CGEvent {
    /// What every event Paperboat Host makes carries in its user data field, so
    /// that it can tell its own events from everyone else's.
    static let paperboatMark: Int64 = 0x4645_5252_5900

    /// Posts the event as this Mac's hand would, marked as Paperboat Host's.
    func postAsPaperboat() {
        setIntegerValueField(.eventSourceUserData, value: Self.paperboatMark)
        post(tap: .cghidEventTap)
    }

    var isPaperboats: Bool { getIntegerValueField(.eventSourceUserData) == Self.paperboatMark }
}

/// Shares this Mac's pointer with whatever else moves it while there is a
/// stage: a program that shares one mouse between computers (Deskflow), a
/// mouse plugged into this Mac, Universal Control.
///
/// Two things went wrong without it, seen on 2026-12-08 with Deskflow
/// driving this Mac's pointer from the client Mac:
///
/// - Deskflow takes this Mac's screen to be the box around all its displays,
///   the stage and the decoy included, and moves the pointer anywhere in
///   that box. The stage and the decoy are on no screen anyone looks at: a
///   pointer there is gone. (The host log showed the Dock called to the
///   stage each time Deskflow had come over.) Such a pointer is put back on
///   the nearest of this Mac's own displays, at its edge.
/// - While Deskflow has this Mac, it holds the client Mac's pointer still in
///   the middle of its screen, and a fetched window there passes every
///   movement on as a move onto the stage, yanking this Mac's pointer away
///   from Deskflow. A move from the client is now left out while something
///   else has moved the pointer within the last `yieldTime`. Clicks, drags,
///   scrolling and keys still go through: they come from someone working
///   in a fetched window.
final class PointerGuard {
    private let stage: Stage
    private var monitor: Any?
    private let lock = NSLock()
    private var othersAt = -Double.infinity
    private var yielding = false
    /// How long after another source last moved the pointer the client's
    /// moves are left out.
    static let yieldTime = 0.4

    init(stage: Stage) {
        self.stage = stage
    }

    /// Main queue.
    func start() {
        let watched: NSEvent.EventTypeMask = [.mouseMoved, .leftMouseDragged, .rightMouseDragged, .otherMouseDragged,
                                              .leftMouseDown, .rightMouseDown, .otherMouseDown]
        monitor = NSEvent.addGlobalMonitorForEvents(matching: watched) { [weak self] event in self?.seen(event) }
    }

    /// Main queue.
    func stop() {
        if let monitor { NSEvent.removeMonitor(monitor) }
        monitor = nil
    }

    /// Whether something other than Paperboat moved the pointer just now. Any
    /// queue.
    var othersMoving: Bool {
        lock.lock(); defer { lock.unlock() }
        let moving = uptime() - othersAt < Self.yieldTime
        if moving != yielding {
            yielding = moving
            Log.info("pointer: \(moving ? "something else moves this Mac's pointer; the client's moves wait" : "the client's moves go through again")")
        }
        return moving
    }

    private func seen(_ event: NSEvent) {
        guard let cg = event.cgEvent, !cg.isPaperboats else { return }
        lock.lock()
        othersAt = uptime()
        lock.unlock()
        // Not while a button is held: that is a drag, a window may be on it.
        guard event.type == .mouseMoved, NSEvent.pressedMouseButtons == 0 else { return }
        let point = cg.location
        guard paperboatDisplays.contains(where: { $0.contains(point) }), let back = Self.nearest(to: point, outside: paperboatIDs) else { return }
        guard let move = CGEvent(mouseEventSource: nil, mouseType: .mouseMoved, mouseCursorPosition: back, mouseButton: .left) else { return }
        move.postAsPaperboat()
        Log.info(String(format: "pointer: something else put it on Paperboat's display at %.0f, %.0f; back to %.0f, %.0f",
                        point.x, point.y, back.x, back.y))
    }

    /// Every stage and decoy, also those of other devices' sessions: a
    /// pointer put on any of them is gone from sight, and none of them is
    /// where to put it back.
    private var paperboatIDs: Set<CGDirectDisplayID> { Stage.paperboatDisplays().union(stage.displayIDs) }
    private var paperboatDisplays: [CGRect] { paperboatIDs.map(CGDisplayBounds) }

    /// The point of this Mac's own displays nearest to `point`.
    static func nearest(to point: CGPoint, outside: Set<CGDirectDisplayID>) -> CGPoint? {
        var ids = [CGDirectDisplayID](repeating: 0, count: 16)
        var count: UInt32 = 0
        guard CGGetActiveDisplayList(16, &ids, &count) == .success else { return nil }
        return NearestPoint.on(ids.prefix(Int(count)).filter { !outside.contains($0) }.map(CGDisplayBounds), to: point)
    }
}
