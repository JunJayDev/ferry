import Foundation
import Network
import PaperboatKit

/// The Mac this iPhone or iPad is connected to by cable, while the host there
/// reaches the app (`Wired`, `WiredBridge`). The Mac's connections arrive at
/// `Paperboat.wiredPort` on this device's loopback and wait as spares; the
/// app's own connections to that Mac go to `address` at `sessionPort` or
/// `pairingPort`, two relays on the loopback that each take a spare and
/// copy bytes through it. TLS and pairing run end to end as over a network.
/// Main queue.
public final class WiredLink {
    /// What the app calls a Mac reached by cable: this device's own IPv6
    /// loopback, where the relays listen, and which no Mac on a network can
    /// have. Only one Mac at a time can be at the other end of a cable.
    public static let address = "::1"

    /// The Mac at the other end of the cable, with `address`.
    public private(set) var host: DiscoveredHost?
    public var onChange: (() -> Void)?
    /// Nil until the relay listens.
    public var sessionPort: UInt16? { relayPort(.session) }
    public var pairingPort: UInt16? { relayPort(.pairing) }

    private let port: UInt16
    private var listener: NWListener?
    private var relays: [Wired.Kind: NWListener] = [:]
    private var spares: [Spare] = []
    private var joined: [Spare] = []
    private var running = false
    private var restart: DispatchWorkItem?
    /// Spares come and go as they are used; a Mac is gone only once none
    /// has come back for a moment.
    private var leaving: DispatchWorkItem?

    public init(port: UInt16 = Paperboat.wiredPort) {
        self.port = port
    }

    public func start() {
        guard !running else { return }
        running = true
        open()
    }

    public func stop() {
        running = false
        restart?.cancel()
        restart = nil
        close()
        leaving?.cancel()
        leaving = nil
        if host != nil {
            host = nil
            onChange?()
        }
    }

    /// After the app comes back from the background, where the system may
    /// have closed its listeners.
    public func check() {
        guard running else { return }
        let listeners = [listener].compactMap { $0 } + Array(relays.values)
        if listeners.count < 3 || listeners.contains(where: { $0.state != .ready }) { reopen() }
    }

    private func open() {
        do {
            let parameters = Self.parameters()
            parameters.requiredLocalEndpoint = .hostPort(host: .ipv4(.loopback), port: NWEndpoint.Port(rawValue: port)!)
            parameters.allowLocalEndpointReuse = true
            let listener = try NWListener(using: parameters)
            listener.newConnectionHandler = { [weak self] connection in self?.accept(connection) }
            listener.stateUpdateHandler = { [weak self, weak listener] state in
                guard let self, let listener, self.listener === listener else { return }
                if case .failed(let error) = state {
                    Log.error("wired: cannot listen on port \(self.port): \(error)")
                    self.reopen()
                }
            }
            listener.start(queue: .main)
            self.listener = listener
            for kind in [Wired.Kind.session, .pairing] {
                let parameters = Self.parameters()
                // The loopback only: nothing from a network reaches it.
                parameters.requiredInterfaceType = .loopback
                let relay = try NWListener(using: parameters, on: .any)
                relay.newConnectionHandler = { [weak self] connection in self?.relay(connection, kind) }
                relay.stateUpdateHandler = { [weak self, weak relay] state in
                    guard let self, let relay, self.relays[kind] === relay else { return }
                    if case .failed(let error) = state {
                        Log.error("wired: relay failed: \(error)")
                        self.reopen()
                    }
                }
                relay.start(queue: .main)
                relays[kind] = relay
            }
        } catch {
            Log.error("wired: cannot listen: \(error)")
            reopen()
        }
    }

    private func close() {
        listener?.cancel()
        listener = nil
        relays.values.forEach { $0.cancel() }
        relays = [:]
        (spares + joined).forEach { $0.connection.cancel() }
        spares = []
        joined = []
        queued.forEach { $0.deadline.cancel(); $0.connection.cancel() }
        queued = []
    }

    private func reopen() {
        guard running, restart == nil else { return }
        close()
        let item = DispatchWorkItem { [weak self] in
            guard let self else { return }
            self.restart = nil
            if self.running { self.open() }
        }
        restart = item
        DispatchQueue.main.asyncAfter(deadline: .now() + 3, execute: item)
    }

    private func relayPort(_ kind: Wired.Kind) -> UInt16? {
        guard let relay = relays[kind], relay.state == .ready, let port = relay.port?.rawValue, port != 0 else { return nil }
        return port
    }

    private static func parameters() -> NWParameters {
        let tcp = NWProtocolTCP.Options()
        tcp.noDelay = true
        return NWParameters(tls: nil, tcp: tcp)
    }

    // MARK: The Mac's connections

    private final class Spare {
        let connection: NWConnection
        var greeting: Wired.Greeting?
        var splice: ConnectionSplice?

        init(_ connection: NWConnection) {
            self.connection = connection
        }
    }

    private func accept(_ connection: NWConnection) {
        let spare = Spare(connection)
        connection.stateUpdateHandler = { [weak self, weak spare] state in
            guard let self, let spare else { return }
            switch state {
            case .failed, .cancelled: self.drop(spare)
            default: break
            }
        }
        connection.start(queue: .main)
        readGreeting(spare, Data())
    }

