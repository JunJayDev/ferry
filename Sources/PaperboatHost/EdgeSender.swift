import AppKit
import PaperboatKit

/// Hands a window to the connected Mac when the user drags it by its title
/// bar against the edge of this Mac's screen that faces that Mac and holds
/// it there for a moment (the owner, 2026-11-26). With Universal Control the
/// pointer cannot take a window across, but it can push one against the
/// edge; the window then opens on the other Mac, at its matching edge.
///
/// Which edge faces the other Mac is found, not asked (the owner: why can't
/// it tell where the screen is?). First from Universal Control's own
/// arrangement (`UniversalControl`): the newest link between one of this
/// Mac's displays and one of the client's (their UUIDs come in its hello),
/// read again at every press so a change in Displays counts at once. That
/// names the very display and its edge, and the client's display the window
/// goes to. Where there is no link, or its side code is not known yet, from
/// the pointer: it leaving here at the right edge just as the client says
/// it arrived at its left edge means the client is to the right
/// (`PointerTrail`, `CrossingMatcher`). That side is kept per client, by its
/// name, in `handOverSides`, and learned again whenever a crossing says
/// otherwise. With neither, nothing is handed over.
///
/// On unless Paperboat's switch turned it off: `handOver` false in Paperboat Host's
/// defaults; Paperboat posts `<host id>.settingsChanged` after changing it.
///
/// Movements and presses on Paperboat's stage are never watched: those are the
/// client's own, passed on by the injector.
final class EdgeSender {
    static let enabledKey = "handOver"
    static let sidesKey = "handOverSides"

    /// The connected client when it takes hand-overs: its name and its
    /// displays' UUIDs. Main queue.
    var client: () -> (name: String, displays: [String])? = { nil }
    /// The window to hand over, and where it was before the drag began, to
    /// go back to. Main queue.
    var onHandOver: ((HandOver, CGRect) -> Void)?

    private var enabled = false
    private var monitor: Any?
    private var displays: [CGRect] = []
    /// The same, by UUID.
    private var displayIDs: [String: CGRect] = [:]
    /// What the press is about: the edge, the display whose edge it is when
    /// known, and the client's display the window goes to.
    private var target: Target?

    private struct Target {
        var side: ScreenEdge
        var display: CGRect?
        var clientDisplay: String?
    }
    private var trail = PointerTrail(displays: [])
    private var matcher = CrossingMatcher()
    private var stillCheck: DispatchWorkItem?
    private var dwell: EdgeDwell?
    private var timer: Timer?

    init() {
        if let id = Bundle.main.bundleIdentifier {
            DistributedNotificationCenter.default().addObserver(
                forName: Notification.Name(id + ".settingsChanged"), object: nil, queue: .main
            ) { [weak self] _ in self?.readSetting() }
        }
        NotificationCenter.default.addObserver(
            forName: NSApplication.didChangeScreenParametersNotification, object: nil, queue: .main
        ) { [weak self] _ in self?.readDisplays() }
        readDisplays()
        readSetting()
    }

    // MARK: Setting and sides

    private func readSetting() {
        guard let id = Bundle.main.bundleIdentifier else { return }
        CFPreferencesAppSynchronize(id as CFString)
        let wanted = CFPreferencesCopyAppValue(Self.enabledKey as CFString, id as CFString) as? Bool ?? true
        guard wanted != enabled || wanted != (monitor != nil) else { return }
        enabled = wanted
        Log.info("edge: hand-over \(wanted ? "on" : "off"); sides learned: \(Self.sides)")
        if let monitor { NSEvent.removeMonitor(monitor) }
        monitor = nil
        cancelDwell()
        guard wanted else { return }
        monitor = NSEvent.addGlobalMonitorForEvents(
            matching: [.mouseMoved, .leftMouseDown, .leftMouseDragged, .leftMouseUp, .rightMouseDragged, .otherMouseDragged]
        ) { [weak self] event in
            self?.handle(event)
        }
    }

