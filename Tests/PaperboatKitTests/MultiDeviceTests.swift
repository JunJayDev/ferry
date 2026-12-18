import CryptoKit
import Network
import XCTest
@testable import PaperboatKit

private func randomKey(_ identity: String = UUID().uuidString) -> PaperboatSecurity.PreSharedKey {
    PaperboatSecurity.PreSharedKey(identity: identity, secret: SymmetricKey(size: .bits256).withUnsafeBytes { Data($0) })
}

private final class Device {
    let name: String
    init(_ name: String) { self.name = name }
}

final class DeviceProofTests: XCTestCase {
    func testTheProofNamesTheKeyItWasMadeWith() {
        let a = randomKey(), b = randomKey(), legacy = PaperboatSecurity.PreSharedKey.legacy(randomKey().secret)
        let secret = Data((0..<32).map { _ in UInt8.random(in: 0...255) })
        for key in [a, b, legacy] {
            XCTAssertEqual(DeviceProof.key(proving: DeviceProof.code(key, secret), secret: secret, among: [a, b, legacy]), key)
        }
    }

    /// Made on another connection, or with a key the host does not have, or
    /// under another name: it names nothing.
    func testAProofFromElsewhereNamesNothing() {
        let a = randomKey(), b = randomKey()
        let secret = Data(repeating: 1, count: 32), other = Data(repeating: 2, count: 32)
        XCTAssertNil(DeviceProof.key(proving: DeviceProof.code(a, other), secret: secret, among: [a, b]))
        XCTAssertNil(DeviceProof.key(proving: DeviceProof.code(randomKey(), secret), secret: secret, among: [a, b]))
        let renamed = PaperboatSecurity.PreSharedKey(identity: b.identity, secret: a.secret)
        XCTAssertNil(DeviceProof.key(proving: DeviceProof.code(renamed, secret), secret: secret, among: [a, b]))
        XCTAssertNil(DeviceProof.key(proving: Data("junk".utf8), secret: secret, among: [a, b]))
    }

    /// Over a real TLS connection, as the host and a client make it: the
    /// host finds the client's key among several, and a proof sent on
    /// another connection is worth nothing on this one.
    func testOverAConnectionTheHostFindsTheClientsKey() throws {
        let a = randomKey(), b = randomKey()
        let queue = DispatchQueue(label: "proof.server")
        let listener = SessionListener(port: 0, service: nil, queue: queue)
        let up = expectation(description: "listening")
        listener.onReady = { _ in up.fulfill() }
        var accepted: [NWConnection] = []
        let arrived = expectation(description: "two connections ready on the host")
        arrived.expectedFulfillmentCount = 2
        var kept: [PaperboatConnection] = []
        listener.onConnection = { nw in
            let connection = PaperboatConnection(nw, queue: queue)
            kept.append(connection)
            connection.onReady = { accepted.append(nw); arrived.fulfill() }
            connection.start()
        }
        queue.sync { listener.start(keys: [a, b]) }
        wait(for: [up], timeout: 5)
        defer { queue.sync { listener.stop() } }
        let port = NWEndpoint.Port(rawValue: queue.sync { listener.port })!

        var proofs: [String] = []
        var clients: [PaperboatConnection] = []
        for _ in 0..<2 {
            let ready = expectation(description: "client ready")
            let nw = NWConnection(host: "127.0.0.1", port: port, using: PaperboatSecurity.parameters(keys: [b]))
            let connection = PaperboatConnection(nw, queue: DispatchQueue(label: "proof.client"))
            connection.onReady = {
                proofs.append(DeviceProof.make(with: b, on: nw) ?? "")
                ready.fulfill()
            }
            connection.start()
            clients.append(connection)
            wait(for: [ready], timeout: 5)
        }
        wait(for: [arrived], timeout: 5)
        defer { clients.forEach { $0.cancel() } }
        let first = queue.sync { accepted[0] }, second = queue.sync { accepted[1] }
        XCTAssertEqual(queue.sync { DeviceProof.key(proving: proofs[0], on: first, among: [a, b]) }, b)
        XCTAssertEqual(queue.sync { DeviceProof.key(proving: proofs[1], on: second, among: [a, b]) }, b)
        XCTAssertNil(queue.sync { DeviceProof.key(proving: proofs[0], on: second, among: [a, b]) })
        XCTAssertNil(queue.sync { DeviceProof.key(proving: nil, on: first, among: [a, b]) })
    }
}

