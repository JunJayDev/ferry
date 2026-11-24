import AppKit
import FerryKit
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
    private let queue = DispatchQueue(label: "ferry.shapes", qos: .userInitiated)
    /// The size each known window had when it was last measured.
    private var measured: [CGWindowID: CGSize] = [:]
    private var sent: [CGWindowID: WindowShape] = [:]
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
                let config = SCStreamConfiguration()
                config.sourceRect = window.frame.offsetBy(dx: -display.frame.minX, dy: -display.frame.minY)
                config.width = max(2, Int(window.frame.width * self.scale))
                config.height = max(2, Int(window.frame.height * self.scale))
                config.pixelFormat = kCVPixelFormatType_32BGRA
                config.showsCursor = false
                config.ignoreShadowsDisplay = true
                config.backgroundColor = .clear
                let filter = SCContentFilter(display: display, including: [window])
                SCScreenshotManager.captureImage(contentFilter: filter, configuration: config) { image, _ in
                    guard let image, let shape = self.shape(of: image, id: id) else { return }
                    self.lock.lock()
                    let changed = self.sent[id] != shape
                    self.sent[id] = shape
                    self.lock.unlock()
                    if changed {
                        Log.info("shape: window \(id) \(image.width)x\(image.height): \(shape.mask != nil ? "full mask, \(shape.mask!.count) bytes" : shape.side == 0 ? "rectangle" : "corners")")
                        self.onShape?(shape)
                    }
                }
            }
        }
    }

    private func shape(of image: CGImage, id: CGWindowID) -> WindowShape? {
        let width = image.width, height = image.height
        let corner = min(Self.corner, width / 2, height / 2)
        guard corner >= 2 else { return nil }
        // Draw into a known layout: 8-bit alpha only.
        var alpha = [UInt8](repeating: 0, count: width * height)
        guard let context = CGContext(data: &alpha, width: width, height: height, bitsPerComponent: 8,
                                      bytesPerRow: width, space: CGColorSpaceCreateDeviceGray(),
                                      bitmapInfo: CGImageAlphaInfo.alphaOnly.rawValue) else { return nil }
        context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))

        guard Outline.isRoundedRectangle(alpha, width: width, height: height, corner: corner) else {
            // Not a shape four corners can describe: send all of it.
            guard let packed = try? (Data(Outline.withoutShadow(alpha)) as NSData).compressed(using: .zlib) as Data,
                  packed.count <= Self.maskLimit else {
                return WindowShape(windowID: id, side: 0, scale: scale, alpha: Data())
            }
            return WindowShape(windowID: id, side: 0, scale: scale, alpha: Data(),
                               maskWidth: width, maskHeight: height, mask: packed)
        }

        // A fully opaque rectangle has nothing to cut.
        let side = corner * 2 + 1
        var patch = [UInt8](repeating: 255, count: side * side)
        var anyTransparent = false
        for row in 0..<side {
            // Rows above the middle come from the top of the window, rows
            // below it from the bottom; the middle row is an ordinary edge row.
            let sourceRow = row < corner ? row : row == corner ? height / 2 : height - (side - row)
            for column in 0..<side {
                let sourceColumn = column < corner ? column : column == corner ? width / 2 : width - (side - column)
                let value = alpha[sourceRow * width + sourceColumn]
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
