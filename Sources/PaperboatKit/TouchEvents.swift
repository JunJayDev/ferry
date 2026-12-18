#if os(macOS)
import CoreGraphics

/// The events a Mac's own trackpad and keyboard would have produced for
/// what fingers did on a phone's glass. A phone has no such events to send,
/// so the host builds them here from plain numbers.
public enum TouchEvents {
    /// A step of scrolling: continuous, in points, with its place in the
    /// gesture, so that lists rubber-band and coast as they do on a Mac.
    /// Positive values move the content down and to the right.
    public static func scroll(_ phase: ScrollEvent.Phase, dx: Int32, dy: Int32, source: CGEventSource?) -> CGEvent? {
        guard let event = CGEvent(scrollWheelEvent2Source: source, units: .pixel, wheelCount: 2,
                                  wheel1: dy, wheel2: dx, wheel3: 0) else { return nil }
        let phases: (scroll: Int64, momentum: Int64)
        switch phase {
        case .began: phases = (1, 0)
        case .changed: phases = (2, 0)
        case .ended: phases = (4, 0)
        case .cancelled: phases = (8, 0)
        case .momentumBegan: phases = (0, 1)
        case .momentum: phases = (0, 2)
        case .momentumEnded: phases = (0, 3)
        }
        event.setIntegerValueField(.scrollWheelEventIsContinuous, value: 1)
        event.setIntegerValueField(.scrollWheelEventScrollPhase, value: phases.scroll)
        event.setIntegerValueField(.scrollWheelEventMomentumPhase, value: phases.momentum)
        return event
    }

    /// A step of a pinch. Gesture events have no public constructor; these
    /// are the fields the system itself fills in: the event type (29,
    /// gesture), 110 the kind of gesture (8, magnify), 113 its amount, 132
    /// its phase.
    public static func magnify(_ phase: MagnifyEvent.Phase, by amount: Double) -> CGEvent? {
        guard let event = CGEvent(source: nil), let gesture = CGEventType(rawValue: 29),
              let kind = CGEventField(rawValue: 110), let value = CGEventField(rawValue: 113),
              let phaseField = CGEventField(rawValue: 132) else { return nil }
        event.type = gesture
        event.setIntegerValueField(kind, value: 8)
        event.setDoubleValueField(value, value: amount)
        event.setIntegerValueField(phaseField, value: phase == .began ? 1 : phase == .changed ? 2 : 4)
        return event
    }

    /// A key event that carries `text` itself, so that neither the keyboard
    /// layout nor an input method has a say in what is typed. No modifiers,
    /// whatever is held: this is text, not a shortcut.
    public static func text(_ text: String, down: Bool, source: CGEventSource?) -> CGEvent? {
        guard let event = CGEvent(keyboardEventSource: source, virtualKey: 0, keyDown: down) else { return nil }
        var units = Array(text.utf16)
        event.flags = []
        event.keyboardSetUnicodeString(stringLength: units.count, unicodeString: &units)
        return event
    }
}
#endif
