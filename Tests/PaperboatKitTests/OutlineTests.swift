import XCTest
@testable import PaperboatKit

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

    /// Chrome's address bar suggestions: a card in a window with a
    /// see-through margin, 16 points round it and 28 below, at 2 pixels a point.
    func testTheMarginRoundACardIsMeasured() {
        let side = 113, middle = 56
        var patch = [UInt8](repeating: 255, count: side * side)
        for row in 0..<side {
            for column in 0..<side {
                let fromTop = row, fromBottom = side - 1 - row
                let fromLeft = column, fromRight = side - 1 - column
                if fromTop < 32 || fromLeft < 32 || fromRight < 32 || fromBottom < 56 { patch[row * side + column] = 0 }
            }
        }
        let shape = WindowShape(windowID: 1, side: side, scale: 2, alpha: Data(patch))
        XCTAssertEqual(shape.solidInsets, SolidInsets(top: 16, left: 16, bottom: 28, right: 16))
        XCTAssertEqual(patch[middle * side + middle], 255)
    }

    func testASolidWindowHasNoMargin() {
        XCTAssertEqual(WindowShape(windowID: 1, side: 0, scale: 2, alpha: Data()).solidInsets, .zero)
    }

    func testAMenuInALargerWindowIsMeasuredFromItsMask() throws {
        let width = 40, height = 30
        var mask = [UInt8](repeating: 0, count: width * height)
        for y in 6..<20 { for x in 4..<30 { mask[y * width + x] = 255 } }
        let packed = try (Data(mask) as NSData).compressed(using: .zlib) as Data
        let shape = WindowShape(windowID: 1, side: 0, scale: 2, alpha: Data(),
                                maskWidth: width, maskHeight: height, mask: packed)
        XCTAssertEqual(shape.solidInsets, SolidInsets(top: 3, left: 2, bottom: 5, right: 5))
    }

    // MARK: A pop-up's bubble

    func testAPopUpIsCutToItsBubble() throws {
        // Calendar's pop-up, 323 x 239 points at 2x.
        let alpha = try XCTUnwrap(Outline.popUpBubble(width: 646, height: 478, scale: 2))
        func at(_ x: Int, _ y: Int) -> UInt8 { alpha[y * 646 + x] }
        XCTAssertEqual(at(323, 239), 255, "the middle")
        XCTAssertEqual(at(323, 20), 0, "the margin above the bubble")
        XCTAssertEqual(at(10, 239), 0, "the margin left of it")
        XCTAssertEqual(at(323, 30), 255, "just inside its top edge")
        XCTAssertEqual(at(630, 239), 0, "the margin right of it")
        XCTAssertEqual(at(28, 28), 0, "its rounded corner")
        XCTAssertEqual(at(60, 60), 255, "inside the corner's curve")
        let packed = try (Data(alpha) as NSData).compressed(using: .zlib) as Data
        let shape = WindowShape(windowID: 1, side: 0, scale: 2, alpha: Data(), maskWidth: 646, maskHeight: 478, mask: packed)
        XCTAssertEqual(shape.solidInsets, SolidInsets(top: 13, left: 13, bottom: 13, right: 13))
    }

    func testAPopUpStillGrowingInHasNoBubble() {
        // 79 x 59 points: no room for a bubble with its corners.
        XCTAssertNil(Outline.popUpBubble(width: 158, height: 118, scale: 2))
    }
}
