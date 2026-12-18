import PaperboatKit
import XCTest

final class FileDropTests: XCTestCase {
    func testAPieceOfAFileKeepsWhereItGoes() throws {
        let header = FileChunkHeader(drop: 0xDEAD_BEEF, file: 7, offset: 5_000_000_123)
        let bytes = Data((0..<200).map { UInt8($0) })
        let encoded = header.encoded(with: bytes)
        XCTAssertEqual(encoded.count, FileChunkHeader.size + bytes.count)
        let (decoded, payload) = try XCTUnwrap(FileChunkHeader.decode(encoded))
        XCTAssertEqual(decoded, header)
        XCTAssertEqual(payload, bytes)
        // A slice that does not start at zero, as a frame cut from a buffer is.
        let framed = Data([1, 2, 3]) + encoded
        let (again, rest) = try XCTUnwrap(FileChunkHeader.decode(framed.dropFirst(3)))
        XCTAssertEqual(again, header)
        XCTAssertEqual(rest, bytes)
    }

    func testAnEmptyPieceAndATooShortFrame() throws {
        let header = FileChunkHeader(drop: 1, file: 0, offset: 0)
        let (decoded, payload) = try XCTUnwrap(FileChunkHeader.decode(header.encoded(with: Data())))
        XCTAssertEqual(decoded, header)
        XCTAssertTrue(payload.isEmpty)
        XCTAssertNil(FileChunkHeader.decode(Data(repeating: 0, count: FileChunkHeader.size - 1)))
    }

    func testNamesStayFileNames() {
        XCTAssertEqual(FileDrop.safeName("photo.jpg"), "photo.jpg")
        XCTAssertEqual(FileDrop.safeName("../../etc/passwd"), "passwd")
        XCTAssertEqual(FileDrop.safeName(".hidden"), "hidden")
        XCTAssertEqual(FileDrop.safeName("a:b\u{0}c.txt"), "abc.txt")
        XCTAssertEqual(FileDrop.safeName("   "), "File")
        XCTAssertEqual(FileDrop.safeName("..."), "File")
        let long = String(repeating: "长", count: 120) + ".pdf"
        let cut = FileDrop.safeName(long)
        XCTAssertLessThanOrEqual(cut.utf8.count, 255)
        XCTAssertTrue(cut.hasSuffix(".pdf"))
    }

    func testTheDropMessageRoundTrips() throws {
        let drop = FileDrop(id: 42, x: 10.5, y: 20, files: [.init(name: "a.txt", size: 3), .init(name: "b", size: 0)])
        let data = try JSONEncoder().encode(ClientMessage.dropFiles(drop))
        guard case .dropFiles(let back) = try JSONDecoder().decode(ClientMessage.self, from: data) else {
            return XCTFail("not a drop")
        }
        XCTAssertEqual(back, drop)
        XCTAssertEqual(back.totalSize, 3)
        let result = FileDropResult(id: 42, saved: true, taken: false)
        let answer = try JSONEncoder().encode(HostMessage.filesDropped(result))
        guard case .filesDropped(let got) = try JSONDecoder().decode(HostMessage.self, from: answer) else {
            return XCTFail("not a result")
        }
        XCTAssertEqual(got, result)
    }

    func testAnOlderHostSaysNothingAboutFiles() throws {
        let json = #"{"version":9,"hostName":"Mac","screenRecording":true,"accessibility":true}"#
        let welcome = try JSONDecoder().decode(Welcome.self, from: Data(json.utf8))
        XCTAssertNil(welcome.files)
    }
}
