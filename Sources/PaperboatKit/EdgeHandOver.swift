import CoreGraphics

/// A side of a screen.
public enum ScreenEdge: String, Codable, CaseIterable {
    case left, right, top, bottom

    public var opposite: ScreenEdge {
        switch self {
        case .left: .right
        case .right: .left
        case .top: .bottom
        case .bottom: .top
        }
    }
}

/// A window the user pushed against the edge of the sharing Mac's screen
/// that faces the connected Mac (the owner, 2026-11-26: drag a window toward
/// the other screen for a moment and it opens there). The host says which
/// window and where the pointer was; the client pulls the window and places
/// it against its own matching edge.
public struct HandOver: Codable, Equatable {
    public var windowID: UInt32
    /// The edge of the client's screen the window comes in at: the opposite
    /// of the host's edge it was pushed against.
    public var edge: ScreenEdge
    /// Where along that edge the pointer was, 0 at the top or left end, 1 at
    /// the other.
    public var along: Double
    /// Where the pointer held the window, from its top-left corner, in points.
    public var grabX: Double
    public var grabY: Double
    /// The window's size, in points.
    public var width: Double
    public var height: Double
    /// The UUID of the client's display it goes to, when the host knows
    /// which display meets its own (Universal Control's arrangement).
    public var display: String?

    public init(windowID: UInt32, edge: ScreenEdge, along: Double, grabX: Double, grabY: Double,
                width: Double, height: Double, display: String? = nil) {
        self.windowID = windowID
        self.edge = edge
        self.along = along
        self.grabX = grabX
        self.grabY = grabY
        self.width = width
        self.height = height
        self.display = display
    }

    /// Where the window goes on a screen whose usable area is `area` points
    /// (stage points: origin top-left, y down): against `edge`, with the
    /// point that was held as far along the edge as the pointer was, all of
    /// it on the screen.
    public func frame(in area: CGSize) -> CGRect {
        let w = min(max(width, 1), area.width)
        let h = min(max(height, 1), area.height)
        let fraction = min(max(along, 0), 1)
        func clamp(_ value: Double, _ upper: Double) -> Double { min(max(value, 0), max(upper, 0)) }
        let x, y: Double
        switch edge {
        case .left, .right:
            x = edge == .left ? 0 : area.width - w
            y = clamp(fraction * area.height - grabY, area.height - h)
        case .top, .bottom:
            y = edge == .top ? 0 : area.height - h
            x = clamp(fraction * area.width - grabX, area.width - w)
        }
        return CGRect(x: x.rounded(), y: y.rounded(), width: w.rounded(), height: h.rounded())
    }
}

/// Decides when a window dragged by its title bar has been held against
/// one edge of the screen long enough to be handed over.
///
/// The edge is the outer edge of the host's own displays on `side`: a point
/// where the pointer cannot go further because no other display continues
/// there. Pushing on, the pointer stays on that line and the window stops,
/// so time is what counts: once the pointer has been at the edge for
/// `dwell` seconds with the button still down, the window goes. Moving off
/// the edge starts the wait again; the button coming up ends it.
public struct EdgeDwell {
    public struct Grab: Equatable {
        public var windowID: UInt32
        /// The window's frame when the button went down.
        public var frame: CGRect
        public var press: CGPoint

        public init(windowID: UInt32, frame: CGRect, press: CGPoint) {
            self.windowID = windowID
            self.frame = frame
            self.press = press
        }
    }

    public struct Fire: Equatable {
        public var grab: Grab
        public var point: CGPoint
        /// How far along the edge the pointer is, 0 at the top or left end
        /// of the display it is on.
        public var along: Double
    }

    public var side: ScreenEdge
    /// The host's own displays in global coordinates (y down), without
    /// Paperboat's stage.
    public var displays: [CGRect]
    /// Only this display's edge, when it is known which display meets the
    /// other Mac.
    public var display: CGRect?
    /// Long enough that a window merely tidied up against the edge stays,
    /// short enough not to feel like waiting (0.6 s felt slow to the owner,
    /// 2026-11-26).
    public var dwell = 0.3
    /// How close to the edge the pointer must be. The pointer stops on the
    /// last point of the display; a little slack for a hand that trembles.
    public var tolerance = 2.0
    /// How far below its top edge a window can be grabbed by its title bar;
    /// see `WindowDragAssist.band`.
    public var band = 56.0

    private enum State: Equatable {
        case idle
        case holding(Grab)
        case atEdge(Grab, since: Double, point: CGPoint)
        /// Handed over already, or not a title bar: nothing until the button
        /// comes up.
        case done
    }
    private var state = State.idle

