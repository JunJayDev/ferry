import Foundation

extension Paperboat {
    /// The port the iPhone and iPad app listens on, on its own loopback, for
    /// the Mac it is connected to by cable. usbmuxd on the Mac opens
    /// connections to it; nothing on a network can.
    public static let wiredPort: UInt16 = 7422
}

/// A device connected to a Mac by cable reaches that Mac's host as it would
/// over a network: the same TLS sessions and pairing, carried through
/// connections the Mac opens to the device.
///
/// The Mac (`WiredBridge`) keeps a few connections open to the device's
/// `Paperboat.wiredPort`, each starting with `greeting(_:)`: which Mac it is.
/// The device (`WiredLink`) holds them as spares. When one of its own
/// connections to the Mac starts, it takes a spare, sends one `Kind` byte
/// (which of the host's two ports), and from then on the spare carries that
/// connection's bytes both ways; the Mac joins it to the port named and
/// opens another spare.
public enum Wired {
    public static let label = "paperboat-wired-v1"
    /// A greeting longer than this is not one.
    public static let greetingLimit = 2048

    /// The first byte the device sends on a spare.
    public enum Kind: UInt8 {
        case session = 0x53 // S
        case pairing = 0x50 // P
    }

    /// Which Mac is at the other end of the cable.
    public struct Greeting: Codable, Equatable {
        public var id: String
        public var name: String

        public init(id: String, name: String) {
            self.id = id
            self.name = name
        }
    }

    /// `paperboat-wired-v1 {"id":…,"name":…}` and a line feed.
    public static func greeting(_ greeting: Greeting) -> Data {
        var data = Data((label + " ").utf8)
        data += (try? JSONEncoder().encode(greeting)) ?? Data("{}".utf8)
        data.append(0x0A)
        return data
    }

    /// The greeting in `data`, which holds at least its line feed; nil when
    /// it is not one.
    public static func greeting(from data: Data) -> Greeting? {
        guard let end = data.firstIndex(of: 0x0A) else { return nil }
        let line = data[data.startIndex..<end]
        let prefix = Data((label + " ").utf8)
        guard line.starts(with: prefix) else { return nil }
        guard let greeting = try? JSONDecoder().decode(Greeting.self, from: line.dropFirst(prefix.count)),
              UUID(uuidString: greeting.id) != nil, !greeting.name.isEmpty else { return nil }
        return greeting
    }
}
