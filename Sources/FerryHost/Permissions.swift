import AppKit
import ApplicationServices
import FerryKit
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

/// Whether macOS starts Ferry Host when the user logs in.
enum LoginItem {
    static var isOn: Bool { SMAppService.mainApp.status == .enabled }

    static func set(_ on: Bool) {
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
