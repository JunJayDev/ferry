import Foundation
import FerryKit
import Network

/// Listens for the client. One client at a time: a new connection replaces
/// the one before it.
final class Server {
    let port: UInt16
    private let listener: SessionListener
    private let pairing: PairingServer
    private let store = PairingStore()
    private var storeWatcher: DispatchSourceFileSystemObject?
    private var session: Session?
    private var candidates: [Session] = []
    private let microphone: VirtualMicrophone
    var onSessionChange: (() -> Void)?
    /// The connected client's pointer crossed one of its edges. Main queue.
    var onCrossing: ((PointerCrossing) -> Void)?
    /// A Mac asks to pair; answer on the main queue.
    var onPairingRequest: ((PairingRequest) -> Void)?

    init(microphone: VirtualMicrophone) throws {
        self.microphone = microphone
        port = Ferry.defaultPort
        let identity = DeviceIdentity.current()
        listener = SessionListener(port: port, service: Discovery.service(for: identity))
        pairing = try PairingServer(identity: identity, store: store)
    }

    /// The Macs whose clients may connect, besides one holding the
    /// Scripts/deploy.sh secret.
    var pairedDevices: [PairedDevice] { store.all() }

    func unpair(_ device: PairedDevice) {
        do {
            try store.remove(id: device.id)
            Log.info("server: removed the pairing with \(device.name) (\(device.id))")
        } catch {
            Log.error("server: could not remove the pairing with \(device.name): \(error)")
        }
        listener.start(keys: keys())
    }

    private func keys() -> [FerrySecurity.PreSharedKey] {
        var keys = store.all().map { FerrySecurity.PreSharedKey(identity: $0.id, secret: $0.key) }
            .sorted { $0.identity < $1.identity }
        if let secret = try? FerrySecurity.loadSecret() { keys.append(.legacy(secret)) }
        return keys
    }

    /// Ferry on this Mac shares the store: a pairing it makes with another
    /// Mac lets that Mac's client in here as well.
    private func watchStore() {
        try? FileManager.default.createDirectory(at: store.directory, withIntermediateDirectories: true,
                                                 attributes: [.posixPermissions: 0o700])
        let fd = open(store.directory.path, O_EVTONLY)
        guard fd >= 0 else { return Log.error("server: cannot watch \(store.directory.path)") }
        let watcher = DispatchSource.makeFileSystemObjectSource(fileDescriptor: fd, eventMask: .write, queue: .main)
        watcher.setEventHandler { [weak self] in
            guard let self else { return }
            self.listener.start(keys: self.keys())
        }
        watcher.setCancelHandler { close(fd) }
        watcher.resume()
        storeWatcher = watcher
    }

    var clientName: String? { session?.clientName }

    func start() {
        listener.onConnection = { [weak self] connection in self?.accept(connection) }
        listener.start(keys: keys())
        watchStore()
        pairing.onRequest = { [weak self] request in self?.onPairingRequest?(request) }
        pairing.onPaired = { [weak self] _ in
            guard let self else { return }
            self.listener.start(keys: self.keys())
            self.onSessionChange?()
        }
        pairing.start()
    }

    /// `completion` runs once the client's windows are back where they came
    /// from and the stage is gone.
    func stop(completion: (() -> Void)? = nil) {
        let ending = session
        session = nil
        candidates.forEach { $0.close(reason: "host quitting") }
        candidates.removeAll()
        listener.stop()
        pairing.stop()
        storeWatcher?.cancel()
        if let ending {
            ending.end(reason: "host quitting", farewell: .quitting, completion: completion)
        } else {
            completion?()
        }
    }

    var hasSession: Bool { session != nil }

    /// The connected client, when it takes the windows dragged to the edge:
    /// its name and its displays' UUIDs.
    var handOverClient: (name: String, displays: [String])? {
        guard let session, session.takesHandOver, let name = session.clientName else { return nil }
        return (name, session.clientDisplays)
    }

    func handOver(_ over: HandOver, home: CGRect) {
        session?.handOver(over, home: home)
    }

    private func accept(_ connection: NWConnection) {
        Log.info("server: connection from \(connection.endpoint)")
        // Not the session yet. The client's network stack may open several
        // connections at once (one per interface) and keep only the first to
        // succeed; the losers arrive here too and must not displace it.
        let candidate = Session(connection: connection, microphone: microphone)
        candidates.append(candidate)
        candidate.onHello = { [weak self, weak candidate] hello in
            guard let self, let candidate else { return }
            self.promote(candidate, hello)
        }
        candidate.onEnded = { [weak self, weak candidate] in
            guard let self, let candidate else { return }
            self.candidates.removeAll { $0 === candidate }
            if self.session === candidate {
                self.session = nil
                self.onSessionChange?()
            }
        }
        candidate.onChange = { [weak self] in self?.onSessionChange?() }
        candidate.onCrossing = { [weak self, weak candidate] crossing in
            guard let self, let candidate, self.session === candidate else { return }
            self.onCrossing?(crossing)
        }
        candidate.start()
    }

    /// Main queue. Tells the client what changed about the virtual microphone.
    func microphoneChanged(_ state: MicrophoneState) {
        session?.microphoneChanged(state)
    }

    private func promote(_ candidate: Session, _ hello: Hello) {
        candidates.removeAll { $0 === candidate }
        let begin = {
            self.session = candidate
            candidate.begin(hello)
            self.onSessionChange?()
        }
        if let old = session {
            session = nil
            // Its stage must be gone before the new one is built.
            old.end(reason: "replaced by a new client", farewell: .replaced, completion: begin)
        } else {
            begin()
        }
    }
}
