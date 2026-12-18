import AppKit
import PaperboatKit
import ScreenCaptureKit

/// Finds out the real outline of each window on the stage.
///
/// The stage picture shows windows composited onto the desktop, so it cannot
/// tell where a window ends and the desktop behind it begins. A picture of
/// the window alone can: where the window is not, it is transparent. Such a
/// picture is taken when a window shows up, and its transparency is sent to
/// the client, which cuts the local window to exactly the same outline.
///
/// The client cuts with it, and the system passes clicks through whatever is
/// cut away. So a wrong outline is worse than none: it shows the window
/// mangled and makes parts of it unreachable.
final class WindowShapes {
    private let scale: Double
    private let displayID: CGDirectDisplayID
    private let queue = DispatchQueue(label: "paperboat.shapes", qos: .userInitiated)
    /// The size each known window had when it was last measured.
    private var measured: [CGWindowID: CGSize] = [:]
    private var sent: [CGWindowID: WindowShape] = [:]
    /// Windows on the stage that the client did not fetch: what their apps
    /// opened over the fetched ones (pop-ups, menus, dialogs).
    private var floating: Set<CGWindowID> = []
    private let lock = NSLock()

    /// Called on an arbitrary queue.
    var onShape: ((WindowShape) -> Void)?

    /// Corner patch size in pixels. Large enough for the roundest windows.
    private static let corner = 56
    /// A window is measured when it appears and again while it settles: one
    /// that is still fading or growing in gives a picture that is not yet
    /// what it will look like.
    private static let passes = [0.0, 0.25, 0.8]
    /// A full mask larger than this (compressed) is not worth sending.
    private static let maskLimit = 1_500_000

    /// `displayID` is the stage's display.
    init(scale: Double, displayID: CGDirectDisplayID) {
        self.scale = scale
        self.displayID = displayID
    }

    /// Makes sure the outline of every window in `windows` is known, and
    /// known for the size the window has now.
    func ensure(_ windows: [StageWindow]) {
        lock.lock()
        var fresh: [CGWindowID] = []
        var resized: [CGWindowID] = []
        floating = Set(windows.filter { $0.pulled != true }.map(\.id))
        for window in windows {
            let size = CGSize(width: window.frame.width, height: window.frame.height)
            if let before = measured[window.id] {
                if before != size { resized.append(window.id) }
            } else {
                fresh.append(window.id)
            }
            measured[window.id] = size
        }
        // Forget windows that are gone, so the tables do not grow forever.
        if measured.count > 400 {
            let present = Set(windows.map(\.id))
            measured = measured.filter { present.contains($0.key) }
            sent = sent.filter { present.contains($0.key) }
            checked.removeAll()
        }
        lock.unlock()
        if !fresh.isEmpty {
            for delay in Self.passes {
                queue.asyncAfter(deadline: .now() + delay) { self.measure(fresh) }
            }
        }
        // A resize is many sizes in a row; measure once it has come to rest.
        for id in resized {
            let size = windows.first { $0.id == id }.map { CGSize(width: $0.frame.width, height: $0.frame.height) }
            queue.asyncAfter(deadline: .now() + 0.3) {
                self.lock.lock()
                let still = self.measured[id] == size
                self.lock.unlock()
                if still { self.measure([id]) }
            }
        }
    }

