import XCTest
@testable import PaperboatKit

/// What version 4 added for touch screens, and that a version 3 client's
/// messages still read as they did.
final class TouchMessageTests: XCTestCase {
    private func roundTrip(_ message: ClientMessage) throws -> ClientMessage {
        try JSONDecoder().decode(ClientMessage.self, from: JSONEncoder().encode(message))
    }

    func testAPullFromAVersion3ClientStillReads() throws {
        // Exactly what the installed Mac client sends: no frame.
        let old = #"{"pull":{"windowID":77,"focus":true,"screen":{"visibleWidth":1512,"visibleHeight":949,"scale":2,"refreshRate":120}}}"#
        guard case .pull(let id, let focus, let screen, let frame) = try JSONDecoder().decode(ClientMessage.self, from: Data(old.utf8)) else {
            return XCTFail("wrong case")
        }
        XCTAssertEqual(id, 77)
        XCTAssertTrue(focus)
        XCTAssertEqual(screen.visibleWidth, 1512)
        XCTAssertNil(frame)
    }

    func testAPullWithAFrameRoundTrips() throws {
        let screen = ScreenInfo(visibleWidth: 1311, visibleHeight: 1311, scale: 3, refreshRate: 120)
        let frame = StageRect(x: 708, y: 196, width: 603, height: 1152)
        guard case .pull(_, _, _, let back) = try roundTrip(.pull(windowID: 5, focus: true, screen: screen, frame: frame)) else {
            return XCTFail("wrong case")
        }
        XCTAssertEqual(back, frame)
    }

    func testTouchMessagesRoundTrip() throws {
        let scroll = ScrollEvent(phase: .momentum, dx: 1.5, dy: -22.25, x: 300, y: 400, time: 9)
        guard case .scroll(let scrolled) = try roundTrip(.scroll(scroll)) else { return XCTFail("wrong case") }
        XCTAssertEqual(scrolled, scroll)

        let pinch = MagnifyEvent(phase: .changed, magnification: 0.04, x: 1, y: 2, time: 3)
        guard case .magnify(let pinched) = try roundTrip(.magnify(pinch)) else { return XCTFail("wrong case") }
        XCTAssertEqual(pinched, pinch)

        let tap = TapEvent(x: 10, y: 20, button: 0, clickCount: 2, reach: 14, time: 4)
        guard case .tap(let tapped) = try roundTrip(.tap(tap)) else { return XCTFail("wrong case") }
        XCTAssertEqual(tapped, tap)

        guard case .text(let text) = try roundTrip(.text("你好, Paperboat 👋")) else { return XCTFail("wrong case") }
        XCTAssertEqual(text, "你好, Paperboat 👋")

        guard case .place(let id, let frame) = try roundTrip(.place(windowID: 9, frame: StageRect(x: 1, y: 2, width: 3, height: 4))) else {
            return XCTFail("wrong case")
        }
        XCTAssertEqual(id, 9)
        XCTAssertEqual(frame, StageRect(x: 1, y: 2, width: 3, height: 4))
    }

    func testAnAnswerForAWindowThatIsGoneCarriesNoFrame() throws {
        let data = try JSONEncoder().encode(HostMessage.placed(windowID: 3, frame: nil))
        guard case .placed(let id, let frame) = try JSONDecoder().decode(HostMessage.self, from: data) else {
            return XCTFail("wrong case")
        }
        XCTAssertEqual(id, 3)
        XCTAssertNil(frame)
    }

    func testAnOlderClientIsStillServed() {
        XCTAssertLessThanOrEqual(Paperboat.oldestClientVersion, 3)
        XCTAssertGreaterThanOrEqual(Paperboat.protocolVersion, 4)
    }
}

final class KeyTests: XCTestCase {
    func testCharactersOfAUSKeyboard() {
        XCTAssertEqual(MacKey.key(for: "a")?.code, 0)
        XCTAssertEqual(MacKey.key(for: "a")?.shift, false)
        XCTAssertEqual(MacKey.key(for: "A")?.shift, true)
        XCTAssertEqual(MacKey.key(for: "?")?.code, 44)
        XCTAssertEqual(MacKey.key(for: "?")?.shift, true)
        XCTAssertNil(MacKey.key(for: "你"))
    }

    func testKeysOfAnAttachedKeyboard() {
        // a, 1, return, the arrows, left command.
        XCTAssertEqual(MacKey.key(forHIDUsage: 0x04), 0)
        XCTAssertEqual(MacKey.key(forHIDUsage: 0x1E), 18)
        XCTAssertEqual(MacKey.key(forHIDUsage: 0x28), MacKey.returnKey)
        XCTAssertEqual(MacKey.key(forHIDUsage: 0x4F), MacKey.right)
        XCTAssertEqual(MacKey.key(forHIDUsage: 0x52), MacKey.up)
        XCTAssertEqual(MacKey.key(forHIDUsage: 0xE3), MacKey.command)
        XCTAssertNil(MacKey.key(forHIDUsage: 0x00))
    }

    func testEveryLetterAndDigitHasItsOwnKey() {
        let codes = (0x04...0x27).compactMap { MacKey.key(forHIDUsage: $0) }
        XCTAssertEqual(codes.count, 36)
        XCTAssertEqual(Set(codes).count, 36)
        // And they are the keys the character table names.
        for (offset, character) in "abcdefghijklmnopqrstuvwxyz1234567890".enumerated() {
            XCTAssertEqual(MacKey.key(forHIDUsage: 0x04 + offset), MacKey.key(for: character)?.code, "\(character)")
        }
    }

    func testAGoodbyeSaysWhy() throws {
        let data = try JSONEncoder().encode(HostMessage.goodbye(.replaced))
        guard case .goodbye(let why) = try JSONDecoder().decode(HostMessage.self, from: data) else {
            return XCTFail("wrong case")
        }
        XCTAssertEqual(why, .replaced)
        // A reason this client does not know is not a message it can read;
        // the close that follows still counts as the host's doing.
        let later = #"{"goodbye":{"_0":"moved"}}"#
        XCTAssertThrowsError(try JSONDecoder().decode(HostMessage.self, from: Data(later.utf8)))
    }

    func testTextIsCutBetweenCharacters() {
        XCTAssertEqual(TypedText.pieces(of: "hello", limit: 20), ["hello"])
        XCTAssertEqual(TypedText.pieces(of: String(repeating: "中", count: 45), limit: 20).map(\.count), [20, 20, 5])
        // A family of three people is eight UTF-16 units and stays whole.
        let family = "👨‍👩‍👧"
        let pieces = TypedText.pieces(of: String(repeating: family, count: 5), limit: 20)
        XCTAssertEqual(pieces, [family + family, family + family, family])
        XCTAssertEqual(TypedText.pieces(of: "", limit: 20), [])
    }
}
