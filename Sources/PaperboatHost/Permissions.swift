import AppKit
import ApplicationServices
import PaperboatKit
import ScreenCaptureKit
import ServiceManagement

/// The two system permissions the host cannot work without.
///
/// Nothing here asks the system on its own: the setup window's buttons do,
/// so that the system's question comes when the user is reading about it.
enum Permissions {
    /// Screen Recording: needed to capture the stage. Also true while the
    /// switch is on but the app has not been opened again since.
    private(set) static var screenRecording = CGPreflightScreenCaptureAccess()

    /// Accessibility: needed to move windows and to post mouse and key events.
    static var accessibility: Bool { AXIsProcessTrusted() }

    /// Whether the setup window has asked the system for a permission. The
    /// system shows its own question only the first time an app asks.
    static func asked(_ permission: HostSetup.Permission) -> Bool {
        UserDefaults.standard.bool(forKey: askedKey(permission))
    }

    static var askedPermissions: Set<HostSetup.Permission> {
        Set(HostSetup.Permission.allCases.filter(asked))
    }

    private static func askedKey(_ permission: HostSetup.Permission) -> String {
        "setupAsked.\(permission.rawValue)"
    }

    /// Shows the system's question, or, if it was shown before, nothing.
    /// Either way the app is in the permission's list in System Settings.
    static func ask(_ permission: HostSetup.Permission) {
        UserDefaults.standard.set(true, forKey: askedKey(permission))
        Log.info("permissions: asking the system for \(permission.rawValue)")
        switch permission {
        case .screenRecording:
            CGRequestScreenCaptureAccess()
        case .accessibility:
            let prompt = kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String
            _ = AXIsProcessTrustedWithOptions([prompt: true] as CFDictionary)
        }
    }

    /// Screen Recording as it is now.
    ///
    /// `CGPreflightScreenCaptureAccess` keeps answering "no" in a process
    /// that started without the permission, so ScreenCaptureKit, which checks
    /// afresh, is asked as well: yes there means the switch is on and the app
    /// must be opened again. Only once the system has been asked, since
    /// ScreenCaptureKit would otherwise put its question up itself.
    static func checkScreenRecording(completion: @escaping (HostSetup.Grant) -> Void) {
        if CGPreflightScreenCaptureAccess() {
            screenRecording = true
            return completion(.granted)
        }
        guard asked(.screenRecording) else {
            screenRecording = false
            return completion(.missing)
        }
        SCShareableContent.getExcludingDesktopWindows(false, onScreenWindowsOnly: true) { content, _ in
            DispatchQueue.main.async {
                screenRecording = content != nil
                completion(content != nil ? .afterRestart : .missing)
            }
        }
    }

    static func refreshScreenRecording(completion: @escaping (Bool) -> Void) {
        checkScreenRecording { completion($0 != .missing) }
    }
}

/// Whether macOS starts Paperboat Host when the user logs in.
///
/// Paperboat Host lives inside Paperboat (Contents/Library/LoginItems) and is
/// Paperboat's login item, which only Paperboat can register or unregister: this
/// asks Paperboat, with `Paperboat --sharing status|on|off` (Sharing in Paperboat).
/// Starting at login and sharing this Mac's windows are one switch: off
/// stops Paperboat Host too. The answer is kept and asked again in the
/// background, at most every few seconds, since the setup window looks every
/// second. A Paperboat Host outside Paperboat's bundle (`swift run`, an old
/// stand-alone copy) registers itself, as stand-alone ones always did.
enum LoginItem {
    /// Paperboat.app, when Paperboat Host is inside it.
    static var parent: URL? {
        let loginItems = Bundle.main.bundleURL.deletingLastPathComponent()
        let library = loginItems.deletingLastPathComponent()
        let contents = library.deletingLastPathComponent()
        guard Bundle.main.bundleURL.pathExtension == "app", loginItems.lastPathComponent == "LoginItems",
              library.lastPathComponent == "Library", contents.lastPathComponent == "Contents" else { return nil }
        return contents.deletingLastPathComponent()
    }

    private static var parentExecutable: URL? {
        guard let parent, let info = NSDictionary(contentsOf: parent.appendingPathComponent("Contents/Info.plist")),
              let name = info["CFBundleExecutable"] as? String else { return nil }
        return parent.appendingPathComponent("Contents/MacOS/\(name)")
    }

    private static var known: Bool?
    private static var asked = Date.distantPast
    private static let queue = DispatchQueue(label: "paperboat.loginitem")

    /// As last asked, and asked again in the background when that was more
    /// than a few seconds ago. For the setup window and the menu, while
    /// they are open.
    static var isOn: Bool {
        guard let paperboat = parentExecutable else { return SMAppService.mainApp.status == .enabled }
        if known == nil {
            known = ask(paperboat, "status")
            asked = Date()
        } else if Date().timeIntervalSince(asked) > 4 {
            refresh(nil)
        }
        return known ?? false
    }

    /// As last asked, without asking: for the status read every two seconds.
    static var lastKnown: Bool {
        guard parentExecutable != nil else { return SMAppService.mainApp.status == .enabled }
        return known ?? isOn
    }

    /// Asks Paperboat again; `then` runs on the main queue with the answer.
    static func refresh(_ then: ((Bool) -> Void)?) {
        guard let paperboat = parentExecutable else {
            then?(isOn)
            return
        }
        asked = Date()
        queue.async {
            let on = ask(paperboat, "status")
            DispatchQueue.main.async {
                known = on
                then?(on)
            }
        }
    }

    static func set(_ on: Bool) {
        guard let paperboat = parentExecutable else { return setStandAlone(on) }
        Log.info("login item: asking Paperboat to turn sharing \(on ? "on" : "off")\(on ? "" : "; Paperboat Host quits")")
        // Off ends with Paperboat quitting this process; it must not wait here.
        queue.async {
            let result = ask(paperboat, on ? "on" : "off")
            DispatchQueue.main.async {
                known = result
                asked = Date()
                Log.info("login item: \(result ? "on" : "off")")
            }
        }
    }

    /// Runs Paperboat with `--sharing <argument>`; whether the login item is on
    /// afterwards. On is also "requires approval": still turned on in Paperboat,
    /// while the user has switched it off under Login Items, which Paperboat
    /// then opens.
    private static func ask(_ paperboat: URL, _ argument: String) -> Bool {
        let task = Process()
        task.executableURL = paperboat
        task.arguments = ["--sharing", argument]
        let output = Pipe()
        task.standardOutput = output
        task.standardError = FileHandle.nullDevice
        do {
            try task.run()
        } catch {
            Log.error("login item: cannot run \(paperboat.path): \(error)")
            return false
        }
        let data = output.fileHandleForReading.readDataToEndOfFile()
        task.waitUntilExit()
        let answer = String(decoding: data, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
        return answer == "enabled" || answer == "requiresApproval"
    }

    private static func setStandAlone(_ on: Bool) {
        do {
            if on {
                try SMAppService.mainApp.register()
            } else {
                try SMAppService.mainApp.unregister()
            }
            Log.info("login item: \(on ? "on" : "off")")
        } catch {
            Log.error("login item: could not turn \(on ? "on" : "off"): \(error)")
        }
        // Switched off by the user under Login Items: only they can allow it again.
        if on, SMAppService.mainApp.status == .requiresApproval {
            Log.info("login item: needs the user's approval in System Settings")
            SMAppService.openSystemSettingsLoginItems()
        }
    }
}
