import AppKit
import FerryKit

/// Updates for a Mac that only shares its windows, where nobody opens Ferry.
///
/// Ferry Host has no updater of its own: it is updated with the Ferry it
/// lives in. So while sharing is on, it has Ferry look: a few minutes after
/// launch and then about once a day it runs `Ferry --update-in-background`
/// (QuietUpdate in Ferry), which shows nothing, installs what it finds and
/// quits. Not while Ferry runs normally on this Mac: its own updater looks.
///
/// Whoever replaced the bundle (that run, or Ferry's own updater), Ferry Host
/// notices that the Ferry Host on disk is no longer the one running, and
/// starts again from it once no device is connected.
///
/// Only when Ferry has an update feed (a release build) and Ferry Host is
/// inside it. For tests, `defaults write <Ferry Host's identifier>` with
/// `updateCheckDelay`, `updateCheckInterval` and `bundleCheckInterval`
/// (seconds) shorten the waits.
final class BackgroundUpdates {
    /// Whether a device is connected: starting again waits until none is.
    var isBusy: () -> Bool = { false }

    private let ferry: URL
    private let ferryID: String?
    private var checkTimer: Timer?
    private var bundleTimer: Timer?
    private var running: Process?
    private var waitingSaid = false

    init?() {
        guard let parent = LoginItem.parent,
              let info = NSDictionary(contentsOf: parent.appendingPathComponent("Contents/Info.plist")) as? [String: Any],
              let name = info["CFBundleExecutable"] as? String else { return nil }
        guard !(info["SUFeedURL"] as? String ?? "").isEmpty else {
            Log.info("update: Ferry has no update feed; no background checks")
            return nil
        }
        ferry = parent.appendingPathComponent("Contents/MacOS/\(name)")
        ferryID = info["CFBundleIdentifier"] as? String
    }

    private static func seconds(_ key: String, _ fallback: Double) -> Double {
        let value = UserDefaults.standard.double(forKey: key)
        return value > 0 ? value : fallback
    }

    func start() {
        let delay = Self.seconds("updateCheckDelay", 5 * 60)
        let interval = Self.seconds("updateCheckInterval", 24 * 3600)
        let bundle = Self.seconds("bundleCheckInterval", 60)
        Log.info("update: Ferry looks for updates in \(Int(delay)) s, then every \(Int(interval)) s")
        checkTimer = Timer.scheduledTimer(withTimeInterval: delay, repeats: false) { [weak self] _ in
            self?.check()
            self?.checkTimer = Timer.scheduledTimer(withTimeInterval: interval, repeats: true) { [weak self] _ in self?.check() }
        }
        bundleTimer = Timer.scheduledTimer(withTimeInterval: bundle, repeats: true) { [weak self] _ in self?.watchBundle() }
    }

    private func check() {
        guard running == nil else { return }
        LoginItem.refresh { [weak self] on in
            guard on else { return Log.info("update: sharing is off; no check") }
            self?.runFerry()
        }
    }

    private func runFerry() {
        guard running == nil else { return }
        // Ferry as an app in the Dock: not `Ferry --sharing`, nor an earlier quiet run.
        if let ferryID, NSRunningApplication.runningApplications(withBundleIdentifier: ferryID).contains(where: { $0.activationPolicy == .regular }) {
            Log.info("update: Ferry runs; its own updater looks")
            return
        }
        let task = Process()
        task.executableURL = ferry
        task.arguments = ["--update-in-background"]
        task.standardOutput = FileHandle.nullDevice
        task.standardError = FileHandle.nullDevice
        task.terminationHandler = { [weak self] task in
            DispatchQueue.main.async {
                Log.info("update: Ferry's check ended (\(task.terminationStatus))")
                self?.running = nil
                self?.watchBundle()
            }
        }
        do {
            try task.run()
            running = task
            Log.info("update: Ferry is looking for updates (pid \(task.processIdentifier))")
        } catch {
            Log.error("update: cannot run \(ferry.path): \(error)")
        }
    }

    /// The Ferry Host on disk, after an update replaced the bundle.
    private func watchBundle() {
        guard let info = NSDictionary(contentsOf: Bundle.main.bundleURL.appendingPathComponent("Contents/Info.plist")),
              let short = info["CFBundleShortVersionString"] as? String,
              let build = info["CFBundleVersion"] as? String else { return }
        let onDisk = "\(short) (\(build))"
        guard onDisk != AppBundle.version else { return }
        if isBusy() {
            if !waitingSaid { Log.info("update: \(onDisk) is installed; starting again once no device is connected") }
            waitingSaid = true
            return
        }
        Log.info("update: \(onDisk) is installed in place of \(AppBundle.version); starting again")
        bundleTimer?.invalidate()
        checkTimer?.invalidate()
        RealSetup.reopen()
    }
}