    private func measure(_ ids: [CGWindowID]) {
        SCShareableContent.getExcludingDesktopWindows(false, onScreenWindowsOnly: true) { content, _ in
            guard let content,
                  let display = content.displays.first(where: { $0.displayID == self.displayID }) else { return }
            for id in ids {
                guard let window = content.windows.first(where: { $0.windowID == id }) else { continue }
                // The window by itself, cut out of the stage. Asking for
                // "this window" instead would bring along the windows
                // attached to it: a sheet comes with the window it is on.
                let filter = SCContentFilter(display: display, including: [window])
                let config = self.configuration(window, display: display, background: .clear)
                SCScreenshotManager.captureImage(contentFilter: filter, configuration: config) { image, error in
                    guard let image else {
                        Log.info("shape: window \(id) not taken: \(error?.localizedDescription ?? "no picture")")
                        return
                    }
                    guard let shape = self.shape(of: image, id: id) else { return }
                    self.lock.lock()
                    let floats = self.floating.contains(id)
                    self.lock.unlock()
                    guard Self.isPlain(shape), floats else {
                        return self.deliver(shape, image: image, window: window, display: display, filter: filter)
                    }
                    // A pop-up that comes out solid from edge to edge: on
                    // macOS 27 its glass fills the whole frame in a picture
                    // (on the screen it does not), the margin round the
                    // bubble included.
                    let bubble = self.popUpShape(of: window, pixels: (image.width, image.height))
                    self.deliver(bubble ?? shape, image: image, window: window, display: display, filter: filter)
                }
            }
        }
    }

    /// Sends `shape` if it differs from what the client has, and checks a
    /// plain rectangle once per size.
    private func deliver(_ shape: WindowShape, image: CGImage, window: SCWindow, display: SCDisplay, filter: SCContentFilter) {
        let id = window.windowID
        lock.lock()
        let changed = sent[id] != shape
        sent[id] = shape
        let check = Self.isPlain(shape) && checked.insert("\(id) \(image.width)x\(image.height)").inserted
        lock.unlock()
        if changed {
            let insets = shape.solidInsets
            let margin = insets == .zero ? "" : String(format: ", see-through margin %.0f %.0f %.0f %.0f (top left bottom right)",
                                                       insets.top, insets.left, insets.bottom, insets.right)
            Log.info("shape: window \(id) \(image.width)x\(image.height): \(shape.mask != nil ? "full mask, \(shape.mask!.count) bytes" : shape.side == 0 ? "rectangle" : "corners")\(margin)")
            onShape?(shape)
        }
        if check { checkRectangle(image, window: window, display: display, filter: filter) }
    }

    private static func isPlain(_ shape: WindowShape) -> Bool {
        shape.side == 0 && shape.mask == nil
    }

    /// The outline of a window that the accessibility API calls a pop-up
    /// (AXPopover) filling the window: its bubble, `Outline.popUpMargin` in
    /// from each edge. Nil for any other window, or one too small to hold a
    /// bubble. Says once per window and size what it found.
    private func popUpShape(of window: SCWindow, pixels: (width: Int, height: Int)) -> WindowShape? {
        guard let pid = window.owningApplication?.processID else { return nil }
        let chain = Self.accessibility(at: window.frame, pid: pid)
        let popUp = chain.contains { $0.role == "AXPopover" && Self.close($0.frame, CGRect(origin: .zero, size: window.frame.size)) }
        let id = window.windowID
        let alpha = popUp ? Outline.popUpBubble(width: pixels.width, height: pixels.height, scale: scale) : nil
        lock.lock()
        let first = checked.insert("pop-up \(id) \(pixels.width)x\(pixels.height)").inserted
        lock.unlock()
        if first {
            let found = chain.map { step in
                String(format: "%@%@ (%.0f, %.0f, %.0fx%.0f)", step.role, step.subrole.isEmpty ? "" : "/\(step.subrole)",
                       step.frame.minX, step.frame.minY, step.frame.width, step.frame.height)
            }.joined(separator: " < ")
            Log.info("shape: window \(id) \(pixels.width)x\(pixels.height) solid, to accessibility \(found.isEmpty ? "nothing" : found): "
                     + (alpha != nil ? "a pop-up, cut to its bubble" : popUp ? "a pop-up too small for its bubble" : "left whole"))
        }
        guard let alpha, let packed = try? (Data(alpha) as NSData).compressed(using: .zlib) as Data else { return nil }
        return WindowShape(windowID: id, side: 0, scale: scale, alpha: Data(),
                           maskWidth: pixels.width, maskHeight: pixels.height, mask: packed)
    }

