import CoreGraphics
import Foundation

/// Reading a window's outline from a picture of its opacity: `alpha` holds
/// `width` x `height` bytes, top row first, 0 transparent to 255 opaque.
public enum Outline {
    /// Whether the window is solid everywhere except near its four corners
    /// and along its edges, with edges that look the same along their length:
    /// the shape that four corner patches can describe at any size.
    ///
    /// A menu is not: its window is much larger than the menu it shows.
    public static func isRoundedRectangle(_ alpha: [UInt8], width: Int, height: Int, corner: Int) -> Bool {
        guard width > corner * 2, height > corner * 2, alpha.count == width * height else { return false }
        let step = 3
        // The inside.
        for y in stride(from: corner, to: height - corner, by: step) {
            for x in stride(from: corner, to: width - corner, by: step) where alpha[y * width + x] < 250 {
                return false
            }
        }
        func close(_ a: UInt8, _ b: UInt8) -> Bool { abs(Int(a) - Int(b)) <= 10 }
        // Top and bottom edges: every column like the one in the middle.
        for y in Array(0..<corner) + Array((height - corner)..<height) {
            let reference = alpha[y * width + width / 2]
            for x in stride(from: corner, to: width - corner, by: step) where !close(alpha[y * width + x], reference) {
                return false
            }
        }
        // Left and right edges: every row like the one in the middle.
        for x in Array(0..<corner) + Array((width - corner)..<width) {
            let reference = alpha[(height / 2) * width + x]
            for y in stride(from: corner, to: height - corner, by: step) where !close(alpha[y * width + x], reference) {
                return false
            }
        }
        return true
    }

    /// Opacity below this is a shadow the window draws around itself (a menu
    /// on macOS 27 reaches about 34 at its edge), not the window.
    public static let shadowCeiling = 48

    /// The opacity to cut the local window with: the window's own, without
    /// the shadow it draws around itself. The local window casts its own
    /// shadow; keeping the remote one would show a faint rim of whatever was
    /// behind the window on the other Mac.
    public static func withoutShadow(_ alpha: [UInt8]) -> [UInt8] {
        alpha.map { withoutShadow($0) }
    }

    public static func withoutShadow(_ value: UInt8) -> UInt8 {
        let level = Int(value) - shadowCeiling
        return level <= 0 ? 0 : UInt8(level * 255 / (255 - shadowCeiling))
    }

    /// How far in from each edge of its window a pop-up's bubble lies, in
    /// points. On macOS 27 a pop-up (NSPopover) is glass, and its window is
    /// larger than the bubble on every side: room for the arrow and the
    /// glass's shadow. Read from AppKit's own pop-up (the outline path of its
    /// glass); Calendar's pop-ups measure the same on the iPad.
    public static let popUpMargin = 13.0

    /// One corner of that bubble, from the end of the top edge to the start
    /// of the left one, as offsets from the corner in points: three curves of
    /// a continuous corner of radius 20, as AppKit draws it.
    private static let popUpCorner: [(CGPoint, CGPoint, CGPoint)] = [
        (CGPoint(x: 21.8, y: 0), CGPoint(x: 17.4, y: 0), CGPoint(x: 12.6, y: 1.5)),
        (CGPoint(x: 7.5, y: 3.4), CGPoint(x: 3.4, y: 7.5), CGPoint(x: 1.5, y: 12.6)),
        (CGPoint(x: 0, y: 17.4), CGPoint(x: 0, y: 21.8), CGPoint(x: 0, y: 30.6)),
    ]
    private static let popUpCornerSize = 30.6