    private func readDisplays() {
        var count: UInt32 = 0
        var ids = [CGDirectDisplayID](repeating: 0, count: 16)
        CGGetActiveDisplayList(16, &ids, &count)
        // This Mac's own displays, without Paperboat's stage.
        let own = ids.prefix(Int(count)).filter { CGDisplayVendorNumber($0) != Stage.vendorID }
        displays = own.map { CGDisplayBounds($0) }
        displayIDs = Dictionary(own.compactMap { id in UniversalControl.uuid(of: id).map { ($0, CGDisplayBounds(id)) } },
                                uniquingKeysWith: { first, _ in first })
        trail.displays = displays
    }

    /// Which side of this Mac's screens each client is on, by name.
    private static var sides: [String: String] {
        get { UserDefaults.standard.dictionary(forKey: sidesKey) as? [String: String] ?? [:] }
        set { UserDefaults.standard.set(newValue, forKey: sidesKey) }
    }

    private func side(of client: String) -> ScreenEdge? {
        Self.sides[client].flatMap(ScreenEdge.init(rawValue:))
    }

    private func learn(_ side: ScreenEdge) {
        guard let client = client() else { return }
        // Universal Control's codes are known one by one: say what this one
        // turned out to mean.
        if let facing = facing(client), facing.edge == nil {
            Log.info("edge: Universal Control code \(facing.code), this Mac's display \(facing.ownDisplay) being \(facing.ownIsA ? "A" : "B"), the client's \(facing.otherDisplay): the pointer says the client is to the \(side.rawValue)")
        }
        guard self.side(of: client.name) != side else { return }
        Log.info("edge: \(client.name) is to the \(side.rawValue) of this Mac (was \(self.side(of: client.name)?.rawValue ?? "unknown"))")
        Self.sides[client.name] = side.rawValue
    }

    private func facing(_ client: (name: String, displays: [String])) -> UniversalControl.Facing? {
        guard !client.displays.isEmpty else { return nil }
        return UniversalControl.facing(UniversalControl.current(), own: Array(displayIDs.keys), other: client.displays)
    }

    /// Where a window would go now: Universal Control's arrangement, else
    /// the side learned from the pointer.
    private func currentTarget() -> Target? {
        guard let client = client() else { return nil }
        if let facing = facing(client), let edge = facing.edge, let display = displayIDs[facing.ownDisplay] {
            return Target(side: edge, display: display, clientDisplay: facing.otherDisplay)
        }
        return side(of: client.name).map { Target(side: $0, display: nil, clientDisplay: nil) }
    }

    /// A crossing the client saw, its time in this Mac's clock. Main queue.
    func clientCrossed(_ crossing: PointerCrossing) {
        guard enabled, client() != nil else { return }
        if let side = matcher.client(crossing) { learn(side) }
    }

    private func hostCrossed(_ crossing: PointerCrossing) {
        guard client() != nil else { return }
        if let side = matcher.host(crossing) { learn(side) }
    }

    // MARK: Events

