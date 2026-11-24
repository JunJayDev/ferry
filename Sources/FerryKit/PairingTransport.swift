import Foundation
import Network

extension Ferry {
    /// Pairing has its own port next to the session's, without TLS: there is
    /// no shared secret yet.
    public static let pairingPort = defaultPort + 1
}

enum PairingTransport {
    /// Pairing messages are a few hundred bytes; nothing larger is read
    /// from a peer nobody has vouched for.
    static let frameLimit = 16 << 10

    static func parameters() -> NWParameters {
        let parameters = NWParameters(tls: nil, tcp: FerrySecurity.tcpOptions())
        parameters.allowLocalEndpointReuse = true
        return parameters
    }

    static func decode(_ kind: FrameKind, _ data: Data) -> PairingMessage? {
        guard kind == .control else { return nil }
        return try? JSONDecoder().decode(PairingMessage.self, from: data)
    }
}

/// A pairing request waiting for the host's user.
public final class PairingRequest {
    public let clientName: String
    public let code: String
    fileprivate var decide: ((Bool) -> Void)?
    /// Called on the server's queue if the client goes away first.
    public var onCancel: (() -> Void)?

    fileprivate init(clientName: String, code: String) {
        self.clientName = clientName
        self.code = code
    }

    /// Call on the server's queue. Only the first answer counts.
    public func answer(_ accept: Bool) {
        let decide = self.decide
        self.decide = nil
        decide?(accept)
    }
}

/// The host's pairing port. Nothing but the pairing exchange is accepted on
/// it, and only one exchange at a time.
public final class PairingServer {
    /// Longer than the client waits, so the client is the one to give up.
    public static let timeout: TimeInterval = 90

    private let identity: DeviceIdentity
    private let store: PairingStore
    private let queue: DispatchQueue
    private let listener: NWListener
    private var current: FerryConnection?
    private var request: PairingRequest?
    /// Connected, nothing said yet. A client's system tries several routes
    /// to the host at once and keeps one, so a connection is a pairing only
    /// once it speaks.
    private var silent: [FerryConnection] = []
    private static let silentLimit = 8

    /// All called on `queue`.
    public var onReady: ((UInt16) -> Void)?
    public var onRequest: ((PairingRequest) -> Void)?
    public var onPaired: ((PairedDevice) -> Void)?

    /// Port 0 picks a free one.
    public init(identity: DeviceIdentity, store: PairingStore, port: UInt16 = Ferry.pairingPort,
                queue: DispatchQueue = .main) throws {
        self.identity = identity
        self.store = store
        self.queue = queue
        listener = try NWListener(using: PairingTransport.parameters(),
                                  on: NWEndpoint.Port(rawValue: port) ?? .any)
    }

    public func start() {
        listener.stateUpdateHandler = { [weak self] state in
            guard let self else { return }
            switch state {
            case .ready:
                let port = self.listener.port?.rawValue ?? 0
                Log.info("pairing: listening on port \(port)")
                self.onReady?(port)
            case .failed(let error):
                Log.error("pairing: listener \(error)")
            default:
                break
            }
        }
        listener.newConnectionHandler = { [weak self] nw in self?.accept(nw) }
        listener.start(queue: queue)
    }

    public func stop() {
        current?.cancel()
        silent.forEach { $0.cancel() }
        silent.removeAll()
        listener.cancel()
    }

    private func accept(_ nw: NWConnection) {
        guard silent.count < Self.silentLimit else { return nw.cancel() }
        let connection = FerryConnection(nw, queue: queue)
        connection.frameLimit = PairingTransport.frameLimit
        silent.append(connection)
        let responder = PairingResponder(identity: identity, store: store)

        connection.onFrame = { [weak self, weak connection] kind, data in
            guard let self, let connection else { return }
            guard let message = PairingTransport.decode(kind, data) else {
                Log.info("pairing: not a pairing message; closing")
                return connection.cancel()
            }
            if case .identify = message, self.current !== connection {
                // Answered on the side: it is no pairing and keeps none out.
                // The asker hangs up, or the wait for silent ones does.
                return connection.send(PairingMessage.identity(deviceID: self.identity.id, name: self.identity.name))
            }
            if self.current !== connection {
                self.silent.removeAll { $0 === connection }
                guard self.current == nil else {
                    Log.info("pairing: \(nw.endpoint) turned away, another pairing is under way")
                    return connection.cancel()
                }
                Log.info("pairing: request from \(nw.endpoint)")
                self.current = connection
                self.queue.asyncAfter(deadline: .now() + Self.timeout) { [weak self, weak connection] in
                    guard let self, let connection, self.current === connection else { return }
                    Log.info("pairing: timed out")
                    connection.cancel()
                }
            }
            do {
                if let reply = try responder.receive(message) { connection.send(reply) }
            } catch {
                Log.info("pairing: \(error); closing")
                return connection.cancel()
            }
            if let device = responder.paired {
                Log.info("pairing: paired with \(device.name) (\(device.id))")
                connection.cancel()
                self.onPaired?(device)
            } else if let code = responder.code, self.request == nil {
                let request = PairingRequest(clientName: responder.clientName ?? "Mac", code: code)
                request.decide = { [weak connection] accept in
                    guard let connection, let reply = responder.answer(accept: accept) else { return }
                    Log.info("pairing: the user \(accept ? "allowed" : "refused") it")
                    connection.send(reply)
                }
                self.request = request
                // Whoever asks the user must return at once and answer
                // later. This queue also carries the connection's reads,
                // which is how the client leaving is noticed, so nothing may
                // wait on it; a modal alert would.
                self.queue.async {
                    guard request.decide != nil else { return }
                    self.onRequest?(request)
                }
            }
        }
        connection.onClosed = { [weak self, weak connection] _ in
            guard let self, let connection else { return }
            self.silent.removeAll { $0 === connection }
            guard self.current === connection else { return }
            self.current = nil
            if let request = self.request {
                self.request = nil
                if request.decide != nil {
                    request.decide = nil
                    request.onCancel?()
                }
            }
        }
        // Whoever connects and says nothing is not kept for long.
        queue.asyncAfter(deadline: .now() + 10) { [weak self, weak connection] in
            guard let self, let connection, self.silent.contains(where: { $0 === connection }) else { return }
            self.silent.removeAll { $0 === connection }
            connection.cancel()
        }
        connection.start()
    }
}

