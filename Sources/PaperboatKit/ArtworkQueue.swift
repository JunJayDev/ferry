import Foundation

/// Preview and launcher images share the ordered connection with video.
/// Pace these independently of socket write completion, which can fire
/// while bytes are still waiting in the kernel.
public struct ArtworkQueue {
    private var previews = [UInt32: WindowPreview]()
    private var icons = [String: LaunchIcon]()
    private var pauseUntil = 0.0
    public private(set) var generation = 0
    public var isEmpty: Bool { previews.isEmpty && icons.isEmpty }

    public init() {}

    public mutating func enqueue(_ message: HostMessage) {
        switch message {
        case .preview(let picture):
            previews[picture.windowID] = picture
        case .launchIcon(let icon):
            icons[icon.path] = icon
        default: preconditionFailure("Expected a window preview or launch icon")
        }
    }

    public mutating func prioritizeWindow(now: Double) {
        generation &+= 1
        previews.removeAll()
        pauseUntil = now + 3
    }

    public mutating func next(pending: Int, now: Double) -> HostMessage? {
        guard !isEmpty, now >= pauseUntil, pending < 12_000 else { return nil }
        // New images can arrive one at a time, after the drain timer stopped.
        pauseUntil = now + 0.12
        if let id = previews.keys.first, let picture = previews.removeValue(forKey: id) {
            return .preview(picture)
        }
        if let path = icons.keys.first, let icon = icons.removeValue(forKey: path) {
            return .launchIcon(icon)
        }
        return nil
    }
}