final class DeviceKeyTests: XCTestCase {
    private func hello(proof: String?, device: String? = nil, name: String = "iPad") -> Hello {
        var hello = Hello(version: 5, clientName: name, device: device)
        hello.proof = proof
        return hello
    }

    func testAProvedPairingIsThatPairingWhateverTheHelloSays() {
        let key = randomKey()
        XCTAssertEqual(DeviceKey.of(hello(proof: "x", device: "someone else"), proved: key), .paired(key.identity))
    }

    /// Everyone with the development secret holds the same key: only the id
    /// it gives tells them apart.
    func testTheSharedSecretIsKnownByTheIdItGives() {
        let legacy = PaperboatSecurity.PreSharedKey.legacy(randomKey().secret)
        XCTAssertEqual(DeviceKey.of(hello(proof: "x", device: "A"), proved: legacy), .shared("A"))
        XCTAssertEqual(DeviceKey.of(hello(proof: "x", name: "MacBook"), proved: legacy), .shared("MacBook"))
    }

    /// An older client proves nothing and is known by its name.
    func testWithoutAProofItIsKnownByItsName() {
        XCTAssertEqual(DeviceKey.of(hello(proof: nil, device: "A"), proved: nil), .named("iPad"))
        XCTAssertEqual(DeviceKey.of(hello(proof: nil), proved: randomKey()), .named("iPad"))
    }

    /// A proof that none of the host's keys made: not served at all.
    func testAProofThatMatchesNoKeyIsTurnedAway() {
        XCTAssertNil(DeviceKey.of(hello(proof: "x", device: "A"), proved: nil))
    }
}

final class DeviceTableTests: XCTestCase {
    func testAnotherDeviceJoinsTheSameOneReplacesItself() {
        var table = DeviceTable<Device>(limit: 4)
        let ipad = Device("iPad"), mac = Device("Mac")
        guard case .join = table.admission(for: .paired("ipad")) else { return XCTFail() }
        table.add(ipad, as: .paired("ipad"))
        guard case .join = table.admission(for: .paired("mac")) else { return XCTFail() }
        table.add(mac, as: .paired("mac"))
        guard case .replace(let old) = table.admission(for: .paired("ipad")) else { return XCTFail() }
        XCTAssertTrue(old === ipad)
        let again = Device("iPad")
        table.add(again, as: .paired("ipad"))
        XCTAssertEqual(table.members.map(\.name), ["Mac", "iPad"])
        XCTAssertFalse(table.contains(ipad))
        XCTAssertTrue(table.contains(mac))
    }

    func testAFifthDeviceIsTurnedAwayButOneOfTheFourComesBack() {
        var table = DeviceTable<Device>(limit: 4)
        for n in 0..<4 { table.add(Device("\(n)"), as: .named("\(n)")) }
        guard case .full = table.admission(for: .named("4")) else { return XCTFail() }
        guard case .replace = table.admission(for: .named("2")) else { return XCTFail() }
        table.remove(table.members[0])
        guard case .join = table.admission(for: .named("4")) else { return XCTFail() }
    }

    /// Kinds of key never stand for one another.
    func testANameAndAPairingWithTheSameTextAreTwoDevices() {
        var table = DeviceTable<Device>()
        table.add(Device("a"), as: .named("iPad"))
        guard case .join = table.admission(for: .paired("iPad")) else { return XCTFail() }
        guard case .join = table.admission(for: .shared("iPad")) else { return XCTFail() }
    }
}

final class InputArbiterTests: XCTestCase {
    private let a = Device("A"), b = Device("B")

    func testWhoeverActsLastHasTheKeyboard() {
        var arbiter = InputArbiter<Device>()
        XCTAssertEqual(arbiter.admit(.action, from: a, now: 0), .accepted(keyboard: true, pointer: true))
        XCTAssertEqual(arbiter.admit(.keyDown(1), from: a, now: 1), .accepted(keyboard: false, pointer: false))
        XCTAssertEqual(arbiter.admit(.keyUp(1), from: a, now: 1.1), .accepted(keyboard: false, pointer: false))
        XCTAssertEqual(arbiter.admit(.keyDown(2), from: b, now: 2), .accepted(keyboard: true, pointer: false))
        XCTAssertTrue(arbiter.keyboardHolder === b)
        XCTAssertTrue(arbiter.pointerHolder === a)
    }

