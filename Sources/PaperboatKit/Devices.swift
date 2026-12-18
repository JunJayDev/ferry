import Foundation

// The rules of a host that serves several devices at once, as plain code:
// Paperboat Host and PaperboatMock both follow them, and `swift test` covers them.

/// Which device a connection is, for telling the same device coming back
/// from another one.
public enum DeviceKey: Hashable, CustomStringConvertible {
    /// Proved to hold this pairing's key (`DeviceProof`).
    case paired(String)
    /// Holds the development secret of Scripts/deploy.sh, which all such
    /// devices share: known by the id it gives, which nothing proves.
    case shared(String)
    /// A client from before `Hello.proof`: known by its name.
    case named(String)

    public var description: String {
        switch self {
        case .paired(let id): return "paired \(id)"
        case .shared(let id): return "shared secret, says \(id)"
        case .named(let name): return "named \(name)"
        }
    }

    /// What a hello says about who sent it. `proved`: the one of the host's
    /// keys the hello's proof was made with, if any. Nil when the client
    /// is not to be served: it sent a proof that none of the host's keys
    /// made, which an honest client never does. The proof only tells apart
    /// devices the TLS handshake has already let in; it lets in nobody.
    public static func of(_ hello: Hello, proved: PaperboatSecurity.PreSharedKey?) -> DeviceKey? {
        guard hello.proof != nil else { return .named(hello.clientName) }
        guard let proved else { return nil }
        return proved.isLegacy ? .shared(hello.device ?? hello.clientName) : .paired(proved.identity)
    }
}

/// The devices a host serves: at most `limit`, one connection each.
public struct DeviceTable<Member: AnyObject> {
    public let limit: Int
    public private(set) var entries: [(key: DeviceKey, member: Member)] = []

    public init(limit: Int = Paperboat.maxDevices) {
        self.limit = limit
    }

    public enum Admission {
        /// Another device: it joins the others.
        case join
        /// The same device again: its earlier connection gives way.
        case replace(Member)
        /// As many devices as the host serves are there already.
        case full
    }

    public func admission(for key: DeviceKey) -> Admission {
        if let same = entries.first(where: { $0.key == key }) { return .replace(same.member) }
        return entries.count < limit ? .join : .full
    }

    public mutating func add(_ member: Member, as key: DeviceKey) {
        entries.removeAll { $0.key == key || $0.member === member }
        entries.append((key, member))
    }

    public mutating func remove(_ member: Member) {
        entries.removeAll { $0.member === member }
    }

    public var members: [Member] { entries.map(\.member) }
    public var isEmpty: Bool { entries.isEmpty }
    public func contains(_ member: Member) -> Bool { entries.contains { $0.member === member } }
}

/// One pointer and one keyboard, several devices.
///
/// The device that pressed, typed, tapped or scrolled last has the
/// keyboard: its window gets the keys, its input source is selected, its
/// microphone is heard. While a device holds a mouse button or a key down,
/// it has the input to itself: everything from the others is left out,
/// their moves too, until it lets go. A press left out takes its drags and
/// its release with it. Otherwise moves from any device go through (a click
/// carries its own place, so another device's pointer cannot misdirect it);
/// the device that moved the pointer last gets its shape.
public struct InputArbiter<Member: AnyObject> {
    public enum Input: Equatable {
        case move
        case press(button: Int)
        case drag(button: Int)
        case release(button: Int)
        case keyDown(UInt16)
        case keyUp(UInt16)
        /// A tap, a step of scrolling, a pinch, typed text: one whole action.
        case action
    }

    public enum Verdict: Equatable {
        case leftOut
        /// `keyboard`: this device has just taken the keyboard from another
        /// one (or from nobody). `pointer`: the same for the pointer.
        case accepted(keyboard: Bool, pointer: Bool)
    }

    /// A device that holds something down and then says nothing for this
    /// long has lost its release on the way; it no longer keeps the others out.
    public static var abandoned: Double { 8 }

    private struct Held {
        var buttons: Set<Int> = []
        var keys: Set<UInt16> = []
        var last = 0.0
        var isEmpty: Bool { buttons.isEmpty && keys.isEmpty }
    }

    private var held: [ObjectIdentifier: Held] = [:]
    public private(set) weak var keyboardHolder: Member?
    public private(set) weak var pointerHolder: Member?

    public init() {}

    private func grabber(now: Double) -> ObjectIdentifier? {
        held.first { !$0.value.isEmpty && now - $0.value.last < Self.abandoned }?.key
    }