    private func handle(_ event: NSEvent) {
        guard let location = event.cgEvent?.location else { return }
        // The client's input lands on the stage, never on these displays.
        // (A point past a display's last one: the pointer resting on it.)
        let own = displays.contains { $0.insetBy(dx: -1, dy: -1).contains(location) }
        if own { follow(location) }
        switch event.type {
        case .leftMouseDown:
            cancelDwell()
            guard own else { return }
            guard let target = currentTarget() else {
                return note("press at \(Self.text(location)): no side known for the connected Mac")
            }
            self.target = target
            var dwell = EdgeDwell(side: target.side, displays: displays)
            dwell.display = target.display
            let window = Self.window(at: location)
            dwell.press(at: location, windowID: window?.id, frame: window?.frame)
            self.dwell = dwell
            pressNote = "press at \(Self.text(location)) on \(window.map { "window \($0.id) \(Self.text($0.frame.origin))" } ?? "no window")"
                + (dwell.isHolding ? "" : " (not a title bar)") + ", watching the \(target.side.rawValue) edge"
                + (target.clientDisplay != nil ? " (Universal Control)" : " (learned)")
            reachedEdge = false
            lastDrag = nil
        case .leftMouseDragged:
            guard dwell != nil else { return }
            lastDrag = location
            let wasWaiting = dwell?.waitingSince != nil
            if let fire = dwell?.drag(to: location, time: uptime()) { return handOver(fire) }
            if dwell?.waitingSince != nil { reachedEdge = true }
            // Arrived at the edge: a pointer held still sends nothing more,
            // so the moment is measured by a timer.
            if !wasWaiting, let since = dwell?.waitingSince, let wait = dwell?.dwell {
                timer?.invalidate()
                timer = Timer.scheduledTimer(withTimeInterval: max(0, since + wait - uptime()) + 0.01, repeats: false) { [weak self] _ in
                    guard let self else { return }
                    guard NSEvent.pressedMouseButtons & 1 != 0 else {
                        self.note("\(self.pressNote ?? "press"): at the edge, but the button was up after \(wait) s")
                        return self.cancelDwell()
                    }
                    if let fire = self.dwell?.tick(time: uptime()) { self.handOver(fire) }
                }
            }
        case .leftMouseUp:
            if dwell != nil, let pressNote {
                note("\(pressNote): released at \(Self.text(location)), "
                     + (reachedEdge ? "after reaching the edge" : "never at the edge (last drag \(lastDrag.map(Self.text) ?? "none"))"))
            }
            cancelDwell()
        default:
            break
        }
    }

    /// Every movement on this Mac's own displays, for its crossings.
    private func follow(_ location: CGPoint) {
        for crossing in trail.moved(to: location, time: uptime()) { hostCrossed(crossing) }
        stillCheck?.cancel()
        stillCheck = nil
        guard trail.lastAtEdge else { return }
        let check = DispatchWorkItem { [weak self] in
            guard let self, let crossing = self.trail.still(time: uptime()) else { return }
            self.hostCrossed(crossing)
        }
        stillCheck = check
        DispatchQueue.main.asyncAfter(deadline: .now() + trail.quiet + 0.02, execute: check)
    }

    private func cancelDwell() {
        timer?.invalidate()
        timer = nil
        dwell = nil
        target = nil
        pressNote = nil
    }

    // What one press did, for the log: one line when it ends without a
    // hand-over (the owner tried and nothing happened, 2026-11-26).
    private var pressNote: String?
    private let glow = EdgeGlow()

    private var reachedEdge = false
    private var lastDrag: CGPoint?

    private func note(_ text: String) {
        Log.info("edge: \(text)")
    }

    private static func text(_ point: CGPoint) -> String {
        "(\(Int(point.x)), \(Int(point.y)))"
    }

