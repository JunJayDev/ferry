import CoreGraphics

/// The brightness of every point of a picture of the stage.
public struct LumaPicture {
    public let base: UnsafePointer<UInt8>
    public let bytesPerRow: Int
    public let width: Int
    public let height: Int

    public init(base: UnsafePointer<UInt8>, bytesPerRow: Int, width: Int, height: Int) {
        self.base = base
        self.bytesPerRow = bytesPerRow
        self.width = width
        self.height = height
    }

    @inline(__always) func contains(_ x: Int, _ y: Int) -> Bool {
        x >= 0 && y >= 0 && x < width && y < height
    }

    @inline(__always) func value(_ x: Int, _ y: Int) -> UInt8 {
        base[y * bytesPerRow + x]
    }
}

/// Finds where a window that is being moved is in a picture of the stage.
///
/// The host asks for the list of windows when a picture arrives, and the
/// picture was made a few milliseconds earlier. A window that is being
/// dragged can have moved on in between: the list then has it one step
/// further than the picture. The client cuts each window out of the picture
/// where the list says it is, so for that one picture everything in the
/// window is off by the step, and jumps back with the next. While a window
/// is dragged slowly that is a twitch at every other step.
///
/// So the picture is asked. A window keeps what it shows while it is moved:
/// some hundred points of each window are remembered from picture to
/// picture, and when the list has a window in a new place, they are looked
/// for at the old place, the new one and the places between. Where they are
/// is where the window is in this picture. When the picture does not say
/// (a blank window, one that plays a film), the list stands.
public struct LayoutMatcher {
    /// How many times a window was found elsewhere than the list had it.
    public private(set) var corrections = 0

    /// Two points this far apart in brightness are not the same.
    public var tolerance = 24
    /// A window that jumps further than this, in stage points, is not looked for.
    public var reach = 48.0

    private struct Sample {
        /// From the window's top-left corner, in pixels.
        var x: Int
        var y: Int
        var value: UInt8
    }
    /// What each ordinary window showed in the last picture.
    private var samples: [UInt32: [Sample]] = [:]
    /// Where every window was in the last picture.
    private var frames: [UInt32: CGRect] = [:]

    public init() {}

    /// `layout` as the picture has it. `scale`: pixels of the picture per
    /// stage point.
    public mutating func settle(_ layout: StageLayout, in picture: LumaPicture, scale: Double) -> StageLayout {
        var windows = layout.windows
        var settled = Set<UInt32>()
        for index in windows.indices {
            let window = windows[index]
            guard window.layer == 0, window.controlsOf == nil, !settled.contains(window.id),
                  let before = frames[window.id], let kept = samples[window.id] else { continue }
            let listed = window.frame.cgRect
            let step = CGPoint(x: listed.minX - before.minX, y: listed.minY - before.minY)
            guard listed.size == before.size, step != .zero, abs(step.x) <= reach, abs(step.y) <= reach else { continue }

            let covers = Self.covers(of: index, in: windows, scale: scale)
            guard let found = place(of: kept, from: before.origin, to: listed.origin, covers: covers,
                                    in: picture, scale: scale), found != listed.origin else { continue }
            corrections += 1
            // Whatever moved along with it (the cover over its three
            // buttons, a sheet, the bar of an input method) is where it is.
            let back = CGPoint(x: found.x - listed.minX, y: found.y - listed.minY)
            for other in windows.indices where !settled.contains(windows[other].id) {
                let frame = windows[other].frame.cgRect
                guard other == index || frames[windows[other].id].map({
                    $0.size == frame.size && frame.minX - $0.minX == step.x && frame.minY - $0.minY == step.y
                }) == true else { continue }
                windows[other].frame.x += back.x
                windows[other].frame.y += back.y
                settled.insert(windows[other].id)
            }
        }

        frames = [:]
        var fresh: [UInt32: [Sample]] = [:]
        for (index, window) in windows.enumerated() {
            frames[window.id] = window.frame.cgRect
            guard window.layer == 0, window.controlsOf == nil, fresh.count < 12 else { continue }
            fresh[window.id] = Self.take(window.frame.cgRect, covers: Self.covers(of: index, in: windows, scale: scale),
                                         from: picture, scale: scale)
        }
        samples = fresh
        return StageLayout(windows: windows, minimized: layout.minimized)
    }

