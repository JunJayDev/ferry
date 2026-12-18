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

/// A Paperboat Host seen on the network.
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
    public var port: UInt16 { socket.port }
    public var state: ListeningState { socket.state }
    private let service: NWListener.Service?
    private let socket: ListeningPort
    private var keys: [PaperboatSecurity.PreSharedKey]?

    public var onConnection: ((NWConnection) -> Void)? { didSet { socket.onConnection = onConnection } }
    public var onReady: ((UInt16) -> Void)? { didSet { socket.onReady = onReady } }
    public var onStateChange: ((ListeningState) -> Void)? { didSet { socket.onStateChange = onStateChange } }

    public init(port: UInt16, service: NWListener.Service?, queue: DispatchQueue = .main) {
        socket = ListeningPort(port: port, queue: queue)
        self.service = service
    }

    public func start(keys: [PaperboatSecurity.PreSharedKey]) {
        guard self.keys != keys else { return }
        self.keys = keys
        socket.start { [service] port in
            let listener = try NWListener(using: PaperboatSecurity.parameters(keys: keys),
                                          on: NWEndpoint.Port(rawValue: port) ?? .any)
            listener.service = service
            listener.serviceRegistrationUpdateHandler = { change in
                switch change {
                case .add(let endpoint): Log.info("listener: advertised as \(endpoint)")
                case .remove(let endpoint): Log.info("listener: no longer advertised as \(endpoint)")
                @unknown default: break
                }
            }
            return listener
        }
    }

    public func stop() {
        keys = nil
        socket.stop()
    }
}
