#if os(macOS)
import AppKit

/// The ferry of the apps' icon, seen from the side, as a template image for
/// the menu bar (Scripts/mac-icon.swift draws the same boat for the icons,
/// in its small-size shapes). SF Symbols' own ferry is not the one of the
/// icon (the owner, 2026-11-25: use the icon's side view).
public enum FerryGlyph {
    /// A template image `points` tall and as wide, the boat on a line of water.
    public static func menuBar(points: CGFloat = 18) -> NSImage {
        let image = NSImage(size: NSSize(width: points, height: points), flipped: false) { rect in
            // The icon's 1024 design space: the boat spans 192…846 across,
            // the water's top is at 270, the funnel's top at 668.
            let left: CGFloat = 150, right: CGFloat = 890, bottom: CGFloat = 226, top: CGFloat = 668
            let k = rect.width / (right - left)
            let lift = (rect.height - (top - bottom) * k) / 2
            func p(_ x: CGFloat, _ y: CGFloat) -> NSPoint { NSPoint(x: (x - left) * k, y: (y - bottom) * k + lift) }
            func shape(_ points: [(CGFloat, CGFloat)]) {
                let path = NSBezierPath()
                path.move(to: p(points[0].0, points[0].1))
                for point in points.dropFirst() { path.line(to: p(point.0, point.1)) }
                path.close()
                path.fill()
            }
            NSColor.black.setFill()
            shape([(192, 300), (730, 300), (846, 466), (192, 466)])        // hull
            shape([(250, 454), (716, 454), (686, 556), (250, 556)])        // lower deck
            shape([(470, 544), (654, 544), (628, 628), (470, 628)])        // bridge
            shape([(318, 544), (404, 544), (384, 668), (298, 668)])        // funnel
            shape([(150, 226), (890, 226), (890, 268), (150, 268)])        // water
            return true
        }
        image.isTemplate = true
        image.accessibilityDescription = "Ferry"
        return image
    }
}
#endif
