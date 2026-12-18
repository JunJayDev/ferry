import AppKit
import PaperboatKit
import Sparkle

/// Automatic updates (Sparkle), with its standard windows: Paperboat is an app in
/// the Dock with the user in front of it. It checks about once a day and asks
/// before installing; the app menu's item checks at once.
///
/// Only a release build carries an update feed (Scripts/package.sh). Without
/// one no updater is made, nothing goes over the network, and the menu item
/// says so.
final class Updates: NSObject, SPUUpdaterDelegate {
    private var controller: SPUStandardUpdaterController?
    /// What a check came to, for tests: the version found, or nil.
    var onResult: ((String?) -> Void)?

    /// Whether this build has an update feed and the key to check updates with.
    static var isConfigured: Bool {
        let info = Bundle.main.infoDictionary ?? [:]
        return !(info["SUFeedURL"] as? String ?? "").isEmpty && !(info["SUPublicEDKey"] as? String ?? "").isEmpty
    }

    override init() {
        super.init()
        guard Self.isConfigured else {
            Log.info("update: this build has no update feed")
            return
        }
        controller = SPUStandardUpdaterController(startingUpdater: true, updaterDelegate: self, userDriverDelegate: nil)
        Log.info("update: checking \(controller?.updater.feedURL?.absoluteString ?? "?")")
    }

    /// What `--version` prints.
    static var summary: String {
        let sparkle = Bundle(for: SPUUpdater.self).object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "?"
        let feed = Bundle.main.object(forInfoDictionaryKey: "SUFeedURL") as? String
        return "Paperboat \(AppBundle.version), \(Bundle.main.bundleIdentifier ?? "no bundle"), Sparkle \(sparkle), "
            + (isConfigured ? "updates from \(feed ?? "")" : "no updates")
    }

    /// The app menu's item.
    func menuItem() -> NSMenuItem {
        guard let controller else {
            // No action: the menu shows it disabled.
            return NSMenuItem(title: L("这个版本不自动更新", "No Automatic Updates in This Version"), action: nil, keyEquivalent: "")
        }
        let item = NSMenuItem(title: L("检查更新…", "Check for Updates…"), action: #selector(SPUStandardUpdaterController.checkForUpdates(_:)),
                              keyEquivalent: "")
        item.target = controller
        return item
    }

    /// What the menu item does; also for tests.
    func checkNow() {
        controller?.checkForUpdates(nil)
    }

    /// Whether a check may start now: not while the updater is still
    /// starting, or while another check runs.
    var canCheck: Bool { controller?.updater.canCheckForUpdates ?? false }

    // MARK: SPUUpdaterDelegate (for the log)

    func updater(_ updater: SPUUpdater, didFindValidUpdate item: SUAppcastItem) {
        Log.info("update: found \(item.displayVersionString) (\(item.versionString))")
        onResult?("\(item.displayVersionString) (\(item.versionString))")
    }

    func updaterDidNotFindUpdate(_ updater: SPUUpdater) {
        Log.info("update: none newer than \(AppBundle.version)")
        onResult?(nil)
    }

    func updater(_ updater: SPUUpdater, willInstallUpdate item: SUAppcastItem) {
        Log.info("update: installing \(item.displayVersionString) (\(item.versionString))")
    }

    func updater(_ updater: SPUUpdater, didAbortWithError error: any Error) {
        Log.info("update: check ended: \(error.localizedDescription)")
    }
}

/// `--update-test <dir>`: the app menu and the updater, nothing else: no
/// window list, no search for hosts. Clicks 检查更新…, which opens Sparkle's
/// window, and writes to `<dir>/result.json` what the menu item says, what
/// the check found, and this app's windows, each captured into
/// `<dir>/window-<number>.png`. Quits a few seconds later.
final class ClientUpdateTest {
    private let updates: Updates
    private let directory: URL
    private var result: [String: Any] = [:]

    init(updates: Updates, menuItem: NSMenuItem, directory: URL) {
        self.updates = updates
        self.directory = directory
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        result["menuItem"] = menuItem.title
        result["menuItemEnabled"] = menuItem.action != nil
        result["version"] = AppBundle.version
        updates.onResult = { [weak self] found in
            guard let self else { return }
            self.result["found"] = found ?? ""
            // Sparkle's window, once it shows what it found.
            DispatchQueue.main.asyncAfter(deadline: .now() + 2) { self.finish() }
        }
        write()
        if menuItem.action == nil {
            finish()
        } else {
            NSApp.activate()
            clickWhenReady()
        }
        // Whatever happens, this run ends.
        DispatchQueue.main.asyncAfter(deadline: .now() + 30) { self.finish() }
    }

    private var finished = false

    /// The menu item, once the updater has started.
    private func clickWhenReady() {
        guard updates.canCheck else {
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.25) { [weak self] in self?.clickWhenReady() }
            return
        }
        Log.info("update-test: clicking 检查更新…")
        updates.checkNow()
    }

    private func finish() {
        guard !finished else { return }
        finished = true
        let windows = NSApp.windows.filter(\.isVisible)
        result["windows"] = windows.map { ["number": $0.windowNumber, "title": $0.title] }
        write()
        for window in windows {
            WindowShot.write(window, to: directory.appendingPathComponent("window-\(window.windowNumber).png"))
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 2) { NSApp.terminate(nil) }
    }

    private func write() {
        guard let data = try? JSONSerialization.data(withJSONObject: result, options: [.prettyPrinted, .sortedKeys]) else { return }
        try? data.write(to: directory.appendingPathComponent("result.json"), options: .atomic)
    }
}
