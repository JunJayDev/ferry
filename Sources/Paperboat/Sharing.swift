import AppKit
import PaperboatKit
import ServiceManagement

/// Sharing this Mac's windows with another Mac: Paperboat Host, which Paperboat
/// carries at Contents/Library/LoginItems/Paperboat Host.app, runs as Paperboat's
/// login item.
///
/// Off until the user turns it on (the app menu, the gear in the window
/// list, a row in the list of Macs). On registers Paperboat Host with macOS
/// (`SMAppService.loginItem`), which starts it at once and at every login;
/// off unregisters it, which stops it. Paperboat Host keeps a bundle identifier
/// of its own, so a Mac used only to connect never shows it under Screen
/// Recording or Accessibility, and a Mac that allowed an earlier Paperboat Host
/// keeps those permissions.
///
/// Only Paperboat can register its login item, so Paperboat Host's own switch for
/// starting at login runs `Paperboat --sharing on|off|status` (see `command`).
enum Sharing {
    static var helperURL: URL {
        Bundle.main.bundleURL.appendingPathComponent("Contents/Library/LoginItems/Paperboat Host.app")
    }

    /// Paperboat Host's Info.plist as it is on disk now: `Bundle` would keep
    /// what it read before an update replaced it.
    static var helperInfo: [String: Any]? {
        NSDictionary(contentsOf: helperURL.appendingPathComponent("Contents/Info.plist")) as? [String: Any]
    }

    /// Paperboat Host's identifier: com.whyeung.ferry.host in a release, the
    /// test identifier in a copy made by Scripts/test-bundle.sh.
    static var helperID: String? { helperInfo?["CFBundleIdentifier"] as? String }

    /// "0.2.0 (2)", as `AppBundle.version` says it in Paperboat Host.
    static var helperVersion: String? {
        guard let info = helperInfo else { return nil }
        return "\(info["CFBundleShortVersionString"] as? String ?? "?") (\(info["CFBundleVersion"] as? String ?? "?"))"
    }

    private static var service: SMAppService? { helperID.map { SMAppService.loginItem(identifier: $0) } }

    /// What macOS says about the login item.
    static var status: SMAppService.Status { service?.status ?? .notFound }

    /// Turned on in Paperboat. Still on while the user has switched Paperboat off
    /// under Login Items in System Settings: then it needs their approval.
    static var isOn: Bool { status == .enabled || status == .requiresApproval }
    static var needsApproval: Bool { status == .requiresApproval }
    /// A build without Paperboat Host inside (`swift run`) cannot share.
    static var isAvailable: Bool { helperID != nil }

    static func describe(_ status: SMAppService.Status) -> String {
        switch status {
        case .notRegistered: return "notRegistered"
        case .enabled: return "enabled"
        case .requiresApproval: return "requiresApproval"
        case .notFound: return "notFound"
        @unknown default: return "unknown(\(status.rawValue))"
        }
    }

    /// Paperboat Host as it runs now, from this bundle or from anywhere else.
    static func running() -> [NSRunningApplication] {
        guard let id = helperID else { return [] }
        return NSRunningApplication.runningApplications(withBundleIdentifier: id)
    }

    /// Paperboat Host from this bundle. Also the one an update has just
    /// replaced: before 0.5.1 it was `Ferry Host.app` in the same folder.
    private static func isOurs(_ app: NSRunningApplication) -> Bool {
        guard let url = app.bundleURL?.resolvingSymlinksInPath().standardizedFileURL else { return false }
        let ours = helperURL.resolvingSymlinksInPath().standardizedFileURL
        return url == ours || url == ours.deletingLastPathComponent().appendingPathComponent("Ferry Host.app")
    }

