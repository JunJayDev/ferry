import AppKit
import PaperboatKit

/// Paperboat was called Ferry until 0.5.0. Sparkle installs an update where
/// the app was, so a copy updated from Ferry is still `Ferry.app` on disk,
/// and Finder, Launchpad and Spotlight go on calling it Ferry. At its first
/// launch such a copy gives itself its new name, starts again from there, and
/// registers Paperboat Host anew at its new place (`afterRename`).
enum FormerName {
    static let formerBundleName = "Ferry.app"
    static let afterRenameArgument = "--after-rename"

    /// Where the app should be instead of `bundle`, or nil when it needs no
    /// move: it has its own name, a `Paperboat.app` is there already, or the
    /// folder cannot be written (a disk image, a translocated copy).
    static func newLocation(for bundle: URL, fileManager: FileManager = .default) -> URL? {
        guard bundle.lastPathComponent == formerBundleName else { return nil }
        let folder = bundle.deletingLastPathComponent()
        let target = folder.appendingPathComponent("Paperboat.app")
        guard !fileManager.fileExists(atPath: target.path), fileManager.isWritableFile(atPath: folder.path) else { return nil }
        return target
    }

    /// Renames the running app and starts it again from its new place.
    /// Returns only when nothing was moved.
    static func moveAndRelaunchIfNeeded() {
        let bundle = Bundle.main.bundleURL
        guard let target = newLocation(for: bundle) else { return }
        do {
            try FileManager.default.moveItem(at: bundle, to: target)
        } catch {
            Log.error("rename: could not move \(bundle.path) to \(target.path): \(error)")
            return
        }
        Log.info("rename: moved \(bundle.path) to \(target.path), starting again from there")
        Log.flush()
        // `open` waits a moment, so this copy has quit when the new one starts.
        let relaunch = Process()
        relaunch.executableURL = URL(fileURLWithPath: "/bin/sh")
        relaunch.arguments = ["-c", "sleep 1; /usr/bin/open \"$0\" --args \(afterRenameArgument)", target.path]
        // A test under a HOME of its own stops here: the copy `open` starts
        // would get the user's real HOME, and their real data folder.
        if ProcessInfo.processInfo.environment["PAPERBOAT_RENAME_TEST"] != nil {
            Log.info("rename: would run \(relaunch.arguments!.joined(separator: " "))")
            Log.flush()
            exit(0)
        }
        do {
            try relaunch.run()
        } catch {
            Log.error("rename: could not start \(target.path): \(error)")
            return
        }
        exit(0)
    }

    /// macOS knew Paperboat Host at the old place; registering it again from
    /// the new one keeps sharing on across logins.
    static func afterRename() {
        guard CommandLine.arguments.contains(afterRenameArgument), Sharing.isOn else { return }
        Log.info("rename: registering Paperboat Host again at \(Sharing.helperURL.path)")
        Sharing.set(true)
    }
}