/// The client's side of one pairing, over the host's pairing port.
public final class PairingClient {
    /// How long the host's user has to compare the numbers.
    public static let timeout: TimeInterval = 60

    public let host: String
    private let initiator: PairingInitiator
    private let connection: FerryConnection
    private let queue: DispatchQueue
    private var finished = false
    /// Set once our last message is sent; the host closes when it has it.
    private var device: PairedDevice?

    /// All called on `queue`. `onCode` comes first, with the number to show
    /// and the host's name; `onFinished` comes once.
    public var onCode: ((String, String) -> Void)?
    public var onFinished: ((Result<PairedDevice, Error>) -> Void)?

    public init(host: String, port: UInt16 = Ferry.pairingPort, identity: DeviceIdentity,
                store: PairingStore, queue: DispatchQueue = .main) {
        self.host = host
        self.queue = queue
        initiator = PairingInitiator(identity: identity, store: store)
        let nw = NWConnection(host: NWEndpoint.Host(host), port: NWEndpoint.Port(rawValue: port) ?? .any,
                              using: PairingTransport.parameters())
        connection = FerryConnection(nw, queue: queue)
        connection.frameLimit = PairingTransport.frameLimit
    }

    public func start(timeout: TimeInterval = PairingClient.timeout) {
        connection.onReady = { [weak self] in
            guard let self else { return }
            self.connection.send(self.initiator.begin())
        }
        connection.onFrame = { [weak self] kind, data in
            guard let self, !self.finished else { return }
            guard let message = PairingTransport.decode(kind, data) else { return self.finish(.failure(PairingError.unexpected)) }
            do {
                let reply = try self.initiator.receive(message)
                if let reply { self.connection.send(reply) }
                if let device = self.initiator.paired {
                    self.device = device
                    // Stored here already; don't wait long for the host to hang up.
                    self.queue.asyncAfter(deadline: .now() + 3) { [weak self] in self?.finish(.success(device)) }
                } else if let code = self.initiator.code {
                    self.onCode?(code, self.initiator.hostName ?? self.host)
                }
            } catch {
                self.finish(.failure(error))
            }
        }
        connection.onClosed = { [weak self] error in
            guard let self else { return }
            if let device = self.device {
                self.finish(.success(device))
            } else {
                self.finish(.failure(error ?? PairingError.interrupted))
            }
        }
        queue.asyncAfter(deadline: .now() + timeout) { [weak self] in
            guard let self, self.device == nil else { return }
            self.finish(.failure(PairingError.timedOut))
        }
        connection.start()
    }

    public func cancel() {
        finished = true
        connection.cancel()
    }

    private func finish(_ result: Result<PairedDevice, Error>) {
        guard !finished else { return }
        finished = true
        connection.cancel()
        onFinished?(result)
    }
}

/// Asks the Mac at an address who it is, on its pairing port. Nothing shows
/// on that Mac. A host from before this question existed hangs up instead.
public final class HostProbe {
    public let host: String
    private let connection: FerryConnection
    private let queue: DispatchQueue
    private var completion: ((DeviceIdentity?) -> Void)?

    public init(host: String, port: UInt16 = Ferry.pairingPort, queue: DispatchQueue = .main) {
        self.host = host
        self.queue = queue
        let nw = NWConnection(host: NWEndpoint.Host(host), port: NWEndpoint.Port(rawValue: port) ?? .any,
                              using: PairingTransport.parameters())
        connection = FerryConnection(nw, queue: queue)
        connection.frameLimit = PairingTransport.frameLimit
    }

    /// `completion` is called once on the queue, with nil when the address
    /// does not answer as a Ferry Host within `timeout`.
    public func start(timeout: TimeInterval = 3, completion: @escaping (DeviceIdentity?) -> Void) {
        self.completion = completion
        connection.onReady = { [weak self] in self?.connection.send(PairingMessage.identify) }
        connection.onFrame = { [weak self] kind, data in
            guard case .identity(let id, let name)? = PairingTransport.decode(kind, data),
                  UUID(uuidString: id) != nil, !name.isEmpty, name.count <= 255 else {
                self?.finish(nil)
                return
            }
            self?.finish(DeviceIdentity(id: id, name: name))
        }
        connection.onClosed = { [weak self] _ in self?.finish(nil) }
        queue.asyncAfter(deadline: .now() + timeout) { [weak self] in self?.finish(nil) }
        connection.start()
    }

    public func cancel() {
        completion = nil
        connection.cancel()
    }

    /// Let go of before it ended: whoever waits is told, not left waiting.
    deinit {
        connection.cancel()
        if let completion {
            queue.async { completion(nil) }
        }
    }

    private func finish(_ identity: DeviceIdentity?) {
        guard let completion else { return }
        self.completion = nil
        connection.cancel()
        completion(identity)
    }
}