    public init(side: ScreenEdge, displays: [CGRect]) {
        self.side = side
        self.displays = displays
    }

    /// The left button went down at `point` on the window `windowID` whose
    /// frame is `frame`; nil when there is no window there.
    public mutating func press(at point: CGPoint, windowID: UInt32?, frame: CGRect?) {
        guard let windowID, let frame, frame.contains(point), point.y - frame.minY <= band else {
            state = .done
            return
        }
        state = .holding(Grab(windowID: windowID, frame: frame, press: point))
    }

    /// The pointer moved with the button down.
    public mutating func drag(to point: CGPoint, time: Double) -> Fire? {
        switch state {
        case .idle, .done:
            return nil
        case .holding(let grab):
            if along(point) != nil { state = .atEdge(grab, since: time, point: point) }
            return nil
        case .atEdge(let grab, let since, _):
            guard along(point) != nil else {
                state = .holding(grab)
                return nil
            }
            state = .atEdge(grab, since: since, point: point)
            return tick(time: time)
        }
    }

    /// Time passed without the pointer moving: someone holding it still
    /// against the edge produces no events.
    public mutating func tick(time: Double) -> Fire? {
        guard case .atEdge(let grab, let since, let point) = state, time - since >= dwell,
              let along = along(point) else { return nil }
        state = .done
        return Fire(grab: grab, point: point, along: along)
    }

    public mutating func release() {
        state = .idle
    }

    /// A title bar is held and not handed over yet.
    public var isHolding: Bool {
        if case .holding = state { return true }
        return false
    }

    /// When the wait at the edge started, while it lasts.
    public var waitingSince: Double? {
        if case .atEdge(_, let since, _) = state { return since }
        return nil
    }

    /// How far along the outer edge on `side` the point is, or nil when it
    /// is not on that edge.
    public func along(_ point: CGPoint) -> Double? {
        if let display, !display.insetBy(dx: -1, dy: -1).contains(point) { return nil }
        return OuterEdge.along(point, side: side, displays: displays, tolerance: tolerance)
    }
}

/// The outer edges of a set of displays: where the pointer cannot go on
/// because no other display continues there.
public enum OuterEdge {
    /// How far along the outer edge on `side` the point is (0 at the top or
    /// left end of its display, 1 at the other), or nil when it is not
    /// within `tolerance` points of that edge.
    public static func along(_ point: CGPoint, side: ScreenEdge, displays: [CGRect], tolerance: Double) -> Double? {
        guard let display = displays.first(where: { contains($0, point) }) else { return nil }
        let beyond: CGPoint
        let fraction: Double
        switch side {
        case .left:
            guard point.x - display.minX <= tolerance else { return nil }
            beyond = CGPoint(x: display.minX - 1, y: point.y)
            fraction = (point.y - display.minY) / display.height
        case .right:
            guard display.maxX - 1 - point.x <= tolerance else { return nil }
            beyond = CGPoint(x: display.maxX, y: point.y)
            fraction = (point.y - display.minY) / display.height
        case .top:
            guard point.y - display.minY <= tolerance else { return nil }
            beyond = CGPoint(x: point.x, y: display.minY - 1)
            fraction = (point.x - display.minX) / display.width
        case .bottom:
            guard display.maxY - 1 - point.y <= tolerance else { return nil }
            beyond = CGPoint(x: point.x, y: display.maxY)
            fraction = (point.x - display.minX) / display.width
        }
        guard !displays.contains(where: { $0.contains(beyond) }) else { return nil }
        return min(max(fraction, 0), 1)
    }

    /// The outer edge the point is at, if any.
    public static func side(of point: CGPoint, displays: [CGRect], tolerance: Double) -> ScreenEdge? {
        ScreenEdge.allCases.first { along(point, side: $0, displays: displays, tolerance: tolerance) != nil }
    }

    /// Like `CGRect.contains`, but the pointer can sit on the last point
    /// of a display, which events report as a fraction past it.
    private static func contains(_ display: CGRect, _ point: CGPoint) -> Bool {
        point.x >= display.minX && point.x < display.maxX + 0.5 && point.y >= display.minY && point.y < display.maxY + 0.5
    }
}

// MARK: - Which side the other Mac is on

/// The pointer left one Mac's screens at an outer edge, or came onto them at
/// one. Universal Control keeps the arrangement of the Macs to itself (stored
/// as hashes), and other shared-mouse programs have their own, so Paperboat
/// learns it the way the user shows it: the pointer leaves the host at its
/// right edge and at once arrives at the client's left edge, so the client
/// is to the host's right. Either way across teaches the same.
public struct PointerCrossing: Codable, Equatable {
    public enum Kind: String, Codable { case arrived, left }

