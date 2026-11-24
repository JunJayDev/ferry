#if os(macOS)
import Carbon
import Foundation

/// The keyboard layout or input method in use ("ABC", "Pinyin – Simplified"…).
/// Main thread only: the underlying API is not thread safe.
public enum InputSource {
    /// Posted (by the system, to every app) when the user switches.
    public static let changedNotification = Notification.Name(kTISNotifySelectedKeyboardInputSourceChanged as String)

    public static var currentID: String? {
        guard let source = TISCopyCurrentKeyboardInputSource()?.takeRetainedValue() else { return nil }
        return id(of: source)
    }

    private static func id(of source: TISInputSource) -> String? {
        guard let pointer = TISGetInputSourceProperty(source, kTISPropertyInputSourceID) else { return nil }
        return Unmanaged<CFString>.fromOpaque(pointer).takeUnretainedValue() as String
    }

    /// Whether this is a plain keyboard layout, as opposed to an input
    /// method (Pinyin, Kana…) or one of an input method's modes.
    public static func isKeyboardLayout(_ wanted: String) -> Bool {
        let filter = [kTISPropertyInputSourceID as String: wanted] as CFDictionary
        guard let list = TISCreateInputSourceList(filter, false)?.takeRetainedValue() as? [TISInputSource],
              let source = list.first,
              let pointer = TISGetInputSourceProperty(source, kTISPropertyInputSourceType) else {
            return wanted.contains(".keylayout.")
        }
        let type = Unmanaged<CFString>.fromOpaque(pointer).takeUnretainedValue()
        return CFEqual(type, kTISTypeKeyboardLayout)
    }

    /// Switches to the input source with this identifier if this Mac has it
    /// enabled. When it does not and the wanted one is a plain keyboard
    /// layout, switches to this Mac's own Latin layout instead, so that
    /// "typing letters" on one side never meets an input method on the other.
    @discardableResult
    public static func select(_ wanted: String) -> Bool {
        if currentID == wanted { return true }
        let filter = [kTISPropertyInputSourceID as String: wanted] as CFDictionary
        if let list = TISCreateInputSourceList(filter, false)?.takeRetainedValue() as? [TISInputSource],
           let source = list.first {
            return TISSelectInputSource(source) == noErr
        }
        if wanted.hasPrefix("com.apple.keylayout."),
           let latin = TISCopyCurrentASCIICapableKeyboardLayoutInputSource()?.takeRetainedValue() {
            return TISSelectInputSource(latin) == noErr
        }
        return false
    }
}
#endif
