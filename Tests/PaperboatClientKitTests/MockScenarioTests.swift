import Foundation
import Network
import XCTest
import PaperboatKit
@testable import PaperboatClientKit

/// Several devices and several Macs at once, against PaperboatMock processes
/// on this Mac: the protocol as the clients and the host speak it, end to
/// end, with nothing on screen. Run by Scripts/multi-device-test.sh, which
/// builds the mock and sets PAPERBOAT_SCENARIOS; skipped otherwise (each
/// scenario takes seconds). The mocks' logs and what each device received
/// go to PAPERBOAT_SCENARIO_LOGS when it is set.
final class MockScenarioTests: XCTestCase {
    private var rig: Rig!

    override func setUpWithError() throws {
        guard ProcessInfo.processInfo.environment["PAPERBOAT_SCENARIOS"] != nil else {
            throw XCTSkip("set PAPERBOAT_SCENARIOS (Scripts/multi-device-test.sh)")
        }
        rig = try Rig(test: name)
    }

    override func tearDown() {
        rig?.finish()
        rig = nil
    }

    /// One device, two Macs: a window from each at once; one Mac going away
    /// and coming back leaves the other's window where it is.
    func testOneDeviceTwoMacs() throws {
        let a = try rig.mock("Mac A", port: 27420)
        let b = try rig.mock("Mac B", port: 27422)
        let ipad = rig.device("iPad")
        let onA = try ipad.connect(to: a)
        let onB = try ipad.connect(to: b)
        try onA.pull(101)
        try onB.pull(102)
        try onA.waitForLayout { $0.contains(101) }
        try onB.waitForLayout { $0.contains(102) }

        b.stop()
        try onB.waitUntilClosed()
        try b.start()
        let again = try ipad.connect(to: b)
        try again.pull(102)
        try again.waitForLayout { $0.contains(102) }
        // Mac A went on sending the window all along.
        let before = onA.layouts.count
        try onA.waitForLayout(after: before) { $0.contains(101) }
        XCTAssertFalse(onA.isClosed)
    }

    /// Two devices, one Mac, different windows: each sees its own, and
    /// the list tells each where the other's window is.
    func testTwoDevicesOneMac() throws {
        let mac = try rig.mock("Mac", port: 27424)
        let ipad = try rig.device("iPad").connect(to: mac)
        let macbook = try rig.device("MacBook").connect(to: mac)
        try ipad.pull(101)
        try macbook.pull(102)
        try ipad.waitForLayout { $0.contains(101) && !$0.contains(102) }
        try macbook.waitForLayout { $0.contains(102) && !$0.contains(101) }
        let list = try ipad.windowList()
        XCTAssertEqual(list.first { $0.id == 102 }?.elsewhere, "MacBook")
        XCTAssertEqual(list.first { $0.id == 101 }?.onStage, true)
        XCTAssertNil(list.first { $0.id == 101 }?.elsewhere)
        XCTAssertTrue(ipad.welcome?.multiDevice == true)
    }

    /// The second device takes the first one's window: the first is told
    /// who has it and its stage no longer shows it.
    func testTheLaterDeviceTakesTheWindow() throws {
        let mac = try rig.mock("Mac", port: 27426)
        let ipad = try rig.device("iPad").connect(to: mac)
        let macbook = try rig.device("MacBook").connect(to: mac)
        try ipad.pull(101)
        try ipad.waitForLayout { $0.contains(101) }
        try macbook.pull(101)
        let taken = try ipad.waitForTaken()
        XCTAssertEqual(taken, WindowTaken(windowID: 101, by: "MacBook", title: "购物清单"))
        try ipad.waitForLayout { !$0.contains(101) }
        try macbook.waitForLayout { $0.contains(101) }
        XCTAssertFalse(ipad.isClosed)
    }

