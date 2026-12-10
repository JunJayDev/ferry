import XCTest
@testable import FerryKit

final class RateControlTests: XCTestCase {
    func testAFastLinkStaysAtTheCeiling() {
        var rate = RateControl(ceiling: 40_000_000, floor: 1_500_000, now: 0)
        for second in 1...30 {
            XCTAssertEqual(rate.update(congested: false, delivered: 2_000_000, now: Double(second)), 40_000_000)
        }
        XCTAssertNil(rate.frameRateLimit)
    }

    /// A link of 5 Mbit/s: whatever is encoded above that backs up.
    func testASlowLinkIsFoundAndKept() {
        var rate = RateControl(ceiling: 40_000_000, floor: 1_500_000, now: 0)
        let capacity = 5_000_000
        var history: [Int] = []
        for step in 1...240 {
            let now = Double(step) * 0.5
            let wanted = rate.target
            let target = rate.update(congested: wanted > capacity, delivered: min(wanted, capacity), now: now)
            history.append(target)
        }
        // Down within a few seconds…
        XCTAssertLessThanOrEqual(history[8], capacity)
        // …and from then on never far above the link, nor far below it.
        let settled = history.suffix(120)
        XCTAssertLessThanOrEqual(settled.max()!, Int(Double(capacity) * 1.1))
        XCTAssertGreaterThanOrEqual(settled.min()!, Int(Double(capacity) * 0.6))
    }

    func testItNeverGoesBelowTheFloor() {
        var rate = RateControl(ceiling: 40_000_000, floor: 1_500_000, now: 0)
        for step in 1...60 {
            _ = rate.update(congested: true, delivered: 100_000, now: Double(step) * 2)
        }
        XCTAssertEqual(rate.target, 1_500_000)
        XCTAssertEqual(rate.frameRateLimit, 30)
    }

    func testItComesBackWhenTheLinkDoes() {
        var rate = RateControl(ceiling: 40_000_000, floor: 1_500_000, now: 0)
        for step in 1...10 { _ = rate.update(congested: true, delivered: 3_000_000, now: Double(step) * 2) }
        XCTAssertLessThanOrEqual(rate.target, 3_000_000)
        for step in 1...200 { _ = rate.update(congested: false, delivered: rate.target, now: 20 + Double(step)) }
        XCTAssertEqual(rate.target, 40_000_000)
    }

    func testTheBacklogAllowedShrinksWithTheRate() {
        var rate = RateControl(ceiling: 40_000_000, floor: 1_500_000, now: 0)
        XCTAssertEqual(rate.backlogLimit, 600_000)
        for step in 1...60 { _ = rate.update(congested: true, delivered: 100_000, now: Double(step) * 2) }
        XCTAssertEqual(rate.backlogLimit, 40_000)
    }

    func testACapTakesHoldAtOnceAndLiftingItClimbsBack() {
        var rate = RateControl(ceiling: 40_000_000, floor: 1_500_000, now: 0)
        rate.setCeiling(10_000_000, now: 1)
        XCTAssertEqual(rate.target, 10_000_000)
        for step in 1...20 { _ = rate.update(congested: false, delivered: 10_000_000, now: 1 + Double(step) * 2) }
        XCTAssertEqual(rate.target, 10_000_000)
        rate.setCeiling(40_000_000, now: 50)
        XCTAssertEqual(rate.target, 10_000_000)
        for step in 1...20 { _ = rate.update(congested: false, delivered: 40_000_000, now: 50 + Double(step) * 2) }
        XCTAssertEqual(rate.target, 40_000_000)
        // Never under the floor, whatever the cap.
        rate.setCeiling(100_000, now: 100)
        XCTAssertEqual(rate.target, 1_500_000)
    }
}