    public mutating func admit(_ input: Input, from member: Member, now: Double) -> Verdict {
        let id = ObjectIdentifier(member)
        if let other = grabber(now: now), other != id { return .leftOut }
        // What another device held and abandoned is forgotten: its late
        // release is left out like any release of nothing.
        for (key, value) in held where key != id && !value.isEmpty { held[key] = Held() }
        var mine = held[id] ?? Held()
        switch input {
        case .release(let button):
            guard mine.buttons.remove(button) != nil else { return .leftOut }
        case .drag(let button):
            guard mine.buttons.contains(button) else { return .leftOut }
        case .keyUp(let code):
            guard mine.keys.remove(code) != nil else { return .leftOut }
        case .press(let button):
            mine.buttons.insert(button)
        case .keyDown(let code):
            mine.keys.insert(code)
        case .move, .action:
            break
        }
        mine.last = now
        held[id] = mine
        // A press, a key or a whole action starts something: the keyboard
        // goes with it. A drag, a release or a key's release only goes on
        // with what was started. Everything but keys places the pointer.
        let takesKeyboard: Bool
        let placesPointer: Bool
        switch input {
        case .press, .keyDown, .action: takesKeyboard = true
        case .move, .drag, .release, .keyUp: takesKeyboard = false
        }
        switch input {
        case .keyDown, .keyUp: placesPointer = false
        default: placesPointer = true
        }
        var tookKeyboard = false, tookPointer = false
        if takesKeyboard, keyboardHolder !== member {
            keyboardHolder = member
            tookKeyboard = true
        }
        if placesPointer, pointerHolder !== member {
            pointerHolder = member
            tookPointer = true
        }
        return .accepted(keyboard: tookKeyboard, pointer: tookPointer)
    }

    /// The device is gone: what it held is let go, and it holds nothing.
    public mutating func forget(_ member: Member) {
        held[ObjectIdentifier(member)] = nil
        if keyboardHolder === member { keyboardHolder = nil }
        if pointerHolder === member { pointerHolder = nil }
    }
}

/// One hardware encoder, several devices' pictures. Each session's frame
/// rate is capped while others are sending pictures too: 120 a second for
/// one, then a share of 120, never below 30.
public final class EncoderShare {
    public static let shared = EncoderShare()
    private let lock = NSLock()
    private var lastSent: [ObjectIdentifier: Double] = [:]
    /// A session that sent nothing for this long is not counted.
    static let busyFor = 1.0

    public init() {}

    /// A session's pipeline sent a picture.
    public func sent(by pipeline: AnyObject, at now: Double) {
        lock.lock(); defer { lock.unlock() }
        lastSent[ObjectIdentifier(pipeline)] = now
    }

    /// The pipeline is gone.
    public func forget(_ pipeline: AnyObject) {
        lock.lock(); defer { lock.unlock() }
        lastSent[ObjectIdentifier(pipeline)] = nil
    }

    /// Pictures a second at most for `pipeline` now; nil while it is the
    /// only one sending.
    public func frameRateCap(for pipeline: AnyObject, now: Double) -> Int? {
        lock.lock(); defer { lock.unlock() }
        let me = ObjectIdentifier(pipeline)
        let busy = lastSent.filter { $0.key != me && now - $0.value < Self.busyFor }.count + 1
        return Self.cap(sending: busy)
    }

    public static func cap(sending: Int) -> Int? {
        sending <= 1 ? nil : max(30, 120 / sending)
    }
}

/// What a host tells a device about the other devices, in that device's
/// language (its hello's). The host and the mock say the same.
public enum DeviceNotice {
    /// To a device turned away because `Paperboat.maxDevices` others are connected.
    public static func full(chinese: Bool) -> String {
        chinese
            ? "这台 Mac 已连接 \(Paperboat.maxDevices) 台设备，达到上限。请先断开其中一台，再试一次。"
            : "This Mac is already connected to \(Paperboat.maxDevices) devices, the most it allows. Disconnect one of them, then try again."
    }

    /// To a device whose window another device took. A client that asked
    /// for `windowTaken` words it itself; an older one gets this as a notice.
    public static func taken(title: String, by device: String, chinese: Bool) -> String {
        if title.isEmpty {
            return chinese ? "一个窗口已移到 \(device) 上。" : "A window moved to \(device)."
        }
        return chinese ? "「\(title)」已移到 \(device) 上。" : "“\(title)” moved to \(device)."
    }
}
