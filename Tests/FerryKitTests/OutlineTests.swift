import XCTest
@testable import FerryKit

final class OutlineTests: XCTestCase {
    /// A window of `width` x `height` with `radius`-rounded corners, opaque.
    private func roundedRectangle(width: Int, height: Int, radius: Int) -> [UInt8] {
        var alpha = [UInt8](repeating: 255, count: width * height)
        for y in 0..<height {
            for x in 0..<width {
                let cx = x < radius ? radius : x >= width - radius ? width - radius - 1 : x
                let cy = y < radius ? radius : y >= height - radius ? height - radius - 1 : y
                let dx = Double(x - cx), dy = Double(y - cy)
                if dx * dx + dy * dy > Double(radius * radius) { alpha[y * width + x] = 0 }
            }
        }
        return alpha
    }

    func testAnOrdinaryWindowIsARoundedRectangle() {
        let alpha = roundedRectangle(width: 400, height: 300, radius: 24)
        XCTAssertTrue(Outline.isRoundedRectangle(alpha, width: 400, height: 300, corner: 56))
    }

    func testAWindowWithATranslucentBorderIsARoundedRectangle() {
        var alpha = roundedRectangle(width: 400, height: 300, radius: 0)
        for x in 0..<400 { alpha[x] = 120; alpha[299 * 400 + x] = 120 }
        for y in 0..<300 { alpha[y * 400] = 120; alpha[y * 400 + 399] = 120 }
        XCTAssertTrue(Outline.isRoundedRectangle(alpha, width: 400, height: 300, corner: 56))
    }

    /// As measured on macOS 27: the menu in the middle of a larger window,
    /// with a faint shadow around it.
    func testAMenuIsNot() {
        let width = 634, height = 464
        var alpha = [UInt8](repeating: 0, count: width * height)
        for y in 150...313 { for x in 79...414 { alpha[y * width + x] = 255 } }
        for y in 140..<150 { for x in 79...414 { alpha[y * width + x] = 20 } }
        XCTAssertFalse(Outline.isRoundedRectangle(alpha, width: width, height: height, corner: 56))
    }

    func testAWindowWithAHoleIsNot() {
        var alpha = roundedRectangle(width: 400, height: 300, radius: 10)
        for y in 120..<160 { for x in 180..<220 { alpha[y * 400 + x] = 0 } }
        XCTAssertFalse(Outline.isRoundedRectangle(alpha, width: 400, height: 300, corner: 56))
    }

    func testAnEdgeThatChangesAlongItsLengthIsNot() {
        var alpha = roundedRectangle(width: 400, height: 300, radius: 10)
        // A popover's arrow: a notch in the top edge.
        for y in 0..<12 { for x in 100..<300 { alpha[y * 400 + x] = 0 } }
        for y in 0..<12 { for x in 190..<210 { alpha[y * 400 + x] = 255 } }
        XCTAssertFalse(Outline.isRoundedRectangle(alpha, width: 400, height: 300, corner: 56))
    }

    func testShadowIsRemovedAndTheWindowKept() {
        let cut = Outline.withoutShadow([0, 10, 34, 48, 49, 150, 255])
        XCTAssertEqual(Array(cut.prefix(4)), [0, 0, 0, 0])
        XCTAssertGreaterThan(cut[4], 0)
        XCTAssertLessThan(cut[5], 150)
        XCTAssertEqual(cut[6], 255)
    }
}
