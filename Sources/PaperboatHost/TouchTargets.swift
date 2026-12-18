import AppKit
import ApplicationServices
import PaperboatKit

/// Finds what a finger meant to press.
///
/// A Mac's controls are sized for a pointer: a toolbar button is a third of
/// the width of a fingertip. When a tap comes down on nothing that takes a
/// click (a toolbar's background, the space between two buttons, a label),
/// accessibility is asked what is around it, and the click goes to the
/// nearest control within reach. A tap that is already on a control, or on
/// content such as a text view, a list or a web page, is left exactly where
/// it was.
enum TouchTargets {
    /// Things that take a click: when the tap is on one of these, or a
    /// neighbour is one of these, that is the target.
    private static let controls: Set<String> = [
        "AXButton", "AXCheckBox", "AXRadioButton", "AXPopUpButton", "AXMenuButton", "AXLink",
        "AXDisclosureTriangle", "AXIncrementor", "AXSlider", "AXComboBox", "AXTextField", "AXColorWell",
        "AXMenuItem", "AXMenuBarItem", "AXSwitch", "AXToggle", "AXTab", "AXSegmentedControl",
    ]
    /// Things a click does little or nothing to. Only a tap on one of these
    /// may be moved to a neighbour.
    private static let background: Set<String> = [
        "AXWindow", "AXGroup", "AXToolbar", "AXSplitGroup", "AXTabGroup", "AXStaticText", "AXLayoutArea",
        "AXSheet", "AXDrawer", "AXUnknown", "AXImage", "AXTitleBar", "AXGenericElement",
    ]
    /// The longest the search may take. A tap must not feel late.
    private static let budget = 0.06

    private static let system: AXUIElement = {
        let element = AXUIElementCreateSystemWide()
        // An app that does not answer must not hold up the click.
        AXUIElementSetMessagingTimeout(element, 0.12)
        return element
    }()

    /// Where to click for a finger at `point` (global coordinates) that may
    /// have meant anything up to `reach` points away.
    static func landing(for point: CGPoint, reach: Double, inside bounds: CGRect) -> CGPoint {
        let started = uptime()
        let (under, answered) = element(at: point)
        guard answered else { return point }
        if let under {
            guard !isControl(under), background.contains(role(under)) else { return point }
        }

        var best: (frame: CGRect, distance: Double)?
        var seen: [AXUIElement] = []
        // Nearer first: a ring at half the reach, then one at all of it.
        search: for radius in [reach / 2, reach] {
            for step in 0..<8 {
                guard uptime() - started < budget else { break search }
                let angle = Double(step) * .pi / 4
                let probe = CGPoint(x: point.x + cos(angle) * radius, y: point.y + sin(angle) * radius)
                guard bounds.contains(probe) else { continue }
                let (found, answered) = element(at: probe)
                guard answered else { break search }
                guard let found, !seen.contains(where: { CFEqual($0, found) }) else { continue }
                seen.append(found)
                guard isControl(found), let frame = frame(found), frame.width >= 2, frame.height >= 2 else { continue }
                let distance = hypot(max(frame.minX - point.x, 0, point.x - frame.maxX),
                                     max(frame.minY - point.y, 0, point.y - frame.maxY))
                if distance <= reach, distance < best?.distance ?? .infinity { best = (frame, distance) }
            }
            if best != nil { break }
        }
        guard let best else { return point }
        // A little way in from the control's edge, as near the finger as that allows.
        let inside = best.frame.insetBy(dx: min(4, best.frame.width / 2), dy: min(4, best.frame.height / 2))
        return CGPoint(x: min(max(point.x, inside.minX), inside.maxX),
                       y: min(max(point.y, inside.minY), inside.maxY))
    }

    /// The deepest accessibility element at a point. `answered` is false
    /// when the app there did not answer in time: stop asking it.
    private static func element(at point: CGPoint) -> (element: AXUIElement?, answered: Bool) {
        var found: AXUIElement?
        let result = AXUIElementCopyElementAtPosition(system, Float(point.x), Float(point.y), &found)
        switch result {
        case .success: return (found, true)
        case .cannotComplete: return (nil, false)
        default: return (nil, true)
        }
    }

    private static func role(_ element: AXUIElement) -> String {
        attribute(element, kAXRoleAttribute) ?? ""
    }

    private static func isControl(_ element: AXUIElement) -> Bool {
        if controls.contains(role(element)) { return true }
        // Whatever it calls itself, something that can be pressed is a control.
        var names: CFArray?
        guard AXUIElementCopyActionNames(element, &names) == .success, let names = names as? [String] else { return false }
        return names.contains(kAXPressAction as String)
    }

    private static func frame(_ element: AXUIElement) -> CGRect? {
        guard let position: AXValue = attribute(element, kAXPositionAttribute),
              let size: AXValue = attribute(element, kAXSizeAttribute) else { return nil }
        var origin = CGPoint.zero, extent = CGSize.zero
        guard AXValueGetValue(position, .cgPoint, &origin), AXValueGetValue(size, .cgSize, &extent) else { return nil }
        return CGRect(origin: origin, size: extent)
    }

    private static func attribute<T>(_ element: AXUIElement, _ name: String) -> T? {
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, name as CFString, &value) == .success else { return nil }
        return value as? T
    }
}
