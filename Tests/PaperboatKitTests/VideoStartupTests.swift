import XCTest
@testable import PaperboatKit

final class VideoStartupTests: XCTestCase {
    func testFirstFrameSurvivesDiscoveryBacklogThenRegularBudgetApplies() {
        var rate = RateControl(ceiling: 40_000_000, floor: 1_500_000, now: 0, overTunnel: true)
        _ = rate.update(congested: true, delivered: 0, now: 0.5)
        XCTAssertTrue(rate.canSubmit(pending: 815_000, awaitingFirstPicture: true))
        XCTAssertFalse(rate.canSubmit(pending: 815_000, awaitingFirstPicture: false))
        XCTAssertTrue(rate.canSubmit(pending: 0, awaitingFirstPicture: false))
    }

    func testSwitchingWindowsCancelsStalePreviewsAndDefersIcons() {
        var queue = ArtworkQueue()
        let generation = queue.generation
        for id in 0..<200 {
            queue.enqueue(.launchIcon(LaunchIcon(path: "item\(id)", png: Data(count: 4096))))
        }
        queue.enqueue(.preview(WindowPreview(windowID: 15, jpeg: Data(count: 4096), width: 320, height: 240)))
        queue.prioritizeWindow(now: 1)
        XCTAssertNotEqual(queue.generation, generation)
        XCTAssertNil(queue.next(pending: 0, now: 2))
        queue.prioritizeWindow(now: 3)
        XCTAssertNil(queue.next(pending: 0, now: 5))
        XCTAssertNil(queue.next(pending: 815_000, now: 7))
        for i in 0..<200 {
            guard case .launchIcon = queue.next(pending: 0, now: 8 + Double(i) * 0.13) else { return XCTFail("Stale preview or missing icon") }
        }
        XCTAssertTrue(queue.isEmpty)
    }

    func testQueueStaysPacedWhenAnIconArrivesAfterDraining() {
        var queue = ArtworkQueue()
        queue.enqueue(.launchIcon(LaunchIcon(path: "a", png: Data())))
        XCTAssertNotNil(queue.next(pending: 0, now: 1))
        XCTAssertTrue(queue.isEmpty)
        queue.enqueue(.launchIcon(LaunchIcon(path: "b", png: Data())))
        XCTAssertNil(queue.next(pending: 0, now: 1.01))
        XCTAssertNotNil(queue.next(pending: 0, now: 1.13))
    }

    func testMostRecentPreviewWinsAndPrecedesIcons() {
        var queue = ArtworkQueue()
        queue.enqueue(.launchIcon(LaunchIcon(path: "app", png: Data())))
        for side in [160, 320] {
            queue.enqueue(.preview(WindowPreview(windowID: 7, jpeg: Data(), width: side, height: side)))
        }
        guard case .preview(let picture) = queue.next(pending: 0, now: 0) else { return XCTFail() }
        XCTAssertEqual(picture.width, 320)
        guard case .launchIcon = queue.next(pending: 0, now: 1) else { return XCTFail() }
        XCTAssertTrue(queue.isEmpty)
    }
}
