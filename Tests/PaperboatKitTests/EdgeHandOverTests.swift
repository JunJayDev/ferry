import XCTest
@testable import PaperboatKit

final class EdgeDwellTests: XCTestCase {
    /// A laptop screen and, to its right, an external display set lower.
    private let laptop = CGRect(x: 0, y: 0, width: 1512, height: 982)
    private let external = CGRect(x: 1512, y: 300, width: 1920, height: 1080)
    private let window = CGRect(x: 2000, y: 400, width: 800, height: 600)

    private func held(_ side: ScreenEdge) -> EdgeDwell {
        var dwell = EdgeDwell(side: side, displays: [laptop, external])
        // The times below are written for a 0.6 s hold; the default is shorter.
        dwell.dwell = 0.6
        dwell.press(at: CGPoint(x: 2400, y: 415), windowID: 7, frame: window)
        return dwell
    }

    func testHeldAgainstTheEdgeForAMomentHandsOver() {
        var dwell = held(.right)
        XCTAssertNil(dwell.drag(to: CGPoint(x: 3000, y: 500), time: 0.0))
        XCTAssertNil(dwell.drag(to: CGPoint(x: 3431, y: 570), time: 0.1))   // at the edge: the wait starts
        XCTAssertEqual(dwell.waitingSince, 0.1)
        XCTAssertNil(dwell.drag(to: CGPoint(x: 3431.4, y: 570), time: 0.4))
        XCTAssertNil(dwell.tick(time: 0.6))
        let fire = dwell.tick(time: 0.71)
        XCTAssertEqual(fire?.grab, EdgeDwell.Grab(windowID: 7, frame: window, press: CGPoint(x: 2400, y: 415)))
        XCTAssertEqual(fire?.along ?? -1, 0.25, accuracy: 0.001)
        // Once: holding on does nothing more.
        XCTAssertNil(dwell.tick(time: 2))
        XCTAssertNil(dwell.drag(to: CGPoint(x: 3431, y: 600), time: 2.1))
        // The next drag starts afresh.
        dwell.release()
        dwell.press(at: CGPoint(x: 2400, y: 415), windowID: 7, frame: window)
        XCTAssertNil(dwell.drag(to: CGPoint(x: 3431, y: 570), time: 3))
        XCTAssertNotNil(dwell.drag(to: CGPoint(x: 3431, y: 571), time: 3.7))
    }

    func testLeavingTheEdgeStartsTheWaitAgain() {
        var dwell = held(.right)
        XCTAssertNil(dwell.drag(to: CGPoint(x: 3431, y: 570), time: 0))
        XCTAssertNil(dwell.drag(to: CGPoint(x: 3400, y: 570), time: 0.5))
        XCTAssertNil(dwell.waitingSince)
        XCTAssertNil(dwell.tick(time: 0.7))
        XCTAssertNil(dwell.drag(to: CGPoint(x: 3431, y: 570), time: 0.8))
        XCTAssertNil(dwell.tick(time: 1.3))
        XCTAssertNotNil(dwell.tick(time: 1.45))
    }

    func testReleasingBeforeTheMomentIsUpDoesNothing() {
        var dwell = held(.right)
        XCTAssertNil(dwell.drag(to: CGPoint(x: 3431, y: 570), time: 0))
        dwell.release()
        XCTAssertNil(dwell.tick(time: 1))
    }

    /// The other edges, and the edge between two displays, are not it.
    func testOnlyTheOuterEdgeOnTheChosenSide() {
        var dwell = held(.right)
        // Between the laptop and the external display: the pointer goes on.
        XCTAssertNil(dwell.drag(to: CGPoint(x: 1511, y: 500), time: 0))
        XCTAssertNil(dwell.tick(time: 5))
        // The laptop's right edge above the external display is an outer edge.
        XCTAssertNotNil(dwell.along(CGPoint(x: 1511, y: 100)))
        // The left, top and bottom edges.
        XCTAssertNil(dwell.drag(to: CGPoint(x: 0, y: 500), time: 6))
        XCTAssertNil(dwell.drag(to: CGPoint(x: 2000, y: 300), time: 7))
        XCTAssertNil(dwell.drag(to: CGPoint(x: 2000, y: 1379), time: 8))
        XCTAssertNil(dwell.tick(time: 20))

        var left = held(.left)
        XCTAssertNil(left.drag(to: CGPoint(x: 3431, y: 570), time: 0))
        XCTAssertNil(left.tick(time: 5))
        XCTAssertNil(left.drag(to: CGPoint(x: 0.4, y: 491), time: 6))
        XCTAssertEqual(left.tick(time: 6.65)?.along ?? -1, 0.5, accuracy: 0.001)

        let bottom = EdgeDwell(side: .bottom, displays: [laptop, external])
        XCTAssertNil(bottom.along(CGPoint(x: 1700, y: 981)))   // inside the external display
        XCTAssertEqual(bottom.along(CGPoint(x: 1000, y: 981)) ?? -1, 1000 / 1512, accuracy: 0.001)
        XCTAssertEqual(bottom.along(CGPoint(x: 1512 + 960, y: 1379)) ?? -1, 0.5, accuracy: 0.001)
        let top = EdgeDwell(side: .top, displays: [laptop, external])
        XCTAssertNotNil(top.along(CGPoint(x: 1700, y: 300)))
        XCTAssertNil(top.along(CGPoint(x: 1700, y: 303)))
    }

