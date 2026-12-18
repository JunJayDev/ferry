import CryptoKit
import Foundation
#if canImport(UIKit)
import UIKit
#endif

/// Who this installation is to the Macs it pairs with.
public struct DeviceIdentity: Codable, Equatable {
    public var id: String
    public var name: String

    public init(id: String, name: String) {
        self.id = id
        self.name = name
    }

    /// What this device calls itself: the computer's name on a Mac. iOS
    /// gives an app only the kind of device ("iPhone").
    public static var localName: String {
        #if os(macOS)
        Host.current().localizedName ?? "Mac"
        #elseif canImport(UIKit)
        UIDevice.current.name
        #else
        "Paperboat"
        #endif
    }

    /// Created on first use and kept in `identity.json`; the name follows
    /// the device's name.
    public static func current(in directory: URL = PaperboatPaths.support,
                               name: String = DeviceIdentity.localName) -> DeviceIdentity {
        let url = directory.appendingPathComponent("identity.json")
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        func stored() -> DeviceIdentity? {
            guard let data = try? Data(contentsOf: url),
                  let identity = try? JSONDecoder().decode(DeviceIdentity.self, from: data),
                  UUID(uuidString: identity.id) != nil else { return nil }
            return identity
        }
        if var identity = stored() {
            if identity.name != name {
                identity.name = name
                try? encoder.encode(identity).write(to: url, options: .atomic)
            }
            return identity
        }
        // Host and client share the file; whichever starts first sets the id.
        let fresh = DeviceIdentity(id: UUID().uuidString, name: name)
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        if (try? encoder.encode(fresh).write(to: url, options: .withoutOverwriting)) == nil, let other = stored() {
            return other
        }
        return fresh
    }
}

/// A Mac this one has paired with, and the key the two share.
public struct PairedDevice: Codable, Equatable, Identifiable {
    public var id: String
    public var name: String
    /// 32 bytes, known only to the two Macs.
    public var key: Data
    public var added: Date

    public init(id: String, name: String, key: Data, added: Date = Date()) {
        self.id = id
        self.name = name
        self.key = key
        self.added = added
    }
}

/// The Macs this device has paired with. On a Mac, one file per paired Mac,
/// readable only by this user; on an iPhone or iPad, the keychain.
public struct PairingStore {
    private enum Place {
        case files(URL)
        case keychain(service: String)
    }
    private let place: Place

    /// Where the files are. Unused when the keys are in the keychain.
    public let directory: URL

    public init(directory: URL) {
        self.directory = directory
        place = .files(directory)
    }

    /// The keys go into this device's keychain, under `service`. They stay
    /// on the device: not in backups to another one, not in iCloud Keychain.
    public init(keychainService service: String) {
        directory = PaperboatPaths.support.appendingPathComponent("paired")
        place = .keychain(service: service)
    }

    /// The usual place for the platform.
    public init() {
        #if os(macOS)
        self.init(directory: PaperboatPaths.support.appendingPathComponent("paired"))
        #else
        // The name of a keychain item, seen by no one, and kept as it was
        // when the bundle identifiers changed (Support/Release.conf): the
        // keychain already keeps each app's items apart, and another name
        // would lose the pairings a phone has already made.
        self.init(keychainService: "dev.ferry.paired")
        #endif
    }