    private func handOver(_ fire: EdgeDwell.Fire) {
        timer?.invalidate()
        timer = nil
        guard let target, client() != nil else { return }
        let side = target.side
        let grab = fire.grab
        // A window that is dragged keeps its size and leaves its place (as
        // Rectangle tells one): not a press in a title bar that selects
        // text, or a resize from the top edge.
        // A window already under the menu bar cannot go higher: pushed
        // straight up against the top edge it stays where it was (the
        // owner's try on 2026-11-26), and that is still a drag.
        guard let now = Self.frame(of: grab.windowID) else {
            Log.info("edge: \(grab.windowID) was held at the edge but is gone")
            return
        }
        // A window that is dragged leaves its place and keeps its size (as
        // Rectangle tells one): not a press in a title bar that selects text,
        // or a resize from the top edge, which makes it taller. At the top
        // edge two more: a window already under the menu bar cannot go
        // higher and stays put, and macOS shrinks a window pushed into the
        // menu bar to a thumbnail, to move it to another desktop (740×522 to
        // 99×71 in the owner's try on 2026-11-26).
        let sameSize = abs(now.width - grab.frame.width) < 2 && abs(now.height - grab.frame.height) < 2
        let moved = hypot(now.minX - grab.frame.minX, now.minY - grab.frame.minY) > 4
        let stopped = side == .top && sameSize && displays.contains { Self.underMenuBar(grab.frame, of: $0) }
        let shrunk = side == .top && now.width < grab.frame.width - 2 && now.height < grab.frame.height - 2
        guard (sameSize && moved) || stopped || shrunk else {
            Log.info("edge: \(grab.windowID) was held at the edge but did not move with the pointer (from \(grab.frame) to \(now))")
            return
        }
        // Its own size, not the thumbnail's.
        let size = grab.frame.size
        // As far along the facing display's edge as the pointer was along
        // this one, the held point under it: the owner's way (2026-11-26),
        // not through Universal Control's offsets between the displays.
        let over = HandOver(windowID: grab.windowID, edge: side.opposite, along: fire.along,
                            grabX: grab.press.x - grab.frame.minX, grabY: grab.press.y - grab.frame.minY,
                            width: size.width, height: size.height, display: target.clientDisplay)
        pressNote = nil
        // Now, with the button still down: waiting for it to come up gave
        // macOS time to take the window into its own move between desktops
        // (the owner, 2026-11-26). macOS's drag is ended here instead, so it
        // does not put the window back under the pointer afterwards; the
        // window goes over once it is back to its own size on screen.
        Log.info("edge: handing over \(grab.windowID) held at \(fire.point), \(Int(fire.along * 100)) % along the \(side.rawValue) edge")
        Self.endSystemDrag(at: fire.point)
        if let display = displays.first(where: { $0.insetBy(dx: -1, dy: -1).contains(fire.point) }) {
            glow.flash(side: side, display: display)
        }
        let frame = grab.frame
        Self.whenSettled(grab.windowID, size: frame.size) { [weak self] waited in
            guard let self, self.client() != nil else { return }
            if waited > 0.02 { Log.info("edge: \(grab.windowID) on screen after \(String(format: "%.2f", waited)) s") }
            self.onHandOver?(over, frame)
        }
    }

    /// A release of the left button where the pointer is, as the hand's
    /// own would be: macOS follows a press to its release by its number,
    /// the one it gave the press now held.
    private static func endSystemDrag(at point: CGPoint) {
        let source = CGEventSource(stateID: .hidSystemState)
        let number = Int64(CGEventSource.counterForEventType(.hidSystemState, eventType: .leftMouseDown))
        guard let up = CGEvent(mouseEventSource: source, mouseType: .leftMouseUp, mouseCursorPosition: point, mouseButton: .left) else { return }
        up.setIntegerValueField(.mouseEventNumber, value: number)
        up.postAsPaperboat()
        Log.info("edge: ended macOS's drag (press \(number))")
    }

    /// Runs `then` once the window is on screen, at whatever size (the pull
    /// gives it its own back), or after half a second. Waiting for its own
    /// size made every hand-over wait the full time: a window macOS shrank
    /// stays small until it is moved (the owner: too slow, 2026-11-26).
    private static func whenSettled(_ id: UInt32, size: CGSize, started: Double = uptime(), then: @escaping (Double) -> Void) {
        let waited = uptime() - started
        let info = (CGWindowListCopyWindowInfo(.optionIncludingWindow, id) as? [[String: Any]])?.first
        let onScreen = info?[kCGWindowIsOnscreen as String] as? Bool ?? false
        if onScreen || waited > 0.5 {
            return then(waited)
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.05) { whenSettled(id, size: size, started: started, then: then) }
    }

    // MARK: Windows

