import AppKit
import ApplicationServices
import PaperboatKit

/// Reads another app's menu bar through accessibility, and chooses items in
/// it. This is what lets the client show the remote app's menus in its own
/// menu bar.
enum MenuReader {
    private static let attributes = [
        kAXTitleAttribute, kAXEnabledAttribute, kAXMenuItemMarkCharAttribute, kAXMenuItemCmdCharAttribute,
        kAXMenuItemCmdModifiersAttribute, kAXMenuItemCmdGlyphAttribute, kAXMenuItemCmdVirtualKeyAttribute,
        kAXChildrenAttribute,
    ] as CFArray

    private static let maxDepth = 4
    private static let maxEntries = 4000

    static func read(pid: pid_t) -> MenuBar? {
        let app = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(app, 1.0)
        guard let bar: AXUIElement = attribute(app, kAXMenuBarAttribute),
              let titles: [AXUIElement] = attribute(bar, kAXChildrenAttribute) else { return nil }
        var budget = maxEntries
        // The first item is the Apple menu, which belongs to the host itself.
        let menus = titles.dropFirst().map { entry(for: $0, depth: 1, budget: &budget) }
        let name = NSRunningApplication(processIdentifier: pid)?.localizedName ?? ""
        return MenuBar(pid: pid, app: name, menus: menus)
    }

    private static func entry(for element: AXUIElement, depth: Int, budget: inout Int) -> MenuEntry {
        budget -= 1
        var raw: CFArray?
        AXUIElementCopyMultipleAttributeValues(element, attributes, AXCopyMultipleAttributeOptions(rawValue: 0), &raw)
        let values = (raw as? [Any]) ?? []
        func value<T>(_ index: Int) -> T? { index < values.count ? values[index] as? T : nil }

        let title: String = value(0) ?? ""
        let enabled = (value(1) as NSNumber?)?.boolValue ?? true
        let mark: String? = value(2)
        let character: String? = value(3)
        let axModifiers = (value(4) as NSNumber?)?.intValue ?? 0
        let glyph = (value(5) as NSNumber?)?.intValue
        let virtualKey = (value(6) as NSNumber?)?.intValue

        var children: [MenuEntry]?
        // A menu bar title or an item with a submenu has one child, the menu.
        if let kids: [AXUIElement] = value(7), let menu = kids.first {
            if depth < maxDepth, budget > 0, let items: [AXUIElement] = attribute(menu, kAXChildrenAttribute) {
                children = items.prefix(max(budget, 0)).map { entry(for: $0, depth: depth + 1, budget: &budget) }
            } else {
                children = []
            }
        }

        let key = character.flatMap { $0.isEmpty ? nil : $0.lowercased() } ?? specialKey(glyph: glyph, virtualKey: virtualKey)
        var modifiers: NSEvent.ModifierFlags = []
        if key != nil {
            // Accessibility's own encoding: bit 0 shift, 1 option, 2 control,
            // and bit 3 set means "no command key".
            if axModifiers & 8 == 0 { modifiers.insert(.command) }
            if axModifiers & 1 != 0 { modifiers.insert(.shift) }
            if axModifiers & 2 != 0 { modifiers.insert(.option) }
            if axModifiers & 4 != 0 { modifiers.insert(.control) }
        }
        return MenuEntry(title: title, enabled: enabled, mark: mark.flatMap { $0.isEmpty ? nil : $0 },
                         key: key, modifiers: modifiers.rawValue,
                         separator: title.isEmpty && children == nil, children: children)
    }

    /// Shortcuts on keys that have no character of their own.
    private static func specialKey(glyph: Int?, virtualKey: Int?) -> String? {
        switch virtualKey {
        case 0x24: return "\r"
        case 0x30: return "\t"
        case 0x31: return " "
        case 0x33: return "\u{8}"
        case 0x35: return "\u{1B}"
        case 0x75: return "\u{7F}"
        case 0x7B: return String(UnicodeScalar(NSLeftArrowFunctionKey)!)
        case 0x7C: return String(UnicodeScalar(NSRightArrowFunctionKey)!)
        case 0x7D: return String(UnicodeScalar(NSDownArrowFunctionKey)!)
        case 0x7E: return String(UnicodeScalar(NSUpArrowFunctionKey)!)
        default: break
        }
        switch glyph {
        case 0x02: return "\t"
        case 0x04, 0x0B: return "\r"
        case 0x09: return " "
        case 0x17: return "\u{8}"
        case 0x1B: return "\u{1B}"
        case 0x0A: return "\u{7F}"
        case 0x64: return String(UnicodeScalar(NSLeftArrowFunctionKey)!)
        case 0x65: return String(UnicodeScalar(NSRightArrowFunctionKey)!)
        case 0x68: return String(UnicodeScalar(NSUpArrowFunctionKey)!)
        case 0x6A: return String(UnicodeScalar(NSDownArrowFunctionKey)!)
        default: return nil
        }
    }

    /// Chooses the item at `path`. Each step must still carry the title the
    /// client saw; if the menu was rearranged, the item is looked up by title
    /// among its siblings instead, and if it is gone nothing is chosen.
    static func choose(pid: pid_t, path: [Int], titles: [String]) -> Bool {
        guard path.count == titles.count, !path.isEmpty else { return false }
        let app = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(app, 1.0)
        guard let bar: AXUIElement = attribute(app, kAXMenuBarAttribute),
              let top: [AXUIElement] = attribute(bar, kAXChildrenAttribute) else { return false }
        var siblings = Array(top.dropFirst())
        var target: AXUIElement?
        for (level, index) in path.enumerated() {
            let wanted = titles[level]
            func title(_ element: AXUIElement) -> String { attribute(element, kAXTitleAttribute) ?? "" }
            let element: AXUIElement
            if index < siblings.count, title(siblings[index]) == wanted {
                element = siblings[index]
            } else if let found = siblings.first(where: { title($0) == wanted }) {
                element = found
            } else {
                return false
            }
            target = element
            if level < path.count - 1 {
                guard let kids: [AXUIElement] = attribute(element, kAXChildrenAttribute), let menu = kids.first,
                      let items: [AXUIElement] = attribute(menu, kAXChildrenAttribute) else { return false }
                siblings = items
            }
        }
        guard let target else { return false }
        return AXUIElementPerformAction(target, kAXPressAction as CFString) == .success
    }

    private static func attribute<T>(_ element: AXUIElement, _ name: String) -> T? {
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, name as CFString, &value) == .success else { return nil }
        return value as? T
    }
}
