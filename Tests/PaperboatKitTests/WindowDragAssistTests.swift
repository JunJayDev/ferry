import XCTest
@testable import PaperboatKit

final class WindowDragAssistTests: XCTestCase {
    private let window = CGRect(x: 100, y: 200, width: 800, height: 600)

    /// Pressed in an app's own title bar, dragged, and the window stays.
    private func grabbed() -> WindowDragAssist {
        var assist = WindowDragAssist()
        assist.press(at: CGPoint(x: 400, y: 215), window: window)
        XCTAssertEqual(assist.drag(to: CGPoint(x: 402, y: 216), time: 0.00), .none)   // not far enough
        XCTAssertEqual(assist.drag(to: CGPoint(x: 410, y: 220), time: 0.02), .none)   // far enough: wait a moment
        XCTAssertEqual(assist.drag(to: CGPoint(x: 420, y: 225), time: 0.04), .none)
        XCTAssertEqual(assist.drag(to: CGPoint(x: 430, y: 230), time: 0.08), .check)
        return assist
    }

    func testAWindowThatDoesNotFollowIsMoved() {
        var assist = grabbed()
        XCTAssertEqual(assist.verdict(windowNow: window, onControl: false), .move(CGPoint(x: 130, y: 215)))
        XCTAssertEqual(assist.drag(to: CGPoint(x: 500, y: 300), time: 0.2), .move(CGPoint(x: 200, y: 285)))
        XCTAssertEqual(assist.release(), .move(CGPoint(x: 200, y: 285)))
        XCTAssertEqual(assist.drag(to: CGPoint(x: 600, y: 400), time: 0.5), .none)
    }

    func testAWindowTheSystemDragsIsLeftAlone() {
        var assist = grabbed()
        XCTAssertEqual(assist.verdict(windowNow: window.offsetBy(dx: 30, dy: 15), onControl: false), .none)
        XCTAssertEqual(assist.drag(to: CGPoint(x: 500, y: 300), time: 0.2), .none)
        XCTAssertEqual(assist.release(), .none)
    }

    func testADragThatStartsOnAControlIsItsOwn() {
        var assist = grabbed()
        XCTAssertEqual(assist.verdict(windowNow: window, onControl: true), .none)
        XCTAssertEqual(assist.drag(to: CGPoint(x: 500, y: 300), time: 0.2), .none)
    }

    func testOnlyTheTopOfAWindowIsAGrab() {
        var assist = WindowDragAssist()
        assist.press(at: CGPoint(x: 400, y: 400), window: window)
        XCTAssertEqual(assist.drag(to: CGPoint(x: 450, y: 450), time: 0), .none)
        XCTAssertEqual(assist.drag(to: CGPoint(x: 500, y: 500), time: 1), .none)
        assist.press(at: CGPoint(x: 400, y: 215), window: nil)
        XCTAssertEqual(assist.drag(to: CGPoint(x: 500, y: 500), time: 2), .none)
        XCTAssertEqual(assist.drag(to: CGPoint(x: 500, y: 510), time: 3), .none)
    }

    func testAClickIsNotADrag() {
        var assist = WindowDragAssist()
        assist.press(at: CGPoint(x: 400, y: 215), window: window)
        XCTAssertEqual(assist.drag(to: CGPoint(x: 401, y: 215), time: 0.3), .none)
        XCTAssertEqual(assist.release(), .none)
    }

    func testWhatTakesAPress() {
        XCTAssertTrue(WindowDragAssist.takesPress(role: "AXButton"))
        XCTAssertTrue(WindowDragAssist.takesPress(role: "AXRadioButton"))   // a browser's tab
        XCTAssertFalse(WindowDragAssist.takesPress(role: "AXWindow"))
        XCTAssertFalse(WindowDragAssist.takesPress(role: "AXGroup"))
        XCTAssertFalse(WindowDragAssist.takesPress(role: "AXStaticText"))   // the title
    }
}