    /// A client from before several devices (no device, no proof, no
    /// multiDevice in its hello) on the new host: its window taken, it gets
    /// a notice it can read and a layout without the window, never a message
    /// it cannot decode, and stays connected.
    func testAnOlderClientLosesItsWindowWithANotice() throws {
        let mac = try rig.mock("Mac", port: 27428)
        let old = try rig.device("Old MacBook", older: true).connect(to: mac)
        let ipad = try rig.device("iPad").connect(to: mac)
        try old.pull(101)
        try old.waitForLayout { $0.contains(101) }
        try ipad.pull(101)
        let notice = try old.waitForNotice()
        XCTAssertTrue(notice.contains("iPad") && notice.contains("购物清单"), notice)
        try old.waitForLayout { !$0.contains(101) }
        XCTAssertFalse(old.isClosed)
        XCTAssertFalse(old.rawControl.contains { $0.contains("windowTaken") || $0.contains("elsewhere") },
                       "an older client was sent something it does not know")
        try old.listWindows()
        let list = try old.windowList()
        XCTAssertEqual(list.first { $0.id == 101 }?.onStage, false)
    }

    /// Four devices at once; a fifth is turned away with a notice and
    /// takes no one's place; one of the four coming back replaces only its
    /// own older connection.
    func testAFifthDeviceIsTurnedAway() throws {
        let mac = try rig.mock("Mac", port: 27430)
        let devices = (1...4).map { rig.device("Device \($0)") }
        let sessions = try devices.map { try $0.connect(to: mac) }
        let fifth = try rig.device("Device 5").connect(to: mac, expectWelcome: false)
        try fifth.waitUntilClosed()
        XCTAssertNil(fifth.welcome)
        XCTAssertTrue(fifth.notices.first?.contains("4") == true, "\(fifth.notices)")
        XCTAssertTrue(sessions.allSatisfy { !$0.isClosed })

        let again = try devices[1].connect(to: mac)
        try sessions[1].waitUntilClosed()
        XCTAssertEqual(sessions[1].farewell, .replaced)
        XCTAssertFalse(again.isClosed)
        XCTAssertTrue([sessions[0], sessions[2], sessions[3]].allSatisfy { !$0.isClosed })
    }

    /// A hello whose proof matches none of the host's keys is hung up on,
    /// unwelcomed, however good the handshake was.
    func testAProofMatchingNoKeyIsHungUpOn() throws {
        let mac = try rig.mock("Mac", port: 27432)
        let liar = try rig.device("Liar", proof: Data(repeating: 7, count: 32).base64EncodedString())
            .connect(to: mac, expectWelcome: false)
        try liar.waitUntilClosed()
        XCTAssertNil(liar.welcome)
        XCTAssertTrue(mac.log().contains("does not have; hanging up"))
    }

    /// While one device holds a button down, another's input is left out;
    /// once it is up, the other's goes through.
    func testADragKeepsTheOtherDeviceOut() throws {
        let mac = try rig.mock("Mac", port: 27434)
        let ipad = try rig.device("iPad").connect(to: mac)
        let macbook = try rig.device("MacBook").connect(to: mac)
        try ipad.pull(101)
        try macbook.pull(102)
        try ipad.waitForLayout { $0.contains(101) }
        try macbook.waitForLayout { $0.contains(102) }
        ipad.mouse(.down, at: CGPoint(x: 200, y: 200))
        macbook.mouse(.down, at: CGPoint(x: 200, y: 200))
        ipad.mouse(.up, at: CGPoint(x: 210, y: 200))
        macbook.mouse(.down, at: CGPoint(x: 220, y: 200))
        macbook.mouse(.up, at: CGPoint(x: 220, y: 200))
        try mac.waitForLog { $0.contains("mouse down from MacBook left out") }
        try mac.waitForLog { $0.components(separatedBy: "mock: mouse down button 0").count - 1 == 2 }
    }

