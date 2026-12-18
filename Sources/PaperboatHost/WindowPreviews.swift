import AppKit
import PaperboatKit
import ImageIO
import ScreenCaptureKit
import UniformTypeIdentifiers

/// Small pictures of windows, for a client whose list shows what each window
/// looks like. A phone's list has room for little text, and several windows
/// of one app are told apart at a glance by their pictures, not their titles.
final class WindowPreviews {
    private let lock = NSLock()
    /// A round is under way; another request in the meantime is dropped.
    private var busy = false

    /// Takes a picture of each window in `ids` that has one to give, at most
    /// `maxSide` pixels on the longer side. `each` runs on an arbitrary queue.
    func capture(_ ids: [CGWindowID], maxSide: Int, each: @escaping (WindowPreview) -> Void) {
        lock.lock()
        let already = busy
        busy = true
        lock.unlock()
        guard !already else { return }
        let side = Double(min(max(maxSide, 64), 1600))

        SCShareableContent.getExcludingDesktopWindows(false, onScreenWindowsOnly: false) { content, _ in
            let wanted = Set(ids)
            let windows = (content?.windows ?? []).filter { wanted.contains($0.windowID) && $0.frame.width >= 8 && $0.frame.height >= 8 }
            let group = DispatchGroup()
            for window in windows {
                let factor = min(side / window.frame.width, side / window.frame.height, 2)
                let config = SCStreamConfiguration()
                config.width = max(2, Int(window.frame.width * factor))
                config.height = max(2, Int(window.frame.height * factor))
                config.showsCursor = false
                config.ignoreShadowsSingleWindow = true
                group.enter()
                SCScreenshotManager.captureImage(contentFilter: SCContentFilter(desktopIndependentWindow: window),
                                                 configuration: config) { image, _ in
                    defer { group.leave() }
                    guard let image, let jpeg = Self.jpeg(image) else { return }
                    each(WindowPreview(windowID: window.windowID, jpeg: jpeg, width: image.width, height: image.height))
                }
            }
            group.notify(queue: .global()) {
                self.lock.lock()
                self.busy = false
                self.lock.unlock()
            }
        }
    }

    private static func jpeg(_ image: CGImage) -> Data? {
        let data = NSMutableData()
        guard let destination = CGImageDestinationCreateWithData(data, UTType.jpeg.identifier as CFString, 1, nil) else { return nil }
        CGImageDestinationAddImage(destination, image, [kCGImageDestinationLossyCompressionQuality: 0.6] as CFDictionary)
        return CGImageDestinationFinalize(destination) ? data as Data : nil
    }
}
