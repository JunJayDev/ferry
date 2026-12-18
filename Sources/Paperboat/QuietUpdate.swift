import AppKit
import PaperboatKit
import Sparkle

/// `Paperboat --update-in-background`: looks for an update and installs it
/// without showing anything, then quits. Paperboat Host runs it on a Mac that
/// only shares its windows, where nobody opens Paperboat (BackgroundUpdates in
/// Paperboat Host).
///
/// No window, no Dock icon (an accessory app from the start), never in
/// front. Sparkle's own windows are not used: this user driver answers for
/// them. An update found is downloaded and installed, with no new start of
/// Paperboat; Paperboat Host starts again from the new bundle by itself. Nothing
/// found, an error, or a build without a feed: it quits at once. Not while
/// Paperboat runs normally: that one's updater looks.
final class QuietUpdate: NSObject, NSApplicationDelegate, SPUUserDriver, SPUUpdaterDelegate {
    private var updater: SPUUpdater?
    private var installing = false
    /// Downloading or installing what was found.
    private var working = false
    private var finished = false

    func applicationDidFinishLaunching(_ notification: Notification) {
        guard Updates.isConfigured else { return finish("this build has no update feed") }
        let me = ProcessInfo.processInfo.processIdentifier
        if let id = Bundle.main.bundleIdentifier,
           NSRunningApplication.runningApplications(withBundleIdentifier: id).contains(where: {
               $0.processIdentifier != me && $0.activationPolicy == .regular
           }) {
            return finish("Paperboat runs; its own updater looks")
        }
        let updater = SPUUpdater(hostBundle: .main, applicationBundle: .main, userDriver: self, delegate: self)
        do {
            try updater.start()
        } catch {
            return finish("Sparkle could not start: \(error.localizedDescription)")
        }
        self.updater = updater
        checkWhenReady(tries: 40)
        // A download that never ends must not keep it running.
        DispatchQueue.main.asyncAfter(deadline: .now() + 15 * 60) { [weak self] in
            guard let self, !self.installing else { return }
            self.finish("gave up after 15 minutes")
        }
    }

    private func checkWhenReady(tries: Int) {
        guard let updater else { return }
        guard updater.canCheckForUpdates else {
            if tries == 0 { return finish("Sparkle never became ready") }
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.25) { [weak self] in self?.checkWhenReady(tries: tries - 1) }
            return
        }
        Log.info("update-in-background: checking \(updater.feedURL?.absoluteString ?? "?")")
        updater.checkForUpdates()
    }

    private func finish(_ why: String) {
        guard !finished else { return }
        finished = true
        Log.info("update-in-background: \(why); quitting (windows shown: \(NSApp.windows.filter(\.isVisible).count))")
        Log.flush()
        DispatchQueue.main.async { NSApp.terminate(nil) }
    }

    // MARK: SPUUserDriver

    func show(_ request: SPUUpdatePermissionRequest, reply: @escaping (SUUpdatePermissionResponse) -> Void) {
        reply(SUUpdatePermissionResponse(automaticUpdateChecks: true, sendSystemProfile: false))
    }

    func showUserInitiatedUpdateCheck(cancellation: @escaping () -> Void) {}

    func showUpdateFound(with appcastItem: SUAppcastItem, state: SPUUserUpdateState,
                         reply: @escaping (SPUUserUpdateChoice) -> Void) {
        let version = "\(appcastItem.displayVersionString) (\(appcastItem.versionString))"
        if appcastItem.isInformationOnlyUpdate {
            reply(.dismiss)
            return finish("\(version) is out, to be downloaded by hand")
        }
        Log.info("update-in-background: found \(version), \(state.stage == .notDownloaded ? "downloading" : "installing")")
        working = true
        reply(.install)
    }

    func showUpdateReleaseNotes(with downloadData: SPUDownloadData) {}
    func showUpdateReleaseNotesFailedToDownloadWithError(_ error: any Error) {}

    func showUpdateNotFoundWithError(_ error: any Error, acknowledgement: @escaping () -> Void) {
        acknowledgement()
        finish("none newer than \(AppBundle.version)")
    }

    func showUpdaterError(_ error: any Error, acknowledgement: @escaping () -> Void) {
        acknowledgement()
        finish("failed: \(error.localizedDescription)")
    }

    func showDownloadInitiated(cancellation: @escaping () -> Void) {}
    func showDownloadDidReceiveExpectedContentLength(_ expectedContentLength: UInt64) {}
    func showDownloadDidReceiveData(ofLength length: UInt64) {}
    func showDownloadDidStartExtractingUpdate() { Log.info("update-in-background: downloaded, unpacking") }
    func showExtractionReceivedProgress(_ progress: Double) {}

    func showReady(toInstallAndRelaunch reply: @escaping (SPUUserUpdateChoice) -> Void) {
        installing = true
        reply(.install)
        // Sparkle's installer replaces the bundle once this app has quit;
        // with no new start wanted, quitting is this app's part.
        finish("installing")
    }

    func showInstallingUpdate(withApplicationTerminated applicationTerminated: Bool,
                              retryTerminatingApplication: @escaping () -> Void) {
        installing = true
        finish("installing")
    }

    func showUpdateInstalledAndRelaunched(_ relaunched: Bool, acknowledgement: @escaping () -> Void) {
        acknowledgement()
    }

    func dismissUpdateInstallation() {
        if !working { finish("check ended") }
    }

    func showUpdateInFocus() {}

    // MARK: SPUUpdaterDelegate

    /// Paperboat Host starts again by itself; Paperboat stays closed.
    func updaterShouldRelaunchApplication(_ updater: SPUUpdater) -> Bool { false }

    func updater(_ updater: SPUUpdater, didAbortWithError error: any Error) {
        Log.info("update-in-background: check ended: \(error.localizedDescription)")
    }
}
