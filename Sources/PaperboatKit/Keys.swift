import Foundation

/// Key codes as the host's system knows them (the positions of a US Mac
/// keyboard), for clients that have to name a key without having that
/// keyboard: tests, an on-screen key, a keyboard attached to an iPad.
public enum MacKey {
    public static let returnKey: UInt16 = 36
    public static let tab: UInt16 = 48
    public static let space: UInt16 = 49
    public static let delete: UInt16 = 51
    public static let escape: UInt16 = 53
    public static let forwardDelete: UInt16 = 117
    public static let home: UInt16 = 115
    public static let end: UInt16 = 119
    public static let pageUp: UInt16 = 116
    public static let pageDown: UInt16 = 121
    public static let left: UInt16 = 123
    public static let right: UInt16 = 124
    public static let down: UInt16 = 125
    public static let up: UInt16 = 126
    /// F1 to F12.
    public static let functionKeys: [UInt16] = [122, 120, 99, 118, 96, 97, 98, 100, 101, 109, 103, 111]

    public static let command: UInt16 = 55
    public static let shift: UInt16 = 56
    public static let capsLock: UInt16 = 57
    public static let option: UInt16 = 58
    public static let control: UInt16 = 59
    public static let function: UInt16 = 63

    /// The modifier keys, both sides, and the flag each one sets.
    public static let modifiers: [UInt16: KeyFlags] = [
        55: .command, 54: .command, 56: .shift, 60: .shift, 58: .option, 61: .option,
        59: .control, 62: .control, 57: .capsLock, 63: .function,
    ]

    /// US keyboard layout: the key that types a character, and whether it
    /// needs shift. Nil for anything that layout cannot type.
    public static func key(for character: Character) -> (code: UInt16, shift: Bool)? {
        characters[character]
    }

    private static let characters: [Character: (code: UInt16, shift: Bool)] = {
        var map: [Character: (code: UInt16, shift: Bool)] = [:]
        // Each key: its code, what it types, what it types with shift.
        let keys: [(UInt16, String, String)] = [
            (0, "a", "A"), (1, "s", "S"), (2, "d", "D"), (3, "f", "F"), (4, "h", "H"), (5, "g", "G"),
            (6, "z", "Z"), (7, "x", "X"), (8, "c", "C"), (9, "v", "V"), (11, "b", "B"), (12, "q", "Q"),
            (13, "w", "W"), (14, "e", "E"), (15, "r", "R"), (16, "y", "Y"), (17, "t", "T"),
            (18, "1", "!"), (19, "2", "@"), (20, "3", "#"), (21, "4", "$"), (22, "6", "^"), (23, "5", "%"),
            (24, "=", "+"), (25, "9", "("), (26, "7", "&"), (27, "-", "_"), (28, "8", "*"), (29, "0", ")"),
            (30, "]", "}"), (31, "o", "O"), (32, "u", "U"), (33, "[", "{"), (34, "i", "I"), (35, "p", "P"),
            (37, "l", "L"), (38, "j", "J"), (39, "'", "\""), (40, "k", "K"), (41, ";", ":"), (42, "\\", "|"),
            (43, ",", "<"), (44, "/", "?"), (45, "n", "N"), (46, "m", "M"), (47, ".", ">"), (50, "`", "~"),
        ]
        for (code, plain, shifted) in keys {
            map[Character(plain)] = (code, false)
            map[Character(shifted)] = (code, true)
        }
        map[" "] = (space, false)
        map["\n"] = (returnKey, false)
        map["\t"] = (tab, false)
        return map
    }()

    /// The key at a position of a USB keyboard (usage page 7, which is what
    /// iOS reports for an attached keyboard), as the host's key code.
    public static func key(forHIDUsage usage: Int) -> UInt16? {
        hidUsages[usage]
    }