    public func all() -> [PairedDevice] {
        let stored: [Data]
        switch place {
        case .files(let directory):
            let files = (try? FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil)) ?? []
            stored = files.filter { $0.pathExtension == "json" }.compactMap { try? Data(contentsOf: $0) }
        case .keychain(let service):
            stored = Keychain.all(service: service)
        }
        return stored.compactMap { try? Self.decoder.decode(PairedDevice.self, from: $0) }
            .sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
    }

    public func device(id: String) -> PairedDevice? {
        guard UUID(uuidString: id) != nil else { return nil }
        let data: Data?
        switch place {
        case .files: data = file(for: id).flatMap { try? Data(contentsOf: $0) }
        case .keychain(let service): data = Keychain.get(service: service, account: id)
        }
        return data.flatMap { try? Self.decoder.decode(PairedDevice.self, from: $0) }
    }

    /// Replaces an earlier pairing with the same Mac.
    public func add(_ device: PairedDevice) throws {
        guard UUID(uuidString: device.id) != nil, device.key.count == 32 else { throw PairingError.invalidDevice }
        let data = try Self.encoder.encode(device)
        switch place {
        case .files(let directory):
            guard let url = file(for: device.id) else { throw PairingError.invalidDevice }
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true,
                                                    attributes: [.posixPermissions: 0o700])
            try data.write(to: url, options: .atomic)
            try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
        case .keychain(let service):
            guard Keychain.set(data, service: service, account: device.id) else { throw PairingError.storeFailed }
        }
    }

    public func remove(id: String) throws {
        guard UUID(uuidString: id) != nil else { throw PairingError.invalidDevice }
        switch place {
        case .files:
            guard let url = file(for: id) else { throw PairingError.invalidDevice }
            try FileManager.default.removeItem(at: url)
        case .keychain(let service):
            guard Keychain.remove(service: service, account: id) else { throw PairingError.storeFailed }
        }
    }

    /// Ids come from the other Mac; only a UUID may become a file name.
    private func file(for id: String) -> URL? {
        guard UUID(uuidString: id) != nil else { return nil }
        return directory.appendingPathComponent("\(id).json")
    }

    private static let encoder: JSONEncoder = {
        let e = JSONEncoder()
        e.outputFormatting = [.prettyPrinted, .sortedKeys]
        e.dateEncodingStrategy = .iso8601
        return e
    }()

    private static let decoder: JSONDecoder = {
        let d = JSONDecoder()
        d.dateDecodingStrategy = .iso8601
        return d
    }()
}

/// Generic passwords in the keychain, one per account under a service.
enum Keychain {
    private static func query(_ service: String, _ account: String?) -> [CFString: Any] {
        var query: [CFString: Any] = [kSecClass: kSecClassGenericPassword, kSecAttrService: service]
        if let account { query[kSecAttrAccount] = account }
        return query
    }

    static func get(service: String, account: String) -> Data? {
        var query = query(service, account)
        query[kSecReturnData] = true
        query[kSecMatchLimit] = kSecMatchLimitOne
        var result: CFTypeRef?
        guard SecItemCopyMatching(query as CFDictionary, &result) == errSecSuccess else { return nil }
        return result as? Data
    }

    static func all(service: String) -> [Data] {
        var query = query(service, nil)
        query[kSecReturnData] = true
        query[kSecMatchLimit] = kSecMatchLimitAll
        var result: CFTypeRef?
        guard SecItemCopyMatching(query as CFDictionary, &result) == errSecSuccess else { return [] }
        return result as? [Data] ?? []
    }

    static func set(_ data: Data, service: String, account: String) -> Bool {
        SecItemDelete(query(service, account) as CFDictionary)
        var item = query(service, account)
        item[kSecValueData] = data
        item[kSecAttrAccessible] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
        return SecItemAdd(item as CFDictionary, nil) == errSecSuccess
    }

    static func remove(service: String, account: String) -> Bool {
        let status = SecItemDelete(query(service, account) as CFDictionary)
        return status == errSecSuccess || status == errSecItemNotFound
    }
}

// MARK: - Protocol

/// The pairing exchange, in the order the messages are sent.
public enum PairingMessage: Codable, Equatable {
    /// Client → host. `commitment` is SHA-256(client public key ‖ nonce): the
    /// client's key is fixed before it sees the host's, so nobody in the
    /// middle can pick a key that makes the two codes match.
    case begin(deviceID: String, name: String, commitment: Data)
    /// Host → client.
    case hostKey(deviceID: String, name: String, publicKey: Data)
    /// Client → host: opens the commitment.
    case reveal(publicKey: Data, nonce: Data)
    /// Host → client once its user has decided. `confirm` proves the host
    /// derived the same key.
    case result(accepted: Bool, confirm: Data?)
    /// Client → host.
    case done(confirm: Data)
    /// Client → host, on its own: which Mac is at this address? Nothing is
    /// asked of the host's user. A client that reaches a host by a name it
    /// has not used before (its name on another network, a typed address)
    /// learns from the answer which pairing key is this host's.
    case identify
    /// Host → client: no more than Bonjour tells everyone on the network.
    case identity(deviceID: String, name: String)
}

