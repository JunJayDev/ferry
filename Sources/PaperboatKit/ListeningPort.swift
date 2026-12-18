import Foundation
import Network

public enum ListeningState: String {
    case starting, ready, portInUse, unavailable
}

/// The two sockets must both accept connections before sharing is ready.
public struct SharingListeners {
    public var session: ListeningState
    public var pairing: ListeningState

    public init(session: ListeningState, pairing: ListeningState) {
        self.session = session
        self.pairing = pairing
    }

    public var statusMessage: String? {
        let busy = [(Paperboat.defaultPort, session), (Paperboat.pairingPort, pairing)]
            .filter { $0.1 == .portInUse }.map { String($0.0) }.joined(separator: ", ")
        if !busy.isEmpty {
            return L("TCP 端口 \(busy) 已被占用。Paperboat 会自动重试。", "TCP port in use (\(busy)). Paperboat will retry automatically.")
        }
        if session == .unavailable || pairing == .unavailable {
            return L("暂时无法监听网络连接。Paperboat 会自动重试。", "Paperboat can’t accept network connections yet. It will retry automatically.")
        }
        if session == .ready && pairing == .ready { return nil }
        return L("正在启动共享服务…", "Starting the sharing service…")
    }
}

/// Owns the listening socket. Reopening it leaves accepted connections alone.
/// Accessed on the same serial queue as its Network callbacks.
final class ListeningPort {
    private(set) var port: UInt16
    private(set) var state: ListeningState = .starting {
        didSet { if oldValue != state { onStateChange?(state) } }
    }
    var onStateChange: ((ListeningState) -> Void)?
    var onReady: ((UInt16) -> Void)?
    var onConnection: ((NWConnection) -> Void)?
    private let queue: DispatchQueue
    private var makeListener: ((UInt16) throws -> NWListener)?
    private var listener: NWListener?
    private var retry: DispatchWorkItem?
    private var delay = 1

    init(port: UInt16, queue: DispatchQueue) {
        self.port = port
        self.queue = queue
    }

    func start(_ makeListener: @escaping (UInt16) throws -> NWListener) {
        self.makeListener = makeListener
        retry?.cancel()
        retry = nil
        delay = 1
        state = .starting
        if let listener { listener.cancel() } else { open() }
    }

    func stop() {
        makeListener = nil
        retry?.cancel()
        retry = nil
        listener?.cancel()
        listener = nil
        state = .starting
    }

    private func open() {
        guard let makeListener else { return }
        do {
            let next = try makeListener(port)
            listener = next
            next.newConnectionHandler = { [weak self] connection in self?.onConnection?(connection) }
            next.stateUpdateHandler = { [weak self, weak next] update in
                guard let self, let next, self.listener === next else { return }
                switch update {
                case .ready:
                    if let assigned = next.port { self.port = assigned.rawValue }
                    self.delay = 1
                    self.state = .ready
                    Log.info("listener: port \(self.port) ready")
                    self.onReady?(self.port)
                case .waiting(let error):
                    self.report(error) // Network retries a waiting listener itself.
                case .failed(let error):
                    self.listener = nil
                    next.cancel()
                    self.scheduleRetry(after: error)
                case .cancelled:
                    self.listener = nil
                    self.open() // A key change requested a replacement.
                default: break
                }
            }
            next.start(queue: queue)
        } catch {
            scheduleRetry(after: error)
        }
    }

    private func report(_ error: Error) {
        let busy = (error as? NWError) == .posix(.EADDRINUSE)
        state = busy ? .portInUse : .unavailable
        Log.error("listener: port \(port): \(error)")
    }

    private func scheduleRetry(after error: Error) {
        report(error)
        guard makeListener != nil else { return }
        let work = DispatchWorkItem { [weak self] in self?.open() }
        retry = work
        queue.asyncAfter(deadline: .now() + .seconds(delay), execute: work)
        delay = min(delay * 2, 15)
    }
}
