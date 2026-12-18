import PaperboatKit
import XCTest

final class LanguageTests: XCTestCase {
    func testChineseForAnyChineseBeforeEnglish() {
        XCTAssertTrue(Language.isChinese(["zh-Hans-US", "en-US"]))
        XCTAssertTrue(Language.isChinese(["zh-Hant-TW"]))
        XCTAssertTrue(Language.isChinese(["zh-HK"]))
        XCTAssertTrue(Language.isChinese(["fr-FR", "zh-Hans"]))
        XCTAssertFalse(Language.isChinese(["en-US", "zh-Hans"]))
    }

    func testEnglishForEveryoneElse() {
        XCTAssertFalse(Language.isChinese(["en"]))
        XCTAssertFalse(Language.isChinese(["fr-FR"]))
        XCTAssertFalse(Language.isChinese(["ja-JP", "de-DE"]))
        XCTAssertFalse(Language.isChinese([]))
    }

    /// A hello from a client older than the field still decodes, without a
    /// language; a newer one carries it.
    func testHelloLanguage() throws {
        let old = #"{"hello":{"_0":{"version":5,"clientName":"MacBook"}}}"#
        guard case .hello(let hello) = try JSONDecoder().decode(ClientMessage.self, from: Data(old.utf8)) else {
            return XCTFail("not a hello")
        }
        XCTAssertNil(hello.language)
        let data = try JSONEncoder().encode(ClientMessage.hello(Hello(version: 6, clientName: "MacBook", language: "en")))
        guard case .hello(let new) = try JSONDecoder().decode(ClientMessage.self, from: data) else {
            return XCTFail("not a hello")
        }
        XCTAssertEqual(new.language, "en")
    }
}