    /// A press below the title bar, or with no window under it, is not a
    /// window being dragged.
    func testOnlyTitleBarPresses() {
        var dwell = EdgeDwell(side: .right, displays: [laptop, external])
        dwell.press(at: CGPoint(x: 2400, y: 700), windowID: 7, frame: window)
        XCTAssertNil(dwell.drag(to: CGPoint(x: 3431, y: 570), time: 0))
        XCTAssertNil(dwell.tick(time: 1))
        dwell.press(at: CGPoint(x: 2400, y: 415), windowID: nil, frame: nil)
        XCTAssertNil(dwell.drag(to: CGPoint(x: 3431, y: 570), time: 2))
        XCTAssertNil(dwell.tick(time: 3))
    }
}

final class HandOverTests: XCTestCase {
    private let area = CGSize(width: 1512, height: 944)

    /// The held point of the title bar comes in where the pointer left.
    func testAgainstTheMatchingEdge() {
        var over = HandOver(windowID: 3, edge: .left, along: 0.5, grabX: 300, grabY: 15, width: 800, height: 400)
        XCTAssertEqual(over.frame(in: area), CGRect(x: 0, y: 457, width: 800, height: 400))
        over.edge = .right
        XCTAssertEqual(over.frame(in: area).origin, CGPoint(x: 712, y: 457))
        over.edge = .top
        over.along = 0.25
        XCTAssertEqual(over.frame(in: area).origin, CGPoint(x: 78, y: 0))
        over.edge = .bottom
        over.along = 0
        XCTAssertEqual(over.frame(in: area).origin, CGPoint(x: 0, y: 544))   // kept on the screen
    }

    func testALargerWindowIsCutToTheScreen() {
        let over = HandOver(windowID: 3, edge: .left, along: 0.9, grabX: 10, grabY: 10, width: 3000, height: 2000)
        XCTAssertEqual(over.frame(in: area), CGRect(origin: .zero, size: area))
    }

    func testOnTheWire() throws {
        let over = HandOver(windowID: 3, edge: .right, along: 0.3, grabX: 1, grabY: 2, width: 3, height: 4)
        let data = try JSONEncoder().encode(HostMessage.handOver(over))
        guard case .handOver(let back) = try JSONDecoder().decode(HostMessage.self, from: data) else {
            return XCTFail("wrong case")
        }
        XCTAssertEqual(back, over)

        let old = Data(#"{"version":5,"clientName":"Mac"}"#.utf8)
        XCTAssertNil(try JSONDecoder().decode(Hello.self, from: old).handOver)
        let new = try JSONEncoder().encode(Hello(version: 5, clientName: "Mac", handOver: true))
        XCTAssertEqual(try JSONDecoder().decode(Hello.self, from: new).handOver, true)
    }
}

final class PointerTrailTests: XCTestCase {
    /// A laptop screen and an external display to its right.
    private let displays = [CGRect(x: 0, y: 0, width: 1512, height: 982), CGRect(x: 1512, y: 0, width: 1920, height: 1080)]

    func testLeavingByGoingStillAtTheEdge() {
        var trail = PointerTrail(displays: displays)
        XCTAssertEqual(trail.moved(to: CGPoint(x: 3000, y: 500), time: 0), [])   // the first movement, not at an edge
        XCTAssertEqual(trail.moved(to: CGPoint(x: 3420, y: 500), time: 0.1), [])
        XCTAssertEqual(trail.moved(to: CGPoint(x: 3431, y: 502), time: 0.12), [])
        XCTAssertTrue(trail.lastAtEdge)
        XCTAssertNil(trail.still(time: 0.3))
        XCTAssertEqual(trail.still(time: 0.6), PointerCrossing(kind: .left, edge: .right, time: 0.12))
        XCTAssertNil(trail.still(time: 1))   // once
        // It comes back where it went.
        XCTAssertEqual(trail.moved(to: CGPoint(x: 3429, y: 520), time: 5),
                       [PointerCrossing(kind: .arrived, edge: .right, time: 5)])
        // And moves on: nothing.
        XCTAssertEqual(trail.moved(to: CGPoint(x: 3400, y: 520), time: 5.02), [])
    }

