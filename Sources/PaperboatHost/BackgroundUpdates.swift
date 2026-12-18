import AppKit
import PaperboatKit

/// Updates for a Mac that only shares its windows, where nobody opens Paperboat.
///
/// Paperboat Host has no updater of its own: it is updated with the Paperboat it
/// lives in. So while sharing is on, it has Paperboat look: a few minutes after
/// launch and then about once a day it runs `Paperboat --update-in-background`
/// (QuietUpdate in Paperboat), which shows nothing, installs what it finds and
/// quits. Not while Paperboat runs normally on this Mac: its own updater looks.
///
/// Whoever replaced the bundle (that run, or Paperboat's own updater), Paperboat Host
/// notices that the Paperboat Host on disk is no longer the one running, and
/// starts again from it once no device is connected.
///
/// Only when Paperboat has an update feed (a release build) and Paperboat Host is
/// inside it. For tests, `defaults write <Paperboat Host's identifier>` with
/// `updateCheckDelay`, `updateCheckInterval` and `bundleCheckInterval`
/// (seconds) shorten the waits.
final class BackgroundUpdates {
    /// Whether a device is connected: starting again waits until none is.
    var isBusy: () -> Bool = { false }

    private let paperboat: URL
    private let paperboatID: String?
    private var checkTimer: Timer?
    private var bundleTimer: Timer?
    private var running: Process?
    private var waitingSaid = false

    init?() {
        guard let parent = LoginItem.parent,
              let info = NSDictionary(contentsOf: parent.appendingPathComponent("Contents/Info.plist")) as? [String: Any],
              let name = info["CFBundleExecutable"] as? String else { return nil }
        guard !(info["SUFeedURL"] as? String ?? "").isEmpty else {
            Log.info("update: Paperboat has no update feed; no background checks")
            return nil
        }
        paperboat = parent.appendingPathComponent("Contents/MacOS/\(name)")
        paperboatID = info["CFBundleIdentifier"] as? String
    }

    private static func seconds(_ key: String, _ fallback: Double) -> Double {
        let value = UserDefaults.standard.double(forKey: key)
        return value > 0 ? value : fallback
    }

    func start() {
        let delay = Self.seconds("updateCheckDelay", 5 * 60)
        let interval = Self.seconds("updateCheckInterval", 24 * 3600)
        let bundle = Self.seconds("bundleCheckInterval", 60)
        Log.info("update: Paperboat looks for updates in \(Int(delay)) s, then every \(Int(interval)) s")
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
            self?.runPaperboat()
        }
    }

    private func runPaperboat() {
        guard running == nil else { return }
        // Paperboat as an app in the Dock: not `Paperboat --sharing`, nor an earlier quiet run.
        if let paperboatID, NSRunningApplication.runningApplications(withBundleIdentifier: paperboatID).contains(where: { $0.activationPolicy == .regular }) {
            Log.info("update: Paperboat runs; its own updater looks")
            return
        }
        let task = Process()
        task.executableURL = paperboat
        task.arguments = ["--update-in-background"]
        task.standardOutput = FileHandle.nullDevice
        task.standardError = FileHandle.nullDevice
        task.terminationHandler = { [weak self] task in
            DispatchQueue.main.async {
                Log.info("update: Paperboat's check ended (\(task.terminationStatus))")
                self?.running = nil
                self?.watchBundle()
            }
        }
        do {
            try task.run()
            running = task
            Log.info("update: Paperboat is looking for updates (pid \(task.processIdentifier))")
        } catch {
            Log.error("update: cannot run \(paperboat.path): \(error)")
        }
    }

    /// The Paperboat Host on disk, after an update replaced the bundle.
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
