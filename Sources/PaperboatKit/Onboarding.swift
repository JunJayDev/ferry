import Foundation

// First use on both Macs: what Paperboat Host's setup window shows and when it
// comes up by itself, and what the client's window list says while it knows
// no host. Plain rules, kept apart from the windows so they can be tested;
// the words are in the apps, where they are shown.

/// Paperboat Host's setup window.
public enum HostSetup {
    /// The two permissions the host cannot work without.
    public enum Permission: String, CaseIterable, Sendable {
        /// Screen & System Audio Recording: the stage's picture and sound.
        case screenRecording
        /// Accessibility: moving windows, posting the client's pointer and keys.
        case accessibility
    }

    /// What the system says about one permission.
    public enum Grant: String, Sendable {
        case granted
        /// Switched on in System Settings, but the running app does not have
        /// it yet: Screen Recording takes effect only once the app has been
        /// quit and opened again.
        case afterRestart = "restart"
        case missing
    }

    /// What one permission row's button does.
    public enum Action: Equatable, Sendable {
        /// The system's own question. It is shown only the first time an app
        /// asks; it also puts the app into the list in System Settings.
        case ask(Permission)
        /// System Settings at the permission's list, where the switch is.
        case openSettings(Permission)
        /// Quit Paperboat Host and open it again.
        case relaunch
    }

    public struct Facts: Equatable, Sendable {
        public var screenRecording: Grant
        public var accessibility: Grant
        /// The permissions this window has asked the system for before.
        public var asked: Set<Permission>
        public var startsAtLogin: Bool

        public init(screenRecording: Grant, accessibility: Grant, asked: Set<Permission> = [], startsAtLogin: Bool = false) {
            self.screenRecording = screenRecording
            self.accessibility = accessibility
            self.asked = asked
            self.startsAtLogin = startsAtLogin
        }

        public func grant(_ permission: Permission) -> Grant {
            switch permission {
            case .screenRecording: screenRecording
            case .accessibility: accessibility
            }
        }

        /// Everything the host needs is there. Starting at login is a choice,
        /// not a need.
        public var ready: Bool { Permission.allCases.allSatisfy { grant($0) == .granted } }
    }

    public struct Row: Equatable, Sendable {
        public var permission: Permission
        public var grant: Grant
        public var asked: Bool
        /// The row's one button; nil once granted.
        public var action: Action?
        /// Screen Recording, once asked for: the switch may already be on
        /// without the running app knowing, so quitting and opening again is
        /// offered beside the way to System Settings.
        public var offersRelaunch: Bool
        /// The first row with something to do: its button is the prominent one.
        public var isNext: Bool
    }

    /// One row per permission, in the order they are dealt with.
    public static func rows(_ facts: Facts) -> [Row] {
        var next = true
        return Permission.allCases.map { permission in
            let grant = facts.grant(permission)
            let asked = facts.asked.contains(permission)
            let action: Action?
            switch grant {
            case .granted: action = nil
            case .afterRestart: action = .relaunch
            case .missing: action = asked ? .openSettings(permission) : .ask(permission)
            }
            let row = Row(permission: permission, grant: grant, asked: asked, action: action,
                          offersRelaunch: permission == .screenRecording && grant == .missing && asked,
                          isNext: action != nil && next)
            if action != nil { next = false }
            return row
        }
    }

    /// How long a row waits, after asking the system, for the permission
    /// to show up before it offers System Settings. The system's own
    /// question may not come at all: macOS 27.3 can leave an app out of the
    /// Screen Recording list when it asks, and no longer takes apps dragged
    /// into the Accessibility list.
    public static let askPatience: TimeInterval = 4

    /// Where System Settings shows the switch for a permission.
    public static func settingsURL(_ permission: Permission) -> URL {
        let pane = switch permission {
        case .screenRecording: "Privacy_ScreenCapture"
        case .accessibility: "Privacy_Accessibility"
        }
        return URL(string: "x-apple.systempreferences:com.apple.preference.security?\(pane)")!
    }

    /// What is kept about the window between launches.
    public enum Record: String, Sendable {
        /// Never shown: a new installation, or a host from before the window.
        case none
        /// Shown, but not yet with everything in place.
        case shown
        /// Shown with everything in place. Not shown by itself again unless
        /// a permission goes missing.
        case done
    }

    /// Whether the window comes up at launch, and what to keep if it does not.
    ///
    /// - `earlierHost`: a host without this window has run here before (it
    ///   left its status file). Its user set it up by hand; with everything
    ///   in place there is nothing to show them.
    /// - `reopening`: the window quit the app to open it again, for Screen
    ///   Recording; it comes back to say how that went.
    public static func atLaunch(ready: Bool, record: Record, earlierHost: Bool, reopening: Bool) -> (show: Bool, record: Record) {
        if reopening || !ready { return (true, record) }
        switch record {
        case .done: return (false, .done)
        case .none where earlierHost: return (false, .done)
        case .none, .shown: return (true, record)
        }
    }

    /// What to keep once the window has been on screen with these facts.
    public static func recordWhileShown(ready: Bool, record: Record) -> Record {
        ready || record == .done ? .done : .shown
    }
}

extension HostSetup.Action: CustomStringConvertible {
    public var description: String {
        switch self {
        case .ask(let permission): "ask \(permission.rawValue)"
        case .openSettings(let permission): "open settings for \(permission.rawValue)"
        case .relaunch: "relaunch"
        }
    }
}

/// What the client's window list says before a host is chosen.
public enum HostSearch {
    /// How long the list looks for hosts on the network before it says it
    /// found none. Bonjour answers within a second or two on a home network.
    public static let patience: TimeInterval = 5

    /// Where System Settings lets an app look on the local network.
    public static let localNetworkSettingsURL =
        URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_LocalNetwork")!

    /// The part of the list that shows the Macs on this network.
    public enum Nearby: Equatable, Sendable {
        case list
        /// Still looking: a spinner, for `patience` seconds at most.
        case searching
        /// The system does not let this app look on the local network.
        case denied
        /// Looked long enough and found none.
        case none
    }

    public static func nearby(found: Int, searching: Bool, localNetworkDenied: Bool) -> Nearby {
        if found > 0 { return .list }
        if localNetworkDenied { return .denied }
        return searching ? .searching : .none
    }

    /// What the whole list says while no host is chosen.
    public enum Guide: Equatable, Sendable {
        /// Hosts to choose from, or still looking for them.
        case choose
        /// The system does not let this app look on the local network: that,
        /// not a missing host, is why the list is empty.
        case localNetworkDenied
        /// Nothing saved, nothing paired, nothing found: say what to put on
        /// the other Mac.
        case install
        /// This Mac is paired with a host that is not to be seen now.
        case notFound
    }

    /// - `found`: hosts on this network; `reachable`: hosts over Tailscale.
    public static func guide(found: Int, reachable: Int, paired: Bool, searching: Bool, localNetworkDenied: Bool) -> Guide {
        if found + reachable > 0 { return .choose }
        if localNetworkDenied { return .localNetworkDenied }
        if searching { return .choose }
        return paired ? .notFound : .install
    }
}
