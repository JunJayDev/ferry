import CoreGraphics

/// Lays the host's stage over one local screen, point for point.
///
/// The stage's usable area and the local screen's usable area are the same
/// size (the host built the stage that way), so the two are pinned together at
/// their top-left corners and every stage position has exactly one local
/// position. A remote window dragged 10 points right on the stage therefore
/// shows up 10 points further right on the local screen.
public struct StageMapping: Equatable {
    /// The local screen's usable area in AppKit screen coordinates (origin at
    /// the bottom-left of the primary screen, y growing upward).
    public var localVisible: CGRect
    /// The stage's usable area in stage points (origin top-left, y downward).
    public var stageVisible: CGRect

    public init(localVisible: CGRect, stageVisible: CGRect) {
        self.localVisible = localVisible
        self.stageVisible = stageVisible
    }

    public func local(fromStage rect: CGRect) -> CGRect {
        let top = localVisible.maxY - (rect.minY - stageVisible.minY)
        return CGRect(x: localVisible.minX + (rect.minX - stageVisible.minX),
                      y: top - rect.height, width: rect.width, height: rect.height)
    }

    public func stage(fromLocal point: CGPoint) -> CGPoint {
        CGPoint(x: point.x - localVisible.minX + stageVisible.minX,
                y: localVisible.maxY - point.y + stageVisible.minY)
    }
}