    /// PaperboatMock --single is a host from before: one device at a time, the
    /// newer replacing the older, nothing said about several devices.
    func testAnOlderHostServesOneDeviceAtATime() throws {
        let mac = try rig.mock("Old Mac", port: 27436, single: true)
        let ipad = try rig.device("iPad").connect(to: mac)
        XCTAssertNil(ipad.welcome?.multiDevice)
        try ipad.pull(101)
        try ipad.waitForLayout { $0.contains(101) }
        let macbook = try rig.device("MacBook").connect(to: mac)
        try ipad.waitUntilClosed()
        XCTAssertEqual(ipad.farewell, .replaced)
        let list = try macbook.windowList()
        XCTAssertTrue(list.allSatisfy { $0.elsewhere == nil })
    }
}

// MARK: The rig

/// The mocks and devices of one scenario, and where they write.
private final class Rig {
    let directory: URL
    let logs: URL?
    let binary: URL
    private var mocks: [Mock] = []
    private var sessions: [Client] = []

    init(test: String) throws {
        let built = Bundle(for: MockScenarioTests.self).bundleURL.deletingLastPathComponent().appendingPathComponent("PaperboatMock")
        guard FileManager.default.isExecutableFile(atPath: built.path) else {
            throw XCTSkip("PaperboatMock is not built (swift build --product PaperboatMock)")
        }
        binary = built
        let slug = test.components(separatedBy: CharacterSet.alphanumerics.inverted).filter { !$0.isEmpty }.last ?? "scenario"
        directory = FileManager.default.temporaryDirectory.appendingPathComponent("paperboat-scenarios/\(slug)-\(UUID().uuidString.prefix(6))")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        logs = ProcessInfo.processInfo.environment["PAPERBOAT_SCENARIO_LOGS"].map {
            URL(fileURLWithPath: $0).appendingPathComponent(slug)
        }
        if let logs { try FileManager.default.createDirectory(at: logs, withIntermediateDirectories: true) }
    }

    func mock(_ name: String, port: UInt16, single: Bool = false) throws -> Mock {
        let mock = Mock(rig: self, name: name, port: port, single: single)
        mocks.append(mock)
        try mock.start()
        return mock
    }

    func device(_ name: String, older: Bool = false, proof: String? = nil) -> Device {
        Device(rig: self, name: name, older: older, proof: proof)
    }

    func keep(_ client: Client) { sessions.append(client) }

    func finish() {
        for client in sessions { client.close() }
        if let logs {
            for (index, client) in sessions.enumerated() {
                let text = client.events.joined(separator: "\n") + "\n"
                try? text.write(to: logs.appendingPathComponent("device-\(index + 1)-\(client.label).log"), atomically: true, encoding: .utf8)
            }
        }
        for mock in mocks {
            mock.stop()
            if let logs { try? mock.log().write(to: logs.appendingPathComponent("mock-\(mock.port).log"), atomically: true, encoding: .utf8) }
        }
    }
}

/// A PaperboatMock process. Its state (identity, pairings) is kept across a
/// restart, so it is the same Mac when it comes back.
private final class Mock {
    let rig: Rig
    let name: String
    let port: UInt16
    let single: Bool
    private var process: Process?
    private let output: URL
    private var earlier = ""

    init(rig: Rig, name: String, port: UInt16, single: Bool) {
        self.rig = rig
        self.name = name
        self.port = port
        self.single = single
        output = rig.directory.appendingPathComponent("mock-\(port).out")
    }

    func start() throws {
        earlier += log()
        FileManager.default.createFile(atPath: output.path, contents: nil)
        let process = Process()
        process.executableURL = rig.binary
        process.arguments = ["--port", "\(port)", "--name", name, "--pairing-only", "--pair-delay", "0.1",
                             "--state", rig.directory.appendingPathComponent("state-\(port)").path]
            + (single ? ["--single"] : [])
        let handle = try FileHandle(forWritingTo: output)
        process.standardOutput = handle
        process.standardError = handle
        let before = earlier.components(separatedBy: "listening on port \(port)").count
        try process.run()
        self.process = process
        try waitForLog { $0.components(separatedBy: "listening on port \(self.port)").count > before }
    }

