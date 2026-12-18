import AppKit
import PaperboatKit

/// The apps on this Mac that a client may open, and the opening: what the
/// Dock and Launchpad are for someone sitting at this Mac. Without it a
/// client could only fetch windows that someone had opened here before.
enum AppLauncher {
    /// Apps are looked for in these folders and in the folders inside them
    /// (Utilities, a store's own folder), no deeper.
    /// Safari is in a folder of its own, which the Finder shows as part of
    /// Applications and a listing of that folder leaves out.
    private static var folders: [URL] {
        ["/Applications", "/System/Applications", "/System/Cryptexes/App/System/Applications",
         NSHomeDirectory() + "/Applications"].map { URL(fileURLWithPath: $0) }
    }
    /// The Finder lives elsewhere, and is the way to this Mac's files.
    private static let others = [URL(fileURLWithPath: "/System/Library/CoreServices/Finder.app")]

    static func catalog() -> [LaunchableApp] {
        let files = FileManager.default
        func contents(_ folder: URL) -> [URL] {
            (try? files.contentsOfDirectory(at: folder, includingPropertiesForKeys: [.isDirectoryKey],
                                            options: [.skipsHiddenFiles])) ?? []
        }
        var bundles: [URL] = []
        for folder in folders {
            for item in contents(folder) {
                if item.pathExtension == "app" {
                    bundles.append(item)
                } else if (try? item.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true {
                    bundles += contents(item).filter { $0.pathExtension == "app" }
                }
            }
        }
        bundles += others.filter { files.fileExists(atPath: $0.path) }

        let own = Bundle.main.bundlePath
        var seen = Set<String>()
        var apps: [LaunchableApp] = []
        for url in bundles where seen.insert(url.path).inserted {
            // Paperboat itself, which Paperboat Host is a part of.
            guard own != url.path, !own.hasPrefix(url.path + "/"), let bundle = Bundle(url: url) else { continue }
            // Apps without windows of their own: menu bar items, helpers.
            func flag(_ key: String) -> Bool {
                let value = bundle.object(forInfoDictionaryKey: key)
                return (value as? Bool) == true || (value as? String).map { ["1", "YES", "true"].contains($0) } == true
            }
            guard !flag("LSUIElement"), !flag("LSBackgroundOnly") else { continue }
            var name = files.displayName(atPath: url.path)
            if name.hasSuffix(".app") { name.removeLast(4) }
            apps.append(LaunchableApp(path: url.path, name: name, bundleID: bundle.bundleIdentifier))
        }
        return apps.sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
    }

    static func icon(path: String, side: Int) -> Data? {
        WindowDirector.iconPNG(NSWorkspace.shared.icon(forFile: path), side: side)
    }

    /// How long a starting app has to show a window.
    private static let startTime = 15.0
    /// How long a running app that has windows has to open another: most
    /// only come forward when their Dock icon is clicked.
    private static let reopenTime = 1.5
    private static let step = 0.25

    /// Opens the app as a click on its Dock icon does, and looks for the
    /// window to hand to the client: one that the app opens now, or else the
    /// front one it had. `done` is called on `queue`.
    ///
    /// The app is not brought forward here. The fetch that follows does
    /// that, and remembers which app was in front on this Mac before it.
    static func open(path: String, queue: DispatchQueue, done: @escaping (AppOpened) -> Void) {
        guard catalog().contains(where: { $0.path == path }) else {
            return queue.async {
                done(AppOpened(path: path, windowID: nil, failure: CocoaError(.fileNoSuchFile).localizedDescription))
            }
        }
        let url = URL(fileURLWithPath: path)
        // By its place, or by its identifier: the system names some places
        // in more than one way (Safari's).
        let place = url.resolvingSymlinksInPath().path
        let identifier = Bundle(url: url)?.bundleIdentifier
        let running = NSWorkspace.shared.runningApplications.first {
            $0.bundleURL?.resolvingSymlinksInPath().path == place || (identifier != nil && $0.bundleIdentifier == identifier)
        }
        let had = Set(running.map { windowIDs(of: $0.processIdentifier) } ?? [])
        let configuration = NSWorkspace.OpenConfiguration()
        configuration.activates = false
        configuration.addsToRecentItems = false
        NSWorkspace.shared.openApplication(at: url, configuration: configuration) { app, error in
            queue.async {
                guard let app else {
                    Log.error("apps: \(path) did not open: \(error?.localizedDescription ?? "no reason given")")
                    return done(AppOpened(path: path, windowID: nil, failure: error?.localizedDescription ?? ""))
                }
                Log.info("apps: opened \(path) (pid \(app.processIdentifier), \(had.isEmpty ? "no window before" : "\(had.count) windows before"))")
                let until = uptime() + (had.isEmpty ? startTime : reopenTime)
                wait(for: app, had: had, seenNew: nil, until: until, queue: queue) { id in
                    Log.info("apps: \(path): \(id.map { "window \($0)" } ?? "no window")")
                    done(AppOpened(path: path, windowID: id))
                }
            }
        }
    }

    /// On `queue`, every `step`. A new window counts once it has been there
    /// for two looks in a row: some apps show one for a moment while they
    /// start.
    private static func wait(for app: NSRunningApplication, had: Set<CGWindowID>, seenNew: CGWindowID?, until: Double,
                             queue: DispatchQueue, done: @escaping (CGWindowID?) -> Void) {
        guard !app.isTerminated else { return done(nil) }
        let ids = windowIDs(of: app.processIdentifier)
        let new = ids.filter { !had.contains($0) }
        if let seenNew, new.contains(seenNew) { return done(seenNew) }
        guard uptime() < until else { return done(new.first ?? ids.first) }
        queue.asyncAfter(deadline: .now() + step) {
            wait(for: app, had: had, seenNew: new.first, until: until, queue: queue, done: done)
        }
    }

    /// Front to back, as the app lists them.
    private static func windowIDs(of pid: pid_t) -> [CGWindowID] {
        WindowDirector.fetchable(of: pid).compactMap(\.windowID)
    }
}
