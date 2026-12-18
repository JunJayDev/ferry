import XCTest
@testable import PaperboatKit

final class HostSetupTests: XCTestCase {
    private func facts(_ screen: HostSetup.Grant, _ accessibility: HostSetup.Grant,
                       asked: Set<HostSetup.Permission> = []) -> HostSetup.Facts {
        HostSetup.Facts(screenRecording: screen, accessibility: accessibility, asked: asked)
    }

    func testFirstTimeEachRowAsksTheSystem() {
        let rows = HostSetup.rows(facts(.missing, .missing))
        XCTAssertEqual(rows.map(\.permission), [.screenRecording, .accessibility])
        XCTAssertEqual(rows.map(\.action), [.ask(.screenRecording), .ask(.accessibility)])
        XCTAssertEqual(rows.map(\.isNext), [true, false])
        XCTAssertEqual(rows.map(\.offersRelaunch), [false, false])
    }

    func testOnceAskedTheRowOpensSystemSettings() {
        let rows = HostSetup.rows(facts(.missing, .missing, asked: [.screenRecording, .accessibility]))
        XCTAssertEqual(rows.map(\.action), [.openSettings(.screenRecording), .openSettings(.accessibility)])
        // The switch may already be on without the app knowing.
        XCTAssertEqual(rows.map(\.offersRelaunch), [true, false])
    }

    func testScreenRecordingSwitchedOnWaitsForARestart() {
        let rows = HostSetup.rows(facts(.afterRestart, .granted, asked: [.screenRecording]))
        XCTAssertEqual(rows[0].action, .relaunch)
        XCTAssertFalse(rows[0].offersRelaunch, "the button itself relaunches")
        XCTAssertTrue(rows[0].isNext)
        XCTAssertNil(rows[1].action)
        XCTAssertFalse(facts(.afterRestart, .granted).ready)
    }

    func testTheProminentButtonIsTheFirstThingToDo() {
        let rows = HostSetup.rows(facts(.granted, .missing))
        XCTAssertEqual(rows.map(\.action), [nil, .ask(.accessibility)])
        XCTAssertEqual(rows.map(\.isNext), [false, true])
    }

    func testReadyNeedsBothPermissionsNotTheLoginItem() {
        XCTAssertTrue(facts(.granted, .granted).ready)
        XCTAssertFalse(facts(.granted, .missing).ready)
        XCTAssertFalse(facts(.missing, .granted).ready)
        XCTAssertEqual(HostSetup.rows(facts(.granted, .granted)).compactMap(\.action), [])
    }

    func testSettingsURLs() {
        XCTAssertEqual(HostSetup.settingsURL(.screenRecording).absoluteString,
                       "x-apple.systempreferences:com.apple.preference.security?Privacy_ScreenCapture")
        XCTAssertEqual(HostSetup.settingsURL(.accessibility).absoluteString,
                       "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility")
    }

    // MARK: When the window comes up by itself

    func testShownAtFirstLaunchEvenWithEverythingInPlace() {
        let launch = HostSetup.atLaunch(ready: true, record: .none, earlierHost: false, reopening: false)
        XCTAssertTrue(launch.show)
    }

    func testShownWheneverAPermissionIsMissing() {
        for record in [HostSetup.Record.none, .shown, .done] {
            for earlier in [false, true] {
                XCTAssertTrue(HostSetup.atLaunch(ready: false, record: record, earlierHost: earlier, reopening: false).show,
                              "\(record), earlier host \(earlier)")
            }
        }
    }

    func testNotShownAgainOnceDone() {
        let launch = HostSetup.atLaunch(ready: true, record: .done, earlierHost: false, reopening: false)
        XCTAssertFalse(launch.show)
        XCTAssertEqual(launch.record, .done)
    }

    func testShownUntilItHasSaidEverythingIsInPlace() {
        // Closed while something was missing; set up in System Settings later.
        XCTAssertTrue(HostSetup.atLaunch(ready: true, record: .shown, earlierHost: true, reopening: false).show)
    }

    func testAHostSetUpBeforeTheWindowExistedIsLeftAlone() {
        let launch = HostSetup.atLaunch(ready: true, record: .none, earlierHost: true, reopening: false)
        XCTAssertFalse(launch.show)
        XCTAssertEqual(launch.record, .done, "and stays quiet, unless a permission goes missing")
    }

