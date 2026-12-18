import CryptoKit
import Foundation
import Network

/// Tells a host which of its keys a connection was made with.
///
/// The TLS handshake proves that the client holds one of the host's keys,
/// but Network.framework does not say which. A host serving several devices
/// needs to know: the same device coming back replaces its own earlier
/// connection, and no other device's. Both ends of one TLS connection can
/// export the same secret, which nobody else can (RFC 5705); the client
/// sends its key applied to that secret in its hello (`Hello.proof`), and
/// the host finds the key that gives the same. Being made from this one
/// connection's secret, a proof is worth nothing on any other.
public enum DeviceProof {
    private static let label = "EXPORTER-ferry-device-proof"

    /// The secret this connection's two ends share. Nil before the
    /// handshake is done.
    static func exported(_ nw: NWConnection) -> Data? {
        guard let metadata = nw.metadata(definition: NWProtocolTLS.definition) as? NWProtocolTLS.Metadata else { return nil }
        let secret = label.withCString {
            sec_protocol_metadata_create_secret(metadata.securityProtocolMetadata, label.utf8.count, $0, 32)
        }
        return secret.map { Data($0 as DispatchData) }
    }

    /// The client's side, once `nw` is ready.
    public static func make(with key: PaperboatSecurity.PreSharedKey, on nw: NWConnection) -> String? {
        exported(nw).map { code(key, $0).base64EncodedString() }
    }

    /// The host's side: the one of `keys` that `proof` was made with on
    /// `nw`, if any.
    public static func key(proving proof: String?, on nw: NWConnection,
                           among keys: [PaperboatSecurity.PreSharedKey]) -> PaperboatSecurity.PreSharedKey? {
        guard let proof, let data = Data(base64Encoded: proof), let secret = exported(nw) else { return nil }
        return key(proving: data, secret: secret, among: keys)
    }

    static func key(proving proof: Data, secret: Data,
                    among keys: [PaperboatSecurity.PreSharedKey]) -> PaperboatSecurity.PreSharedKey? {
        keys.first { key in
            HMAC<SHA256>.isValidAuthenticationCode(proof, authenticating: message(key, secret),
                                                   using: SymmetricKey(data: key.secret))
        }
    }

    static func code(_ key: PaperboatSecurity.PreSharedKey, _ secret: Data) -> Data {
        Data(HMAC<SHA256>.authenticationCode(for: message(key, secret), using: SymmetricKey(data: key.secret)))
    }

    /// The identity goes in too: one secret under two names gives two proofs.
    private static func message(_ key: PaperboatSecurity.PreSharedKey, _ secret: Data) -> Data {
        Data(key.identity.utf8) + Data([0]) + secret
    }
}
