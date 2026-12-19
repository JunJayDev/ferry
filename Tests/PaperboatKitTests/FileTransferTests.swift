import Foundation
import PaperboatKit
import XCTest

/// Taking in files sent in pieces, which both ends do now: the host a
/// device's dropped files, the device the files copied on the host.
final class FileTransferTests: XCTestCase {
    private var folder: URL!

    override func setUpWithError() throws {
        folder = FileManager.default.temporaryDirectory
            .appendingPathComponent("FileTransferTests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    }

    override func tearDown() {
        try? FileManager.default.removeItem(at: folder)
    }

    private func intake(into destination: URL) -> (FileIntake, XCTestExpectation, () -> [URL]?) {
        let intake = FileIntake(label: "test.intake", destination: { _ in destination })
        let ended = expectation(description: "the files are in, or not")
        let lock = NSLock()
        var result: [URL]?
        intake.onComplete = { _, urls in lock.withLock { result = urls }; ended.fulfill() }
        intake.onFailed = { _ in ended.fulfill() }
        return (intake, ended, { lock.withLock { result } })
    }

    func testFilesComeInPiecesAndLandUnderFreeNames() throws {
        let destination = folder.appendingPathComponent("Received", isDirectory: true)
        try FileManager.default.createDirectory(at: destination, withIntermediateDirectories: true)
        // A file of that name is there already: the new one is "note 2.txt".
        try Data("old".utf8).write(to: destination.appendingPathComponent("note.txt"))
        let (intake, ended, result) = intake(into: destination)
        let big = Data((0..<300_000).map { UInt8($0 % 251) })
        let drop = FileDrop(id: 7, x: 0, y: 0, files: [.init(name: "note.txt", size: 5), .init(name: "../big.bin", size: big.count),
                                                       .init(name: "empty", size: 0)])
        intake.begin(drop)
        intake.receive(FileChunkHeader(drop: 7, file: 0, offset: 0), Data("hello".utf8))
        var offset = 0
        while offset < big.count {
            let piece = big[offset..<min(offset + FileChunkHeader.chunk, big.count)]
            intake.receive(FileChunkHeader(drop: 7, file: 1, offset: UInt64(offset)), Data(piece))
            offset += piece.count
        }
        wait(for: [ended], timeout: 5)
        let urls = try XCTUnwrap(result())
        XCTAssertEqual(urls.map(\.lastPathComponent), ["note 2.txt", "big.bin", "empty"])
        XCTAssertEqual(try Data(contentsOf: urls[0]), Data("hello".utf8))
        XCTAssertEqual(try Data(contentsOf: urls[1]), big)
        XCTAssertEqual(try Data(contentsOf: urls[2]), Data())
        XCTAssertEqual(try Data(contentsOf: destination.appendingPathComponent("note.txt")), Data("old".utf8))
    }

    func testBytesOutOfPlaceEndTheTransfer() throws {
        let destination = folder.appendingPathComponent("Received", isDirectory: true)
        let (intake, ended, result) = intake(into: destination)
        intake.begin(FileDrop(id: 8, x: 0, y: 0, files: [.init(name: "a", size: 10)]))
        intake.receive(FileChunkHeader(drop: 8, file: 0, offset: 4), Data(repeating: 1, count: 6))
        wait(for: [ended], timeout: 5)
        XCTAssertNil(result())
        let left = (try? FileManager.default.contentsOfDirectory(atPath: destination.path)) ?? []
        XCTAssertEqual(left, [])
    }

    func testMoreThanOneTransferMayCarryIsRefused() {
        let (intake, ended, result) = intake(into: folder)
        intake.begin(FileDrop(id: 9, x: 0, y: 0, files: [.init(name: "huge", size: FileDrop.limit + 1)]))
        wait(for: [ended], timeout: 5)
        XCTAssertNil(result())
    }

    func testTheListOfFilesSaysNothingOfFolders() throws {
        let file = folder.appendingPathComponent("a.txt")
        try Data("abc".utf8).write(to: file)
        XCTAssertEqual(FileSender.list([file]), [FileDrop.File(name: "a.txt", size: 3)])
        XCTAssertNil(FileSender.list([file, folder]))
        XCTAssertNil(FileSender.list([folder.appendingPathComponent("missing")]))
    }

    func testTheNewMessagesRoundTrip() throws {
        let copied = CopiedFiles(id: 3, files: [.init(name: "a.pdf", size: 10), .init(name: "b.png", size: 20)])
        XCTAssertEqual(copied.totalSize, 30)
        XCTAssertTrue(copied.fits)
        for message in [HostMessage.copiedFiles(copied), .sendingFiles(FileDrop(id: 3, x: 0, y: 0, files: copied.files)),
                        .sendingFailed(id: 3)] {
            let back = try JSONDecoder().decode(HostMessage.self, from: JSONEncoder().encode(message))
            XCTAssertEqual(String(describing: back), String(describing: message))
        }
        let fetch = try JSONDecoder().decode(ClientMessage.self, from: JSONEncoder().encode(ClientMessage.fetchCopiedFiles(id: 3)))
        guard case .fetchCopiedFiles(let id) = fetch else { return XCTFail("not a fetch") }
        XCTAssertEqual(id, 3)
    }

    /// An older host knows nothing of save-only drops: one that is not says
    /// nothing of it on the wire, and an older host's welcome lacks the flag.
    func testOlderEndsAreLeftAsTheyWere() throws {
        let plain = try JSONEncoder().encode(FileDrop(id: 1, x: 2, y: 3, files: []))
        XCTAssertFalse(String(decoding: plain, as: UTF8.self).contains("saveOnly"))
        let saving = try JSONDecoder().decode(FileDrop.self, from: JSONEncoder().encode(FileDrop(id: 1, x: 0, y: 0, files: [], saveOnly: true)))
        XCTAssertEqual(saving.saveOnly, true)
        let json = #"{"version":5,"hostName":"Mac","screenRecording":true,"accessibility":true,"files":true}"#
        XCTAssertNil(try JSONDecoder().decode(Welcome.self, from: Data(json.utf8)).sendsFiles)
        let hello = #"{"version":5,"clientName":"iPad"}"#
        XCTAssertNil(try JSONDecoder().decode(Hello.self, from: Data(hello.utf8)).hostFiles)
    }
}