    /// Programs that hold the pointer somewhere while it is away make it
    /// jump, rather than go still.
    func testLeavingAndArrivingByJumps() {
        var trail = PointerTrail(displays: displays)
        _ = trail.moved(to: CGPoint(x: 10, y: 400), time: 0)
        XCTAssertEqual(trail.moved(to: CGPoint(x: 0, y: 400), time: 0.02), [])
        XCTAssertEqual(trail.moved(to: CGPoint(x: 756, y: 491), time: 0.04),
                       [PointerCrossing(kind: .left, edge: .left, time: 0.02)])
        XCTAssertEqual(trail.moved(to: CGPoint(x: 758, y: 490), time: 0.06), [])
        XCTAssertEqual(trail.moved(to: CGPoint(x: 3, y: 300), time: 2),
                       [PointerCrossing(kind: .arrived, edge: .left, time: 2)])
    }

    /// Not crossings: a pause in the middle, the edge between two
    /// displays. The top and bottom edges count like the sides.
    func testNotCrossings() {
        var trail = PointerTrail(displays: displays)
        _ = trail.moved(to: CGPoint(x: 700, y: 400), time: 0)
        XCTAssertEqual(trail.moved(to: CGPoint(x: 705, y: 400), time: 3), [])
        XCTAssertFalse(trail.lastAtEdge)
        XCTAssertEqual(trail.moved(to: CGPoint(x: 1511, y: 400), time: 3.1), [])
        XCTAssertEqual(trail.moved(to: CGPoint(x: 1513, y: 400), time: 6), [])
        XCTAssertNil(trail.still(time: 9))
        // The external display's top edge, then its bottom edge.
        XCTAssertEqual(trail.moved(to: CGPoint(x: 2000, y: 0), time: 12),
                       [PointerCrossing(kind: .arrived, edge: .top, time: 12)])
        XCTAssertEqual(trail.still(time: 13), PointerCrossing(kind: .left, edge: .top, time: 12))
        XCTAssertEqual(trail.moved(to: CGPoint(x: 2000, y: 1079), time: 20),
                       [PointerCrossing(kind: .arrived, edge: .bottom, time: 20)])
    }
}

final class CrossingMatcherTests: XCTestCase {
    private func left(_ edge: ScreenEdge, _ time: Double) -> PointerCrossing { PointerCrossing(kind: .left, edge: edge, time: time) }
    private func arrived(_ edge: ScreenEdge, _ time: Double) -> PointerCrossing { PointerCrossing(kind: .arrived, edge: edge, time: time) }

    /// The pointer leaves the host at its right edge and arrives at the
    /// client's left edge: the client is to the right. The host's departure
    /// is known only once the pointer has been still a while, after the
    /// client's arrival came in.
    func testHostToClient() {
        var matcher = CrossingMatcher()
        XCTAssertNil(matcher.client(arrived(.left, 100.05)))
        XCTAssertEqual(matcher.host(left(.right, 100.0)), .right)
    }

    /// Back the other way teaches the same.
    func testClientToHost() {
        var matcher = CrossingMatcher()
        XCTAssertNil(matcher.client(left(.left, 50)))
        XCTAssertEqual(matcher.host(arrived(.right, 50.1)), .right)
        XCTAssertNil(matcher.host(left(.left, 60)))
        XCTAssertEqual(matcher.client(arrived(.right, 60.08)), .left)
    }

    func testWhatDoesNotPair() {
        var matcher = CrossingMatcher()
        // Same edge on both, not opposite.
        XCTAssertNil(matcher.host(left(.right, 10)))
        XCTAssertNil(matcher.client(arrived(.right, 10.1)))
        // Too late.
        XCTAssertNil(matcher.host(left(.left, 20)))
        XCTAssertNil(matcher.client(arrived(.right, 21.5)))
        // Two departures, two arrivals on one Mac.
        XCTAssertNil(matcher.host(arrived(.left, 30)))
        XCTAssertNil(matcher.host(left(.left, 30.1)))
        // The arrival well before the departure.
        XCTAssertNil(matcher.client(left(.right, 41)))
        XCTAssertNil(matcher.host(arrived(.left, 40)))
        // Forgotten after a while.
        XCTAssertNil(matcher.client(arrived(.left, 100)))
        XCTAssertNil(matcher.host(arrived(.left, 115)))
        XCTAssertNil(matcher.host(left(.right, 99.95)))
    }

    func testOnTheWire() throws {
        let crossing = PointerCrossing(kind: .arrived, edge: .left, time: 12.5)
        let data = try JSONEncoder().encode(ClientMessage.crossing(crossing))
        guard case .crossing(let back) = try JSONDecoder().decode(ClientMessage.self, from: data) else {
            return XCTFail("wrong case")
        }
        XCTAssertEqual(back, crossing)
        let old = Data(#"{"version":5,"hostName":"Mac","screenRecording":true,"accessibility":true}"#.utf8)
        XCTAssertNil(try JSONDecoder().decode(Welcome.self, from: old).handOver)
    }
}