    func testComesBackAfterQuittingToOpenAgain() {
        XCTAssertTrue(HostSetup.atLaunch(ready: true, record: .done, earlierHost: false, reopening: true).show)
    }

    func testRecordWhileShown() {
        XCTAssertEqual(HostSetup.recordWhileShown(ready: false, record: .none), .shown)
        XCTAssertEqual(HostSetup.recordWhileShown(ready: true, record: .shown), .done)
        // Opened from the menu after a permission went missing: still done,
        // and the launch rule shows it anyway while something is missing.
        XCTAssertEqual(HostSetup.recordWhileShown(ready: false, record: .done), .done)
    }

    /// The window's whole life on a new Mac, launch by launch.
    func testANewMac() {
        var record = HostSetup.Record.none
        // 1. First launch: nothing allowed yet. The user allows Accessibility,
        //    switches Screen Recording on, and quits to open again.
        var launch = HostSetup.atLaunch(ready: false, record: record, earlierHost: false, reopening: false)
        XCTAssertTrue(launch.show)
        record = HostSetup.recordWhileShown(ready: false, record: launch.record)
        // 2. Opened again by the window: everything in place, said once.
        launch = HostSetup.atLaunch(ready: true, record: record, earlierHost: true, reopening: true)
        XCTAssertTrue(launch.show)
        record = HostSetup.recordWhileShown(ready: true, record: launch.record)
        XCTAssertEqual(record, .done)
        // 3. Every later launch: not shown.
        XCTAssertFalse(HostSetup.atLaunch(ready: true, record: record, earlierHost: true, reopening: false).show)
        // 4. Accessibility switched off later: shown again.
        XCTAssertTrue(HostSetup.atLaunch(ready: false, record: record, earlierHost: true, reopening: false).show)
    }
}

final class HostSearchTests: XCTestCase {
    func testTheSpinnerEnds() {
        XCTAssertEqual(HostSearch.nearby(found: 0, searching: true, localNetworkDenied: false), .searching)
        XCTAssertEqual(HostSearch.nearby(found: 0, searching: false, localNetworkDenied: false), .none)
        XCTAssertEqual(HostSearch.nearby(found: 2, searching: false, localNetworkDenied: false), .list)
        XCTAssertEqual(HostSearch.nearby(found: 0, searching: true, localNetworkDenied: true), .denied)
        XCTAssertEqual(HostSearch.nearby(found: 1, searching: false, localNetworkDenied: true), .list)
    }

    func testNothingKnownSaysWhatToInstall() {
        XCTAssertEqual(HostSearch.guide(found: 0, reachable: 0, paired: false, searching: false, localNetworkDenied: false), .install)
    }

    func testNotBeforeTheSearchHasHadItsTime() {
        XCTAssertEqual(HostSearch.guide(found: 0, reachable: 0, paired: false, searching: true, localNetworkDenied: false), .choose)
    }

    func testAnyHostFoundIsTheChoice() {
        XCTAssertEqual(HostSearch.guide(found: 1, reachable: 0, paired: false, searching: false, localNetworkDenied: false), .choose)
        // Over Tailscale only, even with the local network refused.
        XCTAssertEqual(HostSearch.guide(found: 0, reachable: 1, paired: false, searching: false, localNetworkDenied: true), .choose)
    }

    func testARefusedLocalNetworkIsSaidAtOnce() {
        XCTAssertEqual(HostSearch.guide(found: 0, reachable: 0, paired: false, searching: true, localNetworkDenied: true), .localNetworkDenied)
        XCTAssertEqual(HostSearch.guide(found: 0, reachable: 0, paired: true, searching: false, localNetworkDenied: true), .localNetworkDenied)
    }

    func testAPairedHostOutOfSightIsNotAnInstallation() {
        XCTAssertEqual(HostSearch.guide(found: 0, reachable: 0, paired: true, searching: false, localNetworkDenied: false), .notFound)
    }

    func testLocalNetworkSettingsURL() {
        XCTAssertEqual(HostSearch.localNetworkSettingsURL.absoluteString,
                       "x-apple.systempreferences:com.apple.preference.security?Privacy_LocalNetwork")
    }
}
