import XCTest
@testable import FerryKit

/// Settings domains in memory: a test must leave no files in the user's
/// Preferences folder, which `UserDefaults` would.
private final class Domains: SettingsDomains {
    private var stored: [String: [String: Any]] = [:]
    func persistentDomain(forName domainName: String) -> [String: Any]? { stored[domainName] }
    func setPersistentDomain(_ domain: [String: Any], forName domainName: String) { stored[domainName] = domain }
}

final class FormerSettingsTests: XCTestCase {
    private var defaults = Domains()
    private let former = "dev.ferry.Client"
    private let current = "com.whyeung.ferry"

    override func setUp() {
        defaults = Domains()
    }

    /// The settings on the owner's Macs, as they are under the old identifier.
    private let saved: [String: Any] = [
        "host": "Mac-mini.local",
        "hostIDs": ["Mac-mini.local": "6F1C"],
        "playSound": true,
        "shareMicrophone": false,
        "microphoneVoiceProcessing": false,
        "microphoneDevice": "BlackHole 2ch",
    ]

    func testEverythingIsCopiedWhenTheNewIdentifierHasNothing() {
        defaults.setPersistentDomain(saved, forName: former)
        let keys = FormerSettings.copy(from: former, to: current, in: defaults)
        XCTAssertEqual(keys, saved.keys.sorted())
        let copied = defaults.persistentDomain(forName: current) ?? [:]
        XCTAssertEqual(copied["host"] as? String, "Mac-mini.local")
        XCTAssertEqual(copied["hostIDs"] as? [String: String], ["Mac-mini.local": "6F1C"])
        // A false is copied as false, not dropped: off must stay off.
        XCTAssertEqual(copied["shareMicrophone"] as? Bool, false)
        XCTAssertEqual(copied["microphoneVoiceProcessing"] as? Bool, false)
        XCTAssertEqual(copied["playSound"] as? Bool, true)
        XCTAssertEqual(copied["microphoneDevice"] as? String, "BlackHole 2ch")
    }

    func testTheOldSettingsStay() {
        defaults.setPersistentDomain(saved, forName: former)
        FormerSettings.copy(from: former, to: current, in: defaults)
        XCTAssertEqual(defaults.persistentDomain(forName: former)?.keys.sorted(), saved.keys.sorted())
    }

    func testOnlyOnce() {
        defaults.setPersistentDomain(saved, forName: former)
        FormerSettings.copy(from: former, to: current, in: defaults)
        // Changed under the new identifier since; a later launch keeps that.
        var changed = defaults.persistentDomain(forName: current) ?? [:]
        changed["shareMicrophone"] = true
        defaults.setPersistentDomain(changed, forName: current)
        XCTAssertEqual(FormerSettings.copy(from: former, to: current, in: defaults), [])
        XCTAssertEqual(defaults.persistentDomain(forName: current)?["shareMicrophone"] as? Bool, true)
    }

    func testNothingIsCopiedOverSettingsAlreadyThere() {
        defaults.setPersistentDomain(saved, forName: former)
        defaults.setPersistentDomain(["host": "other.local"], forName: current)
        XCTAssertEqual(FormerSettings.copy(from: former, to: current, in: defaults), [])
        XCTAssertEqual(defaults.persistentDomain(forName: current)?.count, 1)
        XCTAssertEqual(defaults.persistentDomain(forName: current)?["host"] as? String, "other.local")
    }

    func testNothingToCopy() {
        XCTAssertEqual(FormerSettings.copy(from: former, to: current, in: defaults), [])
        XCTAssertNil(defaults.persistentDomain(forName: current))
        XCTAssertEqual(FormerSettings.copy(from: current, to: current, in: defaults), [])
    }
}
