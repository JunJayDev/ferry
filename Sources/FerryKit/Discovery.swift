import Foundation
import Network
#if os(macOS)
import SystemConfiguration
#endif

/// Bonjour: a host advertises its session port, a client browses for it.
public enum Discovery {
    public static let serviceType = "_ferry._tcp"

    /// The TXT record carries the device id (to pick the pairing key) and
    /// the `.local` name to connect to, since the pairing port has no
    /// service of its own.
    public static func service(for identity: DeviceIdentity) -> NWListener.Service {
        var txt = NWTXTRecord()
        txt["id"] = identity.id
        txt["name"] = identity.name
        if let address = localHostName { txt["host"] = address }
        return NWListener.Service(name: identity.name, type: serviceType, txtRecord: txt)
    }

    /// This Mac's Bonjour host name, e.g. "Mac-mini.local". An iPhone or
    /// iPad only looks for hosts and has no use for its own.
    public static var localHostName: String? {
        #if os(macOS)
        (SCDynamicStoreCopyLocalHostName(nil) as String?).map { "\($0).local" }
        #else
        nil
        #endif
    }

    /// Host names compare without case or a trailing dot.
    public static func normalized(_ address: String) -> String {
        var address = address.trimmingCharacters(in: .whitespaces).lowercased()
        if address.hasSuffix(".") { address.removeLast() }
        return address
    }
}

/// A Ferry Host seen on the network.
public struct DiscoveredHost: Identifiable, Equatable {
    public var id: String
    public var name: String
    public var address: String

    public init(id: String, name: String, address: String) {
        self.id = id
        self.name = name
        self.address = address
    }

    public init?(txt: NWTXTRecord) {
        guard let id = txt["id"], UUID(uuidString: id) != nil,
              let address = txt["host"], !address.isEmpty else { return nil }
        self.init(id: id, name: txt["name"] ?? address, address: address)
    }
}

/// The session port: TLS with a pre-shared key per paired Mac, advertised
/// over Bonjour. A listener's keys are fixed when it starts, so a new set
/// means a new listener; connections it already accepted carry on.
public final class SessionListener {
    public private(set) var port: UInt16
    private let service: NWListener.Service?
    private let queue: DispatchQueue
    private var listener: NWListener?
    /// What the listener has, or will have once it is up.
    private var keys: [FerrySecurity.PreSharedKey]?
    /// Keys waiting for the previous listener to let go of the port.
    private var pending: [FerrySecurity.PreSharedKey]?

    /// Called on `queue`.
    public var onConnection: ((NWConnection) -> Void)?
    /// Called on `queue` each time a listener is up, with its port.
    public var onReady: ((UInt16) -> Void)?

    /// Port 0 picks a free one, kept across restarts.
    public init(port: UInt16, service: NWListener.Service?, queue: DispatchQueue = .main) {
        self.port = port
        self.service = service
        self.queue = queue
    }

    /// Starts listening, or restarts if `keys` differ. Call on `queue`.
    public func start(keys: [FerrySecurity.PreSharedKey]) {
        guard keys != self.keys else { return }
        self.keys = keys
        guard let old = listener else { return open(keys) }
        let waiting = pending != nil
        pending = keys
        if !waiting { old.cancel() }
    }

    public func stop() {
        keys = nil
        pending = nil
        listener?.cancel()
        listener = nil
    }

    private func open(_ keys: [FerrySecurity.PreSharedKey]) {
        let listener: NWListener
        do {
            listener = try NWListener(using: FerrySecurity.parameters(keys: keys),
                                      on: NWEndpoint.Port(rawValue: port) ?? .any)
        } catch {
            self.keys = nil
            return Log.error("listener: could not open port \(port): \(error)")
        }
        listener.service = service
        listener.stateUpdateHandler = { [weak self, weak listener] state in
            guard let self, let listener, self.listener === listener else { return }
            switch state {
            case .ready:
                if let actual = listener.port?.rawValue { self.port = actual }
                Log.info("listener: port \(self.port), \(keys.count) key(s)")
                self.onReady?(self.port)
            case .waiting(let error):
                // Seen when the system does not let the app use the local
                // network (System Settings, Privacy & Security, Local Network).
                Log.error("listener: waiting, \(error)")
            case .failed(let error):
                Log.error("listener: \(error)")
                // The next start tries again, even with the same keys.
                self.keys = nil
            case .cancelled:
                self.listener = nil
                if let keys = self.pending {
                    self.pending = nil
                    self.open(keys)
                }
            default:
                break
            }
        }
        listener.serviceRegistrationUpdateHandler = { change in
            switch change {
            case .add(let endpoint): Log.info("listener: advertised as \(endpoint)")
            case .remove(let endpoint): Log.info("listener: no longer advertised as \(endpoint)")
            @unknown default: break
            }
        }
        listener.newConnectionHandler = { [weak self] connection in self?.onConnection?(connection) }
        self.listener = listener
        listener.start(queue: queue)
    }
}
