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
        let span = 255 - shadowCeiling
        return alpha.map { value in
            let level = Int(value) - shadowCeiling
            return level <= 0 ? 0 : UInt8(level * 255 / span)
        }
    }
}