    /// The frontmost ordinary window of another app under a point.
    private static func window(at point: CGPoint) -> (id: UInt32, frame: CGRect)? {
        guard let list = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID)
            as? [[String: Any]] else { return nil }
        let me = ProcessInfo.processInfo.processIdentifier
        // The front app window at the point, as WindowMover finds it. Not
        // the first window of any kind there: the Dock's window covers the
        // whole screen at its own level, and the pointer is a window too, so
        // that was never an app's (the owner's tries on 2026-11-26 all said
        // "no window").
        for info in list {
            guard let frame = bounds(info), frame.contains(point),
                  info[kCGWindowLayer as String] as? Int == 0,
                  (info[kCGWindowAlpha as String] as? Double ?? 1) > 0.01,
                  frame.width > 120 || frame.height > 40,
                  let pid = info[kCGWindowOwnerPID as String] as? pid_t, pid != me,
                  let id = info[kCGWindowNumber as String] as? UInt32 else { continue }
            // Paperboat's own windows are not handed over (`WindowDirector.pull`
            // would refuse them).
            return WindowDirector.isOwnApp(pid) ? nil : (id, frame)
        }
        return nil
    }

    /// The window's top is at the top of what windows may use on that
    /// display: the menu bar's bottom, give or take.
    private static func underMenuBar(_ frame: CGRect, of display: CGRect) -> Bool {
        guard display.contains(CGPoint(x: frame.midX, y: frame.minY + 1)) else { return false }
        let menuBar = NSStatusBar.system.thickness
        return frame.minY - display.minY <= menuBar + 8
    }

    private static func frame(of id: UInt32) -> CGRect? {
        guard let list = CGWindowListCopyWindowInfo(.optionIncludingWindow, id) as? [[String: Any]],
              let info = list.first else { return nil }
        return bounds(info)
    }

    private static func bounds(_ info: [String: Any]) -> CGRect? {
        guard let dict = info[kCGWindowBounds as String] as? NSDictionary else { return nil }
        return CGRect(dictionaryRepresentation: dict)
    }
}

/// A bar of light along the edge, for a moment, as a window held against it
/// goes to the other Mac.
final class EdgeGlow {
    private var window: NSWindow?

    /// `display` in global coordinates, y down.
    func show(side: ScreenEdge, display: CGRect) {
        let thickness: CGFloat = 6
        let primary = NSScreen.screens.first?.frame.height ?? display.maxY
        // Into AppKit's coordinates, y up from the primary display's bottom.
        let screen = CGRect(x: display.minX, y: primary - display.maxY, width: display.width, height: display.height)
        let frame: CGRect
        switch side {
        case .top: frame = CGRect(x: screen.minX, y: screen.maxY - thickness, width: screen.width, height: thickness)
        case .bottom: frame = CGRect(x: screen.minX, y: screen.minY, width: screen.width, height: thickness)
        case .left: frame = CGRect(x: screen.minX, y: screen.minY, width: thickness, height: screen.height)
        case .right: frame = CGRect(x: screen.maxX - thickness, y: screen.minY, width: thickness, height: screen.height)
        }
        let window = self.window ?? {
            let w = NSWindow(contentRect: frame, styleMask: [.borderless], backing: .buffered, defer: false)
            w.isOpaque = false
            w.backgroundColor = NSColor(srgbRed: 0.35, green: 0.75, blue: 0.83, alpha: 0.9)
            w.ignoresMouseEvents = true
            w.level = .screenSaver
            w.collectionBehavior = [.canJoinAllSpaces, .stationary, .ignoresCycle, .fullScreenAuxiliary]
            w.hasShadow = false
            return w
        }()
        self.window = window
        window.setFrame(frame, display: true)
        window.alphaValue = 0
        window.orderFrontRegardless()
        NSAnimationContext.runAnimationGroup { $0.duration = 0.12; window.animator().alphaValue = 1 }
    }

    /// Lit for a moment: the window is on its way.
    func flash(side: ScreenEdge, display: CGRect) {
        show(side: side, display: display)
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.35) { [weak self] in self?.hide() }
    }

    func hide() {
        guard let window, window.isVisible else { return }
        NSAnimationContext.runAnimationGroup({ $0.duration = 0.15; window.animator().alphaValue = 0 }) {
            window.orderOut(nil)
        }
    }
}
