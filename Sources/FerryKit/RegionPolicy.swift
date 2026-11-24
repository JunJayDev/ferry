import Foundation

/// A rectangle in whole pixels of the stage picture.
public struct PixelRect: Equatable {
    public var x: Int
    public var y: Int
    public var width: Int
    public var height: Int

    public init(x: Int, y: Int, width: Int, height: Int) {
        self.x = x
        self.y = y
        self.width = width
        self.height = height
    }

    public var area: Int { width * height }
}

/// Chooses which part of the stage to encode.
///
/// The encoder's time per picture grows with the number of pixels, and most of
/// the stage is empty desktop, so only the area around the windows is encoded.
/// The area follows the windows as they move, which also keeps a moving
/// window still inside the picture and so nearly free to encode.
///
/// Changing the picture's size means a new encoder and a full picture, which
/// shows as a brief hitch, so the size is deliberately sluggish: it grows in
/// coarse steps the moment the windows no longer fit, and shrinks only after
/// the windows have needed much less for a couple of seconds.
public struct RegionPolicy {
    public let stageWidth: Int
    public let stageHeight: Int
    /// Space kept around the windows, so small things that pop out past a
    /// window's edge (tooltips, short menus) fit without a size change.
    public var margin = 64
    public var step = 256
    public var shrinkDelay = 2.0

    public private(set) var size: (width: Int, height: Int)?
    private var roomySince: Double?

    public init(stageWidth: Int, stageHeight: Int) {
        self.stageWidth = stageWidth
        self.stageHeight = stageHeight
    }

    private func roundUp(_ value: Int, to multiple: Int) -> Int {
        (value + multiple - 1) / multiple * multiple
    }

    /// `bounds` is the box around every window, in stage pixels.
    public mutating func region(around bounds: PixelRect, now: Double) -> PixelRect {
        let needWidth = min(stageWidth, bounds.width + 2 * margin)
        let needHeight = min(stageHeight, bounds.height + 2 * margin)
        let snugWidth = min(stageWidth, roundUp(needWidth, to: step))
        let snugHeight = min(stageHeight, roundUp(needHeight, to: step))

        if let current = size {
            if needWidth > current.width || needHeight > current.height {
                size = (max(current.width, snugWidth), max(current.height, snugHeight))
                roomySince = nil
            } else if snugWidth * snugHeight * 3 < current.width * current.height * 2 {
                if let since = roomySince {
                    if now - since >= shrinkDelay {
                        size = (snugWidth, snugHeight)
                        roomySince = nil
                    }
                } else {
                    roomySince = now
                }
            } else {
                roomySince = nil
            }
        } else {
            size = (snugWidth, snugHeight)
        }

        let chosen = size!
        // Even coordinates: the picture's colour planes are half resolution.
        let x = min(max(bounds.x - margin, 0), stageWidth - chosen.width) & ~1
        let y = min(max(bounds.y - margin, 0), stageHeight - chosen.height) & ~1
        return PixelRect(x: x, y: y, width: chosen.width, height: chosen.height)
    }
}
