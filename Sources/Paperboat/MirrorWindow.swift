import AppKit
import PaperboatClientKit
import PaperboatKit

/// The local stand-in for one window on the host's stage. It has no frame of
/// its own: the remote window's title bar, buttons and edges are part of the
/// picture, and using them works because every click is forwarded.
final class MirrorWindow: NSWindow {
    let remoteID: UInt32
    private(set) var info: StageWindow
    let mirrorView: MirrorView

    /// Corner radius of ordinary windows on current macOS.
    static let cornerRadius: CGFloat = 16

    /// The windows of the Mac this one is from.
    var manager: MirrorManager? { mirrorView.manager }

    init(info: StageWindow, frame: NSRect, manager: MirrorManager) {
        self.remoteID = info.id
        self.info = info
        self.mirrorView = MirrorView(manager: manager)
        // No title bar or border of its own, but an ordinary window may still
        // go into the Dock.
        super.init(contentRect: frame, styleMask: info.layer == 0 ? [.miniaturizable] : [.borderless],
                   backing: .buffered, defer: false)
        isReleasedWhenClosed = false
        isOpaque = false
        backgroundColor = .clear
        hasShadow = true
        animationBehavior = .none
        isMovable = false
        acceptsMouseMovedEvents = true
        level = remoteLevel
        if info.layer == 0 {
            collectionBehavior = [.managed, .participatesInCycle, .fullScreenNone]
            mirrorView.cornerRadius = Self.cornerRadius
        } else {
            collectionBehavior = [.transient, .ignoresCycle, .fullScreenAuxiliary]
            mirrorView.cornerRadius = info.layer >= 100 ? 8 : 0
            isExcludedFromWindowsMenu = true
        }
        contentView = mirrorView
        mirrorView.stageFrame = info.frame.cgRect
        title = Self.title(for: info)
    }

    /// Remote levels are window server levels, the same numbers AppKit uses.
    private var remoteLevel: NSWindow.Level {
        NSWindow.Level(rawValue: min(info.layer, NSWindow.Level.screenSaver.rawValue))
    }

    /// Puts a floating window (a menu, a tooltip, the bar of an input
    /// method's candidates) on the screen as a child of the ordinary window
    /// it belongs to: right above it, at its level, and under whatever lies
    /// over that window. At its own level it would lie over every window of
    /// this Mac. On the host that does not happen, because an app closes
    /// its menus when another app comes forward; here the remote app never
    /// learns that a local window was put over its own, and its menu stays
    /// open. With no owner it floats alone at the level it has on the host.
    func float(over owner: MirrorWindow?) {
        if let parent, parent !== owner { parent.removeChildWindow(self) }
        if let owner {
            // Takes the owner's level, and comes above its earlier children.
            if parent !== owner { owner.addChildWindow(self, ordered: .above) }
        } else {
            level = remoteLevel
            orderFront(nil)
        }
    }

    /// Lets go of the floating windows over this one, before it leaves the
    /// screen: they would leave with it.
    func releaseFloating() {
        for case let child as MirrorWindow in childWindows ?? [] { removeChildWindow(child) }
    }

    private static func title(for info: StageWindow) -> String {
        info.title.isEmpty ? info.app : info.title
    }

    func update(_ info: StageWindow, frame: NSRect) {
        if self.frame != frame {
            setFrame(frame, display: false)
            invalidateShadow()
        }
        if info.title != self.info.title || info.app != self.info.app {
            title = Self.title(for: info)
        }
        self.info = info
        mirrorView.stageFrame = info.frame.cgRect
    }

    // Menus, tooltips and other floating things must not take the keyboard
    // away from the window they belong to.
    override var canBecomeKey: Bool { info.layer == 0 }
    override var canBecomeMain: Bool { info.layer == 0 }

    override func becomeKey() {
        super.becomeKey()
        mirrorView.manager?.windowBecameKey(self)
    }
}

final class MirrorView: NSView {
    fileprivate weak var manager: MirrorManager?
    private let contentLayer = CALayer()
    /// This window's rectangle on the stage, in stage points.
    var stageFrame: CGRect = .zero
    var cornerRadius: CGFloat = 0 {
        didSet { layer?.cornerRadius = cornerRadius }
    }

    init(manager: MirrorManager) {
        self.manager = manager
        super.init(frame: .zero)
        wantsLayer = true
        layer?.masksToBounds = true
        layer?.cornerCurve = .continuous
        contentLayer.contentsGravity = .resize
        contentLayer.anchorPoint = .zero
        contentLayer.actions = ["contents": NSNull(), "bounds": NSNull(), "position": NSNull(), "contentsRect": NSNull()]
        layer?.addSublayer(contentLayer)
        addTrackingArea(NSTrackingArea(
            rect: .zero, options: [.mouseMoved, .mouseEnteredAndExited, .activeAlways, .inVisibleRect],
            owner: self, userInfo: nil))
        registerForDraggedTypes([.fileURL] + NSFilePromiseReceiver.readableDraggedTypes.map { NSPasteboard.PasteboardType($0) })
    }

    required init?(coder: NSCoder) { fatalError("not used") }

    override var isFlipped: Bool { true }
    override var acceptsFirstResponder: Bool { true }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override var mouseDownCanMoveWindow: Bool { false }

    private var shape: WindowShape?
    private var shapeLayer: CALayer?

