#if os(macOS)
import AppKit
import SwiftUI
import XCTest
@testable import PaperboatKit

/// The window list's scroll bars float over the cards, also where the system
/// would give them a lane of their own (a mouse plugged in).
final class OverlayScrollersTests: XCTestCase {
    @MainActor
    func testScrollViewKeepsOverlayScrollersWhenTheSystemPrefersLegacy() throws {
        let content = ScrollView {
            VStack(spacing: 0) {
                ForEach(0..<60, id: \.self) { Text("Row \($0)").frame(height: 30) }
            }
            .overlayScrollers()
        }
        let host = NSHostingView(rootView: content)
        // Never ordered front: nothing appears on the screen.
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 300, height: 200),
                              styleMask: [.titled], backing: .buffered, defer: true)
        window.contentView = host
        host.layoutSubtreeIfNeeded()
        RunLoop.main.run(until: Date().addingTimeInterval(0.2))

        let scrollView = try XCTUnwrap(Self.scrollView(in: host))
        XCTAssertEqual(scrollView.scrollerStyle, .overlay)

        // What AppKit does when a mouse comes: the system's style on every
        // scroll view, then the notification.
        scrollView.scrollerStyle = .legacy
        NotificationCenter.default.post(name: NSScroller.preferredScrollerStyleDidChangeNotification, object: nil)
        RunLoop.main.run(until: Date().addingTimeInterval(0.2))
        XCTAssertEqual(scrollView.scrollerStyle, .overlay)
    }

    private static func scrollView(in view: NSView) -> NSScrollView? {
        if let scrollView = view as? NSScrollView { return scrollView }
        for subview in view.subviews {
            if let found = scrollView(in: subview) { return found }
        }
        return nil
    }
}
#endif