    /// Moves go through from anyone and do not take the keyboard.
    func testMovesTakeThePointerOnly() {
        var arbiter = InputArbiter<Device>()
        _ = arbiter.admit(.press(button: 0), from: a, now: 0)
        _ = arbiter.admit(.release(button: 0), from: a, now: 0.1)
        XCTAssertEqual(arbiter.admit(.move, from: b, now: 0.2), .accepted(keyboard: false, pointer: true))
        XCTAssertTrue(arbiter.keyboardHolder === a)
        XCTAssertTrue(arbiter.pointerHolder === b)
    }

    /// A drag on one device is not broken into by another: its moves,
    /// presses, keys and actions are all left out until the button is up.
    func testADragKeepsTheOthersOut() {
        var arbiter = InputArbiter<Device>()
        XCTAssertNotEqual(arbiter.admit(.press(button: 0), from: a, now: 0), .leftOut)
        XCTAssertNotEqual(arbiter.admit(.drag(button: 0), from: a, now: 0.1), .leftOut)
        for input: InputArbiter<Device>.Input in [.move, .press(button: 0), .keyDown(4), .action] {
            XCTAssertEqual(arbiter.admit(input, from: b, now: 0.2), .leftOut, "\(input)")
        }
        XCTAssertNotEqual(arbiter.admit(.release(button: 0), from: a, now: 0.3), .leftOut)
        XCTAssertNotEqual(arbiter.admit(.press(button: 0), from: b, now: 0.4), .leftOut)
    }

    /// A key held down is the same as a button held down.
    func testAKeyHeldKeepsTheOthersOut() {
        var arbiter = InputArbiter<Device>()
        _ = arbiter.admit(.keyDown(56), from: a, now: 0)
        XCTAssertEqual(arbiter.admit(.press(button: 0), from: b, now: 0.1), .leftOut)
        _ = arbiter.admit(.keyUp(56), from: a, now: 0.2)
        XCTAssertNotEqual(arbiter.admit(.press(button: 0), from: b, now: 0.3), .leftOut)
    }

    /// A press that was left out takes its drags and its release with it:
    /// no release reaches the host for a press it never saw.
    func testAPressLeftOutTakesItsDragAndReleaseWithIt() {
        var arbiter = InputArbiter<Device>()
        _ = arbiter.admit(.press(button: 0), from: a, now: 0)
        XCTAssertEqual(arbiter.admit(.press(button: 1), from: b, now: 0.1), .leftOut)
        _ = arbiter.admit(.release(button: 0), from: a, now: 0.2)
        XCTAssertEqual(arbiter.admit(.drag(button: 1), from: b, now: 0.3), .leftOut)
        XCTAssertEqual(arbiter.admit(.release(button: 1), from: b, now: 0.4), .leftOut)
        XCTAssertEqual(arbiter.admit(.keyUp(9), from: b, now: 0.5), .leftOut)
    }

    /// A device that lost its release on the way keeps nobody out for ever.
    func testAnAbandonedHoldEndsAfterAWhile() {
        var arbiter = InputArbiter<Device>()
        _ = arbiter.admit(.press(button: 0), from: a, now: 0)
        XCTAssertEqual(arbiter.admit(.action, from: b, now: 1), .leftOut)
        let later = InputArbiter<Device>.abandoned + 0.1
        XCTAssertEqual(arbiter.admit(.action, from: b, now: later), .accepted(keyboard: true, pointer: true))
        // Its late release no longer counts.
        XCTAssertEqual(arbiter.admit(.release(button: 0), from: a, now: later + 1), .leftOut)
    }

    func testADeviceThatLeavesLetsGo() {
        var arbiter = InputArbiter<Device>()
        _ = arbiter.admit(.press(button: 0), from: a, now: 0)
        arbiter.forget(a)
        XCTAssertNil(arbiter.keyboardHolder)
        XCTAssertEqual(arbiter.admit(.press(button: 0), from: b, now: 0.1), .accepted(keyboard: true, pointer: true))
    }
}

final class EncoderShareTests: XCTestCase {
    func testTheFrameRateIsSharedAndNeverBelowThirty() {
        XCTAssertNil(EncoderShare.cap(sending: 1))
        XCTAssertEqual(EncoderShare.cap(sending: 2), 60)
        XCTAssertEqual(EncoderShare.cap(sending: 3), 40)
        XCTAssertEqual(EncoderShare.cap(sending: 4), 30)
        XCTAssertEqual(EncoderShare.cap(sending: 6), 30)
    }

