import AppKit
import PaperboatKit

/// Drops files on whatever window is at a point, the way a hand with a mouse
/// would: a press on a tiny window of Paperboat Host's own put there for a
/// moment, a drag of the files out of it, and the release on the spot. The
/// window under the spot gets the drop as from any drag: a Finder window
/// files them there, a chat box attaches them, Terminal types their paths.
///
/// Main queue. One drop at a time; more wait their turn.
final class FileDropper: NSObject, NSDraggingSource {
    static let shared = FileDropper()

    private struct Job {
        let urls: [URL]
        let point: CGPoint
        let completion: (Bool) -> Void
    }
    private var waiting: [Job] = []
    private var job: Job?
    private var panel: NSPanel?
    private var session: NSDraggingSession?
    private var pointerBefore: CGPoint?
    private var giveUp: DispatchWorkItem?
    private let source = CGEventSource(stateID: .hidSystemState)

    /// `point` is global. `completion` says whether the window there took
    /// the files.
    func drop(_ urls: [URL], at point: CGPoint, completion: @escaping (Bool) -> Void) {
        waiting.append(Job(urls: urls, point: point, completion: completion))
        startNext()
    }

    private func startNext() {
        guard job == nil, !waiting.isEmpty else { return }
        let next = waiting.removeFirst()
        job = next
        pointerBefore = CGEvent(source: nil)?.location
        // Cocoa counts up from the bottom of the main display; events count
        // down from its top.
        let mainHeight = CGDisplayBounds(CGMainDisplayID()).height
        let side: CGFloat = 8
        let frame = NSRect(x: next.point.x - side / 2, y: mainHeight - next.point.y - side / 2, width: side, height: side)
        let panel = NSPanel(contentRect: frame, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        panel.level = .screenSaver
        panel.isOpaque = false
        // Nearly clear, and taking the press all over all the same.
        panel.backgroundColor = NSColor(white: 1, alpha: 0.01)
        panel.ignoresMouseEvents = false
        panel.hasShadow = false
        panel.isReleasedWhenClosed = false
        panel.collectionBehavior = [.canJoinAllSpaces, .stationary, .ignoresCycle, .fullScreenAuxiliary]
        let view = PressView(frame: NSRect(origin: .zero, size: frame.size))
        view.onPress = { [weak self] event in self?.pressed(event) }
        panel.contentView = view
        panel.orderFrontRegardless()
        self.panel = panel
        let giveUp = DispatchWorkItem { [weak self] in
            Log.error("files: the drop at \(Int(next.point.x)),\(Int(next.point.y)) did not finish")
            self?.release(at: next.point)
            self?.finish(false)
        }
        self.giveUp = giveUp
        DispatchQueue.main.asyncAfter(deadline: .now() + 5, execute: giveUp)
        // The window server needs a moment to have the window there.
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.08) { [weak self] in
            guard let self, self.job != nil else { return }
            self.post(.leftMouseDown, at: next.point)
        }
    }

    /// The press reached the tiny window: the drag starts from it.
    private func pressed(_ event: NSEvent) {
        guard let job, let view = panel?.contentView else { return }
        let items = job.urls.map { url -> NSDraggingItem in
            let item = NSDraggingItem(pasteboardWriter: url as NSURL)
            let icon = NSWorkspace.shared.icon(forFile: url.path)
            item.setDraggingFrame(NSRect(x: 0, y: 0, width: 32, height: 32), contents: icon)
            return item
        }
        let session = view.beginDraggingSession(with: items, event: event, source: self)
        session.animatesToStartingPositionsOnCancelOrFail = false
        self.session = session
        // Out of the way, so the drop finds the window under it.
        panel?.ignoresMouseEvents = true
        panel?.orderOut(nil)
        // A few small moves for the window under the spot to see the files
        // come in, ending on the spot, then the release.
        let point = job.point
        let path = [CGPoint(x: 2, y: 1), CGPoint(x: 4, y: 3), CGPoint(x: 2, y: 2), .zero]
        for (index, offset) in path.enumerated() {
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.04 * Double(index + 1)) { [weak self] in
                guard self?.job != nil else { return }
                self?.post(.leftMouseDragged, at: CGPoint(x: point.x + offset.x, y: point.y + offset.y))
            }
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.04 * Double(path.count) + 0.2) { [weak self] in
            guard self?.job != nil else { return }
            self?.release(at: point)
        }
    }

    private func release(at point: CGPoint) {
        post(.leftMouseUp, at: point)
    }

    private func post(_ type: CGEventType, at point: CGPoint) {
        guard let event = CGEvent(mouseEventSource: source, mouseType: type, mouseCursorPosition: point,
                                  mouseButton: .left) else { return }
        if type != .leftMouseDragged { event.setIntegerValueField(.mouseEventClickState, value: 1) }
        if type == .leftMouseDown { event.setDoubleValueField(.mouseEventPressure, value: 1) }
        event.postAsPaperboat()
    }

    private func finish(_ taken: Bool) {
        guard let job else { return }
        self.job = nil
        session = nil
        giveUp?.cancel()
        giveUp = nil
        panel?.orderOut(nil)
        panel = nil
        if let pointerBefore { CGWarpMouseCursorPosition(pointerBefore) }
        pointerBefore = nil
        job.completion(taken)
        startNext()
    }

    // MARK: NSDraggingSource

    func draggingSession(_ session: NSDraggingSession,
                         sourceOperationMaskFor context: NSDraggingContext) -> NSDragOperation {
        // Finder moves them out of Downloads into the folder they were let
        // go on; an app that uploads or attaches copies them.
        [.copy, .move, .generic, .link]
    }

    func ignoreModifierKeys(for session: NSDraggingSession) -> Bool { true }

    func draggingSession(_ session: NSDraggingSession, endedAt screenPoint: NSPoint, operation: NSDragOperation) {
        Log.info("files: drop ended, operation \(operation.rawValue)")
        // Not one given up on already.
        guard session === self.session else { return }
        finish(operation != [])
    }
}

/// Takes the first press, without the app having to be in front.
private final class PressView: NSView {
    var onPress: ((NSEvent) -> Void)?

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    override func mouseDown(with event: NSEvent) {
        onPress?(event)
    }
}