public enum PairingError: Error, Equatable {
    /// A message out of order, or one that does not belong here.
    case unexpected
    case invalidDevice
    /// The key could not be put away or taken out.
    case storeFailed
    case invalidKey
    case commitmentMismatch
    case confirmationMismatch
    /// The host's user said no.
    case refused
    case timedOut
    /// The connection ended before the exchange did.
    case interrupted
}

public enum PairingCode {
    /// "123456" → "123 456", easier to compare at a glance.
    public static func display(_ code: String) -> String {
        guard code.count == 6 else { return code }
        return "\(code.prefix(3)) \(code.suffix(3))"
    }
}

/// What both sides derive from the key agreement.
struct PairingSecrets {
    let code: String
    let key: SymmetricKey

    init(privateKey: Curve25519.KeyAgreement.PrivateKey, peerKey: Data,
         clientID: String, hostID: String, clientKey: Data, hostKey: Data) throws {
        guard let peer = try? Curve25519.KeyAgreement.PublicKey(rawRepresentation: peerKey),
              let shared = try? privateKey.sharedSecretFromKeyAgreement(with: peer) else {
            throw PairingError.invalidKey
        }
        // Both ids and both keys: a code or key made for one pair of Macs
        // means nothing for another.
        var transcript = ByteWriter()
        transcript.bytes(Data("ferry-pairing-v1".utf8))
        for field in [Data(clientID.utf8), Data(hostID.utf8), clientKey, hostKey] {
            transcript.u16(UInt16(field.count))
            transcript.bytes(field)
        }
        func derive(_ label: String, _ count: Int) -> SymmetricKey {
            shared.hkdfDerivedSymmetricKey(using: SHA256.self, salt: Data(),
                                           sharedInfo: Data(label.utf8) + transcript.data, outputByteCount: count)
        }
        let number = derive("code", 8).withUnsafeBytes { UInt64(bigEndian: $0.loadUnaligned(as: UInt64.self)) }
        code = String(format: "%06llu", number % 1_000_000)
        key = derive("key", 32)
    }

    func confirm(_ role: String) -> Data {
        Data(HMAC<SHA256>.authenticationCode(for: Data(role.utf8), using: key))
    }

    func verify(_ confirm: Data, _ role: String) -> Bool {
        HMAC<SHA256>.isValidAuthenticationCode(confirm, authenticating: Data(role.utf8), using: key)
    }

    var keyData: Data { key.withUnsafeBytes { Data($0) } }
}

private func validDevice(_ id: String, _ name: String) -> Bool {
    UUID(uuidString: id) != nil && !name.isEmpty && name.count <= 255
}

/// The client's side. Send `begin()`, then pass every message from the host
/// to `receive` and send back what it returns. Once `code` is set, show it;
/// once `paired` is set, the host is stored and the exchange is over.
public final class PairingInitiator {
    public let identity: DeviceIdentity
    private let store: PairingStore
    private let privateKey = Curve25519.KeyAgreement.PrivateKey()
    private let nonce = SymmetricKey(size: .bits256).withUnsafeBytes { Data($0) }
    private enum Stage { case idle, begun, revealed(hostID: String, PairingSecrets), over }
    private var stage = Stage.idle

    public private(set) var hostName: String?
    public private(set) var code: String?
    public private(set) var paired: PairedDevice?

    public init(identity: DeviceIdentity, store: PairingStore) {
        self.identity = identity
        self.store = store
    }

    private var publicKey: Data { privateKey.publicKey.rawRepresentation }