    /// Turns sharing on or off; `completion` gets what went wrong, or nil.
    static func set(_ on: Bool, completion: ((String?) -> Void)? = nil) {
        guard let service else {
            Log.error("sharing: no Paperboat Host in \(helperURL.path)")
            completion?("no Paperboat Host inside Paperboat")
            return
        }
        guard on else {
            var failure: String?
            do {
                try service.unregister()
            } catch {
                failure = error.localizedDescription
                Log.error("sharing: could not turn off: \(error)")
            }
            Log.info("sharing: turned off, login item \(describe(service.status))")
            // macOS stops the one it started; one opened otherwise goes too.
            for app in running() where isOurs(app) { app.terminate() }
            completion?(failure)
            return
        }
        // A stand-alone Paperboat Host from before would hold the port: it goes
        // first, which takes a moment while it sends windows back.
        let others = running().filter { !isOurs($0) }
        for app in others {
            Log.info("sharing: quitting the Paperboat Host at \(app.bundleURL?.path ?? "?")")
            app.terminate()
        }
        whenGone(others, tries: 24) {
            var failure: String?
            do {
                try service.register()
            } catch {
                failure = error.localizedDescription
                Log.error("sharing: could not turn on: \(error)")
            }
            Log.info("sharing: turned on, login item \(describe(service.status))")
            if service.status == .requiresApproval {
                // Switched off by the user under Login Items: only they can allow it again.
                SMAppService.openSystemSettingsLoginItems()
            }
            // macOS starts it on registering, but not when it was registered
            // already, nor while switched off under Login Items; the user
            // asked for sharing now. (Paperboat Host quits at once when another
            // one from the same place runs.)
            DispatchQueue.main.asyncAfter(deadline: .now() + 2) {
                if isOn, !running().contains(where: isOurs) { launch() }
                completion?(failure)
            }
        }
    }