    /// The parts of the picture, in pixels, where other windows lie over this one.
    private static func covers(of index: Int, in windows: [StageWindow], scale: Double) -> [CGRect] {
        let id = windows[index].id
        return windows[..<index].filter { $0.controlsOf != id }.map {
            let frame = $0.frame.cgRect
            return CGRect(x: frame.minX * scale, y: frame.minY * scale, width: frame.width * scale,
                          height: frame.height * scale).insetBy(dx: -2, dy: -2)
        }
    }

    private static func pixel(_ point: CGPoint, _ scale: Double) -> (x: Int, y: Int) {
        (Int((point.x * scale).rounded()), Int((point.y * scale).rounded()))
    }

    /// Points spread over a window, more of them along its top, where a
    /// window that is otherwise blank still has a title and buttons, and
    /// along its edges.
    private static func take(_ frame: CGRect, covers: [CGRect], from picture: LumaPicture, scale: Double) -> [Sample] {
        let origin = pixel(frame.origin, scale)
        let width = Int((frame.width * scale).rounded()), height = Int((frame.height * scale).rounded())
        guard width >= 40, height >= 40 else { return [] }
        var places: [(Int, Int)] = []
        for row in 0..<16 {
            for column in 0..<24 {
                places.append((Int((Double(column) + 0.5) / 24 * Double(width)),
                               Int((Double(row) + 0.5) / 16 * Double(height))))
            }
        }
        for top in [6.0, 14, 22, 30] where Int(top * scale) < height {
            for column in 0..<40 {
                places.append((Int((Double(column) + 0.5) / 40 * Double(width)), Int(top * scale)))
            }
        }
        for step in 0..<20 {
            let across = Int((Double(step) + 0.5) / 20 * Double(width))
            let down = Int((Double(step) + 0.5) / 20 * Double(height))
            places.append((1, down))
            places.append((width - 2, down))
            places.append((across, 1))
            places.append((across, height - 2))
        }
        var result: [Sample] = []
        result.reserveCapacity(places.count)
        for (x, y) in places {
            let px = origin.x + x, py = origin.y + y
            guard picture.contains(px, py) else { continue }
            let point = CGPoint(x: px, y: py)
            guard !covers.contains(where: { $0.contains(point) }) else { continue }
            result.append(Sample(x: x, y: y, value: picture.value(px, py)))
        }
        return result
    }

    /// Where between `from` and `to` (a window's top-left corner, in stage
    /// points) the picture has what the window showed. Nil when the picture
    /// does not say.
    private func place(of kept: [Sample], from: CGPoint, to: CGPoint, covers: [CGRect],
                       in picture: LumaPicture, scale: Double) -> CGPoint? {
        // How many of the remembered points are not there, and of how many.
        func misses(at corner: CGPoint) -> (missed: Int, of: Int) {
            let origin = Self.pixel(corner, scale)
            var missed = 0, count = 0
            for sample in kept {
                let x = origin.x + sample.x, y = origin.y + sample.y
                guard picture.contains(x, y) else { continue }
                let point = CGPoint(x: x, y: y)
                guard !covers.contains(where: { $0.contains(point) }) else { continue }
                count += 1
                if abs(Int(picture.value(x, y)) - Int(sample.value)) > tolerance { missed += 1 }
            }
            return (missed, count)
        }

        let listed = misses(at: to)
        guard listed.of >= 60, listed.missed > 0 else { return nil }

        // Every whole point between the two when they are close; the
        // straight way from one to the other when they are not.
        let across = Int(abs(to.x - from.x).rounded()), down = Int(abs(to.y - from.y).rounded())
        let signX = to.x >= from.x ? 1.0 : -1.0, signY = to.y >= from.y ? 1.0 : -1.0
        var places: [CGPoint] = []
        if (across + 1) * (down + 1) <= 30 {
            for j in 0...down {
                for i in 0...across {
                    places.append(CGPoint(x: from.x + signX * Double(i), y: from.y + signY * Double(j)))
                }
            }
        } else {
            let steps = max(across, down)
            for k in 0..<steps {
                let part = Double(k) / Double(steps)
                places.append(CGPoint(x: (from.x + (to.x - from.x) * part).rounded(),
                                      y: (from.y + (to.y - from.y) * part).rounded()))
            }
        }

        var best: (place: CGPoint, missed: Int)?
        for candidate in places where candidate != to {
            let result = misses(at: candidate)
            guard result.of >= 60, result.of * 10 >= listed.of * 9 else { continue }
            if best == nil || result.missed < best!.missed { best = (candidate, result.missed) }
        }
        // Clearly there, and clearly not where the list has it.
        guard let best, listed.missed - best.missed >= max(8, listed.of / 40),
              best.missed * 3 <= listed.missed else { return nil }
        return best.place
    }
}
