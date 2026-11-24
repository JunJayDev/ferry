import Foundation

/// Whether this device is on a Tailscale network right now, told from its
/// network interfaces. An iPhone or iPad cannot ask Tailscale itself: there
/// is no command line tool to run, and one app cannot see into another. But
/// while Tailscale is connected the device has an address in the range
/// Tailscale hands out (100.64.0.0/10, or fd7a:115c:a1e0::/48), on a tunnel
/// interface, and that can be seen.
public enum TailscaleLink {
    /// This device's address on the Tailscale network, or nil when Tailscale
    /// is not connected (or not installed: the two look the same from here).
    public static var address: String? {
        var first: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&first) == 0, let first else { return nil }
        defer { freeifaddrs(first) }
        var found: String?
        var cursor: UnsafeMutablePointer<ifaddrs>? = first
        while let entry = cursor {
            defer { cursor = entry.pointee.ifa_next }
            guard let raw = entry.pointee.ifa_addr, entry.pointee.ifa_flags & UInt32(IFF_UP) != 0,
                  String(cString: entry.pointee.ifa_name).hasPrefix("utun") else { continue }
            switch Int32(raw.pointee.sa_family) {
            case AF_INET:
                let bytes = raw.withMemoryRebound(to: sockaddr_in.self, capacity: 1) {
                    withUnsafeBytes(of: $0.pointee.sin_addr) { Array($0) }
                }
                if isTailscale(ipv4: bytes) { return bytes.map(String.init).joined(separator: ".") }
            case AF_INET6:
                let bytes = raw.withMemoryRebound(to: sockaddr_in6.self, capacity: 1) {
                    withUnsafeBytes(of: $0.pointee.sin6_addr) { Array($0) }
                }
                if isTailscale(ipv6: bytes), found == nil {
                    found = stride(from: 0, to: 16, by: 2)
                        .map { String(format: "%x", Int(bytes[$0]) << 8 | Int(bytes[$0 + 1])) }
                        .joined(separator: ":")
                }
            default:
                break
            }
        }
        return found
    }

    public static var isUp: Bool { address != nil }

    /// 100.64.0.0/10, the range carriers use for shared addresses and that
    /// Tailscale takes its addresses from.
    static func isTailscale(ipv4 bytes: [UInt8]) -> Bool {
        bytes.count == 4 && bytes[0] == 100 && bytes[1] & 0xC0 == 64
    }

    /// fd7a:115c:a1e0::/48, Tailscale's own.
    static func isTailscale(ipv6 bytes: [UInt8]) -> Bool {
        bytes.count == 16 && Array(bytes.prefix(6)) == [0xFD, 0x7A, 0x11, 0x5C, 0xA1, 0xE0]
    }

    /// Whether `address` is one Tailscale gave out: a name under its domain,
    /// or a number from its ranges.
    public static func owns(_ address: String) -> Bool {
        let lower = address.lowercased()
        if lower.hasSuffix(".ts.net") || lower.hasSuffix(".ts.net.") { return true }
        let parts = lower.split(separator: ".").compactMap { UInt8($0) }
        if parts.count == 4, lower.split(separator: ".").count == 4 { return isTailscale(ipv4: parts) }
        return lower.hasPrefix("fd7a:115c:a1e0:")
    }

    /// Other names worth trying for a Mac known as `address` on the local
    /// network: on a Tailscale network with names switched on, a machine
    /// answers to its own name without the ".local".
    public static func guesses(from address: String) -> [String] {
        let lower = address.lowercased()
        guard lower.hasSuffix(".local"), lower.count > 6 else { return [] }
        return [String(lower.dropLast(6))]
    }
}
