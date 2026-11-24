import CoreGraphics

/// Decides when the host has to move a window itself.
///
/// A window is dragged by its title bar in one of two ways. With an ordinary
/// title bar the system does it: the press lands in a part of the window the
/// system knows it may drag. An app that draws its own title bar (Chromium
/// and everything built on it, Electron apps among them) gets the press like
/// any other and then asks the system to start a drag for it. On macOS 27
/// that request is not honoured for presses that did not come from a real
/// mouse, and by reports often not for those that did: the app goes on
/// receiving the drag and its window stays where it is.
///
/// So the host watches each press near the top of a window. When the pointer
/// has moved and the window has not followed, and the press was not on a
/// button, a tab or a text field, the host moves the window with the pointer
/// until the button comes up.
public struct WindowDragAssist {
    public enum Step: Equatable {
        case none
        /// Find out where the window is now and what was under the press,
        /// and say so with `verdict`.
        case check
        /// Put the window's top-left corner here.
        case move(CGPoint)
    }

    /// How far below its top edge a window can be grabbed. Title bars an app
    /// draws itself are between 28 and about 50 points high.
    public var band = 56.0
    /// The pointer must have moved this far for it to be a drag at all.
    public var threshold = 4.0
    /// How long the window is given to follow by itself, as it does at once
    /// when the system drags it, before the question is asked.
    public var patience = 0.05

    private enum State {
        case idle
        /// A press that may be a grab: where, on a window that was there, and
        /// when the pointer first moved far enough.
        case watching(press: CGPoint, window: CGRect, movedAt: Double?)
        case asking(press: CGPoint, window: CGRect)
        case moving(press: CGPoint, window: CGRect)
    }
    private var state = State.idle
    private var pointer = CGPoint.zero

    public init() {}

    /// The left button went down at `point`; `window` is the frame of the
    /// window there, nil when there is none. Same coordinates for both, y
    /// down.
    public mutating func press(at point: CGPoint, window: CGRect?) {
        pointer = point
        guard let window, window.contains(point), point.y - window.minY <= band else {
            state = .idle
            return
        }
        state = .watching(press: point, window: window, movedAt: nil)
    }

    public mutating func drag(to point: CGPoint, time: Double) -> Step {
        pointer = point
        switch state {
        case .idle, .asking:
            return .none
        case .watching(let press, let window, let movedAt):
            guard hypot(point.x - press.x, point.y - press.y) >= threshold else { return .none }
            guard let movedAt else {
                state = .watching(press: press, window: window, movedAt: time)
                return .none
            }
            guard time - movedAt >= patience else { return .none }
            state = .asking(press: press, window: window)
            return .check
        case .moving(let press, let window):
            return .move(origin(of: window, press: press))
        }
    }

    /// The answer to `check`: the window's frame now (nil: gone), and whether
    /// the press was on something that takes a press itself.
    public mutating func verdict(windowNow: CGRect?, onControl: Bool) -> Step {
        guard case .asking(let press, let window) = state else { return .none }
        // Moved or resized: the system or the app is dragging it already.
        guard let windowNow, windowNow == window, !onControl else {
            state = .idle
            return .none
        }
        state = .moving(press: press, window: window)
        return .move(origin(of: window, press: press))
    }

    /// The button came up. Returns the last place for the window, when it
    /// was this that moved it.
    public mutating func release() -> Step {
        defer { state = .idle }
        if case .moving(let press, let window) = state { return .move(origin(of: window, press: press)) }
        return .none
    }

    public var isMoving: Bool {
        if case .moving = state { return true }
        return false
    }

    private func origin(of window: CGRect, press: CGPoint) -> CGPoint {
        CGPoint(x: window.minX + pointer.x - press.x, y: window.minY + pointer.y - press.y)
    }

    /// What an app's own description of the thing under a press says about
    /// it: these take a press themselves, so a drag that starts on one is
    /// theirs. Everything else in a title bar is background: the bar itself,
    /// groups, the title's text.
    public static func takesPress(role: String) -> Bool {
        controls.contains(role)
    }

    private static let controls: Set<String> = [
        "AXButton", "AXMenuButton", "AXPopUpButton", "AXCheckBox", "AXRadioButton", "AXTextField", "AXTextArea",
        "AXComboBox", "AXSlider", "AXScrollBar", "AXValueIndicator", "AXLink", "AXImage", "AXIncrementor",
        "AXDisclosureTriangle", "AXColorWell", "AXMenuItem", "AXMenuBarItem", "AXRow", "AXCell", "AXOutline",
        "AXTable", "AXList", "AXSegmentedControl", "AXTab", "AXHandle", "AXSplitter", "AXDockItem",
    ]
}