    func stop() {
        guard let process, process.isRunning else { return }
        process.terminate()
        process.waitUntilExit()
    }

    /// Its output so far; for a mock started elsewhere, PAPERBOAT_TAKE_LOG.
    var external: URL?

    func log() -> String {
        earlier + ((try? String(contentsOf: external ?? output, encoding: .utf8)) ?? "")
    }

    func waitForLog(timeout: Double = 8, _ condition: @escaping (String) -> Bool) throws {
        try waitUntil(timeout: timeout, "mock \(name) log") { condition(self.log()) }
    }
}

/// A device: its own identity and pairings, as one iPad or Mac has.
private final class Device {
    let rig: Rig
    let name: String
    let older: Bool
    let proof: String?
    let identity: DeviceIdentity
    let store: PairingStore
    private var paired: [UInt16: PairedDevice] = [:]

    init(rig: Rig, name: String, older: Bool, proof: String?) {
        self.rig = rig
        self.name = name
        self.older = older
        self.proof = proof
        identity = DeviceIdentity(id: UUID().uuidString, name: name)
        store = PairingStore(directory: rig.directory.appendingPathComponent("device-\(identity.id.prefix(8))"))
    }

    /// Pairs first if need be, as the apps do.
    func connect(to mock: Mock, expectWelcome: Bool = true, logFile: String? = nil) throws -> Client {
        if let logFile { mock.external = URL(fileURLWithPath: logFile) }
        let key = try key(for: mock)
        let client = Client(label: name.replacingOccurrences(of: " ", with: "-"), host: "127.0.0.1", port: mock.port)
        rig.keep(client)
        if older || proof != nil {
            var hello = Hello(version: Paperboat.protocolVersion, clientName: name)
            hello.proof = proof
            client.connectRaw(hello: hello, key: key)
        } else {
            client.connect(hello: Hello(version: Paperboat.protocolVersion, clientName: name, multiDevice: true), key: key)
        }
        if expectWelcome { try waitUntil("\(name) welcomed by \(mock.name)") { client.welcome != nil } }
        return client
    }

    private func key(for mock: Mock) throws -> PaperboatSecurity.PreSharedKey {
        if let device = paired[mock.port] { return PaperboatSecurity.PreSharedKey(identity: identity.id, secret: device.key) }
        var result: Result<PairedDevice, Error>?
        let listening = { mock.log().components(separatedBy: "listening on port").count }
        let before = listening()
        let pairing = PairingClient(host: "127.0.0.1", port: mock.port + 1, identity: identity, store: store)
        pairing.onFinished = { result = $0 }
        pairing.start(timeout: 10)
        try waitUntil(timeout: 12, "\(name) paired with \(mock.name)") { result != nil }
        let device = try result!.get()
        // The host takes the new key by listening anew.
        try mock.waitForLog { _ in listening() > before }
        paired[mock.port] = device
        return PaperboatSecurity.PreSharedKey(identity: identity.id, secret: device.key)
    }
}

/// One connection of a device to one Mac, and everything it was told.
/// New devices go through `RemoteSession`, as the apps do; older ones
/// and liars send their own hello on a bare connection.
private final class Client {
    let label: String
    private let host: String
    private let port: UInt16
    private var session: RemoteSession?
    private var raw: PaperboatConnection?
    private(set) var events: [String] = []
    private(set) var welcome: Welcome?
    private(set) var layouts: [[UInt32]] = []
    private(set) var notices: [String] = []
    private(set) var taken: [WindowTaken] = []
    private(set) var lists: [[WindowInfo]] = []
    private(set) var pulled: [UInt32: Bool] = [:]
    private(set) var farewell: Farewell?
    private(set) var isClosed = false
    /// Every control message as it came, for an older client.
    private(set) var rawControl: [String] = []
    private let screen = ScreenInfo(visibleWidth: 1180, visibleHeight: 780, scale: 2, refreshRate: 60)