    /// The opacity of a pop-up's bubble in a window of `width` x `height`
    /// pixels at `scale`, top row first: what to cut the window with when its
    /// pictures show the glass over the whole frame. Its arrow, on whichever
    /// side the pop-up points from, is left out. Nil for a window too small to
    /// hold a bubble (one still growing in).
    public static func popUpBubble(width: Int, height: Int, scale: Double) -> [UInt8]? {
        let margin = popUpMargin * scale, corner = popUpCornerSize * scale
        let bubble = CGRect(x: margin, y: margin, width: Double(width) - 2 * margin, height: Double(height) - 2 * margin)
        guard width > 0, height > 0, bubble.width > 2 * corner, bubble.height > 2 * corner else { return nil }
        var alpha = [UInt8](repeating: 0, count: width * height)
        let drawn = alpha.withUnsafeMutableBytes { bytes -> Bool in
            guard let context = CGContext(data: bytes.baseAddress, width: width, height: height, bitsPerComponent: 8,
                                          bytesPerRow: width, space: CGColorSpaceCreateDeviceGray(),
                                          bitmapInfo: CGImageAlphaInfo.alphaOnly.rawValue) else { return false }
            // Each corner as the top-left one, turned: `x` runs along the
            // edge before the corner, `y` along the one after it.
            let corners: [(CGPoint, CGVector, CGVector)] = [
                (CGPoint(x: bubble.minX, y: bubble.maxY), CGVector(dx: 1, dy: 0), CGVector(dx: 0, dy: -1)),
                (CGPoint(x: bubble.minX, y: bubble.minY), CGVector(dx: 0, dy: 1), CGVector(dx: 1, dy: 0)),
                (CGPoint(x: bubble.maxX, y: bubble.minY), CGVector(dx: -1, dy: 0), CGVector(dx: 0, dy: 1)),
                (CGPoint(x: bubble.maxX, y: bubble.maxY), CGVector(dx: 0, dy: -1), CGVector(dx: -1, dy: 0)),
            ]
            let path = CGMutablePath()
            for (index, (origin, along, across)) in corners.enumerated() {
                func point(_ offset: CGPoint) -> CGPoint {
                    CGPoint(x: origin.x + (offset.x * along.dx + offset.y * across.dx) * scale,
                            y: origin.y + (offset.x * along.dy + offset.y * across.dy) * scale)
                }
                let start = point(CGPoint(x: popUpCornerSize, y: 0))
                if index == 0 { path.move(to: start) } else { path.addLine(to: start) }
                for (first, second, end) in popUpCorner {
                    path.addCurve(to: point(end), control1: point(first), control2: point(second))
                }
            }
            path.closeSubpath()
            context.addPath(path)
            context.fillPath()
            return true
        }
        return drawn ? alpha : nil
    }
}

/// How far in from each edge of a window what it shows begins, in points.
public struct SolidInsets: Equatable {
    public var top: Double
    public var left: Double
    public var bottom: Double
    public var right: Double

    public static let zero = SolidInsets(top: 0, left: 0, bottom: 0, right: 0)

    public init(top: Double, left: Double, bottom: Double, right: Double) {
        self.top = top
        self.left = left
        self.bottom = bottom
        self.right = right
    }
}

public extension WindowShape {
    /// The see-through margin some windows keep round what they draw (a
    /// browser's address bar suggestions keep one for their shadow), read
    /// along the middle of each edge. Zero for a window solid to its edges.
    var solidInsets: SolidInsets {
        let solid: UInt8 = 128
        guard scale > 0 else { return .zero }
        if let packed = mask, let width = maskWidth, let height = maskHeight, width > 0, height > 0 {
            guard let opacity = try? (packed as NSData).decompressed(using: .zlib) as Data,
                  opacity.count == width * height else { return .zero }
            let bytes = [UInt8](opacity)
            var minX = width, minY = height, maxX = -1, maxY = -1
            for y in 0..<height {
                for x in 0..<width where bytes[y * width + x] >= solid {
                    minX = min(minX, x); maxX = max(maxX, x)
                    minY = min(minY, y); maxY = max(maxY, y)
                }
            }
            guard maxX >= 0 else { return .zero }
            return SolidInsets(top: Double(minY) / scale, left: Double(minX) / scale,
                               bottom: Double(height - 1 - maxY) / scale, right: Double(width - 1 - maxX) / scale)
        }
        guard side > 2, alpha.count == side * side else { return .zero }
        let bytes = [UInt8](alpha)
        let middle = side / 2
        func count(_ indices: [Int]) -> Double {
            Double(indices.prefix { bytes[$0] < solid }.count) / scale
        }
        return SolidInsets(top: count((0..<middle).map { $0 * side + middle }),
                           left: count((0..<middle).map { middle * side + $0 }),
                           bottom: count((middle + 1..<side).reversed().map { $0 * side + middle }),
                           right: count((middle + 1..<side).reversed().map { middle * side + $0 }))
    }
}
