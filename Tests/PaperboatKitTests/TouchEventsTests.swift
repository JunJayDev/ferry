#if os(macOS)
import AppKit
import XCTest
@testable import PaperboatKit

/// The host builds trackpad and keyboard events for what fingers did on a
/// phone. These check what an app would make of them, by turning each into
/// the `NSEvent` AppKit would hand to a view. Nothing is posted.
final class TouchEventsTests: XCTestCase {
    private func appKit(_ event: CGEvent?) throws -> NSEvent {
        try XCTUnwrap(NSEvent(cgEvent: try XCTUnwrap(event)))
    }

    func testScrollingArrivesAsATrackpadGesture() throws {
        let began = try appKit(TouchEvents.scroll(.began, dx: 0, dy: -12, source: nil))
        XCTAssertEqual(began.type, .scrollWheel)
        XCTAssertTrue(began.hasPreciseScrollingDeltas)
        XCTAssertEqual(began.scrollingDeltaY, -12)
        XCTAssertEqual(began.phase, .began)
        XCTAssertEqual(began.momentumPhase, [])

        let changed = try appKit(TouchEvents.scroll(.changed, dx: 3, dy: -20, source: nil))
        XCTAssertEqual(changed.scrollingDeltaX, 3)
        XCTAssertEqual(changed.scrollingDeltaY, -20)
        XCTAssertEqual(changed.phase, .changed)

        XCTAssertEqual(try appKit(TouchEvents.scroll(.ended, dx: 0, dy: 0, source: nil)).phase, .ended)
        XCTAssertEqual(try appKit(TouchEvents.scroll(.cancelled, dx: 0, dy: 0, source: nil)).phase, .cancelled)
    }

    func testCoastingArrivesAsMomentum() throws {
        let began = try appKit(TouchEvents.scroll(.momentumBegan, dx: 0, dy: -9, source: nil))
        XCTAssertEqual(began.phase, [])
        XCTAssertEqual(began.momentumPhase, .began)
        XCTAssertEqual(began.scrollingDeltaY, -9)
        XCTAssertEqual(try appKit(TouchEvents.scroll(.momentum, dx: 0, dy: -5, source: nil)).momentumPhase, .changed)
        XCTAssertEqual(try appKit(TouchEvents.scroll(.momentumEnded, dx: 0, dy: 0, source: nil)).momentumPhase, .ended)
    }

    func testAPinchArrivesAsMagnification() throws {
        let began = try appKit(TouchEvents.magnify(.began, by: 0))
        XCTAssertEqual(began.type, .magnify)
        XCTAssertEqual(began.phase, .began)

        let changed = try appKit(TouchEvents.magnify(.changed, by: 0.05))
        XCTAssertEqual(changed.type, .magnify)
        XCTAssertEqual(changed.magnification, 0.05, accuracy: 1e-6)
        XCTAssertEqual(changed.phase, .changed)

        let smaller = try appKit(TouchEvents.magnify(.changed, by: -0.02))
        XCTAssertEqual(smaller.magnification, -0.02, accuracy: 1e-6)

        XCTAssertEqual(try appKit(TouchEvents.magnify(.ended, by: 0)).phase, .ended)
    }

    func testTextArrivesAsItIsWhateverTheKeyboardLayout() throws {
        let down = try appKit(TouchEvents.text("你好 Paperboat", down: true, source: nil))
        XCTAssertEqual(down.type, .keyDown)
        XCTAssertEqual(down.characters, "你好 Paperboat")
        XCTAssertEqual(down.modifierFlags.intersection([.command, .option, .control, .shift]), [])
    }
}
#endif