    /// Cuts the view to the window's real outline. Until the outline is known
    /// the view is cut to a plain rounded rectangle.
    func setShape(_ shape: WindowShape) {
        guard shape != self.shape else { return }
        self.shape = shape
        if let packed = shape.mask, let width = shape.maskWidth, let height = shape.maskHeight {
            setFullMask(packed, width: width, height: height)
            return
        }
        let side = shape.side
        guard side > 0, shape.alpha.count == side * side else {
            // Nothing transparent: a plain rectangle.
            layer?.mask = nil
            layer?.cornerRadius = 0
            shapeLayer = nil
            return
        }
        guard let alphaImage = Self.image(opacity: shape.alpha, width: side, height: side) else { return }

        let mask = CALayer()
        mask.contents = alphaImage
        mask.contentsScale = shape.scale
        // The middle pixel stretches; the corners keep their size.
        let middle = (Double(side) / 2 - 0.5) / Double(side)
        mask.contentsCenter = CGRect(x: middle, y: middle, width: 1 / Double(side), height: 1 / Double(side))
        mask.frame = self.bounds
        mask.actions = ["bounds": NSNull(), "position": NSNull(), "contents": NSNull()]
        layer?.cornerRadius = 0
        layer?.mask = mask
        shapeLayer = mask
    }

    /// Cuts the view with a picture of the whole window's opacity, for
    /// windows that are not rounded rectangles. It stretches with the view
    /// until the host has measured the new size.
    private func setFullMask(_ packed: Data, width: Int, height: Int) {
        guard width > 0, height > 0,
              let opacity = try? (packed as NSData).decompressed(using: .zlib) as Data,
              opacity.count == width * height,
              let alphaImage = Self.image(opacity: opacity, width: width, height: height) else { return }
        let mask = CALayer()
        mask.contents = alphaImage
        mask.contentsGravity = .resize
        mask.frame = bounds
        mask.actions = ["bounds": NSNull(), "position": NSNull(), "contents": NSNull()]
        layer?.cornerRadius = 0
        layer?.mask = mask
        shapeLayer = mask
    }

    /// Core Animation masks by a picture's alpha: black, with that opacity.
    private static func image(opacity: Data, width: Int, height: Int) -> CGImage? {
        var pixels = [UInt8](repeating: 0, count: width * height * 4)
        opacity.withUnsafeBytes { source in
            for index in 0..<(width * height) { pixels[index * 4 + 3] = source[index] }
        }
        guard let provider = CGDataProvider(data: Data(pixels) as CFData) else { return nil }
        return CGImage(width: width, height: height, bitsPerComponent: 8, bitsPerPixel: 32,
                       bytesPerRow: width * 4, space: CGColorSpaceCreateDeviceRGB(),
                       bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedLast.rawValue),
                       provider: provider, decode: nil, shouldInterpolate: true, intent: .defaultIntent)
    }

    override func layout() {
        super.layout()
        shapeLayer?.frame = bounds
    }

    /// Shows this window's part of a picture. `region` is the rectangle of
    /// the stage the picture covers, in stage points.
    func show(_ surface: IOSurface, region: CGRect) {
        let visible = stageFrame.intersection(region)
        guard !visible.isNull, visible.width > 0, visible.height > 0 else {
            contentLayer.contents = nil
            return
        }
        // Normally the whole window; less when it hangs off the stage's edge.
        contentLayer.bounds = CGRect(origin: .zero, size: visible.size)
        contentLayer.position = CGPoint(x: visible.minX - stageFrame.minX, y: visible.minY - stageFrame.minY)
        contentLayer.contentsRect = CGRect(x: (visible.minX - region.minX) / region.width,
                                           y: (visible.minY - region.minY) / region.height,
                                           width: visible.width / region.width,
                                           height: visible.height / region.height)
        contentLayer.contents = surface
    }

    // MARK: Pointer shape

    override func resetCursorRects() {
        if let cursor = manager?.cursors.current {
            addCursorRect(bounds, cursor: cursor)
        }
    }

    // MARK: Mouse

    private func forward(_ kind: MouseKind, _ button: Int, _ event: NSEvent) {
        manager?.forwardMouse(kind, button: button, event: event)
    }

    override func mouseMoved(with event: NSEvent) { forward(.move, 0, event) }
    override func mouseEntered(with event: NSEvent) { forward(.move, 0, event) }
    // One last position just outside the window, so the remote app sees the
    // pointer leave and drops its hover highlight.
    override func mouseExited(with event: NSEvent) { forward(.move, 0, event) }

    override func mouseDown(with event: NSEvent) { forward(.down, 0, event) }
    override func mouseUp(with event: NSEvent) { forward(.up, 0, event) }
    override func mouseDragged(with event: NSEvent) { forward(.drag, 0, event) }
    override func rightMouseDown(with event: NSEvent) { forward(.down, 1, event) }
    override func rightMouseUp(with event: NSEvent) { forward(.up, 1, event) }
    override func rightMouseDragged(with event: NSEvent) { forward(.drag, 1, event) }
    override func otherMouseDown(with event: NSEvent) { forward(.down, event.buttonNumber, event) }
    override func otherMouseUp(with event: NSEvent) { forward(.up, event.buttonNumber, event) }
    override func otherMouseDragged(with event: NSEvent) { forward(.drag, event.buttonNumber, event) }

    // MARK: Files

    override func draggingEntered(_ sender: NSDraggingInfo) -> NSDragOperation { manager?.dropOperation(sender) ?? [] }
    override func draggingUpdated(_ sender: NSDraggingInfo) -> NSDragOperation { manager?.dropOperation(sender) ?? [] }
    override func performDragOperation(_ sender: NSDraggingInfo) -> Bool { manager?.performDrop(sender) ?? false }
}
