import AppKit
import PaperboatKit

/// Selects this Mac's input source for the client, so that the app that has
/// the keyboard really gets it.
///
/// A keyboard layout can simply be selected. An input method cannot: when
/// another process selects one, macOS shows it in the menu bar, but the app
/// that has the keyboard may go on typing what it typed before, until it is
/// activated again. (Known for years; the tools that switch input sources
/// from a command line work around it the same way.) So after selecting an
/// input method the host takes the keyboard itself for a moment, with a
/// window nobody sees, and hands it back.
///
/// Main thread only. One for the whole host: a session that ends hands the
/// keyboard back after it is gone.
final class InputSourceSwitch {
    static let shared = InputSourceSwitch()

    /// How long the host keeps the keyboard. Shorter, and the app coming
    /// back may still find the old input source.
    private static let hold = 0.15

    private var window: NSWindow?
    /// The app to hand the keyboard back to, while the host has it.
    private var owner: NSRunningApplication?
    private var turn = 0

    @discardableResult
    func select(_ id: String) -> Bool {
        let changes = InputSource.currentID != id
        guard InputSource.select(id) else { return false }
        guard changes, let now = InputSource.currentID, !InputSource.isKeyboardLayout(now) else { return true }
        let me = NSRunningApplication.current
        if owner == nil {
            guard let front = NSWorkspace.shared.frontmostApplication, front != me else { return true }
            owner = front
            NSApp.activate(ignoringOtherApps: true)
            keyWindow().makeKeyAndOrderFront(nil)
        }
        // Counted from the last selection: two in a row share one turn.
        turn += 1
        let mine = turn
        DispatchQueue.main.asyncAfter(deadline: .now() + Self.hold) { [self] in
            guard mine == turn, let owner else { return }
            let took = NSApp.isActive
            window?.orderOut(nil)
            self.owner = nil
            if !owner.isTerminated { owner.activate() }
            Log.info("input source: \(now) handed to \(owner.localizedName ?? "?")\(took ? "" : " (the host did not get the keyboard)")")
        }
        return true
    }

    private func keyWindow() -> NSWindow {
        if let window { return window }
        let window = KeyWindow(contentRect: NSRect(x: 0, y: 0, width: 3, height: 3), styleMask: .borderless,
                               backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.isOpaque = false
        window.backgroundColor = .clear
        window.alphaValue = 0
        window.hasShadow = false
        window.ignoresMouseEvents = true
        window.level = .screenSaver
        window.collectionBehavior = [.canJoinAllSpaces, .transient, .ignoresCycle]
        // On the main display, never on the stage: there it would be in
        // the picture's way.
        if let main = NSScreen.screens.first { window.setFrameOrigin(main.frame.origin) }
        self.window = window
        return window
    }

    /// A window without a title bar takes the keyboard only if it says so.
    private final class KeyWindow: NSWindow {
        override var canBecomeKey: Bool { true }
    }
}
