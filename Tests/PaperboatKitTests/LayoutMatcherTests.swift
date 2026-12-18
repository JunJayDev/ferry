import XCTest
@testable import PaperboatKit

final class LayoutMatcherTests: XCTestCase {
    /// A stage of 800 by 600 points at two pixels a point.
    private let width = 1600, height = 1200
    private let scale = 2.0

    private enum Look { case text, blank, film(Int) }

    /// A picture of the stage with windows at these places, front first.
    private func picture(_ windows: [(frame: CGRect, look: Look)]) -> [UInt8] {
        var pixels = [UInt8](repeating: 40, count: width * height)
        for window in windows.reversed() {
            let x0 = Int(window.frame.minX * scale), y0 = Int(window.frame.minY * scale)
            let w = Int(window.frame.width * scale), h = Int(window.frame.height * scale)
            for y in 0..<h where y0 + y >= 0 && y0 + y < height {
                for x in 0..<w where x0 + x >= 0 && x0 + x < width {
                    let value: UInt8
                    switch window.look {
                    case .blank: value = 235
                    // Something like a page of text: the same in every window, set by the place in the window alone.
                    case .text: value = (x / 3 * 7 + y / 5 * 13) % 11 < 3 ? 30 : 235
                    case .film(let frame): value = UInt8(truncatingIfNeeded: (x * 31 + y * 17 + frame * 97) % 251)
                    }
                    pixels[(y0 + y) * width + x0 + x] = value
                }
            }
        }
        return pixels
    }

    private func settle(_ matcher: inout LayoutMatcher, _ layout: StageLayout, _ pixels: [UInt8]) -> StageLayout {
        pixels.withUnsafeBufferPointer {
            matcher.settle(layout, in: LumaPicture(base: $0.baseAddress!, bytesPerRow: width, width: width, height: height),
                           scale: scale)
        }
    }

    private func window(_ id: UInt32, _ frame: CGRect, layer: Int = 0, controlsOf: UInt32? = nil) -> StageWindow {
        StageWindow(id: id, pid: 7, layer: layer, frame: StageRect(frame), title: "", app: "App", controlsOf: controlsOf)
    }

    private func layout(_ windows: StageWindow...) -> StageLayout { StageLayout(windows: windows, minimized: []) }

    private let start = CGRect(x: 100, y: 80, width: 400, height: 300)

    func testAWindowTheListHasAStepAheadIsWhereThePictureHasIt() {
        var matcher = LayoutMatcher()
        _ = settle(&matcher, layout(window(1, start)), picture([(start, .text)]))
        // The picture still has it one point further left than the list.
        let listed = start.offsetBy(dx: 3, dy: 1), shown = start.offsetBy(dx: 2, dy: 1)
        let result = settle(&matcher, layout(window(1, listed)), picture([(shown, .text)]))
        XCTAssertEqual(result.windows[0].frame.cgRect, shown)
        XCTAssertEqual(matcher.corrections, 1)
        // The next picture has it where the list had it: nothing to do.
        let after = settle(&matcher, layout(window(1, listed)), picture([(listed, .text)]))
        XCTAssertEqual(after.windows[0].frame.cgRect, listed)
        XCTAssertEqual(matcher.corrections, 1)
    }

    func testAPictureThatAgreesWithTheListIsLeftAlone() {
        var matcher = LayoutMatcher()
        _ = settle(&matcher, layout(window(1, start)), picture([(start, .text)]))
        for step in 1...5 {
            let frame = start.offsetBy(dx: Double(step) * 2, dy: Double(step))
            let result = settle(&matcher, layout(window(1, frame)), picture([(frame, .text)]))
            XCTAssertEqual(result.windows[0].frame.cgRect, frame)
        }
        XCTAssertEqual(matcher.corrections, 0)
    }

    func testAWindowThatHasNotMovedAtAllIsFoundAtItsOldPlace() {
        var matcher = LayoutMatcher()
        _ = settle(&matcher, layout(window(1, start)), picture([(start, .text)]))
        let listed = start.offsetBy(dx: 0, dy: -1)
        let result = settle(&matcher, layout(window(1, listed)), picture([(start, .text)]))
        XCTAssertEqual(result.windows[0].frame.cgRect, start)
    }

