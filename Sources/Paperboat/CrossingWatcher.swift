import AppKit
import PaperboatKit

/// Tells the host where the pointer leaves this Mac and where it comes onto
/// it, at an outer edge of this Mac's screens. The host pairs
/// that with its own crossings to learn which side this Mac is on, so that
/// a window pushed against that edge there opens here (EdgeSender in Paperboat
/// Host). Works the same with Universal Control and with any other shared
/// mouse: only the pointer's own movements are read.
final class CrossingWatcher {
    /// A crossing, its time in this Mac's uptime.
    var onCrossing: ((PointerCrossing) -> Void)?

    private var trail = PointerTrail(displays: [])
    private var monitors: [Any] = []
    private var stillCheck: DispatchWorkItem?
    private var screenObserver: NSObjectProtocol?

    var isRunning: Bool { !monitors.isEmpty }

    func start() {
        guard monitors.isEmpty else { return }
        readDisplays()
        screenObserver = NotificationCenter.default.addObserver(
            forName: NSApplication.didChangeScreenParametersNotification, object: nil, queue: .main
        ) { [weak self] _ in self?.readDisplays() }
        let mask: NSEvent.EventTypeMask = [.mouseMoved, .leftMouseDragged, .rightMouseDragged, .otherMouseDragged]
        // Movements over other apps, and over Paperboat's own windows.
        if let global = NSEvent.addGlobalMonitorForEvents(matching: mask, handler: { [weak self] event in
            self?.handle(event)
        }) { monitors.append(global) }
        if let local = NSEvent.addLocalMonitorForEvents(matching: mask, handler: { [weak self] event in
            self?.handle(event)
            return event
        }) { monitors.append(local) }
    }

    func stop() {
        monitors.forEach(NSEvent.removeMonitor)
        monitors = []
        stillCheck?.cancel()
        stillCheck = nil
        if let screenObserver { NotificationCenter.default.removeObserver(screenObserver) }
        screenObserver = nil
        trail = PointerTrail(displays: trail.displays)
    }

    private func readDisplays() {
        var count: UInt32 = 0
        var ids = [CGDirectDisplayID](repeating: 0, count: 16)
        CGGetActiveDisplayList(16, &ids, &count)
        trail.displays = ids.prefix(Int(count)).map { CGDisplayBounds($0) }
    }

    private func handle(_ event: NSEvent) {
        guard let location = event.cgEvent?.location else { return }
        moved(to: location)
    }

    /// For tests too: the pointer is now at `location` (global, y down).
    func moved(to location: CGPoint) {
        for crossing in trail.moved(to: location, time: uptime()) { report(crossing) }
        stillCheck?.cancel()
        stillCheck = nil
        guard trail.lastAtEdge else { return }
        let check = DispatchWorkItem { [weak self] in
            guard let self, let crossing = self.trail.still(time: uptime()) else { return }
            self.report(crossing)
        }
        stillCheck = check
        DispatchQueue.main.asyncAfter(deadline: .now() + trail.quiet + 0.02, execute: check)
    }

    /// For tests: a point on the outer edge on `side`, half way down the
    /// display farthest out there.
    func edgePoint(_ side: ScreenEdge) -> CGPoint? {
        let displays = trail.displays.isEmpty ? [CGDisplayBounds(CGMainDisplayID())] : trail.displays
        switch side {
        case .left:
            return displays.min { $0.minX < $1.minX }.map { CGPoint(x: $0.minX, y: $0.midY) }
        case .right:
            return displays.max { $0.maxX < $1.maxX }.map { CGPoint(x: $0.maxX - 1, y: $0.midY) }
        case .top:
            return displays.min { $0.minY < $1.minY }.map { CGPoint(x: $0.midX, y: $0.minY) }
        case .bottom:
            return displays.max { $0.maxY < $1.maxY }.map { CGPoint(x: $0.midX, y: $0.maxY - 1) }
        }
    }

    private func report(_ crossing: PointerCrossing) {
        Log.info("crossing: the pointer \(crossing.kind == .left ? "left" : "arrived") at the \(crossing.edge.rawValue) edge")
        onCrossing?(crossing)
    }
}