    func testOnlyThoseSendingLatelyCount() {
        let share = EncoderShare(), a = Device("a"), b = Device("b"), c = Device("c")
        share.sent(by: a, at: 10)
        XCTAssertNil(share.frameRateCap(for: a, now: 10.1))
        share.sent(by: b, at: 10.2)
        XCTAssertEqual(share.frameRateCap(for: a, now: 10.3), 60)
        share.sent(by: c, at: 10.4)
        XCTAssertEqual(share.frameRateCap(for: a, now: 10.5), 40)
        // b and c went quiet.
        XCTAssertNil(share.frameRateCap(for: a, now: 12))
        share.forget(b)
        share.sent(by: c, at: 13)
        XCTAssertEqual(share.frameRateCap(for: a, now: 13.1), 60)
    }
}

/// What a client and a host of before this change make of the new
/// messages, and the other way round. JSON keys they do not know are
/// ignored; what they do not send is nil here.
final class MultiDeviceCompatibilityTests: XCTestCase {
    /// The hello of Mac 0.4.0 and of the iPhone and iPad app's build 1.0 (2).
    func testAnOlderHelloReadsWithoutTheNewFields() throws {
        let old = #"{"version":5,"clientName":"iPad","language":"zh","video":{"frameRate":60}}"#
        let hello = try JSONDecoder().decode(Hello.self, from: Data(old.utf8))
        XCTAssertNil(hello.device)
        XCTAssertNil(hello.proof)
        XCTAssertNil(hello.multiDevice)
        XCTAssertEqual(DeviceKey.of(hello, proved: nil), .named("iPad"))
    }

    /// The hello as such a client's message: the enum's own wrapping.
    func testAnOlderClientsHelloMessageDecodes() throws {
        let old = #"{"hello":{"_0":{"version":4,"clientName":"MacBook Pro","handOver":true,"displays":["X"]}}}"#
        guard case .hello(let hello) = try JSONDecoder().decode(ClientMessage.self, from: Data(old.utf8)) else {
            return XCTFail("not a hello")
        }
        XCTAssertEqual(hello.clientName, "MacBook Pro")
        XCTAssertNil(hello.proof)
    }

    /// An older host's welcome says nothing of several devices.
    func testAnOlderHostsWelcomeServesOneDevice() throws {
        let old = #"{"version":5,"hostName":"Mac mini","screenRecording":true,"accessibility":true,"files":true}"#
        XCTAssertNil(try JSONDecoder().decode(Welcome.self, from: Data(old.utf8)).multiDevice)
    }

    /// The new fields as an older client reads them: a window list entry
    /// with `elsewhere` still decodes as the older one, field by field.
    func testAnOlderClientReadsTheNewWindowList() throws {
        struct OlderWindowInfo: Decodable {
            var id: UInt32, pid: Int32, app: String, bundleID: String?, title: String
            var width: Double, height: Double, onStage: Bool, minimized: Bool
        }
        let window = WindowInfo(id: 7, pid: 3, app: "Notes", bundleID: nil, title: "List", width: 400, height: 300,
                                onStage: false, minimized: false, elsewhere: "iPad")
        let older = try JSONDecoder().decode(OlderWindowInfo.self, from: JSONEncoder().encode(window))
        XCTAssertEqual(older.id, 7)
        XCTAssertFalse(older.onStage)
        let back = try JSONDecoder().decode(WindowInfo.self, from: JSONEncoder().encode(window))
        XCTAssertEqual(back.elsewhere, "iPad")
    }

    func testTheNewMessagesSurviveTheWire() throws {
        let taken = WindowTaken(windowID: 9, by: "iPad", title: "购物清单")
        guard case .windowTaken(let back) = try JSONDecoder().decode(
            HostMessage.self, from: JSONEncoder().encode(HostMessage.windowTaken(taken))) else { return XCTFail() }
        XCTAssertEqual(back, taken)
        var hello = Hello(version: Paperboat.protocolVersion, clientName: "iPad", device: "D", multiDevice: true)
        hello.proof = "cHJvb2Y="
        guard case .hello(let again) = try JSONDecoder().decode(
            ClientMessage.self, from: JSONEncoder().encode(ClientMessage.hello(hello))) else { return XCTFail() }
        XCTAssertEqual(again.device, "D")
        XCTAssertEqual(again.proof, "cHJvb2Y=")
        XCTAssertEqual(again.multiDevice, true)
    }
}
