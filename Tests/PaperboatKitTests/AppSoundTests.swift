import XCTest
@testable import PaperboatKit

final class AppSoundTests: XCTestCase {
    private func process(_ pid: Int32, output: Bool, input: Bool = false) -> AudioProcessSummary {
        AudioProcessSummary(pid: pid, bundleID: nil, runningInput: input, inputDevices: [], runningOutput: output)
    }

    func testAnAppPlayingItselfOrThroughAHelperCounts() {
        // 10 Mail (quiet), 20 Chrome, 21 its audio helper, 30 Music (not on the stage).
        let processes = [process(10, output: false), process(21, output: true), process(30, output: true)]
        let responsible: (Int32) -> Int32 = { $0 == 21 ? 20 : $0 }
        XCTAssertEqual(AppSound.playing([10, 20], among: processes, responsible: responsible), [20])
        XCTAssertEqual(AppSound.playing([10], among: processes, responsible: responsible), [])
        XCTAssertEqual(AppSound.playing([30], among: processes, responsible: responsible), [30])
    }

    func testRecordingAloneIsNotPlaying() {
        let processes = [process(10, output: false, input: true)]
        XCTAssertEqual(AppSound.playing([10], among: processes, responsible: { $0 }), [])
    }

    func testTheGateHoldsOpenForAWhileAfterTheSound() {
        var gate = SoundGate(hold: 5)
        XCTAssertFalse(gate.update(playing: false, now: 0))
        XCTAssertTrue(gate.update(playing: true, now: 1))
        XCTAssertTrue(gate.update(playing: false, now: 3))
        XCTAssertTrue(gate.update(playing: false, now: 6))
        XCTAssertFalse(gate.update(playing: false, now: 6.5))
        XCTAssertFalse(gate.update(playing: false, now: 100))
        // Sound again opens it again, and a sound before the hold ends keeps it open.
        XCTAssertTrue(gate.update(playing: true, now: 101))
        XCTAssertTrue(gate.update(playing: true, now: 105))
        XCTAssertTrue(gate.update(playing: false, now: 109))
        XCTAssertFalse(gate.update(playing: false, now: 110.5))
    }
}