    init(label: String, host: String, port: UInt16) {
        self.label = label
        self.host = host
        self.port = port
    }

    private func note(_ text: String) {
        events.append(String(format: "%.3f ", uptime()) + text)
    }

    func connect(hello: Hello, key: PaperboatSecurity.PreSharedKey) {
        let session = RemoteSession(host: host, port: port)
        self.session = session
        session.onState = { [weak self] state in
            guard let self else { return }
            switch state {
            case .connecting: self.note("connecting")
            case .ready(let welcome):
                self.welcome = welcome
                self.note("welcome from \(welcome.hostName), multiDevice \(welcome.multiDevice.map(String.init) ?? "nil")")
            case .failed(let text):
                self.farewell = session.farewell
                self.isClosed = true
                self.note("closed: \(text), farewell \(session.farewell.map { "\($0)" } ?? "none")")
            }
        }
        session.onWindowList = { [weak self] windows, _ in self?.received(list: windows) }
        session.onPulled = { [weak self] id, ok, message in
            self?.pulled[id] = ok
            self?.note("pulled \(id) \(ok)\(message.map { ": \($0)" } ?? "")")
        }
        session.onGeometry = { [weak self] geometry in self?.received(layout: geometry) }
        session.onNotice = { [weak self] text in
            self?.notices.append(text)
            self?.note("notice: \(text)")
        }
        session.onWindowTaken = { [weak self] taken in
            self?.taken.append(taken)
            self?.note("windowTaken \(taken.windowID) by \(taken.by) (\(taken.title))")
        }
        session.connect(hello: hello, key: key)
    }

    /// A hello sent as is: no device id or proof added.
    func connectRaw(hello: Hello, key: PaperboatSecurity.PreSharedKey) {
        let nw = NWConnection(host: NWEndpoint.Host(host), port: NWEndpoint.Port(rawValue: port)!,
                              using: PaperboatSecurity.parameters(keys: [key]))
        let connection = PaperboatConnection(nw, queue: .main)
        raw = connection
        connection.onReady = { [weak self] in
            self?.note("connected; hello without device\(hello.proof == nil ? " or proof" : ", with a made-up proof")")
            connection.send(ClientMessage.hello(hello))
        }
        connection.onFrame = { [weak self] kind, data in
            guard let self, kind == .control else { return }
            self.rawControl.append(String(decoding: data, as: UTF8.self))
            guard let message = try? JSONDecoder().decode(HostMessage.self, from: data) else {
                return self.note("UNDECODABLE: \(String(decoding: data.prefix(200), as: UTF8.self))")
            }
            switch message {
            case .welcome(let welcome):
                self.welcome = welcome
                self.note("welcome from \(welcome.hostName), multiDevice \(welcome.multiDevice.map(String.init) ?? "nil")")
            case .windowList(let windows, _): self.received(list: windows)
            case .geometry(let geometry): self.received(layout: geometry)
            case .pulled(let id, let ok, let message):
                self.pulled[id] = ok
                self.note("pulled \(id) \(ok)\(message.map { ": \($0)" } ?? "")")
            case .notice(let text):
                self.notices.append(text)
                self.note("notice: \(text)")
            case .goodbye(let farewell):
                self.farewell = farewell
                self.note("goodbye \(farewell)")
            default: break
            }
        }
        connection.onClosed = { [weak self] error in
            self?.isClosed = true
            self?.note("closed\(error.map { " (\($0))" } ?? "")")
        }
        connection.start()
    }

    private func received(list: [WindowInfo]) {
        lists.append(list)
        note("window list: " + list.map { "\($0.id)\($0.onStage ? " here" : "")\($0.elsewhere.map { " on \($0)" } ?? "")" }.joined(separator: ", "))
    }