    private static let hidUsages: [Int: UInt16] = {
        var map: [Int: UInt16] = [:]
        // Letters a to z are usages 4 to 29.
        let letters: [UInt16] = [0, 11, 8, 2, 14, 3, 5, 4, 34, 38, 40, 37, 46, 45, 31, 35, 12, 15, 1, 17, 32, 9, 13, 7, 16, 6]
        for (index, code) in letters.enumerated() { map[0x04 + index] = code }
        // Digits 1 to 9, then 0, are usages 30 to 39.
        let digits: [UInt16] = [18, 19, 20, 21, 23, 22, 26, 28, 25, 29]
        for (index, code) in digits.enumerated() { map[0x1E + index] = code }
        let others: [Int: UInt16] = [
            0x28: 36, 0x29: 53, 0x2A: 51, 0x2B: 48, 0x2C: 49, 0x2D: 27, 0x2E: 24, 0x2F: 33, 0x30: 30,
            0x31: 42, 0x32: 42, 0x33: 41, 0x34: 39, 0x35: 50, 0x36: 43, 0x37: 47, 0x38: 44, 0x39: 57,
            // F1 to F12.
            0x3A: 122, 0x3B: 120, 0x3C: 99, 0x3D: 118, 0x3E: 96, 0x3F: 97, 0x40: 98, 0x41: 100,
            0x42: 101, 0x43: 109, 0x44: 103, 0x45: 111,
            // Print screen, scroll lock and pause are F13 to F15 on a Mac.
            0x46: 105, 0x47: 107, 0x48: 113,
            0x49: 114, 0x4A: 115, 0x4B: 116, 0x4C: 117, 0x4D: 119, 0x4E: 121,
            0x4F: 124, 0x50: 123, 0x51: 125, 0x52: 126,
            // The number pad.
            0x53: 71, 0x54: 75, 0x55: 67, 0x56: 78, 0x57: 69, 0x58: 76, 0x59: 83, 0x5A: 84, 0x5B: 85,
            0x5C: 86, 0x5D: 87, 0x5E: 88, 0x5F: 89, 0x60: 91, 0x61: 92, 0x62: 82, 0x63: 65, 0x64: 10,
            0x67: 81,
            // F13 to F20.
            0x68: 105, 0x69: 107, 0x6A: 113, 0x6B: 106, 0x6C: 64, 0x6D: 79, 0x6E: 80, 0x6F: 90,
            // Control, shift, option, command: left, then right.
            0xE0: 59, 0xE1: 56, 0xE2: 58, 0xE3: 55, 0xE4: 62, 0xE5: 60, 0xE6: 61, 0xE7: 54,
        ]
        map.merge(others) { _, new in new }
        return map
    }()
}

/// Modifier keys held, in the bits `CGEventFlags` uses on the host.
public struct KeyFlags: OptionSet, Hashable {
    public let rawValue: UInt64
    public init(rawValue: UInt64) { self.rawValue = rawValue }

    public static let capsLock = KeyFlags(rawValue: 0x10000)
    public static let shift = KeyFlags(rawValue: 0x20000)
    public static let control = KeyFlags(rawValue: 0x40000)
    public static let option = KeyFlags(rawValue: 0x80000)
    public static let command = KeyFlags(rawValue: 0x100000)
    public static let function = KeyFlags(rawValue: 0x800000)
}

/// Text on its way to becoming key events on the host.
public enum TypedText {
    /// `text` cut into pieces of at most `limit` UTF-16 units, never through
    /// the middle of a character: the host's system takes a few units per
    /// key event, and a character split in two arrives as two wrong ones.
    public static func pieces(of text: String, limit: Int) -> [String] {
        var pieces: [String] = []
        var current = ""
        var length = 0
        for character in text {
            let units = character.utf16.count
            if length + units > limit, !current.isEmpty {
                pieces.append(current)
                current = ""
                length = 0
            }
            current.append(character)
            length += units
        }
        if !current.isEmpty { pieces.append(current) }
        return pieces
    }
}