    public func begin() -> PairingMessage {
        stage = .begun
        return .begin(deviceID: identity.id, name: identity.name,
                      commitment: Data(SHA256.hash(data: publicKey + nonce)))
    }

    public func receive(_ message: PairingMessage) throws -> PairingMessage? {
        switch (stage, message) {
        case (.begun, .hostKey(let id, let name, let hostKey)):
            stage = .over
            guard validDevice(id, name) else { throw PairingError.invalidDevice }
            let secrets = try PairingSecrets(privateKey: privateKey, peerKey: hostKey, clientID: identity.id,
                                             hostID: id, clientKey: publicKey, hostKey: hostKey)
            hostName = name
            code = secrets.code
            stage = .revealed(hostID: id, secrets)
            return .reveal(publicKey: publicKey, nonce: nonce)
        case (.revealed(let hostID, let secrets), .result(let accepted, let confirm)):
            stage = .over
            guard accepted else { throw PairingError.refused }
            guard let confirm, secrets.verify(confirm, "host") else { throw PairingError.confirmationMismatch }
            let device = PairedDevice(id: hostID, name: hostName ?? "Mac", key: secrets.keyData)
            try store.add(device)
            paired = device
            return .done(confirm: secrets.confirm("client"))
        default:
            stage = .over
            throw PairingError.unexpected
        }
    }
}

/// The host's side. Pass every message from the client to `receive` and send
/// back what it returns. Once `code` is set, ask the user and send what
/// `answer` returns; once `paired` is set, the client is stored.
public final class PairingResponder {
    public let identity: DeviceIdentity
    private let store: PairingStore
    private let privateKey = Curve25519.KeyAgreement.PrivateKey()
    private enum Stage {
        case idle
        case keySent(clientID: String, commitment: Data)
        case asking(clientID: String, PairingSecrets)
        case accepted(clientID: String, PairingSecrets)
        case over
    }
    private var stage = Stage.idle

    public private(set) var clientName: String?
    public private(set) var code: String?
    public private(set) var paired: PairedDevice?

    public init(identity: DeviceIdentity, store: PairingStore) {
        self.identity = identity
        self.store = store
    }

    private var publicKey: Data { privateKey.publicKey.rawRepresentation }

    public func receive(_ message: PairingMessage) throws -> PairingMessage? {
        switch (stage, message) {
        case (.idle, .begin(let id, let name, let commitment)):
            stage = .over
            guard validDevice(id, name) else { throw PairingError.invalidDevice }
            guard commitment.count == SHA256.byteCount else { throw PairingError.invalidKey }
            clientName = name
            stage = .keySent(clientID: id, commitment: commitment)
            return .hostKey(deviceID: identity.id, name: identity.name, publicKey: publicKey)
        case (.keySent(let clientID, let commitment), .reveal(let clientKey, let nonce)):
            stage = .over
            guard nonce.count == 32, Data(SHA256.hash(data: clientKey + nonce)) == commitment else {
                throw PairingError.commitmentMismatch
            }
            let secrets = try PairingSecrets(privateKey: privateKey, peerKey: clientKey, clientID: clientID,
                                             hostID: identity.id, clientKey: clientKey, hostKey: publicKey)
            code = secrets.code
            stage = .asking(clientID: clientID, secrets)
            return nil
        case (.accepted(let clientID, let secrets), .done(let confirm)):
            stage = .over
            guard secrets.verify(confirm, "client") else { throw PairingError.confirmationMismatch }
            let device = PairedDevice(id: clientID, name: clientName ?? "Mac", key: secrets.keyData)
            try store.add(device)
            paired = device
            return nil
        default:
            stage = .over
            throw PairingError.unexpected
        }
    }

    /// The user's decision, once `code` has been shown. Nil when nothing is
    /// waiting for one.
    public func answer(accept: Bool) -> PairingMessage? {
        guard case .asking(let clientID, let secrets) = stage else { return nil }
        stage = accept ? .accepted(clientID: clientID, secrets) : .over
        return .result(accepted: accept, confirm: accept ? secrets.confirm("host") : nil)
    }
}