    public var kind: Kind
    /// The outer edge it crossed.
    public var edge: ScreenEdge
    /// When, in seconds of the host's uptime: the last movement before the
    /// pointer left, the first one after it came.
    public var time: Double

    public init(kind: Kind, edge: ScreenEdge, time: Double) {
        self.kind = kind
        self.edge = edge
        self.time = time
    }
}

/// Finds where the pointer leaves and arrives on one Mac, from its
/// movements alone.
///
/// The pointer has been on the other Mac when it was still for `quiet`
/// seconds (Universal Control hides it and sends nothing more) or jumped
/// further than a hand moves it between two events (programs that hold it
/// in one place while it is away). It left when that happened right after
/// a movement at an outer edge, and arrived when the movement
/// after it is at one.
public struct PointerTrail {
    public var displays: [CGRect]
    public var quiet = 0.4
    /// More than a fast flick moves it from one event to the next.
    public var jump = 250.0
    /// The pointer stops on the edge as it leaves, but has often moved in
    /// a little by the first movement after it arrives.
    public var tolerance = 8.0

    private var last: (point: CGPoint, time: Double, edge: ScreenEdge?)?
    private var departed = false

    public init(displays: [CGRect]) {
        self.displays = displays
    }

    /// A movement; times are in seconds of the clock all crossings use.
    public mutating func moved(to point: CGPoint, time: Double) -> [PointerCrossing] {
        let edge = OuterEdge.side(of: point, displays: displays, tolerance: tolerance)
        var crossings: [PointerCrossing] = []
        let away: Bool
        if let last {
            away = time - last.time >= quiet || hypot(point.x - last.point.x, point.y - last.point.y) >= jump
            if away, !departed, let was = last.edge {
                crossings.append(PointerCrossing(kind: .left, edge: was, time: last.time))
            }
        } else {
            away = true
        }
        if away, let edge {
            crossings.append(PointerCrossing(kind: .arrived, edge: edge, time: time))
        }
        last = (point, time, edge)
        departed = false
        return crossings
    }

    /// Nothing moved: when the last movement was at an edge and that was
    /// `quiet` seconds ago, the pointer left there.
    public mutating func still(time: Double) -> PointerCrossing? {
        guard let last, !departed, let edge = last.edge, time - last.time >= quiet else { return nil }
        departed = true
        return PointerCrossing(kind: .left, edge: edge, time: last.time)
    }

    /// Whether `still` may have something to say `quiet` seconds after the
    /// last movement.
    public var lastAtEdge: Bool { !departed && last?.edge != nil }
}

/// Pairs the host's crossings with the client's: a departure on one Mac and
/// an arrival at the opposite edge of the other, soon after. Gives the side
/// of the host's screens the client is on.
public struct CrossingMatcher {
    /// How long after the departure the arrival may come.
    public var window = 1.0
    /// How much earlier it may seem to come: the two clocks are matched to
    /// within a few milliseconds over a local network.
    public var slack = 0.2
    /// Crossings older than this are forgotten.
    public var memory = 10.0

    private var host: [PointerCrossing] = []
    private var client: [PointerCrossing] = []

    public init() {}

    /// A crossing on the host.
    public mutating func host(_ crossing: PointerCrossing) -> ScreenEdge? {
        forget(before: crossing.time)
        if let index = client.lastIndex(where: { fits(crossing, $0) }) {
            client.remove(at: index)
            return crossing.edge
        }
        host.append(crossing)
        return nil
    }

    /// A crossing on the client, its time already in the host's clock.
    public mutating func client(_ crossing: PointerCrossing) -> ScreenEdge? {
        forget(before: crossing.time)
        if let index = host.lastIndex(where: { fits(crossing, $0) }) {
            return host.remove(at: index).edge
        }
        client.append(crossing)
        return nil
    }

    private mutating func forget(before time: Double) {
        let newest = max(time, host.last?.time ?? 0, client.last?.time ?? 0)
        host.removeAll { newest - $0.time > memory }
        client.removeAll { newest - $0.time > memory }
    }

    private func fits(_ a: PointerCrossing, _ b: PointerCrossing) -> Bool {
        guard a.kind != b.kind, a.edge == b.edge.opposite else { return false }
        let (left, arrived) = a.kind == .left ? (a, b) : (b, a)
        let gap = arrived.time - left.time
        return gap >= -slack && gap <= window
    }
}
