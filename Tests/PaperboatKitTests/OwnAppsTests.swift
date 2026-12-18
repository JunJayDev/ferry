import XCTest
@testable import PaperboatKit

final class OwnAppsTests: XCTestCase {
    /// Paperboat, its Dock tiles, Paperboat Host and the test copies the scripts
    /// make: never offered, never taken.
    func testPaperboatsAppsAreItsOwn() {
        for id in ["com.whyeung.ferry", "com.whyeung.ferry.host", "com.whyeung.ferry.tile.812",
                   "com.whyeung.ferry.test", "com.whyeung.ferry.host.test", "com.whyeung.ferry.updatetest",
                   "com.whyeung.ferry.updatetest.host"] {
            XCTAssertTrue(OwnApps.contains(id), id)
        }
    }

    /// The probe is a test app whose windows exist to be taken; other apps
    /// that merely look alike are other apps.
    func testOtherAppsAreNot() {
        for id in ["com.whyeung.ferry.probe", "com.whyeung.ferryboat", "com.apple.Notes", "com.whyeung.vocena"] {
            XCTAssertFalse(OwnApps.contains(id), id)
        }
        XCTAssertFalse(OwnApps.contains(nil))
    }

    /// A build made under another identifier (a fork) counts as Paperboat too,
    /// once the host knows it.
    func testAnotherBuildsFamily() {
        let families = [OwnApps.family, "org.example.paperboat"]
        XCTAssertTrue(OwnApps.contains("org.example.paperboat", families: families))
        XCTAssertTrue(OwnApps.contains("org.example.paperboat.tile.3", families: families))
        XCTAssertFalse(OwnApps.contains("org.example.paperboat.probe", families: families))
        XCTAssertFalse(OwnApps.contains("org.example.paperboat", families: [OwnApps.family]))
    }
}
