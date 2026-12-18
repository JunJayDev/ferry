import Foundation

/// Chooses the video bit rate for a link whose capacity is not known and can
/// change: a home network carries anything, a link across the internet may
/// carry a tenth of it.
///
/// The rate is cut as soon as pictures start to wait for the link, and raised
/// again while they do not: fast up to the rate that last caused trouble,
/// carefully beyond it.
public struct RateControl {
    public private(set) var ceiling: Int
    public let floor: Int
    public private(set) var target: Int
    /// The rate at which the link last backed up; nil when that is long ago.
    private var knee: Int?
    private var kneeTime = 0.0
    private var lastChange: Double

    /// Bits per second.
    public init(ceiling: Int, floor: Int, now: Double, overTunnel: Bool = false) {
        self.ceiling = ceiling
        self.floor = min(floor, ceiling)
        // Start conservatively over a tunnel, then probe up to the normal
        // ceiling. A fast peer should not be stuck at the starting rate.
        self.target = overTunnel ? min(ceiling, max(floor, 3_000_000)) : ceiling
        self.lastChange = now
    }

    /// A new ceiling (the client capped the rate, or lifted its cap). The
    /// rate drops to a lower one at once and climbs to a higher one as the
    /// link allows.
    public mutating func setCeiling(_ value: Int, now: Double) {
        ceiling = max(value, floor)
        if target > ceiling {
            target = ceiling
            lastChange = now
        }
    }

    /// Call a few times a second. `congested`: pictures have been waiting for
    /// the link, or arriving late, and it is not getting better. `delivered`:
    /// the bits per second the link actually took lately. Returns the rate to
    /// encode at.
    public mutating func update(congested: Bool, delivered: Int, now: Double) -> Int {
        if congested {
            // One cut per second at most: a cut takes that long to show.
            guard now - lastChange >= 1 || knee == nil else { return target }
            // While it is backing up, what the link takes is all it carries.
            let reached = min(target, max(delivered, floor))
            knee = reached
            kneeTime = now
            // A little under it, so that what is waiting drains.
            target = max(floor, Int(Double(reached) * 0.85))
            lastChange = now
            return target
        }
        if knee != nil, now - kneeTime > 60 { knee = nil }
        // A still window gives no evidence of spare capacity. Probing while
        // idle made the first scroll after a pause flood a slow connection.
        guard target < ceiling, delivered >= target / 2 else { return target }
        let careful = knee.map { Double(target) >= Double($0) * 0.85 } ?? false
        if careful {
            guard now - lastChange >= 4 else { return target }
            target = min(ceiling, Int(Double(target) * 1.05))
        } else {
            guard now - lastChange >= 2 else { return target }
            target = min(ceiling, Int(Double(target) * 1.25))
        }
        lastChange = now
        return target
    }

    /// At a low rate, fewer pictures each get more bits: 30 a second that are
    /// sharp beat 60 that are not.
    public var frameRateLimit: Int? {
        if target < 5_000_000 { return 30 }
        if target < 12_000_000 { return 60 }
        return nil
    }

    /// How many bytes may wait for the link before the next picture is held
    /// back: a fifth of a second's worth, so the wait stays short at any rate.
    public var backlogLimit: Int { min(600_000, max(40_000, target / 8 / 5)) }

    /// One initial picture must get into the stream even when discovery
    /// traffic has filled the socket. After that, bound latency as usual.
    public func canSubmit(pending: Int, awaitingFirstPicture: Bool) -> Bool {
        awaitingFirstPicture || pending < backlogLimit
    }
}
