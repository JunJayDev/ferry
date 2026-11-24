import AppKit
import FerryKit
import Sparkle

/// Automatic updates for the host (Sparkle), shown in its menu and nowhere
/// else.
///
/// Sparkle's own windows are not used. Several of its alerts are modal
/// loops, and one started from the main queue would keep the host's
/// networking there waiting until somebody at this Mac clicks (see
/// PairingPrompt). Besides, whoever uses the host is usually at the other
/// Mac and would never see a window here. So the host checks about once a
/// day, downloads what it finds, and installs it and starts again as soon as
/// no device is connected. The menu item says where it is, and installs at
/// once when clicked.
///
/// Only a release build carries an update feed. Without one no updater is
/// made, nothing goes over the network, and the menu item says so.
final class HostUpdater: NSObject, SPUUserDriver, SPUUpdaterDelegate {
    enum State: Equatable {
        /// This build has no update feed.
        case off
        case idle
        case checking
        case downloading(version: String, percent: Int?)
        /// Downloaded and unpacked; waits until no device is connected.
        case ready(version: String)
        case installing(version: String)
    }

    private(set) var state: State = .off { didSet { if state != oldValue { changed() } } }
    /// What the last check came to, for under the menu item.
    private(set) var note: String? { didSet { if note != oldValue { changed() } } }
    var onChange: (() -> Void)?
    /// Whether a device is connected. An update waits until none is.
    var isBusy: () -> Bool = { false }

    private var updater: SPUUpdater?
    private var installReply: ((SPUUserUpdateChoice) -> Void)?
    private var version = ""
    private var expectedLength: UInt64 = 0
    private var receivedLength: UInt64 = 0

    /// Whether this build has an update feed and the key to check updates with.
    static var isConfigured: Bool {
        let info = Bundle.main.infoDictionary ?? [:]
        return !(info["SUFeedURL"] as? String ?? "").isEmpty && !(info["SUPublicEDKey"] as? String ?? "").isEmpty
    }

    /// What `--version` prints.
    static var summary: String {
        let sparkle = Bundle(for: SPUUpdater.self).object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "?"
        let feed = Bundle.main.object(forInfoDictionaryKey: "SUFeedURL") as? String
        return "Ferry Host \(AppBundle.version), \(Bundle.main.bundleIdentifier ?? "no bundle"), Sparkle \(sparkle), "
            + (isConfigured ? "updates from \(feed ?? "")" : "no updates")
    }

    /// Whether the host opens again after installing. Not in a test, which
    /// must not leave a host running on this Mac.
    private let relaunches: Bool

    init(relaunches: Bool = true) {
        self.relaunches = relaunches
        super.init()
        guard Self.isConfigured else {
            Log.info("update: this build has no update feed")
            return
        }
        let updater = SPUUpdater(hostBundle: .main, applicationBundle: .main, userDriver: self, delegate: self)
        do {
            try updater.start()
            self.updater = updater
            state = .idle
            Log.info("update: checking \(updater.feedURL?.absoluteString ?? "?") every \(Int(updater.updateCheckInterval / 3600)) h")
        } catch {
            Log.error("update: could not start: \(error.localizedDescription)")
            note = L("自动更新没能启动", "Automatic updates couldn't start")
        }
    }

    // MARK: The menu

    var menuTitle: String {
        switch state {
        case .off: return L("这个版本不自动更新", "No Automatic Updates in This Version")
        case .idle: return L("检查更新…", "Check for Updates…")
        case .checking: return L("正在检查更新…", "Checking for updates…")
        case .downloading(let version, let percent):
            return L("正在下载 \(version)", "Downloading \(version)") + (percent.map { L("（\($0)%）", " (\($0)%)") } ?? "…")
        case .ready(let version): return L("安装 \(version) 并重新打开", "Install \(version) and Reopen")
        case .installing(let version): return L("正在安装 \(version)…", "Installing \(version)…")
        }
    }

    var menuNote: String? {
        if case .ready = state { return L("会断开正在连接的设备；没有设备连接时会自己安装", "Disconnects the connected device. Installs by itself once no device is connected.") }
        return note
    }

    var menuEnabled: Bool {
        switch state {
        case .idle, .ready: return true
        default: return false
        }
    }

    @objc func menuAction() {
        switch state {
        case .idle: checkNow()
        case .ready: install()
        default: break
        }
    }

    func checkNow() {
        note = nil
        updater?.checkForUpdates()
    }

    /// For tests: a check as the daily one runs it.
    func checkInBackground() {
        updater?.checkForUpdatesInBackground()
    }

    /// Called whenever the host's status is read again: an update waiting
    /// for the last device to go goes in once none is connected.
    func installIfIdle() {
        if case .ready = state, !isBusy() { install() }
    }

    private func install() {
        guard let reply = installReply else { return }
        installReply = nil
        Log.info("update: installing \(version) and starting again")
        state = .installing(version: version)
        reply(.install)
    }

    private func changed() {
        onChange?()
    }

    // MARK: SPUUserDriver

    func show(_ request: SPUUpdatePermissionRequest, reply: @escaping (SUUpdatePermissionResponse) -> Void) {
        // Not asked: SUEnableAutomaticChecks is in the Info.plist.
        reply(SUUpdatePermissionResponse(automaticUpdateChecks: true, sendSystemProfile: false))
    }

    func showUserInitiatedUpdateCheck(cancellation: @escaping () -> Void) {
        state = .checking
    }