    private static func close(_ a: CGRect, _ b: CGRect) -> Bool {
        abs(a.minX - b.minX) <= 1 && abs(a.minY - b.minY) <= 1 && abs(a.width - b.width) <= 1 && abs(a.height - b.height) <= 1
    }

    /// The opacity of each pixel, top row first.
    private static func alpha(of image: CGImage) -> [UInt8]? {
        let width = image.width, height = image.height
        var alpha = [UInt8](repeating: 0, count: width * height)
        guard let context = CGContext(data: &alpha, width: width, height: height, bitsPerComponent: 8,
                                      bytesPerRow: width, space: CGColorSpaceCreateDeviceGray(),
                                      bitmapInfo: CGImageAlphaInfo.alphaOnly.rawValue) else { return nil }
        context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
        return alpha
    }

    /// What lies under the middle of `frame` to the accessibility API, and
    /// up from there to its window: role, subrole and frame relative to
    /// `frame`, in points.
    private static func accessibility(at frame: CGRect, pid: pid_t) -> [(role: String, subrole: String, frame: CGRect)] {
        let app = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(app, 0.3)
        var hit: AXUIElement?
        guard AXUIElementCopyElementAtPosition(app, Float(frame.midX), Float(frame.midY), &hit) == .success,
              var element = hit else { return [] }
        var steps: [(role: String, subrole: String, frame: CGRect)] = []
        for _ in 0..<8 {
            func value<T>(_ name: String) -> T? {
                var value: CFTypeRef?
                guard AXUIElementCopyAttributeValue(element, name as CFString, &value) == .success else { return nil }
                return value as? T
            }
            let role: String = value(kAXRoleAttribute) ?? "?"
            var origin = CGPoint.zero, size = CGSize.zero
            if let position: AXValue = value(kAXPositionAttribute) { AXValueGetValue(position, .cgPoint, &origin) }
            if let extent: AXValue = value(kAXSizeAttribute) { AXValueGetValue(extent, .cgSize, &size) }
            steps.append((role, value(kAXSubroleAttribute) ?? "",
                          CGRect(x: origin.x - frame.minX, y: origin.y - frame.minY, width: size.width, height: size.height)))
            guard role != kAXWindowRole, role != kAXApplicationRole, let parent: AXUIElement = value(kAXParentAttribute) else { break }
            element = parent
        }
        return steps
    }

    private func configuration(_ window: SCWindow, display: SCDisplay, background: CGColor) -> SCStreamConfiguration {
        let config = SCStreamConfiguration()
        config.sourceRect = window.frame.offsetBy(dx: -display.frame.minX, dy: -display.frame.minY)
        config.width = max(2, Int(window.frame.width * scale))
        config.height = max(2, Int(window.frame.height * scale))
        config.pixelFormat = kCVPixelFormatType_32BGRA
        config.showsCursor = false
        config.ignoreShadowsDisplay = true
        config.backgroundColor = background
        return config
    }

    /// Window sizes already checked by `checkRectangle`, once each.
    private var checked: Set<String> = []

