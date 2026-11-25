#if os(macOS)
import AppKit
import ScreenCaptureKit

/// For tests: a picture of one of the app's own windows, as the screen shows
/// it. An app may take pictures of its own windows without the Screen
/// Recording permission, and nothing else of the screen is in them.
/// `childWindows`: with the windows attached to it (a sheet, a bar that
/// follows it), else the window alone.
public enum WindowShot {
    public static func write(_ window: NSWindow, to url: URL, childWindows: Bool = true,
                             completion: (@Sendable (Bool) -> Void)? = nil) {
        let number = CGWindowID(window.windowNumber)
        let scale = window.backingScaleFactor
        let size = window.frame.size
        SCShareableContent.getCurrentProcessShareableContent { content, error in
            guard let target = content?.windows.first(where: { $0.windowID == number }) else {
                Log.error("shot: window \(number) is not on offer: \(String(describing: error))")
                completion?(false)
                return
            }
            let config = SCStreamConfiguration()
            config.showsCursor = false
            config.ignoreShadowsSingleWindow = true
            config.includeChildWindows = childWindows
            config.width = Int(size.width * scale)
            config.height = Int(size.height * scale)
            SCScreenshotManager.captureImage(contentFilter: SCContentFilter(desktopIndependentWindow: target),
                                             configuration: config) { image, error in
                guard let image, let png = NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:]) else {
                    Log.error("shot: \(String(describing: error))")
                    completion?(false)
                    return
                }
                try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
                let written = (try? png.write(to: url)) != nil
                if written { Log.info("shot: wrote \(url.path)") }
                completion?(written)
            }
        }
    }
}
#endif
