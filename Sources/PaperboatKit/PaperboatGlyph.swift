#if os(macOS)
import AppKit

/// The ferry of the apps' icon, seen from the side, as a template image for
/// the menu bar (Scripts/mac-icon.swift draws the same boat for the icons).
/// SF Symbols' own ferry is not the one of the icon (the owner, 2026-11-25:
/// use the icon's side view). No water under it, the icon's two bands of windows, and
/// as wide as the menu bar allows (the owner, 2026-11-26).
public enum PaperboatGlyph {
    /// A template image `width` points wide, as tall as the boat needs.
    public static func menuBar(width: CGFloat = 22) -> NSImage {
        // The icon's 1024 design space: the boat spans 192…846 across and
        // 300…668 up, from the keel to the funnel's top.
        let left: CGFloat = 192, right: CGFloat = 846, bottom: CGFloat = 300, top: CGFloat = 668
        let k = width / (right - left)
        let size = NSSize(width: width, height: ((top - bottom) * k).rounded(.up))
        let image = NSImage(size: size, flipped: false) { rect in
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
            // The icon's two bands of windows, cut out: one along the deck,
            // one in the bridge (Scripts/mac-icon.swift, full detail).
            NSGraphicsContext.current?.compositingOperation = .clear
            func band(_ x0: CGFloat, _ y0: CGFloat, _ x1: CGFloat, _ y1: CGFloat, _ r: CGFloat) {
                let a = p(x0, y0), b = p(x1, y1)
                NSBezierPath(roundedRect: NSRect(x: a.x, y: a.y, width: b.x - a.x, height: b.y - a.y),
                             xRadius: r * k, yRadius: r * k).fill()
            }
            band(288, 492, 652, 528, 18)
            band(500, 578, 604, 606, 14)
            return true
        }
        image.isTemplate = true
        image.accessibilityDescription = "Paperboat"
        return image
    }
}
#endif