    private func received(layout geometry: Geometry) {
        let ids = geometry.windows.map(\.id).filter { $0 < 900 }
        if layouts.last != ids { note("layout: \(ids)") }
        layouts.append(ids)
    }

    private func send(_ message: ClientMessage) {
        if let session { session.send(message) } else { raw?.send(message) }
    }

    func pull(_ id: UInt32) throws {
        note("pull \(id)")
        send(.pull(windowID: id, focus: true, screen: screen))
        try waitUntil("\(label) pulled \(id)") { self.pulled[id] != nil }
        guard pulled[id] == true else { throw ScenarioError.failed("\(label) could not pull \(id)") }
    }

    func listWindows() throws {
        let before = lists.count
        send(.listWindows)
        try waitUntil("\(label) window list") { self.lists.count > before }
    }

    func windowList() throws -> [WindowInfo] {
        try listWindows()
        return lists.last ?? []
    }

    func mouse(_ kind: MouseKind, at point: CGPoint) {
        note("mouse \(kind.rawValue) at \(Int(point.x)),\(Int(point.y))")
        send(.mouse(MouseEvent(kind: kind, button: 0, x: point.x, y: point.y, clickCount: 1, flags: 0,
                               dx: 0, dy: 0, pressure: kind == .down ? 1 : 0, time: uptime())))
    }

    func waitForLayout(after count: Int = 0, _ condition: @escaping ([UInt32]) -> Bool) throws {
        try waitUntil("\(label) layout") { self.layouts.count > count && condition(self.layouts.last!) }
    }

    func waitForTaken() throws -> WindowTaken {
        try waitUntil("\(label) told its window was taken") { !self.taken.isEmpty }
        return taken[0]
    }

    func waitForNotice() throws -> String {
        try waitUntil("\(label) notice") { !self.notices.isEmpty }
        return notices[0]
    }

    func waitUntilClosed() throws {
        try waitUntil("\(label) closed") { self.isClosed }
    }

    func close() {
        session?.disconnect()
        raw?.cancel()
    }
}

private enum ScenarioError: Error { case failed(String) }

/// Runs the main run loop, where the sessions' callbacks arrive, until
/// `condition` holds.
private func waitUntil(timeout: Double = 8, _ what: String, _ condition: () -> Bool) throws {
    let deadline = Date().addingTimeInterval(timeout)
    while !condition() {
        guard Date() < deadline else { throw ScenarioError.failed("timed out waiting for \(what)") }
        RunLoop.main.run(until: Date().addingTimeInterval(0.02))
    }
}

/// For Scripts/old-client-test.sh: a new device that takes window 101 from
/// whoever has it on the mock at PAPERBOAT_TAKE_PORT, and keeps it a while.
final class WindowTaker: XCTestCase {
    func testTakeWindow101() throws {
        guard let port = ProcessInfo.processInfo.environment["PAPERBOAT_TAKE_PORT"].flatMap(UInt16.init) else {
            throw XCTSkip("set PAPERBOAT_TAKE_PORT (Scripts/old-client-test.sh)")
        }
        let rig = try Rig(test: "taker")
        defer { rig.finish() }
        let mock = Mock(rig: rig, name: "Mac", port: port, single: false)
        // The device's name (PAPERBOAT_TAKE_NAME), as the other client will show it.
        let name = ProcessInfo.processInfo.environment["PAPERBOAT_TAKE_NAME"] ?? "iPad"
        let ipad = try rig.device(name).connect(to: mock, logFile: ProcessInfo.processInfo.environment["PAPERBOAT_TAKE_LOG"])
        try ipad.pull(101)
        try ipad.waitForLayout { $0.contains(101) }
        // How long the window stays with this device (PAPERBOAT_TAKE_HOLD).
        let hold = ProcessInfo.processInfo.environment["PAPERBOAT_TAKE_HOLD"].flatMap(Double.init) ?? 4
        RunLoop.main.run(until: Date().addingTimeInterval(hold))
    }
}