    /// A window that comes out solid from edge to edge is rare: on this
    /// system even plain windows have round corners. A pop-up with a
    /// see-through margin around what it shows has been measured so (Chrome's
    /// address bar suggestions), and the client then shows that margin with
    /// whatever the stage had behind it. Takes the window again on white and
    /// logs whether any of it changed with the background, and where the part
    /// that did not change lies: numbers about its outline, never its picture.
    private func checkRectangle(_ first: CGImage, window: SCWindow, display: SCDisplay, filter: SCContentFilter) {
        let config = configuration(window, display: display, background: .white)
        SCScreenshotManager.captureImage(contentFilter: filter, configuration: config) { second, error in
            let id = window.windowID
            guard let second, second.width == first.width, second.height == first.height,
                  let a = Self.pixels(first), let b = Self.pixels(second) else {
                Log.info("shape: window \(id) check not taken: \(error?.localizedDescription ?? "no matching picture")")
                return
            }
            let width = first.width, height = first.height
            var changed = 0
            var solid = (minX: width, minY: height, maxX: -1, maxY: -1)
            for y in 0..<height {
                for x in 0..<width {
                    let index = (y * width + x) * 4
                    let difference = max(abs(Int(a[index]) - Int(b[index])), abs(Int(a[index + 1]) - Int(b[index + 1])),
                                         abs(Int(a[index + 2]) - Int(b[index + 2])))
                    if difference > 40 {
                        changed += 1
                    } else {
                        solid = (min(solid.minX, x), min(solid.minY, y), max(solid.maxX, x), max(solid.maxY, y))
                    }
                }
            }
            let points = solid.maxX < 0 ? "none" : String(format: "(%.0f, %.0f, %.0f, %.0f)",
                Double(solid.minX) / self.scale, Double(solid.minY) / self.scale,
                Double(solid.maxX - solid.minX + 1) / self.scale, Double(solid.maxY - solid.minY + 1) / self.scale)
            Log.info("shape: window \(id) layer \(window.windowLayer) (\(window.owningApplication?.applicationName ?? "?")) "
                + "solid in its alpha (alpha info \(first.alphaInfo.rawValue), \(first.bitsPerPixel) bits); on white "
                + "\(changed) of \(width * height) pixels changed, unchanged part at \(points) in the window's points")
        }
    }

    /// The picture as 8-bit premultiplied RGBA, top row first.
    private static func pixels(_ image: CGImage) -> [UInt8]? {
        let width = image.width, height = image.height
        var pixels = [UInt8](repeating: 0, count: width * height * 4)
        guard let context = CGContext(data: &pixels, width: width, height: height, bitsPerComponent: 8,
                                      bytesPerRow: width * 4, space: CGColorSpaceCreateDeviceRGB(),
                                      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
        return pixels
    }

    private func shape(of image: CGImage, id: CGWindowID) -> WindowShape? {
        let width = image.width, height = image.height
        let corner = min(Self.corner, width / 2, height / 2)
        guard corner >= 2, let alpha = Self.alpha(of: image) else { return nil }

        guard Outline.isRoundedRectangle(alpha, width: width, height: height, corner: corner) else {
            // Not a shape four corners can describe: send all of it.
            guard let packed = try? (Data(Outline.withoutShadow(alpha)) as NSData).compressed(using: .zlib) as Data,
                  packed.count <= Self.maskLimit else {
                return WindowShape(windowID: id, side: 0, scale: scale, alpha: Data())
            }
            return WindowShape(windowID: id, side: 0, scale: scale, alpha: Data(),
                               maskWidth: width, maskHeight: height, mask: packed)
        }

        // A fully opaque rectangle has nothing to cut. The shadow some
        // windows draw inside their own edges (Chrome's address bar
        // suggestions) is left out, as for a full mask: kept, the client
        // would shade the whole see-through margin round what they show.
        let side = corner * 2 + 1
        var patch = [UInt8](repeating: 255, count: side * side)
        var anyTransparent = false
        for row in 0..<side {
            // Rows above the middle come from the top of the window, rows
            // below it from the bottom; the middle row is an ordinary edge row.
            let sourceRow = row < corner ? row : row == corner ? height / 2 : height - (side - row)
            for column in 0..<side {
                let sourceColumn = column < corner ? column : column == corner ? width / 2 : width - (side - column)
                let value = Outline.withoutShadow(alpha[sourceRow * width + sourceColumn])
                patch[row * side + column] = value
                if value < 250 { anyTransparent = true }
            }
        }
        guard anyTransparent else {
            return WindowShape(windowID: id, side: 0, scale: scale, alpha: Data())
        }
        return WindowShape(windowID: id, side: side, scale: scale, alpha: Data(patch))
    }
}
