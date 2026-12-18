import CoreGraphics
import Foundation

public enum NearestPoint {
    /// The point of `rects` (display bounds, in global points) nearest to
    /// `point`: the point itself when one holds it, else the closest point
    /// on the edge of the closest one. Nil without any.
    public static func on(_ rects: [CGRect], to point: CGPoint) -> CGPoint? {
        rects.filter { $0.width > 0 && $0.height > 0 }.map { rect in
            CGPoint(x: min(max(point.x, rect.minX), rect.maxX - 1), y: min(max(point.y, rect.minY), rect.maxY - 1))
        }.min { hypot($0.x - point.x, $0.y - point.y) < hypot($1.x - point.x, $1.y - point.y) }
    }
}