    private func readGreeting(_ spare: Spare, _ before: Data) {
        spare.connection.receive(minimumIncompleteLength: 1, maximumLength: Wired.greetingLimit) { [weak self] data, _, complete, error in
            guard let self else { return }
            let buffer = before + (data ?? Data())
            if buffer.contains(0x0A) {
                // The Mac says nothing more until the spare is taken.
                guard buffer.last == 0x0A, let greeting = Wired.greeting(from: buffer) else {
                    Log.error("wired: a connection to port \(self.port) that is not a Mac's")
                    return spare.connection.cancel()
                }
                spare.greeting = greeting
                self.spares.append(spare)
                self.watch(spare)
                self.update()
                if !self.queued.isEmpty {
                    let next = self.queued.removeFirst()
                    next.deadline.cancel()
                    self.relay(next.connection, next.kind)
                }
            } else if error != nil || complete || buffer.count > Wired.greetingLimit {
                spare.connection.cancel()
            } else {
                self.readGreeting(spare, buffer)
            }
        }
    }

    /// A receive stays out on every spare: while it waits, anything that
    /// comes is its end; once taken, what comes is the Mac's side of the
    /// connection it carries.
    private func watch(_ spare: Spare) {
        spare.connection.receive(minimumIncompleteLength: 1, maximumLength: ConnectionSplice.chunk) { data, _, complete, error in
            if let splice = spare.splice {
                splice.deliver(from: spare.connection, data, complete, error)
            } else {
                spare.connection.cancel()
            }
        }
    }

    private func drop(_ spare: Spare) {
        spare.splice?.end()
        spares.removeAll { $0 === spare }
        joined.removeAll { $0 === spare }
        update()
    }

    // MARK: The app's connections

    /// The app's connections that came while no spare was there, oldest
    /// first: the Mac opens another as soon as one is taken.
    private var queued: [(connection: NWConnection, kind: Wired.Kind, deadline: DispatchWorkItem)] = []

    private func relay(_ connection: NWConnection, _ kind: Wired.Kind) {
        guard !spares.isEmpty else {
            let deadline = DispatchWorkItem { [weak self, weak connection] in
                guard let self, let connection else { return }
                self.queued.removeAll { $0.connection === connection }
                Log.info("wired: no connection from the Mac to carry one of this device's")
                connection.cancel()
            }
            queued.append((connection, kind, deadline))
            DispatchQueue.main.asyncAfter(deadline: .now() + 5, execute: deadline)
            return
        }
        let spare = spares.removeFirst()
        joined.append(spare)
        connection.start(queue: .main)
        let splice = ConnectionSplice(connection, spare.connection)
        spare.splice = splice
        spare.connection.send(content: Data([kind.rawValue]), completion: .contentProcessed { error in
            if error != nil { splice.end() }
        })
        splice.pump(from: connection)
        update()
    }

    private func update() {
        let greeting = (joined + spares).last { $0.greeting != nil }?.greeting
        if let greeting {
            leaving?.cancel()
            leaving = nil
            let mac = DiscoveredHost(id: greeting.id, name: greeting.name, address: Self.address)
            if mac != host {
                Log.info("wired: \(mac.name) connected by cable")
                host = mac
                onChange?()
            }
        } else if host != nil, leaving == nil {
            let item = DispatchWorkItem { [weak self] in
                guard let self else { return }
                self.leaving = nil
                guard self.spares.isEmpty, self.joined.isEmpty, let mac = self.host else { return }
                Log.info("wired: \(mac.name) no longer connected by cable")
                self.host = nil
                self.onChange?()
            }
            leaving = item
            DispatchQueue.main.asyncAfter(deadline: .now() + 3, execute: item)
        }
    }
}

/// Copies bytes both ways between two connections until either ends, then
/// closes both. Each side's next receive waits until what it gave is sent.
/// On the connections' queue.
final class ConnectionSplice {
    static let chunk = 1 << 16
    private let a: NWConnection
    private let b: NWConnection
    private var ended = false

    init(_ a: NWConnection, _ b: NWConnection) {
        self.a = a
        self.b = b
    }

    /// Starts copying what `from` receives. A side with a receive already
    /// out passes its result to `deliver` instead.
    func pump(from: NWConnection) {
        guard !ended else { return }
        from.receive(minimumIncompleteLength: 1, maximumLength: Self.chunk) { [self] data, _, complete, error in
            deliver(from: from, data, complete, error)
        }
    }

    func deliver(from: NWConnection, _ data: Data?, _ complete: Bool, _ error: NWError?) {
        guard !ended else { return }
        guard error == nil else { return end() }
        let to = from === a ? b : a
        guard let data, !data.isEmpty else { return complete ? close(to) : pump(from: from) }
        to.send(content: data, completion: .contentProcessed { [self] error in
            if error != nil { return end() }
            if complete { close(to) } else { pump(from: from) }
        })
    }

    /// One side is done: the other is told, and the connection it carried
    /// is over.
    private func close(_ to: NWConnection) {
        to.send(content: nil, contentContext: .finalMessage, isComplete: true, completion: .contentProcessed { [self] _ in end() })
    }

    func end() {
        guard !ended else { return }
        ended = true
        a.cancel()
        b.cancel()
    }
}