    private static func whenGone(_ apps: [NSRunningApplication], tries: Int, then: @escaping () -> Void) {
        guard apps.contains(where: { !$0.isTerminated }), tries > 0 else { return then() }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.25) { whenGone(apps, tries: tries - 1, then: then) }
    }

    static func launch() {
        Log.info("sharing: opening \(helperURL.path)")
        let configuration = NSWorkspace.OpenConfiguration()
        configuration.activates = false
        NSWorkspace.shared.openApplication(at: helperURL, configuration: configuration) { _, error in
            if let error { Log.error("sharing: could not open Paperboat Host: \(error)") }
        }
    }

    /// A previous run can leave its status file behind. Only the running helper
    /// can confirm that its permissions and both sockets are ready.
    static var hostIssue: String? {
        guard let data = try? Data(contentsOf: PaperboatPaths.support.appendingPathComponent("host-status.json")),
              let status = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let pid = status["pid"] as? Int32, running().contains(where: { $0.processIdentifier == pid && isOurs($0) }),
              let session = (status["sessionListener"] as? String).flatMap(ListeningState.init(rawValue:)),
              let pairing = (status["pairingListener"] as? String).flatMap(ListeningState.init(rawValue:)) else {
            return L("正在等待 Paperboat Host 确认共享状态。", "Waiting for Paperboat Host to report its sharing status.")
        }
        if let issue = SharingListeners(session: session, pairing: pairing).statusMessage { return issue }
        guard status["screenRecording"] as? Bool == true, status["accessibility"] as? Bool == true else {
            return L("Paperboat Host 需要屏幕录制和辅助功能权限才能共享窗口。", "Paperboat Host needs Screen Recording and Accessibility permissions to share windows.")
        }
        return nil
    }

    /// The name of the notice that asks Paperboat Host for its setup window
    /// (HostApp listens for it), under its identifier so that a test copy
    /// answers only its own Paperboat.
    static var showSetupNotice: Notification.Name? { helperID.map { Notification.Name($0 + ".showSetup") } }

    /// A window dragged against the edge of this Mac's screen that faces
    /// the Mac using its windows, and held there, opens on that Mac. On
    /// unless turned off. Kept in Paperboat Host's defaults, where it reads it
    /// (`EdgeSender`, which also learns the side), and it is told when it
    /// changes.
    static var handOverEnabled: Bool {
        get {
            guard let id = helperID else { return true }
            CFPreferencesAppSynchronize(id as CFString)
            return CFPreferencesCopyAppValue(handOverKey as CFString, id as CFString) as? Bool ?? true
        }
        set {
            guard let id = helperID else { return }
            CFPreferencesSetAppValue(handOverKey as CFString, newValue as CFBoolean, id as CFString)
            CFPreferencesAppSynchronize(id as CFString)
            Log.info("sharing: windows held at the edge \(newValue ? "go" : "don't go") to the other Mac")
            DistributedNotificationCenter.default().postNotificationName(
                Notification.Name(id + ".settingsChanged"), object: nil, userInfo: nil, deliverImmediately: true)
        }
    }
    private static let handOverKey = "handOver"

    /// Paperboat Host's setup window: its permissions and what to do on the
    /// other Mac. Started first when it does not run; it shows the window by
    /// itself at launch while a permission is missing.
    static func showHostSetup() {
        guard let notice = showSetupNotice else { return }
        if running().contains(where: isOurs) {
            Log.info("sharing: asking Paperboat Host for its setup window")
            DistributedNotificationCenter.default().postNotificationName(notice, object: nil, userInfo: nil, deliverImmediately: true)
        } else {
            launch()
            DispatchQueue.main.asyncAfter(deadline: .now() + 2) {
                DistributedNotificationCenter.default().postNotificationName(notice, object: nil, userInfo: nil, deliverImmediately: true)
            }
        }
    }

    /// After an update has replaced Paperboat, the Paperboat Host that runs is the
    /// one from before. At launch Paperboat compares the version Paperboat Host
    /// wrote into host-status.json with the one in its bundle, and starts it
    /// again, once no device is connected to it.
    static func restartIfOutdated() {
        guard isOn, let wanted = helperVersion,
              let data = try? Data(contentsOf: PaperboatPaths.support.appendingPathComponent("host-status.json")),
              let status = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let pid = status["pid"] as? Int32,
              let app = NSRunningApplication(processIdentifier: pid), isOurs(app) else { return }
        let version = status["version"] as? String ?? "?"
        guard version != wanted else { return }
        if let client = status["client"] as? String, !client.isEmpty {
            Log.info("sharing: Paperboat Host \(version) runs, \(wanted) is here; waiting for \(client) to disconnect")
            DispatchQueue.main.asyncAfter(deadline: .now() + 60) { restartIfOutdated() }
            return
        }
        Log.info("sharing: Paperboat Host \(version) runs, \(wanted) is here; starting it again")
        app.terminate()
        whenGone([app], tries: 40) {
            if !app.isTerminated { Log.error("sharing: the old Paperboat Host did not quit") }
            launch()
        }
    }

    /// `Paperboat --sharing on|off|status`, run before the app starts: what
    /// Paperboat Host's switch for starting at login and Scripts/deploy.sh use.
    /// Prints the login item's state (`enabled`, `notRegistered`,
    /// `requiresApproval`, `notFound`) and exits.
    static func command(_ argument: String) -> Never {
        switch argument {
        case "on", "off":
            var done = false, failure: String?
            set(argument == "on") { failure = $0; done = true }
            while !done { RunLoop.main.run(until: Date().addingTimeInterval(0.1)) }
            // Long enough for NSWorkspace to start Paperboat Host, or for the
            // one told to quit to hear it.
            RunLoop.main.run(until: Date().addingTimeInterval(0.5))
            print(describe(status))
            if let failure { FileHandle.standardError.write(Data("\(failure)\n".utf8)) }
            Log.flush()
            exit(failure == nil ? 0 : 1)
        case "status":
            print(describe(status))
            exit(0)
        default:
            FileHandle.standardError.write(Data("usage: Paperboat --sharing on|off|status\n".utf8))
            exit(2)
        }
    }
}
