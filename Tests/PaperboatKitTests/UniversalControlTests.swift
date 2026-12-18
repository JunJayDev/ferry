import XCTest
@testable import PaperboatKit

/// Universal Control's arrangement as the owner's two Macs had it on
/// 2026-11-26: UUIDs, times, codes and offsets only. The Mac mini (device
/// 3F1C2246, display 3F22ED06, earlier display CC72EE91) sits below the
/// MacBook's external display (31CE70ED; the built-in one is 37D8832A).
final class UniversalControlTests: XCTestCase {
    private let mini = "3F1C2246-EF74-4B6F-8794-2C306B92223E"
    private let miniDisplay = "3F22ED06-206C-40BE-B509-F27F8F2494C7"
    private let miniOldDisplay = "CC72EE91-59FE-416E-966F-BF7E1E4D7C4E"
    private let macBook = "6ACEC672-A9AE-474C-943F-E350898BDED6"
    private let external = "31CE70ED-0629-47F2-80C1-8449E934718F"
    private let builtIn = "37D8832A-2D66-02CA-B9F7-8F30A301B230"
    private let nothing = "00000000-0000-0000-0000-000000000000"

    /// Shaped like the real thing: `vers`, `head`, `heap` (lists of hashes,
    /// numbers and lists holding the links, the same link more than once),
    /// `refs`.
    private func configuration(extra: [[Any]] = []) throws -> Data {
        let links: [[Any]] = [
            [816055969533, 3, "257A384A-33D1-4FC2-8926-A201F284CCD0", nothing, macBook, "F7304581-C3F1-476D-8FD2-15CDA9DD391E", 32767, 32767],
            [815592301714, 0, mini, miniDisplay, macBook, external, 32767, 31259],
            [815541807237, 0, mini, miniOldDisplay, macBook, external, 32767, 31259],
            [815274254001, 0, mini, miniOldDisplay, macBook, builtIn, 32767, 31727],
            [814940463290, 1, mini, miniDisplay, macBook, external, 32767, 32767],
        ] + extra
        let hash = Data(repeating: 0xAB, count: 32)
        let root: [String: Any] = [
            "vers": 3, "head": hash, "refs": [String: Any](),
            "heap": [
                [hash, 815592301714, 1, hash, 0],
                [hash, 1, 1, hash, 0, links],
                [hash, 817329944257, 1, hash, 0, [[817329944257, 0, mini, miniDisplay, macBook, external, 32767, 31259]]],
            ],
        ]
        return try PropertyListSerialization.data(fromPropertyList: root, format: .binary, options: 0)
    }

    func testLinksAreFound() throws {
        let links = UniversalControl.links(configuration: try configuration())
        XCTAssertEqual(links.count, 6)
        XCTAssertEqual(links.max { $0.time < $1.time },
                       UniversalControl.Link(time: 817329944257, code: 0, deviceA: mini, displayA: miniDisplay,
                                             deviceB: macBook, displayB: external, offsetA: 32767, offsetB: 31259))
        XCTAssertEqual(UniversalControl.links(configuration: Data("not a plist".utf8)), [])
    }

    /// On the Mac mini (A): its display's top edge faces the MacBook's
    /// external display.
    func testFromTheMacMini() throws {
        let links = UniversalControl.links(configuration: try configuration())
        let facing = UniversalControl.facing(links, own: [miniDisplay.lowercased()], other: [builtIn, external])
        XCTAssertEqual(facing, UniversalControl.Facing(ownDisplay: miniDisplay, otherDisplay: external, edge: .top,
                                                       code: 0, ownIsA: true))
    }

    /// On the MacBook (B): the opposite edge, the external display's bottom.
    func testFromTheMacBook() throws {
        let links = UniversalControl.links(configuration: try configuration())
        let facing = UniversalControl.facing(links, own: [builtIn, external], other: [miniDisplay])
        XCTAssertEqual(facing?.ownDisplay, external)
        XCTAssertEqual(facing?.edge, .bottom)
        XCTAssertEqual(facing?.ownIsA, false)
    }

    /// The newest link counts; a code nobody has matched to a side gives no
    /// edge, and the pointer has to tell.
    func testNewestWinsAndUnknownCodes() throws {
        let newer: [Any] = [818000000000, 1, mini, miniDisplay, macBook, external, 32767, 32767]
        let links = UniversalControl.links(configuration: try configuration(extra: [newer]))
        let facing = UniversalControl.facing(links, own: [miniDisplay], other: [external])
        XCTAssertEqual(facing?.code, 1)
        XCTAssertNil(facing?.edge)
        // The mini's earlier display, with the built-in one.
        XCTAssertEqual(UniversalControl.facing(links, own: [miniOldDisplay], other: [builtIn])?.edge, .top)
        // No link between them.
        XCTAssertNil(UniversalControl.facing(links, own: [miniDisplay], other: [builtIn]))
        XCTAssertNil(UniversalControl.facing(links, own: [miniDisplay], other: []))
    }

    /// The hand-over waits at the top edge of the display Universal Control
    /// names, not at any top edge.
    func testDwellOnTheNamedDisplayOnly() {
        let left = CGRect(x: 0, y: 0, width: 1512, height: 982)
        let right = CGRect(x: 1512, y: -314, width: 2304, height: 1296)
        var dwell = EdgeDwell(side: .top, displays: [left, right])
        dwell.display = right
        XCTAssertNil(dwell.along(CGPoint(x: 700, y: 0)))
        XCTAssertEqual(dwell.along(CGPoint(x: 1512 + 1152, y: -314)) ?? -1, 0.5, accuracy: 0.001)
        dwell.press(at: CGPoint(x: 2600, y: -290), windowID: 4, frame: CGRect(x: 2200, y: -300, width: 800, height: 500))
        XCTAssertNil(dwell.drag(to: CGPoint(x: 2600, y: -314), time: 0))
        XCTAssertNotNil(dwell.tick(time: 0.7))
    }
}