    func showUpdateFound(with appcastItem: SUAppcastItem, state userState: SPUUserUpdateState,
                         reply: @escaping (SPUUserUpdateChoice) -> Void) {
        version = appcastItem.displayVersionString
        Log.info("update: found \(version) (\(appcastItem.versionString)), \(userState.stage.rawValue == 0 ? "to download" : "downloaded")")
        if appcastItem.isInformationOnlyUpdate {
            note = L("有新版本 \(version)，需要手动下载", "Version \(version) is out; download it by hand")
            state = .idle
            return reply(.dismiss)
        }
        switch userState.stage {
        case .installing:
            // Unpacked and handed to the installer before; installing now
            // means starting again, so it waits like any other.
            installReply = reply
            state = .ready(version: version)
            DispatchQueue.main.async { self.installIfIdle() }
        default:
            state = .downloading(version: version, percent: nil)
            reply(.install)
        }
    }

    func showUpdateReleaseNotes(with downloadData: SPUDownloadData) {}

    func showUpdateReleaseNotesFailedToDownloadWithError(_ error: any Error) {}

    func showUpdateNotFoundWithError(_ error: any Error, acknowledgement: @escaping () -> Void) {
        Log.info("update: none newer than \(AppBundle.version)")
        note = L("已是最新版本（\(AppBundle.version)）", "Up to date (\(AppBundle.version))")
        state = .idle
        acknowledgement()
    }

    func showUpdaterError(_ error: any Error, acknowledgement: @escaping () -> Void) {
        Log.error("update: \(error.localizedDescription)")
        note = L("更新没有成功：\(error.localizedDescription)", "Update failed: \(error.localizedDescription)")
        installReply = nil
        state = .idle
        acknowledgement()
    }

    func showDownloadInitiated(cancellation: @escaping () -> Void) {
        expectedLength = 0
        receivedLength = 0
        state = .downloading(version: version, percent: nil)
    }

    func showDownloadDidReceiveExpectedContentLength(_ expectedContentLength: UInt64) {
        expectedLength = expectedContentLength
    }

    func showDownloadDidReceiveData(ofLength length: UInt64) {
        receivedLength += length
        guard expectedLength > 0 else { return }
        state = .downloading(version: version, percent: Int(min(100, receivedLength * 100 / expectedLength)))
    }

    func showDownloadDidStartExtractingUpdate() {
        Log.info("update: downloaded \(receivedLength) bytes, unpacking")
    }

    func showExtractionReceivedProgress(_ progress: Double) {}

    func showReady(toInstallAndRelaunch reply: @escaping (SPUUserUpdateChoice) -> Void) {
        Log.info("update: \(version) ready to install")
        installReply = reply
        state = .ready(version: version)
        DispatchQueue.main.async { self.installIfIdle() }
    }

    func showInstallingUpdate(withApplicationTerminated applicationTerminated: Bool,
                              retryTerminatingApplication: @escaping () -> Void) {
        state = .installing(version: version)
    }

    func showUpdateInstalledAndRelaunched(_ relaunched: Bool, acknowledgement: @escaping () -> Void) {
        acknowledgement()
    }

    func dismissUpdateInstallation() {
        // The end of every check. One that found nothing or failed has said
        // so in `note` already. One that is installing ends with the host
        // quitting.
        installReply = nil
        switch state {
        case .off, .installing: break
        default: state = .idle
        }
    }

    func showUpdateInFocus() {}

    // MARK: SPUUpdaterDelegate

    func updater(_ updater: SPUUpdater, didAbortWithError error: any Error) {
        Log.info("update: check ended: \(error.localizedDescription)")
    }

    func updaterShouldRelaunchApplication(_ updater: SPUUpdater) -> Bool {
        relaunches
    }
}

/// `--update-test <dir>`: the host's updater alone, against the feed the
/// build carries, with nothing else of the host: no menu bar item, no
/// listener, nothing asked of the system, and no new start after installing.
///
/// `<dir>/busy` existing stands for a connected device. `<dir>/command.json`,
/// `{"seq": 1, "press": "menu"}`, clicks the menu item. Every change of what
/// the menu item says is appended to `<dir>/states.jsonl`.
final class HostUpdateTest {
    private let updater = HostUpdater(relaunches: false)
    private let directory: URL
    private var timer: Timer?
    private var seen = 0

    init(directory: URL) {
        self.directory = directory
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let busy = directory.appendingPathComponent("busy")
        updater.isBusy = { FileManager.default.fileExists(atPath: busy.path) }
        updater.onChange = { [weak self] in
            guard let self else { return }
            self.report()
            // Sparkle installs once the app has quit; the real host is
            // made to quit and open again by Sparkle itself.
            if case .installing = self.updater.state {
                Log.info("update-test: quitting so that the update goes in")
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { NSApp.terminate(nil) }
            }
        }
        report()
        timer = Timer.scheduledTimer(withTimeInterval: 0.25, repeats: true) { [weak self] _ in self?.tick() }
    }

    private func tick() {
        let file = directory.appendingPathComponent("command.json")
        if let data = try? Data(contentsOf: file),
           let command = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
           let seq = command["seq"] as? Int, seq > seen {
            seen = seq
            Log.info("update-test: pressing \(command["press"] as? String ?? "?")")
            if command["press"] as? String == "menu" { updater.menuAction() }
        }
        // As the host's status check does every two seconds.
        updater.installIfIdle()
    }

    private func report() {
        let line: [String: Any] = [
            "time": Date().timeIntervalSince1970,
            "title": updater.menuTitle,
            "note": updater.menuNote ?? "",
            "enabled": updater.menuEnabled,
            "busy": updater.isBusy(),
        ]
        guard var data = try? JSONSerialization.data(withJSONObject: line, options: [.sortedKeys]) else { return }
        data.append(0x0A)
        let file = directory.appendingPathComponent("states.jsonl")
        if let handle = try? FileHandle(forWritingTo: file) {
            handle.seekToEndOfFile()
            handle.write(data)
            try? handle.close()
        } else {
            try? data.write(to: file)
        }
    }
}
