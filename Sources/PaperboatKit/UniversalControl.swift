import Foundation
#if os(macOS)
import ColorSync
import CoreGraphics
#endif

/// How Universal Control has the Macs' displays arranged, read from its own
/// settings.
///
/// `defaults -currentHost read com.apple.universalcontrol Configuration` is a
/// binary property list (`vers`, `head`, `heap`, `refs`). Somewhere in its
/// heap are 8-element lists, one per pair of displays that ever touched:
/// `[ms since 2001, side code, device A, display A, device B, display B,
/// offset A, offset B]`, the devices and displays as UUID strings, the
/// displays the same as `CGDisplayCreateUUIDFromDisplayID` gives on each
/// Mac. The same pair appears several times; the newest says how it is now.
/// The record is the same on both Macs (it goes through iCloud).
///
/// Side codes, as far as they are known: 0 means B is above A (the owner's
/// Mac mini, A, sits below the MacBook's external display, B, in Displays,
/// 2026-11-26). 1 and 3 occur too, with other arrangements, but nobody has
/// matched them to a side yet, so they are reported as unknown and Paperboat
/// learns the side from the pointer instead (`CrossingMatcher`). The offsets
/// (32767 for most, 31259 in the owner's) are not understood either.
public enum UniversalControl {
    public struct Link: Equatable {
        /// Milliseconds since 2001-01-01.
        public var time: Int
        public var code: Int
        public var deviceA: String
        public var displayA: String
        public var deviceB: String
        public var displayB: String
        public var offsetA: Int
        public var offsetB: Int

        public init(time: Int, code: Int, deviceA: String, displayA: String, deviceB: String, displayB: String,
                    offsetA: Int, offsetB: Int) {
            self.time = time
            self.code = code
            self.deviceA = deviceA
            self.displayA = displayA
            self.deviceB = deviceB
            self.displayB = displayB
            self.offsetA = offsetA
            self.offsetB = offsetB
        }

        /// The edge of display A that faces display B, when the code is one
        /// whose meaning is known.
        public var edgeOfA: ScreenEdge? {
            switch code {
            case 0: .top
            default: nil
            }
        }
    }

    /// Where one of this Mac's displays meets one of the other Mac's.
    public struct Facing: Equatable {
        public var ownDisplay: String
        public var otherDisplay: String
        /// The edge of the own display that faces the other Mac; nil when
        /// Universal Control's code for it is not known yet.
        public var edge: ScreenEdge?
        public var code: Int
        /// Whether this Mac's display is A in the record.
        public var ownIsA: Bool
    }

    /// Every link in the Configuration data.
    public static func links(configuration data: Data) -> [Link] {
        guard let root = try? PropertyListSerialization.propertyList(from: data, format: nil) else { return [] }
        var links: [Link] = []
        func walk(_ value: Any) {
            if let list = value as? [Any] {
                if list.count == 8, let link = link(list) {
                    links.append(link)
                } else {
                    list.forEach(walk)
                }
            } else if let dictionary = value as? [String: Any] {
                dictionary.values.forEach(walk)
            }
        }
        walk(root)
        return links
    }

    private static func link(_ list: [Any]) -> Link? {
        func int(_ index: Int) -> Int? { (list[index] as? NSNumber)?.intValue }
        func uuid(_ index: Int) -> String? {
            guard let text = list[index] as? String, UUID(uuidString: text) != nil else { return nil }
            return text.uppercased()
        }
        guard let time = int(0), let code = int(1), let deviceA = uuid(2), let displayA = uuid(3),
              let deviceB = uuid(4), let displayB = uuid(5), let offsetA = int(6), let offsetB = int(7) else { return nil }
        return Link(time: time, code: code, deviceA: deviceA, displayA: displayA, deviceB: deviceB, displayB: displayB,
                    offsetA: offsetA, offsetB: offsetB)
    }

    /// The newest link between one of `own` displays and one of `other`'s,
    /// seen from this Mac.
    public static func facing(_ links: [Link], own: [String], other: [String]) -> Facing? {
        let own = Set(own.map { $0.uppercased() }), other = Set(other.map { $0.uppercased() })
        let found = links.filter {
            (own.contains($0.displayA) && other.contains($0.displayB)) || (own.contains($0.displayB) && other.contains($0.displayA))
        }.max { $0.time < $1.time }
        guard let link = found else { return nil }
        let ownIsA = own.contains(link.displayA) && other.contains(link.displayB)
        return Facing(ownDisplay: ownIsA ? link.displayA : link.displayB,
                      otherDisplay: ownIsA ? link.displayB : link.displayA,
                      edge: ownIsA ? link.edgeOfA : link.edgeOfA?.opposite,
                      code: link.code, ownIsA: ownIsA)
    }

    #if os(macOS)
    /// A display's UUID, as Universal Control names it.
    public static func uuid(of display: CGDirectDisplayID) -> String? {
        guard let uuid = CGDisplayCreateUUIDFromDisplayID(display)?.takeRetainedValue(),
              let text = CFUUIDCreateString(nil, uuid) else { return nil }
        return (text as String).uppercased()
    }

    /// The UUIDs of the active displays.
    public static func displayUUIDs() -> [String] {
        var count: UInt32 = 0
        var ids = [CGDirectDisplayID](repeating: 0, count: 16)
        CGGetActiveDisplayList(16, &ids, &count)
        return ids.prefix(Int(count)).compactMap(uuid(of:))
    }

    /// The links in this Mac's Universal Control settings, as they are now.
    public static func current() -> [Link] {
        let domain = "com.apple.universalcontrol" as CFString
        CFPreferencesSynchronize(domain, kCFPreferencesCurrentUser, kCFPreferencesCurrentHost)
        guard let data = CFPreferencesCopyValue("Configuration" as CFString, domain, kCFPreferencesCurrentUser,
                                                kCFPreferencesCurrentHost) as? Data else { return [] }
        return links(configuration: data)
    }
    #endif
}