    func testAFastDragIsFoundAlongItsWay() {
        var matcher = LayoutMatcher()
        _ = settle(&matcher, layout(window(1, start)), picture([(start, .text)]))
        let listed = start.offsetBy(dx: 30, dy: 15), shown = start.offsetBy(dx: 20, dy: 10)
        let result = settle(&matcher, layout(window(1, listed)), picture([(shown, .text)]))
        XCTAssertEqual(result.windows[0].frame.cgRect, shown)
    }

    func testWhatMovesWithTheWindowIsMovedBackWithIt() {
        var matcher = LayoutMatcher()
        let cover = CGRect(x: 108, y: 86, width: 60, height: 16)
        let bar = CGRect(x: 150, y: 400, width: 200, height: 28)
        _ = settle(&matcher, layout(window(3, bar, layer: 20), window(2, cover, layer: 3, controlsOf: 1), window(1, start)),
                   picture([(start, .text)]))
        let result = settle(&matcher,
                            layout(window(3, bar.offsetBy(dx: 2, dy: 0), layer: 20),
                                   window(2, cover.offsetBy(dx: 2, dy: 0), layer: 3, controlsOf: 1),
                                   window(1, start.offsetBy(dx: 2, dy: 0))),
                            picture([(start.offsetBy(dx: 1, dy: 0), .text)]))
        XCTAssertEqual(result.windows.map(\.frame.cgRect),
                       [bar.offsetBy(dx: 1, dy: 0), cover.offsetBy(dx: 1, dy: 0), start.offsetBy(dx: 1, dy: 0)])
        XCTAssertEqual(matcher.corrections, 1)
    }

    func testAWindowBehindAnotherIsJudgedByWhatShowsOfIt() {
        var matcher = LayoutMatcher()
        let front = CGRect(x: 250, y: 60, width: 300, height: 400)
        _ = settle(&matcher, layout(window(2, front), window(1, start)), picture([(front, .text), (start, .text)]))
        let listed = start.offsetBy(dx: -2, dy: 0), shown = start.offsetBy(dx: -1, dy: 0)
        let result = settle(&matcher, layout(window(2, front), window(1, listed)),
                            picture([(front, .text), (shown, .text)]))
        XCTAssertEqual(result.windows[1].frame.cgRect, shown)
        XCTAssertEqual(result.windows[0].frame.cgRect, front)
    }

    func testAFilmSaysNothingSoTheListStands() {
        var matcher = LayoutMatcher()
        _ = settle(&matcher, layout(window(1, start)), picture([(start, .film(0))]))
        let listed = start.offsetBy(dx: 2, dy: 0)
        let result = settle(&matcher, layout(window(1, listed)), picture([(start.offsetBy(dx: 1, dy: 0), .film(1))]))
        XCTAssertEqual(result.windows[0].frame.cgRect, listed)
        XCTAssertEqual(matcher.corrections, 0)
    }

    func testAResizeAndAJumpAreLeftAlone() {
        var matcher = LayoutMatcher()
        _ = settle(&matcher, layout(window(1, start)), picture([(start, .text)]))
        let larger = CGRect(x: 101, y: 80, width: 420, height: 300)
        XCTAssertEqual(settle(&matcher, layout(window(1, larger)), picture([(start, .text)])).windows[0].frame.cgRect, larger)
        let far = start.offsetBy(dx: 200, dy: 100)
        _ = settle(&matcher, layout(window(1, start)), picture([(start, .text)]))
        XCTAssertEqual(settle(&matcher, layout(window(1, far)), picture([(start, .text)])).windows[0].frame.cgRect, far)
        XCTAssertEqual(matcher.corrections, 0)
    }

    func testABlankWindowIsFoundByItsEdges() {
        var matcher = LayoutMatcher()
        _ = settle(&matcher, layout(window(1, start)), picture([(start, .blank)]))
        let listed = start.offsetBy(dx: 2, dy: 2), shown = start.offsetBy(dx: 1, dy: 1)
        let result = settle(&matcher, layout(window(1, listed)), picture([(shown, .blank)]))
        XCTAssertEqual(result.windows[0].frame.cgRect, shown)
    }
}
