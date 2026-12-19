import Foundation
import PaperboatKit
import PeerTalkUSB

/// Lets an iPhone or iPad connected to this Mac by cable reach the host here
/// (`Wired`): keeps `spares` connections open to the app on each device,
/// through usbmuxd (PeerTalk's `PTUSBHub`), and joins each one the device
/// takes to the host's session or pairing port on this Mac. A device whose
/// app is not running refuses; it is asked again every two seconds.
/// Main queue.
public final class WiredBridge {
    public enum Route: Equatable {
        /// Every iPhone and iPad connected by cable, through usbmuxd.
        case usb
        /// One device whose app listens at this IPv4 address and port of
        /// this Mac, without usbmuxd: an app in the iOS simulator, which
        /// shares this Mac's loopback; tests.
        case direct(address: String, port: UInt16)
    }

    /// Connections kept open to each device, waiting to be taken.
    public static let spares = 2

    private let greeting: Wired.Greeting
    private let sessionPort: UInt16
    private let pairingPort: UInt16
    private let route: Route
    /// Where joined connections copy their bytes.
    private let queue = DispatchQueue(label: "paperboat.wired")
    private var links: [String: Link] = [:]
    private var observers: [NSObjectProtocol] = []
    private var running = false

    public init(greeting: Wired.Greeting, sessionPort: UInt16, pairingPort: UInt16, route: Route = .usb) {
        self.greeting = greeting
        self.sessionPort = sessionPort
        self.pairingPort = pairingPort
        self.route = route
    }

    public func start() {
        guard !running else { return }
        running = true
        switch route {
        case .usb:
            let center = NotificationCenter.default
            observers.append(center.addObserver(forName: .deviceDidAttach, object: nil, queue: .main) { [weak self] note in
                self?.attached(note.userInfo ?? [:])
            })
            observers.append(center.addObserver(forName: .deviceDidDetach, object: nil, queue: .main) { [weak self] note in
                guard let id = note.userInfo?[PTUSBHubNotificationKey.deviceID.rawValue] as? NSNumber else { return }
                self?.detached(id)
            })
            // Starts listening; devices already connected are announced too.
            _ = PTUSBHub.shared()
            Log.info("wired: watching for iPhones and iPads connected by cable")
        case .direct(let address, let port):
            let link = Link(name: "\(address):\(port)", bridge: self) { completion in
                LoopbackSocket.connect(address, port: port, completion: completion)
            }
            links["direct"] = link
            link.fill()
        }
    }

    public func stop() {
        running = false
        observers.forEach(NotificationCenter.default.removeObserver)
        observers = []
        links.values.forEach { $0.stop() }
        links = [:]
    }

    private func attached(_ info: [AnyHashable: Any]) {
        guard running, let id = info[PTUSBHubNotificationKey.deviceID.rawValue] as? NSNumber else { return }
        let properties = info[PTUSBHubNotificationKey.properties.rawValue] as? [String: Any] ?? [:]
        // usbmuxd also lists devices it reaches over the network; only a
        // cable is wanted here.
        guard properties["ConnectionType"] as? String == "USB", links[id.stringValue] == nil else { return }
        Log.info("wired: device \(id) connected by cable")
        let link = Link(name: "device \(id)", bridge: self) { completion in
            PTUSBHub.shared().connect(toDevice: id, port: Int32(Paperboat.wiredPort), onStart: { error, channel in
                completion(error == nil ? channel : nil)
            }, onEnd: nil)
        }
        links[id.stringValue] = link
        link.fill()
    }

    private func detached(_ id: NSNumber) {
        guard let link = links.removeValue(forKey: id.stringValue) else { return }
        Log.info("wired: device \(id) disconnected")
        link.stop()
    }

    /// One device: its spares, and the connections joined through it.
    private final class Link {
        let name: String
        weak var bridge: WiredBridge?
        /// Opens a connection to the app's port on the device; nil when it
        /// refuses. Answers on the main queue.
        let open: (@escaping (DispatchIO?) -> Void) -> Void
        /// Spares open, waiting for the device to take them.
        var idle: [DispatchIO] = []
        var waiting: Int { idle.count }
        var opening = 0
        var joined: [ChannelSplice] = []
        var stopped = false
        var retry: DispatchWorkItem?
        /// The app answered last time: its going away is worth a line in the log.
        var answering = false

        init(name: String, bridge: WiredBridge, open: @escaping (@escaping (DispatchIO?) -> Void) -> Void) {
            self.name = name
            self.bridge = bridge
            self.open = open
        }

        func stop() {
            stopped = true
            retry?.cancel()
            retry = nil
            idle.forEach { $0.close(flags: .stop) }
            idle = []
            joined.forEach { $0.end() }
        }

        func fill() {
            guard !stopped, retry == nil else { return }
            while waiting + opening < WiredBridge.spares { openSpare() }
        }

        private func openSpare() {
            opening += 1
            open { [weak self] channel in
                guard let self, !self.stopped else { return channel?.close(flags: .stop) ?? () }
                self.opening -= 1
                guard let channel else {
                    if self.answering { Log.info("wired: the app on \(self.name) no longer answers") }
                    self.answering = false
                    return self.later()
                }
                if !self.answering { Log.info("wired: the app on \(self.name) answers") }
                self.answering = true
                self.spare(channel)
            }
        }

        /// Tries again in a moment: the app is not there, or went away.
        private func later() {
            guard !stopped, retry == nil else { return }
            let item = DispatchWorkItem { [weak self] in
                self?.retry = nil
                self?.fill()
            }
            retry = item
            DispatchQueue.main.asyncAfter(deadline: .now() + 2, execute: item)
        }

        /// Says which Mac this is, then waits for the device to take it.
        private func spare(_ channel: DispatchIO) {
            guard let bridge else { return channel.close(flags: .stop) }
            idle.append(channel)
            channel.setLimit(lowWater: 1)
            let greeting = Wired.greeting(bridge.greeting)
            greeting.withUnsafeBytes { bytes in
                channel.write(offset: 0, data: DispatchData(bytes: bytes), queue: .main) { _, _, _ in }
            }
            var received: UInt8?
            channel.read(offset: 0, length: 1, queue: .main) { [weak self] done, data, error in
                if let byte = data?.first { received = byte }
                guard done else { return }
                guard let self else { return channel.close(flags: .stop) }
                self.idle.removeAll { $0 === channel }
                guard !self.stopped, error == 0, let byte = received, let kind = Wired.Kind(rawValue: byte) else {
                    // The app went away (or is a stranger): the other spare
                    // goes with it, and both are opened again later.
                    channel.close(flags: .stop)
                    if error == 0, received != nil { Log.error("wired: \(self.name) sent no kind of connection") }
                    return self.later()
                }
                self.fill()
                self.join(channel, kind)
            }
        }

        private func join(_ channel: DispatchIO, _ kind: Wired.Kind) {
            guard let bridge else { return channel.close(flags: .stop) }
            let port = kind == .session ? bridge.sessionPort : bridge.pairingPort
            LoopbackSocket.connect("127.0.0.1", port: port) { [weak self] local in
                guard let self, !self.stopped, let local else {
                    Log.error("wired: nothing listens on port \(port) here")
                    return channel.close(flags: .stop)
                }
                let splice = ChannelSplice(channel, local, queue: bridge.queue) { [weak self] splice in
                    DispatchQueue.main.async { self?.joined.removeAll { $0 === splice } }
                }
                self.joined.append(splice)
                Log.info("wired: a \(kind == .session ? "session" : "pairing") connection from \(self.name)")
            }
        }
    }
}
