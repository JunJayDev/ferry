import Foundation

/// What a Mac app's bundle says about itself: its version, and the settings
/// it had under an earlier bundle identifier. Scripts/build.sh writes both
/// into the Info.plist from Support/Release.conf.
public enum AppBundle {
    /// "0.2.0 (2)": the version people see and the build number.
    public static var version: String {
        let info = Bundle.main.infoDictionary ?? [:]
        let short = info["CFBundleShortVersionString"] as? String ?? "?"
        let build = info["CFBundleVersion"] as? String ?? "?"
        return "\(short) (\(build))"
    }

    /// The Info.plist key naming the identifier this app had before.
    public static let formerIdentifierKey = "PaperboatFormerBundleIdentifier"

    /// Copies the settings saved under the app's earlier identifier, once:
    /// only while nothing is saved under the current one. Call before
    /// anything reads or writes a setting.
    public static func adoptFormerSettings() {
        guard let former = Bundle.main.object(forInfoDictionaryKey: formerIdentifierKey) as? String,
              let current = Bundle.main.bundleIdentifier else { return }
        let keys = FormerSettings.copy(from: former, to: current, in: UserDefaults.standard)
        if !keys.isEmpty { Log.info("settings: copied from \(former): \(keys.joined(separator: ", "))") }
    }
}

/// Settings saved per bundle identifier: `UserDefaults`, or a stand-in in
/// tests, which must not leave files in the user's Preferences folder.
public protocol SettingsDomains {
    func persistentDomain(forName domainName: String) -> [String: Any]?
    func setPersistentDomain(_ domain: [String: Any], forName domainName: String)
}

extension UserDefaults: SettingsDomains {}

public enum FormerSettings {
    /// Copies every value saved under `former` to `current`, when `current`
    /// holds nothing yet and `former` holds something. The values under
    /// `former` stay. Returns the keys copied, none when nothing was.
    @discardableResult
    public static func copy(from former: String, to current: String, in defaults: SettingsDomains) -> [String] {
        guard former != current, !former.isEmpty, !current.isEmpty else { return [] }
        if let own = defaults.persistentDomain(forName: current), !own.isEmpty { return [] }
        guard let old = defaults.persistentDomain(forName: former), !old.isEmpty else { return [] }
        defaults.setPersistentDomain(old, forName: current)
        return old.keys.sorted()
    }
}
